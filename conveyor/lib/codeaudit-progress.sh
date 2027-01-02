# SPDX-License-Identifier: Apache-2.0
# --retry <run> --model <spec> <pair>... keeps the original chain for checkpoint compatibility.
ca_retry_args() {
  local cli model effort pid
  [ "$#" -ge 6 ] && [ "$#" -le 405 ] && [ "$4" = --model ] || return 1
  tamodel "$CA_LABEL retry" "$CLINAMES" "$5" || return 1
  for pid in "${@:6}"; do
    [[ $pid =~ $CA_PAIRRX ]] || return 1
  done
  ca_retry=$(jq -cen --arg c "$cli" --arg m "$model" --arg e "$effort" --args '
    $ARGS.positional | select(length == (unique|length)) | {cli:$c,model:$m,effort:$e,pairIds:.}' -- "${@:6}") || return 1
  ca_continue "$1" "$3"
}

# Serialize the current-run check and enqueue with taqueue. Release the lock before taask.
ca_queue_record() (
  if [ "${ca_retry:-null}" != null ]; then
    exec {TALOCK}>>"$TESTACTS/queue.lock" && flock "$TALOCK" ||
      { echo "conveyor: cannot lock the test action queue for retry" >&2; return 1; }
    jq -se --argjson new "$2" '
      map(select(.action==$new.action and .project==$new.project))
      | select(all(.[]; .state!="running" and .state!="queued"))
      | max_by([.end // .start,.start,.asked])
      | .id==$new.continueId and .commit==$new.commit and .area==$new.area
        and ($new.retry.pairIds - [.unjudged[].pairId] == [])' "$TESTACTS"/*.json >/dev/null ||
      { echo "conveyor: audit changed or busy. Refresh before retrying." >&2; return 1; }
  fi
  [ -n "$2" ] && taput "$1" "$2" ||
    { echo "conveyor: the record of the test action could not be written; no session started" >&2; return 1; }
)

# Rebuild only the original scope. Run it through the usual flag and model checks.
ca_continue() {
  local args head
  [[ $2 =~ ^[0-9a-f]{12}$ ]] || return 1
  head=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}") || return 1
  args=$(jq -er --argjson retry "$ca_retry" --arg head "$head" --arg a "$1" --arg id "$2" --arg p "$REPO" '
    def spec: [.cli,.model,.effort] | join(":");
    select(.action==$a and .id==$id and .project==$p and .end and .state!="done"
      and .commit==$head)
    | select(if $a=="pattern-scan" then .canContinue and .remaining>0 and .reviewed>0
             else (.action!="security-audit" or $retry!=null) and .coverage.resumable and .coverage.remainingPairs>0
               and (.coverage.truncated|not) and .profile==null end)
    | ["--model", spec, (if .area then "--area", .area else empty end),
       (if $a=="pattern-scan" then
          "--diffs", .diffs, "--source", .source,
          (if .diffSpec then "--diff", .diffSpec elif .since then "--since", .since else empty end)
        else
          (.fallbacks[] | "--fallback", spec), "--skeptic", (if .skeptic then .skeptic|spec else "off" end)
        end)]
    | select(all(.[]; type=="string" and (test("[[:cntrl:]]")|not))) | .[]' "$TESTACTS/$2.json") || return 1
  mapfile -t resume_args <<<"$args"
  continuation=$2
}

ca_launch_ok() {
  local control reason
  if ! control=$(ctl) || ! jq -e 'type=="object"' <<<"$control" >/dev/null; then
    why="Cannot read the project controls."
  elif reason=$(daywhy "$control") || reason=$(machinedaywhy); then
    why="Daily spending limit reached. $reason"
  else
    return 0
  fi
  state=failed
  return 1
}

# Count each submitted pair once, including when a fallback retries it.
ca_submit() {
  attempts=$(jq -ce --arg model "$mspec" --argjson pairs "$pids" '. + [{model:$model,pairIds:$pairs}]' <<<"$attempts") &&
    submitted=$(jq -ce --argjson p "$pids" '. + $p | unique' <<<"$submitted") &&
    cov=$(jq -ce --slurpfile p <(printf '%s' "$submitted") '.submittedPairs=($p[0]|length)' <<<"$cov") &&
    ca_publish
}

# Compute the continuation and lock scope key for a project, action, commit and optional area.
ca_scope_key() { # <project> <action> <commit> [area]
  local key area=${4:-}
  area=${area%/}
  key=$(jq -cen --arg p "$1" --arg a "$2" --arg c "$3" --arg ar "$area" \
    '[$p, $a, $c, (if $ar=="" then null else $ar end)]') || return 1
  git hash-object --stdin <<<"$key"
}

# The scope lock spans the scan and every launch. The findings lock only spans each atomic save.
ca_begin() {
  local project action commit area
  jqget "$r" project project action action commit commit area area || return 1
  [ "$area" = null ] && area=''
  ca_scope=$(ca_scope_key "$project" "$action" "$commit" "$area") || return 1
  { exec {ca_fd}>>"$sdir/$ca_scope.lock"; } && flock -n "$ca_fd" || return 1
}

# The scanner has already verified the exclusion ledger. Restore prior decisions only for identical inputs.
ca_resume() {
  local options
  options=$(jq -ce '[.cli,.model,.effort,.fallbacks,.profile]' <<<"$r") || return 1
  ca_digest=$(jq -cer --argjson opt "$options" '
    select((.requiredGroups | type) == "array" and (.evidenceDigest | type) == "string")
    | [.evidenceDigest,$opt] | tojson' "$facts") || return 1
  if [ "$prior_result" != null ]; then
    if ! jq -e '(.digest | type == "string") and (.scanId | test("^[0-9a-f]{12}$"))
      and (.result | [.findings,.cards,.skipped] | all(type == "array"))
      and (.result | ([.findings[].pairId] | sort) == ([.cards[].pairId] | sort)
        and all(.findings[]; .pairId | type=="string")
        and all(.skipped[]; .pairId == null or (.fingerprint | test("^[0-9a-f]{64}$"))))' <<<"$prior_result" >/dev/null; then
      return 1
    fi
    if jq -e --arg d "$ca_digest" '.digest == $d' <<<"$prior_result" >/dev/null; then
      ca_checkpoint=$(jq -ce --argjson ids "$retry_ids" '
        .result | if $ids==null then .unjudged=[] else select(($ids - [.unjudged[].pairId]) == []) end' <<<"$prior_result") || return 1
      r=$(jq -c --arg from "$(jq -r .scanId <<<"$prior_result")" '.resumedFrom = $from' <<<"$r") || return 1
    fi
  fi
  jq -e 'if has("retry") then .continueId != null and .continueId == .resumedFrom
           and (.retry.pairIds | type=="array" and length>0 and length==(unique|length))
         else .continueId == null or .continueId == .resumedFrom end' <<<"$r" >/dev/null || return 1
  ca_progress "$ca_checkpoint" "$retry_ids" || return 1
  ca_publish
}

# Inclusion is not a decision. Every required pair in a group must have passed the proof or SKIP gate.
ca_progress() {
  local result=$1
  cov=$(jq -ce --slurpfile m <(printf '%s' "$result") --argjson cov "$cov" --slurpfile held "$exfile" --argjson ids "${2:-null}" '
    INDEX(($m[0].findings[], ($m[0].skipped[] | select(.fingerprint))); .pairId) as $done
    | INDEX($held[0][]; .) as $excluded
    | [.requiredGroups[] | map(select($excluded[.] == null))] as $groups
    | ($groups | add // [] | unique) as $pairs
    | select($ids==null or
        ((.truncated|not) and ($ids - ($pairs | map(select($done[.] == null)))) == []))
    | ($pairs | map(select($done[.] != null)) | length) as $reviewed
    | ($groups | map(select(all(.[]; $done[.] != null))) | length) as $complete
    | $cov + {findingCount:($m[0].findings|length), submittedPairs:($cov.submittedPairs // 0), reviewedPairs:$reviewed, remainingPairs:(($pairs|length)-$reviewed),
        reviewedGroups:$complete, remainingGroups:(.candidateGroupsTotal-.handledGroups-$complete),
        incompleteReason:(if (.oversizedPairs|length)>0 then
          "Evidence for \(.oversizedPairs[0]) exceeds \(.limits.maxBytes) bytes. Increase the byte limit or narrow the evidence."
          elif .truncated then .truncationReason else null end),
        resumable:true}' "$facts") || return 1
  ca_checkpoint=$result
}

ca_publish() {
  r=$(jq -c --argjson c "$cov" --slurpfile log <(printf '%s' "$attempts") '
    . + {coverage:$c, watermarkHeld:true, attempts:$log[0]}' <<<"$r") || return 1
  taput "$f.json" "$(jq -c --argjson p "$me" '.pid=$p' <<<"$r")"
}

# Persist verified findings into $TESTACTS/$CA_STORE under $TESTACTS/$CA_LOCK. Holds watermarkSha on
# truncated runs and --area runs. Refresh Open findings and reopen Verified ones without the old landing references.
# Sets caller's ssotwh to true when watermarkSha was held, false when advanced. Returns 3 if stopped before write.
ca_store() { # <the record> <proposals json> <coverage json> [advance watermark: 1 or 0]
  local id sha area trunc old adv='' now lock f=$TESTACTS/$CA_STORE cur new rc=1 verified prior reopen=''
  ssotwh=true
  id=$(jq -r '.id | strings' <<<"$1") && sha=$(jq -r '.commit | strings' <<<"$1") || return 1
  area=$(jq -r '.area | strings' <<<"$1" 2>/dev/null) || area=''
  trunc=$(jq -r '.truncated == true' <<<"${3:-null}" 2>/dev/null) || trunc=true
  now=$(clock)
  mkdir -p "$TESTACTS/$CA_SUB" || return 1
  { exec {lock}>>"$TESTACTS/$CA_LOCK"; } 2>/dev/null && flock "$lock" || return 1
  if [ ! -e "$f" ]; then cur=$CA_EMPTY
  else cur=$(jq -cse "$CA_STOREOK" "$f" 2>/dev/null) || cur=''; fi
  if [ -n "$cur" ]; then
    old=$(jq -r '.watermarkSha | strings' <<<"$cur")
    if [ "${4:-1}" = 1 ] && [ -z "$area" ] && [ "$trunc" != true ] && [ "$(jq -r '(.unjudged // []) | length' <<<"$2" 2>/dev/null || echo 1)" = 0 ] && [[ $sha =~ ^[0-9a-f]{40,64}$ ]] && git -C "$MAIN" cat-file -e "$sha^{commit}" 2>/dev/null; then
      if [ -z "$old" ] || ! git -C "$MAIN" cat-file -e "$old^{commit}" 2>/dev/null || git -C "$MAIN" merge-base --is-ancestor "$old" "$sha" 2>/dev/null; then
        adv=$sha ssotwh=false
      fi
    fi
    # A judge pinned before verification can finish after it. Only descendants can show a recurrence.
    verified=$(jq -r --slurpfile p <(printf '%s' "$2") '
      INDEX($p[0].findings[]; .pairId) as $hits
      | [.findings[] | select(.status == "Verified" and $hits[.pairId]) | .verifiedSha] | unique[]
      | if test("^[0-9a-f]{40,64}$") then . else error("invalid verifiedSha") end' <<<"$cur") || { exec {lock}>&-; return 1; }
    while IFS= read -r prior; do
      [ -n "$prior" ] && [ "$prior" != "$sha" ] || continue
      if git -C "$MAIN" merge-base --is-ancestor "$prior" "$sha"; then
        reopen+="$prior "
      elif [ "$?" != 1 ]; then
        exec {lock}>&-
        return 1
      fi
    done <<<"$verified"
    if new=$(jq -c --arg reopen "$reopen" --slurpfile p <(printf '%s' "$2") --arg id "$id" --arg sha "$sha" --arg t "$now" --arg w "$adv" --arg a "$area" --argjson cov "${3:-null}" \
      --arg scope "${ca_scope:-}" --arg digest "${ca_digest:-}" --arg final "${4:-1}" \
      --slurpfile progress <(printf '%s' "${ca_checkpoint:-null}") '
      $p[0] as $prop
      | if $scope == "" or $digest == "" then .
        elif $final == "1" then del(.continuations[$scope])
        else .continuations[$scope] = {digest:$digest, scanId:$id, result:$progress[0],
          selectorLimited:($cov.truncationReason=="quota" and $cov.remainingPairs==0)} end
      | .lastScanId = $id | .lastScanAt = $t | .lastCoverage = $cov | .unjudged = ($prop.unjudged // [])
      | (if $w != "" then .watermarkSha = $w else . end)
      | reduce ($prop.skipped[] | select(.pairId and .fingerprint)) as $s (.;
          .skippedLedger[$s.pairId] = {fingerprint: $s.fingerprint, reason: $s.why, skippedAt: $t, scanSha: $sha})
      | ($prop.cards | map({key: .pairId, value: {title, body}}) | from_entries) as $cs
      | reduce ($prop.findings | arrays // [])[] as $n (.;
          ($n + {area: (if $a == "" then null else $a end), scanId: $id, scanSha: $sha, card: ($cs[$n.pairId] // null), writtenAt: $t}) as $base
          | (.findings | map(.pairId) | index($n.pairId)) as $i
          | if $i == null or (.findings[$i] | .status == "Verified" and (.verifiedSha | IN($reopen | split(" ")[]))) then
              .findings[$i // (.findings | length)] = ($base + {status: "Open", dismissReason: null, dismissedAt: null, restoredAt: null,
                filedIssue: null, filedIssues: [], landedSha: null, landedAt: null,
                verifiedSha: null, verifiedAt: null, verifyReason: null})
            elif .findings[$i].status == "Open" and .findings[$i].scanId != $id then
              .findings[$i] |= (del(.corroboration, .measured) + $base)
            elif .findings[$i].status == "Open" and .findings[$i].scanId == $id and ($n | has("corroboration")) then
              .findings[$i].corroboration = $n.corroboration
            else . end)' <<<"$cur"); then
      if [ -n "${stopped:-}" ]; then rc=3
      elif taput "$f" "$new"; then rc=0; fi
    fi
  fi
  exec {lock}>&-
  return "$rc"
}

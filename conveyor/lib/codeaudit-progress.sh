# SPDX-License-Identifier: Apache-2.0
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

# The scope lock spans the scan and every launch. The findings lock only spans each atomic save.
ca_begin() {
  local key
  key=$(jq -ce '[.project,.action,.commit,.area]' <<<"$r") || return 1
  ca_scope=$(git hash-object --stdin <<<"$key") || return 1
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
      ca_checkpoint=$(jq -ce '.result | .unjudged = []' <<<"$prior_result") || return 1
      r=$(jq -c --arg from "$(jq -r .scanId <<<"$prior_result")" '.resumedFrom = $from' <<<"$r") || return 1
    fi
  fi
  ca_progress "$ca_checkpoint" || return 1
  ca_publish
}

# Inclusion is not a decision. Every required pair in a group must have passed the proof or SKIP gate.
ca_progress() {
  local result=$1
  cov=$(jq -ce --slurpfile m <(printf '%s' "$result") --argjson cov "$cov" --slurpfile held "$exfile" '
    INDEX(($m[0].findings[], ($m[0].skipped[] | select(.fingerprint))); .pairId) as $done
    | INDEX($held[0][]; .) as $excluded
    | [.requiredGroups[] | map(select($excluded[.] == null))] as $groups
    | ($groups | add // [] | unique) as $pairs
    | ($pairs | map(select($done[.] != null)) | length) as $reviewed
    | ($groups | map(select(all(.[]; $done[.] != null))) | length) as $complete
    | $cov + {reviewedPairs:$reviewed, remainingPairs:(($pairs|length)-$reviewed),
        reviewedGroups:$complete, remainingGroups:(.candidateGroupsTotal-.handledGroups-$complete),
        incompleteReason:(if (.oversizedPairs|length)>0 then
          "Evidence for \(.oversizedPairs[0]) exceeds \(.limits.maxBytes) bytes. Increase the byte limit or narrow the evidence."
          elif .truncated then .truncationReason else null end),
        resumable:true}' "$facts") || return 1
  ca_checkpoint=$result
}

ca_publish() {
  r=$(jq -c --argjson c "$cov" '. + {coverage:$c, watermarkHeld:true}' <<<"$r") || return 1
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

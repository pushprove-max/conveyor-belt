# SPDX-License-Identifier: Apache-2.0
# Read-only pre-dispatch preview and prepared-scan reuse for Code Audits and Commit Patterns
# (sourced by lib/codeaudit.sh). Previews never mutate findings.json, patterns.json, continuations,
# watermarkSha, or lastCoverage; never queue or write action records; never create worktrees; and
# never invoke any model CLI.

ca_preview_store_digest() { # <file path>
  if [ ! -e "$1" ]; then
    printf 'missing'
    return 0
  fi
  [ -f "$1" ] || return 1
  p_sha256 < "$1"
}

# Digest the normalized exclusions and continuation that ca_handled() returns, so transitions that keep
# the same handled set (such as Filed -> Landed) do not invalidate a prepared Code Audit preview.
ca_preview_exclusions_digest() { # <ca_handled json>
  local norm
  norm=$(jq -ceS 'objects | {prior:(.prior // null), ids:(.ids // []), fingerprints:(.fingerprints // {})}' <<<"$1") || return 1
  printf '%s' "$norm" | p_sha256
}

ca_preview_heals_digest() { # <state dir>
  local st=$1 f h=''
  for f in selfheals.jsonl healsdropped.jsonl docsdrift.jsonl; do
    h+="$f:$(ca_preview_store_digest "$st/$f")"$'\n'
  done
  printf '%s' "$h" | p_sha256
}

ca_preview_since_digest() { # <sha> <since> <area> <diff>
  local sha=$1 since=$2 area=${3%/} diff=$4 cutoff args=() out
  [ -z "$diff" ] && [[ $since =~ ^[0-9]+d$ ]] || { printf ''; return 0; }
  cutoff=$(git -C "$MAIN" rev-parse --since="${since%d} days ago" 2>/dev/null) || return 1
  args=("$sha" "$cutoff")
  [ -z "$area" ] || args+=(-- ":(top,literal)$area")
  out=$(git -C "$MAIN" rev-list "${args[@]}" 2>/dev/null) || return 1
  printf '%s' "$out" | p_sha256
}

ca_preview_key() { # <meta json>
  jq -c '{
    kind, action, repo, commit, area, cli, model, effort,
    fallbacks: (.fallbacks // []), skeptic: (.skeptic // null),
    profile: (.profile // null), storeDigest,
    limits: (.limits // null),
    since: (.since // null), sinceDigest: (.sinceDigest // null),
    diffSpec: (.diffSpec // null), diffs: (.diffs // null), source: (.source // null),
    healsDigest: (.healsDigest // null)
  } + (if .action == "ssot-audit" then {pairBinding: (.pairBinding // null)} else {} end)' <<<"$1" | p_sha256
}

ca_preview_prune() { # <preview dir>
  local pdir=$1 old base
  [ -d "$pdir" ] || return 0
  while IFS= read -r old; do
    [ -n "$old" ] || continue
    base=${old%.json}
    rm -rf "$old" "$base.facts" "$base.exclude" "$base.exclude.fp" "$base.batches" \
      "$base.scan" "$base.profile" "$base.pages" "$base.shas" "$base.topics" "$base.known" "$base.landed" "$base.err"
  done < <(ls -1t "$pdir"/*.json 2>/dev/null | tail -n +21)
}

ca_preview_files_ok() { # <kind> <pdir> <pid>
  local kind=$1 pdir=$2 pid=$3 base=$2/$3
  if [ "$kind" = pattern-scan ]; then
    [ -f "$base.facts" ] && [ -f "$base.pages" ] && [ -f "$base.shas" ] \
      && [ -f "$base.topics" ] && [ -f "$base.known" ] || return 1
    if [ "$(jq -r '.diffSpec // ""' "$base.json" 2>/dev/null)" = "" ]; then
      [ -f "$base.landed" ] || return 1
    fi
    return 0
  fi
  [ -f "$base.facts" ] && [ -f "$base.exclude" ] && [ -f "$base.exclude.fp" ] || return 1
  local bf
  jq -e '(.batchFiles | type) == "array" and all(.batchFiles[]; type == "string" and test("^batch-[0-9]+\\.json$"))' "$base.facts" >/dev/null 2>&1 || return 1
  while IFS= read -r bf; do
    [ -f "$base.batches/$bf" ] || return 1
  done < <(jq -r '.batchFiles[]' "$base.facts" 2>/dev/null)
  return 0
}

ca_preview_find_valid() { # <pdir> <key> <kind>
  local pdir=$1 want=$2 kind=$3 f pid got
  [ -d "$pdir" ] || return 1
  while IFS= read -r f; do
    [ -f "$f" ] || continue
    pid=$(basename "$f" .json)
    [[ $pid =~ ^[0-9a-f]{12}$ ]] || continue
    got=$(jq -r '.key // empty' "$f" 2>/dev/null) || continue
    if [ "$got" = "$want" ] && ca_preview_files_ok "$kind" "$pdir" "$pid"; then
      printf '%s\n' "$pid"
      return 0
    fi
  done < <(ls -1t "$pdir"/*.json 2>/dev/null)
  return 1
}

ca_preview_estimate() { # <estimate input json>
  PYTHONPATH="$CODE${PYTHONPATH:+:$PYTHONPATH}" python3 -S -m pylib.snapshot.auditpreview estimate "$MAIN" "$TESTACTS" <<<"$1"
}

ca_preview_mismatch_why() { # <stored json> <expected json>
  jq -r --slurpfile exp <(printf '%s' "$2") '
    $exp[0] as $e |
    if .action != $e.action then "audit type changed"
    elif .repo != $e.repo then "project changed"
    elif .commit != $e.commit then "HEAD moved from \((.commit // "")[0:7]) to \((($e.commit) // "")[0:7])"
    elif (.area // null) != ($e.area // null) then "scope changed"
    elif (.sinceDigest // null) != ($e.sinceDigest // null) then "relative time window shifted"
    elif (.since // null) != ($e.since // null) or (.diffSpec // null) != ($e.diffSpec // null)
      or (.diffs // null) != ($e.diffs // null) or (.source // null) != ($e.source // null) then "scan range or source changed"
    elif .cli != $e.cli or .model != $e.model or .effort != $e.effort
      or (.fallbacks // []) != ($e.fallbacks // []) or (.skeptic // null) != ($e.skeptic // null) then "model or effort changed"
    elif (.profile // null) != ($e.profile // null) then "profile changed"
    elif .storeDigest != $e.storeDigest then "findings store changed"
    elif (.healsDigest // null) != ($e.healsDigest // null) then "self-heals list changed"
    elif (.limits // null) != ($e.limits // null) then "batch limits changed"
    elif .action == "ssot-audit" and (.pairBinding // null) != ($e.pairBinding // null) then "pair-endpoint binding format changed"
    else "preview inputs changed" end' <<<"$1" 2>/dev/null || printf 'preview inputs changed'
}

ca_preview_rm() { # <pdir> <pid>
  local base=$1/$2
  rm -rf "$base.json" "$base.facts" "$base.exclude" "$base.exclude.fp" "$base.batches" \
    "$base.scan" "$base.profile" "$base.pages" "$base.shas" "$base.topics" "$base.known" "$base.landed" "$base.err"
}

ca_preview_meta() { # <sha> <area> <cli> <model> <effort> <fb_json> <sk_json> <prof_json> <store_digest>
  jq -cn \
    --arg kind "codeaudit" --arg action "$CA_ACT" --arg repo "$REPO" --arg sha "$1" \
    --arg area "${2%/}" --arg cli "$3" --arg model "$4" --arg effort "$5" \
    --argjson fb "$6" --argjson sk "$7" --argjson prof "$8" --arg sd "$9" \
    --arg mg "${CA_MAX_GROUPS:-}" --arg mb "${CA_MAX_BYTES:-}" --arg mx "${CA_MAX_BATCHES:-}" \
    '{kind:$kind, action:$action, repo:$repo, commit:$sha, area:(if $area=="" then null else $area end),
      cli:$cli, model:$model, effort:$effort, fallbacks:$fb, skeptic:$sk,
      profile:(if $prof==null then null else $prof end), storeDigest:$sd,
      limits:{maxGroups:(if $mg=="" then null else ($mg|tonumber) end),
              maxBytes:(if $mb=="" then null else ($mb|tonumber) end),
              maxBatches:(if $mx=="" then null else ($mx|tonumber) end)}}
      + (if $action == "ssot-audit" then {pairBinding: 1} else {} end)'
}

ca_preview_emit() { # <stored json> <reused bool>
  local stored=$1 reused=$2 est est_in
  est_in=$(jq -c '{action, cli, model, effort, fallbacks, skeptic, batchCount: .coverage.batchCount}' <<<"$stored") || return 1
  est=$(ca_preview_estimate "$est_in") || return 1
  jq -c --argjson est "$est" --argjson reused "$reused" '. + {cost: $est, reused: $reused} | del(.key, .storeDigest, .healsDigest, .sinceDigest, .limits)' <<<"$stored"
}

ca_preview_prepare() { # <sha> <area> <cli> <model> <effort> <fb_json> <sk_json> <profile name>
  local sha=$1 area=$2 pcli=$3 pmodel=$4 peffort=$5 fb_json=$6 sk_json=$7 profile=$8
  local pdir=$TESTACTS/$CA_SUB/previews sd meta key pid reused=false base ex ids fps prior_result
  local args=() scan=(--repo "$MAIN" --sha "$sha" --project "$REPO") cov bcount direct_hv direct_n=0
  local ca_scope prof=null cp_reuse=false cp_pairs=0 exp_pairs=0 rem_pairs=0 rem_groups=0 rem_batches=0
  ca_scope=$(ca_scope_key "$REPO" "$CA_ACT" "$sha" "$area") || return 1
  if ! ex=$(ca_handled); then
    echo "conveyor: the $CA_LABEL findings store $TESTACTS/$CA_STORE does not read; no preview prepared" >&2
    return 1
  fi
  if ! sd=$(ca_preview_exclusions_digest "$ex"); then
    echo "conveyor: the $CA_LABEL findings store $TESTACTS/$CA_STORE could not be read; no preview prepared" >&2
    return 1
  fi
  if [ -n "$profile" ]; then
    mkdir -p "$pdir" || { echo "conveyor: the preview folder $pdir could not be made" >&2; return 1; }
    prof_tmp=$pdir/.prof.$$
    prof=$(ca_profile "$profile" "$sha" "$prof_tmp") || { rm -f "$prof_tmp"; echo "conveyor: the profile could not be prepared; no preview prepared" >&2; return 1; }
  fi
  meta=$(ca_preview_meta "$sha" "$area" "$pcli" "$pmodel" "$peffort" "$fb_json" "$sk_json" "$prof" "$sd") || { rm -f "${prof_tmp:-}"; return 1; }
  key=$(ca_preview_key "$meta") || { rm -f "${prof_tmp:-}"; return 1; }
  if pid=$(ca_preview_find_valid "$pdir" "$key" codeaudit); then
    rm -f "${prof_tmp:-}"
    local cached
    cached=$(cat "$pdir/$pid.json") || return 1
    ca_preview_emit "$cached" true
    return $?
  fi
  mkdir -p "$pdir" || { rm -f "${prof_tmp:-}"; echo "conveyor: the preview folder $pdir could not be made" >&2; return 1; }
  ca_preview_prune "$pdir"
  pid=$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')
  base=$pdir/$pid
  if ! prior_result=$(jq -c .prior <<<"$ex") || ! ids=$(jq -c .ids <<<"$ex") || ! fps=$(jq -c .fingerprints <<<"$ex") \
     || ! taput "$base.exclude" "$ids" || ! taput "$base.exclude.fp" "$fps"; then
    rm -f "${prof_tmp:-}"; ca_preview_rm "$pdir" "$pid"
    echo "conveyor: the preview exclude lists could not be written" >&2
    return 1
  fi
  [ -z "${area%/}" ] || scan+=(--area "${area%/}")
  if [ "${CA_PROFILE:-false}" = true ]; then
    if ! python3 "$CODE/tools/perfaudit_scan.py" "${scan[@]}" > "$base.scan" 2> "$base.err" < /dev/null; then
      echo "conveyor: the $CA_LABEL pre-scanner failed: $(head -c 300 "$base.err" 2>/dev/null)" >&2
      rm -f "${prof_tmp:-}"; ca_preview_rm "$pdir" "$pid"
      return 1
    fi
    args=(--scanned "$base.scan")
    if [ -n "$profile" ] && [ "$(jq -r '.used // false' <<<"$prof")" = true ] && [ -f "${prof_tmp:-}" ]; then
      mv -f "$prof_tmp" "$base.profile" || { rm -f "$prof_tmp"; ca_preview_rm "$pdir" "$pid"; return 1; }
      args+=(--profile "$base.profile" "$(clock)")
    else
      rm -f "${prof_tmp:-}"
    fi
  else
    rm -f "${prof_tmp:-}"
  fi
  args+=("${scan[@]}" --out "$base.facts" --exclude-file "$base.exclude" --exclude-fingerprints "$base.exclude.fp" --batches-dir "$base.batches")
  [ -z "${CA_MAX_GROUPS:-}" ] || args+=(--max-groups "$CA_MAX_GROUPS")
  [ -z "${CA_MAX_BYTES:-}" ] || args+=(--max-bytes "$CA_MAX_BYTES")
  [ -z "${CA_MAX_BATCHES:-}" ] || args+=(--max-batches "$CA_MAX_BATCHES")
  if ! ca_run_tool "${args[@]}" >/dev/null 2> "$base.err" < /dev/null; then
    echo "conveyor: the $CA_LABEL pre-scanner failed: $(head -c 300 "$base.err" 2>/dev/null)" >&2
    ca_preview_rm "$pdir" "$pid"
    return 1
  fi
  rm -f "$base.scan" "$base.profile" "$base.err"
  if ! cov=$(ca_cov "$base.facts"); then
    ca_preview_rm "$pdir" "$pid"
    echo "conveyor: the $CA_LABEL pre-scanner failed: its result does not read" >&2
    return 1
  fi
  if ! jq -e '(.batchFiles | type) == "array" and all(.batchFiles[]; type == "string" and test("^batch-[0-9]+\\.json$"))' "$base.facts" >/dev/null 2>&1; then
    ca_preview_rm "$pdir" "$pid"
    echo "conveyor: the $CA_LABEL batch manifest could not be read" >&2
    return 1
  fi
  bcount=$(jq -r '.batchFiles | length' "$base.facts")
  direct_hv=$(ca_direct "$base.facts")
  direct_n=$(jq -r '.findings | length' <<<"$direct_hv" 2>/dev/null) || direct_n=0
  exp_pairs=$(jq -r '.expectedPairs // 0' "$base.facts")
  rem_pairs=$exp_pairs
  rem_groups=$(jq -r '.includedGroups // 0' "$base.facts")
  rem_batches=$bcount
  if [ "$prior_result" != null ]; then
    local opts digest prog done_ids bf pending
    opts=$(jq -ce '[.cli,.model,.effort,.fallbacks,.profile]' <<<"$meta") || opts='[]'
    if { [ "$CA_SUB" != ssot ] || jq -e '.pairBinding == 1' <<<"$prior_result" >/dev/null 2>&1; } \
       && digest=$(jq -cer --argjson opt "$opts" 'select((.requiredGroups | type) == "array" and (.evidenceDigest | type) == "string") | [.evidenceDigest, $opt] | tojson' "$base.facts" 2>/dev/null) \
       && jq -e --arg d "$digest" '(.digest == $d) and (.scanId | test("^[0-9a-f]{12}$"))
         and (.result | [.findings,.cards,.skipped] | all(type == "array"))
         and (.result | ([.findings[].pairId] | sort) == ([.cards[].pairId] | sort)
           and all(.findings[]; .pairId | type=="string")
           and all(.skipped[]; .pairId == null or (.fingerprint | test("^[0-9a-f]{64}$"))))' <<<"$prior_result" >/dev/null 2>&1 \
       && prog=$(jq -ce --slurpfile p <(printf '%s' "$prior_result") --slurpfile held "$base.exclude" '
         INDEX(($p[0].result.findings[], ($p[0].result.skipped[] | select(.fingerprint))); .pairId) as $done
         | INDEX($held[0][]; .) as $excluded
         | [.requiredGroups[] | map(select($excluded[.] == null))] as $groups
         | ($groups | add // [] | unique) as $pairs
         | ($pairs | map(select($done[.] != null)) | length) as $reviewed
         | ($groups | map(select(all(.[]; $done[.] != null))) | length) as $complete
         | {
             resumed: $reviewed,
             remainingPairs: (($pairs | length) - $reviewed),
             remainingGroups: (.candidateGroupsTotal - .handledGroups - $complete),
             doneIds: ($done | keys)
           }' "$base.facts" 2>/dev/null); then
      cp_reuse=true
      cp_pairs=$(jq -r '.resumed' <<<"$prog")
      rem_pairs=$(jq -r '.remainingPairs' <<<"$prog")
      rem_groups=$(jq -r '.remainingGroups' <<<"$prog")
      done_ids=$(jq -c '.doneIds' <<<"$prog")
      if [ "$done_ids" != '[]' ]; then
        rem_batches=0
        while IFS= read -r bf; do
          pending=$(jq -c --slurpfile done <(printf '%s' "$done_ids") --slurpfile held "$base.exclude" \
            "$CA_DOSSIERPIDS"' - $held[0] - $done[0]' "$base.batches/$bf" 2>/dev/null) || pending='[null]'
          [ "$pending" = '[]' ] || rem_batches=$((rem_batches + 1))
        done < <(jq -r '.batchFiles[]' "$base.facts")
      fi
    fi
  fi
  local stored
  stored=$(jq -cn \
    --argjson meta "$meta" --arg key "$key" --arg pid "$pid" --arg t "$(clock)" --arg label "$CA_LABEL" \
    --argjson cov "$cov" --argjson bcount "$bcount" --argjson remb "$rem_batches" --argjson direct "$direct_n" \
    --argjson exp "$exp_pairs" --argjson remp "$rem_pairs" --argjson remg "$rem_groups" \
    --argjson cp_reuse "$cp_reuse" --argjson cp_pairs "$cp_pairs" \
    '$meta + {
      previewId: $pid, key: $key, label: $label, preparedAt: $t,
      coverage: ($cov + {
        batchCount: $remb,
        packedBatchCount: $bcount,
        expectedPairs: $exp,
        remainingCandidates: $remp,
        remainingGroups: $remg,
        directFindings: $direct,
        checkpointReusable: $cp_reuse,
        resumedDecisions: $cp_pairs
      })
    }') || { ca_preview_rm "$pdir" "$pid"; return 1; }
  taput "$base.json" "$stored" || { ca_preview_rm "$pdir" "$pid"; return 1; }
  ca_preview_emit "$stored" false
}

ca_preview_claim() { # <pid> <sha> <area> <cli> <model> <effort> <fb_json> <sk_json> <prof_json>
  local pid=$1 sha=$2 area=$3 pcli=$4 pmodel=$5 peffort=$6 fb_json=$7 sk_json=$8 prof_json=$9
  local pdir=$TESTACTS/$CA_SUB/previews ca_scope ex sd meta key stored why
  [[ $pid =~ ^[0-9a-f]{12}$ ]] || { echo "conveyor: invalid preview id \"$pid\"; no session started" >&2; return 2; }
  [ -f "$pdir/$pid.json" ] || { echo "conveyor: preview $pid is missing or expired; prepare a new preview" >&2; return 2; }
  ca_scope=$(ca_scope_key "$REPO" "$CA_ACT" "$sha" "$area") || return 1
  if ! ex=$(ca_handled) || ! sd=$(ca_preview_exclusions_digest "$ex"); then
    echo "conveyor: the $CA_LABEL findings store $TESTACTS/$CA_STORE could not be read; no session started" >&2
    return 1
  fi
  meta=$(ca_preview_meta "$sha" "$area" "$pcli" "$pmodel" "$peffort" "$fb_json" "$sk_json" "$prof_json" "$sd") || return 1
  key=$(ca_preview_key "$meta") || return 1
  stored=$(cat "$pdir/$pid.json") || { echo "conveyor: preview $pid could not be read; prepare a new preview" >&2; return 2; }
  if [ "$(jq -r '.key // empty' <<<"$stored")" != "$key" ]; then
    why=$(ca_preview_mismatch_why "$stored" "$meta")
    echo "conveyor: preview $pid is stale ($why); prepare a new preview" >&2
    return 2
  fi
  if ! ca_preview_files_ok codeaudit "$pdir" "$pid"; then
    echo "conveyor: preview $pid is stale (preview files missing); prepare a new preview" >&2
    return 2
  fi
  return 0
}

# Validate and copy a prepared Code Audit preview under $CA_LOCK after ca_land() has run (ca_scope set by ca_begin()).
# Sets caller's prior_result from the same locked snapshot and ca_preview_why when returning 1.
# Returns 1 if stale/missing, 2 on lock error, 3 if store unreadable.
ca_preview_use() { # <pid> <record json> <facts out> <exfile out> <bdir out>
  local pid=$1 r=$2 facts_out=$3 ex_out=$4 bdir_out=$5
  local pdir=$TESTACTS/$CA_SUB/previews base=$TESTACTS/$CA_SUB/previews/$1
  local sha area pcli pmodel peffort fb_json sk_json prof_json ex sd meta key stored prior lock rc=0
  ca_preview_why=''
  [[ $pid =~ ^[0-9a-f]{12}$ ]] && [ -f "$base.json" ] || return 1
  jqget "$r" commit sha area area cli pcli model pmodel effort peffort || return 1
  [ "$area" = null ] && area=''
  fb_json=$(jq -c '.fallbacks // []' <<<"$r") || return 1
  sk_json=$(jq -c '.skeptic // null' <<<"$r") || return 1
  prof_json=$(jq -c '.profile // null' <<<"$r") || return 1
  # Hold $CA_LOCK across exclusion read, digest check, copy, and prior_result capture.
  if ! { exec {lock}>>"$TESTACTS/$CA_LOCK"; } 2>/dev/null; then
    return 2
  fi
  if ! flock "$lock"; then
    exec {lock}>&-
    return 2
  fi
  if ! ex=$(ca_handled); then
    rc=3
  elif ! sd=$(ca_preview_exclusions_digest "$ex") \
    || ! meta=$(ca_preview_meta "$sha" "$area" "$pcli" "$pmodel" "$peffort" "$fb_json" "$sk_json" "$prof_json" "$sd") \
    || ! key=$(ca_preview_key "$meta") \
    || ! stored=$(cat "$base.json"); then
    ca_preview_why='preview could not be read'
    rc=1
  elif [ "$(jq -r '.key // empty' <<<"$stored")" != "$key" ]; then
    ca_preview_why=$(ca_preview_mismatch_why "$stored" "$meta")
    rc=1
  elif ! ca_preview_files_ok codeaudit "$pdir" "$pid"; then
    ca_preview_why='preview files missing'
    rc=1
  elif ! prior=$(jq -c '.prior // null' <<<"$ex"); then
    rc=3
  else
    rm -rf "$bdir_out"
    if cp -f "$base.exclude" "$ex_out" && cp -f "$base.exclude.fp" "$ex_out.fp" \
      && cp -f "$base.facts" "$facts_out" && cp -R "$base.batches" "$bdir_out"; then
      prior_result=$prior
      ca_preview_rm "$pdir" "$pid"
    else
      ca_preview_why='preview files could not be copied'
      rc=1
    fi
  fi
  exec {lock}>&-
  return "$rc"
}

ca_preview_pattern_meta() { # <sha> <since> <area> <diff> <diffs> <src> <cli> <model> <effort> <storeDigest> <healsDigest> <sinceDigest>
  jq -cn \
    --arg kind "pattern-scan" --arg action "pattern-scan" --arg repo "$REPO" \
    --arg sha "$1" --arg since "$2" --arg area "${3%/}" --arg diff "$4" \
    --arg diffs "$5" --arg src "$6" --arg cli "$7" --arg model "$8" --arg effort "$9" \
    --arg sd "${10}" --arg hd "${11}" --arg snd "${12:-}" \
    'def opt: if . == "" then null else . end;
     {kind:$kind, action:$action, repo:$repo, commit:$sha,
      since:($since|opt), sinceDigest:($snd|opt), area:($area|opt), diffSpec:($diff|opt),
      diffs:$diffs, source:$src, cli:$cli, model:$model, effort:$effort,
      fallbacks:[], skeptic:null, profile:null,
      storeDigest:$sd, healsDigest:$hd, limits:null}'
}

ca_preview_pattern() { # <sha> <since> <area> <diff> <diffs> <src> <cli> <model> <effort>
  local sha=$1 since=$2 area=$3 diff=$4 diffs=$5 src=$6 pcli=$7 pmodel=$8 peffort=$9
  local pdir=$TESTACTS/patterns/previews sd hd snd meta key pid base out total scanned bug_c sh_open rng head_sha stored
  if ! sd=$(ca_preview_store_digest "$TESTACTS/$PSSTORE"); then
    echo "conveyor: the patterns store does not read; no preview prepared" >&2
    return 1
  fi
  hd=$(ca_preview_heals_digest "${STATE%/*}") || hd='missing'
  snd=$(ca_preview_since_digest "$sha" "$since" "$area" "$diff") || { echo "conveyor: the scan range could not be resolved; no preview prepared" >&2; return 1; }
  meta=$(ca_preview_pattern_meta "$sha" "$since" "$area" "$diff" "$diffs" "$src" "$pcli" "$pmodel" "$peffort" "$sd" "$hd" "$snd") || return 1
  key=$(ca_preview_key "$meta") || return 1
  if pid=$(ca_preview_find_valid "$pdir" "$key" pattern-scan); then
    local cached
    cached=$(cat "$pdir/$pid.json") || return 1
    ca_preview_emit "$cached" true
    return $?
  fi
  mkdir -p "$pdir" || { echo "conveyor: the preview folder $pdir could not be made" >&2; return 1; }
  ca_preview_prune "$pdir"
  pid=$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')
  base=$pdir/$pid
  if ! out=$(ps_prepare_dossier "$base" "$sha" "$since" "$area" "$diff" "$diffs" "$src" 2>&1); then
    echo "conveyor: the Commit Patterns preview failed: ${out:0:300}" >&2
    ca_preview_rm "$pdir" "$pid"
    return 1
  fi
  total=$(wc -l < "$base.pages" | tr -d ' ')
  scanned=$(jq -r '.scannedCommits // 0' "$base.facts")
  bug_c=$(jq -r '.bugCommits // null' "$base.facts")
  sh_open=$(jq -r '.selfHeals.openCount // null' "$base.facts")
  rng=$(jq -r '.range // ""' "$base.facts")
  head_sha=$(jq -r '.headSha // ""' "$base.facts")
  stored=$(jq -cn \
    --argjson meta "$meta" --arg key "$key" --arg pid "$pid" --arg t "$(clock)" \
    --argjson total "$total" --argjson scanned "$scanned" --argjson bug_c "$bug_c" \
    --argjson sh_open "$sh_open" --arg rng "$rng" --arg hsha "$head_sha" \
    '$meta + {
      previewId: $pid, key: $key, label: "Commit Patterns", preparedAt: $t,
      coverage: {
        range: $rng,
        headSha: (if $hsha == "" then null else $hsha end),
        scannedCommits: $scanned,
        bugCommits: $bug_c,
        selfHealsOpen: $sh_open,
        batchCount: $total,
        totalWindows: $total
      }
    }') || { ca_preview_rm "$pdir" "$pid"; return 1; }
  taput "$base.json" "$stored" || { ca_preview_rm "$pdir" "$pid"; return 1; }
  ca_preview_emit "$stored" false
}

ca_preview_pattern_claim() { # <pid> <sha> <since> <area> <diff> <diffs> <src> <cli> <model> <effort>
  local pid=$1 sha=$2 since=$3 area=$4 diff=$5 diffs=$6 src=$7 pcli=$8 pmodel=$9 peffort=${10}
  local pdir=$TESTACTS/patterns/previews sd hd snd meta key stored why
  [[ $pid =~ ^[0-9a-f]{12}$ ]] || { echo "conveyor: invalid preview id \"$pid\"; no session started" >&2; return 2; }
  [ -f "$pdir/$pid.json" ] || { echo "conveyor: preview $pid is missing or expired; prepare a new preview" >&2; return 2; }
  sd=$(ca_preview_store_digest "$TESTACTS/$PSSTORE") || { echo "conveyor: the patterns store does not read; no session started" >&2; return 1; }
  hd=$(ca_preview_heals_digest "${STATE%/*}") || hd='missing'
  snd=$(ca_preview_since_digest "$sha" "$since" "$area" "$diff") || { echo "conveyor: the scan range could not be resolved; no session started" >&2; return 1; }
  meta=$(ca_preview_pattern_meta "$sha" "$since" "$area" "$diff" "$diffs" "$src" "$pcli" "$pmodel" "$peffort" "$sd" "$hd" "$snd") || return 1
  key=$(ca_preview_key "$meta") || return 1
  stored=$(cat "$pdir/$pid.json") || { echo "conveyor: preview $pid could not be read; prepare a new preview" >&2; return 2; }
  if [ "$(jq -r '.key // empty' <<<"$stored")" != "$key" ]; then
    why=$(ca_preview_mismatch_why "$stored" "$meta")
    echo "conveyor: preview $pid is stale ($why); prepare a new preview" >&2
    return 2
  fi
  if ! ca_preview_files_ok pattern-scan "$pdir" "$pid"; then
    echo "conveyor: preview $pid is stale (preview files missing); prepare a new preview" >&2
    return 2
  fi
  return 0
}

ca_preview_pattern_use() { # <pid> <record json> <file prefix>
  local pid=$1 r=$2 f=$3 pdir=$TESTACTS/patterns/previews base=$TESTACTS/patterns/previews/$1
  local sha since area diff diffs src pcli pmodel peffort sd hd snd meta key stored
  [[ $pid =~ ^[0-9a-f]{12}$ ]] && [ -f "$base.json" ] || return 1
  jqget "$r" commit sha since since area area diffSpec diff diffs diffs source src cli pcli model pmodel effort peffort || return 1
  [ "$since" = null ] && since=''
  [ "$area" = null ] && area=''
  [ "$diff" = null ] && diff=''
  sd=$(ca_preview_store_digest "$TESTACTS/$PSSTORE") || return 1
  hd=$(ca_preview_heals_digest "${STATE%/*}") || hd='missing'
  snd=$(ca_preview_since_digest "$sha" "$since" "$area" "$diff") || return 1
  meta=$(ca_preview_pattern_meta "$sha" "$since" "$area" "$diff" "$diffs" "$src" "$pcli" "$pmodel" "$peffort" "$sd" "$hd" "$snd") || return 1
  key=$(ca_preview_key "$meta") || return 1
  stored=$(cat "$base.json") || return 1
  [ "$(jq -r '.key // empty' <<<"$stored")" = "$key" ] || return 1
  ca_preview_files_ok pattern-scan "$pdir" "$pid" || return 1
  cp -f "$base.facts" "$f.facts" && cp -f "$base.pages" "$f.pages" && cp -f "$base.shas" "$f.shas" \
    && cp -f "$base.topics" "$f.topics" && cp -f "$base.known" "$f.known" || return 1
  if [ -z "$diff" ]; then
    cp -f "$base.landed" "$f.landed" || return 1
  fi
  ca_preview_rm "$pdir" "$pid"
  return 0
}

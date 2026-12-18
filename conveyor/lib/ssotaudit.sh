# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh testaction ssot-audit [--area <path>] [--model <cli>:<model>:<effort>]` (docs/commands.md): one bounded
# read-only session that judges deterministic SSOT drift candidates from tools/ssotaudit.py. Queued and started by
# taqueue() (lib/testaction.sh) with stop semantics matching suite-plan and pattern-scan (`testaction ssot-audit stop
# <id>`). The background runner (ssotrun()) writes its PID first so the pre-scanner never holds the queue lock, skips
# the model call at 0 actionable candidates, enforces pinned-SHA byte-for-byte quote, non-overlap, production-file,
# issueform() and psprivate() gates (ssotparse()), and persists findings under $TESTACTS/ssot/ (never top-level
# $TESTACTS/*.json). Lifecycle commands: `ssot-audit file <id>`, `ssot-audit dismiss <pairId> --why <reason>`,
# `ssot-audit restore <pairId>`, and `ssot-audit verify [<pairId>]`. Unreviewed findings are never injected into card
# build prompts.
. "${BASH_SOURCE[0]%/*}/issueform.sh" || return 1   # issueform(): required Done-when check on every proposed card
. "${BASH_SOURCE[0]%/*}/patternscan.sh" || return 1 # psprivate(), pscardok(), psland(): privacy check, per-card lock, landing sync

SSOTSUB=ssot
SSOTSTORE=ssot/findings.json
SSOTLOCK=ssot/findings.lock
SSOTPAIRRX='^(duplicate-helper|diverged-contract|wrapper-bypass):[0-9a-f]{16}$'
SSOTHELD='IN("Dismissed", "Filed", "Landed", "Verified")'
SSOTDOSSIERPIDS='[objects | .candidates | arrays // [] | .[] | objects | .pairIds | arrays // [] | .[] | strings] | unique'
SSOTSTOREOK='if length == 1 then .[0] else null end | objects | select(.findings | type == "array") | select(.findings | all(.[]; type == "object" and (.pairId | type) == "string"))'
SSOTEMPTY='{"version": 1, "watermarkSha": null, "lastScanId": null, "lastScanAt": null, "lastCoverage": null, "findings": []}'
SSOTASK="You judge deterministic SSOT drift candidates for this project at the pinned commit below. Read the repository as you need. Change nothing: do not write or edit a file, do not file an issue, do not change any state. Skip intentional parallels, false positives, and any pairId already dismissed, filed, landed, or verified. For each genuine SSOT finding that touches at least one production file, output one FINDING block and one CARD block.

FINDING: <pairId from dossier>
KIND: <Helper | Fact | State contract | Wrapper | UI primitive>
CONDITION: <Diverged | Bypass | Exact copy>
FIX: <CONSOLIDATE | EXTRACT>[, LINT-GUARD]
SUMMARY: <one-line summary>
CANONICAL: <path>:<startLine>-<endLine> | <symbol>
CANONICAL QUOTE:
<exact lines startLine..endLine from canonical file at the pinned commit, unmodified>
END QUOTE
COPY: <path>:<startLine>-<endLine> | <symbol>
COPY QUOTE:
<exact lines startLine..endLine from copy file at the pinned commit, unmodified>
END QUOTE
END FINDING

CARD: <one-line title>
FOR: <pairId>
<issue body with ## Cause, ## Design, and ## Done when section with at least one bullet>
END CARD

Canonical and copy spans must not overlap, and both quotes must match the pinned commit byte-for-byte. Name no person, email address, link, handle, or home path."

# `conveyor.sh testaction ssot-audit [--area <path>] [--model <cli>:<model>:<effort>]`: validates flags, pins $BRANCH
# commit SHA, queues the action record, and asks taask() to start or queue it.
ssotaudit() { # [--area <path>] [--model <cli>:<model>:<effort>]
  local cli model effort area='' spec='' seen=' ' sha id usage
  usage='usage: conveyor.sh testaction ssot-audit [--area <path>] [--model <cli>:<model>:<effort>]'
  while [ $# -gt 0 ]; do
    [ $# -ge 2 ] && [[ $1 =~ ^--(area|model)$ ]] || { echo "$usage" >&2; return 2; }
    [[ $seen != *" $1 "* ]] || { echo "conveyor: $1 is given twice; no session started" >&2; return 2; }
    [ -n "$2" ] || { echo "conveyor: $1 has no value; no session started" >&2; return 2; }
    seen+="$1 "
    case $1 in --area) area=$2 ;; *) spec=$2 ;; esac
    shift 2
  done
  sha=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null) && [ -n "$sha" ] \
    || { echo "conveyor: $BRANCH has no commit; no session started" >&2; return 2; }
  [ -z "$area" ] || { [[ $area != /* && $area != -* && /$area/ != */../* && /$area/ != */./* && $area != *[$'\n\t']* ]] && git -C "$MAIN" cat-file -e "$sha:${area%/}" 2>/dev/null; } \
    || { echo "conveyor: --area \"$area\" is not a path of $BRANCH; no session started" >&2; return 2; }
  if [ -n "$spec" ]; then tamodel "SSOT audit" "$CLINAMES" "$spec" || return; else taseat || return; fi
  id=$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')
  mkdir -p "$TESTACTS" || { echo "conveyor: the test actions' folder could not be made; no session started" >&2; return 1; }
  taput "$TESTACTS/$id.json" "$(jq -cn --arg id "$id" --arg p "$REPO" --arg t "$(clock)" --arg c "$cli" --arg m "$model" --arg e "$effort" --argjson l "$TESTACTION_TIMEOUT" \
    --argjson q "${EPOCHREALTIME/[.,]/}" --arg h "$sha" --arg a "${area%/}" \
    '{id: $id, action: "ssot-audit", file: null, project: $p, commit: $h, start: $t, end: null, state: "queued", asked: $q, cli: $c, model: $m, effort: $e,
      limit: $l, verdict: null, area: (if $a == "" then null else $a end), findings: null, cards: null, skipped: null, coverage: null, modelSkipped: null, watermarkHeld: null}')" \
    || { echo "conveyor: the record of the test action could not be written; no session started" >&2; return 1; }
  taask "$id"
}

# Extract coverage summary from a dossier or batch manifest file written by tools/ssotaudit.py.
ssotcov() { # <facts file>
  jq -ce 'objects | {scannedFiles, skipped, candidateGroupsTotal, handledGroups: (.handledGroups // 0), includedGroups, truncated, truncationReason}
    + (if (.batchCount | type) == "number" then {batchCount} else {} end)' "$1" 2>/dev/null
}

# Finalize an ssot-audit record when ssotrun() or ssotwaves() completes or stops.
ssotfinish() { # <record> <file prefix> <state> <why or null> <extra json>
  local w=null
  [ "$4" = null ] || w=$(jq -cn --arg r "$4" '$r[0:600]')
  taput "$2.json" "$(jq -c --arg t "$(clock)" --arg s "$3" --argjson w "$w" --slurpfile hv <(printf '%s' "$5") \
    '$hv[0] as $hv | . + {end: $t, state: $s, verdict: null} + $hv + (if $w == null then {} else {reason: $w} end) | del(.pid)' <<<"$1")"
}

# Build the bounded judge prompt from the filtered dossier and any held pairIds present in it.
ssotprompt() { # <sha> <area or null> <held map json> <filtered dossier json>
  local held
  held=$(jq -r --argjson g "$3" "$SSOTDOSSIERPIDS"' | map(select($g[.] != null) | "\(.) (\($g[.]))") | join(", ")' <<<"$4" 2>/dev/null) || held=''
  printf '%s\n\nPinned commit: %s\nProject: %s\n' "$SSOTASK" "$1" "$REPO"
  [ "$2" = null ] || printf 'Area: %s\n' "$2"
  [ -z "$held" ] || printf 'Already handled pairIds (do not propose): %s\n' "$held"
  printf '\nThe candidate dossier:\n%s\n' "$4"
}

# Merge one wave's parsed findings, cards, and skipped items into the running multi-wave result, deduplicating by
# pairId across waves. Reads both payloads via --slurpfile so large multi-wave runs never hit argv limits.
ssotmerge() { # <merged json> <wave json> <wave number>
  jq -cn --slurpfile m <(printf '%s' "$1") --slurpfile w <(printf '%s' "$2") --argjson b "$3" '
    $m[0] as $acc | $w[0] as $cur
    | ($acc.findings | map({key: .pairId, value: true}) | from_entries) as $seen
    | [$cur.findings[] | select($seen[.pairId] == null)] as $newf
    | [$cur.findings[] | select($seen[.pairId] != null) | {line: 0, why: "FINDING \(.pairId) duplicated an earlier wave (wave \($b))"}] as $dups
    | ($newf | map({key: .pairId, value: true}) | from_entries) as $keep
    | [$cur.cards[] | select($keep[.pairId])] as $newc
    | {findings: ($acc.findings + $newf), cards: ($acc.cards + $newc), skipped: ($acc.skipped + $cur.skipped + $dups)}'
}

# Run multi-wave SSOT judge sessions sequentially in one read-only worktree under one run ID, updating batch/batches
# progress on $f.json before each wave, checking stop/timeout between waves, gating each wave against its own batch
# dossier, merging and sequentially numbering cards 1..M, and persisting once via ssotstore() only when all waves finish.
ssotwaves() { # <the record> <worktree> <coverage json> <batches dir> <batch file>...
  local r=$1 wt=$2 cov=$3 bdir=$4; shift 4
  local id sha area cli model effort f lim=$TESTACTION_TIMEOUT acct t0=$EPOCHSECONDS state='done' why=null rc=0 rem i=0 bcount=$#
  local bf bpath pids gone p wtxt wev wres merged='{"findings":[],"cards":[],"skipped":[]}' hv='{}' me=$BASHPID ssotwh=true
  jqget "$r" id id commit sha area area cli cli model model effort effort || { tadrop "$wt"; return 1; }
  f=$TESTACTS/$id
  acct=$(ctlacct "$(ctl 2>/dev/null)"); [ "$cli" != claude ] || claudedyn
  for bf in "$@"; do
    i=$((i + 1))
    if [ -n "$stopped" ]; then state=stopped; break; fi
    rem=$((lim - (EPOCHSECONDS - t0)))
    if [ "$rem" -le 0 ]; then state="timed out"; break; fi
    r=$(jq -c --argjson b "$i" --argjson n "$bcount" '. + {batch: $b, batches: $n}' <<<"$r")
    taput "$f.json" "$(jq -c --argjson p "$me" '. + {pid: $p}' <<<"$r")" \
      || { state=failed; why="the record of the SSOT audit could not be updated for wave $i/$bcount"; break; }
    bpath=$bdir/$bf wtxt=$bdir/wave-$i.txt wev=$bdir/wave-$i.events
    pids=$(jq -c "$SSOTDOSSIERPIDS" "$bpath" 2>/dev/null) || pids='[]'
    gone=$(ssotgone "$pids" 2>/dev/null) || gone='{}'
    p=$(ssotprompt "$sha" "$area" "$gone" "$(cat "$bpath")")
    : > "$wtxt"; : > "$wev"
    { [ "$i" -eq 1 ] || printf '\n'; printf -- '--- SSOT audit wave %d/%d ---\n' "$i" "$bcount"; } >> "$f.txt"
    tasess "$cli" "$model" "$effort" "$acct" "$wt" "$p" "$f.txt" "$wev" "$f.err" "$rem" "$wtxt"
    [ ! -s "$wev" ] || cat "$wev" >> "$f.events"
    if [ -n "$stopped" ]; then state=stopped; break
    elif [ "$rc" = 124 ] || { [ "$rc" = 137 ] && [ $((EPOCHSECONDS - t0)) -ge "$lim" ]; }; then state="timed out"; break
    elif [ "$rc" != 0 ]; then
      state=failed; why="wave $i/$bcount exit $rc: $(tail -n 5 "$f.err" 2>/dev/null)"; break
    fi
    if ! wres=$(ssotparse "$wtxt" "$r" "$bpath"); then
      if [ -n "$stopped" ]; then state=stopped; break; fi
      state=failed; why="the text of SSOT audit wave $i/$bcount could not be read"; break
    fi
    if [ -n "$stopped" ]; then state=stopped; break; fi
    merged=$(ssotmerge "$merged" "$wres" "$i") \
      || { state=failed; why="the results of SSOT audit wave $i/$bcount could not be merged"; break; }
  done
  hv=$(jq -cn --argjson cov "$cov" '{findings: [], cards: [], skipped: [], coverage: $cov, modelSkipped: false, watermarkHeld: true}')
  if [ "$state" = 'done' ] && [ -z "$stopped" ]; then
    merged=$(jq -c '.cards |= (to_entries | map(.value + {n: (.key + 1)}))' <<<"$merged")
    ssotstore "$r" "$merged" "$cov"; rc=$?
    if [ "$rc" = 3 ] || [ -n "$stopped" ]; then
      state=stopped
    elif [ "$rc" != 0 ]; then
      state=failed; why="the findings of the SSOT audit could not be kept in $TESTACTS/$SSOTSTORE"
    else
      hv=$(jq -cn --slurpfile m <(printf '%s' "$merged") --argjson cov "$cov" --argjson wh "$ssotwh" '$m[0] + {coverage: $cov, modelSkipped: false, watermarkHeld: $wh}')
    fi
  else
    [ -z "$stopped" ] || state=stopped
  fi
  ssotfinish "$r" "$f" "$state" "$why" "$hv"
  tadrop "$wt"
  taqueue
}

# Background runner launched by tastart() off TALOCK. Writes PID first so taqueue() releases the queue lock, excludes
# handled pairs before running ssotaudit.py into bounded batch dossiers, skips model execution with 0 spend when no
# actionable candidates remain, delegates 1-batch runs to tarun(), and runs multi-batch waves via ssotwaves().
ssotrun() { # <the record> <worktree>
  local r=$1 wt=$2 id sha area tc f sdir bdir exfile sp='' rc=0 stopped='' out cov ex bfiles=() bcount=0 bf pids gone p hv me=$BASHPID ssotwh=false
  trap 'stopped=1' TERM
  jqget "$r" id id commit sha area area cli tc || return 1
  f=$TESTACTS/$id sdir=$TESTACTS/$SSOTSUB bdir=$sdir/$id.batches exfile=$sdir/$id.exclude
  taput "$f.json" "$(jq -c --argjson p "$me" '. + {pid: $p}' <<<"$r")" || return 1
  : > "$f.txt"
  mkdir -p "$sdir" || { ssotfinish "$r" "$f" failed "the SSOT folder $sdir could not be made" '{}'; taqueue; return 0; }
  ssotland
  ex=$(ssothandled) \
    || { ssotfinish "$r" "$f" failed "the SSOT findings store $TESTACTS/$SSOTSTORE does not read. Fix or remove that file, then run conveyor.sh testaction ssot-audit again" '{}'; taqueue; return 0; }
  taput "$exfile" "$ex" \
    || { rm -f "$exfile"; ssotfinish "$r" "$f" failed "the SSOT exclude list $exfile could not be written" '{}'; taqueue; return 0; }
  local args=(--repo "$MAIN" --sha "$sha" --project "$REPO" --out "$sdir/$id.facts" --exclude-file "$exfile" --batches-dir "$bdir")
  [ "$area" = null ] || args+=(--area "$area")
  [ -z "${SSOT_MAX_GROUPS:-}" ] || args+=(--max-groups "$SSOT_MAX_GROUPS")
  [ -z "${SSOT_MAX_BYTES:-}" ] || args+=(--max-bytes "$SSOT_MAX_BYTES")
  [ -z "${SSOT_MAX_BATCHES:-}" ] || args+=(--max-batches "$SSOT_MAX_BATCHES")
  python3 "$CODE/tools/ssotaudit.py" "${args[@]}" > "$f.scan.err" 2>&1 < /dev/null & sp=$!
  [ -n "$stopped" ] || { wait "$sp"; rc=$?; }
  if [ -n "$stopped" ]; then
    trap '' TERM; taend "$sp"; wait "$sp" 2>/dev/null; rm -f "$f.scan.err" "$exfile"; rm -rf "$bdir"
    ssotfinish "$r" "$f" stopped null '{}'; taqueue; return 0
  fi
  out=$(cat "$f.scan.err" 2>/dev/null); rm -f "$f.scan.err" "$exfile"
  if [ "$rc" != 0 ] || ! cov=$(ssotcov "$sdir/$id.facts"); then
    rm -rf "$bdir"
    ssotfinish "$r" "$f" failed "the SSOT pre-scanner failed: ${out:0:300}" '{}'; taqueue; return 0
  fi
  if ! jq -e '(.batchFiles | type) == "array" and all(.batchFiles[]; type == "string" and test("^batch-[0-9]+\\.json$"))' "$sdir/$id.facts" > /dev/null 2>&1; then
    rm -rf "$bdir"
    ssotfinish "$r" "$f" failed "the SSOT batch manifest could not be read" '{}'; taqueue; return 0
  fi
  mapfile -t bfiles < <(jq -r '.batchFiles[]' "$sdir/$id.facts")
  bcount=${#bfiles[@]}
  if [ "$bcount" = 0 ]; then
    printf 'No open SSOT drift candidates found at %s (0 model calls).\n' "${sha:0:12}" > "$f.txt"
    ssotstore "$r" '{"findings": [], "cards": [], "skipped": []}' "$cov"; rc=$?
    if [ "$rc" = 3 ] || [ -n "$stopped" ]; then
      ssotfinish "$r" "$f" stopped null '{}'
    elif [ "$rc" != 0 ]; then
      ssotfinish "$r" "$f" failed "the SSOT findings store $TESTACTS/$SSOTSTORE could not be written" '{}'
    else
      hv=$(jq -cn --argjson cov "$cov" --argjson wh "$ssotwh" '{findings: [], cards: [], skipped: [], coverage: $cov, modelSkipped: true, watermarkHeld: $wh}')
      ssotfinish "$r" "$f" "done" null "$hv"
    fi
    taqueue; return 0
  fi
  out=$(git -C "$MAIN" worktree add -q --detach "$wt" "$sha" 2>&1 < /dev/null && { [ "$tc" != antigravity ] || agyready "$wt" readonly; } && chmod -R a-w "$wt" 2>&1) \
    || { tadrop "$wt"; ssotfinish "$r" "$f" failed "the copy of $BRANCH the session reads could not be made: ${out:0:300}" '{}'; taqueue; return 0; }
  if [ -n "$stopped" ]; then
    tadrop "$wt"; ssotfinish "$r" "$f" stopped null '{}'; taqueue; return 0
  fi
  if [ "$bcount" = 1 ]; then
    bf=$bdir/${bfiles[0]}
    pids=$(jq -c "$SSOTDOSSIERPIDS" "$bf" 2>/dev/null) || pids='[]'
    gone=$(ssotgone "$pids" 2>/dev/null) || gone='{}'
    p=$(ssotprompt "$sha" "$area" "$gone" "$(cat "$bf")")
    tarun "$r" "$wt" "$p"
    return
  fi
  ssotwaves "$r" "$wt" "$cov" "$bdir" "${bfiles[@]}"
}

# JSON array of all handled pairIds (Dismissed, Filed, Landed or Verified) in $TESTACTS/ssot/findings.json
# (`[]` when no store exists). Fails on unreadable store.
ssothandled() {
  [ -e "$TESTACTS/$SSOTSTORE" ] || { echo '[]'; return 0; }
  jq -cse "$SSOTSTOREOK"' | [.findings[] | select(.status | '"$SSOTHELD"') | .pairId] | unique' "$TESTACTS/$SSOTSTORE" 2>/dev/null
}

# Held statuses ({<pairId>: <status>}) for the given pairIds JSON array (Dismissed, Filed, Landed or Verified) from
# $TESTACTS/ssot/findings.json ({} when no store exists). Scoping to active pairIds keeps prompts and argv bounded.
# Fails on unreadable store.
ssotgone() { # <pairIds json array>
  [ -e "$TESTACTS/$SSOTSTORE" ] || { echo '{}'; return 0; }
  jq -cse --argjson ids "$1" "$SSOTSTOREOK"' | ($ids | arrays // [] | map(strings | {key: ., value: true}) | from_entries) as $want
    | [.findings[] | select($want[.pairId] and (.status | '"$SSOTHELD"'))
      | {key: .pairId, value: .status}] | from_entries' "$TESTACTS/$SSOTSTORE" 2>/dev/null
}

# Resolve the single dossier file for run <id>: batch-01.json for a 1-batch manifest, else <id>.facts.
ssotdossier() { # <id>
  local facts=$TESTACTS/$SSOTSUB/$1.facts bf
  bf=$(jq -r 'if (.batchFiles | type) == "array" and (.batchFiles | length) == 1 then .batchFiles[0] | strings else empty end' "$facts" 2>/dev/null)
  if [[ -n $bf && $bf =~ ^batch-[0-9]+\.json$ ]]; then
    printf '%s\n' "$TESTACTS/$SSOTSUB/$1.batches/$bf"
  else
    printf '%s\n' "$facts"
  fi
}

# Run pinned-SHA quote, non-overlap, production-file, issueform() and psprivate() gates on judge output <text file>.
ssotparse() { # <text file> <the record> [<dossier file>]
  local id sha dossier pids gone dis raw bad='{}' n ln pid title body sum why st
  id=$(jq -r '.id | strings' <<<"$2") && [[ $id =~ ^[0-9a-f]{12}$ ]] || return 1
  sha=$(jq -r '.commit | strings' <<<"$2") && [[ $sha =~ ^[0-9a-f]{40,64}$ ]] || return 1
  dossier=${3:-$(ssotdossier "$id")}
  pids=$(jq -c "$SSOTDOSSIERPIDS" "$dossier" 2>/dev/null) || pids='[]'
  gone=$(ssotgone "$pids" 2>/dev/null) || gone='{}'
  dis=$(jq -r 'to_entries | map(select(.value == "Dismissed") | .key) | join(",")' <<<"$gone" 2>/dev/null) || dis=''
  raw=$(python3 "$CODE/tools/ssotaudit.py" --check-judge --repo "$MAIN" --sha "$sha" --dossier "$dossier" --text "$1" --dismissed "$dis" 2>/dev/null) || return 1
  while IFS=$'\t' read -r n ln pid title body sum; do
    pid=$(jq -r . <<<"$pid") title=$(jq -r . <<<"$title") body=$(jq -r . <<<"$body") sum=$(jq -r . <<<"$sum")
    st=$(jq -r --arg p "$pid" '.[$p] // empty' <<<"$gone")
    if [ -n "$st" ]; then
      why="FINDING $pid is already $st"
    elif ! why=$(issueform "$body"); then
      [ "$why" = "$ISSUEFORM_WHY" ] && why="CARD $n has no ## Done when section with an item" || why="CARD $n: ${why#Not run: }"
    else
      why=$(psprivate "$title" "$body"$'\n'"$sum"); [ -n "$why" ] || continue; why="CARD $n $why"
    fi
    bad=$(jq -c --arg p "$pid" --argjson l "$ln" --arg w "$why" '.[$p] = {line: $l, why: $w}' <<<"$bad")
  done < <(jq -r '.findings as $fs | .cards[] | .pairId as $p | (first($fs[] | select(.pairId == $p) | .summary) // "") as $s
    | "\(.n)\t\(.line)\t\(.pairId | tojson)\t\(.title | tojson)\t\(.body | tojson)\t\($s | tojson)"' <<<"$raw")
  jq -c --argjson bad "$bad" '
    .skipped += [.cards[] | $bad[.pairId] // empty]
    | .cards |= (map(select($bad[.pairId] == null)) | map(del(.line)))
    | .findings |= (map(select($bad[.pairId] == null)) | map(del(.line)))
    | .skipped |= sort_by(.line)' <<<"$raw"
}

# End hook called by tarun() in tarun()'s own shell (so TERM stop trap is observed before persisting to store).
ssotend() { # <text file> <the record> <state>
  local id hv ok=1 cov=null rc ssotwh=false
  local none='{"findings": [], "cards": [], "skipped": [], "coverage": null, "modelSkipped": false, "watermarkHeld": true}'
  id=$(jq -r '.id | strings' <<<"$2" 2>/dev/null) || id=''
  [ -z "$id" ] || cov=$(ssotcov "$TESTACTS/$SSOTSUB/$id.facts") || cov=null
  hv=$(ssotparse "$1" "$2") || ok=''
  [ -z "${stopped:-}" ] || { if [ -n "$ok" ]; then jq -c --argjson cov "$cov" '. + {coverage: $cov, modelSkipped: false, watermarkHeld: true}' <<<"$hv"; else echo "$none"; fi; return 3; }
  if [ -z "$ok" ]; then
    [ "$3" = "done" ] || { echo "$none"; return 0; }
    echo "the text of the SSOT audit could not be read"; return 1
  fi
  if [ "$3" = "done" ]; then
    ssotstore "$2" "$hv" "$cov"; rc=$?
    [ "$rc" != 3 ] || { jq -c --argjson cov "$cov" '. + {coverage: $cov, modelSkipped: false, watermarkHeld: true}' <<<"$hv"; return 3; }
    [ "$rc" = 0 ] || { echo "the findings of the SSOT audit could not be kept in $TESTACTS/$SSOTSTORE"; return 1; }
  else
    ssotwh=true
  fi
  jq -c --argjson cov "$cov" --argjson wh "$ssotwh" '. + {coverage: $cov, modelSkipped: false, watermarkHeld: $wh}' <<<"$hv"
}

# Persist verified findings into $TESTACTS/ssot/findings.json under $TESTACTS/ssot/findings.lock. Holds watermarkSha on
# truncated runs and --area runs. Never auto-closes omitted findings and never overwrites non-Open lifecycle states.
# Sets caller's ssotwh to true when watermarkSha was held, false when advanced. Returns 3 if stopped before write.
ssotstore() { # <the record> <proposals json> <coverage json>
  local id sha area trunc old adv='' now lock f=$TESTACTS/$SSOTSTORE cur new rc=1
  ssotwh=true
  id=$(jq -r '.id | strings' <<<"$1") && sha=$(jq -r '.commit | strings' <<<"$1") || return 1
  area=$(jq -r '.area | strings' <<<"$1" 2>/dev/null) || area=''
  trunc=$(jq -r '.truncated == true' <<<"${3:-null}" 2>/dev/null) || trunc=true
  now=$(clock)
  mkdir -p "$TESTACTS/$SSOTSUB" || return 1
  { exec {lock}>>"$TESTACTS/$SSOTLOCK"; } 2>/dev/null && flock "$lock" || return 1
  if [ ! -e "$f" ]; then cur=$SSOTEMPTY
  else cur=$(jq -cse "$SSOTSTOREOK" "$f" 2>/dev/null) || cur=''; fi
  if [ -n "$cur" ]; then
    old=$(jq -r '.watermarkSha | strings' <<<"$cur")
    if [ -z "$area" ] && [ "$trunc" != true ] && [[ $sha =~ ^[0-9a-f]{40,64}$ ]] && git -C "$MAIN" cat-file -e "$sha^{commit}" 2>/dev/null; then
      if [ -z "$old" ] || ! git -C "$MAIN" cat-file -e "$old^{commit}" 2>/dev/null || git -C "$MAIN" merge-base --is-ancestor "$old" "$sha" 2>/dev/null; then
        adv=$sha ssotwh=false
      fi
    fi
    if new=$(jq -c --slurpfile p <(printf '%s' "$2") --arg id "$id" --arg sha "$sha" --arg t "$now" --arg w "$adv" --arg a "$area" --argjson cov "${3:-null}" '
      $p[0] as $prop
      | .lastScanId = $id | .lastScanAt = $t | .lastCoverage = $cov
      | (if $w != "" then .watermarkSha = $w else . end)
      | ($prop.cards | map({key: .pairId, value: {title, body}}) | from_entries) as $cs
      | reduce ($prop.findings | arrays // [])[] as $n (.;
          ($n + {area: (if $a == "" then null else $a end), scanId: $id, scanSha: $sha, card: ($cs[$n.pairId] // null), writtenAt: $t}) as $base
          | (.findings | map(.pairId) | index($n.pairId)) as $i
          | if $i == null then
              .findings += [$base + {status: "Open", dismissReason: null, dismissedAt: null, restoredAt: null,
                filedIssue: null, filedIssues: [], landedSha: null, landedAt: null,
                verifiedSha: null, verifiedAt: null, verifyReason: null}]
            elif .findings[$i].status == "Open" then
              .findings[$i] |= (. + $base)
            else . end)' <<<"$cur"); then
      if [ -n "${stopped:-}" ]; then rc=3
      elif taput "$f" "$new"; then rc=0; fi
    fi
  fi
  exec {lock}>&-
  return "$rc"
}

# Stop check for `testaction ssot-audit stop <id>`: refuses any action other than ssot-audit.
ssotstopok() { # <id>
  [[ $1 =~ ^[0-9a-f]{12}$ ]] && [ "$(jq -r 'objects | .action' "$TESTACTS/$1.json" 2>/dev/null)" = ssot-audit ] \
    || { echo "conveyor: there is no SSOT audit $1; nothing stopped" >&2; return 2; }
}

# Pre-filing hold check for `ssot-audit file` (called by spfile()): refuses cards whose pairId is Dismissed, Filed,
# Landed or Verified.
ssotheld() { # <cards json>
  local pids g
  pids=$(jq -c '[.[] | (.pairId | tostring)] | unique' <<<"$1" 2>/dev/null) || return 1
  g=$(ssotgone "$pids") && [ -n "$g" ] || return 1
  jq -r --argjson g "$g" '[.[] | (.pairId | tostring) as $p | $g[$p] as $s | select($s != null)
    | if $s == "Dismissed" then "card \(.n) is for finding \($p), which the owner dismissed"
      else "card \(.n) is for finding \($p), which is already \($s)" end] | join("; ")' <<<"$1"
}

# Per-card lock + hold check during `ssot-audit file` (delegates to pscardok() in lib/patternscan.sh).
ssotcardok() { pscardok "$1" "$2" "$SSOTSTORE" "$SSOTLOCK" ssotheld; }

# Mark finding <pairId> as Filed in $TESTACTS/ssot/findings.json (under pslockfd when called from spfile()).
ssotmark() { # <scan id> <pairId> filed <ref>
  local f=$TESTACTS/$SSOTSTORE lock='' cur new p=null rc=1
  mkdir -p "$TESTACTS/$SSOTSUB" 2>/dev/null || return 1
  p=$(jq -c --arg p "$2" '(.area | if type == "string" then . else null end) as $a | (.commit | strings // null) as $s | (.id | strings // null) as $id
    | (.cards | arrays // [] | map({key: .pairId, value: {title, body}}) | from_entries) as $cs
    | first(.findings | arrays | .[] | objects | select(.pairId == $p) | . + {area: $a, scanId: $id, scanSha: $s, card: ($cs[$p] // null)}) // null' "$TESTACTS/$1.json" 2>/dev/null) && [ -n "$p" ] || p=null
  [ -n "${pslockfd:-}" ] || { { exec {lock}>>"$TESTACTS/$SSOTLOCK"; } 2>/dev/null && flock "$lock"; } || return 1
  if [ ! -e "$f" ]; then cur=$SSOTEMPTY; else cur=$(jq -cse "$SSOTSTOREOK" "$f" 2>/dev/null) || cur=''; fi
  if [ -n "$cur" ] && new=$(jq -ce --arg p "$2" --arg v "$4" --argjson rec "$p" --arg t "$(clock)" '
    any(.findings[]; .pairId == $p) as $had
    | if $had then . elif $rec == null then null
      else .findings += [$rec + {status: "Open", writtenAt: $t, dismissReason: null, dismissedAt: null, restoredAt: null,
        filedIssue: null, filedIssues: [], landedSha: null, landedAt: null, verifiedSha: null, verifiedAt: null, verifyReason: null}] end
    | objects | .findings |= map(if .pairId != $p then . else
        (if $v | test("^#[0-9]+$") then $v[1:] | tonumber else $v end) as $r
        | (if .status | IN("Landed", "Dismissed", "Verified") then . else .status = "Filed" end)
        | .filedIssues = reduce (((.filedIssues | arrays) // [])[], (.filedIssue | values), $r) as $x ([]; if any(.[]; . == $x) then . else . + [$x] end)
        | .filedIssue = $r end)' <<<"$cur"); then
    taput "$f" "$new" && rc=0
  fi
  [ -z "$lock" ] || exec {lock}>&-
  return "$rc"
}

# `conveyor.sh ssot-audit file <id> [--cards <n>[,<n>...]] [--edit <n> <title> <body>]...`: reuses spfile().
# shellcheck disable=SC2034 # spact: read by spfile() in lib/suiteplan.sh
ssotfile() { local spact=ssot-audit; spfile "$@"; }

# `conveyor.sh ssot-audit dismiss <pairId> --why <reason>`: transitions Open/Still present/Could not verify -> Dismissed.
ssotdismiss() { # dismiss <pairId> --why <reason>
  local f=$TESTACTS/$SSOTSTORE lock cur new status
  [ $# = 4 ] && [ "$1" = dismiss ] && [ "$3" = --why ] && [[ $2 =~ $SSOTPAIRRX && $4 =~ [^[:space:]] && $4 != *[$'\n\r']* ]] \
    || { echo "usage: conveyor.sh ssot-audit dismiss <pair id> --why <reason>" >&2; return 2; }
  [ -e "$f" ] || { echo "conveyor: there is no SSOT finding $2; nothing dismissed" >&2; return 2; }
  { exec {lock}>>"$TESTACTS/$SSOTLOCK"; } 2>/dev/null && flock "$lock" || { echo "conveyor: $f could not be locked; nothing dismissed" >&2; return 1; }
  cur=$(jq -cse "$SSOTSTOREOK" "$f" 2>/dev/null) || { exec {lock}>&-; echo "conveyor: $f does not read; nothing dismissed" >&2; return 1; }
  status=$(jq -r --arg p "$2" 'first(.findings[] | select(.pairId == $p) | .status) // empty' <<<"$cur")
  if [ -z "$status" ]; then
    exec {lock}>&-; echo "conveyor: there is no SSOT finding $2; nothing dismissed" >&2; return 2
  elif [[ $status == Filed || $status == Landed || $status == Verified ]]; then
    exec {lock}>&-; echo "conveyor: SSOT finding $2 is $status and cannot be dismissed" >&2; return 2
  fi
  new=$(jq -c --arg p "$2" --arg r "$4" --arg t "$(clock)" \
    '.findings |= map(if .pairId != $p then . else .status = "Dismissed" | .dismissReason = $r | .dismissedAt = $t end)' <<<"$cur") \
    && taput "$f" "$new" || { exec {lock}>&-; echo "conveyor: $f could not be written; nothing dismissed" >&2; return 1; }
  exec {lock}>&-
  echo "Finding $2: dismissed"
}

# `conveyor.sh ssot-audit restore <pairId>`: transitions Dismissed -> Open.
ssotrestore() { # restore <pairId>
  local f=$TESTACTS/$SSOTSTORE lock cur new status
  [ $# = 2 ] && [ "$1" = restore ] && [[ $2 =~ $SSOTPAIRRX ]] \
    || { echo "usage: conveyor.sh ssot-audit restore <pair id>" >&2; return 2; }
  [ -e "$f" ] || { echo "conveyor: there is no SSOT finding $2; nothing restored" >&2; return 2; }
  { exec {lock}>>"$TESTACTS/$SSOTLOCK"; } 2>/dev/null && flock "$lock" || { echo "conveyor: $f could not be locked; nothing restored" >&2; return 1; }
  cur=$(jq -cse "$SSOTSTOREOK" "$f" 2>/dev/null) || { exec {lock}>&-; echo "conveyor: $f does not read; nothing restored" >&2; return 1; }
  status=$(jq -r --arg p "$2" 'first(.findings[] | select(.pairId == $p) | .status) // empty' <<<"$cur")
  if [ -z "$status" ]; then
    exec {lock}>&-; echo "conveyor: there is no SSOT finding $2; nothing restored" >&2; return 2
  elif [ "$status" != Dismissed ]; then
    exec {lock}>&-; echo "conveyor: SSOT finding $2 is $status, not Dismissed; nothing restored" >&2; return 2
  fi
  new=$(jq -c --arg p "$2" --arg t "$(clock)" \
    '.findings |= map(if .pairId != $p then . else .status = "Open" | .dismissReason = null | .dismissedAt = null | .restoredAt = $t end)' <<<"$cur") \
    && taput "$f" "$new" || { exec {lock}>&-; echo "conveyor: $f could not be written; nothing restored" >&2; return 1; }
  exec {lock}>&-
  echo "Finding $2: restored"
}

# Advance Filed findings whose card/issue landed on $BRANCH to Landed (delegates to psland() in lib/patternscan.sh).
ssotland() { psland "$SSOTSTORE" "$SSOTLOCK" "$SSOTSTOREOK" findings Filed Landed '.landedAt = ($x.time // null)'; }

# Verify one landed finding at <head> and update $TESTACTS/ssot/findings.json under lock.
ssotverifyone() { # <finding json> <head sha>
  local f=$TESTACTS/$SSOTSTORE pid lsha area cpath kpath res st why lock cur new args=()
  jqget "$1" pairId pid landedSha lsha area area || return 1
  cpath=$(jq -r '.canonical.path // ""' <<<"$1") kpath=$(jq -r '.copy.path // ""' <<<"$1")
  if [ -z "$2" ] || [[ ! $lsha =~ ^[0-9a-f]{40,64}$ ]] || ! git -C "$MAIN" merge-base --is-ancestor "$lsha" "$2" 2>/dev/null; then
    st='Could not verify' why="landed commit is not on $BRANCH"
  else
    args=(--verify-finding "$pid" --repo "$MAIN" --sha "$2" --project "$REPO" --canonical-path "$cpath" --copy-path "$kpath")
    [ "$area" = null ] || args+=(--area "$area")
    [ -z "${SSOT_MAX_GROUPS:-}" ] || args+=(--max-groups "$SSOT_MAX_GROUPS")
    [ -z "${SSOT_MAX_BYTES:-}" ] || args+=(--max-bytes "$SSOT_MAX_BYTES")
    if res=$(python3 "$CODE/tools/ssotaudit.py" "${args[@]}" 2>/dev/null) \
      && st=$(jq -er '.status | select(IN("Verified", "Still present", "Could not verify"))' <<<"$res" 2>/dev/null); then
      why=$(jq -r '.reason // ""' <<<"$res")
    else
      st='Could not verify' why="verification scanner failed"
    fi
  fi
  { exec {lock}>>"$TESTACTS/$SSOTLOCK"; } 2>/dev/null && flock "$lock" || return 1
  cur=$(jq -cse "$SSOTSTOREOK" "$f" 2>/dev/null) \
    && new=$(jq -c --arg p "$pid" --arg s "$st" --arg h "$2" --arg t "$(clock)" --arg w "$why" \
      '.findings |= map(if .pairId == $p and (.status | IN("Landed", "Verified", "Still present", "Could not verify"))
        then .status = $s | .verifiedSha = (if $h == "" then null else $h end) | .verifiedAt = $t | .verifyReason = $w else . end)' <<<"$cur") \
    && taput "$f" "$new" || { exec {lock}>&-; return 1; }
  exec {lock}>&-
  echo "$pid: $st ($why)"
}

# `conveyor.sh ssot-audit verify [<pairId>]`: explicit post-landing verification (Landed -> Verified | Still present | Could not verify).
ssotverify() { # verify [<pairId>]
  local f=$TESTACTS/$SSOTSTORE target='' cur head items=() item rc=0
  if [ $# = 1 ] && [ "$1" = verify ]; then :
  elif [ $# = 2 ] && [ "$1" = verify ] && [[ $2 =~ $SSOTPAIRRX ]]; then target=$2
  else echo "usage: conveyor.sh ssot-audit verify [<pair id>]" >&2; return 2; fi
  [ -e "$f" ] || { [ -z "$target" ] && { echo "No landed SSOT findings to verify."; return 0; }; echo "conveyor: there is no SSOT finding $target; nothing verified" >&2; return 2; }
  ssotland
  cur=$(jq -cse "$SSOTSTOREOK" "$f" 2>/dev/null) || { echo "conveyor: $f does not read; nothing verified" >&2; return 1; }
  if [ -n "$target" ]; then
    item=$(jq -c --arg p "$target" 'first(.findings[] | select(.pairId == $p)) // empty' <<<"$cur")
    [ -n "$item" ] || { echo "conveyor: there is no SSOT finding $target; nothing verified" >&2; return 2; }
    jq -e '.status | IN("Landed", "Verified", "Still present", "Could not verify")' <<<"$item" > /dev/null \
      || { echo "conveyor: SSOT finding $target is $(jq -r .status <<<"$item"), not Landed; nothing verified" >&2; return 2; }
    items=("$item")
  else
    mapfile -t items < <(jq -c '.findings[] | select(.status == "Landed")' <<<"$cur")
    [ ${#items[@]} -gt 0 ] || { echo "No landed SSOT findings to verify."; return 0; }
  fi
  head=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null) || head=''
  for item in "${items[@]}"; do
    ssotverifyone "$item" "$head" || rc=1
  done
  return "$rc"
}

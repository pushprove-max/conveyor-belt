# SPDX-License-Identifier: Apache-2.0
# Missing deletedAt on older records means active.
planvisibility() {
  jq -er 'if .deletedAt == null then "active" else "trash" end' "$PLANS/$1/plan.json"
}
# <id>: whether a Board member, who is no admin, may read the plan. One started from a Local Markdown issue has adminOnly
# (planstart(), kept by plancopysave()), as only an admin may read that issue. A mark that cannot be read, or is not
# false, means no, with no word: the Board answers as for a plan that does not exist (plan_dir_script(), dashboard_server_plans.py).
# planstart() marks each plan it gives an issueTarget, true or false, so there a missing mark means no too. A plan with
# neither is of a GitHub issue, of no issue, or from before. The record must be exactly one object: of a stream of them,
# `jq -e` alone answers for the last.
planmember() {
  jq -es 'length == 1 and (.[0] | type == "object" and (if has("adminOnly") then .adminOnly == false else has("issueTarget") | not end))' \
    "$PLANS/$1/plan.json" > /dev/null 2>&1
}
# Under both locks, only restore and purge may change a plan in Trash.
planvisible() {
  local state
  state=$(planvisibility "$1") || return 1
  if [[ $2 = planrestore || $2 = planpurge ]]; then
    [ "$state" = trash ] || plandie "Plan $1 is already active."
  else
    [ "$state" = active ] || plandie "Plan $1 is in Trash. Restore it first."
  fi
}
# Read the same batch as the preview, before heldform adds its footer and replaces dependencies.
planreaddraft() (
  local d=$PLANS/$1 a=$PLANS/$1/artifacts/decision b
  if [ -f "$d/filing/batch.json" ]; then
    a=$d/filing/plan
    b=$(jq -c '{plan: .plan.name, mockup: .mockup.name, issues: [.issues[] | {title, body}]}' "$d/filing/batch.json") || exit 1
    b=$(pfbatch <(printf '%s\n' "$b")) || b=''
  elif [ -f "$a/batch" ] && [ ! -L "$a/batch" ]; then
    b=$(pfbatch "$a/batch") || b=''
  fi
  [ -n "${b:-}" ] || { plandie "No readable draft. Run plan draft $1."; exit 2; }
  local source=/dev/null
  if jq -e '.plan == "plan"' <<<"$b" >/dev/null; then
    source=$a/plan
    [ -f "$source" ] && [ ! -L "$source" ] || { plandie "No saved plan Markdown. Run plan draft $1."; exit 2; }
  fi
  jq -c --slurpfile record "$d/plan.json" --rawfile md "$source" \
    '{rev: $record[0].planRev, markdown: (if .plan == "plan" then $md else null end), issues, mockup}' <<<"$b"
)
planrestore() { planat "$1" "$2" plantrash "$1" null; }
planpurge() {
  planat "$1" "$2" planidle "$1" && rm -rf "${PLANS:?}/${1:?}"
}
planarchive() {
  local at=null
  [ "$2" != archive ] || at='$now'
  planidle "$1" && plansave "$1" ".archivedAt = $at"
}
# <id> <dollars>: set planusd on an idle plan. Caller holds index.lock and the plan's lock (planlocked() + planat()).
planbudget() {
  [[ $2 =~ ^(0|[1-9][0-9]{0,5})(\.[0-9]{1,6})?$ ]] && jq -en --argjson c "$2" '$c > 0' > /dev/null \
    || { plandie "plan budget dollars must be a positive number up to 999999.999999, not $2; nothing changed"; return; }
  planidle "$1" && plansave "$1" '. + {planusd: $u}' --argjson u "$2"
}
planidle() {
  local id=$1 filing
  filing=$(planfiling "$id") || return 1
  if ! jq -e --argjson filing "$filing" '.state != "running" and ($filing == null or $filing.state == "done")' "$PLANS/$id/plan.json" >/dev/null || [ -n "$(prvrunning "$id")" ]; then
    plandie "Wait for the run or review to end and finish any filing before you change this plan."
    return
  fi
}
plantrash() {
  planidle "$1" && plansave "$1" ".deletedAt = $2"
}
# <out file> <worktree prefix>: bounded live activity {phase, reads, recent} (at most 15 short strings, <=80 chars each)
# read strictly read-only from runs/<n>.out for start, chat and draft runs through pylib.planreads (the same project
# read counter mockup runs use). Ignores symlinks and tool outputs, strips the worktree prefix, and redacts secrets.
planactivity() {
  local o=$1 wt=${2:-}
  if [ ! -f "$o" ] || [ -L "$o" ] || [ ! -s "$o" ]; then
    echo '{"phase":"starting","reads":0,"recent":[]}'
    return 0
  fi
  [ -d "${CODE:-}" ] || CODE=$HERE
  PYTHONPATH="$CODE" python3 -S -c "$PYMOD" pylib.planreads --activity "$o" "$wt" 2>/dev/null \
    || echo '{"phase":"starting","reads":0,"recent":[]}'
}
# <id> <round> <seats json> <judge seat> <judge cli> <judge model> <judge effort> <round costs>: aggregate active review seat
# sidecars (reviews/<n>/seats/<k>.live.json, with seats/<judge>.out fallback for activity when no judge sidecar exists
# and planuse() on seats/<judge>.out for Judge spend) into {lastOutputAt, usd, activity}. Excludes seats already
# settled in spend.jsonl so finished seats never affect live activity or spend.
planreviewlive() {
  local id=$1 n=$2 rseats=$3 jseat=$4 jcli=$5 jmodel=$6 jeffort=$7
  local sdir=$PLANS/$1/reviews/$2/seats ledger=$8 inactive entries='[]' f item has_judge=false jo wt='' jact jmt juse u inflight=null
  inactive=$(jq -c '.settled // {}' <<<"$ledger") || return 1
  for f in "$sdir"/*.live.json; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    item=$(jq -ces 'select(length == 1) | .[0] | objects |
      select((.seat | type == "number" and . == floor and . >= 1)
        and (.role | type == "string" and IN("reviewer", "judge"))
        and (.phase | type == "string" and IN("starting", "reading", "thinking", "writing"))
        and (.reads | type == "number" and . >= 0 and . == floor)
        and (.recent | type == "array" and length <= 15 and all(.[]; type == "string" and length <= 80))
        and (.lastOutputAt | . == null or (type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")))
        and (.usage | . == null or type == "object")
        and (.cli | . == null or type == "string")
        and (.model | . == null or type == "string")
        and (.effort | . == null or type == "string")) |
      {seat, role, cli, model, effort, phase, reads, recent, lastOutputAt, usage}' "$f" 2>/dev/null) || continue
    [ -n "$item" ] || continue
    entries=$(jq -c --argjson x "$item" '. + [$x]' <<<"$entries") || return 1
  done
  entries=$(jq -c --argjson inactive "$inactive" '[.[] | select($inactive[(.seat | tostring)] != true)]' <<<"$entries") || return 1
  if [ -n "$jseat" ] && [ "$jseat" != null ] && jq -en --argjson inactive "$inactive" --arg k "$jseat" '$inactive[$k] != true' >/dev/null; then
    has_judge=$(jq -r --argjson k "$jseat" 'any(.[]; .seat == $k)' <<<"$entries") || return 1
    jo=$sdir/$jseat.out
    if [ -f "$jo" ] && [ ! -L "$jo" ] && [ -s "$jo" ]; then
      juse=null
      if u=$(planuse "$jcli" "$jmodel" "$jeffort" "$jo") && [ -n "$u" ]; then juse=$u; fi
      if [ "$has_judge" = true ]; then
        entries=$(jq -c --argjson k "$jseat" --argjson u "$juse" \
          'map(if .seat == $k then . + {stepLine: $u} else . end)' <<<"$entries") || return 1
      else
        [ -z "${CARDS:-}" ] || wt=$CARDS/plans/$id.review$n
        jact=$(planactivity "$jo" "$wt")
        jmt=$(p_mtimes "$jo") || jmt=null
        entries=$(jq -c --argjson k "$jseat" --arg c "$jcli" --arg m "$jmodel" --arg e "$jeffort" \
          --argjson a "$jact" --argjson mt "${jmt%% *}" --argjson u "$juse" \
          '. + [{seat: $k, role: "judge", cli: $c, model: $m, effort: $e, phase: $a.phase, reads: $a.reads, recent: $a.recent,
                  lastOutputAt: ($mt | if . then todate else null end), usage: null, stepLine: $u}]' <<<"$entries") || return 1
      fi
    fi
  fi
  local steps now
  now=$(clock)
  steps=$(jq -c --arg now "$now" \
    '[.[] | if .stepLine != null and ((.stepLine.usage | type) == "object") then .stepLine
       elif (.usage | type) == "object" and (.model | type == "string" and . != "") then
         {step: "plan", model, cli: (.cli // ""), time: (.lastOutputAt // $now), usage}
       else empty end]' <<<"$entries") || return 1
  if [ "$steps" != '[]' ]; then
    inflight=$(printf '%s' "$steps" | stepsusd) || inflight=null
    [ -n "$inflight" ] || inflight=null
  fi
  jq -c --argjson rseats "$rseats" --argjson ledger "$ledger" --argjson inflight "$inflight" '
    def phase_rank: {starting: 0, reading: 1, thinking: 2, writing: 3}[.] // 0;
    def tag($s):
      if $s.role == "judge" then "judge"
      else (first($rseats[]? | select(.seat == $s.seat) | .lens | strings | select(. != "")) // "seat \($s.seat)") end;
    def clip80: if length > 80 then .[0:79] + "…" else . end;
    def merge_recent($lists):
      ($lists | map(length) | max // 0) as $mx |
      [range(0; $mx) as $d | $lists[] | select(length > $d) | .[length - 1 - $d]] | .[0:15] | reverse;
    sort_by(.seat) |
    {
      lastOutputAt: ([.[] | select(.lastOutputAt | type == "string" and . != "") | .lastOutputAt] | max // null),
      usd: (if $ledger.paid == null and $inflight == null then null
            else ((($ledger.paid // 0) + ($inflight // 0)) * 10000 | round) / 10000 end),
      activity: (if length == 0 then {phase: "starting", reads: 0, recent: []}
                 elif length == 1 then {phase: .[0].phase, reads: .[0].reads, recent: .[0].recent}
                 else {
                   phase: (map(.phase) | max_by(phase_rank) // "starting"),
                   reads: (map(.reads) | add),
                   recent: merge_recent(map(. as $s | tag($s) as $t | .recent | map("[\($t)] \(.)" | clip80)))
                 } end)
    }' <<<"$entries"
}
# Read the runner from the same plan and round that planlist returns. A dead runner still needs a stop or retry.
planlive() {
  local r pid ps n kind cli model effort seat rseats o mt u alive=false usd=null preview='{}' activity='null' rev
  r=$(jq -cs 'if .[5].state == "running" then .[5] |
      {run: .round, kind: "review", startedAt: .created, pid, pstart, seats: (.seats // [])} + (([.seats[]? | select(.role == "judge")][0] // {}) | {cli, model, effort, seat})
    elif .[0].state == "running" then .[0] |
      {run, kind, startedAt, pid, pstart, cli, model, effort}
    else empty end') || return 1
  [ -n "$r" ] || { echo '{}'; return 0; }
  jqget "$r" pid pid pstart ps run n kind kind cli cli model model effort effort seat seat || return 1
  p_alive "$pid" "$ps" && alive=true
  if [ "$kind" = review ]; then
    rseats=$(jq -c '.seats // []' <<<"$r") || return 1
    local ledger
    ledger=$(jq -c --arg p "$1" --arg n "$n" '.reviews[$p][$n]' <<<"$2") || return 1
    rev=$(planreviewlive "$1" "$n" "$rseats" "$seat" "$cli" "$model" "$effort" "$ledger") || return 1
    jq -c --argjson alive "$alive" --argjson rev "$rev" \
      '{live: ({run, kind, startedAt, alive: $alive} + $rev)}' <<<"$r"
    return 0
  fi
  o=$PLANS/$1/runs/$n.out
  if [[ $kind = mockup && $alive = true && -f ${o%.out}.preview.json && ! -L ${o%.out}.preview.json ]]; then
    preview=$(jq -ces --argjson n "$n" 'select(length == 1) | .[0] | select(.run == $n) |
      (if (.activity.reads | type == "number" and . >= 0 and . == floor) and
          (.activity.files | type == "array" and length <= 5 and all(.[]; type == "string")) and
          (.activity.phase | type == "string" and IN("starting", "reading", "thinking", "writing")) and
          (.activity.recent | type == "array" and length <= 15 and all(.[]; type == "string" and length <= 80))
       then {activity: (.activity | {reads, files, phase, recent})} else {} end) +
      (if
      (.seq | type == "number" and . > 0 and . == floor) and (.bytes | type == "number" and . >= 0 and . == floor) and
      (.sha256 | test("^[0-9a-f]{64}$")) and (.at | type == "string")
       then {preview: {seq, sha256, bytes, at}} else {} end)' \
      "${o%.out}.preview.json" 2>/dev/null) || preview='{}'
  elif [[ $kind = start || $kind = chat || $kind = draft ]]; then
    local wt=''
    [ -z "${CARDS:-}" ] || wt=$CARDS/plans/$1.$n
    activity=$(planactivity "$o" "$wt")
  fi
  mt=$(p_mtimes "$o") || mt=null
  if [ -s "$o" ] && u=$(planuse "$cli" "$model" "$effort" "$o") && [ -n "$u" ]; then
    usd=$(printf '[%s]' "$u" | stepsusd)
  fi
  local streams=false
  if [[ $cli = claude || $cli = antigravity || ( $cli = codex && -f ${o%.out}.streams ) ]]; then streams=true; fi
  jq -c --argjson streams "$streams" --argjson alive "$alive" --argjson mt "${mt%% *}" --argjson usd "$usd" \
    --argjson preview "$preview" --argjson activity "$activity" '{live: ({run, kind, startedAt, alive: $alive, lastOutputAt: ($mt | if . then todate else null end), usd: $usd}
      + (if .kind == "mockup" then {streams: $streams, activity: {reads: 0, files: [], phase: "starting", recent: []}} + $preview
         elif $activity != null then {activity: $activity}
         else {} end))}' <<<"$r"
}
# Read once under the index lock. Unpriced lines make spent null, but only priced runs
# count toward runUsd. A review seat that reached no model costs zero and does not count.
# With a JSON array of plan ids, only the lines of those plans count.
planledgeragg() { # [<ids>]
  local ledger=$PLANS/spend.jsonl
  [ -e "$ledger" ] || ledger=/dev/null
  jq -sc --slurpfile only <(printf '%s\n' "${1:-null}") 'map(objects | select($only[0] == null or (.plan | IN($only[0][]?)))) | {
    reviews: (map(select((.plan | type) == "string" and (.review | type) == "number"))
      | group_by([.plan, .review]) | reduce .[] as $r ({};
          .[$r[0].plan][$r[0].review | tostring] = {
            paid: ($r | map(.usd) | add),
            settled: ($r | map({key: (.seat | tostring), value: true}) | from_entries)
          })),
    seats: ([.[] | select(.review != null and (.usd | type) == "number" and .usd > 0) | {cli, model, effort, usd}]
      | group_by([.cli, .model, .effort]) | map(.[0] + {usd: (map(.usd) | add / length), n: length})),
    plans: (map(select(.plan | type == "string")) | group_by(.plan) | map({
      key: .[0].plan, value: {spent: ('"$PLANSPENT"'),
        runUsd: ([.[] | select(.run != null and (.usd | type) == "number" and .usd >= 0) | .usd]
          | if length == 0 then null else add / length end)}
    }) | from_entries)
  }' "$ledger"
}
# The list row owns these hashes. Other callers read the artifact directly.
planartifactsha() {
  if [[ ${planlistroot-} = "$1" ]]; then
    printf '%s\n' "${planhashes[$2]}"
  else
    p_sha256 < "$1/$2"
  fi
}
# Each reader of the row takes the artifacts from planlistroot. With a link in the place of the artifacts folder, where the
# spec is, it is /dev/null, which has no file in it, so no reader goes behind the link; the manifest then matches no review.
# Bug: a file behind the link that cannot be read ended the list of all the plans before a word of the link. A link in the
# place of the decision or mockup folder is followed, as plan review does.
planlistrow() {
  local planlistroot=$PLANS/$1/artifacts manifest entries entry decisions
  local -A planhashes=()
  if [ -L "$planlistroot" ]; then
    plandie "the artifacts of plan $1 cannot be read: $planlistroot is a symlink. Put the real folder back" || :
    planlistroot=/dev/null manifest='[{"artifact":null,"sha256":null}]'
  else
    manifest=$(prvmanifest "$planlistroot" list) || return 1
  fi
  entries=$(jq -r '.[] | select(.sha256 != null) | .sha256 + .artifact' <<<"$manifest") || return 1
  while IFS= read -r entry; do
    [ -n "$entry" ] || continue
    planhashes[${entry:64}]=${entry:0:64}
  done <<<"$entries"
  decisions=$(plandecisions "$1") || return 1
  local record why mode
  record=$(planfindings "$1" list) || return 1
  # A replacement of the spec that stopped part way, until the next command ends it (planspecsettle()): the metadata here is
  # that of the bytes in place. When planspecsha() refuses them (a link), it says why on stderr, and the metadata is that of
  # the last finished spec: one such plan does not stop the list of the others.
  if [[ $record == *'"specWas":'* ]]; then
    local specsha
    specsha=$(planspecsha "$1") || specsha=''
    record=$(jq -c --arg sha "$specsha" 'if has("specWas") and .spec.sha256 != $sha then .spec = .specWas else . end | del(.specWas)' <<<"$record") || return 1
  fi
  mode=$(jq -r --arg filing "$PLANFILINGFAIL" 'if any(.draftPoints[]?; .kind == "unreadable") then "answer"
    elif .state == "failed" and ((.reason // "") | startswith($filing)) then "recover"
    elif .state == "failed" and .run == .draftRun then "failed"
    elif .state == "done" then "done" else empty end' <<<"$record") || return 1
  # A later unanswered turn keeps the earlier draft and any unreadable answer.
  if [[ $mode = failed || $mode = answer || $mode = done ]]; then
    local line
    line=$(planlastline "$1") || return 1
    record=$(jq -cs --arg mode "$mode" '.[0] + (if .[0].state == "done" and .[1].role == "user" then {unanswered:true}
      elif $mode == "done" then {}
      else {draftAnswered: (.[1].role == "assistant" and .[1].run == .[0].run)} end)' <<<"$record $line") || return 1
  fi
  if [ "$mode" = answer ]; then
    local answer
    answer=$(planlastanswer "$1") || { plandie "Cannot read the saved draft answer in messages.jsonl for plan $1." 1; return; }
    jq -c --slurpfile answer <(printf '%s' "$answer") '.lastAnswer = $answer[0].text' <<<"$record" || return 1
  elif [ "$mode" = recover ]; then
    if why=$(planrecover "$1" preview 2>&1); then
      jq -c '.recoverable = true' <<<"$record" || return 1
    else
      jq -c --arg why "$why" '.recoveryError = $why' <<<"$record" || return 1
    fi
  else
    printf '%s\n' "$record"
  fi
  plantitle "$1" && plansaved "$1" "$decisions" "$manifest" &&
    planmockups "$1" && printf '%s\n' "$decisions" && planround "$1" && planbatch "$1" list &&
    planfiling "$1" list && planshared "$1" && planbatchfresh "$1" "$manifest"
}
# List active plans by default. With --all, include plans in Trash. With --member, leave out each plan that a member may
# not read (planmember()), before any read of it, so a fault in one does not show either, and its spend (seatUsd).
# Return one JSON array, newest first, each record with spent, runUsd and seatUsd (planledgeragg()), saved (plansaved()),
# mockups (planmockups()), decisions, decisionNames and decisionShas (plandecisions()), round (planround()) and seatsMax (PRVSEATS, the most reviewers a
# review takes, both for the Board's Review plan), batch (and batchMissingMockup
# when an unfrozen refused batch names a missing mockup, planbatch()) and filing
# (planfiling()), sharedAccount (planshared()), batchFresh (planbatchfresh()), title (plantitle()), spec (the metadata
# of its spec with each key, or null; plan read-spec gives the text),
# frozen (whether filing/batch.json exists), ground (the record's, pending when it has none) and live (planlive())
# for a running plan or review. Return [] with no plans.
# Each goes to jq on stdin, not as an argument: a round's findings and reasons have no
# bound, a batch of 40 long bodies is over Linux's limit for one argument (128 KiB), and jq could not start.
# Readers share the index lock unless a pending edit needs recovery. Writers take it exclusively (planlocked()).
# Bug: a pick between two reads gave a planRev with the decisions of before it, so a `plan pick
# --rev` made on that list wrote over the newer choice; or a Decisions tick that its decisions did not give.
planlist() {
  local f id state costs b live frozen ids='' out=()
  [ -d "$PLANS" ] || { echo '[]'; return 0; }
  (
    exec {PIX}>>"$PLANS/index.lock" && flock -s "$PIX" || exit 1
    # Upgrade before reading any record. Another writer can enter during the upgrade.
    for f in "$PLANS"/*/.edit.pending; do
      [[ -e $f || -L $f ]] || continue
      flock "$PIX" || exit 1
      break
    done
    if [[ " $* " == *' --member '* ]]; then
      ids=$(for f in "$PLANS"/*/plan.json; do
        id=${f%/plan.json}; id=${id##*/}
        ! planmember "$id" || printf '%s\n' "$id"
      done | jq -Rsc 'split("\n")[:-1]') || exit 1
    fi
    costs=$(planledgeragg "$ids") || exit 1
    for f in "$PLANS"/*/plan.json; do
      [ -f "$f" ] || continue
      id=${f%/plan.json}; id=${id##*/}
      [[ -z $ids || $ids == *"\"$id\""* ]] || continue
      if [[ -e $PLANS/$id/.edit.pending || -L $PLANS/$id/.edit.pending ]]; then
        ( exec {PLK}>>"$PLANS/$id/lock" && flock "$PLK" && planeditfinish "$id" ) || exit 1
      fi
      if [[ " $* " != *' --all '* ]]; then
        state=$(planvisibility "$id") || exit 1
        [ "$state" = active ] || continue
      fi
      frozen=false
      [ ! -f "$PLANS/$id/filing/batch.json" ] || frozen=true
      b=$(planlistrow "$id") \
        && live=$(planlive "$id" "$costs" <<<"$b") \
        && out+=("$(jq -cs --arg id "$id" --argjson frozen "$frozen" --argjson x "$PRVSEATS" 'if length == 10 then [$id, {description: "", shots: [], archivedAt: null} + .[0] + {frozen: $frozen, ground: (.[0].ground // "pending"), spec: (.[0].spec | values |= {name, sha256, bytes, updatedAt, sourcePath, sourceSessionId}), title: .[1], saved: .[2], mockups: .[3], decisions: .[4].decisions, decisionNames: .[4].names, decisionShas: .[4].shas, round: .[5],
          seatsMax: $x, filing: .[7], sharedAccount: .[8], batchFresh: .[9]} + (if (.[6] | type) == "object" then .[6] else {batch: .[6]} end) + $live] else error("not 10 values") end' --argjson live "$live" <<<"$b")") \
        || exit 1
    done
    [ ${#out[@]} -gt 0 ] || { echo '[]'; exit 0; }
    printf '%s\n' "$costs" "${out[@]}" | jq -cs '.[0] as $costs | .[1:]
      | map(.[1] + ($costs.plans[.[0]] // {spent: 0, runUsd: null}) + {seatUsd: $costs.seats})
      | sort_by(.created) | reverse'
  )
}

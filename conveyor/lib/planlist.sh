# SPDX-License-Identifier: Apache-2.0
# Missing deletedAt on older records means active.
planvisibility() {
  jq -er 'if .deletedAt == null then "active" else "trash" end' "$PLANS/$1/plan.json"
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
# Read the runner from the same plan and round that planlist returns. A dead runner still needs a stop or retry.
planlive() {
  local r pid ps n kind cli model effort seat o mt u alive=false usd=null paid=null preview='{}' activity='null'
  r=$(jq -cs 'if .[5].state == "running" then .[5] |
      {run: .round, kind: "review", startedAt: .created, pid, pstart} + ([.seats[]? | select(.role == "judge")][0] // {})
    elif .[0].state == "running" then .[0] |
      {run, kind, startedAt, pid, pstart, cli, model, effort}
    else empty end') || return 1
  [ -n "$r" ] || { echo '{}'; return 0; }
  jqget "$r" pid pid pstart ps run n kind kind cli cli model model effort effort seat seat || return 1
  p_alive "$pid" "$ps" && alive=true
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
  if [ "$kind" = review ]; then
    # Blind reviewers post spend before the judge runs. Only the judge streams to a visible file.
    o=$PLANS/$1/reviews/$n/seats/$seat.out
    if [ -s "$PLANS/spend.jsonl" ]; then
      paid=$(jq -cs --arg p "$1" --argjson n "$n" --arg k "$seat" '[.[] | objects |
        select(.plan == $p and .review == $n and (.seat | tostring) != $k) | .usd] | add' "$PLANS/spend.jsonl") || return 1
    fi
  fi
  mt=$(p_mtimes "$o") || mt=null
  if [ -s "$o" ] && u=$(planuse "$cli" "$model" "$effort" "$o") && [ -n "$u" ]; then
    usd=$(printf '[%s]' "$u" | stepsusd)
  fi
  local streams=false
  if [[ $cli = claude || $cli = antigravity || ( $cli = codex && -f ${o%.out}.streams ) ]]; then streams=true; fi
  jq -c --argjson streams "$streams" --argjson alive "$alive" --argjson mt "${mt%% *}" --argjson usd "$usd" --argjson paid "$paid" \
    --argjson preview "$preview" --argjson activity "$activity" '{live: ({run, kind, startedAt, alive: $alive, lastOutputAt: ($mt | if . then todate else null end), usd: ($paid + $usd)}
      + (if .kind == "mockup" then {streams: $streams, activity: {reads: 0, files: [], phase: "starting", recent: []}} + $preview
         elif $activity != null then {activity: $activity}
         else {} end))}' <<<"$r"
}
# List active plans by default. With --all, include plans in Trash.
# Return one JSON array, newest first, each record with spent (planspent()), saved (plansaved()),
# mockups (planmockups()), decisions, decisionNames and decisionShas (plandecisions()), round (planround()) and seatsMax (PRVSEATS, the most reviewers a
# review takes, both for the Board's Review plan), seatUsd (planseatusd()), batch (and batchMissingMockup
# when an unfrozen refused batch names a missing mockup, planbatch()) and filing
# (planfiling()), sharedAccount (planshared()), batchFresh (planbatchfresh()), title (plantitle()), runUsd (planrunusd()),
# frozen (whether filing/batch.json exists), ground (the record's, pending when it has none) and live (planlive())
# for a running plan or review. Return [] with no plans.
# Each goes to jq on stdin, not as an argument: a round's findings and reasons have no
# bound, a batch of 40 long bodies is over Linux's limit for one argument (128 KiB), and jq could not start.
# Readers share the index lock unless a pending edit needs recovery. Writers take it exclusively (planlocked()).
# Bug: a pick between two reads gave a planRev with the decisions of before it, so a `plan pick
# --rev` made on that list wrote over the newer choice; or a Decisions tick that its decisions did not give.
planlist() {
  local f id state u b live frozen out=()
  [ -d "$PLANS" ] || { echo '[]'; return 0; }
  u=$(planseatusd) || return 1
  (
    exec {PIX}>>"$PLANS/index.lock" && flock -s "$PIX" || exit 1
    # Upgrade before reading any record. Another writer can enter during the upgrade.
    for f in "$PLANS"/*/.edit.pending; do
      [[ -e $f || -L $f ]] || continue
      flock "$PIX" || exit 1
      break
    done
    for f in "$PLANS"/*/plan.json; do
      [ -f "$f" ] || continue
      id=${f%/plan.json}; id=${id##*/}
      if [[ -e $PLANS/$id/.edit.pending || -L $PLANS/$id/.edit.pending ]]; then
        ( exec {PLK}>>"$PLANS/$id/lock" && flock "$PLK" && planeditfinish "$id" ) || exit 1
      fi
      if [ -z "${1:-}" ]; then
        state=$(planvisibility "$id") || exit 1
        [ "$state" = active ] || continue
      fi
      frozen=false
      [ ! -f "$PLANS/$id/filing/batch.json" ] || frozen=true
      b=$(cat "$f" && planspent "$id" && plansaved "$id" && planmockups "$id" && plandecisions "$id" && planround "$id" && planbatch "$id" list && planfiling "$id" list && planshared "$id" \
        && planbatchfresh "$id" && plantitle "$id" && planrunusd "$id") \
        && live=$(planlive "$id" <<<"$b") \
        && out+=("$(jq -cs --argjson frozen "$frozen" --argjson x "$PRVSEATS" --argjson u "$u" 'if length == 12 then {description: "", shots: [], archivedAt: null} + .[0] + {frozen: $frozen, ground: (.[0].ground // "pending"), spent: .[1], saved: .[2], mockups: .[3], decisions: .[4].decisions, decisionNames: .[4].names, decisionShas: .[4].shas, round: .[5],
          seatsMax: $x, seatUsd: $u, filing: .[7], sharedAccount: .[8], batchFresh: .[9], title: .[10], runUsd: .[11]} + (if (.[6] | type) == "object" then .[6] else {batch: .[6]} end) + $live else error("not 12 values") end' --argjson live "$live" <<<"$b")") \
        || exit 1
    done
    [ ${#out[@]} -gt 0 ] || { echo '[]'; exit 0; }
    printf '%s\n' "${out[@]}" | jq -cs 'sort_by(.created) | reverse'
  )
}

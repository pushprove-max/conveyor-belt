# SPDX-License-Identifier: Apache-2.0
# Missing deletedAt on older records means active.
planvisibility() {
  jq -er 'if .deletedAt == null then "active" else "trash" end' "$PLANS/$1/plan.json"
}
# Under both locks, only restore may write a plan in Trash.
planvisible() {
  local state
  state=$(planvisibility "$1") || return 1
  if [ "$2" = planrestore ]; then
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
# List active plans by default. With --all, include plans in Trash.
# Return one JSON array, newest first, each record with spent (planspent()), saved (plansaved()),
# mockups (planmockups()), decisions, decisionNames and decisionShas (plandecisions()), round (planround()), seatsMax (PRVSEATS, the most reviewers a
# review takes) and seatUsd (planseatusd()), the last three for the Board's Review plan, batch (planbatch()) and filing
# (planfiling()), sharedAccount (planshared()), batchFresh (planbatchfresh()), title (plantitle()), runUsd (planrunusd()), pins (planpins()),
# frozen (whether filing/batch.json exists), ground (the record's, pending when it has none); [] with none.
# Each goes to jq on stdin, not as an argument: a round's findings and reasons have no
# bound, a batch of 40 long bodies is over Linux's limit for one argument (128 KiB), and jq could not start.
# Readers share the index lock unless a pending edit needs recovery. Writers take it exclusively (planlocked()).
# Bug: a pick between two reads gave a planRev with the decisions of before it, so a `plan pick
# --rev` made on that list wrote over the newer choice; or a Decisions tick that its decisions did not give.
planlist() {
  local f id state u b frozen out=()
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
      b=$(cat "$f" && planspent "$id" && plansaved "$id" && planmockups "$id" && plandecisions "$id" && planround "$id" && planbatch "$id" && planfiling "$id" list && planshared "$id" \
        && planbatchfresh "$id" && plantitle "$id" && planrunusd "$id" && planpins "$id") \
        && out+=("$(jq -cs --argjson frozen "$frozen" --argjson x "$PRVSEATS" --argjson u "$u" 'if length == 13 then .[0] + {frozen: $frozen, ground: (.[0].ground // "pending"), spent: .[1], saved: .[2], mockups: .[3], decisions: .[4].decisions, decisionNames: .[4].names, decisionShas: .[4].shas, round: .[5],
          seatsMax: $x, seatUsd: $u, batch: .[6], filing: .[7], sharedAccount: .[8], batchFresh: .[9], title: .[10], runUsd: .[11], pins: .[12]} else error("not 13 values") end' <<<"$b")") \
        || exit 1
    done
    [ ${#out[@]} -gt 0 ] || { echo '[]'; exit 0; }
    printf '%s\n' "${out[@]}" | jq -cs 'sort_by(.created) | reverse'
  )
}

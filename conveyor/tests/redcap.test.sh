#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: a main-red fix card takes one slot beyond the project's cap (run(): redfix()), and an id no queued card
# of the Tests page holds (redpick()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/reviewacct.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh" # tcsetup: the records of the cards with no GitHub issue
. "$(dirname "${BASH_SOURCE[0]}")/helpers/branch.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/keptsnap.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serve.sh" # serveeng()

# A closed fix left new cases on the same commit without a card, even at the next pick.
t_redafterclose() {
  setup '[]'
  mkdir -p "$T/$CASE/cards"
  fx_in 'cd "$R" || exit 8
    s=$(git rev-parse HEAD)
    mainred c1 "a.test: one" a.test "$s" || exit 8
    first=$(locked redpick) && [ -n "$first" ] || exit 8
    append "$(line "${first%% *}" 0 closed ok "{\"reason\":\"closed as already done\"}")" || exit 8
    append "$(line c7 7 picked ok)" && append "$(line c7 7 start ok "{\"of\":\"test\"}")" || exit 8
    mainred c7 "b.test: two" b.test "$s" || exit 8
    mainwaitsay "$CARDS/c7" 2026-12-01T00:00:00Z "b.test: two" "$s" "b.test: two" || exit 8
    echo "ready: $(redfix c7)"
    locked redpick || exit 8
    mainred c8 "b.test: two" b.test "$s" || exit 8
    locked redpick'
  local s c
  read -r s c < <(jq -r '.reds[0] | [.sha, .card] | @tsv' "$ST/mainred.json")
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "ready: $s
$c 0 false" ] && [ "$(st 'select(.step == "picked" and .issue == 0) | "\(.mainRed) \(.title)"')" = "$s Main is red: a.test: one
$s Main is red: b.test: two" ] \
    || fail "new case after closure did not get exactly one fix card: $(cat "$T/$CASE/run.out") $(cat "$ST/mainred.json")"

  # Both fixes have the same wake name. Only the replacement may supply it at either wake.
  redwake "$c" "$s"
}

# A hand landing left the blocked repair in the wait notice and waited for its own failure to go green.
t_redbranch() {
  local old c s
  branchsetup
  mkdir -p "$T/$CASE/cards"
  fx_in 'cd "$R" || exit 8
    s=$(git rev-parse HEAD)
    mainred c7 "a.test: one" a.test "$s" && first=$(locked redpick) && [ -n "$first" ] || exit 8
    append "$(line "${first%% *}" 0 blocked fail "{\"reason\":\"its fix rounds were used\"}")" &&
    append "$(line c7 7 picked ok)" && append "$(line c7 7 start ok "{\"of\":\"test\"}")" &&
    mainwaitsay "$CARDS/c7" 2026-12-01T00:00:00Z "a.test: one" "$s" "a.test: one"'
  old=$(jq -r '.reds[0].card' "$ST/mainred.json")
  [ "$RC" = 0 ] && lane "$old" s.txt ess || fail "blocked repair: $(cat "$T/$CASE/run.out")"
  # Stop at the first fix or wait. A real wait could only end when this same branch lands.
  fx_in 'cd "$R" || exit 8
    # A case filed just before the handoff gets the lock was lost if it read the entry before locking.
    flock() {
      if [ "$1" = "${redlock:-}" ]; then
        (unset -f flock; mainred c8 "b.test: two" b.test "$(git rev-parse HEAD)") || return 1
      fi
      command flock "$@"
    }
    card() {
      local c=$1 n=$2 br=$3 wt=$R rc=1 sec=1 own="" tmain="" tfix=0 TESTFIXES=1
      depsmissing() { :; }; voidrun() { return 1; }; testfails() { echo "{}"; }; failline() { echo "{}"; }; testrulespass() { :; }
      verdicts() { echo "{\"verdicts\":[{\"case\":\"a.test: one\",\"verdict\":\"main\"}]}"; }
      mainwaited() { exit 8; }
      began() { record "$1" "$2" start ok "{\"of\":\"$3\"}" || exit 8; exit 0; }
      cardfailed
    }
    landbranch '"$old"
  c=$(newest)
  s=$(git -C "$R" rev-parse HEAD)
  [ "$RC" = 0 ] && [ "$c" != "$old" ] && [ "$(st 'select(.step == "start") | .of' | tail -1)" = fix ] &&
    jq -e --arg c "$c" --arg old "$old" '.reds[0] | .card == $c and .was == [$old] and ([.cases[].case] == ["a.test: one", "b.test: two"])' "$ST/mainred.json" >/dev/null \
    || fail "land-branch $old did not take the repair to a fix round: $(cat "$T/$CASE/run.out")"
  redwake "$c" "$s" "$old"
  # Approve and retry used to split the approval and patch between two picks.
  fx_in 'cd "$R" || exit 8
    . "$SRC/tests/helpers/branchretry.sh"
    . "$SRC/lib/testcardact.sh"
    prev='"$c"'
    yes="Visible change approved: repair"
    append "$(line "$prev" 0 blocked fail "$(jq -cn --arg why "${YES}repair" "{reason:\$why}")")" &&
      cardyes "$prev" "$yes" && brretry_in "$prev" && brnext_in || exit 8
    [ "$from" = "$prev" ] && [ "$(git -C "$wt" show :s.txt)" = ess ] &&
      [[ $issue == *"$yes"* ]] && jq -e --arg c "$c" ".reds[0].card == \$c" "$MAINRED" &&
      [ -z "$(locked testpick "[]")" ]'
  [ "$RC" = 0 ] || fail "retry $c did not resume the approved patch as a single repair: $(cat "$T/$CASE/run.out")"
}

redwake() { # <replacement> <commit> [<blocked card>]
  local snap health=''
  snap=$(loop snapshot --fresh) || fail "could not read the wait on main"
  if [ -n "${3:-}" ]; then
    # A new block makes Foreman replace the saved list with live health at the next wake.
    keptline c9 9 picked "$(utcat "$EPOCHSECONDS")"
    keptline c9 9 blocked "$(utcat "$EPOCHSECONDS")" '{"reason":"build failed"}'
    keptread | jq -e '[.recordsNow.blocked[].card] == ["c9"]' >/dev/null || fail "recordsNow kept the replaced repair $3"
    health=$(loop health) || fail "could not refresh the blocked list"
  fi
  PYTHONPATH="$SRC" python3 -S -c '
import json, sys
from datetime import datetime
from pylib.foreman import common_wake, watch_jq, watch_record

card, sha, kinds, old, health = sys.argv[1:]
text = sys.stdin.read()
belt = json.loads(text)["belt"]
name = f"Main is red ({sha[:12]})"
assert [b["card"] for b in belt if b.get("name") == name] == [card], belt
at = next(b["live"]["at"] for b in belt if b["card"] == "c7")
since = int(datetime.fromisoformat(at.replace("Z", "+00:00")).timestamp())
watch_record.PROBLEMS = watch_jq.problems()
for minutes in (10, 20):
    if old and minutes == 20:
        common_wake.ask = lambda *a, **kw: (0, health)
        text = common_wake.recheck("r", "", text, None, refresh=True)
        assert [b["card"] for b in json.loads(text)["health"]["blocked"]] == ["c9"]
    rc, rows = watch_record.problems(text, "--argjson", "now", str(since + minutes * 60),
        "--argjson", "push", "600", "--argjson", "poll", "60", "--argjson", "await", "[]",
        "--argjson", "hist", "[null]", "--slurpfile", "kinds", kinds)
    assert rc == 0 and any(row.startswith("wait:c7:") and f"main-red fix card {name}" in row
        and (not old or (card in row and old not in row and "blocked:" not in row)) for row in rows), (minutes, rows)
' "$1" "$2" "$SRC/../.claude/scripts/dashboard_needs.json" "${3:-}" "$health" <<<"$snap" || fail "the wait on main did not name the new fix at both wakes"
}

# Issue 612. Bug it catches: a main-red fix card was picked only below the cap, so with every slot held by cards that
# wait for main to go green it never started, and nothing moved. Cap 1, #1 on the belt (its build holds until let go),
# #5 queued: one card holds every slot as well as two would (the cap is reached either way), without a second card's
# run. Two red main commits wait for their fix cards (issue 0, #597; the main-red record names them): at the next turn
# the first one's card starts in one slot beyond the cap, its picked line saying so for the Board, and no queued issue
# starts (D1); while it runs, the second commit's card waits as the others do (D2). The first lands;
# the second takes the slot beyond the cap in turn and fails its build at once; then #5 still waits (D3), and starts
# only once #1 ends: no slot beyond the cap is left over for it.
t_redcap() {
  local lp t red='select(.step == "picked") | if .mainRed then "red\(.mainRed[0:1])" else .issue end'
  setup "$(jq -cs . <(issue 1 2026-01-01 P1) <(issue 5 2026-01-05 P1))"
  G=$STUB sandboxstubs
  printf '%s\n' 'DONE-WHEN: D1 holds' "$GO" > "$STUB/review.1"; mkdir -p "$T/$CASE/cards"; loop control cap 1 >/dev/null || fail "cap 1 was refused"
  tune '.tunables.poll = 1'
  local TURNS=$T/$CASE/turns
  : > "$TURNS"
  # A fix card (its worktree ends -0) is labelled as a P0 bug: the first (its card id in building.0) adds a line to
  # a.txt, and main's red case (the run on main, mainrun-cmd) holds that a.txt has that line, so it fails on main's code
  # without the change and passes with it (bugproof.sh redproof()); the second fails its build at once. Any other build holds until
  # let go (go<n>), then fails. The case reads a.txt, not a.test.sh: main has its own stub a.test.sh (filemode), which
  # passes without the change, so the card would close as main no longer red. The second card's case (b.test) fails on
  # main always: with the first card landed, a.txt has its line, and a case passing on main closes its card before any build.
  # The first card's build ends its reply with the D1 line of its issue's "Done when: the cases pass on main." (redissue(),
  # lib/redfix.sh), which the Done-when check reads (dwinline, lib/issueform.sh): with no such line, the card blocks there.
  echo "[ \"\${CONVEYOR_TEST_FILE:-}\" != b.test ] && [ \$(wc -l < a.txt) -ge $(($(wc -l < "$R/a.txt") + 1)) ]" > "$STUB/mainrun-cmd"
  echo 'n=${PWD##*-}; if [ "$n" = 0 ] && [ -e "$STUB/building.0" ] && [ "$(cat "$STUB/building.0")" != "${PWD##*/}" ]; then : > "$STUB/building.0b"; exit 1; fi
[ "$n" != 0 ] || [ -e "$STUB/building.0" ] || echo "${PWD##*/}" > "$STUB/building.0"; : >> "$STUB/building.$n"
while [ -d "$STUB" ] && [ ! -e "$STUB/go$n" ]; do sleep 0.1; done; [ "$n" = 0 ] || exit 1
echo two >> a.txt
answer "{\"type\":\"result\",\"is_error\":false,\"result\":\"## Done when\\nD1 met: a.txt holds the line the red case reads\",\"usage\":{\"input_tokens\":10,\"output_tokens\":5}}"; exit 0' > "$STUB/build"
  # Count completed turns even when a wake or an expired deadline skips the sleep.
  # loop: only the loop orders the picks beyond the cap, the landing and the queued card's start.
  serveeng "$SRC" '
    eval "saved_$(declare -f runends)"
    runends() {
      # turnask also checks runends before the pick on timer turns.
      if [ "${FUNCNAME[1]}" = run ]; then echo "$R" >> "$TURNS"; fi
      saved_runends
    }
    run' > "$STUB/run.out" 2>&1 & lp=$!
  wait_until '[ -e "$STUB/building.1" ]' 'cat "$STUB/run.out"' || fail "#1 did not start: $(cat "$STUB/run.out")"
  jq -cn '{reds: [{sha: "1111111111111111111111111111111111111111", cases: [{case: "a.test: one", file: "a.test", by: "c1", files: [], last: ""}], card: null},
    {sha: "2222222222222222222222222222222222222222", cases: [{case: "b.test: two", file: "b.test", by: "c2", files: [], last: ""}], card: null}]}' > "$ST/mainred.json"
  t=$(grep -cxF "$R" "$TURNS")
  # The next turn: the first that reads the record. A turn counts at runends(): one already past its read
  # when the record was written, and the one after the pick, which may start before the pick is seen here, count too.
  wait_until "jq -e 'select(.step == \"picked\" and .mainRed)' \"\$ST/cards.jsonl\" >/dev/null" 'cat "$STUB/run.out"' \
    || fail "D1: the main-red fix card did not start with the cap reached: $(cat "$STUB/run.out")"
  [ $(($(grep -cxF "$R" "$TURNS") - t)) -le 2 ] || fail "D1: the main-red fix card started $(($(grep -cxF "$R" "$TURNS") - t)) turns after its commit was recorded, not at the next turn"
  wait_until '[ -e "$STUB/building.0" ]' 'cat "$STUB/run.out"' || fail "D1: the main-red fix card did not build: $(cat "$STUB/run.out")"
  turns 2 # each would have picked the second fix card or #5 had it taken a slot
  [ "$(st "$red" | tr '\n' ' ')" = "1 red1 " ] \
    || fail "D1, D2: beside the fix card in the slot beyond the cap, another card started: $(st "$red" | tr '\n' ' ')"
  [ "$(st 'select(.step == "picked") | .beyond' | tr '\n' ' ')" = "null main is red " ] \
    || fail "the fix card's picked line does not say it took a slot beyond the cap: $(st 'select(.step == "picked") | .beyond' | tr '\n' ' ')"
  [ "$(loop snapshot --fresh | jq -c '[.belt[] | [.issue, .beyond]]')" = '[[1,null],[0,"main is red"]]' ] \
    || fail "the snapshot's belt does not carry the slot beyond the cap: $(loop snapshot --fresh | jq -c '[.belt[] | [.issue, .beyond]]')"
  : > "$STUB/go0"
  # The first repair can spend the shared wait on review, tests and landing before the loop picks the second.
  wait_until "jq -e 'select(.step == \"landed\")' \"\$ST/cards.jsonl\" >/dev/null" 'cat "$STUB/run.out"' \
    || fail "the first fix card did not land: $(st '"\(.card) \(.step) \(.reason)"' | tr '\n' ,)"
  wait_until "[ \"\$(st 'select(.step == \"landed\" or .step == \"blocked\") | \"\\(.card[-1:]) \\(.step)\"' | tr '\n' ,)\" = '0 landed,0 blocked,' ]" 'cat "$STUB/run.out"' \
    || fail "the first fix card did not land, then the second take the slot beyond the cap and block: $(st '"\(.card) \(.step) \(.reason)"' | tr '\n' ,)"
  [ -e "$STUB/building.0b" ] || fail "the second fix card did not build: $(st '"\(.card) \(.step) \(.reason)"' | tr '\n' ,)"
  [ "$(st "$red" | tr '\n' ' ')" = "1 red1 red2 " ] && [ "$(st 'select(.step == "picked") | .beyond' | tail -n 1)" = "main is red" ] \
    || fail "the second fix card did not take the slot beyond the cap: $(st "$red" | tr '\n' ' ')"
  turns 2
  [ -z "$(st 'select(.issue == 5 and .step == "picked") | .card')" ] || fail "D3: #5 started after the fix landed, with the capped card still on the belt"
  : > "$STUB/go1"
  wait_until '[ -e "$STUB/building.5" ]' 'cat "$STUB/run.out"' || fail "D3: #5 did not start once #1 ended: $(cat "$STUB/run.out")"
  [ "$(st 'select(.step == "picked" or (.step == "blocked" and .issue == 1)) | "\(.issue) \(.step)"' | tail -n 2 | tr '\n' ,)" = "1 blocked,5 picked," ] \
    || fail "D3: #5 was not picked after #1 ended: $(st '"\(.issue) \(.step)"' | tr '\n' ,)"
  [ "$(st 'select(.issue == 5 and .step == "picked") | .beyond')" = null ] || fail "#5 was marked as taking a slot beyond the cap"
  : > "$STUB/go5"
  wait "$lp" || fail "run exited non-zero: $(cat "$STUB/run.out")"
  loop check || fail "the record check refuses a picked line with its slot beyond the cap"
}

# Issue 1688. Bug it catches: redfix() gave the loop no fix card while one of its own cards was a main-red fix card,
# even when that card waited itself for main to change on another entry. With every slot waiting, the fix for that
# entry never started and the whole belt stood. Fix card cfix (entry of 1111) is in flight; entries 0000 (older) and
# 2222 have no card. While cfix builds, redfix() names nothing (one fix card at a time, issue 612); once cfix waits for
# main on 2222's case, it names 2222, not the older 0000 (review E1: the pick took the oldest entry, a fix that does
# not end the wait), and the loop's pick turn at the cap (turnpick(), with run()'s variables as t_locklimit sets
# them; cardrun() only says) starts the fix card of 2222. The wait is the real mainwait(), run in the background until
# its live record is written: a hand-written record would not show that mainwait() marks the wait that redfix() reads.
# The picker reads the cap from control and checks the loop's live waits again at pick time.
t_redfixwaiting() {
  setup "[$(issue 7 2026-01-01)]"
  loop control cap 1 >/dev/null || fail "cap 1 was refused"
  local s; s=$(git -C "$R" rev-parse HEAD)
  mkdir -p "$T/$CASE/cards/cfix"
  jq -cn '{reds: [{sha: "1111111111111111111111111111111111111111", cases: [{case: "a.test: one", file: "a.test", by: "c1", files: [], last: ""}], card: "cfix"},
    {sha: "0000000000000000000000000000000000000000", cases: [{case: "c.test: three", file: "c.test", by: "c3", files: [], last: ""}], card: null},
    {sha: "2222222222222222222222222222222222222222", cases: [{case: "b.test: two", file: "b.test", by: "c2", files: [], last: ""}], card: null}]}' > "$ST/mainred.json"
  fx_in 'cd "$R" || exit 8; append "$(line cfix 0 picked ok "{\"mainRed\": \"1111111111111111111111111111111111111111\"}")" || exit 8
    cardrun() { echo "started: issue $2"; }
    asking=1 urgent="" building=1 cap=1 left=5 pct="" running=0 serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=$(cat "$STUB/issues.json")
    declare -A mine=()
    echo "building: $(redfix cfix)"; mainwait "$CARDS/cfix" '"$s"' "b.test: two" & p=$!; mine[$p]="cfix 0"
    wait_until "[ -s \"\$CARDS/cfix.live\" ]" || echo "mainwait wrote no live record"
    red=$(redfix cfix); echo "waiting: $red"
    turnpick; kill "$p"; wait'
  [ "$(cat "$T/$CASE/run.out")" = $'building: \nwaiting: 2222222222222222222222222222222222222222\nstarted: issue 0' ] \
    || fail "redfix cfix, with fix card cfix building and then waiting for main on b.test: two (entry 2222, no card; older entry 0000 no card), then the pick turn: not nothing, then 2222, then a start: $(cat "$T/$CASE/run.out")"
  [ "$(st 'select(.step == "picked") | .mainRed' | tr '\n' ' ')" = "1111111111111111111111111111111111111111 2222222222222222222222222222222222222222 " ] \
    || fail "the pick turn at the cap, with cfix waiting on entry 2222 and red=2222, did not start the fix card of 2222: $(st 'select(.step == "picked") | .mainRed' | tr '\n' ' ')"
}

# Self-heals entries hec2744eafce5 and h84c2805f5c60. Bug it catches: below the cap the turn never asked redfix(), so
# its ordinary pick took the oldest red entry (0000), a fix that does not end the wait, while the loop's fix card cfix
# waited for main on 2222's case: the last free slot went to 0000's card, and 2222's fix waited until that card ended.
# Cap 2, cfix waiting in the real mainwait() as in t_redfixwaiting; the turn's ask (turnask(), in run()'s variables as
# pickplan.test.sh's PPTURN sets them) and its pick start the fix card of 2222 under the cap.
t_redfixbelowcap() {
  setup "[$(issue 7 2026-01-01)]"
  local s; s=$(git -C "$R" rev-parse HEAD)
  mkdir -p "$T/$CASE/cards/cfix"
  jq -cn '{reds: [{sha: "1111111111111111111111111111111111111111", cases: [{case: "a.test: one", file: "a.test", by: "c1", files: [], last: ""}], card: "cfix"},
    {sha: "0000000000000000000000000000000000000000", cases: [{case: "c.test: three", file: "c.test", by: "c3", files: [], last: ""}], card: null},
    {sha: "2222222222222222222222222222222222222222", cases: [{case: "b.test: two", file: "b.test", by: "c2", files: [], last: ""}], card: null}]}' > "$ST/mainred.json"
  fx_in 'cd "$R" || exit 8; append "$(line cfix 0 picked ok "{\"mainRed\": \"1111111111111111111111111111111111111111\"}")" || exit 8
    cardrun() { echo "started: issue $2"; }; cp "$STUB/issues.json" "$ISSUES"
    declare -A shuts=() took=() mine=(); asking="" urgent="" building=1 cap=2 left=5 pct="" now=running inuse=1 running=1 sampled=$SECONDS old="" nopack="" nocli="" mhold="" bhold="" guard="" serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=""
    mainwait "$CARDS/cfix" '"$s"' "b.test: two" & p=$!; mine[$p]="cfix 0"
    wait_until "[ -s \"\$CARDS/cfix.live\" ]" || echo "mainwait wrote no live record"
    turnask > /dev/null 2>&1; turnpick; kill "$p"; wait'
  [ "$(st 'select(.step == "picked") | .mainRed' | tr '\n' ' ')" = "1111111111111111111111111111111111111111 2222222222222222222222222222222222222222 " ] \
    || fail "the turn below cap 2, with cfix waiting on entry 2222 and older entry 0000 unpicked, did not start the fix card of 2222: $(st 'select(.step == "picked") | [.issue, .mainRed] | @tsv' | tr '\n' ' ') $(cat "$T/$CASE/run.out")"
}

# Issue 1813. Bug it catches: with the cap filled by a card waiting for main on a red commit (entry 2222, no card yet),
# its fix card never started until a card was shut by hand: redfix() named the oldest entry whose card had no line in
# the card records, here 0000, whose fix card landed and whose lines went to the archive (the ended list). redpick()
# reads that list too, so it picked nothing for 0000, and 2222 waited for a slot under the cap that never came. Cap 1,
# held by c7 waiting in the real mainwait() (run in the background until its live record is written, as in
# t_redfixwaiting, and still waiting through the pick); the turn's red is redfix() of the loop's cards, as turnask()
# asks it, then the pick turn (turnpick(); cardrun() only says) starts the fix card of 2222 beyond the cap.
t_redfixarchived() {
  setup "[$(issue 7 2026-01-01)]"
  local s; s=$(git -C "$R" rev-parse HEAD)
  mkdir -p "$T/$CASE/cards/c7"
  jq -cn '{reds: [{sha: "0000000000000000000000000000000000000000", cases: [{case: "c.test: three", file: "c.test", by: "c3", files: [], last: ""}], card: "cold"},
    {sha: "2222222222222222222222222222222222222222", cases: [{case: "b.test: two", file: "b.test", by: "c7", files: [], last: ""}], card: null}]}' > "$ST/mainred.json"
  fx_in 'cd "$R" || exit 8; mkdir -p "${ENDED%/*}" && { line cold 0 picked ok "{\"mainRed\": \"0000000000000000000000000000000000000000\"}"; line cold 0 landed ok; } > "$ENDED" && stdb pickindex ended rewrite || exit 8
    cardrun() { echo "started: issue $2"; }
    asking=1 urgent="" building=1 cap=1 left=5 pct="" running=0 serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=$(cat "$STUB/issues.json")
    mainwait "$CARDS/c7" '"$s"' "b.test: two" & p=$!; declare -A mine=([$p]="c7 7")
    wait_until "[ -s \"\$CARDS/c7.live\" ]" || echo "mainwait wrote no live record"
    red=$(redfix "$(for k in "${!mine[@]}"; do echo "${mine[$k]% *}"; done)"); echo "red: $red"
    turnpick; kill "$p"; wait'
  [ "$(cat "$T/$CASE/run.out")" = $'red: 2222222222222222222222222222222222222222\nstarted: issue 0' ] \
    || fail "redfix c7 with c7 waiting for main on b.test: two at the cap (entry 0000: card cold, landed, its lines in the ended list; entry 2222: no card), then the pick turn: not red 2222, then a start: $(cat "$T/$CASE/run.out")"
  [ "$(st 'select(.step == "picked") | "\(.mainRed) \(.beyond)"')" = "2222222222222222222222222222222222222222 main is red" ] \
    || fail "the pick turn at the cap, with c7 waiting on entry 2222 and 0000's card archived, did not start the fix card of 2222 beyond the cap: $(st 'select(.step == "picked") | "\(.mainRed) \(.beyond)"')"
}

# Bug it catches: a main-red fix card (redpick()) and a land-branch card of issue 0 (pickbranch(), lib/lane.sh) took
# the clock's second as their id, checked against the card records alone. Two queued Optimize cards hold this second
# and the next (tcadd(): tcfree() takes a later second at once), so the fix card took the second one's id, and the
# snapshot dropped that card from Queue as if it had started. Each now takes the first second no queued entry holds.
# The clock is held at one second and sleep ends the run, so an id taken by waiting for the clock shows at once.
t_redidqueued() {
  tcsetup
  fx_in 'date() { case "$*" in "-u +%s") echo 1796000000 ;; "-u +%Y%m%dT%H%M%S") echo 20261130T005320 ;; *) command date "$@" ;; esac; }
    sleep() { echo "slept $*"; exit 7; }; room() { return 0; }
    for i in 1 2; do tcadd "" "Speed up $i" "f.test.sh is slow" held "Suite plan" >/dev/null || exit 8; done
    jq -cn "{reds: [{sha: \"abc\", cases: [{case: \"a.test: one\"}]}]}" > "$MAINRED" && locked redpick || exit 9
    cd "$R" && locked pickbranch side 0 "Land side" "$(git rev-parse HEAD)" || exit 10'
  local want; want=$(printf 'c%s-main-0 0 false\nc%s-main-0' 20261130T005322 20261130T005323)
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "$want" ] \
    || fail "redpick, then pickbranch of issue 0, with queued cards of this second and the next (want the two seconds after them, no sleep): rc $RC: $(cat "$T/$CASE/run.out")"
}

# Issue 1813 (D1). Bug it catches: the Foreman's fix for a red main is a Tests page card ($TACARDS, no main-red record
# entry), and the pick beyond the cap took only redfix()'s entries, so with every slot held by cards waiting for main
# that card sat in the queue until a card was shut by hand. Cap 2, held by c7 and c8 in the real mainwait() on
# b.test (as in t_redfixwaiting), both still waiting through the pick. Queued: a released card about z.test (older, so
# a pick that ignored the file would take it), the owner's Optimize card about b.test (released, older too: no foreman
# mark) and the Foreman's fix card about b.test, held for the owner, then released as
# `control release` does. The real turn is called (turnask(), then turnpick(); cardrun() only says), not redtests()
# alone with asking set by hand: a turnask() whose gate left out redtc would ask nothing at the cap, and the pick turn
# would start no card. While held, the turn asks nothing; once released, it asks and starts the b.test card beyond
# the cap, and not the z.test one. Bug the Optimize card catches: redtests() offered b.test for it while the fix was
# held, and testpick() took it in the slot beyond the cap, where it waits for main and the fix stays queued. The queue is
# as an engine before the foreman mark wrote it (held, no mark), released after the upgrade. Bug it catches (E5): the
# released fix had no mark, so redtests() offered no slot beyond the cap and the belt stayed full.
t_redtestsfull() {
  setup "[$(issue 7 2026-01-01)]"
  loop control cap 2 >/dev/null || fail "cap 2 was refused"
  local s; s=$(git -C "$R" rev-parse HEAD)
  mkdir -p "$T/$CASE/cards"; echo '{"reds": []}' > "$ST/mainred.json"
  fx_in 'cd "$R" || exit 8
    cardrun() { echo "started: issue $2"; }
    declare -A shuts=() took=(); asking="" urgent="" building=2 cap=2 left=5 pct="" now=running inuse=0 running=2 sampled=$SECONDS old="" nopack="" nocli="" mhold="" bhold="" guard="" serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=""
    tcadd z.test "Tests page: z.test" "z body" "" > /dev/null || exit 8; tcadd b.test "Optimize the test file b.test" "o body" "" > /dev/null || exit 8
    # A released Foreman Optimize card used to trigger the extra slot and outrank the real fix.
    opt=$(tcadd b.test "Optimize the test file b.test" "Foreman" foreman) || exit 8
    id=$(tcadd b.test "Tests page: b.test" "b body" held) || exit 8
    jq -c --arg opt "$opt" "del(.cards[] | select(.id != \$opt) | .foreman)" "$TACARDS" > "$TACARDS.new" && mv -f "$TACARDS.new" "$TACARDS" || exit 8 # only the Foreman Optimize card has a modern record
    . "$HERE/lib/testcardact.sh" && testcardact release "$opt" > /dev/null || exit 8
    mainwait "$CARDS/c7" '"$s"' "b.test: two" & p7=$!; mainwait "$CARDS/c8" '"$s"' "b.test: two" & p8=$!; declare -A mine=([$p7]="c7 7" [$p8]="c8 8")
    wait_until "[ -s \"\$CARDS/c7.live\" ] && [ -s \"\$CARDS/c8.live\" ]" || echo "mainwait wrote no live record"
    asked >/dev/null || exit 1
    turnask > /dev/null 2>&1; echo "held: [$red] [$redtc] [$asking]"
    testcardact release "$id" > /dev/null || echo "release failed"; turnask > /dev/null 2>&1; echo "released: $redtc [$asking]"
    turnpick; wait "$!"; echo "z.test card: $(jq -r ".cards[] | select(.file == \"z.test\") | .card" "$TACARDS")"
    echo "Optimize card: $(jq -r ".cards[] | select(.title | startswith(\"Optimize\")) | .card" "$TACARDS")"; kill "$p7" "$p8"; wait'
  [ "$(cat "$T/$CASE/run.out")" = $'held: [] [] []\nreleased: ["b.test"] [1]\nstarted: issue 0\nz.test card: null\nOptimize card: null\nnull' ] \
    || fail "cap 2 held by c7 and c8 waiting on b.test: expected no ask until the fix was released, then one start with z.test and both owner and Foreman Optimize cards still queued: $(cat "$T/$CASE/run.out")"
  [ "$(st 'select(.step == "picked") | "\(.testFile) \(.beyond)"')" = "b.test main is red" ] \
    || fail "the pick turn at the cap did not start the b.test Tests page card beyond the cap: $(st 'select(.step == "picked") | "\(.testFile) \(.beyond)"')"
}

# Bug it catches: the Foreman's fix card about b.test (card cb) blocked, and `retry cb` moved its lines out and kept
# its entry's card set, so testpick() takes it again; redtests() asked for an entry with no card, gave nothing, and
# with both slots held by cards waiting for main the fix never got the slot beyond the cap. While cb's lines are
# still in the records (blocked, not given back) redtests() gives nothing; after the real retry, the turn asks for
# b.test and starts the card beyond the cap. Cap 2, held by c7 and c8 in the real mainwait(), as in t_redtestsfull.
# took and bhold are run()'s, as in the cases of controlnow.test.sh: with the runner's own `took` (a number) or no
# bhold, turnask() stopped under set -u (`${#took[@]}` in bash 5.3; bhold unbound), and the turn asked for nothing.
t_redtestsretried() {
  setup "[$(issue 7 2026-01-01)]"
  local s; s=$(git -C "$R" rev-parse HEAD)
  mkdir -p "$T/$CASE/cards"; echo '{"reds": []}' > "$ST/mainred.json"
  fx_in 'cd "$R" || exit 8
    cardrun() { echo "started: issue $2"; }
    declare -A shuts=() took=(); asking="" urgent="" building=2 cap=2 left=5 pct="" now=running inuse=0 running=2 sampled=$SECONDS old="" nopack="" nocli="" mhold="" bhold="" guard="" serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=""
    tcadd b.test "Tests page: b.test" "b body" > /dev/null || exit 8
    cb=c20260101T000001-main-0; jq -c --arg c "$cb" ".cards[0].card = \$c | .cards[0].foreman = true" "$TACARDS" > "$TACARDS.new" && mv "$TACARDS.new" "$TACARDS" || exit 8
    append "$(line "$cb" 0 picked ok "{\"title\":\"Tests page: b.test\",\"testFile\":\"b.test\"}")" && append "$(line "$cb" 0 blocked blocked "{\"reason\":\"build: it failed\"}")" || exit 8
    mainwait "$CARDS/c7" '"$s"' "b.test: two" & p7=$!; mainwait "$CARDS/c8" '"$s"' "b.test: two" & p8=$!; declare -A mine=([$p7]="c7 7" [$p8]="c8 8")
    wait_until "[ -s \"\$CARDS/c7.live\" ] && [ -s \"\$CARDS/c8.live\" ]" || echo "mainwait wrote no live record"
    echo "blocked: [$(redtests $'"'"'c7\nc8'"'"')]"
    asked >/dev/null || exit 1
    retry "$cb" > /dev/null 2>&1 || echo "retry failed"; turnask > /dev/null 2>&1; echo "retried: $redtc [$asking]"
    . "$HERE/lib/testcardact.sh" && testcardact hold "$cb" > /dev/null || echo "hold failed"
    echo "held: $(jq -r ".cards[0] | .card == \"$cb\" and .held == true" "$TACARDS") [$(redtests $'"'"'c7\nc8'"'"')]"
    testcardact release "$cb" > /dev/null || echo "release failed"
    [ ! -e "$ENDED" ] && mkdir -p "$(dirname "$ENDED")" && line "$cb" 0 blocked blocked "{\"reason\":\"build: it failed\"}" > "$ENDED" && stdb pickindex ended rewrite || exit 8
    echo "archived: [$(redtests $'"'"'c7\nc8'"'"')]"; rm -f "$ENDED" && stdb pickindex ended rewrite || exit 8
    turnpick; kill "$p7" "$p8"; wait'
  # Bugs the held and archived lines catch: redtests() ignored .held for an entry whose card is still set (a retried
  # card the owner then held), or read no ended list (the retried card's lines archived), and gave the slot beyond the
  # cap to a card that testpick() would not take.
  [ "$(cat "$T/$CASE/run.out")" = $'blocked: []\nretried: ["b.test"] [1]\nheld: true []\narchived: []\nstarted: issue 0' ] \
    || fail "cap 2 held by c7 and c8 waiting for main on b.test: two, the b.test card cb blocked (redtests c7 c8), then retry cb and turnask(), cb held, then released with its lines in the ended list, then those lines gone and turnpick(): not nothing while blocked, an ask for b.test once given back, nothing while held, nothing once archived, one start: $(cat "$T/$CASE/run.out")"
}

# Issue 1581. Bug it catches: the turn gave jq the open list, bodies and all, as one argument; over 128 KiB Linux
# refuses it, jq never started, and no seat account of an open issue was asked for while a seat was at the guard.
# Here #13 has a 140 KiB body; the record keeps seats for #7 (open) and #8 (not open), so only 7 is named.
t_seatissuesbig() {
  setup "[$(issue 7 2026-11-01), $(issue 13 2026-11-04)]"
  jq -c 'map(if .number == 13 then .body = ("x" * 143360) else . end)' "$STUB/issues.json" > "$STUB/i.new" && mv "$STUB/i.new" "$STUB/issues.json"
  [ "$(wc -c < "$STUB/issues.json")" -gt 131072 ] || fail "the open list over 128 KiB was not made"
  fx_in 'seatissues "{\"cards\": {\"7\": {}, \"8\": {}}}" "$(asked)"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 7 ] || fail "with the open list over 128 KiB, the seats of open #7 were not named (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Keeping only the default login made each named account ask the database again in a card's subshell.
t_turnlimitcache() {
  reviewacctsetup '[]'
  jq -cn 'now | todate as $t | {time:$t, account:"first", pct:10}, {time:$t, account:"second", pct:95}' > "$ST/limit.jsonl"
  fx_in 'stdbkeeps
    CONVEYOR_STDB_DIRECT=1 PYMOD="raise SystemExit(1)"
    ACCT=first ending
    ACCT=second ending'
  [ "$RC" = 0 ] && [ "$(jq -cs 'map(.limit)' "$T/$CASE/run.out")" = '[10,95]' ] \
    || fail "named accounts lost their saved readings with the database offline: $(cat "$T/$CASE/run.out")"
}

# Issue 1569. Bug it catches: turnask() gave the open list, bodies and all, to the seat lookup as one argument; over
# 128 KiB (here #13's 140 KiB body) jq did not start, and the turn never asked for the account of #10's own reviewer,
# so pick saw no reading of it. #10's reviewer is Claude on the second account (95 %), the project's is Codex: only the
# seat lookup reads that account, so a reading of it in the limit record shows turnask() asked for #10's seat. The
# turn is called whole (turnask() through guardread), not seatissues() alone, which t_seatissuesbig covers. The setup
# is reviewacctsetup's (reviewacct.test.sh's, in helpers/reviewacct.sh, which this file sources).
# Bug it catches too: reading() gave the limit command a fixed 30 s, so on a busy machine (the full test, 8 files at
# once) the question could be cut off with no reading kept. The turn runs at load factor 3, as on a machine at the
# most load, and the timeout() wrapper records the limit each question got: 90 s (30 s times 3). (The failure once
# recorded for this case had another cause: the fixture left bhold unset, so under set -u turnask() stopped before it
# reached guardread; the fixture now sets bhold= with the turn's other locals.)
t_turnaskbig() {
  reviewacctsetup "[$(issue 10 2026-01-04), $(issue 13 2026-01-05)]"
  ctl reviewer default >/dev/null; ctl review-account second >/dev/null; ctl card 10 reviewer claude-sonnet-5-5 >/dev/null
  jq -c 'map(if .number == 13 then .body = ("x" * 143360) else . end)' "$STUB/issues.json" > "$STUB/i.new" && mv "$STUB/i.new" "$STUB/issues.json"
  [ "$(wc -c < "$STUB/issues.json")" -gt 131072 ] || fail "the open list over 128 KiB was not made"
  fx_in 'export CONVEYOR_LOAD_FACTOR=3; timeout() { [ "${4:-}" != "$LIMIT_CMD" ] || echo "$1" >> "$STUB/limsec"; command timeout "$@"; }
    declare -A shuts=() mine=() took=(); cap=1 building=0 now=running inuse=0 running=0 sampled=$SECONDS old= nopack= nocli= mhold= bhold= guard=1 waits= issues= ctl=$(ctl)
    asked >/dev/null || exit 1
    turnask >/dev/null; echo "${#issues}"; ACCT=second lastread | jq -r .pct'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = 95 ] && [ "$(sed -n '$!p' "$T/$CASE/run.out" | tail -n 1)" -gt 131072 ] \
    || fail "turnask() with an open list over 128 KiB did not ask for the seat of #10 (exit $RC): $(tail -c 400 "$T/$CASE/run.out")"
  [ -s "$STUB/limsec" ] && [ "$(sort -u "$STUB/limsec")" = 90 ] \
    || fail "at load factor 3 the limit questions did not get 90 s each: $(tr '\n' ' ' < "$STUB/limsec" 2>/dev/null)"
}

# Bug it catches: reading fresh (a card's after reading, lib/cardland.sh) waited a fixed 40 s for an asker already at
# the limit question, while at load factor 3 that question has 90 s (t_turnaskbig): the waiter gave up first and the
# card ended with no after reading. t_turnaskbig asks through guardread ask, which takes the lock with no wait, so it
# does not reach this wait. The flock() wrapper records the wait reading fresh gives the limit lock (fd 7): 100 s, the
# 90 s question and 10 s more. The lock is free here, so the real flock takes it at once and the reading is kept.
t_readingfreshwait() {
  setup "[$(issue 5 2026-01-01)]"
  export CONVEYOR_LIMIT_CMD='echo "{\"seven_day\":{\"utilization\":42}}"'
  fx_in 'export CONVEYOR_LOAD_FACTOR=3; flock() { [ "$1 ${3:-}" != "-w 7" ] || echo "$2" >> "$STUB/waitsec"; command flock "$@"; }
    reading fresh; lastread | jq -r .pct'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = 42 ] || fail "reading fresh kept no reading (exit $RC): $(tail -c 400 "$T/$CASE/run.out")"
  [ "$(cat "$STUB/waitsec" 2>/dev/null)" = 100 ] \
    || fail "at load factor 3 reading fresh gave the limit lock a wait limit of $(tr '\n' ' ' < "$STUB/waitsec" 2>/dev/null) s, not 100 s"
}

# Bug it catches (E1): TAREDTITLE used `| strings`, which yielded empty instead of false for a null file (or null
# title), so testcardact's mark dropped pre-upgrade held cards with no file (such as review follow-ups) from cards.json
# on `control hold` or `control release`.
t_redholdnullfile() {
  setup '[]'
  local id1=c20260101T000001-main-0 id2=c20260101T000002-main-0 id3=c20260101T000003-main-0
  mkdir -p "$ST/testactions"
  jq -cn --arg a "$id1" --arg b "$id2" --arg c "$id3" '{cards: [
    {id: $a, file: null, title: "Fix the long line", held: true, card: null},
    {id: $b, file: null, title: "Fix a.test on main", held: true, card: null},
    {id: $c, file: "a.test", title: null, held: true, card: null}
  ]}' > "$ST/testactions/cards.json" || fail "fixture cards.json write failed"
  loop control hold "$id1" > /dev/null || fail "control hold $id1 failed"
  jq -e --arg a "$id1" '.cards | any(.id == $a and .foreman == false and .held == true)' "$ST/testactions/cards.json" > /dev/null \
    || fail "control hold dropped or mis-marked pre-upgrade held card with null file: $(cat "$ST/testactions/cards.json")"
  loop control release "$id1" "$id2" "$id3" > /dev/null || fail "control release failed"
  jq -e --arg a "$id1" --arg b "$id2" --arg c "$id3" '
    (.cards | length) == 3
    and (.cards | all(.foreman == false and (has("held") | not)))
    and (.cards | map(.id) == [$a, $b, $c])
  ' "$ST/testactions/cards.json" > /dev/null \
    || fail "control release dropped or mis-marked pre-upgrade held cards with null file/title: $(cat "$ST/testactions/cards.json")"
}

# Bug it catches (review E1): capred() checked only MAINRED's .reds[].card, so a Foreman Tests page card filed to
# repair main (redtacard(), picked beyond the cap by redtests() while cards in mainWait fill the cap) waited for room
# under the cap in caphold(), deadlocking against the mainWait cards. Here main is red on two entries
# (a.test whose fix card landed, and b.test whose fix card is open) and c9 holds the one cap slot: a non-repair Tests
# page card for b.test is still held, while a Foreman repair card for b.test skips caphold().
t_redcapta() {
  ckpt ready_to_land
  local now; now=$(date -u +%FT%TZ)
  jq -cn --arg t "$now" --arg r "${R##*/}" '{card: "c_done", issue: 0, step: "landed", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: $r}' >> "$ST/cards.jsonl"
  jq -cn --arg t "$now" --arg r "${R##*/}" '{card: "c_open", issue: 0, step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: $r}' >> "$ST/cards.jsonl"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 3; me=$BASHPID
    jq -c ".pid = $me" "$FXWT.claim" > "$FXWT.claim.new" && mv -f "$FXWT.claim.new" "$FXWT.claim" && tested "$FXWT" || exit 3
    s=$(git rev-parse HEAD); mkdir -p "${TACARDS%/*}"
    jq -cn --arg s "$s" "{reds:[{sha:\$s,cases:[{case:\"a.test: t1\"}],card:\"c_done\"},{sha:\$s,cases:[{case:\"b.test: t2\"}],card:\"c_open\"}]}" > "$MAINRED"
    LOOPCARD=1 LIVE=0.1 ats="$me c7"$'"'"'\n'"'"'"$me c9"
    holdseen=""; wakeloop() { capfree "$ats" 1; [ -z "${ch_chk:-}" ] || [ ! -e "$FXWT.capheld" ] || { holdseen=yes; rm -f "$FXWT.capheld"; }; }
    # Non-repair Tests page card (Speed up): still held by caphold() while c9 holds the cap.
    jq -cn "{cards:[{file:\"b.test\",title:\"Speed up b.test\",card:\"c7\",foreman:true}]}" > "$TACARDS"
    ch_chk=1; caphold c7 0 "$FXWT" land; ch_chk=""; echo "opt-hold: ${holdseen:-no}"
    jq -cn "{cards:[{file:\"b.test\",title:\"Fix b.test on main\",card:\"c7\",foreman:true}]}" > "$TACARDS"
    holdseen=""; ch_chk=1; caphold c7 0 "$FXWT" land; ch_chk=""; echo "rep-hold: ${holdseen:-no} capheld=$([ -e "$FXWT.capheld" ] && echo yes || echo no)"'
  grep -qx 'opt-hold: yes' "$T/$CASE/run.out" \
    || fail "non-repair Tests page card c7 skipped the cap wait while c9 held the slot: $(cat "$T/$CASE/run.out")"
  grep -qx 'rep-hold: no capheld=no' "$T/$CASE/run.out" \
    || fail "Foreman Tests page repair card c7 was held by caphold() while c9 held the slot: $(cat "$T/$CASE/run.out")"
}

# A different BASHPID at the jq redirect lost both writes even though caphold returned success.
t_capwaitsave() {
  ckpt ready_to_land
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'LOOPCARD=1
    waitfile=$CARDS/c7.waits.cap
    wakeloop() {
      jq -e ".name == \"cap\" and .sec == 0 and (.since | type == \"number\")" "$waitfile" || exit 2
      rm -f "$FXWT.capheld"
    }
    caphold c7 7 "$FXWT" land
    jq -e ".name == \"cap\" and (.sec | type == \"number\") and .sec >= 0 and (has(\"since\") | not)" "$waitfile"'
  [ "$RC" = 0 ] || fail "cap wait was not saved on open and close: $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h030d77a10099. Bug it catches: when an active card waits for a queued dependency (urgent) and a
# main-red or push fix card is also queued, turnpick() tried ONLY=$urgent first and pick() skips redpick() when ONLY is
# set, so #9 started ahead of the push fix card both at the cap and below it.
t_redbeforeurgent() {
  setup "[$(issue 9 2026-01-01)]"
  local sha=3333333333333333333333333333333333333333 sha2=4444444444444444444444444444444444444444
  # #9 is a retried dependency that an active card waits on (urgent), so ONLY=$urgent pick retried qualifies for #9.
  jq -cn '{card: "c20260101T000000-r-9", issue: 9, step: "blocked", time: "2026-01-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: "r"}' > "$ST/retried.jsonl"
  jq -cn --arg s "$sha" --arg s2 "$sha2" '{reds: [{sha: $s, push: {check: "checks.sh", last: "failed"}, cases: [], card: null},
    {sha: $s2, push: {check: "checks.sh", last: "failed"}, cases: [], card: null}]}' > "$ST/mainred.json"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 8; cardrun() { echo "started: $1 $2"; }
    declare -A mine=() took=() ranon=()
    asking=1 urgent="[9]" red="'"$sha"'" redtc="" building=1 cap=1 left=5 pct="" running=1 serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=$(cat "$STUB/issues.json")
    turnpick; wait
    asking=1 urgent="[9]" red="'"$sha2"'" redtc="" building=1 cap=2 left=5 pct="" running=1 serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=$(cat "$STUB/issues.json")
    turnpick; wait'
  [ "$(st 'select(.step == "picked") | {issue, mainRed, beyond}' | jq -cs .)" \
    = "[{\"issue\":0,\"mainRed\":\"$sha\",\"beyond\":\"main is red\"},{\"issue\":0,\"mainRed\":\"$sha2\",\"beyond\":null}]" ] \
    || fail "with urgent=[9] and push fix cards queued, turnpick() did not pick the push fix card first at cap and below cap: $(st 'select(.step == "picked")' | jq -cs .) $(cat "$T/$CASE/run.out")"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine (28), each by a direct call of the function that had the fault:
# the slot beyond the cap (redtests(), lib/pick.sh), the pick after the same-file check (pick(), overlap(), ovlrel() in
# lib/relfix.sh) and a paused pick's end of a lost release run (relpaused(), lib/pick.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh" # tcadd: the record of the cards with no GitHub issue
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh" # cardrecline()

# Self-heals entry h5b3b634e0177. Bug it catches: the engine's own main-red fix card (cfix, named in MAINRED) was
# building in the slot beyond the cap, with no mainWait, and redtests() read only the Foreman's cards of the Tests
# page, so it gave the Foreman's fix for the same failing file a second slot beyond the cap. c7 waits for main on
# b.test. With no engine fix in MAINRED, the Foreman's fix still gets the slot.
t_h28redtwo() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 8
    tcadd b.test "Tests page: b.test" "b body" "" > /dev/null || exit 8
    jq -c ".cards[0].foreman = true" "$TACARDS" > "$TACARDS.new" && mv -f "$TACARDS.new" "$TACARDS" || exit 8
    mkdir -p "$CARDS" && echo "{\"mainWait\": {\"cases\": [\"b.test: two\"]}}" > "$CARDS/c7.live" && echo "{}" > "$CARDS/cfix.live" || exit 8
    echo "{\"reds\": [{\"sha\": \"abc\", \"card\": \"cfix\", \"cases\": [{\"case\": \"b.test: two\"}]}]}" > "$MAINRED" || exit 8
    echo "engine fix building: [$(redtests $'"'"'c7\ncfix'"'"')]"
    rm -f "$MAINRED"; echo "no engine fix: [$(redtests $'"'"'c7\ncfix'"'"')]"'
  [ "$(cat "$T/$CASE/run.out")" = $'engine fix building: []\nno engine fix: [["b.test"]]' ] \
    || fail "redtests c7 cfix, c7 waiting for main on b.test: two, the engine's fix cfix building, then with no MAINRED: not nothing, then b.test (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: redtests() split the card records with jq's splits(), a regular expression whose time grows with the
# square of the text. With a real project's records it ran for an hour, and the loop picked and pushed nothing in that
# time. stdb and pickended() stand in for records of 6 MB; the limit is far above what a plain split needs (under 1 s).
t_h28redbig() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 8
    tcadd b.test "Tests page: b.test" "b body" "" > /dev/null || exit 8
    jq -c ".cards[0].foreman = true" "$TACARDS" > "$TACARDS.new" && mv -f "$TACARDS.new" "$TACARDS" || exit 8
    mkdir -p "$CARDS" && echo "{\"mainWait\": {\"cases\": [\"b.test: two\"]}}" > "$CARDS/c7.live" || exit 8
    jq -nc "range(4000) | {card: \"old\(.)\", issue: 0, step: \"landed\", reason: (\"x\" * 1500)}" > "$CARDS/big" || exit 8
    stdb() { cat "$CARDS/big"; }; pickended() { :; }
    wait_run "redtests c7" 30
    echo "rc=$rc got: [$out]"'
  [ "$(cat "$T/$CASE/run.out")" = 'rc=0 got: [["b.test"]]' ] \
    || fail "redtests c7 with records of 6 MB, c7 waiting for main on b.test: two, did not give b.test within 30 s (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry hb9d0e95d08cd. Bug it catches: the loop's turn (turnpick(), lib/run.sh) read control, the same-file
# check judged #21 alone (one free slot, #4's card on the belt), and `control hold 21` landed while the check ran; the
# pick after it passed #21 over and started #5, which the check never judged. The hold is made by the check's own
# command, so it lands at that point; turnpick() must hand the judged issues (JUDGED) to the pick. Now the turn waits.
t_h28heldjudged() {
  setup "[$(issue 21 2026-01-01 P1),$(issue 5 2026-01-02 P1)]"
  cardrecline c1-4 4 picked 2026-11-01T00:00:00Z
  # shellcheck disable=SC2016 # $STUB expanded by the check's command; the hold's paths are this case's, expanded here
  printf '%s\n' 'sed -n "/^# The queued issues$/,/^# The cards on the belt$/p" | grep -oE "^#[0-9]+" | tr "\n" " " >> "$STUB/judged"' \
    "CONVEYOR_MAIN='$R' CONVEYOR_CARDS='$T/$CASE/cards' bash '$SRC/conveyor.sh' control hold 21 > /dev/null 2>&1" 'echo NONE' > "$STUB/judge"
  export CONVEYOR_OVERLAP_CMD='. "$STUB/judge"'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" && declare -A mine=() ranon=(); cardrun() { echo "started $2"; }; pushmid() { :; }
    asking=1 urgent= red= building=1 cap=2 left=-1 pct= running=0 serve=1 pusher= started=0 ctl=$(ctl) issues=$(asked)
    waits= picked=; turnpick; echo "turnpick $? waits=$waits"; wait'
  unset CONVEYOR_OVERLAP_CMD
  [ "$(cat "$STUB/judged" 2>/dev/null)" = '#21 ' ] && [ "$(jq -c .held "$ST/control.json")" = '[21]' ] \
    && grep -qx 'turnpick 1 waits=1' "$T/$CASE/run.out" && ! grep -q '^started' "$T/$CASE/run.out" \
    || fail "#21 judged alone, then held during the check: the turn did not wait, or started a card (exit $RC, judged '$(cat "$STUB/judged" 2>/dev/null)', held $(jq -c .held "$ST/control.json")): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry hd388c73548fe. Bug it catches: the belt was paused, and the release run's process died before it
# wrote its end; the paused pick returned before rellimit(), the only writer of that end, so the record said running
# for the whole pause. The paused pick now writes it ended (stopped), with why.
t_h28pausedgone() {
  setup "[$(issue 7 2026-01-01)]"
  local dead run=$T/$CASE/cards/release/run.json
  true & dead=$!; wait "$dead"
  mkdir -p "${run%/*}" && jq -n --argjson p "$dead" '{kind: "release", step: "release-prep", version: "1.1.0", since: "2026-11-19T09:00:00Z",
    ended: null, state: "running", restarted: null, sha: "abc", pid: $p, reasons: []}' > "$run" || fail "the fixture could not be made"
  loop control pause > /dev/null || fail "control pause was refused"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" && locked pick "" "" "$(cat "$STUB/issues.json")"'
  jq -e '.state == "stopped" and (.ended | type) == "string" and (.reasons | index("its process ended before it wrote its end: the run was lost, and must start again") != null)' "$run" > /dev/null \
    || fail "the paused pick left the record of the release run of the gone pid $dead running (exit $RC): $(cat "$run") $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h8cecfcb68914. Bug it catches: OVL_SEEN marked each issue judged against the belt alone, so #2 and
# #4, judged in two batches ({2,3}, then {4,5}), were never compared, and a batch of {2,4} made no call: both started
# side by side. The third check now asks the model with #2 and #4 together. #1's card is on the belt.
t_h28pairs() {
  setup "[$(issue 2 2026-01-01 P1),$(issue 3 2026-01-02 P1),$(issue 4 2026-01-03 P1),$(issue 5 2026-01-04 P1)]"
  cardrecline c1-1 1 picked 2026-11-01T00:00:00Z
  # shellcheck disable=SC2016 # expanded by the check's command
  printf '%s\n' 'cat > "$STUB/asked"' 'echo NONE' > "$STUB/judge"; export CONVEYOR_OVERLAP_CMD='. "$STUB/judge"'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" && c=$(ctl) && is=$(asked) || exit 8
    for b in "2 3" "4 5" "2 4"; do rm -f "$STUB/asked"
      overlap "$(jq -c --arg b " $b " "map(select(.number as \$n | \$b | contains(\" \(\$n) \")))" <<<"$is")" "" "$c" 2
      echo "$b: $([ -e "$STUB/asked" ] && echo asked || echo none)"; done'
  unset CONVEYOR_OVERLAP_CMD
  [ "$(cat "$T/$CASE/run.out")" = $'2 3: asked\n4 5: asked\n2 4: asked' ] && grep -q '#2' "$STUB/asked" && grep -q '#4' "$STUB/asked" \
    || fail "the checks of {2,3}, {4,5}, then {2,4} against #1's card: the last did not ask with #2 and #4 (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry had5d05535270. Bug it catches: in `run --only 6,7`, the owner released a new text of #8 (outside
# the list) while the same-file check ran; ovlrel() set OVLN to 0 for it, and the turn started neither #6 nor #7. #8's
# text still reaches OVL for rehold(). Without --only, the same release still stops the turn's picks.
t_h28onlyrel() {
  setup "[$(issue 6 2026-01-01 P1),$(issue 7 2026-01-02 P1),$(issue 8 2026-01-03 P1 | jq -c '.authorAssociation = "NONE" | .author = {login: "o8"}')]" # #8 an outsider's: a release keeps its text
  loop control hold 8 > /dev/null && cp "$ST/control.json" "$STUB/before.json" && loop control release 8 > /dev/null \
    || fail "control hold 8, then release 8, was refused"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" && o=$(cat "$STUB/before.json") && is=$(asked) || exit 8
    OVL=$is OVLN=2 waits=; ONLY="[6,7]" ovlrel "$o" bk "[]" 2>/dev/null; echo "only: $OVLN [$waits]"
    OVL=$is OVLN=2 waits=; ovlrel "$o" bk "[]" 2>/dev/null; echo "all: $OVLN [$waits]"'
  [ "$(cat "$T/$CASE/run.out")" = $'only: 2 []\nall: 0 [1]' ] \
    || fail "the release of #8 during the check: under --only 6,7 the picks did not go on, or without it they were not stopped (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry he5a7360f73ae. Bug it catches: on a paused belt while a machine hold stands, turnask() skips the pick
# so pickrun() never reaches relpaused(), leaving a dead release run marked running until the hold clears. turnopen()
# now reaps a dead release run on every turn beside fullreap().
t_h28mholdgone() {
  setup "[$(issue 7 2026-01-01)]"
  local dead run=$T/$CASE/cards/release/run.json
  true & dead=$!; wait "$dead"
  mkdir -p "${run%/*}" && jq -n --argjson p "$dead" '{kind: "release", step: "release-prep", version: "1.1.0", since: "2026-11-19T09:00:00Z",
    ended: null, state: "running", restarted: null, sha: "abc", pid: $p, reasons: []}' > "$run" || fail "the fixture could not be made"
  loop control pause > /dev/null || fail "control pause was refused"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 8
    machineheld() { echo "the machine hold stands"; }; pushturn() { :; }; askjob() { :; }
    serve="" nopack="" pusher="" htold="" told="" lim="" base=5 cap=5 ttook=0 rtried=0 atried=0
    turnopen; echo "now=$now mhold=$mhold"'
  [ "$RC" = 0 ] && grep -qx 'now=paused mhold=the machine hold stands' "$T/$CASE/run.out" \
    && jq -e '.state == "stopped" and (.ended | type) == "string" and (.reasons | index("its process ended before it wrote its end: the run was lost, and must start again") != null)' "$run" > /dev/null \
    || fail "turnopen() on a paused belt with a machine hold left the dead release run (pid $dead) marked running (exit $RC): $(cat "$run") $(cat "$T/$CASE/run.out")"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine (36), its review's findings on the lanes, each by a direct call of
# the function that had the fault: the now pick (pick(), lib/pickserver.sh), the pick after a lower cap
# (lanesame(), lib/cardlanes.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh" # heldline()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ctlrec.sh" # ctlset()

h36redsetup() {
  setup "[$(issue 7 2026-01-01),$(issue 8 2026-01-02)]"; : > "$ST/cards.jsonl"
  ctlset ".cap = 2 | .lanes = $1"
  loop control now 7 > /dev/null || fail "control now 7 was refused"
  jq -cn '{reds: [{sha: "1111111111111111111111111111111111111111", cases: [{case: "a.test: one", file: "a.test", by: "c1", files: [], last: ""}], card: null}]}' > "$ST/mainred.json" \
    || fail "the main-red record was not written"
}

# Both lanes are free, but a red-only plan would steal Card 1 from the ready issue.
t_h36nowredpriority() {
  h36redsetup '[["issue","red"],["test"]]'
  fx_in 'cd "$R" && TURNBUILDING=0 pick "" "" "$(asked)" "$(ctl)"'
  jq -se '[.[] | select(.step == "picked") | [.issue, .lane]] == [[7, null]]' "$ST/cards.jsonl" > /dev/null \
    || fail "expected #7 without a lane ahead of the fix: $(cat "$ST/cards.jsonl")"
}

# Bug it catches: below the cap, `control now` started the main-red fix card with no lane while the one lane for fixes
# (Card 2) was held and Card 1 took only issues, in place of the now issue #7. Then, with Card 2 free, the same pick
# takes the fix card on Card 2, and #7 had no lane.
t_h36nowredlane() {
  h36redsetup '[["issue"], ["red"]]'
  loop control now 8 > /dev/null || fail "control now 8 was refused"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" && LANESHELD="[2]" pick "" "" "$(asked)" "$(ctl)" && LANESHELD="[1]" pick "" "" "$(asked)" "$(ctl)"'
  [ "$(jq -sc '[.[] | select(.step == "picked") | {issue, lane, red: (.mainRed != null)}]' "$ST/cards.jsonl")" = '[{"issue":7,"lane":null,"red":false},{"issue":0,"lane":2,"red":true}]' ] \
    || fail "the now pick with Card 2 (fixes) held did not take #7, or with Card 2 free did not take the fix card on it (exit $RC): $(jq -sc '[.[] | select(.step == "picked")]' "$ST/cards.jsonl"): $(cat "$T/$CASE/run.out")"
}

# The cap went from 2 to 1 between the lane read and the pick, with both
# lanes for issues and no card on the belt. Card 1 was still free (pickcap()), but lanesame() refused the lower cap
# because no free lane of the plan was open, so the pick took nothing. #7 is picked now.
t_h36lanecapnarrow() {
  setup "[$(issue 7 2026-01-01),$(issue 8 2026-01-02)]"
  ctlset '.cap = 2 | .lanes = [["issue"], ["issue"]]'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" && c=$(ctl) && is=$(asked) || exit 8
    locked control cap 1 > /dev/null || exit 7
    LANESHELD="[]" TURNBUILDING=0 pick "" "" "$is" "$c"'
  [ "$(jq -s '[.[] | select(.step == "picked" and .issue == 7)] | length' "$ST/cards.jsonl")" = 1 ] \
    || fail "the cap lowered from 2 to 1 after the check of #7 and #8, both lanes for issues, Card 1 free, held the pick of #7 (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry hb27951f5e6a5. Bug it catches (lanesame(), lib/cardlanes.sh): lowering cap from 2 to 1 on lanes
# [[], ["issue"]] leaves lanes [[]], so lanekey() returns null and lanesame() rejected the pick even though Card 1 stayed
# open and free. #7 must be picked now.
t_h36lanecapopen() {
  setup "[$(issue 7 2026-01-01),$(issue 8 2026-01-02)]"
  ctlset '.cap = 2 | .lanes = [[], ["issue"]]'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" && c=$(ctl) && is=$(asked) || exit 8
    locked control cap 1 > /dev/null || exit 7
    LANESHELD="[]" TURNBUILDING=0 pick "" "" "$is" "$c"'
  [ "$(jq -s '[.[] | select(.step == "picked" and .issue == 7)] | length' "$ST/cards.jsonl")" = 1 ] \
    || fail "the cap lowered from 2 to 1 on [[],[\"issue\"]], dropping the only lane with a kind, held the pick of #7 (exit $RC): $(cat "$T/$CASE/run.out")"
}

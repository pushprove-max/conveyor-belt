#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine (36), each by a direct call of the function that had the fault:
# paused picks, priority picks and changes to the lane cap.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pickplan.sh" # ppcards()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ctlrec.sh" # ctlset()

# Self-heals entry he0df6fb03220. Bug it catches: with GitHub's limit for the account used up ($ST/ghlimit), a paused
# pick started the release's notes card cN through the paused pick, which never read the limit. It now takes no card
# until the limit resets; with the limit gone, the same pick takes cN (so the fixture does let it through).
t_h36pauselimit() {
  local cN=c20261130T035131-r-0
  setup '[]'
  printf '%s\n' "$cN 2026-11-30T03:51:31Z" | ppcards
  mkdir -p "$T/$CASE/cards/release" && jq -cn --arg n "$cN" '{kind: "release", step: "release-prep", version: "1.1.0", ended: "2026-11-30T03:51:31Z", state: "waiting", restarted: null, notes: {card: $n, then: "prep", mode: null, machine: null}}' > "$T/$CASE/cards/release/run.json" \
    && loop control pause > /dev/null || fail "the release record or control pause was refused"
  jq -cn '{until: (now + 3600 | todate)}' > "$ST/ghlimit" || fail "ghlimit could not be written"
  fx_in 'echo "limit: [$(pick "" "" "")]"; rm -f "$GHLIMIT"; echo "reset: [$(pick "" "" "")]"'
  grep -qx 'limit: \[\]' "$T/$CASE/run.out" && grep -q "^reset: \[c" "$T/$CASE/run.out" \
    && [ "$(jq -s '[.[] | select(.step == "picked")] | length' "$ST/cards.jsonl")" = 1 ] \
    || fail "paused, with GitHub's limit used up, the pick took the notes card $cN, or took none once the limit was gone (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry he2bb40c7a188. Bug it catches: below the cap, the now pick (`control now 7`) skipped the main-red
# fix card (redpick()), so #7 took the free slot ahead of the fix, which the order of the picks puts first
# (conveyor/README.md, `now`). The now pick below the cap now takes the fix card.
t_h36nowred() {
  setup "[$(issue 7 2026-01-01)]"
  loop control now 7 > /dev/null || fail "control now 7 was refused"
  jq -cn '{reds: [{sha: "1111111111111111111111111111111111111111", cases: [{case: "a.test: one", file: "a.test", by: "c1", files: [], last: ""}], card: null}]}' > "$ST/mainred.json" \
    || fail "the main-red record was not written"
  fx_in 'cd "$R" && TURNBUILDING=0 pick "" "" "$(asked)" "$(ctl)"'
  [ "$(jq -sc '[.[] | select(.step == "picked") | {issue, red: (.mainRed != null)}]' "$ST/cards.jsonl")" = '[{"issue":0,"red":true}]' ] \
    || fail "the now pick below the cap, main red, did not take the fix card ahead of #7 (exit $RC): $(jq -sc '[.[] | select(.step == "picked")]' "$ST/cards.jsonl"): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h16b88619d610. Bug it catches: the cap went from 2 to 1 between the turn's lane read and its
# pick, with Card 1's lane for issues and no card on the belt. A slot was still free (pickcap()), but the lanes' key
# (lanekey(), lib/cardlanes.sh) held the cap, so the pick said the lanes changed and took nothing. #7 is picked now.
t_h36lanecaplow() {
  setup "[$(issue 7 2026-01-01)]"
  ctlset '.cap = 2 | .lanes = [["issue"], []]'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" && c=$(ctl) && is=$(asked) || exit 8
    locked control cap 1 > /dev/null || exit 7
    LANESHELD="[]" TURNBUILDING=0 pick "" "" "$is" "$c"'
  [ "$(jq -s '[.[] | select(.step == "picked" and .issue == 7)] | length' "$ST/cards.jsonl")" = 1 ] \
    || fail "the cap lowered from 2 to 1 after the check, a slot free, held the pick of #7 (exit $RC): $(cat "$T/$CASE/run.out")"
}

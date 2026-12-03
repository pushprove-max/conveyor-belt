#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the dollar limits (usdstop(), lib/records.sh) of a card whose step lines carry the token count of one
# CLI, or none, as a session writes it (lib/agy.sh, lib/session.sh). The step lines, cards and sessions are
# records.test.sh's helpers (usdline, usdcard, usdsession), which the runner loads beside this file.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh"

# Bug: the record check refused a tokens object with one CLI's count ({"claude": n}, {"codex": n}) or none ({}), so
# the card's steps had no known cost, its dollar limits were not checked and a card past its limit started a session.
t_usdtokens() {
  setup '[]'; echo "echo ran >> '$STUB/ran'" > "$STUB/build"
  loop control rules cardusd=5 issueusd=off >/dev/null || fail "the rules could not be set"
  usdcard 7 c7-7
  local f=$T/$CASE/lines
  usdline c7-7 7 build 4 "$f"; usdline c7-7 7 review 2 "$f"; usdline c7-7 7 fix 0 "$f"
  jq -c '.tokens = {build: {claude: .tokens.claude}, review: {codex: .tokens.claude}, fix: {}}[.step]' "$f" >> "$ST/cards.jsonl" \
    || fail "the one-CLI step lines could not be written"
  usdsession 7 c7-7 fix
  [ "$(st 'select(.card == "c7-7" and .step == "blocked") | .reason')" = 'fix: stopped at the dollar limit of the card: it spent $6 of $5' ] && [ ! -e "$STUB/ran" ] \
    && ! grep -q 'dollar limits were not checked' "$T/$CASE/run.out" \
    || fail "a card whose steps carry one CLI's token count, or none, and spent \$6 at cardusd 5 was not stopped at its limit: $(cat "$T/$CASE/run.out") $(st 'select(.step == "blocked") | .reason')"
}

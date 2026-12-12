#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: the ranges of each UI child of a plan's batch as `conveyor.sh plan list` gives them to the Board's
# Mockup control map (planbatch(), lib/planrun.sh; pfuiranges(), commands/plan-file.sh): read by the filing's own
# reader, in the mockup the batch names.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The case helpers: pf_setup, pf_batch, pf_plain, pf_round, pf_nowrite and pf_journal.
. "$(dirname "${BASH_SOURCE[0]}")/helpers/planfile.sh"

# Bug it catches: the Board read a batch's ranges again and checked them against the newest mockup, so a batch drafted
# against the mockup ui (5 lines) with `Mockup lines: M1-5`, then a mockup v2 of 2 lines saved, showed a refusal the
# filing never gives (it checks the mockup the batch names). plan list must give ranges read in ui, and its name; and a
# range past ui's last line the filing's own refusal.
t_planbatchranges() {
  local x
  pf_setup
  printf '%s\n' '<html>' '<button>Go</button>' > "$T/$CASE/v2.html"
  loop plan artifact "$PFID" mockup v2 "$T/$CASE/v2.html" > /dev/null || fail "the second mockup could not be stored"
  x=$(loop plan list | jq -c '.[0] | [(.mockups | map(.name)), [.batch[] | .batchMockup, .mockupRanges]]')
  [ "$x" = '[["ui","v2"],["ui",null,"ui",null,"ui",[[1,5]]]]' ] \
    || fail "plan list did not give @3's ranges read in the mockup its batch names, with that name: $x"
  pf_batch "$PFB2" "${PFB3/'Mockup lines: M1-5'/'Mockup lines: M1-6'}"
  x=$(loop plan list | jq -r '.[0].batch[2].mockupRanges')
  [ "$x" = 'conveyor: planissues: issue 3: "Mockup lines: M1-6": the range M1-6 is not within lines 1 to 5 of the mockup, first line first; nothing filed' ] \
    || fail "plan list did not give the filing's refusal of a range past the last line of the batch's mockup: $x"
}

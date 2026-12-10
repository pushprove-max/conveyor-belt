#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases: the grouping of failed cases by the area of their test file (lib/areabatch.sh), through the full test's
# fix issues (fullfix(), lib/fulltest.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: a bundle of one area must hold at most 10 cases, in the order fullfix() is given them. A grouping
# that put all 11 cases of the area other in one issue, lost the eleventh, or did not keep that order files other
# issues than fullfix() filed before the grouping moved to lib/areabatch.sh.
t_fullfixbatch() {
  setup '[]'
  fx_in 'for i in $(seq -w 1 11); do jq -cn --arg c "c$i.test: breaks" '\''{case: $c, line: "x", runs: ["failed"], cause: "c"}'\''; done > "$STUB/fix" && fullfix 0123456789abcdef "$STUB/fix"'
  [ "$RC" = 0 ] && [ "$(jq -sc 'map(.title)' "$STUB/filed")" = '["Full test suite fails: 10 cases in other at 0123456789ab","Full test suite fails: 1 cases in other at 0123456789ab"]' ] \
    && [ "$(jq -sc 'map([.body | scan("(?m)^Case: (c[0-9]+)") | .[0]] | join(","))' "$STUB/filed")" = '["c01,c02,c03,c04,c05,c06,c07,c08,c09,c10","c11"]' ] \
    && [ "$(jq -c 'map(.issue) | unique' "$T/$CASE/run.out")" = '[100101,100102]' ] \
    || fail "11 failed cases of the area other did not go to 2 issues of 10 and 1 in their order (rc $RC): $(cat "$T/$CASE/run.out" "$STUB/filed" 2>&1)"
}

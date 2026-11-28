# SPDX-License-Identifier: Apache-2.0
# shellcheck shell=bash
# loadlimit for the test files outside the engine's cases (the pack's .conveyor/*.test.sh, the Board's and the
# Foreman's): the same function, by the same name and code, as in conveyor/tests/lib.sh. Sourced, never run.
# It lives in a tests/ folder, as conveyor/foreman/tests/casesreport-helper.sh does, so the pack's test patterns take it
# for a test file: the bug-card check puts a change's test files alone on main's code, and a helper they source from
# outside such a folder (.conveyor/test-share.sh) is main's there, so a test file that sourced loadlimit from one failed
# on the missing function, not on the bug. Its name holds `helper`, so a card's run does not run it as a test.

# The load factor of the test run (CONVEYOR_LOAD_FACTOR, held between 1 and 3; when unset, a run by hand, the
# machine's own), read by conveyor/lib/loadfactor.sh loadfactor() as conveyor/tests/lib.sh reads it for the engine's
# cases: a by-hand run on a busy machine kept the limits of an idle one.
# shellcheck source=conveyor/lib/portable.sh
. "$(dirname "${BASH_SOURCE[0]}")/../../conveyor/lib/portable.sh"
# shellcheck source=conveyor/lib/loadfactor.sh
. "$(dirname "${BASH_SOURCE[0]}")/../../conveyor/lib/loadfactor.sh"
CASE_LOAD=$(loadfactor)
# A time limit a test checks (seconds, or ms): <limit> times CASE_LOAD, rounded up, and under <below> when it is given,
# the wait the check tells a run apart from (a hang, a sleep), so on a busy machine the check still fails a run that
# waited it out; never under <limit>. The test-lint (test-lint.sh) fails a `timeout` with a fixed number.
loadlimit() { # <limit> [<below>]
  awk -v n="$1" -v f="$CASE_LOAD" -v c="${2:-0}" 'BEGIN { x = n * f; x = (x == int(x)) ? x : int(x) + 1; if (c > 0 && x >= c) x = c - 1; if (x < n) x = n; print x }'
}

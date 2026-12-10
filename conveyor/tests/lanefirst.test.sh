#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the issues the turn's same-file check judges with the lanes narrow (lanefirst(), lib/cardlanes.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bug it catches (self-heals list): lanefirst() read the queue on past each issue it took, never from its start. With
# cap 2 and lanes [["issue"], ["issue", "test"]], both free lanes first start only issue, so #5 (`Flaky test:`) is
# passed over and #6 (plain) takes lane 1; lane 2 then turns to test, and the turn's next pick starts #5, the first
# test issue of the queue, but the check judged #7 in its place. The plan is lanejq()'s, as laneovl() gives it.
t_lanefirstrescan() {
  ( eval "$(grep '^LANE' "$SRC/lib/control.sh")"; eval "$(grep '^CAP0=' "$SRC/lib/paths.sh")"; . "$SRC/lib/cardlanes.sh" || exit 1
    c='{"cap": 2, "lanes": [["issue"], ["issue", "test"]]}'
    p=$(lanejq "$c" '[]' '["issue", "test"]' '[]') || exit 1
    printf '%s\n' "$p" '5 test' '6 issue' '7 test' | lanefirst 2 "$c" '[]' ) > "$T/$CASE/got" 2>&1
  [ "$(paste -sd ' ' - < "$T/$CASE/got")" = '6 5' ] \
    || fail "lanefirst 2 on #5 (test), #6 (issue), #7 (test) with lanes issue and issue-then-test free gave '$(paste -sd ' ' - < "$T/$CASE/got")', not #6 and then #5"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases for restricted lanes.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# After #6 takes the first lane, the second must start test #5 before issue #7.
t_lanefirstrescan() {
  setup "$(jq -cs 'map(if .number == 6 then . else .title = "Flaky test: a.test.sh fails at random" end)' \
    <(issue 5 2026-01-01) <(issue 6 2026-01-02) <(issue 7 2026-01-03))"
  fx_in 'c="{\"cap\":2,\"lanes\":[[\"issue\"],[\"issue\",\"test\"]]}"
    issues=$(cat "$STUB/issues.json")
    pickquery "$issues" "" "$c" && jq ".ready[0].id" <<<"$answer" || exit 1
    LANESHELD="[1]" pickquery "$(jq "map(select(.number != 6))" <<<"$issues")" "" "$c" && jq ".ready[0].id" <<<"$answer"'
  [ "$(cat "$T/$CASE/run.out")" = $'6\n5' ] || fail "expected #6 then #5: $(cat "$T/$CASE/run.out")"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the newest run of a test file the Tests judge is told of (testfacts(), lib/testaction.sh), when a
# card's test step timed out while the file still waited for temp space (its failures' waiting, testrun.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"

# Bug it catches: a step whose time-out came while tests/x.test.sh waited for temp space names x partial (its cases
# were logged before it started) and waiting, not stopped; testfacts() read only stopped, so it told the judge x
# passed in a step where x never started. The older passing step stays the newest run, on either attempt.
t_tawaiting() {
  tasetup; local out want='{"time":"2026-11-10T00:00:00Z","run":"the test step of card c7-12 (#12)","result":"passed"}'
  jq -cn '{card: "c7-12", issue: 12, step: "test", time: "2026-11-10T00:00:00Z", result: "pass", times: {"tests/x.test.sh": 2}}' >> "$ST/cards.jsonl"
  # The last attempt timed out in tests/z.test.sh while x waited; tests/y.test.sh failed on both attempts.
  jq -cn '{card: "c8-13", issue: 13, step: "test", time: "2026-11-11T00:00:00Z", result: "fail", partial: ["tests/x.test.sh"],
    failures: {files: [{file: "tests/y.test.sh", cases: []}], timeout: {sec: 600, file: "tests/z.test.sh"}, stopped: ["tests/z.test.sh"], waiting: ["tests/x.test.sh"]},
    rerun: {failures: {files: [{file: "tests/y.test.sh", cases: []}], timeout: null}}}' >> "$ST/cards.jsonl"
  out=$(tanewest)
  [ "$out" = "$want" ] || fail "testfacts tests/x.test.sh, a step (11-11) naming it partial whose last attempt's waiting names it: the newest run is not the 11-10 pass: $out"
  # The first attempt timed out while x waited, and the last timed out too (in z, which may have come before x ran).
  jq -cn '{card: "c9-14", issue: 14, step: "test", time: "2026-11-12T00:00:00Z", result: "fail", partial: ["tests/x.test.sh"],
    failures: {files: [], timeout: {sec: 600, file: "tests/z.test.sh"}, stopped: ["tests/z.test.sh"]},
    rerun: {failures: {files: [], timeout: {sec: 600, file: "tests/z.test.sh"}, stopped: ["tests/z.test.sh"], waiting: ["tests/x.test.sh"]}}}' >> "$ST/cards.jsonl"
  out=$(tanewest)
  [ "$out" = "$want" ] || fail "testfacts tests/x.test.sh, a step (11-12) naming it partial whose first attempt's waiting names it: the newest run is not the 11-10 pass: $out"
}

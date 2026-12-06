#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: doctor over a pack that still holds the CPU budget settings no test file has now (#349), and landBatch,
# which no Conveyor reads now. Its own file,
# to keep setup.test.sh under the 600 lines a case file may have. The helpers are doctor.test.sh's (doctordone) and setup.test.sh's (sample).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"

# A pack that still holds the budget settings (test.fileBudget, a file's own budget, a test rule of the measure budget)
# still reads, and doctor names them all on one line as ignored. Bugs: the pack check refuses the old settings, so
# every engine command fails; doctor says nothing of them, or one line for each.
# The same pack holds landBatch, which left the schema (PACKGONE, lib/pack.sh). Bugs: doctor calls the pack invalid
# (it exits 1 with a missing: line), or does not name the key once as no longer used.
t_doctorbudget() {
  local X out; doctordone
  jq '.test.fileBudget = 8 | .test.files = {"t/a.test.sh": {budget: 12}} | .test.rules.list = [{name: "Over", on: true, measure: "budget", limit: 2, runs: 2, minRuns: 2}] | .landBatch = 8' \
    "$S/.conveyor/project.json" > "$T/$CASE/p" && mv "$T/$CASE/p" "$S/.conveyor/project.json"
  out=$(cd "$S" && bash "$X" doctor 2>&1) || fail "doctor failed over a pack that holds the old budget settings and landBatch: $out"
  [ "$(grep -c 'CPU budget' <<<"$out")" = 1 ] \
    && grep -qxF "note: no test file has a CPU budget, so the pack's budget settings are ignored: test.fileBudget, test.files.t/a.test.sh.budget, the test rule Over; take them out of $S/.conveyor/project.json" <<<"$out" \
    || fail "doctor did not name the ignored budget settings once, on one line: $out"
  [ "$(grep -c 'landBatch' <<<"$out")" = 1 ] \
    && grep -qxF "note: landBatch is no longer used; take it out of $S/.conveyor/project.json" <<<"$out" \
    || fail "doctor did not name landBatch once as no longer used: $out"
}

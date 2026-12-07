#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine, each by a direct call of the function that had the fault: a
# finding about the commit message code (commitonly(), lib/followups.sh) and the test-speed survey's file list
# (surveytimes(), lib/survey.sh). The batch's other cases: healsengine8.test.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: the words `commit message` in a claim left out its leading `<file>:<line>`, so a finding about the
# engine's commit message builder, which names no commit, was taken as one only about a landed commit and never filed.
t_h8bmsgcode() {
  setup '[]'
  fx_in 'commitonly "[P1] conveyor/lib/cardland.sh:63 The commit message builder drops the Rollout trailer. Proof: cardland.sh:63." && echo "only"; :'
  ! grep -qx 'only' "$T/$CASE/run.out" || fail "commitonly() took a finding about the commit message code as one only about a commit: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the survey listed only the *.test.* files (testtracked()), so with the schema's default patterns it
# left out tests/test_b.py, which test_*.py names as a test file and the runner runs. tests/lib.sh, which only the
# folder glob tests/ takes in, stays out.
t_h8bsurveynames() {
  setup '[]'
  mkdir -p "$R/tests" && echo : > "$R/tests/lib.sh" && echo : > "$R/tests/a.test.sh" && echo 'pass' > "$R/tests/test_b.py" \
    && git -C "$R" add tests && git -C "$R" commit -qm 'tests' || fail "main's test files"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'tests() { cut -f2 "$1.rerun" > "$T/$CASE/listed"; }
    surveytimes "$(jq -cn --arg t "$SURVEYTITLE" "{title: \$t}")" "$R" > /dev/null; :'
  [ "$(grep '^tests/' "$T/$CASE/listed" 2>/dev/null | tr '\n' ' ')" = 'tests/a.test.sh tests/test_b.py ' ] \
    || fail "the survey did not list tests/a.test.sh and tests/test_b.py alone of tests/: $(cat "$T/$CASE/listed" "$T/$CASE/run.out" 2>&1)"
}

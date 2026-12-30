#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases (#3095): a helper module in a test folder (cardlist.sh nothelpers()) is not a test of the card's own,
# and the Test step's list (testrun.sh testsel()) runs the tests that name it in its place.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bugs it catches: (1) with no link for the changed helper infra/test/jobs-baseline.ts, testsel()'s name fallback
# matched the helper to itself and listed it, not infra/test/stack-split.test.ts that imports it (an import leaves the
# extension out); (2) a helper in a folder below the test folder whose test reads it (infra/test/lib/env.ts) was listed
# as a test of the card's own. A file there that no file names (infra/test/w/stubborn.sh) stays a test.
t_helpermodulereaders() {
  setup '[]'
  mkdir -p "$R/infra/test/lib"
  fx_wt 'echo two >> infra/test/jobs-baseline.ts && echo two >> infra/test/lib/env.ts && mkdir infra/test/w && echo w > infra/test/w/stubborn.sh' \
    infra/test/jobs-baseline.ts b infra/test/lib/env.ts e \
    infra/test/stack-split.test.ts "import { jobs } from './jobs-baseline'; import { env } from './lib/env';"
  fx_in "owntests \"\$FXWT\" > \"$T/$CASE/own\"
    listcmd \"\$FXWT\"; rc=\$?; printf '%s\n' \"\$TEST_FILES\" | sort > \"$T/$CASE/files\"; exit \$rc"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/own")" = infra/test/w/stubborn.sh ] \
    || fail "owntests did not list infra/test/w/stubborn.sh alone, of it and the helpers infra/test/jobs-baseline.ts and infra/test/lib/env.ts: $(cat "$T/$CASE/own" "$T/$CASE/run.out")"
  [ "$(cat "$T/$CASE/files")" = $'infra/test/stack-split.test.ts\ninfra/test/w/stubborn.sh' ] \
    || fail "the Test step's list of a change to two helpers and infra/test/w/stubborn.sh was not stack-split.test.ts, that imports the helpers, and stubborn.sh: $(cat "$T/$CASE/files" "$FXWT.testlist" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches (#3116): a data file in a test folder (__tests__/ matches it as a test path) that the card does not
# change, web/src/utils/__tests__/fixtures/capture-sharpness-calibration.json, was matched by testsel()'s name
# fallback to the changed source web/src/utils/capture-sharpness.ts and listed as a test: its runner found no test in
# it and failed the card's Test step. Only the test file, capture-sharpness.test.ts, may be listed.
t_datafixturenottest() {
  setup '[]'
  mkdir -p "$R/web/src/utils/__tests__/fixtures"
  fx_wt 'echo two >> web/src/utils/capture-sharpness.ts' \
    web/src/utils/capture-sharpness.ts s \
    web/src/utils/__tests__/fixtures/capture-sharpness-calibration.json '{"a": 1}' \
    web/src/utils/__tests__/capture-sharpness.test.ts "const c = JSON.parse(readFileSync(join(__dirname, 'fixtures', name)));"
  fx_in "listcmd \"\$FXWT\"; rc=\$?; printf '%s\n' \"\$TEST_FILES\" > \"$T/$CASE/files\"; exit \$rc"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/files")" = web/src/utils/__tests__/capture-sharpness.test.ts ] \
    || fail "the Test step's list of a change to web/src/utils/capture-sharpness.ts was not capture-sharpness.test.ts alone (the data fixture capture-sharpness-calibration.json is no test): rc $RC: $(cat "$T/$CASE/files" "$FXWT.testlist" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches (#3150): the Board's test pool worker, .claude/scripts/__tests__/run-board-pool.mjs, matched the
# pack's test file globs, so the check of a bug card whose change held it ran it as a test file: it read no path on
# its stdin and waited with no end. The case's pack takes the repository's own test file settings (tests and
# test.wholeCommands of .conveyor/project.json); a change to the worker, a.txt and a Board test runs the Board test, not
# the worker, in the check on main's code (bugproof()) and in the Test step's list (listcmd()).
t_boardpoolnottest() {
  setup '[]'
  local p=.claude/scripts/__tests__/run-board-pool.mjs b=.claude/scripts/__tests__/x.test.mjs
  tune --slurpfile rp "$SRC/../.conveyor/project.json" '.test.wholeCommands = ($rp[0].test.wholeCommands // [])
    | if $rp[0] | has("tests") then .tests = $rp[0].tests else del(.tests) end'
  jq -cn '{number: 7, body: "body"}' > "$T/$CASE/issue.json" || fail "the issue"
  # stub: the run on main notes each test file it is given, alone (CONVEYOR_TEST_FILE) or in a list (CONVEYOR_TEST_RERUN)
  printf '%s\n' '[ -z "${CONVEYOR_TEST_FILE:-}" ] || echo "$CONVEYOR_TEST_FILE" >> "$STUB/mainran"; cut -f2 < "${CONVEYOR_TEST_RERUN:-/dev/null}" >> "$STUB/mainran"' \
    > "$STUB/mainrun-cmd" || fail "the run on main"
  mkdir -p "$R/.claude/scripts/__tests__"
  fx_wt "echo two >> $p && echo two >> a.txt && echo two >> $b" $p 'process.stdin.resume();' $b 'one'
  fx_in 'echo "{\"reds\":[{\"card\":\"c7\",\"push\":{}}]}" > "$MAINRED" || exit 9
    bugproof c7 "$FXWT" "$(cat "$T/$CASE/issue.json")"
    listcmd "$FXWT"; printf "%s\n" "$TEST_FILES" > "$T/$CASE/files"'
  grep -qxF "$b" "$STUB/mainran" 2>/dev/null && ! grep -qxF "$p" "$STUB/mainran" \
    || fail "the check of a change to $p, a.txt and $b did not run $b alone on main's code (exit $RC): $(cat "$STUB/mainran" "$FXWT.unfixed" "$T/$CASE/run.out" 2>&1)"
  grep -qxF "$b" "$T/$CASE/files" && ! grep -qxF "$p" "$T/$CASE/files" \
    || fail "the Test step's list of a change to $p, a.txt and $b was not $b without $p: $(cat "$T/$CASE/files" "$T/$CASE/run.out" 2>&1)"
}

helperproofsetup() {
  setup '[]'
  jq -cn '{number: 7, body: "body"}' > "$T/$CASE/issue.json" || fail "the issue"
  echo '{"reds":[{"card":"c7","push":{}}]}' > "$ST/mainred.json" || fail "the push repair"
  mkdir -p "$R/__tests__"
}

# Bug it catches (#4560): bugtests() passed every changed file under __tests__/ to bugrun() as a test, so a helper
# beside a test file (such as term-chain.mjs waiting on stdin) ran alone and hung both proof runs. With a named test
# file (__tests__/a.test.py) and a helper (__tests__/helper.mjs), only a.test.py runs in both proof runs and both
# trees hold the changed helper.
t_bugproofhelper() {
  helperproofsetup
  # stub: record each file run and the helper content in the run worktree; fail without the fix (a.txt lacks two)
  printf '%s\n' 'printf "%s\t%s\n" "$CONVEYOR_TEST_FILE" "$(cat __tests__/helper.mjs)" >> "$STUB/mainran"' \
    '[ "$CONVEYOR_TEST_FILE" = __tests__/a.test.py ] && grep -qxF two a.txt' > "$STUB/mainrun-cmd" || fail "the run on main"
  fx_wt 'echo two >> a.txt && echo "new helper" > __tests__/helper.mjs && echo "new test" > __tests__/a.test.py' \
    __tests__/helper.mjs 'old helper' __tests__/a.test.py 'old test'
  fx_in 'bugproof c7 "$FXWT" "$(cat "$T/$CASE/issue.json")"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/mainran" 2>/dev/null)" = $'__tests__/a.test.py\tnew helper\n__tests__/a.test.py\tnew helper' ] \
    || fail "proof run with __tests__/a.test.py and __tests__/helper.mjs did not run only a.test.py with the changed helper in both trees (exit $RC): $(cat "$STUB/mainran" "$FXWT.unfixed" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches (#4560): filtering by testname must not drop folder-named tests when no changed test file matches
# testname. A change with only __tests__/foo.js still runs that file in both proof runs.
t_bugprooffolderonly() {
  helperproofsetup
  # stub: record each file run; fail without the fix (a.txt lacks two)
  printf '%s\n' 'printf "%s\n" "$CONVEYOR_TEST_FILE" >> "$STUB/mainran"' \
    'grep -qxF two a.txt' > "$STUB/mainrun-cmd" || fail "the run on main"
  fx_wt 'echo two >> a.txt && echo new > __tests__/foo.js' __tests__/foo.js old
  fx_in 'bugproof c7 "$FXWT" "$(cat "$T/$CASE/issue.json")"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/mainran" 2>/dev/null)" = $'__tests__/foo.js\n__tests__/foo.js' ] \
    || fail "proof run with only __tests__/foo.js did not run it in both proof runs (exit $RC): $(cat "$STUB/mainran" "$FXWT.unfixed" "$T/$CASE/run.out" 2>&1)"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases (#3116): a file the Test step's list (testrun.sh testsel()) selects that is no test, a helper module of
# a test folder the card does not change or a data fixture, is left off the list, named in its notTests, and the tests
# that read it are put on the list in its place.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: a helper module of a test folder that the card does not change,
# web/e2e/walkthrough/__tests__/phase3-matrix-fakes.ts (phase3-matrix.test.ts beside it imports it), was matched by
# testsel()'s name fallback to the changed web/e2e/walkthrough/checks/phase3-matrix.ts and listed as a test: #3095's
# check (nothelpers()) read only the changed files, and run alone the helper fails as "no test files found".
# Only phase3-matrix.test.ts may be listed, and the list's notTests names the helper, so the skip is on record.
t_unchangedhelpernottest() {
  setup '[]'
  mkdir -p "$R/web/e2e/walkthrough/__tests__" "$R/web/e2e/walkthrough/checks"
  fx_wt 'echo two >> web/e2e/walkthrough/checks/phase3-matrix.ts' \
    web/e2e/walkthrough/checks/phase3-matrix.ts m \
    web/e2e/walkthrough/__tests__/phase3-matrix-fakes.ts "export const fakes = 1;" \
    web/e2e/walkthrough/__tests__/phase3-matrix.test.ts "import { fakes } from './phase3-matrix-fakes';"
  fx_in "listcmd \"\$FXWT\"; rc=\$?; printf '%s\n' \"\$TEST_FILES\" > \"$T/$CASE/files\"; exit \$rc"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/files")" = web/e2e/walkthrough/__tests__/phase3-matrix.test.ts ] \
    && [ "$(jq -r '[.notTests[]?.file] | join(",")' "$FXWT.testlist")" = web/e2e/walkthrough/__tests__/phase3-matrix-fakes.ts ] \
    || fail "the Test step's list of a change to web/e2e/walkthrough/checks/phase3-matrix.ts was not phase3-matrix.test.ts alone, with the unchanged helper phase3-matrix-fakes.ts in notTests: rc $RC: $(cat "$T/$CASE/files" "$FXWT.testlist" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches: testsel()'s name fallback finds the data fixture
# web/src/utils/__tests__/fixtures/capture-sharpness-calibration.json for a change to web/src/utils/capture-sharpness.ts,
# and the list dropped it with no lookup of the tests that read it, so calibration-check.test.ts, which reads it and
# which no name match finds, did not run. It must be on the list, and notTests must name the fixture with its reason.
t_datafixturereaders() {
  setup '[]'
  mkdir -p "$R/web/src/utils/__tests__/fixtures"
  fx_wt 'echo two >> web/src/utils/capture-sharpness.ts' \
    web/src/utils/capture-sharpness.ts s \
    web/src/utils/__tests__/fixtures/capture-sharpness-calibration.json '{"a": 1}' \
    web/src/utils/__tests__/capture-sharpness.test.ts "const c = JSON.parse(readFileSync(join(__dirname, 'fixtures', name)));" \
    web/src/utils/__tests__/calibration-check.test.ts "readFileSync('fixtures/capture-sharpness-calibration.json');"
  fx_in "listcmd \"\$FXWT\"; rc=\$?; printf '%s\n' \"\$TEST_FILES\" | sort > \"$T/$CASE/files\"; printf '%s\n' \"\$SELOFFFIX\" > \"$T/$CASE/why\"; exit \$rc"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/files")" = $'web/src/utils/__tests__/calibration-check.test.ts\nweb/src/utils/__tests__/capture-sharpness.test.ts' ] \
    && [ "$(jq -r '[.notTests[]? | .file + " | " + .why] | join(",")' "$FXWT.testlist")" \
      = "web/src/utils/__tests__/fixtures/capture-sharpness-calibration.json | $(cat "$T/$CASE/why")" ] \
    || fail "the Test step's list of a change to web/src/utils/capture-sharpness.ts was not calibration-check.test.ts (which reads the fixture) and capture-sharpness.test.ts, with the fixture in notTests: rc $RC: $(cat "$T/$CASE/files" "$FXWT.testlist" "$T/$CASE/run.out" 2>&1)"
}

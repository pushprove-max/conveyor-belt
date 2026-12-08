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

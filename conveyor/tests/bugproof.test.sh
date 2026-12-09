#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of the bug-card check after a build (bugproof(), lib/bugproof.sh): which change it skips and which it
# runs on main's code without the fix.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The files given, each line indented, for a failure message: the fixture's own run logs `== a.test.sh` and
# `-- ok a.test.sh` lines, which the Test step running this file would read as a second test file and stop the run.
indented() { cat "$@" 2>&1 | sed 's/^/  /'; } # <file>...

# Bug it catches (#3147): a bug card whose change is one test file alone was not skipped with the reason "the change has
# no product code" before its review. Its build changes a.test.sh alone; the check is skipped with that reason, and the
# card goes on to its review.
t_bugproofnoproduct() {
  setup "[$(issue 7 2026-01-01 bug P1)]"; echo "$GO" > "$STUB/review.1"; echo 'bash a.test.sh' > "$STUB/mainrun-cmd"
  echo 'echo true > a.test.sh' > "$STUB/build"
  # loop: the step after the build and the review after it are card()'s own order, which no direct call of bugproof() shows
  loop run >/dev/null || fail "run exited non-zero: $(indented "$STUB/run.out")"
  [ "$(st 'select(.step == "bugproof") | [.result, .reason] | join(" | ")')" = 'skipped | the change has no product code' ] \
    || fail "a bug card whose change is a.test.sh alone was not skipped as having no product code: $(st 'select(.step == "bugproof" or .step == "blocked") | tojson')"
  [ "$(st 'select(.step | IN("build", "bugproof", "review")) | .step' | tr '\n' ' ')" = 'build bugproof review ' ] \
    || fail "the card did not go from its one build to the skipped check and then its review: $(st '.step' | tr '\n' ' ')"
}

# Bugs it catches (#3147): a change of a test file, the helper beside it that it sources (a.helpers.sh, no test name)
# and a noCache mark in the pack was run on main's code, as the helper and the pack were taken for product code, and
# blocked; and a change to the pack alone, whose issue names a.test.sh as its proof, must still run a.test.sh there.
t_bugproofhelper() {
  setup '[]'
  jq -cn '{number: 7, body: "body\n\n## Done when\na.test.sh fails on main and passes with the fix."}' > "$T/$CASE/issue.json" || fail "the issue"
  printf '%s\n' 'while IFS=$'"'\\t'"' read -r k f; do [ "$k" = fail ] || continue; echo "$f" >> "$STUB/mainran"; bash "$f" || exit 1; done < "${CONVEYOR_TEST_RERUN:-/dev/null}"' \
    > "$STUB/mainrun-cmd" || fail "the run on main" # stub: each file of the run's list, as test.fileCommand runs it, noted
  # The pack is staged with -f, as the fixture's .gitignore leaves .conveyor/ out.
  fx_wt "mkdir -p .conveyor; jq '.test.files[\"a.test.sh\"].noCache = true' '$R/.conveyor/project.json' > .conveyor/project.json && git add -f .conveyor/project.json" \
    a.helpers.sh 'ok() { true; }' a.test.sh '. ./a.helpers.sh; ok'
  fx_in 'bugproof c7 "$FXWT" "$(cat "$T/$CASE/issue.json")"'
  local rs; rs=$(st 'select(.step == "bugproof") | .reason' 2>/dev/null)
  grep -qx a.test.sh "$STUB/mainran" 2>/dev/null && ! grep -qx 'the change has no product code' <<<"$rs" \
    || fail "a change to the pack alone, whose issue names a.test.sh, was not run on main's code (exit $RC): $(indented "$STUB/mainran" "$FXWT.unfixed" "$T/$CASE/run.out")"
  (cd "$FXWT" && echo 'ok() { :; }' > a.helpers.sh && echo '. ./a.helpers.sh; ok; true' > a.test.sh && git add -A) || fail "the helper's change"
  fx_in 'bugproof c7 "$FXWT" "$(cat "$T/$CASE/issue.json")"'
  [ "$RC" = 0 ] && [ "$(st 'select(.step == "bugproof") | [.result, .reason] | join(" | ")' | tail -n 1)" = 'skipped | the change has no product code' ] \
    || fail "a change of a.test.sh, its helper a.helpers.sh and the pack was not skipped as having no product code (exit $RC): $(st 'select(.step == "bugproof") | tojson') $(indented "$FXWT.unfixed" "$T/$CASE/run.out")"
}

# Bug it catches: the skip of a change with no product code taken for any change with a test file in it. Beside
# a.test.sh (it passes on main's code) the build changes a.txt, a product file: the check runs as before, so the second
# build's line has the reason "the new tests pass without the fix, so they do not prove it" and the card blocks.
t_bugproofproduct() {
  setup "[$(issue 7 2026-01-01 bug P1)]"; echo "$GO" > "$STUB/review.1"; echo 'bash a.test.sh' > "$STUB/mainrun-cmd"
  echo 'echo two >> a.txt; echo true > a.test.sh' > "$STUB/build"
  # loop: the second build session and the block after it are card()'s own order, which no direct call of bugproof() shows
  loop run >/dev/null || fail "run exited non-zero: $(indented "$STUB/run.out")"
  [ "$(st 'select(.step == "build") | .reason' | sed -n 2p)" = 'the new tests pass without the fix, so they do not prove it' ] \
    || fail "a bug card with a product file and a test that passes on main did not get the check's second build: $(st 'select(.step == "build" or .step == "bugproof") | tojson')"
  [ "$(st 'select(.step | IN("bugproof", "review", "blocked")) | .step' | tr '\n' ' ')" = 'blocked ' ] \
    || fail "the card was not blocked by the check with no review: $(st '.step' | tr '\n' ' ')"
}

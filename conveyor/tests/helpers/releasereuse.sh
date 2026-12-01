# SPDX-License-Identifier: Apache-2.0
# Case helpers from releasereuse.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file
. "$(dirname "${BASH_SOURCE[0]}")/fulltest.sh"
. "$(dirname "${BASH_SOURCE[0]}")/releaseboard.sh"

# rrsetup: runsetup, with the pack's test.full the committed .conveyor/test-full.sh, which runs the tracked t/*.test.sh
# (those CONVEYOR_SUITE_FILES lists, when set), notes each in $STUB/ran and prints its `-- ok|FAIL` line; t/f1 fails,
# t/f2 and t/f3 pass, and the changed-tests command (test.command, $STUB/test-cmd) lists t/f3.test.sh for a change to
# src/s3.sh. A whole release-prep (with `full`: a whole Run full test suite) runs on that commit (A), then t/f1 is made
# to pass, not yet committed. With `pick`, test.command runs the committed .conveyor/pick.sh, which picks as
# $STUB/test-cmd does, and test.changed names it, as this repository's pack names .conveyor/test-changed.sh in both.
rrsetup() { # [full | pick]
  runsetup true
  tune '.test.full = "bash .conveyor/test-full.sh"'
  [ "${1:-}" != pick ] || tune '.test.command = "bash .conveyor/pick.sh" | .test.changed = ".conveyor/pick.sh"'
  mkdir -p "$R/t" "$R/src" && printf '%s\n' 'fs=$(git ls-files "t/*.test.sh"); [ -z "${CONVEYOR_SUITE_FILES:-}" ] || fs=$(grep -xFf "$CONVEYOR_SUITE_FILES" <<<"$fs")' \
    'echo "TESTRUN files=$(grep -c . <<<"$fs")"; rc=0' \
    'for f in $fs; do echo "$f" >> "$STUB/ran"; if bash "$f"; then echo "-- ok $f"; else echo "-- FAIL $f"; rc=1; fi; done; exit $rc' > "$R/.conveyor/test-full.sh" \
    && echo 'exit 1' > "$R/t/f1.test.sh" && echo 'exit 0' > "$R/t/f2.test.sh" && echo 'exit 0' > "$R/t/f3.test.sh" && echo one > "$R/src/s3.sh" \
    && echo '[ -z "${CONVEYOR_TEST_LIST:-}" ] || git diff --name-only HEAD | sed -n "s|^src/s3[.]sh\$|t/f3.test.sh|p" > "$CONVEYOR_TEST_LIST"' > "$STUB/test-cmd" \
    && { [ "${1:-}" != pick ] || cp "$STUB/test-cmd" "$R/.conveyor/pick.sh"; } \
    && git -C "$R" add -f .conveyor/test-full.sh t src && { [ "${1:-}" != pick ] || git -C "$R" add -f .conveyor/pick.sh; } \
    && git -C "$R" commit -qm 'the suite' && git -C "$R" push -q origin main || fail "the fixture could not be made"
  A=$(git -C "$R" rev-parse HEAD)
  if [ "${1:-}" = full ]; then
    loop full-test > "$T/$CASE.a" 2>&1 || fail "full-test did not start: $(cat "$T/$CASE.a")"
    ftended 1; [ "$(ftl .state)" = '"failed"' ] || fail "full-test did not fail with t/f1 failing: $(cat "$ST/fulltest.jsonl")"
  else loop release-prep 1.1.0 > "$T/$CASE.a" 2>&1 && fail "release-prep passed with t/f1 failing: $(cat "$T/$CASE.a")"; fi
  # A red full test also runs t/f1 alone (fulljudge()), which this runner runs whole: each file ran, once or more.
  [ "$(sort -u "$STUB/ran" 2>/dev/null | paste -sd' ' -)" = "t/f1.test.sh t/f2.test.sh t/f3.test.sh" ] || fail "the first run did not run every file: $(cat "$STUB/ran" "$T/$CASE.a" 2>&1)"
  rm -f "$STUB/ran"; echo 'exit 0' > "$R/t/f1.test.sh"
}

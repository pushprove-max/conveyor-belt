#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the logs the test runners write, as a failed run's failures (and their parts) are read from them.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bug: a runner's log that ends without a newline (the runner was cut off, or writes none after its last line) had the
# mark that begins the next runner's log joined to its last line. The two logs then read as one runner's, in the order
# of the logs' names, so the other runner's `== ` line read as going back and its failing case went to the wrong file:
# the Board named b.test.sh for a failure of a.test.sh. The joined line also gave the file a name ending in the mark.
# Read as a card's test line holds them (logfails(), testfails.test.sh).
t_testlognonewline() {
  mkdir -p "$T/$CASE"; cat > "$T/$CASE/cmd" <<'EOF'
echo "== b.test.sh"; echo "FAIL [beta]: wrong"
echo "== a.test.sh"; echo "FAIL [alpha]: wrong"
printf '== a.test.sh\n-- FAIL a.test.sh' > "$CONVEYOR_TEST_LOG/a.log"
printf '== b.test.sh\n-- FAIL b.test.sh\n' > "$CONVEYOR_TEST_LOG/b.log"
exit 1
EOF
  f=$(logfails 1) || fail "the failures could not be read"
  [ "$(jq -r '.files | map("\(.file):\(.cases | map(.name) | join(","))") | join(" ")' <<<"$f")" = "a.test.sh:alpha b.test.sh:beta" ] \
    || fail "a log without a final newline put a failing case under the wrong file: $f"
}

# Bugs it catches (#1884 D8 review): a failed file's row on the Board showed no time, a failed node assertion no
# Expected and Got, and a shell test file that failed with `FAIL: <why>` and no named case nothing to open, as the
# failures held none of them. Each failed file has its runner's last `TESTRUN sec` time (none when it has no line); a
# failed TAP case the expected and actual values at its block's own indent (not those inside its error text, and no
# block scalar); a file with no case its first `FAIL: ` line.
t_testlogfailparts() {
  mkdir -p "$T/$CASE"; cat > "$T/$CASE/cmd" <<'EOF'
L=$CONVEYOR_TEST_LOG/run.log
echo "== a.test.mjs" | tee -a "$L"
echo 'not ok 1 - adds'; echo '  ---'; echo '  error: |-'; echo '    expected: 9'; echo '  expected: 3'; echo '  actual: 7'; echo '  ...'
echo 'not ok 2 - lists'; echo '  ---'; echo '  expected: |-'; echo '    [1]'; echo '  actual: 2'; echo '  ...'
echo "-- FAIL a.test.mjs" >> "$L"; printf 'TESTRUN sec\ta.test.mjs\t1.0\t0.5\nTESTRUN sec\ta.test.mjs\t2.5\t0.5\n' >> "$L"
echo "== b.test.sh" | tee -a "$L"; echo 'FAIL: count is 2 (want 3)'; echo 'FAIL: second'
echo "-- FAIL b.test.sh" >> "$L"; printf 'TESTRUN sec\tb.test.sh\t4\n' >> "$L"
echo "== c.test.sh" | tee -a "$L"; echo "-- FAIL c.test.sh" >> "$L"
exit 1
EOF
  f=$(logfails 1 | jq -c '[.files[] | {file, sec, fail, cases: [.cases[] | [.name, .expected, .actual]]}]') || fail "the failures could not be read"
  [ "$f" = '[{"file":"a.test.mjs","sec":2.5,"fail":null,"cases":[["adds","3","7"],["lists",null,"2"]]},{"file":"b.test.sh","sec":4,"fail":"FAIL: count is 2 (want 3)","cases":[]},{"file":"c.test.sh","sec":null,"fail":null,"cases":[]}]' ] \
    || fail "a failed file's time, a TAP case's expected and actual values or a file's FAIL: line was not read from the run of $(head -c 400 "$T/$CASE/cmd"): $f"
}

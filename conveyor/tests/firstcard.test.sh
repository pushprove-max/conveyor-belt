#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases for the first card with code of a project: Conveyor's own runners and the tests inside product files
# (firsttests(), lib/zerotests.sh). The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh)
# and runs its cases; run alone, this file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/firstcard.sh"

DOCTEST=$'"""\n>>> 1 + 1\n2\n"""'
RUSTTEST=$'#[cfg(test)]\nmod tests {\n  #[test]\n  fn works() {}\n}'

# The card landed <file>, and the runners ran <runs>, one a line.
sq_ran() { # <file> <runs>
  [ -f "$R/$1" ] && [ "$(cat "$STUB/runs")" = "$2" ] || fail "want $1 landed after: $2; got: $(cat "$STUB/runs" "$STUB/fix" 2>&1)"
}
# The card did not land <file>, and its builder was told <text>.
sq_back() { # <file> <text>
  [ ! -e "$R/$1" ] && grep -q -- "$2" "$STUB/fix" || fail "want $1 sent back with: $2; got: $(cat "$STUB/runs" "$STUB/fix" 2>&1)"
}

# Bug, the next three: a first card with no test.fileCommand went back to build though Conveyor has a runner for its test.
# A doctest in the product file must add no run: without --doctest-modules, pytest finds no test in that file.
t_firstownpytest() {
  sq_own pyproject.toml '' src/app.py "$DOCTEST" tests/test_app.py 'def test_app(): pass'
  sq_runner pytest '===== 1 passed in 0.01s ====='; sq_land
  sq_ran src/app.py 'pytest --tb=native tests/test_app.py'
}
t_firstowngo() {
  sq_own go.mod 'module app' src/app_test.go $'package app\nimport "testing"\nfunc TestApp(t *testing.T) {}'
  sq_runner go $'ok  \tapp/src\t0.001s'; sq_land
  sq_ran src/app_test.go 'go test -count=1 ./src'
}
t_firstowncargo() {
  sq_rust 'test result: ok. 1 passed; 0 failed; 0 ignored' 0 src/lib.rs 'pub fn a() {}' tests/smoke.rs '#[test] fn smoke() {}'
  sq_ran tests/smoke.rs 'cargo-run test --test smoke'
}

# Bug, the next two: go and pytest exit 0 when no case ran, and the card landed as tested.
t_firstgozero() {
  sq_own go.mod 'module app' src/app_test.go 'package app'
  sq_runner go $'ok  \tapp/src\t0.001s [no tests to run]'; sq_land
  sq_back src/app_test.go 'zero cases: src/app_test.go'
}
t_firstpytestzero() {
  sq_own pyproject.toml '' tests/test_app.py $'import pytest\n@pytest.mark.skip\ndef test_app(): pass'
  sq_runner pytest '===== 1 skipped in 0.01s ====='; sq_land
  sq_back tests/test_app.py 'zero cases: tests/test_app.py'
}

# Bug, the next two: a doctest that the project's own settings run was no test, so the card went back for one.
t_firstdoctest() {
  sq_own pyproject.toml $'[tool.pytest.ini_options]\naddopts = "--doctest-modules"' src/app.py "$DOCTEST"
  sq_runner pytest '===== 1 passed in 0.01s ====='; sq_land
  sq_ran src/app.py 'pytest --tb=native src/app.py'
}
t_firstdoctestcommand() {
  local SQPACK='.test.fileCommand = "docrun -m doctest"'
  sq_own src/app.py "$DOCTEST"
  sq_runner docrun; sq_land
  sq_ran src/app.py 'docrun -m doctest src/app.py'
}

# A test file with no runner must still ask for the setting. Bug: the reason did not name the file.
t_firstnorunner() {
  sq_own tests/app.lua 'print(1)'; sq_land
  sq_back tests/app.lua 'Set test.fileCommand in .conveyor/project.json to run the first test.*tests/app.lua'
}

# Bug: tests inside src/ were no test files. Two files of the library must not run its unit tests twice, also when a
# test link names src/lib.rs, the one the first onetarget() takes off (bug: the link put it back on the list).
t_firstrustinline() {
  sq_rust 'test result: ok. 2 passed; 0 failed; 0 ignored' 0 src/lib.rs "mod util;"$'\n'"$RUSTTEST" src/util.rs "$RUSTTEST" \
    .conveyor/test-links.json '{"src/util.rs":["src/lib.rs"]}'
  sq_ran src/util.rs 'cargo-run test --lib'
}

# Bug: of two Spine files of one library, onetarget() took one off the list. The card's own src/net.rs, no Spine file,
# still leaves it, as the Spine runs its library.
t_rustspinekept() {
  setup '[]'
  tune '.test = {command:"run-suite",cardSpine:["src/lib.rs","src/util.rs"]} | .tests.patterns = ["src/"]' || fail "pack"
  mkdir -p "$R/src" || fail "src"
  cargostub "$STUB" '[["lib","app","src/lib.rs"]]'
  fx_wt 'printf "%s\n" "#[test]" "fn net() {}" > src/net.rs' Cargo.toml '[package]' \
    src/lib.rs $'mod net;\nmod util;\n'"$RUSTTEST" src/util.rs "$RUSTTEST"
  fx_in "listcmd \"$FXWT\" && printf '%s\n' \"\$TEST_FILES\" > \"$STUB/files\""
  [ "$RC" = 0 ] && [ "$(cat "$STUB/files")" = $'src/lib.rs\nsrc/util.rs' ] || fail "the list is not the two Spine files: $(cat "$STUB/files" "$T/$CASE/run.out" 2>&1)"
}

# A failed unit test must go to the builder by its name.
t_firstrustfail() {
  sq_rust $'test tests::works ... FAILED\ntest result: FAILED. 0 passed; 1 failed; 0 ignored' 101 src/lib.rs "$RUSTTEST"
  sq_back src/lib.rs 'tests::works ... FAILED'
}

# cargo exits 0 with each test ignored: that run must not land as tested.
t_firstrustzero() {
  sq_rust 'test result: ok. 0 passed; 0 failed; 1 ignored' 0 src/lib.rs "$RUSTTEST"
  sq_back src/lib.rs 'zero cases: src/lib.rs'
}

# Taking each src/ file as a test would land code that has none.
t_firstrustnone() {
  sq_rust '' 0 src/lib.rs 'pub fn a() {}'
  [ ! -e "$STUB/runs" ] || fail "a file with no test ran: $(cat "$STUB/runs")"
  sq_back src/lib.rs 'No changed test file'
}

# Bug: a helper for tests counted as a test, and the library's run of no case sent back a card with a good test.
t_firstrusthelper() {
  sq_rust 'test result: ok. 1 passed; 0 failed; 0 ignored' 0 src/lib.rs $'#[cfg(test)]\nfn helper() {}' tests/smoke.rs '#[test] fn smoke() {}'
  sq_ran src/lib.rs 'cargo-run test --test smoke'
}

# Bug: the runner read the default start of a Rust test, so it refused a file that the pack's own rust kind selects.
t_firstrustkind() {
  local SQPACK='.tests.inline.rust = {files: ["*.rs"], start: "#\\[check\\]", end: "braces"}'
  sq_rust 'test result: ok. 1 passed; 0 failed; 0 ignored' 0 src/lib.rs $'#[check]\nfn works() {}'
  sq_ran src/lib.rs 'cargo-run test --lib'
}

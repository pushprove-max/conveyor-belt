#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases for the first card with code of a project: Conveyor's own runners and the tests inside product files
# (firsttests(), lib/zerotests.sh). The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh)
# and runs its cases; run alone, this file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/firstcard.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slices.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pickplan.sh"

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

# The prompt <file> tells first code to add a test, or leaves that to the rule on the tests a change needs.
sq_asks() { grep -q "at least one test" "$1" && ! grep -qF "When a change adds the first one" "$1" || fail "$1 does not ask for a first test alone: $(tail "$1" "$T/$CASE/run.out")"; }
sq_leaves() { grep -qF "When a change adds the first one, set test.command" "$1" && ! grep -q "at least one test" "$1" || fail "$1 asks for a first test: $(tail "$1")"; }

# Bug: the cap went from 2 to 1 while the split judge read the issue. The brief, made after it, read the cap the card
# started on and asked for a first test, though the Test step read the live cap and did not run.
t_firstsolocap() {
  local CONVEYOR_SPLIT_CMD
  slices on '{"verdict":"keep","why":"one part"}' "[$(big 7)]"
  tune '.test = {command:""} | .productPaths = []' && git -C "$R" add -f .conveyor/project.json && git -C "$R" commit -qm "no tests" \
    && git -C "$R" push -q origin main || fail "empty pack"
  loop control cap 2 >/dev/null && loop control rules teststep=solo >/dev/null || fail "solo rule, cap 2"
  echo 'echo more >> src/app.sh' > "$STUB/build"; echo "$GO" > "$STUB/review.1"
  G=$STUB sandboxstubs
  # The judge's call is the barrier: the card has its start record and no brief yet.
  CONVEYOR_SPLIT_CMD='cat > /dev/null; bash "'"$SRC"'/conveyor.sh" control cap 1 > "$STUB/cap" 2>&1 && echo x >> "$STUB/judged"; cat "$STUB/answer"'
  loop run > "$T/$CASE/run.out" 2>&1 # loop: only a card's own run holds the order of its start record, split review, brief and Test step
  [ "$(judged)" = 1 ] || fail "the cap did not change in the split review: $(cat "$STUB/cap" 2>&1; tail "$T/$CASE/run.out")"
  [ -s "$STUB/brief" ] || fail "no build started: $(st '[.step, .result, .reason] | @json'; tail "$T/$CASE/run.out")"
  sq_leaves "$STUB/brief"
  [[ $(st 'select(.step == "test") | .reason') == *"Off with 1 card"* ]] || fail "the Test step was not skipped: $(st '[.step, .result, .reason] | @json')"
}

# Card c1-5's brief, made after its split review lowered the cap from 2 to 1 while card c1-9 was at <other>, asks for a
# first test: c1-9 then builds and is still open at c1-5's Test step, which so runs and sends back first code with no test.
sq_other() { # <other: engine commands that write c1-9's lines with the real record writer>
  setup "[$(issue 5 2026-01-01)]"
  tune '.test = {command:""} | .productPaths = []' || fail "empty pack"
  loop control cap 2 >/dev/null && loop control rules teststep=solo >/dev/null || fail "solo rule, cap 2"
  # The engine shell itself is the other card's live process. The split review lowers the cap by the real command.
  fx_cardbrief 'CARDCTL=$(ctl) pid9=$BASHPID
    record() { local l; l=$(line "$@") && append "$l"; }
    building() { record c1-9 9 worktree ok "$(pidfields "$pid9")"; }
    record c1-5 5 picked ok; '"$1"'
    record() { :; }
    cardissueof() { issue 5 2026-01-01; }
    splitcheck() { bash "$SRC/conveyor.sh" control cap 1; }
    heldto=""; cardopen
    printf "%s\n" "$sprompt" > "$STUB/first"
    record() { local l; l=$(line "$@") && append "$l"; }
    building; testskip "$c"; echo "skipped: $TESTSKIPPED"; ctl | jq -r "\"cap: \(.cap)\""'
  grep -qx 'cap: 1' "$T/$CASE/run.out" || fail "the split review did not lower the cap: $(tail "$T/$CASE/run.out")"
  grep -q '^skipped: .*no tests yet' "$T/$CASE/run.out" || fail "the Test step skips with another card open: $(tail "$T/$CASE/run.out")"
  sq_asks "$STUB/first"
}
# Bug: the brief read the cap alone and made the first test optional, though the other card keeps the Test step.
t_firstsoloother() { sq_other 'record c1-9 9 picked ok; building'; }
# Bug: a card still in its split review, which has no worktree line yet, did not count as open.
t_firstsolosplit() { sq_other 'record c1-9 9 picked ok; splitpid c1-9 9'; }
# Bug: a picked line did not name the process that picked it, so nothing told a card that starts from a stale pick. The
# card stays at its picked line here (no building), so the Test step counts it by that line alone.
t_firstsolopicked() {
  sq_other 'building() { :; }; pickedput "$(line c1-9 9 picked ok)" 9 c1-9; echo "picker: $$ $(p_started "$$")"'
  grep -qxF "picker: $(st 'select(.card == "c1-9" and .step == "picked") | "\(.pid) \(.started)"')" "$T/$CASE/run.out" \
    || fail "the picked line does not name its picker: $(st 'select(.card == "c1-9")') $(grep '^picker:' "$T/$CASE/run.out")"
}
# Bug: a card that a loop or land-branch of an older engine just picked, whose line names no process, counted as stale.
t_firstsoloolder() { sq_other 'building() { :; }; record c1-9 9 picked ok'; }

# With issue 9 left at its picked line by a picker that died, a solo card's brief leaves the first test to the rule, and
# c7's first code with no test passes the real Test step and lands.
sq_stalebrief() {
  sq_deadpick
  [ "$(st 'select(.issue == 9) | .step')" = picked ] || fail "#9 was not left at its picked line: $(cat "$STUB/pick.out" "$T/$CASE/run.out" 2>&1)"
  fx_cardbrief 'CARDCTL=$(ctl)
    cardissueof() { issue 5 2026-01-01; }
    heldto=""; cardopen
    printf "%s\n" "$sprompt" > "$STUB/first"'
  sq_leaves "$STUB/first"
}
# The real pick, in a process that ends right after it, as at a crash.
sq_deadpick() {
  echo "[$(issue 9 2026-01-01)]" > "$STUB/nine.json"
  SRC=$SRC R=$R T=$T CASE=$CASE STUB=$STUB bash -c "$(declare -f fx_load)"$'\nfx_load "$1"' _ \
    'locked pick "" "" "$(cat "$STUB/nine.json")"' > "$STUB/pick.out" 2>&1
  [ "$(st 'select(.issue == 9) | .pid | type')" = number ] || fail "the pick names no process: $(st 'select(.issue == 9)') $(cat "$STUB/pick.out")"
}
# Bug: a pick whose process died before the card named its own counted as open for good, so each later solo card had
# to add a first test.
t_firstsolostale() {
  sq_first missing '' solo sq_stalebrief
  [ -f "$R/app.sh" ] && [[ $(st 'select(.step == "test" and .result == "skipped") | .reason') == *"Off with 1 card"* ]] \
    || fail "a stale pick sent first code back: $(st 'select(.step == "test")') $(cat "$STUB/fix" 2>&1)"
}
# Bug: a crash left #9 at a picked line with no process (an older engine's), which no restart closed: #7, run alone by
# the next loop, had its Test step on and its brief asked for a first test.
t_firstsolobare() {
  setup "[$(issue 7 2026-01-01)]"
  tune '.test = {command:""} | .productPaths = []' && git -C "$R" add -f .conveyor/project.json && git -C "$R" commit -qm "no tests" \
    && git -C "$R" push -q origin main || fail "empty pack"
  loop control cap 1 >/dev/null && loop control rules teststep=solo >/dev/null || fail "solo rule, cap 1"
  fx_in 'append "$(line c1-9 9 picked ok)"'
  [ "$(st 'select(.issue == 9) | [.step, .pid] | @json')" = '["picked",null]' ] || fail "#9 was not left at a bare picked line: $(st .)"
  echo 'echo two >> a.txt' > "$STUB/build"; echo "$GO" > "$STUB/review.1"
  G=$STUB sandboxstubs
  loop run 1 > "$T/$CASE/run.out" 2>&1 # loop: only the loop's own start shows that it closes the stale pick before its first pick
  [ -z "$(st 'select(.issue == 9) | .step')" ] && [ "$(jq -r 'select(.card == "c1-9" and .step == "blocked") | .retriedAt != null' "$ST/retried.jsonl")" = true ] \
    || fail "the restarted loop did not close #9's stale pick and give it back: $(st 'select(.issue == 9)') $(tail "$T/$CASE/run.out")"
  [[ $(st 'select(.issue == 7 and .step == "test") | .reason') == *"Off with 1 card"* ]] || fail "the stale pick kept #7's Test step on: $(st '[.step, .result, .reason] | @json'; tail "$T/$CASE/run.out")"
  sq_leaves "$STUB/brief"
}
# Bug: the lock's watchdog stopped a pick after its picked line and before the loop had the card's id. The line names
# the live loop, so it counted as a running card until the loop restarted. The real turn's pick hangs there here.
t_firstpicktimeout() {
  setup "[$(issue 7 2026-01-01)]"
  # Use ppturn's ingh/go handshake at the append. Only then let the pick watchdog's timer expire.
  local clock='sleep() {
    if [[ ${FUNCNAME[1]} == lockedfor && $step == pick ]]; then read -r -u "$timer" _
    else command sleep "$@"; fi; }' # sleep: other watchdogs must keep their real deadlines
  ppturn : "$clock"'
    mkfifo "$STUB/never"
    exec {timer}<> "$STUB/go"
    eval "pp_$(declare -f append)"
    append() {
      pp_append "$@" || return
      [[ $1 == *"\"step\":\"picked\""* ]] || return 0
      echo "$1" > "$STUB/lost"
      echo picked > "$STUB/ingh"
      read -r _ < "$STUB/never"
    }'
  local c; c=$(jq -r .card "$STUB/lost") || fail "no pick hung after its picked line: $(cat "$T/$CASE/turn.out" "$T/$CASE/run.out")"
  grep -q 'pick ran out of time' "$T/$CASE/turn.out" && [ ! -e "$T/$CASE/started" ] || fail "the pick was not stopped with its card not started: $(cat "$T/$CASE/turn.out")"
  [ -z "$(st 'select(.issue == 7) | .step')" ] && [ "$(jq -r --arg c "$c" 'select(.card == $c and .step == "blocked") | .retriedAt != null' "$ST/retried.jsonl")" = true ] \
    || fail "the loop left the pick it lost open: $(st 'select(.issue == 7)') $(cat "$T/$CASE/turn.out")"
  fx_in 'append "$(line c1-5 5 picked ok)"; soloalone c1-5'
  [ "$RC" = 0 ] || fail "the lost pick keeps the Test step on for a later solo card: $(st .)"
}

# Bugs: a cap raised since the card started, or a card started with Only the Test step runs tests on, has a Test step,
# so its brief must ask; and a cap changed after the card rules left the old order in the lean prompt beside the new one.
t_firstsolorules() {
  setup "[$(issue 7 2026-01-01)]"
  tune '.test = {command:""} | .productPaths = []' || fail "empty pack"
  loop control rules teststep=solo >/dev/null && loop control cap 2 >/dev/null || fail "solo rule, cap 2"
  fx_in 'CARDCTL=$(ctl | jq -c ".cap = 1") && cardrules "{}" c7 > "$STUB/raised" && cardprompt c7 build "$(cat "$STUB/raised")" "" > "$STUB/card"'
  [ "$RC" = 0 ] || fail "card rules, cap 2: $(tail "$T/$CASE/run.out")"
  loop control cap 1 >/dev/null || fail "cap 1"
  fx_in 'CARDCTL=$(ctl | jq -c ".rules.teststeponly = true") && cardrules "{}" c7 > "$STUB/only" || exit 1
    CARDCTL=$(ctl | jq -c ".cap = 2") && leanprompt "$(cat "$STUB/card")" c7 > "$STUB/lean"'
  [ "$RC" = 0 ] || fail "card rules, cap 1: $(tail "$T/$CASE/run.out")"
  sq_asks "$STUB/raised"; sq_asks "$STUB/only"; sq_leaves "$STUB/lean"
}

# Bug: of card rules with the optional first-test wording, compared with the required wording alone, the lean prompt kept
# text of the engine's first-test paragraph among the project's own rules, so that text was there twice.
t_firstsololean() {
  local twice
  setup "[$(issue 7 2026-01-01)]"
  tune '.test = {command:""} | .productPaths = []' || fail "empty pack"
  loop control rules teststep=solo >/dev/null && loop control cap 1 >/dev/null || fail "solo rule, cap 1"
  fx_in 'r=$(cardrules "{}" c7) && cardprompt c7 build "$r" "" > "$STUB/card" && leanprompt "$(cat "$STUB/card")" c7 > "$STUB/lean" && printf "%s\n" "$NOTESTSYET" > "$STUB/para"'
  [ "$RC" = 0 ] && [ -s "$STUB/para" ] || fail "lean prompt: $(tail "$T/$CASE/run.out")"
  sq_leaves "$STUB/card"; sq_leaves "$STUB/lean"
  # The paragraph's lines after its first, which holds <need>: each is in the prompt once.
  twice=$(grep -xF -f <(tail -n +2 "$STUB/para") "$STUB/lean" | sort | uniq -d)
  [ -z "$twice" ] && [ "$(grep -cF 'The project has no tests yet' "$STUB/lean")" = 1 ] || fail "the lean prompt repeats the engine's first-test paragraph: $twice"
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
  sq_own pyproject.toml '' tests/test_app.py 'import pytest
@pytest.mark.skip
def test_app(): pass'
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

# Set up a non-first Rust crate (test.command set, no test.fileCommand) and run cardtest() on a change to src/util.rs.
later_rust() { # <cargo output> <cargo exit> <src/util.rs content> <after cmd>
  setup "[$(issue 7 2026-01-01)]"
  tune '.test = {command:"run-suite"} | del(.tests) | .productPaths = ["src/"]' || fail "later rust pack"
  mkdir -p "$R/src" || fail "src"
  cargostub "$STUB" '[["lib","app","src/lib.rs"]]'
  sq_runner cargo-run "$1" "$2"
  printf '%s\n' "$3" > "$STUB/util.rs" || fail "util.rs"
  fx_wt 'cat "$STUB/util.rs" > src/util.rs' Cargo.toml '[package]' src/lib.rs 'mod util;' src/util.rs 'pub fn a() {}'
  git -C "$R" push -q origin main || fail "push crate"
  fx_in 'cd "$R" && claim c7 "$FXWT" "$BASHPID" >/dev/null || exit 3
    c=c7 n=7 wt=$FXWT issue=$(jq -c ".[0]" "$STUB/issues.json") cmsg="later" ro="[]" mates=()
    go="" br="" sprompt="" last="" ups="" left="" dec="" tskip="" checkbase="" parsing="" parsecheck="" deferred=""
    tfix="" fixed=0 voids=0 mainsec=0 waitsec=0 lintfixed="" tmain="" away="" docpass="" mk=""
    cardcheck() { return 0; }; mainredhold() { return 9; }; began() { :; }; stepwait() { :; }
    slowtests() { :; }; testskip() { return 1; }; marktested() { :; }; checkedgate() { return 0; }
    session() { printf "%s\n" "$2" > "$STUB/fix"; echo "{}"; }
    cardtest
    '"$4"
}

# Bug: Rust tests inside src/ counted only on the first card, so later cards bounced for a missing test.
t_laterrustinline() {
  later_rust 'test result: ok. 1 passed; 0 failed; 0 ignored' 0 "$RUSTTEST" '
    [ "$rc" = 0 ] && [ -z "$go" ] && [ -z "${TEST_NONE:-}" ] && [ ! -e "$wt.zerotests" ] && [ ! -s "$STUB/fix" ] || exit 4
    [ "$(jq -r ".by" "$wt.testlist")" = own ] && [ "$(jq -r ".reasons[\"src/util.rs\"]" "$wt.testlist")" = own ] || exit 5
    grep -qxF "== src/util.rs" "$wt.test" || exit 6'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/runs")" = 'cargo-run test --lib' ] \
    || fail "later Rust inline test did not run or bounced: rc=$RC runs=$(cat "$STUB/runs" 2>&1) out=$(cat "$FXWT.test" "$FXWT.testlist" "$STUB/fix" "$T/$CASE/run.out" 2>&1)"
}

# Bug: a failing assertion in an inline Rust test on a later card must fail the Test step and name the case.
t_laterrustfail() {
  later_rust $'test tests::works ... FAILED\ntest result: FAILED. 0 passed; 1 failed; 0 ignored' 101 "$RUSTTEST" '
    [ "$rc" != 0 ] && grep -qF "tests::works ... FAILED" "$wt.test" || exit 4
    tf=$(testfails "$wt.test" "$rc")
    jq -e "any(.files[]; .file == \"src/util.rs\" and any(.cases[]; .name == \"tests::works\" and (.line | contains(\"tests::works ... FAILED\"))))" <<<"$tf" >/dev/null || { echo "$tf"; exit 5; }'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/runs")" = 'cargo-run test --lib' ] \
    || fail "later Rust inline failure did not name the case: rc=$RC runs=$(cat "$STUB/runs" 2>&1) out=$(cat "$FXWT.test" "$T/$CASE/run.out" 2>&1)"
}

# Bug: enabling inline tests on later cards must not stop a code-only src/ change from bouncing once.
t_laterrustnone() {
  later_rust '' 0 'pub fn a() {} pub fn b() {}' '
    [ "$go" = next ] && [ "$(cat "$wt.zerotests")" = bounced ] && [ -s "$STUB/fix" ] && [ ! -e "$STUB/runs" ] || exit 4'
  [ "$RC" = 0 ] && grep -q 'No test file is linked to your change' "$STUB/fix" \
    || fail "code-only later Rust card did not bounce once: rc=$RC runs=$(cat "$STUB/runs" 2>&1) fix=$(cat "$STUB/fix" "$T/$CASE/run.out" 2>&1)"
}

# Bug (E1): deleting a line from an existing #[cfg(test)] test still changes the test and must run it instead of bouncing.
t_laterrustdelete() {
  setup "[$(issue 7 2026-01-01)]"
  tune '.test = {command:"run-suite"} | del(.tests) | .productPaths = ["src/"]' || fail "pack"
  mkdir -p "$R/src" || fail "src"
  cargostub "$STUB" '[["lib","app","src/lib.rs"]]'
  sq_runner cargo-run 'test result: ok. 1 passed; 0 failed; 0 ignored' 0
  printf '%s\n' '#[cfg(test)]' 'mod tests {' '  #[test]' '  fn works() {' '    assert_eq!(1, 1);' '  }' '}' > "$STUB/util.rs" || fail "util.rs"
  fx_wt 'cat "$STUB/util.rs" > src/util.rs' Cargo.toml '[package]' src/lib.rs 'mod util;' \
    src/util.rs $'#[cfg(test)]\nmod tests {\n  #[test]\n  fn works() {\n    assert_eq!(1, 1);\n    assert_eq!(2, 2);\n  }\n}'
  git -C "$R" push -q origin main || fail "push crate"
  fx_in 'owntests "$FXWT" > "$STUB/own" 2> "$STUB/err"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/own")" = src/util.rs ] && [ ! -s "$STUB/err" ] \
    || fail "deleting an inline test line was not detected: rc=$RC own=$(cat "$STUB/own" 2>&1) err=$(cat "$STUB/err" 2>&1) out=$(cat "$T/$CASE/run.out" 2>&1)"
}

# Bug (E2): an inline Rust test on a later card that runs zero cases (all ignored) must fail with zero cases.
t_laterrustzero() {
  later_rust 'test result: ok. 0 passed; 0 failed; 1 ignored' 0 "$RUSTTEST" '
    [ "$rc" != 0 ] && [ -s "$wt.zerocase" ] && grep -qxF "src/util.rs" "$wt.zerocase" || exit 4
    grep -qF "zero cases: src/util.rs" "$wt.noresult" || exit 5'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/runs")" = 'cargo-run test --lib' ] \
    || fail "later Rust inline zero-case run passed: rc=$RC runs=$(cat "$STUB/runs" 2>&1) out=$(cat "$FXWT.test" "$FXWT.noresult" "$T/$CASE/run.out" 2>&1)"
}

# Bug (E4): an invalid tests.inline regex causes inlinesplit() to fail; listcmd() and pretest() must fail and say why.
t_laterinlineerr() {
  setup "[$(issue 7 2026-01-01)]"
  tune '.test = {command:"run-suite",fileCommand:"bash"} | del(.tests) | .productPaths = ["src/"] | .tests.inline.rust = {files:["*.rs"],start:"[",end:"braces"}' || fail "pack"
  fx_wt 'mkdir -p src && printf "%s\n" "pub fn a() {}" > src/a.rs' README.md 'base'
  fx_in '! listcmd "$FXWT" && grep -q "could not scan inline test blocks" "$FXWT.stop" || exit 4
    c=c7 n=7 wt=$FXWT fin="" dwtest="" pretested="" go=end tmain=""
    testskip() { return 1; }; redmain() { return 1; }
    block() { printf "%s\n" "$4" > "$STUB/block"; }
    pretest
    [ -s "$STUB/block" ] && grep -q "could not scan inline test blocks" "$STUB/block" || exit 5'
  [ "$RC" = 0 ] || fail "inlinetests scan error was swallowed: $(cat "$FXWT.stop" "$STUB/block" "$T/$CASE/run.out" 2>&1)"
}

# Bug (E5): a later card editing an inline Rust file that no target reaches (no mod line) must skip it, not refuse.
t_laterrustorphan() {
  setup "[$(issue 7 2026-01-01)]"
  tune '.test = {command:"run-suite"} | del(.tests) | .productPaths = ["src/"]' || fail "pack"
  mkdir -p "$R/src" || fail "src"
  cargostub "$STUB" '[["lib","app","src/lib.rs"]]'
  printf '%s\n' "$RUSTTEST" > "$STUB/old.rs" || fail "old.rs"
  fx_wt 'cat "$STUB/old.rs" > src/old.rs' Cargo.toml '[package]' src/lib.rs 'pub fn a() {}' src/old.rs 'pub fn old() {}'
  git -C "$R" push -q origin main || fail "push crate"
  fx_in 'owntests "$FXWT" > "$STUB/own" 2> "$STUB/err" && listcmd "$FXWT" && [ -n "$LISTNONE" ] && [ ! -e "$FXWT.stop" ]'
  [ "$RC" = 0 ] && [ ! -s "$STUB/own" ] && [ ! -s "$STUB/err" ] \
    || fail "orphan Rust inline file refused later card: rc=$RC own=$(cat "$STUB/own" 2>&1) err=$(cat "$STUB/err" 2>&1) stop=$(cat "$FXWT.stop" 2>&1) out=$(cat "$T/$CASE/run.out" 2>&1)"
}

# Bug (E6): editing production code on a line shared with an unchanged inline test must not count as a changed test.
t_laterrustsharedcode() {
  setup "[$(issue 7 2026-01-01)]"
  tune '.test = {command:"run-suite"} | del(.tests) | .productPaths = ["src/"]' || fail "pack"
  mkdir -p "$R/src" || fail "src"
  cargostub "$STUB" '[["lib","app","src/lib.rs"]]'
  printf '%s\n' '#[test] fn works() {} pub fn count() -> u32 { 2 }' > "$STUB/util.rs" || fail "util.rs"
  fx_wt 'cat "$STUB/util.rs" > src/util.rs' Cargo.toml '[package]' src/lib.rs 'mod util;' \
    src/util.rs '#[test] fn works() {} pub fn count() -> u32 { 1 }'
  git -C "$R" push -q origin main || fail "push crate"
  fx_in 'owntests "$FXWT" > "$STUB/own" 2> "$STUB/err"'
  [ "$RC" = 0 ] && [ ! -s "$STUB/own" ] && [ ! -s "$STUB/err" ] \
    || fail "code edit on shared line counted as inline test: rc=$RC own=$(cat "$STUB/own" 2>&1) err=$(cat "$STUB/err" 2>&1) out=$(cat "$T/$CASE/run.out" 2>&1)"
  # Editing the test itself on the same shared line must still count it.
  printf '%s\n' '#[test] fn works() { assert_eq!(1, 1); } pub fn count() -> u32 { 1 }' > "$FXWT/src/util.rs"
  git -C "$FXWT" add src/util.rs || fail "stage test edit"
  fx_in 'owntests "$FXWT" > "$STUB/own" 2> "$STUB/err"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/own")" = src/util.rs ] && [ ! -s "$STUB/err" ] \
    || fail "test edit on shared line was missed: rc=$RC own=$(cat "$STUB/own" 2>&1) err=$(cat "$STUB/err" 2>&1) out=$(cat "$T/$CASE/run.out" 2>&1)"
}

# Bug: inline kinds with no runner must cause no failure or refusal on later cards.
t_laterinlinenorunner() {
  setup "[$(issue 7 2026-01-01)]"
  tune '.test = {command:"run-suite"} | del(.tests) | .productPaths = ["src/"] | .tests.inline.lua = {files:["*.lua"],start:"^-- test",end:"^-- end"}' || fail "pack"
  printf '%s\n' "$DOCTEST" > "$STUB/app.py" || fail "app.py"
  fx_wt 'mkdir -p src && printf "%s\n" "-- test" "assert(true)" "-- end" > src/mod.lua && printf "%s\n" "@doc \"\"\"" "iex> 1 + 1" "2" "\"\"\"" > src/mod.ex && cat "$STUB/app.py" > src/app.py' README.md 'base'
  fx_in 'owntests "$FXWT" > "$STUB/own" 2> "$STUB/err"'
  [ "$RC" = 0 ] && [ ! -s "$STUB/own" ] && [ ! -s "$STUB/err" ] \
    || fail "inline kind with no runner failed or was included: rc=$RC own=$(cat "$STUB/own" 2>&1) err=$(cat "$STUB/err" 2>&1) out=$(cat "$T/$CASE/run.out" 2>&1)"
}

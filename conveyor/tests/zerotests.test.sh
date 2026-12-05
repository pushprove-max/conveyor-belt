#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (issue 2907): a card whose tests prove nothing (lib/zerotests.sh). A test file the card changes that
# runs no case, or only skipped ones, fails its run and goes to a test-fix round, not to a run again; a change of code
# with no linked test goes back to a fix session once, then lands with zeroTests on its landed line; a change of
# documents or comments alone does not go back.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/rerun.sh" # rerunwt(), rerunsetup()'s stub runner of a.test, b.test and c.test

# Done when 1. Bug it catches: a card that changed b.test and c.test so that each of their cases is skipped passed its
# Test step, as the run exited 0, and the card landed with no case of its own test files run; or the run was taken as
# one with no result (voidrun()), so the step ran again up to three times before it blocked. Each file's runner writes
# its records (results/ of the log folder, as tests/lib.sh does), here only a skipped case of each file. tests() fails
# the run (exit 1) and names b.test and c.test in <worktree>.zerocase, not a.test, which the card did not change;
# cardfailed() counts no run with no result (voids stays 0), runs nothing on main (verdicts()), writes a test fail
# line whose reason names both, and gives the failure to a test-fix round (tfix 1, go next) whose prompt names them.
# Main moves after the run (another card landed). Bug it catches: the failure's route was `moved`, so the card was
# fitted onto main and its zero-case run ran again before it went to a test-fix round.
t_zerocaseskip() {
  rerunwt 'echo two > a.txt; echo four >> b.test; echo four >> c.test' # a.txt: its link runs a.test too
  # shellcheck disable=SC2016 # expanded where the test command sources it
  echo 'f=$CONVEYOR_TEST_FILE; mkdir -p "$CONVEYOR_TEST_LOG/results" && jq -cn --arg f "$f" "{file: \$f}" > "$CONVEYOR_TEST_LOG/results/runner.$f" \
    && jq -cn --arg f "$f" "{file: \$f, case: \"one\", result: \"skip\"}" > "$CONVEYOR_TEST_LOG/results/case.$f"' > "$STUB/pre"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'w=$CONVEYOR_CARDS/c7; tests "$w"; rc=$?; echo "rc $rc"
    git -C "$R" commit -q --allow-empty -m "another card landed" && cd "$R" || exit 9
    c=c7 n=7 wt=$w issue=7 sprompt=brief br="" tmain="" own=1 voids=0 tfix="" sec=0 repaired="" tbefore="" fixed=0 MUTWHY="" MUTLINE="[]" TEST_OWNSKIP=""
    locked() { [ "$1" = giveway ] || "$@"; }; began() { :; }; redbrief() { :; }; testattempt() { :; }; tfixbefore() { :; }; tfixseen() { :; }; checked() { :; }; testrulespass() { :; }
    verdicts() { echo verdicts >> "$STUB/main"; echo "{\"verdicts\":[]}"; }
    session() { printf "%s\n" "$2" > "$STUB/fixprompt"; echo "{}"; }; mutsession() { echo "$7"; }
    go=end; cardfailed; echo "go $go voids $voids tfix $tfix"'
  local w=$T/$CASE/cards/c7
  grep -qx 'rc 1' "$T/$CASE/run.out" && grep -qx 'go next voids 0 tfix 1' "$T/$CASE/run.out" \
    || fail "the run whose changed b.test and c.test skipped each case did not fail to a test-fix round with no run counted as no result: $(cat "$T/$CASE/run.out") $(cat "$w.test")"
  [ "$(sort "$w.zerocase" 2>&1 | tr '\n' ' ')" = 'b.test c.test ' ] && grep -qx '1 one' "$STUB/ran" \
    || fail "the files of zero cases are not b.test and c.test, or a.test did not run (ran: $(ran 1)): $(cat "$w.zerocase" 2>&1)"
  [[ $(st 'select(.step == "test") | .reason') =~ ^zero\ cases:\ (b\.test,\ c\.test|c\.test,\ b\.test)\ ran\ no\ case,\ or\ skipped\ each\ one ]] \
    && [ "$(st 'select(.step == "test") | [.result, (.failures.files | map(.file) | sort[])] | join(" ")')" = "fail b.test c.test" ] \
    || fail "the test line does not fail naming the zero cases of b.test and c.test: $(st 'select(.step == "test")')"
  [ ! -e "$STUB/main" ] || fail "the zero-case failure ran on main: $(cat "$STUB/main")"
  grep -q 'b\.test' "$STUB/fixprompt" && grep -q 'c\.test' "$STUB/fixprompt" || fail "the test-fix prompt does not name b.test and c.test: $(cat "$STUB/fixprompt" 2>&1)"
  recok "$ST/cards.jsonl" "the zero-case failure"
}

# Done when 1, of a reporting runner that writes no case records but counts its cases in its output (node:test, as
# .conveyor/test-changed.sh --file runs a Board test file). Bug it catches: nocases() read only case records, so a run
# whose changed b.test counted no case run (`# pass 0`, TAP) and whose changed c.test counted none either (`ℹ pass 0`,
# spec) passed, and the card landed with no case of its own test files run. a.test, which the card changes too,
# counts 2 passed: a reader that took each changed file of such a runner as one of zero cases would name it. The run
# fails as a result (voidrun() exit 1), not as a run with no result.
t_zerocasecounts() {
  rerunwt 'echo two > a.txt; echo more >> a.test; echo four >> b.test; echo four >> c.test'
  printf '%s\n' 'a.test one two' 'b.test' 'c.test' > "$STUB/cases" # b.test and c.test: each case skipped, none run
  # shellcheck disable=SC2016 # expanded where the test command sources it
  echo 'case $CONVEYOR_TEST_FILE in a.test) printf "# tests 2\n# pass 2\n# fail 0\n" ;; b.test) printf "# tests 1\n# pass 0\n# fail 0\n# skipped 1\n" ;;
    c.test) printf "ℹ tests 2\nℹ pass 0\nℹ fail 0\nℹ skipped 2\n" ;; esac' > "$STUB/pre"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'w=$CONVEYOR_CARDS/c7; tests "$w"; echo "rc $?"; voidrun "$w" 1 > /dev/null; echo "void $?"'
  local w=$T/$CASE/cards/c7
  grep -qx 'rc 1' "$T/$CASE/run.out" && grep -qx 'void 1' "$T/$CASE/run.out" \
    || fail "the run whose changed b.test and c.test counted no case run did not fail as a result: $(cat "$T/$CASE/run.out") $(cat "$w.test")"
  [ "$(sort "$w.zerocase" 2>&1 | tr '\n' ' ')" = 'b.test c.test ' ] || fail "the files of zero cases are not b.test and c.test: $(cat "$w.zerocase" 2>&1)"
}

# The card's landing steps (cardlanding(), lib/cardland.sh) in one shell of the engine, its tests run for real and its
# gates, waits, batch and sessions stand-ins: <passes> passes, each "pass <n>: <go>" on run.out; the ready file is
# written again before each pass, as cardready() does after a fix round. Each session's prompt goes to $STUB/sessions.
zt_land() { # <passes>
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'cd "$R" || exit 9
    releasewait() { :; }; landwait() { :; }; redbrief() { :; }; began() { :; }; caphold() { :; }; reading() { :; }; settle() { return 0; }
    lintgate() { :; }; contractgate() { :; }; pushgate() { :; }; checks() { :; }; treecheck() { :; }; ownland() { return 1; }; testskip() { return 1; }
    mainredhold() { return 9; }; mutstep() { return 0; }; gather() { return 1; }; checked() { :; }
    session() { printf "%s\n--\n" "$2" >> "$STUB/sessions"; echo "{}"; }
    br="" sprompt=brief issue="" last="" left="" dec="" yesfrom="" ro="[]" mates=() tskip="" parsecheck="" fileup="" me=$BASHPID caught="" trc="" sec=""
    waitsec=0 mainsec=0 docpass="" away="" apart="" queued="" tmain="" mk="" pfix="" kept="" cwaived="" merged="" isfu="" earlier="" res="" voids=0
    c=c7 n=7 wt=$FXWT cmsg=$'"'"'title 7 (#7)\n\nCloses #7'"'"'
    echo "{\"pid\":$me,\"paths\":[\"tool.sh\"]}" > "$FXWT.claim" || exit 3
    for i in $(seq '"$1"'); do echo "{\"issue\": 7, \"msg\": \"title 7 (#7)\", \"extra\": {}}" > "$FXWT.ready" || exit 3; go=end; cardlanding; echo "pass $i: $go"; done'
  [ "$RC" = 0 ] || fail "the landing steps could not run (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Done when 2. Bug it catches: a change of code (tool.sh) that no test file is linked to ran no test and landed with
# nothing to say so. Its first Test step goes back to one fix session that asks for a test (ZEROFIX), its test line
# failed with the reason why; the session adds none, and the second Test step, again with no linked test, does not go
# back again (a card that went back for ever would never land): the card lands, and its landed line says zeroTests.
t_zerotestbounce() {
  setup "$(jq -cs . <(issue 7 2026-01-01))"; fx_wt "echo 'echo two' >> tool.sh" tool.sh 'echo one'
  zt_land 2
  [ "$(grep '^pass ' "$T/$CASE/run.out" | tr '\n' ' ')" = 'pass 1: next pass 2: landed ' ] \
    || fail "the card did not go back once, then land: $(cat "$T/$CASE/run.out")"
  [ "$(grep -c '^# No test file is linked to your change' "$STUB/sessions" 2>/dev/null)" = 1 ] && [ "$(grep -cx -- -- "$STUB/sessions")" = 1 ] \
    || fail "the card did not get one fix session that asks for a test: $(cat "$STUB/sessions" 2>&1)"
  [ "$(st 'select(.step == "test") | .result' | tr '\n' ' ')" = 'fail pass ' ] \
    && [[ $(st 'select(.step == "test" and .result == "fail") | .reason') == "no test file is linked to the code the change touches"* ]] \
    || fail "the test lines are not the step that went back, then a pass: $(st 'select(.step == "test")')"
  [ "$(st 'select(.step == "landed") | .zeroTests')" = true ] || fail "the landed line does not say zeroTests: $(st 'select(.step == "landed")')"
  [ "$(git -C "$R" show main:tool.sh | tail -n 1)" = 'echo two' ] || fail "main does not hold the card's change"
  recok "$ST/cards.jsonl" "the card that landed with no linked test"
}

# Done when 2, with batches on. Card c7 changes tool.sh, which no test file is linked to, and waits on card c6, which
# holds tool.sh, in settle() (lib/claim.sh) as card() calls it; it runs its tests as it waits. Bug it catches: its run
# linked no test and settle() marked it tested, so a batch led by another card could land it with no trip back for a
# test and no zeroTests on its landed line. It is kept out of a batch (alone, not tested), writes no test pass line and
# runs its tests once only as it waits. Each look of the wait sleeps: sleep() counts the looks and the third ends the
# call (exit 8), as a card that waits on does.
t_zerotestwait() {
  setup "$(jq -cs . <(issue 7 2026-01-01))"; fx_wt "echo 'echo two' >> tool.sh" tool.sh 'echo one'; tune '.landBatch = 2'
  git -C "$R" worktree add -q --detach "$T/$CASE/cards/c6" main && echo zero >> "$T/$CASE/cards/c6/tool.sh" && git -C "$T/$CASE/cards/c6" add -A || fail "card c6's change"
  local n; for n in 6 7; do landed "$n" | jq -c --arg c "c$n" '.card = $c | .step = "picked"' >> "$ST/cards.jsonl"; done
  echo '{"issue":7,"msg":"title 7 (#7)","extra":{"waitSec":0}}' > "$FXWT.ready"
  local looks='sleep() { [ "${FUNCNAME[1]}" = settle ] || { command sleep "$@"; return; }; LOOKS=$((LOOKS + 1)); [ $LOOKS -lt 3 ] || exit 8; }' # sleep: a stand-in that counts the looks of settle() and runs no wait
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'cd "$R" || exit 9; caught="" waitsec=0 behind="[]" parsecheck="" LOOKS=0 tmut=""
    [ -z "$(locked claim c6 "$CONVEYOR_CARDS/c6" $$)" ] || { echo "c6 did not hold tool.sh"; exit 9; }
    '"$looks"'
    eval "real_$(declare -f tests)"; tests() { echo run >> "$STUB/zt-runs"; real_tests "$@"; }
    settle c7 7 "$FXWT" brief land "$(issue 7 2026-01-01)"'
  [ "$RC" = 8 ] && [ "$(jq -c '[.tested // false, .alone // false]' "$FXWT.ready" 2>&1)" = '[false,true]' ] \
    || fail "c7, whose run as it waited linked no test, was not kept out of a batch (exit $RC): $(cat "$FXWT.ready" 2>&1) $(cat "$T/$CASE/run.out")"
  [ "$(wc -l < "$STUB/zt-runs" 2>&1)" = 1 ] && [ -z "$(st 'select(.step == "test")')" ] && grep -q 'no test file is linked' "$FXWT.test" \
    || fail "c7 did not run its tests once only as it waited, with no test line: $(cat "$STUB/zt-runs" 2>&1) $(st 'select(.step == "test")')"
}

# Done when 2 and 3. Bug it catches: a change of a document (notes.md) and of a comment of tool.sh alone, with no
# linked test, went back to a fix session, which cannot add a test of either. It lands on its first Test step, with no
# session and no zeroTests on its landed line. A check that took either file as code would send it back.
t_zerotestdocs() {
  setup "$(jq -cs . <(issue 7 2026-01-01))"; fx_wt "echo '# a note' >> tool.sh; echo words > notes.md" tool.sh 'echo one'
  zt_land 1
  grep -qx 'pass 1: landed' "$T/$CASE/run.out" && grep -q 'no test file is linked' "$FXWT.test" \
    || fail "the change of a document and a comment, with no linked test, did not land on its first Test step: $(cat "$T/$CASE/run.out" "$FXWT.test" 2>&1)"
  [ ! -e "$STUB/sessions" ] || fail "the change of a document and a comment went back to a session: $(cat "$STUB/sessions")"
  [ "$(st 'select(.step == "landed") | .zeroTests')" = null ] || fail "the landed line of a change of a document and a comment says zeroTests: $(st 'select(.step == "landed")')"
}

# Self-heals list, of issue 2907's D1, on the counts nocounts() reads from a run's output (<worktree>.test), called
# alone. Bugs it catches: a Python unittest file whose every case is skipped (`Ran 1 test`, `OK (skipped=1)`) counted
# nothing, so it was not named; and node's line for a file that registers no case (`ok 1 - <file>` in TAP, `✔ <file>
# (` in spec) counted as one case run (`# pass 1`). d.py, lib/f.mjs and g.mjs each run 0; e.py runs 2 of 3 (one
# failed, one skipped); h.mjs runs its one real case.
t_zerocountsodd() {
  local w=$T/$CASE/w
  mkdir -p "$T/$CASE"
  printf '%s\n' '== d.py' 's' 'Ran 1 test in 0.000s' '' 'OK (skipped=1)' '-- ok d.py' \
    '== e.py' 'Ran 3 tests in 0.002s' '' 'FAILED (failures=1, skipped=1)' '-- FAIL e.py' \
    '== lib/f.mjs' 'TAP version 13' '# Subtest: lib/f.mjs' 'ok 1 - lib/f.mjs' '1..1' '# tests 1' '# pass 1' '# fail 0' '-- ok lib/f.mjs' \
    '== g.mjs' '✔ /abs/g.mjs (28.2ms)' 'ℹ tests 1' 'ℹ pass 1' 'ℹ fail 0' '-- ok g.mjs' \
    '== h.mjs' 'ok 1 - h.mjs reads' '# pass 1' '# fail 0' '-- ok h.mjs' > "$w.test"
  [ "$( (. "$SRC/lib/zerotests.sh"; nocounts "$w") | sort | tr '\t\n' ':|')" = 'd.py:0|e.py:2|g.mjs:0|h.mjs:1|lib/f.mjs:0|' ] \
    || fail "nocounts() of skipped Python cases, a failed one, and node's line for a file with no case: $( (. "$SRC/lib/zerotests.sh"; nocounts "$w") | tr '\t\n' ':|')"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine, each by a direct call of the function that had the fault: the
# file count of a test run (watch(), testprogress()), the kept copies of a review a stop ends in a wait (apitries(),
# reviewed(), stopped()), the claude --help probe of a session on another CLI (session()) and the marks tidy() removes.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: once a run wrote its `files` log, testprogress() read nothing of the run's output but its case count,
# so a file that test.fileCommand ran alone and that printed 5 file results to stdout (the log naming it alone) counted
# as one file, and watch() let the wide run go on. Given 1 file, the ended run is counted at 5: <worktree>.wide.
t_h12widestdout() {
  setup '[]'; fx_wt : b.txt one
  mkdir -p "$FXWT.testlog" && printf '%s\n' 'TESTRUN files=1' '== a.test.sh' '-- ok a.test.sh' > "$FXWT.testlog/files" || fail "the run's log"
  { echo '== a.test.sh'; for f in a t1 t2 t3 t4; do echo "-- ok $f.test.sh"; done; } > "$T/$CASE/out"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'TEST_GIVEN=1; true & watch $! "$T/$CASE/out" "$FXWT.live" test; :'
  [ "$(cat "$FXWT.wide" 2>/dev/null)" = 5 ] || fail "a run given 1 file that printed 5 file results to stdout was not found wide: $(cat "$FXWT.wide" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches: a Codex review refused with a 429 on its err alone keeps its events and err (reviewkeep()), and
# apitries() waited to try again with that err still in place, so `control stop` in the wait (sleep, below) kept the
# same files again as <card>.review-2.
t_h12waitkeep() {
  setup '[]'; fx_wt : b.txt one
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'codexreview() { : > "$FXWT.events"; echo "ERROR: API Error: 429 Too Many Requests" > "$FXWT.err"
      echo "{\"step\":\"review\",\"model\":\"gpt-x\"}" > "$FXWT.spent"; echo "review failed (exit 1)$(reviewkeep "$FXWT" "" codex)"; return 2; }
    sleep() { stopped c7 7; exit 0; }
    record c7 7 start ok "{\"of\":\"review\"}" || exit 8
    apitries "$FXWT" review "$FXWT.events" codexreview "$FXWT"'
  [ "$RC" = 0 ] && [ -e "$ST/kept/c7/c7.review.events" ] && [ ! -e "$ST/kept/c7/c7.review-2.events" ] \
    || fail "a review stopped in the wait after a refused try kept its files twice, or not once (exit $RC): $(ls "$ST/kept/c7" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Bug it catches: reviewed() removed the failed first attempt's events but not its err in the pause before the run
# again, so `control stop` in the pause (sleep, below) called reviewkeep() on that err with no events, and it warned
# that the events, kept already, could not be kept.
t_h12pausekeep() {
  setup '[]'; fx_wt : b.txt one
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'review() { echo "{\"type\":\"x\"}" > "$FXWT.events"; echo "it failed" > "$FXWT.err"
      echo "{\"step\":\"review\",\"model\":\"gpt-x\"}" > "$FXWT.spent"; echo "review failed (exit 1)$(reviewkeep "$FXWT" "")"; return 2; }
    sleep() { stopped c7 7; exit 0; }
    record c7 7 start ok "{\"of\":\"review\"}" || exit 8
    reviewed "$FXWT" brief'
  [ "$RC" = 0 ] && [ -e "$ST/kept/c7/c7.review.err" ] && ! grep -q 'could not be kept' "$T/$CASE/run.out" \
    || fail "a review stopped in the pause said its kept events could not be kept, or kept none (exit $RC): $(ls "$ST/kept/c7" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Bug it catches: session() ran the claude --help probe (claudedyn()) for every seat, so a Codex build waited on a
# Claude probe whose answer it never reads. A seat on Claude still probes.
t_h12codexnoprobe() {
  setup '[]'; fx_wt : b.txt one
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'claudedyn() { echo "$SEATAGENT" >> "$T/$CASE/probed"; }; apitries() { :; }
    seat() { jq -cn --arg a "$SEATAGENT" "{model: \"m\", effort: \"high\", agent: \$a}"; }
    SEATAGENT=codex; session "$FXWT" "do it"; SEATAGENT=claude; session "$FXWT" "do it"; :'
  [ "$(cat "$T/$CASE/probed" 2>/dev/null)" = claude ] || fail "the claude --help probe ran for a Codex seat, or not for a Claude one: $(cat "$T/$CASE/probed" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches: tidy() left the marks a Codex try writes beside the worktree (<worktree>.out.codex and .out.cxbase,
# which only session() removed), so a card that `control stop` ended (clean()) left them in the cards folder.
t_h12tidymarks() {
  setup '[]'; fx_wt : b.txt one
  : > "$FXWT.out.codex" && echo '{}' > "$FXWT.out.cxbase" || fail "the marks"
  fx_in 'tidy "$FXWT"'
  [ ! -e "$FXWT.out.codex" ] && [ ! -e "$FXWT.out.cxbase" ] || fail "tidy() left a Codex try's marks: $(ls "$FXWT".out.* 2>&1)"
}

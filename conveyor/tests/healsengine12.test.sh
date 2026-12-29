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
# The 5 files are test files of the worktree's index: a name of no such file is not counted (t_h12widefixture).
t_h12widestdout() {
  setup '[]'; fx_wt 'touch a.test.sh t1.test.sh t2.test.sh t3.test.sh t4.test.sh' b.txt one
  mkdir -p "$FXWT.testlog" && printf '%s\n' 'TESTRUN files=1' '== a.test.sh' '-- ok a.test.sh' > "$FXWT.testlog/files" || fail "the run's log"
  { echo '== a.test.sh'; for f in a t1 t2 t3 t4; do echo "-- ok $f.test.sh"; done; } > "$T/$CASE/out"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'TEST_GIVEN=1; true & watch $! "$T/$CASE/out" "$FXWT.live" test; :'
  [ "$(cat "$FXWT.wide" 2>/dev/null)" = 5 ] || fail "a run given 1 file that printed 5 file results to stdout was not found wide: $(cat "$FXWT.wide" "$T/$CASE/run.out" 2>&1)"
}
# A missing mutation tree used to trigger recursive chmod and a second prune on every cleanup.
t_tidyprune() {
  setup '[]'; fx_wt : b.txt one
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'git() { [[ $* != *"worktree prune" ]] || echo prune; command git "$@"; }
    chmod() { [[ $* != *".mut" ]] || echo chmod; command chmod "$@"; }
    tidy "$FXWT"
    mkdir -p "$FXWT.mut" && tidy "$FXWT"'
  [ "$RC" = 0 ] && [ ! -e "$FXWT.mut" ] && [ "$(<"$T/$CASE/run.out")" = $'prune\nchmod\nprune' ] ||
    fail "wrong mutation cleanup: $(cat "$T/$CASE/run.out")"
}


# Bug it catches (#3165): a self-test of a test runner prints the runner's report lines for its fixture files, which
# are no test files of the worktree (one in a temp folder, one by a bare name of no file, b.txt a file of no test, and
# fx/c.test.js a file on disk the index does not hold). testprogress() counted them as test files that ran, so watch()
# found the run given 1 file wide and the card was stopped as running files it is not given.
t_h12widefixture() {
  setup '[]'; fx_wt 'touch s.test.sh' b.txt one
  mkdir -p "$FXWT/fx" "$FXWT.testlog" && touch "$FXWT/fx/c.test.js" && printf '%s\n' 'TESTRUN files=1' '== s.test.sh' '-- ok s.test.sh' > "$FXWT.testlog/files" || fail "the run's log"
  printf '%s\n' '== s.test.sh' '-- FAIL /tmp/x/b c.test.js 0s' '-- ok   a.test.js 0s' '-- ok b.txt' "-- ok $FXWT/fx/c.test.js" '-- ok s.test.sh' > "$T/$CASE/out"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'TEST_GIVEN=1; true & watch $! "$T/$CASE/out" "$FXWT.live" test; :'
  [ ! -e "$FXWT.wide" ] || fail "a run given 1 file whose output printed report lines of fixture files was found wide: $(cat "$FXWT.wide" "$T/$CASE/run.out" 2>&1)"
}

# Self-heals entry hba3ae20bf502. Bug it catches: with no tests.patterns in the pack, testprogress() counted only the
# worktree's *.test.* files, but a card's run selects by the default patterns (tests/, test_*.py), so two such files
# that ran (`-- ok tests/test_a.py`, `-- ok tests/test_b.py`) counted as none, and a run given 1 file was not found wide.
t_h12widepattern() {
  setup '[]'; fx_wt 'mkdir -p tests && touch tests/test_a.py tests/test_b.py' b.txt one
  mkdir -p "$FXWT.testlog" && printf '%s\n' 'TESTRUN files=1' '== tests/test_a.py' '-- ok tests/test_a.py' > "$FXWT.testlog/files" || fail "the run's log"
  printf '%s\n' '== tests/test_a.py' '-- ok tests/test_a.py' '-- ok tests/test_b.py' > "$T/$CASE/out"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'TEST_GIVEN=1; true & watch $! "$T/$CASE/out" "$FXWT.live" test; :'
  [ "$(cat "$FXWT.wide" 2>/dev/null)" = 2 ] || fail "a run given 1 file that reported 2 test files the default patterns select was not found wide: $(cat "$FXWT.wide" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches (#3165): the count of a narrow run kept to the worktree's test files must still stop a file command
# that really runs a second test file of the worktree. The card changes a.test.sh alone; test.fileCommand (run2.sh)
# runs it and then b.test.sh, and reports both: the card's test run stops with the reason that names a.test.sh.
t_h12widerun() {
  setup '[]'
  tune --arg c 'bash run2.sh' '.test.fileCommand = $c'
  fx_wt 'echo "# changed" >> a.test.sh' a.test.sh ':' b.test.sh ':' run2.sh 'bash "$1" && echo "-- ok $1"; bash b.test.sh && echo "-- ok b.test.sh"'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'tests "$FXWT"; :'
  grep -qF 'given 1 test file(s), reported 2 test files: a.test.sh, run alone by test.fileCommand, ran test files it is not given, so its run was stopped' "$FXWT.stop" 2>/dev/null \
    || fail "a file command that ran a second test file of the worktree was not stopped: $(cat "$FXWT.stop" "$FXWT.wide" "$T/$CASE/run.out" 2>&1)"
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

# Bug it catches (#3244): testprogress -w gave awk the worktree's test files in one environment string, and with
# thousands of files under long paths that string was over the 128 KB limit of one: the awk did not start ("Argument
# list too long") and no count was printed. 5,000 files of about 120 characters a path make a list of about 600 KB.
t_h12widelong() {
  setup '[]'; fx_wt 'd=tests/$(printf "%0100d" 0); mkdir -p "$d" && for i in $(seq 5000); do : > "$d/t$i.test.sh"; done' b.txt one
  local d; d=tests/$(printf '%0100d' 0)
  printf '%s\n' "-- ok $d/t1.test.sh" "-- ok $d/t5000.test.sh" '-- ok nofile.test.sh' > "$T/$CASE/out"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'testprogress -w "$FXWT" "$T/$CASE/out"'
  ! grep -q 'Argument list too long' "$T/$CASE/run.out" && grep -q '^{"run":2,' "$T/$CASE/run.out" \
    || fail "testprogress -w over a worktree of 5,000 test files did not count its 2 files (exit $RC): $(head -c 600 "$T/$CASE/run.out")"
}

# Bug it catches (#4520): testprogress() without -w still created tf=<(printf '%s\n' "$tl") even though awk never opens
# tf when wt is empty. With SIGPIPE ignored (as under systemd or pre-push runs), if awk exits before that printf runs,
# bash writes "printf: write error: Broken pipe" to stderr and contaminates the caller's output (e.g. fullfixlockfail).
t_h12nopipetf() {
  setup '[]'
  : > "$T/$CASE/out"
  ev_open awkdone && ev_open pfdone || fail "barrier setup failed"
  # Force the race deterministically: delay tf's printf until awk has exited and its tf descriptor is closed.
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'EV_FD=()
    trap "" PIPE
    awk() {
      local a fd="" rc=0
      for a in "$@"; do [[ $a != tf=/dev/fd/* ]] || fd=${a#tf=/dev/fd/}; done
      command awk "$@" || rc=$?
      if [ -n "$fd" ]; then
        eval "exec ${fd}<&-"
        ev_signal awkdone
        ev_wait pfdone 5 >/dev/null || rc=1
      fi
      return "$rc"
    }
    printf() {
      if [ "${1:-}" = "%s\n" ] && [ "${2:-}" = "" ]; then
        ev_wait awkdone 5 >/dev/null || return 1
        builtin printf "$@"; local rc=$?
        ev_signal pfdone
        return "$rc"
      fi
      builtin printf "$@"
    }
    testprogress "$T/$CASE/out"'
  [ "$RC" = 0 ] && ! grep -q 'Broken pipe' "$T/$CASE/run.out" && jq -e '.run == 0 and .of == null' "$T/$CASE/run.out" >/dev/null \
    || fail "testprogress without -w leaked a Broken pipe error or bad JSON (exit $RC): $(cat "$T/$CASE/run.out")"
}

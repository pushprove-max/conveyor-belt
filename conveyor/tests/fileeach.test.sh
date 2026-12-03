#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#1594): a card's test files run side by side, each on a test slot of its own (lib/fileeach.sh
# fileeach(), the command filecmd() of lib/testrun.sh makes for a card's list), with the result, failures and output
# of a run one at a time, never more at once than the slots the run holds, and all of them stopped with the run.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fileeach.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/gitfence.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/wait.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# A test file <name> of the worktree that waits, up to 10 s times the load factor, until <n> files of the run have
# begun (each leaves its mark in $T/$CASE/at), prints how many it saw, then passes, or with fail prints a failing case
# `bad` and fails. Run one at a time, the first sees 1 and the run takes 10 s a file.
sidefile() { # <name> <n> [fail]
  local end='echo "ok one"'; [ "${3:-}" != fail ] || end='echo "FAIL [bad]: wrong"; exit 1'
  printf '%s\n' "d=$T/$CASE/at; mkdir -p \"\$d\"; : > \"\$d/\$CONVEYOR_TEST_N\"" \
    "i=0; while [ \"\$(ls \"\$d\" | wc -l)\" -lt $2 ] && [ \$i -lt $(loadlimit 200) ]; do i=\$((i + 1)); sleep 0.05; done" \
    'echo "saw $(ls "$d" | wc -l)"' "$end" > "$T/$CASE/wt/$1"
}
# A pool command (test.poolCommand) of the case, $T/$CASE/pool.sh: each worker adds its pid to $T/$CASE/workers as it
# starts, then for each path it reads prints `== <file>`, runs the file with bash, prints a `TESTRUN sec` line of fixed
# numbers and its end line. On die.test.sh it prints `dying` and ends with no end line, as a worker that crashed. On
# late.test.sh, the worker's end (TERM) prints `-- ok late.test.sh` as it ends: a file that ended after the run's last
# read of its worker and before the run stopped that worker.
poolcmd() {
  printf '%s\n' "echo \$\$ >> '$T/$CASE/workers'" 'while IFS= read -r f; do' '  echo "== $f"' \
    '  [ "$f" != die.test.sh ] || { echo dying; exit 3; }' \
    '  [ "$f" != late.test.sh ] || trap '\''echo "-- ok $f"; exit 143'\'' TERM' '  if bash "$f"; then r=ok; else r=FAIL; fi' \
    '  printf "TESTRUN sec\t%s\t0.1\t0.0\n" "$f"; echo "-- $r $f"' 'done' > "$T/$CASE/pool.sh"
  echo "bash $T/$CASE/pool.sh"
}

# Bug it catches (#1594): a card's Test step ran its files one at a time, though test slots were free, so its time grew
# with the number of files. Three files on a pool of three each wait for the other two: run side by side, each sees all
# three begun, and the output is each file's whole, in the list's order, with its end line, as a run one at a time
# prints it (testfails() reads a case under the file whose `== ` line is the last before it).
t_fileeachside() {
  local rc f
  sidewt 3; for f in a b c; do sidefile "$f.test.sh" 3; done
  siderun a.test.sh b.test.sh c.test.sh > "$T/$CASE/out" 2>&1; rc=$?
  [ "$rc" = 0 ] || fail "the run of three files that pass exited $rc: $(cat "$T/$CASE/out" "$T/$CASE/wt.test" 2>&1)"
  [ "$(grep -c '^saw 3$' "$T/$CASE/wt.test")" = 3 ] || fail "the three files of a pool of three did not run at the same time: $(cat "$T/$CASE/wt.test")"
  [ "$(tr '\n' '|' < "$T/$CASE/wt.test")" = "== a.test.sh|saw 3|ok one|-- ok a.test.sh|== b.test.sh|saw 3|ok one|-- ok b.test.sh|== c.test.sh|saw 3|ok one|-- ok c.test.sh|" ] \
    || fail "the output is not each file's whole, in the list's order: $(cat "$T/$CASE/wt.test")"
  [ "$(jq -c '[.of, .passed, .files]' "$T/$CASE/fails")" = '[3,["a.test.sh","b.test.sh","c.test.sh"],[]]' ] \
    || fail "the run's result is not three files that passed: $(cat "$T/$CASE/fails")"
}

# Bug it catches (#1594): with fewer free slots than files, the files ran past the slots, so eight cards testing at
# once overran the machine. A pool of three, slot 1 held by another run (as another card's test step holds one), and
# four files: each names the slot of the pool it holds (a descriptor of its own on that slot's file, whose lock is
# held), then counts the files running beside it (a mark in $T/$CASE/at, holding its slot, from once it has its slot
# until it ends) until it has seen two and for half a second more, and says when two marks there name one slot. Each
# holds slot 2 or 3, none ever sees more than two, no two at once hold one slot (#1594, E8: two files on slot 2 alone
# ran beside each other past the one slot they held), and two did run at the same time (else the cap would prove
# nothing). A run that took no slot, or took the held one, names none or slot 1.
t_fileeachcap() {
  local rc f p=$T/$CASE/slots hp w
  sidewt 3; mkdir -p "$p" && : >> "$p/1" || fail "the pool's slot 1"
  ( exec {h}>> "$p/1"; flock "$h"; exec sleep 300 ) & hp=$! # sleep: the other run, holding slot 1 until the case ends it
  wait_until "! flock -n '$p/1' true" || fail "the other run did not take slot 1"
  w="while [ \$i -lt $(loadlimit 200) ]; do c=\$(ls \"\$d\" | wc -l); [ \"\$c\" -le \$m ] || m=\$c; [ -z \"\$(cat \"\$d\"/* 2>/dev/null | sort | uniq -d)\" ] || : > \"$T/$CASE/same\"; [ \$m -ge 2 ] && [ \$i -ge 10 ] && break; i=\$((i + 1)); sleep 0.05; done" # sleep: each file counts the others beside it for its whole run, in its own shell (no wait_until there)
  for f in a b c d; do
    printf '%s\n' "d=$T/$CASE/at; mkdir -p \"\$d\"; m=0 i=0 s=none" \
      "for x in /dev/fd/*; do for k in 1 2 3; do [ \"\$x\" -ef \"$p/\$k\" ] && ! flock -n \"$p/\$k\" true && s=\$k; done; done" \
      "echo \"\$s\" > \"$T/$CASE/slot.\$CONVEYOR_TEST_N\"; echo \"\$s\" > \"\$d/\$CONVEYOR_TEST_N\"" "$w" \
      "echo \"\$m\" > \"$T/$CASE/max.\$CONVEYOR_TEST_N\"; rm -f \"\$d/\$CONVEYOR_TEST_N\"" > "$T/$CASE/wt/$f.test.sh"
  done
  siderun a.test.sh b.test.sh c.test.sh d.test.sh > "$T/$CASE/out" 2>&1; rc=$?
  kill "$hp" 2>/dev/null; wait "$hp" 2>/dev/null
  [ "$rc" = 0 ] || fail "the run of four files that pass exited $rc: $(cat "$T/$CASE/out" "$T/$CASE/wt.test" 2>&1)"
  f=$(cat "$T/$CASE"/slot.* 2>/dev/null | tr '\n' ' ')
  [[ $f =~ ^([23]\ ){4}$ ]] || fail "not each of the four files held slot 2 or 3 of the pool while slot 1 was another run's: $f"
  f=$(cat "$T/$CASE"/max.* 2>/dev/null | sort -n | tr '\n' ' ')
  [ "$(wc -w <<<"$f")" = 4 ] || fail "not each of the four files said how many ran beside it: $f"
  [ "$(awk '{ print $NF }' <<<"$f")" = 2 ] || fail "with two free slots of a pool of three, the most files that ran at once was not two: $f"
  [ ! -e "$T/$CASE/same" ] || fail "two files ran at the same time on one slot: $(cat "$T/$CASE"/slot.* | tr '\n' ' ')"
}

# Bug it catches (#1594): a file that failed among others running beside it was lost (its exit, or its case put under
# another file's `== ` line as the outputs mixed), so the step passed or named the wrong file. Three files side by side,
# the second failing its case `bad`: the run fails, and its failures name b.test.sh with that case, a and c passed.
t_fileeachfail() {
  local rc f
  sidewt 3; sidefile a.test.sh 3; sidefile b.test.sh 3 fail; sidefile c.test.sh 3
  siderun a.test.sh b.test.sh c.test.sh > "$T/$CASE/out" 2>&1; rc=$?
  [ "$rc" = 1 ] || fail "the run with a failing file exited $rc, not 1: $(cat "$T/$CASE/out" "$T/$CASE/wt.test" 2>&1)"
  [ "$(grep -c '^saw 3$' "$T/$CASE/wt.test")" = 3 ] || fail "the three files did not run at the same time: $(cat "$T/$CASE/wt.test")"
  f=$(jq -c '[(.files | map([.file, (.cases | map(.name))])), .passed]' "$T/$CASE/fails")
  [ "$f" = '[[["b.test.sh",["bad"]]],["a.test.sh","c.test.sh"]]' ] || fail "the failure does not name b.test.sh and its case alone: $f $(cat "$T/$CASE/wt.test")"
}

# Bug it catches (#1594, the scope check of #350 and R135): run side by side, a file whose run ran another file of the
# list was never stopped, as both had begun before it reported the other: two files begun, two files reported. Two
# files on a pool of two wait until both have begun; a.test.sh's run then reports both in a log of its own, as a
# runner that runs files it is not given does, and b.test.sh's reports b.test.sh in another log; then each runs on.
# Each log names b.test.sh once, so a check of each log alone passes it. The run is stopped well before their 30 s,
# and <worktree>.wide names b.test.sh, reported twice though begun once.
t_fileeachwide() {
  local rc f s=$SECONDS lim w
  sidewt 2
  w="while [ \"\$(ls \"\$d\" | wc -l)\" -lt 2 ] && [ \$i -lt $(loadlimit 200) ]; do i=\$((i + 1)); sleep 0.05; done" # sleep: each file waits for the other to begin, in its own shell (no wait_until there)
  for f in a b; do
    printf '%s\n' "d=$T/$CASE/at; mkdir -p \"\$d\"; : > \"\$d/\$CONVEYOR_TEST_N\"; i=0" "$w" \
      "for g in $([ $f = a ] && echo 'a b' || echo b); do echo \"-- ok \$g.test.sh\" >> \"\$CONVEYOR_TEST_LOG/inner.$f\"; done" \
      'exec sleep 30' > "$T/$CASE/wt/$f.test.sh" # sleep: a long run, which the stop cuts
  done
  siderun a.test.sh b.test.sh > "$T/$CASE/out" 2>&1; rc=$?
  lim=$(loadlimit 20 30) # under the files' 30 s
  [ "$rc" != 0 ] && [ $((SECONDS - s)) -lt "$lim" ] || fail "the run whose a.test.sh reported b.test.sh too was not stopped (exit $rc, $((SECONDS - s))s; limit $lim s): $(cat "$T/$CASE/wt.testlog"/inner.* 2>&1)"
  [ "$(cat "$T/$CASE/wt.wide" 2>&1)" = $'2\nb.test.sh\nbegun 1' ] || fail "the stop does not name b.test.sh, reported twice and begun once: $(cat "$T/$CASE/wt.wide" 2>&1)"
}

# Bug it catches (#1594): a file's end line was logged by the run only once it was free to read the file's exit, as
# when it waited for a slot for the next file, so a machine that stopped then lost the file's pass, and the card ran it
# again. A pool of two and three files: a.test.sh passes and leaves a process that holds its slot until $T/$CASE/go,
# and b.test.sh waits for go, so the run waits for a slot for c.test.sh. Once a.test.sh's command has ended, its pass
# is in the log, and the log as a stopped machine leaves it then (copied) reads a.test.sh passed (testfails()). Then
# go: the run ends with all three passed.
t_fileeachkeep() {
  local rc sp
  sidewt 2; sidefile c.test.sh 1
  printf '%s\n' "$(wait_fn)" "( wait_poll [ -e $T/$CASE/go ] ) < /dev/null > /dev/null 2>&1 &" "echo ok > $T/$CASE/a.done" > "$T/$CASE/wt/a.test.sh" # a process a.test.sh leaves, in its own shell (no wait_until there)
  printf '%s\n' "$(wait_fn)" "wait_poll [ -e $T/$CASE/go ]" > "$T/$CASE/wt/b.test.sh" # b.test.sh holds its slot until go, in its own shell (no wait_until there)
  siderun a.test.sh b.test.sh c.test.sh > "$T/$CASE/out" 2>&1 & sp=$!
  wait_until "[ -s '$T/$CASE/a.done' ]" || { touch "$T/$CASE/go"; wait "$sp"; fail "a.test.sh did not run: $(cat "$T/$CASE/out" "$T/$CASE/wt.test" 2>&1)"; }
  WAIT_CEILING=$(loadlimit 10) wait_until "grep -qxF -- '-- ok a.test.sh' '$T/$CASE/wt.testlog/files'" \
    || { touch "$T/$CASE/go"; wait "$sp"; fail "a.test.sh's pass was not logged while the run waited for a slot: $(cat "$T/$CASE/wt.testlog/files")"; }
  cp -R "$T/$CASE/wt.testlog" "$T/$CASE/cut.testlog" && : > "$T/$CASE/cut.test" || fail "the copy of the log"
  rc=$( (cd "$R" && . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/serve.sh")" && testfails "$T/$CASE/cut.test" 137 | jq -c .passed) 2>&1)
  touch "$T/$CASE/go"; wait "$sp"; [ $? = 0 ] || fail "the run of three files that pass failed: $(cat "$T/$CASE/out" "$T/$CASE/wt.test" 2>&1)"
  [ "$rc" = '["a.test.sh"]' ] || fail "the log of the run stopped after a.test.sh passed does not read a.test.sh passed: $rc $(cat "$T/$CASE/cut.testlog/files")"
  [ "$(jq -c .passed "$T/$CASE/fails")" = '["a.test.sh","b.test.sh","c.test.sh"]' ] || fail "the run's result is not three files that passed: $(cat "$T/$CASE/fails")"
}

# Bug it catches: a file's runner that logged its pass (`-- ok <file>` in a log of its own, as .conveyor/test-changed.sh
# does) and then cleaned up had no end line in the run's log `files` yet, so a machine that stopped in that cleanup
# left the file open there, testfails() dropped its pass, and recovery ran it again. a.test.sh logs its pass in a log
# of its own, then waits for $T/$CASE/go; the log as a stopped machine leaves it then (copied) reads a.test.sh passed.
# Bug it catches too (#1594 follow-up): when the run's limit fires in that cleanup (exit 124), testfails() put a.test.sh
# in passed but still named it as the timeout's file and in stopped, so the main-red check blamed a file that passed.
# Bug it catches (E1): on test slots a file's output is held in files.out/<k> until it ends, so the case count its
# runner prints as it starts (pytest at collection) reached the Board only once the run was over: the live record had
# no tests while the file ran. b.test.sh prints its count and ends, held behind a.test.sh; a.test.sh waits until the
# live record has b's count with a.test.sh running (watch() has looked since b ended), then prints its own count and
# waits for go, so only its held output changes then: the live record must add that count too.
# The real Test step (testonce(), watch()) is polled while it runs: only a live run's watch shows whether a count still
# held reaches the Board; a call of testprogress() (testcount.test.sh testcountslotcases) cannot.
t_fileeachlivecases() {
  local sp lv=$T/$CASE/wt.live
  sidewt 2
  printf '%s\n' "$(wait_fn)" "wait_poll jq -e '.files.now.file == \"a.test.sh\" and .tests.of == 2' '$lv'" 'echo "TESTRUN cases=3"' \
    "wait_poll [ -e '$T/$CASE/go' ]" 'echo "ok one"' > "$T/$CASE/wt/a.test.sh" # the file's own shell (no wait_until there)
  printf '%s\n' 'echo "TESTRUN cases=2"' 'echo "ok two"' > "$T/$CASE/wt/b.test.sh"
  siderun a.test.sh b.test.sh > "$T/$CASE/out" 2>&1 & sp=$!
  wait_until "jq -e '.tests.of == 5' '$lv'" "cat '$lv'" || { touch "$T/$CASE/go"; wait "$sp"; fail "the live record of a run on slots never had the case counts a.test.sh (3, still running) and b.test.sh (2, ended, held) printed"; }
  touch "$T/$CASE/go"; wait "$sp" || fail "the run of two files that pass failed: $(cat "$T/$CASE/out" "$T/$CASE/wt.test" 2>&1)"
}

t_fileeachrunnerok() {
  local rc sp l=$T/$CASE/wt.testlog/a
  sidewt 1
  printf '%s\n' "$(wait_fn)" "printf '== a.test.sh\nok one\n-- ok a.test.sh\n' > $l" "wait_poll [ -e $T/$CASE/go ]" > "$T/$CASE/wt/a.test.sh" # the runner's cleanup, in its own shell (no wait_until there)
  siderun a.test.sh > "$T/$CASE/out" 2>&1 & sp=$!
  wait_until "grep -qxF -- '-- ok a.test.sh' '$l'" || { touch "$T/$CASE/go"; wait "$sp"; fail "a.test.sh did not log its pass: $(cat "$T/$CASE/out" "$T/$CASE/wt.test" 2>&1)"; }
  cp -R "$T/$CASE/wt.testlog" "$T/$CASE/cut.testlog" && : > "$T/$CASE/cut.test" || fail "the copy of the log"
  rc=$( (cd "$R" && . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/serve.sh")" && testfails "$T/$CASE/cut.test" 137 | jq -c .passed \
    && testfails "$T/$CASE/cut.test" 124 | jq -c '[.passed, .timeout.file, .stopped]') 2>&1)
  touch "$T/$CASE/go"; wait "$sp"; [ $? = 0 ] || fail "the run of a file that passes failed: $(cat "$T/$CASE/out" "$T/$CASE/wt.test" 2>&1)"
  grep -qxF '== a.test.sh' "$T/$CASE/cut.testlog/files" && ! grep -qF -- '-- ok' "$T/$CASE/cut.testlog/files" || fail "the copy is not of a.test.sh begun and not ended in files: $(cat "$T/$CASE/cut.testlog/files")"
  [ "$rc" = $'["a.test.sh"]\n[["a.test.sh"],null,[]]' ] \
    || fail "the log of a run stopped (exit 137, then 124) as a.test.sh's runner cleaned up after its pass does not read a.test.sh passed, named neither as the timeout's file nor stopped: $rc $(cat "$T/$CASE/cut.testlog"/*)"
}

# Bug it catches (#1594): the run's limit stopped the runner but not the files beside the one it waited for, which ran
# on, holding their slots. Three files that never end, side by side, and the run's limit (testTimeout 2): the run times
# out, each file is printed begun with no end line, and none of their processes is left.
t_fileeachstop() {
  local rc f pids=()
  sidewt 3
  for f in a b c; do
    printf '%s\n' "d=$T/$CASE/at; mkdir -p \"\$d\"; echo \$\$ > \"\$d/\$CONVEYOR_TEST_N\"; echo begun; exec sleep 300" > "$T/$CASE/wt/$f.test.sh" # sleep: a file that runs until the run's limit stops it
  done
  SIDELIMIT=2 siderun a.test.sh b.test.sh c.test.sh > "$T/$CASE/out" 2>&1; rc=$?
  [ "$rc" = 124 ] || fail "the run of files that never end did not time out (exit $rc): $(cat "$T/$CASE/out" "$T/$CASE/wt.test" 2>&1)"
  mapfile -t pids < <(cat "$T/$CASE/at"/* 2>/dev/null)
  [ ${#pids[@]} = 3 ] || fail "not each of the three files began before the run's limit: ${pids[*]} $(cat "$T/$CASE/wt.test")"
  for f in "${pids[@]}"; do wait_until "! kill -0 $f 2>/dev/null" || fail "a file's process ran on after the run's limit stopped the run: $f"; done
  [ "$(grep -v '^conveyor: ' "$T/$CASE/wt.test" | tr '\n' '|')" = "== a.test.sh|begun|== b.test.sh|begun|== c.test.sh|begun|" ] \
    || fail "the stopped files are not each printed begun with no end line: $(cat "$T/$CASE/wt.test")"
}

# Bug it catches (#2049): with test.poolCommand a card's files did not go to persistent workers, or the workers' output
# lost each file's own lines. Four files on a pool of two slots, through the pack's pool command: each waits until two
# files have begun, so one worker alone fails them; c.test.sh fails its case `bad`. Two workers run all four, and the
# output is each file's whole in the list's order, with the worker's `TESTRUN sec` and end line, as a file run alone.
# No file sees SIGPIPE ignored, as the run's own writes to the workers have it.
t_fileeachpool() {
  local rc f c pc
  sidewt 2; pc=$(poolcmd)
  for f in a b c d; do
    printf '%s\n' "$(wait_fn 30)" "mkdir -p '$T/$CASE/at'; : > '$T/$CASE/at/$f'" "two() { [ \"\$(ls '$T/$CASE/at' | wc -l)\" -ge 2 ]; }" \
      "wait_poll two" "trap -p PIPE >> '$T/$CASE/pipe'" "echo 'ran $f'" > "$T/$CASE/wt/$f.test.sh" # the file's own shell (no wait_until there)
  done
  echo 'echo "FAIL [bad]: wrong"; exit 1' >> "$T/$CASE/wt/c.test.sh"
  SIDEPOOL=$pc siderun a.test.sh b.test.sh c.test.sh d.test.sh > "$T/$CASE/out" 2>&1; rc=$?
  [ "$rc" = 1 ] || fail "the pool run with a failing file exited $rc, not 1: $(cat "$T/$CASE/out" "$T/$CASE/wt.test" 2>&1)"
  [ "$(wc -l < "$T/$CASE/workers")" = 2 ] || fail "four files on a pool of two slots did not run on two workers: $(cat "$T/$CASE/workers" 2>&1)"
  # The run ignores SIGPIPE for its writes to the workers; a test run by a worker must not inherit that.
  [ -e "$T/$CASE/pipe" ] && [ ! -s "$T/$CASE/pipe" ] || fail "a file run by a pool worker had SIGPIPE ignored: $(cat "$T/$CASE/pipe" 2>&1)"
  f=''; for c in a b c d; do f+="== $c.test.sh|ran $c|"; [ $c != c ] || f+='FAIL [bad]: wrong|'; f+="TESTRUN sec $c.test.sh 0.1 0.0|-- $([ $c = c ] && echo FAIL || echo ok) $c.test.sh|"; done
  [ "$(tr '\n\t' '| ' < "$T/$CASE/wt.test")" = "$f" ] || fail "the pool's output is not each file's whole, in the list's order: $(cat "$T/$CASE/wt.test")"
  f=$(jq -c '[(.files | map([.file, (.cases | map(.name))])), .passed]' "$T/$CASE/fails")
  [ "$f" = '[[["c.test.sh",["bad"]]],["a.test.sh","b.test.sh","d.test.sh"]]' ] || fail "the failure does not name c.test.sh and its case alone: $f"
}

# Bug it catches (#2049): a pool file past its time limit hung the run or took the other workers with it, and a worker
# that ended mid-file lost the files after it. On a pool of two slots: a.test.sh (`# timeout: 2`) never ends; b.test.sh
# waits until four workers have started, so it passes only while its own worker lives through a.test.sh's end;
# die.test.sh ends its worker; c.test.sh runs on the fourth. The run exits 124 well before a.test.sh's 30 s, says
# a.test.sh timed out, fails die.test.sh, and passes b and c.
t_fileeachpooltime() {
  local rc pc s=$SECONDS
  sidewt 2; pc=$(poolcmd)
  printf '%s\n' '# timeout: 2' 'echo begun; exec sleep 30' > "$T/$CASE/wt/a.test.sh" # sleep: a file its time limit stops
  printf '%s\n' "$(wait_fn 30)" "four() { [ \"\$(wc -l < '$T/$CASE/workers')\" -ge 4 ]; }" 'wait_poll four' 'echo "ran b"' > "$T/$CASE/wt/b.test.sh" # the file's own shell (no wait_until there)
  echo 'echo "ran c"' > "$T/$CASE/wt/c.test.sh"; echo 'echo "not run"' > "$T/$CASE/wt/die.test.sh"
  SIDEPOOL=$pc siderun a.test.sh b.test.sh die.test.sh c.test.sh > "$T/$CASE/out" 2>&1; rc=$?
  [ "$rc" = 124 ] && [ $((SECONDS - s)) -lt 30 ] || fail "the pool run with a file past its limit did not time out before the file's 30 s (exit $rc, $((SECONDS - s)) s): $(cat "$T/$CASE/out" "$T/$CASE/wt.test" 2>&1)"
  [ "$(wc -l < "$T/$CASE/workers")" = 4 ] || fail "the timed-out and the ended worker were not each replaced once: $(cat "$T/$CASE/workers")"
  grep -q '^conveyor: a.test.sh timed out' "$T/$CASE/wt.test" && grep -qxF -- '-- timeout a.test.sh' "$T/$CASE/wt.testlog/files" \
    || fail "a.test.sh is not said timed out: $(cat "$T/$CASE/wt.test" "$T/$CASE/wt.testlog/files")"
  grep -qxF 'dying' "$T/$CASE/wt.test" && grep -q '^conveyor: the pool worker ended while it ran die.test.sh' "$T/$CASE/wt.test" && grep -qxF -- '-- FAIL die.test.sh' "$T/$CASE/wt.test" \
    || fail "die.test.sh, whose worker ended, did not fail with its output and the reason: $(cat "$T/$CASE/wt.test")"
  grep -qxF -- '-- ok b.test.sh' "$T/$CASE/wt.test" && grep -qxF -- '-- ok c.test.sh' "$T/$CASE/wt.test" \
    || fail "b.test.sh and c.test.sh did not both pass after the other worker's end: $(cat "$T/$CASE/wt.test")"
}

# Bug it catches: a pool file past its time limit whose worker wrote `-- ok <file>` after the run's look for its end
# line found none, and before the timeout cut the file's output, was printed passed while its log line said
# `-- timeout`: the cut took the worker's output as it was then, not as the look read it. An awk earlier in PATH
# plays the worker at that point: at the first look for hold.test.sh's end line (one that found none: no
# `<line> <exit>`) once its 2 s limit is past, it adds the worker's `-- ok hold.test.sh` just after the look's read, once.
t_fileeachpoolrace() {
  local pc a; a=$(command -v awk)
  sidewt 1; pc=$(poolcmd); mkdir -p "$T/$CASE/bin"
  printf '%s\n' '# timeout: 2' "echo \$EPOCHSECONDS > '$T/$CASE/began'; exec sleep 30" > "$T/$CASE/wt/hold.test.sh" # sleep: a file its time limit stops
  printf '%s\n' '#!/usr/bin/env bash' "o=\$('$a' \"\$@\"); r=\$?; [ -z \"\$o\" ] || printf '%s\n' \"\$o\"" \
    "[[ \$o != *' '* ]] && [[ \" \$* \" == *' f=hold.test.sh '*'\"-- ok \" f'* ]] && [ ! -e '$T/$CASE/wrote' ] && [ -s '$T/$CASE/began' ] || exit \$r" \
    "[ \"\$EPOCHSECONDS\" -ge \$((\$(cat '$T/$CASE/began') + 2)) ] || exit \$r" \
    ": > '$T/$CASE/wrote'; echo '-- ok hold.test.sh' >> \"\${!#}\"; exit \$r" > "$T/$CASE/bin/awk" && chmod +x "$T/$CASE/bin/awk" || fail "the awk stand-in"
  PATH=$T/$CASE/bin:$PATH SIDEPOOL=$pc siderun hold.test.sh > "$T/$CASE/out" 2>&1
  [ -e "$T/$CASE/wrote" ] && grep -qxF -- '-- timeout hold.test.sh' "$T/$CASE/wt.testlog/files" \
    || fail "the worker's late end line was never written at the timeout's look, so the case proves nothing: $(cat "$T/$CASE/wt.testlog/files" "$T/$CASE/out" 2>&1)"
  ! grep -qxF -- '-- ok hold.test.sh' "$T/$CASE/wt.test" && grep -q '^conveyor: hold.test.sh timed out' "$T/$CASE/wt.test" \
    || fail "hold.test.sh, logged -- timeout, is printed with the pass its worker wrote after the look that found no end line: $(cat "$T/$CASE/wt.test")"
}

# Bug it catches (#2049 follow-up): when the run's limit stopped a pool run (fe_stop), each busy worker's file was
# printed `== <file>` with none of its output, as that output was left in the worker's own log, then deleted. Two
# files that never end on a pool of two slots and the run's limit (testTimeout 2): each is printed begun, with no end line.
t_fileeachpoolstop() {
  local rc f pc
  sidewt 2; pc=$(poolcmd)
  for f in a b; do echo 'echo begun; exec sleep 300' > "$T/$CASE/wt/$f.test.sh"; done # sleep: a file that runs until the run's limit stops it
  SIDELIMIT=2 SIDEPOOL=$pc siderun a.test.sh b.test.sh > "$T/$CASE/out" 2>&1; rc=$?
  [ "$rc" = 124 ] || fail "the pool run of files that never end did not time out (exit $rc): $(cat "$T/$CASE/out" "$T/$CASE/wt.test" 2>&1)"
  [ "$(grep -v '^conveyor: ' "$T/$CASE/wt.test" | tr '\n' '|')" = "== a.test.sh|begun|== b.test.sh|begun|" ] \
    || fail "the stopped pool files are not each printed begun with no end line: $(cat "$T/$CASE/wt.test")"
}

# Bug it catches (#2049 follow-up): when a fast pool run stopped at its first failure (fe_halt), the file still running
# on another worker was printed `== <file>` with none of its output. On a pool of two slots, b.test.sh prints `begun`
# and never ends; a.test.sh fails once b.test.sh has begun. b.test.sh is printed with `begun` and as not finished.
t_fileeachpoolhalt() {
  local rc pc
  sidewt 2; pc=$(poolcmd)
  printf '%s\n' "$(wait_fn 30)" "wait_poll [ -e '$T/$CASE/b' ]" 'echo "FAIL [bad]: wrong"; exit 1' > "$T/$CASE/wt/a.test.sh" # the file's own shell (no wait_until there)
  echo "echo begun; : > '$T/$CASE/b'; exec sleep 300" > "$T/$CASE/wt/b.test.sh" # sleep: a file that runs until the run's first failure stops it
  SIDEFAST=1 SIDEPOOL=$pc siderun a.test.sh b.test.sh > "$T/$CASE/out" 2>&1; rc=$?
  [ "$rc" = 1 ] || fail "the fast pool run with a failing file exited $rc, not 1: $(cat "$T/$CASE/out" "$T/$CASE/wt.test" 2>&1)"
  [ "$(sed -n '/^== b.test.sh$/,$p' "$T/$CASE/wt.test" | tr '\n' '|')" = "== b.test.sh|begun|conveyor: b.test.sh did not finish, and is not run: the run stopped at its first failure|" ] \
    || fail "b.test.sh, stopped by a.test.sh's failure, is not printed with its output and as not finished: $(cat "$T/$CASE/wt.test")"
}

# Bug it catches (#2049 follow-up): a pool file whose worker wrote `-- ok <file>` after the run's last read of it and
# before the run's limit stopped it (fe_stop) was printed as passed, but the run's log had no end line for it.
# late.test.sh's worker writes its end line as it is stopped (poolcmd): the output and the log both say it passed.
t_fileeachpoollatestop() {
  local rc pc
  sidewt 1; pc=$(poolcmd)
  echo 'echo begun; exec sleep 300' > "$T/$CASE/wt/late.test.sh" # sleep: a file that runs until the run's limit stops it
  SIDELIMIT=2 SIDEPOOL=$pc siderun late.test.sh > "$T/$CASE/out" 2>&1; rc=$?
  [ "$rc" = 124 ] || fail "the pool run stopped at its limit did not time out (exit $rc): $(cat "$T/$CASE/out" "$T/$CASE/wt.test" 2>&1)"
  grep -qxF -- '-- ok late.test.sh' "$T/$CASE/wt.test" && grep -qxF -- '-- ok late.test.sh' "$T/$CASE/wt.testlog/files" \
    || fail "late.test.sh, whose worker wrote its end line as the run's limit stopped it, is not ok in both the output and the log: $(cat "$T/$CASE/wt.test" "$T/$CASE/wt.testlog/files")"
}

# Bug it catches (#2049 follow-up): as above, when a fast pool run's first failure stopped the worker (fe_halt): the
# output printed the file's `-- ok` line and that it did not finish, and the log said it was not run.
t_fileeachpoollatehalt() {
  local rc pc
  sidewt 2; pc=$(poolcmd)
  printf '%s\n' "$(wait_fn 30)" "wait_poll [ -e '$T/$CASE/late' ]" 'echo "FAIL [bad]: wrong"; exit 1' > "$T/$CASE/wt/a.test.sh" # the file's own shell (no wait_until there)
  echo "echo begun; : > '$T/$CASE/late'; exec sleep 300" > "$T/$CASE/wt/late.test.sh" # sleep: a file that runs until the run's first failure stops it
  SIDEFAST=1 SIDEPOOL=$pc siderun a.test.sh late.test.sh > "$T/$CASE/out" 2>&1; rc=$?
  [ "$rc" = 1 ] || fail "the fast pool run with a failing file exited $rc, not 1: $(cat "$T/$CASE/out" "$T/$CASE/wt.test" 2>&1)"
  # The worker's shell may print its own `Terminated` line for the stopped file, between the two.
  sed -n '/^== late.test.sh$/,$p' "$T/$CASE/wt.test" | grep -vx 'Terminated.*' | tr '\n' '|' | grep -qxF '== late.test.sh|begun|-- ok late.test.sh|' \
    || fail "late.test.sh, whose worker wrote its end line as a.test.sh's failure stopped it, is not printed ok alone: $(cat "$T/$CASE/wt.test")"
  grep -qxF -- '-- ok late.test.sh' "$T/$CASE/wt.testlog/files" && ! grep -qxF -- '-- notrun late.test.sh' "$T/$CASE/wt.testlog/files" \
    || fail "late.test.sh is not logged ok alone: $(cat "$T/$CASE/wt.testlog/files")"
}

# Bug it catches: a pool worker was given no failed mark (CONVEYOR_TEST_RED), so a fast pool run stopped the other
# workers only at the failed file's end line, not at its first failed case, as a run of files alone does. Two slots:
# a.test.sh makes its worker's mark once b.test.sh runs, then waits, still running, for b.test.sh to be stopped.
t_fileeachpoolred() {
  local rc pc
  sidewt 2; pc=$(poolcmd)
  printf '%s\n' "$(WAIT_CEILING=20 wait_fn)" "wait_poll [ -e '$T/$CASE/bbegun' ]" ': > "$CONVEYOR_TEST_RED"' \
    "wait_poll [ -e '$T/$CASE/bstopped' ] && echo 'b stopped first'" 'echo "FAIL [bad]: wrong"; exit 1' > "$T/$CASE/wt/a.test.sh" # the file's own shell (no wait_until there)
  echo "trap \": > '$T/$CASE/bstopped'; exit 143\" TERM; : > '$T/$CASE/bbegun'; sleep 300 & wait" > "$T/$CASE/wt/b.test.sh" # sleep: a file that runs until the run's first failure stops it
  SIDEFAST=1 SIDEPOOL=$pc siderun a.test.sh b.test.sh > "$T/$CASE/out" 2>&1; rc=$?
  [ "$rc" = 1 ] || fail "the fast pool run with a failing file exited $rc, not 1: $(cat "$T/$CASE/out" "$T/$CASE/wt.test" 2>&1)"
  sed -n '/^== a.test.sh$/,/^-- /p' "$T/$CASE/wt.test" | grep -qxF 'b stopped first' \
    || fail "b.test.sh was not stopped while a.test.sh, its worker's mark made, still ran: $(cat "$T/$CASE/wt.test")"
  grep -qxF -- '-- FAIL a.test.sh' "$T/$CASE/wt.testlog/files" && grep -qxF -- '-- notrun b.test.sh' "$T/$CASE/wt.testlog/files" \
    || fail "a.test.sh is not logged failed and b.test.sh not run: $(cat "$T/$CASE/wt.testlog/files")"
}

# Bug it catches (#2049): a fast pool run went on past its first failure, and a run of failed files alone (fileeach()
# one, the run of a list's `fail` lines) went to the pool, not to test.fileCommand. One slot, a.test.sh fails: b and c
# are not run, and one worker started. Then a.test.sh alone, with the pool command still set, runs with bash.
t_fileeachpoolfast() {
  local rc pc
  sidewt 1; pc=$(poolcmd)
  echo 'echo "FAIL [bad]: wrong"; exit 1' > "$T/$CASE/wt/a.test.sh"; echo 'echo "ran b"' > "$T/$CASE/wt/b.test.sh"; echo 'echo "ran c"' > "$T/$CASE/wt/c.test.sh"
  SIDEFAST=1 SIDEPOOL=$pc siderun a.test.sh b.test.sh c.test.sh > "$T/$CASE/out" 2>&1; rc=$?
  [ "$rc" = 1 ] || fail "the fast pool run with a failing file exited $rc, not 1: $(cat "$T/$CASE/out" "$T/$CASE/wt.test" 2>&1)"
  grep -qxF -- '-- notrun b.test.sh' "$T/$CASE/wt.testlog/files" && grep -qxF -- '-- notrun c.test.sh' "$T/$CASE/wt.testlog/files" && ! grep -q '^ran ' "$T/$CASE/wt.test" \
    || fail "the fast pool run did not stop at a.test.sh's failure: $(cat "$T/$CASE/wt.test" "$T/$CASE/wt.testlog/files")"
  [ "$(wc -l < "$T/$CASE/workers")" = 1 ] || fail "the fast pool run started more than one worker: $(cat "$T/$CASE/workers")"
  mkdir -p "$T/$CASE/one" && ( cd "$T/$CASE/wt" && . "$SRC/lib/fileeach.sh" && CONVEYOR_TEST_POOLCMD=$pc fileeach one bash '' '' "$T/$CASE/one/files" a.test.sh ) > "$T/$CASE/one/out" 2>&1
  [ "$(wc -l < "$T/$CASE/workers")" = 1 ] && [ "$(tr '\n' '|' < "$T/$CASE/one/out")" = "== a.test.sh|FAIL [bad]: wrong|-- FAIL a.test.sh|" ] \
    || fail "a.test.sh run alone (fileeach one, the pool command set) did not run with test.fileCommand: $(cat "$T/$CASE/one/out" "$T/$CASE/workers")"
}

# The worktree's slotwait.test.sh, on a pool of one slot (sidewt 1): the fixture engine's runner (fxengine) runs two
# cases of S s each (S: 6 s times the load factor). The file's runner holds the file's slot alone, so the second case
# waits about S s for it, and the file takes 2S s and more, past its own limit of 1.5S s, while its cases run S s and
# their start. The real run of files and the real runner, not a direct call: only the runner waits for a slot, and
# only the run of files keeps the file's limit.
slotwaitfile() {
  local s n=t_
  s=$(loadlimit 6); sidewt 1
  fxengine "$T/$CASE" "${n}fxa() { sleep $s; }"$'\n'"${n}fxb() { sleep $s; }" # sleep: two cases that run S s each
  printf '%s\n' "# timeout: $((s * 3 / 2))" "CONVEYOR_SHELL_TEST_CASE='fxa fxb' exec bash '$T/$CASE/src/conveyor.test.sh'" > "$T/$CASE/wt/slotwait.test.sh"
}

# Bug it catches (#2198): a file's own `# timeout:` limit counted the time its runner of cases waited for a test slot,
# so a file whose cases waited on a busy machine was stopped at its limit though no case ran long (metrics.test.sh,
# its 17 cases each waiting for a slot, timed out at random). slotwait.test.sh passes on its own file's run.
t_fileeachslotwait() {
  local rc
  slotwaitfile
  SIDELIMIT=120 siderun slotwait.test.sh > "$T/$CASE/out" 2>&1; rc=$?
  [ "$rc" = 0 ] && grep -qxF -- '-- ok slotwait.test.sh' "$T/$CASE/wt.test" \
    || fail "siderun slotwait.test.sh, its second case waiting for the one slot, did not pass (exit $rc): its slot wait was counted against its limit: $(cat "$T/$CASE/out" "$T/$CASE/wt.test" 2>&1)"
}

# Bug it catches (#2198): as above, for a file run on a worker of the pack's test.poolCommand (fe_pool): the run's
# check of the file's limit counted its runner's slot wait.
t_fileeachpoolslotwait() {
  local rc pc
  slotwaitfile; pc=$(poolcmd)
  SIDELIMIT=120 SIDEPOOL=$pc siderun slotwait.test.sh > "$T/$CASE/out" 2>&1; rc=$?
  [ "$rc" = 0 ] && grep -qxF -- '-- ok slotwait.test.sh' "$T/$CASE/wt.test" \
    || fail "siderun slotwait.test.sh on a pool worker, its second case waiting for the one slot, did not pass (exit $rc): its slot wait was counted against its limit: $(cat "$T/$CASE/out" "$T/$CASE/wt.test" 2>&1)"
}

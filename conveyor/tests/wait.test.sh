#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the tests' own wait for a condition (wait.sh), which every case uses in place of a set pause, and the
# event barriers a case waits on in place of a poll (ev_signal and ev_wait, lib.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/wait.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bugs: a wait gives up on a condition that is not true yet, so a case fails on a busy machine; a wait on a condition
# that never comes true hangs the run, or ends without saying what it waited for and what it last saw, so the
# failure cannot be read; a wait that ended at its ceiling passes for one that was met; a wait gives up before or
# after the ceiling it was given; a condition that blocks is never cut, so its wait has no ceiling; nor has one whose
# state blocks; a blocked condition that ignores the signal to end is left running after its wait; a condition that
# prints a NUL byte ends the read of its output there, so a failing one that printed 0 before it passes, and one
# that blocks after it is waited for with no ceiling; a clock that moves on between the check of the time left and the
# read leaves the read no time, so it fails at once, which passes for the end of a condition that blocks.
# Each ceiling the cases wait out is a case of its own: one after another, they made one case of 11 s.
t_waituntil() {
  local d=$T/$CASE; mkdir -p "$d"
  # True late: the condition holds from its third run on, however long each run takes.
  wait_until 'echo x >> "$d/runs"; [ "$(wc -l < "$d/runs")" -ge 3 ]' || fail "a condition that becomes true late did not pass"
  [ "$(wc -l < "$d/runs")" = 3 ] || fail "the wait did not end at the run that held: $(wc -l < "$d/runs") runs"
  # True at once: one run, no pause.
  : > "$d/runs"; wait_until 'echo x >> "$d/runs"' && [ "$(wc -l < "$d/runs")" = 1 ] || fail "a condition true at once was run $(wc -l < "$d/runs") times"
}
t_waitceiling() {
  local d=$T/$CASE out rc s; mkdir -p "$d"
  # Never true: it fails at the ceiling, naming the condition and the state the caller asks for. The ceiling is the
  # helper's own setting, and the wait lasts it: never less than its 3 s here, and, on a clock that each pause moves on
  # 100 s, no more than the 10 pauses that 1000 s hold (a busy machine makes them fewer, never more).
  # fixed limit: the case checks the wait's own ceiling, the 3 s and the 1000 s it is given
  : > "$d/runs"; s=$SECONDS; out=$(WAIT_CEILING=3 wait_until '[ -e "$d/never" ]' 'echo "in the folder: $(ls "$d")"' 2>&1); rc=$?
  [ "$rc" = 1 ] || fail "a condition that never holds did not fail at the ceiling (exit $rc): $out"
  [ $((SECONDS - s)) -ge 3 ] || fail "a wait with a ceiling of 3 s gave up after $((SECONDS - s)) s"
  grep -qF 'not true after 3 s: [ -e "$d/never" ]' <<<"$out" || fail "the ceiling does not name the condition: $out"
  grep -qF 'last state: in the folder: runs' <<<"$out" || fail "the ceiling does not print the last state: $out"
  out=$(sleep() { SECONDS=$((SECONDS + 100)); echo x >> "$d/pauses"; }; WAIT_CEILING=1000 wait_until false 2>&1) && fail "a failing condition passed"
  [ "$(wc -l < "$d/pauses")" -le 10 ] && grep -qF 'not true after 1000 s: false' <<<"$out" \
    || fail "a wait with a ceiling of 1000 s went on past it: $(wc -l < "$d/pauses") pauses of 100 s: $out"
}
# With no state asked for, the last state is what the condition's last run printed, or its exit status.
t_waitprinted() {
  local out
  # fixed limit: the case checks what the wait prints at its own ceiling, which 1 s reaches soonest
  out=$(WAIT_CEILING=1 wait_until 'echo "seen: nothing yet"; false' 2>&1) && fail "a failing condition passed"
  grep -qF 'last state: seen: nothing yet' <<<"$out" || fail "the ceiling does not print what the condition last printed: $out"
}
t_waitexit() {
  local out
  out=$(WAIT_CEILING=1 wait_until 'return 7' 2>&1) && fail "a failing condition passed"
  grep -qF 'last state: exit 7, nothing printed' <<<"$out" || fail "the ceiling does not print the condition's exit status: $out"
}
# Bugs: a script a test writes waits for its file with a loop of its own, so a file that never comes holds the run
# until a limit outside the test ends it (issue 1840: 35 minutes of a proof run); the wait the script is given
# (wait_fn) does not run in sh; its ceiling is not the test's, times the run's load factor; at the ceiling the script
# goes on, or does not say what it waited for.
t_waitpoll() {
  local d=$T/$CASE out rc s; mkdir -p "$d"
  # Met: the script, run by sh, goes on once its file is there, and not before.
  printf '%s\n' "$(wait_fn)" ': > "$1/up"; wait_poll [ -e "$1/go" ]; : > "$1/on"' > "$d/met.sh"
  sh "$d/met.sh" "$d" 2> "$d/met.err" & s=$!
  wait_until '[ -e "$d/up" ]' || fail "the script did not start: $(cat "$d/met.err")"
  [ ! -e "$d/on" ] || fail "the script went on before its file was there"
  : > "$d/go"; wait "$s" || fail "the script failed though its file came: $(cat "$d/met.err")"
  [ -e "$d/on" ] || fail "the script did not go on once its file was there"
  # Never met: the script ends at the ceiling of the test that wrote it (1 s times the load factor 1.5: 2 s), says
  # what it waited for, and runs nothing after.
  ( export WAIT_CEILING=1 CONVEYOR_LOAD_FACTOR=1.5; printf '%s\n' "$(wait_fn)" 'wait_poll [ -e "$1/never" ]; : > "$1/past"' > "$d/never.sh" )
  s=$SECONDS; out=$(timeout "$(loadlimit 60)" sh "$d/never.sh" "$d" 2>&1); rc=$?
  [ "$rc" = 1 ] || fail "a script whose file never comes did not fail at its ceiling (exit $rc): $out"
  [ $((SECONDS - s)) -ge 2 ] || fail "a script with a ceiling of 2 s gave up after $((SECONDS - s)) s"
  [ "$out" = "wait_poll: not true after 2 s: [ -e $d/never ]" ] || fail "the script does not say what it waited for: $out"
  [ ! -e "$d/past" ] || fail "the script went on past the wait that was not met"
}
# A condition that blocks is ended at the ceiling with what it started, though they ignore the signal to end (the
# child takes that from it), and the failure says it was still running.
t_waitblocked() {
  local d=$T/$CASE out p; mkdir -p "$d"
  # fixed limit: the case checks that the wait ends a blocked condition at its own ceiling
  out=$(WAIT_CEILING=1 wait_until 'echo $BASHPID > "$d/blocked"; echo "seen: waiting"; trap "" TERM; sleep 300 & echo $! >> "$d/blocked"; while :; do :; done' 2>&1) && fail "a condition that blocks passed" # sleep: the child a blocked condition leaves
  grep -qF 'not true after 1 s: echo $BASHPID' <<<"$out" && grep -qF 'last state: seen: waiting; the condition was still running' <<<"$out" \
    || fail "the ceiling does not say the condition was still running: $out"
  for p in $(cat "$d/blocked"); do wait_until "! kill -0 $p 2>/dev/null" || fail "a blocked condition's process $p was left running"; done
}
# A state that blocks is ended at the ceiling too: the wait still fails, naming the condition and what the state printed.
t_waitstateblocked() {
  local d=$T/$CASE out; mkdir -p "$d"
  # fixed limit: the case checks that the wait ends a blocked state at its own ceiling
  out=$(WAIT_CEILING=1 wait_until false 'echo $BASHPID > "$d/state"; echo "seen: so far"; while :; do :; done' 2>&1) && fail "a failing condition passed"
  grep -qF 'not true after 1 s: false' <<<"$out" && grep -qF 'last state: seen: so far; the state was still running' <<<"$out" \
    || fail "the ceiling does not say the state was still running: $out"
  wait_until "! kill -0 $(cat "$d/state") 2>/dev/null" || fail "a blocked state's process was left running"
}
# A NUL byte the condition prints does not end the read of it: the exit status is still the run's own, not the
# line printed before the byte, and a condition that blocks after the byte is still ended at the ceiling.
t_waitnul() {
  local out
  # fixed limit: the case checks what the wait prints at its own ceiling, which 1 s reaches soonest
  out=$(WAIT_CEILING=1 wait_until "printf '0\\0'; false" 2>&1) && fail "a failing condition that printed 0 and a NUL byte passed"
  grep -qF 'last state: 0' <<<"$out" || fail "the ceiling does not print what stood before the NUL byte: $out"
}
t_waitnulblocked() {
  local d=$T/$CASE out; mkdir -p "$d"
  # fixed limit: the case checks that the wait ends a blocked condition at its own ceiling
  out=$(WAIT_CEILING=1 wait_until 'echo $BASHPID > "$d/nul"; printf "\\0"; while :; do :; done' 2>&1) && fail "a condition that blocks after a NUL byte passed"
  grep -qF 'last state: the condition was still running' <<<"$out" || fail "the ceiling does not say the condition was still running after a NUL byte: $out"
  wait_until "! kill -0 $(cat "$d/nul") 2>/dev/null" || fail "a condition blocked after a NUL byte was left running"
}
# The clock moves on a second just before each read (the trap runs between the check of the time left and the read):
# the read still has the time that was checked, so a condition that blocks is ended at the ceiling, not waited for.
t_waittick() {
  local d=$T/$CASE out; mkdir -p "$d"
  # fixed limit: the case checks that the wait ends a blocked condition at its own ceiling
  out=$(set -T; trap '[[ $BASH_COMMAND != *"read -r"* ]] || SECONDS=$((SECONDS + 1))' DEBUG
    WAIT_CEILING=1 wait_until 'echo $BASHPID > "$d/tick"; while :; do :; done' 2>&1) && fail "a condition that blocks passed when the clock moved on before the read"
  grep -qF 'last state: the condition was still running' <<<"$out" || fail "the ceiling does not say the condition was still running when the clock moved on before the read: $out"
  wait_until "! kill -0 $(cat "$d/tick") 2>/dev/null" || fail "a condition blocked when the clock moved on before the read was left running"
}
# Bugs: cases_side starts every case at once, so a file of many cases overloads the machine; it runs them one after
# another, so a file takes the sum of its cases; it waits for more than one slot to free before it starts the next, so
# slow cases hold slots empty; it runs a case twice or drops one; it waits for a background job the caller started
# before it, or passes when a case failed while it freed a slot.
# Each of the 20 cases records how many case shells are alive as it starts, then stays alive a short while. Cases 1
# to 7 stay alive until every case has started, so cases 8 to 19 must take turns in the one slot left: a helper that
# waits for more than one slot to free (a whole batch of 8, or the 7 other cases) before it starts the next never
# starts case 9 while cases 1 to 7 live, so they record that they were still waiting. Case f fails and starts first,
# so it is the case that ends to free the slot for case 8: its status comes from the `wait -n` that frees a slot, not
# from the final waits, and a cases_side that drops a failure there returns 0.
side_case() {
  touch "$D/alive/$BASHPID"; ls "$D/alive" | wc -l >> "$D/counts"; echo "$1" >> "$D/ran"
  if [[ $1 == [1-7] ]]; then
    WAIT_CEILING=$(loadlimit 10) wait_until "[ \$(wc -l < '$D/ran') -ge 20 ]" 2> /dev/null || wc -l < "$D/ran" > "$D/held"
  else
    sleep 0.2 # sleep: the case stays alive a while, so cases started side by side overlap
  fi
  rm "$D/alive/$BASHPID"; [ "$1" != f ]
}
t_casesside() {
  local D=$T/$CASE job rc n; mkdir -p "$D/alive"
  # cases_side runs <prefix><case>, so each case is a function side_<case> that runs side_case with its own name.
  for n in f $(seq 1 19); do eval "side_$n() { side_case $n; }"; done
  sleep 30 & job=$! # sleep: a background job of the caller's own, which cases_side must not wait for
  cases_side side_ f $(seq 1 19); rc=$?
  kill -0 "$job" 2>/dev/null || fail "cases_side waited for a background job the caller started before it"
  kill "$job"
  [ "$rc" = 1 ] || fail "cases_side side_ f 1..19 returned $rc, not 1, when case f failed while it freed a slot"
  [ "$(sort -n "$D/counts" | tail -1)" -le 8 ] || fail "cases_side side_ f 1..19 had more than 8 cases alive: $(sort -n "$D/counts" | tr '\n' ' ')"
  [ "$(sort -n "$D/counts" | tail -1)" -ge 2 ] || fail "cases_side side_ f 1..19 ran its cases one after another: $(sort -n "$D/counts" | tr '\n' ' ')"
  [ ! -e "$D/held" ] || fail "cases_side side_ f 1..19 did not start the next case when one of 8 slots was free: only $(cat "$D/held") of 20 cases started while cases 1 to 7 were alive"
  [ "$(sort "$D/ran" | tr '\n' ' ')" = "$(printf '%s\n' f $(seq 1 19) | sort | tr '\n' ' ')" ] \
    || fail "cases_side side_ f 1..19 did not run each case one time: $(sort "$D/ran" | tr '\n' ' ')"
}
# Bug: cases_side passes when a case failed and only the final waits get its status. With 2 cases no slot is freed, so
# the failing case f ends in the final waits; t_casesside gets f's status from `wait -n` and cannot see this.
t_casessidelast() {
  local D=$T/$CASE rc n; mkdir -p "$D/alive"
  for n in 8 f; do eval "side_$n() { side_case $n; }"; done
  cases_side side_ 8 f; rc=$?
  [ "$rc" = 1 ] || fail "cases_side side_ 8 f returned $rc, not 1, when case f failed"
}

# Bug: lockwaits (wait.sh) takes a flock process that is not waiting at a lock for one that is, as under() does, so a
# race case lets the lock holder go on before the other call waits for it, and passes with no contention. The flock
# under a holds a free lock and runs cat (held on a FIFO): it is not waiting. The flock under b waits at the case's lock.
t_lockwaits() {
  local d=$T/$CASE h a b; mkdir -p "$d"; mkfifo "$d/fifo"
  exec {h}>"$d/lock"; flock "$h" || fail "the case could not take its own lock"
  # Each `; :` keeps the subshell from running flock in its own place: a and b are the shells that flock runs under.
  # Each shuts the case's lock fd, which it would otherwise keep open, and the lock held, once the case shuts it.
  ( exec {h}>&-; flock "$d/free" cat "$d/fifo" > /dev/null; : ) & a=$!
  ( exec {h}>&-; flock "$d/lock" true; : ) & b=$!
  wait_until "under $a cat" && under "$a" flock || fail "the flock under a did not take its free lock and run cat"
  ! lockwaits "$a" || fail "lockwaits $a took a flock that holds a free lock and runs cat for one waiting at a lock"
  wait_until "lockwaits $b" || fail "lockwaits $b did not see a flock waiting at the case's lock"
  exec {h}>&-; echo > "$d/fifo"; wait "$a" "$b"
}

# Bugs (event barriers, lib.sh): ev_wait goes on before the background process calls ev_signal, or without reading the
# signal; it does not wake when that process does; a signal sent while no ev_wait runs is lost, or taken by two of
# them; a signal sent before the first ev_wait of its name is lost; once the ev folder is made anew, ev_wait reads the
# old pipe it kept, or a plain file at the pipe's path.
t_evsignal() {
  local d=$T/$CASE b rc; mkdir -p "$d"
  # The background process sends `go` only once the case has sent it `start` and its own ev_wait hold 0.5 has ended,
  # and marks the time it does: an ev_wait go that does not block goes on before the mark is there. Once that process
  # has ended, its signal is in the pipe unless ev_wait go took it: one that returned without a read leaves it there
  # for the next ev_wait go.
  ( ev_wait start 30 && { ev_wait hold 0.5 2> /dev/null; : > "$d/sent"; ev_signal go; } ) 2> "$d/b.err" & b=$!
  ev_signal start
  ev_wait go 30 || fail "ev_wait go 30 failed though the background process sent go: $(cat "$d/b.err")"
  [ -e "$d/sent" ] || fail "ev_wait go 30 went on before the background process sent go"
  wait "$b" || fail "the background process of ev_wait start 30 and ev_signal go failed: $(cat "$d/b.err")"
  ev_wait go 0.2 2> /dev/null; rc=$?
  [ "$rc" = 1 ] || fail "ev_wait go 0.2 after the one signal go returned $rc, not 1: the first ev_wait go did not read it"
  # The case's ev folder made anew after this shell's ev_wait go opened its pipe: ev_wait go opens the new pipe, not
  # the kept one that no ev_signal can reach; a plain file in place of the pipe is refused.
  rm -rf "$T/$CASE/ev"
  ( ev_signal go ) 2> "$d/new.err" & b=$!
  ev_wait go 5 || { kill "$b" 2> /dev/null; fail "ev_wait go 5 did not take the signal sent to the pipe made anew: $(cat "$d/new.err")"; }
  wait "$b" || fail "ev_signal go to the pipe made anew failed: $(cat "$d/new.err")"
  rm -f "$T/$CASE/ev/go"; : > "$T/$CASE/ev/go"
  ev_wait go 1 2> "$d/f.err"; rc=$?
  [ "$rc" = 2 ] && grep -q "is not a named pipe" "$d/f.err" || fail "ev_wait go 1 with a plain file in place of its kept pipe returned $rc, not 2: $(cat "$d/f.err")"
  # Two signals sent before and while the case waits: two ev_waits take one each, and a third has none.
  ( ev_signal two && ev_signal two ) 2> "$d/two.err" & b=$!
  ev_wait two 30 || fail "the first ev_wait two 30 did not take the first of two signals: $(cat "$d/two.err")"
  wait "$b" || fail "the background process of two ev_signal two failed: $(cat "$d/two.err")"
  ev_wait two 30 || fail "the second ev_wait two 30 lost the signal sent while no ev_wait ran"
  ev_wait two 0.2 2> /dev/null; rc=$?
  [ "$rc" = 1 ] || fail "a third ev_wait two 0.2 after two signals returned $rc, not 1: a signal was taken twice"
}
# Bugs: ev_wait has no ceiling, so a signal that never comes hangs the case; at its ceiling it does not say which event
# it waited for; with no ceiling given, it does not wait WAIT_CEILING seconds; it waits by a sleep poll or spins; it takes a name that leaves the case's ev folder, or a ceiling of 0,
# for which `read -t` takes no signal.
t_evtimeout() {
  local d=$T/$CASE rc a; mkdir -p "$d"
  # A sleep the wait calls, as a function or by `command sleep` (the one first on PATH), marks that it polled; the
  # subshell keeps that sleep from the rest of the case.
  mkdir -p "$d/bin"; printf '#!/usr/bin/env bash\n: > "%s/slept"\n' "$d" > "$d/bin/sleep"; chmod +x "$d/bin/sleep"
  ( sleep() { : > "$d/slept"; }; PATH=$d/bin:$PATH; TIMEFORMAT='%R %U %S'
    { time { ev_wait none 0.5 2> "$d/err"; echo $? > "$d/rc"; }; } 2> "$d/time" )
  [ "$(cat "$d/rc")" = 1 ] || fail "ev_wait none 0.5 with no signal returned $(cat "$d/rc"), not 1: $(cat "$d/err")"
  grep -q "no ev_signal none within 0.5 s" "$d/err" || fail "ev_wait none 0.5 did not name the event and its ceiling: $(cat "$d/err")"
  [ ! -e "$d/slept" ] || fail "ev_wait none 0.5 called sleep: it polled"
  read -r a < "$d/time"
  awk -v t="$a" 'BEGIN { split(t, x, " "); exit !(x[1] >= 0.5 && x[2] + x[3] < 0.2) }' \
    || fail "ev_wait none 0.5 did not wait 0.5 s at about 0% CPU (real, user and system seconds): $a"
  # With no ceiling given, ev_wait waits WAIT_CEILING seconds: timed, as one that returns at once could still name 0.3 s.
  a=$EPOCHREALTIME; WAIT_CEILING=0.3 ev_wait none 2> "$d/err"; rc=$?; a="$a $EPOCHREALTIME"
  [ "$rc" = 1 ] && grep -q "no ev_signal none within 0.3 s" "$d/err" && awk -v t="$a" 'BEGIN { split(t, x, " "); exit !(x[2] - x[1] >= 0.3) }' \
    || fail "WAIT_CEILING=0.3 ev_wait none returned $rc, not 1 after 0.3 s (start and end: $a): $(cat "$d/err")"
  for a in '' ../x 'a b' .; do
    ev_wait "$a" 1 2> "$d/name.err"; rc=$?
    [ "$rc" = 2 ] && grep -q "is not letters" "$d/name.err" || fail "ev_wait '$a' 1 returned $rc, not 2 with the name refused: $(cat "$d/name.err")"
    ev_signal "$a" 2> "$d/name.err"; rc=$?
    [ "$rc" = 2 ] || fail "ev_signal '$a' returned $rc, not 2: $(cat "$d/name.err")"
  done
  for a in 0 0.0 -1 x 1s; do
    ev_wait none "$a" 2> "$d/t.err"; rc=$?
    [ "$rc" = 2 ] && grep -q "is not a number of seconds" "$d/t.err" || fail "ev_wait none '$a' returned $rc, not 2 with the ceiling refused: $(cat "$d/t.err")"
  done
  # A file at the pipe's path that is not a pipe is refused, never read as one.
  : > "$T/$CASE/ev/file"
  ev_wait file 1 2> "$d/f.err"; rc=$?
  [ "$rc" = 2 ] && grep -q "is not a named pipe" "$d/f.err" || fail "ev_wait file 1 on a plain file returned $rc, not 2: $(cat "$d/f.err")"
}
# Bugs (the virtual clock, lib.sh): clock() (lib/control.sh) does not print the time CONVEYOR_NOW sets; clock_advance
# waits the seconds out, refuses a CONVEYOR_NOW set empty, or moves the clock by another amount, or leaves CONVEYOR_NOW out of the environment, so clock()
# (a jq that reads $ENV) does not see it; a second advance starts from the first one's start; a number with a leading 0
# is read as octal; seconds or a CONVEYOR_NOW that are not whole move the clock to a time no case set.
t_clockadvance() {
  local d=$T/$CASE; mkdir -p "$d"
  ( eval "$(grep '^clock() {' "$SRC/lib/control.sh")"; declare -F clock > /dev/null || fail "clock() could not be read from lib/control.sh"
    local s e a rc n
    export CONVEYOR_NOW=1700000000
    [ "$(clock)" = 2023-11-14T22:13:20Z ] || fail "clock with CONVEYOR_NOW=1700000000 printed $(clock), not 2023-11-14T22:13:20Z"
    s=$EPOCHREALTIME; clock_advance 60 2> "$d/err" || fail "clock_advance 60 failed: $(cat "$d/err")"; e=$EPOCHREALTIME
    [ "$CONVEYOR_NOW" = 1700000060 ] && [ "$(clock)" = 2023-11-14T22:14:20Z ] \
      || fail "clock_advance 60 from 1700000000 left CONVEYOR_NOW $CONVEYOR_NOW and clock $(clock), not 1700000060 and 2023-11-14T22:14:20Z"
    awk -v s="$s" -v e="$e" 'BEGIN { exit !(e - s < 0.5) }' || fail "clock_advance 60 took $s to $e of wall time: it waited"
    clock_advance 30; clock_advance 08
    [ "$CONVEYOR_NOW" = 1700000098 ] || fail "clock_advance 30 then 08 from 1700000060 left CONVEYOR_NOW $CONVEYOR_NOW, not 1700000098"
    # Unset, the clock starts at now, and clock() sees the variable clock_advance sets.
    unset CONVEYOR_NOW; n=$(date +%s); clock_advance 60
    [ "$CONVEYOR_NOW" -ge $((n + 60)) ] && [ "$CONVEYOR_NOW" -le $((n + 62)) ] || fail "clock_advance 60 with CONVEYOR_NOW unset at $n set it to ${CONVEYOR_NOW:-nothing}"
    [ "$(clock)" = "$(jq -rn --argjson n "$CONVEYOR_NOW" '$n | todate')" ] || fail "clock printed $(clock) after clock_advance 60 set CONVEYOR_NOW $CONVEYOR_NOW unset: it was not exported"
    # Set but empty, as unset: the clock starts at now, not refused as not whole seconds.
    CONVEYOR_NOW=''; n=$(date +%s); clock_advance 60 2> "$d/err" || fail "clock_advance 60 with CONVEYOR_NOW empty failed: $(cat "$d/err")"
    [ "$CONVEYOR_NOW" -ge $((n + 60)) ] && [ "$CONVEYOR_NOW" -le $((n + 62)) ] || fail "clock_advance 60 with CONVEYOR_NOW empty at $n set it to ${CONVEYOR_NOW:-nothing}"
    for a in '' 1.5 -3 x 1s '1 2'; do
      CONVEYOR_NOW=1700000000; clock_advance "$a" 2> "$d/err"; rc=$?
      [ "$rc" = 2 ] && [ "$CONVEYOR_NOW" = 1700000000 ] && grep -q "must be whole seconds" "$d/err" \
        || fail "clock_advance '$a' from 1700000000 returned $rc and left CONVEYOR_NOW $CONVEYOR_NOW, not 2 and 1700000000: $(cat "$d/err")"
    done
    for a in abc 1.5 -3; do
      CONVEYOR_NOW=$a; clock_advance 60 2> "$d/err"; rc=$?
      [ "$rc" = 2 ] && [ "$CONVEYOR_NOW" = "$a" ] && grep -q "CONVEYOR_NOW '$a'" "$d/err" \
        || fail "clock_advance 60 from CONVEYOR_NOW '$a' returned $rc and left it $CONVEYOR_NOW, not 2 with it kept: $(cat "$d/err")"
    done ) || exit 1
}

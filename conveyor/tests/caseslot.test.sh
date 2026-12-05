#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the runner's end of a case (lib.sh run_case, case_end) and the test slots a case leaves held.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Two processes an `adopt` case left (its stub that ignores TERM and, sent one, starts another that ignores it too,
# and that one's parent) held a slot of the machine's shared pool for some 20 hours (tests/speed/cases-2.md): every
# test run after it had a slot fewer. Two cases run one after the other as the runner runs them (run_case), on a
# runner's pool of 1: the first takes a slot of another pool, as a case's loop takes its test step's slot, leaves a
# process holding that slot that does what that stub did, and exits and passes; the second finds the slot free as it
# starts. A runner that reported the first case without ending what it left gave the second a slot still held.
# Issue 348: the second case also runs in its runner's own cgroup (Linux). Bug it catches: the runner started each
# case in a systemd scope of its own with a hard memory cap of the machine's memory over the slots (slot_box), so a
# case that needed more was killed and counted as a failure.
t_caseslot() {
  local d=$T/$CASE
  mkdir -p "$d/config/conveyor" && echo "{\"testSlots\": 1, \"testSlotsDir\": \"$d/slots\"}" > "$d/config/conveyor/host.json"
  export XDG_CONFIG_HOME=$d/config; : > "$d/held"
  t_slotheld() {
    ( for ((i = 3; i < 256; i++)); do eval "exec $i>&-"; done; exec 9>> "$T/caseslot/held"; flock -n 9 || exit 1
      deaf() { trap '' TERM; while :; do sleep 1; done; } # sleep: a stand-in that goes on until it is killed
      trap 'deaf & exit' TERM; echo "$BASHPID" > "$T/caseslot/left"
      while :; do sleep 1; done ) > /dev/null 2>&1 & # sleep: the process the case leaves, holding the slot
    wait_until '[ -s "$T/caseslot/left" ]' || fail "the process the case leaves did not start"
    ! flock -n "$T/caseslot/held" true || fail "the process the case leaves does not hold the slot: the case shows nothing"
  }
  t_slotnext() {
    flock -n "$T/caseslot/held" true || fail "the slot the case before this one left held is still held as this one starts"
    [ ! -r /proc/self/cgroup ] || [ "$(cat /proc/self/cgroup)" = "$(cat "$T/caseslot/cgroup")" ] \
      || fail "the case ran in a cgroup of its own (a capped box), not its runner's: $(cat /proc/self/cgroup)"
  }
  [ ! -r /proc/self/cgroup ] || cat /proc/self/cgroup > "$d/cgroup"
  slot_pool && slot_take || fail "the runner's slot could not be taken"
  ( CASE=slotheld; run_case ) > "$d/out" 2>&1; slot_free
  grep -qx 'ok slotheld' "$d/out" || fail "the case that left a process holding a slot did not end and pass: $(cat "$d/out")"
  wait_until slot_try || fail "the runner's slot did not come back once the case had ended"
  ( CASE=slotnext; run_case ) > "$d/out" 2>&1; slot_free
  grep -qx 'ok slotnext' "$d/out" || fail "$(cat "$d/out")"
}

# Issue 2128. Bug it catches: the runner left each passed case's folder ($T/<case>) until the whole run ended, so a
# --per-file-report run of every case file held thousands of them at once and went past its temp share (testTmpMB).
# Two cases run as the runner runs them (run_case), each writing in its folder (the passed one, a folder it cannot
# write too): once reported, the passed one's folder is gone and its output kept; the failed one's folder stays.
t_casecleaned() {
  local d=$T/$CASE
  mkdir -p "$d/in"
  t_clean_pass() { mkdir -p "$T/$CASE/ro" && : > "$T/$CASE/ro/f" && chmod a-w "$T/$CASE/ro"; } # no runner's case name has a _
  t_clean_fail() { mkdir -p "$T/$CASE" && : > "$T/$CASE/f"; return 1; }
  # shellcheck disable=SC2034 # read by run_case
  ( T=$d/in CONVEYOR_TEST_LOG='' PFR=''; ( CASE=clean_pass; run_case ); ( CASE=clean_fail; run_case ) ) > "$d/out" 2>&1
  grep -qx 'ok clean_pass' "$d/out" || fail "the case clean_pass did not pass: $(cat "$d/out")"
  [ ! -e "$d/in/clean_pass" ] || fail "the folder of the passed case clean_pass is left after it was reported: $(ls -R "$d/in/clean_pass")"
  grep -qx 'ok clean_pass' "$d/in/clean_pass.out" && [ -s "$d/in/clean_pass.sec" ] || fail "the passed case's output or time is gone with its folder"
  [ -f "$d/in/clean_fail/f" ] || fail "the folder of the failed case clean_fail is gone: $(cat "$d/out")"
}

# Issue 1310. Bug it catches: the engine's workers wrote no record of their cases, so the loop read each case's result
# and file from the output, which workers running at once interleave, and could not tell a runner whose filter ran no
# case from one that writes no records. The lines lib.sh runs as the runner starts, in a loop's test step (a log
# folder, CONVEYOR_TEST_FILE), say that it writes them, and two workers at once (run_case) each write their case's
# record: its file, name, result and seconds.
t_caserecords() {
  local d=$T/$CASE got
  mkdir -p "$d/in" "$d/log"
  t_rec_pass() { :; }; t_rec_fail() { return 1; } # no case of the runner's (no t_ name has a _)
  # shellcheck disable=SC2034 # read by the lines of lib.sh the eval runs and by run_case
  ( CONVEYOR_TEST_LOG=$d/log CONVEYOR_TEST_FILE=conveyor/tests/x.test.sh T=$d/in
    eval "$(sed -n '/^CASE_RUNFILE=/,/runner\.\$\$"; }$/p' "$SRC/tests/lib.sh")"
    ( CASE=rec_pass; run_case ) & ( CASE=rec_fail; run_case ) & wait ) > "$d/out" 2>&1
  got=$(cat "$d/log/results/"* | jq -sc 'map(if has("sec") then .sec |= (type == "number" and . >= 0) else . end) | sort_by(.case // "")')
  [ "$got" = '[{"file":"conveyor/tests/x.test.sh"},{"file":"conveyor/tests/x.test.sh","case":"rec_fail","result":"fail","sec":true},{"file":"conveyor/tests/x.test.sh","case":"rec_pass","result":"ok","sec":true}]' ] \
    || fail "the runner of conveyor/tests/x.test.sh, its cases rec_pass and rec_fail run at once, wrote these records: $got ($(cat "$d/out"))"
}

# Bug it catches: a case file run alone (its self-exec line sets CONVEYOR_SHELL_TEST_FILE, as the parallel full suite
# runs it) with no CONVEYOR_TEST_FILE gave its records the runner's path (conveyor/tests/../conveyor.test.sh), which
# git does not list, so the full test's judge (fullown(), lib/fulllimit.sh) did not run its failed case again.
t_caserunfile() {
  local d=$T/$CASE got
  mkdir -p "$d/in" "$d/log"
  t_rec_fail() { return 1; } # no case of the runner's (no t_ name has a _)
  # shellcheck disable=SC2034 # read by the lines of lib.sh the eval runs and by run_case
  ( unset CONVEYOR_TEST_FILE; CONVEYOR_TEST_LOG=$d/log CONVEYOR_SHELL_TEST_FILE=./conveyor/tests/x.test.sh T=$d/in
    eval "$(sed -n '/^CASE_RUNFILE=/,/runner\.\$\$"; }$/p' "$SRC/tests/lib.sh")"
    CASE=rec_fail; run_case ) > "$d/out" 2>&1
  got=$(cat "$d/log/results/"* | jq -sc 'map({file, case}) | sort_by(.case // "")')
  [ "$got" = '[{"file":"conveyor/tests/x.test.sh","case":null},{"file":"conveyor/tests/x.test.sh","case":"rec_fail"}]' ] \
    || fail "the runner of ./conveyor/tests/x.test.sh run alone (CONVEYOR_SHELL_TEST_FILE) wrote records that do not name that file: $got ($(cat "$d/out"))"
}

# Issue 2053. With the subreaper builtin loaded (tools/sh-accel/load.sh) in the runner, which loads it in each case's
# keeper too: the case <case> run as the runner runs it (run_case), with a time limit (so its keeper has its guard),
# on a pool of 1. Each of python3, ps, pgrep and sleep on PATH is a stand-in that logs its call and runs the real one. Status
# 3 where the builtin cannot be loaded (not Linux, no gcc to build it): nothing to test there.
# Issue 2178: the inner run has no slot Zygote (ZYG_ON, CONVEYOR_ZYGOTE: tests/zygcall.sh), as its case has a host file
# (zyg_ok refuses each call). With the outer run's, its zyg_up started a Zygote and its state daemon (python3) for its
# slot 1 when the outer worker held another slot, and casenoneleft failed on that python3.
casereap() { # <case>
  local d=$T/$CASE b rc
  mkdir -p "$d/bin" "$d/config/conveyor" && echo "{\"testSlots\": 1, \"testSlotsDir\": \"$d/slots\"}" > "$d/config/conveyor/host.json" \
    || fail "the fixture could not be made"
  for b in python3 ps pgrep sleep; do
    printf '#!/bin/sh\necho "%s $*" >> "%s/calls"\nexec %s "$@"\n' "$b" "$d" "$(type -P "$b")" > "$d/bin/$b" && chmod +x "$d/bin/$b" \
      || fail "the stand-in for $b could not be made"
  done
  export XDG_CONFIG_HOME=$d/config
  slot_pool && slot_take || fail "the runner's slot could not be taken"
  # shellcheck disable=SC2034 # XDG_CACHE_HOME is read by load.sh, CASE_LIMITS by run_case
  ( XDG_CACHE_HOME=$T/shaccel-cache; . "$SRC/tools/sh-accel/load.sh" 2>/dev/null; enable subreaper 2>/dev/null || exit 3
    ZYG_ON=''; unset CONVEYOR_ZYGOTE; CASE_LIMITS[$1]=60; PATH=$d/bin:$PATH; CASE=$1; run_case ) > "$d/out" 2>&1; rc=$?
  slot_free; return "$rc"
}

# Issue 2178, bug it catches too: the keeper's time limit timer (case_keep) waited on a sleep of its own, and, told to
# end before it had that sleep's pid, left it running as the keeper's child, so the keeper looked with ps and pgrep.
# The TERM's moment cannot be forced from here, so the case catches the cause, whenever the TERM comes: the timer
# starts a sleep at all (the sleep stand-in logs it). A timer that starts no process leaves none.
# Bugs it catches: each case started python3 to make its keeper the case's subreaper, and once it ended a `ps` of the
# machine and pgrep in its keeper (case_end) and in its slot's watcher (slot_watch), though most cases leave nothing.
# A case that leaves nothing passes, and from its keeper's start to its slot's return no python3, ps, pgrep or sleep runs.
# Bug it catches too: the timer could save its sleep's pid and, told to end, kill it before the stand-in logged a
# line, so the log alone passed the old timer. The inner case waits until each other child of its keeper (the
# watch, the timer) waits, and then fails when one of them has a process of its own. Waiting on the process state
# is the only barrier: the timer that is right starts nothing a test could wait on. Without the stand-ins on PATH, so
# that the wait's own pauses are not logged as the keeper's.
noneleft_idle() { # <keeper pid> <the case's pid>: each child of the keeper but the case waits (state S)
  local c s
  for c in $(< "/proc/$1/task/$1/children"); do
    [ "$c" = "$2" ] && continue
    read -r _ _ s _ < "/proc/$c/stat" && [ "$s" = S ] || return 1
  done
}
t_casenoneleft() {
  local d=$T/$CASE
  t_noneleft() {
    local k c kids
    read -r _ _ _ k _ < "/proc/$BASHPID/stat" || return 1
    PATH=${PATH#"$T/casenoneleft/bin:"} WAIT_CEILING=30 wait_until "noneleft_idle $k $BASHPID" || return 1
    for c in $(< "/proc/$k/task/$k/children"); do
      [ "$c" = "$BASHPID" ] || { kids=$(< "/proc/$c/task/$c/children") && [ -z "$kids" ]; } \
        || { echo "the keeper's child $c ($(tr '\0' ' ' < "/proc/$c/cmdline")) runs a process of its own: $kids"; return 1; }
    done
  }
  casereap noneleft; [ $? != 3 ] || return 0
  grep -qx 'ok noneleft' "$d/out" || fail "the case run with the subreaper builtin loaded did not end and pass: $(cat "$d/out")"
  wait_until slot_try || fail "the runner's slot did not come back once the case that left nothing had ended"
  [ ! -s "$d/calls" ] || fail "the case that left nothing, run with the subreaper builtin loaded, started these: $(cat "$d/calls")"
}

# Bug it catches: with the subreaper builtin loaded, the keeper was no subreaper (no python3 made it one), or took a
# case that left a process for one that left nothing (case_none), and a process the case left in a session of its own
# ran on after the case was reported.
t_casereaped() {
  local d=$T/$CASE
  t_reapedleft() { setsid sleep 60 > /dev/null 2>&1 & echo "$!" > "$T/casereaped/left"; } # sleep: the process the case leaves, alive until its keeper ends it
  casereap reapedleft; [ $? != 3 ] || return 0
  grep -qx 'ok reapedleft' "$d/out" || fail "the case that left a process did not end and pass: $(cat "$d/out")"
  [ -s "$d/left" ] || fail "the case left no process: the case shows nothing"
  ! kill -0 "$(cat "$d/left")" 2>/dev/null || { kill "$(cat "$d/left")"; fail "the process the case left in a session of its own runs on after the case is reported, with the subreaper builtin loaded"; }
}

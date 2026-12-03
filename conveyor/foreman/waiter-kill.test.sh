#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 90
# A stop (waiter.sh) that takes over from a waiter that does not end on its TERM.
# Bug caught (issue 2702): the stop waited 10 s for waiter.lock, then exited with the old waiter still running; once
# that one ended, no waiter ran until the session's next hook, and an idle Foreman runs none, so no wake reached it.
# The stop now sends KILL and waits for the lock again: the stand-in old waiter below ignores TERM and holds the lock,
# so with no KILL it is still alive at 15 s and no new waiter holds the lock (D1). Its watcher group, in watchers.pid,
# is stopped by the new waiter's orphans step, which only runs once the stop takes the lock (D2).
# The waiters run as real processes: what is under test is a signal, a process's end and a lock passed between two
# processes, which no direct call can give.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
. "$SRC/../../.conveyor/tests/loadlimit-helper.sh" # loadlimit: a time limit scaled by the run's load factor
. "$SRC/../tests/wait.sh"
T=$(mktemp -d); old='' g='' sw=''
sleep 600 & SP=$! # sleep: the stand-in for the session's process, ended with the test
trap 'kill -KILL $old $g 2>/dev/null; kill $SP $sw 2>/dev/null; wait 2>/dev/null; rm -rf "$T"' EXIT
unset CONVEYOR_FOREMAN_ASK CONVEYOR_FOREMAN_LAUNCH CONVEYOR_MAIN CLAUDE_PROJECT_DIR CONVEYOR_FOREMAN_DOWN CONVEYOR_FOREMAN_END CONVEYOR_FOREMAN_STOP
fail() { echo "FAIL [waiter-kill]: $*" >&2; exit 1; }
export XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data HOME=$T/home CONVEYOR_FOREMAN=1 CONVEYOR_FOREMAN_DIR=$T/fd CONVEYOR_FOREMAN_LOOK=1 CONVEYOR_FOREMAN_PAUSE=0.2
export CONVEYOR_FOREMAN_SESSION_PID=$SP
FD=$CONVEYOR_FOREMAN_DIR
mkdir -p "$XDG_CONFIG_HOME" "$HOME" "$FD" || fail "the fixture was not made"
# alive <pid>: that process runs (a zombie, killed and not yet reaped, does not).
alive() { local s; s=$(ps -o stat= -p "$1" 2>/dev/null) && [[ $s != *Z* ]]; }
wpid() { local p; read -r p _ < "$FD/waiter.pid" && printf '%s' "$p"; }
# The stand-in old waiter: holds waiter.lock on fd 7, runs a watcher in a process group of its own with fd 7 closed
# (as a real watcher), lists it in watchers.pid as "<group> <its start time>" (waiter.sh started), names itself in
# waiter.pid as a waiter of this session's process, and then ignores TERM (an exec keeps an ignored signal ignored).
# It is started from a subshell that exits, so once killed it is reaped and not left a zombie of this test.
standin() {
  local g s
  exec 7>>"$FD/waiter.lock" && flock -n 7 || exit 1
  ( exec 7>&-; p_execsid sleep 600 ) & g=$! # sleep: the stand-in watcher, stopped by the new waiter
  s=$(ps -o lstart= -p "$g") && read -r s <<<"$s" && printf '%s %s\n' "$g" "$s" > "$FD/watchers.pid"
  printf '%s - %s \n' "$BASHPID" "$SP" > "$FD/waiter.pid"
  trap '' TERM; exec sleep 600 # sleep: the stand-in old waiter, which a TERM does not end
}
( standin & )
wait_until '[ -s "$FD/waiter.pid" ] && [ -s "$FD/watchers.pid" ]' || fail "the stand-in old waiter did not start"
old=$(wpid); read -r g _ < "$FD/watchers.pid"
wait_until "[ \"\$(ps -o pgid= -p $g | tr -d ' ')\" = $g ] && ps -o args= -p $old | grep -q '^sleep'" || fail "the stand-in's watcher $g is not its own group, or the stand-in $old has not ignored TERM yet"
# The stop, as the Stop hook runs it: it runs on as the new waiter.
echo '{}' | CONVEYOR_FOREMAN_WATCHERS='sleep 600' bash "$SRC/waiter.sh" > /dev/null 2>&1 & sw=$! # sleep: the new waiter's watcher
# Issue 2714: while the old waiter is told to end, waiter.ending names it, so /units reads its watchers as starting.
# Bug it catches: with no mark, /units said each watcher was down in the take-over's gap.
wait_until "[ \"\$(cat $FD/waiter.ending 2>/dev/null)\" = $old ] && alive $old" || fail "no waiter.ending names the old waiter $old while the stop takes over: $(cat "$FD/waiter.ending" 2>&1)"
# D1: the stand-in is gone within 15 s (10 s for the TERM, then the KILL), and the stop is the waiter that holds the lock.
WAIT_CEILING=$(loadlimit 15) wait_until "! alive $old" || fail "the old waiter $old that ignores TERM still runs after $(loadlimit 15) s of a stop's take-over: $(cat "$FD/waiter.log")"
wait_until "[ \"\$(wpid)\" = $sw ]" || fail "waiter.pid does not name the stop's waiter $sw: $(cat "$FD/waiter.pid"); $(cat "$FD/waiter.log")"
alive "$sw" || fail "the stop $sw that took over did not run on as the waiter: $(cat "$FD/waiter.log")"
wait_until "[ ! -e $FD/waiter.ending ]" || fail "waiter.ending is left after the stop wrote its own waiter.pid: $(cat "$FD/waiter.ending")"
! flock -n "$FD/waiter.lock" true || fail "no waiter holds waiter.lock after the stop took over: $(cat "$FD/waiter.log")"
grep -q "the waiter $old did not stop in 10 s: killed" "$FD/waiter.log" || fail "the stop did not log the KILL of $old: $(cat "$FD/waiter.log")"
# D2: the killed stand-in could not stop its watcher; the new waiter stops the group watchers.pid lists.
wait_until "! alive $g" || fail "the killed waiter's watcher group $g, listed in watchers.pid, still runs beside the new waiter: $(cat "$FD/waiter.log")"
echo "ok [waiter-kill]"

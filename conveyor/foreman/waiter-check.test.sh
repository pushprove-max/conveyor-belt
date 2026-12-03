#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 90
# The hook `waiter.sh --check` that each tool call and prompt of every session runs (PostToolUse, UserPromptSubmit),
# through shim.sh as hooks/hooks.json runs it. Bug caught: each such hook ran the shim's jq reads, then waiter.sh,
# which ran jq, loaded lib.sh and reidle.sh and found the Foreman's folder (about 80 ms a tool call) in a session that
# is no Foreman, or while a waiter ran. shim.sh now ends it first (waitercheck) with no jq and no engine run; these
# cases show it ends only where waiter.sh would have done nothing, and that a waiter is still started again when
# waiter.lock is free or the session's process waiter.pid names has ended.
# Each hook runs the real shim and the real waiter.sh (its install a link to this checkout) as separate processes:
# what is under test is which of the two runs, and the waiter it starts, which no direct call of a function can show.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
. "$SRC/../tests/wait.sh"
. "$SRC/../../.conveyor/tests/loadlimit-helper.sh" # loadlimit: a time limit scaled by the run's load factor
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR CONVEYOR_FOREMAN_ASK CONVEYOR_FOREMAN_LAUNCH CONVEYOR_MAIN CLAUDE_PROJECT_DIR \
  CONVEYOR_FOREMAN_DOWN CONVEYOR_FOREMAN_END CONVEYOR_FOREMAN_STOP CONVEYOR_LANE CONVEYOR_PIN CONVEYOR_HOOK
T=$(cd "$(mktemp -d)" && pwd -P) || exit 1
CASE=setup
fail() { echo "FAIL [waiter-check: $CASE]: $*" >&2; exit 1; }
# The waiter waiter.pid names in each Foreman folder, stopped with the test (its watchers stop with it), before the
# folder goes.
cleanup() {
  local p w
  for w in "$T/fd" "${WANT:-}"; do
    p=''; [ -z "$w" ] || { read -r p _ < "$w/waiter.pid"; } 2>/dev/null
    [ -z "$p" ] || { kill -TERM "$p" 2>/dev/null; WAIT_CEILING=20 wait_until "! kill -0 $p 2>/dev/null" 2>/dev/null; }
  done
  kill "$SP" 2>/dev/null; rm -rf "$T"
}
trap cleanup EXIT
# The project: a git checkout whose pack pins the commit C, installed as a link to this checkout, so the shim runs this
# waiter.sh. jq and git on PATH note each run in jq.log and git.log in the folder STANDIN_LOGS names ($T when unset),
# then run the real ones. Each hook has its own folder, so a waiter an earlier hook started (it keeps that hook's
# environment) never writes to a later hook's logs.
C=0123456789abcdef0123456789abcdef01234567 R=$T/repo FD=$T/fd
export HOME=$T/home XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data XDG_STATE_HOME=$T/state
# A claim opens the Board in the browser (board-open.test.sh tests that); here no claim may open a real one.
export CLAUDE_PLUGIN_OPTION_boardAutoOpen=false
mkdir -p "$HOME" "$XDG_CONFIG_HOME/conveyor" "$XDG_DATA_HOME/conveyor/versions" "$R/.conveyor" "$T/bin" "$T/shm" "$FD" \
  && ln -s "$(cd "$SRC/../.." && pwd -P)" "$XDG_DATA_HOME/conveyor/versions/$C" \
  && git init -q "$R" && printf '{"plugin": {"commit": "%s"}}\n' "$C" > "$R/.conveyor/project.json" || fail "the fixture was not made"
for b in jq git; do
  r=$(type -P "$b") && printf '#!/bin/sh\necho "$*" >> "${STANDIN_LOGS:-%s}/%s.log"\nexec "%s" "$@"\n' "$T" "$b" "$r" > "$T/bin/$b" && chmod +x "$T/bin/$b" \
    || fail "the $b stand-in was not made"
done
sleep 600 & SP=$! # sleep: the stand-in for the session's process, ended with the test
export CONVEYOR_FOREMAN_SESSION_PID=$SP CONVEYOR_FOREMAN_WATCHERS='exec sleep 120' # sleep: a watcher that finds nothing, stopped with its waiter
# newlog: L, a new empty folder for the next hook's jq.log and git.log.
N=0
newlog() { N=$((N + 1)); L=$T/log.$N; mkdir -p "$L" && : > "$L/jq.log" && : > "$L/git.log"; }
# shimrun <arg>...: the shim as hooks.json runs it, in the checkout, its input on stdin, its stand-ins' logs in L.
# Its status is the shim's (124 when it has not ended in time).
shimrun() {
  (cd "$R" && timeout "$(loadlimit 20)" env CONVEYOR_HOOK=1 CLAUDE_PROJECT_DIR="$R" PATH="$T/bin:$PATH" CONVEYOR_TEST_SHM="$T/shm" \
    STANDIN_LOGS="$L" bash "$XDG_DATA_HOME/conveyor/versions/$C/shim.sh" conveyor/foreman/waiter.sh "$@" > /dev/null 2>&1)
}
# hook <input>: the hook `waiter.sh --check` with that input.
hook() { newlog; printf '%s' "$1" | shimrun --check; }
# ended <input>: the hook with that input exited 0 in the shim: no jq ran, so neither the shim's pack read nor waiter.sh.
ended() {
  local rc=0; hook "$1" || rc=$?
  [ "$rc" = 0 ] || fail "the hook with input $1 exited $rc"
  [ ! -s "$L/jq.log" ] || fail "the hook with input $1 was not ended in the shim; jq ran: $(cat "$L/jq.log")"
}
# ran <input>: the hook with that input exited 0 and went on to waiter.sh, whose first read is the input's session_id.
ran() {
  local rc=0; hook "$1" || rc=$?
  [ "$rc" = 0 ] || fail "the hook with input $1 exited $rc"
  grep -q session_id "$L/jq.log" || fail "the hook with input $1 did not run waiter.sh; jq ran: $(cat "$L/jq.log")"
}
wpid() { local p; read -r p _ < "$FD/waiter.pid" && printf '%s' "$p"; }
isheld() { WAIT_CEILING=20 wait_until "ps -o args= -p '$1' 2>/dev/null | grep -q 'waiter\.sh --held'" 2>/dev/null; }
S1='{"session_id":"s1","hook_event_name":"PostToolUse"}'

# A session that is no Foreman, with the Foreman's folder in its environment: no mark, an empty one (turned off), or
# one that names another session. Each ends in the shim, and with CONVEYOR_FOREMAN_DIR it runs no git either.
CASE=nomark
export CONVEYOR_FOREMAN_DIR=$FD
ended "$S1"; [ ! -s "$L/git.log" ] || fail "the hook with no mark ran git: $(cat "$L/git.log")"
: > "$FD/session"; ended "$S1"
echo 's2 2026-12-01T00:00:00Z' > "$FD/session"; ended "$S1"
# The session is the input's first key: a tool's input that names the marked session further on does not make it so.
ended '{"session_id":"s1","tool_input":{"session_id":"s2"}}'
# An input that does not start with its session_id is not read: waiter.sh decides.
ran '{"hook_event_name":"PostToolUse","session_id":"s1"}'
[ ! -e "$FD/waiter.pid" ] || fail "a hook of a session that is not the marked one started a waiter: $(cat "$FD/waiter.pid")"
# A large input (a tool's output) is not read to its end: the hook ends while the writer still holds it open, with no
# end of input. Bug caught: the shim read the whole input and searched it, at a cost that grew with the tool's output.
mkfifo "$T/in" && exec 8<>"$T/in" || fail "the input pipe was not made"
printf '{"session_id":"s1","tool_response":"%0300d' 0 >&8
rc=0; newlog; shimrun --check < "$T/in" || rc=$?
exec 8>&-
[ "$rc" = 0 ] || fail "the hook with a large input of session s1 that is not ended (status $rc) did not exit 0 before its input ended"

# D3 (#2115): the Foreman's session with no waiter (waiter.lock free) goes on to waiter.sh, which starts one that
# listens. Here it is the launcher's session before its mark (CONVEYOR_FOREMAN=1, no mark), which is the Foreman.
CASE=free
rm -f "$FD/session"
CONVEYOR_FOREMAN=1 ran "$S1"; h=$(wpid) && isheld "$h" || fail "the hook with waiter.lock free started no waiter that listens: $(cat "$FD/waiter.log" 2>/dev/null)"

# That waiter holds waiter.lock and its session's process lives: the next hook of the marked session ends in the shim,
# the waiter left as is.
CASE=healthy
echo 's1 2026-12-01T00:00:00Z' > "$FD/session"
ended "$S1"; [ "$(wpid)" = "$h" ] && kill -0 "$h" || fail "the hook with a waiter running changed or ended it ($h): $(cat "$FD/waiter.pid")"

# What waiter.sh --check itself runs for the marked session s1, its waiter running: no jq read of stop_hook_active and
# no idle-fresh.sh (the idle line's text pending_run reads, and the fresh read of idle wakes), which only a stop needs.
# Bug caught: the check ran with the mark naming another session, so the waiter
# returned at its role check, and a read after that check, on the Foreman's own path, was never traced.
CASE=checkreads
: > "$T/jq.log"
printf '%s' "$S1" | PATH="$T/bin:$PATH" bash -x "$SRC/waiter.sh" --check > /dev/null 2> "$T/trace"
grep -q 'flock -n .*waiter\.lock' "$T/trace" \
  || fail "for input $S1, the trace of waiter.sh --check does not reach the waiter.lock check after the role check, so it proves nothing: $(tail -n 20 "$T/trace")"
! grep -q stop_hook_active "$T/jq.log" || fail "for input $S1, waiter.sh --check read stop_hook_active with jq: $(cat "$T/jq.log")"
! grep -q 'idle-fresh\.sh' "$T/trace" || fail "for input $S1, waiter.sh --check ran idle-fresh.sh: $(grep 'idle-fresh\.sh' "$T/trace")"
[ "$(wpid)" = "$h" ] && kill -0 "$h" || fail "for input $S1, waiter.sh --check changed or ended the running waiter ($h): $(cat "$FD/waiter.pid")"

# D3 (#2115): the marked session whose waiter has ended (waiter.lock free) goes on to waiter.sh, which starts one that
# listens. Bug caught: a shim that ended every hook of a marked session would leave it with no waiter.
CASE=freemarked
kill -TERM "$h"; wait_until "! kill -0 $h 2>/dev/null" || fail "the waiter $h did not end"
ran "$S1"; h2=$(wpid) && [ "$h2" != "$h" ] && isheld "$h2" \
  || fail "the hook of the marked session s1 with waiter.lock free started no waiter that listens: $(cat "$FD/waiter.log")"
h=$h2

# D3 (#2115): waiter.lock held by a waiter whose session's process (waiter.pid) has ended goes on to waiter.sh, which
# takes over and starts a waiter that listens. The holder stands in for that waiter: TERM ends it and frees the lock.
CASE=ended
kill -TERM "$h"; wait_until "! kill -0 $h 2>/dev/null" || fail "the waiter $h did not end"
bash -c 'exec 7>>"$1" && flock 7 && exec sleep 120' _ "$FD/waiter.lock" & old=$! # sleep: holds the lock until the takeover ends it
wait_until "! flock -n '$FD/waiter.lock' true" || fail "the stand-in did not take waiter.lock"
true & d=$!; wait "$d" # a process that has ended
printf '%s - %s s1\n' "$old" "$d" > "$FD/waiter.pid"
ran "$S1"; h=$(wpid) && [ "$h" != "$old" ] && isheld "$h" \
  || fail "the hook with waiter.lock held for the ended process $d started no waiter that listens: $(cat "$FD/waiter.log")"
kill -0 "$old" 2>/dev/null && fail "the waiter $old of the ended process still runs after the takeover"

# A session with no CONVEYOR_FOREMAN_DIR: the shim reads the session's file in the index of marked sessions (lib.sh
# MARKS), which the claim writes with the folder it marks. Bug caught: the shim guessed the folder from a note of an
# earlier hook, so the first hook of a project (no note yet) ran the engine, and a note left from another host file or
# group named a folder the claim did not use, so a marked session's hooks started no waiter.
CASE=index
unset CONVEYOR_FOREMAN_DIR
# The project's record, which a claim needs (lib.sh mine).
jq -n --arg m "$R" '{records: [{repo: "repo", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the host file was not written"
WANT=$(CONVEYOR_MAIN=$R bash "$SRC/../conveyor.sh" state-dir)/foreman && [ "$WANT" != "$FD" ] || fail "the project's Foreman folder could not be named"
FD=$WANT MARKS=$XDG_STATE_HOME/conveyor/foreman-marks
fclaim() { (cd "$R" && CONVEYOR_MAIN=$R bash "$SRC/foreman.sh" "$@" > "$T/claim.out" 2>&1) || fail "foreman.sh $* failed: $(cat "$T/claim.out")"; }
# No session was ever marked: the first hook ends in the shim, with no git and no engine run.
ended "$S1"; [ ! -s "$L/git.log" ] || fail "the first hook of $S1 in a project with no mark ran git: $(cat "$L/git.log")"
fclaim claim s1
[ "$(cat "$MARKS/s1" 2>/dev/null)" = "$WANT" ] || fail "the claim of s1 did not note the folder $WANT: $(cat "$MARKS/s1" 2>/dev/null)"
ran "$S1"; h=$(wpid) && isheld "$h" || fail "the hook of the claimed session s1 started no waiter that listens: $(cat "$FD/waiter.log")"
ended "$S1"
# The role moves to s2: the file of s1 goes, and its hooks end in the shim again.
fclaim claim s2
[ ! -e "$MARKS/s1" ] && [ "$(cat "$MARKS/s2" 2>/dev/null)" = "$WANT" ] || fail "the claim of s2 left the index as: $(ls "$MARKS")"
ended "$S1"
fclaim off
[ ! -e "$MARKS/s2" ] || fail "turning the Foreman off left the file of s2: $(cat "$MARKS/s2")"

# A mark an older engine wrote has no file: the session's next waiter.sh run (here --check, as the Stop hook would)
# writes it, so its later hooks are read in the shim. Bug caught: such a session's hooks would never restart a waiter.
CASE=oldmark
echo 's3 2026-12-01T00:00:00Z' > "$FD/session"
printf '{"session_id":"s3"}' | (cd "$R" && CONVEYOR_MAIN=$R bash "$SRC/waiter.sh" --check > /dev/null 2>&1)
[ "$(cat "$MARKS/s3" 2>/dev/null)" = "$WANT" ] || fail "waiter.sh --check of the marked s3 wrote no file in $MARKS"
h=$(wpid) && isheld "$h" || fail "waiter.sh --check of s3 started no waiter that listens: $(cat "$FD/waiter.log")"
ended '{"session_id":"s3"}'
echo "ok [waiter-check]"

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 90
# The Foreman's waiter starts its watchers again when they end while the session lives (waiter.sh --revive).
# Bug: an engine update ended the waiter and its watchers (a TERM from outside, or a move to the new install whose copy
# ended), and no watcher ran until the next session event: the Foreman heard no wake for 15 minutes after a release.
# Each case but longps (a check of gone alone) runs the real waiter.sh from version folders that link to this checkout's conveyor/, with stand-in
# watchers (CONVEYOR_FOREMAN_WATCHERS) and a stand-in session's process, as the waiter is a process tree no direct
# call can show: what is checked is the processes it leaves and the lines they write.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
ROOT=$(cd "$SRC/../.." && pwd -P)
. "$SRC/../lib/portable.sh"; p_tools # GNU touch -d, as on macOS from Homebrew
. "$SRC/../tests/wait.sh"
B=$(mktemp -d) || exit 1
trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN_ASK CONVEYOR_FOREMAN_LAUNCH CONVEYOR_MAIN CLAUDE_PROJECT_DIR CONVEYOR_FOREMAN_DOWN CONVEYOR_FOREMAN_END CONVEYOR_FOREMAN_STOP CONVEYOR_FOREMAN_WATCHERS CONVEYOR_FOREMAN_SESSION_PID
OLD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa NEW=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
# fixture <case>: a Foreman of its own in $B/<case> (T), its folder FD, no session marked (CONVEYOR_FOREMAN=1, as the
# launcher's); two version folders, OLD and the newer NEW; a stand-in session's process SP; the stand-in watcher W,
# which writes a poll line to polls.log every 0.2 s until it is stopped. Unless bare, start a held waiter from OLD. Its config
# folder has no host file, as a machine with no host file yet; the owner's own host file is never read.
fixture() {
  CASE=$1 T=$B/$1
  export XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data HOME=$T/home CONVEYOR_FOREMAN=1 CONVEYOR_FOREMAN_DIR=$T/fd CONVEYOR_FOREMAN_LOOK=1 CONVEYOR_FOREMAN_PAUSE=0.2 CONVEYOR_FOREMAN_REVIVE=0.3
  FD=$CONVEYOR_FOREMAN_DIR V=$XDG_DATA_HOME/conveyor/versions
  mkdir -p "$HOME" "$FD" "$V/$OLD" "$V/$NEW" && ln -s "$ROOT/conveyor" "$V/$OLD/conveyor" && ln -s "$ROOT/conveyor" "$V/$NEW/conveyor" || exit 1
  touch -d '1 hour ago' "$V/$OLD" || exit 1
  sleep 600 & SP=$! # sleep: the stand-in for the session's process, ended with the case
  export CONVEYOR_FOREMAN_SESSION_PID=$SP
  W="while :; do echo \$\$ >> $T/polls.log; sleep 0.2; done" # sleep: the stand-in watcher's wait between two polls
  [ "${2:-}" != bare ] || return 0
  # Session s1: off stops a waiter of another session than its own empty one (common_claim.py _waiter_end).
  echo '{"session_id":"s1"}' | CONVEYOR_FOREMAN_WATCHERS=$W bash "$V/$OLD/conveyor/foreman/waiter.sh" --check > /dev/null 2>&1
  H=$(wpid); waiting "$OLD" || fail "the hook started no waiter from $OLD: $(cat "$FD/waiter.log")"
  wait_until "[ -s $T/polls.log ]" || fail "the waiter's watcher wrote no poll line"
}
fail() { echo "FAIL [$CASE]: $*" >&2; kill "$SP" 2>/dev/null; exit 1; }
wpid() { local p; read -r p _ < "$FD/waiter.pid" && printf '%s' "$p"; }
# waiting <commit>: the pid waiter.pid names is a held waiter that runs from that version folder.
waiting() { wait_until "grep -qF '$V/$1/conveyor/foreman/waiter.sh --held' <<<\"\$(ps -o args= -p \"\$(wpid)\" 2>/dev/null)\"" 2>/dev/null; }
# gone: no process of the case's version folders runs (no waiter, no restarter), and no stand-in watcher (its line
# names $T/polls.log; it runs in a process group of its own, so a waiter that ends without stopping it leaves it on).
# lo[g]: the grep's own line, and the wait's, must not match. The list is read whole into l, and each grep reads a
# here-string, not a pipe: under pipefail, a grep that ends at its first match breaks the pipe of a long list, and `!`
# reads that failure as "gone".
gone() { wait_until "l=\$(p_procs); w=\$(grep -F '$V/' <<<\"\$l\"); ! grep -q waiter.sh <<<\"\$w\" && ! grep -q '$T/polls\\.lo[g]' <<<\"\$l\""; }
polls() { wc -l < "$T/polls.log"; }
# endsession: the stand-in session's process ends and is reaped: unreaped, kill -0 still finds it.
endsession() { kill "$SP"; wait "$SP" 2>/dev/null; }

# D1: the watchers end while the session lives (a TERM from outside, as at an engine update): a waiter is started
# again from the newest version folder, and the poll log goes on.
t_update() {
  fixture update
  kill -TERM "$H"
  wait_until "! kill -0 $H 2>/dev/null" || fail "the waiter $H did not end on TERM"
  n=$(polls)
  waiting "$NEW" || fail "no waiter runs from the newest version folder $NEW after the TERM: $(cat "$FD/waiter.log")"
  wait_until "grep -q 'started from $NEW, listening until the next stop' $FD/waiter.log" || fail "the log has no start from $NEW: $(cat "$FD/waiter.log")"
  wait_until "[ \$(polls) -gt $n ]" || fail "the poll log stopped at $n lines after the restart"
  endsession; gone || fail "a waiter still runs after the session's process ended"
}

# D1: a stop's waiter whose stderr has no reader (Claude Code's /restart: the session's process lives, its old hook is
# not read) cannot relay a wake and ends: a waiter is started again from the newest version folder, the wake kept.
# Bug: that way out stopped the watchers and started nothing, the Foreman deaf until the next session event.
t_stderr() {
  fixture stderr
  # The second watcher puts one wake, once, and exits, so the stop's waiter relays it.
  P="[ -e $T/put ] && exec sleep 600; touch $T/put; mkdir -p $FD/pending && echo 'a test wake' > $FD/pending/.t && mv $FD/pending/.t $FD/pending/20261206T000000Z-1-t.wake" # sleep: once it put its wake, the watcher waits to be stopped
  echo '{"session_id":"s1","stop_hook_active":false}' | CONVEYOR_FOREMAN_WATCHERS="$W"$'\n'"$P" bash "$V/$OLD/conveyor/foreman/waiter.sh" > /dev/null 2> >(exit 0) &
  S=$!
  wait_until "grep -q 'stderr takes no wake' $FD/waiter.log" || fail "the stop's waiter did not end on its stderr: $(cat "$FD/waiter.log")"
  wait_until "! kill -0 $S 2>/dev/null" || fail "the stop's waiter $S did not end"
  n=$(polls)
  waiting "$NEW" || fail "no waiter runs from the newest version folder $NEW after the stop's waiter ended: $(cat "$FD/waiter.log")"
  wait_until "[ \$(polls) -gt $n ]" || fail "the poll log stopped at $n lines after the restart"
  [ -f "$FD/pending/20261206T000000Z-1-t.wake" ] || fail "the wake the stop's waiter could not relay is not in pending"
  endsession; gone || fail "a waiter still runs after the session's process ended"
}

# Bug: two stops can read the same old waiter; the first ends it and takes waiter.lock, and the second, whose KILL then
# finds no process, still wrote "did not stop in 10 s: killed" for a pid it never killed, and 5 s later blamed the KILL.
# Two real stops A and B read the same old waiter H: H is held with SIGSTOP (its TERM waits) until both logged that
# they take over from it, so neither has the lock or wrote waiter.pid yet. H then ends, one stop takes the lock and runs
# as the waiter, and the other waits 10 s, then 5 s (fixed times in waiter.sh), and passes: its lines name no KILL.
t_stalekill() {
  fixture stalekill
  local in='{"session_id":"s1","stop_hook_active":false}' a b win lose
  # A cancel (the runner's TERM to this case's group) does not reach H, which runs in a group of its own: the trap lets
  # H go on, so it sees the session's end and stops its watcher, rather than staying stopped with its watcher on.
  trap 'kill -CONT "$H" 2>/dev/null; kill "$SP" 2>/dev/null; exit 143' TERM INT HUP
  kill -STOP "$H"
  echo "$in" | CONVEYOR_FOREMAN_WATCHERS=$W bash "$V/$OLD/conveyor/foreman/waiter.sh" > /dev/null 2>&1 & a=$!
  echo "$in" | CONVEYOR_FOREMAN_WATCHERS=$W bash "$V/$OLD/conveyor/foreman/waiter.sh" > /dev/null 2>&1 & b=$!
  wait_until "[ \$(grep -c 'the stop takes over from the waiter $H,' $FD/waiter.log) = 2 ]" \
    || { kill -CONT "$H"; fail "the two stops did not both read the waiter $H: $(cat "$FD/waiter.log")"; }
  kill -CONT "$H"; trap - TERM INT HUP
  wait -n "$a" "$b" || fail "the stop that lost the lock did not pass with exit 0: $(cat "$FD/waiter.log")"
  if kill -0 "$a" 2>/dev/null; then win=$a lose=$b; else win=$b lose=$a; fi
  [ "$(wpid)" = "$win" ] || fail "the stop $win that took the lock is not the waiter in waiter.pid ($(wpid)): $(cat "$FD/waiter.log")"
  grep -q " $lose the waiter $H had ended, and another process held waiter.lock for 10 s" "$FD/waiter.log" || fail "the stop $lose did not say the waiter $H had ended: $(cat "$FD/waiter.log")"
  grep -q " $lose waiter.lock is still held 5 s later by another process than the waiter $H; this stop passes" "$FD/waiter.log" || fail "the stop $lose did not say who held the lock 5 s later: $(cat "$FD/waiter.log")"
  ! grep -q "waiter $H did not stop in 10 s: killed\|after the KILL" "$FD/waiter.log" || fail "a stop logged a KILL of the ended waiter $H: $(cat "$FD/waiter.log")"
  endsession; gone || fail "a waiter still runs after the session's process ended"
}

# Bug: the waiter a stop hands off to wrote watchers.down again with the same name its starter had just written, by a
# truncating write: a Pulse fetch in between read an empty file and showed the watcher left out as starting, and the
# write moved the file's time, which Pulse shows as down since. A stop's waiter that leaves out watch-x, as
# watchers.down already says (an hour old), must leave the file and its time as they are.
t_downkeep() {
  fixture downkeep
  printf 'watch-x\n' > "$FD/watchers.down" && touch -d '1 hour ago' "$FD/watchers.down" && touch -d '30 minutes ago' "$T/ref" || fail "the fixture was not made"
  echo '{"session_id":"s1","stop_hook_active":false}' | CONVEYOR_FOREMAN_DOWN=watch-x CONVEYOR_FOREMAN_WATCHERS=$W bash "$V/$OLD/conveyor/foreman/waiter.sh" > /dev/null 2>&1 &
  S=$!
  wait_until "[ \"\$(wpid)\" = $S ]" || fail "the stop's waiter $S never named itself in waiter.pid: $(cat "$FD/waiter.log")"
  [ "$(cat "$FD/watchers.down")" = watch-x ] || fail "watchers.down does not name watch-x: $(cat "$FD/watchers.down")"
  [ "$T/ref" -nt "$FD/watchers.down" ] || fail "the waiter wrote watchers.down again with the same name: its time moved to $(p_stat "$FD/watchers.down")"
  endsession; gone || fail "a waiter still runs after the session's process ended"
}

# Bug: the renew wake told the Foreman to run `foreman.sh procedures` whole (12K characters) for one section, against
# the owner rule to read one section. The stop's waiter whose renew time is over at once (CONVEYOR_FOREMAN_RENEW=0)
# relays the renew wake, which must name the one section.
t_renew() {
  fixture renew
  echo '{"session_id":"s1","stop_hook_active":false}' | CONVEYOR_FOREMAN_RENEW=0 CONVEYOR_FOREMAN_WATCHERS=$W bash "$V/$OLD/conveyor/foreman/waiter.sh" > /dev/null 2> "$T/stop.err"
  rc=$?
  [ "$rc" = 2 ] && grep -q '^Renew: ' "$T/stop.err" || fail "the stop did not relay the renew wake (exit $rc): $(cat "$T/stop.err")"
  grep -qF 'run foreman.sh procedures "Findings that repeat"' "$T/stop.err" || fail "the renew wake does not name the one procedures section: $(cat "$T/stop.err")"
  endsession; gone || fail "a waiter still runs after the session's process ended"
}

# Bug caught (E1): pitfalls_due() read the saved pitfalls date as midnight UTC and fired at >= 7 days, sending two
# empty Pitfalls wakes (on day 6 at 00:00Z = 19:00 ET, and on day 7) before the item was older than 7 days in ET.
t_pitfalls() {
  export TZ=UTC
  CONVEYOR_NOW=1797292800 fixture pitfalls
  local ts rc
  printf '%s\n' '- 2026-12-08 pitfalls: run conveyor.sh pitfalls again (foreman.sh procedures, Findings that repeat)' > "$FD/state.md"
  rm -f "$FD/pitfalls.at"
  # 2026-12-15T00:00:00Z (2026-12-14 19:00 ET, 6 days old) and 2026-12-15T05:00:00Z (2026-12-15 00:00 ET, 7 days old):
  # neither is older than 7 days in ET, so pitfalls_due() must pass through to Renew (RENEW=0) without a Pitfalls wake.
  for ts in 1797292800 1797310800; do
    echo '{"session_id":"s1","stop_hook_active":false}' \
      | CONVEYOR_NOW=$ts CONVEYOR_FOREMAN_RENEW=0 CONVEYOR_FOREMAN_WATCHERS=$W \
        bash "$V/$OLD/conveyor/foreman/waiter.sh" > /dev/null 2> "$T/early.$ts.err"
    rc=$?
    [ "$rc" = 2 ] && grep -q '^Renew: ' "$T/early.$ts.err" && ! grep -q '^Pitfalls: ' "$T/early.$ts.err" \
      || fail "pitfalls woke early at $ts (exit $rc): $(cat "$T/early.$ts.err")"
  done
  # 2026-12-16T05:00:00Z (2026-12-16 00:00 ET, 8 days old): older than 7 days in ET, so the stop must emit Pitfalls.
  echo '{"session_id":"s1","stop_hook_active":false}' \
    | CONVEYOR_NOW=1797397200 CONVEYOR_FOREMAN_RENEW=82800 CONVEYOR_FOREMAN_WATCHERS=$W \
      bash "$V/$OLD/conveyor/foreman/waiter.sh" > /dev/null 2> "$T/due.err"
  rc=$?
  [ "$rc" = 2 ] && grep -q '^Pitfalls: ' "$T/due.err" && ! grep -q '^Renew: ' "$T/due.err" \
    || fail "pitfalls did not wake at day 8 (exit $rc): $(cat "$T/due.err")"
  endsession; gone || fail "a waiter still runs after the session's process ended"
}

# Bug caught (self-heals list): a wake relayed to the session's old process, which opened a turn there (a meta user
# entry with the wake after the stop sent-stop names), was put back in pending at the first stop of the resumed
# session (same session, a new process) and relayed again. The stop's renew wake (CONVEYOR_FOREMAN_RENEW=0) makes the
# stop relay what is pending at once: the old wake must not be in it.
t_resumed() {
  fixture resumed
  local tr=$T/transcript.jsonl
  echo 'an old wake' > "$FD/last-wake.txt" && echo k1 > "$FD/sent-stop" && mkdir -p "$FD/pending" \
    && echo 'an old wake' > "$FD/pending/20261206T000000Z-1-t.wake.sent-s1.1" || fail "the fixture's sent wake was not made"
  printf '%s\n' '{"type":"assistant","uuid":"k1"}' '{"type":"user","isMeta":true,"message":{"content":"an old wake"}}' '{"type":"assistant","uuid":"k2"}' > "$tr"
  jq -cn --arg t "$tr" '{session_id: "s1", stop_hook_active: false, transcript_path: $t}' | CONVEYOR_FOREMAN_RENEW=0 CONVEYOR_FOREMAN_WATCHERS=$W bash "$V/$OLD/conveyor/foreman/waiter.sh" > /dev/null 2> "$T/stop.err"
  rc=$?
  ! grep -q 'an old wake' "$T/stop.err" || fail "the resumed session's stop relayed again a wake whose turn the old process ran: $(cat "$T/stop.err")"
  [ "$rc" = 2 ] && grep -q '^Renew: ' "$T/stop.err" || fail "the stop did not relay the renew wake (exit $rc): $(cat "$T/stop.err")"
  endsession; gone || fail "a waiter still runs after the session's process ended"
}

# A watcher starts after ACK allocation. Losing the launcher's TMPDIR must not strand its wake.
t_ack() {
  fixture ack
  local rc
  mkdir -p "$FD/tmp" "$FD/pending" && echo s1 > "$FD/started" || fail "cannot prepare wake"
  # The held successor inherits the watcher. Only the first one may queue the wake.
  local -x WATCH='
    cd "$CONVEYOR_FOREMAN_DIR" || exit 1
    [ -d tmp ] || exit 0
    compgen -G "ack.*" > seen
    rm -rf tmp && echo hello > wake && mv wake pending/test.wake'
  TMPDIR=$FD/tmp CONVEYOR_FOREMAN_WATCHERS='bash -c "$WATCH"' CONVEYOR_FOREMAN_RENEW=10 \
    bash "$V/$OLD/conveyor/foreman/waiter.sh" --start <<<'{"session_id":"s1"}' > /dev/null 2> "$T/start.err"
  rc=$?
  endsession
  gone || fail "a waiter still runs after the session ended"
  [ "$rc" = 2 ] && [ "$(<"$T/start.err")" = hello ] || fail "wake after TMPDIR removal (exit $rc): $(cat "$T/start.err")"
  [ -f "$FD/pending/test.wake.sent-s1.$SP" ] || fail "wake was not acknowledged"
  [ ! -d "$FD/tmp" ] && [ -s "$FD/seen" ] || fail "watcher did not see ACK under FD before removing TMPDIR"
  ! compgen -G "$FD/ack.*" || fail "ACK left after exit"
}

# Bug caught (self-heals list): the session's start waiter (--start) relayed a wake with an empty sent-stop, so when
# the session answered it, was closed and resumed, the resumed stop found no stop to read the transcript after and put
# the wake back in pending: the Foreman answered it twice. The start waiter now notes the transcript's last reply
# (k1); the resumed stop (a new session's process) reads the wake's turn after it and must not relay the wake again.
t_startresumed() {
  fixture startresumed
  local tr=$T/transcript.jsonl
  printf '%s\n' '{"type":"assistant","uuid":"k1"}' > "$tr" && mkdir -p "$FD/pending" && echo s1 > "$FD/started" \
    && echo 'a start wake' > "$FD/pending/20261206T000000Z-1-t.wake" || fail "the fixture's wake was not made"
  # A narrow ps listing hid --held after the long install path, so start skipped takeover and missed the wake.
  jq -cn --arg t "$tr" '{session_id: "s1", transcript_path: $t}' | COLUMNS=40 CONVEYOR_FOREMAN_WATCHERS=$W bash "$V/$OLD/conveyor/foreman/waiter.sh" --start > /dev/null 2> "$T/start.err"
  rc=$?
  [ "$rc" = 2 ] && grep -q 'a start wake' "$T/start.err" || fail "the start waiter did not relay the wake (exit $rc): $(cat "$T/start.err")"
  [ "$(cat "$FD/sent-stop")" = k1 ] || fail "the start waiter's sent-stop is '$(cat "$FD/sent-stop")', not the transcript's last reply k1"
  printf '%s\n' '{"type":"user","isMeta":true,"message":{"content":"a start wake"}}' '{"type":"assistant","uuid":"k2"}' >> "$tr"
  endsession; sleep 600 & SP=$! # sleep: the resumed session's process, ended with the case
  export CONVEYOR_FOREMAN_SESSION_PID=$SP
  jq -cn --arg t "$tr" '{session_id: "s1", stop_hook_active: false, transcript_path: $t}' | CONVEYOR_FOREMAN_RENEW=0 CONVEYOR_FOREMAN_WATCHERS=$W bash "$V/$OLD/conveyor/foreman/waiter.sh" > /dev/null 2> "$T/stop.err"
  rc=$?
  ! grep -q 'a start wake' "$T/stop.err" || fail "the resumed session's stop relayed again a wake the start waiter relayed and the session answered: $(cat "$T/stop.err")"
  [ "$rc" = 2 ] && grep -q '^Renew: ' "$T/stop.err" || fail "the stop did not relay the renew wake (exit $rc): $(cat "$T/stop.err")"
  # A wake relayed before the session's first reply has an empty sent-stop: its turn is read from the transcript's start.
  printf '%s\n' '{"type":"user","isMeta":true,"message":{"content":"a first wake"}}' > "$T/new.jsonl"
  (. "$ROOT/conveyor/foreman/lib.sh" && wake_opened "$T/new.jsonl" '' 'a first wake') || fail "wake_opened with no stop key did not find the wake's turn in a new session's transcript"
  endsession; gone || fail "a waiter still runs after the session's process ended"
}

# D2: the Foreman's own stop (the real `foreman.sh off`) ends the watchers with no restart. Bug: with no host file, off
# took the records as not understood and ended with an error before it stopped the waiter. CONVEYOR_MAIN: the
# checkout the launcher names, as off never runs for no checkout.
t_off() {
  fixture off
  CONVEYOR_MAIN=$T/main bash "$V/$OLD/conveyor/foreman/foreman.sh" off < /dev/null > "$T/off.out" 2>&1 || fail "off failed: $(cat "$T/off.out")"
  wait_until "! kill -0 $H 2>/dev/null" || fail "off left the waiter $H running: $(cat "$T/off.out")"
  gone || fail "a waiter or a restarter still runs after off: $(cat "$FD/waiter.log")"
  ! grep -q 'starts them again' "$FD/waiter.log" || fail "the watchers were started again after off: $(cat "$FD/waiter.log")"
  kill "$SP"
}

# D2: the end of the session ends the watchers for good, also when the waiter gets a TERM with it (its hook ended).
t_sessionend() {
  fixture sessionend
  endsession; kill -TERM "$H"
  gone || fail "a waiter or a restarter still runs after the session's process ended: $(cat "$FD/waiter.log")"
  ! grep -q 'starts them again' "$FD/waiter.log" || fail "the watchers were started again after the session ended: $(cat "$FD/waiter.log")"
}

# D1: a newest version whose waiter never runs is tried 10 times, no more, then one line in waiter.log says so.
# Bug it catches: tries with no end, or an end that leaves no reason for Pulse and foreman status.
t_giveup() {
  fixture giveup
  rm "$V/$NEW/conveyor" && mkdir -p "$V/$NEW/conveyor/foreman" || fail "no stand-in version folder"
  printf '#!/usr/bin/env bash\necho try >> %q\n' "$T/tries" > "$V/$NEW/conveyor/foreman/waiter.sh" # a waiter that starts none
  kill -TERM "$H"
  wait_until "grep -q 'ended: its watchers ended while the session lived, and 10 tries' <<<\"\$(tail -n 1 $FD/waiter.log)\"" \
    || fail "no give-up line ends waiter.log: $(cat "$FD/waiter.log")"
  gone || fail "the restarter still runs after its 10 tries"
  [ "$(wc -l < "$T/tries")" = 10 ] || fail "the newest version was tried $(wc -l < "$T/tries") times, not 10"
  kill "$SP"
}

# Bug: gone piped the process list into grep -q under pipefail. A waiter or watcher line before more than a pipe
# buffer of list made grep -q end first, ps died of SIGPIPE, and the `!` read that failure as "gone": off and
# sessionend passed with a poller left on. A stand-in list (p_procs, the one input gone reads) has the surviving
# line first and over 1 MB of other version-folder lines after it; gone must fail on each.
t_longps() {
  CASE=longps T=$B/longps V=$B/longps/versions SP= # SP: no session process in this case, for fail
  mkdir -p "$T" && for i in $(seq 20000); do echo "$i 1 bash $V/$OLD/other$i.sh --with-a-long-line-of-args"; done > "$T/list" || exit 1
  [ "$(wc -c < "$T/list")" -gt 1000000 ] || fail "the stand-in list is not over 1 MB"
  # surv, not first: wait_run, which runs the stand-in, has a local named first.
  for surv in "1 1 bash $V/$OLD/conveyor/foreman/waiter.sh --held" "2 1 bash -c echo \$\$ >> $T/polls.log"; do
    p_procs() { echo "$surv"; cat "$T/list"; }
    ! WAIT_CEILING=1 gone 2>/dev/null || fail "gone passed while this process ran: $surv"
  done
}

# Bug: shim.sh ended the hook `waiter.sh --check` of every session with no file in the index of marked sessions. An
# engine older than marks.sh never writes that index, so in a project pinned to one, a Foreman claimed in an ordinary
# session never reached its waiter.sh --check, and a dead waiter was not started again until the turn ended. The real
# shim.sh runs as the hook runs it, on a pinned version folder whose stand-in waiter.sh notes each run: without
# marks.sh (the older engine) it must run; with it (an engine that writes the index) it runs once, then the shim ends
# the hook.
t_oldindex() {
  CASE=oldindex T=$B/oldindex SP=
  local M=$T/main o=$T/data/conveyor/versions/$OLD
  ( unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR
    export XDG_DATA_HOME=$T/data XDG_STATE_HOME=$T/state HOME=$T/home CONVEYOR_TEST_SHM=$T/shm CLAUDE_PROJECT_DIR=$M CONVEYOR_HOOK=1
    mkdir -p "$HOME" "$T/shm" "$o/conveyor/foreman" "$M/.conveyor" && git init -q "$M" \
      && jq -n --arg c "$OLD" '{plugin: {commit: $c}}' > "$M/.conveyor/project.json" \
      && printf '#!/usr/bin/env bash\necho "$*" >> %q\n' "$T/runs" > "$o/conveyor/foreman/waiter.sh" && chmod +x "$o/conveyor/foreman/waiter.sh" \
      || fail "the fixture was not made"
    echo '{"session_id":"s1"}' | bash "$ROOT/shim.sh" conveyor/foreman/waiter.sh --check
    [ "$(cat "$T/runs" 2>/dev/null)" = --check ] || fail "the shim ended the --check hook of a session with no index file on an engine that writes no index"
    # Bug (self-heals list): s1 was claimed on the older engine before the shim kept any file for such a claim, so the
    # shim ended its first hook on an engine with marks.sh, and that engine's waiter.sh never indexed the mark.
    : > "$o/conveyor/foreman/marks.sh" && rm -f "$T/runs"
    echo '{"session_id":"s1"}' | bash "$ROOT/shim.sh" conveyor/foreman/waiter.sh --check
    [ "$(cat "$T/runs" 2>/dev/null)" = --check ] || fail "the shim ended the first --check hook on an engine with marks.sh of a session with no index file and no checked file"
    rm -f "$T/runs"
    echo '{"session_id":"s1"}' | bash "$ROOT/shim.sh" conveyor/foreman/waiter.sh --check
    [ ! -e "$T/runs" ] || fail "the shim ran waiter.sh --check again for a session that waiter.sh on an engine with marks.sh checked"
  ) || exit 1
}

# Bug: every session left a file in the shim's foreman-checked folder (and, before it, foreman-oldclaim) that nothing
# took away. The real shim.sh runs the start hook as the hook runs it, on an engine with marks.sh: a file not written
# for 8 days goes, one written 6 days ago stays. Bug (self-heals list): the sweep took away the file the shim kept of
# a Foreman (s-idle) claimed on an older engine and idle for 8 days, and once the pin moved to an engine with marks.sh
# the shim ended its --check hooks; now the claim keeps no file, and a session with no file goes on to waiter.sh.
t_oldclaimage() {
  CASE=oldclaimage T=$B/oldclaimage SP=
  local M=$T/main o=$T/data/conveyor/versions/$OLD oc=$T/state/conveyor/foreman-checked
  ( unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR
    export XDG_DATA_HOME=$T/data XDG_STATE_HOME=$T/state HOME=$T/home CONVEYOR_TEST_SHM=$T/shm CLAUDE_PROJECT_DIR=$M CONVEYOR_HOOK=1
    mkdir -p "$HOME" "$T/shm" "$o/conveyor/foreman" "$M/.conveyor" "$oc" && git init -q "$M" \
      && jq -n --arg c "$OLD" '{plugin: {commit: $c}}' > "$M/.conveyor/project.json" \
      && printf '#!/usr/bin/env bash\ncat > /dev/null\n' > "$o/conveyor/foreman/foreman.sh" && chmod +x "$o/conveyor/foreman/foreman.sh" \
      && printf '#!/usr/bin/env bash\necho "$*" >> %q\n' "$T/runs" > "$o/conveyor/foreman/waiter.sh" && chmod +x "$o/conveyor/foreman/waiter.sh" \
      || fail "the fixture was not made"
    # s-idle claims on the pinned engine with no marks.sh; every file the shim keeps is then 8 days old.
    bash "$ROOT/shim.sh" conveyor/foreman/foreman.sh claim s-idle < /dev/null || fail "the claim through the shim failed"
    find "$T/state/conveyor" -type f -exec touch -d '8 days ago' {} + && touch -d '8 days ago' "$oc/s-gone" \
      && touch -d '6 days ago' "$oc/s-open" || fail "the fixture was not made"
    echo '{"session_id":"s1"}' | bash "$ROOT/shim.sh" conveyor/foreman/foreman.sh start || fail "the start hook through the shim failed"
    : > "$o/conveyor/foreman/marks.sh"
    echo '{"session_id":"s-idle"}' | bash "$ROOT/shim.sh" conveyor/foreman/waiter.sh --check
    [ "$(cat "$T/runs" 2>/dev/null)" = --check ] \
      || fail "the shim ended the --check hook of s-idle, claimed on an older engine before a start hook's sweep 8 days on"
    [ ! -e "$oc/s-gone" ] || fail "the start hook through the shim kept a checked file not written for 8 days"
    [ -e "$oc/s-open" ] || fail "the start hook through the shim took away a checked file written 6 days ago"
  ) || exit 1
}

# Bugs (self-heals list): the status views (lib.sh down_since, for Pulse, and its twin common_wake.down_since) end an
# outage at a waiter's "started from" line. The real waiter wrote it before it started its watchers, so one that then
# ended (mktemp fails) ended the outage that a move began, as did the --check hook's notes on the way; and a waiter
# that writes no such line once its watchers run leaves an old move as the start. The case reads the log the real
# waiter writes: a run that starts its watchers ends the outage of an older move, and a run whose mktemp fails keeps
# the move before it as the start.
t_startline() {
  CASE=startline
  mkdir -p "$B/startline/fd" && echo "2026-01-01T00:00:00Z 1 moves to the install $OLD" > "$B/startline/fd/waiter.log" || fail "the fixture was not made"
  fixture startline
  wait_until "grep -q 'started from $OLD, listening until the next stop' $FD/waiter.log" || fail "the waiter $H wrote no start line: $(cat "$FD/waiter.log")"
  endsession; gone || fail "a waiter still runs after the session's process ended"
  since() { (. "$ROOT/conveyor/foreman/lib.sh" && down_since); }
  local s; s=$(since)
  [ -n "$s" ] && [ "$s" != 2026-01-01T00:00:00Z ] || fail "down_since is '$s' after a waiter ran its watchers past the move: $(cat "$FD/waiter.log")"
  # A stand-in waiter that ran its watchers, then moved to NEW: the outage starts at its move.
  printf '%s\n' "2026-01-02T00:00:00Z 1 started from $OLD" "2026-01-02T00:00:01Z 1 moves to the install $NEW" >> "$FD/waiter.log"
  sleep 600 & SP=$! # sleep: the stand-in for the session's process, ended with the case
  export CONVEYOR_FOREMAN_SESSION_PID=$SP
  # A missing TMPDIR no longer forces ACK allocation to fail.
  mktemp() { return 1; }
  export -f mktemp
  echo '{"session_id":"s1"}' | CONVEYOR_FOREMAN_WATCHERS=$W bash "$V/$NEW/conveyor/foreman/waiter.sh" --check > /dev/null 2>&1
  wait_until "grep -q 'ended: no temporary file could be made' $FD/waiter.log" || fail "no waiter ended for want of a temporary file: $(cat "$FD/waiter.log")"
  endsession; gone || fail "a waiter still runs after its mktemp failed"
  ! grep -q "started from $NEW" "$FD/waiter.log" || fail "a waiter whose mktemp failed wrote a start line: $(cat "$FD/waiter.log")"
  s=$(since)
  [ "$s" = 2026-01-02T00:00:01Z ] || fail "down_since is '$s', not the move's 2026-01-02T00:00:01Z, after a waiter ended before its watchers: $(cat "$FD/waiter.log")"
}

# A narrow ps listing hid the live replacement's script path. Both status readers logged its death.
t_livehandoff() {
  fixture livehandoff
  local p previous watcher state status reader observation expected view=$T/view
  # Only the named waiter gets a narrow default listing and macOS padding, including during takeover.
  export REAL_PS
  REAL_PS=$(type -P ps)
  cat > "$T/ps" <<'PS'
#!/usr/bin/env bash
[[ ${!#} = "${WAITER_PID:-}" ]] || exec "$REAL_PS" "$@"
case " $* " in
  *" args= "*)
    [[ $OBS != unavailable ]] || exit 1
    [[ " $* " = *" -ww "* ]] || { echo 'bash /long/version/path'; exit; }
    exec "$REAL_PS" "$@" ;;
  *" lstart= "*)
    case $OBS in
      replaced) echo "$PPID" > "$CONVEYOR_FOREMAN_DIR/waiter.pid" ;;
      live) birth=$("$REAL_PS" "$@") || exit 1
            printf '%s    \n' "$birth"; exit ;;
    esac
    echo 'Mon Jan  1 00:00:00 2001' ;;
  *) exec "$REAL_PS" "$@" ;;
esac
PS
  chmod +x "$T/ps" || fail "cannot install ps"
  # Only the real handoff publishes the replacement's pid and starts its watcher under the lock.
  take_over() {
    echo '{"session_id":"s1","stop_hook_active":false}' | CONVEYOR_FOREMAN_WATCHERS=$W bash "$V/$OLD/conveyor/foreman/waiter.sh" > /dev/null 2>&1 & p=$!
    wait_until "grep -q ' $p started from ' $FD/waiter.log" || fail "no replacement: $(cat "$FD/waiter.log")"
  }
  # A narrow ps listing made the stop mistake the held waiter for an earlier stop.
  PATH=$T:$PATH WAITER_PID=$H OBS=live take_over
  grep -q " $p the stop takes over from the waiter $H, which listened during the turn" "$FD/waiter.log" || fail "stop did not recognize the held waiter"
  previous=$p
  take_over
  wait "$previous"
  grep -q " $p the stop takes over from the waiter $previous of an earlier stop" "$FD/waiter.log" || fail "no stop takeover"
  read -r watcher _ < "$FD/watchers.pid" || fail "missing replacement watcher"
  wait_until "grep -qx '$watcher' $T/polls.log" || fail "replacement watcher did not poll"
  status_tail() { PYTHONPATH=$ROOT/conveyor python3 -c 'from pylib.foreman import common, common_wake; common.init(); common_wake.status_tail()'; }
  # Share the real lock, but never let one reader's end line or pid change influence the other.
  mkdir "$view" && ln -s "$FD/waiter.lock" "$view/waiter.lock" || fail "cannot share waiter lock"
  for observation in live reused unavailable replaced; do
    case $observation in
      live) expected=listening ;;
      unavailable) expected='down: cannot verify the waiter' ;;
      reused|replaced) expected='starting again' ;;
    esac
    for reader in shell python; do
      cp "$FD/waiter.pid" "$FD/waiter.log" "$view/" || fail "cannot copy waiter record"
      status=$(
        export CONVEYOR_FOREMAN_DIR=$view PATH=$T:$PATH WAITER_PID=$p OBS=$observation
        if [[ $reader = shell ]]; then . "$SRC/lib.sh" && waiter_state; else status_tail; fi
      ) || fail "$reader $observation failed"
      state=${status##*waiter: }
      [[ $state = "$expected" ]] || fail "$reader $observation: $status"
      if [[ $observation = reused ]]; then
        grep -q " $p ended: it was killed " "$view/waiter.log" || fail "$reader missed reused pid"
      else
        cmp -s "$FD/waiter.log" "$view/waiter.log" || fail "$reader $observation wrote a false end"
      fi
      if [[ $observation = live ]]; then
        [[ $status != *'down since'* ]] && ! grep -q " $p ended:" "$view/waiter.log" || fail "$reader marked live waiter dead"
      fi
    done
  done
  kill -0 "$p" || fail "replacement died"
  echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) $p Claude limit available" >> "$FD/waiter.log"
  kill -KILL "$p"
  wait "$p" 2>/dev/null
  kill -TERM -- "-$watcher"
  endsession
  status=$(status_tail)
  [[ $status = *'watcher: down since '* ]] && grep -q " $p ended: it was killed .*its last line: started from" "$FD/waiter.log" || fail "missed death: $status"
  gone || fail "a waiter or watcher still runs"
}

# Bug caught: handoff() and reviver() left inherited non-CONVEYOR_* *_SPAWN_TOKEN, *_SESSION_ID and *_CONVERSATION_ID
# env vars on detached --held and --revive processes, letting host session runners kill them on turn cancellation.
t_scrubenv() {
  CASE=scrubenv T=$B/scrubenv
  export XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data HOME=$T/home CONVEYOR_FOREMAN=1 CONVEYOR_FOREMAN_DIR=$T/fd CONVEYOR_FOREMAN_LOOK=1 CONVEYOR_FOREMAN_PAUSE=0.2 CONVEYOR_FOREMAN_REVIVE=0.3
  FD=$CONVEYOR_FOREMAN_DIR V=$XDG_DATA_HOME/conveyor/versions
  mkdir -p "$HOME" "$FD" "$V/$OLD" "$V/$NEW" && ln -s "$ROOT/conveyor" "$V/$OLD/conveyor" && ln -s "$ROOT/conveyor" "$V/$NEW/conveyor" || exit 1
  touch -d '1 hour ago' "$V/$OLD" || exit 1
  sleep 600 & SP=$! # sleep: stand-in session process, ended with the case
  export CONVEYOR_FOREMAN_SESSION_PID=$SP
  local dump="printf '%s|%s|%s|%s|%s|%s|%s|%s\n' \"\${HOST_SPAWN_TOKEN+set}\" \"\${HOST_SESSION_ID+set}\" \"\${HOST_CONVERSATION_ID+set}\" \"\${CONVEYOR_SESSION_ID:-}\" \"\${CONVEYOR_SPAWN_TOKEN:-}\" \"\${CONVEYOR_CONVERSATION_ID:-}\" \"\${KEEP_AUTH_TOKEN:-}\" \"\${HOME:-}\""
  local W="if [ ! -e $T/held.env ]; then $dump > $T/held.env.tmp && mv $T/held.env.tmp $T/held.env; fi; while :; do echo \$\$ >> $T/polls.log; sleep 0.2; done" # sleep: stand-in watcher's wait between polls
  local want="|||keep1|keep2|keep3|keep4|$HOME"
  # 1. handoff() via --check must strip launcher tokens before p_execsid of --held.
  echo '{"session_id":"s1"}' | HOST_SPAWN_TOKEN=tok1 HOST_SESSION_ID=sess1 HOST_CONVERSATION_ID=conv1 \
    CONVEYOR_SESSION_ID=keep1 CONVEYOR_SPAWN_TOKEN=keep2 CONVEYOR_CONVERSATION_ID=keep3 KEEP_AUTH_TOKEN=keep4 \
    CONVEYOR_FOREMAN_WATCHERS=$W bash "$V/$OLD/conveyor/foreman/waiter.sh" --check > /dev/null 2>&1
  wait_until "[ -s $T/held.env ]" || fail "handoff held waiter never wrote held.env: $(cat "$FD/waiter.log")"
  [ "$(<"$T/held.env")" = "$want" ] || fail "handoff leaked launcher env: got '$(<"$T/held.env")', want '$want'"
  # 2. reviver() via TERM on a Stop waiter (not spawned via handoff) must strip tokens before --revive.
  rm "$V/$NEW/conveyor" && mkdir -p "$V/$NEW/conveyor/foreman" || fail "no stand-in version folder"
  printf '#!/usr/bin/env bash\n[ -e %q ] || { %s > %q && mv %q %q; }\n' "$T/revive.env" "$dump" "$T/revive.env.tmp" "$T/revive.env.tmp" "$T/revive.env" > "$V/$NEW/conveyor/foreman/waiter.sh"
  echo '{"session_id":"s1","stop_hook_active":false}' | HOST_SPAWN_TOKEN=tok1 HOST_SESSION_ID=sess1 HOST_CONVERSATION_ID=conv1 \
    CONVEYOR_SESSION_ID=keep1 CONVEYOR_SPAWN_TOKEN=keep2 CONVEYOR_CONVERSATION_ID=keep3 KEEP_AUTH_TOKEN=keep4 \
    CONVEYOR_FOREMAN_WATCHERS=$W bash "$V/$OLD/conveyor/foreman/waiter.sh" > /dev/null 2>&1 &
  local S=$!
  wait_until "[ \"\$(wpid)\" = $S ]" || fail "stop waiter $S did not take over: $(cat "$FD/waiter.log")"
  kill -TERM "$S"
  wait "$S" 2>/dev/null
  wait_until "[ -s $T/revive.env ]" || fail "reviver never invoked newest waiter: $(cat "$FD/waiter.log")"
  [ "$(<"$T/revive.env")" = "$want" ] || fail "reviver leaked launcher env: got '$(<"$T/revive.env")', want '$want'"
  endsession; gone || fail "a waiter or reviver still runs after the session ended"
}

# Bug caught: waiter.sh detected native-delivery mode only via transient CONVEYOR_INTERACTIVE_CLI=agy, and --revive
# checked kill -0 on CONVEYOR_FOREMAN_SESSION_PID, killing or failing to revive waiters across worker restarts.
t_nativerevive() {
  CASE=nativerevive T=$B/nativerevive
  export XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data HOME=$T/home CONVEYOR_FOREMAN=1 CONVEYOR_FOREMAN_DIR=$T/fd CONVEYOR_FOREMAN_LOOK=1 CONVEYOR_FOREMAN_PAUSE=0.2 CONVEYOR_FOREMAN_REVIVE=0.3
  unset CONVEYOR_INTERACTIVE_CLI
  FD=$CONVEYOR_FOREMAN_DIR V=$XDG_DATA_HOME/conveyor/versions
  mkdir -p "$HOME" "$FD" "$V/$OLD" "$V/$NEW" && ln -s "$ROOT/conveyor" "$V/$OLD/conveyor" && ln -s "$ROOT/conveyor" "$V/$NEW/conveyor" || exit 1
  touch -d '1 hour ago' "$V/$OLD" || exit 1
  echo s1 > "$FD/session"
  CONVEYOR_MAIN=$T/main CONVEYOR_INTERACTIVE_CLI=agy bash "$V/$OLD/conveyor/foreman/foreman.sh" native Stop s1 >/dev/null || fail "could not init delivery lease"
  sleep 600 & local WC=$! # sleep: stand-in native wait-consumer process, ended with the case
  sleep 600 & SP=$! # sleep: stand-in worker session process that exits before revive
  trap 'kill "$WC" "$SP" 2>/dev/null || :' EXIT
  export CONVEYOR_FOREMAN_SESSION_PID=$SP
  W="while :; do echo \$\$ >> $T/polls.log; sleep 0.2; done" # sleep: stand-in watcher's wait between polls
  # Start held waiter WITHOUT CONVEYOR_INTERACTIVE_CLI=agy (must detect native mode via $FD/delivery.json).
  echo '{"session_id":"s1"}' | CONVEYOR_FOREMAN_WATCHERS=$W bash "$V/$OLD/conveyor/foreman/waiter.sh" --check > /dev/null 2>&1
  H=$(wpid); waiting "$OLD" || fail "no held waiter started from $OLD: $(cat "$FD/waiter.log")"
  wait_until "[ -s $T/polls.log ]" || fail "the waiter's watcher wrote no poll line"
  # Kill worker PID, then register the live consumer: live() must run native tick via delivery.json and keep $H alive.
  endsession
  # Write wait-consumer.json atomically (matching native._save()): a direct redirect truncates it before jq writes,
  # letting H's concurrent native tick read an empty file (JSONDecodeError -> exit 1) and exit as an ended lease.
  # Force a real native tick while jq's redirected stdout is open so a direct redirect fails deterministically.
  jq() {
    local out='' _
    for _ in 1 2 3 4 5; do
      out=$(bash "$V/$OLD/conveyor/foreman/foreman.sh" native tick s1 2>/dev/null) || return 1
      [ -n "$out" ] && break
    done
    [ -n "$out" ] || return 1
    command jq "$@"
  }
  jq --argjson pid "$WC" --arg started "$(p_started "$WC")" --argjson hb "$(date +%s)" \
    '{session,generation,heartbeat:$hb,$pid,$started}' "$FD/delivery.json" > "$FD/wait-consumer.json.tmp" \
    && mv -f "$FD/wait-consumer.json.tmp" "$FD/wait-consumer.json" \
    || fail "could not write wait-consumer.json (or native tick saw a truncated file)"
  unset -f jq
  wait_until "jq -e '.state == \"ACTIVE\"' $FD/delivery.json >/dev/null 2>&1" || fail "live() did not tick delivery.json to ACTIVE after worker PID exit: $(cat "$FD/waiter.log")"
  kill -0 "$H" 2>/dev/null || fail "held waiter $H exited after worker PID died: $(cat "$FD/waiter.log")"
  # --check fast-path without CONVEYOR_INTERACTIVE_CLI=agy must leave $H untouched even with dead osp in waiter.pid.
  echo '{"session_id":"s1"}' | CONVEYOR_FOREMAN_SESSION_PID=$$ CONVEYOR_FOREMAN_WATCHERS=$W bash "$V/$OLD/conveyor/foreman/waiter.sh" --check > /dev/null 2>&1
  [ "$(wpid)" = "$H" ] && kill -0 "$H" 2>/dev/null && ! grep -q 'takes over' "$FD/waiter.log" || fail "--check disturbed live native waiter $H: $(cat "$FD/waiter.log")"
  # TERM $H while CONVEYOR_FOREMAN_SESSION_PID is dead and CONVEYOR_INTERACTIVE_CLI is unset: --revive must revive from NEW.
  kill -TERM "$H"
  wait_until "! kill -0 $H 2>/dev/null" || fail "waiter $H did not stop on TERM"
  local n; n=$(polls)
  waiting "$NEW" || fail "--revive did not restart native waiter from $NEW after worker PID exit: $(cat "$FD/waiter.log")"
  wait_until "[ \$(polls) -gt $n ]" || fail "revived native waiter did not resume polling"
  # Expire the lease while the mark still names s1, then TERM the revived waiter: --revive must see native tick fail and exit without restarting.
  rm -f "$FD/wait-consumer.json"
  jq '.activity -= 18000 | .heartbeat -= 18000' "$FD/delivery.json" > "$FD/delivery.json.tmp" && mv "$FD/delivery.json.tmp" "$FD/delivery.json"
  kill -TERM "$(wpid)"
  gone || fail "a waiter or reviver still runs after lease expired: $(cat "$FD/waiter.log")"
  [ "$(grep -c 'starts them again' "$FD/waiter.log")" = 1 ] || fail "--revive tried to restart after lease expired: $(cat "$FD/waiter.log")"
  kill "$WC" 2>/dev/null; wait "$WC" 2>/dev/null
  trap - EXIT
}

# Bug caught: --revive checked native tick before waiter.lock. When a live waiter held the lock, native tick returned 0
# while the lease was still valid; after expiry and waiter exit released the lock, --revive saw it free and restarted.
t_revivelock() {
  CASE=revivelock T=$B/revivelock SP=
  export XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data HOME=$T/home CONVEYOR_FOREMAN=1 CONVEYOR_FOREMAN_DIR=$T/fd CONVEYOR_FOREMAN_LOOK=1 CONVEYOR_FOREMAN_PAUSE=0.2 CONVEYOR_FOREMAN_REVIVE=0
  FD=$CONVEYOR_FOREMAN_DIR V=$XDG_DATA_HOME/conveyor/versions
  mkdir -p "$HOME" "$FD" "$T/bin" "$V/$OLD" && ln -s "$ROOT/conveyor" "$V/$OLD/conveyor" || exit 1
  echo s1 > "$FD/session"
  CONVEYOR_MAIN=$T/main CONVEYOR_INTERACTIVE_CLI=agy bash "$V/$OLD/conveyor/foreman/foreman.sh" native Stop s1 >/dev/null || fail "could not init delivery lease"
  mkfifo "$T/lock_ready" "$T/lock_hold" "$T/go_tick" || exit 1
  export REAL_PY; REAL_PY=$(type -P python3)
  printf '#!/usr/bin/env bash\nif [ ! -e %q ] && [[ " $* " == *" native tick s1"* ]]; then\n  "$REAL_PY" "$@"; rc=$?\n  : > %q\n  read -r _ < %q\n  exit "$rc"\nfi\nexec "$REAL_PY" "$@"\n' "$T/tick.entered" "$T/tick.entered" "$T/go_tick" > "$T/bin/python3" && chmod +x "$T/bin/python3" || exit 1
  { flock -x 7; echo held > "$T/lock_ready"; read -r _ < "$T/lock_hold"; } 7>>"$FD/waiter.lock" & local LH=$!
  read -r _ < "$T/lock_ready" || fail "lock holder did not acquire waiter.lock"
  echo '{"session_id":"s1"}' | PATH="$T/bin:$PATH" CONVEYOR_FOREMAN_WATCHERS="sleep 600" bash "$V/$OLD/conveyor/foreman/waiter.sh" --revive > /dev/null 2>&1 & local RV=$! # sleep: stand-in watcher waits until live() stops it
  wait_until "[ -e $T/tick.entered ] || ! kill -0 $RV 2>/dev/null" || { kill "$RV" "$LH" 2>/dev/null; fail "--revive neither exited nor entered native tick"; }
  if [ -e "$T/tick.entered" ]; then
    jq '.activity -= 18000 | .heartbeat -= 18000' "$FD/delivery.json" > "$FD/delivery.json.tmp" && mv -f "$FD/delivery.json.tmp" "$FD/delivery.json"
    echo go > "$T/lock_hold"; wait "$LH" 2>/dev/null
    echo go > "$T/go_tick"
    wait "$RV" 2>/dev/null
    gone || fail "a waiter or reviver still runs after lease expired: $(cat "$FD/waiter.log")"
    fail "--revive ran native tick while waiter.lock was held: $(cat "$FD/waiter.log")"
  fi
  echo go > "$T/lock_hold"; wait "$LH" 2>/dev/null; wait "$RV" 2>/dev/null
  ! grep -q 'starts them again' "$FD/waiter.log" 2>/dev/null || fail "--revive tried to restart while waiter.lock was held: $(cat "$FD/waiter.log")"
}

# A slow alert read kept a killed stop's lock. A second holder then left the Foreman deaf after takeover timed out.
# Only a real stop can show the fd inherited at startup and the listener left after the hook exits.
t_lockrelease() {
  fixture lockrelease bare
  local waiter=$V/$OLD/conveyor/foreman/waiter.sh p birth holder=$BASHPID
  mkfifo "$T/go" || fail "no alert barrier"
  echo 'if [[ $0 == */watch-alerts.sh && $1 == --fresh ]]; then : > "$HOME/ready"; read -r -t 45 _ <> "$HOME/../go"; exit 0; fi' > "$T/pause"
  BASH_ENV=$T/pause CONVEYOR_FOREMAN_WATCHERS=$W bash "$waiter" <<<'{"session_id":"s1"}' & p=$!
  birth=$(p_started "$p")
  wait_until "[ -f $HOME/ready ]" || fail "stop never checked alerts"
  p_alive "$p" "$birth" && kill -KILL "$p" || fail "lost the first stop"
  wait "$p" 2>/dev/null
  exec 8>>"$FD/waiter.lock"
  flock -n 8 || { echo go > "$T/go"; fail "the alert read kept waiter.lock after its waiter died"; }
  echo go > "$T/go"
  CONVEYOR_FOREMAN_WATCHERS=$W bash "$waiter" 8>&- <<<'{"session_id":"s1","stop_hook_active":true}' || fail "stop did not pass"
  grep -Eq "this stop passes.* $holder .*waiter-revive.test.sh" "$FD/waiter.log" || fail "missing holder: $(cat "$FD/waiter.log")"
  wait_until "under \"\$(pgrep -f '$waiter --revive wait$')\" flock" || fail "no reviver waiting for release"
  exec 8>&-
  waiting "$NEW" && wait_until "[ -s $T/polls.log ]" || fail "no listener after release: $(cat "$FD/waiter.log")"
  endsession; gone || fail "listener outlived its session"
}

cases=(update stderr stalekill downkeep renew pitfalls resumed ack startresumed off sessionend giveup longps oldindex oldclaimage startline livehandoff scrubenv nativerevive revivelock lockrelease)
# The cases CONVEYOR_SHELL_TEST_CASE names (comma-separated), as the runner selects them; all of them with none set.
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
for c in "${cases[@]}"; do (t_"$c" && : > "$B/$c.passed") > "$B/$c.out" 2>&1 & done
wait
. "$SRC/tests/casesreport-helper.sh"
casesreport "$B" '' "${cases[@]}" || exit 1
echo "ok [waiter-revive]"

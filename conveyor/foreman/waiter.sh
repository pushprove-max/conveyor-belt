#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# waiter.sh [--check | --held | --start | --terminal | --pending] -- the Foreman's one waiter. It runs every watcher together
# as its own children and stays alive as their parent across turns. Only one runs per Foreman (waiter.lock).
# With no argument it is the Stop hook (asyncRewake), the one that can wake the session: when a watcher puts a wake in
# pending and exits, the waiter stops the rest and exits 2 with every pending wake, whole, on stderr, which wakes the
# session (of the wakes of a late push, one a turn: lib.sh pending_run). It never blocks a turn: a stop while it is alive passes.
# The hook ends to deliver a wake, so before it exits it starts a waiter that listens while the turn it woke runs
# (--held, on this waiter's own lock, so no other waiter can start between the two): its watchers run, and what they
# find stays in pending during a turn. For Claude Code the next stop takes over from it (stops it, then takes the lock)
# and delivers what is pending at once, so a wake seen during a turn reaches the session once that turn ends, once.
# Interactive Antigravity reads pending through foreman wait. The held waiter monitors its lease.
# --check is every other hook of the Foreman session (UserPromptSubmit, PostToolUse): when nothing holds waiter.lock
# (the waiter died, or its hook was ended at its timeout) it starts a --held waiter; when a waiter runs it does
# nothing. shim.sh ends that hook before this runs when it can tell at once that it has nothing to do (waitercheck),
# from marks.sh's MARKS. Every waiter ends when the session's process has gone (lib.sh session_pid,
# CONVEYOR_FOREMAN_SESSION_PID in tests): it checks at each look, and again before
# and after it relays a wake, so a wake it could not relay stays in pending. A session that goes on in a new process runs its hooks from that
# one: a stop or hook that finds waiter.lock held by a waiter of another process that has ended takes over (stops it,
# then takes the lock), as that waiter would hold the lock and relay its wakes to no one. A session that goes on in
# the same process (Claude Code's /restart) no longer reads its old hook: that hook's waiter ends at the first wake its
# stderr does not take (deliver), its wake left pending; the next stop of the session replaces it, as a stop takes
# over from any waiter that runs, and a claim of the session replaces it at once (pylib/foreman/common_claim.py claim).
# --start is the SessionStart hook (asyncRewake, issue 1172), which hooks.json runs as CONVEYOR_WAITER_START=1 with no
# argument, so an older engine the shim selects runs it as a stop and never sends a usage error as a wake: a session
# that Claude Code starts or resumes with no one typing runs no turn, so no other hook would start its waiter. It is the waiter that can wake the session, as the
# Stop hook's is, when nothing holds waiter.lock, when the waiter that holds it listens until the next stop (held: it
# cannot wake), or when its session's process has ended; a waiter of a session's process that lives and can wake is
# left running, and this hook ends.
# waiter.log, in the Foreman's folder, has a line when a waiter starts and when it ends, with why (lib.sh
# waiter_state reads it); a waiter killed with no chance to write leaves its start line last, but for a take-over,
# which writes a line that names it and why, then its own line for the KILL.
# The watchers: watch-conveyor.sh, watch-limit.sh, watch-alerts.sh and, for Claude, watch-idle.sh. Each exits 0 only once it put a
# wake (a held waiter tells a wake by that exit alone; a stop's waiter by that exit and a wake the freshness check took
# out as stale, which is not counted); one that exits with nothing put died: it is started again
# after 5 s, up to 3 times an hour each; past that one WATCHER DOWN wake names it, and it is
# not started again until the next stop (a terminal retries after one look instead). watchers.down, in
# the Foreman's folder, names each watcher the waiter that waiter.pid names leaves out or gave up on, one a line (no
# file: none); it is written before waiter.pid, so Pulse (hooks/units-fetch.sh) never reads a watcher left out as one
# still to start. Pulse calls only those down: any other watcher not running is starting (its pause above).
# The hook is ended at its 86400 s timeout, and nothing would start it again in a day with no wake: after 23 hours
# with nothing it wakes the session with one renew line.
# The text relayed is never cut: every wake names every item (watch-conveyor.sh). It is kept as last-wake.txt, so the
# reply check (stop.sh) knows a turn a wake started. A relayed wake leaves pending only once it is on stderr: a kill
# before that relays it again, never loses it. It is then kept as sent until a later stop shows the session got it
# (issue 592): a stop that another hook refused (stop.sh) ends no turn, so the wake relayed at it, or by its waiter
# during the turn it goes on with, is dropped with it. The next stop follows a refused stop (stop_hook_active): it
# takes over the waiter that runs, held or not, and relays the sent wakes again when stop.sh refused the stop they were
# relayed at (refused-stops, lib.sh stop_key). Any other stop of the same session in the same process drops them: the
# stop the waiter itself refused to relay them reached the session with them (issue 605). A stop of another session
# (after a claim) relays them again. A stop of the same session in another process (it was resumed) drops them when its
# transcript shows a turn the wake opened (lib.sh wake_opened), and relays them again when it shows none (the process
# quit before the hook's exit 2).
# Every waiter checks the project's commit once a minute (its pack's plugin.commit, else for a pack that follows
# the plugin its conveyor-engine.json commit, as shim.sh reads them). A terminal waiter sends reload <commit> to
# the terminal when the commit changes. Other waiters also check before starting watchers. If another installed
# commit is selected, they stop any running watchers and run again from that install in the same process. An update of
# the install (lib/install.sh, prune) keeps the version folder waiter.pid names while this waiter's pid runs: each
# waiter lists its Foreman folder in the machine's foremen file (lib/paths.sh FOREMEN), which every prune reads. When
# its install is gone all the same and the project's commit is not installed to move to, it stops its watchers, puts
# one WATCHER DOWN wake and ends (the Stop hook's waiter delivers it at once; a held one leaves it in pending for the
# next stop): the next hook of the session starts a
# waiter again through the shim, which installs the project's commit again.
# --revive wait first waits for waiter.lock after a takeover times out, unless a new waiter took over.
# --revive starts the watchers again when they end while the session lives, by no off and no end of the session: a
# waiter ended by a TERM from outside (onterm; at an engine update the hook it runs in can be ended so), one that moves
# to a new install (its new copy may end before it runs them), one whose install is gone with no delivery, or one whose
# hook's stderr takes no wake (Claude Code's /restart: the session's process lives, its old hook is not read). Such a
# waiter starts it (reviver) in a process group of its own, out of waiter.lock. Every CONVEYOR_FOREMAN_REVIVE s (30)
# it looks: it ends when the session's process has ended (or for native delivery, when the Foreman lease has ended), when the session is no Foreman (off, a claim by another
# session), or when a waiter holds waiter.lock (a stop or a claim that took over, the moved one's); else it runs
# `waiter.sh --check` of the newest version folder under versions/ (by the folder's time; this copy when there is
# none), which starts a waiter that listens until the next stop. After 10 tries with none running it writes one
# `ended:` line to waiter.log, which waiter_state (lib.sh) shows as down with that reason.
# Set CONVEYOR_NO_NOTIFY=1 to turn off desktop notifications for wakes queued by --held.
# For tests: CONVEYOR_FOREMAN_WATCHERS (the watchers, one command line each, in place of the four),
# CONVEYOR_FOREMAN_RENEW (seconds, 82800), CONVEYOR_FOREMAN_LOOK (seconds between two reads of the commit, 60),
# CONVEYOR_FOREMAN_PAUSE (seconds before a watcher that exited is started again, 5),
# CONVEYOR_FOREMAN_SESSION_PID (the session's process), CONVEYOR_FOREMAN_REVIVE (seconds between two looks of --revive, 30),
# CONVEYOR_NOW (epoch seconds for the pitfalls schedule).
set -u
watchers() {
  local names='conveyor limit alerts idle'
  [ "$1" != terminal ] || names=${names% idle}
  echo "$names"
}
MODE=${1:-}
[ -n "$MODE" ] || [ "${CONVEYOR_WAITER_START:-}" != 1 ] || MODE=--start
unset CONVEYOR_WAITER_START
terminal=''
case $MODE in
  --watchers) watchers "${2:-}"; exit ;;
  --terminal | --pending) terminal=1; SID=${2:?missing terminal session} ;;
  '' | --check | --held | --start | --revive) IN=$(cat); SID=$(jq -r '.session_id // empty | strings' <<<"$IN" 2>/dev/null) ;;
  *) echo "usage: waiter.sh [--check | --held | --start | --revive | --terminal SID | --pending SID]" >&2; exit 2 ;;
esac
# AFTER: true when this stop follows a stop another hook refused, false when it follows none; empty when the input does
# not say or is not read (any other hook, a held waiter, a waiter that moved to a new install).
AFTER=''
[ -n "$MODE" ] || AFTER=$(jq -r '.stop_hook_active | booleans' <<<"$IN" 2>/dev/null)
SELF=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/waiter.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh" || { [ -z "$terminal" ] && exit 0; exit 1; }
pending_check() {
  local t
  pending_fresh
  t=$(exec 7>&-; exec bash "$FHERE/idle-fresh.sh" 2>/dev/null)
  [[ ${t##*$'\n'} =~ ^[0-9]+$ ]] && PENDING_DROPPED=$((PENDING_DROPPED + ${t##*$'\n'}))
  CHECKED=$(exec 7>&-; exec sed '$d' <<<"$t")
}
# IDLERE: idle.py's pattern of the end of an idle line, any form (idle-fresh.sh --text), for pending_run, which --check never runs. Read here at the
# start, not at a relay: the install can be removed while the waiter runs, and its WATCHER DOWN wake must still go.
# exec 7>&- first in the $(...) subshell: a --held waiter holds waiter.lock on fd 7, and neither the subshell nor the
# read may hold it on past a TERM to the waiter (the next hook would find the lock held and start no waiter).
[ "$MODE" = --check ] || [ "$MODE" = --revive ] || { IDLERE=$(exec 7>&- 2>/dev/null; exec bash "$FHERE/idle-fresh.sh" --text) && [ -n "$IDLERE" ]; } || { [ -z "$terminal" ] && exit 0; exit 1; }
# The session's own SessionStart hook (foreman.sh start), which runs beside this one, may mark it the Foreman or claim
# it again (the launcher's session, a resume or fork that adopts the mark, a /clear in the Foreman's process, a new
# session in the main checkout), and a claim by the session replaces its waiter with one that cannot wake it
# (common_claim.py claim). So --start waits until that hook has ended, however the mark reads: the hook writes the session to
# $FD/started (lib.sh await_start), at most 10 s; then the mark is read once.
[ "$MODE" != --start ] || [ -z "$SID" ] || await_start "$SID"
foreman "$SID" || exit 0
# Terminal and native consumers call --pending under claim.lock.
if [ "$MODE" = --pending ]; then
  pending_check
  pending_run '' "$CHECKED"
  exit 0
fi
# A mark an older engine's claim wrote has no file in marks.sh's MARKS, so shim.sh ends this session's --check hooks
# once a run on any engine with marks.sh exited 0 (shim.sh, checked, saved per session): this run (its Stop hook's at the latest) writes it.
[ -z "$SID" ] || [ "$(marked)" != "$SID" ] || { f=$(markfile "$SID") && [ ! -e "$f" ] && markindex "$SID"; } || :
# TPATH: the session's transcript, as the hook's input names it (a waiter that moved to a new install passes it on).
# KEY: the stop this Stop hook runs at (stop_key), kept by a waiter that moved to a new install. Other hooks read none:
# their deliver notes the transcript's last reply at the relay instead.
TPATH=''
[ -n "$terminal" ] || TPATH=$(jq -r '.transcript_path // empty | strings' <<<"$IN" 2>/dev/null)
KEY=''
[ -n "$MODE" ] || KEY=${CONVEYOR_FOREMAN_STOP-$(stop_key "$TPATH")}
waiter_install "$SELF"
LOG=$FD/waiter.log
log() { printf '%s %s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$$" "$*" >> "$LOG"; } 2>/dev/null
# newest: the waiter.sh of the newest version folder under VERSIONS (by the folder's time), else this copy.
newest() {
  local d n=''
  for d in "$VERSIONS"/*/conveyor/foreman/waiter.sh; do
    [[ ${d#"$VERSIONS"/} =~ ^[0-9a-f]{40}/ ]] || continue
    [ -z "$n" ] || [ "${d%/conveyor/foreman/waiter.sh}" -nt "${n%/conveyor/foreman/waiter.sh}" ] && n=$d
  done
  printf '%s' "${n:-$SELF}"
}
# native_session: 0 when this session uses interactive native delivery (via CONVEYOR_INTERACTIVE_CLI=agy or a
# matching $FD/delivery.json record for a non-empty $SID).
native_session() {
  [ "${CONVEYOR_INTERACTIVE_CLI:-}" = agy ] && return 0
  [ -n "$SID" ] && [ -f "$FD/delivery.json" ] \
    && jq -e --arg s "$SID" 'type == "object" and .session == $s' "$FD/delivery.json" >/dev/null 2>&1 7>&-
}
# scrub_launcher_env: unsets inherited parent session-reaping tokens (*_SPAWN_TOKEN, *_SESSION_ID, *_CONVERSATION_ID,
# excluding CONVEYOR_*) inside detached subshells before p_execsid so host runners do not reap detached waiters.
scrub_launcher_env() {
  local v
  while IFS= read -r v; do
    case $v in
      CONVEYOR_*) ;;
      *_SPAWN_TOKEN | *_SESSION_ID | *_CONVERSATION_ID) unset -v -- "$v" 2>/dev/null || : ;;
    esac
  done < <(compgen -e 7>&- 9>&-)
}
# reviver: starts `waiter.sh --revive` (see the top) in a process group of its own, fd 7 and 9 closed (it holds no
# waiter.lock and no claim.lock), its output nowhere, from this copy, or the newest one when this install is gone. The
# signals onterm and deliver trap are set back first, as in handoff.
reviver() {
  [ -z "$terminal" ] || return 0
  local s=$SELF
  [ -f "$s" ] || s=$(newest)
  (trap - TERM HUP INT PIPE EXIT; exec 7>&- 9>&-; scrub_launcher_env; p_execsid bash "$s" --revive "$@" <<<"$(jq -cn --arg s "$SID" '{session_id: $s}')" > /dev/null 2>&1) &
}
# Only a takeover that timed out waits for an inherited descriptor. A new waiter can win while we wait.
wait_for_release() {
  local current
  while ! flock -w 1 "$FD/waiter.lock" true; do
    { read -r current _ < "$FD/waiter.pid"; } 2>/dev/null && waiter_matches "$current" && return 1
    foreman "$SID" || return 1
    native_session || kill -0 "$CONVEYOR_FOREMAN_SESSION_PID" 2>/dev/null || return 1
  done
}
# --revive (see the top): the tries to start the watchers again, 10 at most, each after CONVEYOR_FOREMAN_REVIVE s.
if [ "$MODE" = --revive ]; then
  for n in $(seq 0 10); do
    if [ "$n" = 0 ] && [ "${2:-}" = wait ]; then
      wait_for_release || exit 0
    else
      sleep "${CONVEYOR_FOREMAN_REVIVE:-30}"
    fi
    # Check waiter.lock before the slow liveness probe (native tick): otherwise a live waiter can expire and exit
    # while the probe returns 0 for the old lease, letting this reviver see the lock free and restart after expiry.
    [ -e "$FD/waiter.lock" ] && ! flock -n "$FD/waiter.lock" true 2>/dev/null && exit 0
    if native_session; then
      foreman "$SID" && bash "$FHERE/foreman.sh" native tick "$SID" >/dev/null 2>&1 || exit 0
    else
      [[ ${CONVEYOR_FOREMAN_SESSION_PID:-} =~ ^[1-9][0-9]*$ ]] && kill -0 "$CONVEYOR_FOREMAN_SESSION_PID" 2>/dev/null && foreman "$SID" || exit 0
    fi
    [ -e "$FD/waiter.lock" ] && ! flock -n "$FD/waiter.lock" true 2>/dev/null && exit 0
    [ "$n" -lt 10 ] || break
    v=$(newest)
    log "the watchers ended while the session lives: starts them again from ${v%/conveyor/foreman/waiter.sh} (try $((n + 1)) of 10)"
    bash "$v" --check <<<"$IN" > /dev/null 2>&1
  done
  log "ended: its watchers ended while the session lived, and 10 tries ${CONVEYOR_FOREMAN_REVIVE:-30} s apart to start them again from the newest version folder kept none running"
  exit 0
fi
# --check while a waiter holds waiter.lock and its session's process lives (or waiter.pid names none) has nothing to
# do, as below: it ends here, before the walk up the processes, which only a hook that starts a waiter or takes one
# over needs. Each prompt and tool call of the session runs it, so this is the common case.
if [ "$MODE" = --check ] && [ -e "$FD/waiter.lock" ] && ! flock -n "$FD/waiter.lock" true 2>/dev/null; then
  ! native_session || exit 0
  { read -r _ _ osp _ < "$FD/waiter.pid"; } 2>/dev/null
  [[ ${osp:-} =~ ^[0-9]+$ ]] && ! kill -0 "$osp" 2>/dev/null || exit 0
  osp='' # read again below, when the lock is still held
fi
# An old watcher's first poll can erase wake keys that only the new install knows.
if [ -z "$terminal" ] && new=$(moved); then
  CONVEYOR_FOREMAN_STOP=$KEY exec bash "$VERSIONS/$new/conveyor/foreman/waiter.sh" "$MODE" <<<"$IN"
fi
session_pid
# waiter.pid (in the Foreman's folder, lib.sh FD), "<pid> <commit it runs from, - from a checkout> <session's process>
# <session>" on line one and the waiter's process start time on line two, names the live waiter. A claim by another
# session of the same Foreman stops it (common_claim.py claim), and an update keeps that commit's install. The session
# may be empty. The mark is read again once waiter.pid is written: a claim or off
# between the first check and then read the old waiter.pid, so it is this waiter that stands down.
mkdir -p "$FD" || exit 0
# --start takes waiter.lock under claim.lock (fd 9, freed by lockfree once waiter.pid names it), as a claim stops and starts the
# session's waiter under it (common_claim.py claim_): a claim beside this hook (foreman.sh start) ends before this reads
# waiter.pid, or reads the waiter.pid this writes, never one this waiter is stopping. Each way out until then frees it
# by lib.sh lockfree, which writes the free's turn first, so a claim's wait that ends as the lock changes hands goes on.
[ "$MODE" != --start ] || { exec 9>>"$FD/claim.lock" && lockturn && trap lockfree EXIT; } || exit 0
if [ "$MODE" = --held ]; then
  flock -n 7 2>/dev/null || exit 0 # the lock its starter took, on fd 7: anything else is no lock of a waiter
else
  exec 7>>"$FD/waiter.lock" || exit 0
  if ! flock -n 7; then
    { read -r old _ osp _ < "$FD/waiter.pid"; } 2>/dev/null
    if ! native_session && [[ ${osp:-} =~ ^[0-9]+$ ]] && [ "$osp" != "$CONVEYOR_FOREMAN_SESSION_PID" ] && ! kill -0 "$osp" 2>/dev/null; then
      log "the $(case $MODE in '') echo stop ;; --start) echo "session's start" ;; *) echo hook ;; esac) of the session's process $CONVEYOR_FOREMAN_SESSION_PID takes over from the waiter $old, whose session's process $osp has ended"
    else
      osp=''
      # --check: a waiter runs. --start: one runs that can wake the session.
      [ -z "$MODE" ] || { [ "$MODE" = --start ] && held "${old:-}"; } || exit 0
      # A stop takes over from any waiter of its session. One that listens until the next stop (held), or one a
      # refused stop started, cannot wake the session; nor can an earlier stop's whose hook the session no longer
      # reads, though its process runs (Claude Code's /restart, issue 594), which nothing here can tell.
      if [ -n "$MODE" ]; then log "the session's start takes over from the waiter $old, which listens until the next stop"
      elif held "${old:-}"; then log "the stop takes over from the waiter $old, which listened during the turn"
      elif [ "$AFTER" = true ]; then log "the stop that follows a refused stop takes over from the waiter $old"
      else log "the stop takes over from the waiter $old of an earlier stop, whose hook the session may no longer read"; fi
    fi
    # A waiter can take over 10 s to end on TERM (it stops its watchers, 5 s a group, or relays a wake). After
    # KILL its watchers stay in watchers.pid for the orphans step below. Another stop can win the lock, or a child
    # can still hold it. After 5 s more the hook passes and leaves the reviver to wait for the lock.
    # waiter.ending names the waiter told to end before its TERM: Pulse (hooks/units-fetch.sh) reads its watchers,
    # which it stops before it ends, as starting, not down, until this waiter writes its own waiter.pid.
    if waiter_matches "${old:-}" signal; then
      printf '%s\n' "$old" > "$FD/waiter.ending"
      kill -TERM "$old" 2>/dev/null
    fi
    if ! flock -w 10 7; then
      if waiter_matches "${old:-}" signal && kill -KILL "$old" 2>/dev/null; then
        log "the waiter $old did not stop in 10 s: killed"
      else
        log "the waiter $old had ended, and another process held waiter.lock for 10 s (a stop that took over first, or one that inherited fd 7)"
      fi
      if ! flock -w 5 7; then
        exec 7>&- # exclude this stop and its diagnostic children from the open files
        holders=''
        for p in $(p_holders "$FD/waiter.lock"); do
          birth=$(p_started "$p") && cmd=$(ps -ww -o args= -p "$p") && p_alive "$p" "$birth" || continue
          holders+=" $p $cmd"
        done
        log "waiter.lock is still held 5 s later by another process than the waiter $old; this stop passes; open by:${holders:- no process still visible}"
        reviver wait
        exit 0
      fi
    fi
  fi
fi
# stop_groups <process group>...: each group is gone before it returns (TERM, then KILL after 5 s). The process that
# leads it is signalled too: a watcher start just forked has not run its setsid yet (perl on macOS widens that gap), so
# its group does not exist, and it would make it once the stop was over and run on, the waiter's wait on it never done.
stop_groups() {
  local p alive
  [ $# -gt 0 ] || return 0
  for p in "$@"; do kill -TERM -- "-$p" "$p" 2>/dev/null; done
  for _ in $(seq 50); do
    alive=; for p in "$@"; do { kill -0 -- "-$p" || kill -0 "$p"; } 2>/dev/null && alive=1; done
    [ -n "$alive" ] || break
    sleep 0.1
  done
  for p in "$@"; do kill -KILL -- "-$p" "$p" 2>/dev/null; done
}
# watchers.pid (in the Foreman's folder): "<process group> <its start time>" of each watcher the waiter runs. A watcher
# closes fd 7, so a waiter killed with no time to stop its watchers frees the lock while they run on: the waiter that
# holds the lock next stops them. The start time is checked, so a group whose number was used again is left alone.
started() { local s; s=$(ps -o lstart= -p "$1" 2>/dev/null) && read -r s <<<"$s" && printf '%s' "$s"; }
record_waiter() {
  printf '%s %s %s %s\n%s\n' "$1" "${FROM:--}" "$CONVEYOR_FOREMAN_SESSION_PID" "$SID" "$(started "$1")" > "$FD/waiter.pid.$$" &&
    mv -f "$FD/waiter.pid.$$" "$FD/waiter.pid"
}
orphans=()
while read -r g t; do
  [[ $g =~ ^[0-9]+$ ]] && [ -n "$t" ] && [ "$(started "$g")" = "$t" ] && orphans+=("$g")
done 2>/dev/null < "$FD/watchers.pid"
[ ${#orphans[@]} -eq 0 ] || { log "stops the watchers ${orphans[*]}, which a waiter killed before it could stop them left running"; stop_groups "${orphans[@]}"; }
rm -f "$FD/watchers.pid"
# downfile <watcher left out, or empty>: watchers.down names it; with none left out the file is removed. A file that
# names it already is left as it is (a held waiter's starter wrote it: its time is since when Pulse shows it down);
# another is written whole through a temporary file, so Pulse never reads it empty in between.
downfile() {
  if [ -z "$1" ]; then rm -f "$FD/watchers.down"
  elif [ "$(cat "$FD/watchers.down" 2>/dev/null)" != "$1" ]; then
    printf '%s\n' "$1" > "$FD/watchers.down.$$" && mv -f "$FD/watchers.down.$$" "$FD/watchers.down"
  fi
}
# handoff [<watcher left out>]: starts the waiter that listens until the next stop, on this one's lock (its fd 7), in
# a process group of its own, its output nowhere (a hook's stderr open would hold the wake back), and names it in
# waiter.pid before this one ends, so a stop that comes next finds it. The signals deliver ignores are set back first:
# a shell started with one ignored cannot trap it, and a held waiter that ignores TERM is taken over only by the
# KILL 10 s after it.
handoff() {
  local p g
  (trap - TERM HUP INT; scrub_launcher_env; export CONVEYOR_FOREMAN_DOWN=${1:-}; p_execsid bash "$SELF" --held <<<"$(jq -cn --arg s "$SID" '{session_id: $s}')" > /dev/null 2>&1) & p=$!
  downfile "${1:-}"
  record_waiter "$p" || log "could not record waiter $p"
  # Its group is its own once its setsid ran; until then it is this waiter's, so this waits for that, 2 s at most.
  for _ in $(seq 20); do g=$(ps -o pgid= -p "$p" 2>/dev/null | tr -d ' '); [ "$g" = "$p" ] && break; sleep 0.1; done
  if [ "$g" = "$p" ]; then log "the waiter $p that listens until the next stop is its own process group"
  else log "the waiter $p that listens until the next stop is not its own process group: its group is ${g:-gone}"; fi
  why="$why; the waiter $p listens until the next stop"
}
if [ "$MODE" = --check ]; then
  foreman "$SID" || exit 0
  why='nothing held waiter.lock'; [ -z "${osp:-}" ] || why="the waiter of the ended process $osp held waiter.lock"
  log "a hook of the session found no waiter running${osp:+ for its process}: it starts one"
  handoff; exit 0
fi
# Listed for the prune of every project of this machine, whose own lists may not name this Foreman's folder.
FOREMEN=${VERSIONS%/*}/foremen
{ grep -qxF "$FD" "$FOREMEN" || echo "$FD" >> "$FOREMEN"; } 2>/dev/null
downfile "${CONVEYOR_FOREMAN_DOWN:-}"
record_waiter "$$" || { log "ended: could not write waiter.pid"; exit 1; }
rm -f "$FD/waiter.ending"
# lockfree closes fd 9 (lib.sh); another mode closes any fd 9 it was started with.
if [ "$MODE" = --start ]; then trap - EXIT; lockfree; else exec 9>&-; fi
foreman "$SID" || exit 0
[ ! -f "$LOG" ] || [ "$(wc -l < "$LOG")" -le 400 ] ||{ tail -n 200 "$LOG" > "$LOG.new" && mv "$LOG.new" "$LOG"; } 2>/dev/null
why='' sp='' rpid='' ACK='' RMETA='' ROUT='' RERR=''
trap 'rm -f "$ACK" "$RMETA" "$ROUT" "$RERR"; log "ended: ${why:-it stopped for no known reason}"' EXIT
# run_killable <outf> <errf> <cmd> [args...]: runs in its own group with fd 7/9 closed so onterm stops it at once
# instead of deferring TERM while a child waits on claim.lock.
run_killable() {
  local outf=$1 errf=$2 rc=0 got=''
  shift 2
  trap 'got=1' TERM HUP INT
  p_execsid "$@" >"$outf" 2>"$errf" 7>&- 9>&- &
  rpid=$!
  trap onterm TERM HUP INT
  [ -z "$got" ] || onterm
  wait "$rpid" 2>/dev/null || rc=$?
  rpid=''
  return "$rc"
}
ACK=$(mktemp "$FD/ack.XXXXXX") || { why='no temporary file could be made'; exit 0; }
# deliver: 0 when anything pending went to stderr while the session's process was alive. What it relays leaves
# pending only then: a wake relayed to an ended process, or one stderr would not take, waits for the next stop. It is
# kept as <wake>.sent-<session>.<session's process> until a later stop shows the session got it (below).
# A stderr that takes no wake has no reader: the session no longer reads this hook's output, though its process runs
# (Claude Code's /restart runs the new program in the same process; issue 594). Such a waiter can never wake the
# session, so it ends, its wake left pending: its restarter (reviver) starts a waiter that listens until the next stop,
# and the next stop delivers.
# SIGPIPE is ignored for that write, as Claude Code's hooks have it, so the waiter sees the failed write and says why.
# A blocked card a pending wake names that was retried (blocked again since or not), landed or shut since it was put
# is taken out of it first (lib.sh pending_fresh): a retry run in the turn would otherwise come back as a blocked wake
# at its stop, with its old reason. That check counts each wake it removed whole in PENDING_DROPPED, one a watcher put
# while it ran too: the loop below tells by it a watcher that put a wake the check took out (at that exit, or at a poll
# while the watcher ran on) from one that exited 0 with nothing put. Last an idle line whose project is busy now is taken
# out (idle-fresh.sh: a `control release` since), counted the same: last, so that no slower read (health's) comes
# between its read and the relay. It holds back for the next stop each idle line but the one of the record it read
# last, and one whose snapshot it cannot show current. It prints the wakes it listed before its reads: a wake with an
# idle line that it did not list (put since, or no list as it did not run) waits for the next deliver, which checks it.
deliver() {
  local has_wake='' f
  for f in "$PENDING"/*.wake "$PENDING"/*.later; do [ -f "$f" ] && { has_wake=1; break; }; done
  [ -n "$has_wake" ] || return 1
  : > "$ACK"
  live
  local fhere=$FHERE new_c rules_upd='' rules_rc=0 out
  # k: the stop sent-stop names, the turn the wake opens follows it: this stop's KEY, or for another hook (the
  # session's start) the transcript's last reply now, empty before the session's first one.
  local k=$KEY; [ -n "$k" ] || k=$(exec 7>&-; stop_key "$TPATH")
  RMETA='' ROUT='' RERR=''
  if [ -z "$terminal" ] && [ -n "$SID" ]; then
    if new_c=$(exec 7>&-; moved); then fhere=$VERSIONS/$new_c/conveyor/foreman; fi
    if [ -f "$fhere/foreman.sh" ]; then
      ROUT=$(mktemp "$FD/rules.out.XXXXXX") || ROUT=''
      RERR=$(mktemp "$FD/rules.err.XXXXXX") || RERR=''
      RMETA=$(mktemp "$FD/owner-rules.pending.XXXXXX") || RMETA=''
      if [ -n "$ROUT" ] && [ -n "$RERR" ] && [ -n "$RMETA" ]; then
        # Defer digest commit until stderr accepts the wake and the next Stop or prompt confirms it was not refused.
        run_killable "$ROUT" "$RERR" env CONVEYOR_FOREMAN_DIR="$FD" bash "$fhere/foreman.sh" \
          rules-update "$SID" --defer "${RMETA##*/}" --stop "$k" --wait || rules_rc=$?
        rules_upd=$(<"$ROUT")
        if [ "$rules_rc" -ne 0 ]; then
          local rmsg; rmsg=$(tr '\n' ' ' < "$RERR")
          log "could not check owner rules update (exit $rules_rc): $rmsg"
          [ -n "$rules_upd" ] || rules_upd="# WARNING: could not check owner rules update (exit $rules_rc): ${rmsg:-unknown error}"
          rm -f "$RMETA"; RMETA=''
        fi
      else
        log "could not check owner rules update: no temporary file could be made"
        rules_upd="# WARNING: could not check owner rules update: no temporary file could be made"
        rm -f "$RMETA"; RMETA=''
      fi
      rm -f "$ROUT" "$RERR"; ROUT='' RERR=''
    fi
  fi
  # Check wake freshness after waiting on claim.lock so a control release or card retry during the wait is seen.
  pending_check
  local text; text=$(exec 7>&-; pending_run "$ACK" "$CHECKED") || { [ -z "$RMETA" ] || { rm -f "$RMETA"; RMETA=''; }; return 1; }
  out=$text
  [ -z "$rules_upd" ] || out+=$'\n\n'"$rules_upd"
  trap '' TERM HUP INT PIPE
  printf '%s\n' "$out" >&2 || { [ -z "$RMETA" ] || { rm -f "$RMETA"; RMETA=''; }; why="its hook's stderr takes no wake (the session no longer reads it); the wake waits in pending, and the waiter its restarter starts relays it at the next stop"; stop_all; reviver; exit 0; }
  trap - PIPE
  live
  printf '%s\n' "$text" > "$FD/last-wake.txt"
  printf '%s\n' "$k" > "$FD/sent-stop"
  while IFS= read -r f; do mv -f "$f" "$f.sent-$SID.$CONVEYOR_FOREMAN_SESSION_PID"; done < "$ACK"
  if [ -n "$RMETA" ]; then
    if [ -s "$RMETA" ]; then mv -f "$RMETA" "$FD/owner-rules.sent-$SID.$CONVEYOR_FOREMAN_SESSION_PID"; else rm -f "$RMETA"; fi
    RMETA=''
  fi
  # Claude resumes on exit 2. The other CLIs can still refuse the relay's prompt.
  if [ -z "${CONVEYOR_INTERACTIVE_CLI:-}" ] && [ -n "${TMUX:-}" ] && [ -n "${TMUX_PANE:-}" ]; then
    timeout -k 1 2 bash "$FHERE/../../hooks/term-state.sh" claude UserPromptSubmit <<<"$IN" >/dev/null 2>&1 7>&- || true
  fi
  why='it delivered a wake'
}
declare -A CMD=() PID=() TRIES=() RETRY=()
# stop_all: every watcher's process group is gone before it returns (TERM, then KILL after 5 s), so the waiter frees
# waiter.lock, which a claim waits on, only once no watcher of its runs: two Foremen never run the same watchers.
stop_all() {
  stop_groups "${PID[@]}" ${rpid:+"$rpid"}
  [ -z "${rpid:-}" ] || { wait "$rpid" 2>/dev/null; rpid=''; }
  wait "${PID[@]}" 2>/dev/null; rm -f "$ACK" "$RMETA" "$ROUT" "$RERR" "$FD/watchers.pid"
}
# Interactive Antigravity's lease survives a worker restart.
# Otherwise the waiter stops its watchers and exits, freeing the lock without relaying a wake.
# fnclash: allow live: waiter.sh is the Foreman's hook script, run as its own process, never sourced beside views.sh's live()
live() {
  if [ -z "$terminal" ] && [ "$MODE" = --held ] && native_session; then
    foreman "$SID" && delivery=$(bash "$FHERE/foreman.sh" native tick "$SID" 7>&-) && return 0
    why="the Foreman lease ended"
  elif kill -0 "$CONVEYOR_FOREMAN_SESSION_PID" 2>/dev/null; then
    return 0
  else
    why="the session's process $CONVEYOR_FOREMAN_SESSION_PID has ended"
  fi
  stop_all
  exit 0
}
onterm() {
  kill "${sp:-}" 2>/dev/null; why="it was stopped (a claim, a stop that took over, or the end of its hook)"; stop_all; reviver; exit 0
}
trap onterm TERM HUP INT
# The wakes relayed before (<wake>.sent-<session>.<session's process>, deliver, at the stop sent-stop names): a stop of
# another session, or of the same session in another process whose transcript shows no turn the wake opened (the
# process they were relayed to ended before it read them, between deliver and exit 2, and the session was resumed:
# lib.sh wake_opened), or one that follows a refused stop when stop.sh refused the stop they were relayed at, puts them
# back in pending, so it relays them again; any other stop of their session drops them, as they reached it (a turn the
# wake opened in a process that was then closed, and resumed, too).
if [ -z "$MODE" ] && [ -n "$AFTER" ]; then
  lost=false opened=''
  { read -r sent < "$FD/sent-stop"; } 2>/dev/null || sent=''
  if [ "$AFTER" = true ]; then
    # refused-stops: the stops a hook refused (stop.sh: pylib/foreman/common.py refused_put), one stop_key a line.
    [ -z "$sent" ] || ! grep -qxF -- "$sent" "$FD/refused-stops" 2>/dev/null || lost=true
  fi
  sent_drop() { # <to>: 0 when the wake or owner-rules update sent to <to> reached the session
    if [ "$lost" = false ] && [ "$1" = "$SID.$CONVEYOR_FOREMAN_SESSION_PID" ]; then return 0
    elif [ "$lost" = false ] && [ -n "$SID" ] && [[ $1 == "$SID".* ]]; then
      [ -n "$opened" ] || { opened=false; wake_opened "$TPATH" "$sent" "$(head -n 1 "$FD/last-wake.txt" 2>/dev/null)" 7>&- && opened=true; }
      [ "$opened" = false ] || return 0
    fi
    return 1
  }
  declare -A dropped_wakes=()
  for f in "$PENDING"/*.wake.sent-*; do
    [ -f "$f" ] || continue
    if sent_drop "${f##*.sent-}"; then dropped_wakes["${f##*/}"]=1; rm -f "$f"; else mv -f "$f" "${f%.sent-*}"; fi
  done
  for f in "$FD"/owner-rules.sent-* "$FD"/owner-rules.confirmed-*; do
    [ -f "$f" ] || continue
    case ${f##*/} in
      owner-rules.sent-*)
        if ! sent_drop "${f##*.sent-}"; then rm -f "$f"; continue; fi
        if [ "$(jq -r '.legacy // false' "$f" 2>/dev/null)" = true ]; then
          lw='' lhit=''
          while IFS= read -r lw; do
            [ -z "${dropped_wakes["$lw.sent-${f##*.sent-}"]:-}" ] || { lhit=1; break; }
          done < <(jq -r '.wakes[]? | strings' "$f" 2>/dev/null)
          [ -n "$lhit" ] || { rm -f "$f"; continue; }
        fi ;;
    esac
    if [ -f "$FHERE/foreman.sh" ]; then
      RERR=$(mktemp "$FD/rules.err.XXXXXX") || RERR=''
      if run_killable /dev/null "${RERR:-/dev/null}" env CONVEYOR_FOREMAN_DIR="$FD" bash "$FHERE/foreman.sh" rules-update --commit "${f##*/}" --wait; then
        rm -f "$f"
      else
        log "could not commit owner rules digest (${f##*/}): $([ -n "$RERR" ] && tr '\n' ' ' < "$RERR" 2>/dev/null)"
        case ${f##*/} in
          owner-rules.sent-*) mv -f "$f" "$FD/owner-rules.confirmed-${f##*.sent-}" 2>/dev/null || : ;;
        esac
      fi
      [ -z "$RERR" ] || { rm -f "$RERR"; RERR=''; }
    fi
  done
fi
notify_pending() {
  [ "${CONVEYOR_NO_NOTIFY:-}" != 1 ] || return 0
  local f oldest='' batch='' count=0 noun=wakes stamp
  for f in "$PENDING"/*.wake; do
    [ -f "$f" ] || continue
    batch+=${f##*/}$'\n'
    (( ++count ))
    [[ -z $oldest || $f -ot $oldest ]] && oldest=$f
  done
  (( count )) || return 0
  batch=${batch%$'\n'}
  if [ -f "$FD/notify.batch" ] && [ "$(< "$FD/notify.batch")" = "$batch" ]; then return 0; fi
  if [ "$delivery" = armed ]; then
    stamp=$(p_stat "$oldest") || return 1
    (( EPOCHSECONDS - ${stamp##* } >= 60 )) || return 0
  fi
  printf '%s\n' "$batch" > "$FD/notify.batch.$$" && mv -f "$FD/notify.batch.$$" "$FD/notify.batch" || return 1
  (( count != 1 )) || noun=wake
  p_notify Conveyor "Foreman needs attention: $count $noun waiting" 7>&-
}

# The terminal keeps the held waiter's watchers across turns and reads pending itself.
[ -z "$terminal" ] || MODE=--held
[ "$MODE" = --held ] || ! deliver || { rm -f "$ACK"; handoff; exit 2; }
# down <name>: 0 when the waiter that started this one left that watcher out (CONVEYOR_FOREMAN_DOWN).
down() { [ -n "${CONVEYOR_FOREMAN_DOWN:-}" ] && [ "$1" = "$CONVEYOR_FOREMAN_DOWN" ]; }
if [ -n "${CONVEYOR_FOREMAN_WATCHERS:-}" ]; then
  while IFS= read -r c; do [ -z "$c" ] || down "$c" || CMD[$c]=$c; done <<<"$CONVEYOR_FOREMAN_WATCHERS"
else
  for w in $(watchers "${terminal:+terminal}"); do
    w=watch-$w.sh
    down "$w" || CMD[$w]="bash $(printf %q "$FHERE/$w")"
  done
fi
start() { # <name>: in its own process group, so stopping it stops its sleep too; without the lock
  # A TERM between the fork and `PID[$1]=$!` would find no pid to stop, and stop_all's wait would wait for that
  # watcher, which runs until stopped, holding waiter.lock: it is noted then, and acted on once PID names the watcher.
  local w got=''
  local -a cmd=(bash -c "${CMD[$1]}")
  # The retry timer takes the watcher's slot so other watchers keep running.
  [ -z "${RETRY[$1]:-}" ] || cmd=(sleep "$look")
  trap 'got=1' TERM HUP INT
  p_execsid "${cmd[@]}" > /dev/null 2>&1 7>&- & PID[$1]=$!
  trap onterm TERM HUP INT
  [ -z "$got" ] || onterm
  for w in "${!PID[@]}"; do printf '%s %s\n' "${PID[$w]}" "$(started "${PID[$w]}")"; done > "$FD/watchers.pid"
}
export CONVEYOR_FOREMAN_WAITER=$$
for w in "${!CMD[@]}"; do start "$w"; done
# Written once its watchers run, as it is the one line that ends an outage in the Foreman's status (down_since): a
# waiter that ends before this point started no watcher.
log "started from ${FROM:-a checkout}$(case $MODE in --held) [ -n "$terminal" ] || echo ', listening until the next stop' ;; --start) echo ", at the session's start" ;; esac)"
renew=${CONVEYOR_FOREMAN_RENEW:-82800} look=${CONVEYOR_FOREMAN_LOOK:-60} pause=${CONVEYOR_FOREMAN_PAUSE:-5}
pitfalls_period=${CONVEYOR_FOREMAN_PITFALLS:-604800} pitfalls_cool=${CONVEYOR_FOREMAN_PITFALLS_COOLDOWN:-86400}
now_epoch() { [[ ${CONVEYOR_NOW:-} =~ ^[0-9]+$ ]] && printf '%s\n' "$CONVEYOR_NOW" || date +%s; }
# pitfalls_due <now>: 0 when a non-terminal Foreman's weekly pitfalls check is due even while active (each stop resets
# the 23 h renew timer): state.md has an open pitfalls item older than 7 days (by America/New_York date, matching
# context.state_old(), context.pitfalls_due() and procedures.md: an item 7 days old is not older than 7 days), or has
# none and $FD/pitfalls.at is >= pitfalls_period old; never within pitfalls_cool of the last reminder. Initializes
# $FD/pitfalls.at when absent and no overdue item exists, so fresh sessions do not wake immediately.
pitfalls_due() {
  local now=$1 pf=$FD/pitfalls.at st=$FD/state.md last='' line d today cut newest=''
  [ ! -f "$pf" ] || { read -r last < "$pf"; } 2>/dev/null
  [[ $last =~ ^[0-9]+$ ]] || last=''
  if [ -n "$last" ] && [ $((now - last)) -lt "$pitfalls_cool" ]; then return 1; fi
  if [ -f "$st" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
      [[ ! $line =~ [[:space:]]-\ DONE[[:space:]]*$ ]] || continue
      [[ $line =~ ^-\ ([0-9]{4}-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01]))[[:space:]]+pitfalls: ]] || continue
      d=${BASH_REMATCH[1]}
      [ -n "$newest" ] && [[ $d < $newest ]] || newest=$d
    done < "$st"
  fi
  if [ -n "$newest" ]; then
    today=$(TZ=America/New_York p_date "@$now" +%Y-%m-%d 2>/dev/null) \
      && cut=$(TZ=UTC p_date "$today - 7 days" +%Y-%m-%d 2>/dev/null) || return 1
    [[ $newest < $cut ]]
  elif [ -n "$last" ]; then
    [ $((now - last)) -ge "$pitfalls_period" ]
  else
    printf '%s\n' "$now" > "$pf.$$" && mv -f "$pf.$$" "$pf" 2>/dev/null || :
    return 1
  fi
}
# The renew time, an epoch: a waiter that took a moved one's place (below) keeps that one's, as the hook it runs in
# is the same, ended at the same timeout. A held waiter runs in no hook, so it has none.
end=${CONVEYOR_FOREMAN_END:-$(( $(now_epoch) + renew ))}
terminal_ready() {
  local f
  if (( SECONDS >= pitfalls_at )); then
    printf 'pitfalls\n' || onterm
    pitfalls_at=$((SECONDS + 86400))
  fi
  # The terminal writes nothing. A readable pipe means its end closed, even with no wake to send.
  if read -r -t 0; then onterm; fi
  if [ -n "$notified" ]; then
    [ -f "$seen" ] || return
    checked=()
    while IFS= read -r f; do checked[$f]=1; done < "$seen"
    rm -f "$seen" || onterm
    notified=''
  fi
  for f in "$PENDING"/*.wake; do
    [ -f "$f" ] && [ -z "${checked[${f##*/}]:-}" ] || continue
    printf 'ready\n' || onterm
    notified=1
    break
  done
}
if [ -n "$terminal" ]; then
  declare -A checked=()
  seen="$FD/terminal-seen"
  pitfalls_at=$((SECONDS + 86400))
  notified=''
  rm -f "$seen" || onterm
  trap onterm PIPE
  printf 'listening\n' || onterm
fi
# The install moved: the watchers stop, and the waiter of the new install takes this one's place (its exec 7>>
# closes this waiter.lock, so its flock takes it; a held one keeps its fd 7), with this one's renew time.
maybe_move() {
  local new
  new=$(moved "$terminal") || return 1
  if [ -n "$terminal" ]; then
    # Keep this install pinned until the terminal saves the active call and closes its pipe.
    printf 'reload %s\n' "$new" || onterm
    read -r _ || :
    why="moves to the install $new"
    stop_all
    exit 0
  fi
  stop_all; log "moves to the install $new"; trap - EXIT; reviver
  CONVEYOR_FOREMAN_END=$end CONVEYOR_FOREMAN_STOP=$KEY exec bash "$VERSIONS/$new/conveyor/foreman/waiter.sh" $MODE \
    <<<"$(jq -cn --arg s "$SID" --arg t "$TPATH" --arg a "$AFTER" \
      '{session_id: $s} + (if $t == "" then {} else {transcript_path: $t} end) + (if $a == "" then {} else {stop_hook_active: ($a == "true")} end)')"
}
delivery=missing
while :; do
  now=$(now_epoch)
  left=$(( end - now ))
  live
  [ -z "$terminal" ] || terminal_ready
  if [ -z "$terminal" ] && pitfalls_due "$now"; then
    if echo 'Pitfalls: weekly pitfalls check is due. When your state has no pitfalls item or one over 7 days old, run foreman.sh procedures "Findings that repeat" and follow it; else no action needed. Reply: Idle' | pending_put; then
      printf '%s\n' "$now" > "$FD/pitfalls.at.$$" && mv -f "$FD/pitfalls.at.$$" "$FD/pitfalls.at" 2>/dev/null || :
      if [ "$MODE" != --held ]; then
        maybe_move || :
        if deliver; then why="$why (weekly pitfalls)"; stop_all; handoff; exit 2; fi
      fi
    fi
  fi
  if [ "$MODE" = --held ]; then
    # Check on quiet ticks too. No watcher exits when an acknowledgment is late.
    if [ -z "$terminal" ] && [ -n "$delivery" ]; then
      notify_pending || log "could not check or save the desktop notification batch"
    fi
    left=$look
  elif [ "$left" -le 0 ]; then
    echo "Renew: $((renew / 3600)) hours with nothing to report. When your state has no pitfalls item or one over 7 days old, run foreman.sh procedures \"Findings that repeat\" and follow it; else no action needed. Reply: Idle" | pending_put
    maybe_move || :
    deliver; why="$why (the renew)"; stop_all; handoff; exit 2
  fi
  sleep "$(( left < look ? left : look ))" 7>&- & sp=$!
  ended=''; wait -n -p ended "${PID[@]}" "$sp"; st=$?; kill "$sp" 2>/dev/null
  # Move to a newer install before delivering so the new waiter sends the wake with its own owner rules and logic.
  maybe_move || :
  [ "$MODE" = --held ] || ! deliver || { stop_all; handoff; exit 2; }
  # The install it runs from is gone, with no other to move to: its watchers cannot be started again from it, so it
  # never runs on with one missing. One wake, then it ends; no handoff, as its own waiter.sh is gone too.
  if [ -n "$FROM" ] && [ ! -f "$SELF" ]; then
    echo "WATCHER DOWN: the Conveyor install $VERSIONS/$FROM the Foreman's waiter ran from is gone, and the project's commit is not installed; the watchers stopped. The next hook of this session starts them again; if no wake comes after it, run /conveyor-belt:setup in $CONVEYOR_MAIN" | pending_put
    log "its install $FROM is gone"
    if [ "$MODE" != --held ] && deliver; then why="$why (its install $FROM is gone)"; stop_all; exit 2; fi
    why="its install $FROM is gone; the wake waits in pending for the next stop"; stop_all; reviver; exit 0
  fi
  for w in "${!PID[@]}"; do
    # The watcher `wait -n` named, and each other one whose process is gone: one that exited while this loop did not
    # wait (in the pause before a restart, 5 s, below) a bash before 5.3 takes off its job table as the next job starts, so
    # `wait -n` never names it; `wait` on its pid gives its kept status (lib/session.sh run()).
    if [ "${PID[$w]}" = "${ended:-}" ]; then ws=$st
    elif ! kill -0 "${PID[$w]}" 2>/dev/null; then wait "${PID[$w]}" 2>/dev/null; ws=$?
    else continue; fi
    if [ -n "${RETRY[$w]:-}" ]; then
      unset 'RETRY[$w]'
      downfile "$(printf '%s\n' "${!RETRY[@]}")"
      start "$w"
      continue
    fi
    # A held waiter's watcher that put a wake is started again: the wake waits in pending for delivery. It is
    # told by its own exit (0: a watcher exits 0 once it put a wake), not by the count of pending wakes, which another
    # watcher's wake or one put before the start makes grow (R210). So is the watcher of a stop's waiter that exited 0
    # while a wake the freshness check took out is not yet set against an exit (PENDING_DROPPED): it put a wake, and did
    # not die. Unless an earlier poll's deliver already dropped a wake put while the watcher ran on (counted in
    # PENDING_DROPPED), its wake is in pending once its exit is read, though the poll above may have listed pending
    # before the put: a second delivery here relays it, or its freshness check takes it out and counts it.
    if [ "$ws" = 0 ] && [ "$MODE" = --held ]; then
      sleep "$pause" 7>&-
      start "$w"
      continue
    fi
    if [ "$ws" = 0 ]; then maybe_move || :; ! deliver || { stop_all; handoff; exit 2; }; fi
    if [ "$ws" = 0 ] && [ "$PENDING_DROPPED" -gt 0 ]; then PENDING_DROPPED=$((PENDING_DROPPED - 1)); sleep "$pause" 7>&-; start "$w"; continue; fi
    now=$(date +%s); kept=()
    for t in ${TRIES[$w]:-}; do [ $((now - t)) -ge 3600 ] || kept+=("$t"); done
    if [ ${#kept[@]} -ge 3 ]; then
      if [ -n "$terminal" ]; then
        echo "WATCHER DOWN: $w exited with nothing to report 4 times in an hour. The waiter tries again in $look seconds." | pending_put
        unset 'TRIES[$w]'
        RETRY[$w]=1
        echo "$w" >> "$FD/watchers.down"
        start "$w"
        continue
      fi
      echo "WATCHER DOWN: $w exited with nothing to report 4 times in an hour; it is not started again until the next stop" | pending_put
      if [ "$MODE" = --held ]; then unset 'PID[$w]'; echo "$w" >> "$FD/watchers.down"; log "$w is down until the next stop"; continue; fi
      maybe_move || :
      deliver; why="$why (WATCHER DOWN: $w)"; stop_all; handoff "$w"; exit 2
    fi
    TRIES[$w]="${kept[*]} $now"
    sleep "$pause" 7>&-
    start "$w"
  done
done

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The idle wake that a stop relays (waiter.sh deliver, idle-fresh.sh).
# Bug caught: during a Foreman turn the held waiter leaves alpha's idle wake (reidle, watch_conveyor.py) in pending.
# A `control release` of alpha's only held issue then makes it ready to pick, but the next stop relayed the wake as it
# was put, so the Foreman was told that alpha was idle when it was not. Each case runs a real stop of waiter.sh and
# checks the text it relays: the relay is what the Foreman reads, and a check of the pending files cannot show it.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
B=$(mktemp -d); trap 'rm -rf "$B"' EXIT
unset CONVEYOR_FOREMAN_ASK CONVEYOR_FOREMAN_LAUNCH CONVEYOR_MAIN CLAUDE_PROJECT_DIR CONVEYOR_FOREMAN_DOWN CONVEYOR_FOREMAN_END CONVEYOR_FOREMAN_STOP CONVEYOR_FOREMAN_WATCHERS
fail() { echo "FAIL [$CASE]: $*" >&2; exit 1; }
# The idle line's text, as the watcher writes it, read from its one copy (idle.py IDLETEXT) and not by `idle-fresh.sh
# --text`, the read the waiter makes at its start for pending_run: a --text that gave other text would then fail the relays below.
IT=$(PYTHONPATH="$SRC/.." python3 -S -c 'from pylib.foreman.idle import IDLETEXT; print(IDLETEXT)') && [ -n "$IT" ] || exit 1
# The stand-in for `conveyor.sh snapshot [--fresh]`: it prints $SNAPD/<repo> (with --fresh, $SNAPD/<repo>.fresh), exit
# 3 when there is none; then it runs $SNAPD/<repo>.then, if there is one: what happens while that record is read.
export CONVEYOR_FOREMAN_ASK='s=$SNAPD/$CONVEYOR_REPO; case $CONVEYOR_CMD in snapshot) ;; "snapshot --fresh") s=$s.fresh ;; *) exit 3 ;; esac
  [ -e "$s" ] || exit 3; cat "$s"; [ ! -e "$SNAPD/$CONVEYOR_REPO.then" ] || . "$SNAPD/$CONVEYOR_REPO.then"'
IDLESNAP='{"belt": [], "queue": {"next": []}, "controlNewer": false, "recordsNewer": false}'
NEXTSNAP='{"belt": [], "queue": {"next": [{"issue": 5}]}, "controlNewer": false, "recordsNewer": false}' # alpha's after the release of its only held issue: #5 to pick
KEPTSNAP='{"belt": [], "queue": {"next": []}, "controlNewer": true, "recordsNewer": false}' # a kept snapshot built before the control record's change
# fixture <case>: a Foreman of its own in $B/<case>, with a host file of the records alpha and beta, a stand-in for
# the session's process ($SP), a pending folder and the snapshots' folder.
fixture() {
  CASE=$1 T=$B/$1
  export XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data HOME=$T/home CONVEYOR_FOREMAN=1 CONVEYOR_FOREMAN_DIR=$T/fd CONVEYOR_FOREMAN_LOOK=1 SNAPD=$T/snap
  FD=$CONVEYOR_FOREMAN_DIR
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$FD/pending" "$T/alpha" "$T/beta" "$SNAPD" || exit 1
  jq -n --arg t "$T" '{records: [{repo: "alpha", main: "\($t)/alpha"}, {repo: "beta", main: "\($t)/beta"}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  sleep 600 & SP=$! # sleep: the stand-in for the session's process, ended with the case
  export CONVEYOR_FOREMAN_SESSION_PID=$SP
  trap 'kill $SP 2>/dev/null' EXIT
}
# snap <repo> <kept> [<fresh>]: the record's snapshot as read, and as read with --fresh (none when not given).
snap() { printf '%s\n' "$2" > "$SNAPD/$1"; rm -f "$SNAPD/$1.fresh"; [ $# -lt 3 ] || printf '%s\n' "$3" > "$SNAPD/$1.fresh"; }
# stop: a stop, the Stop hook to its end, with a watcher that puts nothing; what it relays goes to $T/wake.
stop() { echo '{}' | CONVEYOR_FOREMAN_WATCHERS='exec sleep 600' bash "$SRC/waiter.sh" 2> "$T/wake" > /dev/null; } # sleep: the stand-in watcher, which puts nothing and is stopped by the stop's end
alphawake() { printf '%s\n' "Conveyor: alpha: idle" "alpha: $IT" > "$FD/pending/20261130T100000Z-1-a.wake"; }

# The proof input: alpha's early idle wake, put alone by reidle, waits in pending; alpha's only held issue is
# released before the stop. The wake is not relayed; another wake pending then is, as it was put.
t_released() {
fixture released
alphawake; printf '%s\n' 'Alert: disk low' > "$FD/pending/20261130T100100Z-1-b.wake"
snap alpha "$NEXTSNAP"; snap beta "$IDLESNAP"; stop; rc=$?
[ "$rc" = 2 ] && [ "$(cat "$T/wake")" = 'Alert: disk low' ] \
  || fail "for alpha's idle wake pending and alpha's snapshot with #5 to pick (a control release), the stop relayed (exit $rc): $(cat "$T/wake")"
}

# The release comes while the wake waits, and the stop reads the kept snapshot, built before it: its queue is still
# empty, but controlNewer says the control record changed since. Bug caught: that kept queue read as idle, so the stop
# relayed the stale wake; it is read again with --fresh, which holds #5.
t_kept() {
fixture kept
alphawake; printf '%s\n' 'Alert: disk low' > "$FD/pending/20261130T100100Z-1-b.wake"
snap alpha "$KEPTSNAP" "$NEXTSNAP"; stop; rc=$?
[ "$rc" = 2 ] && [ "$(cat "$T/wake")" = 'Alert: disk low' ] \
  || fail "for alpha's idle wake pending, alpha's kept snapshot idle with controlNewer and its fresh one with #5 to pick, the stop relayed (exit $rc): $(cat "$T/wake")"
}

# A `control cap` changes the control record and frees no issue: the kept snapshot says controlNewer, and the fresh one
# is idle. Bug caught: a check that took the line out for controlNewer alone lost the wake for good, as the watcher had
# marked its key reported when it put it. The wake is relayed as it was put.
t_cap() {
fixture cap
alphawake
snap alpha "$KEPTSNAP" "$IDLESNAP"; stop; rc=$?
[ "$rc" = 2 ] && [ "$(cat "$T/wake")" = $'Conveyor: alpha: idle\nalpha: '"$IT" ] \
  || fail "for alpha's idle wake pending, alpha's kept snapshot idle with controlNewer and its fresh one idle (a control cap), the stop relayed (exit $rc): $(cat "$T/wake")"
}

# Both idle wakes wait; alpha is read idle, and alpha's only held issue is released while beta is read (beta's .then
# writes alpha's snapshot with #5 to pick at beta's read number $RELEASEAT of the stop). Bug caught (F1): a stop with
# beta's read between alpha's last read and the relay relayed alpha's wake. The release comes at beta's first, second
# and third read in turn, so it also comes after alpha's last read in a check that reads each idle record again (a
# release at beta's first read only, seen by such a second read of alpha, let that check pass). Only the line of the
# record read last goes; alpha's is held back. The next stop reads the snapshot left, and leaves alpha's line out
# when it holds #5.
t_during() {
fixture during
local n w fired=0
export RELEASEAT
printf '%s\n' "$NEXTSNAP" > "$SNAPD/alpha.released"
printf '%s\n' 'r=$(($(cat "$SNAPD/beta.reads" 2>/dev/null || echo 0) + 1)); echo "$r" > "$SNAPD/beta.reads"' \
  '[ "$r" != "$RELEASEAT" ] || cat "$SNAPD/alpha.released" > "$SNAPD/alpha"' > "$SNAPD/beta.then"
for n in 1 2 3; do
  RELEASEAT=$n
  rm -f "$FD"/pending/* "$SNAPD/beta.reads"
  alphawake; printf '%s\n' "Conveyor: beta: idle" "beta: $IT" > "$FD/pending/20261130T100100Z-1-b.wake"
  snap alpha "$IDLESNAP"; snap beta "$IDLESNAP"
  stop; rc=$?
  [ "$rc" = 2 ] && [ "$(cat "$T/wake")" = $'Conveyor: beta: idle\nbeta: '"$IT" ] \
    || fail "for alpha's and beta's idle wakes pending, alpha read idle and released at beta's read $RELEASEAT, the stop relayed (exit $rc): $(cat "$T/wake"); alpha's snapshot: $(cat "$SNAPD/alpha")"
  [ "$(jq -c '.queue.next' "$SNAPD/alpha")" = '[{"issue":5}]' ] || continue
  fired=1 RELEASEAT=0
  printf '%s\n' 'Alert: disk low' > "$FD/pending/20261130T110000Z-1-c.wake"
  stop; rc=$?
  w=$(cat "$T/wake")
  [ "$rc" = 2 ] && [ "$w" = 'Alert: disk low' ] \
    || fail "for alpha's idle line held back at the stop before, released at beta's read $n, and alpha's snapshot now with #5 to pick, the next stop relayed (exit $rc): $w"
done
[ "$fired" = 1 ] || fail "no stop read beta, so alpha's release never came: beta's reads $(cat "$SNAPD/beta.reads" 2>/dev/null)"
}

# Alpha's idle wake waits; while the stop reads alpha, the watcher puts beta's idle wake, and beta's only held issue is
# released before that read returns (alpha's .then writes both); a disk alert is put then too. Alpha's read is the
# last one, so after it no read comes before the relay. Bug caught: the stop listed the wakes before it read alpha,
# so it never read beta, and the relay (pending_run lists the wakes again) relayed beta's stale line. A wake with an
# idle line put after the list is not relayed and stays pending as it was put (a wake removed would never wake again:
# the watcher marked its key reported); a wake with no idle line, the alert, is relayed at once. The next stop reads
# beta busy and leaves it out.
t_arrived() {
fixture arrived
local b="$FD/pending/20261130T100100Z-1-b.wake"
alphawake; snap alpha "$IDLESNAP"; snap beta "$IDLESNAP"
printf '%s\n' "printf '%s\\n' 'Conveyor: beta: idle' 'beta: $IT' > \"\$CONVEYOR_FOREMAN_DIR/pending/20261130T100100Z-1-b.wake\"" \
  "printf '%s\\n' 'Alert: disk low' > \"\$CONVEYOR_FOREMAN_DIR/pending/20261130T100200Z-1-c.wake\"" \
  "printf '%s\\n' '$NEXTSNAP' > \"\$SNAPD/beta\"" > "$SNAPD/alpha.then"
stop; rc=$?
[ "$rc" = 2 ] && [ "$(cat "$T/wake")" = $'Conveyor: alpha: idle\nalpha: '"$IT"$'\nAlert: disk low' ] \
  || fail "for alpha's idle wake pending, beta's idle wake and a disk alert put and beta released while alpha was read, the stop relayed (exit $rc): $(cat "$T/wake")"
[ "$(cat "$b" 2>/dev/null)" = $'Conveyor: beta: idle\nbeta: '"$IT" ] \
  || fail "for beta's idle wake put while alpha was read, the stop did not leave it pending as put: $(cat "$b" 2>&1)"
rm -f "$SNAPD/alpha.then"
printf '%s\n' 'Alert: disk low' > "$FD/pending/20261130T110000Z-1-c.wake"
stop; rc=$?
[ "$rc" = 2 ] && [ "$(cat "$T/wake")" = 'Alert: disk low' ] \
  || fail "for beta's idle line held back at the stop before and beta's snapshot now with #5 to pick, the next stop relayed (exit $rc): $(cat "$T/wake")"
}

# Both idle wakes wait and both projects stay idle. Bug caught: a line held back was lost, as the watcher marked its
# key reported when it put it. The first stop relays beta's line, read last; the next stop relays alpha's.
t_both() {
fixture both
alphawake; printf '%s\n' "Conveyor: beta: idle" "beta: $IT" > "$FD/pending/20261130T100100Z-1-b.wake"
snap alpha "$IDLESNAP"; snap beta "$IDLESNAP"; stop; rc=$?
[ "$rc" = 2 ] && [ "$(cat "$T/wake")" = $'Conveyor: beta: idle\nbeta: '"$IT" ] \
  || fail "for alpha's and beta's idle wakes pending and both snapshots idle, the first stop relayed (exit $rc): $(cat "$T/wake")"
stop; rc=$?
[ "$rc" = 2 ] && [ "$(cat "$T/wake")" = $'Conveyor: alpha: idle\nalpha: '"$IT" ] \
  || fail "for alpha's idle line held back at the stop before and alpha still idle, the next stop relayed (exit $rc): $(cat "$T/wake")"
}

# F2: the release comes while the wake waits, the kept snapshot says controlNewer, and the fresh read fails (here it
# exits 3, as ask does past its limit while the rebuild runs). Bug caught: the stop relayed the idle line it knew came
# from a stale snapshot. The line is held back; at the next stop the rebuild is done and shows alpha idle (a `control
# cap`, which frees no issue), and the line goes then.
t_slow() {
fixture slow
alphawake; printf '%s\n' 'Alert: disk low' > "$FD/pending/20261130T100100Z-1-b.wake"
snap alpha "$KEPTSNAP"; stop; rc=$?
[ "$rc" = 2 ] && [ "$(cat "$T/wake")" = 'Alert: disk low' ] \
  || fail "for alpha's idle wake pending, alpha's kept snapshot idle with controlNewer and its fresh read failed, the stop relayed (exit $rc): $(cat "$T/wake")"
snap alpha "$IDLESNAP"; stop; rc=$?
[ "$rc" = 2 ] && [ "$(cat "$T/wake")" = $'Conveyor: alpha: idle\nalpha: '"$IT" ] \
  || fail "for alpha's idle line held back at the stop before and alpha's snapshot now idle, the next stop relayed (exit $rc): $(cat "$T/wake")"
}

# The line held back as stale (as in t_slow), and at the next stop alpha's record does not read at all (the host is
# unreachable: the stand-in exits 3). Bug caught: the line, put back in pending, was kept as an unread record's line
# is, and the stop relayed alpha idle with no read that showed it. It stays held back, and goes when a read shows idle.
t_heldunread() {
fixture heldunread
alphawake; printf '%s\n' 'Alert: disk low' > "$FD/pending/20261130T100100Z-1-b.wake"
snap alpha "$KEPTSNAP"; stop; rc=$?
[ "$rc" = 2 ] && [ "$(cat "$T/wake")" = 'Alert: disk low' ] \
  || fail "for alpha's idle wake pending, alpha's kept snapshot idle with controlNewer and its fresh read failed, the stop relayed (exit $rc): $(cat "$T/wake")"
printf '%s\n' 'Alert: disk low' > "$FD/pending/20261130T100100Z-1-b.wake" # a wake of its own, so the stop has one to relay and ends
rm -f "$SNAPD/alpha" "$SNAPD/alpha.fresh"; stop; rc=$?
[ "$rc" = 2 ] && [ "$(cat "$T/wake")" = 'Alert: disk low' ] \
  || fail "for alpha's idle line held back as stale and alpha's snapshot now not read, the next stop relayed (exit $rc): $(cat "$T/wake")"
snap alpha "$IDLESNAP"; stop; rc=$?
[ "$rc" = 2 ] && [ "$(cat "$T/wake")" = $'Conveyor: alpha: idle\nalpha: '"$IT" ] \
  || fail "for alpha's idle line held back twice and alpha's snapshot now idle, the stop relayed (exit $rc): $(cat "$T/wake")"
}

# F3: alpha's pack is pinned to the engine of 065a7f122^ (e090fb592...), from before controlNewer: its snapshot, kept or
# --fresh, has recordsNewer and no controlNewer (that engine's snapprint, commands/snapshot.sh). Its kept one has the
# empty queue built before the release, and its fresh one holds #5. Bug caught: the kept one read as idle, and the stop
# relayed the stale wake. A fresh one of that engine that is idle has no controlNewer either, and its line goes.
# The reads go through the real ask and engine_at (no CONVEYOR_FOREMAN_ASK), to the pin's version folder: its
# conveyor.sh is a stand-in that prints $SNAPD/alpha, or with --fresh $SNAPD/alpha.fresh, as the pinned engine prints.
t_pinned() {
fixture pinned
local pin=e090fb592802fdfe42f1f036076dd1a55e24225a v
v=$XDG_DATA_HOME/conveyor/versions/$pin/conveyor
mkdir -p "$T/alpha/.conveyor" "$v" || exit 1
jq -n --arg p "$pin" '{plugin: {commit: $p}}' > "$T/alpha/.conveyor/project.json"
printf '%s\n' 'case "$*" in snapshot) cat "$SNAPD/alpha" ;; "snapshot --fresh") cat "$SNAPD/alpha.fresh" ;; *) exit 3 ;; esac' > "$v/conveyor.sh"
unset CONVEYOR_FOREMAN_ASK
local idle='{"snapshotAt": "2026-11-30T10:00:00Z", "snapshotAge": 1.000, "recordsNewer": false, "belt": [], "queue": {"next": []}}'
local next='{"snapshotAt": "2026-11-30T10:05:00Z", "snapshotAge": 0.100, "recordsNewer": false, "belt": [], "queue": {"next": [{"issue": 5}]}}'
alphawake; printf '%s\n' 'Alert: disk low' > "$FD/pending/20261130T100100Z-1-b.wake"
snap alpha "$idle" "$next"; stop; rc=$?
[ "$rc" = 2 ] && [ "$(cat "$T/wake")" = 'Alert: disk low' ] \
  || fail "for alpha's idle wake pending and alpha pinned to $pin, its kept snapshot idle with no controlNewer and its fresh one with #5 to pick, the stop relayed (exit $rc): $(cat "$T/wake")"
alphawake; snap alpha "$idle" "$idle"; stop; rc=$?
[ "$rc" = 2 ] && [ "$(cat "$T/wake")" = $'Conveyor: alpha: idle\nalpha: '"$IT" ] \
  || fail "for alpha's idle wake pending and alpha pinned to $pin, its kept and fresh snapshots idle with no controlNewer, the stop relayed (exit $rc): $(cat "$T/wake")"
}

# A read of a kept snapshot that is due starts its rebuild in the background (commands/snapshot.sh), which has the
# read's open files. Bug caught: the read had the waiter's fd 7 (waiter.lock) open, so the rebuild held the lock after
# the waiter ended, and the next stop waited on it. Alpha's read notes whether its fd 7 is open: the lock itself cannot
# show it, as the stop hands it on to the waiter that listens until the next stop.
t_lock() {
fixture lock
alphawake
snap alpha "$IDLESNAP"; printf '%s\n' "if { : >&7; } 2>/dev/null; then echo open; else echo closed; fi > '$T/fd7'" > "$SNAPD/alpha.then"
stop; rc=$?
[ "$rc" = 2 ] && [ "$(cat "$T/fd7" 2>/dev/null)" = closed ] \
  || fail "for alpha's idle wake pending, the stop ended $rc and alpha's snapshot read had fd 7 (waiter.lock): $(cat "$T/fd7" 2>/dev/null)"
}

# A snapshot that does not read (an error, nothing, or no JSON object) is no proof that the project is busy: beta's
# idle line stays. Each wake is put again for each.
t_unread() {
fixture unread
local s
snap alpha "$NEXTSNAP"
for s in none '' '[]' '{broken'; do
  printf '%s\n' "Conveyor: beta: idle" "beta: $IT" > "$FD/pending/20261130T100000Z-1-a.wake"
  if [ "$s" = none ]; then rm -f "$SNAPD/beta"; else snap beta "$s"; fi
  stop; rc=$?
  [ "$rc" = 2 ] && [ "$(cat "$T/wake")" = $'Conveyor: beta: idle\nbeta: '"$IT" ] \
    || fail "for beta's idle wake pending and beta's snapshot '$s', the stop relayed (exit $rc): $(cat "$T/wake")"
  rm -f "$FD"/pending/*
done
}

# One wake of two idle projects and a landing (a poll's last wake): alpha, released since, leaves both the wake's
# first line and its own line; beta, still idle, and the landing stay.
t_two() {
fixture two
printf '%s\n' "Conveyor: alpha: idle; landed: #3 | beta: idle" "alpha: #3 landed as abc" "alpha: $IT" "beta: $IT" > "$FD/pending/20261130T100000Z-1-a.wake"
snap alpha "$NEXTSNAP"; snap beta "$IDLESNAP"; stop; rc=$?
[ "$rc" = 2 ] && [ "$(cat "$T/wake")" = $'Conveyor: alpha: landed: #3 | beta: idle\nalpha: #3 landed as abc\nbeta: '"$IT" ] \
  || fail "for one wake of alpha and beta idle and alpha's #3 landed, with alpha's snapshot holding #5 to pick and beta's idle, the stop relayed (exit $rc): $(cat "$T/wake")"
}

cases=(released kept cap during arrived both slow heldunread pinned lock unread two)
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
for c in $SEL; do ("t_$c" && : > "$B/$c.passed") > "$B/$c.out" 2>&1 & done
wait
. "$SRC/tests/casesreport-helper.sh"
read -ra sel <<<"$SEL"
casesreport "$B" '' "${sel[@]}" || exit 1

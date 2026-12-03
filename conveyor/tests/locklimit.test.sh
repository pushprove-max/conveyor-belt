#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the work done under the card records' lock is bounded: adopted() reads the landed issues from their
# running summary, a set-aside of a bad line, and a pick or the snapshot's adopt that holds the lock past its limit (lockedfor, lib/records.sh) is stopped.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches (#1427): with an issue pinned (`control order`), adopted() parsed the whole card records as one jq
# string (splits("\n")), which on a long history ran for minutes under the records' lock (each pick and snapshot
# called it there) and stopped the belt. Here 25,000 lines (6 MB): the old parse ran over 20 s on them, the summary's
# read under a second. The pinned #7 has landed and leaves order; #8, open and never landed, stays.
t_adoptedbig() {
  setup "[$(issue 7 2026-01-01),$(issue 8 2026-01-02)]"
  loop control order 7 8 > /dev/null || fail "the order 7 8 could not be set"
  awk 'BEGIN { pad = sprintf("%200s", ""); gsub(/ /, "x", pad)
    for (i = 1; i <= 25000; i++) printf "{\"card\":\"c%d-%d\",\"issue\":%d,\"step\":\"%s\",\"time\":\"2026-11-01T00:00:00Z\",\"tokens\":{\"claude\":0,\"codex\":0},\"result\":\"ok\",\"sha\":\"\",\"reason\":\"%s\"}\n",
      i, i % 900 + 10, i % 900 + 10, (i % 7 ? "picked" : "landed"), pad }' >> "$ST/cards.jsonl"
  landed 7 >> "$ST/cards.jsonl"
  local lim; lim=$(loadlimit 10)
  fx_in 'c=$(ctl) && s=${EPOCHREALTIME/[.,]/} && new=$(adopted "$c" "$(cat "$STUB/issues.json")") \
    && echo "$(( (${EPOCHREALTIME/[.,]/} - s) / 1000 )) $(jq -c .order <<<"$new")"'
  read -r ms order < "$T/$CASE/run.out"
  [ "$RC" = 0 ] && [ "$order" = '[8]' ] || fail "adopted() did not drop the landed #7 from order 7 8 (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$ms" -lt $((lim * 1000)) ] || fail "adopted() took $ms ms on 25,000 lines of card records (limit $lim s: 10 s times the load factor $CASE_LOAD)"
}

# lockstopped <line> <output>: whether the output has "<line> after <n> s" with n under 20 s times the load factor,
# and under the 100 s of the jq's own timeout, so a step its 2 s limit did not stop fails.
lockstopped() {
  local n; n=$(sed -n "s/^$1 after \([0-9][0-9]*\) s\$/\1/p" <<<"$2")
  [ -n "$n" ] && [ "$n" -lt "$(loadlimit 20 100)" ]
}

# Bug it catches (#1427): nothing bounded the work under the card records' lock, so a jq that did not end in a pick
# held every card's record writes, and the loop picked nothing, until it was stopped by hand. Here the pick's adopt
# runs a jq that never ends: the loop's pick turn (turnpick, lib/run.sh) must stop it at the limit (2 s here), say which
# step ran out of time, leave the lock free, and pick #7 at its next turn.
t_locklimit() {
  setup "[$(issue 7 2026-01-01)]"
  : > "$T/$CASE/slow"
  # turnpick's own variables, as run() sets them for a turn that asks with room below the cap; serve: a pick that
  # fails leaves the loop running. cardrun, the card's start, only notes the card. The jq runs at full CPU for far
  # longer than the limit; its own timeout (100 s times the load factor) only keeps it from running on after the case when the stop fails.
  fx_in 'LOCKLIMIT=2; eval "$(declare -f adopt | sed "1s/^adopt /realadopt /")"
    adopt() { [ ! -e "$T/$CASE/slow" ] || timeout '"$(loadlimit 100)"' jq -n "last(range(1e15))"; realadopt "$@"; }
    cardrun() { echo "$2" > "$T/$CASE/started"; }
    asking=1 urgent="" red="" building=0 cap=3 left=5 pct="" running=0 serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=$(cat "$STUB/issues.json")
    declare -A mine=()
    s=$SECONDS; turnpick; echo "first turn: $? picked=${picked:-none} after $((SECONDS - s)) s"
    flock -n "$STATE" true && echo "lock: free"
    rm "$T/$CASE/slow"; turnpick; echo "next turn: $?"; wait'
  local out; out=$(cat "$T/$CASE/run.out")
  lockstopped 'first turn: 1 picked=none' "$out" \
    || fail "the pick whose jq never ends was not stopped at its limit, or its turn did not end as a failed pick: $out"
  grep -q "conveyor: pick ran out of time: it held the card records' lock for over 2 s" <<<"$out" || fail "the log does not say the pick ran out of time: $out"
  grep -q '^lock: free$' <<<"$out" || fail "the card records' lock was still held after the pick was stopped: $out"
  grep -q '^next turn: 0$' <<<"$out" && [ "$(cat "$T/$CASE/started" 2>&1)" = 7 ] || fail "the loop's next turn did not pick #7: $out"
}

# Bug it catches (#1491): check() set a bad line aside under the card records' lock with no time limit (`locked
# quarantine`), so a jq there that did not end held every card's record writes until it was stopped by hand. Here
# quarantine's jq never ends: check() must stop it at the limit (2 s here), say which step ran out of time, fail, and
# leave the lock free. READ is a copy of the records, as the snapshot's is (snapshot.sh): a limit that applied only
# when READ is STATE would let the snapshot's set-aside run on past it.
t_checklimit() {
  setup "[$(issue 7 2026-01-01)]"
  echo junk >> "$ST/cards.jsonl"
  # The jq runs at full CPU far longer than the limit; its own timeout (100 s times the load factor) only keeps it from running on after the
  # case when the stop fails.
  fx_in 'LOCKLIMIT=2; eval "$(declare -f quarantine | sed "1s/^quarantine /realquarantine /")"
    quarantine() { timeout '"$(loadlimit 100)"' jq -n "last(range(1e15))"; realquarantine; }
    READ=$STATE.copy; cp "$STATE" "$READ"; s=$SECONDS; check; echo "check: $? after $((SECONDS - s)) s"
    flock -n "$STATE" true && echo "lock: free"'
  local out; out=$(cat "$T/$CASE/run.out")
  lockstopped 'check: 1' "$out" || fail "check() was not stopped at the lock's limit, or did not fail: $out"
  grep -q "conveyor: the set-aside of a bad line ran out of time: it held the card records' lock for over 2 s" <<<"$out" || fail "the log does not say the set-aside ran out of time: $out"
  grep -q '^lock: free$' <<<"$out" || fail "the card records' lock was still held after the set-aside was stopped: $out"
}

# Bug it catches (#1489): t_locklimit stops the pick's `lockedfor pick`, but the snapshot holds the same lock for its
# adopt of new issues (snapcopy(), lib/snapshot.sh) under its own step name, and no case ran it: dropping `lockedfor`
# from that line left every timeout assertion passing. Here adopt's jq never ends: snapcopy() must stop it at the
# limit (2 s here), say the snapshot's adopt ran out of time, return 3 (the copy was taken, the hold was not saved) and
# leave the lock free.
t_snaplimit() {
  setup "[$(issue 7 2026-01-01)]"
  # The jq runs at full CPU far longer than the limit; its own timeout (100 s times the load factor) only keeps it from running on after the
  # case when the stop fails. The control record holds every issue from #0 on and has not seen #7 (startSeen), so adopted()
  # differs from it and snapcopy() runs the adopt instead of skipping it as done.
  fx_in '. "$SRC/lib/snapshot.sh" && LOCKLIMIT=2 && eval "$(declare -f adopt | sed "1s/^adopt /realadopt /")"
    adopt() { timeout '"$(loadlimit 100)"' jq -n "last(range(1e15))"; realadopt "$@"; }
    echo "{\"start\":\"held\",\"startHeld\":[{\"from\":0,\"to\":null}]}" > "$CONTROL"; d=$T/$CASE/scratch; mkdir -p "$d"; s=$SECONDS; snapcopy "$(cat "$STUB/issues.json")" 2>&1; echo "snapcopy: $? after $((SECONDS - s)) s"
    flock -n "$STATE" true && echo "lock: free"'
  local out; out=$(cat "$T/$CASE/run.out")
  lockstopped 'snapcopy: 3' "$out" || fail "the snapshot's adopt was not stopped at the lock's limit, or snapcopy() did not return 3: $out"
  grep -q "conveyor: the snapshot's adopt ran out of time: it held the card records' lock for over 2 s" <<<"$out" || fail "the log does not say the snapshot's adopt ran out of time: $out"
  grep -q '^lock: free$' <<<"$out" || fail "the card records' lock was still held after the snapshot's adopt was stopped: $out"
}

# Bug it catches: a picked line did not say how long its pick held the card records' lock (lockSec), so a slow pick
# could not be told from a slow loop. The seconds run from when the pick takes the lock to its last write before the
# lock is free. Here another writer holds the lock (H s, from when it says so through a fifo) as the loop's pick turn
# (turnpick, the real caller) starts, and the pick's own write of #7 out of the now list waits 1 s (a timed read of a
# fifo no one writes). #7's picked line must carry a lockSec of 1 s or more, so the now-list write is in it (a stamp
# taken before it reads under 1 s), and under H s, so the wait for the other writer is not (a clock started before
# the lock reads over H s).
t_picklocksec() {
  setup "[$(issue 7 2026-01-01)]"
  echo '{"now": [7]}' > "$ST/control.json"
  local h; h=$(loadlimit 3)
  fx_in 'mkfifo "$T/$CASE/never" "$T/$CASE/held"
    ( flock 9; echo held > "$T/$CASE/held"; read -r -t '"$h"' _ <> "$T/$CASE/never" ) 9>> "$STATE" &
    read -r _ < "$T/$CASE/held"
    eval "$(declare -f ctlput | sed "1s/^ctlput /realctlput /")"
    ctlput() { [ "${FUNCNAME[1]}" != pickedput ] || read -r -t 1 _ <> "$T/$CASE/never"; realctlput "$@"; }
    cardrun() { :; }
    asking=1 urgent="" red="" building=0 cap=3 left=5 pct="" running=0 serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues=$(cat "$STUB/issues.json")
    declare -A mine=()
    turnpick; echo "turn: $?"; wait
    jq -c "select(.step == \"picked\" and .issue == 7) | {lockSec}" "$STATE"'
  local out s; out=$(cat "$T/$CASE/run.out")
  grep -q '^turn: 0$' <<<"$out" || fail "the pick turn on #7 (another writer holding the lock $h s, the now-list write waiting 1 s) failed: $out"
  s=$(sed -n 's/^{"lockSec":\(.*\)}$/\1/p' <<<"$out")
  [ -n "$s" ] && jq -e --argjson s "$s" -n '$s | type == "number" and . >= 1 and . < '"$h" >/dev/null \
    || fail "#7's picked line (another writer holding the lock $h s first, the now-list write waiting 1 s) has no lockSec from 1 s to under $h s: $out"
  [ "$(jq -c .now "$ST/control.json")" = '[]' ] || fail "#7 stayed in now after its card was picked: $(jq -c . "$ST/control.json")"
}
# Bug it catches: t_picklocksec reads #7's picked line alone, so a pick of a card with no GitHub issue that wrote its
# picked line with no lockSec (lockstamp() dropped from testpick() or redpick()) passed. Each pick here runs under the
# pick's lock (lockedfor, as pick() takes it) and its picked line of issue 0 must carry a lockSec that is a number.
# picklocksec0 <commands that pick one card of issue 0>
picklocksec0() {
  fx_in "$1"' && jq -c "select(.step == \"picked\" and .issue == 0) | {lockSec}" "$STATE"'
  [ "$RC" = 0 ] && [ "$(jq -s 'length == 1 and (.[0].lockSec | type == "number")' "$T/$CASE/run.out" 2>/dev/null)" = true ] \
    || fail "$1 (exit $RC) wrote no one picked line of issue 0 with a lockSec that is a number: $(cat "$T/$CASE/run.out")"
}
t_testpicklocksec() {
  setup '[]'; mkdir -p "$ST/testactions"
  echo '{"cards": [{"title": "card cA", "body": "Do it.", "time": "2026-11-01T00:00:00Z", "id": "cA", "card": null, "label": "Card"}]}' > "$ST/testactions/cards.json"
  picklocksec0 'lockedfor pick testpick "[]" > /dev/null'
}
t_redpicklocksec() {
  setup '[]'
  picklocksec0 "mainred c1 'a.test: one' a.test $(git -C "$R" rev-parse HEAD) && lockedfor pick redpick > /dev/null"
}

# Bug it catches: lockstamp() put a lockSec on a line it could not time, or broke the line. With no lock clock, with
# one that is not a number, or one later than now, the line is as it was; two objects stay two lines, as given; one
# object under a clock 1.5 s old carries a lockSec of 1.5 s or more.
t_lockstampodd() {
  setup "[$(issue 7 2026-01-01)]"
  fx_in 'l="{\"card\":\"c1\",\"step\":\"picked\"}"
    echo "none: $(LOCKAT= lockstamp "$l")"; echo "word: $(LOCKAT=x lockstamp "$l")"
    echo "later: $(LOCKAT=$((${EPOCHREALTIME//[!0-9]/} + 60000000)) lockstamp "$l")"
    echo "two: $(LOCKAT=${EPOCHREALTIME//[!0-9]/} lockstamp "$l$l" | wc -l) $(LOCKAT=${EPOCHREALTIME//[!0-9]/} lockstamp "$l$l")"
    echo "old: $(LOCKAT=$((${EPOCHREALTIME//[!0-9]/} - 1500000)) lockstamp "$l" | jq -c "[.lockSec >= 1.5 and .lockSec < 60, .card]")"'
  local out l='{"card":"c1","step":"picked"}'; out=$(cat "$T/$CASE/run.out")
  grep -qxF "none: $l" <<<"$out" || fail "lockstamp of $l with LOCKAT empty did not leave it as it was: $out"
  grep -qxF "word: $l" <<<"$out" || fail "lockstamp of $l with LOCKAT=x did not leave it as it was: $out"
  grep -qxF "later: $l" <<<"$out" || fail "lockstamp of $l with LOCKAT 60 s later than now did not leave it as it was: $out"
  grep -qxF "two: 1 $l$l" <<<"$out" || fail "lockstamp of two objects on one line ($l$l) did not leave the line as it was: $out"
  grep -qxF 'old: [true,"c1"]' <<<"$out" || fail "lockstamp of $l with LOCKAT 1.5 s old has no lockSec of 1.5 s or more: $out"
}

# Bug it catches: lockedfor's watchdog closed its own lock (fd 9) but not the loop's run lock (fd 8), so its
# `sleep "$LOCKLIMIT"` held the run lock; on bash 5.2 a function `sleep` left the real sleep alive past the watchdog's
# kill, and a killed loop kept its run lock for LOCKLIMIT seconds. Here fd 8 is open on a run lock file and `sleep` is a
# function that notes whether fd 8 is open in the watchdog's shell, then tells the work (through a fifo) that it ran,
# so the work ends only after the note is written. The function then blocks, as the real sleep does, in a builtin read
# of a second fifo that no one writes, until the watchdog's kill ends it: a stub that returned would let the watchdog
# take its timeout path and stop the work. The note must say fd 8 is closed.
t_watchrunlock() {
  setup "[$(issue 7 2026-01-01)]"
  fx_in 'f=$T/$CASE/ran; h=$T/$CASE/hold; mark=$T/$CASE/fd8; mkfifo "$f" "$h"; exec 8>> "$T/$CASE/run.lock"
    sleep() { { { : >&8; } 2>/dev/null && echo open || echo closed; } > "$mark"; echo ran > "$f"; read -r -t 60 _ <> "$h"; }
    work() { read -r -t 10 _ <> "$f"; }; lockedfor pick work; echo "lockedfor: $?"'
  local out; out=$(cat "$T/$CASE/run.out")
  [ "$out" = 'lockedfor: 0' ] || fail "lockedfor pick work (fd 8 open, sleep a function) or its work, a read of the fifo for 10 s, failed: $out"
  [ "$(cat "$T/$CASE/fd8" 2>&1)" = closed ] \
    || fail "lockedfor's watchdog (fd 8 open on a run lock, sleep a function that notes fd 8) called sleep with the run lock open: $(cat "$T/$CASE/fd8" 2>&1)"
}

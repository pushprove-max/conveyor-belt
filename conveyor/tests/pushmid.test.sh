#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases of starting an owed push between the loop's picks (pushmid(), lib/push.sh; called by turnpicks(),
# lib/pick.sh, and turnpick(), lib/run.sh): a card that lands during the first pick or during overlap starts its push
# before the next pick runs, while an already-running push, rules.push off, and PUSH_RETRY all keep working as in
# pushturn() without turning mid-turn checks into extra turns in PUSHWAIT.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pushtests.sh"

# Shared setup for a turnpicks()/turnpick() shell with run()'s loop variables and a stubbed push().
midenv() { # <push rule: on|off> [<issues JSON>]
  setup "${2:-[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]}"
  loop control cap 3 > /dev/null || fail "control cap 3 was refused"
  loop control rules "push=$1" > /dev/null || fail "control rules push=$1 was refused"
  : > "$STUB/pushcalls"
  : > "$STUB/events"
}

# Commits a landing for <card> <issue> on main and appends its landed line to cards.jsonl, inside fx_in.
midland_fn='midland() {
  echo "$1" >> "$R/f$2" && git -C "$R" add "f$2" && git -C "$R" commit -qm "$1" || return 1
  append "$(line "$1" "$2" landed ok "{\"sha\":\"$(git -C "$R" rev-parse HEAD)\",\"product\":false}")"
}'

# Common run() globals needed by turnask(), turnpicks(), turnpick(), and pushturn() inside fx_in.
midvars='declare -A shuts=() took=() mine=() ranon=(); asking="" urgent="" red="" building=0 others=0 cap=3 left=5 pct="" now=running inuse=0 running=0 sampled=$SECONDS old="" nopack="" new="" nocli="" mhold="" bhold="" guard="" serve=1 pusher="" tried="" triedat=0 triedwhy="" heldsha="" heldn=0 fillat="" batchheld="" owed="" PUSH_RETRY=600 started=0 waits="" ctl=$(ctl) issues="" idles=0 self="" why="" blockrun=0 rev=0 tst=0 said=""'

# Bug it catches: turnpicks() only let turnopen() start a push, so a card that landed during the first pick waited
# until the loop's next turn instead of starting its push before the second pick. Also checks pushmid() keeps run()'s
# c and n local so the pick in progress keeps its values.
t_pushmidpicks() {
  midenv on
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'cd "$R" || exit 8; '"$midland_fn"'
    ev_open pushstarted
    push() { echo "$1 $2" >> "$STUB/pushcalls"; echo "push:$1" >> "$STUB/events"; ev_signal pushstarted; }
    cardrun() { echo "started:$2" >> "$STUB/events"; }
    asked() { cat "$STUB/issues.json"; }
    overlap() { OVL=$1; }
    eval "orig_$(declare -f turnpicked)"
    pickn=0
    turnpicked() {
      pickn=$((pickn + 1))
      if [ "$pickn" = 1 ]; then
        orig_turnpicked; local r=$?
        midland c1 1 || return 1
        c=keepc n=keepn
        return "$r"
      fi
      echo "pick2_cn:$c:$n" >> "$STUB/events"
      echo "pick2_pusher:${pusher:+set}" >> "$STUB/events"
      [ -z "$pusher" ] || ev_wait pushstarted 10
      orig_turnpicked
    }
    '"$midvars"'
    turnask > /dev/null 2>&1; [ "$asking" = 1 ] || { echo "the turn did not ask"; exit 1; }
    turnpicks
    [ -z "$pusher" ] || wait "$pusher" # wait: collect stub push job before reading pushcalls and events
    wait'
  [ "$RC" = 0 ] || fail "t_pushmidpicks failed (rc $RC): $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/pushcalls")" = "c1 1" ] \
    || fail "the card that landed during pick 1 did not start its push before pick 2: pushcalls=$(cat "$STUB/pushcalls") events=$(cat "$STUB/events")"
  grep -qx 'pick2_pusher:set' "$STUB/events" \
    || fail "pusher was not set before the second pick started: $(cat "$STUB/events")"
  grep -qx 'pick2_cn:keepc:keepn' "$STUB/events" \
    || fail "pushmid() clobbered c and n before the second pick: $(cat "$STUB/events")"
}

# Bug it catches: turnpick() never checked for an owed push after overlap() returned, so a card that landed during
# the same-file check waited until the next turn instead of starting its push before the pick that follows overlap.
t_pushmidoverlap() {
  midenv on
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'cd "$R" || exit 8; '"$midland_fn"'
    ev_open pushstarted
    push() { echo "$1 $2" >> "$STUB/pushcalls"; echo "push:$1" >> "$STUB/events"; ev_signal pushstarted; }
    cardrun() { echo "started:$2" >> "$STUB/events"; }
    asked() { cat "$STUB/issues.json"; }
    overlap() { echo "overlap" >> "$STUB/events"; midland c1 1 || exit 8; OVL=$1; }
    eval "orig_$(declare -f pick)"
    pick() {
      echo "pick_pusher:${pusher:+set}" >> "$STUB/events"
      [ -z "$pusher" ] || ev_wait pushstarted 10
      orig_pick "$@"
    }
    '"$midvars"' OVLTURN=open
    turnask > /dev/null 2>&1; [ "$asking" = 1 ] || { echo "the turn did not ask"; exit 1; }
    turnpick
    [ -z "$pusher" ] || wait "$pusher" # wait: collect stub push job before reading pushcalls and events
    wait'
  [ "$RC" = 0 ] || fail "t_pushmidoverlap failed (rc $RC): $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/pushcalls")" = "c1 1" ] \
    || fail "the card that landed during overlap did not start its push before the following pick: pushcalls=$(cat "$STUB/pushcalls") events=$(cat "$STUB/events")"
  grep -qx 'pick_pusher:set' "$STUB/events" \
    || fail "pusher was not set before the pick following overlap: $(cat "$STUB/events")"
}

# Bug it catches: calling pushmid() during turnpicks() started a second push while an earlier push job was still
# running.
t_pushmidbusy() {
  midenv on
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'cd "$R" || exit 8; '"$midland_fn"'
    ev_open pushrelease
    ev_open firstpush
    push() { echo "$1 $2" >> "$STUB/pushcalls"; ev_signal firstpush; ev_wait pushrelease 20; }
    cardrun() { echo "started:$2" >> "$STUB/events"; }
    asked() { cat "$STUB/issues.json"; }
    overlap() { OVL=$1; }
    eval "orig_$(declare -f turnpicked)"
    pickn=0
    turnpicked() {
      pickn=$((pickn + 1))
      [ "$pickn" != 1 ] || midland c2 2 || return 1
      orig_turnpicked
    }
    '"$midvars"'
    push c0 0 & first=$!; pusher=$first
    ev_wait firstpush 10
    turnask > /dev/null 2>&1; [ "$asking" = 1 ] || { echo "the turn did not ask"; exit 1; }
    turnpicks
    echo "same_pusher:$([ "$pusher" = "$first" ] && echo yes || echo no)" >> "$STUB/events"
    ev_signal pushrelease
    wait "$first" # wait: let the held first push exit before reading pushcalls
    wait'
  [ "$RC" = 0 ] || fail "t_pushmidbusy failed (rc $RC): $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/pushcalls")" = "c0 0" ] \
    || fail "a second push started while pusher was still running: pushcalls=$(cat "$STUB/pushcalls") events=$(cat "$STUB/events")"
  grep -qx 'same_pusher:yes' "$STUB/events" \
    || fail "pusher changed while the first push was still running: $(cat "$STUB/events")"
}

# Bug it catches: pushmid() bypassed rules.push=off and started a push when a card landed during the picks.
t_pushmidoff() {
  midenv off
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'cd "$R" || exit 8; '"$midland_fn"'
    '"$STUBPUSH"'
    cardrun() { echo "started:$2" >> "$STUB/events"; }
    asked() { cat "$STUB/issues.json"; }
    overlap() { OVL=$1; }
    eval "orig_$(declare -f turnpicked)"
    pickn=0
    turnpicked() {
      pickn=$((pickn + 1))
      [ "$pickn" != 1 ] || midland c1 1 || return 1
      orig_turnpicked
    }
    '"$midvars"'
    turnask > /dev/null 2>&1; [ "$asking" = 1 ] || { echo "the turn did not ask"; exit 1; }
    turnpicks
    echo "pusher:${pusher:+set}" >> "$STUB/events"
    wait'
  [ "$RC" = 0 ] || fail "t_pushmidoff failed (rc $RC): $(cat "$T/$CASE/run.out")"
  [ ! -s "$STUB/pushcalls" ] \
    || fail "a push started while rules.push was off: $(cat "$STUB/pushcalls")"
  grep -qx 'pusher:' "$STUB/events" \
    || fail "pusher was set while rules.push was off: $(cat "$STUB/events")"
}

# Bug it catches: pushmid() retried a failed owed push before PUSH_RETRY elapsed, or called pushheld() on each pick
# check so PUSHWAIT.turns rose once per pick instead of once per turn.
t_pushmidretry() {
  midenv on
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'cd "$R" || exit 8; '"$midland_fn"'
    '"$STUBPUSH"'
    cardrun() { echo "started:$2" >> "$STUB/events"; }
    asked() { cat "$STUB/issues.json"; }
    overlap() { OVL=$1; }
    midland c1 1 || exit 8
    '"$midvars"'
    tried=$(owed); triedat=$SECONDS
    pushturn
    echo "after_turn1:$(jq -r .turns "$PUSHWAIT")" >> "$STUB/events"
    turnask > /dev/null 2>&1; [ "$asking" = 1 ] || { echo "the turn did not ask"; exit 1; }
    turnpicks
    echo "after_picks:$(jq -r .turns "$PUSHWAIT")" >> "$STUB/events"
    pushturn
    echo "after_turn2:$(jq -r .turns "$PUSHWAIT")" >> "$STUB/events"
    echo "pusher:${pusher:+set}" >> "$STUB/events"
    wait'
  [ "$RC" = 0 ] || fail "t_pushmidretry failed (rc $RC): $(cat "$T/$CASE/run.out")"
  [ ! -s "$STUB/pushcalls" ] \
    || fail "an owed push retried before PUSH_RETRY elapsed: $(cat "$STUB/pushcalls")"
  grep -qx 'started:7' "$STUB/events" && grep -qx 'started:8' "$STUB/events" \
    || fail "turnpicks() did not run both picks during the retry hold: $(cat "$STUB/events")"
  grep -qx 'after_turn1:1' "$STUB/events" && grep -qx 'after_picks:1' "$STUB/events" && grep -qx 'after_turn2:2' "$STUB/events" \
    || fail "PUSHWAIT.turns rose during turnpicks() instead of once per turn: $(cat "$STUB/events")"
}

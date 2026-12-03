#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (issue 2710): a loop killed alone, as after an update, leaves loop.json naming it and its cards'
# processes holding its run lock. health, the snapshot the Foreman reads and run() read that as no loop
# (saysloop(), lib/paths.sh), and run() ends those processes before it takes the lock (runreap(), lib/machine.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A loop killed alone: a stand-in for it, run as `conveyor.sh serve` as the loop is, takes the run lock, writes
# loop.json as the loop does (pid and started first, jq -c), starts one card's process (a fork of it, so it holds the
# lock and runs `conveyor.sh serve` as a card's does; it waits on a fifo no one writes) and ends. Sets D (the gone
# loop's pid) and K (its card's process). K is not local: the EXIT trap reads it.
deadloop() {
  local f=$T/$CASE
  mkdir -p "$f/bin" && mkfifo "$f/hold" || fail "the case's folder was not made"
  # shellcheck disable=SC2016 # expanded by the stand-in
  printf '%s\n' '. "$DL_SRC/lib/portable.sh" || exit 1' 'exec 8>>"$DL_ST/cards.jsonl.run" && flock -n 8 || exit 1' \
    'jq -cn --argjson p "$$" --arg t "$(p_started $$)" '\''{pid: $p, started: $t, state: "running", reason: null}'\'' > "$DL_ST/loop.json" || exit 1' \
    '( read -r _ < "$DL_HOLD" ) & echo "$!" > "$DL_KID"' > "$f/bin/conveyor.sh" || fail "the loop's stand-in was not written"
  # loop: no loop runs here: the case's stand-in, run as `conveyor.sh serve` so its card's process has a loop's command line
  DL_SRC=$SRC DL_ST=$ST DL_HOLD=$f/hold DL_KID=$f/kid bash "$f/bin/conveyor.sh" serve & D=$!
  wait "$D" || fail "the loop's stand-in failed"
  K=$(cat "$f/kid") && [[ $K =~ ^[0-9]+$ ]] && kill -0 "$K" || fail "the stand-in's card process did not start"
  trap 'kill $K 2>/dev/null' EXIT
  ! flock -n "$ST/cards.jsonl.run" true || fail "the card process $K of the gone loop $D does not hold the run lock"
}
# What `foreman status` prints of the snapshot <file>.
deadloop_status() {
  mkdir -p "$T/$CASE/xdg/conveyor" && jq -n --arg m "$R" '{records: [{repo: "alpha", main: $m}]}' > "$T/$CASE/xdg/conveyor/host.json" || fail "the host file could not be written"
  XDG_CONFIG_HOME=$T/$CASE/xdg CONVEYOR_FOREMAN_DIR=$T/$CASE/foreman CONVEYOR_FOREMAN_ASK="cat $1" CONVEYOR_MAIN=$R bash "$SRC/foreman/watch-conveyor.sh" --status 2>&1
}

# Done when 1 and 2. Bug it catches: health read the run lock alone, so the lock a gone loop's card process held read
# as a live loop (health "loop": true) while the snapshot, by loop.json, said none, and `run` refused with "a loop is
# already running here" while the card process went on with no loop over it. Both loop.json shapes of a gone loop are
# read: its pid gone, and its pid now a process started at another time.
t_deadloopreap() {
  local D out f=$T/$CASE
  setup '[]'; mkdir -p "$ST"
  deadloop
  cp "$ST/loop.json" "$f/gone.json" || fail "loop.json was not written"
  jq -cn --argjson p "$K" '{pid: $p, started: "Thu Jan  1 00:00:00 1970", state: "running", reason: null}' > "$ST/loop.json" || fail "loop.json could not be written"
  [ "$(loop health | jq -c .loop)" = false ] || fail "with loop.json naming pid $K, now a process started at another time, and the run lock held, health reads a loop running"
  cp "$f/gone.json" "$ST/loop.json" || fail "loop.json could not be put back"
  [ "$(loop health | jq -c .loop)" = false ] || fail "with loop.json naming the gone pid $D and its card process $K holding the run lock, health reads a loop running"
  loop snapshot --fresh > "$f/snap" 2> "$f/snap.err" || fail "the snapshot failed: $(cat "$f/snap.err")"
  [ "$(jq -c .health.loop "$f/snap")" = false ] || fail "the snapshot reads a loop running under the gone loop $D: $(jq -c .health.loop "$f/snap")"
  out=$(deadloop_status "$f/snap")
  grep -qF 'no loop is running' <<<"$out" || fail "foreman status does not say no loop is running, as health does: $out"
  # loop: the run lock's take and the end of the gone loop's processes are in run()'s own start, before any turn
  out=$(loop run 2>&1) || fail "run refused with the gone loop $D's card process $K holding the run lock: $out"
  grep -qF "its cards' processes ($K) still held its run lock: they are ended" <<<"$out" || fail "run did not say it ended the gone loop's card process $K: $out"
  ! kill -0 "$K" 2>/dev/null || fail "the gone loop's card process $K still runs after the next loop's start"
  trap - EXIT
}

# What must stay true: a loop that has just taken the run lock, and not yet written loop.json, is never taken for one a
# gone loop left (runreap() runs under the start lock, which a loop holds from before the lock to its loop.json). The
# other writer is that loop's start: the case holds the start lock as it does, with the lock held by a process that
# runs `conveyor.sh serve` and loop.json still naming a gone loop; the real `run` is started, and once it waits on the
# start lock, loop.json is written naming that process, as the starting loop's sayself() does, and the start lock let
# go. Bug it catches: a reap with no start lock, which ended a loop starting beside it. The run refuses, and the
# process lives.
t_deadloopstart() {
  local D sp rp f=$T/$CASE t
  setup '[]'; mkdir -p "$ST"
  deadloop
  # The starting loop's hold of the start lock, in a process of its own (sp): the checks below run in subshells of
  # this shell, which would hold it too. It lets go once go is written.
  mkfifo "$f/go" || fail "the case's fifo was not made"
  ( exec 9>>"$ST/cards.jsonl.runstart" && flock 9 && read -r _ < "$f/go" ) & sp=$!
  wait_until "! kill -0 $sp 2>/dev/null || ! flock -n '$ST/cards.jsonl.runstart' true" || fail "the start lock was not taken"
  # loop: the run's wait on the start lock is in run()'s own start, which no direct call reaches with its lock fd
  loop run > "$f/run.out" 2>&1 & rp=$!
  # A poll of the real run: its wait on the start lock shows only as its hold of the start file open; it sends no event.
  wait_until "! kill -0 $rp 2>/dev/null || ( . '$SRC/lib/portable.sh'; p_holders '$ST/cards.jsonl.runstart' ) | grep -vqx '$sp'" \
    || fail "the run neither waited on the start lock nor ended"
  t=$( . "$SRC/lib/portable.sh"; p_started "$K") && [ -n "$t" ] || fail "ps gave no start time for $K"
  jq -cn --argjson p "$K" --arg t "$t" '{pid: $p, started: $t, state: "running", reason: null}' > "$ST/loop.json" || fail "loop.json could not be written"
  echo > "$f/go"; wait "$sp"
  ! wait "$rp" || fail "run started beside the starting loop $K: $(cat "$f/run.out")"
  grep -qF 'a loop is already running here' "$f/run.out" || fail "run did not refuse with the loop running: $(cat "$f/run.out")"
  kill -0 "$K" 2>/dev/null || fail "run ended the process $K of a loop that had just taken the run lock: $(cat "$f/run.out")"
  kill "$K"; trap - EXIT
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the loop's state in the kept snapshot as a reader prints it (snapprint, commands/snapshot.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SNAPLOOP_SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# loop.json as the loop writes it (run.sh: pid and started first, jq -c), for <pid>, started at [<started>] (its
# start time as ps gives it when left out).
snaploop_says() { # <pid> [<started>]
  local t=${2-}
  [ -n "$t" ] || t=$( . "$SNAPLOOP_SRC/lib/portable.sh"; p_started "$1") || fail "ps gave no start time for $1"
  jq -cn --argjson p "$1" --arg t "$t" '{pid: $p, started: $t, state: "running", reason: null}' > "$ST/loop.json" || fail "loop.json could not be written"
}
# The reader's health.loop, and the loop.json it read, for a failure message.
snaploop_read() { # <what loop.json is> <want>
  local out
  out=$(loop snapshot < /dev/null) || fail "the reader exited non-zero with $1"
  [ "$(jq -c .health.loop <<<"$out")" = "$2" ] \
    || fail "with $1 ($(cat "$ST/loop.json" 2>/dev/null || echo 'no loop.json')), the reader's health.loop was $(jq -c .health.loop <<<"$out"), not $2"
}

# Bug (#1933): the kept snapshot read the loop (health.loop) only at its build, from the run lock, and a loop that
# starts writes loop.json, which only starts a build in the background, while one that ends changes no file: /units and
# the Board showed the loop stopped while it ran, or running after it ended, until a fresh build (the stream ran one,
# `snapshot --fresh`, for each start and end). The reader sets health.loop from loop.json and its process at each
# print. The kept lock is held while it reads, so no writer replaces the kept snapshot under it.
t_snaploopnow() {
  local lk
  setup "[$(issue 1 2026-11-01)]"; mkdir -p "$ST"
  loop snapshot --fresh > /dev/null || fail "the first snapshot exited non-zero"
  [ "$(jq -c .health.loop "$ST/snapshot.json")" = false ] || fail "the kept snapshot of no loop said health.loop $(jq -c .health.loop "$ST/snapshot.json")"
  # The loop's process: it holds the run lock, as the loop does, until it is killed.
  # h is not local: the EXIT trap reads it after the case's function returns.
  ( exec 8>>"$ST/cards.jsonl.run"; flock 8; exec sleep 600 ) & h=$! # sleep: a stand-in for the loop's process, killed below
  trap 'kill $h 2>/dev/null' EXIT
  while kill -0 "$h" 2>/dev/null && flock -n "$ST/cards.jsonl.run" true; do sleep 0.05; done # until it holds the lock
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  # A loop started after the kept snapshot's build.
  snaploop_says "$h"
  snaploop_read "a loop started after the kept snapshot's build" true
  # Only the shape the loop writes is read: another one, or none, leaves the kept value.
  jq -c '{state, pid, started}' "$ST/loop.json" > "$ST/loop.json.new" && mv "$ST/loop.json.new" "$ST/loop.json" || fail "loop.json could not be rewritten"
  snaploop_read "loop.json of another key order" false
  rm -f "$ST/loop.json"; snaploop_read "no loop.json" false
  printf '{"pid":' > "$ST/loop.json"; snaploop_read "a loop.json cut short" false
  # A kept snapshot built while the loop runs.
  snaploop_says "$h"; exec {lk}>&-
  loop snapshot --fresh > /dev/null || fail "the snapshot with the loop running exited non-zero"
  [ "$(jq -c .health.loop "$ST/snapshot.json")" = true ] || fail "the kept snapshot built with the loop running said health.loop $(jq -c .health.loop "$ST/snapshot.json")"
  exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held again"
  # A live pid that started at another time is a pid used again, not the loop.
  snaploop_says "$h" "Thu Jan  1 00:00:00 1970"
  snaploop_read "a live pid with another start time" false
  # The loop that ran at the build, still running, with its loop.json older than the build: the build's true.
  snaploop_says "$h"; touch -t 200001010000 "$ST/loop.json" || fail "loop.json could not be dated"
  snaploop_read "the loop that ran at the build" true
  # Its process ends: loop.json does not change.
  kill "$h"; wait "$h" 2>/dev/null
  snaploop_read "the loop's process ended after the build" false
  exec {lk}>&-
}

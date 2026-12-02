#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the wake of the running loop is coalesced, at most one each 2 s, by the stamp loop.wake beside
# loop.json (wakeloop() in lib/control.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: each wakeloop() call sent the loop its own URG, so a burst of control writes (the Board's, a preset's)
# ended the loop's turn wait again and again, one new turn each. 10 calls within 1 s now send one URG; a stamp older
# than 2 s, or one that is empty, not a number or later than now, does not stop the next wake; a loop that is not
# running is sent nothing and leaves the stamp as it was. kill is wrapped to count each URG wakeloop() sends: the count
# is then exact, with no wait for a signal's delivery.
t_wakeloopcoalesce() {
  setup '[]'
  sleep 60 & e=$! # sleep: the stand-in loop, a live process loop.json names; URG's default is to ignore it
  jq -cn --argjson p "$e" --arg t "$(p_started "$e")" '{pid: $p, started: $t}' > "$ST/loop.json"
  fx_in 'kill() { [ "$1" != -URG ] || echo "$2" >> "$T/$CASE/urgs"; command kill "$@"; }
    stamp=${SAYS%.json}.wake; now() { echo "${EPOCHREALTIME//[!0-9]/}"; }
    for _ in 1 2 3 4 5 6 7 8 9 10; do wakeloop; done
    echo "burst $(wc -l < "$T/$CASE/urgs")"
    echo "$(($(now) - 3000000))" > "$stamp"; wakeloop; echo "old $(wc -l < "$T/$CASE/urgs")"
    : > "$stamp"; wakeloop; echo "empty $(wc -l < "$T/$CASE/urgs")"
    echo x1 > "$stamp"; wakeloop; echo "word $(wc -l < "$T/$CASE/urgs")"
    echo "$(($(now) + 60000000))" > "$stamp"; wakeloop; echo "later $(wc -l < "$T/$CASE/urgs")"
    echo "$(($(now) - 1000000))" > "$stamp"; wakeloop; echo "recent $(wc -l < "$T/$CASE/urgs")"
    echo 5 > "$stamp"; jq -c ".started = \"Thu Jan  1 00:00:00 1970\"" "$SAYS" > "$SAYS.x" && mv "$SAYS.x" "$SAYS"
    wakeloop; echo "gone $(wc -l < "$T/$CASE/urgs") $(cat "$stamp")"'
  kill "$e" 2>/dev/null; wait "$e" 2>/dev/null
  out=$(cat "$T/$CASE/run.out")
  grep -qx 'burst 1' <<<"$out" || fail "10 wakeloop() calls within 1 s did not send the loop exactly one URG: $out"
  grep -qx 'old 2' <<<"$out" || fail "a wake stamp 3 s old stopped the next wake: $out"
  grep -qx 'empty 3' <<<"$out" || fail "an empty wake stamp stopped the next wake: $out"
  grep -qx 'word 4' <<<"$out" || fail "a wake stamp that is not a number (x1) stopped the next wake: $out"
  grep -qx 'later 5' <<<"$out" || fail "a wake stamp 60 s later than now stopped the next wake: $out"
  grep -qx 'recent 5' <<<"$out" || fail "a wake stamp 1 s old did not stop the next wake: $out"
  grep -qx 'gone 5 5' <<<"$out" || fail "a loop.json whose start time is not its process's was sent a wake, or its call changed the stamp (5): $out"
  [ "$(sort -u "$T/$CASE/urgs")" = "$e" ] || fail "a wake went to a process other than the one loop.json names ($e): $(cat "$T/$CASE/urgs")"
}

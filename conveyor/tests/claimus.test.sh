#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine case: the time claim() (lib/claim.sh) gives a wait it chooses, by a direct call under the lock (no loop run).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: two cards whose live records waited on each other, written in one second, both showed in `foreman
# status`: the records' times are whole seconds, so waitof() (pylib/snapshot/snapbelt.py) could not tell the stale
# wait. claim() now gives each wait it chooses, under the lock, us: the microsecond, which settle() writes in the live
# record. c7 claims a.txt first and holds it; c8 claims twice and waits on c7 each time, the later wait with the
# larger us. Then c8's settle() claims a third time and writes its live record before it sleeps out the wait (its
# sleep, a stand-in, prints the record's waits and ends the call): the record carries that third wait's us, larger
# again. Bug: a live record with no us, so the snapshot could not order the two waits.
t_claimus() {
  setup '[]'; seq 20 > "$R/a.txt"; git -C "$R" commit -qam "a longer a.txt"
  local n c=$T/$CASE/cards; mkdir -p "$c"
  for n in 7 8; do
    git -C "$R" worktree add -q "$c/c$n-$n" -b "card-$n" main || fail "the worktree of c$n-$n"
    echo "{\"card\":\"c$n-$n\",\"issue\":$n,\"step\":\"picked\"}" >> "$ST/cards.jsonl"
    sed -i "1s/1/card$n/" "$c/c$n-$n/a.txt"; git -C "$c/c$n-$n" add -A
    echo "{\"pid\":$$,\"paths\":[\"a.txt\"],\"held\":false}" > "$c/c$n-$n.claim"
  done
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'cd "$R" || exit 3
    cl() { local w; w=$(locked claim "c$1-$1" "$CARDS/c$1-$1" $$) || exit 4; echo "c$1: ${w:-none}"; }
    cl 7; cl 8; cl 8
    ( caught="" waitsec=0 behind="[]" parsecheck=""; began() { :; }; sleep() { echo "live: $(jq -c .waits "$CARDS/c8-8.live")"; exit 0; }; settle c8-8 8 "$CARDS/c8-8" "" land "{}" )'
  [ "$RC" = 0 ] && grep -qx 'c7: none' "$T/$CASE/run.out" \
    && sed -n 's/^c8: //p' "$T/$CASE/run.out" | jq -se 'length == 2 and all(.on == "c7-7" and (.us | type == "number" and . > 1e15))
      and .[1].us > .[0].us' > /dev/null \
    || fail "c8's two waits on c7 did not carry an increasing microsecond us (exit $RC): $(cat "$T/$CASE/run.out")"
  sed -n 's/^\(c8: \|live: \)//p' "$T/$CASE/run.out" | jq -se 'length == 3 and .[2].on == "c7-7" and (.[2].us | type == "number")
    and .[2].us > .[1].us' > /dev/null || fail "settle() wrote c8's live record with no us of its wait on c7: $(cat "$T/$CASE/run.out")"
}

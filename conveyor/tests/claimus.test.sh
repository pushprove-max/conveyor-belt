#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases of claim() (lib/claim.sh), by a direct call under the lock (no loop run): the time it gives a wait it
# chooses, and the peer fit it skips when no other live claim shares a file.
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

# Bug it catches (#3203): claim() runs each lap of a wait under the global lock, and with any other live claim it fitted
# both changes in private indexes (together(), ready()) and read each ready file (readyrows(), readysince()), though
# a claim that shares no file of this change never counts in its wait. c7 holds b.txt, c8 changes a.txt alone: c8's
# claim calls none of the four (they log each call), waits on nothing and writes its claim (held, its files) and its
# change (.cpatch, its staged diff) as before. A failed read of the card records still fails the claim and writes none. Then c7 holds
# a.txt too: c8's claim fits the two changes again (together() with c7's .cpatch): it waits on nothing while c7's
# change fits with its own, and on c7 when they clash. Bug: a peer helper logged in the first claim, or no fit after.
t_claimapart() {
  setup '[]'; seq 20 > "$R/a.txt"; echo b > "$R/b.txt"; git -C "$R" add b.txt; git -C "$R" commit -qam "a longer a.txt, and b.txt"
  local n c=$T/$CASE/cards out; mkdir -p "$c"
  for n in 7 8; do
    git -C "$R" worktree add -q "$c/c$n-$n" -b "card-$n" main || fail "the worktree of c$n-$n"
    echo "{\"card\":\"c$n-$n\",\"issue\":$n,\"step\":\"picked\"}" >> "$ST/cards.jsonl"
  done
  sed -i "1s/1/card8/" "$c/c8-8/a.txt"; git -C "$c/c8-8" add -A
  # c7's two changes of a.txt, its .cpatch in turn below: line 20 (fits with c8's line 1), then line 1 (clashes).
  sed -i "20s/20/card7/" "$c/c7-7/a.txt"; git -C "$c/c7-7" add a.txt; git -C "$c/c7-7" diff --cached --binary --no-renames > "$c/fit.patch"
  seq 20 | sed "1s/1/card7/" > "$c/c7-7/a.txt"; git -C "$c/c7-7" add a.txt; git -C "$c/c7-7" diff --cached --binary --no-renames > "$c/clash.patch"
  echo "{\"pid\":$$,\"paths\":[\"b.txt\"],\"held\":true}" > "$c/c7-7.claim"
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'cd "$R" || exit 3
    for f in together ready readyrows readysince; do
      eval "$(declare -f "$f" | sed "1s/^$f /real_$f /")"; eval "$f() { echo $f >> \"\$CARDS/peer.calls\"; real_$f \"\$@\"; }"
    done
    ( stdb() { return 1; }; locked claim c8-8 "$CARDS/c8-8" $$ ) && echo "records: claimed" || echo "records: failed"
    [ ! -e "$CARDS/c8-8.claim" ] || echo "records: wrote a claim"
    w=$(locked claim c8-8 "$CARDS/c8-8" $$) || exit 4; echo "apart: ${w:-none}"
    echo "apart calls: $(sort -u "$CARDS/peer.calls" 2>/dev/null | tr "\n" " ")"; rm -f "$CARDS/peer.calls"
    echo "apart claim: $(jq -c "{held, paths}" "$CARDS/c8-8.claim") $(git -C "$CARDS/c8-8" diff --cached --binary --no-renames | cmp -s - "$CARDS/c8-8.cpatch" && echo same)"
    echo "{\"pid\":$$,\"paths\":[\"a.txt\",\"b.txt\"],\"held\":true}" > "$CARDS/c7-7.claim"
    cp "$CARDS/fit.patch" "$CARDS/c7-7.cpatch"; w=$(locked claim c8-8 "$CARDS/c8-8" $$) || exit 4; echo "fit: ${w:-none}"
    cp "$CARDS/clash.patch" "$CARDS/c7-7.cpatch"; w=$(locked claim c8-8 "$CARDS/c8-8" $$) || exit 4; echo "shared: $(jq -r .on <<<"$w")"
    echo "shared calls: $(sort -u "$CARDS/peer.calls" | tr "\n" " ")"
    # A fix drops the only shared file, but the saved waiter used to trigger ready() again.
    locked giveway c7-7 "$CARDS/c7-7" fixing || exit 5
    jq -e ".for == [\"c8-8\"]" "$CARDS/c7-7.claim" >/dev/null || exit 6
    git -C "$CARDS/c7-7" restore --staged a.txt || exit 7
    echo fixed > "$CARDS/c7-7/b.txt"; git -C "$CARDS/c7-7" add b.txt || exit 8
    : > "$CARDS/peer.calls"
    w=$(locked claim c7-7 "$CARDS/c7-7" $$) || exit 9
    echo "fixed: ${w:-none} calls: $(cat "$CARDS/peer.calls")"'
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && grep -qx 'records: failed' <<<"$out" && ! grep -q 'records: wrote' <<<"$out" \
    || fail "a failed read of the card records did not fail c8's claim, or a claim was written (exit $RC): $out"
  grep -qx 'apart: none' <<<"$out" && grep -qx 'apart calls: ' <<<"$out" \
    || fail "c8, sharing no file with c7, waited or ran a peer fit or ready read: $out"
  grep -qx 'apart claim: {"held":true,"paths":\["a.txt"\]} same' <<<"$out" \
    || fail "c8's claim (held, its files) or its change (.cpatch) was not written as before: $out"
  grep -qx 'fit: none' <<<"$out" \
    || fail "c8, sharing a.txt with c7 but with a change that fits with c7's (.cpatch), waited: together() did not compare them: $out"
  grep -qx 'shared: c7-7' <<<"$out" && grep -qx 'shared calls: ready readyrows readysince together ' <<<"$out" \
    || fail "c8, sharing a.txt with c7 in a change that clashes with c7's, did not take the full path and wait on c7: $out"
  grep -qx 'fixed: none calls: ' <<<"$out" || fail "c7 waited or checked a peer after its fix dropped a.txt: $out"
}

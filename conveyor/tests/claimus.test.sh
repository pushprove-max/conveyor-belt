#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases of claim() and settle() (lib/claim.sh), by direct calls under the lock (no loop run): the time claim()
# gives a wait it chooses, the peer fit it skips when no other live claim shares a file, conservative waiting when a
# peer's .cpatch is missing, and payloads over 128 KiB across the held-claim and live-wait paths.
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

# Uncontested turns used to exhaust the cap. Count a later taker once, even on a repeated claim.
t_claimemptyturn() {
  setup '[]'
  fx_wt 'echo card > a.txt' a.txt old
  local other=$T/$CASE/cards/c8-8
  git -C "$R" worktree add -q --detach "$other" main || fail "peer worktree"
  echo peer > "$other/a.txt"; git -C "$other" add a.txt
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'cd "$R" || exit 3
    locked claim c7 "$FXWT" $$ && locked giveway c7 "$FXWT" || exit 4
    jq -e ".away and .gave == 0" "$FXWT.claim" || exit 5
    locked claim c8-8 "$CARDS/c8-8" $$ && locked claim c8-8 "$CARDS/c8-8" $$ || exit 6
    jq -e ".to == 8 and .gave == 1" "$FXWT.claim"'
  [ "$RC" = 0 ] || fail "wrong count before or after a peer took the turn ($RC): $(cat "$T/$CASE/run.out")"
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

# Bug it catches: together() (lib/claim.sh) checks that a peer's .cpatch exists before merging it; if a missing peer
# .cpatch were treated as non-overlapping instead of a conservative overlap, a contested claim would skip waiting and
# proceed unsafely while the peer still holds the file. c7 edits line 20 of a.txt and c8 edits line 1 (changes that
# merge cleanly when c7.cpatch is present). With c7.cpatch present c8 does not wait; once c7.cpatch is removed, c8's
# contested claim waits on c7 (held: false) until c7 releases its claim, after which c8 holds a.txt.
t_claimnopatch() {
  setup '[]'; seq 20 > "$R/a.txt"; git -C "$R" commit -qam "a longer a.txt"
  local n c=$T/$CASE/cards out; mkdir -p "$c"
  for n in 7 8; do
    git -C "$R" worktree add -q "$c/c$n-$n" -b "card-$n" main || fail "the worktree of c$n-$n"
    echo "{\"card\":\"c$n-$n\",\"issue\":$n,\"step\":\"picked\"}" >> "$ST/cards.jsonl"
  done
  sed -i "20s/20/card7/" "$c/c7-7/a.txt"; git -C "$c/c7-7" add a.txt
  sed -i "1s/1/card8/" "$c/c8-8/a.txt"; git -C "$c/c8-8" add a.txt
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'cd "$R" || exit 3
    w=$(locked claim c7-7 "$CARDS/c7-7" $$) || exit 4; echo "c7: ${w:-none}"
    w=$(locked claim c8-8 "$CARDS/c8-8" $$) || exit 5; echo "withpatch: ${w:-none}"
    rm -f "$CARDS/c8-8.claim" "$CARDS/c8-8.cpatch" "$CARDS/c7-7.cpatch"
    w=$(locked claim c8-8 "$CARDS/c8-8" $$) || exit 6
    echo "nopatch: $(jq -c "{on, paths}" <<<"$w") claim: $(jq -c "{held, on, paths}" "$CARDS/c8-8.claim")"
    rm -f "$CARDS/c7-7.claim"
    w=$(locked claim c8-8 "$CARDS/c8-8" $$) || exit 7
    echo "released: ${w:-none} claim: $(jq -c "{held, paths}" "$CARDS/c8-8.claim")"'
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && grep -qx 'c7: none' <<<"$out" && grep -qx 'withpatch: none' <<<"$out" \
    || fail "c7 did not hold a.txt or c8 waited even with c7's fitting .cpatch present (exit $RC): $out"
  grep -qx 'nopatch: {"on":"c7-7","paths":\["a.txt"\]} claim: {"held":false,"on":"c7-7","paths":\["a.txt"\]}' <<<"$out" \
    || fail "c8 did not wait conservatively on c7 when c7's .cpatch was missing: $out"
  grep -qx 'released: none claim: {"held":true,"paths":\["a.txt"\]}' <<<"$out" \
    || fail "c8 did not claim and hold a.txt after c7 released its claim: $out"
}

# Bug it catches (#1574): claim() and settle() (lib/claim.sh) keep file lists, claims and waits on stdin or process-
# substituted files into Python (pylib/claim/state.py) and jq; passing any of them as a CLI argument fails execve on
# Linux over 131,072 bytes (128 KiB). Both c7 and c8 stage a conflicting edit to a.txt plus 450 long-path files (451
# paths, >131,072 bytes as JSON). c7 exercises the real held-claim path via settle() and a re-claim (--rawfile cl), then c8
# exercises the real live-wait path via settle() calling the real claim() (no mock) and writing c8-8.live.
t_claimbig() {
  setup '[]'; seq 20 > "$R/a.txt"; git -C "$R" commit -qam "a longer a.txt"
  local n c=$T/$CASE/cards seg dir out pb wb lb so; mkdir -p "$c"
  seg=$(printf '%0100d' 0 | tr 0 x); dir="d/$seg/$seg/$seg"
  for n in 7 8; do
    git -C "$R" worktree add -q "$c/c$n-$n" -b "card-$n" main || fail "the worktree of c$n-$n"
    echo "{\"card\":\"c$n-$n\",\"issue\":$n,\"step\":\"picked\"}" >> "$ST/cards.jsonl"
    sed -i "1s/1/card$n/" "$c/c$n-$n/a.txt"
    mkdir -p "$c/c$n-$n/$dir" && (cd "$c/c$n-$n/$dir" && touch f{000..449}) || fail "the 450 files of c$n-$n"
    git -C "$c/c$n-$n" add -A || fail "staging the 451 files of c$n-$n"
  done
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'cd "$R" || exit 3
    caught="" waitsec=0 behind="[]" parsecheck=""
    settle c7-7 7 "$CARDS/c7-7" "" land "{}" || exit 4
    w=$(locked claim c7-7 "$CARDS/c7-7" $$) || exit 5; echo "reclaim: ${w:-none}"
    ( caught="" waitsec=0 behind="[]" parsecheck=""; began() { :; }; sleep() { exit 0; }
      settle c8-8 8 "$CARDS/c8-8" "" land "{}" > "$CARDS/settle.out" ) || exit 6'
  out=$(head -c 500 "$T/$CASE/run.out")
  [ "$RC" = 0 ] && grep -qx 'reclaim: none' <<<"$out" \
    || fail "held-claim or live-wait path failed on a >131,072-byte payload (exit $RC): $out"
  pb=$(jq -c .paths "$c/c7-7.claim" 2>/dev/null | wc -c)
  [ "$pb" -gt 131072 ] && jq -e '.held == true and (.paths | length) == 451' "$c/c7-7.claim" >/dev/null 2>&1 \
    || fail "c7 held-claim did not keep all 451 paths over 131,072 bytes ($pb bytes): $(head -c 300 "$c/c7-7.claim" 2>&1)"
  wb=$(wc -c < "$c/c8-8.claim" 2>/dev/null || echo 0)
  [ "$wb" -gt 131072 ] && jq -e '.held == false and .on == "c7-7" and (.paths | length) == 451' "$c/c8-8.claim" >/dev/null 2>&1 \
    || fail "c8 contested claim did not wait on c7 with all 451 paths over 131,072 bytes ($wb bytes): $(head -c 300 "$c/c8-8.claim" 2>&1)"
  lb=$(jq -c .waits "$c/c8-8.live" 2>/dev/null | wc -c)
  [ "$lb" -gt 131072 ] && jq -e '.waits.on == "c7-7" and (.waits.paths | length) == 451 and (.waits.us | type == "number" and . > 1e15)' "$c/c8-8.live" >/dev/null 2>&1 \
    || fail "settle() did not write c8's >131,072-byte live-wait record ($lb bytes): $(head -c 300 "$c/c8-8.live" 2>&1)"
  so=$(wc -c < "$c/settle.out" 2>/dev/null || echo 0)
  [ "$so" -gt 131072 ] && grep -q '^conveyor: card c8-8 waits on card c7-7, which changes the same files: ' "$c/settle.out" \
    || fail "settle() did not log c8's >131,072-byte wait line ($so bytes): $(head -c 300 "$c/settle.out" 2>&1)"
}

# Self-heals entry hb95b84151f7b. Bug it catches: in claim()'s mixed away-claim branch (lib/claim.sh), a not-ready fix
# card overlapping both an older red away claim (c1-1, waiting for main) and a newer ordinary away claim (c2-2) had its
# red away claim marked held too if the second `.red != true` check was missing, so it waited on c1-1 instead of c2-2.
t_claimredaway() {
  setup '[]'; seq 20 > "$R/a.txt"; git -C "$R" commit -qam "a longer a.txt"
  local n c=$T/$CASE/cards out; mkdir -p "$c"
  for n in 1 2 3; do
    git -C "$R" worktree add -q "$c/c$n-$n" -b "card-$n" main || fail "the worktree of c$n-$n"
    echo "{\"card\":\"c$n-$n\",\"issue\":$n,\"step\":\"picked\"}" >> "$ST/cards.jsonl"
    sed -i "1s/1/card$n/" "$c/c$n-$n/a.txt"; git -C "$c/c$n-$n" add a.txt
  done
  # Move main on line 1 so c3-3's staged change no longer fits main (notready=1, $n == 1).
  sed -i '1s/1/main/' "$R/a.txt"; git -C "$R" commit -qam "move main on line 1"
  git -C "$c/c1-1" diff --cached --binary --no-renames > "$c/c1-1.cpatch"
  git -C "$c/c2-2" diff --cached --binary --no-renames > "$c/c2-2.cpatch"
  echo "{\"pid\":$$,\"paths\":[\"a.txt\"],\"held\":false,\"away\":true,\"back\":false,\"red\":true}" > "$c/c1-1.claim"
  echo "{\"pid\":$$,\"paths\":[\"a.txt\"],\"held\":false,\"away\":true,\"back\":false,\"red\":false}" > "$c/c2-2.claim"
  # shellcheck disable=SC2016 # expanded in the engine's shell
  fx_in 'cd "$R" || exit 3; locked claim c3-3 "$CARDS/c3-3" $$'
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ "$(jq -r .on <<<"$out" 2>/dev/null)" = "c2-2" ] \
    || fail "not-ready c3-3 overlapping older red away c1-1 and newer plain away c2-2 did not wait on c2-2 (exit $RC): $out"
}

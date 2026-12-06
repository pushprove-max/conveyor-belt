#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: a ready card lands first (the owner, 2026-11-18). A card whose review gave a GO and whose tests passed
# never waits on a card that changes the same files and is behind it (still in its tests or its fix); of two ready
# cards, the one ready first lands first. The card behind is fitted onto main with the change that landed.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
# t_readyclaim has the per-file fixture (lib.sh, filemode()).

# Bug: a card that passed its review and its tests waited at its claim on a card that held the same files and was
# still in its tests (#326 waited over 2 hours so), because that card was picked first. claim() as the engine has it:
# #8, tested, goes past #7, which holds a.txt untested, and #7 is marked fit (not reviewed again only for that, was);
# #7 then waits on #8 and claims once #8 landed. Gone past by an ordered card instead, #7 is reviewed again (was).
# #8 does not go past an ordered #7, nor before #7 when #7's tests passed first. Of two waiting ready cards, the one
# ready first goes first, though picked second.
t_readyclaim() {
  setup '[]'; seq 20 > "$R/a.txt"; git -C "$R" commit -qam "a longer a.txt"
  CARDS=$T/$CASE/cards; mkdir -p "$CARDS"
  for n in 7 8; do
    git -C "$R" worktree add -q "$CARDS/c$n-$n" -b "card-$n" main
    echo "{\"card\":\"c$n-$n\",\"issue\":$n,\"step\":\"picked\"}" >> "$ST/cards.jsonl"
  done
  sed -i 1s/1/seven/ "$CARDS/c7-7/a.txt"; git -C "$CARDS/c7-7" add -A
  sed -i 1s/1/eight/ "$CARDS/c8-8/a.txt"; git -C "$CARDS/c8-8" add -A
  eval "$(sed -n '/^claim() {/,/^}/p; /^claimline() {/,/^}/p; /^readyrows() {/,/^}/p; /^together() {/,/^}/p; /^ready() {/,/^}/p; /^fits() {/,/^}/p; /^merge3() {/,/^}/p; /^cardpatch() {/p; /^tested() {/,/} # <worktree>$/p; /^readyput() {/,/^}/p; /^testedhere() {/p; /^readysince() {/,/^}/p' "$SRC/lib/claim.sh")"
  eval "$(sed -n '/^PYMOD=/,/^import runpy/p; /^stdbrpc() {/,/^}/p; /^declare -A ASKED_K/p; /^stdb() {/,/^}/p' "$SRC/lib/records.sh")"
  # shellcheck disable=SC2034 # CODE is read by stdb(), for the folder state.py is in
  local HERE=$SRC CODE=$SRC GIVEWAY=3 w
  ctl() { cat "$ST/control.json"; }
  cl() { (cd "$R" && STATE=$ST/cards.jsonl BRANCH=main claim "c$1-$1" "$CARDS/c$1-$1" $$); } # <issue>
  set7() { echo "{\"pid\":$$,\"paths\":[\"a.txt\"],$1}" > "$CARDS/c7-7.claim"; } # <the rest of #7's claim>
  pass() { echo "{\"issue\":$1}" > "$CARDS/c$1-$1.ready"; (cd "$R" && tested "$CARDS/c$1-$1") && jq -c --argjson s "$2" '.since = $s' "$CARDS/c$1-$1.ready" > "$STUB/r" && mv "$STUB/r" "$CARDS/c$1-$1.ready"; } # <issue> <since>
  order() { jq -c --argjson o "$1" '.order = $o' "$ST/control.json" > "$STUB/c" && mv "$STUB/c" "$ST/control.json"; } # <order json>
  set7 '"held":true'; pass 8 200; order '[7]'
  w=$(cl 8) && [ "$(jq -r .on <<<"$w")" = c7-7 ] || fail "#8, ready, went past the ordered #7: $w"
  order '[]'; pass 7 100; set7 '"held":true'
  w=$(cl 8) && [ "$(jq -r .on <<<"$w")" = c7-7 ] || fail "#8 went past #7, whose tests passed first: $w"
  rm -f "$CARDS/c7-7.ready"; set7 '"held":true'
  w=$(cl 8) && [ -z "$w" ] && [ "$(jq -c .held "$CARDS/c8-8.claim")" = true ] || fail "#8, ready, waited on #7, still in its tests: $w"
  [ "$(jq -c '[.passed, .fit]' "$CARDS/c7-7.claim")" = '[true,true]' ] || fail "#7 was not marked gone past by a ready card: $(cat "$CARDS/c7-7.claim")"
  w=$(cl 7) && [ "$(jq -r .on <<<"$w")" = c8-8 ] && [ "$(jq -c '[.held, .passed, .fit]' "$CARDS/c7-7.claim")" = '[false,true,true]' ] \
    || fail "#7 did not wait on #8 at its next claim, still marked fit: $w $(cat "$CARDS/c7-7.claim")"
  echo '{"card":"c8-8","issue":8,"step":"landed"}' >> "$ST/cards.jsonl"
  w=$(cl 7) && [ -z "$w" ] && [ "$(jq -c '[.held, .was]' "$CARDS/c7-7.claim")" = '[true,false]' ] \
    || fail "#7, gone past by a ready card only, did not claim once #8 landed, or is to be reviewed again for it: $w $(cat "$CARDS/c7-7.claim")"
  # Gone past by an ordered card, #7 is reviewed again, as before.
  sed -i '$d' "$ST/cards.jsonl"; rm -f "$CARDS/c8-8.ready"; set7 '"held":true'; order '[8]'
  w=$(cl 8) && [ -z "$w" ] && [ "$(jq -c '[.passed, .fit]' "$CARDS/c7-7.claim")" = '[true,null]' ] || fail "the ordered #8 did not go past #7, or marked it fit: $w $(cat "$CARDS/c7-7.claim")"
  echo '{"card":"c8-8","issue":8,"step":"landed"}' >> "$ST/cards.jsonl"
  w=$(cl 7) && [ "$(jq -c .was "$CARDS/c7-7.claim")" = true ] || fail "#7, gone past by the ordered #8, is not to be reviewed again: $(cat "$CARDS/c7-7.claim")"
  # Both wait, ready: #8, ready first, goes first, though #7 was picked first.
  sed -i '$d' "$ST/cards.jsonl"; order '[]'; pass 8 100; pass 7 200
  set7 '"held":false'; echo "{\"pid\":$$,\"paths\":[\"a.txt\"],\"held\":false}" > "$CARDS/c8-8.claim"
  w=$(cl 7) && [ "$(jq -r .on <<<"$w")" = c8-8 ] || fail "#7, ready after #8, did not wait on it: $w"
  w=$(cl 8) && [ -z "$w" ] || fail "#8, ready first, waited on #7: $w"
  # Bug (#2947): #7 tested first, #8 tested later, both waiting; then a card lands on line 1 of a.txt, so neither
  # change fits main. Each read itself as untested (its change off main) and the other as tested, and each waited on
  # the other for good. Both read each other's place the same way now: #7, the older pick, claims, and #8 waits on it.
  pass 7 100; pass 8 200; sed -i 1s/1/main1/ "$R/a.txt"; git -C "$R" commit -qam "main changes line 1"
  set7 '"held":false'; echo "{\"pid\":$$,\"paths\":[\"a.txt\"],\"held\":false}" > "$CARDS/c8-8.claim"
  w=$(cl 8) && [ "$(jq -r .on <<<"$w")" = c7-7 ] || fail "#8, its change off main, did not wait on the older #7: $w"
  w=$(cl 7) && [ -z "$w" ] && [ "$(jq -c .held "$CARDS/c7-7.claim")" = true ] || fail "#7, its change off main, waited on #8, which waits on #7: $w"
  w=$(cl 8) && [ "$(jq -r .on <<<"$w")" = c7-7 ] || fail "#8 did not wait on #7, which holds a.txt: $w"
}

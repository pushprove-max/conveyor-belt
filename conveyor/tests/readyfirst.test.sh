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
# t_readyclaim has the per-file fixture (lib.sh, filemode()). The cases of refitsetup keep the old one: main moves
# during the card's tests, and they count its test runs after that ($STUB/again).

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
  eval "$(sed -n '/^claim() {/,/^}/p; /^claimstate() {/,/^}/p; /^claimread() {/p; /^claimline() {/,/^}/p; /^readyrows() {/,/^}/p; /^together() {/,/^}/p; /^ready() {/,/^}/p; /^fits() {/,/^}/p; /^merge3() {/,/^}/p; /^cardpatch() {/p; /^tested() {/,/} # <worktree>$/p; /^readyput() {/,/^}/p; /^testedhere() {/p; /^readysince() {/,/^}/p' "$SRC/lib/claim.sh")"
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
  # A README clash must not demote tested #8 behind an untested holder.
  echo card > "$CARDS/c8-8/README.md"; git -C "$CARDS/c8-8" add README.md
  echo main > "$R/README.md"; git -C "$R" add README.md; git -C "$R" commit -qm "main adds README"
  rm -f "$CARDS/c7-7.ready"; set7 '"held":true'; pass 8 200
  w=$(cl 8) && [ -z "$w" ] && jq -e '.fit' "$CARDS/c7-7.claim" >/dev/null || fail "README demoted #8: $w"
  # Bug (#2947): #7 tested first, #8 tested later, both waiting; then a card lands on line 1 of a.txt, so neither
  # change fits main. Each read itself as untested (its change off main) and the other as tested, and each waited on
  # the other for good. Both read each other's place the same way now: #7, the older pick, claims, and #8 waits on it.
  pass 7 100; pass 8 200; sed -i 1s/1/main1/ "$R/a.txt"; git -C "$R" commit -qam "main changes line 1"
  set7 '"held":false'; echo "{\"pid\":$$,\"paths\":[\"a.txt\"],\"held\":false}" > "$CARDS/c8-8.claim"
  w=$(cl 8) && [ "$(jq -r .on <<<"$w")" = c7-7 ] || fail "#8, its change off main, did not wait on the older #7: $w"
  w=$(cl 7) && [ -z "$w" ] && [ "$(jq -c .held "$CARDS/c7-7.claim")" = true ] || fail "#7, its change off main, waited on #8, which waits on #7: $w"
  w=$(cl 8) && [ "$(jq -r .on <<<"$w")" = c7-7 ] || fail "#8 did not wait on #7, which holds a.txt: $w"
  # Main still conflicts with #8. A peer editing line 20 must not block it even while away.
  seq 20 | sed '20s/20/seven/' > "$CARDS/c7-7/a.txt"; git -C "$CARDS/c7-7" add a.txt
  git -C "$CARDS/c7-7" diff --cached --binary > "$CARDS/c7-7.cpatch"
  set7 '"held":false,"away":true'
  w=$(cl 8) && [ -z "$w" ] && jq -e '.held' "$CARDS/c8-8.claim" >/dev/null || fail "#8 waited on a distant edit: $w"
}

# One card, #7 (GO), changes line 20 of a.txt; s.test.sh, a file of main, is its test file (the links). Its first test
# run after its review moves main (<move>: shell text run in main's checkout, then committed), so main has moved when
# #7 comes to land, and its change is fitted onto main there. Each test run after that move writes a line to
# $STUB/again; each review after it writes main's log to $STUB/main-at-review. A session told of a landing conflict
# keeps its brief ($STUB/fit) and puts #7's change on main again.
refitsetup() { # <move>
  setup "[$(issue 7 2026-01-01)]"; for i in 1 2 3; do echo "$GO" > "$STUB/review.$i"; done
  seq 20 > "$R/a.txt"; echo x > "$R/s.test.sh"; git -C "$R" add s.test.sh; git -C "$R" commit -qam "a longer a.txt, and s.test.sh"
  linkset '{"a.txt": ["s.test.sh"]}'
  echo '! grep -q "^# Landing conflict" "$STUB/brief" || cp "$STUB/brief" "$STUB/fit"; sed -i 20s/.*/seven/ a.txt' > "$STUB/build"
  echo '[ ! -e "$STUB/moved" ] || git -C "$R" log --format=%s > "$STUB/main-at-review"' > "$STUB/review-cmd"
  printf '%s\n' 'if [ -e "$STUB/moved" ]; then echo x >> "$STUB/again"' \
    'elif jq -e '"'"'select(.issue == 7 and .step == "review")'"'"' "$ST/cards.jsonl" > /dev/null; then' \
    "  : > \"\$STUB/moved\"; (cd \"\$R\" && $1) && git -C \"\$R\" commit -qam 'main moves under #7'; fi" > "$STUB/test-cmd"
}

# Bug it catches: a clean refit ran tests that had already passed. Main moves during #7's tests, on a line of a.txt
# apart from #7's and on s.test.sh, #7's test file: #7's change is fitted onto main with no conflict, and it lands on
# its pass (a pass stands whatever test files landed since: the owner's pick, #1777), with no second test run, no
# second review and no session.
t_refitpass() {
  refitsetup 'sed -i 5s/.*/main/ a.txt && echo y >> s.test.sh'
  # loop: only a whole run shows main moving during the Test step, then the fit and the landing that follow it
  out=$(loop run 2>&1) || fail "run exited non-zero: $out"
  [ -e "$STUB/moved" ] && [ "$(st 'select(.step == "landed") | .issue')" = 7 ] \
    || fail "#7 did not land after main moved under its tests: $(st '"\(.issue) \(.step) \(.result) \(.reason)"' | tr '\n' ,)"
  [ ! -e "$STUB/again" ] || fail "#7 ran its tests again after a clean fit onto main: $(wc -l < "$STUB/again") runs after main moved"
  [ "$(st 'select(.step == "review") | .result' | tr '\n' ,)" = "GO," ] && [ -z "$(st 'select(.step | IN("rebase", "fix")) | .step')" ] \
    || fail "#7 was reviewed again or brought onto main by a session, though its change applied there: $(st '"\(.issue) \(.step) \(.result)"' | tr '\n' ,)"
  [ "$(sed -n '5p;20p' "$R/a.txt" | tr '\n' ' ')" = "main seven " ] || fail "main does not hold both changes: $(cat "$R/a.txt")"
}

# Bug it catches: a refit whose change conflicts with main landed with no new review. Main moves during #7's tests on
# line 20 of a.txt, the line #7 changes: a session brings #7 onto main (step rebase, told the conflict), and #7 is
# reviewed again on main as it is now before it lands.
t_refitclash() {
  refitsetup 'sed -i 20s/.*/main/ a.txt'
  # loop: only a whole run shows main moving during the Test step, then the session, the second review and the landing
  out=$(loop run 2>&1) || fail "run exited non-zero: $out"
  [ "$(st 'select(.step == "rebase") | .issue')" = 7 ] && grep -q 'rebase onto main conflicts' "$STUB/fit" \
    || fail "no session brought #7 onto main: $(st '"\(.issue) \(.step) \(.result) \(.reason)"' | tr '\n' ,)"
  [ "$(st 'select(.step == "review") | .result' | tr '\n' ,)" = "GO,GO," ] && grep -qx 'main moves under #7' "$STUB/main-at-review" \
    || fail "#7 was not reviewed again on main as it moved before it landed: $(st '"\(.issue) \(.step) \(.result)"' | tr '\n' ,)"
  [ "$(st 'select(.step == "landed") | .issue')" = 7 ] && [ "$(sed -n 20p "$R/a.txt")" = seven ] \
    || fail "#7 did not land its fitted change: $(sed -n 20p "$R/a.txt"); $(st '"\(.issue) \(.step) \(.result)"' | tr '\n' ,)"
}

# Bug: a GO waited for an away NO-GO before it could run its tests. A stale GO must not win,
# and order must not block an unlisted GO just because the away NO-GO is listed.
t_claimgo() {
  ckpt after_build
  local other=$T/$CASE/cards/c8-8
  git -C "$R" worktree add -q --detach "$other" main || fail "peer worktree"
  echo peer >> "$other/a.txt"; git -C "$other" add a.txt
  echo main >> "$R/a.txt"; git -C "$R" commit -qam "main conflicts with both changes"
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'cd "$R" || exit 3
    c=c7 n=7 wt=$FXWT issue="{}" sprompt="" br="" parsecheck="" tmain="" away=""
    peer=$CARDS/c8-8
    record c8-8 8 picked ok "{}" && locked claim c8-8 "$peer" $$ && locked giveway c8-8 "$peer" || exit 4
    reviewpatch() { record "$1" "$2" review "$3" "{\"patch\":\"$(cardpatch "$4")\"}"; }
    waits8() { locked claim c7 "$wt" $$ | jq -e ".on == \"c8-8\""; }
    reviewpatch c8-8 8 GO "$peer" && reviewpatch c7 7 GO "$wt" && waits8 || exit 5
    reviewpatch c8-8 8 NO-GO "$peer" || exit 6
    echo fix >> "$wt/a.txt"; git -C "$wt" add a.txt
    waits8 || exit 7
    reviewpatch c7 7 GO "$wt" || exit 8
    ordered() { jq --argjson o "$1" ".order = \$o" "$ST/control.json" > "$STUB/c" && mv "$STUB/c" "$ST/control.json"; }
    ordered "[8,7]" && waits8 || exit 10
    ordered "[8]" && w=$(locked claim c7 "$wt" $$) && [ -z "$w" ] && jq -e ".held" "$wt.claim" || exit 13
    ordered "[7,8]" && w=$(locked claim c7 "$wt" $$) && [ -z "$w" ] || exit 11
    # Main drops the conflict before the Test step. Observe the test dispatch while c7 holds the files.
    git revert --no-edit HEAD || exit 12
    mergeparse() { :; }; lintgate() { :; }; contractgate() { :; }; pushgate() { :; }
    checks() { :; }; cardcheck() { :; }; mainredhold() { return 9; }
    tests() { jq -e ".held" "$1.claim" && grep -qx fix "$1/a.txt" && echo dispatched; }
    slowtests() { :; }; zerobounce() { return 1; }
    cardtest
    locked claim c8-8 "$peer" $$ | jq -e ".on == \"c7\""'
  [ "$RC" = 0 ] && [ "$(grep -cx dispatched "$T/$CASE/run.out")" = 1 ] \
    || fail "wrong GO order, Test dispatch or returning claim (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (self-heals): a card not ready (the main-red fix card) whose files a card away to be fitted (#7) and a
# card away red, waiting for main (#8), both hold waited on #8 too: claim() held every claim away, not only those not
# red. Each card changes line 1 of a.txt, so no two apply together, and main then changes it too, so #9's change no
# longer fits main. #8 is picked first, so a claim that held it waits on #8 (the first pick of one rank), and the right
# claim waits on #7 alone.
t_claimawayred() {
  local n c=$T/$CASE/cards
  setup '[]'; seq 20 > "$R/a.txt"; git -C "$R" commit -qam "a longer a.txt"; mkdir -p "$c"
  for n in 8 7 9; do
    git -C "$R" worktree add -q "$c/c$n-$n" -b "card-$n" main && sed -i "1s/.*/card$n/" "$c/c$n-$n/a.txt" && git -C "$c/c$n-$n" add -A \
      || fail "card $n's change could not be staged"
    echo "{\"card\":\"c$n-$n\",\"issue\":$n,\"step\":\"picked\"}" >> "$ST/cards.jsonl"
  done
  sed -i 1s/.*/main/ "$R/a.txt" && git -C "$R" commit -qam "main changes line 1" || fail "main did not move" # #9 is not ready (ready())
  echo "{\"pid\":$$,\"paths\":[\"a.txt\"],\"held\":false,\"away\":true,\"red\":true,\"gave\":1,\"for\":[]}" > "$c/c8-8.claim"
  echo "{\"pid\":$$,\"paths\":[\"a.txt\"],\"held\":false,\"away\":true,\"gave\":1,\"for\":[]}" > "$c/c7-7.claim"
  fx_in "cd \"\$R\" && claim c9-9 '$c/c9-9' $$"
  [ "$RC" = 0 ] && [ "$(jq -r .on "$T/$CASE/run.out")" = c7-7 ] \
    || fail "#9, not ready, did not wait on #7 alone, away to be fitted, while #8 waits for main: exit $RC, $(cat "$T/$CASE/run.out")"
}

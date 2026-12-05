#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the same-file rule.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
# The cases call the engine's functions on card worktrees made here, with no loop run: claim() in the case's own shell
# (sfclaim, as readyfirst.test.sh's t_readyclaim loads it), and settle(), land(), urgent() and pick() in the engine
# shell (fx_in, lib.sh).

# sfcard <issue> <change>: card c<issue>-<issue>'s worktree on main, <change> made in it and staged, its picked line
# in the card records.
sfcard() {
  CARDS=$T/$CASE/cards; mkdir -p "$CARDS"
  git -C "$R" worktree add -q --detach "$CARDS/c$1-$1" main && (cd "$CARDS/c$1-$1" && eval "$2") && git -C "$CARDS/c$1-$1" add -A \
    || fail "the change of card $1 could not be staged"
  landed "$1" | jq -c --arg c "c$1-$1" '.card = $c | .step = "picked"' >> "$ST/cards.jsonl"
}
# claim() and what it calls (lib/claim.sh), with stdb() (lib/records.sh), in the case's shell. cl <issue>: that card's
# claim, under this shell's pid (alive), printing what it waits on ({"on": ...}), nothing when it holds its files.
sfclaim() {
  eval "$(sed -n '/^claim() {/,/^}/p; /^claimline() {/,/^}/p; /^readyrows() {/,/^}/p; /^together() {/,/^}/p; /^ready() {/,/^}/p; /^fits() {/,/^}/p; /^merge3() {/,/^}/p; /^cardpatch() {/p; /^tested() {/,/} # <worktree>$/p; /^readyput() {/,/^}/p; /^testedhere() {/p; /^readysince() {/,/^}/p; /^bpid() {/,/^}/p; /^turnq() {/,/^}/p' "$SRC/lib/claim.sh")"
  packget() { printf -v "$2" 1; } # for turnq(): the test pack's landBatch, batches off
  eval "$(sed -n '/^PYMOD=/,/^import runpy/p; /^stdbrpc() {/,/^}/p; /^stdb() {/,/^}/p' "$SRC/lib/records.sh")"
  # shellcheck disable=SC2034 # read by stdb(): its answers, and the folder state.py is in (CODE)
  declare -gA ASKED_K=() ASKED_V=() && HERE=$SRC CODE=$SRC
  ctl() { cat "$ST/control.json"; }
  # Defined here, in the case's shell, not at the top of this file: the runner sources every case file into one shell,
  # and a top-level order() would replace deps.test.sh's.
  cl() { (cd "$R" && STATE=$ST/cards.jsonl BRANCH=main claim "c$1-$1" "$CARDS/c$1-$1" $$); } # <issue>
  order() { jq -c --argjson o "$1" '.order = $o' "$ST/control.json" > "$STUB/c" && mv "$STUB/c" "$ST/control.json"; } # <order json>
}
# gone <issue> [<change>]: card <issue> landed: its change (or <change>, made in main's checkout, as a session fitted
# it there) committed on main, its landed line written, its claim gone with it.
gone() {
  # setup() copies main with no git run, so its index keeps the fixture's file stats until a refresh, and apply --index
  # refuses a file whose stats do not match ("does not match index").
  git -C "$R" update-index -q --refresh > /dev/null || :
  if [ -n "${2:-}" ]; then (cd "$R" && eval "$2") && git -C "$R" add -A; else git -C "$CARDS/c$1-$1" diff --cached --binary | git -C "$R" apply --index; fi \
    && git -C "$R" commit -qm "title $1 (#$1)" || fail "the change of card $1 could not land"
  landed "$1" | jq -c --arg c "c$1-$1" '.card = $c' >> "$ST/cards.jsonl"; rm -f "$CARDS/c$1-$1.claim" "$CARDS/c$1-$1.cpatch"
}
# sfsettle <issue>: settle() of card <issue> at its landing step, as card() calls it, in the engine shell (fx_in), with
# card()'s caught set to $SFCAUGHT; run.out ends with "settle: <its exit>". Each look of a wait sleeps the live
# record's seconds: here sleep() counts the looks (SLEPT) and calls atlook() at each instead, to do what the case needs
# done during the wait (the holder lands); a wait of over 10 looks ends the call (exit 8).
atlook() { :; }
# sfsleep: what sleep() does in sfsettle's engine shell (sleep() calls it, so its caller's caller is settle()).
sfsleep() {
  [ "${FUNCNAME[2]}" = settle ] || { command sleep "$@"; return; } # sleep: a sleep outside settle() is the real one
  SLEPT=$((SLEPT + 1)); [ "$SLEPT" -le 10 ] || exit 8; atlook
}
sfsettle() {
  # shellcheck disable=SC2034 # read by the commands fx_in runs
  SFN=$1
  fx_in 'cd "$R" || exit 9; caught=${SFCAUGHT:-} waitsec=0 behind="[]" parsecheck="" SLEPT=0
    sleep() { sfsleep "$@"; }
    settle "c$SFN-$SFN" "$SFN" "$CARDS/c$SFN-$SFN" "Build the issue." land "$(issue "$SFN" 2026-01-01)"; echo "settle: $?"'
}
sfout() { tail -n 1 "$T/$CASE/run.out"; }
# sfheld <issue>: sfsettle, with sleep() in caphold() (lib/cardland.sh) a stand-in for the loop's turn: it says "held"
# and lets the card go as capfree() does when no other card counts at cap 1. A hold of over 3 looks ends the call (exit 7).
sfheld() {
  # shellcheck disable=SC2034 # read by the commands fx_in runs
  SFN=$1
  # LOOPCARD: the card is the loop's (cardrun(), lib/run.sh), so it waits for room (caphold()).
  fx_in 'cd "$R" || exit 9; caught="" waitsec=0 behind="[]" parsecheck="" SLEPT=0 HELD=0 LOOPCARD=1
    sleep() { [ "${FUNCNAME[1]}" = caphold ] || { sfsleep "$@"; return; }
      HELD=$((HELD + 1)); [ $HELD -le 3 ] || exit 7; echo held; capfree "$BASHPID c$SFN-$SFN" 1; }
    settle "c$SFN-$SFN" "$SFN" "$CARDS/c$SFN-$SFN" "Build the issue." land "$(issue "$SFN" 2026-01-01)"; echo "settle: $?"'
}
SFHELD='conveyor: card c8-8 waited on another card; it waits for room under the card cap before it works again'

# Bug it catches (E1 of a follow-up of issue 1538): at cap 1, #8 waits on #7 at its claim, so the loop's turn leaves it
# out of its count (capfree(), lib/cardland.sh) and lets held card c9-9 go in its slot. When #8's wait ended, it went on
# at once, beside c9-9: two cards worked at cap 1. capfree() marks #8 "owed" as it lets c9-9 go, and #8 waits for room
# when its wait ends (capowed()). The turn is capfree() called at the first look of the wait; #7 lands at the second.
t_samefileowed() {
  setup '[]'; sfclaim; sfcard 7 'echo seven >> a.txt'; sfcard 8 'echo eight >> a.txt'
  [ -z "$(cl 7)" ] || fail "#7 waited with no other claim"
  : > "$CARDS/c9-9.capheld"
  atlook() {
    [ "$SLEPT" != 1 ] || { capfree "$BASHPID c8-8"$'\n'"$BASHPID c9-9" 1; cp "$CARDS/c8-8.capheld" "$STUB/owed" 2>/dev/null; [ ! -e "$CARDS/c9-9.capheld" ] || : > "$STUB/stillheld"; }
    [ "$SLEPT" != 2 ] || gone 7 'echo other > other.txt'
  }
  sfheld 8
  [ ! -e "$STUB/stillheld" ] && [ "$(cat "$STUB/owed" 2>/dev/null)" = owed ] \
    || fail "capfree at cap 1, #8 waiting on #7 at its claim and c9-9 held: c9-9 was not let go, or #8 was not marked owed ($(cat "$STUB/owed" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
  [ "$(sfout)" = "settle: 0" ] && grep -qx "$SFHELD" "$T/$CASE/run.out" && [ "$(grep -A1 -x "$SFHELD" "$T/$CASE/run.out" | tail -n 1)" = held ] \
    || fail "settle of #8, owed, after its wait on #7: it did not wait for room before it went on: $(cat "$T/$CASE/run.out")"
  [ ! -e "$CARDS/c8-8.capheld" ] && [ ! -e "$CARDS/c8-8.idle" ] || fail "#8's hold marks stayed after it was let go: $(ls "$CARDS")"
}

# Bug it catches (E1 of a follow-up of issue 1538): a card that waited in a batch, its slot lent to a held card
# (capfree() marks it "owed"), went to its fix at once when the batch's tests failed. It waits for room first.
t_samefileowedbatch() {
  setup '[]'; sfclaim; sfcard 8 'echo eight >> a.txt'
  echo '{"fail":1,"sec":2,"pid":0}' > "$CARDS/c8-8.batch"; echo owed > "$CARDS/c8-8.capheld"
  sfheld 8
  [ "$(sfout)" = "settle: 4" ] && grep -qx "$SFHELD" "$T/$CASE/run.out" && grep -qx held "$T/$CASE/run.out" \
    || fail "settle of #8, owed, its batch failed (batch: fail 1): it did not wait for room before its fix: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (E1 of a follow-up of issue 1538): a ready card that waits on another card at its claim, its slot lent
# to a held card (capfree() marks it "owed"), ran its product checks at once, with batches on. It waits for room first:
# the check notes whether the mark still stood when it ran.
t_samefileowedcheck() {
  setup '[]'; sfclaim; sfcard 7 'echo seven >> a.txt'; sfcard 8 'echo eight >> a.txt'
  printf '%s\n' "[ -e '$CARDS/c8-8.capheld' ] && echo early >> '$STUB/checked' || echo after >> '$STUB/checked'" > "$STUB/check"
  tune --arg c "$STUB/check" '.landBatch = 2 | .checks += [$c]'
  echo '{"issue":8,"msg":"title 8 (#8)","extra":{"waitSec":0}}' > "$CARDS/c8-8.ready"; echo owed > "$CARDS/c8-8.capheld"
  [ -z "$(cl 7)" ] || fail "#7 waited with no other claim"
  sfheld 8
  # Tested, #8 goes past #7, not ready, and settle() returns 0 (as in lintwait.test.sh's t_lintwaitskip).
  [ "$(cat "$STUB/checked" 2>/dev/null)" = after ] && grep -qx "$SFHELD" "$T/$CASE/run.out" && [ "$(sfout)" = "settle: 0" ] \
    || fail "settle of #8, owed, ready and waiting on #7 (landBatch 2): its checks did not run once, after it waited for room ($(cat "$STUB/checked" 2>/dev/null)): $(cat "$T/$CASE/run.out")"
}

# Bug: two cards in flight that change the same file both went on to land, and the second met "rebase onto main
# conflicts". The second, #8, waits at its landing claim while #7 holds a.txt, its live record naming #7 and the file,
# and says it waits once however many looks the wait takes. Once #7 has landed (during the second look) #8's patch no
# longer applies (both changed the same lines): one session, told main moved and given the card's patch, brings it
# onto main, and settle() returns 2, so it is reviewed again there.
t_samefile() {
  setup '[]'; sfclaim; sfcard 7 'echo seven >> a.txt'; sfcard 8 'echo eight >> a.txt'
  [ -z "$(cl 7)" ] || fail "#7 waited with no other claim"
  echo 'if grep -q "^# Main moved: apply the same change" "$STUB/brief"; then cp "$STUB/brief" "$STUB/caught"; printf "one\nseven\neight\n" > a.txt; fi' > "$STUB/build"
  atlook() { [ "$SLEPT" != 1 ] || cp "$CARDS/c8-8.live" "$STUB/waitlive"; [ "$SLEPT" != 2 ] || gone 7; }
  sfsettle 8
  [ "$(sfout)" = "settle: 2" ] || fail "#8 was not to be reviewed again after its wait: $(cat "$T/$CASE/run.out")"
  [ "$(jq -r .step "$STUB/waitlive" 2>/dev/null)" = land ] && [ "$(jq -r .action "$STUB/waitlive")" = "waiting on card c7-7, which changes the same files: a.txt" ] \
    && [ "$(jq -c .waits "$STUB/waitlive")" = '{"on":"c7-7","paths":["a.txt"]}' ] || fail "#8 was not shown waiting on #7 to land, with the file: $(cat "$STUB/waitlive" 2>/dev/null)"
  [ "$(grep -c 'waits on card' "$T/$CASE/run.out")" = 1 ] && grep -qx 'conveyor: card c8-8 waits on card c7-7, which changes the same files: a.txt' "$T/$CASE/run.out" \
    || fail "settle() did not say #8 waits, once: $(cat "$T/$CASE/run.out")"
  grep -q '^The file .*\.patch, made against commit [0-9a-f]*\.$' "$STUB/caught" 2>/dev/null || fail "the session after the wait was not told main moved, with the card's patch"
  [ "$(st 'select(.issue == 8) | [.step, .of // empty] | join(" ")' | tr '\n' ,)" = "picked,start land,start fix,fix,fit," ] \
    && st 'select(.issue == 8 and .step == "fix") | .reason' | grep -q '^main moved since the card' || fail "steps of #8: $(st 'select(.issue == 8) | "\(.step) \(.of // "") \(.reason)"' | tr '\n' ,)"
  [ "$(tr '\n' ' ' < "$CARDS/c8-8/a.txt")" = "one seven eight " ] && [ "$(git -C "$CARDS/c8-8" rev-parse HEAD)" = "$(git -C "$R" rev-parse main)" ] \
    || fail "#8's change was not brought onto main with #7's"
}

# claim() runs at each turn of a wait (settle()), and each jq it starts
# is paid again on every turn. #8 (its change fits main) waits on #7, which holds a.txt. On main before this fix one
# such turn started 9 jq: readysince() read each card's <worktree>.ready with a jq of its own, together() ran a jq to
# write an empty list, and the claim was written by a jq. Now 5, with the same wait and the same claim written: one
# not held names the card it waits on (on, read by orderfix()), written with no jq too (claimline()).
t_samecalls() {
  setup '[]'; sfclaim; sfcard 7 'echo seven >> a.txt'; sfcard 8 'echo eight >> a.txt'
  [ -z "$(cl 7)" ] || fail "#7 waited with no other claim"
  w=$(cl 8) && [ "$w" = '{"on":"c7-7","paths":["a.txt"]}' ] || fail "#8 did not wait on #7 at its first claim: $w"
  jq() { echo jq >> "$T/$CASE/jq"; command jq "$@"; } # each jq claim() starts, counted
  : > "$T/$CASE/jq"; w=$(cl 8); unset -f jq
  [ "$w" = '{"on":"c7-7","paths":["a.txt"]}' ] || fail "#8 did not wait on #7 at the next turn of its wait: $w"
  [ "$(cat "$CARDS/c8-8.claim")" = "{\"pid\":$$,\"paths\":[\"a.txt\"],\"held\":false,\"gave\":0,\"passed\":false,\"on\":\"c7-7\"}" ] \
    || fail "the claim #8 wrote at that turn changed: $(cat "$CARDS/c8-8.claim")"
}

# Bug: among cards waiting on a file with no holder, the older pick always went first, so an ordered card waited
# behind any older one. #6 holds a.txt and is ordered, so no card goes past it; once it lands, the ordered #9 and #8
# go before the older #7 that is not ordered, and #9, earlier in the order list, before #8.
t_samequeue() {
  setup '[]'; sfclaim; for n in 6 7 8 9; do sfcard $n "echo $n >> a.txt"; done
  [ -z "$(cl 6)" ] || fail "#6 waited with no other claim"; order '[6, 9, 8]'
  for n in 7 8 9; do w=$(cl $n) && [ "$(jq -r .on <<<"$w")" = c6-6 ] || fail "#$n went past the ordered holder #6: $w"; done
  gone 6
  w=$(cl 7) && [ "$(jq -r .on <<<"$w")" = c9-9 ] || fail "the older #7, not ordered, did not wait on the ordered #9 first: $w"
  w=$(cl 8) && [ "$(jq -r .on <<<"$w")" = c9-9 ] || fail "the ordered #8 did not wait on #9, earlier in the order list: $w"
  w=$(cl 9) && [ -z "$w" ] && [ "$(jq .held "$CARDS/c9-9.claim")" = true ] || fail "#9, first in the order list, did not claim a.txt: $w"
  gone 9 'echo 9 >> a.txt'
  w=$(cl 7) && [ "$(jq -r .on <<<"$w")" = c8-8 ] || fail "the older #7 did not wait on the ordered #8: $w"
  w=$(cl 8) && [ -z "$w" ] && [ "$(jq .held "$CARDS/c8-8.claim")" = true ] || fail "the ordered #8 did not claim a.txt before the older #7: $w"
}

# Bug: once the ordered #9 went past #7 on a.txt, both held it, and the Board told #8 it was waiting on #7 (the
# earlier claim) though the ordered #9 goes first. #8's wait must name #9.
t_sameboard() {
  setup '[]'; sfclaim; for n in 7 8 9; do sfcard $n "echo $n >> a.txt"; done
  [ -z "$(cl 7)" ] || fail "#7 waited with no other claim"; order '[9]'
  w=$(cl 9) && [ -z "$w" ] && [ "$(jq -c '[.held, .passed]' "$CARDS/c7-7.claim")" = '[true,true]' ] || fail "the ordered #9 did not go past #7: $w $(cat "$CARDS/c7-7.claim")"
  w=$(cl 8) && [ "$(jq -r .on <<<"$w")" = c9-9 ] || fail "#8 was not shown waiting on the ordered #9: $w"
}

# Bug: a card the owner ordered first sat built behind an older card that was not ordered and held the same file.
# The ordered #8 claims a.txt while #7 holds it and goes on; #7, marked passed, waits on #8 at its next claim.
t_samepast() {
  setup '[]'; sfclaim; sfcard 7 'echo seven >> a.txt'; sfcard 8 'echo eight >> a.txt'
  [ -z "$(cl 7)" ] || fail "#7 waited with no other claim"; order '[8]'
  w=$(cl 8) && [ -z "$w" ] && [ "$(jq .held "$CARDS/c8-8.claim")" = true ] || fail "the ordered #8 waited on #7: $w"
  w=$(cl 7) && [ "$(jq -c . <<<"$w")" = '{"on":"c8-8","paths":["a.txt"]}' ] && [ "$(jq -c '[.held, .passed]' "$CARDS/c7-7.claim")" = '[false,true]' ] \
    || fail "#7 did not wait on the ordered #8 at its next claim, marked passed: $w $(cat "$CARDS/c7-7.claim")"
}

# Bug: a card the ordered #8 went past landed without another review when its patch still applied to main after #8
# landed, so nobody reviewed it against #8's change. #7, passed (as claim() marks it: t_samepast), changes a.txt's
# first line and main's #8 its last: settle() fits its patch as it is and returns 2, so it is reviewed again.
t_samepastclean() {
  setup '[]'; seq 20 | sed 1s/1/one/ > "$R/a.txt"; git -C "$R" commit -qam "a longer a.txt"
  sfcard 7 'sed -i 1s/one/seven/ a.txt'; sfcard 8 'echo eight >> a.txt'
  echo "{\"pid\":$$,\"paths\":[\"a.txt\"],\"held\":true,\"passed\":true}" > "$CARDS/c7-7.claim"; gone 8
  sfsettle 7
  [ "$(sfout)" = "settle: 2" ] || fail "#7, passed by the ordered #8, was not to be reviewed again though its patch applied: $(cat "$T/$CASE/run.out")"
  [ "$(sed -n '1p;$p' "$CARDS/c7-7/a.txt" | tr '\n' ' ')" = "seven eight " ] && [ ! -e "$STUB/sessions" ] && [ "$(jq .was "$CARDS/c7-7.claim")" = true ] \
    || fail "#7's patch was not applied on main as it is, with no session: $(cat "$CARDS/c7-7.claim")"
}

# Bug: a card the ordered #8 went past landed without another review when #8 had landed and let go of a.txt before
# #7's next claim, so #7 found nobody to wait on. Its claim says it was passed (was), for settle() to review it again.
t_samepastgone() {
  setup '[]'; sfclaim; sfcard 7 'echo seven >> a.txt'; sfcard 8 'echo eight >> a.txt'
  [ -z "$(cl 7)" ] || fail "#7 waited with no other claim"; order '[8]'
  [ -z "$(cl 8)" ] || fail "the ordered #8 waited on #7"
  gone 8
  w=$(cl 7) && [ -z "$w" ] && [ "$(jq -c '[.held, .was]' "$CARDS/c7-7.claim")" = '[true,true]' ] \
    || fail "#7, passed by #8 that has landed since, is not to be reviewed again: $w $(cat "$CARDS/c7-7.claim")"
}

# Bug: a card read that no ordered card had gone past it, then, before its locked landing, the ordered #8 went past it
# and landed a change on other lines of the same file; #7's patch still applied, so it landed without another review.
# land() reads the mark again under the lock: #7, passed while at its landing step, lands nothing.
t_samepastland() {
  setup '[]'; sfcard 7 'echo seven >> a.txt'
  echo "{\"pid\":$$,\"paths\":[\"a.txt\"],\"held\":true,\"was\":false,\"passed\":true}" > "$CARDS/c7-7.claim"
  m=$(git -C "$R" rev-parse main)
  fx_in 'cd "$R" && land c7-7 7 "$CARDS/c7-7" "title 7 (#7)"; echo "land: $?"'
  [ "$(cat "$T/$CASE/run.out")" = "an ordered or ready card went past it since its claim; nothing was landed"$'\n'"land: 1" ] \
    && [ "$(git -C "$R" rev-parse main)" = "$m" ] || fail "#7 landed though an ordered card went past it: $(cat "$T/$CASE/run.out")"
}

# The owner (2026-11-12): "how do we avoid having so many cards waiting". Cards that share a file and changed
# different functions of it do not overlap: their changes apply together, so #8 claims a.txt while #7 holds it,
# neither waiting nor going past the other.
t_sameapply() {
  setup '[]'; { printf '%s\n' 'first() {' '  echo one' '}'; seq 10; printf '%s\n' 'last() {' '  echo two' '}'; } > "$R/a.txt"; git -C "$R" commit -qam "a.txt of two functions"
  sfclaim; sfcard 7 'sed -i "s/echo one/echo seven/" a.txt'; sfcard 8 'sed -i "s/echo two/echo eight/" a.txt'
  [ -z "$(cl 7)" ] || fail "#7 waited with no other claim"
  w=$(cl 8) && [ -z "$w" ] && [ "$(jq -sc 'map([.held, .paths, .passed])' "$CARDS/c7-7.claim" "$CARDS/c8-8.claim")" = '[[true,["a.txt"],null],[true,["a.txt"],null]]' ] \
    || fail "#8 waited on #7, or went past it, though their changes apply together: $w $(cat "$CARDS"/*.claim)"
}

# Bug: cards with no file in common are held to one at a time. #8 on b.txt claims while #7 holds a.txt.
t_apart() {
  setup '[]'; sfclaim; sfcard 7 'echo seven >> a.txt'; sfcard 8 'echo eight > b.txt'
  [ -z "$(cl 7)" ] || fail "#7 waited with no other claim"
  w=$(cl 8) && [ -z "$w" ] && [ "$(jq -sc 'map(.held)' "$CARDS/c7-7.claim" "$CARDS/c8-8.claim")" = '[true,true]' ] || fail "#8 waited on #7, with no file in common: $w"
}

# Bug: an older card that claimed a file after a younger card had claimed it went past its claim too, both past
# their claim on the same file. The older #7 waits at its claim on the younger #8 that holds a.txt. #8 then lands while
# #7 waits, and #7's tests had run on its change before (card()'s caught): settle() puts that change back as it was, on
# its own commit, for the landing's rebuild session to bring onto main, and returns 0.
t_sameorder() {
  setup '[]'; sfclaim; sfcard 7 'echo seven >> a.txt'; sfcard 8 'echo eight >> a.txt'
  [ -z "$(cl 8)" ] || fail "#8 waited with no other claim"
  w=$(cl 7) && [ "$(jq -c . <<<"$w")" = '{"on":"c8-8","paths":["a.txt"]}' ] || fail "the older #7 went past the younger #8's claim: $w"
  old=$(git -C "$CARDS/c7-7" rev-parse HEAD)
  atlook() { [ "$SLEPT" != 1 ] || gone 8; }
  SFCAUGHT=1 sfsettle 7
  [ "$(sfout)" = "settle: 0" ] && grep -qx 'conveyor: card c7-7 waits on card c8-8, which changes the same files: a.txt' "$T/$CASE/run.out" \
    || fail "#7 did not wait on #8, or did not go on to land: $(cat "$T/$CASE/run.out")"
  [ "$(git -C "$CARDS/c7-7" rev-parse HEAD)" = "$old" ] && [ "$(git -C "$CARDS/c7-7" diff --cached HEAD | grep -c '^+seven')" = 1 ] \
    && [ ! -e "$STUB/sessions" ] || fail "#7's change, its tests run on it, was not put back as it was for the landing's rebuild"
  # Its landing then meets the conflict with #8's change and lands nothing: that message is what starts card()'s one
  # rebuild, which brings #7 onto main and reviews it again there (port.test.sh t_rebase).
  m=$(git -C "$R" rev-parse main)
  fx_in 'cd "$R" && land c7-7 7 "$CARDS/c7-7" "title 7 (#7)"; echo "land: $?"'
  grep -q '^rebase onto main conflicts: ' "$T/$CASE/run.out" && [ "$(sfout)" = "land: 1" ] && [ "$(git -C "$R" rev-parse main)" = "$m" ] \
    || fail "#7, put back as it was, did not meet the conflict at landing for its rebuild: $(cat "$T/$CASE/run.out")"
}

# Bug: an older card holding x.txt whose fix added a.txt, while a younger card held a.txt, ignored the younger holder:
# both were past their claim on a.txt. #7 claimed x.txt alone, then #8 a.txt; #7's fix adds a.txt, and at its next
# claim #7 waits on #8 for a.txt, and once #8 lands it is brought onto main and reviewed again.
t_samelast() {
  setup '[]'; sfclaim; sfcard 7 'echo seven > x.txt'; sfcard 8 'echo eight >> a.txt'
  [ -z "$(cl 7)" ] && [ -z "$(cl 8)" ] || fail "#7 on x.txt and #8 on a.txt did not both claim"
  echo seven >> "$CARDS/c7-7/a.txt"; git -C "$CARDS/c7-7" add -A
  w=$(cl 7) && [ "$(jq -c . <<<"$w")" = '{"on":"c8-8","paths":["a.txt"]}' ] && [ "$(jq .held "$CARDS/c7-7.claim")" = false ] \
    || fail "#7, its fix adding a.txt, did not wait on #8 holding it: $w $(cat "$CARDS/c7-7.claim")"
  # #8 lands during the wait: #7's patch no longer applies, one session told main moved brings it onto main, and
  # settle() returns 2, so it is reviewed again there.
  echo 'if grep -q "^# Main moved: apply the same change" "$STUB/brief"; then printf "one\neight\nseven\n" > a.txt; echo seven > x.txt; fi' > "$STUB/build"
  atlook() { [ "$SLEPT" != 1 ] || gone 8; }
  sfsettle 7
  [ "$(sfout)" = "settle: 2" ] || fail "#7 was not to be reviewed again after #8 landed: $(cat "$T/$CASE/run.out")"
  st 'select(.issue == 7 and .step == "fix") | .reason' | grep -q '^main moved since the card' && [ "$(tr '\n' ' ' < "$CARDS/c7-7/a.txt")" = "one eight seven " ] \
    && [ "$(cat "$CARDS/c7-7/x.txt")" = seven ] && [ "$(git -C "$CARDS/c7-7" rev-parse HEAD)" = "$(git -C "$R" rev-parse main)" ] \
    || fail "no session brought #7 onto main with #8's change: $(st 'select(.issue == 7)' | tr '\n' ' ')"
}

# Bug: a card whose overlapping card landed before it claimed anything saw no claim, skipped the move onto main, and
# met "rebase onto main conflicts" at landing. At its landing claim #8 waits on nobody, its patch no longer applies to
# main, and one session brings it there; settle() returns 2, so it is reviewed again.
t_samelate() {
  setup '[]'; sfcard 7 'echo seven >> a.txt'; sfcard 8 'echo eight >> a.txt'; gone 7
  echo 'if grep -q "^# Main moved: apply the same change" "$STUB/brief"; then printf "one\nseven\neight\n" > a.txt; fi' > "$STUB/build"
  sfsettle 8
  [ "$(sfout)" = "settle: 2" ] && ! grep -q 'waits on card' "$T/$CASE/run.out" || fail "#8 was not brought onto main to be reviewed again: $(cat "$T/$CASE/run.out")"
  st 'select(.issue == 8 and .step == "fix") | .reason' | grep -q '^main moved since the card' && [ "$(tr '\n' ' ' < "$CARDS/c8-8/a.txt")" = "one seven eight " ] \
    || fail "no session brought #8 onto main: $(st 'select(.issue == 8)' | tr '\n' ' ')"
}

# The stand-ins of cardtest() (lib/cardland.sh) for the cases below, in fx_in's shell: no gate, check or batch, and the
# card's own tests note the commit they ran on in $STUB/tested.
sfteststubs() {
  lintgate() { return 0; }; contractgate() { return 0; }; pushgate() { return 0; }; checks() { :; }; treecheck() { :; }
  gather() { return 0; }; slowtests() { :; }; tests() { git -C "$1" rev-parse HEAD >> "$STUB/tested"; return 0; }
}
# Bug it catches (#1698 D1): a ready card that waited on another card's files ran its tests while it waited, on main
# as it was then; once that card landed, main had moved and it ran them again. With batches off (this case) it runs
# none while it waits. With batches on it still does, as a batch takes only cards whose own tests passed
# (budgetwait.test.sh). #8 (ready, a.txt)
# waits on #7, which holds a.txt, through three looks, the real settle() and claim(); #7 lands at the second look. Then
# #8's Test step (the real cardtest(), as cardlanding() calls it after settle()) runs its tests once, on main after #7.
t_samewaitonce() {
  setup '[]'; sfclaim; sfcard 7 'echo seven >> a.txt'; sfcard 8 'echo eight >> a.txt'
  tune '.landBatch = 1'
  echo '{"issue":8,"msg":"title 8 (#8)","extra":{"waitSec":0}}' > "$CARDS/c8-8.ready"
  [ -z "$(cl 7)" ] || fail "#7 waited with no other claim"
  atlook() { [ "$SLEPT" != 2 ] || { cp "$STUB/tested" "$STUB/inwait" 2>/dev/null; gone 7 'echo other > other.txt'; }; }
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  fx_in 'cd "$R" || exit 9; c=c8-8 n=8 wt=$CARDS/c8-8 issue="{}" sprompt="" br="" parsecheck="" tmain="" away="" apart="" me=$$ cmsg=x mates=() mainsec=0 waitsec=0 behind="[]" caught="" SLEPT=0
    sleep() { sfsleep "$@"; }; sfteststubs
    settle c8-8 8 "$wt" "Build the issue." land "$(issue 8 2026-01-01)"; echo "settle: $?"
    go=end; cardtest; echo "cardtest: go=$go rc=$rc"'
  grep -qx 'conveyor: card c8-8 waits on card c7-7, which changes the same files: a.txt' "$T/$CASE/run.out" \
    || fail "#8 (ready, a.txt) did not wait on #7, which holds a.txt: $(cat "$T/$CASE/run.out")"
  [ ! -e "$STUB/inwait" ] || fail "#8 ran its tests while it waited on #7, before #7 landed (on $(cat "$STUB/inwait")): $(cat "$T/$CASE/run.out")"
  grep -qx 'settle: 0' "$T/$CASE/run.out" && grep -qx 'cardtest: go= rc=0' "$T/$CASE/run.out" \
    || fail "#8 did not go on to its Test step once #7 landed: $(cat "$T/$CASE/run.out")"
  # Main's tip is #7's landing: a #8 that tested in its wait went past #7, untested, and #7 never landed.
  [ "$(git -C "$R" log -1 --format=%s main)" = 'title 7 (#7)' ] && [ "$(cat "$STUB/tested" 2>/dev/null)" = "$(git -C "$R" rev-parse main)" ] \
    || fail "#8's Test step did not run its tests once, on main after #7 landed (main: $(git -C "$R" log -1 --format='%h %s' main)): $(paste -sd, "$STUB/tested" 2>/dev/null || echo 'no run')"
}

# Bug it catches (#1698 D2): the order of cards that wait on the same files was decided again at each claim, so a card
# that went first by the rules (one in the control record's order) went past a card that had waited longer. #8 and #9
# wait on #7 for a.txt (#8 picked first). #7's Test step (the real cardtest()) fixes the order: #8's claim names #7,
# #9's names #8. #9 then goes into the control record's order, which would let it go past #7 and #8; it waits on #8
# still, and once #7 has landed #8 takes a.txt, #9 waiting on it. #7's tests stand-in notes the claims' after as its
# run starts: an order fixed only after the run would leave #8 and #9 free to go past each other while #7 tests.
# #9's claim has 2,000 more paths (over 160 KiB as JSON): orderfix() given the claims as one jq argument failed to
# start jq on Linux (over 128 KiB), and #7 tested with no order saved.
t_sameorderfix() {
  setup '[]'; sfclaim; sfcard 7 'echo seven >> a.txt'; sfcard 8 'echo eight >> a.txt'; sfcard 9 'echo nine >> a.txt'
  [ -z "$(cl 7)" ] || fail "#7 waited with no other claim"
  w=$(cl 8) && [ "$(jq -r .on <<<"$w")" = c7-7 ] && w=$(cl 9) && [ "$(jq -r .on <<<"$w")" = c7-7 ] || fail "#8 or #9 did not wait on #7 for a.txt: $w"
  jq -c '.paths += [range(2000) | "big/\(. + 100000)" + ("x" * 70)]' "$CARDS/c9-9.claim" > "$CARDS/c9-9.claim.new" && mv "$CARDS/c9-9.claim.new" "$CARDS/c9-9.claim" \
    && [ "$(wc -c < "$CARDS/c9-9.claim")" -gt 131072 ] || fail "#9's claim was not made over 128 KiB"
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  fx_in 'cd "$R" || exit 9; c=c7-7 n=7 wt=$CARDS/c7-7 issue="{}" sprompt="" br="" parsecheck="" tmain="" away="" apart="" me=$$ cmsg=x mates=() mainsec=0
    sfteststubs; tests() { jq -r .after "$CARDS/c8-8.claim" "$CARDS/c9-9.claim" | paste -sd, > "$STUB/afterattest"; }
    go=end; cardtest; echo "cardtest: go=$go rc=$rc"'
  [ "$(cat "$STUB/afterattest" 2>/dev/null)" = c7-7,c8-8 ] \
    || fail "#7's tests started before its Test step fixed the order #7, #8, #9 in the claims (the after of #8 and #9 then: $(cat "$STUB/afterattest" 2>/dev/null || echo 'no run')): $(cat "$T/$CASE/run.out")"
  [ "$(jq -r .after "$CARDS/c8-8.claim")" = c7-7 ] && [ "$(jq -r .after "$CARDS/c9-9.claim")" = c8-8 ] \
    || fail "#7's Test step did not keep the order #7, #8, #9 in the claims: #8 $(jq -c '{on, after}' "$CARDS/c8-8.claim"), #9 $(jq -c '{on, after}' "$CARDS/c9-9.claim"): $(cat "$T/$CASE/run.out")"
  grep -qx 'conveyor: card c9-9 lands after card c8-8: the order of the cards that wait on card c7-7 is fixed as it starts its Test step' "$T/$CASE/run.out" \
    || fail "the Test step of #7 did not say the order it fixed: $(cat "$T/$CASE/run.out")"
  order '[9]'
  w=$(cl 9) && [ "$(jq -c '[.on, .after]' <<<"$w")" = '["c8-8","c8-8"]' ] || fail "#9, in the order list, did not wait its turn after #8: $w"
  w=$(cl 8) && [ "$(jq -r .on <<<"$w")" = c7-7 ] || fail "#8 did not wait on #7 while #7 holds a.txt: $w"
  gone 7 'echo other > other.txt'
  w=$(cl 9) && [ "$(jq -r .on <<<"$w")" = c8-8 ] || fail "#9 took its turn before #8 once #7 landed: $w"
  w=$(cl 8) && [ -z "$w" ] && [ "$(jq .held "$CARDS/c8-8.claim")" = true ] || fail "#8 did not take a.txt once #7 landed, #9 waiting on it: $w"
}

# Bug it catches: claim() and orderfix() piped the card records into their readers, so a read of them that failed
# read as no card picked: #8 then held a.txt that #7 holds (claim()), or joined an order fixed with no record of who
# went first (orderfix()). Each fails with nothing written. #8 waits on #7 for a.txt.
t_samerecfail() {
  setup '[]'; sfclaim; sfcard 7 'echo seven >> a.txt'; sfcard 8 'echo eight >> a.txt'
  [ -z "$(cl 7)" ] || fail "#7 waited with no other claim"
  ( stdb() { return 1; }; cl 8 > /dev/null ) && fail "#8's claim did not fail with a failed read of the card records"
  [ ! -e "$CARDS/c8-8.claim" ] || fail "#8's claim was written with a failed read of the card records: $(cat "$CARDS/c8-8.claim")"
  w=$(cl 8) && [ "$(jq -r .on <<<"$w")" = c7-7 ] || fail "#8 did not wait on #7 for a.txt: $w"
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  fx_in 'cd "$R" || exit 9; stdb() { return 1; }; orderfix c7-7; echo "orderfix: $?"'
  grep -qx 'orderfix: 1' "$T/$CASE/run.out" && [ "$(jq -r .after "$CARDS/c8-8.claim")" = null ] \
    || fail "orderfix() with a failed read of the card records did not fail before it wrote #8's place: $(cat "$T/$CASE/run.out") $(jq -c . "$CARDS/c8-8.claim")"
}

# Bug (the owner, 2026-11-27: a ready card lands first): #7's Test step gave #8 a place in the order after #7, though
# #8's tests had passed on its change and #7's had not, so #8 waited on #7 through #7's tests. #8 and #9 wait on #7
# for a.txt; #8's tests pass in its wait. #7's Test step (the real cardtest()) gives #9 its place after #7 and none to
# #8, and #8 then goes past #7 at its claim.
t_sameorderready() {
  setup '[]'; sfclaim; sfcard 7 'echo seven >> a.txt'; sfcard 8 'echo eight >> a.txt'; sfcard 9 'echo nine >> a.txt'
  [ -z "$(cl 7)" ] && w=$(cl 8) && [ "$(jq -r .on <<<"$w")" = c7-7 ] && w=$(cl 9) && [ "$(jq -r .on <<<"$w")" = c7-7 ] \
    || fail "#8 or #9 did not wait on #7 for a.txt: $w"
  echo '{"issue":8}' > "$CARDS/c8-8.ready" && tested "$CARDS/c8-8" && readysince "$CARDS/c8-8" >/dev/null || fail "#8's tests were not marked passed"
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  fx_in 'cd "$R" || exit 9; c=c7-7 n=7 wt=$CARDS/c7-7 issue="{}" sprompt="" br="" parsecheck="" tmain="" away="" apart="" me=$$ cmsg=x mates=() mainsec=0
    sfteststubs; go=end; cardtest; echo "cardtest: go=$go rc=$rc"'
  [ "$(jq -r .after "$CARDS/c8-8.claim")" = null ] && ! grep -q 'card c8-8 lands after' "$T/$CASE/run.out" \
    || fail "#7's Test step put #8, ready, in the order behind #7: #8 $(jq -c '{on, after}' "$CARDS/c8-8.claim"): $(cat "$T/$CASE/run.out")"
  [ "$(jq -r .after "$CARDS/c9-9.claim")" = c7-7 ] || fail "#7's Test step did not put #9, not ready, in the order after #7: #9 $(jq -c '{on, after}' "$CARDS/c9-9.claim"): $(cat "$T/$CASE/run.out")"
  w=$(cl 8) && [ -z "$w" ] && [ "$(jq .held "$CARDS/c8-8.claim")" = true ] || fail "#8, ready, did not go past #7 in its tests: $w"
}

# Bug it catches too (the owner, 2026-11-27): #7's Test step gave #8, not ready, its place after #7; #8's tests then
# passed in its wait while #7 was in its own, and #8 kept waiting on #7 by that place. At its next claim it goes past #7.
t_sameorderlate() {
  setup '[]'; sfclaim; sfcard 7 'echo seven >> a.txt'; sfcard 8 'echo eight >> a.txt'
  [ -z "$(cl 7)" ] && w=$(cl 8) && [ "$(jq -r .on <<<"$w")" = c7-7 ] || fail "#8 did not wait on #7 for a.txt: $w"
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  fx_in 'cd "$R" || exit 9; c=c7-7 n=7 wt=$CARDS/c7-7 issue="{}" sprompt="" br="" parsecheck="" tmain="" away="" apart="" me=$$ cmsg=x mates=() mainsec=0
    sfteststubs; go=end; cardtest; echo "cardtest: go=$go rc=$rc"'
  [ "$(jq -r .after "$CARDS/c8-8.claim")" = c7-7 ] || fail "#7's Test step did not put #8, not ready, in the order after #7: $(cat "$T/$CASE/run.out")"
  echo '{"issue":8}' > "$CARDS/c8-8.ready" && tested "$CARDS/c8-8" || fail "#8's tests were not marked passed"
  w=$(cl 8) && [ -z "$w" ] && [ "$(jq .held "$CARDS/c8-8.claim")" = true ] || fail "#8, ready after its place was given, still waited on #7 in its tests: $w"
}

# Bug: a card that blocked while it held a file, and was given back by `retry`, kept every card that shares the file
# waiting on it, each holding a builder slot (8 of 10 slots for 70 minutes). A card that is not on the belt holds no
# file: card c1-7, its claim on a.txt standing and its process alive, makes #8 wait only while it is on the belt.
t_sameoff() {
  setup '[]'; sfclaim; sfcard 8 'echo two >> a.txt'
  landed 7 | jq -c '.card = "c1-7" | .step = "picked"' >> "$ST/cards.jsonl"
  echo "{\"pid\":$$,\"paths\":[\"a.txt\"],\"held\":true}" > "$CARDS/c1-7.claim"
  w=$(cl 8) && [ "$(jq -r .on <<<"$w")" = c1-7 ] || fail "#8 did not wait on c1-7 while it was on the belt: $w"
  landed 7 | jq -c '.card = "c1-7" | .step = "blocked" | .result = "blocked" | .reason = "review 1: review failed (exit 124)"' >> "$ST/cards.jsonl"
  w=$(cl 8) && [ -z "$w" ] || fail "#8 waited on the blocked c1-7: $w"
  loop retry 7 >/dev/null || fail "retry of #7 exited non-zero"
  [ -e "$CARDS/c1-7.claim" ] && w=$(cl 8) && [ -z "$w" ] && [ "$(jq .held "$CARDS/c8-8.claim")" = true ] || fail "#8 waited on c1-7, given back by retry: $w"
}

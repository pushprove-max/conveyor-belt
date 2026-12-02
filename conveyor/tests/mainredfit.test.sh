#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: a card whose change no longer applies to main, and whose session that brings it onto main leaves no
# change (claim.sh settle()): a main-red fix card whose cases pass on main closes, any other card blocks.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/mainredproof.sh"

# redsetup's cases, failing on main, held by the main-red entry of card <card> (issue <issue>), whose worktree, made
# on that main, stages ok.txt with both cases' names: its fix. Main then commits its own ok.txt (<main's ok.txt>), so
# the card's change no longer applies there. The real settle() runs as at landing, its fast resolver off and its
# fitting session a stand-in that keeps main's ok.txt: it leaves no change. Sets out: settle()'s output and exit.
fitnochange() { # <main's ok.txt> <card> <issue>
  local w=$T/$CASE/cards/$2
  redsetup ''
  jq -c --arg c "$2" '.reds[0].card = $c' "$ST/mainred.json" > "$STUB/red.new" && mv "$STUB/red.new" "$ST/mainred.json"
  git -C "$R" worktree add -q --detach "$w" HEAD && printf 'one\nc.test\n' > "$w/ok.txt" && git -C "$w" add ok.txt \
    && printf '%s\n' "$1" > "$R/ok.txt" && git -C "$R" add ok.txt && git -C "$R" commit -qm "main's own fix" \
    && echo "{\"pid\":$$,\"paths\":[\"ok.txt\"],\"held\":true}" > "$w.claim" || fail "the card's worktree, or main's fix, could not be made"
  out=$(eng 'fastfit() { return 1; }; session() { git -C "$1" reset -q --hard HEAD && echo "{}"; }
    caught="" trc="" sec="" ph="" vl=""; settle '"$2 $3"' "$CONVEYOR_CARDS/'"$2"'" brief land "{}"; echo "settle $?"' 2>&1)
}

# Bug it catches: a main-red fix card whose fix another card already landed on main was blocked ("the session that
# brought the card's change onto main left no change") and waited in Needs you. Its cases pass on main, so it closes
# as not needed, saying so, and is not blocked.
t_mainredfitdone() {
  fitnochange $'c.test\none' cfix 0
  [[ $(st 'select(.card == "cfix" and .step == "closed") | .reason') == 'Not needed: the session made no change, and its cases were checked again on main. Main is no longer red for `a.test: one`, `c.test`: they pass on main'"'"'s code at '*' without the change in each of 3 runs, so the card closes as already done.' ]] \
    && [ -z "$(st 'select(.card == "cfix" and .step == "blocked")')" ] && [ ! -e "$T/$CASE/cards/cfix" ] \
    || fail "settle() of fix card cfix (main's ok.txt already passes both cases; the fitting session left no change) did not close it as not needed, blocked it, or kept its worktree: $out: $(st '"\(.step) \(.reason)"' | tr '\n' ,)"
}

# Bug it catches: the main-red fix card closed while one of its cases still fails on main, or blocked without saying
# which. Main's ok.txt passes c.test alone: the card blocks, its reason naming `a.test: one`.
t_mainredfitstill() {
  fitnochange c.test cfix 0
  [[ $(st 'select(.card == "cfix" and .step == "blocked") | .reason') == "fix: the session that brought the card's change onto main left no change. Its cases on main as it is now: "*'while `a.test: one` fails there.' ]] \
    && [ -z "$(st 'select(.card == "cfix" and .step == "closed")')" ] \
    || fail "settle() of fix card cfix (main's ok.txt passes c.test alone; the fitting session left no change) did not block it naming a.test: one, or closed it: $out: $(st '"\(.step) \(.reason)"' | tr '\n' ,)"
}

# Bug it catches: a card with a GitHub issue went to the main-red check (it is not a main-red fix card) and closed, or
# its reason changed. It blocks with today's reason, though main's ok.txt passes every case.
t_mainredfitissue() {
  fitnochange $'c.test\none' c7 7
  [ "$(st 'select(.card == "c7" and .step == "blocked") | .reason')" = "fix: the session that brought the card's change onto main left no change" ] \
    && [ -z "$(st 'select(.card == "c7" and .step == "closed")')" ] \
    || fail "settle() of card c7 of issue 7 (the fitting session left no change) did not block it with today's reason: $out: $(st '"\(.step) \(.reason)"' | tr '\n' ,)"
}

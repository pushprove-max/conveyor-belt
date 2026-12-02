#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: a card whose change no longer applies to main, and whose session that brings it onto main leaves no
# change (claim.sh settle()): a main-red fix card whose cases pass on main closes (it blocks when main moved while they
# ran), one whose cases newer fix cards hold closes as replaced, any other card blocks.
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
  fitprep "$1" "$2"; fitsettle "$2" "$3"
}
# fitnochange's fixture, up to settle().
fitprep() { # <main's ok.txt> <card>
  local w=$T/$CASE/cards/$2
  redsetup ''
  jq -c --arg c "$2" '.reds[0].card = $c' "$ST/mainred.json" > "$STUB/red.new" && mv "$STUB/red.new" "$ST/mainred.json"
  git -C "$R" worktree add -q --detach "$w" HEAD && printf 'one\nc.test\n' > "$w/ok.txt" && git -C "$w" add ok.txt \
    && printf '%s\n' "$1" > "$R/ok.txt" && git -C "$R" add ok.txt && git -C "$R" commit -qm "main's own fix" \
    && echo "{\"pid\":$$,\"paths\":[\"ok.txt\"],\"held\":true}" > "$w.claim" || fail "the card's worktree, or main's fix, could not be made"
}
# fitnochange's settle(), after <engine code> (a stand-in for an engine function) when one is given.
fitsettle() { # <card> <issue> [<engine code>]
  out=$(eng "${3:-}"'
    fastfit() { return 1; }; session() { git -C "$1" reset -q --hard HEAD && echo "{}"; }
    caught="" trc="" sec="" ph="" vl=""; settle '"$1 $2"' "$CONVEYOR_CARDS/'"$1"'" brief land "{}"; echo "settle $?"' 2>&1)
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

# Bug it catches: settle() gave rednochange() keep, as a rebuild's reviewed change does, so the main-red fix card was
# blocked in Needs you while a newer fix card on the belt, cnew1, holds both its cases. `a.test: one` still fails on
# main: the card closes as replaced, naming cnew1, and is not blocked.
t_mainredfitreplaced() {
  fitprep c.test cfix
  jq -c '.reds += [{sha: "new1", cases: [{case: "a.test: one", file: "a.test"}, {case: "c.test", file: "c.test"}], card: "cnew1"}]' \
    "$ST/mainred.json" > "$STUB/red.new" && mv "$STUB/red.new" "$ST/mainred.json" \
    && echo '{"card":"cnew1","issue":0,"step":"picked","time":"2026-01-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}' >> "$ST/cards.jsonl" \
    || fail "the newer fix card cnew1 could not be recorded"
  fitsettle cfix 0
  [[ $(st 'select(.card == "cfix" and .step == "closed") | .reason') == 'Replaced: newer main-red fix cards hold each of its cases, on the belt or landed for a case that passes on main: cnew1. Fix: the session that brought the card'"'"'s change onto main left no change.'*'`a.test: one` fails there.' ]] \
    && [ -z "$(st 'select(.card == "cfix" and .step == "blocked")')" ] && [ ! -e "$T/$CASE/cards/cfix" ] \
    || fail "settle() of fix card cfix (a.test: one fails on main; cnew1 on the belt holds both its cases; the fitting session left no change) did not close it as replaced by cnew1, blocked it, or kept its worktree: $out: $(st '"\(.step) \(.reason)"' | tr '\n' ,)"
}

# Bug it catches: main moved while the cases ran (another card landed a change that breaks `a.test: one` again), and
# the card still closed as not needed, from passes on the earlier commit, or its blocked reason still said main is no
# longer red. What must stay true: the check of main and the closed line happen under the records' lock, which a
# landing holds while it moves main (cardland.sh: locked land). A stand-in landing takes that lock just after
# redproof()'s runs (the real land() needs a whole landing's fixture, and only its lock and its move of main matter
# here), and moves main only once the close asks for the lock (flock, called by locked()): a check of main made before
# the lock reads the old commit and closes the card. The card is blocked, its reason saying main moved.
t_mainredfitmoved() {
  fitmoved
  [[ $(st 'select(.card == "cfix" and .step == "blocked") | .reason') == *'Its cases ran on main before it moved: `a.test: one`, `c.test` pass on main'"'"'s code at '*'The card was not closed: main moved from '*' while its cases ran'* ]] \
    && [[ $(st 'select(.card == "cfix" and .step == "blocked") | .reason') != *'no longer red'* ]] \
    && [ -z "$(st 'select(.card == "cfix" and .step == "closed")')" ] && [[ $out != *NOLAND* ]] && [ ! -e "$STUB/landing" ] \
    || fail "settle() of fix card cfix (both cases passed on main, then a landing that held the records' lock moved main before the close) closed it, blocked it without saying main moved, or said main is no longer red: $out: $(st '"\(.step) \(.reason)"' | tr '\n' ,)"
}
# t_mainredfitmoved's fixture and settle(): after the real redproof(), <join code> runs (when given), then a stand-in
# landing takes the records' lock and moves main once the close asks for that lock.
fitmoved() { # [<join code>]
  fitprep $'c.test\none' cfix
  mkfifo "$STUB/held" "$STUB/go" || fail "the landing's FIFOs could not be made"
  fitsettle cfix 0 'eval "real$(declare -f redproof)"
    flock() { [ -n "${LANDER:-}" ] || [ ! -e "$STUB/landing" ] || { rm -f "$STUB/landing"; echo go > "$STUB/go"; }; command flock "$@"; }
    redproof() { local rc=0; realredproof "$@" || rc=$?; '"${1:-}"'
      ( LANDER=1 locked bash -c '"'"'echo held > "$1"; read -r g < "$2"; echo c.test > ok.txt && git add ok.txt && git commit -qm "a landing breaks a.test: one" || echo NOLAND'"'"' _ "$STUB/held" "$STUB/go" ) &
      read -r h < "$STUB/held"; : > "$STUB/landing"; return $rc; }'
}

# Bug it catches: main moved while the cases ran and a case joined the card's entry too (mainred() adds the case a
# landing breaks), and the blocked reason said main is no longer red under the text of main as it is now: redclosed()
# named the joined case before it checked main, so its reason did not start with the moved text. The stand-in for
# mainred() adds d.test to the entry after redproof()'s runs. The card is blocked, its reason saying main moved and
# naming d.test, never that main is no longer red.
t_mainredfitmovedjoin() {
  fitmoved 'jq -c '"'"'.reds[0].cases += [{case: "d.test", file: "d.test"}]'"'"' "$MAINRED" > "$MAINRED.new" && mv "$MAINRED.new" "$MAINRED";'
  local r; r=$(st 'select(.card == "cfix" and .step == "blocked") | .reason')
  [[ $r == *'Its cases ran on main before it moved: `a.test: one`, `c.test` pass on main'"'"'s code at '*'The card was not closed: main moved from '*'`d.test`'* ]] \
    && [[ $r != *'no longer red'* ]] && [ -z "$(st 'select(.card == "cfix" and .step == "closed")')" ] && [[ $out != *NOLAND* ]] \
    || fail "settle() of fix card cfix (both cases passed on main, then d.test joined its entry and a landing moved main before the close) closed it, blocked it without saying main moved and naming d.test, or said main is no longer red: $out: $(st '"\(.step) \(.reason)"' | tr '\n' ,)"
}
# Bug it catches: main moved while the cases ran and a push block joined the card's entry too, and the blocked reason
# said main is no longer red: redclosed() put no moved text before its push-block reason, so rednochange() took the
# earlier passes as current. The real pushred() adds a typecheck-web block to the entry after redproof()'s runs. The
# card is blocked, its reason saying main moved and naming the push block, never that main is no longer red.
t_mainredfitmovedpush() {
  fitmoved 'pushred "$(jq -r .reds[0].sha "$MAINRED")" typecheck-web c1 1 > /dev/null 2>&1;'
  local r; r=$(st 'select(.card == "cfix" and .step == "blocked") | .reason')
  [[ $r == *'Its cases ran on main before it moved: `a.test: one`, `c.test` pass on main'"'"'s code at '*'The card was not closed: main moved from '*'a push block joined its entry'* ]] \
    && [[ $r != *'no longer red'* ]] && [ -z "$(st 'select(.card == "cfix" and .step == "closed")')" ] && [[ $out != *NOLAND* ]] \
    && [ "$(jq -r '.reds[0].push.check' "$ST/mainred.json")" = typecheck-web ] \
    || fail "settle() of fix card cfix (both cases passed on main, then a push block of typecheck-web joined its entry and a landing moved main before the close) closed it, blocked it without saying main moved and naming the push block, said main is no longer red, or the entry lost the block: $out: $(st '"\(.step) \(.reason)"' | tr '\n' ,) $(cat "$ST/mainred.json")"
}

# Bug it catches: a card with a GitHub issue went to the main-red check (it is not a main-red fix card) and closed, or
# its reason changed. It blocks with today's reason, though main's ok.txt passes every case.
t_mainredfitissue() {
  fitnochange $'c.test\none' c7 7
  [ "$(st 'select(.card == "c7" and .step == "blocked") | .reason')" = "fix: the session that brought the card's change onto main left no change" ] \
    && [ -z "$(st 'select(.card == "c7" and .step == "closed")')" ] \
    || fail "settle() of card c7 of issue 7 (the fitting session left no change) did not block it with today's reason: $out: $(st '"\(.step) \(.reason)"' | tr '\n' ,)"
}

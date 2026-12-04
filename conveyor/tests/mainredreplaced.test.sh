#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: a main-red fix card whose session made no change while its cases do not all pass on main closes when newer
# fix cards took its work over (bugproof.sh redreplaced(), called by followups.sh nochange(), and by redstale() at each
# turn of the loop for a card already blocked), and the reason
# redproof() gives when some of its cases pass on main. Its cases call mainredproof.test.sh's redsetup() and
# redcheck(), and mainred.test.sh's eng().
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/mainred.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/mainredproof.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/mainredreplaced.sh"

# Issue 1666. Bug it catches: a fix card whose session made no change was blocked under Needs you while newer fix cards
# on the belt already held each of its failing cases, cnew1 (`a.test: one`, building) and cnew2 (`c.test`, picked), so
# it stayed there until a person shut it. It closes, its closed line and the log naming the cards that took it over and
# what its run on main showed; it is not blocked, its worktree goes, and its entry holds main red no more.
t_mainredreplaced() {
  replfix '[{"sha": "new1", "cases": [{"case": "a.test: one", "file": "a.test"}], "card": "cnew1"},
    {"sha": "new2", "cases": [{"case": "c.test", "file": "c.test"}], "card": "cnew2"}]' \
    '[{"card": "cnew1", "step": "picked"}, {"card": "cnew1", "step": "build", "time": "2026-01-02T00:00:00Z"},
      {"card": "cnew2", "step": "picked"}]'
  local s out r
  s=$(git -C "$R" rev-parse HEAD)
  out=$(eng 'nochange cfix 0 "$CONVEYOR_CARDS/cfix" brief; redopen cfix && echo STILLOPEN' 2>&1)
  r="Replaced: newer main-red fix cards hold each of its cases, on the belt or landed for a case that passes on main: cnew1, cnew2. The session made no change, so there is nothing to review. Its cases on main as it is now: \`a.test: one\`, \`c.test\` still fails on main's code at $s, and there is no change to run them with."
  [ "$(st 'select(.card == "cfix" and .step == "closed") | .reason')" = "$r" ] && [[ $out == *"conveyor: card cfix closed: $r"* ]] \
    || fail "nochange on cfix (cases held by cnew1 and cnew2 on the belt) did not close it naming them, or did not log it: $out: $(st 'select(.card == "cfix") | "\(.step) \(.reason)"' | tr '\n' ,)"
  [ -z "$(st 'select(.card == "cfix" and .step == "blocked")')" ] && [[ $out != *STILLOPEN* ]] && [ ! -e "$T/$CASE/cards/cfix" ] \
    || fail "nochange on cfix (cases held by cnew1 and cnew2) blocked it, left its entry open or kept its worktree: $out"
  recok "$ST/cards.jsonl" "the replaced fix card"
}

# replfix's fixture with `a.test: one` passing on main and held by cnew1, landed, and `c.test` failing there and held by
# cnew2, on the belt.
repllanded() {
  replfix '[{"sha": "new1", "cases": [{"case": "a.test: one", "file": "a.test"}], "card": "cnew1"},
    {"sha": "new2", "cases": [{"case": "c.test", "file": "c.test"}], "card": "cnew2"}]' \
    '[{"card": "cnew1", "step": "picked"}, {"card": "cnew1", "step": "landed", "sha": "abc1234", "product": true},
      {"card": "cnew2", "step": "picked"}]' one
}

# Issue 1666. Bug it catches: a landed newer card never counted, so cfix was blocked though cnew1 landed holding
# `a.test: one`, which now passes its one run on main, and cnew2, on the belt, holds `c.test`, which
# still fails there. It closes, naming both. #2740: that one passing run decides (bugproof.sh redproof()), so
# `a.test: one` failing from its second run on (redfailagain()) does not keep cfix blocked; a.test runs once.
t_mainredreplacedlanded() {
  repllanded; redfailagain
  local out r
  out=$(eng 'nochange cfix 0 "$CONVEYOR_CARDS/cfix" brief' 2>&1)
  r=$(st 'select(.card == "cfix" and .step == "closed") | .reason')
  [[ $r == "Replaced: newer main-red fix cards hold each of its cases, on the belt or landed for a case that passes on main: cnew1, cnew2. "*'`a.test: one` passes on main'"'"'s code at '*' without the change (main is no longer red for it), while `c.test` fails there.'* ]] \
    && [ -z "$(st 'select(.card == "cfix" and .step == "blocked")')" ] && [ "$(cat "$STUB/n" 2>/dev/null)" = 1 ] \
    || fail "nochange on cfix (a.test: one passes its one run on main, held by cnew1 landed; c.test fails, held by cnew2 on the belt) did not close it naming both after one run (runs of a.test: $(cat "$STUB/n" 2>/dev/null)): $out: $(st 'select(.card == "cfix") | "\(.step) \(.reason)"' | tr '\n' ,)"
}

# #2740: one failing run on main's code keeps main red for a case. Bug it catches: a check that ran a failed case
# again and took a later pass. Here `c.test` passes and `a.test: one` fails its first run on main and would pass
# from its second on: a.test runs once, and the card is blocked naming `a.test: one` as failing.
t_redproofonepass() {
  redsetup c.test
  local got
  printf '%s\n' '[ "${CONVEYOR_TEST_FILE:-}" = a.test ] && { n=$(($(cat "$STUB/n" 2>/dev/null || echo 0) + 1)); echo $n > "$STUB/n"; [ $n = 1 ] || echo one >> ok.txt; }' \
    | cat - "$STUB/mainrun-cmd" > "$STUB/mainrun-cmd.new" && mv "$STUB/mainrun-cmd.new" "$STUB/mainrun-cmd" || fail "the counting runner could not be made"
  got=$(redcheck $'one\nc.test')
  [ "$(cat "$STUB/n")" = 1 ] && [ "$(head -n 1 <<<"$got")" = "exit 2" ] \
    && [[ $(tail -n 1 <<<"$got") == '`c.test` passes on main'"'"'s code at '*' without the change (main is no longer red for it), while `a.test: one` fails there.' ]] \
    || fail "bugproof on cfix with a change (c.test passes and a.test: one fails its one run on main without it) did not block it after one run naming a.test: one as failing (runs of a.test: $(cat "$STUB/n")): $got"
}

# Bug it catches: a variable the engine gives one of its own calls (TEST_STILL, cardland.sh pretest(); TEST_GIVEN, the
# bug-card check; TEST_HARD, mainred.sh verdicts(); TEST_PACKONLY, redrun()) was in the environment of the test command
# that call ran, as bash exports it for the call. A test that calls the engine read it there as its own: in a card's
# tests before its first review (TEST_STILL=pretestok), each run on main of this file's cases, whose fixture's main is
# red, ran nothing and failed every case (the loop, 2026-11-27: 13 failed runs). The test command has none of them,
# nor PACK or MUT_RUN, and still gets CONVEYOR_TEST_ONESLOT, which is for it.
t_testrunownenv() {
  redsetup ''
  local w=$T/$CASE/cards/mainrun/x got
  printf '%s\n' 'echo "${TEST_STILL-none} ${TEST_GIVEN-none} ${TEST_HARD-none} ${TEST_PACKONLY-none} ${PACK-none} ${MUT_RUN-none} ${CONVEYOR_TEST_ONESLOT-none}" > "$STUB/env"' \
    | cat - "$STUB/mainrun-cmd" > "$STUB/mainrun-cmd.new" && mv "$STUB/mainrun-cmd.new" "$STUB/mainrun-cmd" || fail "the runner could not be made"
  mkdir -p "${w%/*}" && git -C "$R" worktree add -q --detach "$w" HEAD && printf 'fail\ta.test\tone\n' > "$w.rerun" || fail "the run's worktree could not be made"
  got=$(eng 'TEST_STILL=true TEST_GIVEN=1 TEST_HARD=60 TEST_PACKONLY=1 PACK=$PACK MUT_RUN=1 CONVEYOR_TEST_ONESLOT=1 tests "$CONVEYOR_CARDS/mainrun/x" test.fileCommand alone' 2>&1)
  [ "$(cat "$STUB/env" 2>/dev/null)" = "none none none none none none 1" ] \
    || fail "a run called with TEST_STILL, TEST_GIVEN, TEST_HARD, TEST_PACKONLY, PACK and MUT_RUN gave them to its test command, or kept CONVEYOR_TEST_ONESLOT from it (it saw: $(cat "$STUB/env" 2>/dev/null)): $got"
}

# Issue 1666, what must stay true: a landed card counts for a case only on passes of main as it is when the closed line
# is written. The other writer: a landing (claim.sh land()), which moves main without the locks redreplaced() takes. It
# is made to act at the weak point, after redproof()'s runs and before redreplaced(), as a commit on main that breaks
# `a.test: one`: the main-red check reads only main's branch, so a whole card's landing would prove no more. Bug it
# catches: the passes on the older commit still let cnew1, landed, count for `a.test: one`, so cfix closed while main
# failed the case again. It is blocked.
t_mainredreplacedmoved() {
  repllanded
  local out
  out=$(eng 'eval "real$(declare -f redproof)"
    redproof() { local rc=0; realredproof "$@" || rc=$?; (printf "two\n" > "$R/ok.txt" && git -C "$R" commit -qam "break a.test: one") >&2; return $rc; }
    nochange cfix 0 "$CONVEYOR_CARDS/cfix" brief' 2>&1)
  [ -n "$(st 'select(.card == "cfix" and .step == "blocked")')" ] && [ -z "$(st 'select(.card == "cfix" and .step == "closed")')" ] \
    || fail "nochange on cfix (a.test: one passed on main, held by cnew1 landed; main moved to a commit breaking it after the runs; c.test held by cnew2 on the belt) closed it: $out: $(st 'select(.card == "cfix") | "\(.step) \(.reason)"' | tr '\n' ,)"
}

# Issue 1666. Bug it catches: a card whose landing clashed, and whose one rebuild made no change, holds its reviewed
# change in <worktree>.patch and .base (cardland.sh landconflict()); closing it as replaced deleted them with the
# worktree. It is blocked as before, with that change kept in its kept folder, though cnew1 on the belt holds its cases.
t_mainredreplacedpatch() {
  replfix '[{"sha": "new1", "cases": [{"case": "a.test: one", "file": "a.test"}, {"case": "c.test", "file": "c.test"}], "card": "cnew1"}]' \
    '[{"card": "cnew1", "step": "picked"}]'
  local w=$T/$CASE/cards/cfix out
  printf 'one\n' > "$w/ok.txt" && git -C "$w" add ok.txt && git -C "$w" diff --cached --binary > "$w.patch" && git -C "$w" rev-parse HEAD > "$w.base" \
    && git -C "$w" reset -q --hard || fail "the reviewed change could not be made"
  out=$(eng 'nochange cfix 0 "$CONVEYOR_CARDS/cfix" brief' 2>&1)
  [ -n "$(st 'select(.card == "cfix" and .step == "blocked")')" ] && [ -z "$(st 'select(.card == "cfix" and .step == "closed")')" ] \
    && grep -qx '+one' "$ST/kept/cfix/cfix.patch" 2>/dev/null && [ -s "$ST/kept/cfix/cfix.base" ] \
    || fail "nochange on cfix (a reviewed change in cfix.patch; cnew1 on the belt holds its cases) closed it, or did not keep that change in kept/cfix: $out: $(st 'select(.card == "cfix") | "\(.step) \(.reason)"' | tr '\n' ,)"
}

# Issue 1666, what must stay true: the card closes as replaced only while newer cards on the belt hold every case its
# entry holds when the closed line is written. The other writers: mainred(), which adds a case found failing on cfix's
# commit to cfix's entry, and the taker cnew1's own blocked line (record(), as block() writes it). Each is made to act
# at the weak point, after redtakers() read the records and before the closed line, taking its lock without waiting (a
# wait there would never end, as this shell holds it). Bugs it catches: redreplaced() read the takers or wrote the line
# without the main-red record's lock, so `b.test: two` joined cfix's entry, which no newer card holds, and the closed
# line ended its hold on the case; or without the card records' lock (followups.sh nochange(): locked), so cnew1 was
# blocked while cfix closed naming it as the card on the belt, and no card on the belt held the cases.
t_mainredreplacedjoin() {
  replfix '[{"sha": "new1", "cases": [{"case": "a.test: one", "file": "a.test"}, {"case": "c.test", "file": "c.test"}], "card": "cnew1"}]' \
    '[{"card": "cnew1", "step": "picked"}]'
  local s out
  s=$(git -C "$R" rev-parse HEAD)
  out=$(eng 'eval "real$(declare -f redtakers)"
    redtakers() { local rc=0; realredtakers "$@" || rc=$?; (flock() { command flock -n "$@"; }; mainred c9 "b.test: two" b.test '"$s"'
      record cnew1 0 blocked blocked "{\"reason\": \"build: it failed\"}") >&2; return $rc; }
    nochange cfix 0 "$CONVEYOR_CARDS/cfix" brief' 2>&1)
  [ -n "$(st 'select(.card == "cfix" and .step == "closed")')" ] && [[ $out == *"the main-is-red record could not be locked; b.test: two goes to no fix card"* ]] \
    && ! jq -e 'any(.reds[].cases[]; .case == "b.test: two")' "$ST/mainred.json" >/dev/null \
    && [[ $out == *"conveyor: cannot record cnew1 blocked"* ]] && [ -z "$(st 'select(.card == "cnew1" and .step == "blocked")')" ] \
    || fail "nochange on cfix (cnew1 holds its cases; after the takers were read, mainred() adds b.test: two to its entry and cnew1 writes its blocked line) let the case join or cnew1 block while the card closed, or did not close it: $out: $(st 'select(.card == "cfix") | "\(.step) \(.reason)"' | tr '\n' ,)"
}

# Issue 1666. Bug it catches: a fix card was closed as replaced though no newer card on the belt holds each of its
# cases: cold, on the belt with both, has the entry before cfix's (older, not newer); cblk, after it with both, is
# blocked; cpart, after it and on the belt, holds `a.test: one` alone; clnd, after it with both, landed, and yet both
# still fail on main (its fix did not hold, or a later commit broke them again and they stayed with cfix): closing cfix
# would leave them with no fix card. Each alone would close it if its check were missing.
# It is blocked for the owner as before, with the reason of its run on main, and not closed.
t_mainrednotreplaced() {
  replfix '[{"sha": "old", "cases": [{"case": "a.test: one", "file": "a.test"}, {"case": "c.test", "file": "c.test"}], "card": "cold"},
    {"sha": "new1", "cases": [{"case": "a.test: one", "file": "a.test"}, {"case": "c.test", "file": "c.test"}], "card": "cblk"},
    {"sha": "new2", "cases": [{"case": "a.test: one", "file": "a.test"}], "card": "cpart"},
    {"sha": "new3", "cases": [{"case": "a.test: one", "file": "a.test"}, {"case": "c.test", "file": "c.test"}], "card": "clnd"}]' \
    '[{"card": "cold", "step": "picked"}, {"card": "cblk", "step": "picked"}, {"card": "cblk", "step": "blocked", "result": "blocked", "reason": "build: it failed"},
      {"card": "cpart", "step": "picked"}, {"card": "clnd", "step": "picked"}, {"card": "clnd", "step": "build", "time": "2026-01-02T00:00:00Z"},
      {"card": "clnd", "step": "landed", "sha": "abc1234", "product": true}]'
  local out
  out=$(eng 'nochange cfix 0 "$CONVEYOR_CARDS/cfix" brief' 2>&1)
  [[ $(st 'select(.card == "cfix" and .step == "blocked") | .reason') == "the session made no change, so there is nothing to review. Its cases on main as it is now: "*'still fails on main'"'"'s code at '*', and there is no change to run them with.'* ]] \
    && [ -z "$(st 'select(.card == "cfix" and .step == "closed")')" ] \
    || fail "nochange on cfix (no newer card on the belt holding every case: cold older, cblk blocked, cpart with a.test: one alone, clnd landed) closed it, or did not block it: $out: $(st 'select(.card == "cfix") | "\(.step) \(.reason)"' | tr '\n' ,)"
}

# replfix's fixture with cfix already blocked by nochange() (picked as a main-red fix card, then blocked with no change)
# and cnew1, on the belt, holding both its cases.
replblocked() {
  replfix '[{"sha": "new1", "cases": [{"case": "a.test: one", "file": "a.test"}, {"case": "c.test", "file": "c.test"}], "card": "cnew1"}]' \
    '[{"card": "cfix", "step": "picked", "mainRed": "abc1234"},
      {"card": "cfix", "step": "blocked", "result": "blocked", "reason": "the session made no change, so there is nothing to review. Its cases still fail.\nmore"},
      {"card": "cnew1", "step": "picked"}]'
}

# Bug it catches: nochange() looks for newer fix cards only as it blocks, and the loop's shut check skips issue 0, so a
# card blocked before cnew1 took its cases over stayed under Needs you until a person shut it. The loop's turn check
# (bugproof.sh redstale(), called by run.sh at each turn) closes it, naming cnew1 and its block reason's first line.
t_mainredstale() {
  replblocked
  local out r="Replaced: newer main-red fix cards hold each of its cases, on the belt or landed for a case that passes on main: cnew1. It was blocked: the session made no change, so there is nothing to review. Its cases still fail."
  out=$(eng 'redstale; redopen cfix && echo STILLOPEN' 2>&1)
  [ "$(st 'select(.card == "cfix" and .step == "closed") | .reason')" = "$r" ] && [[ $out != *STILLOPEN* ]] \
    || fail "redstale on cfix (blocked with no change, its cases held by cnew1 on the belt) did not close it naming cnew1: $out: $(st 'select(.card == "cfix") | "\(.step) \(.reason)"' | tr '\n' ,)"
  recok "$ST/cards.jsonl" "the turn check of blocked fix cards"
}
# The case above retries before the first read, so it passes whether or not the last read is under the lock. Here the
# retry acts at the weak point: just after the read that decides the close (the first cardall() after redtakers() is
# done), taking the records' lock without waiting (a wait there would never end, as the closer holds it). Bug it
# catches: that read moved out of the records' lock, so the retry got in between it and the close, and cfix was both
# given back and closed. Under the lock the retry is refused and cfix closes, given back by no one.
t_mainredstaleretrylock() {
  replblocked
  local out
  out=$(eng 'eval "real$(declare -f redtakers)"; eval "real$(declare -f cardall)"
    redtakers() { local rc=0; realredtakers "$@" || rc=$?; : > "$STUB/took"; return $rc; }
    cardall() { realcardall "$@"; [ -e "$STUB/took" ] && [ ! -e "$STUB/retried" ] || return 0
      : > "$STUB/retried"; (flock() { command flock -n "$@"; }; locked retry cfix) >&2 || echo "retry refused" >&2; }
    redstale' 2>&1)
  [ -e "$STUB/retried" ] && [[ $out == *"retry refused"* ]] && [[ $(st 'select(.card == "cfix" and .step == "closed") | .reason') == 'Replaced: '* ]] \
    && ! jq -e 'select(.card == "cfix")' "$ST/retried.jsonl" >/dev/null 2>&1 \
    || fail "redstale on cfix (blocked, its cases held by cnew1; retry cfix tried just after the last read of its lines) let the retry in, or did not close cfix: $out: $(st 'select(.card == "cfix") | "\(.step) \(.reason)"' | tr '\n' ,)"
}
# Bug it catches: the loop's turn (run.sh turnask()) no longer called redstale(), so cfix stayed under Needs you; the
# case above calls redstale() itself and cannot see that. turnask() runs with run()'s variables as a turn sets them, at
# cap 0, so the turn picks nothing.
t_mainredstaleturn() {
  replblocked
  local out
  out=$(eng 'declare -A shuts=() mine=() took=(); cap=0 building=0 now=running inuse=0 running=0 sampled=$SECONDS old= due= nopack= nocli= mhold= bhold= guard= waits= issues= ctl= left=5 pct= serve=1 pusher= started=0
    turnask > /dev/null 2>&1; redopen cfix && echo STILLOPEN' 2>&1)
  [[ $(st 'select(.card == "cfix" and .step == "closed") | .reason') == 'Replaced: '*': cnew1. '* ]] && [[ $out != *STILLOPEN* ]] \
    || fail "a turn of the loop (turnask) with cfix blocked with no change and its cases held by cnew1 on the belt did not close it naming cnew1: $out: $(st 'select(.card == "cfix") | "\(.step) \(.reason)"' | tr '\n' ,)"
}

# Bug it catches: the turn check closed a blocked card that keeps a patch (a rebuild's reviewed change, kept by
# block()), which is the owner's to land or drop, as nochange() leaves it blocked too. It stays blocked.
t_mainredstalepatch() {
  replblocked
  mkdir -p "$ST/kept/cfix" && printf 'diff\n' > "$ST/kept/cfix/cfix.patch" || fail "the kept patch could not be made"
  local out
  out=$(eng 'redstale' 2>&1)
  [ -z "$(st 'select(.card == "cfix" and .step == "closed")')" ] \
    || fail "redstale on cfix (blocked with a kept patch, its cases held by cnew1) closed it: $out"
}

# What must stay true: the turn check closes a card only while it is still blocked. The other writer: `retry cfix`
# (issues.sh retry(), under the records' lock), which moves its lines out so its next card starts. It is made to act at
# the weak point, after the check read the takers outside the lock and before it takes the lock. Bug it catches: the
# card was not read again under the lock, so a closed line was written for the card just given back, and its next
# card was never picked. No closed line is written, and the retry stands.
t_mainredstaleretry() {
  replblocked
  local out
  out=$(eng 'eval "real$(declare -f redtakers)"
    redtakers() { [ -e "$STUB/retried" ] || { : > "$STUB/retried"; locked retry cfix >&2; }; realredtakers "$@"; }
    redstale' 2>&1)
  [ -z "$(st 'select(.card == "cfix")')" ] && jq -e 'select(.card == "cfix" and .step == "blocked")' "$ST/retried.jsonl" >/dev/null 2>&1 \
    || fail "redstale on cfix (blocked, its cases held by cnew1; retry cfix after the takers were read) wrote a line for it or the retry did not move it out: $out: $(st 'select(.card == "cfix") | "\(.step) \(.reason)"' | tr '\n' ,)"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the pending parse check of a merge onto main (mergeparse(), lib/cardland.sh) beside the review gate's
# lint fix and a kept review (cardreview(), lib/card.sh; prereview(), lib/cardland.sh), and a block in the tests that
# pretest() runs again after a fit onto main.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/prereview.sh"

# Bug it catches: the merge's parse fix changed the change but left kept set, so the next pass kept the review of the
# merge before that fix, with no review session. Two passes with a kept review: the parse fix, then a review (pretest()
# writes `review` as the review is about to run).
t_prereviewparsekept() {
  ckpt after_build; echo 'if' > "$FXWT/b.sh" && git -C "$FXWT" add b.sh || fail "c7's file that does not parse could not be staged"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in "$PREREVIEW"'parsecheck=1 kept=1 vmode="" FIX="echo true > b.sh && git add b.sh"
    go=end; cardreview; echo "go=$go kept=$kept" >> "$o"; pass=$((pass + 1)); go=end; cardreview'
  allset; [ "$(paste -sd '|' "$T/$CASE/order" 2>/dev/null)" = "session: # A file no longer parses after the card's change was merged onto main: fix that and nothing else|go=next kept=|review" ] \
    || fail "the pass after the merge's parse fix kept the review read before that fix: $(cat "$T/$CASE/order" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches: the parse check of a merge passed and was cleared before the review gate, whose lint fix then left a
# c.json that does not parse (a file no lint command of the pack reads), and the review read it. The lint fix sets the
# check pending again, so its parse fix runs before the review, as a round with no review.
t_prereviewlintparse() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in "$PREREVIEW"'lintgate() { [ -n "$LINTFIX" ] || return 0; LINTFIX=""; echo lintfix >> "$o"; echo "{" > "$FXWT/c.json" && git -C "$FXWT" add c.json; return 2; }
    parsecheck=1 LINTFIX=1 FIX="echo {} > c.json && git add c.json"; go=end; cardreview; echo "go=$go pass=$pass" >> "$o"'
  allset; [ "$(paste -sd '|' "$T/$CASE/order" 2>/dev/null)" = "lintfix|session: # A file no longer parses after the card's change was merged onto main: fix that and nothing else|go=next pass=0" ] \
    || fail "a lint fix after the merge's parse check left a file that does not parse for the review: $(cat "$T/$CASE/order" "$T/$CASE/run.out" 2>&1)"
}

# A fix between the session check and the next test used to lose the first tree's recovery.
t_checkretrytree() {
  ckpt after_build
  tune --arg c 'echo run >> "$STUB/runs"
    [ -f changed ] || [ -f "$STUB/again" ] || { touch "$STUB/again"; echo "FAIL x: TimeoutExpired"; exit 1; }' '.test.checkCommand = $c' ||
    fail "could not set the project check"
  # PRETEST stubs the checks and the lock that appends the record. Keep both real.
  fx_in 'real=$(declare -f treecheck locked); '"$PRETEST"'eval "$real"
    docschecked() { :; }; warmon() { :; }; tests() { :; }
    checkedrest "$c" "$n" "$wt" "$issue" "$sprompt" "{}" || exit 1
    FIX="touch changed"; session "$wt" "$sprompt" fix
    pretest'
  allset
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/runs")" -eq 3 ] &&
    jq -es 'any(.step == "test" and .result == "pass" and .reason == "The checks ran again: FAIL x: TimeoutExpired")' "$ST/cards.jsonl" >/dev/null ||
    fail "the new tree lost the session check's retry: $(tail -1 "$ST/cards.jsonl"; tail "$T/$CASE/run.out")"
}

# A failure shared with main used to mark the passing file's times as recorded without saving them.
t_pretestmaintimes() {
  ckpt after_build
  fx_in 'real=$(declare -f slowtests passrec locked); '"$PRETEST"'eval "$real"
    tests() { printf "TESTRUN sec\ta.test\t2\t1\nTESTRUN sec\tb.test\t4\t3\n" > "$wt.times"; return 1; }
    cardfailed() { mainreason="a.test: one: main"; repaired=$mainreason; rc=0; go=""; }
    pretest'
  allset
  [ "$RC" = 0 ] && [ -e "$FXWT.timesrec" ] &&
    jq -es 'any(.card == "c7" and .step == "test" and .before == "review" and .result == "pass"
      and .clocks["b.test"] == 4 and .times["b.test"] == 3)' "$ST/cards.jsonl" >/dev/null ||
    fail "missing passing file times before review: $(tail -1 "$ST/cards.jsonl"; tail "$T/$CASE/run.out")"
}

# An unreadable timing report must not tell the Test step to discard the runner's times.
t_pretesttimeserror() {
  ckpt after_build
  fx_in "${PRETEST}tests() { :; }; slowtests() { return 1; }
    pretest && [ -z \"\$go\" ]"
  allset
  [ "$RC" = 0 ] && [ ! -e "$FXWT.timesrec" ] && grep -q "could not read file times" "$T/$CASE/run.out" ||
    fail "timing error hidden or review stopped: $(tail "$T/$CASE/run.out")"
}

# Bug it catches: after a fit onto a moved main whose checks before a review passed (pretest(): again), the tests ran
# again with go left empty by prereview(), so a block in them (tests() wrote .stop: a file the run did not expect)
# ended pretest() with go empty, and cardreview() started the review of a blocked card.
t_pretestfitstop() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in "$PRETEST"'FIT="echo moved >> a.txt && git add a.txt"; contractgate() { return 0; }
    tests() { TN=$((TN + 1)); echo "tests $TN" >> "$o"; [ "$TN" != 1 ] || return 1; echo "an extra file" > "$wt.stop"; }
    go=end; pretest; echo "go=$go" >> "$o"'
  allset; [ "$(paste -sd '|' "$T/$CASE/order" 2>/dev/null)" = "tests 1|tests 2|block: test: an extra file|go=end" ] \
    || fail "pretest() blocked a card in its tests after a fit onto a moved main, but left go empty, so the review would start: $(cat "$T/$CASE/order" "$T/$CASE/run.out" 2>&1)"
}

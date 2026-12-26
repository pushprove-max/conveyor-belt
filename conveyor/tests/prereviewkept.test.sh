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

# A cold check used to run before review. Only an exact cached failure should stop the changed tests.
t_pretestcheckcache() {
  ckpt after_build
  tune --arg c 'echo run >> "$STUB/runs"; exit 1' '.test.checkCommand = $c' || fail "set check"
  fx_in 'real=$(declare -f treecheck); '"$PRETEST"'eval "$real"
    tests() { echo tests >> "$o"; }
    pretest; [ ! -e "$STUB/runs" ] || exit 1
    treecheck "$wt"; [ $? = 1 ] || exit 2
    pretested=""; pretest; [ "$(cat "$o")" = tests ] || exit 3
    touch "$wt/changed"; pretested=""; pretest'
  allset
  [ "$RC" = 0 ] && [ "$(wc -l < "$T/$CASE/order")" -eq 2 ] && [ "$(cat "$STUB/runs")" = run ] ||
    fail "pretest ran checks or skipped tests on the wrong tree: $(cat "$T/$CASE/run.out")"
}

# A fix between checks used to lose the first tree's recovery.
t_checkretrytree() {
  ckpt after_build
  tune --arg c 'echo run >> "$STUB/runs"
    [ -f changed ] || [ -f "$STUB/again" ] || { touch "$STUB/again"; echo "FAIL x: TimeoutExpired"; exit 1; }' '.test.checkCommand = $c' ||
    fail "could not set the project check"
  # PRETEST stubs the checks and the lock that appends the record. Keep both real.
  fx_in 'real=$(declare -f treecheck locked); '"$PRETEST"'eval "$real"
    tests() { :; }
    treecheck "$wt" || exit 1
    FIX="touch changed"; session "$wt" "$sprompt" fix
    treecheck "$wt" || exit 2
    pretest'
  allset
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/runs")" -eq 3 ] &&
    jq -es 'any(.step == "test" and .result == "pass" and .reason == "The checks ran again: FAIL x: TimeoutExpired")' "$ST/cards.jsonl" >/dev/null ||
    fail "the new tree lost the first check's retry: $(tail -1 "$ST/cards.jsonl"; tail "$T/$CASE/run.out")"
}

# Run both selections. A list alone cannot show that the runner skipped a file or asked for a slot.
prepassfx() { # <change> <between runs> <expected second starts> [pack edit]
  setup '[]'
  tune "${4:-.}"
  fx_wt "$1" s.test.sh spine input one p.test.sh $'t_one() {\n  echo one\n}\nt_two() {\n  echo two\n}'
  printf '%s\n' 'echo "$CONVEYOR_TEST_FILE" >> "$STUB/starts"' \
    'if [ "$CONVEYOR_TEST_FILE" = o.test.sh ]; then printf "TESTRUN inputs\to.test.sh\tinput\n" >> "$CONVEYOR_TEST_LOG/inputs"; fi' \
    'if [ "$CONVEYOR_TEST_FILE" = r.test.sh ]; then printf "TESTRUN case\tr.test.sh\tone\n" >> "$CONVEYOR_TEST_LOG/cases-run"; fi' \
    'printf "%s" "$CONVEYOR_TEST_CASES" >> "$STUB/filters"' > "$STUB/test-cmd"
  # shellcheck disable=SC2016 # evaluated by fx_in
  fx_in 'real=$(declare -f tests owntests locked); '"$PRETEST"'eval "$real"
    pretest && [ -z "$go" ] && grep -qxF o.test.sh "$STUB/starts" || exit 1
    : > "$STUB/starts"
    slot_ask() { touch "$STUB/asked"; }
    '"$2"' || exit 1
    tests "$wt" && testrec "$wt" 0 0 > "$STUB/record"'
  allset
  [ "$RC" = 0 ] && [ "$(sort "$STUB/starts" | paste -sd,)" = "$3" ] ||
    fail "expected $3 after review: $(cat "$T/$CASE/run.out" "$STUB/starts" "$FXWT.test" "$FXWT.rerun" 2>&1)"
}

# An unchanged pass used to wait for a slot even with no file left to start.
t_prepassslot() {
  prepassfx 'echo own > o.test.sh' : ''
  [ ! -e "$STUB/asked" ] && jq -e --arg sha "$(git -C "$FXWT" rev-parse HEAD)" \
    '.why["o.test.sh"] == ["kept from the run at \($sha)"]' "$STUB/record" >/dev/null &&
    jq -e '.units == ["o.test.sh"]' "$FXWT.passed" >/dev/null || fail "slot requested or pass lost: $(cat "$STUB/record" "$FXWT.passed")"
}

# Neither a changed-case filter nor a runner's own filter proves a whole file passed.
t_prepassspine() {
  prepassfx 'echo own > o.test.sh; sed "s/echo one/echo changed/" p.test.sh > r.test.sh && cat r.test.sh > p.test.sh' : \
    p.test.sh,r.test.sh,s.test.sh '.test.cardSpine = ["s.test.sh"]'
  grep -qxF $'p.test.sh\tone' "$STUB/filters" || fail "pretest did not filter p.test.sh"
}

# A fix outside the recorded inputs must still invalidate a whole pretest pass.
t_prepassfix() {
  prepassfx 'echo own > o.test.sh' 'echo fix >> "$wt/a.txt" && git -C "$wt" add a.txt' a.test.sh,o.test.sh
}

# Fitting onto main must rerun the linked file and reader without losing the unrelated pass.
t_prepassmain() {
  prepassfx 'echo own > o.test.sh; echo other > other.test.sh; echo linked >> a.test.sh' \
    'echo two >> "$R/input" && echo two >> "$R/a.txt" && git -C "$R" commit -qm changed -- input a.txt &&
      settle "$c" "$n" "$wt" "$sprompt" land "$issue" &&
      [ "$(git -C "$wt" rev-parse HEAD)" = "$(git -C "$R" rev-parse HEAD)" ]' a.test.sh,o.test.sh
  jq -e '.why["other.test.sh"] | any(startswith("kept from the run at "))' "$STUB/record" >/dev/null ||
    fail "lost the unaffected pass on moved main: $(cat "$STUB/record")"
}

# A pack trigger invalidates the pass even when the runner named no such input.
t_prepasstrigger() {
  prepassfx 'echo own > o.test.sh' 'echo two >> "$R/a.txt" && git -C "$R" commit -qm changed -- a.txt' \
    o.test.sh '.test.triggers = ["a.txt"]'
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

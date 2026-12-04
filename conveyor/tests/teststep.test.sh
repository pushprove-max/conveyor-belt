#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the rule Test step (rules.teststep, lib/testrun.sh testskip()). solo, a card has no Test step while
# Cards at once is 1; above 1 the step runs again; a main-red fix card keeps its step always; and solo with the rule
# Only the Test step runs tests on is refused, so some test always runs before a card lands; so is the rule Skip the
# Test step (rules.testskip) on with it.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ctlrec.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
# shellcheck disable=SC2034 # the closure tool reads this line; the cases here do not use SRC
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
SOLOWHY='the rule Test step is Off with 1 card and Cards at once is 1: no test ran'

# Bug it catches: with teststep=solo and Cards at once 1 the card still ran its tests (before its first review: the
# run is turned on, $STUB/pretests; at its Test step; or on main's code for its bug-card check, each run a line of
# $STUB/mainruns), or its test or bugproof line did not say which rule skipped them (it named the rule Skip the Test
# step, which is off), or the card did not land.
t_teststepsolo() {
  local out
  setup "[$(issue 7 2026-01-01 bug)]"; echo "$GO" > "$STUB/review.1"; provenbug; : > "$STUB/pretests"
  echo 'echo x >> "$STUB/mainruns"; bash a.test.sh' > "$STUB/mainrun-cmd"
  loop control cap 1 > /dev/null && loop control rules teststep=solo > /dev/null || fail "control cap 1 and rules teststep=solo were not taken: $(loop control | jq -c .rules)"
  # loop: the rule is read at each step of a card (the run before its review, the bug-card check, the Test step); only a whole card shows that none ran a test and the card lands
  out=$(loop run 1 2>&1) || fail "the loop failed with teststep=solo at Cards at once 1: $out"
  [ ! -s "$STUB/tests" ] || fail "with teststep=solo at Cards at once 1, the card ran its tests: $(st 'select(.step == "test")')"
  [ "$(st 'select(.issue == 7 and .step == "test") | "\(.result): \(.reason)"')" = "skipped: $SOLOWHY" ] \
    || fail "the card's test line is not one skipped line that names the rule Test step: $(st 'select(.issue == 7 and .step == "test")')"
  [ ! -e "$STUB/mainruns" ] || fail "with teststep=solo at Cards at once 1, the bug-card check ran the card's test on main's code"
  [ -z "$(st 'select(.issue == 7 and (.step == "test" or (.step == "start" and .of == "test")) and .before == "review")')" ] \
    || fail "with teststep=solo at Cards at once 1, the card began or recorded a test run before its review: $(st 'select(.issue == 7 and .before == "review")')"
  [ "$(st 'select(.issue == 7 and .step == "bugproof") | "\(.result): \(.reason)"')" = "skipped: $SOLOWHY" ] \
    || fail "the card's bugproof line does not say the check was skipped for the rule Test step: $(st 'select(.issue == 7 and .step == "bugproof")')"
  [ -n "$(st 'select(.issue == 7 and .step == "landed") | .sha')" ] || fail "with teststep=solo, the card did not land: $out"
}

# Bug it catches: a cap lowered to 1 stops no card, so two cards can be on the belt at Cards at once 1; the skip held
# for each of them, and neither was tested on the main the other moved. With card c2's process running and no end
# line, c1 keeps its Test step; c1's own open record does not count. Also (the review's case): c2 landed after c1
# started, then Solo was applied, and c1 skipped its tests on the main that c2 moved; it keeps its Test step. A card
# c0 that landed before c1 started moved nothing under c1, so c1 still skips with c0 alone.
t_teststepalone() {
  local out
  setup '[]'
  loop control rules teststep=solo > /dev/null && loop control cap 1 > /dev/null || fail "control rules teststep=solo or cap 1 was refused"
  sleep 60 & C2PID=$! # sleep: no wait; a live process stands for card c2's, killed below
  export C2PID
  out=$(engine_once 'record c0 6 landed ok "{\"time\": \"2026-01-01T00:00:00Z\"}"; record c1 7 worktree ok "{\"pid\": $$, \"started\": \"$(p_started $$)\"}"
    testskip c1 && echo skip || echo run; record c2 8 worktree ok "{\"pid\": $C2PID, \"started\": \"$(p_started "$C2PID")\"}"
    testskip c1 && echo skip || echo run; record c2 8 landed ok; testskip c1 && echo skip || echo run')
  kill "$C2PID" 2>/dev/null
  [ "$out" = $'skip\nrun\nrun' ] || fail "with teststep=solo at cap 1, testskip c1 after c0 landed before it, with card c2 open, then c2 landed after c1 started, gave: $out (want skip, run, run)"
}

# Bug it catches (the review's case): a card started with the rule Only the Test step runs tests on, so its sessions
# ran no test (they read CARDCTL); Solo applied during its build turned the rule off in the live record, and the Test
# step skipped too, so the card landed with no test at all. It keeps its Test step.
t_teststeponlystart() {
  local out rec
  setup '[]'
  loop control rules teststeponly=on > /dev/null && rec=$(loop control) || fail "control rules teststeponly=on was refused"
  loop preset apply solo > /dev/null || fail "preset apply solo failed"
  out=$(CARDCTL=$rec engine_once 'testskip c1 && echo skip || echo run') && [ "$out" = run ] \
    || fail "a card started with teststeponly on skipped its Test step after Solo was applied (testskip c1 gave $out)"
  out=$(engine_once 'testskip c1 && echo skip || echo run') && [ "$out" = skip ] || fail "a card started under Solo did not skip its Test step (testskip c1 gave $out)"
}

# Bug it catches (the review's case): at Cards at once 1, Test step was turned to Off with 1 card while a lone card's
# Test step ran; the run passed, but the test line read the rule again after it, recorded skipped (no test ran) and
# left out the Make it run check, so the card landed though its test step never ran its file f.test.sh. The test line
# is the pass, and the check blocks the card.
t_teststepmidrun() {
  local out
  setup "[$(issue 7 2026-01-01 bug | jq -c '.title = "Make the test file f.test.sh run"')]"
  echo 'echo never' > "$R/f.test.sh" && git -C "$R" add f.test.sh && git -C "$R" commit -qm 'a test' && git -C "$R" push -q origin main || fail "main's file"
  echo "$GO" > "$STUB/review.1"
  loop control cap 1 > /dev/null || fail "control cap 1 was refused"
  # The Test step's run turns the rule to solo as it runs (the stub test command of setup, with that command added).
  printf 'echo x >> "$STUB/tests"; CONVEYOR_MAIN=%q CONVEYOR_CARDS=%q bash %q control rules teststep=solo > /dev/null\n' "$R" "$T/$CASE/cards" "$SRC/conveyor.sh" > "$STUB/test-cmd"
  # loop: the rule is read before the Test step's run and again after it; only a whole card has a run between the two reads
  out=$(loop run 1 2>&1) || fail "the loop failed: $out"
  [ -s "$STUB/tests" ] && [ "$(loop control | jq -r .rules.teststep)" = solo ] || fail "the Test step did not run the tests that turn the rule to solo: $(loop control | jq -c .rules)"
  [ "$(st 'select(.issue == 7 and .step == "test" and .before != "review") | .result')" = pass ] \
    || fail "with teststep turned to solo during a run that passed, the test line is not the pass: $(st 'select(.issue == 7 and .step == "test")')"
  [ "$(st 'select(.step == "blocked") | .reason')" = "test: the card's test step did not run the test file f.test.sh: the test command still does not run it, or it ran none of its cases" ] \
    || fail "with teststep turned to solo during the run, the Make it run check was left out: $(st 'select(.step | IN("blocked", "landed"))')"
}

# Bug it catches: the skip held while Cards at once is above 1, where a second card can land between a card's build and
# its landing; or it read the cap or the rule the card started on, so a cap raised since let two cards overlap
# untested, or Test step turned back On held only for cards started after; or a main-red fix card lost the Test step that proves it fixes main; or the default record was not on.
t_teststepcap() {
  local out rec
  setup '[]'
  [ "$(loop control | jq -r .rules.teststep)" = on ] || fail "a new control record does not have the rule Test step on: $(loop control | jq -c .rules)"
  out=$(engine_once 'testskip c1 && echo "skip: $TESTSKIPPED" || echo run') && [ "$out" = run ] || fail "with teststep on, testskip c1 gave: $out"
  loop control rules teststep=solo > /dev/null && loop control cap 1 > /dev/null || fail "control rules teststep=solo or cap 1 was refused"
  out=$(engine_once 'testskip c1 && echo "skip: $TESTSKIPPED" || echo run') && [ "$out" = "skip: $SOLOWHY" ] || fail "with teststep=solo and cap 1, testskip c1 gave: $out"
  rec=$(loop control)
  loop control cap 2 > /dev/null || fail "control cap 2 was refused"
  out=$(CARDCTL=$rec engine_once 'testskip c1 && echo skip || echo run') && [ "$out" = run ] \
    || fail "with teststep=solo, a card started at cap 1 skipped its Test step after the cap went to 2 (testskip c1 gave $out)"
  loop control cap 1 > /dev/null && loop control rules teststep=on > /dev/null || fail "control cap 1 or rules teststep=on was refused"
  out=$(CARDCTL=$rec engine_once 'testskip c1 && echo skip || echo run') && [ "$out" = run ] \
    || fail "a card started with teststep=solo skipped its Test step after the rule was turned back On (testskip c1 gave $out)"
  loop control rules teststep=solo > /dev/null
  loop control cap off > /dev/null && out=$(engine_once 'testskip c1 && echo skip || echo run') && [ "$out" = run ] || fail "with teststep=solo and cap off, testskip c1 gave: $out"
  loop control cap 1 > /dev/null
  out=$(engine_once 'echo "{\"reds\": [{\"card\": \"c9\", \"sha\": \"abc\", \"cases\": []}]}" > "$MAINRED"; testskip c9 && echo skip || echo run') && [ "$out" = run ] \
    || fail "with teststep=solo and cap 1, the main-red fix card c9 lost its Test step (testskip c9 gave $out)"
}

# Bug it catches: teststep=solo was taken with teststeponly=on, in either order or in one command, so no test at all
# ran before a card landed; or the refusal changed the record anyway.
t_teststeprefuse() {
  local out before
  setup '[]'
  loop control rules teststeponly=on > /dev/null || fail "control rules teststeponly=on was refused"
  before=$(loop control | jq -c .rules)
  out=$(loop control rules teststep=solo 2>&1); [ $? = 2 ] && [[ $out == *"teststep=solo with teststeponly=on is refused"* ]] \
    || fail "control rules teststep=solo with teststeponly on was not refused: $out"
  [ "$(loop control | jq -c .rules)" = "$before" ] || fail "the refused control rules teststep=solo changed the record: $(loop control | jq -c .rules)"
  loop control rules teststeponly=off > /dev/null && loop control rules teststep=solo > /dev/null || fail "control rules teststep=solo with teststeponly off was refused"
  out=$(loop control rules teststeponly=on 2>&1); [ $? = 2 ] && [[ $out == *refused* ]] || fail "control rules teststeponly=on with teststep=solo was not refused: $out"
  loop control rules teststep=on > /dev/null || fail "control rules teststep=on was refused"
  out=$(loop control rules teststep=solo teststeponly=on 2>&1); [ $? = 2 ] || fail "control rules teststep=solo teststeponly=on in one command was not refused: $out"
  out=$(loop control rules teststep=off 2>&1); [ $? = 2 ] || fail "control rules teststep=off was taken; the rule is on or solo: $out"
}

# Bug it catches: testskip=on (Skip the Test step) was taken with teststeponly=on, in either order or in one command,
# so neither the Test step nor the sessions ran a test before a card landed; or the refusal changed the record, or its
# reason did not name the rule that was already on.
t_testskiprefuse() {
  local out before
  setup '[]'
  loop control rules teststeponly=on > /dev/null || fail "control rules teststeponly=on was refused"
  before=$(loop control | jq -c .)
  out=$(loop control rules testskip=on 2>&1); [ $? = 2 ] && [[ $out == *"testskip=on with teststeponly=on is refused"* ]] \
    || fail "control rules testskip=on with teststeponly on was not refused naming teststeponly: $out"
  [ "$(loop control | jq -c .)" = "$before" ] || fail "the refused control rules testskip=on changed the record: $(loop control | jq -c .)"
  loop control rules teststeponly=off > /dev/null && loop control rules testskip=on > /dev/null || fail "control rules testskip=on with teststeponly off was refused"
  before=$(loop control | jq -c .)
  out=$(loop control rules teststeponly=on 2>&1); [ $? = 2 ] && [[ $out == *"testskip=on with teststeponly=on is refused"* ]] \
    || fail "control rules teststeponly=on with testskip on was not refused naming testskip: $out"
  [ "$(loop control | jq -c .)" = "$before" ] || fail "the refused control rules teststeponly=on changed the record: $(loop control | jq -c .)"
  # With teststep solo too, the refusal names both rules that are on, not only the Solo pair.
  loop control rules teststep=solo > /dev/null || fail "control rules teststep=solo with testskip on was refused"
  out=$(loop control rules teststeponly=on 2>&1); [ $? = 2 ] && [[ $out == *"testskip=on with teststeponly=on is refused"* && $out == *"teststep=solo with teststeponly=on is refused"* ]] \
    || fail "control rules teststeponly=on with testskip on and teststep solo did not name both refusals: $out"
  loop control rules testskip=off teststep=on > /dev/null || fail "control rules testskip=off teststep=on was refused"
  out=$(loop control rules testskip=on teststeponly=on 2>&1); [ $? = 2 ] || fail "control rules testskip=on teststeponly=on in one command was not refused: $out"
}

# Bug it catches: a record an older engine saved with testskip and teststeponly both on made every control command
# exit 2, a read and stop too, as each was checked for the pair; only a change to the test rules is checked.
t_testskipsaved() {
  local out before x
  setup '[]'
  loop control > /dev/null || fail "control (a read) failed before the pair was saved"
  jq -c '.rules.testskip = true | .rules.teststeponly = true' "$ST/control.json" > "$ST/control.new" && mv "$ST/control.new" "$ST/control.json"
  out=$(loop control 2>&1) || fail "control (a read) of a saved testskip and teststeponly on was refused: $out"
  out=$(ctlrec stop 2>&1) && [ "$(jq -r .mode <<<"$out")" = stop ] || fail "control stop with a saved testskip and teststeponly on was refused: $out"
  out=$(loop control rules teststep=solo 2>&1); [ $? = 2 ] || fail "control rules teststep=solo onto the saved pair was taken: $out"
  # Bug it catches too (review E8): an explicit testskip=on or teststeponly=on onto the saved pair stores the same
  # values, and was taken as no change to the test rules.
  before=$(loop control | jq -c .)
  for x in testskip=on teststeponly=on; do
    out=$(loop control rules "$x" 2>&1); [ $? = 2 ] && [[ $out == *"testskip=on with teststeponly=on is refused"* ]] \
      || fail "control rules $x onto the saved testskip and teststeponly on was not refused naming the other rule: $out"
  done
  [ "$(loop control | jq -c .)" = "$before" ] || fail "a refused control rules testskip=on or teststeponly=on changed the record: $(loop control | jq -c .)"
  out=$(loop control rules pushbatch=on 2>&1) || fail "control rules pushbatch=on (no test rule) with the saved pair was refused: $out"
  out=$(ctlrec rules testskip=off 2>&1) && [ "$(jq -c '.rules | [.testskip, .teststeponly]' <<<"$out")" = '[false,true]' ] \
    || fail "control rules testskip=off did not clear the saved pair: $out"
}

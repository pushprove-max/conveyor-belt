#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the nightly run's notice when the pack names test.main and the rule nightly is off (nightlyoff(),
# lib/control.sh): doctor's line (doctor(), lib/setup.sh) and the one Needs you note a loop's start writes for a
# record from before the rule (nightlyask(), run() in lib/run.sh), and both as the snapshot shows them to the Board
# (snaptail.testsin(), snapneeds.nightly()). The doctor helpers are doctor.test.sh's
# (doctordone) and setup.test.sh's (sample).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/setup.sh"

NIGHTLYWORDS='test.main is set, but the nightly run is off (rules.nightly): the whole test on main runs only when you start it'

# Only the filed issue shows whether a card must prove a pass on main before it lands.
t_nightlycase() {
  setup '[]'
  tune '.test.main = "echo \"FAIL [broken]: mismatch\"; exit 1"'
  loop main-test || fail "main-test failed to record the named failure"
  jq -e --arg item "The failing cases named above pass in the card's Test step, and a focused test covers their cause." \
    '.body | endswith("## Done when\n- " + $item)' "$STUB/filed" >/dev/null || fail "named failure asks for the wrong check: $(cat "$STUB/filed")"
}

# A short run has a synthetic case name. Its issue must not ask the card to rerun the suite.
t_nightlyshort() {
  setup '[]'
  tune '.test.main = "echo ok one"'
  echo '{"full":2}' > "$ST/maintest.json"
  loop main-test || fail "main-test failed to record the short run"
  jq -e '.body | endswith("## Done when\n- The cause of the short or failing whole test run is fixed and covered by a focused test.")' \
    "$STUB/filed" >/dev/null || fail "short run asks for the wrong check: $(cat "$STUB/filed")"
}

# Bug it catches: a project that had test.main set before the nightly run became opt-in is told nothing by doctor
# (no line with the rule off), or is told so wrongly: with the rule on, or with no test.main to run.
t_doctornightly() {
  local X out p; doctordone; p=$S/.conveyor/project.json
  jq '.test.main = "exit 0"' "$p" > "$p.new" && mv "$p.new" "$p" || fail "test.main was not put in the pack"
  out=$(cd "$S" && bash "$X" doctor 2>&1)
  grep -qxF "note: $NIGHTLYWORDS" <<<"$out" || fail "doctor with test.main and the rule nightly off did not say the nightly line: $out"
  (cd "$S" && CONVEYOR_MAIN=$S bash "$X" control rules nightly=on >/dev/null) || fail "control rules nightly=on failed"
  out=$(cd "$S" && bash "$X" doctor 2>&1)
  ! grep -qF "$NIGHTLYWORDS" <<<"$out" || fail "doctor said the nightly line with the rule nightly on: $out"
  (cd "$S" && CONVEYOR_MAIN=$S bash "$X" control rules nightly=off >/dev/null) || fail "control rules nightly=off failed"
  jq 'del(.test.main)' "$p" > "$p.new" && mv "$p.new" "$p" || fail "test.main was not taken out of the pack"
  out=$(cd "$S" && bash "$X" doctor 2>&1)
  ! grep -qF "$NIGHTLYWORDS" <<<"$out" || fail "doctor said the nightly line for a pack with no test.main: $out"
}

# Bug it catches: a loop start after the update, in a project with test.main and a control record from before the
# rule (no rules.nightly key), writes no Needs you note, starts the whole test on main, or writes the note again at
# the next start.
t_nightlyask() {
  local c n1 n2
  setup '[]'; c=$ST/control.json; tune '.test.main = "exit 0"'
  jq -e '.rules | has("nightly") | not' "$c" >/dev/null || fail "the seeded control record already names rules.nightly"
  # loop: the note is a step of the loop's start; only a real start shows that run() writes it, and only once
  loop run > "$STUB/log" 2>&1
  n1=$(jq -c '[.nightlyAsked, .nightlyNote]' "$c")
  jq -e --arg w "$NIGHTLYWORDS" '.nightlyAsked == true and (.nightlyNote.reason | startswith($w) and contains("`conveyor.sh control rules nightly=on`"))
    and (.nightlyNote.at | test("^[0-9]{4}-"))' "$c" >/dev/null \
    || fail "the first start did not write the one note with the words and the command, and nightlyAsked: $n1 $(cat "$STUB/log")"
  # maintest()'s record and worktree (MAINTEST, lib/paths.sh; $CARDS/maintest/wt): none, as no run starts.
  [ ! -e "$ST/maintest.json" ] && [ ! -e "$T/$CASE/cards/maintest" ] || fail "the note started the whole test on main"
  # The start's write puts the rule's default in the record too; taking it and the note out leaves nightlyAsked alone
  # to keep the next start from writing a second note.
  jq 'del(.rules.nightly, .nightlyNote)' "$c" > "$c.new" && mv "$c.new" "$c" || fail "the record was not changed"
  # loop: the second start, as above
  loop run >> "$STUB/log" 2>&1
  n2=$(jq -c '[.nightlyAsked, .nightlyNote]' "$c")
  [ "$n2" = '[true,null]' ] || fail "the next start wrote a second note: $n2 $(cat "$STUB/log")"
}

# Bug it catches: the real snapshot leaves out the Tests page's chip (tests.nightlyOff) or the start's note
# (needsYou.nightly) for a pack with test.main and the rule off, or keeps the note, which says test.main is set, once
# the pack names no test.main.
t_nightlysnap() {
  local c out
  setup '[]'; c=$ST/control.json; tune '.test.main = "exit 0"'
  # The record as a loop's start leaves it (t_nightlyask): the note, nightlyAsked and the rule off.
  jq '.rules.nightly = false | .nightlyAsked = true | .nightlyNote = {at: "2026-12-06T10:00:00Z", reason: "the note"}' "$c" > "$c.new" \
    && mv "$c.new" "$c" || fail "the record was not changed"
  out=$(loop snapshot --fresh | jq -c '[.tests.nightlyOff, .needsYou.nightly.reason]') || fail "snapshot failed: $out"
  [ "$out" = "$(jq -cn --arg w "$NIGHTLYWORDS" '[$w, "the note"]')" ] || fail "the snapshot with test.main and the rule off: $out"
  tune 'del(.test.main)'
  out=$(loop snapshot --fresh | jq -c '[.tests.nightlyOff, .needsYou.nightly]') || fail "snapshot failed: $out"
  [ "$out" = '[null,null]' ] || fail "the snapshot with no test.main kept the chip or the note: $out"
}

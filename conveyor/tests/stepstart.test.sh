#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the start lines of what a card does between its review and its Test or Land step (betweenstart(),
# lib/records.sh: a fit onto main in settle(), lib/claim.sh, and a lint run after a review, a fit or a fix round in
# lintgate() and lintwait(), lib/lint.sh), the waits on the start line of the Test or Land step (HOLDSWAITS, line()), and the
# engine's readers of the step a card is in, which read past those start lines (stepline: halt(), stuckcard()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/lintgate.sh"

# Card c7's lines in order, "<step> <what>" each joined by commas: a start line's of, a fit line's fitKind, a lint
# line's gate.
stepsof() { st 'select(.card == "c7") | "\(.step) \(if .step == "start" then .of elif .step == "fit" then .fitKind elif .step == "lint" then .lint.gate else .result end)"' | paste -sd,; }

# Bug it catches: the fit after a GO review wrote its fit line with no start line before it, so the Board had no step
# for the seconds of the fit and drew the card in its build. c7 adds a line to a.txt; main moved (other.txt), so
# settle() fits the change onto it: a start line of the fit, then the fit line.
t_stepstartfit() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo seven >> a.txt' a.txt $'one\ntwo'
  echo other > "$R/other.txt"; git -C "$R" add other.txt; git -C "$R" commit -qm "title 8 (#8)" || fail "main could not move"
  fx_in 'cd "$R" || exit 9; caught="" waitsec=0 behind="[]" parsecheck="" trc="" sec="" ph="" vl=""
    settle c7 7 "$FXWT" "Build the issue." land "{}"; echo "settle: $?"'
  grep -qx 'settle: 0' "$T/$CASE/run.out" && [ "$(stepsof)" = 'start fit,fit clean' ] \
    || fail "settle() fitting c7 onto a main that moved did not write a start line of the fit, then its fit line: $(stepsof); $(cat "$T/$CASE/run.out")"
  recok "$ST/cards.jsonl" "a fit's start line"
}

# Bug it catches: a lint run after a review (the landing gate, and the gate of a card that waits at its claim) wrote
# its lint line with no start line before it, so the Board had no step for its seconds; or the review gate's run right
# after the build (no lrelint), before any review, wrote one too. c7 changes line 1 of b.txt; the review gate passes, main then changes b.txt, so
# the landing gate runs lint again, and the waiting card's gate runs it once more.
t_stepstartlint() {
  gatesetup '[]'
  fx_wt 'sed -i "1s/.*/card/" b.txt' b.txt "$(seq 10)"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'lintgate c7 7 "$FXWT" "{}" prompt br; echo "rc1=$?"
    echo main >> "$R/b.txt" && git -C "$R" commit -qam "main moves" && git -C "$FXWT" diff --cached --binary > "$FXWT.p" \
      && git -C "$FXWT" reset -q --hard main && git -C "$FXWT" apply --index "$FXWT.p" || exit 3
    lintgate c7 7 "$FXWT" "{}" prompt br land; echo "rc2=$?"
    lintwait c7 7 "$FXWT"; echo "rc3=$?"'
  [ "$(grep '^rc' "$T/$CASE/run.out" | paste -sd' ')" = 'rc1=0 rc2=0 rc3=0' ] && [ "$(stepsof)" = 'lint review,start lint,lint land,start lint,lint wait' ] \
    || fail "the review gate, then the landing gate and the waiting card's gate after main moved, did not write a start line before each lint run after a review alone (3: no refit): $(stepsof); $(cat "$T/$CASE/run.out")"
  recok "$ST/cards.jsonl" "a lint run's start line"
}

# Bug it catches: the review gate's lint run after its fix session wrote its lint line with no start line, so the Board
# drew "between steps" for its seconds. c7's change holds a BAD line; the gate finds it, the fix session (a stand-in)
# takes it out, and the gate runs lint again: a start line of that run, then its lint line.
t_stepstartlintfix() {
  gatesetup '[]'
  fx_wt 'echo BAD >> a.txt' b.txt base
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'checked() { :; }; session() { sed -i "/BAD/d" "$1/a.txt"; echo "{}"; }
    lintgate c7 7 "$FXWT" "{}" prompt br; echo "rc=$?"'
  grep -qx 'rc=2' "$T/$CASE/run.out" && [ "$(stepsof)" = 'lint review,start fix,start lint,lint review' ] \
    || fail "the review gate's lint run after its fix session has no start line before it: $(stepsof); $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the review gate's run on a later pass of the review loop (lrelint, card()), after a fit onto main
# that moved, wrote its lint line with no start line, so the Board drew "between steps" for its seconds. c7 adds a
# line to a.txt; main moved (other.txt): settle() fits the change onto it, then the review gate runs lint.
t_stepstartlintfit() {
  gatesetup "[$(issue 7 2026-01-01)]"; fx_wt 'echo seven >> a.txt' a.txt $'one\ntwo'
  echo other > "$R/other.txt"; git -C "$R" add other.txt; git -C "$R" commit -qm "title 8 (#8)" || fail "main could not move"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 9; caught="" waitsec=0 behind="[]" parsecheck="" trc="" sec="" ph="" vl="" lrelint=1
    settle c7 7 "$FXWT" "Build the issue." land "{}"; echo "settle: $?"; lintgate c7 7 "$FXWT" "{}" prompt br; echo "rc=$?"'
  grep -qx 'settle: 0' "$T/$CASE/run.out" && grep -qx 'rc=0' "$T/$CASE/run.out" && [ "$(stepsof)" = 'start fit,fit clean,start lint,lint review' ] \
    || fail "the review gate's lint run after a fit, on a later pass, has no start line before it: $(stepsof); $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the waits of a card between its last line and its Test step (here its wait at the claim for its turn
# to test, waitlap(), lib/claim.sh) went on the test line after the step, so nothing named them where they were; or
# a start line of a wait (waitFor cap) or of the fit took them, and the cap wait still open was lost. The test step's
# start line holds the claim wait, its notes go, and the test line holds its own slot wait alone.
t_stepstartwaits() {
  local w
  setup '[]'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" && mkdir -p "$CARDS" || exit 9; W=$CARDS/c7
    printf "cards %s\n" "$((EPOCHSECONDS - 5))" > "$W.waitlap" && waitlap c7 "$W" || exit 3
    record c7 7 start ok "{\"of\":\"test\",\"waitFor\":\"cap\"}"; betweenstart c7 7 fit
    began c7 7 test && [ ! -e "$CARDS/c7.waits" ] || exit 4
    record c7 7 test pass "{\"wait\": 3}"'
  w=$(jq -sc 'map(select(.card == "c7") | [.step, .of, (.waits // [] | map("\(.name) \(.sec >= 5)"))])' "$ST/cards.jsonl")
  [ "$RC" = 0 ] && [ "$w" = '[["start","test",[]],["start","fit",[]],["start","test",["cards true"]],["test",null,["slot false"]]]' ] \
    || fail "a wait at the claim of 5 s, then a start line of a cap wait, of a fit and of the Test step, then a test line with wait 3: the lines' waits are $w, not the claim wait on the Test step's start line alone (3: no lap, 4: notes kept, rc $RC): $(cat "$T/$CASE/run.out")"
  recok "$ST/cards.jsonl" "the Test step's start line with waits"
}

# Bug it catches: the start line of a fit or a lint run at a card's landing turn (landturn(), lib/claim.sh) ended its
# land step for the engine: stop (halt()) stopped the card mid-landing, and shut and the stuck check (stuckcard())
# read it in a step named fit. c7's process is a stand-in that halt() must leave alive.
t_stepstarthalt() {
  local p
  setup '[]'
  sleep 60 & p=$! # sleep: the stand-in for c7's process, alive while halt() and stuckcard() read c7
  fx_in 'cd "$R" && mkdir -p "$CARDS" || exit 9
    record c7 7 worktree ok "$(pidfields '"$p"')" && record c7 7 start ok "{\"of\":\"land\"}" && betweenstart c7 7 fit && betweenstart c7 7 lint || exit 3
    stuckcard c7 any; echo "'"$p"' c7" | halt; echo "halted"'
  kill "$p" 2>/dev/null; wait "$p" 2>/dev/null
  [ "$(paste -sd, "$T/$CASE/run.out")" = "$p land running,halted" ] \
    || fail "c7 in its land step, a fit's and a lint run's start lines after: stuckcard c7 any and halt said $(paste -sd, "$T/$CASE/run.out"), not '$p land running' and nothing (rc $RC)"
}

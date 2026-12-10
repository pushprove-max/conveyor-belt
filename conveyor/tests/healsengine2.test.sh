#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine, each by a direct call of the function that had the fault: the
# land step of a main-red fix card (cardland(), lib/cardland.sh), the docs-only rebuild's test pass (cardlanding(),
# lib/cardland.sh) and the owner's skip-tests fix (skiptests(), lib/skiptests.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: a main-red fix card (c7) that went on because another open card (cother) held the case it fails on
# main (redelse(), from the real cardfailed()) landed though cother was shut after its waits (`reading fresh`, just
# before landturn()), main unchanged: no card was left to fix the case. cother is shut there by the real shut(), under
# the records' lock; the real land() must refuse c7 (REDGONE), main must not move, and c7 must lose its ready mark and
# go round to run its tests again (go=again). The run's own steps around the verdicts are stubbed, as in
# t_mainredfailclaim (mainredhold.test.sh).
t_h2redshut() {
  ckpt ready_to_land
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'jq -cn "{reds: [{sha: \"s\", card: \"c7\", cases: [{case: \"b.test: own\"}]}, {sha: \"s\", card: \"cother\", cases: [{case: \"a.test: one\"}]}]}" > "$MAINRED"
    record cother 0 picked ok "{\"mainRed\": \"s\"}"; record cother 0 blocked fail "{\"reason\": \"its fix rounds were used\"}"
    git -C "$R" rev-parse HEAD > "$T/$CASE/before"
    c=c7 n=0 br="" wt=$FXWT rc=1 own="" sec=1 issue="" go=end last="" fileup="" dec="" left="" yesfrom="" ro="[]" cwaived="" tskip="" cmsg=$(jq -r .msg "$FXWT.ready") redt="" redout=""
    depsmissing() { :; }; voidrun() { return 1; }; testfails() { echo "{}"; }; failline() { echo "{}"; }; testrulespass() { :; }
    verdicts() { echo "{\"mainRun\":{\"sha\":\"s\"},\"verdicts\":[{\"case\":\"a.test: one\",\"verdict\":\"main\"}]}"; }
    cardfailed; [ -n "$redt" ] || echo "fixture: cardfailed() did not go on by redelse()"
    reading() { { locked shut cother "[]" && ! redopen cother; } > /dev/null 2>&1 || echo "fixture: cother could not be shut" > "$T/$CASE/shut"; }
    cardland; echo "go=$go"'
  ! grep -q '^fixture:' "$T/$CASE/run.out" || fail "the fixture did not set up a pass by redelse(): $(cat "$T/$CASE/run.out")"
  [ ! -e "$T/$CASE/shut" ] || fail "the fixture's shut of cother at reading fresh did not close it: $(cat "$T/$CASE/run.out")"
  [ "$(git -C "$R" rev-parse HEAD)" = "$(cat "$T/$CASE/before")" ] || fail "the fix card landed after the card that held its case was shut: $(cat "$T/$CASE/run.out")"
  grep -qx 'go=again' "$T/$CASE/run.out" && [ ! -e "$FXWT.ready" ] \
    || fail "the fix card did not drop its ready mark and go round to test again: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: back from a docs-only landing rebuild (docpass), cardlanding() ran the push hook while the parse
# check of the merge (parsecheck) was still due, and the landing gate (cardtest(): mergeparse(), then pushgate()) ran it
# again. It must keep the test pass and leave the push checks to the landing gate, which runs the hook (pushgaterun())
# once, after the parse check (parses()); the log fails too if cardtest() stops calling pushgate(). settle() moves
# nothing (0); the lint and contract gates pass; a product check that fails ends the pass (block() logs it).
t_h2docspush() {
  setup '[]'
  fx_wt 'echo more >> doc.md; echo two >> a.txt' doc.md '# doc' a.txt one
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'pushgaterun() { echo push >> "$T/$CASE/push"; return 0; }; parses() { echo parse >> "$T/$CASE/push"; return 0; }
    redbrief() { :; }; settle() { return 0; }; lintgate() { return 0; }; contractgate() { return 0; }; began() { :; }
    checks() { return 1; }; block() { echo "block $4"; }; tmain=""
    echo "{\"issue\": 7}" > "$FXWT.ready"; parsecheck=1
    c=c7 n=7 br="" wt=$FXWT sprompt="" issue="" docpass=$(cardpatch "$FXWT" ":(exclude)*.md")
    cardlanding'
  [ "$(tr '\n' , < "$T/$CASE/push" 2>/dev/null)" = "parse,push," ] \
    || fail "the push hook of a docs-only rebuild did not run once, after the parse check: $(cat "$T/$CASE/push" "$T/$CASE/run.out" 2>&1)"
  jq -e '.tested == true' "$FXWT.ready" > /dev/null 2>&1 || fail "cardlanding() did not keep the test pass of a docs-only rebuild: $(cat "$FXWT.ready" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches: `skip-tests fix` said the card goes to a fix round, but a card that has had its TESTFIXES fix rounds
# (testroute(): block), or whose failures repeat a run's from before an earlier fix round (testroute(): repeat), is
# blocked. The command cannot read the card's own count or runs, so its line must name both outcomes.
# skiprun() and ownfailed() are stubbed: the run is a real process, as the command sends it TERM.
t_h2skipfix() {
  setup '[]'; mkdir -p "$T/$CASE/cards" || fail "the cards folder"
  local p; sleep 60 & p=$! # sleep: no wait, the stand-in test run that the command sends TERM to; killed below
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'skiprun() { echo "'"$p"'"; }; ownfailed() { return 0; }
    skiptests c7 fix'
  kill "$p" 2>/dev/null; wait "$p" 2>/dev/null
  grep -q 'goes to a fix round' "$T/$CASE/run.out" && grep -q "blocked with them instead if it has had its [0-9]* fix rounds for failed tests" "$T/$CASE/run.out" \
    || fail "skip-tests fix did not say that a card past its last fix round is blocked: $(cat "$T/$CASE/run.out")"
  grep -q "or if they repeat those of a run before an earlier fix round" "$T/$CASE/run.out" \
    || fail "skip-tests fix did not say that a card whose failures repeat is blocked: $(cat "$T/$CASE/run.out")"
}

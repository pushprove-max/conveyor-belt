#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: one landing turn (issue 2747; landturn() and landone(), lib/claim.sh, from cardland(), lib/cardland.sh):
# a card whose tests passed on main at X, refused as main moved to X+1, lands in one landing turn when its tested change
# still fits, its lint, product checks and project's checks run once there; else it takes the path of a refusal as before.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Card B (c7, fx_wt) makes BCHANGE (else: adds line 7 to a.txt) on main at X; card A (c8) makes ACHANGE (else: adds
# b.txt) on X. The pack's lint command is the stub linter $STUB/lint on *.txt, its product check $STUB/check and its
# project's checks (test.checkCommand) $STUB/cc: each notes its run in $STUB/ran as "<lint|check|cc> <fitted|old>"
# (fitted: A's b.txt is in the tree), then runs its body: <linter>, <check>, CC (else exit 0). B's claim is held by
# this shell, as card()'s is (turnon() counts a turn only then). B's ready file: <ready> "untested" (its tests have not
# run), else its tests passed there (tested()), that jq filter applied after. A lands in B's first landwait(), as
# cardland() calls it, so main is at X+1 as B goes to land. In one shell of the engine: <before>; B's step, BSTEP (else
# cardland), then "c7 <go>: <land()'s answer>" on run.out after A's "c8 landed"; "turn held" when a card still has the
# landing turn; <after>. X holds the <file> <content> pairs of the case's TURNMAIN array too, when it sets one.
turnland() { # <linter> <check> <ready> <before> <after>
  setup "[$(issue 7 2026-01-01),$(issue 8 2026-01-02),$(issue 9 2026-01-03)]"
  fx_wt "${BCHANGE:-echo seven >> a.txt}" a.txt $'one\ntwo\nthree\nfour\nfive\nsix' ${TURNMAIN[@]+"${TURNMAIN[@]}"}
  git -C "$R" worktree add -q --detach "$T/$CASE/cards/c8" main && (cd "$T/$CASE/cards/c8" && eval "${ACHANGE:-echo eight > b.txt}") \
    && git -C "$T/$CASE/cards/c8" add -A || fail "A's change could not be staged"
  local n body; for n in lint check cc; do
    case $n in lint) body=$1 ;; check) body=$2 ;; cc) body=${CC:-exit 0} ;; esac
    # shellcheck disable=SC2016 # expanded by the stub, which runs with the case's STUB
    printf '%s\n' 'echo "'"$n"' $([ -e b.txt ] && echo fitted || echo old)" >> "$STUB/ran"' "$body" > "$STUB/$n" || fail "the stub $n"
  done
  tune --arg l "bash $STUB/lint {files}" --arg k "$STUB/check" --arg cc "bash $STUB/cc" \
    '.lint = {commands: [{files: ["*.txt"], run: $l}]} | .checks = [$k] | .test.checkCommand = $cc'
  printf '%s\n' "$3" > "$STUB/ready"
  # cardland()'s variables, as card() sets them (lib/card.sh); its waits, the reading and the room under the cap are
  # stand-ins, as in fitrecord.test.sh: no release run and no cap here. A lands in B's first wait for the turn.
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 9
    releasewait() { :; }; redbrief() { :; }; began() { :; }; landextra() { :; }; caphold() { :; }; reading() { :; }
    landwait() { [ "$c" = c7 ] && [ ! -e "$STUB/a-landed" ] || return 0; : > "$STUB/a-landed"
      ( c=c8 n=8 wt=${FXWT%/*}/c8 cmsg=$'"'"'title 8 (#8)\n\nCloses #8'"'"'; cardland; echo "c8 $go" ); }
    go="" br="" sprompt="" issue="" last="" ups="" left="" dec="" yesfrom="" ro="[]" mates=() tskip="" cland="" parsecheck="" fileup="" cwaived="" me=$BASHPID
    echo "{\"pid\":$me,\"paths\":[\"a.txt\"]}" > "$FXWT.claim" && echo "{\"issue\": 7, \"msg\": \"title 7 (#7)\", \"extra\": {}}" > "$FXWT.ready" || exit 3
    [ "$(cat "$STUB/ready")" = untested ] || { tested "$FXWT" && readyput "$FXWT" "$(cat "$STUB/ready")"; } || exit 3
    '"$4"'
    c=c7 n=7 wt=$FXWT cmsg=$'"'"'title 7 (#7)\n\nCloses #7'"'"'; '"${BSTEP:-cardland}"'; echo "c7 $go: $t"
    ! turnon > /dev/null || echo "turn held"
    '"$5"
  [ "$RC" = 0 ] || fail "the landings could not run (exit $RC): $(cat "$T/$CASE/run.out")"
  [ ! -e "$T/$CASE/cards/land.turn" ] || fail "the landing turn was not given back: $(cat "$T/$CASE/cards/land.turn")"
}
# The land refused and fit lines of card <card>, "<step> <result> <reason or kind>" each, joined by commas.
landfits() { st "select(.card == \"$1\" and ((.step == \"land\" and .result == \"refused\") or .step == \"fit\")) | \"\(.step) \(.result) \(if .step == \"fit\" then .fitKind else .reason end)\"" | tr '\n' ,; }
# The runs of the stub checks and tests ($STUB/ran), joined by commas.
turnruns() { tr '\n' , < "$STUB/ran" 2>/dev/null; }

# D1. Bug it catches: B, refused as STALE (main moved to X+1 on another file), went back through its whole gate and
# tried again, and main could move again meanwhile (10 tries for one card). B goes through its Test step and landing as
# card() runs them (cardlanding(): its gates before the tests are stand-ins): its tests run once on X, A lands, then B
# lands in one landing turn: no land refused line, one fit line, its lint, product check and project's checks run once
# on the fitted tree, one test line. While B's checks run, card C (c9) tries to land: land() refuses it (TURNHELD) and
# main does not get C's file; once B landed, land() no longer refuses C for the turn (only as main moved).
t_landturnone() {
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  BSTEP=cardlanding turnland 'exit 0' 'exit 0' untested \
    'git -C "$R" worktree add -q --detach "${FXWT%/*}/c9" main && echo nine > "${FXWT%/*}/c9/c.txt" && git -C "${FXWT%/*}/c9" add -A || exit 3
    land9() { locked land c9 9 "${FXWT%/*}/c9" "title 9 (#9)" "{}"; }
    eval "realchecks () $(declare -f checks | sed 1d)"
    checks() { [ ! -e "$1/b.txt" ] || { echo "c9 in the turn of $(jq -r .card "$CARDS/land.turn"): $(land9)"; git -C "$R" cat-file -e main:c.txt 2>/dev/null && echo "c9 landed in the turn"; } >> "$STUB/inturn"; realchecks "$@"; }
    lintgate() { :; }; contractgate() { :; }; pushgate() { :; }; ownland() { return 1; }; testskip() { return 1; }; mainredhold() { return 9; }
    stepwait() { :; }; mutstep() { return 0; }; slowtests() { :; }; tests() { echo "tests $([ -e "$1/b.txt" ] && echo fitted || echo old)" >> "$STUB/ran"; }
    caught="" trc="" sec="" waitsec=0 behind="[]" ph="" vl="" docpass="" away="" apart="" queued="" tmain="" mk="" pfix="" kept=""' \
    'echo "c9 after: $(land9)"'
  [ "$(tr '\n' ' ' < "$T/$CASE/run.out")" = "c8 landed c7 landed:  c9 after: main moved since its checks and tests ran; nothing was landed " ] \
    || fail "A did not land, then B in one turn, then C found the turn free: $(cat "$T/$CASE/run.out")"
  [ "$(git -C "$R" show main:a.txt | tail -n 1)" = seven ] && [ "$(git -C "$R" show main:b.txt)" = eight ] \
    || fail "main does not hold both changes: $(git -C "$R" log --oneline)"
  [ "$(landfits c7)" = "fit ok clean," ] || fail "B's records do not hold one fit line and no land refused line: $(landfits c7)"
  [ "$(turnruns)" = "check old,cc old,tests old,lint fitted,check fitted,cc fitted," ] \
    || fail "B's tests did not run once before A landed, or its lint and checks not once each on the fitted tree: $(turnruns)"
  [ "$(st 'select(.card == "c7" and .step == "lint") | "\(.result) \(.lint.gate)"' | paste -sd,)" = 'pass land' ] \
    || fail "B's lint line in its turn: $(st 'select(.card == "c7" and .step == "lint")')"
  # Bug it catches: landturn() and turnchecks() wrote B's fit and lint lines in its turn with no start line of the fit or
  # of the lint run before each, so the Board had no step for their seconds.
  [ "$(st 'select(.card == "c7" and (.step | IN("fit", "lint")) or (.card == "c7" and (.of | IN("fit", "lint")))) | "\(.step) \(.of // .fitKind // .lint.gate)"' | paste -sd,)" = 'start fit,fit clean,start lint,lint land' ] \
    || fail "B's turn did not write a start line before its fit and before its lint run: $(st 'select(.card == "c7") | "\(.step) \(.of)"' | paste -sd,)"
  [ "$(st 'select(.card == "c7" and .step == "test") | .result' | paste -sd,)" = pass ] || fail "B's records hold more than its one test line: $(st 'select(.card == "c7" and .step == "test")')"
  [ "$(cat "$STUB/inturn")" = "c9 in the turn of c7: another card has the landing turn, as it lands first; nothing was landed" ] \
    || fail "C was not refused while B held the landing turn: $(cat "$STUB/inturn" 2>&1)"
}

# D2. Bug it catches: a check that fails on the fitted tree let the card land, or held the landing turn after it. The
# linter finds the card's own line 7 of a.txt on the fitted tree alone. B does not land; it goes back (again) to its
# landing gate with land()'s answer REFITNO, no land refused line (no STALE refusal), no other check run and the turn
# given back. That gate, run next as cardtest() runs it, runs the lint again (its pass was taken away) and gives the
# findings their fix session.
t_landturnlint() {
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  turnland '[ ! -e b.txt ] || { echo "a.txt:7: E1 the line is wrong"; exit 1; }' 'exit 0' '.' '' \
    'session() { printf "%s\n" "$2" > "$STUB/fixprompt"; return 1; }; lintgate c7 7 "$FXWT" "{}" prompt br land; echo "gate $?"'
  [ "$(sed -n 2p "$T/$CASE/run.out")" = "c7 again: a check failed on its change fitted onto main in its landing turn; nothing was landed" ] \
    && ! grep -qx 'turn held' "$T/$CASE/run.out" || fail "B was not sent back to its landing gate, the turn given back, on the failed lint: $(cat "$T/$CASE/run.out")"
  [ "$(git -C "$R" show main:a.txt | tail -n 1)" = six ] || fail "B landed though its lint failed on the fitted tree"
  [ "$(landfits c7)" = "fit ok clean," ] || fail "B's records hold a land refused line, or no fit: $(landfits c7)"
  [ "$(turnruns)" = "lint fitted,lint fitted," ] && grep -q '^# Lint findings' "$STUB/fixprompt" \
    || fail "the lint did not fail in the turn, then run again at the landing gate with a fix session: $(turnruns) $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the turn ran the lint and the product checks but not the project's checks (test.checkCommand), so a
# change that fails them on main as it is now (two cards that each add a helper of one name) landed. They fail on the
# fitted tree alone: B does not land and goes back to its landing gate (REFITNO), with no land refused line.
t_landturncc() {
  CC='[ ! -e b.txt ] || { echo "two helpers of one name"; exit 1; }' turnland 'exit 0' 'exit 0' '.' '' ''
  [ "$(sed -n 2p "$T/$CASE/run.out")" = "c7 again: a check failed on its change fitted onto main in its landing turn; nothing was landed" ] \
    || fail "B was not sent back to its landing gate on the failed project's checks: $(cat "$T/$CASE/run.out")"
  [ "$(git -C "$R" show main:a.txt | tail -n 1)" = six ] || fail "B landed though the project's checks failed on the fitted tree"
  [ "$(turnruns)" = "lint fitted,check fitted,cc fitted," ] && [ "$(landfits c7)" = "fit ok clean," ] || fail "B's checks in the turn, or its records: $(turnruns) $(landfits c7)"
}

# Bug it catches: a product check (.checks) failing on the fitted tree in landturn() let B land, left the landing turn
# held, or ran project checks after the failure; and on a tmain retry (cardtest() -> cardlanding()), a product-check
# failure blocked the card instead of converting into a failed test result.
t_landturncheck() {
  local tail
  # shellcheck disable=SC2016 # expanded by the check and in fx_in's shell
  turnland 'exit 0' '[ ! -e b.txt ] || { echo "product check failed on main"; exit 1; }' '.' '' \
    'echo "turnran $(tr "\n" , < "$STUB/ran")"
    lintgate() { :; }; contractgate() { :; }; pushgate() { :; }; settle() { return 0; }
    testrulespass() { :; }; mutsession() { printf "%s" "$7"; }; checked() { return 0; }
    session() { echo "{}"; }; block() { echo "blocked: $4"; go=end; }
    issue="{\"number\":7,\"title\":\"title 7\",\"body\":\"\",\"labels\":[]}" sprompt="Build the issue."
    tmain=1 tfix="" fixed=0 voids=0 repaired="" docpass="" mk="" tbefore="" from="" lintfixed=""
    go=end; cardlanding; echo "retry $go ready=$([ -e "$FXWT.ready" ] && echo yes || echo no)"'
  [ "$(sed -n 2p "$T/$CASE/run.out")" = "c7 again: a check failed on its change fitted onto main in its landing turn; nothing was landed" ] \
    && ! grep -qx 'turn held' "$T/$CASE/run.out" || fail "B was not refused and its turn released on a failed product check: $(cat "$T/$CASE/run.out")"
  [ "$(git -C "$R" show main:a.txt | tail -n 1)" = six ] && [ "$(git -C "$R" show main:b.txt)" = eight ] \
    || fail "main was not preserved after the product check failed in the landing turn: $(git -C "$R" log --oneline)"
  [ "$(landfits c7)" = "fit ok clean," ] || fail "B's records do not hold its fit alone with no land refused line: $(landfits c7)"
  grep -qx 'turnran lint fitted,check fitted,' "$T/$CASE/run.out" \
    || fail "turnchecks() did not stop at the failed product check before project checks: $(cat "$T/$CASE/run.out")"
  [ "$(turnruns)" = "lint fitted,check fitted,check fitted," ] || fail "B's checks in the turn and tmain retry: $(turnruns)"
  grep -qx 'retry next ready=no' "$T/$CASE/run.out" && ! grep -q '^blocked:' "$T/$CASE/run.out" \
    || fail "tmain retry did not convert the product-check failure into a failed test result: $(cat "$T/$CASE/run.out")"
  tail=$(st 'select(.card == "c7" and .step == "test") | .tail')
  [ "$(st 'select(.card == "c7" and .step == "test") | "\(.result) \(.reason)"' | paste -sd,)" = "fail exit 1" ] \
    && [[ $tail == *"a product check failed on the change of c7 on main as it is now:"* ]] \
    && [[ $tail == *"product check failed on main"* ]] \
    && [ -z "$(st 'select(.card == "c7" and .step == "blocked")')" ] \
    || fail "tmain retry did not record a failed test line with the product-check output: $(st 'select(.card == "c7")')"
}

# Bug it catches: when cardtest() returned trc=1 on a tmain=1 product-check failure before setting own, cardlanding()
# entered cardfailed() with own unset under set -u (nounset), crashing with an unbound-variable error instead of setting
# own='' and routing into fix handling.
t_landturntmain() {
  setup "[$(issue 7 2026-01-01)]"
  fx_wt 'echo seven >> a.txt' a.txt $'one\ntwo'
  printf '%s\n' 'echo "product check failed on tmain"; exit 1' > "$STUB/check" || fail "the stub check"
  tune --arg k "$STUB/check" '.checks = [$k]'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 9
    set -u; unset own
    c=c7 n=7 wt=$FXWT br="" issue="{\"number\":7,\"title\":\"title 7\",\"body\":\"\",\"labels\":[]}" sprompt="Build the issue."
    tmain=1 tfix="" fixed=0 voids=0 repaired="" docpass="" mk="" tbefore="" from="" lintfixed="" parsecheck=""
    echo "{\"pid\":$BASHPID,\"paths\":[\"a.txt\"],\"held\":true}" > "$FXWT.claim" && echo "{\"issue\":7,\"msg\":\"title 7 (#7)\",\"extra\":{}}" > "$FXWT.ready" || exit 3
    settle() { return 0; }; redbrief() { :; }; lintgate() { :; }; contractgate() { :; }; pushgate() { :; }
    carriedrec() { echo "carriedrec called" >&2; exit 7; }
    testrulespass() { :; }; mutsession() { printf "%s" "$7"; }; checked() { return 0; }
    session() { printf "%s %s\n" "$3" "$4" > "$STUB/fixcall"; printf "%s\n" "$2" > "$STUB/fixprompt"; echo "{}"; }
    block() { echo "blocked: $4"; go=end; }
    go=end; cardlanding; echo "after go=$go tmain=$tmain tfix=$tfix fixed=$fixed"'
  [ "$RC" = 0 ] && ! grep -qi 'unbound variable' "$T/$CASE/run.out" \
    || fail "tmain=1 retry crashed under set -u (exit $RC): $(cat "$T/$CASE/run.out")"
  grep -qx 'after go=next tmain= tfix=1 fixed=1' "$T/$CASE/run.out" && ! grep -q '^blocked:' "$T/$CASE/run.out" \
    || fail "tmain=1 retry did not route into fix handling: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/fixcall" 2>&1)" = "fix testFix" ] \
    && grep -q 'a product check failed on the change of c7 on main as it is now:' "$STUB/fixprompt" \
    && grep -q 'product check failed on tmain' "$STUB/fixprompt" \
    || fail "fix session did not get the testFix seat and product-check failure output: $(cat "$STUB/fixcall" 2>&1)"
  jq -e '.away == true and .fixing == true' "$FXWT.claim" > /dev/null 2>&1 \
    && [ "$(st 'select(.card == "c7" and .step == "start" and .of == "fix") | .of' | paste -sd,)" = fix ] \
    && [ -z "$(st 'select(.card == "c7" and .step == "blocked")')" ] \
    || fail "card did not give way and start its fix step: $(cat "$FXWT.claim" 2>&1); $(st 'select(.card == "c7")')"
}

# D3. Bug it catches: a change whose fit onto main gives another patch-id landed in the turn with no test run. A has
# added B's line 7 to a.txt already, so B's change on main is only its c.txt. land() refuses it as a conflict (its
# three-way merge does not leave the card's own change): no turn and no check in a turn. Its fit (landconflict(), as
# card() calls it next; the session that fits it a stand-in) and its Test step (cardtest(), its gates stand-ins, the
# real testedhere()) run its tests again.
t_landturnfit() {
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  ACHANGE='echo seven >> a.txt && echo eight > b.txt' BCHANGE='echo seven >> a.txt && echo nine > c.txt' turnland 'exit 0' 'exit 0' '.' '' \
    'session() { (cd "$1" && echo nine > c.txt && git add -A) && echo "{}"; }; checked() { :; }; rebased="" ported="" docpass=""
    landconflict; echo "fit $go $(git -C "$FXWT" diff --cached --name-only HEAD | paste -sd,)"
    lintgate() { :; }; contractgate() { :; }; pushgate() { :; }; checks() { :; }; treecheck() { :; }; locked() { :; }
    ownland() { return 1; }; testskip() { return 1; }; mainredhold() { return 9; }; stepwait() { :; }; mutstep() { return 0; }; slowtests() { :; }
    tests() { echo "tests $([ -e "$1/b.txt" ] && echo fitted || echo old)" >> "$STUB/ran"; }; tmain="" away="" apart="" back=""; go=end; cardtest; echo "test rc $rc"'
  [[ $(sed -n 2p "$T/$CASE/run.out") == "c7 out: rebase onto main conflicts: "* ]] && grep -q "does not leave the card's own change" "$T/$CASE/run.out" \
    && [ "$(tail -n 2 "$T/$CASE/run.out" | tr '\n' ' ')" = "fit next c.txt test rc 0 " ] || fail "B was not refused as a conflict, then fitted and tested: $(cat "$T/$CASE/run.out")"
  [ "$(turnruns)" = "tests fitted," ] || fail "B's tests did not run again on its fitted change, or a check ran in a landing turn: $(turnruns)"
  [ -z "$(landfits c7)" ] || fail "B's records hold a fit or land refused line from a landing turn: $(landfits c7)"
}

# Bug it catches: a change whose patch-id is not the one that passed its tests (a session changed it since) landed in
# the turn with no test run. B's ready file names another change as the one that passed. B takes the refusal as
# before: land refused stale, no turn, no check in a turn; then settle() fits it, as card() calls it next, and its Test
# step (cardtest(), its gates stand-ins, the real testedhere()) runs its tests again.
t_landturnother() {
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  turnland 'exit 0' 'exit 0' '.patch = "another change"' '' \
    'caught="" trc="" sec="" waitsec=0 behind="[]" ph="" vl=""; settle c7 7 "$FXWT" "Build the issue." land "{}"; echo "settle $?"
    mergeparse() { :; }; lintgate() { :; }; contractgate() { :; }; pushgate() { :; }; checks() { :; }; treecheck() { :; }; locked() { :; }
    ownland() { return 1; }; testskip() { return 1; }; mainredhold() { return 9; }; stepwait() { :; }; mutstep() { return 0; }; slowtests() { :; }
    tests() { echo "tests $([ -e "$1/b.txt" ] && echo fitted || echo old)" >> "$STUB/ran"; }; tmain="" away="" apart="" back=""; go=end; cardtest; echo "test rc $rc"'
  [ "$(sed -n '2,4p' "$T/$CASE/run.out" | tr '\n' ' ')" = "c7 again: main moved since its checks and tests ran; nothing was landed settle 0 test rc 0 " ] \
    || fail "B was not refused as STALE, with no turn, then fitted and tested: $(cat "$T/$CASE/run.out")"
  [[ $(landfits c7) =~ ^'land refused stale,fit ok '(clean|threeway),$ ]] || fail "B's records do not hold land refused stale, then its fit: $(landfits c7)"
  [ "$(turnruns)" = "tests fitted," ] || fail "B's tests did not run again, or a check ran in a landing turn: $(turnruns)"
}

# The finding's proof input for the two cases below: main at X holds README.md and NOTES.md; B adds a README.md line
# beside the one A adds, so B's change clashes in documentation alone, and a NOTES.md line under '# One'. The session
# that brings B onto main keeps both README.md lines and moves B's NOTES.md line under '# Two', outside the conflict.
# The patch-id has no line numbers, so B's new change has the same one as the change whose tests passed.
docsclash() { # <B's step after its refusal> [<a step before B's Test step>]: runs turnland with B's ready file tested, then B's Test step (cardtest())
  local TURNMAIN=(README.md $'top\nbottom' NOTES.md $'# One\n\n# Two')
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  ACHANGE="printf '%s\n' top main bottom > README.md" \
    BCHANGE="echo seven >> a.txt && printf '%s\n' top card bottom > README.md && printf '%s\n' '# One' note '' '# Two' > NOTES.md" \
    turnland 'exit 0' 'exit 0' '.' '' \
    'session() { (cd "$1" && echo seven >> a.txt && printf "%s\n" top main card bottom > README.md && printf "%s\n" "# One" "" "# Two" note > NOTES.md && git add -A) && echo "{}"; }
    checked() { :; }; '"$1"'
    echo "whole $([ -s "$FXWT.whole" ] && echo yes || echo no)"
    lintgate() { :; }; contractgate() { :; }; pushgate() { :; }; checks() { :; }; treecheck() { :; }; locked() { :; }
    ownland() { return 1; }; testskip() { return 1; }; mainredhold() { return 9; }; stepwait() { :; }; mutstep() { return 0; }; slowtests() { :; }
    '"${2:-}"'
    tests() { echo tests >> "$STUB/ran"; }; tmain="" away="" apart="" back=""; go=end; cardtest; echo "test rc $rc"'
}

# Bug it catches: settle() took the docs-only fit whose session moved the NOTES.md line as a merge in doubt
# (<worktree>.whole), yet B's test pass stood (testedhere(): the same patch-id on a main that moved), so cardtest()
# skipped the Test step. Also: settle() ran the push hook (pushgaterun(), logged) on that docs-only fit, before the
# parse check of the merge; the landing gate (pushgate(), stubbed after settle()) runs it.
t_landturndocssettle() {
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  docsclash 'pushgaterun() { echo push >> "$STUB/ran"; }; caught="" trc="" sec="" waitsec=0 behind="[]" ph="" vl=""; settle c7 7 "$FXWT" "Build the issue." land "{}"; echo "settle $?"'
  [ "$(tail -n 3 "$T/$CASE/run.out" | tr '\n' ' ')" = "settle 0 whole yes test rc 0 " ] \
    || fail "settle() did not take B's fit as a merge in doubt, or B's Test step failed: $(cat "$T/$CASE/run.out")"
  [ "$(turnruns)" = "tests," ] || fail "settle() ran the push hook, or B's Test step kept the pass from before the fit and ran no test: $(turnruns)"
}

# Bug it catches (E2): tests() takes <worktree>.whole away as its run starts. B's first Test step after the fit in doubt
# gave no result (its slot pool cannot be read, in the real tests()), and settle() had written a pass on the new tree,
# so the retry's testedhere() kept that pass and skipped the tests. No pass of a merge in doubt stands (indoubt()).
t_landturndocsretry() {
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  docsclash 'caught="" trc="" sec="" waitsec=0 behind="[]" ph="" vl=""; settle c7 7 "$FXWT" "Build the issue." land "{}"; echo "settle $?"' \
    'slot_pool() { return 1; }; tmain="" away="" apart="" back=""; go=end; cardtest; echo "first rc $rc $([ -e "$FXWT.whole" ] && echo whole || echo gone)"'
  [ "$(tail -n 4 "$T/$CASE/run.out" | tr '\n' ' ')" = "settle 0 whole yes first rc 1 gone test rc 0 " ] \
    || fail "B's first Test step did not end with no result and .whole gone, or its retry failed: $(cat "$T/$CASE/run.out")"
  [ "$(turnruns)" = "tests," ] || fail "B's retried Test step kept the pass settle() wrote on the merge in doubt and ran no test: $(turnruns)"
}

# Bug it catches: the landing rebuild (landconflict()) of the same clash kept B's review and test pass (kept), and the
# pass from before the rebuild stood (testedhere()), so cardtest() skipped the Test step.
t_landturndocsfit() {
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  docsclash 'rebased="" ported="" docpass=""; landconflict; echo "fit $go kept ${kept:-no}"'
  [ "$(tail -n 3 "$T/$CASE/run.out" | tr '\n' ' ')" = "fit next kept no whole yes test rc 0 " ] \
    || fail "the rebuild kept the review despite doubt, missed the doubt, or B's Test step failed: $(cat "$T/$CASE/run.out")"
  [ "$(turnruns)" = "tests," ] || fail "B's Test step kept the pass from before the rebuild and ran no test: $(turnruns)"
}

# Bug it catches (self-heals list): main and the card conflict in README.md and edit different paragraphs of
# docs/cards.md (clean three-way merge). When the rebuild session resolves README.md and keeps the clean merge of
# docs/cards.md, docsdoubt() still marked doubt because main changed docs/cards.md, rerunning tests whole.
t_landturndocsclean() {
  local TURNMAIN=(README.md $'top\nbottom' CARDS.md $'p1\n\np2\n\np3')
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  ACHANGE="printf '%s\n' top main bottom > README.md && printf '%s\n' p1-main '' p2 '' p3 > CARDS.md" \
    BCHANGE="echo seven >> a.txt && printf '%s\n' top card bottom > README.md && printf '%s\n' p1 '' p2 '' p3-card > CARDS.md" \
    turnland 'exit 0' 'exit 0' '.' '' \
    'session() { (cd "$1" && echo seven >> a.txt && printf "%s\n" top main card bottom > README.md && printf "%s\n" p1-main "" p2 "" p3-card > CARDS.md && git add -A) && echo "{}"; }
    checked() { :; }; rebased="" ported="" docpass=""; landconflict
    echo "fit $go kept ${kept:-no} whole $([ -s "$FXWT.whole" ] && echo yes || echo no) docpass $([ -n "$docpass" ] && echo yes || echo no)"
    [ -z "$docpass" ] || { [ "$docpass" != "$(cardpatch "$FXWT" ":(exclude)*.md")" ] || tested "$FXWT"; docpass=""; }
    lintgate() { :; }; contractgate() { :; }; pushgate() { :; }; checks() { :; }; treecheck() { :; }; locked() { :; }
    ownland() { return 1; }; testskip() { return 1; }; mainredhold() { return 9; }; stepwait() { :; }; mutstep() { return 0; }; slowtests() { :; }
    tests() { echo tests >> "$STUB/ran"; }; tmain="" away="" apart="" back=""; go=end; cardtest; echo "test rc $rc"'
  [ "$(tail -n 2 "$T/$CASE/run.out" | tr '\n' ' ')" = "fit next kept no whole no docpass yes test rc 0 " ] \
    || fail "docsdoubt() marked doubt on a clean three-way merge of CARDS.md, or cardtest() failed: $(cat "$T/$CASE/run.out")"
  [ ! -s "$STUB/ran" ] || fail "B's Test step reran tests even though the rebuild changed only the README.md conflict: $(turnruns)"
}

# Bug it catches: checks that ran on in the turn held it, and every other card's landing, for as long as they ran. With
# the limit at 1 second and a product check that blocks (it opens a FIFO no one writes), B's check is stopped, it gives
# the turn back and takes the path of a refusal as STALE once: land refused stale after its fit, nothing landed.
t_landturnlate() {
  # shellcheck disable=SC2016 # expanded by the check, which runs with the case's STUB
  turnland 'exit 0' 'read -r _ < "$STUB/fifo"' '.' 'mkfifo "$STUB/fifo" || exit 3; TURNCHECKSEC=1' ''
  grep -qx "c7 again: main moved since its checks and tests ran; nothing was landed" "$T/$CASE/run.out" \
    && grep -q '^conveyor: card c7: its checks on main as it is now ran past 1s in its landing turn' "$T/$CASE/run.out" \
    && ! grep -qx 'turn held' "$T/$CASE/run.out" || fail "B did not give the turn back after its checks ran past the limit: $(cat "$T/$CASE/run.out")"
  [ "$(landfits c7)" = "fit ok clean,land refused stale," ] || fail "B's records do not hold its fit, then land refused stale: $(landfits c7)"
  [ "$(git -C "$R" show main:a.txt | tail -n 1)" = six ] || fail "B landed though its checks ran past the limit"
}

# Bug it catches: B's checks in its turn ran with its land step's <worktree>.nocap standing, so the loop left B out of
# its count against the card cap (offcap(), lib/run.sh) and started another card meanwhile. The product check notes
# whether the mark stands as it runs on the fitted tree; after B lands, the mark is back (land) for its filing.
t_landturnnocap() {
  # shellcheck disable=SC2016 # expanded by the check, which runs in B's worktree with the case's STUB
  turnland 'exit 0' '[ ! -e b.txt ] || { if [ -e "$PWD.nocap" ]; then echo mark; else echo none; fi; } >> "$STUB/capseen"' '.' \
    'printf "land\n" > "$FXWT.nocap" || exit 3
     wakeloop() { [ ! -e "$STUB/capseen" ] || cat "$FXWT.nocap" >> "$STUB/woke"; }' 'echo "nocap after: $(cat "$FXWT.nocap" 2>&1)"'
  grep -qx 'c7 landed: ' "$T/$CASE/run.out" || fail "B did not land in its turn: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/capseen" 2>&1)" = none ] || fail "B's .nocap mark stood while its checks ran in its landing turn: $(cat "$STUB/capseen" 2>&1)"
  grep -qx 'nocap after: land' "$T/$CASE/run.out" || fail "B's .nocap mark was not put back after its checks passed: $(cat "$T/$CASE/run.out")"
  grep -qx land "$STUB/woke" || fail "restoring B's land mark after its checks freed a slot without waking the loop"
}

# Bug it catches: when main advances a second time during turnchecks(), landturn() could keep the landing turn held,
# fail to retry the STALE refusal into a clean landing, drop a start/fit pair, leave main's checkout dirty, or rerun
# B's tests even though the same tested patch-id still fits main.
t_landturndouble() {
  # shellcheck disable=SC2016 # expanded by the check stub and in fx_in's shell
  BSTEP=cardlanding turnland 'exit 0' \
    'if [ -e b.txt ] && [ ! -e "$STUB/c-moved" ]; then
      : > "$STUB/c-moved"
      echo "in-turn $(jq -r .card "$CONVEYOR_CARDS/land.turn" 2>/dev/null || echo none)" >> "$STUB/turns"
      echo nine > "$CONVEYOR_MAIN/c.txt" && git -C "$CONVEYOR_MAIN" add c.txt && git -C "$CONVEYOR_MAIN" commit -qm "second move" || exit 1
    fi
    [ ! -e c.txt ] || : > "$STUB/checked-c"' \
    untested \
    'caphold() { echo "retry-turn $(turnon 2>/dev/null || echo free)" >> "$STUB/turns"; }
    lintgate() { :; }; contractgate() { :; }; pushgate() { :; }; ownland() { return 1; }; testskip() { return 1; }; mainredhold() { return 9; }
    stepwait() { :; }; mutstep() { return 0; }; slowtests() { :; }; tests() { echo "tests $([ -e "$1/b.txt" ] && echo fitted || echo old)" >> "$STUB/ran"; }
    caught="" trc="" sec="" waitsec=0 behind="[]" ph="" vl="" docpass="" away="" apart="" queued="" tmain="" mk="" pfix="" kept=""' ''
  [ "$(tr '\n' ' ' < "$T/$CASE/run.out")" = "c8 landed c7 landed:  " ] \
    || fail "A did not land and then B retry the second main move to a clean landing: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/turns" 2>&1)" = $'in-turn c7\nretry-turn free' ] \
    || fail "c7 did not hold the turn during turnchecks() and release it before retrying STALE: $(cat "$STUB/turns" 2>&1)"
  [ -e "$STUB/checked-c" ] || fail "B's checks did not run on the second fitted tree (with c.txt) before landing"
  [ "$(git -C "$R" show main:a.txt | tail -n 1)" = seven ] && [ "$(git -C "$R" show main:b.txt)" = eight ] && [ "$(git -C "$R" show main:c.txt)" = nine ] \
    || fail "main does not hold A, the second move, and B: $(git -C "$R" log --oneline)"
  [ -z "$(git -C "$R" status --porcelain)" ] && [ "$(git -C "$R" rev-parse HEAD)" = "$(git -C "$R" rev-parse main)" ] \
    || fail "main checkout is not clean at main after double-move landing: $(git -C "$R" status --porcelain)"
  [ "$(landfits c7)" = "fit ok clean,land refused stale,fit ok clean," ] \
    || fail "B's records do not hold turn fit, stale refusal, and retry fit: $(landfits c7)"
  [ "$(st 'select(.card == "c7" and (.step == "fit" or .of == "fit")) | "\(.step) \(.of // .fitKind)"' | paste -sd,)" = 'start fit,fit clean,start fit,fit clean' ] \
    || fail "B's fit records are not paired with start fit lines: $(st 'select(.card == "c7") | "\(.step) \(.of // .fitKind // .result)"' | paste -sd,)"
  [ "$(st 'select(.card == "c7" and .step == "landed") | .result' | paste -sd,)" = ok ] \
    || fail "B did not record one clean landed line: $(st 'select(.card == "c7" and .step == "landed")')"
  [ "$(grep '^tests ' "$STUB/ran" | paste -sd,)" = 'tests old' ] \
    && [ "$(st 'select(.card == "c7" and .step == "test") | "\(.result) \(.reused // false)"' | paste -sd,)" = 'pass false,pass true,pass true' ] \
    || fail "B reran its tests even though the tested patch-id stayed valid: ran=$(turnruns) tests=$(st 'select(.card == "c7" and .step == "test") | "\(.result) \(.reused // false)"' | paste -sd,)"
}

# Bug it catches: when main's checkout has conflicting local edits to the card's file before apply, landone() could
# clobber the user's staged index or worktree, write a false landed record, or leave the landing turn held.
t_landturndirty() {
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  turnland 'exit 0' 'exit 0' '.' \
    'echo owner-staged >> "$R/a.txt" && git -C "$R" add a.txt && echo owner-worktree >> "$R/a.txt" \
      && echo keep-staged > "$R/user.txt" && git -C "$R" add user.txt || exit 3' ''
  [ "$(sed -n '1,2p' "$T/$CASE/run.out" | tr '\n' ' ')" = "c8 landed c7 out: main checkout has changes of its own to the card's files " ] \
    && ! grep -qx 'turn held' "$T/$CASE/run.out" \
    || fail "B was not refused pre-apply with turn released when main checkout had local edits: $(cat "$T/$CASE/run.out")"
  [ "$(git -C "$R" show main:a.txt | tail -n 1)" = six ] && [ "$(git -C "$R" show main:b.txt)" = eight ] \
    || fail "main moved for B or lost A despite pre-apply checkout refusal: $(git -C "$R" log --oneline)"
  [ "$(git -C "$R" show :a.txt)" = $'one\ntwo\nthree\nfour\nfive\nsix\nowner-staged' ] \
    && [ "$(git -C "$R" show :user.txt)" = keep-staged ] \
    || fail "the user's staged index was not preserved: a.txt=$(git -C "$R" show :a.txt) user.txt=$(git -C "$R" show :user.txt 2>&1)"
  [ "$(cat "$R/a.txt")" = $'one\ntwo\nthree\nfour\nfive\nsix\nowner-staged\nowner-worktree' ] \
    && [ "$(cat "$R/user.txt")" = keep-staged ] \
    || fail "the user's worktree was not preserved: a.txt=$(cat "$R/a.txt") user.txt=$(cat "$R/user.txt" 2>&1)"
  [ -z "$(st 'select(.card == "c7" and .step == "landed")')" ] && [ "$(landfits c7)" = "fit ok clean," ] \
    || fail "B wrote a landed or refused record despite pre-apply checkout refusal: landed=$(st 'select(.card == "c7" and .step == "landed")') fits=$(landfits c7)"
}

# Bug it catches: releasewait() (lib/push.sh) noted no wait, as landwait() notes its turn, so the land step's start
# line gave none of the time the card waited for a release. A release holds RELHOLD for the first look and 30 s pass
# before the next one finds it gone: the card's waits note a release wait of 30 s.
t_releasewaitnote() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in the engine's shell (fx_in)
  fx_in 'mkdir -p "$CARDS"; n=0; relheld() { n=$((n + 1)); [ $n = 1 ] && return 0; SECONDS=$((SECONDS + 30)); return 1; }; record() { :; }
    releasewait c7 7 "$CARDS/c7"; cat "$CARDS/c7.waits"'
  [ "$(jq -c 'select(.name == "release") | .sec' "$T/$CASE/run.out" 2>/dev/null)" = 30 ] \
    || fail "the wait for the release was not noted as 30 s (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: claim.sh swallowed claim read errors and treated any non-zero turnon exit as "no card holds the turn",
# letting a symlink, FIFO, or corrupt ownership record fall through as missing and permit landing.
t_claimunsafe() {
  setup "[$(issue 7 2026-01-01)]"
  fx_wt 'echo seven >> a.txt' a.txt $'one\ntwo\nthree'
  local before; before=$(git -C "$R" rev-parse main)
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 9
    echo "{\"pid\":$BASHPID,\"paths\":[\"a.txt\"]}" > "$FXWT.claim" || exit 3
    check_case() {
      local label=$1
      land c7 7 "$FXWT" "title 7 (#7)" "{}" >"$FXWT.land.out" 2>&1
      [ $? = 1 ] || { echo "FAIL $label: land succeeded"; return 1; }
      cat "$FXWT.land.out"
    }
    # 1. Corrupt land.turn stops land().
    printf "{bad\n" > "$CARDS/land.turn"
    echo "turn-corrupt: $(check_case turn-corrupt)"
    # 2. Symlink land.turn stops land().
    rm -f "$CARDS/land.turn"; ln -s "$FXWT.claim" "$CARDS/land.turn"
    echo "turn-symlink: $(check_case turn-symlink)"
    # 3. FIFO land.turn stops land() without blocking.
    rm -f "$CARDS/land.turn"; mkfifo "$CARDS/land.turn"
    echo "turn-fifo: $(check_case turn-fifo)"
    rm -f "$CARDS/land.turn"
    # 4. Corrupt/symlink/FIFO claim stops both land() and claim().
    printf "{bad\n" > "$FXWT.claim"
    echo "claim-corrupt: $(check_case claim-corrupt)"
    claim c7 "$FXWT" "$BASHPID" >/dev/null 2>&1 && echo "FAIL claim-corrupt-allowed" || echo "claim-corrupt-blocked"
    rm -f "$FXWT.claim"; ln -s "$R/a.txt" "$FXWT.claim"
    echo "claim-symlink: $(check_case claim-symlink)"
    claim c7 "$FXWT" "$BASHPID" >/dev/null 2>&1 && echo "FAIL claim-symlink-allowed" || echo "claim-symlink-blocked"
    rm -f "$FXWT.claim"; mkfifo "$FXWT.claim"
    echo "claim-fifo: $(check_case claim-fifo)"
    claim c7 "$FXWT" "$BASHPID" >/dev/null 2>&1 && echo "FAIL claim-fifo-allowed" || echo "claim-fifo-blocked"
    rm -f "$FXWT.land.out"'
  [ "$RC" = 0 ] || fail "unsafe claim check failed (exit $RC): $(cat "$T/$CASE/run.out")"
  ! grep -q '^FAIL ' "$T/$CASE/run.out" || fail "unsafe ownership record was allowed: $(cat "$T/$CASE/run.out")"
  grep -q "turn-corrupt: .*invalid JSON" "$T/$CASE/run.out" \
    && grep -q "turn-symlink: .*symlink" "$T/$CASE/run.out" \
    && grep -q "turn-fifo: .*FIFO" "$T/$CASE/run.out" \
    && grep -q "claim-corrupt: .*invalid JSON" "$T/$CASE/run.out" \
    && grep -q "claim-symlink: .*symlink" "$T/$CASE/run.out" \
    && grep -q "claim-fifo: .*FIFO" "$T/$CASE/run.out" \
    && [ "$(grep -cx 'cannot read the landing turn; nothing was landed' "$T/$CASE/run.out")" = 3 ] \
    && [ "$(grep -cx "cannot read the card's claim; nothing was landed" "$T/$CASE/run.out")" = 3 ] \
    && grep -q '^claim-corrupt-blocked$' "$T/$CASE/run.out" \
    && grep -q '^claim-symlink-blocked$' "$T/$CASE/run.out" \
    && grep -q '^claim-fifo-blocked$' "$T/$CASE/run.out" \
    || fail "unexpected output: $(cat "$T/$CASE/run.out")"
  [ "$(git -C "$R" rev-parse main)" = "$before" ] || fail "main moved despite unsafe ownership records"
}

# Bug it catches: cardland.sh read $wt.claim with plain jq at :114, :290, :506 and :624 before calling land(), so a
# FIFO claim blocked forever and a symlink or corrupt claim fell through instead of failing closed.
t_claimunsafeland() {
  setup "[$(issue 7 2026-01-01)]"
  fx_wt 'echo seven >> a.txt' a.txt $'one\ntwo\nthree'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 9
    c=c7 n=7 wt=$FXWT br=main sprompt=p issue="{}" docpass="" last="" fileup="" dec="" tskip="" yesfrom="" ro="[]" cwaived="" merged=""
    block() { echo "BLOCKED:$4"; }
    releasewait() { :; }; landwait() { :; }; redbrief() { :; }
    landturn() { echo "FAIL reached landturn"; return 1; }
    settle() { echo "FAIL reached settle"; return 1; }
    run_bounded() {
      local label=$1 df; shift
      mkfifo "$FXWT.done" || exit 3
      exec {df}<>"$FXWT.done"
      ( "$@" >"$FXWT.case.out" 2>&1; rc=$?; printf "%s\n" "$rc" >&"$df" ) &
      local pid=$!
      local res=""
      if read -r -t 5 res <&"$df"; then
        wait "$pid" 2>/dev/null
        echo "$label(rc=$res): $(tr "\n" " " <"$FXWT.case.out")"
      else
        python3 -c "import os,sys; fd=os.open(sys.argv[1], os.O_WRONLY|os.O_NONBLOCK); os.close(fd)" "$FXWT.claim" 2>/dev/null || :
        kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
        echo "FAIL $label: blocked on claim: $(tr "\n" " " <"$FXWT.case.out")"
      fi
      exec {df}>&-
      rm -f "$FXWT.done" "$FXWT.case.out"
    }
    mkfifo "$FXWT.claim" || exit 3
    run_bounded cardland-fifo cardland
    run_bounded cardlanding-fifo cardlanding
    redhere() { printf "deadbeef\na.test: one\n"; }
    locked() { return 1; }
    run_bounded mainredhold-fifo mainredhold
    depsblame() { :; }; voidrun() { return 1; }; testfails() { echo "{}"; }; verdicts() { echo "{\"verdicts\":[]}" ; }
    testroute() { echo moved; }; locked() { return 0; }; settle() { return 0; }; out="{}" rc=1 own="" voids=0 MUTWHY="" tmain=""
    run_bounded cardfailed-fifo cardfailed
    settle() { echo "FAIL reached settle"; return 1; }
    rm -f "$FXWT.claim"; printf "{bad\n" > "$FXWT.claim"
    run_bounded cardland-corrupt cardland
    rm -f "$FXWT.claim"; ln -s "$R/a.txt" "$FXWT.claim"
    run_bounded cardland-symlink cardland'
  [ "$RC" = 0 ] || fail "cardland unsafe claim check failed (exit $RC): $(cat "$T/$CASE/run.out")"
  ! grep -q '^FAIL ' "$T/$CASE/run.out" || fail "cardland did not fail closed on unsafe claim: $(cat "$T/$CASE/run.out")"
  grep -q 'cardland-fifo.*BLOCKED:land: the engine could not read the claim on the files of the card' "$T/$CASE/run.out" \
    && grep -q 'cardlanding-fifo.*BLOCKED:land: the engine could not read the claim on the files of the card' "$T/$CASE/run.out" \
    && grep -q 'mainredhold-fifo(rc=1): .*BLOCKED:test: the engine could not read the claim on the files of the card' "$T/$CASE/run.out" \
    && grep -q 'cardfailed-fifo.*BLOCKED:test: the engine could not read the claim on the files of the card' "$T/$CASE/run.out" \
    && grep -q 'cardland-corrupt.*BLOCKED:land: the engine could not read the claim on the files of the card' "$T/$CASE/run.out" \
    && grep -q 'cardland-symlink.*BLOCKED:land: the engine could not read the claim on the files of the card' "$T/$CASE/run.out" \
    || fail "unexpected cardland output: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: when CONVEYOR_PUSH_GATE is active in main's pre-push hook, landone() granted REFIT and turnchecks()
# skipped pushgate(), letting a refitted or 3-way-merged commit land onto main even though the hook rejects it.
t_landturnpushgate() {
  local h
  setup "[$(issue 7 2026-01-01),$(issue 8 2026-01-02)]"
  fx_wt 'sed -i "1s/one/ONE/" a.txt' a.txt $'one\ntwo\nthree\nfour'
  git -C "$R" worktree add -q --detach "$T/$CASE/cards/c8" main \
    && sed -i '4s/four/FOUR/' "$T/$CASE/cards/c8/a.txt" \
    && git -C "$T/$CASE/cards/c8" add -A || fail "A's change could not be staged"
  h=$(cd "$R" && git rev-parse --path-format=absolute --git-path hooks/pre-push) || fail "the pre-push hook's path"
  mkdir -p "${h%/*}" && printf '%s\n' '#!/usr/bin/env bash' '# CONVEYOR_PUSH_GATE' \
    'while read -r _ ls _ _; do' \
    '  [ "$ls" = 0000000000000000000000000000000000000000 ] && continue' \
    "  git show \"\$ls:a.txt\" > \"$STUB/hook-a.txt\"" \
    '  if grep -qx ONE "$STUB/hook-a.txt" && grep -qx FOUR "$STUB/hook-a.txt"; then echo "FAILED merge-gate" >&2; exit 1; fi' \
    'done; exit 0' > "$h" && chmod +x "$h" || fail "the pre-push hook"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 9
    releasewait() { :; }; redbrief() { :; }; began() { :; }; landextra() { :; }; caphold() { :; }; reading() { :; }
    lintgate() { :; }; contractgate() { :; }; checks() { :; }; treecheck() { :; }; parses() { return 0; }
    ownland() { return 1; }; testskip() { return 1; }; mainredhold() { return 9; }; mutstep() { return 0; }
    orderfix() { :; }; testrulespass() { :; }; stepwait() { :; }; slowtests() { :; }; tests() { :; }
    block() { printf "%s" "$4" > "$T/$CASE/block"; go=end; }
    landwait() { [ "$c" = c7 ] && [ ! -e "$STUB/a-landed" ] || return 0; : > "$STUB/a-landed"
      ( c=c8 n=8 wt=${FXWT%/*}/c8 cmsg=$'"'"'title 8 (#8)\n\nCloses #8'"'"'; cardland; echo "c8 $go" ); }
    go="" br="" sprompt="" issue="" last="" ups="" left="" dec="" yesfrom="" ro="[]" mates=() tskip="" cland="" parsecheck="" fileup="" cwaived="" me=$BASHPID
    tfix="" fixed=0 voids=0 mainsec=0 waitsec=0 lintfixed="" tmain="" away="" docpass="" mk=""
    echo "{\"pid\":$me,\"paths\":[\"a.txt\"]}" > "$FXWT.claim" && tested "$FXWT" && readyput "$FXWT" . || exit 3
    c=c7 n=7 wt=$FXWT cmsg=$'"'"'title 7 (#7)\n\nCloses #7'"'"'; cardlanding; echo "c7 $go"
    ! turnon > /dev/null || echo "turn held"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = $'c8 landed\nc7 end' ] \
    || fail "A did not land and B did not block at pushgate() on the 3-way-merged commit: $(cat "$T/$CASE/run.out" "$T/$CASE/block" 2>&1)"
  [ ! -e "$T/$CASE/cards/land.turn" ] || fail "the landing turn was not given back: $(cat "$T/$CASE/cards/land.turn")"
  [ "$(landfits c7)" = "land refused stale,fit ok threeway," ] \
    || fail "B did not get a STALE refusal before its 3-way merge onto A: $(landfits c7)"
  [ -f "$STUB/hook-a.txt" ] && grep -qx ONE "$STUB/hook-a.txt" && grep -qx FOUR "$STUB/hook-a.txt" \
    || fail "pushgate() did not inspect the 3-way-merged commit containing both edits: $(cat "$STUB/hook-a.txt" 2>&1)"
  grep -q '^push check: merge-gate failed on the card'\''s change' "$T/$CASE/block" \
    || fail "B was not blocked with the pre-push hook's reason: $(cat "$T/$CASE/block" 2>&1)"
  [ "$(git -C "$R" show main:a.txt)" = $'one\ntwo\nthree\nFOUR' ] \
    || fail "B landed despite failing CONVEYOR_PUSH_GATE on the 3-way-merged commit: $(git -C "$R" show main:a.txt)"
}

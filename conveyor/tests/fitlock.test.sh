#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the bug-card lock of proved test files (buglock(), lib/bugproof.sh) at the move of a card onto main
# (settle(), lib/claim.sh), when the move leaves conflicts and one session fits the card onto main, and at the lint
# fix of a finding in a locked file (lintgate(), lib/lint.sh), and at the fix session of a retried card whose owner's
# answer names a locked file (bugdecided(), lib/bugproof.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Card c7 changes line 2 of t.test.sh, a test file its proof locked (buglock(), bugkeep()); o.test.sh, which no change
# touches, is locked too. Main then changes the same line, so the move onto main conflicts in t.test.sh alone. The
# fitting session (session(), a stand-in: no model) asks the real bugfix-test-lock.sh hook for an Edit of each file, as
# Claude Code would, writes each verdict to $STUB/hook, and merges the conflict in t.test.sh when the hook let it.
# Bug it catches (#3144): t.test.sh stayed locked in the fitting session, so the session could not remove its
# conflict markers. And that o.test.sh, outside the conflicts, was unlocked as well.
t_fitlockconflict() {
  setup '[]'
  fx_wt 'printf "one\ncard\nthree\n" > t.test.sh' t.test.sh $'one\ntwo\nthree' o.test.sh 'other'
  printf 'one\nmain\nthree\n' > "$R/t.test.sh" && git -C "$R" commit -qam "main changes line 2" || fail "main could not move"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 9; caught="" waitsec=0 behind="[]" parsecheck=""
    buglock "$FXWT" t.test.sh o.test.sh && bugkeep "$FXWT" t.test.sh || exit 7
    fastfit() { return 2; } # the fast resolver does not run: the session fits the card
    checked() { :; }
    session() {
      local f; for f in t.test.sh o.test.sh; do
        jq -cn --arg p "$1/$f" "{tool_name: \"Edit\", tool_input: {file_path: \$p}}" \
          | CLAUDE_PROJECT_DIR=$1 CONVEYOR_HOOK_FIRE_LOG=$T/$CASE/hookfire.log bash "$SRC/guards/bugfix-test-lock.sh" > /dev/null 2>&1
        echo "$f $?" >> "$STUB/hook"
      done
      ! grep -qx "t.test.sh 0" "$STUB/hook" || printf "one\ncard\nmain\nthree\n" > "$1/t.test.sh"
      echo "{}"
    }
    settle c7 7 "$FXWT" "Build the issue." land "{}"; echo "settle: $?"
    ! bugmoved "$FXWT" || echo "proof again"'
  [ "$(tr '\n' , < "$STUB/hook" 2>/dev/null)" = "t.test.sh 0,o.test.sh 2," ] \
    || fail "the fitting session's hook did not allow the conflicting t.test.sh and refuse o.test.sh (file and hook exit): $(cat "$STUB/hook" 2>&1); $(cat "$T/$CASE/run.out")"
  [ "$(st 'select(.card == "c7" and .step == "fit") | "\(.result) \(.fitKind)"')" = "ok session" ] \
    || fail "the fit line does not say ok session: $(st 'select(.card == "c7") | tojson')"
  [ "$(tail -n 2 "$T/$CASE/run.out" | tr '\n' ,)" = "settle: 2,proof again," ] \
    || fail "settle() did not send the fitted card to review with its proof check to run again: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$FXWT/.claude/bugfix-lock")" = $'.claude/bugfix-lock\no.test.sh' ] \
    || fail "the lock after the fit is not o.test.sh alone: $(cat "$FXWT/.claude/bugfix-lock" 2>&1)"
}

# The same proved, locked t.test.sh that conflicts at the move, and a fitting session (a stand-in: no model) that
# merges it but leaves a `=======` conflict-marker line in it.
# Bug it catches (#3144): the fit line said ok with the marker still in the change, and only lint stopped the card later.
t_fitlockmarker() {
  setup '[]'
  fx_wt 'printf "one\ncard\nthree\n" > t.test.sh' t.test.sh $'one\ntwo\nthree'
  printf 'one\nmain\nthree\n' > "$R/t.test.sh" && git -C "$R" commit -qam "main changes line 2" || fail "main could not move"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 9; caught="" waitsec=0 behind="[]" parsecheck=""
    buglock "$FXWT" t.test.sh && bugkeep "$FXWT" t.test.sh || exit 7
    fastfit() { return 2; } # the fast resolver does not run: the session fits the card
    checked() { :; }
    session() { printf "one\ncard\n=======\nmain\nthree\n" > "$1/t.test.sh"; echo "{}"; }
    settle c7 7 "$FXWT" "Build the issue." land "{}"; echo "settle: $?"'
  [ "$(tail -n 1 "$T/$CASE/run.out")" = "settle: 1" ] || fail "settle() did not stop the card: $(cat "$T/$CASE/run.out")"
  [ "$(st 'select(.card == "c7" and .step == "fit") | "\(.result) \(.fitKind)"')" = "failed session" ] \
    || fail "the fit line does not say failed session: $(st 'select(.card == "c7") | tojson')"
  [ "$(st 'select(.card == "c7") | .step' | grep -x -A 1 fit | tail -n 1)" = blocked ] \
    || fail "the line after the fit line is not the blocked line: $(st 'select(.card == "c7") | .step' | paste -sd ' ')"
  [[ $(st 'select(.card == "c7" and .step == "blocked") | .reason') == *t.test.sh* ]] \
    || fail "the blocked reason does not name t.test.sh: $(st 'select(.card == "c7" and .step == "blocked") | .reason')"
}

# Card c7's proof locked t.test.sh and o.test.sh. Its review pass (the real cardreview(), lib/card.sh, with card()'s
# locals) runs the review gate's lint (lintgate(), lib/lint.sh; lintrun() a stand-in), which finds one finding of the
# change at t.test.sh:2, then none after the fix. The lint fix session (a stand-in: no model) asks the real
# bugfix-test-lock.sh hook for an Edit of each file, changes t.test.sh when the hook lets it, and else changes nothing
# and replies NEEDS-OWNER, as the session of the issue did; its reply goes to the real ownerwait(), as checkedgate()
# runs it. bugreproof() records whether a proved test moved; prereview(), the first step of the review, ends the shell.
# Bug it catches (#3186): t.test.sh stayed locked in the lint fix session, so the session changed nothing and the card
# blocked, asking the owner to unlock a file that no command unlocks. And that o.test.sh, with no finding, was unlocked.
t_fitlocklint() {
  setup '[]'
  fx_wt 'printf "one\nfixed\nthree\n" > t.test.sh' t.test.sh $'one\ntwo\nthree' o.test.sh 'other'
  tune '.lint = {commands: [{files: ["*"], run: "true"}]}'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 9; LR=0 o=$T/$CASE/order
    c=c7 n=7 wt=$FXWT br="" sprompt="Build it." sf="" sk="" pk="" pt="" mode="" kept="" grown=1 fin="" pass=1 issue="{}" docpass="" tsess="" cfix="" pfix="" parsecheck="" pretested="" from="" refix="" lintfixed=""
    buglock "$FXWT" t.test.sh o.test.sh && bugkeep "$FXWT" t.test.sh || exit 7
    redbrief() { :; }; growbeside() { :; }; locked() { :; }; reviewseen() { :; }; reusable() { return 1; }
    lintrun() { LR=$((LR + 1)); LINT_WHY=""; : > "$4"; [ "$LR" = 1 ] || return 0
      echo "{\"n\": 1, \"run\": \"true\", \"result\": \"findings\", \"sec\": 0, \"triggered\": false, \"reported\": [{\"file\": \"t.test.sh\", \"line\": 2, \"text\": \"I001\"}]}" > "$4"; return 1; }
    checkedgate() { ownerwait "$1" "$2" "$3" "$6"; }
    bugreproof() { ! bugmoved "$3" || echo "proof again" >> "$o"; }
    prereview() { echo review >> "$o"; exit 0; }
    session() {
      local f r="Sorted the imports."; treeof "$1" > "$1.before"; for f in t.test.sh o.test.sh; do
        jq -cn --arg p "$1/$f" "{tool_name: \"Edit\", tool_input: {file_path: \$p}}" \
          | CLAUDE_PROJECT_DIR=$1 CONVEYOR_HOOK_FIRE_LOG=$T/$CASE/hookfire.log bash "$SRC/guards/bugfix-test-lock.sh" > /dev/null 2>&1
        echo "$f $?" >> "$STUB/hook"
      done
      if grep -qx "t.test.sh 0" "$STUB/hook"; then printf "one\nsorted\nthree\n" > "$1/t.test.sh"; else r="NEEDS-OWNER: unlock t.test.sh"; fi
      jq -cn --arg r "$r" "{type: \"result\", result: \$r}" > "$1.out"; echo "{}"
    }
    cardreview'
  [ "$(tr '\n' , < "$STUB/hook" 2>/dev/null)" = "t.test.sh 0,o.test.sh 2," ] \
    || fail "the lint fix session's hook did not allow t.test.sh, which has the finding, and refuse o.test.sh (file and hook exit): $(cat "$STUB/hook" 2>&1); $(cat "$T/$CASE/run.out")"
  # proof again: bugreproof() saw the changed proved test before the review; review: the card reached its review.
  [ "$(paste -sd , "$T/$CASE/order" 2>/dev/null)" = "proof again,review" ] \
    || fail "cardreview() did not send the lint-fixed card to its review with its proof check to run again: $(cat "$T/$CASE/order" "$T/$CASE/run.out" 2>&1)"
  [ -z "$(st 'select(.card == "c7" and .step == "blocked") | .reason')" ] \
    || fail "the card blocked: $(st 'select(.card == "c7" and .step == "blocked") | .reason')"
  [ "$(cat "$FXWT/.claude/bugfix-lock")" = $'.claude/bugfix-lock\no.test.sh' ] \
    || fail "the lock after the lint fix is not o.test.sh alone: $(cat "$FXWT/.claude/bugfix-lock" 2>&1)"
}

# Card c7 of issue #7 (the checkpoint blocked_kept: blocked after its review, its patch, which adds the line two to
# a.txt, kept) gets the owner's answer <answer> (decideissue(), the keeper of `conveyor.sh decide` for a card of a
# GitHub issue) and is given back (`retry 7`). Card c8 takes up its kept patch (the real resumeplan()), its build adds
# t.test.sh and o.test.sh, each of which fails without the line two, and the real bug-card check (bugproofed(), each
# file run by bash on main) locks both. Its review (a stand-in) is NO-GO with one finding, about product code
# (a.txt:1), so no finding unlocks a test; the real cardfix() runs its fix session: a stand-in that asks the real
# bugfix-test-lock.sh hook for an Edit of each test file, writes each verdict to $STUB/hook, and writes <new text> into
# each file the hook lets it change. <how> is fix: the real cardreview() and cardfix() run the fix round; or testfix:
# its test run failed with a failure of its own, and the real cardfailed() (lib/cardland.sh) runs the test-fix round,
# each step around its session a stand-in, in a subshell so that those stand-ins end with it. <after> runs in the same
# shell after the fix round. <body> is added at the end of the issue's body.
declock() { # <answer> <new text> <how: fix or testfix> [<after>] [<body>]
  ckpt blocked_kept
  [ -z "${5:-}" ] || { jq --arg b "$5" '.[0].body += "\n\n" + $b' "$STUB/issues.json" > "$T/$CASE/issues.json" && cp "$T/$CASE/issues.json" "$STUB/issues.json"; } \
    || fail "the issue's body could not be changed"
  echo 'bash "$CONVEYOR_TEST_FILE"' > "$STUB/mainrun-cmd"
  printf '%s\n' "$1" > "$T/$CASE/answer"; printf '%s\n' "$2" > "$T/$CASE/newtext"
  printf '%s\n' '[P1] a.txt:1 the second line is not the one the issue asks for' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$T/$CASE/said"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'locked decideissue c7 "$(cat "$T/$CASE/answer")"'; [ "$RC" = 0 ] || fail "the owner's answer was not kept on c7: $(cat "$T/$CASE/run.out")"
  loop retry 7 > "$T/$CASE/retry.out" 2>&1 || fail "retry 7 failed: $(cat "$T/$CASE/retry.out")"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R" || exit 9
    c=c8 n=7 wt=$T/$CASE/cards/c8 br="" sprompt="" sf="" sk="" pk="" pt="" ps="" mode="" kept="" grown=1 fin="" pretold="" refix="" fixtree="" vmode="" rounds=0 rv=$REVIEW prv="" fixed=0 finend="{}" finrev="" earlier="" rebased="" tfix="" lfix="" privfix="" p1fix="" isfu="" why="" pass=1
    from="" fromk="" was="" note="" pro="[]" tland="" vrule=off heldto="" inh="" err="" rland=""
    issue=$(jq -c ".[0]" "$STUB/issues.json")
    git -C "$R" worktree add -q --detach "$wt" && resumeplan && [ "$from" = c7 ] || { echo "c8 did not take up the kept patch of c7: $err"; exit 3; }
    printf "grep -qx two a.txt\n" > "$wt/t.test.sh"; printf "grep -qx two a.txt\n" > "$wt/o.test.sh"; git -C "$wt" add -A || exit 4
    echo "{\"reds\":[{\"card\":\"c8\",\"push\":{}}]}" > "$MAINRED" || exit 9
    bugproofed c8 "$wt" "$issue" || { echo "the proof of c8 did not hold: $(cat "$wt.unfixed")"; exit 5; }
    redbrief() { :; }; lintgate() { return 0; }; began() { :; }
    reviewed() { cp "$T/$CASE/said" "$1.review" && echo "{\"model\":\"m\",\"effort\":\"medium\",\"usage\":{\"input\":7,\"output\":1},\"sec\":9}"; }
    session() {
      local f; for f in t.test.sh o.test.sh; do
        jq -cn --arg p "$1/$f" "{tool_name: \"Edit\", tool_input: {file_path: \$p}}" \
          | CLAUDE_PROJECT_DIR=$1 CONVEYOR_HOOK_FIRE_LOG=$T/$CASE/hookfire.log bash "$SRC/guards/bugfix-test-lock.sh" > /dev/null 2>&1
        echo "$f $?" >> "$STUB/hook"; ! grep -qx "$f 0" "$STUB/hook" || cp "$T/$CASE/newtext" "$1/$f"
      done
      echo "{}"
    }
    case '"$3"' in
      fix) go=end; cardreview; cardfix; echo "fix: $go" ;;
      testfix) ( MUTWHY="" rc=1 own="" sec=1 voids=0 tfix=0 tmain="" repaired=""
        depsmissing() { :; }; voidrun() { return 1; }; testfails() { :; }; verdicts() { echo "{\"verdicts\":[]}"; }
        testroute() { [ "$1" = verdicts ] || echo fix; }; record() { :; }; failline() { :; }; testrulespass() { :; }; giveway() { :; }
        testfixprompt() { echo "Fix the failed tests."; }; testattempt() { :; }; tfixbefore() { :; }; testsigkeep() { :; }; tfixseen() { :; }; checked() { :; }
        cardfailed; echo "fix: $go" ) ;;
    esac
    '"${4:-}"
  grep -qx 'fix: next' "$T/$CASE/run.out" || fail "c8's fix round did not run (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#3272): the owner's answer named the locked t.test.sh, yet the retried card's fix session was refused
# each write to it, so it changed nothing and blocked again. And that o.test.sh, which the answer does not name, was
# unlocked as well.
t_fitlockdecided() {
  declock 'Add the missing case to t.test.sh: it owns the stub that case needs.' $'grep -qx two a.txt\ngrep -c two a.txt' fix
  [ "$(tr '\n' , < "$STUB/hook" 2>/dev/null)" = "t.test.sh 0,o.test.sh 2," ] \
    || fail "the retried card's fix session hook did not allow t.test.sh, which the answer names, and refuse o.test.sh (file and hook exit): $(cat "$STUB/hook" 2>&1); $(cat "$T/$CASE/run.out")"
  [ "$(cat "$T/$CASE/cards/c8/.claude/bugfix-lock")" = $'.claude/bugfix-lock\no.test.sh' ] \
    || fail "the lock after the fix is not o.test.sh alone: $(cat "$T/$CASE/cards/c8/.claude/bugfix-lock" 2>&1)"
}

# Bug it catches (#3272): an answer that names no locked file unlocked one. Its tests/t.test.sh is another path than the
# lock's t.test.sh, so both files stay locked, as before. And that the issue's own text unlocked a file: its body has an
# example of the owner's decisions in a fence, with a decision heading later than the block that quotes o.test.sh.
t_fitlocknodecided() {
  local scope
  scope=$(. "$SRC/lib/lane.sh" && printf '%s' "$DECIDECARD") || fail "decision scope"
  declock 'Add the missing case to tests/t.test.sh.' 'true' fix '' $'```\n## Owner decisions\n\n'"$scope"$'\n\n'"### The owner's decision of 2999-01-01T00:00:00Z"$'\n\n> Unlock o.test.sh.\n```'
  [ "$(tr '\n' , < "$STUB/hook" 2>/dev/null)" = "t.test.sh 2,o.test.sh 2," ] \
    || fail "the hook did not refuse both locked files, though the answer names neither (file and hook exit): $(cat "$STUB/hook" 2>&1); $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#3272): a test the owner's answer unlocked could be weakened and still reach the review on its old
# proof. The answer names both files, the test-fix session (cardfailed(), the other caller of bugdecided()) makes each
# pass on any code, and the next review pass runs the real proof check again (bugreproof()): it blocks c8, as both now
# pass without the fix. And that the test-fix session, too, was refused each write to a file the answer names.
t_fitlockdecidedweak() {
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  declock 'Unlock t.test.sh and o.test.sh.' 'true' testfix 'pass=2; cardreview; echo "review 2: $?"'
  [ "$(tr '\n' , < "$STUB/hook" 2>/dev/null)" = "t.test.sh 0,o.test.sh 0," ] \
    || fail "the test-fix session's hook did not allow both files the answer names (file and hook exit): $(cat "$STUB/hook" 2>&1); $(cat "$T/$CASE/run.out")"
  [[ $(st 'select(.card == "c8" and .step == "blocked") | .reason') == "review 2: the new tests pass without the fix"* ]] \
    || fail "the proof check did not block c8 after its fix session weakened both proved tests: $(st 'select(.card == "c8") | tojson'); $(cat "$T/$CASE/run.out")"
}

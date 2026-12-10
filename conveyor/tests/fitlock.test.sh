#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the bug-card lock of proved test files (buglock(), lib/bugproof.sh) at the move of a card onto main
# (settle(), lib/claim.sh), when the move leaves conflicts and one session fits the card onto main, and at the lint
# fix of a finding in a locked file (lintgate(), lib/lint.sh).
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
          | CLAUDE_PROJECT_DIR=$1 CONVEYOR_HOOK_FIRE_LOG=$T/$CASE/hookfire.log bash "$SRC/../.claude/hooks/bugfix-test-lock.sh" > /dev/null 2>&1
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
    redbrief() { :; }; trialflag() { :; }; growbeside() { :; }; locked() { :; }; reviewseen() { :; }; reusable() { return 1; }
    lintrun() { LR=$((LR + 1)); LINT_WHY=""; : > "$4"; [ "$LR" = 1 ] || return 0
      echo "{\"n\": 1, \"run\": \"true\", \"result\": \"findings\", \"sec\": 0, \"triggered\": false, \"reported\": [{\"file\": \"t.test.sh\", \"line\": 2, \"text\": \"I001\"}]}" > "$4"; return 1; }
    checkedgate() { ownerwait "$1" "$2" "$3" "$6"; }
    bugreproof() { ! bugmoved "$3" || echo "proof again" >> "$o"; }
    prereview() { echo review >> "$o"; exit 0; }
    session() {
      local f r="Sorted the imports."; treeof "$1" > "$1.before"; for f in t.test.sh o.test.sh; do
        jq -cn --arg p "$1/$f" "{tool_name: \"Edit\", tool_input: {file_path: \$p}}" \
          | CLAUDE_PROJECT_DIR=$1 CONVEYOR_HOOK_FIRE_LOG=$T/$CASE/hookfire.log bash "$SRC/../.claude/hooks/bugfix-test-lock.sh" > /dev/null 2>&1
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

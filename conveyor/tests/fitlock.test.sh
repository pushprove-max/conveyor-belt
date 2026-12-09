#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the bug-card lock of proved test files (buglock(), lib/bugproof.sh) at the move of a card onto main
# (settle(), lib/claim.sh), when the move leaves conflicts and one session fits the card onto main.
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

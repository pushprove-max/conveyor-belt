#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Confirmation prose used to trigger a rebuild and two P1 findings on an ALREADY-DONE card.
t_verdictgo() {
  local wt=$T/$CASE/cards/c7 result
  setup "[$(issue 7 2026-01-01)]"
  git -C "$R" worktree add -q --detach "$wt" HEAD && echo '{"type":"result","result":"ALREADY-DONE: main does it"}' > "$wt.out" \
    || fail "could not prepare c7"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'reviewed() {
      printf "%s\n" "Main already does what this slice asks." "The check covers it." "DONE-WHEN: D1 holds" "VERDICT: GO" > "$1.review"
      echo "{}"
    }
    alreadyfix() { echo rebuild; }
    closed() { :; }
    nochange c7 7 "$CONVEYOR_CARDS/c7" brief'
  result=$(st 'select(.card == "c7" and .step == "review") | {result,counts}')
  [ -n "$result" ] && jq -e '.result == "GO" and .counts == {P0:0,P1:0,P2:0,P3:0}' <<<"$result" >/dev/null \
    || fail "ALREADY-DONE confirmation with prose recorded $result: $(cat "$T/$CASE/run.out")"
}

# A second confirmation lost the first review's findings and the rebuild's Done-when evidence.
t_verdictrebuttal() {
  local wt=$T/$CASE/cards/c7
  setup "[$(issue 7 2026-01-01)]"
  git -C "$R" worktree add -q --detach "$wt" HEAD && echo '{"type":"result","result":"ALREADY-DONE: main does it"}' > "$wt.out" \
    || fail "could not prepare c7"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'reviewed() {
      if [ -z "${adfix:-}" ]; then
        printf "%s\n" "[P1] schema:7 missing option" "[P2] schema:9 missing default" "VERDICT: NO-GO" > "$1.review"
      else
        echo "$2" > "$STUB/confirmation"
        echo "VERDICT: GO" > "$1.review"
      fi
      echo "{}"
    }
    keptrep() { rep=""; }
    depsback() {
      echo "$more" > "$STUB/rebuild"
      echo "{\"type\":\"result\",\"result\":\"ALREADY-DONE: schema:8 allows it\\n## Done when\\nD1 met: schema:10 sets the default\"}" > "$wt.out"
      return 1
    }
    closed() { :; }
    go="" br="" sf="" issue="{}"
    nochange c7 7 "$CONVEYOR_CARDS/c7" brief
    [ "$go" = next ] && nochange c7 7 "$CONVEYOR_CARDS/c7" brief'
  [[ $(cat "$STUB/rebuild") == *"schema:7 missing option"*"schema:9 missing default"* ]] \
    || fail "rebuild lost findings: $(cat "$STUB/rebuild" "$T/$CASE/run.out")"
  [[ $(cat "$STUB/confirmation") == *"schema:7 missing option"*"schema:9 missing default"*"schema:8 allows it"*"schema:10 sets the default"* ]] \
    || fail "second ALREADY-DONE review lost findings or evidence: $(cat "$STUB/confirmation" "$T/$CASE/run.out")"
}

# A check-command note filed a P1 and the closing severity range invented a P0.
t_verdictsummary() {
  ckpt after_build
  fx_in '
    seat() { echo "{\"model\":\"claude-test\",\"effort\":\"low\",\"agent\":\"claude\"}"; }
    seatwait() { :; }
    claudereview() { printf "%s\n" "$note" "$summary" "VERDICT: GO" > "$1.review"; echo "{}"; }
    note="The note that D4 cites no test file is not a defect: D4 is about a check command, not a test case."
    summary="No [P0]-[P3] findings.
No [P0]-[P3] findings on D4."
    review "$FXWT" brief "$CONFIRM" || exit 1
    [ "$(verdict "$FXWT.review")" = GO ] && ! fileable "$FXWT.review" && [ "$(grep -c "^NOTE:" "$FXWT.review")" = 3 ] \
      || { leftovers "$FXWT.review"; exit 1; }
    summary+=" [P1] a:1 wrong value"
    review "$FXWT" brief "$CONFIRM" && [ "$(verdict "$FXWT.review")" = NO-GO ]'
  [ "$RC" = 0 ] || fail "review summaries and findings confused: $(cat "$T/$CASE/run.out")"
}

# A GO must not hide a tagged finding or a limit conflict.
t_verdictgofindings() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'f=$T/$CASE/review
    for line in "[P0] a:1 data loss" "[P1] a:2 wrong value" "D1 [P2] a:3 missing check" "[P3] a:4 typo" "LIMIT CONFLICT: a:5 too long"; do
      printf "%s\n" "$line" "VERDICT: GO" > "$f"
      v=$(verdict "$f")
      k=$(counts "$f")
      [ "$v" = NO-GO ] && jq -e "add > 0" <<<"$k" >/dev/null || { echo "$line gave $v $k"; exit 1; }
    done
    # A GO lost the accepted P3 along with the untagged prose.
    printf "%s\n" "The change holds." "MINOR: [P3] a:4 typo" "VERDICT: GO" > "$f"
    [ "$(verdict "$f")" = GO ] && counts "$f" | jq -e ". == {P0:0,P1:0,P2:0,P3:1}" >/dev/null'
  [ "$RC" = 0 ] || fail "GO with an open finding: $(cat "$T/$CASE/run.out")"
}

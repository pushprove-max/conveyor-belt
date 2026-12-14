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
    # A listed P3 is no longer open and must not count against a GO.
    printf "%s\n" "MINOR: [P3] a:4 typo" "VERDICT: GO" > "$f"
    [ "$(verdict "$f")" = GO ] && counts "$f" | jq -e "add == 0" >/dev/null'
  [ "$RC" = 0 ] || fail "GO with an open finding: $(cat "$T/$CASE/run.out")"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases: the Done-when line of a case on an area's flaky issue (flakyunline(), lib/flaky.sh), taken out when the
# case leaves the issue: dropped by flakyprune(), or not added by flakybundle() as its comment was refused.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches (review E5 of self-heals entry h22eef41395c4): #9 was filed for `gone.test.sh: x` (its body opens with
# that case), whose Done-when line names no case; a.test.sh was added to it later. flakyprune() dropped the gone case
# but left its unnamed line on #9, so the builder was still asked to make the removed case reliable. The line goes;
# a.test.sh's line stays.
t_flakyprunefirst() {
  setup '[]'
  local f="- The case fails no more for the cause found, and a case forces that cause." a='- `a.test.sh` fails no more for the cause found, and a case forces that cause.'
  jq -cn '{entries: [], filed: [{case: "gone.test.sh: x", issue: 9, area: "other"}, {case: "a.test.sh", issue: 9, area: "other"}]}' > "$ST/flaky.json" \
    && echo OPEN > "$STUB/state.9" && : > "$STUB/list-filed" \
    && jq -cn --arg f "$f" --arg a "$a" '{number: 9, title: "Flaky test: gone.test.sh: x fails at random", labels: [],
      body: "The test case `gone.test.sh: x` failed and then passed.\n\n## Done when\n\($f)\n\($a)"}' > "$STUB/filed" \
    || fail "the fixture could not be written"
  fx_in 'flakyprune'
  [ "$RC" = 0 ] && [ "$(jq -r '.body' "$STUB/filed")" = "The test case \`gone.test.sh: x\` failed and then passed."$'\n\n## Done when\n'"$a" ] \
    || fail "#9 kept the unnamed Done-when line of the dropped first case, or lost a.test.sh's (rc $RC): $(jq -r .body "$STUB/filed"; cat "$T/$CASE/run.out")"
}

# Bug it catches (review E4 of self-heals entry h7d94d660679a): an earlier ask left `b.test.sh: two`'s Done-when line on
# #9, its comment refused (a note the privacy check refuses). The next ask found the line there, so it wrote no body,
# and when the comment was refused again it put back the body as it read it, line and all: the line stayed on #9 with
# no filed item. The line goes, and the case is not on #9. Neither body editor may expose the body in jq's arguments.
t_flakybundleleft() {
  setup '[]'
  local c='b.test.sh: two' e
  printf -v e '%(%Y-%m-%dT%H:%M:%SZ)T' "$((EPOCHSECONDS - 60))"
  jq -cn --arg c "$c" --arg t "$e" '{entries: [{case: $c, source: "s1", time: $t}, {case: $c, source: "s2", time: $t}],
    filed: [{case: "a.test.sh: one", issue: 9, area: "other"}]}' > "$ST/flaky.json" && echo OPEN > "$STUB/state.9" && : > "$STUB/list-filed" \
    && jq -cn '{number: 9, title: "Flaky test: a.test.sh: one fails at random", labels: [],
      body: "Fix it.\n\n## Done when\n- The case fails no more.\n- `b.test.sh: two` fails no more for the cause found, and a case forces that cause."}' > "$STUB/filed" \
    || fail "the fixture could not be written"
  echo 'echo "refused: a private address" >&2; exit 1' > "$STUB/comment-cmd" # stub: a comment the write path refuses
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'jq() { local a; for a; do [[ $a != *"Fix it."* ]] || printf "%s\n" "$a" >> "$T/$CASE/argv"; done; command jq "$@"; }
    flaky s3 "$(jq -cn --arg c "'"$c"'" "[{case: \$c}]")"'
  [ ! -e "$T/$CASE/argv" ] || fail "#9's body was given to jq as an argument: $(cat "$T/$CASE/argv")"
  [ "$RC" != 0 ] && [ "$(jq -r '.body' "$STUB/filed")" = $'Fix it.\n\n## Done when\n- The case fails no more.' ] \
    && [ "$(jq -c --arg c "$c" '[.filed[] | select(.case == $c)]' "$ST/flaky.json")" = '[]' ] \
    || fail "a refused comment left the line an earlier ask wrote on #9, or the case on it (rc $RC): $(jq -r .body "$STUB/filed"; cat "$ST/flaky.json" "$T/$CASE/run.out")"
}

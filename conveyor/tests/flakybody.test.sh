#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases: the body of an area's flaky issue, edited by flakybundle() and flakyunline() (lib/flaky.sh), stays off
# the process list.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Review E8 of the self-heals batch of h22eef41395c4 and h7d94d660679a. Bug it catches: flakybundle() and
# flakyunline() gave #9's body to jq as an argument, which each user of the host reads in the process list, so a
# private issue's body was open to them. A refused comment runs both; no jq call of the engine has the body in its
# arguments, and the body is put back as it was.
t_flakybodyargv() {
  setup '[]'
  local c='b.test.sh: two' e
  printf -v e '%(%Y-%m-%dT%H:%M:%SZ)T' "$((EPOCHSECONDS - 60))"
  jq -cn --arg c "$c" --arg t "$e" '{entries: [{case: $c, source: "s1", time: $t}, {case: $c, source: "s2", time: $t}],
    filed: [{case: "a.test.sh: one", issue: 9, area: "other"}]}' > "$ST/flaky.json" && echo OPEN > "$STUB/state.9" && : > "$STUB/list-filed" \
    && jq -cn '{number: 9, title: "Flaky test: a.test.sh: one fails at random", labels: [],
      body: "Private plan.\n\n## Done when\n- The case fails no more."}' > "$STUB/filed" \
    || fail "the fixture could not be written"
  echo 'echo "refused: a private address" >&2; exit 1' > "$STUB/comment-cmd" # stub: a comment the write path refuses
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'jq() { local a; for a; do [[ $a != *"Private plan."* ]] || printf "%s\n" "$a" >> "$T/$CASE/argv"; done; command jq "$@"; }
    flaky s3 "$(jq -cn --arg c "'"$c"'" "[{case: \$c}]")"'
  [ "$RC" != 0 ] && [ "$(jq -r '.body' "$STUB/filed")" = $'Private plan.\n\n## Done when\n- The case fails no more.' ] \
    || fail "the refused comment did not put #9's body back (rc $RC): $(jq -r .body "$STUB/filed"; cat "$T/$CASE/run.out")"
  [ ! -e "$T/$CASE/argv" ] || fail "#9's body was given to jq as an argument: $(cat "$T/$CASE/argv")"
}

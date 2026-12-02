#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the exceptions to a pipeline finding going on the self-heals list (PIPEHEAL, lib/followups.sh, #2542).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A release fix card (a `Release fix: <version>` line in its body, as `card --release` files it) keeps its own path: a
# finding of it on a pipeline file outside its change is filed as a held follow-up, not put on the self-heals list.
# Bug it catches: the release fix card's finding went to the self-heals list like any other card's.
t_fupiperelease() {
  local q='[P2] lib/b.sh:4 drops a line'
  setup "[$(issue 7 2026-01-01 | jq -c '.body = "Make it pass.\n\nRelease fix: 1.2.0"')]"; tune '.pipelineFiles = ["lib/"]'
  printf '%s\n' "$q" 'VERDICT: NO-GO' > "$STUB/r.review"
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[100101]' ] && [ "$(jq -c .held "$ST/control.json")" = '[100101]' ] && [ ! -s "$ST/selfheals.jsonl" ] \
    || fail "followups of card c1-7 (issue 7 with 'Release fix: 1.2.0', pipelineFiles [lib/]) with the finding '$q' did not file it as held follow-up #100101 off the self-heals list (exit $RC): $(cat "$T/$CASE/run.out") held: $(jq -c .held "$ST/control.json" 2>&1) list: $(cat "$ST/selfheals.jsonl" 2>&1)"
}

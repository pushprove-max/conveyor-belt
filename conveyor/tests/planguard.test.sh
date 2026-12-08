#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: the guards of the planner (lib/planrun.sh), called in the engine with no planning run: the plans folder
# kept to its owner (plancmd()) and the cap of a Codex run read while its output is quiet (planwatch()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Self-heals entry h1c90c1ed1371 (review E1). Bug it catches: a plans folder made before the fix with the umask 0002
# (mode 775) stayed open after it: `plan list`, a plan command that writes nothing, left another user of the host able
# to read the talks, and one of the group able to change plan.json and spend.jsonl.
t_planlistprivate() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && mkdir -p "$PLANS" && chmod 775 "$PLANS" && umask 0002 && plancmd list && p_owner "$PLANS"'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out" | cut -d ' ' -f 3)" = 700 ] \
    || fail "plan list left an older plans folder open to others (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry hcf8ad1966c2f (review E2). Bug it catches: a Codex run whose session file's running total passed
# the cap went on while its output was quiet: planwatch() read that file only when a new output line came. Here the
# run's output holds its thread already, its session file holds 1000000 input tokens (over a $0.5 cap) and no line
# comes: the output is a FIFO the case holds open. The runner planwatch() ends at the cap is a subshell waiting up to
# 20 seconds on a FIFO no one writes; with the bug it ends by itself, uncut (exit 142, not 143 of the TERM).
t_planwatchquiet() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" || exit 1
    export CODEX_HOME=$T/$CASE/codex-home; PLANTICK=0.2
    mkdir -p "$PLANS/p1/runs" "$CODEX_HOME/sessions/2026" && mkfifo "$T/$CASE/cli" "$T/$CASE/runner" || exit 1
    echo "{\"type\": \"thread.started\", \"thread_id\": \"th-quiet\"}" > "$PLANS/p1/runs/1.out"
    jq -cn "{type: \"event_msg\", payload: {type: \"token_count\", info: {total_token_usage: {input_tokens: 1000000, cached_input_tokens: 0, output_tokens: 10}}}}" \
      > "$CODEX_HOME/sessions/2026/rollout-2026-01-01T00-00-00-th-quiet.jsonl" || exit 1
    ( read -r -t 20 _ <> "$T/$CASE/runner" ) & r=$!
    exec {w}<> "$T/$CASE/cli"
    planwatch p1 1 codex gpt-6.1-sol low 0.5 "$r" < "$T/$CASE/cli" {w}>&- & pw=$!
    wait "$r"; echo "runner=$?"
    exec {w}>&-; wait "$pw"
    [ ! -e "$PLANS/p1/runs/1.cap" ] || echo capped'
  grep -qx 'runner=143' "$T/$CASE/run.out" && grep -qx capped "$T/$CASE/run.out" \
    || fail "the quiet Codex run was not ended at the cap: $(cat "$T/$CASE/run.out")"
}

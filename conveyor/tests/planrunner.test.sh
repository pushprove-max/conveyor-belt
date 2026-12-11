#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: a plan run whose runner was killed alone (lib/planrun.sh, plango() and planstop()): its CLI, its spend
# and its worktree after that kill.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# pl_setup: a main with no issue and the stand-in for the four CLIs.
. "$(dirname "${BASH_SOURCE[0]}")/helpers/plan.sh"

# Issue 3237 (B8). Bug it catches: a resume after the runner alone was killed started a second run beside the old run's
# CLI, which lived on, and a stop then left that CLI running and the old run with no ledger line. The runner is killed
# for real, as only a real run has the tree of processes the bug needs.
t_planrunnerkilled() {
  local id a b
  pl_setup
  touch "$STUB/pl-hold"
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  # The held CLI is a process of its own that the real command leaves running; its start is seen only in its file.
  wait_until "[ -s '$STUB/pl-tree' ]" || fail "the held run never started"
  read -r a b < "$STUB/pl-tree"
  kill -KILL "$(pl_rec "$id" .pid)" || fail "the runner could not be killed"
  ! loop plan resume "$id" > "$T/$CASE/out" 2>&1 && grep -q 'lost its runner, but its CLI (process [0-9]*) still runs' "$T/$CASE/out" \
    && [ "$(pl_rec "$id" .run)" = 1 ] || fail "a resume ran beside the CLI of the run whose runner was killed: $(cat "$T/$CASE/out")"
  loop plan stop "$id" > "$T/$CASE/out" 2>&1 && ! kill -0 "$a" 2> /dev/null && ! kill -0 "$b" 2> /dev/null \
    && [ "$(jq -sc --arg p "$id" 'map(select(.plan == $p) | .run)' "$ST/plans/spend.jsonl")" = '[1]' ] \
    || fail "the stop left the CLI running or the run with no ledger line: $(cat "$T/$CASE/out" "$ST/plans/spend.jsonl")"
}
# Issue 3237 (B8). Bug it catches: a resume after the runner alone was killed and its CLI then ended recorded the old
# run failed but left that run's read-only worktree under the cards folder. The CLI is let end by an end of its held child.
t_planrunnerkilledwt() {
  local id a b c
  pl_setup
  touch "$STUB/pl-hold"
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  # The held CLI is a process of its own that the real command leaves running; its start is seen only in its file.
  wait_until "[ -s '$STUB/pl-tree' ]" || fail "the held run never started"
  read -r a b < "$STUB/pl-tree"; read -r c _ < "$ST/plans/$id/runs/1.cli"
  [ -e "$T/$CASE/cards/plans/$id.1" ] || fail "the run had no worktree to leave"
  kill -KILL "$(pl_rec "$id" .pid)" || fail "the runner could not be killed"
  rm -f "$STUB/pl-hold"; kill "$b" || fail "the held child could not be ended"
  # The CLI ends on its own once its child ends; it is a process the case does not own, so it is seen only by its pid.
  wait_until "! kill -0 $c 2>/dev/null && ! kill -0 $a 2>/dev/null" || fail "the run's CLI did not end"
  loop plan resume "$id" > "$T/$CASE/out" 2>&1 || fail "the resume after the CLI ended failed: $(cat "$T/$CASE/out")"
  [ ! -e "$T/$CASE/cards/plans/$id.1" ] || fail "the resume left the worktree of the run whose runner was killed"
  pl_wait "$id" 'done'
}

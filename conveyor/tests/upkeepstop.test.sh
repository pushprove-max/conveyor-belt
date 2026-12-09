#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the stop of the loop (run(), lib/run.sh) while its Self-heals upkeep job (turnupkeep()) runs.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serve.sh" # serveeng(), nojobs(), loopend()
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Issue 3164. Bug it catches: the Self-heals upkeep job outlived a stop that sent TERM to the loop's process alone, as
# the machine's Conveyor stops the loop of a project taken off its list (machine.sh): no signal reached the job, and it
# holds no run lock that a next loop would reap. The job's healsexpire() holds the only writer of a pipe while it
# runs, so the pipe's end shows the step is gone.
t_upkeepterm() {
  local p a rc
  setup '[]'; mkfifo "$T/$CASE/alive"
  # loop: the job of a real run(), stopped mid-step; no direct call has the loop's TERM trap and its job to stop.
  set -m # a group of its own, as the machine starts each loop, so the case can end all of it at its end
  serveeng "$SRC" 'nojobs; echo "$BASHPID" > "$T/$CASE/loop.pid"; healsexpire() { ev_signal upkeep; exec 7> "$T/$CASE/alive"; ev_wait never 30; }; run 1' > "$STUB/run.out" 2>&1 & p=$!
  set +m
  ev_wait upkeep 20 || { kill -TERM -- "-$p"; fail "the loop's upkeep job did not start: $(cat "$STUB/run.out")"; }
  exec {a}< "$T/$CASE/alive"
  kill -TERM "$(cat "$T/$CASE/loop.pid")"
  timeout "$(loadlimit 20 30)" cat <&"$a" > /dev/null; rc=$?; exec {a}<&- # under the step's own end at 30 s, which would close the pipe too
  kill -TERM -- "-$p" 2>/dev/null; wait "$p" 2>/dev/null
  [ "$rc" = 0 ] || fail "a TERM to the loop's process alone left the upkeep job's step running (timeout $rc): $(cat "$STUB/run.out")"
  loopend
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the stop of a running full test run (fulltest(), lib/fulltest.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/wait.sh"

# Bug it catches (issue 2695): a TERM to a running full test run ended the run's own shell, but its test command,
# which timeout puts in a process group of its own (testonce(), lib/testrun.sh), kept running with the run's lock.
# It starts a real run and waits on its real processes: the bug is in which processes a signal reaches, which no
# direct call of a function shows.
t_fullstop() {
  setup '[]'
  tune '.test.full = ". \"$STUB/full-cmd\""'
  echo "$(WAIT_CEILING=600 wait_fn)"'; echo $$ > "$STUB/full-pid"; wait_poll [ -e "$STUB/go" ]' > "$STUB/full-cmd"
  fsstop
}
# Bug it catches: a TERM while a failed case ran again alone (fulljudge(), fullalone(), each a process of its own
# under the run's) left that rerun's test command running. The suite fails one case; its rerun waits. That the trap
# does not wait for the step to end is t_fullwaittrap's: run from this runner, bash runs it at once either way.
t_fullstoprerun() {
  setup '[]'
  tune '.test.full = ". \"$STUB/full-cmd\""'
  echo "$(WAIT_CEILING=600 wait_fn)"'; [ -z "${CONVEYOR_TEST_RERUN:-}" ] || { echo $$ > "$STUB/full-pid"; wait_poll [ -e "$STUB/go" ]; }
echo "== red.test"; echo "== red.test" >> "$CONVEYOR_TEST_LOG/run.log"; echo "FAIL [stays]: red"; echo "-- FAIL red.test" >> "$CONVEYOR_TEST_LOG/run.log"; exit 1' > "$STUB/full-cmd"
  fsstop
}
# Bug it catches: a step of the run read through $(...) (fulljudge(), fullpush(), the worktree's setup) kept a stop's
# TERM trap waiting until that step ended, as bash runs a trap only once a foreground child ends; fullwait() waits on
# the step with the wait builtin, which a trapped signal ends at once. The step here would run 20 s. The check runs as
# a script file of its own, as conveyor.sh runs: bash runs such a trap at once in a $(...) of a shell that reads its
# commands from a string (fx_in()'s eval, a `bash -c`), so there the bug would not show.
t_fullwaittrap() {
  setup '[]'
  local d=$T/$CASE
  { printf 'R=%q SRC=%q d=%q\n' "$R" "$SRC" "$d"; wait_fn; cat <<'EOF'
export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$d/cards
. "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names && type fullwait > /dev/null || exit 9
mkdir -p "$CARDS/fulltest" || exit 9
( trap 'echo trap > "$d/trap"; exit 143' TERM; fullwait v bash -c 'echo $$ > "$1/step"; exec sleep 20' - "$d" ) & p=$! # sleep: the step the stop must not wait for; it is killed at the end
wait_poll [ -s "$d/step" ]; s=$SECONDS; kill -TERM $p; wait $p; echo "rc $? after $((SECONDS - s)) s"; kill "$(cat "$d/step")" 2> /dev/null
EOF
  } > "$d/check.sh"
  bash "$d/check.sh" > "$d/run.out" 2>&1; RC=$?
  [ "$RC" = 0 ] && [ -s "$d/trap" ] && grep -Eq '^rc 143 after [0-9] s$' "$d/run.out" \
    || fail "a TERM to a shell in fullwait v bash -c '... sleep 20' ($d/check.sh) did not run its trap within 10 s ($RC): $(cat "$d/run.out")" # sleep: names the step's command, runs none
}
# Starts the full test, waits for its test command (which waits up to 600 s) to write its pid (full-pid), sends TERM to the run's process (the
# marker's pid), and fails unless that process, the test command and the run's lock are all let go.
fsstop() {
  local pid tp
  loop full-test > /dev/null || fail "the full test did not start"
  wait_until '[ -s "$STUB/full-pid" ] && jq -e .pid "$ST/fulltest.jsonl.running" > /dev/null' 'cat "$ST/fulltest.jsonl.log" "$ST/fulltest.jsonl.running"' \
    || fail "the run did not start its test command, or its marker names no process"
  pid=$(jq .pid "$ST/fulltest.jsonl.running"); tp=$(cat "$STUB/full-pid")
  kill -TERM "$pid"
  # 30 s, well under the test command's own wait (600 s, full-cmd): a stop that waits for that command to end fails here.
  WAIT_CEILING=30 wait_until "! ps -o stat= -p $pid | grep -qv Z" 'ps -ef' || { : > "$STUB/go"; fail "the stopped run's process ($pid) did not end"; }
  ! ps -o stat= -p "$tp" | grep -qv Z || { : > "$STUB/go"; fail "the stopped run ended, but its test command ($tp) still runs: $(ps -o pid=,pgid=,args= -p "$tp")"; }
  ( flock -n 9 ) 9>>"$ST/fulltest.jsonl.lock" || fail "the stopped run's lock is still held: $(ps -ef)"
}

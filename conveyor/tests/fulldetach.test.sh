#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a full test run (Run full test suite, Push landed) and Push now's push live in a process group of their
# own, so the end of the command that started them does not end them (issue 2691).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fulltest.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/wait.sh"

# fdask <command>: `conveyor.sh <command>`, asked by a shell that stays on after the ask until `timeout 2` ends it (and
# its process group), as a session's command or the Board's command at its time limit does. Its output is in
# $T/$CASE.ask.
fdask() {
  # The caller is a real process tree under a real timeout: only the signal timeout sends to its group shows the bug.
  # fixed limit: the issue's Done-when names timeout 2; the run's test command waits on a go file, not on this number.
  CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards timeout 2 bash -c 'bash "$1" "$2" > "$3" 2>&1 && exec sleep 30' _ "$SRC/conveyor.sh" "$1" "$T/$CASE.ask" # sleep: the caller must still run when its timeout signals its group
  [ $? = 124 ] || fail "the caller of $1 was not ended by its timeout: $(cat "$T/$CASE.ask")"
}
# fdstart: a full test run asked for by fdask. The test command writes its pid to $STUB/full-pid and then waits for
# $STUB/go (in place of a 5 s sleep: the go is given only after the timeout); the commands given, if any, run in
# between. Sets pid, the run's process from its running marker.
fdstart() { # [<commands>]
  setup '[]'
  tune '.test.full = ". \"$STUB/full-cmd\""'
  echo "$(wait_fn)"'; echo $$ > "$STUB/full-pid"; '"${1:-}"'wait_poll [ -e "$STUB/go" ]' > "$STUB/full-cmd"
  fdask full-test
  grep -q 'the full test suite is running' "$T/$CASE.ask" || fail "full-test did not start: $(cat "$T/$CASE.ask")"
  wait_until '[ -s "$STUB/full-pid" ] && jq -e .pid "$ST/fulltest.jsonl.running" > /dev/null' 'cat "$ST/fulltest.jsonl.log" "$ST/fulltest.jsonl.running"' \
    || fail "the run did not start its test command, or its marker names no process"
  pid=$(jq .pid "$ST/fulltest.jsonl.running")
}

# Bug this guards (issue 2691): the run was a background job in its caller's process group, so a timeout around the
# caller (or the end of its ssh session, or the Board's limit) ended it too, and every run was recorded as "the run
# ended without a result". Here the run outlives its caller's timeout and records its own result.
t_fulldetachtimeout() {
  local pid
  fdstart
  kill -0 "$pid" 2>/dev/null || fail "the run ($pid) ended with the command that started it: $(cat "$ST/fulltest.jsonl.log")"
  : > "$STUB/go"
  ftended 1
  [ "$(ftl '[.kind, .state, (.reason // "")]')" = '["run","passed",""]' ] \
    || fail "the run that outlived its caller did not record its own result: $(cat "$ST/fulltest.jsonl")"
}

# Bug this guards (issue 2691): with the run in a process group of its own, a stop that signals that group alone
# misses the test command, which testonce() starts under timeout in another group, and the suite runs on unseen.
# `full-test stop` ends the test command too, and records the run as stopped, not as one that ended without a result.
t_fulldetachstop() {
  local pid tp out
  fdstart
  tp=$(cat "$STUB/full-pid")
  out=$(loop full-test stop 2>&1) || fail "full-test stop failed: $out"
  ! kill -0 "$tp" 2>/dev/null || [[ $(ps -o stat= -p "$tp") == Z* ]] || fail "full-test stop left the test command ($tp) running: $out"
  ! kill -0 "$pid" 2>/dev/null || fail "full-test stop left the run ($pid) running: $out"
  [ ! -e "$ST/fulltest.jsonl.running" ] || fail "full-test stop left the running marker: $(cat "$ST/fulltest.jsonl.running")"
  [ "$(ftl '[.kind, .state, .reason]')" = '["run","error","stopped by the owner"]' ] \
    || fail "the stopped run is not recorded as stopped by the owner: $(cat "$ST/fulltest.jsonl")"
  out=$(loop full-test stop 2>&1); [ $? = 2 ] && grep -q 'no full test run is under way' <<<"$out" \
    || fail "a full-test stop with no run under way was not refused: $out"
}

# Bug this guards: the stop listed the run's process groups once, so a group the run started after that list and
# before the TERM (testonce()'s timeout starting the test command) was never signalled and ran on. A ps stub holds the
# stop's first list of the run's groups until the test command has started a group of its own (a `set -m` job); the
# stop must end that group too. Real processes: what is under test is which groups a signal reaches.
t_fulldetachstoplate() {
  local pid out late real
  real=$(command -v ps)
  fdstart 'wait_poll [ -e "$STUB/listed" ]; set -m; sleep 600 & echo $! > "$STUB/late-pid"; set +m; : > "$STUB/spawned"; ' # sleep: the late group the stop must end
  # stub: ps, which in the stop's list of the run's groups (-p with two or more pids) holds once until the late group is there
  { printf '#!/usr/bin/env bash\n%s\n' "$(wait_fn)"; printf '%q "$@"; rc=$?\n' "$real"
    echo 'if [ -n "${PSPAUSE:-}" ] && [ "$1 $2 $3" = "-o pgid= -p" ] && [[ $4 == *,* ]] && [ ! -e "$STUB/listed" ]; then : > "$STUB/listed"; wait_poll [ -e "$STUB/spawned" ]; fi; exit $rc'
  } > "$STUB/ps" && chmod +x "$STUB/ps"
  out=$(PSPAUSE=1 loop full-test stop 2>&1); local rc=$?
  late=$(cat "$STUB/late-pid" 2>/dev/null); rm -f "$STUB/ps"
  [ -e "$STUB/spawned" ] || fail "the run did not start its late group while the stop listed its groups: $out"
  if [ -n "$late" ] && kill -0 "$late" 2>/dev/null && [[ $(ps -o stat= -p "$late") != Z* ]]; then
    kill -KILL "$late"; fail "full-test stop ($rc) left the group the run started after its list ($late) running: $out"
  fi
  [ "$rc" = 0 ] || fail "full-test stop failed ($rc): $out"
}

# Bug this guards (issue 2691): Push now's push was a background job in its caller's process group too, so a timeout
# around the caller ended the push in its pre-push hook, and main never reached the remote. The hook waits past the
# caller's timeout; once let go, the push ends and main is at origin.
t_fulldetachpushnow() {
  ftnow; local A
  A=$(ftmain)
  printf '%s\n' '#!/usr/bin/env bash' "$(wait_fn)" 'touch "$STUB/hook-at"; wait_poll [ -e "$STUB/go" ]' > "$R/.git/hooks/pre-push"
  fdask push-now
  grep -q 'is being pushed' "$T/$CASE.ask" || fail "push-now did not start: $(cat "$T/$CASE.ask")"
  wait_until '[ -e "$STUB/hook-at" ]' 'cat "$ST/pushnow.log"' || fail "the push did not reach its pre-push hook"
  : > "$STUB/go"
  wait_until '[ -n "$(st "select(.issue == 7 and .step == \"pushed\")")" ] && [ ! -e "$ST/pushing" ]' 'cat "$ST/pushnow.log" "$ST/cards.jsonl"' \
    || fail "the push ended with the command that started it"
  [ "$(ftorigin)" = "$A" ] || fail "main ($A) did not reach the remote: origin $(ftorigin), $(cat "$ST/pushnow.log")"
}

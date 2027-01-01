#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a GitHub Actions shard's progress and its stop when no test ends (.conveyor/test-full.sh suite_watch()),
# through the "Run suite shard" step of the rendered workflow (conveyor/lib/conveyor-suite.yml), and that rendering.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fulltest.sh" # ftengine()

# A checkout of the suite and the engine ($T/$CASE/eng), with the test files the case adds: wdfile <path> <text>.
wdsetup() {
  local d=$T/$CASE
  ftengine "$d/eng" && git init -q "$d/eng" && mkdir -p "$d/runner" "$XDG_CONFIG_HOME/conveyor" \
    && printf '{"testSlots":2,"testSlotsDir":"%s/slots","testTmpMB":4}\n' "$d" > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the suite's checkout could not be made"
}
wdfile() { printf '%s\n' "$2" > "$T/$CASE/eng/$1" && git -C "$T/$CASE/eng" add -f "$1" && echo "$1" >> "$T/$CASE/list" || fail "$1 could not be made"; }
# The step's own script, run as GitHub runs it, with the files the case added: its log in $T/$CASE/step, its exit in RC.
wdstep() { # <mode> <progress seconds> <stall seconds>
  local d=$T/$CASE
  awk '/^      - name: / { on = ($0 ~ /: Run suite shard$/); run = 0 } on && run { sub(/^          /, ""); print } on && /^        run: \|$/ { run = 1 }' \
    "$SRC/lib/conveyor-suite.yml" > "$d/step.sh" && [ -s "$d/step.sh" ] || fail "the workflow has no script for the shard's step"
  (cd "$d/eng" && unset CONVEYOR_SHELL_TEST_FILE CONVEYOR_SHELL_TEST_CASE CONVEYOR_TEST_SLOT CONVEYOR_TEST_FAILFAST CONVEYOR_TEST_SLOTWAIT &&
    MODE=$1 AT_ONCE=2 LIST_B64=$(gzip -nc "$d/list" | base64 | tr -d '\n') SHARD=0 TEST_CMD='bash .conveyor/test-full.sh' RUNNER_TEMP=$d/runner \
      CONVEYOR_SUITE_PROGRESS_SEC=$2 CONVEYOR_SUITE_STALL_SEC=$3 bash -e "$d/step.sh") > "$d/step" 2>&1
  RC=$?
}
# True when <log> shows a process that sleeps, with its wait channel, and the open pipes: both are extended patterns.
# macOS has no /proc, so its pipes cannot be read, and its ps can give no wait channel.
wdproc() { # <log> <command> <pipes>
  local wait='[A-Za-z_][^ ]*' pipes=$3
  ! p_darwin || { wait='[^ ]+' pipes='cannot be read'; }
  grep -A1 -E "^ +[0-9]+ parent [0-9]+ state S[^ ]* wait $wait: $2\$" "$1" | grep -cE "^ +open pipes: $pipes" > /dev/null
}

# Bug it catches: a shard whose file never ended showed nothing in the step's log and ran until GitHub's own limit.
# stuck.test.sh waits on a pipe that nobody writes to. The step must end red with the reason, the files that completed
# and run, and the stuck file's processes with their state, wait channel and pipe; the file that passed before keeps its
# result in the artifact folder. The tail's file is the run's own, so another run's tail is never taken for it.
t_shardstall() {
  local d=$T/$CASE o f
  wdsetup; o=$d/runner/conveyor-suite-out
  : > "$d/idle" || fail "the file for the stalled tail could not be made"
  wdfile a.test.sh 'echo a-output'
  wdfile stuck.test.sh "exec 3< <(exec tail -f '$d/idle'); read -r _ <&3"
  wdstep parallel 1 3
  [ "$RC" != 0 ] && [ "$(cat "$o/wt.rc" 2>&1)" = "$RC" ] || fail "the stalled step exited $RC, wt.rc $(cat "$o/wt.rc" 2>&1): $(cat "$d/step")"
  grep -qE '^conveyor: 1 of 2 test files completed after [0-9]+ s; active: stuck\.test\.sh$' "$d/step" \
    || fail "the log has no line of the files that ended and run: $(cat "$d/step")"
  for f in "$d/step" "$o/wt.test"; do
    grep -qxF 'conveyor: no test ended for 3 s; the suite is stopped. 1 of 2 test files completed' "$f" \
      && grep -qxF 'conveyor: completed files: a.test.sh' "$f" && grep -qxF 'conveyor: active files: stuck.test.sh' "$f" \
      && wdproc "$f" 'bash stuck\.test\.sh' '(.*, )?fd 3 r pipe:\[[0-9]+\]' \
      && wdproc "$f" "tail -f $d/idle" '(.*, )?fd 1 w pipe:\[[0-9]+\]' \
      || fail "${f##*/} lacks the reason, the completed or active file, or a process with its state, wait channel and pipes: $(cat "$f")"
  done
  grep -qxF a-output "$o/wt.test" && grep -qxF -- '-- ok a.test.sh' "$o/wt.test" && [ -e "$o/testlog/cases/ok/a.test.sh" ] \
    || fail "the result of the file that passed is not in the artifact folder: $(cat "$o/wt.test"; ls -R "$o/testlog")"
  ! pgrep -f "^tail -f $d/idle\$" > /dev/null || fail "the stopped suite left the stalled file's process running"
}

# Bug it catches: GitHub run 53026534640, where each file of the pool ended but its worker did not, so the suite waited
# for ever and no later file ran. The stand-in worker ignores the TERM that ends it, and stops the `timeout` it runs
# under (fp_spawn), whose KILL 10 s later would let the suite go on before a slow machine reports the stall. The step
# must end red, say that no file runs, show the worker and both ends of the named pipe that is its input (the process
# that holds the write end keeps the worker waiting), keep the pool file's result, and leave no worker (the run's exit
# ended the watcher before its KILL).
t_shardpool() {
  local d=$T/$CASE
  wdsetup
  # shellcheck disable=SC2016 # the worker's own text
  mkdir -p "$d/eng/p" && printf '%s\n' "trap '' TERM" 'kill -STOP "$PPID"' 'while read -r f; do echo "== $f"; echo "-- ok $f"; done' > "$d/worker" || fail "the worker could not be made"
  wdfile p/a.test.sh :
  wdfile z.test.sh :
  CONVEYOR_SUITE_POOL="bash $d/worker" CONVEYOR_SUITE_POOLFILES='p/*' wdstep serial 1 2
  [ "$RC" != 0 ] && grep -qxF 'conveyor: no test ended for 2 s; the suite is stopped. 1 of 2 test files completed' "$d/step" \
    && grep -qxF 'conveyor: completed files: p/a.test.sh' "$d/step" && grep -qxF 'conveyor: active files: none' "$d/step" \
    && wdproc "$d/step" "bash $d/worker" '(.*, )?fd 0 r /.*/w1\.in(,|$)' \
    && wdproc "$d/step" 'bash \.conveyor/test-full\.sh' '(.*, )?fd [0-9]+ w /.*/w1\.in(,|$)' \
    || fail "the worker that did not end, or an end of its input pipe, is not shown, or the step passed (exit $RC): $(cat "$d/step")"
  grep -qxF -- '-- ok p/a.test.sh' "$d/runner/conveyor-suite-out/wt.test" || fail "the pool file's result is lost: $(cat "$d/runner/conveyor-suite-out/wt.test")"
  ! pgrep -f "^bash $d/worker\$" > /dev/null || fail "the pool's worker outlived the stopped suite"
}

# Bug it catches: the stop did not read a file's own `# timeout:` line, so a file that may run longer than the stall
# time was ended before its limit. The file runs 5 s, past the stall time of 2 s, and its limit is 60 s.
t_shardlonglimit() {
  local d=$T/$CASE
  wdsetup
  wdfile long.test.sh $'# timeout: 60\nsleep 5' # sleep: the file's run time is what the case is about
  wdstep serial 1 2
  [ "$RC" = 0 ] && grep -qxF -- '-- ok long.test.sh' "$d/runner/conveyor-suite-out/wt.test" && ! grep -q 'no test ended' "$d/step" \
    || fail "a file within its own longer limit was stopped (exit $RC): $(cat "$d/step" "$d/runner/conveyor-suite-out/wt.test")"
}

# Bug it catches: a limit longer than the stall time held the stop off for ever, past that limit. An engine case file
# runs in the batch, whose output comes only as the file ends: its running case alone names it, in serial mode too. The
# case's own limit (4 s) is above the stall time (2 s), and the plain file beside it has none.
t_shardbatch() {
  local d=$T/$CASE
  wdsetup
  wdfile conveyor/tests/one.test.sh $'# timeout: 4\nt_wdone() { tail -f /dev/null; }'
  wdfile stuck.test.sh 'tail -f /dev/null'
  wdstep serial 1 2
  grep -qE '^conveyor: 0 of 2 test files completed after [0-9]+ s; active: conveyor/tests/one\.test\.sh$' "$d/step" \
    || fail "the log does not name the engine case file that runs: $(cat "$d/step")"
  # The case ended at its own limit (1 file completed) before the stall rule stopped the next file.
  [ "$RC" != 0 ] && grep -qxF 'conveyor: no test ended for 2 s; the suite is stopped. 1 of 2 test files completed' "$d/step" \
    && grep -qxF 'conveyor: active files: stuck.test.sh' "$d/step" \
    || fail "the stall was not seen once the case had ended at its own limit (exit $RC): $(cat "$d/step")"
}

# Bugs it catches: the job had no limit but GitHub's 6 hours; the limit read from the run's environment, so the file
# would change with each run; and the installed workflow left behind when the template changes.
t_shardworkflow() {
  local p=$SRC/../.conveyor/project.json out
  setup '[]'
  tune --slurpfile p "$p" '.worktree.setup = $p[0].worktree.setup | .test.full = $p[0].test.full
    | if $p[0].tunables.testTimeout then .tunables.testTimeout = $p[0].tunables.testTimeout else del(.tunables.testTimeout) end'
  out=$(TEST_TIMEOUT=60 loop suite-machine workflow show 2>&1) || fail "workflow show failed: $out"
  diff <(printf '%s\n' "$out") "$SRC/../.github/workflows/conveyor-suite.yml" > "$T/$CASE/diff" \
    || fail "the installed workflow is not the template rendered with this pack: $(cat "$T/$CASE/diff")"
  tune '.tunables.testTimeout = 5430'
  out=$(loop suite-machine workflow show 2>&1) || fail "workflow show failed: $out"
  # 5430 s is 90.5 minutes: the job must not end before testTimeout.
  [ "$(awk '/^  [a-z]+:$/ { job = $1 } /^    timeout-minutes:/ { print job $2 }' <<<"$out")" = suite:91 ] \
    || fail "the shard's job has not the pack's testTimeout in minutes: $out"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the end of the suite's test pool (fe_pool(), conveyor/lib/fileeach.sh), through the real suite
# (.conveyor/test-full.sh) as the GitHub Actions step runs it: a worker that does not end must not hold the suite.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/suiteshard.sh" # wdsetup(), wdfile(), wdstep()

# The suite on two files of a stand-in pool, one that passes and one that fails, then z.test.sh, which the pool does not
# run. <line>... is the worker's text before its loop over the files, then after it. When the pool holds the suite, the
# step's stall time (10 s) ends it, so a case without the fix fails and does not hang.
poolstep() { # <line before> <line after>
  local d=$T/$CASE
  # shellcheck disable=SC2016 # the worker's own text
  mkdir -p "$d/eng/p" && printf '%s\n' "$1" \
    'while read -r f; do echo "== $f"; case $f in *bad*) echo "-- FAIL $f" ;; *) echo "-- ok $f" ;; esac; done' "$2" > "$d/worker" || fail "the worker could not be made"
  wdfile p/a.test.sh :
  wdfile p/bad.test.sh :
  wdfile z.test.sh 'echo z-output'
  CONVEYOR_SUITE_POOL="bash $d/worker" CONVEYOR_SUITE_POOLFILES='p/*' wdstep serial 60 10
}
# The two pool files have the results the worker gave, in the output and the test log, and z.test.sh ran and passed.
poolkept() {
  local o=$T/$CASE/runner/conveyor-suite-out l
  for l in '-- ok p/a.test.sh' '-- FAIL p/bad.test.sh' '-- ok z.test.sh'; do
    grep -qxF -- "$l" "$o/wt.test" || fail "the output has no line '$l' (exit $RC): $(cat "$o/wt.test" "$T/$CASE/step")"
  done
  [ -e "$o/testlog/cases/ok/p:a.test.sh" ] && [ -e "$o/testlog/cases/failed/p:bad.test.sh" ] && [ -e "$o/testlog/cases/ok/z.test.sh" ] \
    || fail "the test log has not each file's result: $(ls -R "$o/testlog")"
  grep -qxF z-output "$o/wt.test" && ! grep -q 'no test ended' "$T/$CASE/step" || fail "the pool held the suite, or the file after it did not run: $(cat "$T/$CASE/step" "$o/wt.test")"
  [ "$RC" = 1 ] || fail "the suite with one failed file exited $RC, not 1: $(cat "$o/wt.test")"
}

# Bug it catches: the run waited for the pool's worker with the worker's input still open. The shard's process tree
# (watch_tree, .conveyor/test-full.sh), from the two files of GitHub run 53034518676 with the Rust coreutils' timeout of
# that run's image (Ubuntu 26.04), showed it: `timeout --kill-after=10 0` in do_wait after its TERM, the worker under it
# reading w1.in, and the suite's shell in do_wait with w1.in open to write. Its processes are the ones GitHub listed as
# left in that run. The stand-in takes the TERM and does not end, as that timeout does with the limit 0. The worker ends
# at the end of its input, so the pool must end by that, not by its 30 s limit.
t_poolendinput() {
  local d=$T/$CASE real
  wdsetup
  real=$(command -v timeout) && mkdir "$d/bin" && printf '%s\n' '#!/usr/bin/env bash' \
    "case \"\$1 \$2\" in '--kill-after=10 0') shift 2; trap ': > \"$d/termed\"' TERM; \"\$@\"; exit ;; esac" "exec '$real' \"\$@\"" > "$d/bin/timeout" \
    && chmod +x "$d/bin/timeout" || fail "the stand-in timeout could not be made"
  PATH=$d/bin:$PATH poolstep : "echo ended > '$d/ended'"
  poolkept
  [ -e "$d/termed" ] || fail "the worker's timeout got no TERM, so the case did not reach the state of the stalled shard"
  [ -e "$d/ended" ] && ! grep -q 'a pool worker still ran' "$d/runner/conveyor-suite-out/wt.test" \
    || fail "the worker did not end by the end of its input: $(cat "$d/runner/conveyor-suite-out/wt.test")"
}

# Bug it catches: the wait for a worker had no limit, so one that outlives its input's end (here it goes on as `tail`,
# ignores TERM, and has stopped its `timeout`, whose own KILL would end it after 10 s) held the suite for ever. The
# suite's clock is virtual: each of its 0.2 s waits adds 5 s, so the real limit of 30 s is over in 2 s. Each signal the
# suite sends goes to $d/kills with that clock's time: a limit that waits once more at 30 s stops the worker at 35 s.
t_poolendlimit() {
  local d=$T/$CASE after
  wdsetup
  # shellcheck disable=SC2016 # the suite's own shell reads it (BASH_ENV), and no other shell of the run
  : > "$d/idle" && printf '%s\n' 'case $0 in *.conveyor/test-full.sh) unset EPOCHSECONDS EPOCHREALTIME; EPOCHSECONDS=1767312000 EPOCHREALTIME=1767312000.000000' \
    "kill() { [ \"\$1\" = -0 ] || echo \"\$1 \${*: -1} \$EPOCHSECONDS\" >> '$d/kills'; builtin kill \"\$@\"; }" \
    'sleep() { [ "$1" != 0.2 ] || { EPOCHSECONDS=$((EPOCHSECONDS + 5)); EPOCHREALTIME=$EPOCHSECONDS.000000; }; command sleep "$1"; } ;; esac' > "$d/clock" || fail "the clock could not be made" # sleep: the suite's own waits, on the virtual clock
  # shellcheck disable=SC2016 # the worker's own text
  BASH_ENV=$d/clock poolstep "trap '' TERM; kill -STOP \"\$PPID\"" "exec tail -f '$d/idle'"
  poolkept
  grep -qF 'conveyor: a pool worker still ran 30 s after its input closed, so it was stopped' "$d/runner/conveyor-suite-out/wt.test" \
    || fail "the output does not say that the worker was stopped: $(cat "$d/runner/conveyor-suite-out/wt.test")"
  # The KILL goes to the group of the worker that got the TERM as its input closed.
  after=$(awk '$1 == "-TERM" { t[$2] = $3 } $1 == "-KILL" && substr($2, 2) in t { print $3 - t[substr($2, 2)] }' "$d/kills")
  [ "$after" = 30 ] || fail "the worker was stopped '$after' s after its input closed, not 30: $(cat "$d/kills")"
  ! pgrep -f "^tail -f $d/idle\$" > /dev/null || fail "the worker still runs after the suite"
}

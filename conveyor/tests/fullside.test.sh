#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a red full test run's failed cases run alone side by side in parallel mode, one after another in
# serial mode (fulljudge() and fullside(), lib/fulltest.sh and lib/fullside.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The red run's three failed cases, case x of a.test to c.test, and the verdict each gets in serial mode:
# [case, verdict, its one rerun].
SIDE_FAILS='{"files":[{"file":"a.test","cases":[{"name":"x","line":"x failed"}]},{"file":"b.test","cases":[{"name":"x","line":"x failed"}]},{"file":"c.test","cases":[{"name":"x","line":"x failed"}]}]}'
SIDE_VERDICTS='[["a.test: x","flaky","passed"],["b.test: x","fix","failed"],["c.test: x","declined","failed"]]'
# sidejudge <commands before> <commands after>: fulljudge() on SIDE_FAILS at main's head, in $T/$CASE (sd: a name no
# engine function the stand-in runs under has as a local, which bash would read in its place), with each run alone
# (fullalone()) a stand-in: it adds its unit as given to sd/units, `start <file>` to sd/order and its file to
# sd/started, waits while the file sd/gate is locked, adds `end <file>` and prints its result. a.test passes; b.test
# fails with no words outside the code (a landed commit caused it: fullcause() stubbed); c.test fails with ECONNRESET.
# The machine is busy: its load (p_load(), stubbed) is 20.67 on 16 CPUs (p_ncpu()) at the first read and 3.00 after,
# each read a line of sd/loads, and the engine is not told it runs inside a test run (no CONVEYOR_LOAD_FACTOR, which
# would skip a load wait). fulljudge runs in the background (its pid j, its output to sd/judged) between the two; then
# wait $j.
sidejudge() {
  mkdir -p "$T/$CASE"
  fx_in "$(printf 'sd=%q FAILS=%q\n' "$T/$CASE" "$SIDE_FAILS")"'
    cd "$R" || exit 3
    unset CONVEYOR_LOAD_FACTOR
    p_load() { echo x >> "$sd/loads"; if [ "$(wc -l < "$sd/loads")" -gt 1 ]; then echo 3.00; else echo 20.67; fi; }; p_ncpu() { echo 16; }
    flaky() { :; }; declined() { :; }; fullfix() { echo "[]"; }
    fullcause() { echo "a landed commit plausibly caused it: abc"; }
    fullalone() {
      local f; f=$(jq -r .file <<<"$3"); printf "%s\n" "$3" >> "$sd/units"
      echo "start $f" >> "$sd/order"; echo "$f" >> "$sd/started"
      flock -s "$sd/gate" true
      echo "end $f" >> "$sd/order"
      case $f in
        a.test) echo passed; return ;;
        c.test) echo "read ECONNRESET" > "$1.test" ;;
        *) : > "$1.test" ;;
      esac
      echo failed
    }
    '"$1"'
    fulljudge "$sd/wt" "$(git rev-parse HEAD)" "bash t" "$FAILS" > "$sd/judged" & j=$!
    '"$2"'
    wait "$j"'
}

# Bug it catches (#2717): in parallel mode the failed cases still ran alone one at a time, so a red run with 106 failed
# cases took hours while most of the test slots were free. Each case's first run alone waits on a held lock: only runs
# that go side by side can all have started before it is let go. A case whose run alone cannot start, as it waits
# for the one before, never writes its line to the FIFO and the 60 s read fails the case.
t_fullsideparallel() {
  setup '[]'
  sidejudge 'export CONVEYOR_SUITE_MODE=parallel CONVEYOR_SUITE_AT_ONCE=4
    mkfifo "$sd/started" && exec {s}<>"$sd/started" {g}>"$sd/gate" && flock "$g" || exit 3' \
    'for i in 1 2 3; do read -r -t 60 -u "$s" _ || break; done
    sort "$sd/order" > "$sd/before"; flock -u "$g"'
  [ "$RC" = 0 ] || fail "fulljudge in parallel mode failed (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(paste -sd, "$T/$CASE/before")" = 'start a.test,start b.test,start c.test' ] \
    || fail "in parallel mode, 4 at once, the 3 failed cases did not all start their reruns before any was let go (start and end marks then): $(paste -sd, "$T/$CASE/before") $(cat "$T/$CASE/run.out") $(cat "$T/$CASE/judged")"
  [ "$(jq -c 'map([.case, .verdict, (.runs | join(","))])' "$T/$CASE/judged")" = "$SIDE_VERDICTS" ] \
    || fail "in parallel mode the 3 failed cases did not get the verdicts serial mode gives them, one rerun each, in the failed list's order: $(cat "$T/$CASE/judged")"
  # Bug it catches (#2740): fullside() waited, up to 10 minutes, for the busy machine's load to fall below its CPU
  # count before the first rerun; the reruns must start at once, with no read of the load.
  [ ! -e "$T/$CASE/loads" ] || fail "in parallel mode, on a machine at load 20.67 on 16 CPUs, the reruns read the load to wait for it ($(wc -l < "$T/$CASE/loads") reads) and did not start at once"
  [ "$(git -C "$R" worktree list | grep -c '/wt\.alone/')" = 0 ] && [ ! -e "$T/$CASE/wt.alone" ] \
    || fail "the cases' worktree copies were left after the verdicts: $(git -C "$R" worktree list)"
}
# Bug it catches (#2740, D1 and D2): each failed case ran alone 3 times, and before each rerun the judge waited, up to
# 10 minutes, for the busy machine's load to fall below its CPU count. In serial mode each failed case must run again
# exactly once, as itself (one unit, never a list of the failed cases run together), one after another in the failed
# list's order, with no read of the load: a.test, which passes its rerun, is flaky "passed its one rerun", and b.test,
# which fails it, is failed (a code bug: fix).
t_fullsideserial() {
  setup '[]'
  sidejudge 'export CONVEYOR_SUITE_MODE=serial CONVEYOR_SUITE_AT_ONCE=4' ''
  [ "$RC" = 0 ] || fail "fulljudge in serial mode failed (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(paste -sd, "$T/$CASE/order")" = 'start a.test,end a.test,start b.test,end b.test,start c.test,end c.test' ] \
    || fail "in serial mode the 3 failed cases did not each run again once, one after another, in order (start and end marks): $(paste -sd, "$T/$CASE/order")"
  [ "$(jq -sc 'map([.file, .case])' "$T/$CASE/units")" = '[["a.test","x"],["b.test","x"],["c.test","x"]]' ] \
    || fail "in serial mode the reruns were not one run of each failed case by itself, with no run of them together first (the units each run was given): $(cat "$T/$CASE/units")"
  [ "$(jq -c 'map([.case, .verdict, (.runs | join(","))])' "$T/$CASE/judged")" = "$SIDE_VERDICTS" ] \
    || fail "in serial mode the 3 failed cases did not get their verdicts from one rerun each: $(cat "$T/$CASE/judged")"
  [ "$(jq -r '.[0].why' "$T/$CASE/judged")" = 'failed in the full test suite, passed its one rerun' ] \
    || fail "a.test, which passed its one rerun, is not flaky with the reason that says so: $(cat "$T/$CASE/judged")"
  [ ! -e "$T/$CASE/loads" ] || fail "in serial mode, on a machine at load 20.67 on 16 CPUs, the reruns read the load to wait for it ($(wc -l < "$T/$CASE/loads") reads) and did not start at once"
}
# Bug it catches: on bash 5.2, a case's job that ended between fullsidewait()'s look and its `wait -n` is not one
# `wait -n` waits for: it returns 127 and unsets its -p name, and under set -u the next read of that name ended the
# whole judging. The stubs put the job at that point: the first look says it still runs, and `wait -n` acts as bash
# 5.2's does then (a bash 5.3 here would not show it). The job must be found and taken off all the same. (gone, not p:
# a p outside fullsidewait would stand in for its unset p.)
t_fullsidewaitgone() {
  setup '[]'
  fx_in 'set -u
    true & gone=$!; wait "$gone"
    n=0; kill() { n=$((n + 1)); [ "$n" = 1 ] || builtin kill "$@"; }
    wait() { if [ "$1" = -n ]; then [ "$2" != -p ] || unset "$3"; return 127; fi; builtin wait "$@"; }
    declare -A job=(["$gone"]=1)
    fullsidewait; echo "rc=$? left=${#job[@]}"'
  grep -qx 'rc=0 left=0' "$T/$CASE/run.out" \
    || fail "fullsidewait, given one job that ended just before its wait -n, did not take it off and return 0 (want rc=0 left=0): $(cat "$T/$CASE/run.out")"
}
# Bug it catches: a release with no failed case to run again must name no rerun on the record and run nothing, as a
# record that names a rerun no run ends shows a pass under way.
t_fullsidenoneleft() {
  setup '[]'
  mkdir -p "$T/$CASE"
  fx_in "$(printf 'sd=%q FAILS=%q\n' "$T/$CASE" "$SIDE_FAILS")"'
    cd "$R" || exit 3
    relrec() { echo "relrec $*" >> "$sd/marks"; }
    fullalone() { echo "alone $3" >> "$sd/marks"; echo passed; }
    fullside "$sd/wt" "$(git rev-parse HEAD)" "$FAILS" "" 0 "release 1.2.3"; echo "rc=$?"'
  grep -qx 'rc=0' "$T/$CASE/run.out" || fail "fullside with no case to run again failed: $(cat "$T/$CASE/run.out")"
  [ ! -e "$T/$CASE/marks" ] && [ ! -e "$T/$CASE/wt.alone" ] \
    || fail "fullside, given no failed case (units empty), named a rerun or ran a case: $(cat "$T/$CASE/marks" 2>/dev/null)"
}

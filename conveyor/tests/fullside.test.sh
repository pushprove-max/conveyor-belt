#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a red full test run's failed cases run alone side by side in parallel mode, one after another in
# serial mode (fulljudge() and fullside(), lib/fulltest.sh and lib/fullside.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The red run's four failed cases, case x of a.test to d.test, and the verdict each gets in serial mode:
# [case, verdict, its runs alone].
SIDE_FAILS='{"files":[{"file":"a.test","cases":[{"name":"x","line":"x failed"}]},{"file":"b.test","cases":[{"name":"x","line":"x failed"}]},{"file":"c.test","cases":[{"name":"x","line":"x failed"}]},{"file":"d.test","cases":[{"name":"x","line":"x failed"}]}]}'
SIDE_VERDICTS='[["a.test: x","flaky","passed,passed,passed"],["b.test: x","fix","failed,failed,failed"],["c.test: x","declined","failed,failed,failed"],["d.test: x","unconfirmed","failed,passed,failed"]]'
# sidejudge <commands before> <commands after>: fulljudge() on SIDE_FAILS at main's head, in $T/$CASE (sd: a name no
# engine function the stand-in runs under has as a local, which bash would read in its place), with each run alone
# (fullalone()) a stand-in: it adds `start <file>` to sd/order and its file to sd/started, waits while the file sd/gate
# is locked, adds `end <file>` and prints its result. a.test passes each run; b.test fails each with no words outside
# the code (a landed commit caused it: fullcause() stubbed); c.test fails each with ECONNRESET; d.test passes its
# second run only. fulljudge runs in the background (its pid j, its output to sd/judged) between the two; then wait $j.
sidejudge() {
  mkdir -p "$T/$CASE"
  fx_in "$(printf 'sd=%q FAILS=%q\n' "$T/$CASE" "$SIDE_FAILS")"'
    cd "$R" || exit 3
    fullquiet() { :; }; flaky() { :; }; declined() { :; }; fullfix() { echo "[]"; }
    fullcause() { echo "a landed commit plausibly caused it: abc"; }
    fullalone() {
      local f k; f=$(jq -r .file <<<"$3"); k=$(($(cat "$sd/n.$f" 2>/dev/null || echo 0) + 1)); echo "$k" > "$sd/n.$f"
      echo "start $f" >> "$sd/order"; echo "$f" >> "$sd/started"
      flock -s "$sd/gate" true
      echo "end $f" >> "$sd/order"
      case $f/$k in
        a.test/*) echo passed; return ;;
        c.test/*) echo "read ECONNRESET" > "$1.test" ;;
        d.test/2) : > "$1.test"; echo passed; return ;;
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
    'for i in 1 2 3 4; do read -r -t 60 -u "$s" _ || break; done
    sort "$sd/order" > "$sd/before"; flock -u "$g"'
  [ "$RC" = 0 ] || fail "fulljudge in parallel mode failed (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(paste -sd, "$T/$CASE/before")" = 'start a.test,start b.test,start c.test,start d.test' ] \
    || fail "in parallel mode, 4 at once, the 4 failed cases did not all start their runs alone before any was let go (start and end marks then): $(paste -sd, "$T/$CASE/before") $(cat "$T/$CASE/run.out") $(cat "$T/$CASE/judged")"
  [ "$(jq -c 'map([.case, .verdict, (.runs | join(","))])' "$T/$CASE/judged")" = "$SIDE_VERDICTS" ] \
    || fail "in parallel mode the 4 failed cases did not get the verdicts serial mode gives them, in the failed list's order: $(cat "$T/$CASE/judged")"
  [ "$(git -C "$R" worktree list | grep -c '/wt\.alone/')" = 0 ] && [ ! -e "$T/$CASE/wt.alone" ] \
    || fail "the cases' worktree copies were left after the verdicts: $(git -C "$R" worktree list)"
}
# Bug it catches (#2717): serial mode must keep the old one-at-a-time runs alone: each run of a case ends before the
# next starts, each case's three before the next case's, in the failed list's order, with the same verdicts.
t_fullsideserial() {
  setup '[]'
  sidejudge 'export CONVEYOR_SUITE_MODE=serial CONVEYOR_SUITE_AT_ONCE=4' ''
  [ "$RC" = 0 ] || fail "fulljudge in serial mode failed (exit $RC): $(cat "$T/$CASE/run.out")"
  local f want=''
  for f in a b c d; do want+="start $f.test,end $f.test,start $f.test,end $f.test,start $f.test,end $f.test,"; done
  [ "$(paste -sd, "$T/$CASE/order")," = "$want" ] \
    || fail "in serial mode the 4 failed cases' runs alone did not run one after another, in order (start and end marks): $(paste -sd, "$T/$CASE/order")"
  [ "$(jq -c 'map([.case, .verdict, (.runs | join(","))])' "$T/$CASE/judged")" = "$SIDE_VERDICTS" ] \
    || fail "in serial mode the 4 failed cases did not get their verdicts: $(cat "$T/$CASE/judged")"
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
# Bug it catches: a release whose failed cases all passed when run again together has no case to run alone, yet
# fullside() still named a rerun on the record and waited up to FULL_QUIET for the machine to get quiet.
t_fullsidenoneleft() {
  setup '[]'
  mkdir -p "$T/$CASE"
  fx_in "$(printf 'sd=%q FAILS=%q\n' "$T/$CASE" "$SIDE_FAILS")"'
    cd "$R" || exit 3
    relrec() { echo "relrec $*" >> "$sd/marks"; }; fullquiet() { echo quiet >> "$sd/marks"; }
    fullalone() { echo "alone $3" >> "$sd/marks"; echo passed; }
    us=$(jq -c ".files[] | {file, case: .cases[0].name}" <<<"$FAILS")
    fullside "$sd/wt" "$(git rev-parse HEAD)" "$FAILS" "$us" "[]" 4 4 "release 1.2.3"; echo "rc=$?"'
  grep -qx 'rc=0' "$T/$CASE/run.out" || fail "fullside with no case left to run alone failed: $(cat "$T/$CASE/run.out")"
  [ ! -e "$T/$CASE/marks" ] && [ ! -e "$T/$CASE/wt.alone" ] \
    || fail "fullside, given 4 cases that all passed together (again []), waited for quiet, named a rerun or ran a case alone: $(cat "$T/$CASE/marks" 2>/dev/null)"
}

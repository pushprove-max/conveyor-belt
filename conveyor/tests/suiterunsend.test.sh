#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: the lines of the whole-suite runs, suite-runs.jsonl in the cards folder (wholerun(), lib/fulltest.sh),
# at a run's other ends: a stop by the owner (fullstop(), lib/fullstop.sh; releasestop(), lib/fulltest.sh) and a run
# whose process is gone (fullreap() and fulltest(); relgone(), lib/pick.sh) each add a stopped line (wholegone()), a
# pass cut at its time limit is stopped, and a run that reuses a pass of every file on its commit (suitereuse() 3),
# which runs no test, adds none (#3062). The cases of a run that ends are in suiteruns.test.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fulltest.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaseboard.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/suiteruns.sh" # srlines(), srcases()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/wait.sh"

# Bug (#3062 review E1): a whole-suite run stopped by the owner left no line, so the list hid a run that ran. A
# `full-test stop`, then a `release-run stop`, each while its suite runs (a suite that marks one case passed, then
# waits), adds one line of its kind with state "stopped" and the case done.
t_suiterunsstop() {
  local out bg f=$T/$CASE/cards/suite-runs.jsonl
  runsetup "$(srcases alpha); touch \"\$STUB/suite-in\"; sleep 600" # sleep: the suite runs on until the case's stop ends it
  loop full-test > /dev/null || fail "full-test did not start"
  wait_until "[ -e '$STUB/suite-in' ]" 'cat "$ST/fulltest.jsonl.log" 2>&1'
  out=$(loop full-test stop 2>&1) || fail "full-test stop failed: $out"
  [ "$(srlines '[.kind, .version, .sha, .state, .done, .mode, .atOnce]')" = "[\"full test\",null,\"$O\",\"stopped\",1,\"serial\",1]" ] \
    || fail "the stopped full test did not add its stopped line: $(cat "$f" 2>&1)"
  rm -f "$STUB/suite-in"
  ( loop release-prep 1.1.0 > "$STUB/prep.out" 2>&1 ) & bg=$!
  wait_until "[ -e '$STUB/suite-in' ]" 'cat "$STUB/prep.out" 2>&1'
  out=$(loop release-run stop 2>&1) || fail "release-run stop failed: $out"
  wait "$bg"
  [ "$(srlines | wc -l)" = 2 ] && [ "$(srlines '[.kind, .version, .sha, .state, .done, .mode, .atOnce]' | tail -n 1)" = "[\"release\",\"1.1.0\",\"$O\",\"stopped\",1,\"serial\",1]" ] \
    || fail "the stopped release-prep did not add its stopped line: $(cat "$f" 2>&1)"
}

# Bug (#3062 review E4): a run whose process was killed in its suite was recorded by the next turn (fullreap()), the
# next full-test (fulltest()) or the pick (relgone()) as ended with no result, and left no line: the list hid a run that
# ran. The suite marks one case passed, then waits while $STUB/hold is there. A full test killed (TERM to its marker's
# pid) and then reaped by the loop's fullreap(), a second one killed and then found by the next full-test, which
# passes, and a release-prep killed (KILL: no trap runs) and then found by the pick's rellimit(), add their lines in
# that order: stopped, stopped, passed, stopped.
srleft() { # <the killed run's pid> <lock file>: each process that holds the lock, those of the run's process group, and the run's log
  local d g h
  h=$(p_holders "$2" | paste -sd, -)
  g=$(pgrep -g "$1" | paste -sd, -)
  for d in "lock held by:$h" "left of the run's group:$g"; do
    echo "${d%%:*}: $([ -z "${d#*:}" ] && echo none || ps -o pid=,ppid=,pgid=,args= -p "${d#*:}" 2>&1 | paste -sd';' -)"
  done
  echo "the run's log:"; cat "$ST/fulltest.jsonl.log" 2>&1
}
t_suiterunsgone() {
  local p bg end f=$T/$CASE/cards/suite-runs.jsonl lk=$T/$CASE/cards/release/lock
  runsetup "$(srcases alpha); [ ! -e \"\$STUB/hold\" ] || { touch \"\$STUB/suite-in\"; sleep 600; }" # sleep: the suite runs on until the case kills it
  touch "$STUB/hold"
  for end in reap ask; do
    rm -f "$STUB/suite-in"
    loop full-test > /dev/null || fail "full-test ($end) did not start"
    wait_until "[ -e '$STUB/suite-in' ]" 'cat "$ST/fulltest.jsonl.log" 2>&1'
    p=$(jq -r .pid "$ST/fulltest.jsonl.running") && kill -TERM "$p" || fail "the full test's process could not be told to end"
    # Bug (#3069): under load the wait timed out (the lock still held by the run's orphaned children) and the case went
    # on to fullreap, which failed with no text. The wait's time-out fails here, naming who holds the lock and the log.
    wait_until "! kill -0 $p 2>/dev/null && flock -n '$ST/fulltest.jsonl.lock' true && [ -e '$ST/fulltest.jsonl.running' ]" 'cat "$ST/fulltest.jsonl.log" 2>&1' \
      || fail "the killed full test ($end, pid $p) left the lock held; $(srleft "$p" "$ST/fulltest.jsonl.lock")"
    # Bug (#3069): the TERM trap left no trace, so a run whose children outlived it did not show if the trap ran.
    grep -qx 'conveyor: full-test: told to end: ending [0-9 ]*' "$ST/fulltest.jsonl.log" && grep -qxF 'conveyor: full-test: told to end: its children ended' "$ST/fulltest.jsonl.log" \
      || fail "the killed full test's log ($end) does not name the children its trap ended: $(cat "$ST/fulltest.jsonl.log")"
    [ "$end" != reap ] || { fx_in fullreap; [ "$RC" = 0 ] && [ ! -e "$ST/fulltest.jsonl.running" ] || fail "fullreap ($RC) did not record the killed run: $(cat "$T/$CASE/run.out")"; }
  done
  rm -f "$STUB/hold"
  loop full-test > /dev/null || fail "the full-test after the killed one did not start"; ftended 3
  rm -f "$STUB/suite-in"; touch "$STUB/hold"
  ( loop release-prep 1.1.0 > "$STUB/prep.out" 2>&1 ) & bg=$!
  wait_until "[ -e '$STUB/suite-in' ]" 'cat "$STUB/prep.out" 2>&1'
  # Bug (reused pid): the record kept only the run's pid, so once the run ended and the host gave that pid to another
  # process, the snapshot read the run as closing (release(), pylib/snapshot/release.py). relstart() records the pid's
  # start too, which the snapshot matches.
  p=$(jq -r .pid "$RUN") && [ "$(jq -r .started "$RUN")" = "$( . "$SRC/lib/portable.sh"; p_started "$p")" ] \
    || fail "release-prep's record does not carry its process's start: $(cat "$RUN")"
  kill -KILL "$p" || fail "release-prep's process could not be killed"
  wait "$bg"
  wait_until "flock -n '$lk' true" 'cat "$STUB/prep.out" 2>&1'
  fx_in 'rellimit "[]" > /dev/null'
  jq -e '.state == "stopped"' "$RUN" > /dev/null || fail "the pick did not write the lost release run as ended: $(cat "$RUN" "$T/$CASE/run.out")"
  [ "$(srlines '[.kind, .version, .sha, .state, .done]' | paste -sd' ' -)" \
    = "[\"full test\",null,\"$O\",\"stopped\",1] [\"full test\",null,\"$O\",\"stopped\",1] [\"full test\",null,\"$O\",\"passed\",1] [\"release\",\"1.1.0\",\"$O\",\"stopped\",1]" ] \
    || fail "a killed run did not add its stopped line: $(cat "$f" 2>&1)"
}

# Bug (#3069): the run's TERM trap runs with the IFS of the line it cuts into. A TERM while the run's shell waited in
# watch()'s first `IFS=$'\t' read` (lib/session.sh; under load its jq answers late) left the children's pids one word,
# so taend() ended none: the suite's command lived on, held the lock, and fullreap() could not record the run. Here
# jq (a stand-in that runs the real one) holds that read until the run is killed: its children end and free the lock.
t_suiterunsifs() {
  local p
  runsetup "$(srcases alpha); touch \"\$STUB/suite-in\"; sleep 600" # sleep: the suite runs on until the run's trap ends it
  printf '#!/usr/bin/env bash\n%s\ncase "$*" in *%q*) [ ! -e "$STUB/jqhold" ] || ! mkdir "$STUB/jq-in" 2>/dev/null || wait_poll [ ! -e "$STUB/jqhold" ] ;; esac\nexec %q "$@"\n' \
    "$(wait_fn)" 'map(objects | select(.step == "worktree"' "$(type -P jq)" > "$STUB/jq" && chmod +x "$STUB/jq" && touch "$STUB/jqhold"
  loop full-test > /dev/null || fail "full-test did not start"
  wait_until "[ -e '$STUB/suite-in' ] && [ -d '$STUB/jq-in' ]" 'cat "$ST/fulltest.jsonl.log" 2>&1'
  p=$(jq -r .pid "$ST/fulltest.jsonl.running") && kill -TERM "$p" || fail "the full test's process could not be told to end"
  wait_until "! kill -0 $p 2>/dev/null && flock -n '$ST/fulltest.jsonl.lock' true" 'cat "$ST/fulltest.jsonl.log" 2>&1' \
    || { rm -f "$STUB/jqhold"; fail "the full test killed in watch()'s read left the lock held; $(srleft "$p" "$ST/fulltest.jsonl.lock")"; }
  rm -f "$STUB/jqhold" "$STUB/jq"
  fx_in fullreap; [ "$RC" = 0 ] && [ ! -e "$ST/fulltest.jsonl.running" ] || fail "fullreap ($RC) did not record the killed run: $(cat "$T/$CASE/run.out")"
}

# Bug (#3062 review E5): a pass of Run full test suite stopped at its time limit (exit 124, state cut) was written as
# failed, so the list named a run whose cases did not all run a failure. Its line is stopped.
t_suiterunscut() {
  local f=$T/$CASE/cards/suite-runs.jsonl
  runsetup "$(srcases alpha); exit 124" # 124: timeout's exit, as the suite's limit ends it
  loop full-test > /dev/null || fail "full-test did not start"; ftended 1
  [ "$(ftl .state)" = '"cut"' ] || fail "the run was not cut at its limit: $(cat "$ST/fulltest.jsonl" "$ST/fulltest.jsonl.log" 2>&1)"
  [ "$(srlines '[.kind, .state, .done]')" = '["full test","stopped",1]' ] || fail "the cut run's line is not stopped: $(cat "$f" 2>&1)"
}

# Bug (#3062 review E2): a run that reused a pass of every file on its very commit (suitereuse() 3) ran no test, yet
# added a passed line, showing a run that never happened. With such a pass of the commit on record, full-test and
# then release-prep each reuse it, run no test, and add no line.
t_suiterunsreuse() {
  local out f=$T/$CASE/cards/suite-runs.jsonl
  runsetup "$(srcases alpha)"
  jq -cn --arg s "$O" '{sha: $s, time: "2026-12-01T00:00:00Z", by: "full test", machine: "local", files: {"a.test.sh": "ok"}, boxed: []}' > "$ST/suites.jsonl"
  loop full-test > /dev/null || fail "full-test did not start"; ftended 1
  grep -q 'reuses the green run' "$ST/fulltest.jsonl.log" || fail "full-test did not reuse the pass: $(cat "$ST/fulltest.jsonl.log")"
  out=$(loop release-prep 1.1.0 2>&1) && grep -q 'reuses the green run' <<<"$out" || fail "release-prep did not reuse the pass: $out"
  [ ! -e "$STUB/runs" ] && [ ! -s "$f" ] || fail "a run that ran no test added a line: $(cat "$f" "$STUB/runs" 2>&1)"
}

# srgone <file> <jq object>: <file> the record of a run that died in its suite: its process gone, its suite started at
# 10:00 with one case done, and the file last written at 11:00, when the run died.
srgone() {
  local p; sh -c : & p=$!; wait "$p" # a pid whose process has ended
  mkdir -p "$(dirname "$1")" && jq -cn --arg s "$O" --argjson p "$p" '{since: "2026-12-07T09:59:00Z", sha: $s, pid: $p, ended: null,
    suiteStarted: "2026-12-07T10:00:00Z", mode: "serial", atOnce: 1, counts: {done: 1, failed: 0}} + '"$2" > "$1" \
    && touch -d '2026-12-07T11:00:00Z' "$1" || fail "the dead run's record $1 could not be written"
}

# Bug (#3062 review F1): a release-prep run again after one killed in its suite, with no pick in between, wrote its
# record over the dead run's (relstart()), so that run never got its stopped line. The retry adds the dead run's
# stopped line, of its own end (the record's last write: 11:00, 3600 s) and box (ssh), then its own passed line.
t_suiterunsretry() {
  local out f=$T/$CASE/cards/suite-runs.jsonl
  runsetup "$(srcases alpha)"
  srgone "$RUN" '{kind: "release", step: "release-prep", version: "1.1.0", state: "running", machine: {kind: "ssh", name: "box"}}'
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep run again failed: $out"
  [ "$(srlines '[.version, .state]' | paste -sd' ' -)" = '["1.1.0","stopped"] ["1.1.0","passed"]' ] \
    && [ "$(srlines '[.time, .sec, .machine]' | sed -n 1p)" = '["2026-12-07T11:00:00Z",3600,"ssh"]' ] \
    || fail "the run killed in its suite has no stopped line of its own end and box: $(cat "$f" 2>&1)"
}

# Bug (#3062 review F2, F3): a run found dead long after it died was written as ending when it was found (its sec
# counting the outage), and a release suite on a box as local (the finder's SH_KIND). A full test marker reaped by
# fullreap(), and the record of a release suite over ssh found by the pick's relgone(), each last written at 11:00, give
# lines that end at 11:00 (3600 s after their suite started), the release's on ssh.
t_suiterunsfound() {
  local f=$T/$CASE/cards/suite-runs.jsonl
  runsetup "$(srcases alpha)"; mkdir -p "$T/$CASE/cards" # the cards folder, as a loop's run has made it
  srgone "$ST/fulltest.jsonl.running" '{how: "run"}'
  fx_in fullreap; [ "$RC" = 0 ] && [ ! -e "$ST/fulltest.jsonl.running" ] || fail "fullreap ($RC) did not record the dead run: $(cat "$T/$CASE/run.out")"
  srgone "$RUN" '{kind: "release", step: "release-prep", version: "1.1.0", state: "running", machine: {kind: "ssh", name: "box"}}'
  fx_in "relgone $(jq .pid "$RUN")"; [ "$RC" = 0 ] || fail "relgone ($RC) failed: $(cat "$T/$CASE/run.out")"
  [ "$(srlines '[.kind, .state, .time, .sec, .machine]' | paste -sd' ' -)" \
    = '["full test","stopped","2026-12-07T11:00:00Z",3600,"local"] ["release","stopped","2026-12-07T11:00:00Z",3600,"ssh"]' ] \
    || fail "a run found dead is not written as ending at its record's last write, on its own machine: $(cat "$f" 2>&1)"
}

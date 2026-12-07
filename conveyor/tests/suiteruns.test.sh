#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 180
# Engine cases: the record of whole-suite runs, suite-runs.jsonl in the cards folder (wholerun(), lib/fulltest.sh):
# a release's suite (relsuite(), commands/release-prep.sh) and a run of Run full test suite (fullrun()) each add one
# line as they end, a release cut with no suite adds none, the file keeps its last 50 lines, and the snapshot's
# fullTest.runs shows them newest first (#3062).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fulltest.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaseboard.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/wait.sh"

# srlines: the lines of the cards folder's suite-runs.jsonl, each as jq -c prints it ([] fields: <jq filter>).
srlines() { jq -c "${1:-.}" "$T/$CASE/cards/suite-runs.jsonl" 2>/dev/null; }
# SRKEYS: the fields of a line, sorted, as #3062's Design names them.
# srcases <case>...: a suite's line that marks each case passed, as a runner does (cases/ok, suiteprog()'s done).
srcases() { printf 'mkdir -p "$CONVEYOR_TEST_LOG/cases/ok" && for c in %s; do touch "$CONVEYOR_TEST_LOG/cases/ok/$c"; done' "$*"; }
SRKEYS='["atOnce","done","failed","flaky","kind","machine","mode","red","sec","sha","started","state","time","version"]'

# Bug (#3062): a run of Run full test suite kept only its own record (fulltest.jsonl, its last run read), so no list of
# the whole-suite runs held it. Its end adds one line of kind "full test", version null, with every field. Bug: the
# file grew without end, or dropped the newest line; the 51st line removes the oldest, so it keeps its last 50.
t_suiterunsfull() {
  setup "[$(issue 7 2026-01-01)]"
  local A f=$T/$CASE/cards/suite-runs.jsonl
  tune '.test.full = ". \"$STUB/full-cmd\""'; srcases alpha beta > "$STUB/full-cmd"
  A=$(ftmain); loop full-test > /dev/null || fail "full-test did not start"; ftended 1
  [ "$(srlines | wc -l)" = 1 ] || fail "the full test's end did not add one line: $(cat "$f" 2>&1)"
  [ "$(srlines 'keys')" = "$SRKEYS" ] || fail "the full test's line lacks a field, or has another: $(cat "$f")"
  [ "$(srlines '[.kind, .version, .sha, .state, .done, .failed, .flaky, .mode, .atOnce, .machine, (.sec | type), (.started <= .time)]')" \
    = "[\"full test\",null,\"$A\",\"passed\",2,0,0,\"serial\",1,\"local\",\"number\",true]" ] || fail "the full test's line is wrong: $(cat "$f")"
  # Bug (#3062 review E3, E4): the Board tied the action's record to a run by its commit alone, so a later Push landed
  # that reused the pass gave its record to the earlier run. The record names its run's start, as its line does.
  [ "$(ftl '.started')" = "$(srlines '.started')" ] && [ "$(ftl '.started')" != null ] || fail "the run's record names another start: $(ftl .started) $(cat "$f")"
  # 50 lines on file: the next run's line is the 51st, and the oldest goes.
  for i in $(seq 1 50); do echo "{\"n\":$i}"; done > "$f"
  loop full-test > /dev/null || fail "the second full-test did not start"; ftended 2
  [ "$(srlines | wc -l)" = 50 ] && [ "$(srlines '.n' | sed -n 1p)" = 2 ] && [ "$(srlines '.kind' | tail -n 1)" = '"full test"' ] \
    || fail "the 51st line did not remove the oldest alone: $(head -n 2 "$f"; tail -n 1 "$f")"
}

# Bug (#3062): a release's whole-suite run kept only release/run.json, which its next run writes over, so the runs of
# 2026-12-07 could not be seen. release-prep's suite adds one line of kind "release" with its version; the release cut
# after it, which takes release-prep's pass from the commit's status and runs no suite, adds none (a line there would
# show a run that never happened). The snapshot's fullTest.runs shows the line.
t_suiterunsrelease() {
  local out f=$T/$CASE/cards/suite-runs.jsonl
  runsetup "$(srcases alpha)"
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep 1.1.0 failed: $out"
  [ "$(srlines | wc -l)" = 1 ] && [ "$(srlines 'keys')" = "$SRKEYS" ] || fail "release-prep's suite did not add one line with each field: $(cat "$f" 2>&1)"
  [ "$(srlines '[.kind, .version, .sha, .state, .done, .failed, .flaky, .mode, .atOnce, .machine]')" = "[\"release\",\"1.1.0\",\"$O\",\"passed\",1,0,0,\"serial\",1,\"local\"]" ] \
    || fail "release-prep's line is wrong: $(cat "$f")"
  out=$(loop release 1.1.0 2>&1) && grep -q 'it is not run again' <<<"$out" || fail "release 1.1.0 did not go out on release-prep's pass: $out"
  [ "$(srlines | wc -l)" = 1 ] || fail "the release cut with no suite added a line: $(cat "$f")"
  [ "$(loop snapshot --fresh | jq -c '[.fullTest.runs[] | [.kind, .version]]')" = '[["release","1.1.0"]]' ] \
    || fail "the snapshot's fullTest.runs does not show the release's run: $(loop snapshot --fresh | jq -c .fullTest)"
}

# Bug (#3062 review E1): a release's red run named its red files only in release/run.json, which `release-run skip`
# writes over, so the Board showed the run red with no file named. Its line keeps them (red: suiteprog()'s
# files.failed); a run with no file list (a stop's counts) has red [].
t_suiterunsred() {
  setup '[]'; mkdir -p "$T/$CASE/cards"
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; cd "$R" && . "$SRC/conveyor.sh" state-dir > /dev/null \
      && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names || exit 1
    wholerun release 1.2.0 abc failed 2026-12-07T10:00:00Z '{"done":9,"failed":2,"files":{"failed":["a.test.sh","b.test.sh"]}}' '[]' serial 1 \
      && wholerun "full test" "" abd stopped 2026-12-07T11:00:00Z '{"done":1}' '[]' serial 1 ) > "$T/$CASE/run.out" 2>&1
  [ "$(srlines '.red' | paste -sd' ')" = '["a.test.sh","b.test.sh"] []' ] \
    || fail "the lines do not keep the red files: $(srlines . 2>&1) $(tail -c 300 "$T/$CASE/run.out")"
}

# Bug (#3062 follow-up F4): t_suiterunsred feeds wholerun() its files itself, so it held when relsuite()
# (commands/release-prep.sh) stopped passing the red run's files.failed. A release-prep whose suite fails two files
# adds a line whose red names them.
t_suiterunsrelred() {
  local out f=$T/$CASE/cards/suite-runs.jsonl
  runsetup "$(srcases alpha); printf '%s\n' '-- FAIL a.test.sh' '-- FAIL b.test.sh'; exit 1"
  out=$(loop release-prep 1.1.0 2>&1) && fail "release-prep 1.1.0 passed on a red suite: $out"
  [ "$(srlines '[.kind, .state, .red]')" = '["release","failed",["a.test.sh","b.test.sh"]]' ] \
    || fail "release-prep's red line does not name its red files: $(cat "$f" 2>&1) $(tail -c 400 <<<"$out")"
}

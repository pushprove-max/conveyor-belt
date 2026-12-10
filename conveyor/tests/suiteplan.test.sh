#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: a suite plan's start (tastart(), lib/testaction.sh; spcommit() and spfacts(), lib/suiteplan.sh), the
# facts of the suite and the copy of main its session reads.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug: suiteaudit.py scanned main's checkout as it is at the start, while tastart() gave the session a copy of the
# commit kept at the queue's time: a test file landed while the plan waited, or an edit in main's checkout not
# committed, was in the facts but not in the session's copy. tastart() now moves the commit to main's at the start
# (spcommit()) and has the audit scan the session's own copy (spfacts()).
# Bug it catches too: the audit took the test files and their cases from the snapshot, which reads main's checkout, so
# the facts the session got still did not match its copy. The plan was queued before b.test.sh (two cases) and
# c.test.sh landed; main's checkout then holds an edit of b.test.sh with one case and c.test.sh removed, neither
# committed. The real audit runs: its facts must give b.test.sh two cases and list c.test.sh, as the copy at main's new
# commit has them (a copy of the commit of the queue's time has neither file). main's checkout also holds d.test.sh,
# added and not committed: the copy has no d.test.sh, so the snapshot's d.test.sh must not be in the facts, as a row
# or as a file gone (sources.gone 0). tarun() is a stand-in that only marks the record running, so no session starts.
t_spfactscommit() {
  local old id=0000000000f1
  setup '[]'
  old=$(git -C "$R" rev-parse HEAD) || fail "main's commit"
  printf '%s\n' 't_one() {' ':' '}' 't_two() {' ':' '}' > "$R/b.test.sh" && printf '%s\n' 't_c() {' ':' '}' > "$R/c.test.sh" \
    && git -C "$R" add b.test.sh c.test.sh && git -C "$R" commit -qm 'test: two new test files' \
    && printf '%s\n' 't_one() {' ':' '}' > "$R/b.test.sh" && git -C "$R" rm -q c.test.sh \
    && printf '%s\n' 't_d() {' ':' '}' > "$R/d.test.sh" && git -C "$R" add d.test.sh \
    || fail "the commit that lands after the queue, or the changes after it"
  mkdir -p "$ST/testactions" && echo '{"time": "2026-11-01T00:00:00Z", "files": {"b.test.sh": {"sec": 2, "cpu": 1}}}' > "$ST/suiteruns.jsonl" \
    || fail "the suite run of b.test.sh"
  # lib/suiteplan.sh is sourced by commands/testaction.sh alone, so the case sources it as that command does.
  fx_in ". \"\$CODE/lib/suiteplan.sh\" || exit 1
    tarun() { taput \"\$TESTACTS/$id.json\" \"\$1\"; }
    jq -cn --arg h '$old' '{id: \"$id\", action: \"suite-plan\", commit: \$h, target: null, state: \"queued\", cli: \"claude\"}' > \"\$TESTACTS/$id.json\" \
      && exec {TALOCK}>>\"\$TESTACTS/queue.lock\" && tastart $id; wait; tadrop \"\$CARDS/testactions/$id\"
    jq -c '[(.slowest[] | select(.file == \"b.test.sh\") | .cases), any(.target.untimed[]; . == \"c.test.sh\"),
      any(.target.untimed[]; . == \"d.test.sh\"), .sources.gone]' \"\$TESTACTS/$id.facts\" || jq -r .reason \"\$TESTACTS/$id.json\""
  [ "$(cat "$T/$CASE/run.out")" = '[2,true,false,0]' ] \
    || fail "the facts of the plan queued at $old did not give b.test.sh two cases, list c.test.sh and leave main's d.test.sh out, as main's new commit has them (want [2,true,false,0]: its cases, c.test.sh listed, d.test.sh not listed, no file gone; got, or the record's reason): $(cat "$T/$CASE/run.out")"
}

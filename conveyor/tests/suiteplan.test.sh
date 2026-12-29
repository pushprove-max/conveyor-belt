#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: a suite plan's start (tastart(), lib/testaction.sh; spcommit() and spfacts(), lib/suiteplan.sh), the
# facts of the suite and the copy of main its session reads.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh"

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

spseed() { # <id> <card body>
  mkdir -p "$ST/testactions"
  jq -cn --arg id "$1" --arg b "$2" \
    '{id: $id, action: "suite-plan", state: "done", cards: [{n: 1, wave: 1, depends: [], title: "Plan card", body: $b}]}' \
    > "$ST/testactions/$1.json" || fail "seed suite-plan record $1"
}

# Bug it catches (#4518): suite-plan file accepted Done-when items that ask a sandboxed build session to measure CPU
# or time figures, bound whole-suite completion time, or write a note on an issue (this/the or numbered, both with
# rules.testissues=false for no-issue #0 cards and with rules.testissues=true for GitHub issues, plus --edit), so cards
# blocked on every retry.
t_spdwrefuse() {
  local out rc item='record the CPU seconds before and after in this issue'
  local tonly='measure wall time before and after the change'
  local ionly='post the result in this issue'
  local bound='The whole suite finishes within 5 minutes.'
  local bound2='The full suite completes in <= 5 min.'
  local numissue='Post the result on issue #4518.'
  local numissue2='Comment on issue 4518 with the result.'
  local numissue3='Update issue #0.'
  tasetup
  spseed 0000000000a1 $'## Cause\nSlow\n\n## Done when\n- '"$item"
  spseed 0000000000a2 $'## Cause\nSlow\n\n## Done when\n- '"$tonly"
  spseed 0000000000a3 $'## Cause\nSlow\n\n## Done when\n- '"$ionly"
  spseed 0000000000a4 $'## Cause\nSlow\n\n## Done when\n- The helper skips duplicate work.'
  spseed 0000000000a5 $'## Cause\nSlow\n\n## Done when\n- '"$bound"
  spseed 0000000000a6 $'## Cause\nSlow\n\n## Done when\n- '"$bound2"
  spseed 0000000000a7 $'## Cause\nSlow\n\n## Done when\n- '"$numissue"
  spseed 0000000000a8 $'## Cause\nSlow\n\n## Done when\n- '"$numissue2"
  spseed 0000000000a9 $'## Cause\nSlow\n\n## Done when\n- '"$numissue3"
  # No-issue card path (rules.testissues=false), matching the #0 cards that blocked.
  loop control rules testissues=off > /dev/null || fail "control rules testissues=off"
  out=$(loop suite-plan file 0000000000a1 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"$item"* && $out == *"; nothing filed" ]] \
    || fail "rules.testissues=false did not refuse '$item' naming it (rc=$rc): $out"
  out=$(loop suite-plan file 0000000000a2 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"$tonly"* && $out == *"; nothing filed" ]] \
    || fail "time-only item was not refused naming it (rc=$rc): $out"
  out=$(loop suite-plan file 0000000000a3 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"$ionly"* && $out == *"; nothing filed" ]] \
    || fail "issue-note-only item was not refused naming it (rc=$rc): $out"
  out=$(loop suite-plan file 0000000000a5 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"$bound"* && $out == *"; nothing filed" ]] \
    || fail "whole-suite bound '$bound' was not refused naming it (rc=$rc): $out"
  out=$(loop suite-plan file 0000000000a6 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"$bound2"* && $out == *"; nothing filed" ]] \
    || fail "whole-suite bound '$bound2' was not refused naming it (rc=$rc): $out"
  out=$(loop suite-plan file 0000000000a7 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"$numissue"* && $out == *"; nothing filed" ]] \
    || fail "numbered-issue request '$numissue' was not refused naming it (rc=$rc): $out"
  out=$(loop suite-plan file 0000000000a8 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"$numissue2"* && $out == *"; nothing filed" ]] \
    || fail "numbered-issue request '$numissue2' was not refused naming it (rc=$rc): $out"
  out=$(loop suite-plan file 0000000000a9 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"$numissue3"* && $out == *"; nothing filed" ]] \
    || fail "numbered-issue request '$numissue3' was not refused naming it (rc=$rc): $out"
  out=$(loop suite-plan file 0000000000a4 --edit 1 "Plan card" $'## Cause\nSlow\n\n## Done when\n- '"$item" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"$item"* && $out == *"; nothing filed" ]] \
    || fail "--edit with '$item' was not refused naming it (rc=$rc): $out"
  out=$(loop suite-plan file 0000000000a4 --edit 1 "Plan card" $'## Cause\nSlow\n\n## Done when\n- '"$bound" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"$bound"* && $out == *"; nothing filed" ]] \
    || fail "--edit with '$bound' was not refused naming it (rc=$rc): $out"
  out=$(loop suite-plan file 0000000000a4 --edit 1 "Plan card" $'## Cause\nSlow\n\n## Done when\n- '"$numissue" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"$numissue"* && $out == *"; nothing filed" ]] \
    || fail "--edit with '$numissue' was not refused naming it (rc=$rc): $out"
  [ ! -s "$STUB/filed" ] && [ ! -s "$(nicards)" ] \
    || fail "refused suite-plan file filed an issue or queued a card"
  # GitHub issue path (rules.testissues=true).
  loop control rules testissues=on > /dev/null || fail "control rules testissues=on"
  out=$(loop suite-plan file 0000000000a1 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"$item"* && $out == *"; nothing filed" ]] \
    || fail "rules.testissues=true did not refuse '$item' naming it (rc=$rc): $out"
  [ ! -s "$STUB/filed" ] || fail "refused rules.testissues=true plan filed a GitHub issue"
}

# Bug it catches (#4518): overly broad proof checks in suite-plan file would block valid cards whose Done-when items
# are about the change and its tests, including near-miss words like "one time", "30 seconds", "issue number", "Faster",
# or tests checking that a report displays CPU seconds from a fixture.
t_spdwallow() {
  local out
  tasetup
  spseed 0000000000b1 $'## Cause\nSlow\n\n## Done when\n- A test runs 3 files and starts the worker one time.\n- The test timeout is 30 seconds.\n- The suite timeout is 5 minutes.\n- A retry records the issue number in the log file.\n- The test reports an error when timeout exceeds 5 seconds.\n- A test checks that the report displays CPU seconds from a fixture.\n- A test checks that the drawer renders recorded CPU figures saved from a fixture.\n- Faster'
  out=$(loop suite-plan file 0000000000b1 2>&1) \
    || fail "valid suite-plan card was refused: $out"
  [ -s "$STUB/filed" ] && jq -e '.filed["1"]' "$ST/testactions/0000000000b1.json" > /dev/null \
    || fail "valid suite-plan card was not filed and recorded: $out"
}

# Bug it catches (#4518): SPASK omitted what a sandboxed build session can prove, so the planner kept writing
# Done-when items requiring whole-suite runs, time or CPU measurements, or writes to an issue.
t_sppromptproof() {
  local id=0000000000c1 out
  setup '[]'
  mkdir -p "$ST/testactions"
  fx_in ". \"\$CODE/lib/suiteplan.sh\" || exit 1
    r='{\"id\": \"$id\", \"action\": \"suite-plan\", \"target\": null}'
    exec {TALOCK}>>\"\$TESTACTS/queue.lock\"
    spfacts $id \"\$MAIN\" || { jq -r .reason \"\$TESTACTS/$id.json\" 2>/dev/null; exit 1; }
    printf '%s\n' \"\$p\""
  [ "$RC" = 0 ] || fail "spfacts failed ($RC): $(cat "$T/$CASE/run.out")"
  out=$(cat "$T/$CASE/run.out")
  [[ $out == *"provable from the change itself"* && $out == *"tests that the engine runs after the build"* \
    && $out == *"run the whole suite"* && $out == *"measure time or CPU"* && $out == *"write to an issue"* \
    && $out == *"SAVES"* ]] \
    || fail "suite-plan prompt lacks the build-session proof rule: $out"
}

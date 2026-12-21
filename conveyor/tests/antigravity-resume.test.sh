#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases: an agy session resumes the card's last agy conversation (agy --conversation <id>, agyrun()): a review
# fix or a test fix while its cache is warm (<worktree>.claudelast, claudelast() and fixresume(), lib/claudelast.sh),
# and a build cut off by a stall or the model API (resumeid(), RESUMEBRIEF); a resumed try that gives no result, or a
# zero-turn error without an API error (which apitries() retries), runs once more fresh (fixlost()).
# Split from antigravity-opt.test.sh so that file stays under the 600-line case file limit.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/agy.sh"

# Bugs: an agy build left no <worktree>.claudelast, or one with the result's sum of the session (500000), the context
# of its first step that reports a usage (9000) or of its last step, which reports none, and not the context of its last
# step that reports a usage (60000, in either token split), so a fix on the same model started cold; the fix was not
# run with --conversation <the build's id> on the fix brief, or its line had no resumedFix; or .agyids kept the id twice.
t_agywarmfix() {
  agywarm; fx_in 'session1 "$FXWT" brief build > /dev/null || exit 4; cp "$FXWT.claudelast" "$STUB/last"; session1 "$FXWT" "the fix brief" fix fix > "$T/$CASE/fix" || exit 6; jq -c "[.id, .ctx, .step]" "$FXWT.claudelast"; cat "$FXWT.agyids"'
  jq -e '.id == "cv-1" and .agent == "antigravity" and .ctx == 60000 and .model == "gem-1" and .account == "" and .step == "build" and (.end | type) == "number"' "$STUB/last" >/dev/null \
    || fail "the agy build's <worktree>.claudelast (steps of 9000 in, then 60000 in, 59000 of them cache reads, then none) does not name its conversation, agent, model and last context: $(cat "$STUB/last" 2>&1) $(cat "$T/$CASE/run.out")"
  [[ $(sed -n 2p "$STUB/calls") == *' --conversation cv-1' ]] && [ "$(jq -r .message.content "$STUB/brief2")" = 'the fix brief' ] && [ "$(jq -c '[.resumedFix, .resumeLost]' "$T/$CASE/fix")" = '[true,null]' ] \
    || fail "the agy fix did not resume cv-1 on the fix brief, its line resumedFix true: $(cat "$STUB/calls") / $(cat "$STUB/brief2") / $(cat "$T/$CASE/fix")"
  [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' '["cv-1",60000,"fix"]' cv-1)" ] || fail "after the fix (steps of 9000 in, then 1000 in and 59000 cache reads apart, then none), the record is not cv-1 of context 60000, or .agyids not cv-1 once: $(cat "$T/$CASE/run.out")"
}

# Bug: an agy fix whose --conversation agy no longer finds (an error result of no turns, exit 1) failed the step or ran
# fresh more than once, or its line did not say resumeLost.
t_agywarmfixlost() {
  agywarm; echo "echo '{\"event\":\"result\",\"result\":{\"status\":\"ERROR\",\"error\":\"conversation cv-1 not found\"}}'; exit 1" > "$STUB/agy-2"
  fx_in 'session1 "$FXWT" brief build > /dev/null || exit 4; session1 "$FXWT" "the fix brief" fix fix > "$T/$CASE/fix" || exit 6; jq -c "[.id, .step]" "$FXWT.claudelast"'
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/calls")" = 3 ] && [[ $(sed -n 2p "$STUB/calls") == *'--conversation cv-1'* ]] && [[ $(sed -n 3p "$STUB/calls") != *--conversation* ]] \
    && [ "$(jq -c '[.resumeLost, .resumedFix]' "$T/$CASE/fix")" = '[true,null]' ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = '["cv-3","fix"]' ] \
    || fail "an agy fix whose resumed conversation ended on an error of no turns: not run once more fresh, resumeLost, the record the fresh cv-3 (exit $RC): $(cat "$STUB/calls") / $(cat "$T/$CASE/fix" 2>&1) / $(cat "$T/$CASE/run.out")"
}

# Bugs: an agy build the model API refused (a 429) after a step of the model ran its retry from nothing, not with
# --conversation and the resume brief; or a resumed retry that gave no result failed the build, or did not run fresh.
# session() runs its tries through apitries(), as the build step does.
t_agyapiresume() {
  agywarm; echo 'exit 1' > "$STUB/agy-2"
  printf '%s\n' "echo '{\"event\":\"step_update\",\"step_update\":{\"state\":\"DONE\",\"step_type\":\"tool\",\"tool_name\":\"list_dir\"}}'" \
    "echo '{\"event\":\"result\",\"result\":{\"status\":\"ERROR\",\"error\":{\"code\":429,\"message\":\"Resource has been exhausted\"}}}'; exit 1" > "$STUB/agy-1"
  fx_in 'session "$FXWT" "Build the issue."'
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/calls")" = 3 ] && [[ $(sed -n 2p "$STUB/calls") == *'--conversation cv-1'* ]] && [[ $(sed -n 3p "$STUB/calls") != *--conversation* ]] \
    && [[ $(jq -r .message.content "$STUB/brief2") == 'Your session was cut off'* ]] && [ "$(tail -n 1 "$T/$CASE/run.out" | jq -c '[.resumed, .resumeLost]')" = '[1,true]' ] \
    || fail "an agy build refused with a 429 after a step: not resumed with --conversation cv-1 and the resume brief, then run fresh when that gave no result (exit $RC): $(cat "$STUB/calls") / $(head -c 200 "$STUB/brief2") / $(tail -n 3 "$T/$CASE/run.out")"
}

# Bugs: an agy fix resumed a record of another agent, model, age or context, an id not of OCIDRE's form or a file of two
# records; fixlost() took an agy try that answered (a SUCCESS, an error after turns), was refused by the API (a 429) or
# resumed nothing for a lost conversation; resumeid() resumed a build cut off before a step of the model; or an output
# with no step usage left a stale record.
t_agyresumeodd() {
  setup "[$(issue 7 2026-01-01)]"
  fx_in 'w=$T/$CASE/w ok="{\"id\":\"cv-1\",\"agent\":\"antigravity\",\"end\":$EPOCHSECONDS,\"ctx\":60000,\"model\":\"gem-1\",\"account\":\"\",\"step\":\"build\"}" e="{\"event\":\"result\",\"result\":{\"status\":"
    r() { printf "%s\n" "$2" > "$w.claudelast"; printf "%s=[%s]\n" "$1" "$(fixresume "$w" "${3:-gem-1}" "" antigravity)"; }
    r ok "$ok"; r old "$(jq -c ".end -= 300" <<<"$ok")"; r big "$(jq -c ".ctx = 130000" <<<"$ok")"; r model "$ok" gem-2; r badid "$(jq -c ".id = \"cv 1\"" <<<"$ok")"
    r codex "$(jq -c ".agent = \"codex\"" <<<"$ok")"; r two "$ok$ok"; r empty ""; rm -f "$w.claudelast"; printf "missing=[%s]\n" "$(fixresume "$w" gem-1 "" antigravity)"
    l() { printf "%s\n" "$2" > "$w.out"; if fixlost "$w" "${3-1}" 1 antigravity 2>/dev/null; then echo "$1=lost"; else echo "$1=found"; fi; }
    l none "{\"event\":\"init\",\"conversation_id\":\"cv-1\"}"; l noturns "$e\"ERROR\",\"error\":\"not found\"}}"; l turns "$e\"ERROR\",\"num_turns\":2}}"; l success "$e\"SUCCESS\"}}"
    l api "$e\"ERROR\",\"error\":{\"code\":429,\"message\":\"Resource has been exhausted\"}}}"; l fresh "" ""
    echo "{\"event\":\"init\",\"conversation_id\":\"cv-1\"}" > "$w.out"; resumeid "$w.out" antigravity || echo noanswer=none
    printf "%s\n" "$ok" > "$w.claudelast"; claudelast "$w" antigravity gem-1 "" fix; [ -e "$w.claudelast" ] || echo nousage=gone'
  [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' 'ok=[cv-1]' 'old=[]' 'big=[]' 'model=[]' 'badid=[]' 'codex=[]' 'two=[]' 'empty=[]' 'missing=[]' none=lost noturns=lost turns=found success=found api=found fresh=found noanswer=none nousage=gone)" ] \
    || fail "fixresume(), fixlost(), resumeid() or claudelast() on odd agy records and outputs: $(cat "$T/$CASE/run.out")"
}

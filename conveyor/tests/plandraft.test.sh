#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: draft saving and fence parsing (fenceblocks(), jq/plandecision.jq; plandraftsave(), lib/plandraft.sh)
# and Antigravity planner answer extraction (AGYPLAN, lib/agy.sh; planfinish(), lib/planrun.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/planfile.sh"

# Shared setup for one draft plan p1 with D-01 chosen, mockup ui stored, and issues JSON in $T/$CASE/issues.json.
pd_setup() {
  setup '[]'
  pf_bodies
  jq -nc --arg b1 "$PFB1" --arg b2 "$PFB2" --arg b3 "$PFB3" \
    '[{title: "Plan stepper", body: $b1}, {title: "Plan batch store", body: $b2}, {title: "Start button", body: $b3}]' \
    > "$T/$CASE/issues.json" || fail "issues JSON could not be written"
}

# Issue 3901. Bug it catches: fenceblocks() matched only three backticks, no space, and lowercase tags, so
# plandraftsave() failed with "the answer has no plan block" on plans wrapped in four backticks (containing nested
# triple-backtick code blocks), tilde fences, spaced tags, or mixed-case tags.
t_plandraftfences() {
  local plan issues
  pd_setup
  plan="$(<"$T/$CASE/plan.md")"$'\n\n```bash\necho nested\n```'
  issues=$(<"$T/$CASE/issues.json")
  # Four-backtick plan with nested triple-backtick code fence + backtick issues.
  printf '````plan\n%s\n````\n\n```issues\n%s\n```\n' "$plan" "$issues" > "$T/$CASE/a_four"
  # Tilde fences for both blocks.
  printf '~~~plan\n%s\n~~~\n\n~~~issues\n%s\n~~~\n' "$(<"$T/$CASE/plan.md")" "$issues" > "$T/$CASE/a_tilde"
  # Spaced and mixed-case openers.
  printf '``` plan\n%s\n```\n\n```issues\n%s\n```\n' "$(<"$T/$CASE/plan.md")" "$issues" > "$T/$CASE/a_space"
  printf '```Plan\n%s\n```\n\n```Issues\n%s\n```\n' "$(<"$T/$CASE/plan.md")" "$issues" > "$T/$CASE/a_case"
  # Non-matching tag with extra letters must still be refused.
  printf '```planner\n%s\n```\n\n```issues\n%s\n```\n' "$(<"$T/$CASE/plan.md")" "$issues" > "$T/$CASE/a_badtag"
  # Unclosed four-backtick plan fence must still be refused.
  printf '````plan\n%s\n```\nnot closed\n' "$(<"$T/$CASE/plan.md")" > "$T/$CASE/a_unclosed"
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/issueform.sh" && . "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" && . "$HERE/commands/plan-file.sh" || exit 1
    kd=$T/$CASE
    mkdir -p "$PLANS/p1/artifacts/decision" "$PLANS/p1/artifacts/mockup" && : > "$PLANS/p1/messages.jsonl" || exit 1
    cp "$kd/ui.html" "$PLANS/p1/artifacts/mockup/ui" || exit 1
    jq -cn "{id: \"D-01\", title: \"Store\", options: [{id: \"A\", name: \"a\"}, {id: \"B\", name: \"b\"}], chosen: \"A\"}" > "$PLANS/p1/artifacts/decision/d1" || exit 1
    of=$(plandraftof p1) || exit 1
    jq -cn --arg of "$of" "{id: \"p1\", planRev: 1, cli: \"claude\", model: \"claude-sonnet-5-5\", effort: \"high\", planusd: 5, state: \"running\", run: 1, draftRun: 1, draftFrom: {of: \$of, mockup: \"ui\"}, created: \"2026-01-01T00:00:00Z\"}" > "$PLANS/p1/plan.json" || exit 1
    for name in a_four a_tilde a_space a_case; do
      rm -f "$PLANS/p1/artifacts/decision/plan" "$PLANS/p1/artifacts/decision/batch"
      why=$(plandraftsave p1 1 "$(<"$kd/$name")" 0.1); rc=$?
      echo "$name=$rc${why:+:$why}"
      [ "$name" != a_four ] || grep -qxF "echo nested" "$PLANS/p1/artifacts/decision/plan" || echo "missing-nested"
    done
    for name in a_badtag a_unclosed; do
      why=$(plandraftsave p1 1 "$(<"$kd/$name")" 0.1); rc=$?
      echo "$name=$rc:$why"
    done'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 'a_four=0
a_tilde=0
a_space=0
a_case=0
a_badtag=3:the answer has no plan block
a_unclosed=3:its plan block has no closing line of three backticks' ] \
    || fail "plandraftsave fence parsing did not match expected results (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Issue 3901. Bug it catches: planfinish() read antigravity runs with TATEXT (result.response only), dropping plan and
# issues blocks emitted in earlier step_update agent_response text_delta chunks when result.response was empty or a
# short wrap-up, and risking duplication if both were concatenated naively.
t_planfinishagy() {
  local pblock iblock
  pd_setup
  pblock=$'```plan\n'"$(<"$T/$CASE/plan.md")"$'\n```'
  iblock=$'```issues\n'"$(<"$T/$CASE/issues.json")"$'\n```'
  # 1: empty result.response; blocks only in agent_response text_delta.
  { jq -cn --arg d "$pblock"$'\n' '{event:"step_update",step_update:{step_index:1,step_type:"agent_response",text_delta:$d}}'
    jq -cn --arg d "$iblock" '{event:"step_update",step_update:{step_index:1,step_type:"agent_response",text_delta:$d}}'
    jq -cn '{event:"result",result:{response:""}}'
  } > "$T/$CASE/o1"
  # 2: plan and issues in distinct earlier step_index responses with no trailing newline, short wrap-up in result.response.
  { jq -cn --arg d "$pblock" '{event:"step_update",step_update:{step_index:1,step_type:"agent_response",text_delta:$d}}'
    jq -cn --arg d "$iblock" '{event:"step_update",step_update:{step_index:2,step_type:"agent_response",text_delta:$d}}'
    jq -cn '{event:"step_update",step_update:{step_index:3,step_type:"agent_response",text_delta:"Done."}}'
    jq -cn '{event:"result",result:{response:"Done."}}'
  } > "$T/$CASE/o2"
  # 3: result.response equals the streamed text; must not duplicate blocks (2 plan blocks would fail plandraftsave()).
  { jq -cn --arg d "$pblock"$'\n'"$iblock" '{event:"step_update",step_update:{step_index:1,step_type:"agent_response",text_delta:$d}}'
    jq -cn --arg r "$pblock"$'\n'"$iblock"$'\n' '{event:"result",result:{response:$r}}'
  } > "$T/$CASE/o3"
  # 4: short preamble in agent_response; full answer in result.response.
  { jq -cn '{event:"step_update",step_update:{step_index:1,step_type:"agent_response",text_delta:"Checking files."}}'
    jq -cn --arg r "$pblock"$'\n'"$iblock" '{event:"result",result:{response:$r}}'
  } > "$T/$CASE/o4"
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/issueform.sh" && . "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" && . "$HERE/commands/plan-file.sh" || exit 1
    kd=$T/$CASE
    for i in 1 2 3 4; do
      p=p$i
      mkdir -p "$PLANS/$p/artifacts/decision" "$PLANS/$p/artifacts/mockup" "$PLANS/$p/runs" && : > "$PLANS/$p/messages.jsonl" || exit 1
      cp "$kd/ui.html" "$PLANS/$p/artifacts/mockup/ui" && cp "$kd/o$i" "$PLANS/$p/runs/1.out" || exit 1
      jq -cn "{id: \"D-01\", title: \"Store\", options: [{id: \"A\", name: \"a\"}, {id: \"B\", name: \"b\"}], chosen: \"A\"}" > "$PLANS/$p/artifacts/decision/d1" || exit 1
      of=$(plandraftof "$p") || exit 1
      jq -cn --arg p "$p" --arg of "$of" "{id: \$p, planRev: 1, cli: \"antigravity\", model: \"gemini-4-neon\", effort: \"high\", planusd: 5, state: \"running\", run: 1, draftRun: 1, draftFrom: {of: \$of, mockup: \"ui\"}, created: \"2026-01-01T00:00:00Z\"}" > "$PLANS/$p/plan.json" || exit 1
      planfinish "$p" 1 done "" || exit 2
      st=$(jq -r ".state + \":\" + (.reason // \"\")" "$PLANS/$p/plan.json")
      n=$(jq -r ".issues | length" "$PLANS/$p/artifacts/decision/batch" 2>/dev/null || echo 0)
      c=$(grep -cF "\`\`\`plan" "$PLANS/$p/messages.jsonl" || echo 0)
      echo "$p=$st:issues=$n:planfence=$c"
    done
    # Verify case 2 did not duplicate Done.
    jq -r "select(.role == \"assistant\") | .text" "$PLANS/p2/messages.jsonl" | grep -c "^Done\.$" | sed "s/^/p2done=/"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 'p1=done::issues=3:planfence=1
p2=done::issues=3:planfence=1
p3=done::issues=3:planfence=1
p4=done::issues=3:planfence=1
p2done=1' ] \
    || fail "planfinish on antigravity did not recover/deduplicate draft blocks (exit $RC): $(cat "$T/$CASE/run.out")"
}

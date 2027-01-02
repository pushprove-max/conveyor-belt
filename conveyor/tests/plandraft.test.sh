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
. "$(dirname "${BASH_SOURCE[0]}")/helpers/plan.sh"

# Filing could count a guess as work or let an issue drop an explicit exclusion.
t_planscope() {
  local dir=$T/$CASE prompt scope=$'## Out of scope\n- Email a receipt.'
  setup '[]'
  pf_vars
  # shellcheck disable=SC2016 # expanded inside fx_in
  fx_in '. "$HERE/lib/planrun.sh" && printf "%s" "$PLANASK" > "$T/$CASE/ask" && plandraftmsg > "$T/$CASE/draft"'
  [ "$RC" = 0 ] || fail "could not build draft instructions: $(cat "$dir/run.out")"
  for prompt in "$dir/ask" "$dir/draft"; do
    [[ $(<"$prompt") == *'3 to 5 plain-English sentences about the problem, who it affects and what changes'*'Leave out file names, paths, function signatures, code and code fences'* ]] ||
      fail "$prompt omitted the plain opening"
    [[ $(<"$prompt") == *'Assumed: <reading>: <why>'*'never a bullet'*'decision'*'blocks for product choices'*'## Out of scope'*'- <exclusion>'*'Omit the section when empty'* ]] ||
      fail "$prompt lost plain guesses, product decisions or optional exclusions"
  done
  printf '%s\n' 'A batch can disappear. Owners lose their work. Save the batch.' \
    'Assumed: one batch per plan: the brief names one.' '## Work' '- Store the plan batch.' "$scope" > "$dir/plan.md"
  loop planissues "$dir/plan.md" --check Store "$PFB2"$'\n\n'"$scope" || fail "filing counted prose or a guess as work"
  ! loop planissues "$dir/plan.md" --check Store "$PFB2" > "$dir/out" 2>&1 &&
    grep -qF 'plan line 6: Email a receipt.' "$dir/out" || fail "missing exclusion went unnamed: $(cat "$dir/out")"
}

# Old filing failures lost the whole answer. Replay only that turn, without spending again or replacing later work.
pl_failed_draft() {
  reason='the draft fails a check of its filing: missing plan item'
  pf_generated
  pl_stubs
  d=$ST/plans/$PFID
  r=$d/plan.json
  jq --arg why "$reason" '.state="failed" | .reason=$why | .run=2 | .draftRun=2
    | .draftFrom={of:.draftOf, mockup:"ui"} | del(.draftOf)' "$r" > "$r.new" && mv "$r.new" "$r" || fail "record failed turn"
  pl_draft "$(jq -c '.issues | .[1].body |= sub("Store the plan batch."; "Save it.")' "$T/$CASE/batch.json")"
  jq -cn --rawfile a "$STUB/pl-answer" --arg why "$reason" '
    {run:1,kind:"text",text:"```plan\nold\n```\n"}, {run:2,kind:"text",text:$a},
    {run:2,kind:"end",time:"2020-01-01T00:00:00Z",state:"failed",reason:$why,usd:2.45}' > "$d/events.jsonl" || fail "write failed turn"
}

# A failed re-draft leaves older files behind. Only a later save must block replay of the CLI output.
t_planrecoverout() {
  local d r file reason
  pl_failed_draft
  mkdir -p "$d/runs" && jq -Rsc '{type:"item.completed",item:{type:"agent_message",text:.}}' "$STUB/pl-answer" > "$d/runs/2.out" ||
    fail "write Codex output"
  # Only the output file holds the answer, so reading events alone cannot pass.
  jq -c 'select(.kind == "end")' "$d/events.jsonl" > "$d/end" && mv "$d/end" "$d/events.jsonl" || fail "keep end event"
  touch -t 200001010000 "$d/artifacts/decision/batch" || fail "age batch"
  for file in plan batch; do
    touch -t 202101010000 "$d/artifacts/decision/$file" || fail "record later $file"
    loop plan list | jq -e '.[0] | .recoveryError and (.recoverable | not)' >/dev/null || fail "offered recovery over newer $file"
    loop plan recover "$PFID" && fail "recovery replaced $file"
    touch -t 200001010000 "$d/artifacts/decision/$file" || fail "age $file"
  done
  pl_check_recovery
}

# The event stream can still recover a lost draft when the CLI output is gone.
t_planrecover() {
  local d r state reason
  pl_failed_draft
  rm "$d"/artifacts/decision/{plan,batch} || fail "remove previous draft"
  for state in 'stopped by plan stop' "the run reached the plan's cap" 'exit 1: interrupted'; do
    jq --arg w "$state" '.reason=$w | .state=(if ($w | startswith("exit")) then "failed" else "stopped" end)' "$r" > "$r.new" &&
      mv "$r.new" "$r" || fail "record interruption"
    loop plan recover "$PFID" && fail "recovered after $state"
  done
  jq --arg w "$reason" '.reason=$w | .state="failed"' "$r" > "$r.new" && mv "$r.new" "$r" || fail "restore failed turn"
  pl_check_recovery
}

pl_check_recovery() {
  loop plan list | jq -e '.[0].recoverable' >/dev/null || fail "Board cannot recover a readable draft"
  loop plan recover "$PFID" --rev "$(jq .planRev "$r")" || fail "cannot recover old answer"
  jq -e '.run == 2 and .state == "done" and .reason == null and .draftOf == .draftFrom.of and
    any(.draftPoints[]; .kind == "planItem" and .line == 7)' "$r" >/dev/null &&
    loop plan read-draft "$PFID" | jq -e '(.markdown | contains("Store the plan batch.")) and (.issues[1].body | contains("Save it."))' >/dev/null &&
    jq -se 'last | .run == 2 and .usd == 2.45' "$d/messages.jsonl" >/dev/null &&
    [ ! -s "$STUB/pl-args" ] || fail "recovery lost the draft, its points or cost, or started a model"
}

# A repair must neither expose an unrelated issue nor accept its replacement.
t_planrepair() {
  local d before broken request rev
  pf_generated
  pl_stubs
  d=$ST/plans/$PFID
  before=$(loop plan read-draft "$PFID") || fail "read draft"
  broken=$(jq -c '{markdown,issues} | .issues[1].body |= sub("Benefit:";"Gain:")' <<<"$before")
  loop plan edit "$PFID" --rev "$(jq .rev <<<"$before")" - <<<"$broken" || fail "break benefit"
  rev=$(pl_rec "$PFID" .planRev)
  request=$(jq -ce --slurpfile record "$d/plan.json" '{draftPoints:$record[0].draftPoints, issues:[(.issues[1] + {at:2})]}
    | select(any(.draftPoints[]; .kind == "benefit" and .issue == 2))' <<<"$broken") || fail "no benefit point"
  loop plan repair "$PFID" --rev "$rev" - <<<"$(jq '.issues[0].at = 1' <<<"$request")" && fail "started with wrong selection"
  # Text before the array must reach the same issue-number check as a bare reply.
  printf '%s\n' 'I will check first.' '[{"at":1,"title":"Wrong","body":"Unrelated"}]' > "$STUB/pl-answer"
  loop plan repair "$PFID" --rev "$rev" - <<<"$request" || fail "start repair"
  # Only the detached run reads the actual prompt and applies the answer under the lock.
  pl_wait "$PFID" failed
  [[ $(pl_rec "$PFID" .reason) == *"changed issues only"* ]] &&
    [ "$(loop plan read-draft "$PFID" | jq -c '{markdown,issues}')" = "$broken" ] || fail "unrelated replacement changed draft"
  # A fenced answer with commentary used to lose a valid repair.
  # A multi-buffer repair used to replace split UTF-8 characters in the saved body.
  before=$(jq '.issues[1].body |= sub("## Cause\n"; "## Cause\n" + ("Step — “one” " * 500) + "\n")' <<<"$before")
  printf 'Updated issue:\n```json\n%s\n```\n' "$(jq '[.issues[1] + {at:2}]' <<<"$before")" > "$STUB/pl-answer"
  loop plan resume "$PFID" || fail "retry repair"
  # The saved points change only at the end of the background run.
  pl_wait "$PFID" 'done'
  jq -es --rawfile reply "$STUB/pl-answer" 'last.text == ($reply | rtrimstr("\n"))' "$d/messages.jsonl" >/dev/null ||
    fail "the saved repair message lost UTF-8 characters"
  jq -es 'length == 2 and .[0] == .[1]' <<<"$request $(tail -1 "$STUB/pl-prompt")" >/dev/null &&
    [[ $(<"$STUB/pl-prompt") != *"Plan stepper"* && $(<"$STUB/pl-prompt") != *"Start button"* ]] ||
    fail "repair did not isolate the named issue"
  [ "$(pl_rec "$PFID" .draftPoints)" = '[]' ] &&
    [ "$(loop plan read-draft "$PFID" | jq -c 'del(.rev)')" = "$(jq -c 'del(.rev)' <<<"$before")" ] ||
    fail "repair changed the rest of the draft or left stale points"
}

# A manual fix after an unanswered repair used to block every later planner turn.
t_planrepairresume() {
  local before
  pf_generated
  pl_stubs
  before=$(loop plan read-draft "$PFID") || fail "read draft"
  pf_batch_put "${PFB2/Benefit:/Gain:}" "$PFB3"
  touch "$STUB/pl-fail"
  loop plan repair "$PFID" || fail "start repair"
  # Only the runner leaves the unanswered user line that resume must supersede.
  pl_wait "$PFID" failed
  loop plan edit "$PFID" --rev "$(pl_rec "$PFID" .planRev)" - <<<"$(jq '{markdown,issues}' <<<"$before")" ||
    fail "manual repair"
  [ "$(pl_rec "$PFID" .draftPoints)" = '[]' ] || fail "manual repair left points"
  rm -f "$STUB/pl-fail"
  pl_draft "$(jq -c '.issues' <<<"$before")"
  loop plan resume "$PFID" || fail "resume blocked after manual repair"
  pl_wait "$PFID" 'done'
  jq -e '.run == .draftRun' "$ST/plans/$PFID/plan.json" >/dev/null || fail "resume repeated the stale repair"
}

# A manual item-number warning alone trapped an unanswered repair in repair mode.
t_planrepairmanual() {
  pf_generated
  pl_stubs
  printf '%s\n' '- Write the schema.' > "$T/$CASE/plan.md"
  pf_batch_write "$PFB2" "${PFB3N/Benefit:/Gain:}" '.issues[1].planItems=[1,9]'
  pl_draft "$(jq -c .issues "$T/$CASE/batch.json")"
  loop plan draft "$PFID" || fail "start draft"
  # Only the runner saves the points and the unanswered repair turn.
  pl_wait "$PFID" 'done'
  touch "$STUB/pl-fail"
  loop plan repair "$PFID" || fail "start repair"
  pl_wait "$PFID" failed
  local d=$ST/plans/$PFID
  jq --arg b "$PFB3N" '.issues[2].body=$b' "$d/artifacts/decision/batch" |
    loop plan artifact "$PFID" decision batch - || fail "save corrected benefit"
  jq -e '[.draftPoints[].kind] == ["planItems"]' "$d/plan.json" >/dev/null || fail "expected only manual points: $(pl_rec "$PFID" .draftPoints)"
  rm -f "$STUB/pl-fail"
  pl_draft "$(jq -c .issues "$d/artifacts/decision/batch")"
  loop plan resume "$PFID" || fail "manual point blocked resume"
  pl_wait "$PFID" 'done'
  jq -e '.run == .draftRun' "$ST/plans/$PFID/plan.json" >/dev/null || fail "resume repeated a manual repair"
}

# A changed pick used to trap resume in a repair of a stale draft.
t_planrepairpick() {
  local g issues
  pf_generated
  pl_stubs
  issues=$(jq -c '.issues' "$T/$CASE/batch.json") || fail "read original issues"
  pf_batch_put "${PFB2/Benefit:/Gain:}" "$PFB3"
  mkfifo "$STUB/pl-gate" || fail "make planner gate"
  loop plan repair "$PFID" || fail "start repair"
  # Stop the real run before its answer so resume sees the unanswered repair.
  exec {g}> "$STUB/pl-gate"
  loop plan stop "$PFID" || fail "stop repair"
  exec {g}>&-
  rm -f "$STUB/pl-gate"
  loop plan pick "$PFID" D1 B || fail "change the pick"
  jq -e 'any(.draftPoints[]; .kind == "benefit" and .issue == 2)' "$ST/plans/$PFID/plan.json" >/dev/null ||
    fail "missing benefit point on issue 2"
  pl_draft "$issues"
  loop plan resume "$PFID" || fail "resume blocked after changing a pick"
  pl_wait "$PFID" 'done'
  jq -e '.run == .draftRun' "$ST/plans/$PFID/plan.json" >/dev/null || fail "resume repeated the stale repair"
}

# A batch replaced during the paid turn can still have the same point at the same number.
t_planrepairstale() {
  local g broken request rev
  pf_generated
  pl_stubs
  broken=${PFB2/Benefit:/Gain:}
  pf_batch_put "$broken" "$PFB3"
  rev=$(pl_rec "$PFID" .planRev)
  request=$(jq -c --slurpfile b "$T/$CASE/batch.json" '{draftPoints, issues:[$b[0].issues[1] + {at:2}]}' "$ST/plans/$PFID/plan.json")
  jq -cn --arg body "$PFB2" '[{at:2,title:"Old title",body:$body}]' > "$STUB/pl-answer"
  mkfifo "$STUB/pl-gate" || fail "make planner gate"
  loop plan repair "$PFID" --rev "$rev" - <<<"$request" || fail "launch repair"
  # Only the live runner can show whether a later artifact wins after the prompt was sent.
  exec {g}> "$STUB/pl-gate"
  pf_batch_put "$broken" "$PFB3" '.issues[1].title = "New title"'
  echo go >&"$g"
  exec {g}>&-
  pl_wait "$PFID" failed
  [[ $(pl_rec "$PFID" .reason) == *"changed during repair"* ]] &&
    loop plan read-draft "$PFID" | jq -e '.issues[1].title == "New title"' >/dev/null ||
    fail "stale repair overwrote the new batch"
}

# Placing a line in issue 3 must not confirm invalid item numbers in issue 2.
t_planitemconfirm() {
  local rev
  pf_generated
  pl_stubs
  printf '%s\n' '- Write the schema.' '- Add the reader.' > "$T/$CASE/plan.md"
  pf_batch_write "$PFB2" "$PFB3N" '.issues[1].planItems=[1,9]'
  pl_draft "$(jq -c .issues "$T/$CASE/batch.json")"
  loop plan draft "$PFID" || fail "cannot start draft"
  # Only the detached runner publishes the saved points.
  pl_wait "$PFID" 'done'
  rev=$(pl_rec "$PFID" .planRev)
  loop plan edit "$PFID" --rev "$rev" 2 3 &&
    jq -e '.draftPoints | length == 1 and .[0].kind == "planItems" and .[0].issue == 2' "$ST/plans/$PFID/plan.json" >/dev/null &&
    ! loop plan preflight "$PFID" || fail "line choice cleared the invalid numbers in issue 2"
  printf '%s\n' 'Updated introduction' "$(<"$T/$CASE/plan.md")" | loop plan artifact "$PFID" decision plan - &&
    jq -e 'any(.draftPoints[]; .kind == "planItems" and .issue == 2)' "$ST/plans/$PFID/plan.json" >/dev/null ||
    fail "changing only the plan confirmed issue 2"
  loop plan read-draft "$PFID" | jq -e 'select(.issues[2].body | endswith("- Add the reader.")) | {markdown,issues}' |
    loop plan edit "$PFID" --rev "$((rev+2))" - &&
    loop plan preflight "$PFID" || fail "full save did not confirm issue 2"
}

# A missing plan block lost the answer. Resending must not re-plan or bless a later pick.
t_planresend() {
  local d before raw prompt reason
  pf_generated
  pl_stubs
  d=$ST/plans/$PFID
  before=$(loop plan read-draft "$PFID" | jq -c 'del(.rev)') || fail "cannot read original draft"
  raw=$'Keep this wording.\n```issues\n[{"title":"Next","body":"Keep me"}]\n```'
  printf '%s' "$raw" > "$STUB/pl-answer"
  loop plan draft "$PFID" || fail "cannot start draft"
  # Only the detached runner saves the answer and publishes the end state.
  # A done state made the Board announce a draft that could not be read.
  pl_wait "$PFID" failed
  jq -es --arg raw "$raw" 'last | .role == "assistant" and .text == $raw and .formatError == "the answer has no plan block"' "$d/messages.jsonl" >/dev/null &&
    loop plan list | jq -e --arg raw "$raw" '.[0] | .lastAnswer == $raw and .draftAnswered' >/dev/null &&
    jq -e '.draftRun == .run and .draftPoints[0].kind == "unreadable" and .reason == .draftPoints[0].text
      and .reason == "The planner\u0027s answer could not be read as a plan"' "$d/plan.json" >/dev/null &&
    [ "$(loop plan read-draft "$PFID" | jq -c 'del(.rev)')" = "$before" ] ||
    fail "missing answer, point or previous draft"
  loop plan preflight "$PFID" > "$T/$CASE/check" 2>&1 && fail "preflight allowed the old draft"
  grep -qF "could not be read as a plan" "$T/$CASE/check" || fail "wrong preflight refusal: $(cat "$T/$CASE/check")"
  loop plan pick "$PFID" D1 B || fail "cannot change pick"
  # Resume also handles a failed turn that saved an assistant line.
  loop plan resume "$PFID" || fail "cannot retry the unreadable answer"
  pl_wait "$PFID" failed
  [[ $(<"$STUB/pl-prompt") == *"the answer has no plan block"$'\n\n'"$raw" ]] ||
    fail "retry did not ask for a format correction"
  # A resend with wrong issue fields used to repeat the same prompt on resume.
  pl_draft '[{"title":"Next","description":"Keep me"}]'
  loop plan resend "$PFID" --rev "$(pl_rec "$PFID" .planRev)" || fail "cannot resend"
  pl_wait "$PFID" failed
  reason=$(pl_rec "$PFID" .reason)
  [[ $reason == "the batch of the draft is not "* && $(<"$STUB/pl-prompt") == *"title and body"* ]] ||
    fail "resend omitted issue fields or accepted description: $reason"
  pl_draft '[{"title":"Next","body":"Keep me"}]'
  loop plan resume "$PFID" || fail "cannot resume resend"
  pl_wait "$PFID" 'done'
  prompt=$(<"$STUB/pl-prompt")
  [[ $prompt == *"$reason"*"the answer has no plan block"$'\n\n'"$raw" && $prompt != *"Store"* && $prompt != *"Write the plan"* && $prompt != *"Plan stepper"* ]] ||
    fail "resend lost the reason or sent planning context: $prompt"
  loop plan list | jq -e '.[0] | .batchFresh == false and all(.draftPoints[]; .kind != "unreadable")' >/dev/null &&
    loop plan read-draft "$PFID" | jq -e '.issues[0].title == "Next"' >/dev/null ||
    fail "resend did not replace the draft with its original input snapshot"
  loop plan resend "$PFID" && fail "resend reused a superseded answer"
  return 0
}

pd_editresume() {
  local input
  input=$(loop plan read-draft "$PFID" | jq -c '{markdown,issues} | .issues[0].title += " edited"') &&
    loop plan edit "$PFID" --rev "$(pl_rec "$PFID" .planRev)" - <<<"$input" || fail "edit after failed $1"
  if [ "$1" = resend ]; then
    local reason
    reason=$(loop plan resend "$PFID" 2>&1) && fail "resend reused the edited answer"
    [[ $reason == *"plan resume $PFID"* ]] || fail "resend directed an unanswered turn to a blocked command: $reason"
  fi
  loop plan resume "$PFID" || fail "edit after failed $1 blocked retry"
  pl_wait "$PFID" "$2"
  jq -es 'map(select(.role == "user")) | last.mode == "draft"' "$ST/plans/$PFID/messages.jsonl" >/dev/null ||
    fail "retry after editing a failed $1 reused the superseded answer"
}

# Saving an edit cleared the unreadable point but left resume locked in resend mode.
t_planresendedit() {
  pf_generated
  pl_stubs
  printf 'Missing both blocks' > "$STUB/pl-answer"
  loop plan draft "$PFID" || fail "cannot start draft"
  # Only the detached runner writes the assistant line or leaves the resend unanswered.
  pl_wait "$PFID" failed
  pd_editresume draft failed
  pl_draft '[{"title":"Next","description":"Wrong field"}]'
  loop plan resume "$PFID" || fail "cannot request correction"
  pl_wait "$PFID" failed
  pl_draft '[{"title":"Next","body":"Correct field"}]'
  pd_editresume resend 'done'
}

# Shared setup for one draft plan p1 with D-01 chosen, mockup ui stored, and issues JSON in $T/$CASE/issues.json.
pd_setup() {
  setup '[]'
  pf_bodies
  jq -nc --arg b1 "$PFB1" --arg b2 "$PFB2" --arg b3 "$PFB3" \
    '[{title: "Plan stepper", body: $b1}, {title: "Plan batch store", body: $b2}, {title: "Start button", body: $b3}]' \
    > "$T/$CASE/issues.json" || fail "issues JSON could not be written"
}

# jq raw reads split UTF-8 inside long events, review answers, draft bodies and decisions.
t_planutf8() {
  local text decision issues review d
  pd_setup
  text=$(jq -nr '"a" + ("— “one” " * 1200)')
  decision=$(jq -cn --arg t "$text" '{id:"D1",title:"Store",summary:$t,options:[{id:"A",name:"a"},{id:"B",name:"b"}]}')
  issues=$(jq -c --arg t "$text" '.[1].body += $t' "$T/$CASE/issues.json")
  pl_draft "$issues" "$T/$CASE/draft"
  printf '```decision\n%s\n```\n' "$decision" > "$T/$CASE/decision"
  review=$(jq -cn --arg t "$text" '{findings:[{detail:$t}]}')
  jq -cn --arg t "$review" '{type:"text",part:{text:$t}}' > "$T/$CASE/event"
  d=$ST/plans/p1
  mkdir -p "$d/runs" "$d/artifacts/decision" || fail "create plan"
  echo '{"id":"p1","planRev":1,"run":1,"draftFrom":{"of":"input"}}' > "$d/plan.json"
  fx_in '. "$HERE/lib/issueform.sh" && . "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" && . "$HERE/commands/plan-file.sh" || exit 1
    kd=$T/$CASE
    planwatch p1 1 claude < "$kd/event"
    planmocktext "$PLANS/p1/runs/1.out" > "$kd/mock" &&
      prvanswer "$kd/event" findings > "$kd/review" &&
      plandecsave p1 1 "$(<"$kd/decision")" &&
      plandecisions p1 > "$kd/list" &&
      plandraftsave p1 1 "$(<"$kd/draft")" 0.1 &&
      planbatch p1 > "$kd/batch"'
  [ "$RC" = 0 ] || fail "planner readers failed: $(cat "$T/$CASE/run.out")"
  [ "$(<"$T/$CASE/mock")" = "$review" ] || fail "mockup text changed"
  [ "$(jq -r 'select(.kind=="text").text' "$d/events.jsonl")" = "$review" ] || fail "live text changed"
  [ "$(<"$T/$CASE/review")" = "$review" ] || fail "review text changed"
  [ "$(jq -r .summary "$d/artifacts/decision/D1")" = "$text" ] || fail "saved decision changed"
  [ "$(jq -r '.decisions[0].summary' "$T/$CASE/list")" = "$text" ] || fail "listed decision changed"
  jq -e --arg t "$text" '.issues[1].body | endswith($t)' "$d/artifacts/decision/batch" >/dev/null || fail "saved issue changed"
  jq -e --arg t "$text" '.[1].body | contains($t)' "$T/$CASE/batch" >/dev/null || fail "listed issue changed"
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

# Issue 4002. Bug it catches: plandraftsave() parsed the issues block with jq fromjson alone, discarding a finished
# draft whose body held unescaped shell quotes (such as [ -S "$sock" ]) with no location, and plango() did not tell
# the retry turn where a cut-off or invalid repaired issues block failed.
t_plandraftrepair() {
  local b2_raw b2_esc
  pd_setup
  b2_raw=$PFB2$'\nCheck `[ -S "$sock" ]`, `[ -f "$pid" ]`, `echo "$a" "$b" "$c"`.'
  b2_esc=${b2_raw//\"/\\\"}
  # 1: Unescaped shell quotes (10 marks) in issue 2.
  printf '```plan\n%s\n```\n\n```issues\n[\n  {"title": "Plan stepper", "body": %s},\n  {"title": "Plan batch store", "body": "%s"},\n  {"title": "Start button", "body": %s}\n]\n```\n' \
    "$(<"$T/$CASE/plan.md")" "$(jq -Rn --arg s "$PFB1" '$s')" "${b2_raw//$'\n'/\\n}" "$(jq -Rn --arg s "$PFB3" '$s')" \
    > "$T/$CASE/a_unesc"
  # 2: Clean escaped quotes (no repair line, clears any prior draftRepair).
  printf '```plan\n%s\n```\n\n```issues\n[\n  {"title": "Plan stepper", "body": %s},\n  {"title": "Plan batch store", "body": "%s"},\n  {"title": "Start button", "body": %s}\n]\n```\n' \
    "$(<"$T/$CASE/plan.md")" "$(jq -Rn --arg s "$PFB1" '$s')" "${b2_esc//$'\n'/\\n}" "$(jq -Rn --arg s "$PFB3" '$s')" \
    > "$T/$CASE/a_clean"
  # 3: Cut-off block inside issue 2.
  printf '```plan\n%s\n```\n\n```issues\n[\n  {"title": "Plan stepper", "body": %s},\n  {\n    "title": "Plan batch store",\n    "body": "cut off here\n```\n' \
    "$(<"$T/$CASE/plan.md")" "$(jq -Rn --arg s "$PFB1" '$s')" \
    > "$T/$CASE/a_cutoff"
  # 4: Unescaped quotes plus an extra key on issue 2.
  printf '```plan\n%s\n```\n\n```issues\n[\n  {"title": "Plan stepper", "body": %s},\n  {\n    "title": "Plan batch store",\n    "body": "Check [ -S "$sock" ]",\n    "extra": "nope"\n  },\n  {"title": "Start button", "body": %s}\n]\n```\n' \
    "$(<"$T/$CASE/plan.md")" "$(jq -Rn --arg s "$PFB1" '$s')" "$(jq -Rn --arg s "$PFB3" '$s')" \
    > "$T/$CASE/a_extra"
  printf '%s' "$b2_raw" > "$T/$CASE/want_b2"
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/issueform.sh" && . "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" && . "$HERE/commands/plan-file.sh" || exit 1
    planrun() { :; }; planseat() { :; }
    kd=$T/$CASE p=0000000000b1
    mkdir -p "$PLANS/$p/artifacts/decision" "$PLANS/$p/artifacts/mockup" && : > "$PLANS/$p/messages.jsonl" && : > "$PLANS/$p/events.jsonl" || exit 1
    cp "$kd/ui.html" "$PLANS/$p/artifacts/mockup/ui" || exit 1
    jq -cn "{id: \"D-01\", title: \"Store\", options: [{id: \"A\", name: \"a\"}, {id: \"B\", name: \"b\"}], chosen: \"A\"}" > "$PLANS/$p/artifacts/decision/d1" || exit 1
    of=$(plandraftof "$p") || exit 1
    jq -cn --arg p "$p" --arg of "$of" "{id: \$p, planRev: 1, cli: \"claude\", model: \"claude-sonnet-5-5\", effort: \"high\", planusd: 5, state: \"running\", run: 1, draftRun: 1, draftFrom: {of: \$of, mockup: \"ui\"}, created: \"2026-01-01T00:00:00Z\"}" > "$PLANS/$p/plan.json" || exit 1
    why=$(plandraftsave "$p" 1 "$(<"$kd/a_unesc")" 0.2); rc=$?
    echo "unesc=$rc${why:+:$why}"
    jq -j ".issues[1].body" "$PLANS/$p/artifacts/decision/batch" > "$kd/got_b2"
    cmp -s "$kd/want_b2" "$kd/got_b2" && echo "body=exact" || echo "body=mismatch"
    echo "repair_rec=$(jq -r ".draftRepair // \"none\"" "$PLANS/$p/plan.json")"
    echo "repair_msg=$(jq -r "select(.run == 1 and .role == \"note\") | .text" "$PLANS/$p/messages.jsonl")"
    echo "repair_ev=$(jq -r "select(.run == 1 and .kind == \"note\") | .level + \":\" + .text" "$PLANS/$p/events.jsonl")"
    # Clean draft clears draftRepair and adds no note.
    why=$(plandraftsave "$p" 2 "$(<"$kd/a_clean")" 0.1); rc=$?
    echo "clean=$rc${why:+:$why}"
    echo "clean_rec=$(jq -r ".draftRepair // \"none\"" "$PLANS/$p/plan.json")"
    echo "clean_msg=$(jq -r "select(.run == 2 and .role == \"note\") | .text" "$PLANS/$p/messages.jsonl")"
    # Replacing decision/batch via plan edit clears draftRepair.
    why=$(plandraftsave "$p" 2 "$(<"$kd/a_unesc")" 0.1) || exit 1
    plansave "$p" ". + {state: \"done\", pid: null, pstart: null}" || exit 1
    rev=$(jq -r .planRev "$PLANS/$p/plan.json") || exit 1
    jq -cn --rawfile md "$PLANS/$p/artifacts/decision/plan" --slurpfile b "$PLANS/$p/artifacts/decision/batch" \
      "{markdown: \$md, issues: (\$b[0].issues | .[0].title = \"Plan stepper v3\")}" \
      | plancmd edit "$p" --rev "$rev" - > /dev/null || exit 1
    echo "edit_batch_rec=$(jq -r ".draftRepair // \"none\"" "$PLANS/$p/plan.json")"
    # Replacing decision/batch via plan artifact clears draftRepair; another decision keeps it.
    why=$(plandraftsave "$p" 2 "$(<"$kd/a_unesc")" 0.1) || exit 1
    jq ".id = \"D-02\"" "$PLANS/$p/artifacts/decision/d1" > "$kd/other_dec" || exit 1
    plancmd artifact "$p" decision other "$kd/other_dec" > /dev/null || exit 1
    echo "other_dec_rec=$(jq -r ".draftRepair // \"none\"" "$PLANS/$p/plan.json")"
    jq -c ".issues[0].title = \"Plan stepper v2\"" "$PLANS/$p/artifacts/decision/batch" > "$kd/clean_batch" || exit 1
    plancmd artifact "$p" decision batch "$kd/clean_batch" > /dev/null || exit 1
    echo "artifact_batch_rec=$(jq -r ".draftRepair // \"none\"" "$PLANS/$p/plan.json")"
    # Cut-off and extra-key failures name issue and place and flow into plango() retry.
    w_cut=$(plandraftsave "$p" 3 "$(<"$kd/a_cutoff")" 0.1); rc_cut=$?
    echo "cut=$rc_cut:$(grep -q "issue 2, line 3" <<<"$w_cut" && echo has_place || echo "bad:$w_cut")"
    w_ext=$(plandraftsave "$p" 4 "$(<"$kd/a_extra")" 0.1); rc_ext=$?
    echo "ext=$rc_ext:$(grep -q "extra.*issue 2, line 4" <<<"$w_ext" && echo has_place || echo "bad:$w_ext")"
    plansave "$p" ". + {state: \"failed\", run: 4, draftRun: 4, pid: null, pstart: null, reason: \$w}" --arg w "$w_ext" || exit 1
    planline 4 user "$(plandraftmsg)" >> "$PLANS/$p/messages.jsonl" || exit 1
    plancmd resume "$p" || exit 2
    grep -qF "Your last draft failed this check: ${w_ext%.}." "$PLANS/$p/runs/5.$(jq -r .runId "$PLANS/$p/plan.json").prompt" && echo "retry=has_reason" || echo "retry=missing"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = 'unesc=0
body=exact
repair_rec=10 quote marks repaired
repair_msg=10 quote marks repaired
repair_ev=info:10 quote marks repaired
clean=0
clean_rec=none
clean_msg=
edit_batch_rec=none
other_dec_rec=10 quote marks repaired
artifact_batch_rec=none
cut=3:has_place
ext=3:has_place
retry=has_reason' ] \
    || fail "plandraftsave quote repair / retry did not match expected output (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Issue 4953. Bug it catches: planprompt() dropped the mockup handoff sentence on draft turns with a saved mockup,
# or printed it when no mockup was included (absent or over PLANMOCKUPBYTES), or leaked ux-design.md into drafts.
t_plandrafthandoff() {
  local line='Carry the approved layout, responsive behavior, interaction states and recovery paths into the relevant issues without redesigning the mockup.'
  pd_setup
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/issueform.sh" && . "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" && . "$HERE/commands/plan-file.sh" || exit 1
    planrun() { :; }; planseat() { :; }
    kd=$T/$CASE p=0000000000b2
    mkdir -p "$PLANS/$p/artifacts/decision" "$PLANS/$p/artifacts/mockup" && : > "$PLANS/$p/messages.jsonl" && : > "$PLANS/$p/events.jsonl" || exit 1
    jq -cn "{id: \"D-01\", title: \"Store\", options: [{id: \"A\", name: \"a\"}, {id: \"B\", name: \"b\"}], chosen: \"A\"}" > "$PLANS/$p/artifacts/decision/d1" || exit 1
    jq -cn --arg p "$p" "{id: \$p, planRev: 1, cli: \"claude\", model: \"claude-sonnet-5-5\", effort: \"high\", planusd: 5, state: \"done\", run: 0, created: \"2026-01-01T00:00:00Z\"}" > "$PLANS/$p/plan.json" || exit 1
    printf "<html><body>small</body></html>\n" > "$PLANS/$p/artifacts/mockup/v1" || exit 1
    plancmd draft "$p" > /dev/null || exit 2
    pfile="$PLANS/$p/runs/1.$(jq -r .runId "$PLANS/$p/plan.json").prompt"
    grep . "$HERE/rules/ux-design.md" > "$T/$CASE/ux-lines" || exit 1
    grep -qF "'"$line"'" "$pfile" && ! grep -qFf "$T/$CASE/ux-lines" "$pfile" && echo "with=ok" || echo "with=bad"
    rm -f "$PLANS/$p/artifacts/mockup/v1"
    none=$(planprompt "$p" draft "" "$kd/wt") || exit 1
    ! grep -qF "'"$line"'" <<<"$none" && echo "none=ok" || echo "none=bad"
    printf "%300001s\n" x > "$PLANS/$p/artifacts/mockup/v1" || exit 1
    big=$(planprompt "$p" draft "" "$kd/wt") || exit 1
    grep -qF "too large to give." <<<"$big" && ! grep -qF "'"$line"'" <<<"$big" && echo "big=ok" || echo "big=bad"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = $'with=ok\nnone=ok\nbig=ok' ] \
    || fail "draft mockup handoff mismatch (exit $RC): $(cat "$T/$CASE/run.out")"
}

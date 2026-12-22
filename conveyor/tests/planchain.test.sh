#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: one plan taken through each `conveyor.sh plan` step, from its start to a preflight that passes, with a
# stand-in at the place of the model alone. t_planchain runs the full real chain from scratch; non-chain cases copy
# lock-serialized template checkpoints of real completed plan states (started, picked, choices_raw, choices_picked).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# pf_bodies: a good plan (plan.md) and the bodies PFB1 to PFB3 of its 3 issues, which the filing's checks take.
. "$(dirname "${BASH_SOURCE[0]}")/helpers/planfile.sh"
# pl_setup_nohost: a hostless main with no issue and the stand-in for the CLIs, which dispatches turns inline through
# $STUB/pl-dispatch when present; pl_wait: waits for a turn's runner, which lives on after the command that started it;
# pl_draft: a draft answer.
. "$(dirname "${BASH_SOURCE[0]}")/helpers/plan.sh"

# <id>: the plan's entry in `plan list`.
pc_list() { loop plan list | jq -c --arg id "$1" '.[] | select(.id == $id)'; }
# The setup of a chain case (pl_setup_nohost, pf_bodies) and inline turn dispatch ($STUB/pl-dispatch) by the kind of
# run: a reviewer gets {"findings": []}, the Judge {"verdicts": []}; a planner turn is read by its last owner message:
# "Give me the choices." gets two decision blocks (D-01 and D-02, A and B each, no choice), a message that starts
# "Draw" an HTML page of 5 lines with the button Start and the message in it (so two mockup turns give two pages), the
# draft's message a plan block of plan.md and an issues block of PFB1 to PFB3, and any other a plain answer with no
# block.
pc_setup() {
  local d
  pl_setup_nohost; pf_bodies
  for d in D-01 D-02; do
    printf '```decision\n'
    jq -cn --arg id "$d" '{id: $id, title: "Store \($id)", summary: "Where the plan keeps it.", category: "data",
      options: [{id: "A", name: "Files", summary: "One file each.", pros: "plain", cons: "many files"},
        {id: "B", name: "SQLite", summary: "One database.", pros: "one file", cons: "a library"}],
      comparison: [["Files on disk", "many", "one"]], recommended: "A"}'
    printf '```\n'
  done > "$STUB/pl-ans-decision" || fail "the decision answer could not be written"
  pc_answer "$PFB3"
  # Inline turn dispatcher sourced by helpers/plan.sh's pl-cli (with $p holding the prompt) to avoid a subshell per turn.
  cat > "$STUB/pl-dispatch" <<'EOF'
case $p in
  'You are reviewer'*) t='No flaw. {"findings": []}' ;;
  'You are the Judge'*) t='{"verdicts": []}' ;;
  *) m=${p##*$'## The owner\n\n'}
    case $m in
      'Give me the choices.'*) IFS= read -r -d '' t < "$STUB/pl-ans-decision" || :; t=${t%$'\n'} ;;
      Draw*) : > "$STUB/pl-read"; printf -v t '<!-- From: a.txt -->\n<html>\n<body>\n<button>Start</button>\n<p>%s</p>\n</body></html>' "${m%%$'\n'*}" ;;
      'Write the plan and its issues'*|'Revise the drafted plan'*) IFS= read -r -d '' t < "$STUB/pl-ans-draft" || :; t=${t%$'\n'} ;;
      *) t='Noted.' ;;
    esac ;;
esac
EOF
  echo 'We need a store for plans.' > "$STUB/pl-msg"
  echo 'Give me the choices.' > "$STUB/pl-choices"
  echo 'Draw the page.' > "$STUB/pl-draw1"
  echo 'Draw it again, with the plan.' > "$STUB/pl-draw2"
  echo 'Thanks, that is all.' > "$STUB/pl-thanks"
}
pc_answer() {
  pl_draft "$(jq -cn --arg a "$PFB1" --arg b "$PFB2" --arg c "$1" '[{title: "Plan stepper", body: $a}, {title: "Plan batch store", body: $b}, {title: "Start button", body: $c}]')" "$STUB/pl-ans-draft"
}
# Start a plan (run 1 done) and set PCID.
pc_start() {
  PCID=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  pl_wait "$PCID" 'done'
}
# Step $PCID to decisions D-01 and D-02 and verify both are saved unpicked with 2 options each.
pc_step_choices() {
  loop plan step "$PCID" "$STUB/pl-choices" || fail "plan step failed"
  pl_wait "$PCID" 'done'
  [ "$(pc_list "$PCID" | jq -c '[.decisionNames, (.decisions | map([(.options | length), .chosen]))]')" = '[["D-01","D-02"],[[2,null],[2,null]]]' ] \
    || fail "the step did not save the 2 decisions of its answer, each with 2 options and no choice: $(pc_list "$PCID" | jq -c .decisions)"
}
# Pick D-01=B and D-02=A on $PCID.
pc_pick_choices() {
  loop plan pick "$PCID" D-01 B > /dev/null && loop plan pick "$PCID" D-02 A > /dev/null || fail "plan pick failed"
}
# <dest>: save the current completed plan ($PCID and spend ledger, without locks or filing journals) into a template.
pc_save() {
  mkdir -p "$1/plans" && chmod 700 "$1/plans" \
    && printf '%s\n' "$PCID" > "$1/id" \
    && cp -a "$ST/plans/$PCID" "$1/plans/$PCID" \
    && rm -rf "$1/plans/$PCID/lock" "$1/plans/$PCID/filing" \
    && { [ ! -f "$ST/plans/spend.jsonl" ] || cp -a "$ST/plans/spend.jsonl" "$1/plans/spend.jsonl"; } \
    && rm -rf "$1/_build" || fail "the plan checkpoint could not be kept"
}
# <started|picked|choices_raw|choices_picked>: copy a lock-serialized template checkpoint of a real completed plan
# state into the current case's $ST/plans and set PCID.
pc_restore() {
  local ck=$1
  [[ $ck =~ ^(started|picked|choices_raw|choices_picked)$ ]] || fail "pc_restore: unknown checkpoint '$ck'"
  if [ ! -e "$FIXTURE.pc_$ck" ]; then
    { flock 9 && template "pc_$ck" "pc_make_$ck" 9>&-; } 9>"$FIXTURE.pc_$ck.lock" || fail "the $ck checkpoint could not be made"
  fi
  { IFS= read -r PCID < "$FIXTURE.pc_$ck/id" && [ -n "$PCID" ]; } || fail "the $ck checkpoint has no plan id"
  rm -rf "$ST/plans" && mkdir -p "$ST/plans" && chmod 700 "$ST/plans" \
    && cp -a "$FIXTURE.pc_$ck/plans/." "$ST/plans/" \
    || fail "the $ck checkpoint could not be copied"
}
# <dest> <checkpoint>: build a completed plan checkpoint in an isolated scratch case and save it into <dest>.
pc_build() (
  T=${1%/*} CASE=${1##*/}/_build
  export XDG_CONFIG_HOME=$1/_build/config
  unset GH_REPO CONVEYOR_NOW
  case $2 in
    started) pc_setup; pc_start ;;
    picked) pl_setup_nohost; pf_bodies; pc_restore started
      loop plan artifact "$PCID" mockup v1 "$T/$CASE/ui.html" > /dev/null \
        && jq -cn '{id: "D-01", title: "Store", options: [{id: "A", name: "Files"}, {id: "B", name: "SQLite"}]}' > "$T/$CASE/d" \
        && loop plan artifact "$PCID" decision D-01 "$T/$CASE/d" > /dev/null \
        && loop plan pick "$PCID" D-01 A > /dev/null || fail "the decision and its pick could not be stored" ;;
    choices_raw) pc_setup; pc_restore started; pc_step_choices ;;
    choices_picked) pl_setup_nohost; pc_restore choices_raw; pc_pick_choices ;;
    *) fail "pc_build: unknown checkpoint '$2'" ;;
  esac
  pc_save "$1"
)
pc_make_started() { pc_build "$1" started; }
pc_make_picked() { pc_build "$1" picked; }
pc_make_choices_raw() { pc_build "$1" choices_raw; }
pc_make_choices_picked() { pc_build "$1" choices_picked; }
# <pick: 1 to pick each decision, "" for none>: start, step and the picks. Sets PCID to the plan's id.
pc_choices() {
  pc_start
  pc_step_choices
  [ -z "${1:-}" ] || pc_pick_choices
}
pc_front() {
  pc_choices "$1"
  loop plan mockup "$PCID" "$STUB/pl-draw1" || fail "plan mockup failed"
  pl_wait "$PCID" 'done'
  loop plan mockup "$PCID" "$STUB/pl-draw2" || fail "plan mockup failed"
  pl_wait "$PCID" 'done'
}
# Issue 3224. Bug it catches: a Plan section whose parts each pass and whose whole stops at a step, as the owner found
# at first use: each part's test made its decisions and batch by hand, so no test ran the steps one after the other.
# Here each step is the real command, and the plan ends saved (decision, mockup and review), with 2 mockup versions and
# a fresh batch of 3 issues that the preflight takes; a plain turn after the review leaves the review valid.
t_planchain() {
  local l out
  pc_setup
  pc_front 1
  # A draft used to query GitHub to estimate the size of the filed issues.
  echo 'touch "$STUB/looked-up"' > "$STUB/newest-cmd"
  loop plan draft "$PCID" || fail "plan draft failed"
  pl_wait "$PCID" 'done'
  [ ! -e "$STUB/looked-up" ] || fail "draft looked up the newest issue number"
  rm -f "$STUB/newest-cmd"
  l=$(pc_list "$PCID")
  [ "$(jq -c '[(.decisions | map(.chosen)), .batchFresh, (.batch | length)]' <<<"$l")" = '[["B","A"],true,3]' ] \
    || fail "the draft did not save a fresh batch of 3 issues, with the picks B and A kept: $(jq -c '[.decisions, .batchFresh, .batch]' <<<"$l")"
  loop plan review "$PCID" --seat claude,claude-sonnet-5-5,high,arch --judge claude,claude-sonnet-5-5,high > "$T/$CASE/out" 2>&1 \
    || fail "plan review failed: $(cat "$T/$CASE/out")"
  [ "$(pc_list "$PCID" | jq -c '.saved.review')" = true ] || fail "the review round did not tick review: $(cat "$T/$CASE/out"); $(pc_list "$PCID" | jq -c .round)"
  loop plan step "$PCID" "$STUB/pl-thanks" || fail "the plain plan step failed"
  pl_wait "$PCID" 'done'
  l=$(pc_list "$PCID")
  [ "$(jq -c '[.saved.decision, .saved.mockup, .saved.review, (.mockups | map(.name)), .batchFresh]' <<<"$l")" = '[true,true,true,["v1","v2"],true]' ] \
    || fail "after the chain the list did not give saved decision, mockup and review true, mockups v1 and v2 and batchFresh true: $(jq -c '[.saved, .mockups, .batchFresh]' <<<"$l")"
  out=$(loop plan preflight "$PCID" 2>&1) || fail "plan preflight did not pass (exit $?): $out"
}
# Issue 3224. Bug it catches: a draft that ran on decisions the owner never picked, so its batch was of no choice;
# the refusal must ask for a choice, and start no turn.
t_planchainnopick() {
  local out rc n
  pc_setup
  pc_restore choices_raw
  n=$(jq .run "$ST/plans/$PCID/plan.json")
  out=$(loop plan draft "$PCID" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"each decision needs a choice first"*"(plan pick)"* ]] && [ "$(jq .run "$ST/plans/$PCID/plan.json")" = "$n" ] \
    && [ "$(pc_list "$PCID" | jq -c '[.batch, .batchFresh]')" = '[null,false]' ] \
    || fail "a draft with no pick was not refused with the text that asks for a choice, or ran (exit $rc): $out"
}
# A draft lost the chosen previews without a numbered mockup. A new pick must replace the old page before the batch is hashed.
t_planchaindecmock() {
  local d f out
  pc_setup
  pc_restore choices_picked
  d=$ST/plans/$PCID
  f=$d/artifacts/mockup/decisions
  jq '.options[].visualHtml = "<button>Start</button>" | .options[1].visualHtml += "<p>SQLite &amp; files</p>"' "$d/artifacts/decision/D-01" \
    | loop plan artifact "$PCID" decision D-01 - > /dev/null || fail "could not add the button previews"
  jq '.options[0].visualHtml = "<p>Files</p>"' "$d/artifacts/decision/D-02" \
    | loop plan artifact "$PCID" decision D-02 - > /dev/null || fail "could not add the second preview"
  loop plan draft "$PCID" || fail "draft with chosen previews failed"
  pl_wait "$PCID" 'done'
  grep -qF 'data-decision="D-01" data-option="B"' "$f" && grep -qxF '<button>Start</button><p>SQLite &amp; files</p>' "$f" \
    && grep -qxF '<p>Files</p>' "$f" && ! grep -qxF '<button>Start</button>' "$f" || fail "wrong previews in the combined mockup"
  grep -qxF '### mockup/decisions' "$STUB/pl-prompt" && grep -qxF '<button>Start</button><p>SQLite &amp; files</p>' "$STUB/pl-prompt" \
    || fail "the draft prompt missed the combined mockup"
  [ "$(pl_rec "$PCID" .draftFrom.mockup)" = decisions ] && jq -e '.mockup == "decisions"' "$d/artifacts/decision/batch" > /dev/null \
    || fail "draft or batch lost the chosen mockup"
  loop plan pick "$PCID" D-01 A > /dev/null && loop plan draft "$PCID" || fail "redraft after pick failed"
  pl_wait "$PCID" 'done'
  grep -qxF '<button>Start</button>' "$f" && ! grep -qF SQLite "$f" || fail "the new pick kept the old mockup"
  loop plan review "$PCID" --seat claude,claude-sonnet-5-5,high,arch --judge claude,claude-sonnet-5-5,high > "$T/$CASE/out" 2>&1 \
    || fail "review of the new batch failed: $(cat "$T/$CASE/out")"
  out=$(loop plan preflight "$PCID" 2>&1) || fail "preflight after pick failed: $out"
}
# A revision needs the saved pair in the planner's prompt and must replace both files when the runner finishes.
t_planchaindraftrevise() {
  local d rev plan batch answer prompt out rc usage
  local -a seat=(--cli codex --model gpt-6.1-sol --effort)
  pc_setup
  pc_restore choices_picked
  loop plan artifact "$PCID" mockup v1 "$T/$CASE/ui.html" > /dev/null || fail "mockup v1 could not be stored"
  echo 'Keep the start button.' > "$STUB/pl-revision"
  loop plan draft "$PCID" "$STUB/pl-revision" || fail "first draft failed"
  pl_wait "$PCID" 'done'
  grep -qF 'Keep the start button.' "$STUB/pl-prompt" || fail "draft ignored the message file"
  d=$ST/plans/$PCID/artifacts/decision
  plan=$(<"$d/plan") batch=$(<"$d/batch")
  rev=$(pl_rec "$PCID" .planRev)
  # Keep the full seat and message in usage errors even after the parser has taken them off.
  usage="plan draft takes <id> [--cli <cli> --model <model> --effort <effort>] [--rev <planRev>] [<message file | ->], not: $PCID"
  out=$(loop plan draft "$PCID" "${seat[@]}" "" - 2>&1 <<< "Change it"); rc=$?
  [[ $rc = 2 && $out = *"$usage ${seat[*]}  -; nothing started" ]] || fail "draft with empty effort (exit $rc): $out"
  out=$(loop plan draft "$PCID" "${seat[@]}" low --rev bad - 2>&1 <<< "Change it"); rc=$?
  [[ $rc = 2 && $out = *"$usage ${seat[*]} low --rev bad -; nothing started" ]] || fail "draft with bad revision (exit $rc): $out"
  out=$(loop plan draft "$PCID" --rev 2>&1); rc=$?
  [[ $rc = 2 && $out = *"$usage --rev; nothing started" ]] || fail "draft read --rev as a message file (exit $rc): $out"
  out=$(loop plan draft "$PCID" --rev "$rev" - 2>&1 <<< "   "); rc=$?
  [[ $rc = 2 && $out = *"the message is empty; nothing started" ]] || fail "draft with blank message (exit $rc): $out"
  answer=$(<"$STUB/pl-ans-draft")
  printf '%s\n' "${answer//Draw the start button./Draw the green start button.}" > "$STUB/pl-ans-draft"
  loop plan draft "$PCID" "${seat[@]}" low --rev "$rev" - <<< "Make it green." || fail "revision failed"
  pl_wait "$PCID" 'done'
  prompt=$(<"$STUB/pl-prompt")
  [[ $prompt == *'Make it green.'$'\n\nWrite the plan and its issues'*'## The current saved draft'*'### decision/plan'*"$plan"*'### decision/batch'*"$batch"*'### mockup/v1'* ]] \
    || fail "revision prompt lost the message, draft rules, saved plan, batch or mockup"
  [ "$(pl_rec "$PCID" '[.cli, .model, .effort] | join(" ")')" = 'codex gpt-6.1-sol low' ] || fail "draft ignored the seat"
  grep -qF 'Draw the green start button.' "$d/plan" && jq -e '.issues[2].body | contains("Draw the green start button.")' "$d/batch" > /dev/null \
    || fail "revision did not replace the plan and its third issue"
}
# A missing mockup or a trailing invalid version made draft exit 1 before it started its runner.
t_planchaindraftnomock() {
  local d v
  pc_setup
  pc_restore choices_picked
  d=$ST/plans/$PCID
  PFID=$PCID pf_plain
  cat "$T/$CASE/plain.md" > "$T/$CASE/plan.md" || fail "could not prepare the plain draft"
  pc_answer "$PFB3N"
  loop plan draft "$PCID" || fail "plan draft failed without a mockup"
  pl_wait "$PCID" 'done'
  jq -e '.draftFrom | has("mockup") and .mockup == null' "$d/plan.json" > /dev/null \
    && jq -e 'has("mockup") and .mockup == null' "$d/artifacts/decision/batch" > /dev/null \
    || fail "the draft and batch did not both record a null mockup"
  pf_bodies
  pc_answer "$PFB3"
  for v in v1 v9bad; do
    loop plan artifact "$PCID" mockup "$v" "$T/$CASE/ui.html" > /dev/null || fail "could not store $v"
  done
  loop plan draft "$PCID" || fail "plan draft failed with v9bad beside v1"
  pl_wait "$PCID" 'done'
  [ "$(pl_rec "$PCID" .draftFrom.mockup)" = v1 ] || fail "draft did not use v1 beside v9bad"
}
# <body 2> <body 3>: restore the picked checkpoint and start the draft with the two children of PFB1.
pc_draft() {
  pc_restore picked
  pl_draft "$(jq -cn --arg a "$PFB1" --arg b "$1" --arg c "$2" '[{title: "Plan stepper", body: $a}, {title: "Plan batch store", body: $b}, {title: "Start button", body: $c}]')"
  loop plan draft "$PCID" || fail "plan draft failed"
}
# <body 2> <body 3> <reason glob> <what is wrong>: the draft must fail with the preflight's reason and save nothing.
pc_draftbad() {
  pc_draft "$1" "$2"
  pl_wait "$PCID" failed
  # shellcheck disable=SC2053 # $3 is a glob on purpose
  [[ $(pl_rec "$PCID" .reason) == $3 ]] && [ ! -e "$ST/plans/$PCID/artifacts/decision/batch" ] && [ ! -e "$ST/plans/$PCID/artifacts/decision/plan" ] \
    || fail "a draft $4 did not fail with the preflight's reason, or saved its batch or plan: $(pl_rec "$PCID" .reason); $(ls "$ST/plans/$PCID/artifacts/decision")"
}
# Issue 3241, W1. Bug it catches: a draft whose issues left an item of its plan out of each body was saved as a fresh
# batch after a check of its JSON form alone, and only the filing's preflight refused it later; the draft's message
# named no such rule either. The draft must fail with the preflight's own reason (planissues: the item's plan line and
# the count), and its message must name the item and Controls rules. Here PFB2 lacks "Store the plan batch.", line 7
# of plan.md.
t_planchaindraftcheck() {
  pl_setup_nohost; pf_bodies
  pc_draftbad "${PFB2/Store the plan batch./it is not kept.}" "$PFB3" \
    'the draft fails a check of its filing: plan line 7: '*'Store the plan batch.; planissues: 1 item(s) of the plan '*' are in no body'* 'with a plan item in no body'
  grep -qF 'The text of each item is in the body of an issue, word for word.' "$STUB/pl-prompt" \
    && grep -qF 'A body with a `Mockup lines:` line has one `## Controls` section.' "$STUB/pl-prompt" || fail "the draft's message did not name the item and Controls rules: $(cat "$STUB/pl-prompt")"
}
# Issue 3241, W1. Bug it catches: a draft that has each plan item but whose UI child labels the mockup's Start button
# "Open" in its `## Controls` bullet was saved, and only the preflight's mockup Controls check refused it.
t_planchaindraftcontrol() {
  pl_setup_nohost; pf_bodies
  pc_draftbad "$PFB2" "${PFB3/'- "Start": starts'/'- "Open": starts'}" \
    'the draft fails a check of its filing: mockup line 3: "Start" is the label of no "## Controls" bullet of issue 3; '* 'with the Start control in no Controls bullet'
}
# A standalone issue was refused as a batch or treated as an umbrella that never gets its mockup.
t_planstandalone() {
  local body out
  pl_setup_nohost; pf_bodies
  pc_restore picked
  printf '%s\n' '# Plan' 'Approved mockup: ui.html' '- Draw the start button.' > "$T/$CASE/plan.md"
  body=${PFB3/written by part 2/written by #1}
  body=${body/## Done when/$'## Done when\n- The button has a label.\n- Enter starts the plan.'}
  pl_draft "$(jq -cn --arg b "$body" '[{title: "Start button", body: $b}]')"
  loop plan draft "$PCID" || fail "the standalone draft did not start"
  # The draft command returns before its runner saves the batch.
  pl_wait "$PCID" 'done'
  pc_list "$PCID" | jq -e '.batch | length == 1 and .[0].ui and .[0].mockupRanges == [[1,5]]' > /dev/null \
    || fail "the draft preview lost the standalone issue's mockup lines"
  PFID=$PCID pf_round '[]'
  loop plan preflight "$PCID" || fail "preflight refused the standalone draft"
  out=$(loop plan file "$PCID" 2>&1) && [[ $out == *"1 issue held, mockup stored"* ]] \
    && jq -se 'map(.number) == [100101]' "$STUB/filed" > /dev/null && [ ! -e "$STUB/subs" ] \
    && jq -e '.held == [100101]' "$ST/control.json" > /dev/null && cmp -s "$ST/mockups/100101.html" "$T/$CASE/ui.html" \
    || fail "expected one held issue with the approved mockup and no sub-issue: $out"
}
# A child at split.doneWhen used to prevent the draft from saving an otherwise valid batch.
t_planchaindraftsize() {
  pl_setup_nohost; pf_bodies
  tune '.split.doneWhen = 2' || fail "split.doneWhen could not be set"
  pc_draft "$PFB2"$'\n- It is read again.' "$PFB3"
  # The draft command returns before the runner saves the batch.
  pl_wait "$PCID" 'done'
  jq -e '.issues[1].body | endswith("- It is read again.")' "$ST/plans/$PCID/artifacts/decision/batch" > /dev/null \
    || fail "the draft did not save the child at split.doneWhen"
}
# Issue 3262. Bug it catches: `plan resume` of a draft that failed a check of its filing ran the turn again with the
# same message and no reason, so the planner made the same fault again (the talk kept no message for the new run).
# The resumed turn's message, a user line of run 3, gives the reason before the draft's message; the planner's next
# answer passes the check, and the draft ends done.
t_planchaindraftwhy() {
  local w t
  pl_setup_nohost; pf_bodies
  pc_draftbad "${PFB2/Store the plan batch./it is not kept.}" "$PFB3" 'the draft fails a check of its filing: '* 'with a plan item in no body'
  w=$(pl_rec "$PCID" .reason)
  pl_draft "$(jq -cn --arg a "$PFB1" --arg b "$PFB2" --arg c "$PFB3" '[{title: "Plan stepper", body: $a}, {title: "Plan batch store", body: $b}, {title: "Start button", body: $c}]')"
  loop plan resume "$PCID" || fail "plan resume failed"
  pl_wait "$PCID" 'done'
  t=$(jq -r 'select(.run == 3 and .role == "user") | .text' "$ST/plans/$PCID/messages.jsonl")
  [[ $t == "Your last draft failed this check: ${w%.}. Write the plan and its issues again so that this check passes."$'\n\nWrite the plan and its issues from the decisions'* ]] \
    || fail "the resumed draft's talk line did not give the failed run's reason before the draft's message: $t"
  grep -qF "Your last draft failed this check: ${w%.}." "$STUB/pl-prompt" || fail "the planner was not given the reason: $(cat "$STUB/pl-prompt")"
  [ -f "$ST/plans/$PCID/artifacts/decision/batch" ] || fail "the draft after the reason did not save its batch: $(pl_rec "$PCID" .)"
}
# <issue 3 body> [plan or resume]: a draft answer of PFB1, PFB2 and that body, then `plan draft` (or `plan resume`), and
# waits for the turn's end, failed or done.
pc_formturn() {
  pl_draft "$(jq -cn --arg a "$PFB1" --arg b "$PFB2" --arg c "$1" '[{title: "Plan stepper", body: $a}, {title: "Plan batch store", body: $b}, {title: "Start button", body: $c}]')"
  loop plan "${2:-draft}" "$PCID" || fail "plan ${2:-draft} failed"
  # Polled: the turn runs in plango()'s detached background runner, which the case cannot join; a direct call cannot
  # show the filing check's verdict on the runner's saved answer, which is what this case reads.
  wait_until "pl_ended '$PCID'" "pl_rec '$PCID' ." || fail "the draft turn never ended"
}
# Issue 3265. Bug it catches: the draft's message gave few of the filing checks' rules of form, so each draft met the
# next check (a live plan failed 6 drafts in a row). The mockup draws the heading "Saved plans" and the button "Start".
# The draft's prompt must hold the text of lib/plan-issue-form.md after the draft's message. A draft with each of 5
# faults in turn (plan draft, then plan resume after each failure, as a planner meets them) must end failed with a
# reason in the words of a rule that the file gives too. Last, a draft whose UI part is the file's example ends done.
t_planchainform() {
  local form ex b3 f k p
  local -a bad=() says=()
  pl_setup_nohost; pf_bodies
  form=$(<"$SRC/lib/plan-issue-form.md") && [ "${#form}" -le 6000 ] || fail "the rules of form could not be read, or are over 6,000 characters: ${#form}"
  pc_restore picked
  printf '%s\n' '<html>' '<body>' '<h1>Saved plans</h1>' '<button>Start</button>' '<p>a plan</p>' '</body></html>' > "$T/$CASE/ui.html" || fail "the mockup could not be written"
  loop plan artifact "$PCID" mockup v1 "$T/$CASE/ui.html" > /dev/null || fail "mockup v1 could not be stored"
  # The UI part's form lines are the file's own example, taken from it.
  ex=$(sed -n '/^## Example of a part/,$p' <<<"$form" | sed -n '/^```text$/,/^```$/{/^```/d;p}')
  [[ $ex == *'Mockup lines:'* ]] || fail "the rules of form have no example of a part: $ex"
  b3=$'## Cause\nNo start: Draw the start button.\n\nBenefit: a plan can start.\n\n'"$ex"
  bad=("$b3" "${b3/'Mockup lines: M1-6'/'Mockup lines: M1-M6'}" "${b3/$'- "Saved plans": no action\n'/}"
    "${b3/'A test clicks "Start" and sees'/'A test sees "Start" and'}" "${b3/$'## Data\n- the plan batch (M3-M4): written by part 2; read again: page load only\n'/}")
  says=('names no item of the plan by its exact text' 'M<a>-<b> or M<a>' 'is the label of no "## Controls" bullet' 'no "## Done when" bullet operates it' 'names no writer')
  # Fault 1 is in the plan: a "## Not filed" bullet that is no item of it.
  cp "$T/$CASE/plan.md" "$T/$CASE/plan.good" && printf '\n## Not filed\n- Export the plans as CSV.\n' >> "$T/$CASE/plan.md" || fail "the plan could not be written"
  for k in 0 1 2 3 4; do
    p=draft; [ "$k" = 0 ] || p=resume
    pc_formturn "${bad[k]}" "$p"
    [ "$k" != 0 ] || { cp "$T/$CASE/plan.good" "$T/$CASE/plan.md" || fail "the plan could not be put back"
      [[ $(<"$STUB/pl-prompt") == *'from the decisions as chosen'*$'\n\n'"$form"* ]] || fail "the draft's prompt did not hold the rules of form after its message: $(cat "$STUB/pl-prompt")"; }
    f=$(pl_rec "$PCID" .reason)
    [ "$(pl_rec "$PCID" .state)" = failed ] && [[ $f == 'the draft fails a check of its filing: '*"${says[k]}"* && $form == *"${says[k]}"* ]] \
      || fail "draft $((k + 1)) did not fail with a reason that says \"${says[k]}\", or the rules of form do not say it: $(pl_rec "$PCID" .)"
  done
  pc_formturn "$b3" resume
  [ "$(pl_rec "$PCID" .state)" = 'done' ] && [ -f "$ST/plans/$PCID/artifacts/decision/batch" ] \
    || fail "a draft written by the example of the rules of form did not pass the filing's checks: $(pl_rec "$PCID" .)"
}
# Bug it catches: Update mockup v1 gave the planner the newer v2 page instead.
t_planchainmockpick() {
  pl_setup_nohost
  pc_restore started
  printf '<html><body><p>page %s</p></body></html>\n' one > "$T/$CASE/v1" && printf '<html><body><p>page %s</p></body></html>\n' two > "$T/$CASE/v2" \
    || fail "the pages could not be written"
  loop plan artifact "$PCID" mockup v1 "$T/$CASE/v1" > /dev/null \
    && loop plan artifact "$PCID" mockup v2 "$T/$CASE/v2" > /dev/null || fail "the mockups could not be stored"
  touch "$STUB/pl-read"
  printf '<!-- From: a.txt --><html><body><p>page one, larger</p></body></html>\n' > "$STUB/pl-answer" \
    && printf 'Update mockup v1 (Desktop, light theme) from these open pins:\n- #1 on "page one": make it larger\n' > "$T/$CASE/pins" || fail "the turn could not be written"
  loop plan mockup "$PCID" "$T/$CASE/pins" || fail "plan mockup failed"
  pl_wait "$PCID" 'done'
  grep -qF '### mockup/v1' "$STUB/pl-prompt" && grep -qF '<p>page one</p>' "$STUB/pl-prompt" && ! grep -qF '<p>page two</p>' "$STUB/pl-prompt" \
    || fail "the pins turn on v1 was not given v1's page alone: $(cat "$STUB/pl-prompt")"
}
# Issue 3241, W7. Bug it catches: Accept into plan saved the disposition in the round alone, so the next planner turn
# was never told of the finding and the owner had to say it again; then a second review round, with no planner turn
# between, hid the accept of round 1, as the prompt read the latest round alone. A finding deferred is not accepted:
# it stays out; once a planner turn has had the finding, the next turn is not given it again.
t_planchainaccepted() {
  local had_now=${CONVEYOR_NOW+1} old_now=${CONVEYOR_NOW:-} last_ts
  pc_setup
  pc_restore picked
  # Valid plan and batch artifacts without a setup-only draft turn (no draftOf, so planbatchfresh() is true).
  pf_batch_write "$PFB2" "$PFB3" '.mockup = "v1"'
  loop plan artifact "$PCID" decision plan "$T/$CASE/plan.md" > /dev/null \
    && loop plan artifact "$PCID" decision batch "$T/$CASE/batch.json" > /dev/null || fail "the plan and batch could not be stored"
  PFID=$PCID pf_round '[{"id": "F-1", "seat": 1, "severity": "P1", "title": "No undo of a pick", "detail": "A pick made by mistake cannot be taken back."},
    {"id": "F-2", "seat": 1, "severity": "P2", "title": "Labels too long", "detail": "The labels wrap."}]'
  # Keep the virtual clock at or after the restored checkpoint's last assistant reply, then advance 1 s before
  # dispositions and 1 s again before step 1 so F-1's accept time is strictly between the checkpoint and step 1's reply.
  last_ts=$(jq -rs 'map(select(.role == "assistant") | .time | try fromdateiso8601 catch 0) | max // 0' "$ST/plans/$PCID/messages.jsonl") \
    && [[ $last_ts =~ ^[0-9]+$ ]] || fail "could not read the checkpoint's last assistant timestamp: $last_ts"
  export CONVEYOR_NOW=$((EPOCHSECONDS > last_ts ? EPOCHSECONDS : last_ts))
  trap 'trap - RETURN; if [ -n "$had_now" ]; then export CONVEYOR_NOW=$old_now; else unset CONVEYOR_NOW; fi' RETURN
  clock_advance 1 || fail "could not advance the clock before dispositions"
  # An accept marks the round stale with staleBy "accept"; the round still takes more dispositions.
  loop plan decide "$PCID" F-2 defer --round 1 > /dev/null && loop plan decide "$PCID" F-1 accept --round 1 > /dev/null || fail "the dispositions could not be recorded"
  loop plan review "$PCID" --seat claude,claude-sonnet-5-5,high,arch --judge claude,claude-sonnet-5-5,high > "$T/$CASE/out" 2>&1 \
    && [ -f "$ST/plans/$PCID/reviews/2/round.json" ] || fail "review round 2 did not run: $(cat "$T/$CASE/out")"
  clock_advance 1 || fail "could not advance the clock before step 1"
  echo 'Go on.' > "$T/$CASE/msg"
  loop plan step "$PCID" "$T/$CASE/msg" || fail "plan step failed"
  pl_wait "$PCID" 'done'
  grep -qF '### Round 1, F-1 (P1): No undo of a pick' "$STUB/pl-prompt" && grep -qF 'A pick made by mistake cannot be taken back.' "$STUB/pl-prompt" \
    && ! grep -qF 'Labels too long' "$STUB/pl-prompt" || fail "the turn after round 2 was not given round 1's accepted finding F-1 alone: $(cat "$STUB/pl-prompt")"
  loop plan step "$PCID" "$T/$CASE/msg" || fail "the second plan step failed"
  pl_wait "$PCID" 'done'
  ! grep -qF 'No undo of a pick' "$STUB/pl-prompt" || fail "a turn after the one that had F-1 was given it again: $(cat "$STUB/pl-prompt")"
}

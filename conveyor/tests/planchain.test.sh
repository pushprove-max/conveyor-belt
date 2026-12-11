#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: one plan taken through each `conveyor.sh plan` step, from its start to a preflight that passes, with a
# stand-in at the place of the model alone. Each step is the real command: no file of the plan is written here.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# pf_bodies: a good plan (plan.md) and the bodies PFB1 to PFB3 of its 3 issues, which the filing's checks take.
. "$(dirname "${BASH_SOURCE[0]}")/helpers/planfile.sh"
# pl_setup: a main with no issue and the stand-in for the CLIs, which answers with what $STUB/pl-answerer prints;
# pl_wait: waits for a turn's runner, which lives on after the command that started it; pl_draft: a draft answer.
. "$(dirname "${BASH_SOURCE[0]}")/helpers/plan.sh"

# <id>: the plan's entry in `plan list`.
pc_list() { loop plan list | jq -c --arg id "$1" '.[] | select(.id == $id)'; }
# The setup of a chain case (pl_setup, pf_bodies) and the stand-in's answers by the kind of run: a reviewer gets
# {"findings": []}, the Judge {"verdicts": []}; a planner turn is read by its last owner message: "Give me the
# choices." gets two decision blocks (D-01 and D-02, A and B each, no choice), a message that starts "Draw" an HTML
# page of 5 lines with the button Start and the message in it (so two mockup turns give two pages), the draft's message
# a plan block of plan.md and an issues block of PFB1 to PFB3, and any other a plain answer with no block.
pc_setup() {
  local d
  pl_setup; pf_bodies
  for d in D-01 D-02; do
    printf '```decision\n'
    jq -cn --arg id "$d" '{id: $id, title: "Store \($id)", summary: "Where the plan keeps it.", category: "data",
      options: [{id: "A", name: "Files", summary: "One file each.", pros: "plain", cons: "many files"},
        {id: "B", name: "SQLite", summary: "One database.", pros: "one file", cons: "a library"}],
      comparison: [["Files on disk", "many", "one"]], recommended: "A"}'
    printf '```\n'
  done > "$STUB/pl-ans-decision" || fail "the decision answer could not be written"
  pl_draft "$(jq -cn --arg a "$PFB1" --arg b "$PFB2" --arg c "$PFB3" '[{title: "Plan stepper", body: $a}, {title: "Plan batch store", body: $b}, {title: "Start button", body: $c}]')" "$STUB/pl-ans-draft"
  # stub: the answer of the stand-in CLI (helpers/plan.sh) by the kind of run, from its prompt; the stand-in alone
  # gives one fixed answer to each run
  cat > "$STUB/pl-answerer" <<'EOF'
#!/usr/bin/env bash
p=$(cat)
case $p in
  'You are reviewer'*) echo 'No flaw. {"findings": []}'; exit 0 ;;
  'You are the Judge'*) echo '{"verdicts": []}'; exit 0 ;;
esac
m=${p##*$'## The owner\n\n'}
case $m in
  'Give me the choices.'*) cat "$STUB/pl-ans-decision" ;;
  Draw*) printf 'Here is the page.\n<html>\n<body>\n<button>Start</button>\n<p>%s</p>\n</body></html>\n' "${m%%$'\n'*}" ;;
  'Write the plan and its issues'*) cat "$STUB/pl-ans-draft" ;;
  *) echo 'Noted.' ;;
esac
EOF
  chmod +x "$STUB/pl-answerer" || fail "the answerer could not be made"
  echo 'We need a store for plans.' > "$STUB/pl-msg"
  echo 'Give me the choices.' > "$STUB/pl-choices"
  echo 'Draw the page.' > "$STUB/pl-draw1"
  echo 'Draw it again, with the plan.' > "$STUB/pl-draw2"
  echo 'Thanks, that is all.' > "$STUB/pl-thanks"
}
# <pick: 1 to pick each decision, "" for none>: start, step and the picks (or none), then two mockup turns. Sets
# PCID to the plan's id.
pc_front() {
  PCID=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  pl_wait "$PCID" 'done'
  loop plan step "$PCID" "$STUB/pl-choices" || fail "plan step failed"
  pl_wait "$PCID" 'done'
  [ "$(pc_list "$PCID" | jq -c '[.decisionNames, (.decisions | map([(.options | length), .chosen]))]')" = '[["D-01","D-02"],[[2,null],[2,null]]]' ] \
    || fail "the step did not save the 2 decisions of its answer, each with 2 options and no choice: $(pc_list "$PCID" | jq -c .decisions)"
  if [ -n "$1" ]; then
    loop plan pick "$PCID" D-01 B > /dev/null && loop plan pick "$PCID" D-02 A > /dev/null || fail "plan pick failed"
  fi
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
  loop plan draft "$PCID" || fail "plan draft failed"
  pl_wait "$PCID" 'done'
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
  pc_front ''
  n=$(jq .run "$ST/plans/$PCID/plan.json")
  out=$(loop plan draft "$PCID" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"each decision needs a choice first"*"(plan pick)"* ]] && [ "$(jq .run "$ST/plans/$PCID/plan.json")" = "$n" ] \
    && [ "$(pc_list "$PCID" | jq -c '[.batch, .batchFresh]')" = '[null,false]' ] \
    || fail "a draft with no pick was not refused with the text that asks for a choice, or ran (exit $rc): $out"
}

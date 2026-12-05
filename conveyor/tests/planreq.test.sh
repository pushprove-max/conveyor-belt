#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#2911): which build sessions must write a plan before they edit (planneed(), lib/modelpick.sh), the
# plan section of the build brief (planbrief(), lib/prompts.sh), and what a build session is given for it
# (buildsession(), lib/decision.sh; session1() and builder(), lib/session.sh; cardbuild(), lib/card.sh):
# CONVEYOR_PLAN_REQUIRED, a stale plan removed before each fresh try, a warm resume's plan kept, no plan for a repair or
# a fix, and the same tool flags whatever the value.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bugs caught: a small card on its first try was made to plan (one more turn on every small card); a medium, large or
# pipeline issue, or a retried card, was not; and the size was read only with the rule Pick settings on or in shadow,
# so with it off (setup's default, never changed here) no card planned. Issue 7 is small code, 8 names a pipeline
# file, 9 is medium and 12 large (split.doneWhen 3: 3 and 6 Done-when items); 10 is small with a retried line of its
# issue (`retry` moved it there), and 7 again resumes a blocked card (resumeplan()'s from). Bug caught too: a small
# card with no GitHub issue (0), given back of a blocked card that kept no patch (its entry's was, testcardwas()), did
# not plan, as only the retried lines of a GitHub issue were read; c8-0, never given back, still does not. Bug caught
# too: a small main-red fix card that `retry` gave back (redpick() keeps the card it replaces in its main-red entry's
# was, redwas()), c11-0, did not plan, as only testcardwas() was read; c12-0, its entry with no was, still does not.
t_planneed() {
  setup "[$(issue 7 2026-01-01 | jq -c '.body = "Change src/a.js."'),$(issue 8 2026-01-01 | jq -c '.body = "Change conveyor/lib/run.sh."'),$(issue 9 2026-01-01 | jq -c '.body = "Change src/a.js.\n\nDone when:\n- one\n- two\n- three"'),$(issue 10 2026-01-01 | jq -c '.body = "Change src/a.js."'),$(issue 12 2026-01-01 | jq -c '.body = "Change src/a.js.\n\nDone when:\n- one\n- two\n- three\n- four\n- five\n- six"')]"
  tune '.split.doneWhen = 3 | .pipelineFiles = ["conveyor/lib/"]'
  jq -cn '{card: "c0-10", issue: 10, step: "blocked", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: "tests failed"}' > "$ST/retried.jsonl"
  jq -cn '{cards: [{card: "c9-0", was: ["c5-0"]}, {card: "c8-0"}]}' > "$STUB/tacards.json"
  jq -cn '{reds: [{sha: "a1", card: "c11-0", was: ["c3-0"]}, {sha: "b2", card: "c12-0"}]}' > "$STUB/mainred.json"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'for n in 7 8 9 12 10; do printf "%s %s\n" "$n" "$(planneed "$(gh issue view "$n" --json number,title,body,labels)" "$n" "" "c1-$n")"; done
    echo "7-resumed $(planneed "$(gh issue view 7 --json number,title,body,labels)" 7 c0-7 c1-7)"
    TACARDS=$STUB/tacards.json MAINRED=$STUB/mainred.json; for c in c9-0 c8-0 c11-0 c12-0; do echo "$c $(planneed "{\"number\":0,\"title\":\"t\",\"body\":\"Change src/a.js.\",\"labels\":[]}" 0 "" "$c")"; done'
  [ "$(cat "$T/$CASE/run.out")" = $'7 0\n8 1\n9 1\n12 1\n10 1\n7-resumed 1\nc9-0 1\nc8-0 0\nc11-0 1\nc12-0 0' ] \
    || fail "planneed() of a small, a pipeline, a medium, a large, a retried small, a resumed small issue, of a given-back and a first small card with no issue, and of a given-back and a first small main-red fix card is not 0 1 1 1 1 1 1 0 1 0: $(cat "$T/$CASE/run.out")"
}

# Bugs caught: the plan section was given to a build that needs no plan (the hook does not ask for one, so the
# session spent a turn on it), or it did not name the file the hook reads, $CONVEYOR_BRIEFS/plan.
t_planbrief() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'printf "[%s]\n" "$(planbrief 0 /w/c7)" "$(planbrief "" /w/c7)"; planbrief 1 /w/c7'
  [ "$(sed -n 1,2p "$T/$CASE/run.out")" = $'[]\n[]' ] || fail "planbrief 0 or no value printed a plan section: $(cat "$T/$CASE/run.out")"
  grep -qxF '# Write your plan before you edit' "$T/$CASE/run.out" && grep -qF 'write your plan to the file /w/c7.briefs/plan,' "$T/$CASE/run.out" \
    || fail "planbrief 1 does not give the plan section that names /w/c7.briefs/plan: $(cat "$T/$CASE/run.out")"
}

# Three build sessions of card c7, from an engine whose own environment holds CONVEYOR_PLAN_REQUIRED=1, each with a
# stale plan in the briefs folder first. The $STUB/build line of each try: the CONVEYOR_PLAN_REQUIRED it was given
# and the plan it found. The session with plan 1 writes its plan on its first try, which the model API refuses after
# it names its session; the next try resumes that session (a warm resume), and the API refuses it too, so the third
# try starts from nothing (apitries(), lib/session.sh) and makes a change.
# Bugs caught: a fresh build kept an earlier session's plan, so the hook let it edit with no plan of its own; a try
# that starts again from nothing after two API refusals kept the plan of the refused try (the plan was removed only
# before the first try); a warm resume lost its plan and had to write it again; a session with plan 0, or a repair
# with none given (mutsession()), kept the value the engine inherited, 1; and the value changed the session's tool
# flags (--tools, --disallowedTools), which breaks the prompt cache.
t_planbuild() {
  setup "[$(issue 7 2026-01-01)]"; tune '.tunables.apiPause = 0.02'; fx_wt : b.txt one
  # shellcheck disable=SC2016 # expanded by the stub's shell, in the worktree
  printf '%s\n' 'printf "%s %s\n" "${CONVEYOR_PLAN_REQUIRED-unset}" "$(cat "$CONVEYOR_BRIEFS/plan" 2>/dev/null || echo none)" >> "$STUB/plans"' \
    'case $(wc -l < "$STUB/sessions") in 1 | 2) [ "$(wc -l < "$STUB/sessions")" != 1 ] || echo mine > "$CONVEYOR_BRIEFS/plan"; echo "{\"type\":\"assistant\",\"session_id\":\"0aa1-b2\"}"' \
    '  echo "{\"type\":\"result\",\"session_id\":\"0aa1-b2\",\"is_error\":true,\"result\":\"API Error: 503 Service Unavailable\",\"usage\":{\"input_tokens\":3,\"cache_creation_input_tokens\":0,\"cache_read_input_tokens\":0,\"output_tokens\":1}}"; exit 1 ;; esac; echo two >> a.txt' > "$STUB/build"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'export CONVEYOR_PLAN_REQUIRED=1; mkdir -p "$FXWT.briefs"
    for p in 1 0 ""; do echo stale > "$FXWT.briefs/plan"; buildsession c7 7 "$FXWT" "Build the issue." $p > /dev/null || echo "plan $p failed"; done'
  [ "$(cat "$STUB/plans" 2>&1)" = $'1 none\n1 mine\n1 none\n0 none\n0 stale' ] \
    || fail "the tries with plan 1 (fresh, its warm resume, fresh after two API refusals), then the builds with plan 0 and none, were not given 1 1 1 0 0 and plans none mine none none stale: $(cat "$STUB/plans" 2>&1) / $(cat "$T/$CASE/run.out")"
  sed -n 2p "$STUB/sessions" | grep -q -- '--resume 0aa1-b2 ' && ! sed -n 3p "$STUB/sessions" | grep -q -- --resume \
    || fail "the second try of the build with plan 1 did not resume the refused session, or the third did: $(cat "$STUB/sessions")"
  [ "$(sed -n 1p "$STUB/sessions")" = "$(sed -n 4p "$STUB/sessions")" ] && grep -q -- '--disallowedTools ' "$STUB/sessions" \
    || fail "the build with plan 1 did not run with the same arguments as the one with plan 0: $(cat "$STUB/sessions")"
}

# The bug card c7 of a medium issue (one Done-when item, split.doneWhen 1) built by cardbuild() (lib/card.sh), as card()
# calls it: its new test passes on main's code too, so it goes back to its build (the rebuild, BUGBUILD) once, and
# is blocked when the test still passes. Each build writes its plan; mutsession() (lib/mutate.sh) is a stand-in that
# keeps the plan sections of the prompt it is given, the one its repair session would run on.
# Bugs caught: the rebuild kept the first build's plan, so the hook let it edit with no plan of its own, or it ran
# with no plan section or with CONVEYOR_PLAN_REQUIRED 0; and the repair after a weak mutation score was told to write a
# plan while it runs with CONVEYOR_PLAN_REQUIRED 0.
t_planrebuild() {
  setup '[]'; tune '.split.doneWhen = 1'
  local ISSUE
  # shellcheck disable=SC2034 # ISSUE is read in fx_in's shell
  ISSUE=$(issue 7 2026-01-01 bug | jq -c '.body = "Change a.txt.\n\nDone when:\n- a.txt has two lines"')
  # shellcheck disable=SC2016 # expanded by the stub's shell, in the worktree
  printf '%s\n' 'echo "${CONVEYOR_PLAN_REQUIRED-unset} $(cat "$CONVEYOR_BRIEFS/plan" 2>/dev/null || echo none) $(grep -c "^# Write your plan before you edit$" "$STUB/brief")" >> "$STUB/plans"' \
    'echo mine > "$CONVEYOR_BRIEFS/plan"; echo two >> a.txt; printf "%s\n" "grep -qx one a.txt" > a.test.sh' > "$STUB/build"
  echo 'bash a.test.sh' > "$STUB/mainrun-cmd"
  FXWT=$T/$CASE/cards/c7; git -C "$R" worktree add -q --detach "$FXWT" || fail "the card's worktree could not be made"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'mutsession() { grep -c "^# Write your plan before you edit$" <<<"$4" >> "$STUB/mutplans"; printf "%s\n" "$7"; }
    c=c7 n=7 br="" mode="" from="" wt=$FXWT issue=$ISSUE sprompt=brief sf="" go=end plan=0; cardbuild; echo "go $go"'
  [ "$(cat "$STUB/plans" 2>&1)" = $'1 none 1\n1 none 1' ] \
    || fail "the build and the rebuild of a medium bug card were not each given CONVEYOR_PLAN_REQUIRED 1, no plan and one plan section: $(cat "$STUB/plans" 2>&1) / $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/mutplans" 2>&1)" = $'0\n0' ] \
    || fail "the prompt of the repair after the build or the rebuild held a plan section: $(cat "$STUB/mutplans" 2>&1)"
}

# The card c7 of a small issue (no Done-when items, one file) on its first try, built by cardbuild() (lib/card.sh) as
# card() calls it; mutsession() is a stand-in that fails, so the card stops after its one build.
# Bug caught: cardbuild() made every card plan (CONVEYOR_PLAN_REQUIRED 1 or a plan section for a small first-try
# card, one more turn on every small card), which the medium cards of t_planrebuild and t_plancard and planneed() alone cannot show.
t_plansmall() {
  setup '[]'
  local ISSUE
  # shellcheck disable=SC2034 # ISSUE is read in fx_in's shell
  ISSUE=$(issue 7 2026-01-01 | jq -c '.body = "Change a.txt."')
  # shellcheck disable=SC2016 # expanded by the stub's shell, in the worktree
  echo 'echo "${CONVEYOR_PLAN_REQUIRED-unset} $(grep -c "^# Write your plan before you edit$" "$STUB/brief")" >> "$STUB/plans"; echo two >> a.txt' > "$STUB/build"
  FXWT=$T/$CASE/cards/c7; git -C "$R" worktree add -q --detach "$FXWT" || fail "the card's worktree could not be made"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'export CONVEYOR_PLAN_REQUIRED=1; mutsession() { echo "repair stand-in"; return 1; }
    c=c7 n=7 br="" mode="" from="" wt=$FXWT issue=$ISSUE sprompt=brief sf="" go=end plan=1; cardbuild; echo "plan $plan"'
  [ "$(cat "$STUB/plans" 2>&1)" = '0 0' ] && grep -qx 'plan 0' "$T/$CASE/run.out" \
    || fail "the build of a small first-try card was not given CONVEYOR_PLAN_REQUIRED 0 and no plan section: $(cat "$STUB/plans" 2>&1) / $(cat "$T/$CASE/run.out")"
}

# Bug caught: the plan was computed but never given: a medium card (one Done-when item, split.doneWhen 1) built with
# CONVEYOR_PLAN_REQUIRED 0, or with no plan section in its brief, with the rule Pick settings off; or its fix session,
# after the review's NO-GO, ran with CONVEYOR_PLAN_REQUIRED 1 or was told to write a plan.
t_plancard() {
  setup "[$(issue 7 2026-01-01 | jq -c '.body = "Change a.txt.\n\nDone when:\n- a.txt has two lines"')]"
  tune '.split.doneWhen = 1'; echo "$NOGO" > "$STUB/review.1"; echo "$GO" > "$STUB/review.2"
  # shellcheck disable=SC2016 # expanded by the stub's shell, in the worktree
  echo 'echo "${CONVEYOR_PLAN_REQUIRED-unset} $(grep -c "^# Write your plan before you edit$" "$STUB/brief")" >> "$STUB/plans"; echo two >> a.txt' > "$STUB/build"
  rulecard 7
  [ "$(cat "$STUB/plans" 2>&1)" = $'1 1\n0 0' ] \
    || fail "the medium card's build was not given CONVEYOR_PLAN_REQUIRED 1 and one plan section, and its fix 0 and none: $(cat "$STUB/plans" 2>&1) / $(st .step | tr '\n' ' ')"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/planfile.sh"

# Filing used to stamp the digest but leave no private copy for the card.
t_planstored() {
  setup '[]'
  pf_bodies
  local f=$T/$CASE/store.md h
  printf '%s\n' '- Store the plan batch.' > "$f"
  loop planissues "$f" Store "$PFB2" || fail "filing failed"
  h=$(p_sha256 < "$f")
  cmp "$f" "$ST/plans-filed/${h:0:12}.md" && [[ $(ls -ld "$ST/plans-filed/${h:0:12}.md") == -rw-------* ]] || fail "missing or exposed plan"
}

# A plan filed without sub-issues left its umbrella open after both children landed.
t_planumbrella() {
  setup '[]'
  pf_bodies
  local f=$T/$CASE/one.md rc=0
  echo '- Umbrella of the plan stepper.' > "$f"
  loop planissues "$f" --umbrella "Plan stepper" "$PFB1" || rc=$?
  [ "$rc" = 2 ] && [ ! -e "$STUB/filed" ] || fail "single umbrella filed or wrong exit $rc"
  loop planissues "$f" "Plan stepper" "$PFB1" || fail "could not file the parent"
  loop planissues "$T/$CASE/plan.md" --mockup "$T/$CASE/ui.html" --umbrella --filed 100101 \
    "Plan stepper" "$PFB1" "Plan batch store" "$PFB2" "Start button" "$PFB3" || fail "umbrella filing failed"
  [ "$(paste -sd, "$STUB/subs")" = '100101 100102,100101 100103' ] || fail "children missing from the original parent"
  touch "$STUB/list-filed"
  landed 100102 >> "$ST/cards.jsonl"
  landed 100103 >> "$ST/cards.jsonl"
  fx_in 'umbrellas "$(asked)"'
  [ "$(cat "$STUB/closed")" = 100101 ] || fail "umbrella stayed open: $(cat "$T/$CASE/run.out")"
}

# The shared build and review prompt lost the plan. A fenced example must not block an older issue.
t_planattach() {
  local h body
  h=$(p_sha256 <<<"approved")
  body="Plan: approved.md ${h:0:12}"$'\n~~~\nPlan: example.md 000000000000\n~~~'
  setup "$(issue 7 2026-01-01 | jq -cs --arg b "$body" '.[0].body += ("\n" + $b)')"
  mkdir -p "$ST/plans-filed"
  echo wrong > "$ST/plans-filed/000000000000.md"
  # shellcheck disable=SC2016 # Read the shared prompt at the handoff to cardbuild.
  fx_in 'cd "$R" || exit 1
    cardbuild() { echo "$sprompt" > "$wt.prompt"; }
    block() { echo "$4" > "$3.reason"; }
    card c1 7
    h=$(p_sha256 <<<"approved")
    echo approved > "$FILEDPLANS/${h:0:12}.md"
    card c2 7
    cmp "$CARDS/c2.plan.md" - <<<"approved" || exit 2
    tidy "$CARDS/c2"
    mkdir "$CARDS/c4.plan.md" || exit 3
    card c4 7
    echo changed > "$FILEDPLANS/${h:0:12}.md"
    card c3 7'
  local w=$T/$CASE/cards
  [ -s "$w/c1.prompt" ] && ! grep -qF '.plan.md' "$w/c1.prompt" || fail "legacy card blocked or given a plan: $(cat "$w/c1.reason")"
  grep -Fxq "Plan (the approved spec): $w/c2.plan.md" "$w/c2.prompt" || fail "plan missing from the brief"
  [ ! -e "$w/c2.plan.md" ] || fail "tidy left the plan behind"
  grep -Fxq "brief: plan ${h:0:12} changed" "$w/c4.reason" && [ ! -e "$w/c4.prompt" ] || fail "build started after a failed copy"
  grep -Fxq "brief: plan ${h:0:12} changed" "$w/c3.reason" && [ ! -e "$w/c3.prompt" ] || fail "changed plan reached the build"
}

# A failed size read silently waived planning.
t_planneederror() {
  setup "$(issue 7 2026-01-01 | jq -s .)"
  # shellcheck disable=SC2016 # Stop at the next build step if cardbuild ignores the failure.
  fx_in 'cd "$R" || exit 1
    cardgroup() { return 1; }
    planneed "{}" 7 "" c7 && exit 2
    redbrief() { exit 3; }
    block() { echo "$4"; }
    card c7 7'
  grep -q "^build: .*could not read the issue.s size" "$T/$CASE/run.out" || fail "build allowed edits without a size: $(tail "$T/$CASE/run.out")"
}

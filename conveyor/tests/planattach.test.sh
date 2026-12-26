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
  # The first read starts the whole-feature review. Only a later read can close the parent.
  fx_in 'asked && wait "$wrpid" && asked'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/closed")" = 100101 ] || fail "umbrella stayed open: $(cat "$T/$CASE/run.out")"
}

# Review needs the plan and blocked findings, but not earlier attempts or builder instructions.
t_planattach() {
  local h body
  h=$(p_sha256 <<<"approved")
  body="Plan: approved.md ${h:0:12}"$'\n~~~\nPlan: example.md 000000000000\n~~~'
  setup "$(issue 7 2026-01-01 | jq -cs --arg b "$body" '.[0].body += ("\n" + $b)')"
  mkdir -p "$ST/plans-filed"
  echo wrong > "$ST/plans-filed/000000000000.md"
  # shellcheck disable=SC2016 # Read both prompts at the handoff to cardbuild.
  fx_in 'cd "$R" || exit 1
    attempts() { echo "Previous build attempt"; }
    healsbrief() { echo "Open healing finding"; }
    lintbrief() { echo "# Lint"; }
    cardbuild() {
      if [ "$c" = c2 ]; then
        decidedpart() { printf "\nOwner chose the plan"; }
        redbrief "$c" "$n" "$br"
      fi
      echo "$sprompt" > "$wt.prompt"
      echo "$rprompt" > "$wt.reviewprompt"
    }
    block() { echo "$4" > "$3.reason"; }
    card c1 7
    h=$(p_sha256 <<<"approved")
    echo approved > "$FILEDPLANS/${h:0:12}.md"
    testskipon() { return 0; }
    printf "%s\n" "[P1] page.sh:1 Broken link" "VERDICT: NO-GO" > "$CARDS/c2.review"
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
  local build review part
  build=$(<"$w/c2.prompt")
  review=$(<"$w/c2.reviewprompt")
  [[ $review == "# Rules"* && ${review%%Conveyor card c2.*} == "${build%%Conveyor card c2.*}" ]] || fail "different rules prefixes"
  # The shared rules mention the Precheck and Lint headings even when the sections are absent.
  build=${build#*Conveyor card c2. }
  review=${review#*Conveyor card c2. }
  for part in "Plan (the approved spec): $w/c2.plan.md" "# Issue #7" "Owner chose the plan" "[P1] page.sh:1 Broken link" "Open healing finding" "the rule Skip the Test step is on"; do
    [[ $build == *"$part"* && $review == *"$part"* ]] || fail "prompt lost $part"
  done
  for part in "Make the change this issue asks" "Run only the tests your change touches" "Never wait on one command" "Previous build attempt" "# Commit trailers" "# Precheck" "# Lint"; do
    [[ $build == *"$part"* && $review != *"$part"* ]] || fail "builder-only text in wrong prompt: $part"
  done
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

# Bug it catches: planneed() returned 0 for small code issues, skipped retry overrides on small docs or issue 0, or
# planbrief() omitted ## Reuse guidance from the pre-edit plan brief.
t_planneedgroups() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the default pack loaded
  fx_in 'cd "$R" || exit 1
    sc=$(jq -cn "{number:10,title:\"Fix parser\",body:\"Change src/a.sh.\",labels:[]}")
    sdl=$(jq -cn "{number:11,title:\"Update guide\",body:\"Clarify setup.\",labels:[{name:\"documentation\"}]}")
    sdf=$(jq -cn "{number:12,title:\"Update docs\",body:\"Update docs/guide.md and README.md.\",labels:[]}")
    md=$(jq -cn "{number:13,title:\"Big docs\",body:(\"Update docs/guide.md.\n\" + (\"x\" * 3200)),labels:[{name:\"documentation\"}]}")
    [ "$(cardgroup "$sc")" = "small code" ] && [ "$(planneed "$sc" 10 "" c10)" = 1 ] || exit 11
    [ "$(cardgroup "$sdl")" = "small docs" ] && [ "$(planneed "$sdl" 11 "" c11)" = 0 ] || exit 12
    [ "$(cardgroup "$sdf")" = "small docs" ] && [ "$(planneed "$sdf" 12 "" c12)" = 0 ] || exit 13
    [ "$(planneed "$sdl" 11 c-prev c11)" = 1 ] || exit 14
    echo "{\"card\":\"c-old\",\"issue\":12,\"step\":\"blocked\",\"time\":\"2026-01-01T00:00:00Z\"}" >> "$ST/retried.jsonl"
    [ "$(planneed "$sdf" 12 "" c12)" = 1 ] || exit 15
    [ "$(cardgroup "$md")" = "medium docs" ] && [ "$(planneed "$md" 13 "" c13)" = 1 ] || exit 16
    mkdir -p "${TACARDS%/*}"
    echo "{\"cards\":[{\"id\":\"t1\",\"card\":\"c0t\",\"was\":[\"c0old\"]}]}" > "$TACARDS"
    [ "$(planneed "$sdl" 0 "" c0t)" = 1 ] || exit 18
    echo "{\"reds\":[{\"card\":\"c0r\",\"was\":[\"c0rold\"]}]}" > "$MAINRED"
    [ "$(planneed "$sdl" 0 "" c0r)" = 1 ] || exit 19
    [ -z "$(planbrief 0 /wt)" ] || exit 20
    pb=$(planbrief 1 /wt)
    [[ $pb == *"# Write your plan before you edit"*"/wt.briefs/plan"*"## Cause"*"## Design"*"## Invariants"*"## Reuse"*"existing files and symbols"*"searches"*"## Tests"* ]] || { echo "$pb"; exit 21; }'
  [ "$RC" = 0 ] || fail "planneed() groups/retries or planbrief() ## Reuse check failed (exit $RC): $(cat "$T/$CASE/run.out")"
  tune '.pipelineFiles = ["conveyor/lib/"]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with pipelineFiles configured
  fx_in 'cd "$R" || exit 1
    sp=$(jq -cn "{number:14,title:\"Touch pipeline\",body:\"Update conveyor/lib/modelpick.sh.\",labels:[{name:\"documentation\"}]}")
    [ "$(cardgroup "$sp")" = "small pipeline" ] && [ "$(planneed "$sp" 14 "" c14)" = 1 ] || exit 17'
  [ "$RC" = 0 ] || fail "planneed() small pipeline check failed (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: cardbuild() did not wire CONVEYOR_PLAN_REQUIRED=1 and planbrief() (with ## Reuse) to a small code
# card's first build and bug-card rebuild, or enabled planning on first-try small docs or fix sessions, or dropped the
# plan file on a resumed build session instead of keeping it.
t_planbuildwire() {
  local issues
  issues=$(jq -cs '
    .[0].body = "Change src/a.sh." | .[0].labels = [{name: "bug"}] |
    .[1].body = "Update docs/guide.md." | .[1].labels = [{name: "documentation"}]' \
    <(issue 7 2026-01-01) <(issue 8 2026-01-01))
  setup "$issues"
  # Record each session call's CONVEYOR_PLAN_REQUIRED, whether the plan existed at start, and its prompt.
  cat > "$STUB/build" <<'EOF'
n=$(($(cat "$STUB/n" 2>/dev/null || echo 0) + 1)); echo "$n" > "$STUB/n"
had=0; [ ! -f "$CONVEYOR_BRIEFS/plan" ] || had=1
printf '%s %s %s\n' "$n" "${CONVEYOR_PLAN_REQUIRED-unset}" "$had" >> "$STUB/planlog"
cp "$STUB/brief" "$STUB/brief-$n"
mkdir -p "$CONVEYOR_BRIEFS" && echo "written-$n" > "$CONVEYOR_BRIEFS/plan"
EOF
  # shellcheck disable=SC2016 # expanded where fx_in runs it, through the real card() -> cardbuild() -> builder() path
  fx_in 'cd "$R" || exit 1
    buildersandbox() { KEEP=(); }
    mutsession() { echo "$7"; }
    checked() { return 0; }
    cardreview() { go=end; }
    bugproofed() {
      if [ -e "$wt.unfixed" ]; then return 0; fi
      BUGWHY="test did not fail on main"; echo "$BUGWHY" > "$wt.unfixed"; return 1
    }
    mkdir -p "$CARDS/c7.briefs" && echo stale > "$CARDS/c7.briefs/plan"
    card c7 7 || exit 11
    # Resumed build keeps existing plan file and CONVEYOR_PLAN_REQUIRED=1.
    echo kept-resume > "$CARDS/c7.briefs/plan"
    PLANREQ=1 ASKRESUME=s-prev session "$CARDS/c7" "resume prompt" >/dev/null || exit 12
    # Fix session stays at CONVEYOR_PLAN_REQUIRED=0 even if inherited as 1, and keeps the plan file.
    echo kept-fix > "$CARDS/c7.briefs/plan"
    CONVEYOR_PLAN_REQUIRED=1 session "$CARDS/c7" "fix prompt" fix fix >/dev/null || exit 13
    # First-try small docs build gets CONVEYOR_PLAN_REQUIRED=0 and no plan brief.
    card c8 8 || exit 14'
  [ "$RC" = 0 ] || fail "plan build/rebuild/resume/fix wiring failed (exit $RC): $(cat "$T/$CASE/run.out")"
  # Calls: 1=c7 first build (req=1, stale removed->had=0), 2=c7 bug rebuild (req=1, fresh try removed->had=0),
  # 3=c7 resumed build (req=1, kept->had=1), 4=c7 fix session (req=0, kept->had=1), 5=c8 small docs (req=0, had=0).
  [ "$(cat "$STUB/planlog")" = $'1 1 0\n2 1 0\n3 1 1\n4 0 1\n5 0 0' ] \
    || fail "unexpected (call, CONVEYOR_PLAN_REQUIRED, had_plan) sequence: $(cat "$STUB/planlog")"
  grep -qF '# Write your plan before you edit' "$STUB/brief-1" && grep -qF '## Reuse' "$STUB/brief-1" \
    || fail "small code first build brief missed planbrief or ## Reuse"
  grep -qF '# Write your plan before you edit' "$STUB/brief-2" && grep -qF '## Reuse' "$STUB/brief-2" \
    || fail "small code bug rebuild brief missed planbrief or ## Reuse"
  ! grep -qF '# Write your plan before you edit' "$STUB/brief-5" \
    || fail "first-try small docs build brief unexpectedly included planbrief"
}

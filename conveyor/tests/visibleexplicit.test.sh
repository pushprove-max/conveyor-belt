#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/resume.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slices.sh"

# Turning off approval used to drop both explicit sections and conditions from review.
t_visibleexplicit() {
  local section=$'## What customers or staff will see\nShow Pay' yes='Visible change approved: owner' w=$T/$CASE/cards n
  setup "$(for n in 7 8 9 10; do issue "$n" 2026-01-01; done | jq -s --arg s "$section" --arg y "$yes" '
    ($y + "; condition: staff only") as $c |
    .[0].body = ($s + "\n" + $c) | .[1].body = $s |
    .[2].body = ($y + "\n" + $c) | .[3].body = $y')"
  loop control rules visible=off >/dev/null || fail "could not turn off visible"
  # A kept match predates the second approval and cannot cover its condition.
  fx_in 'printf %s "$YES"'
  portkept 9 c1-9 "$(cat "$T/$CASE/run.out")Pay button" 'echo pay > pay.txt' $'USER-VISIBLE: matches\nVERDICT: GO'
  jq '.[2] | .body |= split("\n")[0]' "$STUB/issues.json" > "$K/c1-9.body"
  loop retry 9 >/dev/null || fail "could not retry the kept change"
  # shellcheck disable=SC2016 # Capture the shared brief and review instructions as cardopen hands them to cardbuild.
  fx_in 'cd "$R" || exit 1
    cardbuild() {
      echo "$sprompt" > "$wt.prompt"
      echo "$rv" > "$wt.instructions"
      echo "$vmode" > "$wt.mode"
      echo "$mode" > "$wt.resume"
    }
    for i in 7 8 9 10; do card "c$i" "$i"; done'
  [ -s "$w/c7.prompt" ] || fail "no build brief: $(tail "$T/$CASE/run.out")"
  for n in 7 8 9; do
    grep -Fxq '# The approved visible change' "$w/c$n.prompt" && grep -Fxq held "$w/c$n.mode" &&
      grep -Fq 'USER-VISIBLE: matches' "$w/c$n.instructions" && grep -Fq 'USER-VISIBLE: differs:' "$w/c$n.instructions" ||
      fail "issue $n lost the visible change check"
    if [ "$n" != 8 ]; then
      grep -Fq 'A condition in Visible change approved: that the change does not meet is a finding.' "$w/c$n.instructions" &&
        grep -Fq 'That yes gives a condition' "$w/c$n.prompt" || fail "issue $n lost its condition"
    fi
  done
  sed -n '/^# The approved visible change$/,$p' "$w/c8.prompt" | grep -Fx 'Show Pay' >/dev/null || fail "missing section text"
  sed -n '/^# The approved visible change$/,$p' "$w/c9.prompt" | grep -Fx "$yes; condition: staff only" >/dev/null || fail "missing later condition"
  grep -Fxq review "$w/c9.resume" || fail "the kept match bypassed the new condition"
  [ -s "$w/c10.prompt" ] && ! grep -Fxq '# The approved visible change' "$w/c10.prompt" &&
    ! grep -Fq 'USER-VISIBLE: matches' "$w/c10.instructions" && grep -Fxq any "$w/c10.mode" ||
    fail "an unconditional approval alone forced a match"
}

# Approval settings must not let a bad attachment through or hide evidence from a read-only review.
artifactsvisible() {
  local h body plan mock w=$T/$CASE/cards file
  h=$(p_sha256 <<<"approved")
  h=${h:0:12}
  body="Plan: approved.md $h"$'\n\n## What customers or staff will see\nShow Pay\nVisible change approved: owner'
  setup "$(issue 7 2026-01-01 | jq -cs --arg b "$body" '.[0].body = $b')"
  loop control rules "visible=$1" >/dev/null || fail "visible=$1"
  tune '.review.screenshots = {dir:"renders", command:"mkdir -p renders && cp src/view.js renders/view.png"}' || fail "shots pack"
  plan=$ST/plans-filed/$h.md
  mock=$ST/mockups/7.html
  mkdir -p "$ST/plans-filed" "$ST/mockups" && echo approved > "$plan" && echo '<pre>Pay</pre>' > "$mock" || fail "store attachments"
  # shellcheck disable=SC2016 # Stop at the reviewer handoff with the actual brief and instructions.
  fx_in 'cd "$R" || exit 1
    block() { echo "$4" > "$3.reason"; }
    cardbuild() {
      echo "$sprompt" > "$wt.prompt"
      [ "$c" = c7 ] || return 0
      mkdir -p "$wt/src" "$wt.shots.d/shots" && echo Pay > "$wt/src/view.js" &&
        git -C "$wt" add src && echo preview > "$wt.shots.d/shots/preview.png" || exit 1
      grown=1 go=""
    }
    lintgate() { return 0; }
    freshreview() { noshell "$wt" "$sprompt" "$rv" > "$wt.readonly"; }
    card c7 7
    p=$(p_sha256 <<<"approved")
    p=$FILEDPLANS/${p:0:12}.md
    chmod 000 "$MOCKUPS/7.html" || exit 1
    card c8 7
    chmod 600 "$MOCKUPS/7.html" && chmod 000 "$p" || exit 1
    card c9 7
    chmod 600 "$p" && echo changed > "$p" || exit 1
    card c10 7'
  [ "$RC" = 0 ] && grep -Fq "could not copy the approved mockup $mock" "$w/c8.reason" &&
    [ ! -e "$w/c8.prompt" ] || fail "unreadable mockup did not block: $(tail "$T/$CASE/run.out")"
  for file in c9 c10; do
    grep -Fxq "brief: plan $h changed" "$w/$file.reason" && [ ! -e "$w/$file.prompt" ] ||
      fail "$file did not block on an unreadable or changed plan"
  done
  w=$w/c7
  cmp "$w.plan.md" - <<<"approved" && grep -Fq "Plan (the approved spec): $w.plan.md" "$w.prompt" &&
    cmp "$mock" "$w.mockup.html" && grep -Fq Pay "$w.mockup.frames.txt" || fail "open lost approved files"
  sed -n '/^# The approved visible change$/,$p' "$w.prompt" | grep -Fx 'Show Pay' >/dev/null &&
    grep -Fq 'USER-VISIBLE: matches' "$w.readonly" || fail "review lost explicit section: $(tail "$T/$CASE/run.out")"
  cmp "$w/src/view.js" "$w/renders/view.png" && grep -Fq "$w/renders/view.png" "$w.readonly" ||
    fail "active review lost configured screenshot"
  for file in plan.md mockup.html mockup.frames.txt; do
    diff -r "$w.$file" "$w.rv/$file" && grep -Fq "$w.rv/$file" "$w.readonly" || fail "read-only review lost $file"
  done
  diff -r "$w.shots.d/shots" "$w.rv/shots" && grep -Fq "$w.rv/shots" "$w.readonly" || fail "read-only review lost shots"
  # Force block to capture again rather than reuse the active review's picture.
  echo Updated > "$w/src/view.js" && git -C "$w" add src && mv "$w/renders" "$STUB/active" || fail "stage update"
  fx_in 'block c7 7 "$CARDS/c7" "review 1: Pay is missing"'
  local dir=$ST/kept/c7/shots shot
  shot=$(git hash-object --stdin <<<"Updated").png
  jq -e --arg f "$shot" 'any(.shots[]; .file == $f)' "$dir/shots.json" >/dev/null &&
    cmp "$dir/$shot" - <<<"Updated" || fail "blocked card lost updated screenshot: $(tail "$T/$CASE/run.out")"
}

t_artifactsvisibleoff() { artifactsvisible off; }
t_artifactsvisibleon() { artifactsvisible on; }

# Both the split request and each filed slice must keep the parent's mockup parity requirement.
parityvisible() {
  local parity='Match the Pay layout in <worktree>.mockup.html.' count input
  if [ "$2" = grown ]; then
    grown on
    tune '.split.partFiles = 3'
    fx_wt "$FIVE" src/s1.sh 'main s1'
    count=1
  else
    slices on "$SPLIT2" "[$(big 7)]"
    count=2
  fi
  loop control rules "visible=$1" >/dev/null || fail "visible=$1"
  mkdir -p "$ST/mockups" && echo '<main>Pay</main>' > "$ST/mockups/7.html" || fail "store mockup"
  input=$(jq -c --arg p "$parity" '.slices[].doneWhen += [$p]' "$STUB/answer") || fail "split criteria"
  echo "$input" > "$STUB/answer"
  if [ "$2" = grown ]; then
    fx_in 'append "$(line c7 0 picked ok "{\"noIssue\":\"Split part of #7\"}")"
      session() { echo "{}"; }
      checked() { :; }
      growcheck c7 0 "$FXWT" "$(big 0)" brief'
    [ "$RC" = 2 ] && input=$(jq -c '.cards' "$ST/testactions/cards.json") || fail "growth failed: $(tail "$T/$CASE/run.out")"
  else
    fx_in 'splitcheck c1-7 7'
    [ "$RC" = 1 ] && input=$(jq -sc . "$STUB/filed") || fail "split failed: $(tail "$T/$CASE/run.out")"
  fi
  grep -q 'every UI slice.*visual parity.*doneWhen' "$STUB/prompt" &&
    jq -e --arg p "$parity" --argjson n "$count" 'length == $n and all(.[];
      .body | contains("Mockup: stored (inherited from #7)") and
      (split("## Done when\n")[1] | split("\n") | index("- " + $p) != null))' <<<"$input" >/dev/null ||
    fail "$2 lost mockup parity with visible=$1"
}

t_splitparityoff() { parityvisible off split; }
t_splitparityon() { parityvisible on split; }
t_grownparityoff() { parityvisible off grown; }
t_grownparityon() { parityvisible on grown; }

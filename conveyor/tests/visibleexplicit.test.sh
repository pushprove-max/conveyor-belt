#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/resume.sh"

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

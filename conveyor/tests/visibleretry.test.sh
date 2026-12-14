#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/resume.sh"

# With approval off, every retry used to stop again for the same difference.
t_visibleretry() {
  local n reason section=$'## What customers or staff will see\nShow Pay' yes='Visible change approved: owner'
  setup "$(for n in 7 8; do issue "$n" 2026-01-01; done | jq -s --arg s "$section" --arg y "$yes" '
    .[0].body = ($s + "\n" + $y) | .[1].body = ($y + "; condition: staff only\n" + $y)')"
  loop control rules visible=off >/dev/null || fail "could not turn off visible"
  fx_in 'printf %s "$YES"'
  reason=$(cat "$T/$CASE/run.out")
  for n in 7 8; do
    portkept "$n" "c1-$n" "${reason}it differs from the change approved before the build: other wording" 'echo pay > pay.txt' $'USER-VISIBLE: differs: other wording\nVERDICT: GO'
    jq --argjson n "$n" '.[] | select(.number == $n) | .body |= sub("\n[^\n]+$"; "")' "$STUB/issues.json" > "$K/c1-$n.body"
    if [ "$n" = 7 ]; then echo 0; else echo 1; fi > "$K/c1-$n.approvals"
    loop retry "$n" >/dev/null || fail "could not retry issue $n"
  done
  # shellcheck disable=SC2016 # Read the retry plan after cardopen loads the kept review.
  fx_in 'cd "$R" || exit 1
    cardbuild() { echo "$mode $vmode" > "$wt.plan"; }
    card c7 7
    card c8 8'
  grep -Fxq 'land any' "$T/$CASE/cards/c7.plan" || fail "a new yes did not release the kept difference"
  grep -Fxq 'review any' "$T/$CASE/cards/c8.plan" || fail "a new yes must leave only the condition check"
}

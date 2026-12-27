#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/resume.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/prereview.sh"

# A missing visibility answer discarded a finished GO even with approval off, and never got a format retry.
t_visibleformat() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded by fx_in
  fx_in "$PREREVIEW"'REVIEW_PAUSE=0 rv=$REVIEW pretold="" fixtree="" rounds=0
    pretest() { :; }; prereview() { go=""; }; began() { :; }; warmon() { :; }; warmoff() { :; }
    judgeon() { return 1; }
    review() {
      echo try >> "$o"; : > "$1.events"
      echo "$3" > "$wt.instructions"
      echo "VERDICT: GO" > "$1.review"
      echo "{}"
    }
    vrule=off heldto="" vmode=any
    cardreview
    [ "$res" = GO ] && jq -e ".visible == \"unknown\"" <<<"$rline" && [ "$(cat "$o")" = try ] || exit 2
    vrule=on vmode="" pass=1 go="" res="" rv="Review the change."
    cardreview
    [ "$(grep -cx try "$o")" = 3 ] && grep -q USER-VISIBLE "$wt.instructions" && grep -q "^block: .*USER-VISIBLE" "$o"'
  allset
  [ "$RC" = 0 ] || fail "wrong visibility verdict or retry (exit $RC): $(cat "$T/$CASE/order" "$T/$CASE/run.out")"
}

# An approved lint patch restarted a session because its kept GO omitted the optional line.
t_visiblelintkept() {
  setup "$(issue 7 2026-01-01 | jq -s '.[0].body = "Visible change approved: owner"')"
  loop control rules visible=off >/dev/null || fail "could not turn off visible"
  fx_in 'printf %s "$LINTYES"'
  portkept 7 c1-7 "$(cat "$T/$CASE/run.out")it changes lint policy: lint.sh" 'echo check > lint.sh' 'VERDICT: GO'
  jq '.[0] | .body = ""' "$STUB/issues.json" > "$K/c1-7.body"
  # Before cardopen, retry and splitforce lost a GO without USER-VISIBLE.
  local out
  out=$(loop retry 7) && [[ $out == *"with no build and no review"* ]] || fail "retry missed the approved lint patch: $out"
  fx_in 'vrule=on; splitforce 7 changed "$(jq -c ".[0]" "$STUB/issues.json")"'
  [ "$RC" = 2 ] || fail "approved patch could be split: $(cat "$T/$CASE/run.out")"
  resumed 7
  jq -e '.rc == 0 and .mode == "land" and .staged == ["lint.sh"]' <<<"$RESUMED" >/dev/null || fail "approved GO was lost: $RESUMED"
}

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

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# With mutation checks off, a card with only mutation targets closed its issue before build.
t_dwmutblock() {
  setup '[]'
  fx_wt : page.md old
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'c=c7 n=7 wt=$FXWT br="" mode=""
    issue="{\"body\":\"## Done when\\n- Mutation score 90%\\n- Kill all mutants\"}"
    block() { echo "$4"; }
    keptrep() { exit 2; }
    cardbuild'
  [ "$RC" = 0 ] && [ ! -s "$STUB/closed" ] && grep -q "Mutation checks.*mutwhen=test.*close the issue" "$T/$CASE/run.out" \
    || fail "expected a block before build with both choices, no issue close (exit $RC): $(cat "$T/$CASE/run.out" "$STUB/closed" 2>/dev/null)"
}

# A builder's not met line used to reach review without a fix or a block.
t_dwunmet() {
  setup '[]'
  fx_wt 'echo new > page.md' page.md old
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'lastreply() { cat "$1"; }
    began() { :; }
    ownerwait() { :; }
    record() { :; }
    block() { echo "$4"; }
    session() {
      [[ $3 == fix && $2 == *"D1 was reported not met: missing page"* ]] || return 1
      printf "## Done when\nD1 not met: missing link\n" > "$1.out"
      echo "{}"
    }
    printf "## Done when\nD1 not met: missing page\n" > "$FXWT.out"
    dwchecked c7 7 "$FXWT" "{\"body\":\"## Done when\\n- Link the page\"}" "Build it." build "{}"'
  [ "$RC" = 1 ] && grep -qF 'failed again after its one fix session: D1 was reported not met: missing link' "$T/$CASE/run.out" \
    || fail "expected a block for the still-unmet item after a fix (exit $RC): $(cat "$T/$CASE/run.out")"
}

. "$(dirname "${BASH_SOURCE[0]}")/helpers/prereview.sh"
# A GO could omit D3 or count withdrawn D2 in its place, even on a kept review.
t_dwreviewholds() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in "$PREREVIEW"'issue="{\"body\":\"## Done when\\n- Link the page\\n- Mutation score 90%\\n- Check the link\"}"
    REVIEW_PAUSE=0 vmode="" mode=land
    review() {
      echo try >> "$o"
      printf "USER-VISIBLE: no\nDONE-WHEN: D1 holds\nDONE-WHEN: D%s holds\nVERDICT: GO\n" "$last" > "$1.review"
      echo "{}"
    }
    last=2
    reviewed "$wt" brief "" "[1,3]" && exit 1
    cardreview
    [ "$go" = end ] || exit 2
    last=3
    reviewed "$wt" brief "" "[1,3]" || exit 3
    cardreview
    [ -z "$go" ] && [ "$res" = GO ]'
  [ "$RC" = 0 ] && [ "$(paste -sd "|" "$T/$CASE/order")" = "try|try|block: review 0 ended without one clear verdict|try" ] \
    || fail "expected two tries and a kept review block without D3, then GO with D1 and D3 (exit $RC): $(cat "$T/$CASE/order" "$T/$CASE/run.out")"
}

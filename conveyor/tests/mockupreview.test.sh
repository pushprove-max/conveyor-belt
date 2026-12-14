#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judgeminor.sh"

# A project command must reach the builder and run before the reviewer sees the paths, even with Before off.
mockupreviewpass() {
  setup "[$(issue 7 2026-01-01)]"
  tune '.review.screenshots = {dir:"renders", command:"mkdir -p renders && touch renders/view.png"}' || fail "shots pack"
  jpasses 1 "$1"'
    reviewed() {
      printf "%s\n" "$3" > "$STUB/instructions"
      # A later fix stages the worktree again after review has written its shots.
      cardchange "$1" || return 1
      printf "%s\n" "USER-VISIBLE: no" "VERDICT: GO" > "$1.review"
      echo "{}"
    }'
  [ -s "$STUB/instructions" ] || fail "no review instructions"
}

t_mockupreviewcapture() {
  mockupreviewpass '
    echo "<main>Page</main>" > "$wt.mockup.html"
    mkdir "$wt.shots" "$wt/renders"
    touch -t 202001010000 "$wt.shots/00.png" "$wt/renders/old.png"
    mockupshots "$wt" > "$STUB/builder"
    touch "$wt.shots"/{01.jpg,02.webp,{03..12}.png} "$wt/renders/build.png" "$wt/source.txt"
    git -C "$wt" add -A && git -C "$wt" ls-files --error-unmatch source.txt || exit 1'
  local p=$STUB/instructions
  grep -qF 'mkdir -p renders && touch renders/view.png' "$STUB/builder" && grep -qF 'Look:' "$STUB/builder" \
    || fail "the builder skipped the project command or Look:"
  [ -f "$FXWT/renders/view.png" ] && git -C "$FXWT" diff --cached --quiet -- renders \
    || fail "capture failed or a build or fix staged a screenshot"
  ! grep -E '/(00|old|build)\.png$' "$p" || fail "the reviewer got stale pictures from a prior route or the build"
  grep -qxF '# Visual mockup check' "$p" && grep -qF "$FXWT.mockup.html" "$p" && grep -qxF "$FXWT/renders/view.png" "$p" \
    && grep -qxF "$FXWT.shots/01.jpg" "$p" && grep -qxF "$FXWT.shots/02.webp" "$p" && [ "$(grep -cF "$FXWT.shots/" "$p")" = 11 ] \
    || fail "the reviewer did not get the mockup and twelve images across both folders"
}

# A configured command alone must neither run nor add a visual check.
t_mockupreviewabsent() {
  mockupreviewpass ''
  [ ! -e "$FXWT/renders" ] && ! grep -qF '# Visual mockup check' "$STUB/instructions" \
    || fail "a card without a mockup captured or requested screenshots"
}

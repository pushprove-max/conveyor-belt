#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the order of block()'s steps (lib/push.sh): the card's blocked line is on record before its worktree
# goes. (Two blocks of one card at once, and the loop's block of a card whose process is gone: revive.test.sh.)
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/revive.sh"

# Bug it catches (#2713): block() removed the card's worktree (tidy()) before it wrote the blocked line, so a loop or
# machine stopped between the two left an open card with no worktree, and the next loop's revive() blocked it again
# with no change to keep. #7's card has a change in its worktree; block() runs as the loop's revive() calls it, and
# record() is wrapped only to note whether the worktree is still there when the blocked line is written. Fails if
# the worktree is gone by then, or if the block no longer keeps the change and removes the worktree after the line.
t_blockrecordfirst() {
  local c=c20260101T000000-t-7
  setup "[$(issue 7 2026-01-01)]"
  gonecard $c 7 1 "$(date)"; wtchange $c
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'eval "$(declare -f record | sed "1s/^record /blockorder_record /")"
    record() { [ "$3" != blocked ] || { [ -d "$CARDS/$1" ] && echo "worktree there at the blocked line" || echo "worktree gone at the blocked line"; }; blockorder_record "$@"; }
    block '"$c"' 7 "$CARDS/'"$c"'" "build: the card was shut"'
  [ "$RC" = 0 ] || fail "block exited $RC: $(cat "$T/$CASE/run.out")"
  grep -qx 'worktree there at the blocked line' "$T/$CASE/run.out" \
    || fail "block() removed $c's worktree before it wrote the blocked line: $(cat "$T/$CASE/run.out")"
  [ ! -e "$T/$CASE/cards/$c" ] && git -C "$R" apply --check "$ST/kept/$c/$c.patch" \
    || fail "block() did not keep $c's change and remove its worktree after the blocked line: $(ls -a "$T/$CASE/cards" "$ST/kept/$c" 2>&1)"
  [ "$(st "select(.card == \"$c\") | .step" | tail -n 1)" = blocked ] || fail "the blocked line is not $c's last line: $(st "select(.card == \"$c\") | .step" | paste -sd,)"
}

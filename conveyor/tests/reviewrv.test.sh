#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Run this file's cases through the shared engine runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Read-only reviewers cannot reach the originals beside the worktree.
t_reviewrv() {
  local w=$T/$CASE/wt p file
  git init -q "$w" || fail "cannot make the review worktree"
  # shellcheck disable=SC2034 # lib/review.sh reads TRYFOLD when sourced.
  local TRYFOLD=''
  . "$SRC/lib/review.sh"
  p=$(noshell "$w" brief instructions) || fail "review without attachments failed: $p"
  p=${p//"$w"/}
  [[ $p != *mockup* && $p != *shots* && $p != *plan.md* ]] || fail "review named absent files: $p"

  mkdir -p "$w.shots/page" || fail "cannot make the screenshot folder"
  for file in mockup.html mockup.frames.txt shots/page/view.png plan.md; do
    echo "$file" > "$w.$file"
  done
  p=$(noshell "$w" brief instructions) || fail "review with attachments failed: $p"
  for file in mockup.html mockup.frames.txt shots plan.md; do
    diff -r "$w.$file" "$w.rv/$file" || fail "review lacks a copy of $file"
    [[ $p == *"$w.rv/$file"* ]] || fail "review did not direct the reader to $file: $p"
  done

  # A failed copy must stop the reviewer before it runs with incomplete evidence.
  p=$(opencode() { return 1; }; cp() { return 1; }; opencodereview "$w" brief instructions p/m high) \
    && fail "review continued after a failed copy"
  [[ $p == *mockup*could*not* ]] || fail "review lost the copy error: $p"
}

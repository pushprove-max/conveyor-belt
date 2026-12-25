#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Run this file's cases through the shared engine runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Claude used to spend a turn reading even a tiny diff. A single long line can still overflow the prompt.
t_reviewinline() {
  local w=$T/$CASE/w p diff limit
  git init -q "$w" || fail "cannot make the review worktree"
  # shellcheck disable=SC2034 # read by review.sh
  local TRYFOLD='' ACCT='' SERENA_SAY='' REVIEW_SAY='You have no shell'
  . "$SRC/lib/review.sh"
  acctenv() { :; }
  reviewtools() { :; }
  serenaargs() { :; }
  # Capture the assembled prompt in the command substitution before the CLI starts.
  syssplit() { printf '%s' "$1"; exit 0; }
  inlineprompt() {
    git -C "$w" add a.txt && claudereview "$w" brief instructions m low
  }
  echo tiny > "$w/a.txt"
  p=$(inlineprompt) || fail "small review failed: $p"
  diff=$(git -C "$w" diff --cached)
  [[ $p == *"$JUDGEDIFFHEAD"$'\n'"$diff"* && $p != *staged.diff* ]] || fail "missing inline diff: $p"
  for limit in lines bytes; do
    if [ "$limit" = lines ]; then seq 1 "$JUDGEDIFFLINES"; else printf '%065536d\n' 1; fi > "$w/a.txt"
    p=$(inlineprompt) || fail "$limit review failed: $p"
    [[ $p == *"$w.rv/staged.diff"* && $p != *'diff --git'* ]] &&
      git -C "$w" diff --cached | cmp - "$w.rv/staged.diff" || fail "$limit cap lost the file or inlined the diff"
  done
}

inlineexcerpts() {
  eval "$(grep -E '^(ROLLOUT|DWHOLD|NOTFINDING)=' "$SRC/lib/prompts.sh")"
  . "$SRC/lib/review.sh"
}

# A wide read used to leave the exact cache cold. Context past EOF must not hide a deleted line.
t_reviewexact() {
  local w=$T/$CASE/w fix fresh cached TRYFOLD=''
  git init -q "$w" && seq 1 5 > "$w/a" && echo deleted > "$w/b" &&
    git -C "$w" add . && git -C "$w" commit -qm base || fail "cannot commit excerpt fixture"
  seq 1 6 > "$w/a"
  git -C "$w" add a && fix=$(git -C "$w" write-tree) || fail "cannot save pre-fix tree"
  printf '1\n3\n4\n5' > "$w/a"
  git -C "$w" rm -q b && git -C "$w" add a || fail "cannot stage deletions"
  printf '%s\n' '[P2] a:2-3 shifted, b:1 deleted' '[P2] a:5-6 past EOF, a:8 missing' > "$w.review"
  inlineexcerpts
  fresh=$(excerpts "$w" "$fix")
  jq -e 'any(.[]; .side == "fix" and .lines == ["5","6"]) and any(.[]; .lines == ["deleted"])' <<<"$fresh" >/dev/null ||
    fail "missing deleted lines in fresh read: $fresh"
  mv "$w.excerpts/w0" "$w.fresh" || fail "cannot save fresh cache"
  excerpts "$w" "$fix" "$w.review" "$JUDGECONTEXT" >/dev/null
  diff -r "$w.fresh" "$w.excerpts/w0" || fail "wide read did not seed identical exact files"
  cached=$(
    # Tree IDs still guard against a changed index or HEAD. No content reads should remain.
    git() {
      case $3 in write-tree|rev-parse) ;; *) echo "$*" >> "$w.reads" ;; esac
      command git "$@"
    }
    excerpts "$w" "$fix"
  )
  [ "$cached" = "$fresh" ] && [ ! -e "$w.reads" ] || fail "exact read changed or read Git content: $cached"
}

# A failed blob read must not seed an empty exact entry that hides the staged line.
t_reviewreaderror() {
  local w=$T/$CASE/w got
  # shellcheck disable=SC2034 # read by review.sh
  local TRYFOLD=''
  inlineexcerpts
  git init -q "$w" && echo staged > "$w/a" && git -C "$w" add a || fail "cannot stage excerpt"
  echo '[P2] a:1 missing' > "$w.review"
  (
    git() {
      if [ "$3" = cat-file ] && [ "$4" = blob ]; then echo "blob unavailable" >&2; return 1; fi
      command git "$@"
    }
    excerpts "$w" "" "$w.review" "$JUDGECONTEXT"
  ) > /dev/null 2> "$w.err"
  got=$(excerpts "$w")
  grep -qx 'blob unavailable' "$w.err" && jq -e '.[0].lines == ["staged"]' <<<"$got" >/dev/null ||
    fail "failed wide read hid the staged line: $got"
}

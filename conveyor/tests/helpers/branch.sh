# SPDX-License-Identifier: Apache-2.0
# Case helpers from branch.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file

branchsetup() {
  setup "[$(issue 7 2026-01-01 area:billing)]"
  lane() { # <branch> <file> <text> [commit message] [start point]: a branch with one commit, made in a worktree of its own
    git -C "$R" worktree add -q -b "$1" "$T/$CASE/lane-$1" "${5:-main}" && mkdir -p "$(dirname "$T/$CASE/lane-$1/$2")" && echo "$3" > "$T/$CASE/lane-$1/$2" && git -C "$T/$CASE/lane-$1" add "$2" \
      && git -C "$T/$CASE/lane-$1" commit -qm "${4:-fix(tooling): $1 change}"
  }
  steps() { st "select(.card == \"$1\") | .step" | tr '\n' ' '; }
  newest() { st 'select(.step == "picked") | .card' | tail -n 1; }
  count() { [ "$(cat "$STUB/sessions" 2>/dev/null | wc -l) $(cat "$STUB/reviews" 2>/dev/null | wc -l) $(cat "$STUB/tests" 2>/dev/null | wc -l)" = "$1" ] || fail "sessions, reviews and test runs so far are $(cat "$STUB/sessions" 2>/dev/null | wc -l) $(cat "$STUB/reviews" 2>/dev/null | wc -l) $(cat "$STUB/tests" 2>/dev/null | wc -l), not $1"; }
  init=$(git -C "$R" rev-parse HEAD)
}

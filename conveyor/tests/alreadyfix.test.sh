#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the one rebuild of a card whose ALREADY-DONE line the reviewer refused (alreadyfix.sh alreadyfix()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Issue 2727. Bug it catches: a card whose session said ALREADY-DONE blocked on the reviewer's first NO-GO with no fix
# round ("the session made no change and said that main already fixes"), though a session told the findings could
# make the change.
# adfix <build> [<issue json>]: card c7 of #7, its worktree on main with no change, its session's reply an ALREADY-DONE
# line; the review says NO-GO, and each build session after it runs <build>; $MAINRUN, when set, is each run on main
# ($STUB/mainrun-cmd). nochange() is called as cardreview()
# calls it, with card()'s locals, and go is printed.
adfix() {
  setup "[${2:-$(issue 7 2026-01-01)}]"; echo "$NOGO" > "$STUB/review.1"; echo "$1" > "$STUB/build"
  [ -z "${MAINRUN:-}" ] || echo "$MAINRUN" > "$STUB/mainrun-cmd"
  fx_wt ':' notes.txt base
  jq -cn '{type: "result", is_error: false, result: "I looked.\n\nALREADY-DONE: a.txt already holds the word one"}' > "$FXWT.out" && : > "$FXWT.err"
  fx_in 'cd "$R" && c=c7 n=7 br="" mode="" wt=$FXWT issue=$(gh issue view 7 --json number,title,body,labels,milestone) sprompt="the brief of # Issue #7:" sf="" go=end
    nochange c7 7 "$wt" "$sprompt"; echo "go=$go"'
  grep -qF '# Main does not do all that the issue asks' "$STUB/brief" && grep -qF '[P1] a.txt:1 wrong word' "$STUB/brief" \
    && grep -qF 'the brief of # Issue #7:' "$STUB/brief" && ! grep -qF 'VERDICT' "$STUB/brief" \
    || fail "the rebuild was not given the brief and the reviewer's findings alone: $(cat "$STUB/brief" 2>&1)"
  [ ! -e "$STUB/closed" ] || fail "issue #7 was closed over a NO-GO"
}

# The rebuild makes the change: the card goes on to its review loop, not blocked.
t_donenogofix() {
  adfix 'echo two >> a.txt'
  grep -qx 'go=next' "$T/$CASE/run.out" && [ -z "$(st 'select(.step == "blocked") | .step')" ] && [ "$(wc -l < "$STUB/sessions")" = 1 ] \
    || fail "a rebuilt ALREADY-DONE card did not go on to its review: $(st 'select(.step == "blocked") | .reason'; cat "$T/$CASE/run.out")"
}

# The rebuild changes nothing and ends with no ALREADY-DONE line: back in nochange(), the card blocks for that reply,
# and its reason names the session's kept errors, not a review's (the rebuild wrote the last ones). Bug it catches: a
# block of its own said the kept errors were the review's.
t_donenogonone() {
  adfix ':'
  grep -qx 'go=next' "$T/$CASE/run.out" || fail "the rebuild that changed nothing did not go back to nochange(): $(cat "$T/$CASE/run.out")"
  fx_in 'cd "$R" && c=c7 n=7 br="" mode="" wt=$FXWT adfix=told go=end; nochange c7 7 "$wt" brief; echo "go=$go"'
  st 'select(.step == "blocked") | .reason' | grep -qF "the session made no change, so there is nothing to review. Its session's output and errors are kept in kept/c7/." \
    && [ "$(wc -l < "$STUB/reviews")" = 1 ] \
    || fail "the rebuild's empty reply did not block naming its own errors, or was reviewed: $(st 'select(.step == "blocked") | .reason')"
}

# Issue 2805. The rebuild says ALREADY-DONE again and the reviewer refuses it again: the card blocks (#2727), and the
# reason names that second session, so a repeat note (repeats.sh repeatsig()) does not count it with the blocks of a
# first NO-GO the engine wrote before the rebuild existed. Bug it catches: the reason was the old one word for word,
# so those old blocks and this one made a repeat note of a block the engine no longer writes.
t_donenogorepeat() {
  adfix ':'
  jq -cn '{type: "result", is_error: false, result: "ALREADY-DONE: a.txt already holds the word one"}' > "$FXWT.out" && echo "$NOGO" > "$STUB/review.2"
  fx_in 'cd "$R" && c=c7 n=7 br="" mode="" wt=$FXWT adfix=told go=end; nochange c7 7 "$wt" brief; echo "go=$go"'
  local r old="the session made no change and said that main already fixes the issue. The reviewer says that main does not do what the issue asks."
  r=$(st 'select(.step == "blocked") | .reason' | head -n 1)
  [[ $r == "the second session, told the reviewer's findings, made no change and said that main already fixes the issue. The reviewer says that main does not do what the issue asks."* ]] \
    && [ "$(wc -l < "$STUB/reviews")" = 2 ] || fail "a second NO-GO did not block naming the second session: $r"
  [ "$( . "$SRC/lib/repeats.sh"; repeatsig "$r")" != "$( . "$SRC/lib/repeats.sh"; repeatsig "$old")" ] \
    || fail "the block after the rebuild counts with the old first-NO-GO blocks: $r"
}

# E3: a bug card's rebuild is held to the bug check, as its first build is. Its test passes on main without the fix,
# so the card never goes to review with it. Bug it catches: the rebuild's change went to review with no proof.
t_donenogobug() {
  MAINRUN='echo ran >> "$STUB/mainran"; bash a.test.sh' adfix 'echo two >> a.txt; echo true > a.test.sh' "$(issue 7 2026-01-01 bug)"
  [ -s "$STUB/mainran" ] && ! grep -qx 'go=next' "$T/$CASE/run.out" && [ -n "$(st 'select(.step == "blocked") | .step')" ] \
    || fail "a bug card's rebuild went on with no proof that its test fails on main: $(cat "$T/$CASE/run.out")"
}

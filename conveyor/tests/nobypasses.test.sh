#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A product file outside the test map used to count as proof without a test.
t_unmappedbug() {
  setup '[]'
  fx_wt 'echo true > unmapped.sh' b.txt one
  # shellcheck disable=SC2016
  fx_in 'CARDCTL="{\"rules\":{\"bugproof\":true}}" bugproof c7 "$FXWT" "$(issue 7 2026-01-01)"; r=$?; echo "$BUGWHY"; exit $r'
  [ "$RC" = 1 ] && grep -q 'focused test' "$T/$CASE/run.out" || fail "unmapped bug returned $RC: $WHY $(cat "$T/$CASE/run.out")"
}

# Solo used to skip the hidden run, even though the builder could not run it.
t_solohidden() {
  setup '[]'
  fx_wt 'echo two >> a.txt' b.txt one
  # shellcheck disable=SC2016
  fx_in 'c=c7 n=7 wt=$FXWT issue=$(issue 7 2026-01-01) docpass="" br="" sprompt="" mk="" sec=0
    redbrief() { :; }; settle() { :; }
    CARDCTL="{\"cap\":1,\"rules\":{\"teststep\":\"solo\",\"teststeponly\":false}}"
    ctl() { echo "$CARDCTL"; }
    parsecheck=""
    lintgate() { :; }; contractgate() { :; }; began() { :; }; pushgate() { :; }; checks() { :; }
    orderfix() { :; }; treecheck() { :; }; ownland() { return 1; }
    hiddentest() { HIDDENREC="{\"pass\":true}"; }
    record() { echo "$5"; exit; }
    cardlanding'
  jq -e '.hidden.pass and (.reason | contains("Off with 1 card"))' "$T/$CASE/run.out" >/dev/null || fail "solo bypassed hidden tests: $(cat "$T/$CASE/run.out")"
}

# A failed pack or history read must not clear a push or replace the previous pass.
t_pushreadfail() {
  setup '[]'
  local reader
  for reader in packget stdb "git rev-list"; do
    # shellcheck disable=SC2016
    fx_in 'cd "$R"; reader="'"$reader"'"; echo previous > "$PUSHED.tested"
      pushcheck() { return 0; }; pushall() { return 1; }
      packget() { [ "$reader" != packget ] || return 1; fc=bash; tc=bash; lm=""; }
      stdb() { [ "$reader" != stdb ]; }
      git() { [ "$reader" != "git $1" ] && command git "$@"; }
      pushtests c7 7 HEAD; r=$?
      [ "$r" = 1 ] && [ "$(cat "$PUSHED.tested")" = previous ]'
    [ "$RC" = 0 ] && grep -Fq "$reader" "$T/$CASE/run.out" || fail "$reader failure did not hold push and preserve pass: $(cat "$T/$CASE/run.out")"
  done
}

# Full auto gave the second review block back to land without review.
t_noreviewland() {
  setup "[$(issue 7 2026-01-01)]"
  local c=c20261101T000300-main-7 ledger=$T/$CASE/ledger.jsonl
  CONVEYOR_LEDGER=$ledger loop auto on >/dev/null && loop auto standing review-retry on >/dev/null || fail "could not start review-retry"
  mkdir -p "$ST/kept/c2" && echo patch > "$ST/kept/c2/$c.patch" || fail "could not keep the blocked patch"
  jq -cn --arg c "$c" '{card:$c, issue:7, repo:"main", step:"blocked", result:"blocked", kept:"kept/c2",
    sha:"", tokens:{claude:0,codex:0}, time:"2026-12-01T00:00:00Z",
    reason:"the fix for [P1] a.txt did not hold after 3 rounds"}' > "$ST/cards.jsonl"
  jq -c '. + {card:"c20261101T000000-main-7", time:"2026-11-01T00:01:00Z", retriedAt:"2026-11-01T00:02:00Z",
    retriedBy:"review-retry", kept:"kept/c1"}' "$ST/cards.jsonl" > "$ST/retried.jsonl"
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'export CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl; needsjob'
  jq -es --arg c "$c" 'all(.card != $c)' "$ST/retried.jsonl" >/dev/null || fail "auto retried $c to land"
  CONVEYOR_LEDGER=$ledger CONVEYOR_MAIN=$R bash "$SRC/../.claude/scripts/decision.sh" list | jq -e --arg id "blocked-$c" \
    'any(.[]; .id == $id and (.question | contains("blocked by its review again")))' >/dev/null \
    || fail "no second review decision for $c: $(cat "$T/$CASE/run.out")"
}

# The engine already reviews Markdown edits. Only the comments still said the old review stood.
t_rebuildguidance() {
  local file
  for file in "$SRC/lib/card.sh" "$SRC/lib/claim.sh"; do
    grep -Ei '^ *#.*(markdown|\.md).*edit.*(needs|requires).*review' "$file" >/dev/null \
      || fail "$file must explain that a Markdown edit needs review even when tests still stand"
  done
}

# Code and Markdown conflicts spent a session with no review left or lost the reason and body needed on retry.
t_conflictreviewlimit() {
  setup "[$(issue 7 2026-01-01)]"
  tune '.review.maxReviews = 3 | .review.extraReview = false'
  # shellcheck disable=SC2016 # expanded in conflicted
  conflicted 7 '
    land1 || exit 3
    t=$(printf "%s\nsecond conflict" "$t")
    reviewcount=3 pass=3 go=end from=""
    changed=$(jq -c ".body = \"## What customers or staff will see\\nA new page.\"" <<<"$issue")
    locked() { :; }
    caphold() { echo "$res reserved $4"; exit 0; }
    block() {
      echo "$res $(keptway "$changed" "$wt.body") $4"
      if [ -f "$wt.body" ]; then mv "$wt.body" "$wt.$res.body"; fi
    }
    (landconflict)
    (last=1 res=NO-GO; landconflict)
    git -C "$wt" restore --staged --worktree a.txt || exit 3
    echo card >> "$wt/b.txt"
    echo card > "$wt/README.md"
    echo main > README.md; git add README.md && git commit -qm docs || exit 3
    land1; t=${t/a.txt/README.md}
    (landconflict)'
  local verdict
  for verdict in GO NO-GO; do
    grep -q "^$verdict build rebase onto main conflicts: .*a.txt.*after 3 reviews.*reviewsmax" "$T/$CASE/run.out" ||
      fail "landing conflict after $verdict lost its retry state: $(cat "$T/$CASE/run.out")"
  done
  [ "$(grep -cx "second conflict" "$T/$CASE/run.out")" = 2 ] || fail "lost the rest of the conflict output"
  grep -q "^GO build rebase onto main conflicts: .*README.md.*after 3 reviews.*reviewsmax" "$T/$CASE/run.out" ||
    fail "Markdown conflict did not stop before rebase with retry state: $(cat "$T/$CASE/run.out")"
}

# A Markdown resolution needs review even when the rest of the patch is unchanged and the merge is not in doubt.
t_reviewmarkdown() {
  setup "[$(issue 7 2026-01-01)]"
  # shellcheck disable=SC2016 # expanded in conflicted
  conflicted 7 '
    git -C "$wt" restore --staged --worktree a.txt || exit 3
    echo card >> "$wt/b.txt"; echo card > "$wt/README.md"
    echo main > README.md; git add README.md && git commit -qm docs || exit 3
    land1; t=${t/a.txt/README.md}
    session() { echo card >> "$1/b.txt"; echo resolved > "$1/README.md"; echo "{}"; }
    checked() { :; }
    go=end; landconflict; outcome; test ! -s "$wt.whole"'
  jq -e '.go == "next" and .rebased == "1" and .kept == ""' <<<"$OUTCOME" >/dev/null || fail "Markdown rebuild skipped review: $OUTCOME"
}

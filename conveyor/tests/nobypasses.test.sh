#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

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

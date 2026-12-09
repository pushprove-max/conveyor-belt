#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of `auto decide` (commands/auto.sh) and the loop's auto pass (needsauto(), lib/needsask.sh): a question
# held before its whole text was kept, and the key of a blocked card's decision.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The engine and decision.sh with the case's own decision ledger and ruling log (their test seams).
haloop() { CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl CONVEYOR_RULING_LOG=$T/$CASE/rulings.jsonl loop "$@"; }
hadec() { CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl CONVEYOR_MAIN=$R bash "$SRC/../.claude/scripts/decision.sh" "$@"; }
# hablock <id> <question>: a blocked-card decision, open, with the engine's three options; --reask, as needsask() adds it.
hablock() {
  hadec add "$1" "$2" 'Retry keeping the work' "conveyor engine: card blocked" \
    --options '["Retry keeping the work","Fresh retry","Leave it held"]' --reask "a new card is blocked" > /dev/null 2>&1 || fail "decision $1 could not be added"
}
# haopen <id>: 0 when the decision is still open in the ledger.
haopen() { hadec list | jq -e --arg id "$1" 'any(.[]; .id == $id and .answeredAt == null)' > /dev/null; }
# The case's auto on (full).
haauto() {
  setup '[]'
  : > "$T/$CASE/rulings.jsonl"
  haloop auto on > /dev/null 2>&1 || fail "auto on failed"
}

# Bug it catches: a hold the engine before the upgrade wrote to <log>.seen ("<id> <count>", which says nothing of the
# text it read) still counted as left once the loop kept the question's whole text, so needsauto() ran no pass for it.
t_hacutold() {
  haauto
  local r log
  r="the review found $(printf 'finding %s; ' {1..40})"
  hablock blocked-c3 "Card c3 (#5) is blocked with its work kept: $r. What should the engine do with it?"
  log=$(jq -r '.log' "$ST/auto/mode.json") && [ -f "$log" ] || fail "auto on wrote no log"
  # The old engine's hold of the cut question, as it wrote it: its id and its count of ledger rows.
  jq -rs 'group_by(.id)[] | "\(.[0].id) \(length)"' "$T/$CASE/ledger.jsonl" > "$log.seen" || fail "the seen file could not be written"
  mkdir -p "$ST/auto/asked" && printf '%s' "$r" > "$ST/auto/asked/blocked-c3.txt" || fail "the kept text could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'CONVEYOR_LEDGER=$T/$CASE/ledger.jsonl CONVEYOR_RULING_LOG=$T/$CASE/rulings.jsonl needsauto; echo "rc=$?"'
  ! haopen blocked-c3 || fail "a question the old engine held was not decided once its text was kept (seen: $(cat "$log.seen")): $(cat "$T/$CASE/run.out")"
}

# Bug it catches: bkey took the first "(#<n>) is blocked with its work kept:" anywhere in the question, so a second
# review block of issue 5 whose reason quotes issue 9's header was keyed to issue 9, and the owner's retry of it did not
# stop auto from retrying the next block of issue 5 for the same reason.
t_habkeyquote() {
  haauto
  local r='F1 quotes Card c0 (#9) is blocked with its work kept: x'
  hablock blocked-c1 "Card c1 (#5) is blocked by its review again, after review-retry gave its issue back once, its work kept in $ST/kept/c1.patch: this block: $r; the block review-retry gave back: an older reason. What should the engine do with it?"
  hadec answer blocked-c1 'Retry keeping the work' > /dev/null 2>&1 || fail "the owner's answer could not be recorded"
  hablock blocked-c2 "Card c2 (#5) is blocked with its work kept: $r. What should the engine do with it?"
  haloop auto decide > "$T/$CASE/out" 2>&1 || fail "auto decide failed: $(cat "$T/$CASE/out")"
  haopen blocked-c2 || fail "auto retried issue 5's block though the owner retried it for the same reason: $(cat "$T/$CASE/out")"
}

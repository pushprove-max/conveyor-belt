#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the entries of the self-heals list leave it only for an end that still stands: a batch card that
# ended (healsbatchgone(), lib/healsrejudge.sh, at each turn's healsexpire(), lib/heals.sh), or the owner's `heals fixed`
# of a check's mark (lib/healscheck.sh) that no later sighting of the finding (healsagain(), lib/healslist.sh) undid.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judge.sh"

# The clock of these cases: 2026-12-01T00:00:00Z. Every entry is dated the day before, so none expires.
HNOW=$(jq -rn '"2026-12-01T00:00:00Z" | fromdateiso8601')
# One list line: <id> <batched: JSON> [<jq object merged in>]
bline() { jq -cn --arg i "$1" --argjson b "$2" '{id: $i, card: "c1-7", issue: 7, repo: "r", area: "area:engine", finding: "F \($i)", why: "w", effect: "self-heals", from: "review", time: "2026-11-30T00:00:00Z", batched: $b}
  + ($ARGS.positional[0] | if . == "" then {} else fromjson end)' --args "${3:-}"; }
# One card record line: <card> <issue> <step>
brec() { jq -cn --arg c "$1" --argjson n "$2" --arg s "$3" '{card: $c, issue: $n, step: $s, time: "2026-11-30T12:00:00Z", tokens: {claude: 0, codex: 0},
  result: "ok", sha: (if $s == "landed" then "abc1234" else "" end), reason: "", repo: "main"}'; }

# Self-heals entry hc97116a2123b. Bug it catches: a batch card with no GitHub issue picked before the engine wrote
# entry on its picked line was never found (healsbatchcard()): its entries stayed on the list after it landed. The
# Tests page record still links the entry to its card (TACARDS: id, card), and the turn finds it there.
t_healsbatchnoentry() {
  local c=c20261101T000000-main-0
  judging '[]'
  mkdir -p "$ST/testactions"
  { brec "$c" 0 picked; brec "$c" 0 landed; } >> "$ST/cards.jsonl"
  jq -cn --arg c "$c" '{cards: [{id: "abcabcabcabc", card: $c, title: "Self-heals batch", body: "b", time: "2026-11-30T00:00:00Z"}]}' > "$ST/testactions/cards.json"
  { bline h-t '"abcabcabcabc"'; bline h-open null; } > "$ST/selfheals.jsonl"
  fx_in "export CONVEYOR_NOW=$HNOW; healsexpire"
  [ "$RC" = 0 ] && [ "$(jq -rs 'map(.id) | join(" ")' "$ST/selfheals.jsonl")" = h-open ] \
    && [ "$(jq -cs 'map([.id, .dropped.why, .dropped.filed])' "$ST/healsdropped.jsonl" 2>&1)" = "$(jq -cn --arg c "$c" '[["h-t","fixed",$c]]')" ] \
    || fail "the entry of the landed batch card whose picked line names no entry did not leave the list as fixed by it (rc $RC): $(cat "$T/$CASE/run.out" "$ST/selfheals.jsonl" "$ST/healsdropped.jsonl" 2>&1)"
}

# Self-heals entry h9faaf3c1a4cb. Bug it catches: `heals fixed` dropped an entry a check marked fixed-unchanged, a
# later review listed the finding again (healsagain() took the entry back with its id and its check), and `heals
# fixed` dropped it again on that old mark, as `heals check keep` kept it on it. A sighting after the check undoes the
# mark: both commands then refuse the entry.
t_healsfixedseen() {
  local out rc mark='{"check": {"run": "r1", "time": "2026-11-30T06:00:00Z", "sha": "abc", "verdict": "fixed-unchanged", "why": "w", "by": "sonnet", "file": "a.sh"}}'
  setup '[]'
  bline h-1 null "$mark" > "$ST/selfheals.jsonl"
  out=$(loop heals fixed h-1 2>&1) && [ ! -s "$ST/selfheals.jsonl" ] || fail "heals fixed h-1 did not drop the marked entry: $out"
  fx_in "healsagain \"\$SELFHEALS\" '' '{\"card\": \"c2-8\", \"issue\": 8, \"repo\": \"r\", \"finding\": \"F h-1\", \"effect\": \"self-heals\", \"why\": \"w\", \"from\": \"review\"}' 2026-12-01T00:00:00Z 1"
  [ "$RC" = 0 ] && [ "$(jq -r .id "$ST/selfheals.jsonl")" = h-1 ] || fail "the review's listing did not take h-1 back to the list (rc $RC): $(cat "$T/$CASE/run.out" "$ST/selfheals.jsonl")"
  out=$(loop heals fixed h-1 2>&1); rc=$?
  [ "$rc" = 2 ] && [ "$(jq -r .id "$ST/selfheals.jsonl")" = h-1 ] || fail "heals fixed h-1 dropped the entry again on the mark made before the review listed it again (exit $rc): $out"
  out=$(loop heals check keep h-1 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "heals check keep h-1 kept the entry on the mark made before the review listed it again (exit $rc): $out"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the buttons a belt row of the kept snapshot offers (acts) when its card has a line since the build
# (snapacts() and ACTSNOW, commands/snapshot.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/snapboth.sh"

# Self-heals review, two bugs of the acts of a kept belt row whose card has a line since the build. Bug 1: a card that
# waited for room under the cap (shut takes it) and began landing since (shut refuses it) kept Stop, keep work and Start
# over. Bug 2: a card started since had no acts, so no button, though shut takes it.
t_snapactsnow() {
  local s t a=c20261101T000000-belt-7 c=c20261101T000000-belt-9
  setup "$(jq -cs . <(issue 7 2026-11-01 P2) <(issue 9 2026-11-01 P2))"
  # line <card> <issue> <time> <fields>: a card line as line() writes it (lib/records.sh), with those fields added.
  line() { jq -cn --arg c "$1" --argjson n "$2" --arg t "$3" --argjson x "$4" '{card: $c, issue: $n, step: $x.step, time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + $x'; }
  { line "$a" 7 2026-11-01T00:00:00Z '{"step": "picked"}'; line "$a" 7 2026-11-01T00:00:01Z '{"step": "worktree", "pid": 4242, "started": "Sun Nov  1 00:00:01 2026"}'
    line "$a" 7 2026-11-01T00:00:02Z '{"step": "brief"}'; line "$a" 7 2026-11-01T00:00:03Z '{"step": "build"}'
    line "$a" 7 2026-11-01T00:00:04Z '{"step": "review", "result": "GO"}'; line "$a" 7 2026-11-01T00:00:05Z '{"step": "test", "result": "pass"}'
    line "$a" 7 2026-11-01T00:00:06Z '{"step": "start", "of": "land", "waitFor": "cap"}'; } >> "$ST/cards.jsonl" || fail "the card lines could not be written"
  s=$(loop snapshot --fresh) && jq -e --arg a "$a" '[.belt[] | select(.card == $a) | .acts] == [["shut"]]' <<<"$s" > /dev/null \
    || fail "the build does not give shut to $a, which waits for room under the cap: $(jq -c '[.belt[] | {card, step, acts}]' <<<"$s")"
  snapback; t=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  { line "$a" 7 "$t" '{"step": "start", "of": "land"}'; line "$c" 9 "$t" '{"step": "picked"}'
    line "$c" 9 "$t" '{"step": "worktree", "pid": 4244, "started": "Sun Nov  1 00:00:09 2026"}'; line "$c" 9 "$t" '{"step": "brief"}'; } >> "$ST/cards.jsonl" \
    || fail "the card lines since could not be written"
  s=$(snapkept) || fail "the kept snapshot read failed: $s"
  jq -e --arg a "$a" '[.belt[] | select(.card == $a) | .acts] == [[]]' <<<"$s" > /dev/null \
    || fail "the kept row of $a, which began landing since, still offers the buttons shut refuses: $(jq -c --arg a "$a" '[.belt[] | select(.card == $a) | {step, acts}]' <<<"$s")"
  jq -e --arg c "$c" '[.belt[] | select(.card == $c) | .acts] == [["shut"]]' <<<"$s" > /dev/null \
    || fail "the row of $c, started since, has not the buttons shut takes: $(jq -c --arg c "$c" '[.belt[] | select(.card == $c) | {step, acts}]' <<<"$s")"
}

# Bug it catches (self-heals hac8ccb885e4c): when a card on the kept belt blocked after the snapshot and got a Foreman
# note, snapprint() added it to .needsYou.blocked but left it on .belt, so /units and the Board drew it as both running
# and blocked until the next full build.
t_snapnotebelt() {
  local s t a=c20261101T000000-belt-7 b=c20261101T000000-belt-9
  setup "$(jq -cs . <(issue 7 2026-11-01 P2) <(issue 9 2026-11-01 P2))"
  line() { jq -cn --arg c "$1" --argjson n "$2" --arg t "$3" --argjson x "$4" '{card: $c, issue: $n, step: $x.step, time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + $x'; }
  { line "$a" 7 2026-11-01T00:00:00Z '{"step": "picked"}'; line "$a" 7 2026-11-01T00:00:01Z '{"step": "brief"}'
    line "$b" 9 2026-11-01T00:00:00Z '{"step": "picked"}'; line "$b" 9 2026-11-01T00:00:01Z '{"step": "brief"}'; } >> "$ST/cards.jsonl" \
    || fail "the card lines could not be written"
  s=$(loop snapshot --fresh) && jq -e --arg a "$a" --arg b "$b" '[.belt[].card] | sort == ([$a, $b] | sort)' <<<"$s" > /dev/null \
    || fail "both cards were not on the kept belt: $(jq -c '[.belt[].card]' <<<"$s")"
  snapback; t=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  line "$a" 7 "$t" '{"step": "blocked", "result": "", "reason": "build failed"}' >> "$ST/cards.jsonl" \
    || fail "the blocked line could not be written"
  loop foreman note s1 "$a" --does "checking build failure" > /dev/null || fail "foreman note failed"
  s=$(snapkept) || fail "the kept snapshot read failed: $s"
  jq -e --arg a "$a" --arg b "$b" '([.needsYou.blocked[].card] | index($a) != null) and ([.belt[].card] == [$b])' <<<"$s" > /dev/null \
    || fail "noted blocked card $a was left on .belt or missing from .needsYou.blocked: $(jq -c '{belt: [.belt[].card], blocked: [.needsYou.blocked[].card]}' <<<"$s")"
}

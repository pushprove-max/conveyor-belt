#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the dependency guard's wake (needsYou.shutDeps, lib/snapshot.sh) for a dependency that was split into
# parts, its GitHub sub-issues. The loop closes such a parent when each of its parts lands, so its shut card does not
# mean that it cannot land.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/deps.sh"

# Bug it catches: #81 waits for the parent #80, whose blocked card the owner shut once #80 got its parts #82 and #83
# (#83 waits for #82). Needs you said #80 cannot land and offered a retry of the whole parent, or to drop the wait,
# while its parts were released to build. Only a part the pick would take now, or one on the belt, builds #80: with
# #82 held, #83 waits on it and nothing builds #80, so the wake comes back (bug: #83's waiting row hid it); so it does
# with #82 held again by a card's question, which keeps its old released entry (bug: that entry hid it); and it goes
# with #82 released, or with a card of the held #82 on the belt and no released entry (bug: a building part not seen).
t_depspartsshut() {
  local out ny rel
  setup "$(jq -cs . <(issue 80 2026-01-01 P2) <(dep "$(issue 81 2026-01-02 P2)" 'Depends on: #80') <(issue 82 2026-01-03 P2) \
    <(dep "$(issue 83 2026-01-04 P2)" 'Depends on: #82'))"
  mkdir -p "$ST" && printf '80 82\n80 83\n' > "$STUB/subs"
  jq -cn '{card: "c0-80", issue: 80, step: "picked", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}
    | ., (.step = "blocked" | .time = "2026-11-01T00:10:00Z" | .result = "blocked" | .reason = "tests failed")' > "$ST/cards.jsonl"
  out=$(loop shut 80 2>&1) || fail "shut 80, of the blocked card of the parent #80, exited non-zero: $out"
  ny=$(loop snapshot --fresh | jq -c '.needsYou.shutDeps')
  [ "$ny" = '[]' ] || fail "#81 waits for the parent #80 whose parts #82 and #83 are queued, yet Needs you says #80 cannot land: $ny"
  loop control hold 82 >/dev/null || fail "control hold 82 failed"
  ny=$(loop snapshot --fresh | jq -c '.needsYou.shutDeps | map([.issue, .dependency])')
  [ "$ny" = '[[81,80]]' ] || fail "with #82 held and #83 waiting on it, nothing builds #80, yet Needs you does not say #80 cannot land: $ny"
  loop control release 82 >/dev/null || fail "control release 82 failed"
  ny=$(loop snapshot --fresh | jq -c '.needsYou.shutDeps')
  [ "$ny" = '[]' ] || fail "after control release 82, a part of #80, Needs you still says #80 cannot land: $ny"
  CONVEYOR_HOLDBY=ask loop control hold 82 >/dev/null || fail "CONVEYOR_HOLDBY=ask control hold 82 failed"
  rel=$(jq -c '[(.held | index(82) != null), (.released["82"] != null)]' "$ST/control.json")
  [ "$rel" = '[true,true]' ] || fail "the hold of a card's question did not hold #82 and keep its released entry: $rel"
  ny=$(loop snapshot --fresh | jq -c '.needsYou.shutDeps | map([.issue, .dependency])')
  [ "$ny" = '[[81,80]]' ] || fail "with #82 held again and its old released entry kept, nothing builds #80, yet Needs you does not say so: $ny"
  loop control hold 82 >/dev/null || fail "control hold 82, to take out its released entry, failed"
  jq -cn '{card: "c0-82", issue: 82, step: "picked", time: "2026-11-02T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "", sha: "", reason: ""}' >> "$ST/cards.jsonl"
  rel=$(jq -c '.released["82"]' "$ST/control.json")
  ny=$(loop snapshot --fresh | jq -c '.needsYou.shutDeps')
  [ "$rel" = null ] && [ "$ny" = '[]' ] || fail "with a card of #82 on the belt (released entry $rel), Needs you still says #80 cannot land: $ny"
}

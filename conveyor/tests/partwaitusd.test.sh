#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine case (#2935): a card with no GitHub issue has no issue dollar limit, so its first block is retried with no
# one asked (tcfirst(), lib/partwait.sh; testpick()'s TCRETRY). A block at the card's dollar limit (usdstop(),
# lib/records.sh) is no passing failure: a retry starts a new card budget. Such a card stays blocked for the owner.
# The runner, ../conveyor.test.sh, sources this file after lib.sh and runs its cases; run alone, it runs them through it.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/partwait.sh"

# Bug it catches: a split part blocked the first time at the card's dollar limit was given back by the next pick, with
# a second full card budget. The part is picked, blocked with usdstop()'s card-limit reason, and the next pick takes
# nothing and writes no retried line for it. With the reason "the build failed" the same pick gives it back
# (t_pwfirsttry, partwait.test.sh), so the pick reading 'pick: ' here is the dollar-limit rule, not a pick that ran no retry.
t_pwusdblock() {
  local p=c20261101T000000-main-0
  setup '[]'; mkdir -p "$ST/testactions"
  jq -cn --arg p "$p" '{cards: [{title: "Part one", body: "Do a.", time: "2026-11-01T00:00:00Z", id: $p, card: null, label: "Split part of #7", parent: 7}]}' > "$ST/testactions/cards.json"
  pwpick; [ "$(cat "$T/$CASE/run.out")" = "pick: $p 0 false" ] || fail "the part was not picked: $(cat "$T/$CASE/run.out")"
  pwline "$p" blocked '{"result": "blocked", "reason": "stopped at the dollar limit of the card: it spent $10.00 of $10"}'
  pwpick
  [ "$(cat "$T/$CASE/run.out")" = 'pick: ' ] && ! grep -qsF "$p" "$ST/retried.jsonl" && [ "$(st "select(.card == \"$p\") | .step" | tail -n 1)" = blocked ] \
    || fail "the part blocked at its card dollar limit was given back by the next pick: $(cat "$T/$CASE/run.out") $(st "select(.card == \"$p\")") $(cat "$ST/retried.jsonl" 2>&1)"
}

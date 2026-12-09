#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the rule Pick settings (modelpick(), lib/modelpick.sh): the trial claim and the rule's own return to
# Shadow. Each case calls modelpick() as card() calls it, with the records or the control record changed at the point
# the bug needs.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A line of a card of group small code, as card() writes it, with the trial pick on each line but its picked line.
tln() { # <card> <issue> <step> [<more fields>]
  jq -cn --arg c "$1" --argjson n "$2" --arg s "$3" --argjson x "${4:-{\}}" '{card: $c, issue: $n, step: $s, time: "2026-11-01T00:00:00Z",
    tokens: {claude: 0, codex: 0}, result: (if $s == "blocked" then "blocked" else "ok" end), sha: "", reason: ""}
    + (if $s == "picked" then {title: "T"} else {pick: {group: "small code", choice: {model: "claude-sonnet-5-5", effort: "medium"}, by: "auto", trial: true, mode: "on"}} end) + $x' >> "$ST/cards.jsonl"
}

# Bug caught: trial card c1-10 holds the claim, its process gone after its seats line and before its worktree line,
# with Split large issues Off (no split start line). The claim was read as free, and c1-15's count under the claim's
# lock missed c1-10's block, which the loop (turnended()) writes after that count: c1-15 took a trial, and then the
# group's second block (after c1-5's) was written. trialblocked() runs in a $(...) subshell, so its calls are counted
# in a file, and the block is written just after the second (the count under the lock).
t_picktrialgoneholder() {
  local d
  setup "[$(issue 15 2026-01-01 | jq -c '.body = "Change src/a.js."')]"
  tune '.models.allowed.claude += ["claude-sonnet-5-5"]'
  loop control rules split=off pick=on >/dev/null || fail "control rules split=off pick=on was refused"
  sh -c : & d=$!; wait "$d" # a pid whose process is gone
  tln c1-5 5 blocked; tln c1-10 10 picked; tln c1-10 10 seats
  printf 'c1-10\n%s\nx\n' "$d" > "$ST/trial.card"
  fx_in 'eval "real$(declare -f trialblocked)"
    trialblocked() { realtrialblocked "$@"; local r=$?; echo >> "$T/$CASE/calls"; [ "$(wc -l < "$T/$CASE/calls")" != 2 ] || tln c1-10 10 blocked; return $r; }
    tln c1-15 15 picked; SEATCARD=15 PICK="" PICKSEAT=""; modelpick c1-15 15 2>/dev/null; echo "trial $(jq -c .trial <<<"$PICK")"'
  [ "$(cat "$T/$CASE/run.out") $(jq -s '[.[] | select(.card == "c1-10" and .step == "blocked")] | length' "$ST/cards.jsonl")" = 'trial false 1' ] \
    || fail "c1-10 (the claim's card, gone before its worktree line) blocked after c1-15's count under the lock: c1-15's pick and c1-10's blocks: $(cat "$T/$CASE/run.out") $(jq -s '[.[] | select(.card == "c1-10" and .step == "blocked")] | length' "$ST/cards.jsonl")"
}

# Bug caught: the snapshot finds both small code and small docs over, each on the decision the card's control record
# (CARDCTL) holds. A keep on small code after that read made pickback() refuse small code, and small docs, still
# valid, was never tried: the rule stayed On.
t_pickbackstale() {
  local ctl0
  setup "[$(issue 21 2026-01-01 | jq -c '.body = "Fix a typo in docs/guide.md."')]"
  tune '.models.allowed.claude += ["claude-sonnet-5-5"]'
  loop control rules pick=on >/dev/null && loop control pick small code promote >/dev/null && loop control pick small docs promote >/dev/null \
    || fail "control rules pick=on or control pick promote was refused"
  ctl0=$(cat "$ST/control.json")
  jq -n --argjson c "$ctl0" '{cost: {trials: {groups: ["small code", "small docs"]
    | map({group: ., over: true, decision: $c.picks[.].decision, decidedAt: $c.picks[.].at, back: "back for \(.)"})}}}' > "$ST/snapshot.json"
  CONVEYOR_NOW=$(($(date +%s) + 50)) loop control pick small code keep >/dev/null || fail "control pick small code keep was refused"
  CARDCTL=$ctl0 fx_in 'SEATCARD=21; PICK=""; PICKSEAT=""; modelpick c1-21 21 2>/dev/null; jq -r .mode <<<"$PICK"'
  [ "$(jq -c '[.rules.pick, .pickBack.reason]' "$ST/control.json") $(cat "$T/$CASE/run.out")" = '["shadow","back for small docs"] shadow' ] \
    || fail "a keep on small code after the card's read hid small docs' return to Shadow: $(jq -c '[.rules.pick, .pickBack]' "$ST/control.json") $(cat "$T/$CASE/run.out")"
}

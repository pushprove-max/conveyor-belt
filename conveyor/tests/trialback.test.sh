#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the trial claim of the rule Pick settings (picktrial(), lib/modelpick.sh) beside a trial card that was
# given back to the queue. The case calls modelpick() as card() calls it.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug caught: trial card c1-10 of #10 holds the claim, and GitHub's limit refused its brief read after its seats line:
# ghback() moved its lines to the retried file, with no blocked line, and its process is gone. The count under the
# claim's lock read that seats line as a block of #10, so c1-20, #10's next card, got no trial.
t_picktrialghback() {
  local d
  setup "[$(issue 10 2026-01-01 | jq -c '.body = "Change src/a.js."')]"
  tune '.models.allowed.claude += ["claude-sonnet-5-5"]'
  loop control rules split=off pick=on >/dev/null || fail "control rules split=off pick=on was refused"
  sh -c : & d=$!; wait "$d" # a pid whose process is gone
  jq -cn '{card: "c1-10", issue: 10, step: ("picked", "seats"), time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}
    | if .step == "seats" then . + {pick: {group: "small code", choice: {model: "claude-sonnet-5-5", effort: "medium"}, by: "auto", trial: true, mode: "on"}} else . + {title: "T"} end' >> "$ST/cards.jsonl"
  printf 'c1-10\n%s\nx\n' "$d" > "$ST/trial.card"
  fx_in 'ghback c1-10 10 "$T/$CASE/nowt" >/dev/null 2>&1 || echo "ghback failed"
    SEATCARD=10 PICK="" PICKSEAT=""; modelpick c1-20 10 2>/dev/null; echo "trial $(jq -c .trial <<<"$PICK")"'
  [ "$(cat "$T/$CASE/run.out") $(jq -s '[.[] | select(.card == "c1-10")] | length' "$ST/cards.jsonl")" = 'trial true 0' ] \
    || fail "c1-20 of #10 got no trial after ghback() gave back trial card c1-10 with no block: c1-20's pick and c1-10's lines left in the records: $(cat "$T/$CASE/run.out") $(jq -s '[.[] | select(.card == "c1-10")] | length' "$ST/cards.jsonl")"
}

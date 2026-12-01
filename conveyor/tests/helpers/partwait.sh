# SPDX-License-Identifier: Apache-2.0
# Case helpers from partwait.test.sh that other case files use too: each file that uses one sources this file.

# One turn's pick; run.out holds what it picked, and nothing when the pick failed (a failed pick is no wait).
pwpick() { fx_in 'p=$(locked pick "" "" "[]" 2>/dev/null) && echo "pick: $p"'; }

# A <step> line of card <card>, with the fields <more json> too, appended to the card records.
pwline() { # <card> <step> <more json>
  jq -cn --arg c "$1" --arg s "$2" --argjson m "$3" '{card: $c, issue: 0, step: $s, time: "2026-11-02T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", repo: "main"} + $m' >> "$ST/cards.jsonl"
}

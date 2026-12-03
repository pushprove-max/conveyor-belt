#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the store of the pattern scan (lib/patternscan.sh) as the owner files cards and one lands: psmark()
# keeps the evidence of the scan of each card filed, and psland() gives the pattern the evidence of the card that landed.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Scan a0 proposes p-x with self-heal proof; the later scan b0 proposes it again with commit-only proof. Both are stored
# by psstore(), so the store holds b0's proposal.
psmarkscans() {
  setup '[]'; mkdir -p "$ST/testactions" || fail "no test actions' folder"
  jq -cn '{id: "0000000000a0", action: "pattern-scan", mode: "diff", area: null, state: "done", patterns: [{id: "p-x", tier: "LINT", severity: "P2",
    summary: "s", target: "a.sh", signature: "sig-a", baselinePerWeek: 3, healIds: ["h000000000001", "h000000000002"]}]}' > "$ST/testactions/0000000000a0.json"
  jq -c '.id = "0000000000b0" | .patterns[0] += {signature: "sig-b", baselinePerWeek: 1, healIds: []}' "$ST/testactions/0000000000a0.json" > "$ST/testactions/0000000000b0.json" \
    || fail "the scans could not be written"
  fx_in '. "$SRC/lib/patternscan.sh" || exit 9; TESTACTS=$ST/testactions; for s in a0 b0; do r=$(cat "$TESTACTS/0000000000$s.json"); psstore "$r" "$r" || exit 3; done'
  [ "$RC" = 0 ] || fail "the scans could not be stored ($RC): $(cat "$T/$CASE/run.out")"
}
psmarkev() { jq -c '[.patterns[] | [.id, .status, .signature, .baselinePerWeek, .healIds]]' "$ST/testactions/patterns.json"; }

# Bugs caught: the owner filed the older scan's card after a newer scan proposed the pattern again, and psmark() set
# filed the newer proposal, so the store lost the older scan's healIds, signature and baselinePerWeek; and when then a
# second card (b0's, commit-only) was filed and it alone landed, psland() paired its landing SHA with a0's evidence.
t_psmarkold() {
  psmarkscans; local out
  fx_in '. "$SRC/lib/patternscan.sh" || exit 9; TESTACTS=$ST/testactions; psmark 0000000000a0 p-x filed "#5" || exit 4'
  out=$(psmarkev)
  [ "$RC" = 0 ] && [ "$out" = '[["p-x","filed","sig-a",3,["h000000000001","h000000000002"]]]' ] \
    || fail "psmark 0000000000a0 p-x filed #5, after b0 proposed p-x again, did not keep a0's evidence for p-x ($RC): $out $(cat "$T/$CASE/run.out")"
  jq -cn '{card: "c-b0", issue: 6, step: "landed", result: "ok", sha: "'"$(git -C "$R" rev-parse HEAD)"'"}' >> "$ST/cards.jsonl" # b0's card alone lands
  fx_in '. "$SRC/lib/patternscan.sh" || exit 9; TESTACTS=$ST/testactions; psmark 0000000000b0 p-x filed "#6" && psland || exit 4'
  out=$(psmarkev)
  [ "$RC" = 0 ] && [ "$out" = '[["p-x","landed","sig-b",1,[]]]' ] \
    || fail "p-x, filed as #5 from a0 and #6 from b0, did not take b0's evidence when #6 alone landed ($RC): $out $(cat "$T/$CASE/run.out")"
}

# Bug caught: the newer scan's commit-only card was filed first, then the older scan's card, filed as a card with no
# GitHub issue, landed; the pattern kept the first filing's evidence, so its healIds stayed empty and both heal rates
# null though the landed card cited self-heals.
t_psmarknew() {
  psmarkscans; local out
  jq -cn '{card: "c-a0", step: "landed", result: "ok", sha: "'"$(git -C "$R" rev-parse HEAD)"'"}' >> "$ST/cards.jsonl" # a0's card alone lands
  fx_in '. "$SRC/lib/patternscan.sh" || exit 9; TESTACTS=$ST/testactions; psmark 0000000000b0 p-x filed "#5" && psmark 0000000000a0 p-x filed c-a0 && psland || exit 4'
  out=$(psmarkev)
  [ "$RC" = 0 ] && [ "$out" = '[["p-x","landed","sig-a",3,["h000000000001","h000000000002"]]]' ] \
    || fail "p-x, filed as #5 from b0 and c-a0 from a0, did not take a0's evidence when c-a0 alone landed ($RC): $out $(cat "$T/$CASE/run.out")"
}

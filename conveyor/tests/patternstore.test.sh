#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the patterns store of the pattern scan (psstore() and pssnap(), lib/patternscan.sh): what a scan that
# ended done keeps of the count of each landed pattern (commitaudit.py landed()), and what the snapshot gives of it.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bugs (issue 3094): psstore() kept only afterPerWeek, a rate a week, of a landed pattern's count, so the hits and
# exposed commits before and after its landing (c1) and its outcome were lost; a count the time limit ended (c2) was
# not kept as such; a pattern of no known signature (n1) kept its old rate as an estimate. And a record with only the
# old keys (o1, which this scan did not count) lost its old numbers, or showed them as a count, not an estimate. And a
# scan whose dossier has a count the time limit ended (c2) did not end done: psend(), the scan's end, which tarun()
# fails on a non-zero return, is run with the state done.
t_patternstorecount() {
  setup '[]'
  local l ta out
  l=$(printf 'a%.0s' {1..40}) ta=$ST/testactions
  mkdir -p "$ta" || fail "the test actions' folder could not be made"
  jq -n --arg l "$l" '{watermarkSha: null, lastScanId: null, lastScanAt: null, patterns: ([("c1", "c2", "n1") | {id: ., status: "landed", landedSha: $l, baselinePerWeek: 2, afterPerWeek: 0.5}]
    + [{id: "o1", status: "landed", landedSha: $l, baselinePerWeek: 3, afterPerWeek: 1}])}' > "$ta/patterns.json" || fail "the store could not be written"
  jq -n --arg l "$l" '{mode: "history", landed: [{id: "c1", before: {hits: 2, exposed: 50}, after: {hits: 0, exposed: 120}, outcome: "Lower after"},
    {id: "c2", before: null, after: null, outcome: "Rate not available: time limit"}, {id: "n1", before: null, after: null, outcome: null}]
    | map(. + {landedSha: $l, baselineHealsPerWeek: null, afterHealsPerWeek: null})}' > "$ta/0000000000c1.facts" || fail "the dossier could not be written"
  : > "$ta/0000000000c1.txt" || fail "the scan's text could not be written"
  fx_in 'psend "$TESTACTS/0000000000c1.txt" "{\"id\": \"0000000000c1\", \"mode\": \"diff\"}" done > /dev/null && pssnap | jq -c .tracked'
  [ "$RC" = 0 ] || fail "the scan did not end done, or pssnap failed: $(cat "$T/$CASE/run.out")"
  out=$(jq -c '[.patterns[] | {id, before, after, outcome, signatureKnown}]' "$ta/patterns.json")
  [ "$out" = '[{"id":"c1","before":{"hits":2,"exposed":50},"after":{"hits":0,"exposed":120},"outcome":"Lower after","signatureKnown":true},{"id":"c2","before":null,"after":null,"outcome":"Rate not available: time limit","signatureKnown":true},{"id":"n1","before":null,"after":null,"outcome":null,"signatureKnown":false},{"id":"o1","before":null,"after":null,"outcome":null,"signatureKnown":null}]' ] \
    || fail "the store did not keep each count: $out"
  jq -e --arg l "$l" '. == [{id: "c1", landedSha: $l, before: {hits: 2, exposed: 50}, after: {hits: 0, exposed: 120}, outcome: "Lower after", estimate: null},
    {id: "c2", landedSha: $l, before: null, after: null, outcome: "Rate not available: time limit", estimate: null},
    {id: "o1", landedSha: $l, before: null, after: null, outcome: null, estimate: {baselinePerWeek: 3, afterPerWeek: 1}}]' "$T/$CASE/run.out" > /dev/null \
    || fail "pssnap's tracked is not each count, and o1's old rates as an estimate: $(cat "$T/$CASE/run.out")"
}

# Self-heals entry he96665f67fe8. Bug it catches: a stop (tastop()'s TERM) that came while the scan's text was read and
# counted (psparse(), after its session ended done) set tarun()'s stopped only once that read ended, so psend() still
# kept the scan's patterns and tarun() saved the scan done. The session is a stand-in (ocrun()) that reads its prompt
# and ends; psparse() sends the TERM to tarun()'s shell as it starts, at the weak point. The scan must end stopped,
# with the store not written.
t_patternstorestop() {
  setup '[]'
  local ta=$ST/testactions r='{"id": "0000000000c3", "action": "pattern-scan", "cli": "opencode", "model": "m", "effort": "low", "mode": "diff", "state": "running"}'
  mkdir -p "$ta" "$T/$CASE/wt" || fail "the test actions' folder could not be made"
  fx_in 'ocrun() { cat > /dev/null; }; eval "ps_$(declare -f psparse)"; psparse() { kill -TERM "$me"; ps_psparse "$@"; }
    tarun '"$(printf '%q' "$r")"' "'"$T/$CASE/wt"'" prompt; jq -r .state "$TESTACTS/0000000000c3.json"'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = stopped ] && [ ! -e "$ta/patterns.json" ] \
    || fail "the scan stopped while its text was read did not end stopped with no patterns kept (exit $RC): $(cat "$T/$CASE/run.out") $(cat "$ta/patterns.json" 2>&1)"
}

# Bug it catches (issue 3258): a proposed pattern stayed proposed for good, though its target file was gone from main,
# and `pattern-scan file` still filed its card. The scan ends through the real tarun() (its session a stand-in,
# ocrun(), that gives no text): the store's proposed g1, whose target main's head lacks, must be closed with the reason
# that names the path and listed in the record's closed; p1, whose target main has, stays proposed; f1, filed with a
# gone target, keeps its status. Then `pattern-scan file` of a scan with a card for g1 must refuse it with the reason.
t_patternstoreclosed() {
  setup '[]'
  local ta=$ST/testactions head here out r='{"id": "0000000000c4", "action": "pattern-scan", "cli": "opencode", "model": "m", "effort": "low", "mode": "diff", "state": "running"}'
  mkdir -p "$ta" "$T/$CASE/wt" || fail "the test actions' folder could not be made"
  head=$(git -C "$R" rev-parse HEAD) here=$(git -C "$R" ls-files | sed -n 1p)
  [ -n "$here" ] || fail "main has no file"
  jq -n --arg h "$here" '{watermarkSha: null, lastScanId: null, lastScanAt: null, patterns: [{id: "g1", status: "proposed", target: "gone/lint.sh"},
    {id: "p1", status: "proposed", target: $h, severity: "P2", summary: "p one", area: null}, {id: "f1", status: "filed", target: "gone/rule.md", severity: "P2", summary: "f one", area: null}]}' > "$ta/patterns.json" || fail "the store could not be written"
  jq -n --arg h "$head" '{headSha: $h, range: "x"}' > "$ta/0000000000c4.facts" || fail "the dossier could not be written"
  fx_in 'ocrun() { cat > /dev/null; }; tarun '"$(printf '%q' "$r")"' "'"$T/$CASE/wt"'" prompt; jq -c "{state, closed}" "$TESTACTS/0000000000c4.json"'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = '{"state":"done","closed":[{"id":"g1","reason":"its target gone/lint.sh is no longer in the project"}]}' ] \
    || fail "the scan's record does not list g1 in closed (exit $RC): $(cat "$T/$CASE/run.out")"
  out=$(jq -c '[.patterns[] | {id, status, closedReason, at: (.closedAt | type)}]' "$ta/patterns.json")
  [ "$out" = '[{"id":"g1","status":"closed","closedReason":"its target gone/lint.sh is no longer in the project","at":"string"},{"id":"p1","status":"proposed","closedReason":null,"at":"null"},{"id":"f1","status":"filed","closedReason":null,"at":"null"}]' ] \
    || fail "the store did not close g1 alone: $out"
  # The build brief's pattern warnings (willcheck()) read a store with a closed pattern, which is not active: before,
  # the status closed failed willcheck(), so each build was blocked.
  fx_in 'willcheck c1 "{\"title\": \"t\", \"body\": \"gone/lint.sh '"$here"'\"}"'
  [ "$RC" = 0 ] && grep -q 'Pattern \[p1\]' "$T/$CASE/run.out" && ! grep -q 'Pattern \[g1\]' "$T/$CASE/run.out" \
    || fail "willcheck() did not warn of p1 alone with g1 closed (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -n '{id: "0000000000c5", action: "pattern-scan", state: "done", patterns: [{id: "g1"}], cards: [{n: 1, title: "Lint it", pattern: "g1", tier: "LINT",
    target: "gone/lint.sh", proof: [], rule: null, body: "Lint it.\n\n## Done when\n- it is linted", note: null}]}' > "$ta/0000000000c5.json" || fail "the scan could not be written"
  out=$(loop pattern-scan file 0000000000c5 2>&1) && fail "pattern-scan file filed a card of the closed pattern g1: $out"
  [[ $out == *"its target gone/lint.sh is no longer in the project"* ]] || fail "pattern-scan file did not give g1's closed reason: $out"
  jq -e '.patterns[0].status == "closed"' "$ta/patterns.json" > /dev/null || fail "pattern-scan file changed g1's status: $(cat "$ta/patterns.json")"
}

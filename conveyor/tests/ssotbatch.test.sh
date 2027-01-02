#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# SSOT batch filing, queue approval and area and body limits.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ssot.sh"

# Bug it catches (#3694): invalid --batch flags (duplicate, or on suite-plan / pattern-scan) or upfront gates
# (missing Done-when even under testissues=off, private email edit, dismissed finding) filing instead of failing closed.
t_ssotfilebatchrefuse() {
  tasetup
  local ta=$ST/testactions id=abcdef012345 id2=fedcba543210 spid=1234567890ab psid=2345678901bc sha out rc
  sha=$(git -C "$R" rev-parse HEAD)
  mkdir -p "$ta/ssot"
  ssot_seed_batch_rec "$ta/$id.json" "$id" "$sha"
  jq -cn --arg id "$spid" '{id: $id, action: "suite-plan", state: "done", cards: [{n: 1, wave: 1, depends: [], title: "Plan", body: "## Done when\n- OK"}]}' > "$ta/$spid.json" || fail "seed sp"
  jq -cn --arg id "$psid" '{id: $id, action: "pattern-scan", state: "done", patterns: [{id: "p-one"}], cards: [{n: 1, pattern: "p-one", tier: "LINT", title: "Pat", body: "## Done when\n- OK"}]}' > "$ta/$psid.json" || fail "seed ps"
  loop control rules testissues=off > /dev/null 2>&1 || fail "testissues off"
  out=$(loop ssot-audit file "$id" --batch --batch 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == "usage: conveyor.sh ssot-audit file "* ]] || fail "duplicate --batch not refused ($rc): $out"
  out=$(loop suite-plan file "$spid" --batch 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == "usage: conveyor.sh suite-plan file "* ]] || fail "suite-plan accepted --batch ($rc): $out"
  out=$(loop pattern-scan file "$psid" --batch 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == "usage: conveyor.sh pattern-scan file "* ]] || fail "pattern-scan accepted --batch ($rc): $out"
  jq -c --arg id "$id2" '.id = $id | .cards[1].body = "No checklist here"' "$ta/$id.json" > "$ta/$id2.json" || fail "seed bad dw"
  out=$(loop ssot-audit file "$id2" --cards 1,2 --batch 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"Done when"* ]] || fail "missing Done-when not refused under --batch ($rc): $out"
  out=$(loop ssot-audit file "$id" --cards 1,2 --batch --edit 2 "Email card" $'Mail user@example.com\n\n## Done when\n- Fixed' 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"email"* ]] || fail "private email edit not refused under --batch ($rc): $out"
  jq -cn '{version: 1, watermarkSha: null, lastScanId: null, lastScanAt: null, lastCoverage: null, findings: [{pairId: "wrapper-bypass:3333333333333333", status: "Dismissed"}]}' > "$ta/ssot/findings.json"
  out=$(loop ssot-audit file "$id" --cards 1,3 --batch 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"dismissed"* ]] || fail "dismissed finding not refused under --batch ($rc): $out"
  [ ! -s "$STUB/filed" ] && [ ! -s "$ta/cards.json" ] || fail "refused batch commands filed something"
}

# Bug it catches (#3694, #3789): `ssot-audit file --batch` filing one separate issue per finding instead of area-grouped,
# rules.batchsize-bounded batch issues, dropping `:startLine-endLine` from Canonical/Copy locations, failing to record the
# shared ref on every bundled card in .filed and ssot/findings.json, or failing to land bundled findings together.
t_ssotfilebatch() {
  tasetup
  local ta=$ST/testactions id=abcdef012345 sha out b1body b2body
  sha=$(git -C "$R" rev-parse HEAD)
  mkdir -p "$ta/ssot"
  ssot_seed_batch_rec "$ta/$id.json" "$id" "$sha"
  jq -c '.labels.areaPaths = {paths: {"src/api/": "area:api", "src/ui/": "area:ui"}, other: "area:other"}' "$R/.conveyor/project.json" > "$R/.conveyor/project.json.t" \
    && mv "$R/.conveyor/project.json.t" "$R/.conveyor/project.json" || fail "set areaPaths"
  loop control rules testissues=on > /dev/null 2>&1 && loop control rules batchsize=2 > /dev/null 2>&1 || fail "set rules"
  loop control start held >/dev/null || fail "start held"
  out=$(loop ssot-audit file "$id" --cards 1,2,3,4,5 --batch --queue --edit 2 "Custom title 2" $'## Cause\nEdited cause 2\n\n## Done when\n- Edited item 2' 2>&1) || fail "batch file failed: $out"
  jq -e '([100101,100102,100103] - .startSeen == []) and (.held == [])' "$ST/control.json" >/dev/null \
    || fail "confirmed area batches still need Held Intake approval: $out"
  grep -qE '^Batch 1 \(cards 1,3\): .*/issues/100101$' <<<"$out" \
    && grep -qE '^Batch 2 \(cards 2\): .*/issues/100102$' <<<"$out" \
    && grep -qE '^Batch 3 \(cards 4,5\): .*/issues/100103$' <<<"$out" \
    || fail "unexpected batch stdout lines: $out"
  [ "$(wc -l < "$STUB/filed")" = 3 ] || fail "expected 3 batch issues (not 5): $(wc -l < "$STUB/filed")"
  jq -se '.[0].title == "SSOT drift batch: area:api (2 findings)" and any(.[0].labels[]; .name == "P1") and any(.[0].labels[]; .name == "area:api")
    and .[1].title == "SSOT drift batch: area:api (1 finding)" and all(.[1].labels[]; .name != "P0" and .name != "P1" and .name != "P2") and any(.[1].labels[]; .name == "area:api")
    and .[2].title == "SSOT drift batch: area:ui (2 findings)" and any(.[2].labels[]; .name == "P2") and any(.[2].labels[]; .name == "area:ui")' "$STUB/filed" > /dev/null \
    || fail "batch issue titles/labels wrong: $(cat "$STUB/filed")"
  b1body=$(jq -sr '.[0].body' "$STUB/filed")
  grep -Fq "commit \`$sha\`" <<<"$b1body" && grep -Fq '### F1: Consolidate parse_tok' <<<"$b1body" && grep -Fq '### F2: Use api_get in sync' <<<"$b1body" \
    && grep -Fq -- '- Canonical: `src/api/auth.py:1-8` (`parse_tok`)' <<<"$b1body" && grep -Fq -- '- Copy: `src/api/login.py:10-17` (`read_tok`)' <<<"$b1body" \
    && grep -Fq -- '- Canonical: `src/api/http.py:20-30` (`api_get`)' <<<"$b1body" && grep -Fq -- '- Copy: `src/api/sync.py:40-48` (`sync_now`)' <<<"$b1body" \
    && grep -Fq '# keep fenced comment' <<<"$b1body" && grep -Fq -- '- F1: src/api/login.py calls parse_tok.' <<<"$b1body" \
    && grep -Fq -- '- F2: src/api/sync.py calls api_get.' <<<"$b1body" || fail "batch 1 body missing expected sections: $b1body"
  b2body=$(jq -sr '.[1].body' "$STUB/filed")
  grep -Fq '### F1: Custom title 2' <<<"$b2body" && grep -Fq -- '- Canonical: `src/api/cfg.py:3` (`API_TIMEOUT`)' <<<"$b2body" \
    && grep -Fq -- '- Copy: `src/api/client.py:5` (`API_TIMEOUT`)' <<<"$b2body" && grep -Fq -- '- F1: Edited item 2' <<<"$b2body" \
    || fail "batch 2 body missing --edit override or line numbers: $b2body"
  jq -e '.filed["1"] == "#100101" and .filed["3"] == "#100101" and .filed["2"] == "#100102" and .filed["4"] == "#100103" and .filed["5"] == "#100103"' "$ta/$id.json" > /dev/null \
    || fail "record .filed map missing shared batch refs: $(jq -c .filed "$ta/$id.json")"
  jq -e 'any(.findings[]; .pairId == "duplicate-helper:1111111111111111" and .status == "Filed" and .filedIssue == 100101)
    and any(.findings[]; .pairId == "wrapper-bypass:3333333333333333" and .status == "Filed" and .filedIssue == 100101)
    and any(.findings[]; .pairId == "wrapper-bypass:4444444444444444" and .status == "Filed" and .filedIssue == 100103)
    and any(.findings[]; .pairId == "duplicate-helper:5555555555555555" and .status == "Filed" and .filedIssue == 100103)' "$ta/ssot/findings.json" > /dev/null \
    || fail "ssot/findings.json missing shared Filed refs: $(cat "$ta/ssot/findings.json")"
  # Landing batch 1 issue (#100101) transitions BOTH bundled findings (p1 & p3) to Landed while batch 3 findings stay Filed.
  jq -cn --arg s "$sha" '{card: "c-batch-1", issue: 100101, step: "landed", time: "2026-12-18T12:00:00Z", result: "ok", sha: $s, reason: "", repo: "r"}' >> "$ST/cards.jsonl"
  fx_in '. "'"$SRC"'/lib/ssotaudit.sh" || exit 1; ssotland'
  [ "$RC" = 0 ] && jq -e --arg s "$sha" 'any(.findings[]; .pairId == "duplicate-helper:1111111111111111" and .status == "Landed" and .landedSha == $s)
    and any(.findings[]; .pairId == "wrapper-bypass:3333333333333333" and .status == "Landed" and .landedSha == $s)
    and any(.findings[]; .pairId == "wrapper-bypass:4444444444444444" and .status == "Filed")' "$ta/ssot/findings.json" > /dev/null \
    || fail "ssotland did not transition all batch 1 findings together: $(cat "$ta/ssot/findings.json")"
}

# Bug it catches (#3694): under no-issue mode (rules.testissues=off, no areaPaths), --batch failing to keep a 1-card
# selection single-card, failing to split on SSOT_BATCH_BODY_MAX, or failing to record and land a shared batch card id.
t_ssotfilebatchnoissue() {
  tasetup
  local ta=$ST/testactions id=112233445566 sha out c1 c2
  sha=$(git -C "$R" rev-parse HEAD)
  mkdir -p "$ta/ssot"
  loop control rules testissues=off > /dev/null 2>&1 || fail "testissues off"
  ssot_seed_batch_rec "$ta/$id.json" "$id" "$sha"
  out=$(loop ssot-audit file "$id" --cards 1 --batch --queue 2>&1) || fail "1-card --batch failed: $out"
  jq -e '.cards | length == 1 and .[0].held != true' "$ta/cards.json" >/dev/null || fail "local singleton held: $out"
  [[ $out == "Card 1, wave 1: card "* ]] || fail "1-card --batch did not stay single-card: $out"
  out=$(SSOT_BATCH_BODY_MAX=650 loop ssot-audit file "$id" --cards 2,3 --batch --prio P0 --held 2>&1) || fail "body-limit split failed: $out"
  grep -qE '^Batch 1 \(cards 3\): c' <<<"$out" && grep -qE '^Batch 2 \(cards 2\): c' <<<"$out" \
    && jq -e 'any(.cards[]; .title == "SSOT drift batch (1 finding)" and (.labels | index("P0") != null) and .held == true)' "$ta/cards.json" > /dev/null \
    || fail "body-limit split did not split cards 3 and 2 with P0/held: $out"
  out=$(loop ssot-audit file "$id" --cards 4,5 --batch --held 2>&1) || fail "no-issue batch failed: $out"
  c1=$(sed -nE 's/^Batch 1 \(cards 4,5\): (c[^[:space:]]+)$/\1/p' <<<"$out")
  [ -n "$c1" ] && jq -e --arg c "$c1" 'any(.cards[]; .id == $c and .title == "SSOT drift batch (2 findings)" and .held == true)' "$ta/cards.json" > /dev/null \
    || fail "no-issue batch card missing or wrong: $out / $(cat "$ta/cards.json")"
  jq -e --arg c "$c1" '.filed["4"] == $c and .filed["5"] == $c' "$ta/$id.json" > /dev/null \
    || fail "no-issue .filed missing shared card id: $(jq -c .filed "$ta/$id.json")"
  jq -cn --arg c "$c1" --arg s "$sha" '{card: $c, issue: 0, step: "landed", time: "2026-12-18T12:05:00Z", result: "ok", sha: $s, reason: "", repo: "r"}' >> "$ST/cards.jsonl"
  fx_in '. "'"$SRC"'/lib/ssotaudit.sh" || exit 1; ssotland'
  c2=$(jq -r '[.findings[] | select((.pairId == "wrapper-bypass:4444444444444444" or .pairId == "duplicate-helper:5555555555555555") and .status == "Landed")] | length' "$ta/ssot/findings.json")
  [ "$RC" = 0 ] && [ "$c2" = 2 ] || fail "ssotland did not land both no-issue batch findings (got $c2): $(cat "$ta/ssot/findings.json")"
}

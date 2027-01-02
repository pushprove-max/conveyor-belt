#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: SSOT pair-endpoint binding, retry labels, miscredited held findings, and old-scan filing guard.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ssot.sh"

_ssot_seed_three() {
  mkdir -p "$R/src" "$ta/ssot"
  printf 'RETRY_WINDOW = 10\nHELD_LIMIT = 1\n' > "$R/src/a.py"
  printf 'RETRY_WINDOW = 20\nHELD_LIMIT = 2\n' > "$R/src/b.py"
  printf 'RETRY_WINDOW = 30\n' > "$R/src/c.py"
  git -C "$R" add src && git -C "$R" commit -qm 'three-file contract plus held pair' || fail "seed contracts"
  sha=$(git -C "$R" rev-parse HEAD)
  dos=$(python3 "$SRC/tools/ssotaudit.py" --repo "$R" --sha "$sha" --project "$(basename "$R")")
  read -r p_ab p_ac p_bc p_held < <(jq -r '
    (.candidates[] | select(.key == "retry_window") | .pairs) as $p
    | [($p | to_entries[] | select((.value | map(.path)) == ["src/a.py","src/b.py"]) | .key),
       ($p | to_entries[] | select((.value | map(.path)) == ["src/a.py","src/c.py"]) | .key),
       ($p | to_entries[] | select((.value | map(.path)) == ["src/b.py","src/c.py"]) | .key),
       (first(.candidates[] | select(.key == "held_limit") | .pairIds[0]))] | @tsv' <<<"$dos")
  [ -n "$p_ab" ] && [ -n "$p_ac" ] && [ -n "$p_bc" ] && [ -n "$p_held" ] || fail "missing seeded pairs"
}

# Bug it catches (#4959): multi-location SSOT groups crediting quotes from another pair, losing distinct
# endpoint labels in unjudged retry rows, or letting a retry duplicate findings or drop Dismissed history.
t_ssotpairbind() {
  tasetup; : > "$STUB/ta-go"
  local ta=$ST/testactions sha dos p_ab p_ac p_bc p_held id1 id2
  _ssot_seed_three
  jq -cn --arg p "$p_held" '{version:1, watermarkSha:null, lastScanId:null, lastScanAt:null, lastCoverage:null,
    findings:[{pairId:$p, status:"Dismissed", dismissReason:"intentional", dismissedAt:"2027-01-01T00:00:00Z"}]}' > "$ta/ssot/findings.json"
  # Judge skips p_bc, cites valid quotes from (a, c) for p_ab (wrong pair), and omits p_ac.
  cat > "$STUB/ta-last" <<EOF
SKIP: $p_bc | Separate limits

FINDING: $p_ab
KIND: Fact
CONDITION: Diverged
FIX: CONSOLIDATE
SUMMARY: Sync RETRY_WINDOW
CANONICAL: src/a.py:1 | RETRY_WINDOW
CANONICAL QUOTE:
RETRY_WINDOW = 10
END QUOTE
COPY: src/c.py:1 | RETRY_WINDOW
COPY QUOTE:
RETRY_WINDOW = 30
END QUOTE
END FINDING

CARD: Sync RETRY_WINDOW
FOR: $p_ab
## Cause
Wrong pair quotes.
> SKIP: $p_ac | Intentional

## Done when
- Share one RETRY_WINDOW.
END CARD
EOF
  id1=$(loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id1 =~ ^[0-9a-f]{12}$ ]] || fail "scan1: $id1"
  # wait_until: background judge run persists unjudged labels and held watermark on completion.
  wait_until "[ \"\$(tarec $id1 .state)\" = failed ]" "cat '$ta/$id1.json' '$ta/$id1.err'" || fail "mismatched pair reported complete"
  jq -e --arg ab "$p_ab" --arg ac "$p_ac" --arg bc "$p_bc" '
    .watermarkHeld == true and .coverage.reviewedPairs == 1 and .coverage.remainingPairs == 2
    and ([.unjudged[].pairId] | sort) == ([$ab, $ac] | sort)
    and (.unjudged | map(.location) | unique | length) == 2
    and any(.unjudged[]; .pairId == $ab and (.endpoints | length) == 2 and (.reason | contains("src/a.py") and contains("src/b.py")))
    and any(.unjudged[]; .pairId == $ac and (.endpoints | length) == 2)
    and any(.skipped[]; .pairId == $bc and .fingerprint)' "$ta/$id1.json" >/dev/null \
    || fail "partial mismatch record wrong: $(cat "$ta/$id1.json")"
  jq -e --arg ab "$p_ab" --arg bc "$p_bc" '.watermarkSha == null and .skippedLedger[$bc] != null
    and all(.findings[]; .pairId != $ab)' "$ta/ssot/findings.json" >/dev/null \
    || fail "wrong-pair finding credited or watermark advanced: $(cat "$ta/ssot/findings.json")"
  # E14: a standalone <details> line makes the fence reader refuse the reply; it must fail closed instead of clearing
  # the fence map and crediting the indented SKIP example for p_ac.
  cat > "$STUB/ta-last" <<EOF
FINDING: $p_ab
KIND: Fact
CONDITION: Diverged
FIX: CONSOLIDATE
SUMMARY: Sync RETRY_WINDOW between a and b
CANONICAL: src/b.py:1 | RETRY_WINDOW
CANONICAL QUOTE:
RETRY_WINDOW = 20
END QUOTE
COPY: src/a.py:1 | RETRY_WINDOW
COPY QUOTE:
RETRY_WINDOW = 10
END QUOTE
END FINDING

CARD: Sync RETRY_WINDOW between a and b
FOR: $p_ab
## Cause
src/a.py and src/b.py define different RETRY_WINDOW values.

    SKIP: $p_ac | Indented code example must not credit $p_ac

<details>
## Done when
- src/a.py and src/b.py share one RETRY_WINDOW.
END CARD
EOF
  local id2b
  id2b=$(loop testaction ssot-audit --retry "$id1" --model claude:m:low "$p_ab" "$p_ac" 2>&1) && [[ $id2b =~ ^[0-9a-f]{12}$ ]] || fail "e14 retry: $id2b"
  # wait_until: targeted retry with unparseable HTML tag must fail closed and leave p_ac unjudged.
  wait_until "s=\$(tarec $id2b .state); [ \"\$s\" != running ] && [ \"\$s\" != queued ] && [ -n \"\$s\" ]" "cat '$ta/$id2b.json' '$ta/$id2b.err'" || fail "e14 retry hung"
  [ "$(tarec "$id2b" .state)" = failed ] || fail "e14 unparseable reply credited verdicts: $(cat "$ta/$id2b.json")"
  jq -e --arg ab "$p_ab" --arg ac "$p_ac" '
    ([.unjudged[].pairId] | sort) == ([$ab, $ac] | sort)
    and (.skipped | any(.why | contains("the fence reader cannot read the text of the scan")))' "$ta/$id2b.json" >/dev/null \
    || fail "e14 unparseable reply did not fail closed: $(cat "$ta/$id2b.json")"
  # Targeted retry with valid reversed quotes for p_ab, quoted SKIP and indented code-block SKIP for p_ac inside CARD.
  cat > "$STUB/ta-last" <<EOF
FINDING: $p_ab
KIND: Fact
CONDITION: Diverged
FIX: CONSOLIDATE
SUMMARY: Sync RETRY_WINDOW between a and b
CANONICAL: src/b.py:1 | RETRY_WINDOW
CANONICAL QUOTE:
RETRY_WINDOW = 20
END QUOTE
COPY: src/a.py:1 | RETRY_WINDOW
COPY QUOTE:
RETRY_WINDOW = 10
END QUOTE
END FINDING

CARD: Sync RETRY_WINDOW between a and b
FOR: $p_ab
## Cause
src/a.py and src/b.py define different RETRY_WINDOW values.
> SKIP: $p_ac | Quoted example must not credit $p_ac

    SKIP: $p_ac | Indented code example must not credit $p_ac

## Done when
- src/a.py and src/b.py share one RETRY_WINDOW.
END CARD
EOF
  id2=$(loop testaction ssot-audit --retry "$id2b" --model claude:m:low "$p_ab" "$p_ac" 2>&1) && [[ $id2 =~ ^[0-9a-f]{12}$ ]] || fail "retry: $id2"
  # wait_until: targeted retry must keep p_ac unjudged when only a quoted SKIP example appeared inside CARD.
  wait_until "s=\$(tarec $id2 .state); [ \"\$s\" != running ] && [ \"\$s\" != queued ] && [ -n \"\$s\" ]" "cat '$ta/$id2.json' '$ta/$id2.err'" || fail "retry 1 hung"
  [ "$(tarec "$id2" .state)" = failed ] || fail "quoted SKIP inside CARD credited p_ac: $(cat "$ta/$id2.json")"
  jq -e --arg ab "$p_ab" --arg ac "$p_ac" '
    ([.unjudged[].pairId] == [$ac]) and any(.cards[]; .pairId == $ab)' "$ta/$id2.json" >/dev/null \
    || fail "quoted SKIP broke card or credited p_ac: $(cat "$ta/$id2.json")"
  # Retry p_ac explicitly with a real SKIP line to finish coverage cleanly.
  printf 'SKIP: %s | Intentional parallel\n' "$p_ac" > "$STUB/ta-last"
  local id3
  id3=$(loop testaction ssot-audit --retry "$id2" --model claude:m:low "$p_ac" 2>&1) && [[ $id3 =~ ^[0-9a-f]{12}$ ]] || fail "retry ac: $id3"
  # wait_until: targeted background retry updates the store and advances watermark when clean.
  wait_until "s=\$(tarec $id3 .state); [ \"\$s\" != running ] && [ \"\$s\" != queued ] && [ -n \"\$s\" ]" "cat '$ta/$id3.json' '$ta/$id3.err'" || fail "retry 2 hung"
  [ "$(tarec "$id3" .state)" = done ] || fail "retry did not end done: $(cat "$ta/$id3.json" "$ta/$id3.err")"
  jq -e --arg s "$sha" --arg ab "$p_ab" --arg ac "$p_ac" --arg bc "$p_bc" --arg h "$p_held" '
    .watermarkSha == $s and ([.findings[] | select(.pairId == $ab)] | length) == 1
    and any(.findings[]; .pairId == $ab and .status == "Open" and .canonical.path == "src/b.py" and .copy.path == "src/a.py")
    and any(.findings[]; .pairId == $h and .status == "Dismissed" and .dismissReason == "intentional")
    and .skippedLedger[$ac] != null and .skippedLedger[$bc] != null' "$ta/ssot/findings.json" >/dev/null \
    || fail "retry lost history or miscredited store: $(cat "$ta/ssot/findings.json")"
}

# Bug it catches (#4959 E6, E7): a filed miscredited finding skipping review of its claimed pair on a fresh audit,
# or `ssot-audit file` filing an old miscredited card after the store holds the corrected finding.
t_ssotmiscredited() {
  tasetup; : > "$STUB/ta-go"
  local ta=$ST/testactions sha dos p_ab p_ac p_bc p_held id1 id2 out rc
  _ssot_seed_three
  # E11: p_ab is Filed citing p_bc (miscredited). Fresh audit must still require review of BOTH p_ab and p_bc.
  jq -cn --arg ab "$p_ab" --arg h "$p_held" '{version:1, watermarkSha:null, lastScanId:null, lastScanAt:null, lastCoverage:null,
    findings:[
      {pairId:$ab, key:"retry_window", status:"Filed", filedIssue:7,
       canonical:{path:"src/b.py", symbol:"RETRY_WINDOW", startLine:1, endLine:1},
       copy:{path:"src/c.py", symbol:"RETRY_WINDOW", startLine:1, endLine:1}},
      {pairId:$h, status:"Dismissed", dismissReason:"intentional", dismissedAt:"2027-01-01T00:00:00Z"}]}' > "$ta/ssot/findings.json"
  printf 'SKIP: %s | Separate\n' "$p_ac" > "$STUB/ta-last"
  id1=$(loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id1 =~ ^[0-9a-f]{12}$ ]] || fail "e6 scan1: $id1"
  # wait_until: background run finishes with both p_ab and p_bc left unjudged and watermark held.
  wait_until "[ \"\$(tarec $id1 .state)\" = failed ]" "cat '$ta/$id1.json' '$ta/$id1.err'" || fail "e11 scan completed without reviewing p_ab and p_bc"
  jq -e --arg ab "$p_ab" --arg bc "$p_bc" '.watermarkHeld == true and ([.unjudged[].pairId] | sort) == ([$ab, $bc] | sort)' "$ta/$id1.json" >/dev/null \
    || fail "e11 wrong unjudged set: $(cat "$ta/$id1.json")"
  # Answering p_ab with valid quotes and skipping p_bc makes corrected p_ab Open in findings, keeps legacy Filed #7 in
  # legacyFindings, and advances the watermark (E12).
  cat > "$STUB/ta-last" <<EOF
SKIP: $p_bc | Separate limits

FINDING: $p_ab
KIND: Fact
CONDITION: Diverged
FIX: CONSOLIDATE
SUMMARY: Sync RETRY_WINDOW between a and b
CANONICAL: src/a.py:1 | RETRY_WINDOW
CANONICAL QUOTE:
RETRY_WINDOW = 10
END QUOTE
COPY: src/b.py:1 | RETRY_WINDOW
COPY QUOTE:
RETRY_WINDOW = 20
END QUOTE
END FINDING

CARD: Sync RETRY_WINDOW between a and b
FOR: $p_ab
## Cause
a.py and b.py diverge.

## Done when
- Share one value.
END CARD
EOF
  id2=$(loop testaction ssot-audit --retry "$id1" --model claude:m:low "$p_ab" "$p_bc" 2>&1) && [[ $id2 =~ ^[0-9a-f]{12}$ ]] || fail "e11 retry: $id2"
  # wait_until: targeted retry accepts p_ab and p_bc, displaces legacy Filed #7 to legacyFindings, and advances watermark.
  wait_until "[ \"\$(tarec $id2 .state)\" = done ]" "cat '$ta/$id2.json' '$ta/$id2.err'" || fail "e11 retry failed"
  jq -e --arg s "$sha" --arg ab "$p_ab" '.watermarkSha == $s
    and ([.findings[] | select(.pairId == $ab)] | length) == 1
    and any(.findings[]; .pairId == $ab and .status == "Open" and .canonical.path == "src/a.py" and .copy.path == "src/b.py")
    and any(.legacyFindings[]; .pairId == $ab and .status == "Filed" and .filedIssue == 7 and .canonical.path == "src/b.py" and .copy.path == "src/c.py")' \
    "$ta/ssot/findings.json" >/dev/null || fail "e12 store wrong before filing: $(cat "$ta/ssot/findings.json")"
  # Filing corrected retry card for p_ab succeeds without overwriting legacy filedIssue 7 for p_bc (E13).
  loop control rules testissues=off >/dev/null 2>&1 || fail "set testissues off"
  out=$(loop ssot-audit file "$id2" --cards 1 2>&1) || fail "corrected p_ab card was blocked by legacy p_bc filing: $out"
  jq -e --arg ab "$p_ab" '
    ([.findings[] | select(.pairId == $ab)] | length) == 1
    and any(.findings[]; .pairId == $ab and .status == "Filed" and .filedIssue != 7 and .canonical.path == "src/a.py" and .copy.path == "src/b.py")
    and any(.legacyFindings[]; .pairId == $ab and .status == "Filed" and .filedIssue == 7 and .canonical.path == "src/b.py" and .copy.path == "src/c.py")' \
    "$ta/ssot/findings.json" >/dev/null || fail "e13 corrected filing corrupted legacy history: $(cat "$ta/ssot/findings.json")"
  # E13: landing corrected p_ab while legacy #7 remains Filed lets `ssot-audit verify` select and verify the corrected card.
  jq -c --arg ab "$p_ab" --arg s "$sha" '.findings |= map(if .pairId == $ab then .status = "Landed" | .landedSha = $s else . end)' \
    "$ta/ssot/findings.json" > "$ta/ssot/findings.json.tmp" && mv "$ta/ssot/findings.json.tmp" "$ta/ssot/findings.json" || fail "mark landed"
  out=$(loop ssot-audit verify "$p_ab" 2>&1) || fail "e13 verify picked legacy row: $out"
  jq -e --arg ab "$p_ab" '
    any(.findings[]; .pairId == $ab and .status == "Still present")
    and any(.legacyFindings[]; .pairId == $ab and .status == "Filed" and .filedIssue == 7)' \
    "$ta/ssot/findings.json" >/dev/null || fail "e13 verify mutated legacy row: $(cat "$ta/ssot/findings.json")"
  # Filing a separate scan record carrying the same corrected p_ab card must be refused as already Still present.
  jq -c '.id = "222222222222" | del(.filed)' "$ta/$id2.json" > "$ta/222222222222.json" || fail "copy retry record"
  out=$(loop ssot-audit file 222222222222 --cards 1 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"already Still present"* ]] || fail "duplicate filing of corrected p_ab not refused (rc=$rc): $out"
  # Filing a card for p_bc must still be refused because legacy #7 in legacyFindings holds that cited pair.
  jq -cn --arg s "$sha" --arg bc "$p_bc" --arg p "$(basename "$R")" '{
    id:"333333333333", action:"ssot-audit", project:$p, commit:$s, area:null, state:"done",
    start:"2027-01-01T00:00:00Z", end:"2027-01-01T00:01:00Z", filed:{},
    findings:[{pairId:$bc, key:"retry_window",
      canonical:{path:"src/b.py", symbol:"RETRY_WINDOW", startLine:1, endLine:1},
      copy:{path:"src/c.py", symbol:"RETRY_WINDOW", startLine:1, endLine:1}}],
    cards:[{n:1, wave:1, depends:[], condition:"Diverged", pairId:$bc, title:"Dup of legacy cited pair",
      body:"## Cause\nDuplicate.\n\n## Done when\n- Share.\n"}]}' > "$ta/333333333333.json"
  out=$(loop ssot-audit file 333333333333 --cards 1 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"already Filed under $p_ab"* ]] || fail "legacy cited pair duplicate not refused (rc=$rc): $out"

  # E7: store holds corrected Open p_ab, while old scan record holds miscredited p_ab citing p_bc.
  jq -cn --arg ab "$p_ab" '{version:1, watermarkSha:null, lastScanId:null, lastScanAt:null, lastCoverage:null,
    findings:[{pairId:$ab, key:"retry_window", status:"Open",
      canonical:{path:"src/a.py", symbol:"RETRY_WINDOW", startLine:1, endLine:1},
      copy:{path:"src/b.py", symbol:"RETRY_WINDOW", startLine:1, endLine:1}}]}' > "$ta/ssot/findings.json"
  jq -cn --arg s "$sha" --arg ab "$p_ab" --arg p "$(basename "$R")" '{
    id:"111111111111", action:"ssot-audit", project:$p, commit:$s, area:null, state:"done",
    start:"2027-01-01T00:00:00Z", end:"2027-01-01T00:01:00Z", filed:{},
    findings:[{pairId:$ab, key:"retry_window",
      canonical:{path:"src/b.py", symbol:"RETRY_WINDOW", startLine:1, endLine:1},
      copy:{path:"src/c.py", symbol:"RETRY_WINDOW", startLine:1, endLine:1}}],
    cards:[{n:1, wave:1, depends:[], condition:"Diverged", pairId:$ab, title:"Old miscredited card",
      body:"## Cause\nWrong pair.\n\n## Done when\n- Fix it.\n"}]}' > "$ta/111111111111.json"
  out=$(loop ssot-audit file 111111111111 --cards 1 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"$p_bc"* && $out == *"re-review required"* ]] \
    || fail "e7 old miscredited card was not refused (rc=$rc): $out"
  # E7: removing the findings store must still refuse filing the old miscredited scan record.
  rm -f "$ta/ssot/findings.json"
  out=$(loop ssot-audit file 111111111111 --cards 1 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"$p_bc"* && $out == *"re-review required"* ]] \
    || fail "e7 missing store bypassed scan-record check (rc=$rc): $out"
  # E18: landing legacy issue #7 when RETRY_WINDOW is removed from src/c.py (while src/a.py and src/b.py still differ)
  # must verify the displaced B/C endpoints, not the stored A/B pair ID.
  local sha_noc
  printf 'OTHER_LIMIT = 30\n' > "$R/src/c.py"
  git -C "$R" add src/c.py && git -C "$R" commit -qm 'remove RETRY_WINDOW from c.py' || fail "remove RETRY_WINDOW from c.py"
  sha_noc=$(git -C "$R" rev-parse HEAD)
  jq -cn --arg s "$sha" --arg ab "$p_ab" --arg p "$(basename "$R")" '{version:1, watermarkSha:$s, lastScanId:null, lastScanAt:null, lastCoverage:null,
    findings:[{pairId:$ab, key:"retry_window", status:"Still present", filedIssue:8, filedIssues:[8], landedSha:$s,
      canonical:{path:"src/a.py", symbol:"RETRY_WINDOW", startLine:1, endLine:1},
      copy:{path:"src/b.py", symbol:"RETRY_WINDOW", startLine:1, endLine:1}}],
    legacyFindings:[{pairId:$ab, key:"retry_window", status:"Filed", filedIssue:7, filedIssues:[7],
      canonical:{path:"src/b.py", symbol:"RETRY_WINDOW", startLine:1, endLine:1},
      copy:{path:"src/c.py", symbol:"RETRY_WINDOW", startLine:1, endLine:1}}]}' > "$ta/ssot/findings.json"
  jq -cn --arg s "$sha_noc" '{card:"c-legacy-7", issue:7, step:"landed", time:"2027-01-01T00:00:00Z", result:"ok", sha:$s, reason:"", repo:"r"}' >> "$ST/cards.jsonl"
  out=$(loop ssot-audit verify 2>&1) || fail "e18 verify failed: $out"
  jq -e --arg ab "$p_ab" --arg s "$sha_noc" '
    any(.legacyFindings[]; .pairId == $ab and .filedIssue == 7 and .landedSha == $s
      and .status == "Could not verify" and (.verifyReason | contains("contract symbol missing, renamed or moved")))
    and any(.findings[]; .pairId == $ab and .filedIssue == 8 and .status == "Still present")' \
    "$ta/ssot/findings.json" >/dev/null || fail "e18 legacy #7 verified wrong pair: $(cat "$ta/ssot/findings.json")"
  printf 'RETRY_WINDOW = 30\n' > "$R/src/c.py"
  git -C "$R" add src/c.py && git -C "$R" commit -qm 'restore RETRY_WINDOW in c.py' || fail "restore RETRY_WINDOW in c.py"
  sha=$(git -C "$R" rev-parse HEAD)

  # E17: a restored legacy finding (status Open) that still holds filed/landed/verified history must survive displacement.
  cat > "$STUB/ta-last" <<EOF
SKIP: $p_bc | Separate limits
SKIP: $p_ac | Separate limits
SKIP: $p_held | Held limit

FINDING: $p_ab
KIND: Fact
CONDITION: Diverged
FIX: CONSOLIDATE
SUMMARY: Sync RETRY_WINDOW between a and b
CANONICAL: src/a.py:1 | RETRY_WINDOW
CANONICAL QUOTE:
RETRY_WINDOW = 10
END QUOTE
COPY: src/b.py:1 | RETRY_WINDOW
COPY QUOTE:
RETRY_WINDOW = 20
END QUOTE
END FINDING

CARD: Sync RETRY_WINDOW between a and b
FOR: $p_ab
## Cause
a.py and b.py diverge.

## Done when
- Share one value.
END CARD
EOF
  jq -cn --arg s "$sha" --arg ab "$p_ab" '{version:1, watermarkSha:null, lastScanId:null, lastScanAt:null, lastCoverage:null,
    findings:[{pairId:$ab, key:"retry_window", status:"Open", filedIssue:7, filedIssues:[7], landedSha:$s,
      verifiedSha:$s, verifiedAt:"2027-01-01T00:01:00Z", verifyReason:"still there", restoredAt:"2027-01-01T00:02:00Z",
      canonical:{path:"src/b.py", symbol:"RETRY_WINDOW", startLine:1, endLine:1},
      copy:{path:"src/c.py", symbol:"RETRY_WINDOW", startLine:1, endLine:1}}]}' > "$ta/ssot/findings.json"
  local id3
  id3=$(loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id3 =~ ^[0-9a-f]{12}$ ]] || fail "e17 scan: $id3"
  # wait_until: fresh scan displaces restored legacy row into legacyFindings while keeping its filing references.
  wait_until "[ \"\$(tarec $id3 .state)\" = done ]" "cat '$ta/$id3.json' '$ta/$id3.err'" || fail "e17 scan failed"
  jq -e --arg ab "$p_ab" '
    any(.findings[]; .pairId == $ab and .status == "Open" and .canonical.path == "src/a.py" and .copy.path == "src/b.py")
    and any(.legacyFindings[]; .pairId == $ab and .status == "Open" and .filedIssue == 7 and (.filedIssues == [7]) and .verifiedSha != null)' \
    "$ta/ssot/findings.json" >/dev/null || fail "e17 restored legacy row lost its filing history: $(cat "$ta/ssot/findings.json")"

  # E19: a displaced dismissal in legacyFindings blocks p_bc until restored via `--legacy`, without touching active p_ab.
  jq -cn --arg ab "$p_ab" '{version:1, watermarkSha:null, lastScanId:null, lastScanAt:null, lastCoverage:null,
    findings:[{pairId:$ab, key:"retry_window", status:"Dismissed", dismissReason:"old dismissal", dismissedAt:"2027-01-01T00:00:00Z",
      canonical:{path:"src/b.py", symbol:"RETRY_WINDOW", startLine:1, endLine:1},
      copy:{path:"src/c.py", symbol:"RETRY_WINDOW", startLine:1, endLine:1}}]}' > "$ta/ssot/findings.json"
  local id4
  id4=$(loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id4 =~ ^[0-9a-f]{12}$ ]] || fail "e19 scan: $id4"
  # wait_until: fresh scan moves dismissed legacy row into legacyFindings and writes corrected p_ab in findings.
  wait_until "[ \"\$(tarec $id4 .state)\" = done ]" "cat '$ta/$id4.json' '$ta/$id4.err'" || fail "e19 scan failed"
  out=$(loop ssot-audit file 333333333333 --cards 1 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"already Dismissed under $p_ab"* ]] || fail "e19 displaced dismissal did not block p_bc (rc=$rc): $out"
  # Bug it catches: a stale Restore omitting --legacy falls back to legacyFindings and clears B/C's dismissal.
  out=$(loop ssot-audit dismiss "$p_ab" --why "active dismissal" 2>&1) || fail "e19 active dismiss failed: $out"
  out=$(loop ssot-audit restore "$p_ab" 2>&1) || fail "e19 active restore failed: $out"
  jq -e --arg ab "$p_ab" '
    any(.findings[]; .pairId == $ab and .status == "Open" and .canonical.path == "src/a.py")
    and any(.legacyFindings[]; .pairId == $ab and .status == "Dismissed" and .dismissReason == "old dismissal")' \
    "$ta/ssot/findings.json" >/dev/null || fail "e19 active restore touched legacy row: $(cat "$ta/ssot/findings.json")"
  out=$(loop ssot-audit restore "$p_ab" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"is Open, not Dismissed"* ]] \
    || fail "e19 stale restore without --legacy did not refuse (rc=$rc): $out"
  jq -e --arg ab "$p_ab" 'any(.legacyFindings[]; .pairId == $ab and .status == "Dismissed" and .dismissReason == "old dismissal")' \
    "$ta/ssot/findings.json" >/dev/null || fail "e19 stale restore cleared legacy dismissal: $(cat "$ta/ssot/findings.json")"
  out=$(loop ssot-audit file 333333333333 --cards 1 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"already Dismissed under $p_ab"* ]] || fail "e19 stale restore unblocked p_bc (rc=$rc): $out"
  out=$(loop ssot-audit restore "$p_ab" --legacy 2>&1) || fail "e19 legacy restore failed: $out"
  jq -e --arg ab "$p_ab" '
    any(.findings[]; .pairId == $ab and .status == "Open" and .canonical.path == "src/a.py")
    and any(.legacyFindings[]; .pairId == $ab and .status == "Open" and .dismissReason == null and .restoredAt != null)' \
    "$ta/ssot/findings.json" >/dev/null || fail "e19 legacy restore did not clear dismissal: $(cat "$ta/ssot/findings.json")"
  out=$(loop ssot-audit file 333333333333 --cards 1 2>&1) || fail "e19 p_bc stayed blocked after legacy restore: $out"

  # E8: Still present and Could not verify under their correct ID must block duplicate CLI filing.
  local st
  for st in "Still present" "Could not verify"; do
    jq -cn --arg ab "$p_ab" --arg st "$st" '{version:1, watermarkSha:null, lastScanId:null, lastScanAt:null, lastCoverage:null,
      findings:[{pairId:$ab, key:"retry_window", status:$st,
        canonical:{path:"src/a.py", symbol:"RETRY_WINDOW", startLine:1, endLine:1},
        copy:{path:"src/b.py", symbol:"RETRY_WINDOW", startLine:1, endLine:1}}]}' > "$ta/ssot/findings.json"
    out=$(loop ssot-audit file 222222222222 --cards 1 2>&1); rc=$?
    [ "$rc" = 2 ] && [[ $out == *"already $st"* ]] \
      || fail "e8 $st under same ID allowed duplicate filing (rc=$rc): $out"
  done
}

# Bug it catches (#4959 E15): _link_cards capping pair findings at MAX_GROUPS (40) when a single wave has 42 pair IDs
# across two 7-file contract groups, dropping two valid findings back into retry.
t_ssotwaveover40() {
  tasetup
  python3 - "$R" "$SRC/tools" <<'PY' || fail "42-pair wave truncated"
import json, os, subprocess, sys, tempfile
repo, tools = sys.argv[1], sys.argv[2]
sys.path.insert(0, tools)
import ssotaudit as sa, ssotaudit_gate as gate
os.makedirs(os.path.join(repo, 'g'), exist_ok=True)
for i in range(1, 8):
    with open(os.path.join(repo, 'g', f'f{i}.py'), 'w', encoding='utf-8') as fh:
        fh.write(f'ALPHA_LIMIT = {i}\nBETA_LIMIT = {i * 10}\n')
subprocess.run(['git', '-C', repo, 'add', 'g'], check=True)
subprocess.run(['git', '-C', repo, 'commit', '-qm', 'two 7-file groups'], check=True)
sha = subprocess.check_output(['git', '-C', repo, 'rev-parse', 'HEAD'], text=True).strip()
dos_text = sa.scan_repo(repo, sha, project='wave42')
doc = json.loads(dos_text)
assert doc['includedGroups'] == 2 and doc['expectedPairs'] == 42, (doc['includedGroups'], doc['expectedPairs'])
chunks = []
for cand in doc['candidates']:
    for pid, (a, b) in cand['pairs'].items():
        qa = open(os.path.join(repo, a['path']), encoding='utf-8').read().splitlines()[a['line'] - 1]
        qb = open(os.path.join(repo, b['path']), encoding='utf-8').read().splitlines()[b['line'] - 1]
        chunks.append(
            f'FINDING: {pid}\nKIND: Fact\nCONDITION: Diverged\nFIX: CONSOLIDATE\nSUMMARY: Sync {cand["key"]}\n'
            f'CANONICAL: {a["path"]}:{a["line"]} | {a["symbol"]}\nCANONICAL QUOTE:\n{qa}\nEND QUOTE\n'
            f'COPY: {b["path"]}:{b["line"]} | {b["symbol"]}\nCOPY QUOTE:\n{qb}\nEND QUOTE\nEND FINDING\n'
            f'CARD: Sync {cand["key"]}\nFOR: {pid}\n## Cause\nDrift.\n## Done when\n- Share.\nEND CARD\n'
        )
with tempfile.TemporaryDirectory() as td:
    dp, tp = os.path.join(td, 'd.json'), os.path.join(td, 'j.txt')
    open(dp, 'w', encoding='utf-8').write(dos_text)
    open(tp, 'w', encoding='utf-8').write('\n'.join(chunks))
    res = json.loads(gate.check_judge_output(repo, sha, dp, tp))
assert len(res['findings']) == 42 and len(res['cards']) == 42 and res['skipped'] == [], (
    len(res['findings']), len(res['cards']), res['skipped'][:3])
PY
}

# Bug it catches (#4959 E1/E2/E3): a cached SSOT preview created before pair-endpoint binding lacks `pairBinding: 1`
# in its versioned key, lacks `pairs` in its batch files, and may hold a pre-upgrade `storeDigest` that included a
# dismissed miscredited ID which `ca_handled` now omits from the untouched store; claim, ca_run/ca_preview_use, and
# --preview must all reject it with the format-change reason instead of `findings store changed` or a generic message.
t_ssotoldpreview() {
  tasetup
  local ta=$ST/testactions sha dos p_ab p_ac p_bc p_held pv old_pid new_pid pv2 pfile bfile old_key old_sd cur_sd out rc rid
  _ssot_seed_three
  # Seed a dismissed miscredited finding ($p_ab citing src/b.py and src/c.py) and leave the store untouched across upgrade.
  jq -cn --arg ab "$p_ab" '{version:1, watermarkSha:null, lastScanId:null, lastScanAt:null, lastCoverage:null,
    findings:[{pairId:$ab, key:"retry_window", status:"Dismissed", dismissReason:"intentional", dismissedAt:"2027-01-01T00:00:00Z",
      canonical:{path:"src/b.py", symbol:"RETRY_WINDOW", startLine:1, endLine:1},
      copy:{path:"src/c.py", symbol:"RETRY_WINDOW", startLine:1, endLine:1}}]}' > "$ta/ssot/findings.json"
  pv=$(loop testaction ssot-audit --preview --model claude:m:low 2>"$STUB/perr") || fail "preview failed: $(cat "$STUB/perr")"
  old_pid=$(jq -r .previewId <<<"$pv")
  [[ $old_pid =~ ^[0-9a-f]{12}$ ]] || fail "bad preview id: $pv"
  pfile="$ta/ssot/previews/$old_pid.json"
  bfile="$ta/ssot/previews/$old_pid.batches/batch-01.json"
  [ -f "$bfile" ] || fail "missing preview batch: $bfile"
  # Simulate a pre-port preview: no `pairBinding`, no `pairs` map, and `storeDigest` computed when ca_handled still
  # excluded the dismissed miscredited ID.
  fx_in '
    . "'"$SRC"'/lib/testdebug.sh" && . "'"$SRC"'/lib/testaction.sh" && . "'"$SRC"'/lib/codeaudit.sh" && ca_spec ssot-audit || exit 1
    ca_scope=$(ca_scope_key "$REPO" "$CA_ACT" "'"$sha"'" "") || exit 1
    ex=$(ca_handled) || exit 1
    old_ex=$(jq -c --arg id "'"$p_ab"'" '\''.ids = ((.ids // []) + [$id] | unique)'\'' <<<"$ex") || exit 1
    printf "%s\t%s\n" "$(ca_preview_exclusions_digest "$ex")" "$(ca_preview_exclusions_digest "$old_ex")"
  '
  [ "$RC" = 0 ] || fail "compute exclusion digests failed ($RC): $(cat "$T/$CASE/run.out" 2>/dev/null)"
  read -r cur_sd old_sd < "$T/$CASE/run.out"
  [ -n "$cur_sd" ] && [ -n "$old_sd" ] && [ "$cur_sd" != "$old_sd" ] \
    || fail "pre-upgrade storeDigest did not differ after omitting miscredited dismissal (cur=$cur_sd old=$old_sd)"
  jq -c '.candidates |= map(del(.pairs))' "$bfile" > "$bfile.tmp" && mv -f "$bfile.tmp" "$bfile" || fail "strip pairs"
  jq -c --arg sd "$old_sd" 'del(.pairBinding) | .storeDigest = $sd' "$pfile" > "$pfile.tmp" && mv -f "$pfile.tmp" "$pfile" || fail "downgrade preview json"
  old_key=$(jq -c '{
    kind, action, repo, commit, area, cli, model, effort,
    fallbacks: (.fallbacks // []), skeptic: (.skeptic // null),
    profile: (.profile // null), storeDigest,
    limits: (.limits // null),
    since: (.since // null), sinceDigest: (.sinceDigest // null),
    diffSpec: (.diffSpec // null), diffs: (.diffs // null), source: (.source // null),
    healsDigest: (.healsDigest // null)
  }' "$pfile" | p_sha256) || fail "old key"
  jq -c --arg k "$old_key" '.key = $k' "$pfile" > "$pfile.tmp" && mv -f "$pfile.tmp" "$pfile" || fail "set old key"

  # 1. --preview-id rejects the old preview cleanly without queuing a run.
  out=$(loop testaction ssot-audit --preview-id "$old_pid" --model claude:m:low 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"pair-endpoint binding format changed"* ]] \
    || fail "--preview-id accepted old SSOT preview (rc=$rc): $out"
  [ "$(find "$ta" -maxdepth 1 -name '*.json' | wc -l)" -eq 0 ] || fail "stale preview queued an action record"

  # 2. A run already queued before upgrade fails at ca_run -> ca_preview_use with the exact refusal reason.
  rid=deadbeef0001
  local rec
  rec=$(jq -cn --arg id "$rid" --arg pid "$old_pid" --arg p "$(basename "$R")" --arg sha "$sha" \
    '{id:$id,action:"ssot-audit",project:$p,commit:$sha,area:null,cli:"claude",model:"m",effort:"low",fallbacks:[],skeptic:null,profile:null,previewId:$pid,state:"queued",retry:null,start:"2027-01-01T00:00:00Z",end:null,limit:60,asked:1}')
  fx_in '
    . "'"$SRC"'/lib/testdebug.sh" && . "'"$SRC"'/lib/testaction.sh" && . "'"$SRC"'/lib/codeaudit.sh" && ca_spec ssot-audit || exit 1
    taqueue() { :; }
    ca_run '"$(printf '%q' "$rec")"' "'"$STUB"'/wt"
  '
  [ "$RC" = 0 ] || fail "ca_run exited $RC: $(cat "$T/$CASE/run.out" 2>/dev/null)"
  jq -e --arg pid "$old_pid" '.state == "failed" and (.reason | contains("is stale (pair-endpoint binding format changed)"))' "$ta/$rid.json" >/dev/null \
    || fail "ca_run did not preserve old SSOT preview refusal reason: $(cat "$ta/$rid.json")"
  [ ! -e "$ta/ssot/$rid.batches" ] || fail "ca_run copied invalid old SSOT batch"
  [ -f "$pfile" ] || fail "refused old preview should remain unconsumed"

  # 3. --preview skips the old preview, scans fresh with pairBinding: 1, and reuses the fresh preview on repeat.
  pv2=$(loop testaction ssot-audit --preview --model claude:m:low 2>"$STUB/perr") || fail "fresh preview failed: $(cat "$STUB/perr")"
  new_pid=$(jq -r .previewId <<<"$pv2")
  jq -e --arg old "$old_pid" '.reused == false and .previewId != $old and .pairBinding == 1' <<<"$pv2" >/dev/null \
    || fail "--preview reused invalid old preview: $pv2"
  pv=$(loop testaction ssot-audit --preview --model claude:m:low 2>"$STUB/perr") || fail "reuse preview failed: $(cat "$STUB/perr")"
  jq -e --arg id "$new_pid" '.reused == true and .previewId == $id and .pairBinding == 1' <<<"$pv" >/dev/null \
    || fail "--preview failed to reuse valid SSOT preview: $pv"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: `testaction ssot-audit` runner, off-lock pre-scanner, zero-candidate skip, pinned-SHA proof gates,
# truncated coverage watermark hold, dismissal persistence across line shifts, restore, card filing, landing
# verification (`Verified`, `Still present`, `Could not verify`), and stop semantics (lib/codeaudit.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ssot.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh"

# A private SKIP must not suppress review. A safe SKIP must eliminate the next model call.
t_ssotskipledger() {
  tasetup; : > "$STUB/ta-go"
  local pid id ta=$ST/testactions reason
  pid=$(ssot_seed_dup) && [ -n "$pid" ] || fail "missing pairId"
  for reason in test@example.com "Separate formats" unchanged; do
    local want=done; [ "$reason" != test@example.com ] || want=failed
    printf 'SKIP: %s | %s\n' "$pid" "$reason" > "$STUB/ta-last"
    id=$(loop testaction ssot-audit --model claude:m:low 2>&1) || fail "audit: $id"
    # wait_until: the background runner writes the ledger (or fails on 0 valid decisions) before completion.
    wait_until "[ \"\$(tarec $id .state)\" = $want ]" "cat '$ta/$id.json'" || fail "audit did not end $want"
  done
  [ "$(wc -l < "$STUB/ta-args")" = 2 ] && jq -e '.modelSkipped' "$ta/$id.json" >/dev/null || fail "wrong judge count"
  jq -e --arg p "$pid" '.skippedLedger[$p].reason == "Separate formats"' "$ta/ssot/findings.json" >/dev/null || fail "wrong skip"
}
# Bug it catches: running ssotaudit.py while holding queue.lock (TALOCK) blocks `testaction ssot-audit` and other
# actions until the scan ends, invoking a model call at 0 candidates, or polluting top-level $TESTACTS/*.json.
t_ssotzerocandidates() {
  tasetup
  local py id ta=$ST/testactions sha
  py=$(command -v python3)
  sha=$(git -C "$R" rev-parse HEAD)
  # Hold ssotaudit.py on a barrier until `testaction ssot-audit` returns and releases queue.lock.
  cat > "$STUB/python3" <<EOF
#!/usr/bin/env bash
. "$STUB/wait-poll"
if [[ "\${1:-}" == */ssotaudit.py ]]; then
  : > "$T/$CASE/in-scan"
  wait_poll [ -e "$T/$CASE/scan-go" ]
fi
exec "$py" "\$@"
EOF
  chmod +x "$STUB/python3" || fail "python3 wrapper"
  id=$(loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id =~ ^[0-9a-f]{12}$ ]] || fail "ssot-audit start: $id"
  # wait_until: wait for background ca_run to reach the pre-scanner barrier after tastart() returned.
  wait_until "[ -e '$T/$CASE/in-scan' ]" "cat '$ta/$id.json' '$ta/$id.err'" || fail "pre-scanner did not run"
  flock -n "$ta/queue.lock" true 2>/dev/null || fail "queue.lock is still held while pre-scanner runs"
  jq -e '.state == "running" and (.pid | type) == "number"' "$ta/$id.json" > /dev/null \
    || fail "PID was not written before pre-scanner ran: $(cat "$ta/$id.json")"
  : > "$T/$CASE/scan-go"
  # wait_until: ca_run runs asynchronously in the background; its record state reports completion.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json' '$ta/$id.err'" || fail "ssot-audit did not end done"
  [ ! -e "$STUB/ta-args" ] || fail "model was invoked despite 0 candidates: $(cat "$STUB/ta-args")"
  jq -e '.modelSkipped == true and .watermarkHeld == false and .findings == [] and .coverage.candidateGroupsTotal == 0' "$ta/$id.json" > /dev/null \
    || fail "unexpected record for zero-candidate run: $(cat "$ta/$id.json")"
  jq -e --arg s "$sha" '.watermarkSha == $s and .findings == []' "$ta/ssot/findings.json" > /dev/null \
    || fail "findings store did not advance watermark on clean zero-candidate scan: $(cat "$ta/ssot/findings.json")"
  [ "$(find "$ta" -maxdepth 1 -name '*.json' | wc -l)" = 1 ] || fail "top-level TESTACTS polluted with store JSON"
}

# Bug it catches: persisting unverified findings (mismatched quote or working-tree edit, overlapping spans, non-prod
# files, invalid orthogonal classification, unknown pairId, missing Done-when, or private email), colliding with
# the snapshot's action list, or leaking unreviewed SSOT findings into card build prompts via willcheck().
t_ssotproofgates() {
  tasetup; : > "$STUB/ta-go"
  local pid id ta=$ST/testactions pid_const needle badtxt=$T/$CASE/bad.txt
  pid=$(ssot_seed_dup) && [ -n "$pid" ] || fail "missing helper pairId"
  mkdir -p "$R/tests"
  printf 'def helper_t(x):\n    a = x.strip()\n    b = a.lower()\n    c = b.replace("_", "-")\n    return c.strip("-")\n' > "$R/tests/test_one.py"
  printf 'def helper_u(y):\n    a = y.strip()\n    b = a.lower()\n    c = b.replace("_", "-")\n    return c.strip("-")\n' > "$R/tests/test_two.py"
  printf 'RETRY_WINDOW = 30\n' >> "$R/src/a.py"
  printf 'RETRY_WINDOW = 60\n' >> "$R/src/b.py"
  git -C "$R" add src tests && git -C "$R" commit -qm 'add contract and test files' || fail "commit extra files"
  pid_const=$(python3 "$SRC/tools/ssotaudit.py" --repo "$R" --sha HEAD --project "$(basename "$R")" \
    | jq -r 'first(.candidates[] | select(.kind == "diverged-contract") | .pairIds[0])')
  [ -n "$pid_const" ] || fail "missing contract pairId"
  # Uncommitted working-tree edit replacing line 8 of src/b.py (HEAD has 60, working tree has 999) must NOT satisfy
  # pinned-SHA quote verification.
  awk 'NR == 8 { print "RETRY_WINDOW = 999"; next } { print }' "$R/src/b.py" > "$R/src/b.py.tmp" \
    && mv "$R/src/b.py.tmp" "$R/src/b.py" || fail "edit working tree src/b.py"
  [ "$(sed -n '8p' "$R/src/b.py")" = 'RETRY_WINDOW = 999' ] || fail "working-tree line 8 was not replaced"
  ssot_bad_proofs "$pid" "$pid_const" > "$STUB/ta-last"
  id=$(loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id =~ ^[0-9a-f]{12}$ ]] || fail "ssot-audit start: $id"
  # wait_until: background judge session completion is reported via action record state.
  wait_until "[ \"\$(tarec $id .state)\" = failed ]" "cat '$ta/$id.json' '$ta/$id.err'" || fail "invalid proof reported complete"
  jq -e --arg p "$pid" '(.findings | length) == 1 and .findings[0].pairId == $p and .findings[0].kind == "Helper"
    and .findings[0].condition == "Diverged" and .findings[0].fix == "CONSOLIDATE" and .findings[0].lintGuard == true
    and (.cards | length) == 1 and (.skipped | length) >= 5' "$ta/$id.json" > /dev/null \
    || fail "proof gates did not keep valid finding alone: $(cat "$ta/$id.json")"
  for needle in 'byte-for-byte' 'overlapping spans' 'production file' 'KIND "BadKind"' 'not a candidate pairId'; do
    jq -e --arg n "$needle" 'any(.skipped[]; .why | contains($n))' "$ta/$id.json" > /dev/null \
      || fail "missing skipped reason matching '$needle': $(jq -c .skipped "$ta/$id.json")"
  done
  ssot_bad_form_priv "$pid" "$pid_const" > "$badtxt"
  fx_in '. "'"$SRC"'/lib/codeaudit.sh" && ca_spec ssot-audit || exit 1; ca_parse "'"$badtxt"'" "$(cat "$TESTACTS/'"$id"'.json")"'
  [ "$RC" = 0 ] && jq -e '(.findings | length) == 0 and (.cards | length) == 0
    and any(.skipped[]; .why | contains("Done when")) and any(.skipped[]; .why | contains("email"))' "$T/$CASE/run.out" > /dev/null \
    || fail "issueform() or psprivate() did not reject bad cards (exit $RC): $(cat "$T/$CASE/run.out")"
  # Unreviewed findings stay out of willcheck(), and only the audit itself appears in the snapshot.
  fx_in 'willcheck c1 "{\"title\": \"Edit src/a.py\", \"body\": \"Change src/a.py\\n\\n## Done when\\n- Works\"}"'
  [ "$RC" = 0 ] && ! grep -q "$pid" "$T/$CASE/run.out" && loop snapshot --fresh | jq -e --arg id "$id" '(.testActions.actions | map(.id)) == [$id]' >/dev/null \
    || fail "the action list included the findings store or willcheck injected a finding: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: advancing watermarkSha or closing an Open finding when evidence cannot fit.
t_ssottruncated() {
  tasetup; : > "$STUB/ta-go"
  local pid id1 id2 ta=$ST/testactions sha1
  pid=$(ssot_seed_dup) && [ -n "$pid" ] || fail "missing pairId"
  printf 'RETRY_WINDOW = 30\n' >> "$R/src/a.py"
  printf 'RETRY_WINDOW = 60\n' >> "$R/src/b.py"
  git -C "$R" add src && git -C "$R" commit -qm 'two groups' || fail "commit two groups"
  sha1=$(git -C "$R" rev-parse HEAD)
  { ssot_valid_block "$pid"; echo; ssot_skip_reply "Intentional" | grep -v "$pid"; } > "$STUB/ta-last"
  id1=$(loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id1 =~ ^[0-9a-f]{12}$ ]] || fail "scan1: $id1"
  # wait_until: background scan completion is reported via action record state.
  wait_until "[ \"\$(tarec $id1 .state)\" = done ]" "cat '$ta/$id1.json' '$ta/$id1.err'" || fail "scan1 not done"
  jq -e --arg s "$sha1" --arg p "$pid" '.watermarkSha == $s and any(.findings[]; .pairId == $p and .status == "Open")' "$ta/ssot/findings.json" > /dev/null \
    || fail "scan1 did not set watermark and persist Open finding: $(cat "$ta/ssot/findings.json")"
  # A single group cannot fit in the second run.
  printf 'OTHER_LIMIT = 10\n' >> "$R/src/a.py"; printf 'OTHER_LIMIT = 20\n' >> "$R/src/b.py"
  git -C "$R" add src && git -C "$R" commit -qm 'bump commit' || fail "bump commit"
  id2=$(SSOT_MAX_BYTES=512 loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id2 =~ ^[0-9a-f]{12}$ ]] || fail "scan2: $id2"
  # wait_until: background truncated scan completion is reported via action record state.
  wait_until "[ \"\$(tarec $id2 .state)\" = failed ]" "cat '$ta/$id2.json' '$ta/$id2.err'" || fail "oversize scan not failed"
  jq -e '.coverage.truncated == true and .watermarkHeld == true and .coverage.remainingPairs > 0
    and (.reason | contains("512"))' "$ta/$id2.json" > /dev/null \
    || fail "truncated scan did not record truncation and watermarkHeld: $(cat "$ta/$id2.json")"
  jq -e --arg s "$sha1" --arg p "$pid" '.watermarkSha == $s and any(.findings[]; .pairId == $p and .status == "Open")' "$ta/ssot/findings.json" > /dev/null \
    || fail "truncated scan advanced watermark or auto-closed omitted finding: $(cat "$ta/ssot/findings.json")"
}

# Bug it catches: dismissals breaking when lines shift, failing to block filing while dismissed, or failing restore.
t_ssotdismissrestore() {
  tasetup; : > "$STUB/ta-go"
  local pid id1 id2 ta=$ST/testactions out hdr
  pid=$(ssot_seed_dup) && [ -n "$pid" ] || fail "missing pairId"
  ssot_valid_block "$pid" > "$STUB/ta-last"
  id1=$(loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id1 =~ ^[0-9a-f]{12}$ ]] || fail "scan1: $id1"
  # wait_until: background scan completion is reported via action record state.
  wait_until "[ \"\$(tarec $id1 .state)\" = done ]" "cat '$ta/$id1.json' '$ta/$id1.err'" || fail "scan1 not done"
  out=$(loop ssot-audit dismiss "$pid" --why "intentional parallel helper" 2>&1) || fail "dismiss failed: $out"
  jq -e --arg p "$pid" 'any(.findings[]; .pairId == $p and .status == "Dismissed" and .dismissReason == "intentional parallel helper")' "$ta/ssot/findings.json" > /dev/null \
    || fail "dismiss not persisted: $(cat "$ta/ssot/findings.json")"
  out=$(loop ssot-audit file "$id1" 2>&1) && fail "file succeeded on dismissed finding: $out"
  [[ $out == *"dismissed"* ]] || fail "file refusal did not mention dismissal: $out"
  # Shift lines down by 10 lines in both files and rescan: stable pairId must keep dismissal and skip model call.
  hdr=$(printf '# shift line\n%.0s' {1..10})
  printf '%s\n%s\n' "$hdr" "$(cat "$R/src/a.py")" > "$R/src/a.py"
  printf '%s\n%s\n' "$hdr" "$(cat "$R/src/b.py")" > "$R/src/b.py"
  git -C "$R" add src && git -C "$R" commit -qm 'shift lines' || fail "shift commit"
  rm -f "$STUB/ta-args"
  id2=$(loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id2 =~ ^[0-9a-f]{12}$ ]] || fail "scan2: $id2"
  # wait_until: background scan completion is reported via action record state.
  wait_until "[ \"\$(tarec $id2 .state)\" = done ]" "cat '$ta/$id2.json' '$ta/$id2.err'" || fail "scan2 not done"
  [ ! -e "$STUB/ta-args" ] && jq -e '.modelSkipped == true' "$ta/$id2.json" > /dev/null \
    || fail "dismissed pairId did not survive line shift to skip model call: $(cat "$ta/$id2.json")"
  jq -e --arg p "$pid" 'any(.findings[]; .pairId == $p and .status == "Dismissed")' "$ta/ssot/findings.json" > /dev/null \
    || fail "rescan overwrote Dismissed status: $(cat "$ta/ssot/findings.json")"
  out=$(loop ssot-audit restore "$pid" 2>&1) || fail "restore failed: $out"
  jq -e --arg p "$pid" 'any(.findings[]; .pairId == $p and .status == "Open" and .dismissReason == null)' "$ta/ssot/findings.json" > /dev/null \
    || fail "restore did not return finding to Open: $(cat "$ta/ssot/findings.json")"
}

# Bug it catches: ssot-audit file not reusing card filing/recording Filed, or ssot-audit verify misclassifying
# landed findings, skipping unresolved rows on bulk retry, or keeping a recurring pair Verified.
t_ssotfileverify() {
  tasetup; : > "$STUB/ta-go"
  seedclis # Keep model discovery diagnostics out of the scan ID.
  local pid id ta=$ST/testactions out card sha1 sha2
  pid=$(ssot_seed_dup) && [ -n "$pid" ] || fail "missing pairId"
  ssot_valid_block "$pid" > "$STUB/ta-last"
  id=$(loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id =~ ^[0-9a-f]{12}$ ]] || fail "scan: $id"
  # wait_until: background scan completion is reported via action record state.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json' '$ta/$id.err'" || fail "scan not done"
  # File as a card with no GitHub issue (rules.testissues=false) reusing spfile()/tcadd().
  loop control rules testissues=off > /dev/null 2>&1 || fail "set testissues off"
  out=$(loop ssot-audit file "$id" 2>&1) || fail "ssot-audit file failed: $out"
  card=$(jq -r --arg p "$pid" 'first(.findings[] | select(.pairId == $p) | .filedIssue)' "$ta/ssot/findings.json")
  [[ $card == c*-0 ]] && jq -e --arg p "$pid" 'any(.findings[]; .pairId == $p and .status == "Filed")' "$ta/ssot/findings.json" > /dev/null \
    || fail "ssot-audit file did not record Filed card: $out / $(cat "$ta/ssot/findings.json")"
  # Verify refuses a finding that has not landed yet.
  out=$(loop ssot-audit verify "$pid" 2>&1) && fail "verify succeeded before landing: $out"
  # Record landing at HEAD while duplicate is still present -> Still present.
  sha1=$(git -C "$R" rev-parse HEAD)
  jq -cn --arg c "$card" --arg s "$sha1" '{card: $c, issue: 0, step: "landed", time: "2026-12-17T12:00:00Z", result: "ok", sha: $s, reason: "", repo: "r"}' >> "$ST/cards.jsonl"
  out=$(loop ssot-audit verify 2>&1) || fail "verify Still present failed: $out"
  jq -e --arg p "$pid" --arg s "$sha1" 'any(.findings[]; .pairId == $p and .status == "Still present" and .landedSha == $s)' "$ta/ssot/findings.json" > /dev/null \
    || fail "verify did not mark Still present: $out / $(cat "$ta/ssot/findings.json")"
  # wait_until: hold the old judge across verification so its stale hit must not reopen the fixed pair.
  rm -f "$STUB/ta-go" "$STUB/ta-args"
  id=$(loop testaction ssot-audit --model claude:m:low 2>&1) || fail "start delayed scan: $id"
  wait_until "[ -s '$STUB/ta-args' ]" "cat '$ta/$id.json' '$ta/$id.err'" || fail "old judge did not start"
  # Introduce a syntax error in src/b.py -> Could not verify (parse error hides drift).
  printf 'def broken(:\n' > "$R/src/b.py"
  git -C "$R" add src/b.py && git -C "$R" commit -qm 'syntax error in copy' || fail "commit syntax error"
  out=$(loop ssot-audit verify 2>&1) || fail "verify Could not verify failed: $out"
  jq -e --arg p "$pid" 'any(.findings[]; .pairId == $p and .status == "Could not verify")' "$ta/ssot/findings.json" > /dev/null \
    || fail "verify did not mark Could not verify on parse error: $out / $(cat "$ta/ssot/findings.json")"
  ssot_consolidate_helper
  sha2=$(git -C "$R" rev-parse HEAD)
  out=$(loop ssot-audit verify 2>&1) || fail "verify Verified failed: $out"
  : > "$STUB/ta-go"
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json' '$ta/$id.err'" || fail "delayed scan not done"
  jq -e --arg p "$pid" --arg s "$sha2" 'any(.findings[]; .pairId == $p and .status == "Verified" and .verifiedSha == $s)' "$ta/ssot/findings.json" > /dev/null \
    || fail "verify did not mark Verified after fix: $out / $(cat "$ta/ssot/findings.json")"
  [ "$(ssot_seed_dup)" = "$pid" ] || fail "duplicate did not recur"
  id=$(loop testaction ssot-audit --model claude:m:low 2>&1) || fail "rescan: $id"
  # wait_until: only the completed background audit has stored the recurring pair.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json' '$ta/$id.err'" || fail "rescan not done"
  jq -e --arg p "$pid" --arg id "$id" '[.findings[] | select(.pairId == $p) | [.status, .scanId, .filedIssue, .filedIssues, .landedSha, .verifiedSha]]
    == [["Open", $id, null, [], null, null]]' "$ta/ssot/findings.json" > /dev/null || fail "recurring pair did not reopen cleanly"
}

# Bug it catches: generic `testaction stop` stopping ssot-audit (must require `testaction ssot-audit stop`), or a
# stopped ssot-audit writing findings to $TESTACTS/ssot/findings.json.
t_ssotstop() {
  tasetup
  local pid id ta=$ST/testactions out
  pid=$(ssot_seed_dup) && [ -n "$pid" ] || fail "missing pairId"
  ssot_valid_block "$pid" > "$STUB/ta-last"
  id=$(loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id =~ ^[0-9a-f]{12}$ ]] || fail "scan: $id"
  # wait_until: wait until the background judge process starts and holds on $STUB/ta-go.
  wait_until "[ -s '$STUB/ta-args' ]" "cat '$ta/$id.json' '$ta/$id.err'" || fail "judge did not start"
  out=$(loop testaction stop "$id" 2>&1) && fail "generic testaction stop did not refuse ssot-audit: $out"
  [[ $out == *"testaction ssot-audit stop $id"* ]] || fail "stop refusal did not name ssot-audit stop: $out"
  out=$(loop testaction ssot-audit stop "$id" 2>&1) || fail "ssot-audit stop failed: $out"
  [ "$(tarec "$id" .state)" = stopped ] && [ ! -e "$ta/ssot/findings.json" ] \
    || fail "stopped audit did not end stopped with no store written: $(cat "$ta/$id.json")"
}

# Bug it catches: re-judging a Filed finding on the next audit, `ssot-audit file` filing a second card for a finding
# that is already Filed, Landed or Verified, or `ssot-audit file` refusals using lower-case "ssot audit".
t_ssotfiledheld() {
  tasetup; : > "$STUB/ta-go"
  local pid id1 id2=bbbbbbbbbbbb id3 ta=$ST/testactions out rc card sha
  out=$(loop ssot-audit file 000000000000 2>&1); rc=$?
  [ "$rc" = 2 ] && [ "$out" = "conveyor: no SSOT audit 000000000000; nothing filed" ] \
    || fail "missing audit refusal wrong (exit $rc): $out"
  pid=$(ssot_seed_dup) && [ -n "$pid" ] || fail "missing pairId"
  ssot_valid_block "$pid" > "$STUB/ta-last"
  id1=$(loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id1 =~ ^[0-9a-f]{12}$ ]] || fail "scan1: $id1"
  # wait_until: background scan completion is reported via action record state.
  wait_until "[ \"\$(tarec $id1 .state)\" = done ]" "cat '$ta/$id1.json' '$ta/$id1.err'" || fail "scan1 not done"
  # Keep a second done audit record proposing the same pairId before id1 is filed.
  jq -c --arg id "$id2" '.id = $id | del(.filed)' "$ta/$id1.json" > "$ta/$id2.json" || fail "copy scan2 record"
  loop control rules testissues=off > /dev/null 2>&1 || fail "set testissues off"
  out=$(loop ssot-audit file "$id1" 2>&1) || fail "file id1 failed: $out"
  # Without the filing time, the snapshot can drop a newly filed old finding.
  jq -e --arg p "$pid" '.findings[] | select(.pairId == $p) | .filedAt | fromdateiso8601' "$ta/ssot/findings.json" > /dev/null \
    || fail "ssot-audit file did not record the filing time"
  card=$(jq -r --arg p "$pid" 'first(.findings[] | select(.pairId == $p) | .filedIssue)' "$ta/ssot/findings.json")
  # Next audit on the same main must skip the model call because the finding is already Filed.
  rm -f "$STUB/ta-args"
  id3=$(loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id3 =~ ^[0-9a-f]{12}$ ]] || fail "scan3: $id3"
  # wait_until: background scan completion is reported via action record state.
  wait_until "[ \"\$(tarec $id3 .state)\" = done ]" "cat '$ta/$id3.json' '$ta/$id3.err'" || fail "scan3 not done"
  [ ! -e "$STUB/ta-args" ] && jq -e '.modelSkipped == true' "$ta/$id3.json" > /dev/null \
    || fail "Filed finding was re-judged instead of skipped: $(cat "$ta/$id3.json")"
  # ca_parse() must also drop a finding that became Filed while a judge was running.
  fx_in '. "'"$SRC"'/lib/codeaudit.sh" && ca_spec ssot-audit || exit 1; ca_parse "'"$STUB"'/ta-last" "$(cat "$TESTACTS/'"$id1"'.json")"'
  [ "$RC" = 0 ] && jq -e '(.findings | length) == 0 and (.cards | length) == 0
    and any(.skipped[]; .why | contains("already Filed"))' "$T/$CASE/run.out" > /dev/null \
    || fail "ca_parse kept already-Filed finding (exit $RC): $(cat "$T/$CASE/run.out")"
  # Filing id2 must be refused while the finding is Filed, Landed or Verified, never adding a second issue.
  out=$(loop ssot-audit file "$id2" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"already Filed"* ]] || fail "file id2 did not refuse Filed finding (exit $rc): $out"
  jq -e --arg p "$pid" 'first(.findings[] | select(.pairId == $p) | .filedIssues | length) == 1' "$ta/ssot/findings.json" > /dev/null \
    || fail "refused file modified filedIssues: $(cat "$ta/ssot/findings.json")"
  # Land a clean fix and advance to Landed via ca_land() (shared psland()): file id2 must still refuse.
  ssot_consolidate_helper
  sha=$(git -C "$R" rev-parse HEAD)
  jq -cn --arg c "$card" --arg s "$sha" '{card: $c, issue: 0, step: "landed", time: "2026-12-17T12:00:00Z", result: "ok", sha: $s, reason: "", repo: "r"}' >> "$ST/cards.jsonl"
  ssot_fx 'ca_land'
  [ "$RC" = 0 ] && jq -e --arg p "$pid" 'any(.findings[]; .pairId == $p and .status == "Landed")' "$ta/ssot/findings.json" > /dev/null \
    || fail "ca_land did not advance Filed to Landed: $(cat "$ta/ssot/findings.json")"
  out=$(loop ssot-audit file "$id2" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"already Landed"* ]] || fail "file id2 did not refuse Landed finding (exit $rc): $out"
  out=$(loop ssot-audit verify "$pid" 2>&1) || fail "verify failed: $out"
  out=$(loop ssot-audit file "$id2" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"already Verified"* ]] || fail "file id2 did not refuse Verified finding (exit $rc): $out"
}

# Bug it catches: ca_prompt() dumping every historical Verified/Filed/Landed/Dismissed finding from the store into
# the judge prompt instead of listing only held pairIds that still appear in the filtered dossier.
t_ssotboundedprompt() {
  tasetup; : > "$STUB/ta-go"
  local ta=$ST/testactions p1 pid_const id prompt old_v=duplicate-helper:1111111111111111 old_f=duplicate-helper:2222222222222222 old_l=duplicate-helper:3333333333333333
  ssot_seed_dup > /dev/null || fail "seed a and b"
  cat > "$R/src/c.py" <<'EOF'
def clean_slug(input_str, max_chars):
    res = input_str.strip().lower()
    res = res.replace("_", "-")
    res = res.replace(" ", "-")
    while "--" in res:
        res = res.replace("--", "-")
    return res[:max_chars].lstrip("-")
EOF
  printf 'RETRY_WINDOW = 30\n' >> "$R/src/a.py"
  printf 'RETRY_WINDOW = 60\n' >> "$R/src/b.py"
  git -C "$R" add src && git -C "$R" commit -qm 'add third helper and diverged contract' || fail "commit third helper"
  p1=$(python3 "$SRC/tools/ssotaudit.py" --repo "$R" --sha HEAD --project "$(basename "$R")" \
    | jq -r 'first(.candidates[] | select(.kind == "duplicate-helper") | .pairIds[0])')
  pid_const=$(python3 "$SRC/tools/ssotaudit.py" --repo "$R" --sha HEAD --project "$(basename "$R")" \
    | jq -r 'first(.candidates[] | select(.kind == "diverged-contract") | .pairIds[0])')
  [ -n "$p1" ] && [ -n "$pid_const" ] || fail "missing pairIds: p1=$p1 const=$pid_const"
  # Store holds: p1 (in mixed 3-file group, must appear in prompt), pid_const (its group is dropped by filtering),
  # and unrelated historical Verified/Filed/Landed entries (none of those four may appear in the judge prompt).
  mkdir -p "$ta/ssot"
  jq -cn --arg p1 "$p1" --arg pc "$pid_const" --arg ov "$old_v" --arg of "$old_f" --arg ol "$old_l" \
    '{version: 1, watermarkSha: null, lastScanId: null, lastScanAt: null, lastCoverage: null, findings: [
      {pairId: $p1, status: "Dismissed"}, {pairId: $pc, status: "Filed"},
      {pairId: $ov, status: "Verified"}, {pairId: $of, status: "Filed"}, {pairId: $ol, status: "Landed"}]}' \
    > "$ta/ssot/findings.json" || fail "seed store"
  ssot_skip_reply "Reviewed" > "$STUB/ta-last"
  id=$(loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id =~ ^[0-9a-f]{12}$ ]] || fail "scan: $id"
  # wait_until: background judge session completion is reported via action record state.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json' '$ta/$id.err'" || fail "scan not done"
  prompt=$(cat "$STUB"/ta-prompt.*)
  grep -Fq "Already handled pairIds (do not propose): $p1 (Dismissed)" <<<"$prompt" && grep -Fq 'every unhandled pairId' <<<"$prompt" \
    || fail "mixed-group held pairId missing from prompt or prompt contradicts it: $prompt"
  for omitted in "$pid_const" "$old_v" "$old_f" "$old_l"; do
    ! grep -Fq "$omitted" <<<"$prompt" || fail "prompt included held pairId not in filtered dossier ($omitted)"
  done
  # When no held pairId appears in the filtered dossier, omit the "Already handled pairIds" line completely.
  ssot_fx 'ca_prompt "$(git -C "$MAIN" rev-parse HEAD)" null "{\"'"$old_v"'\": \"Verified\"}" "{\"candidates\": [{\"pairIds\": [\"duplicate-helper:aaaaaaaaaaaaaaaa\"]}]}"'
  [ "$RC" = 0 ] && ! grep -Fq 'Already handled pairIds' "$T/$CASE/run.out" \
    || fail "ca_prompt printed Already handled line with no matching held pairId (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#3671): `ssot-audit file` rejecting --prio/--held/--queue or ignoring priority/hold state on cards
# and GitHub issues, or `suite-plan file` accepting ssot-only flags.
t_ssotfileflags() {
  tasetup
  local ta=$ST/testactions id=abcdef012345 spid=1234567890ab p1=duplicate-helper:1111111111111111 p2=diverged-contract:2222222222222222 p3=wrapper-bypass:3333333333333333 out rc
  mkdir -p "$ta/ssot"
  jq -cn --arg id "$id" --arg p1 "$p1" --arg p2 "$p2" --arg p3 "$p3" \
    '{id: $id, action: "ssot-audit", state: "done", commit: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      findings: [{pairId: $p1}, {pairId: $p2}, {pairId: $p3}],
      cards: [
        {n: 1, pairId: $p1, condition: "Diverged", title: "Consolidate A", body: "## Cause\nDup A\n\n## Done when\n- A shared"},
        {n: 2, pairId: $p2, condition: "Bypass", title: "Consolidate B", body: "## Cause\nDup B\n\n## Done when\n- B shared"},
        {n: 3, pairId: $p3, condition: "Exact copy", title: "Consolidate C", body: "## Cause\nDup C\n\n## Done when\n- C shared"}]}' \
    > "$ta/$id.json" || fail "seed ssot record"
  # Seed a real done suite-plan record so ssot-only flag refusals on suite-plan file fail if spfileargs accepts them.
  jq -cn --arg id "$spid" \
    '{id: $id, action: "suite-plan", state: "done",
      cards: [{n: 1, wave: 1, depends: [], title: "Plan card", body: "## Cause\nSlow\n\n## Done when\n- Faster"}]}' \
    > "$ta/$spid.json" || fail "seed suite-plan record"
  # Invalid flags and suite-plan refusal: exit 2 with usage, nothing filed.
  for bad in "--held --queue" "--prio P4" "--prio P1 --prio P2" "--held --held"; do
    # shellcheck disable=SC2086 # word-splitting intentional for flag pairs
    out=$(loop ssot-audit file "$id" $bad 2>&1); rc=$?
    [ "$rc" = 2 ] && [[ $out == "usage: conveyor.sh ssot-audit file "* ]] \
      || fail "bad ssot-audit file flags '$bad' did not exit 2 with usage ($rc): $out"
  done
  for bad in "--held" "--queue" "--prio P1"; do
    # shellcheck disable=SC2086 # word-splitting intentional for flag pairs
    out=$(loop suite-plan file "$spid" $bad 2>&1); rc=$?
    [ "$rc" = 2 ] && [[ $out == "usage: conveyor.sh suite-plan file "* ]] \
      || fail "suite-plan file accepted $bad ($rc): $out"
  done
  [ ! -s "$STUB/filed" ] || fail "refused file commands filed an issue: $(cat "$STUB/filed")"
  # GitHub issue with start=held + --queue + --prio P1 -> labeled P1 and released into startSeen (not held).
  loop control start held > /dev/null 2>&1 || fail "start held"
  out=$(loop ssot-audit file "$id" --cards 1 --prio P1 --queue 2>&1) || fail "file card 1 failed: $out"
  jq -e 'select(.title == "Consolidate A") | any(.labels[]; .name == "P1")' "$STUB/filed" > /dev/null \
    || fail "card 1 missing P1 label: $(cat "$STUB/filed")"
  jq -e '(.held | index(100101)) == null and (.startSeen | index(100101)) != null' "$ST/control.json" > /dev/null \
    || fail "card 1 --queue was not released in control.json: $(cat "$ST/control.json")"
  # GitHub issue with start=queue + --held + --prio P3 (3-prio pack -> no prio label) -> held in control.json.
  loop control start queue > /dev/null 2>&1 || fail "start queue"
  out=$(loop ssot-audit file "$id" --cards 2 --prio P3 --held 2>&1) || fail "file card 2 failed: $out"
  jq -e 'select(.title == "Consolidate B") | all(.labels[]; .name != "P0" and .name != "P1" and .name != "P2")' "$STUB/filed" > /dev/null \
    || fail "card 2 --prio P3 had priority label on 3-prio pack: $(cat "$STUB/filed")"
  jq -e '(.held | index(100102)) != null' "$ST/control.json" > /dev/null \
    || fail "card 2 --held was not held in control.json: $(cat "$ST/control.json")"
  # Card with no GitHub issue (rules.testissues=off) + --held + --prio P0 -> held card with P0 label.
  loop control rules testissues=off > /dev/null 2>&1 || fail "testissues off"
  out=$(loop ssot-audit file "$id" --cards 3 --prio P0 --held 2>&1) || fail "file card 3 failed: $out"
  jq -e 'any(.cards[]; .title == "Consolidate C" and .held == true and (.labels | index("P0")) != null)' "$ta/cards.json" > /dev/null \
    || fail "card 3 --held --prio P0 not recorded in cards.json: $(cat "$ta/cards.json")"
}

# Bug it catches (#3690): truncating full-repo audits above SSOT_MAX_GROUPS instead of running sequential bounded
# waves, failing to merge findings with sequential card numbers 1..M and advance watermarkSha, failing to exclude
# handled pairs before batching, or losing completed waves or advancing the watermark on stop.
t_ssotmultiwave() {
  tasetup
  local ta=$ST/testactions p1 p2 p3 sha1 sha2 sha3 id1 id2 id3 id4 out
  mkdir -p "$R/src"
  printf 'CONTRACT_ALPHA = 10\nCONTRACT_BETA = 20\nCONTRACT_GAMMA = 30\n' > "$R/src/a.py"
  printf 'CONTRACT_ALPHA = 11\nCONTRACT_BETA = 22\nCONTRACT_GAMMA = 33\n' > "$R/src/b.py"
  git -C "$R" add src && git -C "$R" commit -qm 'three diverged contracts' || fail "commit three contracts"
  sha1=$(git -C "$R" rev-parse HEAD)
  read -r p1 p2 p3 < <(python3 "$SRC/tools/ssotaudit.py" --repo "$R" --sha HEAD --project "$(basename "$R")" \
    | jq -r '[.candidates[] | .pairIds[0]] | @tsv')
  [ -n "$p1" ] && [ -n "$p2" ] && [ -n "$p3" ] || fail "missing 3 pairIds: $p1 / $p2 / $p3"
  ssot_contract_block "$p1" 1 CONTRACT_ALPHA > "$T/$CASE/b1.txt"
  ssot_contract_block "$p2" 2 CONTRACT_BETA > "$T/$CASE/b2.txt"
  ssot_contract_block "$p3" 3 CONTRACT_GAMMA > "$T/$CASE/b3.txt"
  ssot_wave_judge "$p1" "$p2" "$p3"
  # 1. Full-repo audit with SSOT_MAX_GROUPS=2 over 3 groups runs 2 waves, merges 3 findings + cards 1..3, advances watermark.
  id1=$(SSOT_MAX_GROUPS=2 loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id1 =~ ^[0-9a-f]{12}$ ]] || fail "scan1: $id1"
  # wait_until: background multi-wave audit completion is reported via action record state.
  wait_until "[ \"\$(tarec $id1 .state)\" = done ]" "cat '$ta/$id1.json' '$ta/$id1.err'" || fail "scan1 not done"
  [ "$(wc -l < "$STUB/ta-args")" = 2 ] || fail "expected 2 judge waves: $(cat "$STUB/ta-args")"
  jq -e '.coverage.truncated == false and .coverage.batchCount == 2 and .coverage.includedGroups == 3
    and .watermarkHeld == false and .batch == 2 and .batches == 2
    and (.findings | length) == 3 and (.cards | map(.n)) == [1, 2, 3]' "$ta/$id1.json" > /dev/null \
    || fail "multi-wave record wrong: $(cat "$ta/$id1.json")"
  jq -e --arg s "$sha1" --arg p1 "$p1" --arg p2 "$p2" --arg p3 "$p3" \
    '.watermarkSha == $s and ([.findings[] | select(.status == "Open") | .pairId] | sort) == ([$p1, $p2, $p3] | sort)' \
    "$ta/ssot/findings.json" > /dev/null || fail "multi-wave findings store wrong: $(cat "$ta/ssot/findings.json")"
  [ "$(head -n 1 "$ta/$id1.txt")" = '--- SSOT audit wave 1/2 ---' ] \
    || fail "wave 1 header should start run log without a leading blank line: $(head -n 3 "$ta/$id1.txt")"
  awk '/^--- SSOT audit wave 2\/2 ---$/ { found = 1; if (prev != "") exit 1 } { prev = $0 } END { exit !found }' "$ta/$id1.txt" \
    || fail "wave 2 header missing blank line before it: $(cat "$ta/$id1.txt")"
  # 2. Dismiss p1 and rerun with SSOT_MAX_GROUPS=2: excluding handled pairs first lets the 2 open groups fit in 1 wave.
  out=$(loop ssot-audit dismiss "$p1" --why "intentional alpha divergence" 2>&1) || fail "dismiss p1: $out"
  printf '# bump2\n' >> "$R/src/a.py"
  git -C "$R" add src/a.py && git -C "$R" commit -qm 'bump2' || fail "commit bump2"
  sha2=$(git -C "$R" rev-parse HEAD)
  rm -f "$STUB/ta-args"
  id2=$(SSOT_MAX_GROUPS=2 loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id2 =~ ^[0-9a-f]{12}$ ]] || fail "scan2: $id2"
  # wait_until: background rerun completion is reported via action record state.
  wait_until "[ \"\$(tarec $id2 .state)\" = done ]" "cat '$ta/$id2.json' '$ta/$id2.err'" || fail "scan2 not done"
  [ "$(wc -l < "$STUB/ta-args")" = 1 ] || fail "expected 1 judge wave after pre-exclusion: $(cat "$STUB/ta-args")"
  jq -e '.coverage.handledGroups == 1 and .coverage.includedGroups == 2 and .coverage.batchCount == 1
    and .coverage.truncated == false and .watermarkHeld == false' "$ta/$id2.json" > /dev/null \
    || fail "pre-excluded rerun record wrong: $(cat "$ta/$id2.json")"
  jq -e --arg s "$sha2" '.watermarkSha == $s' "$ta/ssot/findings.json" > /dev/null \
    || fail "rerun did not advance watermark to sha2: $(cat "$ta/ssot/findings.json")"
  # 3. Restore p1, stop cleanly via `ssot-audit stop` while held at wave 2 (live batch=2/batches=2): watermark stays sha2.
  out=$(loop ssot-audit restore "$p1" 2>&1) || fail "restore p1: $out"
  printf '# bump3\n' >> "$R/src/a.py"
  git -C "$R" add src/a.py && git -C "$R" commit -qm 'bump3' || fail "commit bump3"
  sha3=$(git -C "$R" rev-parse HEAD)
  printf 'SKIP: %s | Separate limits\n' "$p2" > "$T/$CASE/b2.txt"
  rm -f "$STUB/ta-args"; : > "$T/$CASE/hold-wave-2"
  id3=$(SSOT_MAX_GROUPS=2 loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id3 =~ ^[0-9a-f]{12}$ ]] || fail "scan3: $id3"
  # wait_until: wait for background multi-wave audit to reach wave 2 barrier before stopping.
  wait_until "[ -e '$T/$CASE/in-wave-2' ]" "cat '$ta/$id3.json' '$ta/$id3.err'" || fail "scan3 did not reach wave 2"
  jq -e '.state == "running" and .batch == 2 and .batches == 2' "$ta/$id3.json" > /dev/null \
    || fail "live wave progress missing on record: $(cat "$ta/$id3.json")"
  out=$(loop testaction ssot-audit stop "$id3" 2>&1) || fail "stop scan3: $out"
  jq -e --arg p "$p1" '.state == "stopped" and .watermarkHeld == true and [.findings[].pairId] == [$p]
    and [.cards[] | [.n,.pairId]] == [[1,$p]]' "$ta/$id3.json" > /dev/null \
    || fail "stopped multi-wave record wrong: $(cat "$ta/$id3.json")"
  jq -e --arg s "$sha2" --arg id "$id3" --arg p "$p1" --arg q "$p2" --arg h "$sha3" '
    .watermarkSha == $s and any(.findings[]; .pairId == $p and .scanId == $id and .card.body != null)
    and (.skippedLedger[$q] | .reason == "Separate limits" and .scanSha == $h and .skippedAt != null
         and (.fingerprint | test("^[a-f0-9]{64}$")))' "$ta/ssot/findings.json" > /dev/null \
    || fail "stop lost wave one or advanced watermark: $(cat "$ta/ssot/findings.json")"
  # 4. Resume only the outstanding pair. TERM during its parse must hold the watermark.
  ssot_stop_after_parse
  id4=$(SSOT_MAX_GROUPS=1 loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id4 =~ ^[0-9a-f]{12}$ ]] || fail "scan4: $id4"
  # wait_until: background audit transitions to stopped once TERM is observed after wave 1 parse.
  wait_until "[ \"\$(tarec $id4 .state)\" = stopped ]" "cat '$ta/$id4.json' '$ta/$id4.err'" || fail "scan4 did not stop between waves"
  [ "$(wc -l < "$STUB/ta-args")" = 1 ] || fail "wave 2 ran despite stop between waves: $(cat "$STUB/ta-args")"
  jq -e --arg from "$id3" '.resumedFrom==$from and .coverage.reviewedPairs==2' "$ta/$id4.json" >/dev/null &&
    grep -Fq "$p3" "$STUB/ta-prompt.1" && ! grep -Fq "$p1" "$STUB/ta-prompt.1" || fail "replayed accepted finding"
  jq -e --arg s "$sha2" --arg bad "$sha3" '.watermarkSha == $s and .watermarkSha != $bad' "$ta/ssot/findings.json" > /dev/null \
    || fail "between-wave stop advanced watermark: $(cat "$ta/ssot/findings.json")"
  # A paid wave must still be fileable after the next wave stops.
  loop control rules testissues=off >/dev/null || fail "set testissues off"
  out=$(loop ssot-audit file "$id3" --cards 1 2>&1) || fail "file stopped audit: $out"
  jq -e '.filed["1"] != null' "$ta/$id3.json" >/dev/null || fail "stopped audit lost its filing: $out"
}

# Bug it catches (#3690, E2): ca_run() silently ignoring a corrupt findings.json store or failing without naming a
# recovery step that works on the default host file and pack.
t_ssotbadstore() {
  tasetup
  local id1 id2 ta=$ST/testactions reason
  mkdir -p "$ta/ssot"
  printf '{"findings": []}{"findings": []}\n' > "$ta/ssot/findings.json" || fail "write corrupt store"
  id1=$(loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id1 =~ ^[0-9a-f]{12}$ ]] || fail "scan1: $id1"
  # wait_until: background ca_run transitions the action record to failed once ca_handled() rejects the store.
  wait_until "[ \"\$(tarec $id1 .state)\" = failed ]" "cat '$ta/$id1.json' '$ta/$id1.err'" || fail "corrupt store did not fail audit"
  reason=$(tarec "$id1" .reason)
  [[ $reason == *"$ta/ssot/findings.json"* && $reason == *"Fix or remove that file, then run conveyor.sh testaction ssot-audit again"* ]] \
    || fail "refusal did not name store path and recovery step: $reason"
  [ ! -e "$ta/ssot/$id1.facts" ] && [ ! -e "$ta/ssot/$id1.batches" ] && [ ! -e "$ta/ssot/$id1.exclude" ] && [ ! -e "$STUB/ta-args" ] \
    || fail "pre-scanner or model ran despite corrupt store: $(ls -la "$ta/ssot")"
  # Following the named recovery step (removing the corrupt store and rerunning) succeeds on the default setup.
  rm -f "$ta/ssot/findings.json" || fail "remove corrupt store"
  id2=$(loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id2 =~ ^[0-9a-f]{12}$ ]] || fail "scan2: $id2"
  # wait_until: background ca_run completion after recovery is reported via action record state.
  wait_until "[ \"\$(tarec $id2 .state)\" = done ]" "cat '$ta/$id2.json' '$ta/$id2.err'" || fail "recovery scan did not end done"
  jq -e '.modelSkipped == true and .watermarkHeld == false' "$ta/$id2.json" > /dev/null \
    || fail "recovery scan record unexpected: $(cat "$ta/$id2.json")"
}

# Bug it catches (#4973, E7/E11/E12): ca_parse() and ca_make_unjudged() fell back to locations[0] on a 3-file SSOT
# candidate instead of reporting exact pair endpoints (when pairs exists) or null (when a legacy candidate lacks pairs).
t_ssotskiploc() {
  tasetup
  local sha bc fp dos="$T/$CASE/dos.json" legacy="$T/$CASE/legacy.json" txt="$T/$CASE/reply.txt"
  sha=$(git -C "$R" rev-parse HEAD)
  fp=$(printf 'a%.0s' $(seq 1 64))
  bc=$(python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import ssotaudit_scan as s; print(s.pair_id("tri", "duplicate-helper", "fn_b", ("src/b.py", "fn_b"), ("src/c.py", "fn_c")))' "$SRC/tools")
  jq -cn --arg s "$sha" --arg p "$bc" --arg fp "$fp" '{
    version: 1, project: "tri", sha: $s,
    candidates: [{
      id: "duplicate-helper:1111111111111111", kind: "duplicate-helper", key: "fn",
      pairIds: [$p], evidenceFingerprint: $fp,
      pairs: {($p): [
        {path: "src/b.py", symbol: "fn_b", line: 2, endLine: 2},
        {path: "src/c.py", symbol: "fn_c", line: 3, endLine: 3}
      ]},
      locations: [
        {path: "src/a.py", symbol: "fn_a", line: 1, endLine: 1},
        {path: "src/b.py", symbol: "fn_b", line: 2, endLine: 2},
        {path: "src/c.py", symbol: "fn_c", line: 3, endLine: 3}
      ]
    }]
  }' > "$dos"
  jq -c '.candidates[0] |= del(.pairs, .key)' "$dos" > "$legacy"
  printf 'SKIP: %s | Unrelated helpers\n' "$bc" > "$txt"
  fx_in '. "'"$SRC"'/lib/codeaudit.sh" && ca_spec ssot-audit || exit 1; ca_parse "'"$txt"'" "$(jq -cn --arg s "'"$sha"'" "{id:\"0123456789ab\",commit:\$s}")" "'"$dos"'"'
  [ "$RC" = 0 ] && jq -e --arg p "$bc" '.skipped[0] | .pairId == $p and .location == "src/b.py:2 | fn_b ↔ src/c.py:3 | fn_c"' "$T/$CASE/run.out" >/dev/null \
    || fail "ca_parse lost exact SSOT pair location ($RC): $(cat "$T/$CASE/run.out")"
  fx_in '. "'"$SRC"'/lib/codeaudit.sh" && ca_spec ssot-audit || exit 1; ca_parse "'"$txt"'" "$(jq -cn --arg s "'"$sha"'" "{id:\"0123456789ab\",commit:\$s}")" "'"$legacy"'"'
  [ "$RC" != 0 ] || fail "ca_parse accepted legacy SSOT candidate without pairs: $(cat "$T/$CASE/run.out")"
  fx_in '. "'"$SRC"'/lib/codeaudit.sh" && ca_make_unjudged "'"$legacy"'" "$(jq -cn --arg p "'"$bc"'" "[\$p]")" no_answer claude:m:low'
  [ "$RC" = 0 ] && jq -e --arg p "$bc" '.[0] | .pairId == $p and .detector == "duplicate-helper" and .location == null' "$T/$CASE/run.out" >/dev/null \
    || fail "ca_make_unjudged fell back to locations[0] on legacy 3-file SSOT candidate ($RC): $(cat "$T/$CASE/run.out")"
}

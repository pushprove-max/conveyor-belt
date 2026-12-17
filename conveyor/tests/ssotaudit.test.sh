#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: `testaction ssot-audit` runner, off-lock pre-scanner, zero-candidate skip, pinned-SHA proof gates,
# truncated coverage watermark hold, dismissal persistence across line shifts, restore, card filing, landing
# verification (`Verified`, `Still present`, `Could not verify`), and stop semantics (lib/ssotaudit.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"

# Shared fixture: commits two diverged production helper files (src/a.py, src/b.py) and prints the helper pairId.
ssot_seed_dup() {
  mkdir -p "$R/src"
  cat > "$R/src/a.py" <<'EOF'
def normalize_slug(raw_text, max_len):
    cleaned = raw_text.strip().lower()
    cleaned = cleaned.replace("_", "-")
    cleaned = cleaned.replace(" ", "-")
    while "--" in cleaned:
        cleaned = cleaned.replace("--", "-")
    return cleaned[:max_len].strip("-")
EOF
  cat > "$R/src/b.py" <<'EOF'
def make_slug(value, limit):
    out = value.strip().lower()
    out = out.replace("_", "-")
    out = out.replace(" ", "-")
    while "--" in out:
        out = out.replace("--", "-")
    return out[:limit].rstrip("-")
EOF
  git -C "$R" add src && git -C "$R" commit -qm 'add duplicate slug helpers' || fail "seed duplicate helpers"
  python3 "$SRC/tools/ssotaudit.py" --repo "$R" --sha HEAD --project "$(basename "$R")" \
    | jq -r 'first(.candidates[] | select(.kind == "duplicate-helper") | .pairIds[0])'
}

# Build a valid FINDING + CARD block for src/a.py:1-7 and src/b.py:1-7.
ssot_valid_block() {
  local pid=$1
  cat <<EOF
FINDING: $pid
KIND: Helper
CONDITION: Diverged
FIX: CONSOLIDATE, LINT-GUARD
SUMMARY: Consolidate diverged slug normalization helpers into src/a.py
CANONICAL: src/a.py:1-7 | normalize_slug
CANONICAL QUOTE:
$(sed -n '1,7p' "$R/src/a.py")
END QUOTE
COPY: src/b.py:1-7 | make_slug
COPY QUOTE:
$(sed -n '1,7p' "$R/src/b.py")
END QUOTE
END FINDING

CARD: Consolidate slug normalization helpers
FOR: $pid
## Cause
src/b.py duplicates normalize_slug from src/a.py with a diverged strip call.

## Done when
- src/b.py imports and calls normalize_slug from src/a.py.
END CARD
EOF
}

# Emit judge blocks that violate each proof gate (pinned-SHA mismatch, overlap, non-prod, bad kind, unknown pairId).
ssot_bad_proofs() {
  local pid=$1 pid_const=$2
  cat <<EOF
$(ssot_valid_block "$pid")

FINDING: $pid_const
KIND: Fact
CONDITION: Diverged
FIX: CONSOLIDATE
SUMMARY: Uncommitted working tree quote must fail pinned-SHA check
CANONICAL: src/a.py:8-8 | RETRY_WINDOW
CANONICAL QUOTE:
RETRY_WINDOW = 30
END QUOTE
COPY: src/b.py:8-8 | RETRY_WINDOW
COPY QUOTE:
RETRY_WINDOW = 999
END QUOTE
END FINDING

CARD: Sync RETRY_WINDOW from working tree
FOR: $pid_const
## Done when
- RETRY_WINDOW is defined in one file.
END CARD

FINDING: $pid_const
KIND: Fact
CONDITION: Diverged
FIX: CONSOLIDATE
SUMMARY: Overlapping spans in same file must fail
CANONICAL: src/a.py:1-5 | normalize_slug
CANONICAL QUOTE:
$(sed -n '1,5p' "$R/src/a.py")
END QUOTE
COPY: src/a.py:4-7 | normalize_slug
COPY QUOTE:
$(sed -n '4,7p' "$R/src/a.py")
END QUOTE
END FINDING

FINDING: $pid_const
KIND: Helper
CONDITION: Exact copy
FIX: EXTRACT
SUMMARY: Non-production test files only must fail production-file gate
CANONICAL: tests/test_one.py:1-5 | helper_t
CANONICAL QUOTE:
$(sed -n '1,5p' "$R/tests/test_one.py")
END QUOTE
COPY: tests/test_two.py:1-5 | helper_u
COPY QUOTE:
$(sed -n '1,5p' "$R/tests/test_two.py")
END QUOTE
END FINDING

FINDING: $pid_const
KIND: BadKind
CONDITION: Diverged
FIX: CONSOLIDATE
SUMMARY: Invalid kind must be refused
CANONICAL: src/a.py:8-8 | RETRY_WINDOW
CANONICAL QUOTE:
RETRY_WINDOW = 30
END QUOTE
COPY: src/b.py:8-8 | RETRY_WINDOW
COPY QUOTE:
RETRY_WINDOW = 60
END QUOTE
END FINDING

FINDING: duplicate-helper:0000000000000000
KIND: Helper
CONDITION: Diverged
FIX: CONSOLIDATE
SUMMARY: Unknown pairId not in dossier must fail
CANONICAL: src/a.py:8-8 | RETRY_WINDOW
CANONICAL QUOTE:
RETRY_WINDOW = 30
END QUOTE
COPY: src/b.py:8-8 | RETRY_WINDOW
COPY QUOTE:
RETRY_WINDOW = 60
END QUOTE
END FINDING
EOF
}

# Emit judge blocks failing issueform() (no Done-when) and psprivate() (private email).
ssot_bad_form_priv() {
  local pid=$1 pid_const=$2
  cat <<EOF
FINDING: $pid_const
KIND: Fact
CONDITION: Diverged
FIX: CONSOLIDATE
SUMMARY: Sync RETRY_WINDOW
CANONICAL: src/a.py:8-8 | RETRY_WINDOW
CANONICAL QUOTE:
RETRY_WINDOW = 30
END QUOTE
COPY: src/b.py:8-8 | RETRY_WINDOW
COPY QUOTE:
RETRY_WINDOW = 60
END QUOTE
END FINDING

CARD: Sync RETRY_WINDOW
FOR: $pid_const
Missing done when section.
END CARD

FINDING: $pid
KIND: Helper
CONDITION: Diverged
FIX: CONSOLIDATE
SUMMARY: Contact user@example.com to consolidate
CANONICAL: src/a.py:1-7 | normalize_slug
CANONICAL QUOTE:
$(sed -n '1,7p' "$R/src/a.py")
END QUOTE
COPY: src/b.py:1-7 | make_slug
COPY QUOTE:
$(sed -n '1,7p' "$R/src/b.py")
END QUOTE
END FINDING

CARD: Consolidate slug helpers
FOR: $pid
## Done when
- Helpers share one source.
END CARD
EOF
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
  # wait_until: wait for background ssotrun to reach the pre-scanner barrier after tastart() returned.
  wait_until "[ -e '$T/$CASE/in-scan' ]" "cat '$ta/$id.json' '$ta/$id.err'" || fail "pre-scanner did not run"
  flock -n "$ta/queue.lock" true 2>/dev/null || fail "queue.lock is still held while pre-scanner runs"
  jq -e '.state == "running" and (.pid | type) == "number"' "$ta/$id.json" > /dev/null \
    || fail "PID was not written before pre-scanner ran: $(cat "$ta/$id.json")"
  : > "$T/$CASE/scan-go"
  # wait_until: ssotrun runs asynchronously in the background; its record state reports completion.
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
# testacts(), or leaking unreviewed SSOT findings into card build prompts via willcheck().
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
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json' '$ta/$id.err'" || fail "ssot-audit did not end done"
  jq -e --arg p "$pid" '(.findings | length) == 1 and .findings[0].pairId == $p and .findings[0].kind == "Helper"
    and .findings[0].condition == "Diverged" and .findings[0].fix == "CONSOLIDATE" and .findings[0].lintGuard == true
    and (.cards | length) == 1 and (.skipped | length) >= 5' "$ta/$id.json" > /dev/null \
    || fail "proof gates did not keep valid finding alone: $(cat "$ta/$id.json")"
  for needle in 'byte-for-byte' 'overlapping spans' 'production file' 'KIND "BadKind"' 'not a candidate pairId'; do
    jq -e --arg n "$needle" 'any(.skipped[]; .why | contains($n))' "$ta/$id.json" > /dev/null \
      || fail "missing skipped reason matching '$needle': $(jq -c .skipped "$ta/$id.json")"
  done
  ssot_bad_form_priv "$pid" "$pid_const" > "$badtxt"
  fx_in '. "'"$SRC"'/lib/ssotaudit.sh" || exit 1; ssotparse "'"$badtxt"'" "$(cat "$TESTACTS/'"$id"'.json")"'
  [ "$RC" = 0 ] && jq -e '(.findings | length) == 0 and (.cards | length) == 0
    and any(.skipped[]; .why | contains("Done when")) and any(.skipped[]; .why | contains("email"))' "$T/$CASE/run.out" > /dev/null \
    || fail "issueform() or psprivate() did not reject bad cards (exit $RC): $(cat "$T/$CASE/run.out")"
  # Unreviewed SSOT findings must never enter card build prompts via willcheck(), and testacts() sees only $id.json.
  fx_in 'testacts | jq -c "map(.id)"; willcheck c1 "{\"title\": \"Edit src/a.py\", \"body\": \"Change src/a.py\\n\\n## Done when\\n- Works\"}"'
  [ "$RC" = 0 ] && grep -qxF "[\"$id\"]" "$T/$CASE/run.out" && ! grep -q "$pid" "$T/$CASE/run.out" \
    || fail "testacts collided or willcheck injected SSOT finding: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: advancing watermarkSha on a truncated scan or auto-closing an Open finding omitted by a later run.
t_ssottruncated() {
  tasetup; : > "$STUB/ta-go"
  local pid id1 id2 ta=$ST/testactions sha1
  pid=$(ssot_seed_dup) && [ -n "$pid" ] || fail "missing pairId"
  printf 'RETRY_WINDOW = 30\n' >> "$R/src/a.py"
  printf 'RETRY_WINDOW = 60\n' >> "$R/src/b.py"
  git -C "$R" add src && git -C "$R" commit -qm 'two groups' || fail "commit two groups"
  sha1=$(git -C "$R" rev-parse HEAD)
  ssot_valid_block "$pid" > "$STUB/ta-last"
  id1=$(loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id1 =~ ^[0-9a-f]{12}$ ]] || fail "scan1: $id1"
  # wait_until: background scan completion is reported via action record state.
  wait_until "[ \"\$(tarec $id1 .state)\" = done ]" "cat '$ta/$id1.json' '$ta/$id1.err'" || fail "scan1 not done"
  jq -e --arg s "$sha1" --arg p "$pid" '.watermarkSha == $s and any(.findings[]; .pairId == $p and .status == "Open")' "$ta/ssot/findings.json" > /dev/null \
    || fail "scan1 did not set watermark and persist Open finding: $(cat "$ta/ssot/findings.json")"
  # Second commit + truncated run (SSOT_MAX_GROUPS=1) omitting the earlier finding.
  printf '# bump\n' >> "$R/src/a.py"
  git -C "$R" add src/a.py && git -C "$R" commit -qm 'bump commit' || fail "bump commit"
  : > "$STUB/ta-last"
  id2=$(SSOT_MAX_GROUPS=1 loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id2 =~ ^[0-9a-f]{12}$ ]] || fail "scan2: $id2"
  # wait_until: background truncated scan completion is reported via action record state.
  wait_until "[ \"\$(tarec $id2 .state)\" = done ]" "cat '$ta/$id2.json' '$ta/$id2.err'" || fail "scan2 not done"
  jq -e '.coverage.truncated == true and .watermarkHeld == true' "$ta/$id2.json" > /dev/null \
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
# Still present, Could not verify (parse error / truncated scan), or Verified after a card lands.
t_ssotfileverify() {
  tasetup; : > "$STUB/ta-go"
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
  out=$(loop ssot-audit verify "$pid" 2>&1) || fail "verify Still present failed: $out"
  jq -e --arg p "$pid" --arg s "$sha1" 'any(.findings[]; .pairId == $p and .status == "Still present" and .landedSha == $s)' "$ta/ssot/findings.json" > /dev/null \
    || fail "verify did not mark Still present: $out / $(cat "$ta/ssot/findings.json")"
  # Introduce a syntax error in src/b.py -> Could not verify (parse error hides drift).
  printf 'def broken(:\n' > "$R/src/b.py"
  git -C "$R" add src/b.py && git -C "$R" commit -qm 'syntax error in copy' || fail "commit syntax error"
  out=$(loop ssot-audit verify "$pid" 2>&1) || fail "verify Could not verify failed: $out"
  jq -e --arg p "$pid" 'any(.findings[]; .pairId == $p and .status == "Could not verify")' "$ta/ssot/findings.json" > /dev/null \
    || fail "verify did not mark Could not verify on parse error: $out / $(cat "$ta/ssot/findings.json")"
  # Cleanly consolidate src/b.py to import normalize_slug -> Verified.
  printf 'from src.a import normalize_slug\n\ndef make_slug(value, limit):\n    return normalize_slug(value, limit)\n' > "$R/src/b.py"
  git -C "$R" add src/b.py && git -C "$R" commit -qm 'consolidate helper' || fail "commit fix"
  sha2=$(git -C "$R" rev-parse HEAD)
  out=$(loop ssot-audit verify "$pid" 2>&1) || fail "verify Verified failed: $out"
  jq -e --arg p "$pid" --arg s "$sha2" 'any(.findings[]; .pairId == $p and .status == "Verified" and .verifiedSha == $s)' "$ta/ssot/findings.json" > /dev/null \
    || fail "verify did not mark Verified after fix: $out / $(cat "$ta/ssot/findings.json")"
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
  card=$(jq -r --arg p "$pid" 'first(.findings[] | select(.pairId == $p) | .filedIssue)' "$ta/ssot/findings.json")
  # Next audit on the same main must skip the model call because the finding is already Filed.
  rm -f "$STUB/ta-args"
  id3=$(loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id3 =~ ^[0-9a-f]{12}$ ]] || fail "scan3: $id3"
  # wait_until: background scan completion is reported via action record state.
  wait_until "[ \"\$(tarec $id3 .state)\" = done ]" "cat '$ta/$id3.json' '$ta/$id3.err'" || fail "scan3 not done"
  [ ! -e "$STUB/ta-args" ] && jq -e '.modelSkipped == true' "$ta/$id3.json" > /dev/null \
    || fail "Filed finding was re-judged instead of skipped: $(cat "$ta/$id3.json")"
  # ssotparse() must also drop a finding that became Filed while a judge was running.
  fx_in '. "'"$SRC"'/lib/ssotaudit.sh" || exit 1; ssotparse "'"$STUB"'/ta-last" "$(cat "$TESTACTS/'"$id1"'.json")"'
  [ "$RC" = 0 ] && jq -e '(.findings | length) == 0 and (.cards | length) == 0
    and any(.skipped[]; .why | contains("already Filed"))' "$T/$CASE/run.out" > /dev/null \
    || fail "ssotparse kept already-Filed finding (exit $RC): $(cat "$T/$CASE/run.out")"
  # Filing id2 must be refused while the finding is Filed, Landed or Verified, never adding a second issue.
  out=$(loop ssot-audit file "$id2" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"already Filed"* ]] || fail "file id2 did not refuse Filed finding (exit $rc): $out"
  jq -e --arg p "$pid" 'first(.findings[] | select(.pairId == $p) | .filedIssues | length) == 1' "$ta/ssot/findings.json" > /dev/null \
    || fail "refused file modified filedIssues: $(cat "$ta/ssot/findings.json")"
  # Land a clean fix and advance to Landed via ssotland() (shared psland()): file id2 must still refuse.
  printf 'from src.a import normalize_slug\n\ndef make_slug(value, limit):\n    return normalize_slug(value, limit)\n' > "$R/src/b.py"
  git -C "$R" add src/b.py && git -C "$R" commit -qm 'consolidate helper' || fail "commit fix"
  sha=$(git -C "$R" rev-parse HEAD)
  jq -cn --arg c "$card" --arg s "$sha" '{card: $c, issue: 0, step: "landed", time: "2026-12-17T12:00:00Z", result: "ok", sha: $s, reason: "", repo: "r"}' >> "$ST/cards.jsonl"
  fx_in '. "'"$SRC"'/lib/ssotaudit.sh" || exit 1; ssotland'
  [ "$RC" = 0 ] && jq -e --arg p "$pid" 'any(.findings[]; .pairId == $p and .status == "Landed")' "$ta/ssot/findings.json" > /dev/null \
    || fail "ssotland did not advance Filed to Landed: $(cat "$ta/ssot/findings.json")"
  out=$(loop ssot-audit file "$id2" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"already Landed"* ]] || fail "file id2 did not refuse Landed finding (exit $rc): $out"
  out=$(loop ssot-audit verify "$pid" 2>&1) || fail "verify failed: $out"
  out=$(loop ssot-audit file "$id2" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"already Verified"* ]] || fail "file id2 did not refuse Verified finding (exit $rc): $out"
}

# Bug it catches: ssotprompt() dumping every historical Verified/Filed/Landed/Dismissed finding from the store into
# the judge prompt instead of listing only held pairIds that still appear in the filtered dossier.
t_ssotpromptbounded() {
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
  : > "$STUB/ta-last"
  id=$(loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id =~ ^[0-9a-f]{12}$ ]] || fail "scan: $id"
  # wait_until: background judge session completion is reported via action record state.
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ta/$id.json' '$ta/$id.err'" || fail "scan not done"
  prompt=$(cat "$STUB"/ta-prompt.*)
  grep -Fq "Already handled pairIds (do not propose): $p1 (Dismissed)" <<<"$prompt" \
    || fail "mixed-group held pairId missing from prompt: $prompt"
  for omitted in "$pid_const" "$old_v" "$old_f" "$old_l"; do
    ! grep -Fq "$omitted" <<<"$prompt" || fail "prompt included held pairId not in filtered dossier ($omitted)"
  done
  # When no held pairId appears in the filtered dossier, omit the "Already handled pairIds" line completely.
  fx_in '. "'"$SRC"'/lib/ssotaudit.sh" || exit 1; ssotprompt "$(git -C "$MAIN" rev-parse HEAD)" null "{\"'"$old_v"'\": \"Verified\"}" "{\"candidates\": [{\"pairIds\": [\"duplicate-helper:aaaaaaaaaaaaaaaa\"]}]}"'
  [ "$RC" = 0 ] && ! grep -Fq 'Already handled pairIds' "$T/$CASE/run.out" \
    || fail "ssotprompt printed Already handled line with no matching held pairId (exit $RC): $(cat "$T/$CASE/run.out")"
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

# SPDX-License-Identifier: Apache-2.0
# Shared fixture builders for conveyor/tests/ssotaudit.test.sh: seed duplicate helpers/contracts and build valid or
# intentionally malformed FINDING + CARD judge blocks.

ssot_fx() {
  fx_in '. "$HERE/lib/codeaudit.sh" && ca_spec ssot-audit && '"$1"
}

# Stop after parsing the first wave, before the runner can start the second.
ssot_stop_after_parse() {
  local ta=$ST/testactions py
  py=$(command -v python3)
  rm -f "$T/$CASE/hold-wave-2" "$STUB/ta-args"
  cat > "$STUB/python3" <<EOF
#!/usr/bin/env bash
if [[ "\${1:-}" == */ssotaudit.py && " \$* " == *" --check-judge "* && ! -e "$T/$CASE/sent-term" ]]; then
  : > "$T/$CASE/sent-term"
  p=\$(jq -r '.pid // empty' "$ta/"*.json 2>/dev/null | head -n 1) # pipe: single running record pid
  [ -z "\$p" ] || kill -TERM "\$p" 2>/dev/null
fi
exec "$py" "\$@"
EOF
  chmod +x "$STUB/python3" || fail "python3 stop-between-waves wrapper"
}

ssot_wave_judge() {
  local p1=$1 p2=$2 p3=$3
  # stub: multi-wave judge replies with findings for each pairId present in its wave dossier and supports a wave-2 barrier.
  cat > "$STUB/claude" <<EOF
#!/usr/bin/env bash
. "$STUB/wait-poll"
n=\$(wc -l < "$STUB/ta-args" 2>/dev/null || echo 0); n=\$((n + 1))
printf 'wave-%d %s\n' "\$n" "\$*" >> "$STUB/ta-args"
prompt=\$(cat); printf '%s' "\$prompt" > "$STUB/ta-prompt.\$n"
if [ -e "$T/$CASE/hold-wave-2" ] && [ "\$n" = 2 ]; then
  : > "$T/$CASE/in-wave-2"
  wait_poll [ -e "$T/$CASE/wave-2-go" ]
fi
out=''
[[ \$prompt != *"$p1"* ]] || { [ -z "\$out" ] || out+=\$'\\n\\n'; out+="\$(cat "$T/$CASE/b1.txt")"; }
[[ \$prompt != *"$p2"* ]] || { [ -z "\$out" ] || out+=\$'\\n\\n'; out+="\$(cat "$T/$CASE/b2.txt")"; }
[[ \$prompt != *"$p3"* ]] || { [ -z "\$out" ] || out+=\$'\\n\\n'; out+="\$(cat "$T/$CASE/b3.txt")"; }
jq -cn --arg t "\$out" '{type: "assistant", message: {content: [{type: "text", text: \$t}]}}'
echo '{"type":"result","is_error":false,"result":"end"}'
EOF
  chmod +x "$STUB/claude" || fail "multi-wave claude stub"
}

# Commit two diverged production helper files (src/a.py, src/b.py) and print the helper pairId.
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

ssot_consolidate_helper() {
  # Keep make_slug above the detector's size cutoff after consolidation.
  printf 'from src.a import normalize_slug\n\ndef make_slug(value, limit):\n    if limit < 1:\n        raise ValueError(limit)\n    if not value:\n        return ""\n    return normalize_slug(value, limit)\n' > "$R/src/b.py"
  git -C "$R" add src/b.py && git -C "$R" commit -qm 'consolidate helper' || fail "commit fix"
}

# Build SKIP lines for the first N (or all) dossier pairIds at HEAD for ssotaudit.test.sh cases.
ssot_skip_reply() { # <reason> [max groups]
  local args=(--repo "$R" --sha HEAD --project "$(basename "$R")")
  [ -z "${2:-}" ] || args+=(--max-groups "$2")
  python3 "$SRC/tools/ssotaudit.py" "${args[@]}" | jq -r --arg r "$1" '.candidates[].pairIds[] | "SKIP: \(.) | \($r)"'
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

# Build a valid FINDING + CARD block for one diverged constant line in src/a.py and src/b.py.
ssot_contract_block() { # <pairId> <line> <name>
  local pid=$1 ln=$2 name=$3
  cat <<EOF
FINDING: $pid
KIND: Fact
CONDITION: Diverged
FIX: CONSOLIDATE
SUMMARY: Consolidate diverged $name constant into src/a.py
CANONICAL: src/a.py:$ln-$ln | $name
CANONICAL QUOTE:
$(sed -n "${ln}p" "$R/src/a.py")
END QUOTE
COPY: src/b.py:$ln-$ln | $name
COPY QUOTE:
$(sed -n "${ln}p" "$R/src/b.py")
END QUOTE
END FINDING

CARD: Consolidate $name constant
FOR: $pid
## Cause
src/b.py defines a diverged value for $name.

## Done when
- src/b.py imports $name from src/a.py.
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

# Seed a done ssot-audit record with 5 findings across two areas (src/api/ and src/ui/) and all three conditions
# (Diverged, Bypass, Exact copy) for testing `ssot-audit file --batch`.
ssot_seed_batch_rec() { # <output json path> <run id> <sha>
  local out=$1 id=$2 sha=$3
  jq -cn --arg id "$id" --arg sha "$sha" '{
    id: $id, action: "ssot-audit", state: "done", commit: $sha,
    findings: [
      {pairId: "duplicate-helper:1111111111111111", kind: "Helper", condition: "Diverged", fix: "CONSOLIDATE", lintGuard: true,
       summary: "Diverged auth token helper", canonical: {path: "src/api/auth.py", startLine: 1, endLine: 8, symbol: "parse_tok"},
       copy: {path: "src/api/login.py", startLine: 10, endLine: 17, symbol: "read_tok"}},
      {pairId: "diverged-contract:2222222222222222", kind: "Fact", condition: "Exact copy", fix: "CONSOLIDATE", lintGuard: false,
       summary: "Duplicate API timeout constant", canonical: {path: "src/api/cfg.py", startLine: 3, endLine: 3, symbol: "API_TIMEOUT"},
       copy: {path: "src/api/client.py", startLine: 5, endLine: 5, symbol: "API_TIMEOUT"}},
      {pairId: "wrapper-bypass:3333333333333333", kind: "Wrapper", condition: "Bypass", fix: "CONSOLIDATE", lintGuard: false,
       summary: "Direct fetch bypassing api wrapper", canonical: {path: "src/api/http.py", startLine: 20, endLine: 30, symbol: "api_get"},
       copy: {path: "src/api/sync.py", startLine: 40, endLine: 48, symbol: "sync_now"}},
      {pairId: "wrapper-bypass:4444444444444444", kind: "Wrapper", condition: "Bypass", fix: "EXTRACT", lintGuard: false,
       summary: "UI modal bypasses shared dialog helper", canonical: {path: "src/ui/dialog.js", startLine: 1, endLine: 12, symbol: "openDialog"},
       copy: {path: "src/ui/panel.js", startLine: 15, endLine: 25, symbol: "showPanel"}},
      {pairId: "duplicate-helper:5555555555555555", kind: "Helper", condition: "Exact copy", fix: "EXTRACT", lintGuard: false,
       summary: "Duplicate UI date formatter", canonical: {path: "src/ui/fmt.js", startLine: 4, endLine: 11, symbol: "fmtDate"},
       copy: {path: "src/ui/list.js", startLine: 8, endLine: 15, symbol: "showDate"}}
    ],
    cards: [
      {n: 1, pairId: "duplicate-helper:1111111111111111", kind: "Helper", condition: "Diverged", fix: "CONSOLIDATE", lintGuard: true,
       title: "Consolidate parse_tok", body: "## Cause\nsrc/api/login.py copies parse_tok.\n```bash\n# keep fenced comment\necho ok\n```\n\n## Done when\n- src/api/login.py calls parse_tok."},
      {n: 2, pairId: "diverged-contract:2222222222222222", kind: "Fact", condition: "Exact copy", fix: "CONSOLIDATE", lintGuard: false,
       title: "Share API_TIMEOUT", body: "## Cause\nsrc/api/client.py repeats API_TIMEOUT.\n\n## Done when\n- src/api/client.py imports API_TIMEOUT."},
      {n: 3, pairId: "wrapper-bypass:3333333333333333", kind: "Wrapper", condition: "Bypass", fix: "CONSOLIDATE", lintGuard: false,
       title: "Use api_get in sync", body: "## Cause\nsrc/api/sync.py bypasses api_get.\n\n## Done when\n- src/api/sync.py calls api_get."},
      {n: 4, pairId: "wrapper-bypass:4444444444444444", kind: "Wrapper", condition: "Bypass", fix: "EXTRACT", lintGuard: false,
       title: "Use openDialog in panel", body: "## Cause\nsrc/ui/panel.js bypasses openDialog.\n\n## Done when\n- src/ui/panel.js calls openDialog."},
      {n: 5, pairId: "duplicate-helper:5555555555555555", kind: "Helper", condition: "Exact copy", fix: "EXTRACT", lintGuard: false,
       title: "Share fmtDate in list", body: "## Cause\nsrc/ui/list.js copies fmtDate.\n\n## Done when\n- src/ui/list.js imports fmtDate."}
    ]
  }' > "$out" || fail "seed batch ssot record $id"
}

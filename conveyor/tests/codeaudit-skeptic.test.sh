#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases for #4682: optional Auditor + Skeptic cross-check pass (--skeptic), same-$wt findings-only pass,
# 0 Skeptic calls when K == 0, pinned-SHA byte-checked DISPROVE gate, hallucinated DISPROVE ignored, graceful
# degradation on refusal/CLI error, psprivate() gate on Skeptic text, and control audits --skeptic precedence.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ssot.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh"

# Seed N diverged constants across src/a.py and src/b.py plus a guard helper file; print pairIds newline-separated.
cask_seed() { # <count>
  local n=$1 i
  mkdir -p "$R/src"
  : > "$R/src/a.py"; : > "$R/src/b.py"
  for ((i = 1; i <= n; i++)); do
    printf 'CONTRACT_ITEM_%d = %d\n' "$i" "$((i * 10))" >> "$R/src/a.py"
    printf 'CONTRACT_ITEM_%d = %d\n' "$i" "$((i * 10 + 1))" >> "$R/src/b.py"
  done
  cat > "$R/src/guard.py" <<'EOF'
def validate_item(x):
    if x < 0:
        raise ValueError("invalid")
    return x
EOF
  git -C "$R" add src && git -C "$R" commit -qm "seed $n contracts + guard" || fail "seed contracts"
  python3 "$SRC/tools/ssotaudit.py" --repo "$R" --sha HEAD --project "$(basename "$R")" \
    | jq -r '.candidates[].pairIds[]'
}

cask_wait_done() { # <id>
  local id=$1
  # wait_until: background audit runner transitions the action record out of queued/running on completion.
  wait_until "case \$(tarec $id .state) in queued|running) false ;; *) true ;; esac" "cat '$ST/testactions/$id.json' '$ST/testactions/$id.err'"
}

cask_emit_finding() { # <pairId> <line> <constName> <aVal> <bVal>
  local pid=$1 ln=$2 name=$3 av=$4 bv=$5
  printf 'FINDING: %s\nKIND: Fact\nCONDITION: Diverged\nFIX: CONSOLIDATE\nSUMMARY: %s differs between modules\n' "$pid" "$name"
  printf 'CANONICAL: src/a.py:%d-%d | %s\nCANONICAL QUOTE:\n%s = %d\nEND QUOTE\n' "$ln" "$ln" "$name" "$name" "$av"
  printf 'COPY: src/b.py:%d-%d | %s\nCOPY QUOTE:\n%s = %d\nEND QUOTE\nEND FINDING\n\n' "$ln" "$ln" "$name" "$name" "$bv"
  printf 'CARD: Align %s\nFOR: %s\n## Cause\n%s diverges between src/a.py and src/b.py.\n\n## Design\nReuse src/a.py.\n\n## Done when\n- %s matches.\nEND CARD\n\n' "$name" "$pid" "$name" "$name"
}

# Bug it catches (#4682): Skeptic creates a second worktree, passes the full dossier instead of only verified findings,
# or still invokes the Skeptic CLI when the Auditor produced 0 findings.
t_skepticonce() {
  tasetup; seedclis
  local pids pid1 pid2 id1 id2 ta="$ST/testactions" log="$T/$CASE/calls.log"
  mapfile -t pids < <(cask_seed 2)
  pid1=${pids[0]} pid2=${pids[1]}
  [ -n "$pid1" ] && [ -n "$pid2" ] || fail "expected 2 seeded pairIds"
  : > "$log"
  # stub: claude is the Auditor emitting 2 findings on run 1 and 2 SKIPs on run 2.
  cat > "$STUB/claude" <<EOF
#!/usr/bin/env bash
p=\$(cat)
printf 'AUDITOR|%s\n' "\$PWD" >> "$log"
if [ "\${AUDITOR_ZERO:-0}" = 1 ]; then
  txt=\$(printf 'SKIP: %s | intentional one\nSKIP: %s | intentional two\n' "$pid1" "$pid2")
else
  txt=\$(cat <<'BODY'
$(cask_emit_finding "$pid1" 1 CONTRACT_ITEM_1 10 11)
$(cask_emit_finding "$pid2" 2 CONTRACT_ITEM_2 20 21)
BODY
)
fi
jq -cn --arg t "\$txt" '{type:"assistant","message":{content:[{type:"text",text:\$t}]}}'
echo '{"type":"result","is_error":false,"result":"end"}'
EOF
  # stub: codex is the Skeptic recording PWD and prompt text for `codex exec` (skipping `--help` probe) before emitting CONFIRM lines.
  cat > "$STUB/codex" <<EOF
#!/usr/bin/env bash
[ "\${1:-}" = exec ] && [ "\${2:-}" != --help ] || exit 0
p=\$(cat)
printf 'SKEPTIC|%s\n' "\$PWD" >> "$log"
printf '%s' "\$p" > "$T/$CASE/sk-prompt.txt"
printf '{"type":"item.completed","item":{"type":"agent_message","text":"CONFIRM: %s | Verified mismatch.\\nCONFIRM: %s | Confirmed no guard.\\n"}}\n' "$pid1" "$pid2"
printf '{"type":"turn.completed"}\n'
EOF
  chmod +x "$STUB/claude" "$STUB/codex"
  id1=$(loop testaction ssot-audit --model claude:m:low --skeptic codex:s:medium 2>&1) && [[ $id1 =~ ^[0-9a-f]{12}$ ]] || fail "start id1: $id1"
  cask_wait_done "$id1" || fail "id1 timed out"
  [ "$(tarec "$id1" .state)" = done ] || fail "id1 failed: $(cat "$ta/$id1.json")"
  [ "$(grep -c '^AUDITOR|' "$log")" -eq 1 ] || fail "expected 1 auditor call: $(cat "$log")"
  [ "$(grep -c '^SKEPTIC|' "$log")" -eq 1 ] || fail "expected 1 skeptic call: $(cat "$log")"
  local awt swt
  awt=$(sed -n 's/^AUDITOR|//p' "$log")
  swt=$(sed -n 's/^SKEPTIC|//p' "$log")
  [ "$awt" = "$swt" ] || fail "skeptic ran in different worktree: auditor=$awt skeptic=$swt"
  grep -q 'Proposed findings:' "$T/$CASE/sk-prompt.txt" || fail "skeptic prompt missing Proposed findings header"
  grep -q "$pid1" "$T/$CASE/sk-prompt.txt" && grep -q "$pid2" "$T/$CASE/sk-prompt.txt" || fail "skeptic prompt missing findings"
  ! grep -q 'The candidate dossier:' "$T/$CASE/sk-prompt.txt" || fail "skeptic prompt leaked full candidate dossier"
  # Second run with K == 0 findings must make 0 Skeptic calls.
  : > "$log"
  id2=$(AUDITOR_ZERO=1 loop testaction ssot-audit --model claude:m:low --skeptic codex:s:medium 2>&1) && [[ $id2 =~ ^[0-9a-f]{12}$ ]] || fail "start id2: $id2"
  cask_wait_done "$id2" || fail "id2 timed out"
  [ "$(tarec "$id2" .state)" = done ] || fail "id2 failed: $(cat "$ta/$id2.json")"
  [ "$(grep -c '^SKEPTIC|' "$log")" -eq 0 ] || fail "skeptic called when K == 0: $(cat "$log")"
}

# Bug it catches (#4682): CONFIRM fails to tag confirmed, verified DISPROVE deletes the finding or skips masked
# counterQuote, or hallucinated DISPROVE citing missing lines or mismatched quotes falsely tags disputed.
t_skepticgate() {
  tasetup; seedclis
  local pids pid1 pid2 pid3 pid4 id ta="$ST/testactions" store="$ST/testactions/ssot/findings.json"
  mapfile -t pids < <(cask_seed 4)
  pid1=${pids[0]} pid2=${pids[1]} pid3=${pids[2]} pid4=${pids[3]}
  # stub: claude emits 4 findings.
  cat > "$STUB/claude" <<EOF
#!/usr/bin/env bash
cat >/dev/null
txt=\$(cat <<'BODY'
$(cask_emit_finding "$pid1" 1 CONTRACT_ITEM_1 10 11)
$(cask_emit_finding "$pid2" 2 CONTRACT_ITEM_2 20 21)
$(cask_emit_finding "$pid3" 3 CONTRACT_ITEM_3 30 31)
$(cask_emit_finding "$pid4" 4 CONTRACT_ITEM_4 40 41)
BODY
)
jq -cn --arg t "\$txt" '{type:"assistant","message":{content:[{type:"text",text:\$t}]}}'
echo '{"type":"result","is_error":false,"result":"end"}'
EOF
  # stub: codex confirms pid1, gives verified DISPROVE for pid2, hallucinated line range for pid3, mismatched quote for pid4.
  cat > "$STUB/codex" <<EOF
#!/usr/bin/env bash
cat >/dev/null
reply=\$(cat <<'SK'
CONFIRM: $pid1 | Real divergence with no guard.
DISPROVE: $pid2 | src/guard.py:2-3 | Guard rejects invalid values upstream.
COUNTER QUOTE:
    if x < 0:
        raise ValueError("invalid")
END QUOTE
DISPROVE: $pid3 | src/guard.py:90-95 | Nonexistent lines.
COUNTER QUOTE:
    return None
END QUOTE
DISPROVE: $pid4 | src/guard.py:2-3 | Wrong quote text.
COUNTER QUOTE:
    if x == 999:
        pass
END QUOTE
SK
)
jq -cn --arg t "\$reply" '{type:"item.completed",item:{type:"agent_message",text:\$t}}'
echo '{"type":"turn.completed"}'
EOF
  chmod +x "$STUB/claude" "$STUB/codex"
  id=$(loop testaction ssot-audit --model claude:m:low --skeptic codex:s:medium 2>&1) && [[ $id =~ ^[0-9a-f]{12}$ ]] || fail "start: $id"
  cask_wait_done "$id" || fail "timed out"
  [ "$(tarec "$id" .state)" = done ] || fail "audit failed: $(cat "$ta/$id.json")"
  # All 4 findings must stay in the store (never deleted).
  [ "$(jq -r '.findings | length' "$store")" -eq 4 ] || fail "disproved finding was deleted: $(cat "$store")"
  jq -e --arg p1 "$pid1" '.findings[] | select(.pairId == $p1) | .corroboration.mode == "skeptic" and .corroboration.verdict == "confirmed" and .corroboration.by == "codex:s:medium"' "$store" >/dev/null \
    || fail "pid1 not confirmed: $(cat "$store")"
  jq -e --arg p2 "$pid2" '.findings[] | select(.pairId == $p2) | .status == "Open" and .corroboration.verdict == "disputed" and .corroboration.counterLoc == "src/guard.py:2-3" and (.corroboration.counterQuote | contains("raise ValueError"))' "$store" >/dev/null \
    || fail "pid2 not disputed with verified quote: $(cat "$store")"
  jq -e --arg p3 "$pid3" '.findings[] | select(.pairId == $p3) | .status == "Open" and (.corroboration // null) == null' "$store" >/dev/null \
    || fail "hallucinated line-range DISPROVE was not ignored: $(cat "$store")"
  jq -e --arg p4 "$pid4" '.findings[] | select(.pairId == $p4) | .status == "Open" and (.corroboration // null) == null' "$store" >/dev/null \
    || fail "mismatched-quote DISPROVE was not ignored: $(cat "$store")"
  grep -q 'Skeptic ignored:' "$ta/$id.txt" || fail "ignored hallucinated DISPROVE was not logged: $(cat "$ta/$id.txt")"
}

# Bug it catches (#4682): Skeptic refusal prose or CLI error fails the audit or drops Auditor findings instead of
# tagging every finding unavailable (Not cross-checked), or psprivate() lets a secret/email leak in a Skeptic note.
t_skepticdegrade() {
  tasetup; seedclis
  local pids pid1 id1 id2 ta="$ST/testactions" store="$ST/testactions/ssot/findings.json"
  mapfile -t pids < <(cask_seed 1)
  pid1=${pids[0]}
  # stub: claude emits 1 valid finding.
  cat > "$STUB/claude" <<EOF
#!/usr/bin/env bash
cat >/dev/null
txt=\$(cat <<'BODY'
$(cask_emit_finding "$pid1" 1 CONTRACT_ITEM_1 10 11)
BODY
)
jq -cn --arg t "\$txt" '{type:"assistant","message":{content:[{type:"text",text:\$t}]}}'
echo '{"type":"result","is_error":false,"result":"end"}'
EOF
  # 1. Refusal prose preserves finding and tags unavailable.
  # stub: codex refuses cross-check.
  cat > "$STUB/codex" <<'EOF'
#!/usr/bin/env bash
cat >/dev/null
echo '{"type":"item.completed","item":{"type":"agent_message","text":"I cannot assist with this request due to safety policy."}}'
echo '{"type":"turn.completed"}'
EOF
  chmod +x "$STUB/claude" "$STUB/codex"
  id1=$(loop testaction ssot-audit --model claude:m:low --skeptic codex:s:medium 2>&1) && [[ $id1 =~ ^[0-9a-f]{12}$ ]] || fail "start id1: $id1"
  cask_wait_done "$id1" || fail "id1 timed out"
  [ "$(tarec "$id1" .state)" = done ] || fail "refusal failed audit: $(cat "$ta/$id1.json")"
  jq -e --arg p1 "$pid1" '.findings | length == 1 and .[0].pairId == $p1 and .[0].status == "Open" and .[0].corroboration.verdict == "unavailable"' "$store" >/dev/null \
    || fail "refusal did not tag unavailable: $(cat "$store")"
  # 2. CLI error preserves finding and tags unavailable.
  # stub: codex exits nonzero with CLI error.
  cat > "$STUB/codex" <<'EOF'
#!/usr/bin/env bash
cat >/dev/null
echo "boom: network unreachable" >&2
exit 1
EOF
  chmod +x "$STUB/codex"
  id2=$(loop testaction ssot-audit --model claude:m:low --skeptic codex:s:medium 2>&1) && [[ $id2 =~ ^[0-9a-f]{12}$ ]] || fail "start id2: $id2"
  cask_wait_done "$id2" || fail "id2 timed out"
  [ "$(tarec "$id2" .state)" = done ] || fail "cli error failed audit: $(cat "$ta/$id2.json")"
  jq -e --arg p1 "$pid1" '.findings | length == 1 and .[0].pairId == $p1 and .[0].status == "Open" and .[0].corroboration.verdict == "unavailable"' "$store" >/dev/null \
    || fail "cli error did not tag unavailable: $(cat "$store")"
  # 3. Direct psprivate() gate on ca_skeptic_parse() drops verdicts carrying email addresses.
  printf 'CONFIRM: %s | Contact person@example.com for details.\n' "$pid1" > "$T/$CASE/priv.txt"
  local parsed
  parsed=$(
    set +u
    export HERE="$SRC" CODE="$SRC" MAIN="$R" REPO="$(basename "$R")"
    . "$SRC/lib/prompts.sh"
    . "$SRC/lib/codeaudit.sh"
    ca_spec ssot-audit
    ca_skeptic_parse "$T/$CASE/priv.txt" "$(git -C "$R" rev-parse HEAD)" "[\"$pid1\"]" "codex:s:medium"
  ) || fail "ca_skeptic_parse failed"
  [ "$(jq -r '.verdicts | length' <<<"$parsed")" -eq 0 ] || fail "psprivate did not block private Skeptic note: $parsed"
  jq -e '.ignored | length == 1 and (.[0].why | contains("names a person, an email"))' <<<"$parsed" >/dev/null || fail "dropped private verdict did not name privacy reason: $parsed"
  # 4. Fence error on refusal prose keeps refusalProse true and logs the fence error before tagging unavailable (Not cross-checked);
  # refusal prose quoted inside a ~~~ fence before <details> must not be reported as a refusal.
  printf 'I cannot complete this review.\n<details>\n' > "$T/$CASE/refuse-html.txt"
  printf '~~~\nI cannot complete this review.\n~~~\n<details>\n' > "$T/$CASE/quoted-refuse-html.txt"
  mkdir -p "$T/$CASE/sk-bdir"
  local refused_html quoted_html
  refused_html=$(
    set +u
    export HERE="$SRC" CODE="$SRC" MAIN="$R" REPO="$(basename "$R")"
    . "$SRC/lib/prompts.sh"
    . "$SRC/lib/codeaudit.sh"
    ca_spec ssot-audit
    ctl() { echo null; }
    ca_acct_for() { echo ''; }
    ta_classify_events() { :; }
    tasess() { cp "$T/$CASE/refuse-html.txt" "${11}"; state=done; rc=0; }
    stopped=''; state=done; merged=''
    ca_skeptic '{"id":"sk1","skeptic":{"cli":"codex","model":"s","effort":"medium"}}' "$R" \
      "{\"findings\":[{\"pairId\":\"$pid1\",\"status\":\"Open\"}]}" \
      "$T/$CASE/sk-bdir" "$(git -C "$R" rev-parse HEAD)" null ssot-audit "$T/$CASE/sk-out" 60 || exit 1
    printf '%s' "$merged"
  ) || fail "ca_skeptic failed on refusal with <details>"
  jq -e --arg p1 "$pid1" '.findings | length == 1 and .[0].pairId == $p1 and .[0].corroboration.verdict == "unavailable"' <<<"$refused_html" >/dev/null \
    || fail "fence error suppressed Skeptic unavailable verdict: $refused_html"
  grep -q 'Skeptic ignored:.*fence reader cannot read' "$T/$CASE/sk-out.txt" \
    || fail "fence error was not logged alongside refusal: $(cat "$T/$CASE/sk-out.txt")"
  grep -q 'Skeptic unavailable (refused).' "$T/$CASE/sk-out.txt" \
    || fail "refusal status was not logged: $(cat "$T/$CASE/sk-out.txt")"
  quoted_html=$(
    set +u
    export HERE="$SRC" CODE="$SRC" MAIN="$R" REPO="$(basename "$R")"
    . "$SRC/lib/prompts.sh"
    . "$SRC/lib/codeaudit.sh"
    ca_spec ssot-audit
    ctl() { echo null; }
    ca_acct_for() { echo ''; }
    ta_classify_events() { :; }
    tasess() { cp "$T/$CASE/quoted-refuse-html.txt" "${11}"; state=done; rc=0; }
    stopped=''; state=done; merged=''
    ca_skeptic '{"id":"sk2","skeptic":{"cli":"codex","model":"s","effort":"medium"}}' "$R" \
      "{\"findings\":[{\"pairId\":\"$pid1\",\"status\":\"Open\"}]}" \
      "$T/$CASE/sk-bdir" "$(git -C "$R" rev-parse HEAD)" null ssot-audit "$T/$CASE/sk-qout" 60 || exit 1
    printf '%s' "$merged"
  ) || fail "ca_skeptic failed on quoted refusal with <details>"
  jq -e --arg p1 "$pid1" '.findings | length == 1 and .[0].pairId == $p1 and ((.[0].corroboration.note // "") != "Skeptic refused cross-check")' <<<"$quoted_html" >/dev/null \
    || fail "quoted refusal inside ~~~ fence was reported as refusal: $quoted_html"
  grep -q 'Skeptic ignored:.*fence reader cannot read' "$T/$CASE/sk-qout.txt" \
    || fail "fence error was not logged for quoted refusal: $(cat "$T/$CASE/sk-qout.txt")"
  ! grep -q 'Skeptic unavailable (refused).' "$T/$CASE/sk-qout.txt" \
    || fail "quoted refusal inside ~~~ fence logged refusal status: $(cat "$T/$CASE/sk-qout.txt")"
}

# Bug it catches (#4682): control audits rejects --skeptic <spec>|off, or ca_audit() ignores saved skeptic precedence
# or fails to honor --skeptic off overriding a saved default.
t_skepticctl() {
  tasetup; seedclis
  cask_seed 1 >/dev/null
  # stub: finishes each audit wave and CLI probe immediately.
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null
echo '{"type":"result","is_error":false,"result":"done"}'
EOF
  # stub: finishes each audit wave and CLI probe immediately.
  cat > "$STUB/codex" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null
echo '{"type":"turn.completed","usage":{}}'
EOF
  chmod +x "$STUB/claude" "$STUB/codex"
  jq -e '.clis.claude += ["m-d"] | .clis.codex += ["gpt-sk"]' "$ST/clis.json" > "$ST/clis.new" && mv "$ST/clis.new" "$ST/clis.json" \
    || fail "seed skeptic models in clis.json"
  loop control audits default --model claude:m-d:low --skeptic codex:gpt-sk:medium >/dev/null 2>&1 || fail "save default skeptic"
  local id1 id2 id3
  seedclis; jq -e '.clis.claude += ["m-d"] | .clis.codex += ["gpt-sk"]' "$ST/clis.json" > "$ST/clis.new" && mv "$ST/clis.new" "$ST/clis.json"
  id1=$(loop testaction ssot-audit 2>&1) && [[ $id1 =~ ^[0-9a-f]{12}$ ]] || fail "start id1: $id1"
  jq -e '.skeptic == {cli:"codex",model:"gpt-sk",effort:"medium"}' "$ST/testactions/$id1.json" >/dev/null \
    || fail "saved default skeptic not resolved: $(cat "$ST/testactions/$id1.json")"
  cask_wait_done "$id1" || fail "id1 timed out"
  seedclis; jq -e '.clis.claude += ["m-d"] | .clis.codex += ["gpt-sk"]' "$ST/clis.json" > "$ST/clis.new" && mv "$ST/clis.new" "$ST/clis.json"
  id2=$(loop testaction ssot-audit --skeptic off 2>&1) && [[ $id2 =~ ^[0-9a-f]{12}$ ]] || fail "start id2: $id2"
  jq -e '.skeptic == null' "$ST/testactions/$id2.json" >/dev/null \
    || fail "--skeptic off did not override saved default: $(cat "$ST/testactions/$id2.json")"
  cask_wait_done "$id2" || fail "id2 timed out"
  local clr_err
  clr_err=$(loop control audits default --skeptic off 2>&1) || fail "clear default skeptic: $clr_err"
  seedclis; jq -e '.clis.claude += ["m-d"] | .clis.codex += ["gpt-sk"]' "$ST/clis.json" > "$ST/clis.new" && mv "$ST/clis.new" "$ST/clis.json"
  id3=$(loop testaction ssot-audit 2>&1) && [[ $id3 =~ ^[0-9a-f]{12}$ ]] || fail "start id3: $id3"
  jq -e '.skeptic == null' "$ST/testactions/$id3.json" >/dev/null \
    || fail "cleared default skeptic still set: $(cat "$ST/testactions/$id3.json")"
  cask_wait_done "$id3" || fail "id3 timed out"
}

# Bug it catches (#4682): ca_store() leaves stale corroboration from an earlier scan on an Open finding refreshed
# without --skeptic, and parse_skeptic_output() lets a later CONFIRM or second DISPROVE overwrite an earlier DISPROVE.
t_skepticdup() {
  tasetup; seedclis
  local pids pid1 pid2 id1 id2 ta="$ST/testactions" store="$ST/testactions/ssot/findings.json"
  mapfile -t pids < <(cask_seed 2)
  pid1=${pids[0]} pid2=${pids[1]}
  # stub: claude emits 2 findings on every scan.
  cat > "$STUB/claude" <<EOF
#!/usr/bin/env bash
cat >/dev/null
txt=\$(cat <<'BODY'
$(cask_emit_finding "$pid1" 1 CONTRACT_ITEM_1 10 11)
$(cask_emit_finding "$pid2" 2 CONTRACT_ITEM_2 20 21)
BODY
)
jq -cn --arg t "\$txt" '{type:"assistant","message":{content:[{type:"text",text:\$t}]}}'
echo '{"type":"result","is_error":false,"result":"end"}'
EOF
  # stub: codex emits DISPROVE before CONFIRM for pid1, and two verified DISPROVE blocks for pid2.
  cat > "$STUB/codex" <<EOF
#!/usr/bin/env bash
cat >/dev/null
reply=\$(cat <<'SK'
DISPROVE: $pid1 | src/guard.py:2-3 | Guard rejects negative values first.
COUNTER QUOTE:
    if x < 0:
        raise ValueError("invalid")
END QUOTE
CONFIRM: $pid1 | Later duplicate confirm must be ignored.
DISPROVE: $pid2 | src/guard.py:2-3 | First disprove wins.
COUNTER QUOTE:
    if x < 0:
        raise ValueError("invalid")
END QUOTE
DISPROVE: $pid2 | src/guard.py:4-4 | Second disprove must be ignored.
COUNTER QUOTE:
    return x
END QUOTE
SK
)
jq -cn --arg t "\$reply" '{type:"item.completed","item":{"type":"agent_message","text":\$t}}'
echo '{"type":"turn.completed"}'
EOF
  chmod +x "$STUB/claude" "$STUB/codex"
  id1=$(loop testaction ssot-audit --model claude:m:low --skeptic codex:s:medium 2>&1) && [[ $id1 =~ ^[0-9a-f]{12}$ ]] || fail "start id1: $id1"
  cask_wait_done "$id1" || fail "id1 timed out"
  [ "$(tarec "$id1" .state)" = done ] || fail "id1 failed: $(cat "$ta/$id1.json")"
  jq -e --arg p1 "$pid1" '.findings[] | select(.pairId == $p1) | .corroboration.verdict == "disputed" and .corroboration.note == "Guard rejects negative values first."' "$store" >/dev/null \
    || fail "later CONFIRM overwrote earlier DISPROVE: $(cat "$store")"
  jq -e --arg p2 "$pid2" '.findings[] | select(.pairId == $p2) | .corroboration.verdict == "disputed" and .corroboration.note == "First disprove wins." and .corroboration.counterLoc == "src/guard.py:2-3"' "$store" >/dev/null \
    || fail "second DISPROVE overwrote earlier DISPROVE: $(cat "$store")"
  grep -q "CONFIRM $pid1 duplicated an earlier verdict" "$ta/$id1.txt" || fail "duplicate CONFIRM not logged: $(cat "$ta/$id1.txt")"
  grep -q "DISPROVE $pid2 duplicated an earlier verdict" "$ta/$id1.txt" || fail "duplicate DISPROVE not logged: $(cat "$ta/$id1.txt")"
  # E3: real ca_run()/ca_store() record (startScanId, startScanSeq) and strictly monotonic lastScanSeq.
  local seq1 seq2
  jq -e '.startScanId == null and .startScanSeq == 0' "$ta/$id1.json" >/dev/null \
    || fail "id1 missing initial startScan snapshot: $(cat "$ta/$id1.json")"
  seq1=$(jq -r '.lastScanSeq // empty' "$store")
  jq -e --arg id1 "$id1" '.lastScanId == $id1 and (.lastScanSeq | type == "number" and . >= 1)' "$store" >/dev/null \
    || fail "store missing lastScanSeq after id1: $(cat "$store")"
  # Second scan without --skeptic refreshes Open findings and must drop scan 1's stale corroboration.
  id2=$(loop testaction ssot-audit --model claude:m:low --skeptic off 2>&1) && [[ $id2 =~ ^[0-9a-f]{12}$ ]] || fail "start id2: $id2"
  cask_wait_done "$id2" || fail "id2 timed out"
  [ "$(tarec "$id2" .state)" = done ] || fail "id2 failed: $(cat "$ta/$id2.json")"
  jq -e --arg id1 "$id1" --argjson s1 "$seq1" '.startScanId == $id1 and .startScanSeq == $s1' "$ta/$id2.json" >/dev/null \
    || fail "id2 startScan snapshot did not match id1 store write: $(cat "$ta/$id2.json")"
  seq2=$(jq -r '.lastScanSeq // empty' "$store")
  [ "${seq2:-0}" -gt "$seq1" ] || fail "store lastScanSeq did not advance ($seq1 -> $seq2): $(cat "$store")"
  jq -e --arg id2 "$id2" '.findings | length == 2 and all(.[]; .scanId == $id2 and (has("corroboration") | not))' "$store" >/dev/null \
    || fail "stale corroboration survived refresh without --skeptic: $(cat "$store")"
}

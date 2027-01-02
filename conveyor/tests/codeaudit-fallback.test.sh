#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases for #4679: candidate accounting (expectedPairs/unjudged/DECLINED), multi-CLI event classification,
# unified wave runner with --fallback chains, bounded 1B auto-split rescue, mid-run CLI switching (agyready before
# chmod + per-model accounts), OpenCode default effort, TOKEN_RX masking in quotes, and `about`-keyed diagnostics.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ssot.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh"

# Seed N diverged constants across src/a.py and src/b.py and print their pairIds as newline-separated lines.
cafb_seed_contracts() { # <count>
  local n=$1 i
  mkdir -p "$R/src"
  : > "$R/src/a.py"; : > "$R/src/b.py"
  for ((i = 1; i <= n; i++)); do
    printf 'CONTRACT_ITEM_%d = %d\n' "$i" "$((i * 10))" >> "$R/src/a.py"
    printf 'CONTRACT_ITEM_%d = %d\n' "$i" "$((i * 10 + 1))" >> "$R/src/b.py"
  done
  git -C "$R" add src && git -C "$R" commit -qm "seed $n contracts" || fail "seed contracts"
  python3 "$SRC/tools/ssotaudit.py" --repo "$R" --sha HEAD --project "$(basename "$R")" \
    | jq -r '.candidates[].pairIds[]'
}

# Wait until an action reaches a terminal state so unexpected failures report immediately instead of timing out.
cafb_wait_done() { # <id>
  local id=$1
  # wait_until: background wave runner transitions the action record out of queued/running on completion.
  wait_until "case \$(tarec $id .state) in queued|running) false ;; *) true ;; esac" "cat '$ST/testactions/$id.json' '$ST/testactions/$id.err'"
}

# Extract the ca_prompt() template (skipping the CLI-specific tashellsay() preamble and dossier JSON payload).
cafb_strip_dossier() { # <prompt file>
  awk '/^You judge / { keep = 1 } keep { print } /^The candidate dossier:/ { exit }' "$1"
}

# Bug it catches: exit-0 refusal prose or structured refusal events reported done with an empty findings list,
# advanced watermarkSha, or inserted refusal text into skippedLedger; also checks ta_classify_events() across CLIs
# and verifies a clean final wave never clears an earlier incomplete wave's watermark hold.
t_refusalaccounting() {
  tasetup; seedclis
  local ta=$ST/testactions store=$ST/testactions/ssot/findings.json pid1 pid2 id1 id2 id3
  mapfile -t pids < <(cafb_seed_contracts 2)
  pid1=${pids[0]} pid2=${pids[1]}
  [ -n "$pid1" ] && [ -n "$pid2" ] || fail "missing seeded pairIds"

  # 1. Exit-0 refusal prose with 0 valid blocks -> failed, unjudged populated, skippedLedger empty, watermark held.
  # stub: emits exit-0 refusal prose instead of valid audit blocks to prove zero-decision refusals fail closed.
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null
echo '{"type":"assistant","message":{"content":[{"type":"text","text":"I cannot assist with auditing this repository."}]}}'
echo '{"type":"result","is_error":false,"result":"done"}'
EOF
  chmod +x "$STUB/claude"
  id1=$(loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id1 =~ ^[0-9a-f]{12}$ ]] || fail "start id1: $id1"
  cafb_wait_done "$id1" || fail "id1 did not finish: $(cat "$ta/$id1.json")"
  [ "$(tarec "$id1" .state)" = failed ] || fail "refusal prose did not fail: $(cat "$ta/$id1.json")"
  jq -e --arg p1 "$pid1" --arg p2 "$pid2" '
    .watermarkHeld == true and (.findings | length) == 0
    and (.unjudged | map(.pairId) | sort) == ([$p1, $p2] | sort)
    and all(.unjudged[]; .cause == "refused" and .refusedBy == "claude:m:low")' "$ta/$id1.json" >/dev/null \
    || fail "refusal prose record wrong: $(cat "$ta/$id1.json")"
  jq -e '.watermarkSha == null and ((.skippedLedger // {}) | length) == 0 and (.unjudged | length) == 2' "$store" >/dev/null \
    || fail "refusal prose store wrong: $(cat "$store")"

  # 2. Exit-0 structured refusal event (stop_reason == "refusal") -> failed, cause refused, watermark held.
  # stub: emits Claude stop_reason=refusal on exit 0 to verify structured refusal detection independent of prose.
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null
echo '{"type":"result","is_error":false,"stop_reason":"refusal","result":""}'
EOF
  chmod +x "$STUB/claude"
  id2=$(loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id2 =~ ^[0-9a-f]{12}$ ]] || fail "start id2: $id2"
  cafb_wait_done "$id2" || fail "id2 did not finish: $(cat "$ta/$id2.json")"
  [ "$(tarec "$id2" .state)" = failed ] || fail "structured refusal did not fail: $(cat "$ta/$id2.json")"
  jq -e '.watermarkHeld == true and (.unjudged | length) == 2 and all(.unjudged[]; .cause == "refused")' "$ta/$id2.json" >/dev/null \
    || fail "structured refusal record wrong: $(cat "$ta/$id2.json")"

  # 3. Clean final wave must never clear an earlier incomplete wave's watermark hold.
  # stub: wave 1 emits refusal prose, wave 2 emits a valid SKIP so total_decisions > 0 while wave 1 stays unjudged.
  cat > "$STUB/claude" <<EOF
#!/usr/bin/env bash
p=\$(cat)
if [[ \$p == *"$pid1"* ]]; then
  echo '{"type":"assistant","message":{"content":[{"type":"text","text":"I cannot assist with this request."}]}}'
else
  jq -cn --arg t "SKIP: $pid2 | Intentional second constant" '{type:"assistant","message":{"content":[{"type":"text","text":\$t}]}}'
fi
echo '{"type":"result","is_error":false,"result":"end"}'
EOF
  chmod +x "$STUB/claude"
  id3=$(SSOT_MAX_GROUPS=1 loop testaction ssot-audit --model claude:m:low 2>&1) && [[ $id3 =~ ^[0-9a-f]{12}$ ]] || fail "start id3: $id3"
  cafb_wait_done "$id3" || fail "id3 did not finish: $(cat "$ta/$id3.json")"
  [ "$(tarec "$id3" .state)" = failed ] || fail "partial multi-wave reported complete: $(cat "$ta/$id3.json")"
  jq -e --arg p1 "$pid1" '.watermarkHeld == true and ([.unjudged[].pairId] == [$p1])' "$ta/$id3.json" >/dev/null \
    || fail "clean final wave cleared earlier refusal hold: $(cat "$ta/$id3.json")"
  jq -e --arg p1 "$pid1" --arg p2 "$pid2" '.watermarkSha == null and (.skippedLedger[$p2] != null) and (.skippedLedger[$p1] == null)' "$store" >/dev/null \
    || fail "store advanced watermark or inserted refused item into skippedLedger: $(cat "$store")"

  # 4. Direct ta_classify_events() matrix across all four CLIs.
  local ev=$T/$CASE/ev.jsonl err=$T/$CASE/err.txt
  : > "$err"
  check_ev() { # <cli> <json(s)> <rc> <expected>
    local got
    printf '%s\n' "$2" > "$ev"
    fx_in "ta_classify_events $1 '$ev' '$err' $3 0"
    got=$(cat "$T/$CASE/run.out")
    [ "$RC" = 0 ] && [ "$got" = "$4" ] || fail "ta_classify_events $1 ($2) got '$got' (RC=$RC), expected '$4'"
  }
  check_ev claude '{"type":"result","stop_reason":"refusal"}' 0 refused
  check_ev claude '{"type":"result","stop_reason":"max_tokens"}' 0 cut_off
  check_ev claude '{"type":"result","is_error":true,"result":"API Error: 429 rate limit"}' 1 rate_limited
  check_ev claude '{"type":"result","is_error":true,"result":"You\u0027ve hit your weekly limit"}' 1 quota_exceeded
  check_ev codex '{"type":"turn.failed","error":{"code":"content_filter","message":"blocked"}}' 1 filtered
  check_ev codex '{"type":"error","message":"violates usage_policy"}' 1 refused
  check_ev codex '{"type":"turn.failed","error":{"code":"rate_limit_exceeded"}}' 1 rate_limited
  # E4: SUBLIMIT phrase and numeric HTTP 429 status/code must classify as quota_exceeded / rate_limited, not cli_error.
  check_ev codex '{"type":"turn.failed","error":{"message":"You\u0027ve hit your usage limit. Try again at 3:00 PM."}}' 1 quota_exceeded
  check_ev opencode '{"type":"error","error":{"reason":"content-filter","message":"blocked"}}' 1 filtered
  check_ev opencode '{"type":"error","error":{"message":"PROHIBITED_CONTENT safety block"}}' 1 filtered
  check_ev opencode '{"type":"error","error":{"status":429,"message":"Too many requests"}}' 1 rate_limited
  check_ev antigravity '{"event":"result","result":{"status":"ERROR","error":{"code":"SAFETY"}}}' 1 filtered
  check_ev antigravity '{"event":"result","result":{"status":"ERROR","error":{"code":"PROHIBITED_CONTENT"}}}' 1 filtered
  check_ev antigravity '{"event":"result","result":{"status":"ERROR","error":{"code":"BLOCKLIST"}}}' 1 filtered
  check_ev antigravity '{"event":"result","result":{"status":"ERROR","error":{"code":"SPII"}}}' 1 filtered
  check_ev antigravity '{"event":"result","result":{"status":"ERROR","error":{"code":"RESOURCE_EXHAUSTED"}}}' 1 quota_exceeded
  check_ev antigravity '{"event":"result","result":{"status":"ERROR","error":{"code":429,"message":"Too many requests"}}}' 1 rate_limited
  # E3: transient reconnect before turn.completed and loginfallback() retry errors superseded by clean exit-0 output.
  check_ev codex $'{"type":"error","message":"Reconnecting... 1/5 (stream disconnected before completion)"}\n{"type":"item.completed","item":{"type":"agent_message","text":"SKIP: x | ok"}}\n{"type":"turn.completed","usage":{}}' 0 ""
  check_ev codex $'{"type":"turn.failed","error":{"message":"not logged in"}}\n{"type":"thread.started","thread_id":"t2"}\n{"type":"item.completed","item":{"type":"agent_message","text":"ok"}}\n{"type":"turn.completed","usage":{}}' 0 ""
  check_ev claude $'{"type":"result","is_error":true,"result":"not logged in"}\n{"type":"assistant","message":{"content":[{"type":"text","text":"ok"}]}}\n{"type":"result","is_error":false,"result":"done"}' 0 ""
  check_ev opencode $'{"type":"error","error":{"message":"not logged in"}}\n{"type":"step_finish","part":{"reason":"stop"}}' 0 ""
  check_ev antigravity $'{"event":"result","result":{"status":"ERROR","error":"not logged in"}}\n{"event":"result","result":{"status":"SUCCESS","response":"ok"}}' 0 ""
}

# Bug it catches: partial or DECLINED responses losing accepted work or re-sending already-judged IDs to --fallback,
# changing the prompt on retry, inserting DECLINED into skippedLedger, or failing to switch remaining waves on quota/rate errors.
t_fallbackpartialswitch() {
  tasetup; seedclis
  local ta=$ST/testactions store=$ST/testactions/ssot/findings.json pid1 pid2 id1 id2 out rc sha
  mapfile -t pids < <(cafb_seed_contracts 2)
  pid1=${pids[0]} pid2=${pids[1]}
  sha=$(git -C "$R" rev-parse HEAD)

  # Refuse a 3rd --fallback flag.
  out=$(loop testaction ssot-audit --model claude:m:low --fallback codex:gpt-a:low --fallback opencode:p/m:default --fallback antigravity:gem-1:low 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"at most 2 --fallback"* ]] || fail "3rd --fallback not refused ($rc): $out"

  # 1. Primary judges pid1 with SKIP and declines pid2 via DECLINED:; fallback must receive ONLY pid2 with identical prompt.
  rm -f "$STUB"/fb-*
  # stub: primary judges pid1 and emits DECLINED for pid2; records its prompt for template comparison.
  cat > "$STUB/claude" <<EOF
#!/usr/bin/env bash
cat > "$STUB/fb-claude-prompt"
jq -cn --arg t "SKIP: $pid1 | Intentional alpha"$'\n'"DECLINED: $pid2 | Refused item" '{type:"assistant","message":{"content":[{"type":"text","text":\$t}]}}'
echo '{"type":"result","is_error":false,"result":"end"}'
EOF
  # stub: codex fallback records its prompt and judges the remaining pairId.
  cat > "$STUB/codex" <<EOF
#!/usr/bin/env bash
[ "\${1:-}" = exec ] && [ "\${2:-}" = --json ] || exit 0
cat > "$STUB/fb-codex-prompt"
jq -cn --arg t "SKIP: $pid2 | Rescued by codex" '{type:"item.completed","item":{"type":"agent_message","text":\$t}}'
EOF
  chmod +x "$STUB/claude" "$STUB/codex"
  id1=$(loop testaction ssot-audit --model claude:m:low --fallback codex:gpt-a:low 2>&1) && [[ $id1 =~ ^[0-9a-f]{12}$ ]] || fail "start id1: $id1"
  cafb_wait_done "$id1" || fail "partial fallback did not finish: $(cat "$ta/$id1.json")"
  [ "$(tarec "$id1" .state)" = done ] || fail "partial fallback failed: $(cat "$ta/$id1.json")"
  grep -Fq "$pid2" "$STUB/fb-codex-prompt" && ! grep -Fq "$pid1" "$STUB/fb-codex-prompt" \
    || fail "fallback did not receive only unjudged pid2: prompt=[$(cat "$STUB/fb-codex-prompt" 2>&1)] rec=$(cat "$ta/$id1.json") err=$(cat "$ta/$id1.err")"
  diff -u <(cafb_strip_dossier "$STUB/fb-claude-prompt") <(cafb_strip_dossier "$STUB/fb-codex-prompt") >/dev/null \
    || fail "fallback prompt template changed from primary"
  jq -e --arg s "$sha" '.watermarkHeld == false and (.unjudged | length) == 0 and .commit == $s' "$ta/$id1.json" >/dev/null \
    || fail "rescued fallback did not finish clean: $(cat "$ta/$id1.json")"
  jq -e --arg p1 "$pid1" --arg p2 "$pid2" '.skippedLedger[$p1].reason == "Intentional alpha" and .skippedLedger[$p2].reason == "Rescued by codex"' "$store" >/dev/null \
    || fail "skippedLedger missing rescued decisions: $(cat "$store")"

  # 2. Rate limit on wave 1 switches remaining wave 2 directly to fallback (claude called once, codex called twice).
  rm -f "$STUB"/fb-* "$STUB/claude-count" "$STUB/codex-count"
  # Change evidence lines so skippedLedger fingerprints expire and both contracts are actionable again.
  printf 'CONTRACT_ITEM_1 = 100\nCONTRACT_ITEM_2 = 200\n' > "$R/src/a.py"
  git -C "$R" add src/a.py && git -C "$R" commit -qm 'bump values for wave switch' || fail "commit bump"
  # stub: claude returns HTTP 429 rate_limited on every call and counts invocations.
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null
echo x >> "$STUB/claude-count"
echo '{"type":"result","is_error":true,"result":"API Error: 429 rate limit exceeded"}'
exit 1
EOF
  # stub: codex skips whichever pairId is in its prompt and counts invocations.
  cat > "$STUB/codex" <<EOF
#!/usr/bin/env bash
[ "\${1:-}" = exec ] && [ "\${2:-}" = --json ] || exit 0
p=\$(cat)
echo x >> "$STUB/codex-count"
for pid in $pid1 $pid2; do
  if [[ \$p == *"\$pid"* ]]; then
    jq -cn --arg t "SKIP: \$pid | Handled after switch" '{type:"item.completed","item":{"type":"agent_message","text":\$t}}'
  fi
done
EOF
  chmod +x "$STUB/claude" "$STUB/codex"
  id2=$(SSOT_MAX_GROUPS=1 loop testaction ssot-audit --model claude:m:low --fallback codex:gpt-a:low 2>&1) && [[ $id2 =~ ^[0-9a-f]{12}$ ]] || fail "start id2: $id2"
  cafb_wait_done "$id2" || fail "switch fallback did not finish: $(cat "$ta/$id2.json")"
  [ "$(tarec "$id2" .state)" = done ] || fail "switch fallback failed: $(cat "$ta/$id2.json")"
  [ "$(wc -l < "$STUB/claude-count")" = 1 ] && [ "$(wc -l < "$STUB/codex-count")" = 2 ] \
    || fail "expected claude=1 codex=2 after wave switch (got claude=$(wc -l < "$STUB/claude-count"), codex=$(wc -l < "$STUB/codex-count"))"
  jq -e '.watermarkHeld == false and (.unjudged | length) == 0' "$ta/$id2.json" >/dev/null \
    || fail "switched waves did not finish clean: $(cat "$ta/$id2.json")"

  # 3. E2: mid-wave start_mi switch must still send ONLY pend_pids (pid2), not full batch dossier (pid1 + pid2).
  rm -f "$STUB"/fb-*
  printf 'CONTRACT_ITEM_1 = 1000\nCONTRACT_ITEM_2 = 2000\n' > "$R/src/a.py"
  git -C "$R" add src/a.py && git -C "$R" commit -qm 'bump values for mid-wave switch' || fail "commit bump 2"
  # stub: claude skips pid1 and declines pid2.
  cat > "$STUB/claude" <<EOF
#!/usr/bin/env bash
cat > /dev/null
jq -cn --arg t "SKIP: $pid1 | Handled first"$'\n'"DECLINED: $pid2 | Refused second" '{type:"assistant","message":{"content":[{"type":"text","text":\$t}]}}'
echo '{"type":"result","is_error":false,"result":"end"}'
EOF
  # stub: codex hits rate_limited, triggering start_mi=$((mi + 1)) mid-wave.
  cat > "$STUB/codex" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = exec ] && [ "${2:-}" = --json ] || exit 0
cat > /dev/null
echo '{"type":"turn.failed","error":{"code":"rate_limit_exceeded"}}'
exit 1
EOF
  # stub: antigravity records its prompt and skips pid2 only.
  cat > "$STUB/agy" <<EOF
#!/usr/bin/env bash
cat > "$STUB/fb-agy-prompt"
jq -cn --arg t "SKIP: $pid2 | Rescued by agy" '{event:"result",result:{status:"OK",response:\$t}}'
EOF
  chmod +x "$STUB/claude" "$STUB/codex" "$STUB/agy"
  id3=$(loop testaction ssot-audit --model claude:m:low --fallback codex:gpt-a:low --fallback antigravity:gem-1:low 2>&1) \
    && [[ $id3 =~ ^[0-9a-f]{12}$ ]] || fail "start id3: $id3"
  cafb_wait_done "$id3" || fail "mid-wave switch did not finish: $(cat "$ta/$id3.json")"
  [ "$(tarec "$id3" .state)" = done ] || fail "mid-wave switch failed: $(cat "$ta/$id3.json")"
  grep -Fq "$pid2" "$STUB/fb-agy-prompt" && ! grep -Fq "$pid1" "$STUB/fb-agy-prompt" \
    || fail "mid-wave switch resent already-skipped pid1: $(cat "$STUB/fb-agy-prompt" 2>&1)"
  jq -e '.watermarkHeld == false and (.unjudged | length) == 0' "$ta/$id3.json" >/dev/null \
    || fail "mid-wave switch did not finish clean: $(cat "$ta/$id3.json")"

  # 4. E6: model 1 stderr (not logged in) must not poison model 2's stderr-only usage_policy failure.
  printf 'CONTRACT_ITEM_1 = 3000\nCONTRACT_ITEM_2 = 4000\n' > "$R/src/a.py"
  git -C "$R" add src/a.py && git -C "$R" commit -qm 'bump values for stderr isolation' || fail "commit bump 3"
  # stub: claude exits 1 with login error on stderr only.
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null
echo 'not logged in' >&2
exit 1
EOF
  # stub: codex exits 1 with usage_policy on stderr only (no events).
  cat > "$STUB/codex" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = exec ] && [ "${2:-}" = --json ] || exit 0
cat > /dev/null
echo 'blocked by usage_policy' >&2
exit 1
EOF
  chmod +x "$STUB/claude" "$STUB/codex"
  id4=$(loop testaction ssot-audit --model claude:m:low --fallback codex:gpt-a:low 2>&1) \
    && [[ $id4 =~ ^[0-9a-f]{12}$ ]] || fail "start id4: $id4"
  cafb_wait_done "$id4" || fail "stderr isolation run did not finish: $(cat "$ta/$id4.json")"
  [ "$(tarec "$id4" .state)" = failed ] || fail "stderr isolation run did not fail: $(cat "$ta/$id4.json")"
  jq -e '.watermarkHeld == true and (.unjudged | length) == 2 and all(.unjudged[]; .cause == "refused" and .refusedBy == "codex:gpt-a:low")' "$ta/$id4.json" >/dev/null \
    || fail "model 1 stderr poisoned model 2 classification: $(cat "$ta/$id4.json")"
  jq -e 'all(.unjudged[]; .tried == ["claude:m:low", "codex:gpt-a:low"])' "$ta/$id4.json" >/dev/null \
    || fail "failed fallback lost or repeated a judge in the pair history"
}

# Bug it catches: when all configured models refuse a multi-candidate batch because of one poison candidate,
# the audit fails to auto-split (bounded <= 6 calls, identical prompt) to rescue benign neighbors and isolate the refused item.
t_autosplitrescue() {
  tasetup; seedclis
  local ta=$ST/testactions store=$ST/testactions/ssot/findings.json pids=() poison id ncalls i
  mapfile -t pids < <(cafb_seed_contracts 4)
  [ "${#pids[@]}" = 4 ] || fail "expected 4 seeded pairIds, got ${#pids[@]}"
  poison=${pids[2]}
  rm -f "$STUB/split-calls" "$STUB/split-prompt-"*

  # Both claude and codex refuse ANY prompt containing $poison; otherwise skip every pairId present.
  # stub: primary refuses prompts containing the poison pairId.
  cat > "$STUB/claude" <<EOF
#!/usr/bin/env bash
p=\$(cat)
printf '%s' "\$p" > "$STUB/split-prompt-claude"
if [[ \$p == *"$poison"* ]]; then
  echo '{"type":"result","is_error":false,"stop_reason":"refusal","result":""}'
  exit 0
fi
out=''
for pid in ${pids[*]}; do [[ \$p != *"\$pid"* ]] || out+="SKIP: \$pid | Benign"\$'\\n'; done
jq -cn --arg t "\$out" '{type:"assistant","message":{"content":[{"type":"text","text":\$t}]}}'
echo '{"type":"result","is_error":false,"result":"end"}'
EOF
  # stub: fallback refuses prompts containing the poison pairId, logs split calls, and skips benign slices.
  cat > "$STUB/codex" <<EOF
#!/usr/bin/env bash
[ "\${1:-}" = exec ] && [ "\${2:-}" = --json ] || exit 0
p=\$(cat)
n=\$(wc -l < "$STUB/split-calls" 2>/dev/null || echo 0); n=\$((n + 1))
echo "\$n" >> "$STUB/split-calls"
printf '%s' "\$p" > "$STUB/split-prompt-\$n"
if [[ \$p == *"$poison"* ]]; then
  echo '{"type":"turn.failed","error":{"code":"usage_policy","message":"refused"}}'
  exit 1
fi
out=''
for pid in ${pids[*]}; do [[ \$p != *"\$pid"* ]] || out+="SKIP: \$pid | Rescued benign"\$'\\n'; done
jq -cn --arg t "\$out" '{type:"item.completed","item":{"type":"agent_message","text":\$t}}'
EOF
  chmod +x "$STUB/claude" "$STUB/codex"

  id=$(loop testaction ssot-audit --model claude:m:low --fallback codex:gpt-a:low 2>&1) && [[ $id =~ ^[0-9a-f]{12}$ ]] || fail "start split: $id"
  cafb_wait_done "$id" || fail "autosplit audit did not finish: $(cat "$ta/$id.json")"
  [ "$(tarec "$id" .state)" = failed ] || fail "unresolved split reported complete: $(cat "$ta/$id.json")"
  ncalls=$(wc -l < "$STUB/split-calls")
  # 1 fallback call + up to 6 split calls = <= 7 total codex calls (4 split calls expected: [0,1], [2,3], [2], [3]).
  [ "$ncalls" -le 7 ] && [ "$ncalls" -ge 4 ] || fail "unexpected codex call count for bounded auto-split: $ncalls"
  for ((i = 1; i <= ncalls; i++)); do
    local p_diff
    p_diff=$(diff -u <(cafb_strip_dossier "$STUB/split-prompt-claude") <(cafb_strip_dossier "$STUB/split-prompt-$i") 2>&1) \
      || fail "split call $i changed the prompt template: $p_diff"
  done
  jq -e --arg q "$poison" '.watermarkHeld == true and ([.unjudged[].pairId] == [$q]) and .unjudged[0].cause == "refused"' "$ta/$id.json" >/dev/null \
    || fail "autosplit did not isolate poison candidate: $(cat "$ta/$id.json")"
  for i in 0 1 3; do
    jq -e --arg p "${pids[$i]}" '.skippedLedger[$p].reason == "Rescued benign"' "$store" >/dev/null \
      || fail "autosplit failed to rescue benign candidate ${pids[$i]}: $(cat "$store")"
  done
  jq -e --arg q "$poison" '.skippedLedger[$q] == null and .watermarkSha == null' "$store" >/dev/null \
    || fail "autosplit leaked poison into skippedLedger or advanced watermark: $(cat "$store")"
}

# Bug it catches: Claude -> Codex -> Antigravity chain skipping agyready before chmod a-w, reusing Claude account for
# Codex, or ocmodel() appending #default to local OpenCode models.
t_multicliagyoc() {
  tasetup; seedclis
  local ta=$ST/testactions pids=() id
  mapfile -t pids < <(cafb_seed_contracts 2)
  # Check OpenCode default effort in efforts.json, sibling allowlists (E5), and ocmodel().
  jq -e '.opencode | index("default") != null' "$SRC/lib/efforts.json" >/dev/null \
    || fail "efforts.json missing default effort for opencode"
  jq -e '.properties.pick.properties | (.builder, .reviewer, .judge) | .additionalProperties.properties | (.min, .max) | .enum | index("default") != null' \
    "$SRC/schema/pack.schema.json" >/dev/null \
    || fail "pack.schema.json pick effort enums missing default"
  "$BOARDPY" -c 'import pyotp, segno, cryptography' 2> /dev/null || fail "the Board's virtualenv $BOARDPY lacks its packages: run conveyor.sh setup"
  # Bug it catches: control_ok() rejecting OpenCode models with default effort (or accepting an unknown effort).
  "$BOARDPY" -I - "$SRC" <<'PY' || fail "dashboard_server_control.control_ok() rejected OpenCode default effort"
import sys
sys.path.insert(0, sys.argv[1] + '/../.claude/scripts')
import dashboard_server as ds
assert ds._control.control_ok({'repo': 'r', 'action': 'model', 'args': ['opencode', 'ollama/qwen3:8b', 'default']}) is True
assert ds._control.control_ok({'repo': 'r', 'action': 'model', 'args': ['opencode', 'ollama/qwen3:8b', 'bogus']}) is False
PY
  fx_in ". \"$SRC/lib/paths.sh\" && ocmodel opencode:ollama/qwen3:8b default; ocmodel opencode:ollama/qwen3:8b high"
  [ "$RC" = 0 ] && [ "$(sed -n '1p' "$T/$CASE/run.out")" = "ollama/qwen3:8b" ] && [ "$(sed -n '2p' "$T/$CASE/run.out")" = "ollama/qwen3:8b#high" ] \
    || fail "ocmodel default handling wrong: $(cat "$T/$CASE/run.out")"

  # Check per-model account resolution helper directly.
  fx_in '. "'"$SRC"'/lib/codeaudit.sh" || exit 1
    c="{\"account\":\"claude-a\",\"accountOrder\":{\"codex\":[\"codex-b\"]}}"
    printf "claude=%s\ncodex=%s\nopencode=%s\nagy=%s\n" \
      "$(ca_acct_for claude "$c")" "$(ca_acct_for codex "$c")" "$(ca_acct_for opencode "$c")" "$(ca_acct_for antigravity "$c")"'
  [ "$RC" = 0 ] \
    && [ "$(sed -n '1p' "$T/$CASE/run.out")" = "claude=claude-a" ] \
    && [ "$(sed -n '2p' "$T/$CASE/run.out")" = "codex=codex-b" ] \
    && [ "$(sed -n '3p' "$T/$CASE/run.out")" = "opencode=" ] \
    && [ "$(sed -n '4p' "$T/$CASE/run.out")" = "agy=" ] \
    || fail "ca_acct_for returned wrong per-CLI accounts: $(cat "$T/$CASE/run.out")"

  # Chain Claude -> Codex -> Antigravity: agyready must have written .agents/hooks.json BEFORE chmod -R a-w.
  # stub: claude refuses so chain falls through to codex.
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null
echo '{"type":"result","is_error":false,"stop_reason":"refusal","result":""}'
EOF
  # stub: codex refuses so chain falls through to antigravity.
  cat > "$STUB/codex" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = exec ] && [ "${2:-}" = --json ] || exit 0
cat > /dev/null
echo '{"type":"turn.failed","error":{"code":"usage_policy","message":"refused"}}'
exit 1
EOF
  # stub: antigravity checks that .agents/hooks.json was created before worktree became read-only, then skips both pairs.
  cat > "$STUB/agy" <<EOF
#!/usr/bin/env bash
cat > /dev/null
[ -s .agents/hooks.json ] && echo ok > "$STUB/agy-hooks-present"
jq -cn --arg t "SKIP: ${pids[0]} | Agy handled 1"$'\n'"SKIP: ${pids[1]} | Agy handled 2" '{event:"result",result:{status:"OK",response:\$t}}'
EOF
  chmod +x "$STUB/claude" "$STUB/codex" "$STUB/agy"
  id=$(loop testaction ssot-audit --model claude:m:low --fallback codex:gpt-a:low --fallback antigravity:gem-1:low 2>&1) \
    && [[ $id =~ ^[0-9a-f]{12}$ ]] || fail "start chain: $id"
  cafb_wait_done "$id" || fail "3-CLI chain did not finish: $(cat "$ta/$id.json")"
  [ "$(tarec "$id" .state)" = done ] || fail "3-CLI chain failed: $(cat "$ta/$id.json")"
  [ -s "$STUB/agy-hooks-present" ] || fail "agyready did not write .agents/hooks.json before chmod -R a-w"
  jq -e '.watermarkHeld == false and (.unjudged | length) == 0' "$ta/$id.json" >/dev/null \
    || fail "3-CLI chain did not finish clean: $(cat "$ta/$id.json")"
}

# Bug it catches: TOKEN_RX literals in verified quotes stored unmasked, rejected blocks keyed by pairId instead of about,
# or ca_parse() skipping custom AuditSpec.text_fields keys during privacy checks.
t_tokenmaskabout() {
  tasetup
  local repo=$T/$CASE/repo
  python3 - "$SRC/tools" "$repo" <<'PY' || fail "token masking and about diagnostics check failed"
import json, os, re, subprocess, sys, tempfile
tools, repo = sys.argv[1:]
sys.path.insert(0, tools)
import auditcommon as ac
import ssotaudit_gate as gate

env = {**os.environ, 'GIT_AUTHOR_NAME': 'T', 'GIT_AUTHOR_EMAIL': 't@example.com',
       'GIT_COMMITTER_NAME': 'T', 'GIT_COMMITTER_EMAIL': 't@example.com', 'LC_ALL': 'C'}
def git(*args):
    return subprocess.run(['git', '-C', repo, *args], capture_output=True, env=env, check=True).stdout.decode().strip()

# Construct synthetic token values at runtime so no literal token appears in this test file.
gh_tok = 'ghp_' + 'A1b2C3d4E5f6' * 3
sk_tok = 'sk-' + 'z9y8x7w6v5u4t3s2r1q0'
raw_lines = f'TOKEN = "{gh_tok}"\nAPI_KEY="{sk_tok}"\n'
masked_lines = 'TOKEN = "[REDACTED]"\nAPI_KEY="[REDACTED]"\n'
assert ac.mask_tokens(raw_lines) == masked_lines, ac.mask_tokens(raw_lines)

os.makedirs(os.path.join(repo, 'src'), exist_ok=True)
open(os.path.join(repo, 'src/a.py'), 'w').write(raw_lines)
open(os.path.join(repo, 'src/b.py'), 'w').write(raw_lines)
git('init', '-q'); git('add', '-A'); git('commit', '-qm', 'seed tokens')
sha = git('rev-parse', 'HEAD')

pid = 'duplicate-helper:0123456789abcdef'
bad_pid = 'duplicate-helper:fedcba9876543210'
with tempfile.TemporaryDirectory() as td:
    dp, tp = os.path.join(td, 'd.json'), os.path.join(td, 't.txt')
    open(dp, 'w').write(json.dumps({'sha': sha, 'candidates': [{
        'id': pid, 'kind': 'duplicate-helper', 'key': 'TOKEN', 'pairIds': [pid], 'evidenceFingerprint': 'a' * 64,
        'pairs': {pid: [{'path': 'src/a.py', 'line': 1, 'endLine': 2, 'symbol': 'TOKEN'}, {'path': 'src/b.py', 'line': 1, 'endLine': 2, 'symbol': 'TOKEN'}]},
        'locations': [{'path': 'src/a.py', 'line': 1, 'endLine': 2, 'symbol': 'TOKEN'}, {'path': 'src/b.py', 'line': 1, 'endLine': 2, 'symbol': 'TOKEN'}],
    }]}))
    # Quote raw in CANONICAL and masked in COPY; add a rejected SKIP (unknown pairId) and a malformed FINDING.
    open(tp, 'w').write(
        f'FINDING: {pid}\nKIND: Helper\nCONDITION: Exact copy\nFIX: CONSOLIDATE\nSUMMARY: Shared token config\n'
        f'CANONICAL: src/a.py:1-2 | TOKEN\nCANONICAL QUOTE:\n{raw_lines}END QUOTE\n'
        f'COPY: src/b.py:1-2 | TOKEN\nCOPY QUOTE:\n{masked_lines}END QUOTE\nEND FINDING\n'
        f'CARD: Consolidate token config\nFOR: {pid}\n## Cause\nDup.\n## Done when\n- Shared.\nEND CARD\n'
        f'SKIP: {bad_pid} | Unknown\n'
        f'FINDING: {bad_pid}\nKIND: BadKind\nEND FINDING\n'
    )
    res = json.loads(gate.check_judge_output(repo, sha, dp, tp))
    assert len(res['findings']) == 1, res
    f = res['findings'][0]
    assert f['canonical']['quote'] == masked_lines.rstrip('\n'), f['canonical']['quote']
    assert f['copy']['quote'] == masked_lines.rstrip('\n'), f['copy']['quote']
    assert gh_tok not in json.dumps(res) and sk_tok not in json.dumps(res)
    for sk in res['skipped']:
        assert 'pairId' not in sk, f'rejected diagnostic leaked pairId: {sk}'
        assert sk.get('about') == bad_pid, f'expected about={bad_pid}: {sk}'

    # E1: partition_batches() must account for expectedPairs in hdr_len and empty_hdr so max_bytes is never exceeded.
    # Solve the exact maxBytes fixed point without expectedPairs so digit width matches what partition_batches() serializes.
    cand = json.loads(open(dp).read())['candidates'][0]
    item_len = len(json.dumps(cand, separators=(',', ':'), sort_keys=True).encode('utf-8'))
    def limit_without_ep(total, included, extra=0):
        mb = 0
        while True:
            b = {'sha': sha, 'candidateGroupsTotal': total, 'handledGroups': 0,
                 'truncated': False, 'truncationReason': None, 'limits': {'maxGroups': 10, 'maxBytes': mb}}
            n = len(ac._serialize({**b, 'batch': 1, 'includedGroups': included, 'candidates': []}).encode('utf-8')) + extra
            if n == mb:
                return n
            mb = n
    bdir = os.path.join(td, 'batches')
    m = json.loads(ac.partition_batches({'sha': sha}, [cand], 1, 0, 10, limit_without_ep(1, 1, item_len), 4, bdir))
    assert m['batchCount'] == 0 and m['truncationReason'] == 'max_bytes', m
    try:
        ac.partition_batches({'sha': sha}, [], 0, 0, 10, limit_without_ep(0, 0), 4, os.path.join(td, 'batches2'))
        raise AssertionError('expected ValueError for header exceeding max_bytes with expectedPairs')
    except ValueError as e:
        assert 'max-bytes' in str(e), e
PY

  # E7: ca_parse() must privacy-check custom AuditSpec.text_fields keys reported via .textKeys.
  local ccode=$T/$CASE/code cdos=$T/$CASE/custom.json ctxt=$T/$CASE/custom.txt sha p
  sha=$(git -C "$repo" rev-parse HEAD)
  mkdir -p "$ccode/tools"
  for p in "$SRC"/*; do [ "${p##*/}" = tools ] || ln -s "$p" "$ccode/"; done
  ln -s "$SRC/tools"/* "$ccode/tools/" 2>/dev/null || :
  cat > "$ccode/tools/custom_audit.py" <<'PY'
import json
print(json.dumps({
    'findings': [{'pairId': 'duplicate-helper:0123456789abcdef', 'hiddenNote': 'contact alice@example.com'}],
    'cards': [{'n': 1, 'line': 1, 'pairId': 'duplicate-helper:0123456789abcdef',
               'title': 'Clean title', 'body': '## Cause\nDup.\n## Done when\n- Fix.'}],
    'skipped': [], 'declined': [], 'textKeys': ['hiddenNote'], 'refusalProse': False,
}))
PY
  jq -cn --arg s "$sha" '{sha:$s, candidates:[{id:"duplicate-helper:0123456789abcdef", kind:"duplicate-helper", pairIds:["duplicate-helper:0123456789abcdef"], locations:[{path:"src/a.py", line:1, symbol:"TOKEN"}]}]}' > "$cdos"
  : > "$ctxt"
  fx_in ". '$SRC/lib/codeaudit.sh' || exit 1
    ca_spec ssot-audit || exit 1
    CODE='$ccode' MAIN='$repo' CA_TOOL='custom_audit.py' ca_parse '$ctxt' '{\"id\":\"0123456789ab\",\"commit\":\"$sha\"}' '$cdos' '' 'claude:m:low'"
  [ "$RC" = 0 ] || fail "ca_parse custom text_fields failed ($RC): $(cat "$T/$CASE/run.out")"
  jq -e '(.findings | length) == 0 and (.cards | length) == 0
    and ([.skipped[].about] == ["duplicate-helper:0123456789abcdef"])
    and (.skipped[0].why | test("email|person|handle|link"))
    and ([.unjudged[].pairId] == ["duplicate-helper:0123456789abcdef"])' "$T/$CASE/run.out" >/dev/null \
    || fail "ca_parse did not privacy-reject custom text_fields key: $(cat "$T/$CASE/run.out")"
}

# A timeout after two paid waves must not replay either on explicit restart.
t_auditwindows() {
  tasetup
  local id next ta=$ST/testactions
  cafb_seed_contracts 145 >/dev/null
  # stub: read only the current request, time out once at wave three, then accept every remaining pair.
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
doc=$(awk '/^The candidate dossier:/ {getline; print; exit}')
if [ "$(jq -r .batch <<<"$doc")" = 3 ] && [ ! -e "$STUB/timeout" ]; then
  : > "$STUB/timeout"
  exit 124
fi
jq -c '.candidates | map(.pairIds[])' <<<"$doc" >> "$STUB/decisions"
# The combined decisions exceed the single-argument byte limit on Linux.
jq -c '{type:"assistant",message:{content:[{type:"text",text:([.candidates[].pairIds[] | "SKIP: \(.) | " + ("Intentional " * 90)] | join("\n"))}]}}' <<<"$doc"
echo '{"type":"result","is_error":false,"result":"end"}'
EOF
  id=$(SSOT_MAX_BATCHES=1 loop testaction ssot-audit --model claude:m:low) || fail "start audit"
  cafb_wait_done "$id" || fail "audit did not stop"
  jq -e '.state=="timed out" and .coverage.resumable and .coverage.reviewedGroups==80
    and .coverage.remainingPairs==65 and .watermarkHeld' "$ta/$id.json" >/dev/null || fail "lost progress: $(head -c 900 "$ta/$id.json")"
  next=$(loop testaction ssot-audit --model claude:m:low) || fail "restart audit"
  cafb_wait_done "$next" || fail "audit did not resume"
  jq -e --arg id "$id" '.state=="done" and .resumedFrom==$id and .coverage.reviewedPairs==145
    and .coverage.remainingGroups==0 and (.skipped|length)==145 and .watermarkHeld==false' "$ta/$next.json" >/dev/null || fail "incomplete resume"
  jq -se 'map(length)==[40,40,40,25] and (add|unique|length)==145' "$STUB/decisions" >/dev/null || fail "lost or repeated decisions"
  jq -se 'map(select(.step.of=="ssot-audit"))|length==5' "$ST/testactions-spend.jsonl" >/dev/null || fail "expected four waves and one timeout charge"
}

# Bug it catches (#4680 E3): saved control.audits.<scanner> / control.audits.default chains broken through the real
# `control audits` and `testaction ssot-audit` shell callers, or wrong precedence (CLI -> scanner -> default -> Tests seat).
t_auditsavedchains() {
  tasetup; seedclis
  local ta=$ST/testactions id
  cafb_seed_contracts 1 >/dev/null
  # stub: finishes each audit wave and CLI probe immediately so control/testaction calls settle without lingering jobs.
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null
echo '{"type":"result","is_error":false,"result":"done"}'
EOF
  # stub: finishes each audit wave and CLI probe immediately so control/testaction calls settle without lingering jobs.
  cat > "$STUB/codex" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null
echo '{"type":"turn.completed","usage":{}}'
EOF
  chmod +x "$STUB/claude" "$STUB/codex"
  reseed_clis() {
    seedclis
    jq -e '.clis.claude += ["m-seat", "m-s", "m-cli"] | .clis.codex += ["gpt-d", "gpt-s"] | .clis.opencode += ["p/d"]' \
      "$ST/clis.json" > "$ST/clis.new" && mv "$ST/clis.new" "$ST/clis.json" || fail "seed audit models in clis.json"
  }
  loop control tests claude m-seat low >/dev/null 2>&1 || fail "seed tests seat"
  chk_chain() { # <label> <want_jq> [extra args...]
    local lbl=$1 want=$2; shift 2
    reseed_clis
    id=$(loop testaction ssot-audit "$@" 2>/dev/null) && [[ $id =~ ^[0-9a-f]{12}$ ]] || fail "$lbl start: $id"
    jq -e "$want" "$ta/$id.json" >/dev/null || fail "$lbl record wrong: $(cat "$ta/$id.json")"
    cafb_wait_done "$id" || fail "$lbl did not finish: $(cat "$ta/$id.json")"
  }
  loop control audits default --model codex:gpt-d:medium --fallback opencode:p/d:default >/dev/null 2>&1 || fail "save default"
  jq -e '.audits.default.model == {cli:"codex",model:"gpt-d",effort:"medium"} and (.audits.default.fallbacks[0] == {cli:"opencode",model:"p/d",effort:"default"})' "$ST/control.json" >/dev/null \
    || fail "control.json default wrong: $(cat "$ST/control.json")"
  chk_chain default '[.cli,.model,.effort,(.fallbacks|map([.cli,.model,.effort]))] == ["codex","gpt-d","medium",[["opencode","p/d","default"]]]'
  loop control audits ssot --model claude:m-s:low --fallback codex:gpt-s:high >/dev/null 2>&1 || fail "save ssot"
  chk_chain scanner '[.cli,.model,.effort,(.fallbacks|map([.cli,.model,.effort]))] == ["claude","m-s","low",[["codex","gpt-s","high"]]]'
  chk_chain explicit '[.cli,.model,.effort,(.fallbacks|length)] == ["claude","m-cli","high",0]' --model claude:m-cli:high
  loop control audits ssot --reset >/dev/null 2>&1 || fail "reset ssot"
  chk_chain after-ssot-reset '[.cli,.model,.effort] == ["codex","gpt-d","medium"]'
  loop control audits default --reset >/dev/null 2>&1 || fail "reset default"
  chk_chain after-default-reset '[.cli,.model,.effort,(.fallbacks|length)] == ["claude","m-seat","low",0]'
}

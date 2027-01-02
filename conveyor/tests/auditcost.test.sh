#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Focused real-caller checks for live per-run audit cost snapshots through tasess(), taspend(),
# ca_waves(), ca_skeptic() and tarun().
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ssot.sh"

# Seed two diverged constants and return pairIds newline-separated (for real ca_waves/ca_skeptic tests).
ac_seed_ssot() {
  mkdir -p "$R/src"
  printf 'CONST_ONE = 10\nCONST_TWO = 20\n' > "$R/src/a.py"
  printf 'CONST_ONE = 11\nCONST_TWO = 21\n' > "$R/src/b.py"
  git -C "$R" add src && git -C "$R" commit -qm "seed audit pairs" || fail "seed audit pairs"
  python3 "$SRC/tools/ssotaudit.py" --repo "$R" --sha HEAD --project "$(basename "$R")" \
    | jq -r '.candidates[].pairIds[]'
}

# Bug it catches (#4963 E1, E2, E3, E7): live progress must return new usage on the next normal progress read
# without fabricating zero, Stop under set -u must kill the paid model call and preserve usage, and non-audit
# test actions must not write usage snapshots.
t_auditcostlive() {
  local rid=aaaaaaaaaaaa
  tcsetup
  loop control tests claude claude-sonnet-4-6 medium >/dev/null || fail "Tests seat"
  mkfifo "$STUB/step1" "$STUB/go1" "$STUB/step1b" "$STUB/go1b" "$STUB/step2" "$STUB/go2" "$STUB/sready" "$STUB/shold" || fail "FIFOs"
  printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' \
    'if [ "${MODE:-}" = stop ]; then' \
    '  echo $$ > "$STUB/stop.pid"' \
    '  echo "{\"type\":\"assistant\",\"message\":{\"id\":\"ms\",\"model\":\"claude-opus-4-6\",\"usage\":{\"input_tokens\":500,\"cache_creation_input_tokens\":0,\"cache_read_input_tokens\":0,\"output_tokens\":50},\"content\":[]}}"' \
    '  echo r > "$STUB/sready"; trap "exit 143" TERM; read -r < "$STUB/shold"; exit 143' \
    'fi' \
    'if [ "${MODE:-}" = judge ]; then' \
    '  echo "{\"type\":\"result\",\"is_error\":false,\"subtype\":\"success\",\"result\":\"ok\",\"num_turns\":1,\"usage\":{\"input_tokens\":100,\"cache_creation_input_tokens\":0,\"cache_read_input_tokens\":0,\"output_tokens\":10},\"modelUsage\":{\"claude-sonnet-4-6\":{\"inputTokens\":100,\"cacheCreationInputTokens\":0,\"cacheReadInputTokens\":0,\"outputTokens\":10}}}"' \
    '  exit 0' \
    'fi' \
    'echo "{\"type\":\"assistant\",\"message\":{\"id\":\"m1\",\"model\":\"claude-sonnet-4-6\",\"usage\":{\"input_tokens\":1000,\"cache_creation_input_tokens\":0,\"cache_read_input_tokens\":500,\"output_tokens\":100},\"content\":[]}}"' \
    'echo s1 > "$STUB/step1"; read -r < "$STUB/go1"' \
    'echo "{\"type\":\"assistant\",\"message\":{\"id\":\"m1\",\"model\":\"claude-sonnet-4-6\",\"usage\":{\"input_tokens\":1000,\"cache_creation_input_tokens\":0,\"cache_read_input_tokens\":500,\"output_tokens\":100},\"content\":[]}}"' \
    'echo s1b > "$STUB/step1b"; read -r < "$STUB/go1b"' \
    'echo "{\"type\":\"assistant\",\"message\":{\"id\":\"m2\",\"model\":\"claude-sonnet-4-6\",\"usage\":{\"input_tokens\":2000,\"cache_creation_input_tokens\":0,\"cache_read_input_tokens\":1000,\"output_tokens\":300},\"content\":[]}}"' \
    'echo s2 > "$STUB/step2"; read -r < "$STUB/go2"' \
    'echo "{\"type\":\"result\",\"is_error\":false,\"subtype\":\"success\",\"result\":\"ok\",\"num_turns\":2,\"usage\":{\"input_tokens\":3000,\"cache_creation_input_tokens\":0,\"cache_read_input_tokens\":1500,\"output_tokens\":400},\"modelUsage\":{\"claude-sonnet-4-6\":{\"inputTokens\":3000,\"cacheCreationInputTokens\":0,\"cacheReadInputTokens\":1500,\"outputTokens\":400}}}"' \
    > "$STUB/claude" && chmod +x "$STUB/claude" # stub: emits incremental assistant usage across FIFO barriers, supports stop and judge modes
  fx_in '
    mkdir -p "$TESTACTS"
    RID=aaaaaaaaaaaa
    jq -cn --arg id "$RID" "{id:\$id,action:\"concurrency-audit\",state:\"running\",cli:\"claude\",model:\"claude-sonnet-4-6\",effort:\"medium\",start:\"2027-01-02T05:00:00Z\",pid:$$}" > "$TESTACTS/$RID.json"
    # Before any usage, progress returns waiting with usd=null (never 0).
    c0=$(PYTHONPATH="$CODE" python3 -S -c "import json,sys; from pylib.snapshot import auditpage; r=auditpage.progress(sys.argv[1],sys.argv[2],{\"audit\":\"concurrency\",\"id\":sys.argv[3]}); print(json.dumps(r[\"run\"][\"cost\"]))" "$ST" "$TESTACTS" "$RID")
    jq -e ".usd == null and .state == \"waiting\" and .freshness == \"waiting\"" <<<"$c0" >/dev/null || { echo "c0=$c0" >&2; exit 9; }

    ( how=concurrency-audit stopped="" TARUN_ID=$RID TAATTEMPT=w1.m0 TAACTION=concurrency-audit \
        tasess claude claude-sonnet-4-6 medium "" "$R" "q" "$TESTACTS/$RID.txt" "$TESTACTS/$RID.ev" "$TESTACTS/$RID.err" 30 ) &
    tp=$!
    exec 6<>"$STUB/step1" 7<>"$STUB/step2" 9<>"$STUB/step1b"
    read -r -t 10 -u 6 _ || { kill -KILL "$tp" 2>/dev/null; exit 10; }
    # Immediate progress read picks up step 1 usage (E3).
    for i in $(seq 1 40); do
      c1=$(PYTHONPATH="$CODE" python3 -S -c "import json,sys; from pylib.snapshot import auditpage; r=auditpage.progress(sys.argv[1],sys.argv[2],{\"audit\":\"concurrency\",\"id\":sys.argv[3]}); print(json.dumps(r[\"run\"][\"cost\"]))" "$ST" "$TESTACTS" "$RID")
      if jq -e ".usd != null and .usd > 0 and .state == \"estimated\"" <<<"$c1" >/dev/null 2>&1; then break; fi
      sleep 0.05
    done
    jq -e ".usd > 0 and .state == \"estimated\" and .freshness == \"live\" and .attempts == 1 and .completed == 0" <<<"$c1" >/dev/null || { echo "live1=$c1" >&2; echo x > "$STUB/go1"; echo x > "$STUB/go1b"; echo x > "$STUB/go2"; wait "$tp"; exit 11; }
    [ ! -s "$ST/testactions-spend.jsonl" ] || { echo "interim ledger line written" >&2; echo x > "$STUB/go1"; echo x > "$STUB/go1b"; echo x > "$STUB/go2"; wait "$tp"; exit 12; }
    u1=$(jq -r .usd <<<"$c1")
    echo x > "$STUB/go1"
    # Repeated sample with the same message ID m1 through tasess must not double count (F5 / D2).
    read -r -t 10 -u 9 _ || { kill -KILL "$tp" 2>/dev/null; exit 13; }
    # Wait for tee to write the duplicate m1 line and for tasess poll tick to persist it before checking progress and disk reads (E5).
    dup_saved=0
    lb2=0
    for i in $(seq 1 80); do
      tfs=("$TESTACTS/$RID.ev.try."*)
      tf=${tfs[0]:-}
      if [ -f "$tf" ] && [ "$(grep -c "\"id\":\"m1\"" "$tf" 2>/dev/null || echo 0)" -ge 2 ]; then
        lb2=$(wc -c < "$tf" | tr -d " ")
        if [ -s "$TESTACTS/$RID.usage" ] && jq -e --argjson lb2 "$lb2" ".active.liveSource.evSize >= \$lb2" "$TESTACTS/$RID.usage" >/dev/null 2>&1; then
          dup_saved=1; break
        fi
      fi
      sleep 0.05
    done
    if [ "$dup_saved" != 1 ]; then
      echo "tasess did not persist repeated m1 sample (lb2=$lb2): $(cat "$TESTACTS/$RID.usage" 2>/dev/null)" >&2
      echo x > "$STUB/go1b"; echo x > "$STUB/go2"; wait "$tp"; exit 13
    fi
    c1b=$(PYTHONPATH="$CODE" python3 -S -c "import json,sys; from pylib.snapshot import auditpage; r=auditpage.progress(sys.argv[1],sys.argv[2],{\"audit\":\"concurrency\",\"id\":sys.argv[3]}); print(json.dumps(r[\"run\"][\"cost\"]))" "$ST" "$TESTACTS" "$RID")
    jq -e --argjson u1 "$u1" --argjson lb2 "$lb2" ".liveBytes >= \$lb2 and .usd == \$u1 and .attempts == 1 and .completed == 0" <<<"$c1b" >/dev/null || { echo "dup live1b=$c1b u1=$u1 lb2=$lb2" >&2; echo x > "$STUB/go1b"; echo x > "$STUB/go2"; wait "$tp"; exit 13; }
    c1b_disk=$(PYTHONPATH="$CODE" python3 -S -c "import json,sys; from pylib.snapshot import auditcost; print(json.dumps(auditcost.read_cost(sys.argv[1],sys.argv[2],{\"state\":\"running\",\"model\":\"claude-sonnet-4-6\"})))" "$TESTACTS" "$RID")
    jq -e --argjson u1 "$u1" --argjson lb2 "$lb2" ".liveBytes >= \$lb2 and .usd == \$u1 and .attempts == 1 and .completed == 0" <<<"$c1b_disk" >/dev/null || { echo "dup disk=$c1b_disk u1=$u1 lb2=$lb2" >&2; echo x > "$STUB/go1b"; echo x > "$STUB/go2"; wait "$tp"; exit 13; }
    echo x > "$STUB/go1b"
    read -r -t 10 -u 7 _ || { kill -KILL "$tp" 2>/dev/null; exit 13; }
    # Immediate progress read picks up step 2 usage before writer next 2s tick (E3).
    c2=$(PYTHONPATH="$CODE" python3 -S -c "import json,sys; from pylib.snapshot import auditpage; r=auditpage.progress(sys.argv[1],sys.argv[2],{\"audit\":\"concurrency\",\"id\":sys.argv[3]}); print(json.dumps(r[\"run\"][\"cost\"]))" "$ST" "$TESTACTS" "$RID")
    jq -e --argjson u1 "$u1" ".usd != null and .usd > \$u1 and .attempts == 1 and .completed == 0" <<<"$c2" >/dev/null || { echo "live2=$c2 u1=$u1" >&2; echo x > "$STUB/go2"; wait "$tp"; exit 14; }
    [ ! -s "$ST/testactions-spend.jsonl" ] || { echo "interim ledger line written on step2" >&2; echo x > "$STUB/go2"; wait "$tp"; exit 15; }
    echo x > "$STUB/go2"
    wait "$tp" || exit 16
    cf=$(PYTHONPATH="$CODE" python3 -S -c "import json,sys; from pylib.snapshot import auditcost; r=auditcost.read_cost(sys.argv[1],sys.argv[2],{\"state\":\"done\",\"model\":\"claude-sonnet-4-6\"}); print(json.dumps(r))" "$TESTACTS" "$RID")
    jq -e ".usd > 0 and .state == \"exact\" and .freshness == \"final\" and .complete == true and .attempts == 1 and .completed == 1" <<<"$cf" >/dev/null || { echo "final=$cf" >&2; exit 17; }
    [ "$(wc -l < "$ST/testactions-spend.jsonl")" -eq 1 ] || { echo "expected 1 ledger line" >&2; exit 18; }
    jq -se --argjson u "$(jq -r .usd <<<"$cf")" "length == 1 and ((.[0].usd - \$u) | fabs) < 0.001" "$ST/testactions-spend.jsonl" >/dev/null || { echo "ledger mismatch: cf=$cf" >&2; exit 19; }

    # E1: Stop under set -u while wait -n -p is waiting must kill the model process and preserve live usage.
    SID=bbbbbbbbbbbb
    ( set -u; trap "stopped=1" TERM; MODE=stop how=pattern-scan stopped="" TARUN_ID=$SID TAATTEMPT=window.1 TAACTION=pattern-scan \
        tasess claude claude-opus-4-6 medium "" "$R" q "$TESTACTS/$SID.txt" "$TESTACTS/$SID.ev" "$TESTACTS/$SID.err" 30 ) 2>"$TESTACTS/$SID.traperr" &
    stp=$!
    exec 8<>"$STUB/sready"
    read -r -t 10 -u 8 _ || { kill -KILL "$stp" 2>/dev/null; exit 20; }
    for i in $(seq 1 40); do
      [ -s "$TESTACTS/$SID.usage" ] && jq -e ".attempts[\"window.1.t1\"].hasUsage == true" "$TESTACTS/$SID.usage" >/dev/null 2>&1 && break
      sleep 0.05
    done
    kill -TERM "$stp"
    wait "$stp" || true
    ! grep -q "unbound variable" "$TESTACTS/$SID.traperr" || { echo "E1 unbound var: $(cat "$TESTACTS/$SID.traperr")" >&2; exit 21; }
    mpid=$(cat "$STUB/stop.pid" 2>/dev/null || true)
    [ -z "$mpid" ] || ! kill -0 "$mpid" 2>/dev/null || { kill -KILL "$mpid" 2>/dev/null; echo "E1 model process still running: $mpid" >&2; exit 22; }
    cs=$(PYTHONPATH="$CODE" python3 -S -c "import json,sys; from pylib.snapshot import auditcost; print(json.dumps(auditcost.read_cost(sys.argv[1],sys.argv[2],{\"state\":\"stopped\",\"model\":\"claude-opus-4-6\"})))" "$TESTACTS" "$SID")
    jq -e ".usd > 0 and .attempts == 1 and .completed == 1 and .state == \"estimated\" and .estimated == true and .complete == false" <<<"$cs" >/dev/null || { echo "E1/E14 stop cost=$cs" >&2; exit 23; }

    # E7: Non-audit test action (judge) via tarun must not write a .usage file.
    JID=cccccccccccc
    JWT="$TESTACTS/judge-wt"
    mkdir -p "$JWT"
    jrec=$(jq -cn --arg id "$JID" "{id:\$id,action:\"judge\",state:\"running\",cli:\"claude\",model:\"claude-sonnet-4-6\",effort:\"medium\",start:\"2027-01-02T05:00:00Z\"}")
    MODE=judge tarun "$jrec" "$JWT" "q" || true
    [ -s "$TESTACTS/$JID.events" ] || { echo "E7 judge did not run: $(cat "$TESTACTS/$JID.err" 2>/dev/null)" >&2; exit 24; }
    [ ! -e "$TESTACTS/$JID.usage" ] || { echo "E7 judge wrote usage file" >&2; exit 25; }

    # E2: actrecords() ignores .usage files.
    PYTHONPATH="$CODE" python3 -S -c "import sys; from pylib.snapshot import acts; r=acts.actrecords(sys.argv[1]); bad=[x for x in r.valid+r.scans if \"attempts\" in x]; assert not bad, bad" "$TESTACTS" || exit 26
  '
  [ "$RC" = 0 ] || fail "live audit cost failed (rc $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#4963 E2, E10): overlapping concurrent runs must stay isolated, and real production callers
# (ca_waves with fallback, ca_skeptic, and targeted retry) must pass run/attempt identity without double charging.
t_auditcostreconcile() {
  local pids pid1 pid2
  tcsetup
  loop control tests claude claude-sonnet-4-6 medium >/dev/null || fail "Tests seat"
  mapfile -t pids < <(ac_seed_ssot)
  pid1=${pids[0]} pid2=${pids[1]}
  [ -n "$pid1" ] && [ -n "$pid2" ] || fail "expected 2 seeded pairIds"
  mkfifo "$STUB/ov1_r" "$STUB/ov2_r" "$STUB/ov_go" || fail "FIFOs"
  printf 'STUB_DIR=%q PID1=%q PID2=%q\n' "$STUB" "$pid1" "$pid2" > "$STUB/claude.env" || fail "claude stub env"
  # stub: supports overlapping FIFO runs, rate-limit fallback trigger, findings, and skeptic verdicts
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
. "$(dirname "$0")/claude.env"
p=$(cat)
if [ "${MODE:-}" = ov1 ]; then
  echo '{"type":"assistant","message":{"id":"o1","model":"claude-sonnet-4-6","usage":{"input_tokens":400,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":40},"content":[]}}'
  echo 1 > "$STUB_DIR/ov1_r"; read -r < "$STUB_DIR/ov_go"
  echo '{"type":"result","is_error":false,"subtype":"success","result":"ok","num_turns":1,"usage":{"input_tokens":400,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":40},"modelUsage":{"claude-sonnet-4-6":{"inputTokens":400,"cacheCreationInputTokens":0,"cacheReadInputTokens":0,"outputTokens":40}}}'
  exit 0
fi
if [ "${MODE:-}" = ov2 ]; then
  echo '{"type":"assistant","message":{"id":"o2","model":"claude-opus-4-6","usage":{"input_tokens":900,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":90},"content":[]}}'
  echo 2 > "$STUB_DIR/ov2_r"; read -r < "$STUB_DIR/ov_go"
  echo '{"type":"result","is_error":false,"subtype":"success","result":"ok","num_turns":1,"usage":{"input_tokens":900,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":90},"modelUsage":{"claude-opus-4-6":{"inputTokens":900,"cacheCreationInputTokens":0,"cacheReadInputTokens":0,"outputTokens":90}}}'
  exit 0
fi
if [[ "$p" == *"Skeptic"* ]]; then
  sv=$(printf 'CONFIRM: %s | Verified mismatch.\n' "$PID1")
  jq -cn --arg t "$sv" '{type:"assistant",message:{id:"sk1",model:"claude-opus-4-6",content:[{type:"text",text:$t}]}}'
  echo '{"type":"result","is_error":false,"subtype":"success","result":"end","num_turns":1,"usage":{"input_tokens":600,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":60},"modelUsage":{"claude-opus-4-6":{"inputTokens":600,"cacheCreationInputTokens":0,"cacheReadInputTokens":0,"outputTokens":60}}}'
  exit 0
fi
# First model call (sonnet) hits rate limit so ca_waves switches to fallback (opus).
if [[ "$*" == *"claude-sonnet-4-6"* ]]; then
  echo '{"type":"result","is_error":true,"subtype":"error","result":"API Error: 429 rate_limit_exceeded","num_turns":1,"usage":{"input_tokens":200,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":10},"modelUsage":{"claude-sonnet-4-6":{"inputTokens":200,"cacheCreationInputTokens":0,"cacheReadInputTokens":0,"outputTokens":10}}}'
  exit 1
fi
ans=$(printf 'FINDING: %s\nKIND: Fact\nCONDITION: Diverged\nFIX: CONSOLIDATE\nSUMMARY: CONST_ONE differs\nCANONICAL: src/a.py:1-1 | CONST_ONE\nCANONICAL QUOTE:\nCONST_ONE = 10\nEND QUOTE\nCOPY: src/b.py:1-1 | CONST_ONE\nCOPY QUOTE:\nCONST_ONE = 11\nEND QUOTE\nEND FINDING\n\nSKIP: %s | intentional\n\nCARD: Align CONST_ONE\nFOR: %s\n## Cause\nDiverges.\n\n## Design\nReuse a.py.\n\n## Done when\n- Matches.\nEND CARD\n' "$PID1" "$PID2" "$PID1")
jq -cn --arg t "$ans" '{type:"assistant",message:{id:"j1",model:"claude-opus-4-6",content:[{type:"text",text:$t}]}}'
echo '{"type":"result","is_error":false,"subtype":"success","result":"end","num_turns":1,"usage":{"input_tokens":1000,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":100},"modelUsage":{"claude-opus-4-6":{"inputTokens":1000,"cacheCreationInputTokens":0,"cacheReadInputTokens":0,"outputTokens":100}}}'
EOF
  chmod +x "$STUB/claude"
  fx_in "
    mkdir -p \"\$TESTACTS\"
    # 1. Two genuinely overlapping runs simultaneously in-flight.
    O1=111111111111 O2=222222222222
    ( MODE=ov1 how=concurrency-audit stopped='' TARUN_ID=\$O1 TAATTEMPT=w1.m0 TAACTION=concurrency-audit \
        tasess claude claude-sonnet-4-6 medium '' \"\$R\" q \"\$TESTACTS/\$O1.txt\" \"\$TESTACTS/\$O1.ev\" \"\$TESTACTS/\$O1.err\" 30 ) & p1=\$!
    ( MODE=ov2 how=pattern-scan stopped='' TARUN_ID=\$O2 TAATTEMPT=window.1 TAACTION=pattern-scan \
        tasess claude claude-opus-4-6 medium '' \"\$R\" q \"\$TESTACTS/\$O2.txt\" \"\$TESTACTS/\$O2.ev\" \"\$TESTACTS/\$O2.err\" 30 ) & p2=\$!
    exec 6<>\"\$STUB/ov1_r\" 7<>\"\$STUB/ov2_r\"
    read -r -t 10 -u 6 _ && read -r -t 10 -u 7 _ || { kill -KILL \"\$p1\" \"\$p2\" 2>/dev/null; exit 10; }
    ov_ready=0
    for i in \$(seq 1 40); do
      if [ -s \"\$TESTACTS/\$O1.usage\" ] && [ -s \"\$TESTACTS/\$O2.usage\" ] &&
         jq -e '.attempts[\"w1.m0.t1\"].hasUsage == true' \"\$TESTACTS/\$O1.usage\" >/dev/null 2>&1 &&
         jq -e '.attempts[\"window.1.t1\"].hasUsage == true' \"\$TESTACTS/\$O2.usage\" >/dev/null 2>&1; then
        ov_ready=1; break
      fi
      sleep 0.05
    done
    if [ \"\$ov_ready\" != 1 ]; then
      echo \"ov in-flight usage not ready: o1=\$(cat \"\$TESTACTS/\$O1.usage\" 2>/dev/null) o2=\$(cat \"\$TESTACTS/\$O2.usage\" 2>/dev/null)\" >&2
      printf 'x\nx\n' > \"\$STUB/ov_go\"
      wait \"\$p1\" \"\$p2\" 2>/dev/null || true
      exit 11
    fi
    printf 'x\nx\n' > \"\$STUB/ov_go\"
    wait \"\$p1\" \"\$p2\" || exit 11
    co1=\$(PYTHONPATH=\"\$CODE\" python3 -S -c 'import json,sys; from pylib.snapshot import auditcost; print(json.dumps(auditcost.read_cost(sys.argv[1],sys.argv[2],{\"state\":\"done\"})))' \"\$TESTACTS\" \"\$O1\")
    co2=\$(PYTHONPATH=\"\$CODE\" python3 -S -c 'import json,sys; from pylib.snapshot import auditcost; print(json.dumps(auditcost.read_cost(sys.argv[1],sys.argv[2],{\"state\":\"done\"})))' \"\$TESTACTS\" \"\$O2\")
    jq -e --argjson o1 \"\$(jq -r .usd <<<\"\$co1\")\" '.attempts == 1 and .completed == 1 and .model == \"claude-opus-4-6\" and .usd > \$o1' <<<\"\$co2\" >/dev/null || { echo \"ov co1=\$co1 co2=\$co2\" >&2; exit 12; }
    jq -e '.attempts == 1 and .completed == 1 and .model == \"claude-sonnet-4-6\" and .usd > 0' <<<\"\$co1\" >/dev/null || { echo \"ov co1=\$co1\" >&2; exit 13; }

    # 2. Real production ca_waves() with fallback chain + ca_skeptic() under parent run R3.
    . \"\$CODE/lib/codeaudit.sh\" && ca_spec ssot-audit || exit 1
    R3=333333333333
    SHA=\$(git -C \"\$R\" rev-parse HEAD)
    BDIR=\"\$TESTACTS/\$CA_SUB/\$R3.batches\"
    EXFILE=\"\$TESTACTS/\$CA_SUB/\$R3.exclude\"
    facts=\"\$TESTACTS/\$CA_SUB/\$R3.facts\"
    mkdir -p \"\$BDIR\"
    echo '[]' > \"\$EXFILE\"
    echo '{}' > \"\$EXFILE.fp\"
    python3 \"\$SRC/tools/ssotaudit.py\" --repo \"\$R\" --sha \"\$SHA\" --project \"\$(basename \"\$R\")\" --out \"\$facts\" --exclude-file \"\$EXFILE\" --exclude-fingerprints \"\$EXFILE.fp\" --batches-dir \"\$BDIR\" >/dev/null || exit 13
    bf3=\$(jq -r '.batchFiles[0]' \"\$facts\")
    cov=\$(jq -c '.coverage + {submittedPairs: 0}' \"\$facts\")
    rec=\$(jq -cn --arg id \"\$R3\" --arg sha \"\$SHA\" --arg p \"\$REPO\" '
      {id:\$id,action:\"ssot-audit\",state:\"running\",project:\$p,commit:\$sha,area:null,
       cli:\"claude\",model:\"claude-sonnet-4-6\",effort:\"medium\",
       fallbacks:[{cli:\"claude\",model:\"claude-opus-4-6\",effort:\"medium\"}],
       skeptic:{cli:\"claude\",model:\"claude-opus-4-6\",effort:\"medium\"},
       start:\"2027-01-02T05:00:00Z\"}')
    taput \"\$TESTACTS/\$R3.json\" \"\$rec\"
    WT3=\"\$TESTACTS/\$R3.wt\"
    git -C \"\$R\" worktree add -q --detach \"\$WT3\" \"\$SHA\" || exit 13
    ca_scope=scope3 ca_deadline=\$((EPOCHSECONDS + 60)) ca_checkpoint='{\"findings\":[],\"cards\":[],\"skipped\":[],\"unjudged\":[]}' retry_ids=null stopped='' exfile=\"\$EXFILE\" attempts='[]'
    ca_waves \"\$rec\" \"\$WT3\" \"\$cov\" \"\$BDIR\" \"\$bf3\" || exit 14
    jq -e --arg p '$pid1' '.findings[] | select(.pairId == \$p and .corroboration.mode == \"skeptic\" and .corroboration.verdict == \"confirmed\" and .corroboration.by == \"claude:claude-opus-4-6:medium\" and .corroboration.note == \"Verified mismatch.\")' \"\$TESTACTS/\$CA_SUB/findings.json\" >/dev/null || { echo \"R3 skeptic verdict not parsed into findings.json: \$(cat \"\$TESTACTS/\$CA_SUB/findings.json\" 2>/dev/null) skeptic.txt=\$(cat \"\$BDIR/skeptic.txt\" 2>/dev/null)\" >&2; exit 15; }
    jq -e '.attempts | keys | (any(startswith(\"w1.m0.\")) and any(startswith(\"w1.fb1.\")) and any(startswith(\"skeptic.\")))' \"\$TESTACTS/\$R3.usage\" >/dev/null || { echo \"R3 usage=\$(cat \"\$TESTACTS/\$R3.usage\")\" >&2; exit 15; }
    c3=\$(PYTHONPATH=\"\$CODE\" python3 -S -c 'import json,sys; from pylib.snapshot import auditcost; print(json.dumps(auditcost.read_cost(sys.argv[1],sys.argv[2],{\"state\":\"done\"})))' \"\$TESTACTS\" \"\$R3\")
    jq -e '.attempts == 3 and .completed == 3 and .model == \"claude-opus-4-6\" and .usd > 0' <<<\"\$c3\" >/dev/null || { echo \"c3=\$c3\" >&2; exit 16; }

    # 3. Real production targeted retry under its own run ID R4 stays separate from R3.
    R4=444444444444
    BDIR4=\"\$TESTACTS/\$CA_SUB/\$R4.batches\"
    EXFILE4=\"\$TESTACTS/\$CA_SUB/\$R4.exclude\"
    facts=\"\$TESTACTS/\$CA_SUB/\$R4.facts\"
    mkdir -p \"\$BDIR4\"
    echo '[]' > \"\$EXFILE4\"
    echo '{}' > \"\$EXFILE4.fp\"
    cp \"\$BDIR/\$bf3\" \"\$BDIR4/\$bf3\"
    cp \"\$TESTACTS/\$CA_SUB/\$R3.facts\" \"\$facts\"
    rrec=\$(jq -cn --arg id \"\$R4\" --arg sha \"\$SHA\" --arg p \"\$REPO\" --arg pid1 '$pid1' '
      {id:\$id,action:\"ssot-audit\",state:\"running\",project:\$p,commit:\$sha,area:null,
       cli:\"claude\",model:\"claude-sonnet-4-6\",effort:\"medium\",
       retry:{cli:\"claude\",model:\"claude-opus-4-6\",effort:\"medium\",pairIds:[\$pid1]},
       start:\"2027-01-02T05:01:00Z\"}')
    taput \"\$TESTACTS/\$R4.json\" \"\$rrec\"
    WT4=\"\$TESTACTS/\$R4.wt\"
    git -C \"\$R\" worktree add -q --detach \"\$WT4\" \"\$SHA\" || exit 16
    ca_scope=scope4 ca_deadline=\$((EPOCHSECONDS + 60)) ca_checkpoint='{\"findings\":[],\"cards\":[],\"skipped\":[],\"unjudged\":[]}' retry_ids='[\"$pid1\"]' stopped='' exfile=\"\$EXFILE4\" attempts='[]'
    ca_waves \"\$rrec\" \"\$WT4\" \"\$cov\" \"\$BDIR4\" \"\$bf3\" || exit 17
    c4=\$(PYTHONPATH=\"\$CODE\" python3 -S -c 'import json,sys; from pylib.snapshot import auditcost; print(json.dumps(auditcost.read_cost(sys.argv[1],sys.argv[2],{\"state\":\"done\"})))' \"\$TESTACTS\" \"\$R4\")
    jq -e '.attempts == 1 and .completed == 1 and .model == \"claude-opus-4-6\" and .usd > 0' <<<\"\$c4\" >/dev/null || { echo \"c4=\$c4\" >&2; exit 18; }
    # Parent R3 remains untouched at 3 attempts; ledger has 2 (ov) + 3 (R3) + 1 (R4) = 6 lines.
    [ \"\$(jq -r '.attempts | length' \"\$TESTACTS/\$R3.usage\")\" -eq 3 ] || exit 19
    [ \"\$(wc -l < \"\$ST/testactions-spend.jsonl\")\" -eq 6 ] || { echo \"ledger lines=\$(wc -l < \"\$ST/testactions-spend.jsonl\")\" >&2; exit 20; }
  "
  [ "$RC" = 0 ] || fail "audit cost reconcile failed (rc $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#4963 E4, E5): OpenCode timeout with an open step discards the finished step's cost when
# the model has no owner-set rate, and Antigravity inflight updates replace init.model with the requested model.
t_auditcostcli() {
  tcsetup
  loop control tests claude claude-sonnet-4-6 medium >/dev/null || fail "Tests seat"
  mkfifo "$STUB/agy_r" "$STUB/agy_go" || fail "FIFOs"
  # stub: OpenCode responds to --version/--help, emits one finished step with cost 0.05, then times out with an open step
  cat > "$STUB/opencode" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then echo "2.0.0"; exit 0; fi
if [ "${1:-}" = run ] && [ "${2:-}" = --help ]; then echo "Usage: opencode run --standalone --archived"; exit 0; fi
cat >/dev/null
echo '{"type":"step_start","timestamp":1,"sessionID":"s1","part":{}}'
echo '{"type":"step_finish","timestamp":2,"sessionID":"s1","part":{"tokens":{"input":100,"output":50,"reasoning":0,"cache":{"read":0,"write":0}},"cost":0.05}}'
echo '{"type":"step_start","timestamp":3,"sessionID":"s1","part":{}}'
exit 124
EOF
  chmod +x "$STUB/opencode"
  # stub: Antigravity emits init.model and step usage across a FIFO barrier
  cat > "$STUB/agy" <<EOF
#!/usr/bin/env bash
cat >/dev/null
echo '{"event":"init","init":{"model":"agy-actual-model"}}'
echo '{"event":"step_update","step_update":{"step_type":"model","state":"DONE","usage":{"input_tokens":1000,"output_tokens":100,"cache_read_tokens":200}}}'
echo r > "$STUB/agy_r"; read -r < "$STUB/agy_go"
echo '{"event":"result","result":{"status":"SUCCESS","num_turns":1,"usage":{"input_tokens":1000,"output_tokens":100,"cache_read_tokens":200}}}'
EOF
  chmod +x "$STUB/agy"
  # stub: Codex emits uncached or cached turn.completed usage for gpt-6.2-sol
  cat > "$STUB/codex" <<'EOF'
#!/usr/bin/env bash
cat >/dev/null
if [ "${MODE:-}" = cx_cached ]; then
  echo '{"type":"thread.started","thread_id":"22222222-3333-4444-5555-666666666666"}'
  echo '{"type":"turn.completed","usage":{"input_tokens":1000,"cached_input_tokens":900,"output_tokens":100}}'
  exit 0
fi
echo '{"type":"thread.started","thread_id":"11111111-2222-3333-4444-555555555555"}'
echo '{"type":"turn.completed","usage":{"input_tokens":1000,"cached_input_tokens":0,"output_tokens":100}}'
EOF
  chmod +x "$STUB/codex"
  # stub: Claude returns full usage with stop_reason max_tokens
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
cat >/dev/null
echo '{"type":"assistant","message":{"id":"mmt","model":"claude-sonnet-4-6","stop_reason":"max_tokens","usage":{"input_tokens":1000,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":4096},"content":[]}}'
echo '{"type":"result","is_error":false,"subtype":"success","stop_reason":"max_tokens","result":"cut","num_turns":1,"usage":{"input_tokens":1000,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":4096},"modelUsage":{"claude-sonnet-4-6":{"inputTokens":1000,"cacheCreationInputTokens":0,"cacheReadInputTokens":0,"outputTokens":4096}}}'
EOF
  chmod +x "$STUB/claude"
  fx_in '
    mkdir -p "$TESTACTS"
    # E4/E16: OpenCode timeout keeps cost 0.05 via opencoderead.jq liveCost=true while leaving default/ledger unmodified.
    OC=555555555555
    how=concurrency-audit stopped="" TARUN_ID=$OC TAATTEMPT=w1.m0 TAACTION=concurrency-audit \
      tasess opencode opencode:acme/model-1 medium "" "$R" q "$TESTACTS/$OC.txt" "$TESTACTS/$OC.ev" "$TESTACTS/$OC.err" 30 || true
    coc=$(PYTHONPATH="$CODE" python3 -S -c "import json,sys; from pylib.snapshot import auditcost; print(json.dumps(auditcost.read_cost(sys.argv[1],sys.argv[2],{\"state\":\"timed out\",\"model\":\"opencode:acme/model-1\"})))" "$TESTACTS" "$OC")
    jq -e ".usd == 0.05 and .state == \"estimated\" and .estimated == true and .complete == false" <<<"$coc" >/dev/null || { echo "E4 coc=$coc err=$(cat "$TESTACTS/$OC.err")" >&2; exit 10; }
    jq -e ".step.usage.cost == null" "$ST/testactions-spend.jsonl" >/dev/null || { echo "E4 ledger mutated: $(cat "$ST/testactions-spend.jsonl")" >&2; exit 11; }
    jq -cRn --arg m opencode:acme/model-1 --argjson s 1 "$OPENCODEREAD" "$TESTACTS/$OC.ev" | jq -e "has(\"usage\") and (.usage | has(\"cost\") | not) and (has(\"liveCostPartial\") | not)" >/dev/null || { echo "E16 default opencoderead.jq changed" >&2; exit 11; }
    jq -cRn --arg m opencode:acme/model-1 --argjson s 1 --argjson liveCost true "$OPENCODEREAD" "$TESTACTS/$OC.ev" | jq -e ".usage.cost == 0.05 and .liveCostPartial == true" >/dev/null || { echo "E16 liveCost opencoderead.jq failed" >&2; exit 11; }

    # E5: Antigravity inflight snapshot keeps init.model (agy-actual-model) instead of requested model.
    AG=666666666666
    jq -cn --arg id "$AG" "{id:\$id,action:\"concurrency-audit\",state:\"running\",cli:\"antigravity\",model:\"requested-agy-model\",effort:\"medium\",start:\"2027-01-02T05:00:00Z\",pid:$$}" > "$TESTACTS/$AG.json"
    ( how=concurrency-audit stopped="" TARUN_ID=$AG TAATTEMPT=w1.m0 TAACTION=concurrency-audit \
        tasess antigravity requested-agy-model medium "" "$R" q "$TESTACTS/$AG.txt" "$TESTACTS/$AG.ev" "$TESTACTS/$AG.err" 30 ) &
    ap=$!
    exec 6<>"$STUB/agy_r"
    read -r -t 10 -u 6 _ || { kill -KILL "$ap" 2>/dev/null; echo "E5 agy err=$(cat "$TESTACTS/$AG.err")" >&2; exit 12; }
    for i in $(seq 1 40); do
      cag=$(PYTHONPATH="$CODE" python3 -S -c "import json,sys; from pylib.snapshot import auditpage; r=auditpage.progress(sys.argv[1],sys.argv[2],{\"audit\":\"concurrency\",\"id\":sys.argv[3]}); print(json.dumps(r[\"run\"][\"cost\"]))" "$ST" "$TESTACTS" "$AG")
      if jq -e ".model == \"agy-actual-model\"" <<<"$cag" >/dev/null 2>&1; then break; fi
      sleep 0.05
    done
    echo x > "$STUB/agy_go"
    wait "$ap" || exit 13
    jq -e ".model == \"agy-actual-model\"" <<<"$cag" >/dev/null || { echo "E5 cag=$cag err=$(cat "$TESTACTS/$AG.err")" >&2; exit 14; }

    # F6: Codex through tasess/taspend uses gpt-6.2-sol cache rates and writes matching ledger rows.
    CXF=777777777777 CXC=888888888888
    MODE=cx_full how=concurrency-audit stopped="" TARUN_ID=$CXF TAATTEMPT=w1.m0 TAACTION=concurrency-audit \
      tasess codex gpt-6.2-sol medium "" "$R" q "$TESTACTS/$CXF.txt" "$TESTACTS/$CXF.ev" "$TESTACTS/$CXF.err" 30 || exit 15
    MODE=cx_cached how=concurrency-audit stopped="" TARUN_ID=$CXC TAATTEMPT=w1.m0 TAACTION=concurrency-audit \
      tasess codex gpt-6.2-sol medium "" "$R" q "$TESTACTS/$CXC.txt" "$TESTACTS/$CXC.ev" "$TESTACTS/$CXC.err" 30 || exit 16
    ccf=$(PYTHONPATH="$CODE" python3 -S -c "import json,sys; from pylib.snapshot import auditcost; print(json.dumps(auditcost.read_cost(sys.argv[1],sys.argv[2],{\"state\":\"done\",\"model\":\"gpt-6.2-sol\"})))" "$TESTACTS" "$CXF")
    ccc=$(PYTHONPATH="$CODE" python3 -S -c "import json,sys; from pylib.snapshot import auditcost; print(json.dumps(auditcost.read_cost(sys.argv[1],sys.argv[2],{\"state\":\"done\",\"model\":\"gpt-6.2-sol\"})))" "$TESTACTS" "$CXC")
    jq -e ".usd == 0.003 and .state == \"exact\" and .complete == true" <<<"$ccf" >/dev/null || { echo "F6 full=$ccf err=$(cat "$TESTACTS/$CXF.err")" >&2; exit 17; }
    jq -e ".usd == 0.00129 and .state == \"exact\" and .complete == true" <<<"$ccc" >/dev/null || { echo "F6 cached=$ccc err=$(cat "$TESTACTS/$CXC.err")" >&2; exit 18; }
    jq -se "[.[] | select(.step.cli == \"codex\") | .usd] == [0.003, 0.0013]" "$ST/testactions-spend.jsonl" >/dev/null || { echo "F6 ledger=$(cat "$ST/testactions-spend.jsonl")" >&2; exit 19; }

    # F1: Claude result with full usage and stop_reason max_tokens through tasess/taspend is exact and complete.
    CMT=999999999999
    how=concurrency-audit stopped="" TARUN_ID=$CMT TAATTEMPT=w1.m0 TAACTION=concurrency-audit \
      tasess claude claude-sonnet-4-6 medium "" "$R" q "$TESTACTS/$CMT.txt" "$TESTACTS/$CMT.ev" "$TESTACTS/$CMT.err" 30 || exit 20
    cmt=$(PYTHONPATH="$CODE" python3 -S -c "import json,sys; from pylib.snapshot import auditcost; print(json.dumps(auditcost.read_cost(sys.argv[1],sys.argv[2],{\"state\":\"done\",\"model\":\"claude-sonnet-4-6\"})))" "$TESTACTS" "$CMT")
    jq -e ".usd > 0 and .state == \"exact\" and .estimated == false and .complete == true" <<<"$cmt" >/dev/null || { echo "F1 cmt=$cmt err=$(cat "$TESTACTS/$CMT.err")" >&2; exit 21; }
  '
  [ "$RC" = 0 ] || fail "audit cost cli failed (rc $RC): $(cat "$T/$CASE/run.out")"
}

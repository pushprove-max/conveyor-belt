#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases for #4966: per-attempt judge timeouts in serial ca_waves(), ca_split_rescue(),
# ca_skeptic_waves(), and Commit Patterns psreview(); hung-worker termination with completed work preserved;
# Stop halting dispatch; compatible resume skipping credited IDs; and changed head refusing old credit.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ssot.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh"

cadl_seed_contracts() { # <count>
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

cadl_prepare_run() { # <run id> <max groups> <skeptic json>
  local rid=$1 mg=$2 sk=$3 sha facts bdir exfile
  sha=$(git -C "$R" rev-parse HEAD)
  facts=$ST/testactions/ssot/$rid.facts
  bdir=$ST/testactions/ssot/$rid.batches
  exfile=$ST/testactions/ssot/$rid.exclude
  mkdir -p "$bdir"
  echo '[]' > "$exfile"
  echo '{}' > "$exfile.fp"
  python3 "$SRC/tools/ssotaudit.py" --repo "$R" --sha "$sha" --project "$(basename "$R")" \
    --max-groups "$mg" --out "$facts" --exclude-file "$exfile" --exclude-fingerprints "$exfile.fp" \
    --batches-dir "$bdir" >/dev/null || fail "scan $rid"
  jq -cn --arg id "$rid" --arg sha "$sha" --arg p "$(basename "$R")" --argjson sk "$sk" '
    {id:$id,action:"ssot-audit",state:"running",project:$p,commit:$sha,area:null,
     cli:"claude",model:"m",effort:"low",fallbacks:[],skeptic:$sk,
     start:"2027-01-02T01:56:59Z"}' > "$ST/testactions/$rid.json"
  git -C "$R" worktree add -q --detach "$ST/testactions/$rid.wt" "$sha" || fail "worktree $rid"
}

# Bug it catches (#4966): ca_waves(), ca_split_rescue() and ca_skeptic_waves() deducted prior waves' elapsed
# time from a single shared ca_deadline and marked completed runs timed out when aggregate time reached TESTACTION_TIMEOUT.
t_auditperattempt() {
  tasetup; seedclis
  local map_pids=() pid1 pid2 pid3 pid4 log=$T/$CASE/limits.log
  mapfile -t map_pids < <(cadl_seed_contracts 4)
  pid1=${map_pids[0]} pid2=${map_pids[1]} pid3=${map_pids[2]} pid4=${map_pids[3]}
  cadl_prepare_run "111111111111" 2 '{"cli":"claude","model":"sk","effort":"low"}'
  : > "$log"
  # 1. Fake EPOCHSECONDS clock advancing 400s per attempt (>900s aggregate) across waves, split rescue, and Skeptic wave.
  fx_in '
    . "'"$SRC"'/lib/codeaudit.sh" && ca_spec ssot-audit || exit 1
    unset EPOCHSECONDS; EPOCHSECONDS=1798890000; start_epoch=$EPOCHSECONDS
    TESTACTION_TIMEOUT=900
    R1=111111111111
    facts="$TESTACTS/ssot/$R1.facts" bdir="$TESTACTS/ssot/$R1.batches" exfile="$TESTACTS/ssot/$R1.exclude"
    rec=$(cat "$TESTACTS/$R1.json")
    cov=$(jq -c "{scannedFiles,skipped,candidateGroupsTotal,handledGroups:(.handledGroups//0),includedGroups,truncated,truncationReason,expectedPairs,batchCount,submittedPairs:0}" "$facts")
    mapfile -t bfs < <(jq -r ".batchFiles[]" "$facts")
    ca_scope=scope1 ca_digest=dig1 ca_checkpoint="{\"findings\":[],\"cards\":[],\"skipped\":[],\"unjudged\":[]}" retry_ids=null stopped="" attempts="[]"
    tasess() {
      local lim=${10} also=${11:-} p=$6
      EPOCHSECONDS=$((EPOCHSECONDS + 400))
      printf "%s|%s|%s\n" "${TAATTEMPT:-}" "$lim" "$((EPOCHSECONDS - start_epoch))" >> "'"$log"'"
      [ "$lim" = 900 ] || { rc=1; return 1; }
      ca_launch_ok || { rc=1; return 1; }
      [ -z "${ca_submitting:-}" ] || ca_submit || { state=failed; rc=1; return 1; }
      case "${TAATTEMPT:-}" in
        w1.m0)
          printf "DECLINED: %s | refuse first\nDECLINED: %s | refuse second\n" "'"$pid1"'" "'"$pid2"'" > "$also"
          ;;
        w1.split*)
          jq -r ".candidates[].pairIds[] | \"SKIP: \(.) | split ok\"" <(awk "/^The candidate dossier:/ {getline; print; exit}" <<<"$p") > "$also"
          ;;
        w2.m0)
          cat > "$also" <<EOF
FINDING: '"$pid3"'
KIND: Fact
CONDITION: Diverged
FIX: CONSOLIDATE
SUMMARY: CONTRACT_ITEM_3 differs
CANONICAL: src/a.py:3-3 | CONTRACT_ITEM_3
CANONICAL QUOTE:
CONTRACT_ITEM_3 = 30
END QUOTE
COPY: src/b.py:3-3 | CONTRACT_ITEM_3
COPY QUOTE:
CONTRACT_ITEM_3 = 31
END QUOTE
END FINDING

CARD: Align CONTRACT_ITEM_3
FOR: '"$pid3"'
## Cause
Differs.

## Design
Reuse src/a.py.

## Done when
- Matches.
END CARD

SKIP: '"$pid4"' | intentional
EOF
          ;;
        skeptic.*)
          printf "CONFIRM: %s | Confirmed.\n" "'"$pid3"'" > "$also"
          ;;
      esac
      rc=0
    }
    ca_waves "$rec" "$TESTACTS/$R1.wt" "$cov" "$bdir" "${bfs[@]}" || exit 1
    echo "SIM_ELAPSED=$((EPOCHSECONDS - start_epoch))" >> "'"$log"'"
  '
  [ "$RC" = 0 ] || fail "virtual 900s ca_waves failed ($RC): $(cat "$T/$CASE/run.out") $(cat "$ST/testactions/111111111111.json")"
  grep -q '^w1\.m0|900|' "$log" && grep -q '^w1\.split1|900|' "$log" && grep -q '^w2\.m0|900|' "$log" \
    && grep -q '^skeptic\.1|900|' "$log" || fail "not every attempt received full 900s budget: $(cat "$log")"
  local sim_tot
  sim_tot=$(sed -n 's/^SIM_ELAPSED=//p' "$log")
  [ "${sim_tot:-0}" -gt 900 ] || fail "expected aggregate > 900s, got $sim_tot"
  jq -e '.state=="done" and .watermarkHeld==false and .coverage.reviewedPairs==4 and .coverage.remainingPairs==0' \
    "$ST/testactions/111111111111.json" >/dev/null || fail "run did not finish done: $(cat "$ST/testactions/111111111111.json")"

  # 2. Real wall-clock aggregate > TESTACTION_TIMEOUT (5 attempts * 1s > 2s) covering waves, split rescue, and Skeptic.
  local wlog=$T/$CASE/wall.log
  : > "$wlog"
  rm -rf "$ST/testactions/ssot"
  cadl_prepare_run "222222222222" 2 '{"cli":"claude","model":"sk","effort":"low"}'
  # stub: sleeps 1s per attempt (> 2s aggregate across wave 1, split 1, split 2, wave 2, and Skeptic).
  cat > "$STUB/claude" <<EOF
#!/usr/bin/env bash
p=\$(cat)
sleep 1 # sleep: simulate healthy slow attempt so 5 attempts exceed TESTACTION_TIMEOUT=2 in aggregate
if [[ \$p == *"You are the Skeptic"* ]]; then
  echo "skeptic" >> "$wlog"
  txt=\$(printf 'CONFIRM: %s | Confirmed.\n' "$pid3")
else
  doc=\$(awk '/^The candidate dossier:/ {getline; print; exit}' <<<"\$p")
  n=\$(jq -r '.expectedPairs' <<<"\$doc")
  if [[ \$doc == *"$pid1"* && \$doc == *"$pid2"* ]]; then
    echo "w1" >> "$wlog"
    txt=\$(printf 'DECLINED: %s | refuse first\nDECLINED: %s | refuse second\n' "$pid1" "$pid2")
  elif [[ \$n == 1 && \$doc == *"$pid1"* ]]; then
    echo "split1" >> "$wlog"
    txt=\$(printf 'SKIP: %s | split ok\n' "$pid1")
  elif [[ \$n == 1 && \$doc == *"$pid2"* ]]; then
    echo "split2" >> "$wlog"
    txt=\$(printf 'SKIP: %s | split ok\n' "$pid2")
  else
    echo "w2" >> "$wlog"
    txt=\$(cat <<'OUT'
FINDING: $pid3
KIND: Fact
CONDITION: Diverged
FIX: CONSOLIDATE
SUMMARY: CONTRACT_ITEM_3 differs
CANONICAL: src/a.py:3-3 | CONTRACT_ITEM_3
CANONICAL QUOTE:
CONTRACT_ITEM_3 = 30
END QUOTE
COPY: src/b.py:3-3 | CONTRACT_ITEM_3
COPY QUOTE:
CONTRACT_ITEM_3 = 31
END QUOTE
END FINDING

CARD: Align CONTRACT_ITEM_3
FOR: $pid3
## Cause
Differs.

## Design
Reuse src/a.py.

## Done when
- Matches.
END CARD

SKIP: $pid4 | intentional
OUT
)
  fi
fi
jq -cn --arg t "\$txt" '{type:"assistant",message:{content:[{type:"text",text:\$t}]}}'
echo '{"type":"result","is_error":false,"result":"end"}'
EOF
  chmod +x "$STUB/claude"
  fx_in '
    . "'"$SRC"'/lib/codeaudit.sh" && ca_spec ssot-audit || exit 1
    TESTACTION_TIMEOUT=2
    R2=222222222222
    facts="$TESTACTS/ssot/$R2.facts" bdir="$TESTACTS/ssot/$R2.batches" exfile="$TESTACTS/ssot/$R2.exclude"
    rec=$(cat "$TESTACTS/$R2.json")
    cov=$(jq -c "{scannedFiles,skipped,candidateGroupsTotal,handledGroups:(.handledGroups//0),includedGroups,truncated,truncationReason,expectedPairs,batchCount,submittedPairs:0}" "$facts")
    mapfile -t bfs < <(jq -r ".batchFiles[]" "$facts")
    ca_scope=scope2 ca_digest=dig2 ca_checkpoint="{\"findings\":[],\"cards\":[],\"skipped\":[],\"unjudged\":[]}" retry_ids=null stopped="" attempts="[]"
    ca_waves "$rec" "$TESTACTS/$R2.wt" "$cov" "$bdir" "${bfs[@]}"
  '
  [ "$RC" = 0 ] && jq -e '.state=="done" and .watermarkHeld==false and .coverage.reviewedPairs==4' \
    "$ST/testactions/222222222222.json" >/dev/null \
    || fail "wall-clock multi-wave exceeded shared deadline: $(cat "$ST/testactions/222222222222.json") log=$(cat "$wlog")"
  for s in w1 split1 split2 w2 skeptic; do grep -qx "$s" "$wlog" || fail "wall-clock run missed $s: $(cat "$wlog")"; done
  jq -e --arg p3 "$pid3" 'any(.findings[]; .pairId==$p3 and .corroboration.verdict=="confirmed")' \
    "$ST/testactions/ssot/findings.json" >/dev/null \
    || fail "Skeptic confirmation missing: $(cat "$ST/testactions/ssot/findings.json")"
}

# Bug it catches (#4966): a hung judge attempt fails to terminate, retries unboundedly, discards valid streamed
# decisions received before timeout, or loses earlier waves.
t_audithungattempt() {
  tasetup; seedclis
  local map_pids=() pid1 pid2 pid3 pid4 count=$T/$CASE/calls
  mapfile -t map_pids < <(cadl_seed_contracts 4)
  pid1=${map_pids[0]} pid2=${map_pids[1]} pid3=${map_pids[2]} pid4=${map_pids[3]}
  cadl_prepare_run "333333333333" 2 'null'
  : > "$count"
  # stub: wave 1 answers quickly; wave 2 streams a valid SKIP for pid3 then hangs beyond TESTACTION_TIMEOUT=1.
  cat > "$STUB/claude" <<EOF
#!/usr/bin/env bash
doc=\$(awk '/^The candidate dossier:/ {getline; print; exit}')
echo x >> "$count"
if [[ \$doc == *"$pid3"* ]]; then
  jq -cn --arg t "SKIP: $pid3 | streamed before hang" '{type:"assistant",message:{content:[{type:"text",text:\$t}]}}'
  sleep 10 # sleep: simulate a hung wave so real timeout terminates it at TESTACTION_TIMEOUT=1
  exit 0
fi
jq -c '{type:"assistant",message:{content:[{type:"text",text:([.candidates[].pairIds[] | "SKIP: \(.) | done"] | join("\n"))}]}}' <<<"\$doc"
echo '{"type":"result","is_error":false,"result":"end"}'
EOF
  chmod +x "$STUB/claude"
  fx_in '
    . "'"$SRC"'/lib/codeaudit.sh" && ca_spec ssot-audit || exit 1
    TESTACTION_TIMEOUT=1
    R3=333333333333
    facts="$TESTACTS/ssot/$R3.facts" bdir="$TESTACTS/ssot/$R3.batches" exfile="$TESTACTS/ssot/$R3.exclude"
    rec=$(cat "$TESTACTS/$R3.json")
    cov=$(jq -c "{scannedFiles,skipped,candidateGroupsTotal,handledGroups:(.handledGroups//0),includedGroups,truncated,truncationReason,expectedPairs,batchCount,submittedPairs:0}" "$facts")
    mapfile -t bfs < <(jq -r ".batchFiles[]" "$facts")
    ca_scope=scope3 ca_digest=dig3 ca_checkpoint="{\"findings\":[],\"cards\":[],\"skipped\":[],\"unjudged\":[]}" retry_ids=null stopped="" attempts="[]"
    ca_waves "$rec" "$TESTACTS/$R3.wt" "$cov" "$bdir" "${bfs[@]}"
  '
  [ "$RC" = 0 ] || fail "hung attempt runner errored ($RC): $(cat "$T/$CASE/run.out")"
  [ "$(wc -l < "$count")" = 2 ] || fail "expected 2 calls (wave 1 + hung wave 2, no retry), got $(wc -l < "$count")"
  jq -e --arg p3 "$pid3" --arg p4 "$pid4" '
    .state=="timed out" and .watermarkHeld==true
    and .coverage.submittedPairs==4 and .coverage.reviewedPairs==3 and .coverage.remainingPairs==1
    and (.unjudged | length)==1
    and (.unjudged | map(select(.pairId==$p4 and .cause=="timed_out")) | length)==1
    and (.unjudged | all(.pairId != $p3))' \
    "$ST/testactions/333333333333.json" >/dev/null \
    || fail "hung attempt record wrong: $(cat "$ST/testactions/333333333333.json")"
  jq -e --arg p1 "$pid1" --arg p2 "$pid2" --arg p3 "$pid3" '
    .skippedLedger[$p1] != null and .skippedLedger[$p2] != null and .skippedLedger[$p3] != null
    and ([.continuations.scope3.result.skipped[].pairId] | sort) == ([$p1,$p2,$p3] | sort)' \
    "$ST/testactions/ssot/findings.json" >/dev/null \
    || fail "completed or streamed decisions were not preserved: $(cat "$ST/testactions/ssot/findings.json")"
}

# Bug it catches (#4966 E1/E3): a split-rescue timeout discarded valid streamed decisions from the active slice
# and replaced completed refusals with timed_out for pairs still queued and never sent to rescue.
t_auditsplittimeout() {
  tasetup; seedclis
  local map_pids=() pid1 pid2 pid3 pid4 count=$T/$CASE/calls
  mapfile -t map_pids < <(cadl_seed_contracts 4)
  pid1=${map_pids[0]} pid2=${map_pids[1]} pid3=${map_pids[2]} pid4=${map_pids[3]}
  cadl_prepare_run "666666666666" 4 'null'
  : > "$count"
  # stub: wave 1 refuses all 4; split 1 streams a valid SKIP for pid1 then hangs on pid2; split 2 never runs.
  cat > "$STUB/claude" <<EOF
#!/usr/bin/env bash
doc=\$(awk '/^The candidate dossier:/ {getline; print; exit}')
n=\$(jq -r '.expectedPairs' <<<"\$doc")
echo "\$n" >> "$count"
if [ "\$n" = 4 ]; then
  txt=\$(printf 'DECLINED: %s | refuse 1\nDECLINED: %s | refuse 2\nDECLINED: %s | refuse 3\nDECLINED: %s | refuse 4\n' "$pid1" "$pid2" "$pid3" "$pid4")
  jq -cn --arg t "\$txt" '{type:"assistant",message:{content:[{type:"text",text:\$t}]}}'
  echo '{"type":"result","is_error":false,"result":"end"}'
  exit 0
fi
jq -cn --arg t "SKIP: $pid1 | split streamed ok" '{type:"assistant",message:{content:[{type:"text",text:\$t}]}}'
sleep 10 # sleep: simulate hung first split-rescue slice at TESTACTION_TIMEOUT=1
exit 0
EOF
  chmod +x "$STUB/claude"
  fx_in '
    . "'"$SRC"'/lib/codeaudit.sh" && ca_spec ssot-audit || exit 1
    TESTACTION_TIMEOUT=1
    R6=666666666666
    facts="$TESTACTS/ssot/$R6.facts" bdir="$TESTACTS/ssot/$R6.batches" exfile="$TESTACTS/ssot/$R6.exclude"
    rec=$(cat "$TESTACTS/$R6.json")
    cov=$(jq -c "{scannedFiles,skipped,candidateGroupsTotal,handledGroups:(.handledGroups//0),includedGroups,truncated,truncationReason,expectedPairs,batchCount,submittedPairs:0}" "$facts")
    mapfile -t bfs < <(jq -r ".batchFiles[]" "$facts")
    ca_scope=scope6 ca_digest=dig6 ca_checkpoint="{\"findings\":[],\"cards\":[],\"skipped\":[],\"unjudged\":[]}" retry_ids=null stopped="" attempts="[]"
    ca_waves "$rec" "$TESTACTS/$R6.wt" "$cov" "$bdir" "${bfs[@]}"
  '
  [ "$RC" = 0 ] || fail "split timeout runner errored ($RC): $(cat "$T/$CASE/run.out")"
  [ "$(tr '\n' ' ' < "$count")" = "4 2 " ] || fail "expected wave(4) then split1(2) only, got: $(cat "$count")"
  jq -e --arg p1 "$pid1" --arg p2 "$pid2" --arg p3 "$pid3" --arg p4 "$pid4" '
    .state=="timed out" and .watermarkHeld==true
    and .coverage.reviewedPairs==1 and .coverage.remainingPairs==3
    and (.unjudged | map({pairId, cause}) | sort_by(.pairId)) == (
      [{pairId:$p2,cause:"timed_out"},{pairId:$p3,cause:"refused"},{pairId:$p4,cause:"refused"}] | sort_by(.pairId))' \
    "$ST/testactions/666666666666.json" >/dev/null \
    || fail "split timeout unjudged wrong: $(cat "$ST/testactions/666666666666.json")"
  jq -e --arg p1 "$pid1" '.skippedLedger[$p1] != null and .continuations.scope6.result.skipped[0].pairId==$p1' \
    "$ST/testactions/ssot/findings.json" >/dev/null \
    || fail "split streamed decision was not preserved: $(cat "$ST/testactions/ssot/findings.json")"
}

# Bug it catches (#4966): Stop lets another wave dispatch, resume repeats credited IDs, or a changed head
# accepts continuation from the old revision.
t_auditstopandhead() {
  tasetup; seedclis
  local map_pids=() pid1 pid2 pid3 dispatched=$T/$CASE/dispatched resumed=$T/$CASE/resumed sha
  mapfile -t map_pids < <(cadl_seed_contracts 3)
  pid1=${map_pids[0]} pid2=${map_pids[1]} pid3=${map_pids[2]}
  sha=$(git -C "$R" rev-parse HEAD)
  cadl_prepare_run "444444444444" 1 'null'
  : > "$dispatched"
  fx_in '
    . "'"$SRC"'/lib/codeaudit.sh" && ca_spec ssot-audit || exit 1
    TESTACTION_TIMEOUT=60
    R4=444444444444
    facts="$TESTACTS/ssot/$R4.facts" bdir="$TESTACTS/ssot/$R4.batches" exfile="$TESTACTS/ssot/$R4.exclude"
    rec=$(cat "$TESTACTS/$R4.json")
    cov=$(jq -c "{scannedFiles,skipped,candidateGroupsTotal,handledGroups:(.handledGroups//0),includedGroups,truncated,truncationReason,expectedPairs,batchCount,submittedPairs:0}" "$facts")
    mapfile -t bfs < <(jq -r ".batchFiles[]" "$facts")
    ca_scope=$(ca_scope_key "$REPO" ssot-audit "'"$sha"'" "")
    ca_digest=$(jq -cer "[.evidenceDigest,[\"claude\",\"m\",\"low\",[],null]]|tojson" "$facts")
    ca_checkpoint="{\"findings\":[],\"cards\":[],\"skipped\":[],\"unjudged\":[]}" retry_ids=null stopped="" attempts="[]"
    tasess() {
      local also=${11:-} p=$6
      printf "%s\n" "${TAATTEMPT:-}" >> "'"$dispatched"'"
      ca_launch_ok || { rc=1; return 1; }
      [ -z "${ca_submitting:-}" ] || ca_submit || { state=failed; rc=1; return 1; }
      if [ "${TAATTEMPT:-}" = w1.m0 ]; then
        jq -r ".candidates[].pairIds[] | \"SKIP: \(.) | saved\"" <(awk "/^The candidate dossier:/ {getline; print; exit}" <<<"$p") > "$also"
      else
        stopped=1
      fi
      rc=0
    }
    ca_waves "$rec" "$TESTACTS/$R4.wt" "$cov" "$bdir" "${bfs[@]}"
  '
  [ "$RC" = 0 ] || fail "stop test failed ($RC): $(cat "$T/$CASE/run.out")"
  [ "$(wc -l < "$dispatched")" = 2 ] || fail "Stop did not prevent wave 3 dispatch: $(cat "$dispatched")"
  jq -e '.state=="stopped" and .watermarkHeld==true and .coverage.resumable==true and .coverage.reviewedPairs==1 and .coverage.remainingPairs==2' \
    "$ST/testactions/444444444444.json" >/dev/null || fail "stopped record wrong: $(cat "$ST/testactions/444444444444.json")"

  # Compatible resume stopped before saving a decision stays continuable via the prior checkpoint (#4966 E5).
  : > "$resumed"
  fx_in '
    . "'"$SRC"'/lib/codeaudit.sh" && ca_spec ssot-audit || exit 1
    ca_retry=null
    ca_continue ssot-audit 444444444444 || exit 1
    R5=555555555550 R6=555555555551
    facts="$TESTACTS/ssot/444444444444.facts" bdir="$TESTACTS/ssot/444444444444.batches" exfile="$TESTACTS/ssot/$R5.exclude"
    echo "[]" > "$exfile"
    ca_scope=$(ca_scope_key "$REPO" ssot-audit "'"$sha"'" "")
    prior_result=$(jq -c --arg s "$ca_scope" ".continuations[\$s]" "$TESTACTS/ssot/findings.json")
    r=$(jq -cn --arg id "$R5" --arg sha "'"$sha"'" --arg p "$REPO" "{id:\$id,action:\"ssot-audit\",state:\"running\",project:\$p,commit:\$sha,area:null,cli:\"claude\",model:\"m\",effort:\"low\",fallbacks:[],skeptic:null,profile:null,continueId:\"444444444444\",start:\"2027-01-02T02:00:00Z\"}")
    f="$TESTACTS/$R5" me=$BASHPID ca_fd="" attempts="[]" retry_ids=null stopped=""
    cov=$(jq -c "{scannedFiles,skipped,candidateGroupsTotal,handledGroups:(.handledGroups//0),includedGroups,truncated,truncationReason,expectedPairs,batchCount,submittedPairs:0}" "$facts")
    ca_checkpoint="{\"findings\":[],\"cards\":[],\"skipped\":[],\"unjudged\":[]}"
    ca_resume || exit 2
    mapfile -t bfs < <(jq -r ".batchFiles[]" "$facts")
    git -C "$R" worktree add -q --detach "$TESTACTS/$R5.wt" "'"$sha"'" || exit 3
    tasess() { stopped=1; rc=0; }
    ca_waves "$r" "$TESTACTS/$R5.wt" "$cov" "$bdir" "${bfs[@]}"
    # Continue R5 (whose checkpoint still has scanId 444444444444) must pass ca_continue and ca_resume.
    ca_continue ssot-audit "$R5" || exit 4
    r=$(jq -cn --arg id "$R6" --arg sha "'"$sha"'" --arg p "$REPO" --arg cid "$R5" "{id:\$id,action:\"ssot-audit\",state:\"running\",project:\$p,commit:\$sha,area:null,cli:\"claude\",model:\"m\",effort:\"low\",fallbacks:[],skeptic:null,profile:null,continueId:\$cid,start:\"2027-01-02T02:01:00Z\"}")
    f="$TESTACTS/$R6" stopped="" exfile="$TESTACTS/ssot/$R6.exclude"
    echo "[]" > "$exfile"
    ca_resume || exit 5
    git -C "$R" worktree add -q --detach "$TESTACTS/$R6.wt" "'"$sha"'" || exit 6
    tasess() {
      local also=${11:-} p=$6
      awk "/^The candidate dossier:/ {getline; print; exit}" <<<"$p" | jq -r ".candidates[].pairIds[]" >> "'"$resumed"'"
      ca_launch_ok || { rc=1; return 1; }
      [ -z "${ca_submitting:-}" ] || ca_submit || { state=failed; rc=1; return 1; }
      awk "/^The candidate dossier:/ {getline; print; exit}" <<<"$p" | jq -r ".candidates[].pairIds[] | \"SKIP: \(.) | resumed\"" > "$also"
      rc=0
    }
    ca_waves "$r" "$TESTACTS/$R6.wt" "$cov" "$bdir" "${bfs[@]}"
  '
  [ "$RC" = 0 ] || fail "compatible resume failed ($RC): $(cat "$T/$CASE/run.out")"
  ! grep -qxF "$pid1" "$resumed" && grep -qxF "$pid2" "$resumed" && grep -qxF "$pid3" "$resumed" \
    || fail "resume repeated credited pair or missed remaining pairs: $(cat "$resumed")"

  # Changed head must refuse ca_continue for the old revision.
  printf '# head moved\n' >> "$R/src/a.py"
  git -C "$R" commit -qam 'move head' || fail "move head"
  fx_in '
    . "'"$SRC"'/lib/codeaudit.sh" && ca_spec ssot-audit || exit 1
    ca_retry=null
    ca_continue ssot-audit 444444444444
  '
  [ "$RC" != 0 ] || fail "ca_continue accepted a stale checkpoint after HEAD changed"
}

# Bug it catches (#4966): Commit Patterns psreview() deducted aggregate elapsed time from each window and returned
# 124 after all windows finished within their individual timeouts.
t_psreviewperwindow() {
  tasetup; seedclis
  local key
  key=$(printf 'a%.0s' {1..64})
  mkdir -p "$ST/testactions/pattern-$key"
  printf 'win1\nwin2\nwin3\n' > "$ST/testactions/555555555555.pages"
  echo '{"known":[],"dismissed":[]}' > "$ST/testactions/555555555555.topics"
  jq -cn --arg k "$key" '{id:"555555555555",action:"pattern-scan",state:"running",checkpoint:$k,total:3,reviewed:0,remaining:3}' \
    > "$ST/testactions/555555555555.json"
  # stub: sleeps 1s per window (3s total > TESTACTION_TIMEOUT=2) and emits no patterns.
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null
sleep 1 # sleep: simulate healthy slow window so 3 windows exceed TESTACTION_TIMEOUT=2 in aggregate
echo '{"type":"assistant","message":{"content":[{"type":"text","text":"No patterns."}]}}'
echo '{"type":"result","is_error":false,"result":"end"}'
EOF
  chmod +x "$STUB/claude"
  fx_in '
    . "'"$SRC"'/lib/patternscan.sh" && . "'"$SRC"'/lib/testaction.sh" || exit 1
    TESTACTION_TIMEOUT=2 lim=2 t0=$EPOCHSECONDS id=555555555555 how=pattern-scan
    f="$TESTACTS/$id" wt="$R" cli=claude model=m effort=low acct="" stopped="" me=$BASHPID psdir="" psfd=""
    : > "$f.err"; : > "$f.events"; : > "$f.txt"
    r=$(cat "$f.json")
    pswindow() { p="window $2"; }
    psparse() { echo "{\"patterns\":[],\"cards\":[],\"skipped\":[],\"promoteHarm\":[],\"dropStale\":[],\"clusterBatches\":[],\"gone\":[]}"; }
    psreview || { cat "$f.err" >&2; exit $?; }
  '
  [ "$RC" = 0 ] && [ -s "$ST/testactions/pattern-$key/3" ] \
    || fail "psreview timed out across healthy windows (RC=$RC): $(cat "$T/$CASE/run.out")"

  # A genuinely hung window still terminates with 124 and preserves earlier windows.
  rm -rf "$ST/testactions/pattern-$key"
  mkdir -p "$ST/testactions/pattern-$key"
  # stub: window 1 answers fast; window 2 hangs beyond TESTACTION_TIMEOUT=1.
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
p=$(cat)
if [[ $p == *"window 2"* ]]; then
  sleep 10 # sleep: simulate a hung window so real timeout terminates it at TESTACTION_TIMEOUT=1
  exit 0
fi
echo '{"type":"assistant","message":{"content":[{"type":"text","text":"No patterns."}]}}'
echo '{"type":"result","is_error":false,"result":"end"}'
EOF
  chmod +x "$STUB/claude"
  fx_in '
    . "'"$SRC"'/lib/patternscan.sh" && . "'"$SRC"'/lib/testaction.sh" || exit 1
    TESTACTION_TIMEOUT=1 lim=1 t0=$EPOCHSECONDS id=555555555555 how=pattern-scan
    f="$TESTACTS/$id" wt="$R" cli=claude model=m effort=low acct="" stopped="" me=$BASHPID psdir="" psfd=""
    : > "$f.err"; : > "$f.events"; : > "$f.txt"
    r=$(cat "$f.json")
    pswindow() { p="window $2"; }
    psparse() { echo "{\"patterns\":[],\"cards\":[],\"skipped\":[],\"promoteHarm\":[],\"dropStale\":[],\"clusterBatches\":[],\"gone\":[]}"; }
    psreview || { _prc=$?; cat "$f.err" >&2; exit "$_prc"; }
  '
  [ "$RC" = 124 ] && [ -s "$ST/testactions/pattern-$key/1" ] && [ ! -e "$ST/testactions/pattern-$key/2" ] \
    && [ ! -e "$ST/testactions/pattern-$key/3" ] \
    || fail "psreview did not stop hung window cleanly (RC=$RC): out=$(cat "$T/$CASE/run.out") dir=$(ls "$ST/testactions/pattern-$key") rec=$(cat "$ST/testactions/555555555555.json")"
}

# Bug it catches: on a timed-out wave, ca_parse() applied evcause=timed_out before checking validation errors,
# recording complete invalid replies as timed_out, or matched missing-end message text instead of eofOpen so a
# FINDING ended by a later block looked cut off and a later unfinished FINDING masked an earlier invalid SKIP.
t_auditinvalidtimeout() {
  tasetup; seedclis
  local map_pids=() pid1 pid2 pid3 pid4 pid5
  mapfile -t map_pids < <(cadl_seed_contracts 5)
  pid1=${map_pids[0]} pid2=${map_pids[1]} pid3=${map_pids[2]} pid4=${map_pids[3]} pid5=${map_pids[4]}
  cadl_prepare_run "777777777777" 5 'null'
  fx_in '
    . "'"$SRC"'/lib/codeaudit.sh" && ca_spec ssot-audit || exit 1
    TESTACTION_TIMEOUT=1
    R7=777777777777
    facts="$TESTACTS/ssot/$R7.facts" bdir="$TESTACTS/ssot/$R7.batches" exfile="$TESTACTS/ssot/$R7.exclude"
    rec=$(cat "$TESTACTS/$R7.json")
    cov=$(jq -c "{scannedFiles,skipped,candidateGroupsTotal,handledGroups:(.handledGroups//0),includedGroups,truncated,truncationReason,expectedPairs,batchCount,submittedPairs:0}" "$facts")
    mapfile -t bfs < <(jq -r ".batchFiles[]" "$facts")
    ca_scope=scope7 ca_digest=dig7 ca_checkpoint="{\"findings\":[],\"cards\":[],\"skipped\":[],\"unjudged\":[]}" retry_ids=null stopped="" attempts="[]"
    tasess() {
      local also=${11:-}
      ca_launch_ok || { rc=1; return 1; }
      [ -z "${ca_submitting:-}" ] || ca_submit || { state=failed; rc=1; return 1; }
      # pid1: invalid SKIP then unfinished FINDING at EOF (invalid_output, not masked);
      # pid2: FINDING ended by SKIP pid4 (invalid_output); pid3: unanswered (timed_out); pid4: valid SKIP (kept).
      printf "SKIP: %s |\nFINDING: %s\nKIND: Fact\nSKIP: %s | ok\nFINDING: %s\nKIND: Fact\n" \
        "'"$pid1"'" "'"$pid2"'" "'"$pid4"'" "'"$pid1"'" > "$also"
      rc=124
    }
    ca_waves "$rec" "$TESTACTS/$R7.wt" "$cov" "$bdir" "${bfs[@]}"
    # Also verify a pair with only an unfinished FINDING at EOF stays timed_out without leaking eofOpen.
    printf "FINDING: %s\nKIND: Fact\n" "'"$pid5"'" > "$bdir/eof.txt"
    ca_parse "$bdir/eof.txt" "$rec" "$bdir/${bfs[0]}" timed_out "claude:m:low" > "$bdir/eof.json" || exit 2
  '
  [ "$RC" = 0 ] || fail "invalid-before-timeout runner errored ($RC): $(cat "$T/$CASE/run.out")"
  jq -e --arg p1 "$pid1" --arg p2 "$pid2" --arg p3 "$pid3" --arg p4 "$pid4" --arg p5 "$pid5" '
    .state=="timed out" and .watermarkHeld==true
    and .coverage.reviewedPairs==1 and .coverage.remainingPairs==4
    and (.skipped | all(has("eofOpen") | not))
    and (.unjudged | map({pairId, cause}) | sort_by(.pairId)) == (
      [{pairId:$p1,cause:"invalid_output"},{pairId:$p2,cause:"invalid_output"},
       {pairId:$p3,cause:"timed_out"},{pairId:$p5,cause:"timed_out"}] | sort_by(.pairId))
    and (.unjudged | map(select(.pairId==$p1)) | .[0].reason | test("^SKIP:"))
    and (.unjudged | all(.pairId != $p4))' \
    "$ST/testactions/777777777777.json" >/dev/null \
    || fail "invalid-before-timeout unjudged wrong: $(cat "$ST/testactions/777777777777.json")"
  jq -e --arg p5 "$pid5" '
    (.skipped | all(has("eofOpen") | not))
    and (.unjudged | map(select(.pairId==$p5)) | .[0].cause == "timed_out")' \
    "$ST/testactions/ssot/777777777777.batches/eof.json" >/dev/null \
    || fail "eof-open FINDING was not kept as timed_out: $(cat "$ST/testactions/ssot/777777777777.batches/eof.json")"
}

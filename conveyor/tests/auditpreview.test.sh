#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Pre-dispatch read-only preview and prepared-scan reuse for Code Audits and Commit Patterns.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ssot.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/wait.sh"

# Seed a fake judge that records invocations without billable calls.
ap_setup_fake_tools() {
  mkdir -p "$STUB/tools"
  printf '%s\n' '#!/usr/bin/env bash' \
    'echo "judge-called" >> "$STUB/judge.log"' \
    'cat >/dev/null' \
    'echo "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"SKIP: missing-timeout:0000000000000000 | guarded\"}]}}"' \
    'echo "{\"type\":\"result\",\"is_error\":false,\"subtype\":\"success\",\"result\":\"SKIP: missing-timeout:0000000000000000 | guarded\",\"num_turns\":1,\"usage\":{\"input_tokens\":100,\"cache_creation_input_tokens\":0,\"cache_read_input_tokens\":0,\"output_tokens\":10}}"' \
    > "$STUB/claude" && chmod +x "$STUB/claude" # stub: records judge invocations without billable calls
}

# Bug it catches (#4972 D1, D2, E2, E8, follow-ups F1/F2): 1885-candidate preview must report 48 planned waves before
# any model call, mutate no store/coverage/checkpoint/action records, refuse stale --preview-id on changed model/HEAD,
# launch the confirmed 48-wave scope through the real testaction -> taask -> ca_run -> ca_waves -> fake judge path
# covering all 48 batches with zero duplicate scan, skip already-decided checkpoint waves in remaining work and batch
# count, and accept a valid preview when a Filed finding's card has already landed before ca_land updates its status.
t_auditpreviewwaves() {
  tcsetup
  loop control tests claude claude-sonnet-4-6 medium >/dev/null || fail "Tests seat"
  ap_setup_fake_tools
  local w2_lim
  w2_lim=$(loadlimit 30)
  # Return valid SKIP lines for each candidate pairId in the dossier, capture all 48 copied batch files on wave 1
  # of the 48-wave launch, and pause at wave 2 so the test stops cleanly instead of running 48 stubbed save cycles.
  cat > "$STUB/claude" <<EOF # stub: records judge invocations and skips dossier pairs without billable calls
#!/usr/bin/env bash
echo "judge-called" >> "$STUB/judge.log"
n=\$(wc -l < "$STUB/judge.log")
if [ -e "$STUB/capture-batches" ] && [ "\$n" -eq 1 ]; then
  want=\$(cat "$STUB/capture-batches")
  rec=\$(jq -r --arg pid "\$want" 'select(.previewId == \$pid) | input_filename' "$ST/testactions"/*.json 2>/dev/null | sed -n '1p')
  if [ -n "\$rec" ]; then
    rid=\$(basename "\$rec" .json)
    cp "\$rec" "$STUB/wave1-record.json"
    cp "$ST/testactions/concurrency/\$rid.facts" "$STUB/copied.facts"
    bdir="$ST/testactions/concurrency/\$rid.batches"
    if (cd "\$bdir" && printf '%s\n' batch-*.json | sort > "$STUB/copied-names") \
      && sed "s|^|\$bdir/|" "$STUB/copied-names" | git hash-object --no-filters --stdin-paths > "$STUB/copied-hashes"; then
      paste "$STUB/copied-hashes" "$STUB/copied-names" > "$STUB/copied-batches.sha"
    fi
  fi
fi
if [ -e "$STUB/stop-at-wave2" ] && [ "\$n" -eq 2 ]; then
  : > "$STUB/wave2-seen"
  read -r -t "$w2_lim" _ <> "$STUB/wave2-go" 2>/dev/null || true
  exit 143
fi
txt=\$(sed -n '/^The candidate dossier:/,\$p' | grep -oE 'missing-timeout:[0-9a-f]{16}' | sort -u | awk '{print "SKIP: " \$0 " | guarded"}')
[ -n "\$txt" ] || txt='SKIP: missing-timeout:0000000000000000 | guarded'
jq -cn --arg t "\$txt" '{type:"assistant",message:{content:[{type:"text",text:\$t}]}}'
jq -cn --arg t "\$txt" '{type:"result",is_error:false,subtype:"success",result:\$t,num_turns:1,usage:{input_tokens:100,cache_creation_input_tokens:0,cache_read_input_tokens:0,output_tokens:10}}'
EOF
  chmod +x "$STUB/claude"
  mkdir -p "$R/src"
  printf 'def ok():\n    return 1\n' > "$R/src/app.py"
  git -C "$R" add src && git -C "$R" commit -qm "seed app" || fail "seed app"

  # Intercept concurrencyaudit.py via a python3 wrapper so CODE stays untouched and the test counts real scanner calls.
  local py
  py=$(command -v python3)
  cat > "$STUB/python3" <<EOF
#!/usr/bin/env bash
for arg in "\$@"; do
  if [[ "\$arg" == */concurrencyaudit.py && " \$* " != *" --check-judge "* ]]; then
    echo "scan" >> "$STUB/scan.log"
    mode=\$(cat "$STUB/ap-mode" 2>/dev/null || echo "\${AP_MODE:-many}")
    if [ "\$mode" = fail ]; then
      echo "synthetic scanner failure" >&2
      exit 1
    fi
    exec "$py" -c '
import os, sys
src, mode = sys.argv[1], sys.argv[2]
sys.path.insert(0, os.path.join(src, "tools"))
sys.path.insert(0, src)
import auditbatches
out = bdir = area = None
mg, mb, mx = 40, 131072, 3
sha = ""
argv = sys.argv[3:]
for i, a in enumerate(argv):
    if a == "--out": out = argv[i+1]
    elif a == "--batches-dir": bdir = argv[i+1]
    elif a == "--max-groups": mg = int(argv[i+1])
    elif a == "--max-bytes": mb = int(argv[i+1])
    elif a == "--max-batches": mx = int(argv[i+1])
    elif a == "--sha": sha = argv[i+1]
    elif a == "--area": area = argv[i+1]
n = {"zero": 0, "one": 1, "two": 41}.get(mode, 1885)
actionable = [{
    "id": f"missing-timeout:{k:016x}",
    "pairIds": [f"missing-timeout:{k:016x}"],
    "kind": "missing-timeout",
    "score": 1,
    "evidenceFingerprint": f"{k:064x}",
    "locations": [{"path": "src/app.py", "line": 1, "endLine": 2, "symbol": "ok"}],
} for k in range(n)]
doc = {"version": 1, "project": "sample", "sha": sha, "area": area, "scannedFiles": 12, "skipped": {}}
text = auditbatches.partition_batches(doc, actionable, n, 0, mg, mb, mx, bdir)
with open(out, "w") as f:
    f.write(text)
' "$SRC" "\$mode" "\$@"
  fi
done
exec "$py" "\$@"
EOF
  chmod +x "$STUB/python3" || fail "python3 scanner wrapper"

  : > "$STUB/scan.log"
  : > "$STUB/judge.log"
  printf 'many' > "$STUB/ap-mode"
  local pv pid pv2 pvz cpv p1 scans_before rid
  pv=$(loop testaction concurrency-audit --preview 2>"$STUB/perr") || fail "preview failed: $(cat "$STUB/perr")"
  jq -e '.coverage.batchCount == 48 and .coverage.expectedPairs == 1885 and .coverage.remainingCandidates == 1885 and .coverage.scannedFiles == 12 and .reused == false and .cost.state == "unknown" and .cost.usd == null' <<<"$pv" >/dev/null \
    || fail "bad preview=$pv"
  pid=$(jq -r .previewId <<<"$pv")
  [ "$(wc -l < "$STUB/judge.log")" -eq 0 ] || fail "judge ran during preview"
  [ ! -e "$ST/testactions/concurrency/findings.json" ] || fail "findings store created during preview"
  [ "$(find "$ST/testactions" -maxdepth 1 -name "*.json" | wc -l)" -eq 0 ] || fail "action record created during preview"
  [ "$(wc -l < "$STUB/scan.log")" -eq 1 ] || fail "expected 1 scan"

  # 2. Repeat preview with same inputs reuses prepared preview (no duplicate scan).
  pv2=$(loop testaction concurrency-audit --preview) || fail "repeat preview failed"
  jq -e --arg pid "$pid" '.previewId == $pid and .reused == true and .coverage.batchCount == 48' <<<"$pv2" >/dev/null \
    || fail "expected reuse, got $pv2"
  [ "$(wc -l < "$STUB/scan.log")" -eq 1 ] || fail "duplicate scan on cache hit"

  # 3. Changed model invalidates --preview-id cleanly (no action queued, no judge called).
  if loop testaction concurrency-audit --preview-id "$pid" --model claude:claude-opus-4-6:high >/dev/null 2>"$STUB/err"; then
    fail "expected stale model refusal"
  fi
  grep -q "model or effort changed" "$STUB/err" || fail "wrong err: $(cat "$STUB/err")"

  # 4. Changed HEAD invalidates --preview-id cleanly.
  printf "def two():\n    return 2\n" >> "$R/src/app.py"
  git -C "$R" add src && git -C "$R" commit -qm "move head"
  if loop testaction concurrency-audit --preview-id "$pid" >/dev/null 2>"$STUB/err"; then
    fail "expected stale HEAD refusal"
  fi
  grep -q "HEAD moved" "$STUB/err" || fail "wrong head err: $(cat "$STUB/err")"
  git -C "$R" reset --hard HEAD~1 >/dev/null

  # 5. D1/E8/F2: confirm the exact 48-wave (1,885-candidate) preview from step 1 through the real
  # testaction -> taask -> ca_run -> ca_preview_use -> ca_waves -> fake judge path with NO duplicate scan.
  # Verify all 48 copied batch files match the previewed hashes and that ca_waves enters wave 2, then stop cleanly
  # because running all 48 waves through stubbed ca_save_incremental/auditcost cycles exceeds the 120s file timeout.
  local pbdir="$ST/testactions/concurrency/previews/$pid.batches"
  (cd "$pbdir" && printf '%s\n' batch-*.json | sort > "$STUB/preview-names") || fail "could not list preview batches"
  sed "s|^|$pbdir/|" "$STUB/preview-names" | git hash-object --no-filters --stdin-paths > "$STUB/preview-hashes" || fail "could not hash preview batches"
  paste "$STUB/preview-hashes" "$STUB/preview-names" > "$STUB/preview-batches.sha"
  [ "$(grep -cE $'^[0-9a-f]{40}\tbatch-[0-9]+\\.json$' "$STUB/preview-batches.sha")" -eq 48 ] || fail "expected 48 hashed preview batch files"
  printf '%s' "$pid" > "$STUB/capture-batches"
  : > "$STUB/stop-at-wave2"
  rm -f "$STUB/wave2-seen" "$STUB/wave2-go" "$STUB/copied-batches.sha" "$STUB/copied.facts" "$STUB/wave1-record.json"
  mkfifo "$STUB/wave2-go"
  scans_before=$(wc -l < "$STUB/scan.log")
  [ "$(wc -l < "$STUB/judge.log")" -eq 0 ] || fail "judge ran before confirm"
  rid=$(loop testaction concurrency-audit --preview-id "$pid" 2>"$STUB/err") || fail "48-wave launch failed: $(cat "$STUB/err")"
  [[ $rid =~ ^[0-9a-f]{12}$ ]] || fail "unexpected run id: $rid"
  # wait_until: real background ca_run copies all 48 batches, completes wave 1, and enters wave 2.
  wait_until "[ -e '$STUB/wave2-seen' ]" "cat '$ST/testactions/$rid.json'" \
    || fail "confirmed 48-wave audit did not reach wave 2: $(cat "$ST/testactions/$rid.json")"
  loop testaction concurrency-audit stop "$rid" >/dev/null || fail "could not stop 48-wave audit"
  wait_until "s=\$(jq -r .state \"$ST/testactions/$rid.json\" 2>/dev/null); [ -n \"\$s\" ] && [ \"\$s\" != queued ] && [ \"\$s\" != running ]" "cat '$ST/testactions/$rid.json'" \
    || fail "stopped 48-wave audit did not end: $(cat "$ST/testactions/$rid.json")"
  rm -f "$STUB/capture-batches" "$STUB/stop-at-wave2" "$STUB/wave2-go"
  [ -f "$STUB/copied-batches.sha" ] || fail "wave 1 did not capture copied batches"
  [ "$(grep -cE $'^[0-9a-f]{40}\tbatch-[0-9]+\\.json$' "$STUB/copied-batches.sha")" -eq 48 ] || fail "expected 48 hashed copied batch files"
  diff -u "$STUB/preview-batches.sha" "$STUB/copied-batches.sha" || fail "copied batches differ from 48-wave preview"
  jq -e '(.batchFiles | length) == 48 and .expectedPairs == 1885' "$STUB/copied.facts" >/dev/null \
    || fail "copied facts lost batches: $(jq -c '{batchFiles:(.batchFiles|length),expectedPairs}' "$STUB/copied.facts")"
  jq -e --arg pid "$pid" '.previewId == $pid and .batch == 1 and .batches == 48 and .coverage.batchCount == 48' "$STUB/wave1-record.json" >/dev/null \
    || fail "bad wave 1 record: $(jq -c '{previewId,batch,batches,batchCount:.coverage.batchCount}' "$STUB/wave1-record.json")"
  [ "$(wc -l < "$STUB/judge.log")" -eq 2 ] || fail "expected 2 fake-judge wave calls (wave 1 + wave 2 start), got $(wc -l < "$STUB/judge.log")"
  [ "$(wc -l < "$STUB/scan.log")" -eq "$scans_before" ] || fail "duplicate scan during real 48-wave preview launch"
  [ ! -e "$ST/testactions/concurrency/previews/$pid.json" ] || fail "consumed 48-wave preview should be removed"

  # 6. Zero candidates -> 0 batches and $0.00 cost (no model calls).
  rm -rf "$ST/testactions/concurrency/previews" "$ST/testactions/concurrency/findings.json"
  printf 'zero' > "$STUB/ap-mode"
  pvz=$(loop testaction concurrency-audit --preview) || fail "zero preview failed"
  jq -e '.coverage.batchCount == 0 and .coverage.expectedPairs == 0 and .cost.state == "zero" and .cost.usd == 0' <<<"$pvz" >/dev/null \
    || fail "bad zero preview=$pvz"

  # 7. Failed preparation returns non-zero with clear error and leaves no action record.
  rm -rf "$ST/testactions/concurrency/previews"
  printf 'fail' > "$STUB/ap-mode"
  if loop testaction concurrency-audit --preview --area src >/dev/null 2>"$STUB/err"; then
    fail "expected failed preview"
  fi
  grep -q "synthetic scanner failure" "$STUB/err" || fail "missing failure text: $(cat "$STUB/err")"
  [ "$(wc -l < "$STUB/judge.log")" -eq 2 ] || fail "judge ran during failed preview"

  # 8. E2: matching checkpoint covering wave 1 of 2 reduces remaining work and skips wave 1 in batchCount.
  rm -rf "$ST/testactions/concurrency/previews"
  printf 'two' > "$STUB/ap-mode"
  pv=$(loop testaction concurrency-audit --preview) || fail "two-wave preview failed"
  jq -e '.coverage.batchCount == 2 and .coverage.packedBatchCount == 2 and .coverage.remainingCandidates == 41' <<<"$pv" >/dev/null \
    || fail "bad two-wave preview=$pv"
  local tpid sha scope digest fp
  tpid=$(jq -r .previewId <<<"$pv")
  sha=$(jq -r .commit <<<"$pv")
  scope=$(jq -ce --arg p "$(jq -r .repo <<<"$pv")" --arg c "$sha" '[$p, "concurrency-audit", $c, null]' <<<'null' | git hash-object --stdin)
  digest=$(jq -cer 'select((.evidenceDigest | type) == "string") | [.evidenceDigest, ["claude","claude-sonnet-4-6","medium",[],null]] | tojson' "$ST/testactions/concurrency/previews/$tpid.facts")
  fp=$(printf '%064d' 0)
  jq -cn --arg sc "$scope" --arg d "$digest" --arg fp "$fp" \
    --slurpfile b1 "$ST/testactions/concurrency/previews/$tpid.batches/batch-01.json" \
    '{version:1, watermarkSha:null, lastScanId:null, lastScanAt:null, lastCoverage:null, findings:[],
      continuations:{($sc):{digest:$d, scanId:"aaaaaaaaaaaa", selectorLimited:false,
        result:{findings:[], cards:[], skipped:([$b1[0].candidates[].pairIds[]] | map({pairId:., line:0, why:"ok", fingerprint:$fp})), unjudged:[]}}}}' \
    > "$ST/testactions/concurrency/findings.json"
  cpv=$(loop testaction concurrency-audit --preview) || fail "checkpoint preview failed"
  jq -e '.coverage.checkpointReusable == true and .coverage.resumedDecisions == 40 and .coverage.remainingCandidates == 1 and .coverage.remainingGroups == 1 and .coverage.batchCount == 1 and .coverage.packedBatchCount == 2' <<<"$cpv" >/dev/null \
    || fail "bad checkpoint preview=$cpv"

  # 9. F1: previewing after a Filed finding's card landed (before ca_land transitions it to Landed)
  # must still confirm cleanly without refusing the preview as stale, and ca_land must still update the store.
  local head_sha jbefore
  head_sha=$(git -C "$R" rev-parse HEAD)
  rm -rf "$ST/testactions/concurrency/previews"
  jq -cn '{version:1, watermarkSha:null, lastScanId:null, lastScanAt:null, lastCoverage:null,
    findings:[{pairId:"missing-timeout:00000000000000ff", status:"Filed", filedIssue:7, filedIssues:[7],
      writtenAt:"2027-01-01T00:00:00Z", dismissReason:null, dismissedAt:null, restoredAt:null,
      landedSha:null, landedAt:null, verifiedSha:null, verifiedAt:null, verifyReason:null}]}' \
    > "$ST/testactions/concurrency/findings.json"
  jq -cn --arg s "$head_sha" '{card:"c-land-7", issue:7, step:"landed", time:"2027-01-02T00:00:00Z", result:"ok", sha:$s, reason:"", repo:"sample"}' \
    >> "$ST/cards.jsonl"
  printf 'one' > "$STUB/ap-mode"
  p1=$(loop testaction concurrency-audit --preview) || fail "landed-filed preview failed"
  pid=$(jq -r .previewId <<<"$p1")
  [ "$(jq -r '.findings[0].status' "$ST/testactions/concurrency/findings.json")" = Filed ] || fail "preview mutated findings.json"
  scans_before=$(wc -l < "$STUB/scan.log")
  jbefore=$(wc -l < "$STUB/judge.log")
  rid=$(loop testaction concurrency-audit --preview-id "$pid" 2>"$STUB/err") || fail "landed-filed launch failed: $(cat "$STUB/err")"
  [[ $rid =~ ^[0-9a-f]{12}$ ]] || fail "unexpected run id: $rid"
  # wait_until: real background ca_run consumes preview, calls ca_land, runs fake judge, and finishes record.
  wait_until "s=\$(jq -r .state \"$ST/testactions/$rid.json\" 2>/dev/null); [ -n \"\$s\" ] && [ \"\$s\" != queued ] && [ \"\$s\" != running ]" "cat '$ST/testactions/$rid.json'" \
    || fail "landed-filed audit did not end: $(cat "$ST/testactions/$rid.json")"
  jq -e --arg pid "$pid" '.previewId == $pid and .state == "done"' "$ST/testactions/$rid.json" >/dev/null \
    || fail "landed-filed preview wrongly rejected or failed: $(cat "$ST/testactions/$rid.json")"
  [ "$(jq -r '.findings[0].status' "$ST/testactions/concurrency/findings.json")" = Landed ] || fail "ca_land did not update Filed to Landed"
  [ "$(jq -r '.findings[0].landedSha' "$ST/testactions/concurrency/findings.json")" = "$head_sha" ] || fail "ca_land did not record landedSha"
  [ "$(wc -l < "$STUB/judge.log")" -eq $((jbefore + 1)) ] || fail "expected 1 fake-judge call for landed-filed confirm, got $(wc -l < "$STUB/judge.log")"
  [ "$(wc -l < "$STUB/scan.log")" -eq "$scans_before" ] || fail "duplicate scan during landed-filed preview launch"
  [ ! -e "$ST/testactions/concurrency/previews/$pid.json" ] || fail "consumed preview should be removed"

  # 10. E1/E4: concurrent ca_restore holding $CA_LOCK when ca_preview_use starts (after ca_land) must serialize the check
  # behind restore so the audit sees the updated exclusion digest and refuses the stale preview instead of copying old exclusions.
  local e1d="$STUB/e1" p_dis="missing-timeout:00000000000000aa" p_filed="missing-timeout:00000000000000ff"
  rm -rf "$e1d" "$T/$CASE/ev" "$ST/testactions/concurrency/previews"
  mkdir -p "$e1d"
  jq -cn --arg pd "$p_dis" --arg pf "$p_filed" '{version:1, watermarkSha:null, lastScanId:null, lastScanAt:null, lastCoverage:null,
    findings:[
      {pairId:$pd, status:"Dismissed", filedIssue:null, filedIssues:[], writtenAt:"2027-01-01T00:00:00Z",
       dismissReason:"old", dismissedAt:"2027-01-01T00:00:00Z", restoredAt:null, landedSha:null, landedAt:null,
       verifiedSha:null, verifiedAt:null, verifyReason:null},
      {pairId:$pf, status:"Filed", filedIssue:7, filedIssues:[7], writtenAt:"2027-01-01T00:00:00Z",
       dismissReason:null, dismissedAt:null, restoredAt:null, landedSha:null, landedAt:null,
       verifiedSha:null, verifiedAt:null, verifyReason:null}]}' \
    > "$ST/testactions/concurrency/findings.json"
  printf 'one' > "$STUB/ap-mode"
  p1=$(loop testaction concurrency-audit --preview) || fail "e1 preview failed"
  pid=$(jq -r .previewId <<<"$p1")
  jbefore=$(wc -l < "$STUB/judge.log")
  fx_in '
    T='"$(printf '%q' "$T")"' CASE='"$(printf '%q' "$CASE")"'
    e1d='"$(printf '%q' "$e1d")"'
    pid='"$(printf '%q' "$pid")"'
    p_dis='"$(printf '%q' "$p_dis")"'
    rlim='"$(printf '%q' "$w2_lim")"'
    declare -gA EV_FD=()
    '"$(declare -f ev_pipe ev_open ev_signal ev_wait)"'
    . "'"$SRC"'/lib/testdebug.sh" && . "'"$SRC"'/lib/testaction.sh" && . "'"$SRC"'/lib/codeaudit.sh" && ca_spec concurrency-audit || exit 1
    ev_open e1held && ev_open e1go || exit 1
    taask() { :; }
    taqueue() { :; }
    rid_before=$(ls -1 "$TESTACTS"/*.json 2>/dev/null | sort)
    ca_audit --preview-id "$pid" || exit 1
    rid_file=$(comm -13 <(printf "%s\n" "$rid_before") <(ls -1 "$TESTACTS"/*.json | sort) | sed -n "1p")
    [ -n "$rid_file" ] || exit 1
    rid=$(basename "$rid_file" .json)
    printf "%s" "$rid" > "$e1d/rid"
    rec=$(cat "$rid_file")
    eval "e1_taput() $(declare -f taput | sed 1d)"
    eval "e1_ca_preview_use() $(declare -f ca_preview_use | sed 1d)"
    ca_preview_use() {
      (
        taput() { ev_signal e1held && ev_wait e1go "$rlim" || exit 1; e1_taput "$@"; }
        ca_restore restore "$p_dis" > "$e1d/restore.out" 2>&1
      ) & rpid=$!
      ev_wait e1held "$rlim" || { kill "$rpid" 2>/dev/null || true; wait "$rpid" 2>/dev/null || true; exit 1; }
      : > "$e1d/armed"
      e1_ca_preview_use "$@"
    }
    flock() {
      if [[ ${FUNCNAME[1]:-} == e1_ca_preview_use ]] && rm "$e1d/armed" 2>/dev/null; then
        ev_signal e1go
      fi
      command flock "$@"
    }
    ca_run "$rec" "$e1d/wt"
    wait "$rpid"
  '
  [ "$RC" = 0 ] || fail "e1 race scenario failed (rc=$RC): $(cat "$T/$CASE/run.out" "$e1d/restore.out" 2>/dev/null)"
  rid=$(cat "$e1d/rid")
  [ "$(jq -r --arg p "$p_dis" 'first(.findings[] | select(.pairId == $p) | .status)' "$ST/testactions/concurrency/findings.json")" = Open ] \
    || fail "ca_restore did not reopen $p_dis"
  jq -e --arg pid "$pid" '.previewId == $pid and .state == "failed" and (.reason | contains("is stale (findings store changed)"))' "$ST/testactions/$rid.json" >/dev/null \
    || fail "e1 audit launched with stale exclusions instead of waiting for ca_restore: $(cat "$ST/testactions/$rid.json")"
  [ "$(wc -l < "$STUB/judge.log")" -eq "$jbefore" ] || fail "judge ran with stale exclusions omitting restored $p_dis"
  [ -f "$ST/testactions/concurrency/previews/$pid.json" ] || fail "refused stale preview should not be consumed"
  rm -rf "$e1d"

  # 11. E3: a findings.lock error during preview confirmation must report the lock error, not tell the user to prepare another preview.
  rm -rf "$ST/testactions/concurrency/previews" "$ST/testactions/concurrency/findings.lock"
  mkdir -p "$ST/testactions/concurrency/findings.lock"
  p1=$(loop testaction concurrency-audit --preview) || fail "e3 lock-error preview failed"
  pid=$(jq -r .previewId <<<"$p1")
  jbefore=$(wc -l < "$STUB/judge.log")
  rid=$(loop testaction concurrency-audit --preview-id "$pid" 2>"$STUB/err") || fail "e3 lock-error launch failed: $(cat "$STUB/err")"
  # wait_until: real background ca_run attempts to lock findings.lock and records the failure reason.
  wait_until "s=\$(jq -r .state \"$ST/testactions/$rid.json\" 2>/dev/null); [ -n \"\$s\" ] && [ \"\$s\" != queued ] && [ \"\$s\" != running ]" "cat '$ST/testactions/$rid.json'" \
    || fail "e3 lock-error audit did not end: $(cat "$ST/testactions/$rid.json")"
  jq -e --arg pid "$pid" '.previewId == $pid and .state == "failed" and (.reason | contains("Cannot lock the Concurrency findings store")) and (.reason | contains("stale or missing") | not)' "$ST/testactions/$rid.json" >/dev/null \
    || fail "e3 lock error reported wrong reason: $(cat "$ST/testactions/$rid.json")"
  [ "$(wc -l < "$STUB/judge.log")" -eq "$jbefore" ] || fail "judge ran despite findings.lock error"
  [ -f "$ST/testactions/concurrency/previews/$pid.json" ] || fail "preview should stay when findings.lock fails"
  rmdir "$ST/testactions/concurrency/findings.lock"
}

# Bug it catches (#4972 Design, E3, E5, E8): Commit Patterns preview must not call psland() or mutate patterns.json,
# must reuse valid previews on repeated calls, must invalidate stale --since Nd previews when commits age out,
# must refuse stale --preview-id after psland updates a newly landed pattern, and must launch through the real
# testaction -> taask -> psfacts -> fake judge path with zero duplicate scan when still valid.
t_auditpreviewpatterns() {
  tcsetup
  loop control tests claude claude-sonnet-4-6 medium >/dev/null || fail "Tests seat"
  ap_setup_fake_tools
  mkdir -p "$R/src"
  local t_old t_new py real_git
  t_old=$(date -u -d '20 hours ago' '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date -u -v-20H '+%Y-%m-%dT%H:%M:%SZ')
  t_new=$(date -u -d '1 hour ago' '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date -u -v-1H '+%Y-%m-%dT%H:%M:%SZ')
  printf 'x = 1\n' > "$R/src/a.py"
  git -C "$R" add src && GIT_AUTHOR_DATE="$t_old" GIT_COMMITTER_DATE="$t_old" git -C "$R" commit -qm "fix: first commit" || fail "commit 1"
  printf 'x = 2\n' > "$R/src/a.py"
  git -C "$R" add src && GIT_AUTHOR_DATE="$t_new" GIT_COMMITTER_DATE="$t_new" git -C "$R" commit -qm "fix: second commit" || fail "commit 2"

  # Count real commitaudit.py invocations and support advancing the relative --since cutoff for E5.
  py=$(command -v python3)
  cat > "$STUB/python3" <<EOF
#!/usr/bin/env bash
for arg in "\$@"; do
  if [[ "\$arg" == */commitaudit.py && " \$* " != *" --similar "* ]]; then
    echo "pscan: \$*" >> "$STUB/pscan.log"
    break
  fi
done
exec "$py" "\$@"
EOF
  chmod +x "$STUB/python3" || fail "python3 pattern wrapper"
  real_git=$(command -v git)
  cat > "$STUB/git" <<EOF
#!/usr/bin/env bash
if [ -e "$STUB/shift-since" ] && [[ " \$* " == *" rev-parse --since="* ]]; then
  echo "--max-age=$(date -u -d '10 hours ago' '+%s' 2>/dev/null || date -u -v-10H '+%s')"
  exit 0
fi
exec "$real_git" "\$@"
EOF
  chmod +x "$STUB/git" || fail "git cutoff wrapper"

  : > "$STUB/judge.log"
  : > "$STUB/pscan.log"
  local pv pid pv2 rid rec scans_before p1 p2
  pv=$(loop testaction pattern-scan --preview --source commits --since all 2>"$STUB/perr") || fail "pattern preview failed: $(cat "$STUB/perr")"
  jq -e '.action == "pattern-scan" and .coverage.batchCount >= 1 and .coverage.scannedCommits >= 2 and .reused == false and .cost.state == "unknown" and .cost.usd == null' <<<"$pv" >/dev/null \
    || fail "bad pattern preview=$pv"
  pid=$(jq -r .previewId <<<"$pv")
  [ ! -e "$ST/testactions/patterns.json" ] || fail "patterns.json created during preview"
  [ "$(find "$ST/testactions" -maxdepth 1 -name "*.json" | wc -l)" -eq 0 ] || fail "action record created during pattern preview"
  [ "$(wc -l < "$STUB/judge.log")" -eq 0 ] || fail "judge ran during pattern preview"
  [ "$(wc -l < "$STUB/pscan.log")" -eq 1 ] || fail "expected 1 pattern scan"

  pv2=$(loop testaction pattern-scan --preview --source commits --since all) || fail "repeat pattern preview failed"
  jq -e --arg pid "$pid" '.previewId == $pid and .reused == true' <<<"$pv2" >/dev/null || fail "expected pattern preview reuse: $pv2"
  [ "$(wc -l < "$STUB/pscan.log")" -eq 1 ] || fail "duplicate pattern scan on cache hit"

  if loop testaction pattern-scan --preview-id "$pid" --source commits --since all --model claude:claude-opus-4-6:high >/dev/null 2>"$STUB/err"; then
    fail "expected stale pattern preview refusal"
  fi
  grep -q "model or effort changed" "$STUB/err" || fail "wrong pattern err: $(cat "$STUB/err")"

  # E8: valid --preview-id launches through real testaction -> taask -> psfacts -> fake judge with NO duplicate scan.
  scans_before=$(wc -l < "$STUB/pscan.log")
  rid=$(loop testaction pattern-scan --preview-id "$pid" --source commits --since all 2>"$STUB/err") || fail "pattern launch failed: $(cat "$STUB/err")"
  [[ $rid =~ ^[0-9a-f]{12}$ ]] || fail "unexpected pattern run id: $rid"
  # wait_until: real background pattern-scan runs fake judge and finishes action record.
  wait_until "s=\$(jq -r .state \"$ST/testactions/$rid.json\" 2>/dev/null); [ -n \"\$s\" ] && [ \"\$s\" != queued ] && [ \"\$s\" != running ]" "cat '$ST/testactions/$rid.json'" \
    || fail "confirmed pattern scan did not end: $(cat "$ST/testactions/$rid.json")"
  [ "$(jq -r .state "$ST/testactions/$rid.json")" = done ] || fail "confirmed pattern scan did not finish done: $(cat "$ST/testactions/$rid.json")"
  [ "$(wc -l < "$STUB/judge.log")" -ge 1 ] || fail "fake judge did not run for confirmed pattern scan"
  [ "$(wc -l < "$STUB/pscan.log")" -eq "$scans_before" ] || fail "duplicate scan during pattern preview reuse"
  [ -f "$ST/testactions/$rid.facts" ] && [ -f "$ST/testactions/$rid.pages" ] && [ -f "$ST/testactions/$rid.shas" ] || fail "missing copied pattern files"
  [ ! -e "$ST/testactions/patterns/previews/$pid.json" ] || fail "consumed pattern preview left behind"

  # E5: relative --since 1d invalidates cached preview when a commit ages out of the window.
  rm -f "$STUB/shift-since"
  p1=$(loop testaction pattern-scan --preview --source commits --since 1d) || fail "1d preview 1 failed"
  local pid1 c1
  pid1=$(jq -r .previewId <<<"$p1")
  c1=$(jq -r .coverage.scannedCommits <<<"$p1")
  [ "$c1" -ge 2 ] || fail "expected >=2 commits inside 1d: $p1"
  : > "$STUB/shift-since"
  if loop testaction pattern-scan --preview-id "$pid1" --source commits --since 1d >/dev/null 2>"$STUB/err"; then
    fail "expected stale 1d preview refusal after commit aged out"
  fi
  grep -q "relative time window shifted" "$STUB/err" || fail "wrong 1d err: $(cat "$STUB/err")"
  p2=$(loop testaction pattern-scan --preview --source commits --since 1d) || fail "1d preview 2 failed"
  jq -e --arg old "$pid1" --argjson before "$c1" '.previewId != $old and .reused == false and .coverage.scannedCommits < $before and .coverage.scannedCommits == 1' <<<"$p2" >/dev/null \
    || fail "expected fresh reduced preview (before=$c1) after cutoff shift: $p2"
  rm -f "$STUB/shift-since"

  # E3: newly landed pattern card makes preview stale once psland updates patterns.json on confirm.
  local head_sha jbefore out
  head_sha=$(git -C "$R" rev-parse HEAD)
  jq -cn '{watermarkSha:null, lastScanId:null, lastScanAt:null,
    patterns:[{id:"p-land", tier:"LINT", severity:"P1", summary:"s", target:"src/a.py", signature:null,
      match:null, matchGlob:null, area:null, baselinePerWeek:1, status:"filed", dismissReason:null,
      closedReason:null, closedAt:null, filedIssue:7, filedIssues:[7], filedEvidence:[], landedSha:null,
      afterPerWeek:null, signatureKnown:null, healIds:[], baselineHealsPerWeek:null, afterHealsPerWeek:null}]}' \
    > "$ST/testactions/patterns.json"
  jq -cn --arg s "$head_sha" '{card:"c-land-7", issue:7, step:"landed", time:"2027-01-02T00:00:00Z", result:"ok", sha:$s, reason:"", repo:"sample"}' \
    >> "$ST/cards.jsonl"
  jbefore=$(wc -l < "$STUB/judge.log")
  pv=$(loop testaction pattern-scan --preview --source commits --since all) || fail "e3 preview failed"
  pid=$(jq -r .previewId <<<"$pv")
  [ "$(jq -r '.patterns[0].status' "$ST/testactions/patterns.json")" = filed ] || fail "preview mutated patterns.json"
  if out=$(loop testaction pattern-scan --preview-id "$pid" --source commits --since all 2>&1); then
    fail "expected stale landed preview to fail start: $out"
  fi
  grep -q "is stale or missing" <<<"$out" || fail "wrong e3 refusal: $out"
  [ "$(jq -r '.patterns[0].status' "$ST/testactions/patterns.json")" = landed ] || fail "psland did not update patterns.json"
  [ "$(wc -l < "$STUB/judge.log")" -eq "$jbefore" ] || fail "judge ran on stale preview omitting newly landed pattern"
  # A fresh preview now excludes p-land from known topics and puts it in landed.
  pv2=$(loop testaction pattern-scan --preview --source commits --since all) || fail "e3 fresh preview failed"
  pid=$(jq -r .previewId <<<"$pv2")
  jq -e 'all(.known[]; .id != "p-land")' "$ST/testactions/patterns/previews/$pid.topics" >/dev/null \
    || fail "newly landed pattern still in known topics"
  jq -e 'any(.[]; .id == "p-land")' "$ST/testactions/patterns/previews/$pid.landed" >/dev/null \
    || fail "newly landed pattern missing from landed list"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh"

opfixture() {
  tcsetup
  # A copied checkout must accept writes and the file runner must inherit a test slot.
  tune --arg cmd 'test -n "$CONVEYOR_TEST_SLOT" && echo profile >> f.test.sh && printf "TESTRUN sec\t%s\t9.5\t3.2\n"' '.test.fileCommand = $cmd'
  git -C "$R" add -f .conveyor/project.json && git -C "$R" commit -qm profile || fail "profile command"
  loop control tests claude m medium >/dev/null || fail "Tests seat"
}

# Keep the real queue, profiler and record writes. Provide deterministic model answers.
opfixture_run() {
  fx_in '
    . "$HERE/lib/testdebug.sh" && . "$HERE/lib/suiteplan.sh" && . "$HERE/lib/optimizeplan.sh" && . "$HERE/lib/codeaudit.sh" || exit 1
    tasess() {
      grep -qx "echo slow" "$5/f.test.sh" && ! grep -q profile "$5/f.test.sh" || { rc=1; return; }
      printf "%s %s\n" "$1" "$2" >> "$STUB/calls"
      printf "%s\n" "$6" >> "$STUB/prompts"
      if [ -p "$STUB/clock" ]; then
        exec 7<>"$STUB/clock"
        read -r -t "${10}" -u 7 ignored
      fi
      if [ "$1" = codex ]; then
        echo "CHALLENGE: {\"disposition\":\"REVISE\",\"objections\":[\"avoid nested lock\"]}"
      elif [[ $6 == *g.test.sh* ]]; then
        echo "PLAN: {\"verdict\":\"KEEP\",\"slowOnPurpose\":\"needs the real timeout\"}"
      else
        echo "PLAN: {\"verdict\":\"OPTIMIZE\",\"rootCause\":\"f.test.sh:1 setup\",\"levers\":[\"reuse setup\"],\"permittedHelpers\":[\"a.txt\"],\"expectedSavings\":{\"cpu\":\"1-2 s\",\"wall\":\"3-4 s\"},\"invariants\":[\"keep both checks\"]}"
      fi >> "$7"
    }
    '"$1"
  [ "$RC" = 0 ] || fail "optimize action failed ($RC): $(cat "$T/$CASE/run.out"; tail -n 4 "$ST/testactions/"*.err)"
}

# A plan must reach the card intact once, with a different challenger, and never file by itself.
t_opchallenge() {
  local id ta out prompt
  opfixture
  # A private pool exposes a missing slot acquisition even inside the engine test runner.
  opfixture_run 'unset CONVEYOR_TEST_SLOT; export CONVEYOR_TEST_POOL=1:$STUB/pool
    testaction optimize f.test.sh || exit 1; wait'
  id=$(cat "$T/$CASE/run.out") ta=$ST/testactions
  # Missing case times alone must not stop a plan backed by a cost in the code.
  prompt=$(sed '/^Profile:/q' "$STUB/prompts")
  [[ $prompt == *"A file-only profile is enough for OPTIMIZE when the code shows a cost at a specific file:line"* &&
     $prompt == *"Use INCONCLUSIVE only if the code shows no such cost or the run failed"* &&
     $prompt == *"Missing case times alone do not justify INCONCLUSIVE"* ]] ||
    fail "planner lacks file-only evidence or verdict rules: $prompt"
  [ "$(cat "$STUB/calls")" = $'claude m\ncodex x' ] && grep -q '"fileCpu":3.2' "$STUB/prompts" &&
    grep -q 'median wall time' "$STUB/prompts" && grep -q 'small gain' "$STUB/prompts" &&
    jq -e --arg sha "$(git -C "$R" rev-parse HEAD)" '.state == "done" and .sha == $sha and .profile.sha == $sha
      and .profile.fileSec == 9.5 and .profile.confidence == "file-only" and .verdict == "OPTIMIZE"
      and .challengerNotes.disposition == "REVISE"' "$ta/$id.json" >/dev/null ||
    fail "wrong seats, proof rule, plan or revision: $id $(cat "$ta/$id.json" "$ta/$id.err")"
  [ ! -e "$(nicards)" ] && [ ! -e "$STUB/filed" ] || fail "planning filed a card"
  opfixture_run 'testaction optimize f.test.sh || exit 1; wait'
  [ "$(cat "$T/$CASE/run.out")" = "$id" ] && [ "$(wc -l < "$STUB/calls")" -eq 2 ] ||
    fail "asking again ran new sessions for an unbuilt plan"
  out=$(loop optimize-plan build "$id" 2>&1) || fail "build failed: $out"
  jq -e --slurpfile plan "$ta/$id.json" '.cards | length == 1 and .[0].title == "Optimize the test file f.test.sh"
    and ((.[0].body | split("\n\n")[1] | fromjson) == ($plan[0] | {sha,profile,rootCause,levers,permittedHelpers,expectedSavings,invariants,challengerNotes}))' \
    "$(nicards)" >/dev/null || fail "card lost the challenged plan"
  if loop optimize-plan build "$id" >/dev/null 2>&1; then fail "filed twice"; fi
}

# KEEP must stop before the challenger and avoid another profile at the same revision.
t_opkeep() {
  local id
  opfixture
  opfixture_run 'testaction optimize g.test.sh || exit 1; wait'
  id=$(cat "$T/$CASE/run.out")
  [ "$(loop testaction optimize g.test.sh)" = "$id" ] && [ "$(cat "$STUB/calls")" = 'claude m' ] &&
    jq -e '.state == "done" and .verdict == "KEEP" and .slowOnPurpose == "needs the real timeout"' "$ST/testactions/$id.json" >/dev/null &&
    [ ! -e "$(nicards)" ] && [ ! -e "$STUB/filed" ] || fail "KEEP called a challenger, lost its reason or filed: $id"
}

# A target edit after planning must prevent the old plan from filing.
t_opstale() {
  local id out
  opfixture
  opfixture_run 'testaction optimize f.test.sh || exit 1; wait'
  id=$(cat "$T/$CASE/run.out")
  echo changed >> "$R/f.test.sh"
  git -C "$R" commit -qm changed -- f.test.sh || fail "advance main"
  if out=$(loop optimize-plan build "$id" 2>&1); then fail "built a stale plan"; fi
  [[ $out == *"stale plan"* ]] && [ ! -e "$(nicards)" ] && [ ! -e "$STUB/filed" ] || fail "wrong stale refusal: $out"
}

# An incomplete seat reply must fail through seat() before the action can be queued.
t_opseat() {
  opfixture
  opfixture_run 'seatpy() { printf "bad\\0"; }
    if testaction optimize f.test.sh 2>"$STUB/why"; then exit 1; fi
    grep -q "gave 1 parts, not 5" "$STUB/why"'
}

# A multiline setup failure must keep the command and npm error in the action reason.
t_opsetupreason() {
  opfixture
  tune '.worktree.setup = "npm ci"'
  opfixture_run 'npm() { printf "%s\n" one two three four five "npm error offline" >&2; return 1; }
    export -f npm
    testaction optimize f.test.sh || exit 1; wait'
  local record
  record=$ST/testactions/$(cat "$T/$CASE/run.out").json
  jq -e '.state == "failed" and (.reason | contains("worktree.setup (npm ci)") and contains("npm error offline")
    and (contains("caseprofile failed") | not))' "$record" ||
    fail "lost setup failure: $(jq .reason "$record")"
}

# A proposer that uses the rest of the action budget must not start a fresh challenger budget.
t_opdeadline() {
  opfixture
  mkfifo "$STUB/clock" || fail "deadline barrier"
  opfixture_run 'TESTACTION_TIMEOUT=4
    testaction optimize f.test.sh || exit 1; wait
    jq -e ".state == \"timed out\"" "$TESTACTS"/*.json'
  [ "$(cat "$STUB/calls")" = "claude m" ] || fail "proposer did not consume the shared deadline"
}

# Cached KEEP and old CPU must not displace recent work. Only confirmed helper causes can group files.
# While setup blocks, a second queue user must be able to cancel waiting work and the running plan.
t_opbulkstop() {
  local n
  opfixture
  for n in {1..6}; do echo test > "$R/$n.test.sh"; done
  git -C "$R" add -- '*.test.sh' && git -C "$R" commit -qm batch || fail "batch files"
  echo '{"time":"2026-11-02T00:00:00Z","files":{"g.test.sh":{"cpu":50},"6.test.sh":{"cpu":25},"5.test.sh":{"cpu":12},"4.test.sh":{"cpu":10},"3.test.sh":{"cpu":8},"2.test.sh":{"cpu":6}}}' >> "$ST/suiteruns.jsonl"
  echo '{"time":"2026-08-02T00:00:00Z","files":{"1.test.sh":{"cpu":100}}}' >> "$ST/suiteruns.jsonl"
  mkdir -p "$ST/testactions"
  jq -cn --arg sha "$(git -C "$R" rev-parse HEAD)" '
    {sha:$sha,action:"optimize",state:"done"} +
    ({file:"g.test.sh",verdict:"KEEP",id:"cccccccccccc"},
     {file:("6.test.sh","5.test.sh"),verdict:"INCONCLUSIVE",rootCause:"Unknown: no evidence"},
     {file:("4.test.sh","3.test.sh"),verdict:"OPTIMIZE",built:"2026-11-02T00:00:00Z",rootCause:"a.txt:1 setup",permittedHelpers:["a.txt"]})' > "$ST/testactions/history.json"
  mkfifo "$STUB/block" "$STUB/ready" || fail "setup barrier"
  opfixture_run '
    export CONVEYOR_NOW=1793664000
    deps() { echo ready > "$STUB/ready"; read -r -t 30 ignored <>"$STUB/block"; }
    exec 6<>"$STUB/ready"
    testaction optimize-bulk {1..6}.test.sh f.test.sh g.test.sh 6.test.sh > "$STUB/ids" 2>"$STUB/messages" || exit 1
    read -r -t 10 -u 6 ready || exit 2
    mapfile -t ids < "$STUB/ids"
    [[ ${ids[0]} == cccccccccccc ]] && grep -q "skipped 3.test.sh.*a.txt" "$STUB/messages" || exit 3
    jq -s -e "map(select(.state != \"done\")) | sort_by(.asked) | map(.file) == [\"f.test.sh\",\"6.test.sh\",\"5.test.sh\",\"4.test.sh\",\"2.test.sh\"]
      and .[0].state == \"running\" and all(.[1:][]; .state == \"queued\")" "$TESTACTS"/*.json || exit 4
    for id in "${ids[@]:2}" "${ids[1]}"; do testaction optimize stop "$id" || exit 5; done
    wait
    jq -se "map(select(.state != \"done\")) | length == 5 and all(.[]; .state == \"stopped\")" "$TESTACTS"/*.json'
  [ ! -e "$STUB/calls" ] && [ ! -e "$(nicards)" ] && [ ! -e "$STUB/filed" ] || fail "bulk stop started a model or filed"
}

# Bug it catches (#4530): tasess() appended mixed-model events into one file and wrote no testactions-spend.jsonl
# record, hiding proposer/challenger, failed, and stopped test-action spend from build_host_cost().
t_opspend() {
  local id
  opfixture
  loop control tests claude claude-sonnet-5-6 medium >/dev/null || fail "Tests seat"
  loop control reviewer codex gpt-6.2-sol medium >/dev/null || fail "Reviewer seat"
  # Shared claude stub handles stream-json with usage via $STUB/claude-usage; codex needs debug models + agent_message.
  printf '%s\n' \
    '{"type":"result","is_error":false,"subtype":"success","result":"ok","num_turns":1,"usage":{"input_tokens":1000,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":200},"modelUsage":{"claude-sonnet-5-6":{"inputTokens":1000,"cacheCreationInputTokens":0,"cacheReadInputTokens":0,"outputTokens":200}}}' \
    '{"type":"assistant","message":{"id":"m1","model":"claude-sonnet-5-6","content":[{"type":"text","text":"PLAN: {\"verdict\":\"OPTIMIZE\",\"rootCause\":\"f.test.sh:1 setup\",\"levers\":[\"reuse setup\"],\"permittedHelpers\":[\"a.txt\"],\"expectedSavings\":{\"cpu\":\"1-2 s\",\"wall\":\"3-4 s\"},\"invariants\":[\"keep both checks\"]}"}]}}' \
    > "$STUB/claude-usage"
  : > "$STUB/build"
  printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' \
    'if [ "${1:-}" = debug ]; then echo "{\"models\":[{\"slug\":\"gpt-6.2-sol\",\"visibility\":\"list\"}]}"; exit 0; fi' \
    'if [ "${1:-}" = exec ]; then' \
    '  echo "{\"type\":\"item.completed\",\"item\":{\"type\":\"agent_message\",\"text\":\"CHALLENGE: {\\\"disposition\\\":\\\"APPROVE\\\",\\\"objections\\\":[]}\"}}"' \
    '  echo "{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":500,\"cached_input_tokens\":100,\"output_tokens\":50}}"' \
    'fi' \
    > "$STUB/codex" && chmod +x "$STUB/codex" # stub: shared codex stub fails debug models and cannot emit agent_message
  fx_in 'unset CONVEYOR_TEST_SLOT; export CONVEYOR_TEST_POOL=1:$STUB/pool
    . "$HERE/lib/testdebug.sh" && . "$HERE/lib/suiteplan.sh" && . "$HERE/lib/optimizeplan.sh" && . "$HERE/lib/codeaudit.sh" || exit 1
    testaction optimize f.test.sh || exit 1; wait'
  id=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ "$(jq -r .state "$ST/testactions/$id.json")" = done ] \
    || fail "optimize with real tasess() failed (rc $RC): $(cat "$T/$CASE/run.out" "$ST/testactions/$id.json" "$ST/testactions/$id.err" 2>/dev/null)"
  jq -se 'length == 2
    and .[0].step.step == "judge" and .[0].step.of == "optimize.proposer" and .[0].step.cli == "claude" and .[0].step.model == "claude-sonnet-5-6" and .[0].step.usage.output == 200 and .[0].usd > 0
    and .[1].step.step == "judge" and .[1].step.of == "optimize.challenger" and .[1].step.cli == "codex" and .[1].step.model == "gpt-6.2-sol" and .[1].step.usage.output == 50 and .[1].usd > 0' \
    "$ST/testactions-spend.jsonl" >/dev/null \
    || fail "optimize did not meter proposer and challenger separately: $(cat "$ST/testactions-spend.jsonl" 2>/dev/null)"
  # Failed and TERM-stopped tasess() invocations must still record one line each.
  mkfifo "$STUB/ready" "$STUB/hold" || fail "stop barrier"
  printf '%s\n' '#!/usr/bin/env bash' 'cat >/dev/null' \
    'if [ "${FAIL_MODE:-}" = stop ]; then' \
    '  echo "{\"type\":\"assistant\",\"message\":{\"id\":\"m2\",\"model\":\"claude-sonnet-5-6\",\"usage\":{\"input_tokens\":50,\"cache_creation_input_tokens\":0,\"cache_read_input_tokens\":0,\"output_tokens\":10},\"content\":[]}}"' \
    '  echo ready > "$STUB/ready"; read -r < "$STUB/hold"; exit 143' \
    'fi' \
    'exit 1' \
    > "$STUB/claude" && chmod +x "$STUB/claude" # stub: emits partial stream-json then waits on FIFO until TERM
  fx_in 'mkdir -p "$STUB/ta"
    how=judge stopped="" tasess claude claude-sonnet-5-6 medium "" "$R" q "$STUB/ta/f.txt" "$STUB/ta/f.ev" "$STUB/ta/f.err" 30
    [ "$rc" = 1 ] || exit 2
    ( trap "stopped=1" TERM; FAIL_MODE=stop how=explain stopped="" tasess claude claude-sonnet-5-6 medium "" "$R" q "$STUB/ta/s.txt" "$STUB/ta/s.ev" "$STUB/ta/s.err" 30 ) &
    tp=$!
    exec 6<>"$STUB/ready"; read -r -t 10 -u 6 _ || { kill -KILL "$tp" 2>/dev/null; exit 3; }
    kill -TERM "$tp"
    wait "$tp"'
  [ "$RC" = 0 ] && jq -se 'length == 4
    and .[2].step.of == "judge" and (.[2].step.unread | type == "string") and .[2].usd == null
    and .[3].step.of == "explain" and .[3].step.usage.output == 10 and .[3].usd > 0' \
    "$ST/testactions-spend.jsonl" >/dev/null \
    || fail "failed or stopped tasess() lost spend line (rc $RC): $(cat "$ST/testactions-spend.jsonl" "$T/$CASE/run.out" 2>/dev/null)"
}

# Bug: unrelated main commits invalidated cached plans while target/helper edits did not, and legacy/malformed blobs misbehaved.
t_opblobs() {
  local fid gid fid2 fid3 gid2 ta head fblob ablob gblob out
  opfixture
  opfixture_run 'testaction optimize f.test.sh || exit 1; wait'
  fid=$(cat "$T/$CASE/run.out")
  opfixture_run 'testaction optimize g.test.sh || exit 1; wait'
  gid=$(cat "$T/$CASE/run.out")
  ta=$ST/testactions
  fblob=$(git -C "$R" rev-parse HEAD:f.test.sh)
  ablob=$(git -C "$R" rev-parse HEAD:a.txt)
  gblob=$(git -C "$R" rev-parse HEAD:g.test.sh)
  jq -e --arg fb "$fblob" --arg ab "$ablob" '.blobs == {"f.test.sh": $fb, "a.txt": $ab}' "$ta/$fid.json" >/dev/null ||
    fail "OPTIMIZE plan missing target/helper blobs: $(cat "$ta/$fid.json")"
  jq -e --arg gb "$gblob" '.blobs == {"g.test.sh": $gb}' "$ta/$gid.json" >/dev/null ||
    fail "KEEP plan missing target blob: $(cat "$ta/$gid.json")"
  # Unrelated commit advances main: both opask() and opbuild() must reuse the plans with zero new LLM calls.
  echo unrelated > "$R/other.txt"
  git -C "$R" add other.txt && git -C "$R" commit -qm unrelated || fail "unrelated commit"
  opfixture_run 'testaction optimize f.test.sh || exit 1; testaction optimize g.test.sh || exit 1; wait'
  [ "$(cat "$T/$CASE/run.out")" = "$fid"$'\n'"$gid" ] && [ "$(wc -l < "$STUB/calls")" -eq 3 ] ||
    fail "unrelated commit invalidated cached plans: $(cat "$T/$CASE/run.out") calls=$(wc -l < "$STUB/calls")"
  out=$(loop optimize-plan build "$fid" 2>&1) || fail "opbuild rejected plan after unrelated commit: $out"
  # Helper edit invalidates an OPTIMIZE plan.
  echo helper-edit >> "$R/a.txt"
  git -C "$R" commit -qm helper-edit -- a.txt || fail "helper commit"
  opfixture_run 'testaction optimize f.test.sh || exit 1; wait'
  fid2=$(cat "$T/$CASE/run.out")
  [ "$fid2" != "$fid" ] || fail "helper edit did not invalidate cached plan"
  echo helper-edit-2 >> "$R/a.txt"
  git -C "$R" commit -qm helper-edit-2 -- a.txt || fail "helper commit 2"
  if out=$(loop optimize-plan build "$fid2" 2>&1); then fail "opbuild built plan after helper edit"; fi
  [[ $out == *"stale plan"* ]] || fail "wrong stale refusal after helper edit: $out"
  # Target edit invalidates both OPTIMIZE and KEEP plans.
  opfixture_run 'testaction optimize f.test.sh || exit 1; wait'
  fid3=$(cat "$T/$CASE/run.out")
  echo target-edit >> "$R/g.test.sh"
  git -C "$R" commit -qm target-edit -- g.test.sh || fail "target commit"
  opfixture_run 'testaction optimize g.test.sh || exit 1; wait'
  gid2=$(cat "$T/$CASE/run.out")
  [ "$gid2" != "$gid" ] || fail "target edit did not invalidate KEEP plan"
  # Legacy record without blobs falls back to exact commit SHA; malformed blobs object is rejected.
  head=$(git -C "$R" rev-parse HEAD)
  fx_in "$(cat <<EOF
    . "\$HERE/lib/optimizeplan.sh" || exit 1
    leg=\$(jq -c 'del(.blobs) | .sha = "$head"' "$ta/$fid3.json")
    opfresh "\$leg" "$head" || exit 1
    ! opfresh "\$leg" "$(git -C "$R" rev-parse HEAD~1)" || exit 2
    bad=\$(jq -c '.blobs = {}' "$ta/$fid3.json")
    ! opfresh "\$bad" "$head" || exit 3
    miss=\$(jq -c 'del(.blobs["a.txt"])' "$ta/$fid3.json")
    ! opfresh "\$miss" "$head" || exit 4
EOF
)"
  [ "$RC" = 0 ] || fail "legacy/malformed blob check failed ($RC): $(cat "$T/$CASE/run.out")"
}

# Bug: duplicate Optimize actions could be queued or started for a file with an active queued/running action.
t_opdedupe() {
  local n sha dead ta out
  opfixture
  for n in {1..5}; do echo test > "$R/$n.test.sh"; done
  git -C "$R" add -- '*.test.sh' && git -C "$R" commit -qm extra || fail "extra files"
  sha=$(git -C "$R" rev-parse HEAD) ta=$ST/testactions
  mkdir -p "$ta"
  jq -cn --arg sha "$sha" '{id:"111111111111",action:"optimize",file:"f.test.sh",sha:$sha,commit:$sha,state:"queued",asked:1,verdict:null}' > "$ta/111111111111.json"
  # Single request and bulk request both skip f.test.sh without stealing one of the 5 bulk slots.
  opfixture_run '
    TAMAX=0
    out=$(testaction optimize f.test.sh 2>"$STUB/msg1") || exit 1
    [ "$out" = 111111111111 ] && grep -q "skipped f.test.sh.*already queued" "$STUB/msg1" || exit 2
    testaction optimize-bulk f.test.sh {1..5}.test.sh > "$STUB/ids" 2>"$STUB/msg2" || exit 3
    grep -q "skipped f.test.sh.*already queued" "$STUB/msg2" || exit 4
    jq -se "map(select(.file == \"f.test.sh\")) | length == 1" "$TESTACTS"/*.json || exit 5
    jq -se "map(select(.state == \"queued\")) | length == 6" "$TESTACTS"/*.json || exit 6'
  # Live running pid dedupes cleanly.
  jq -c --argjson p "$$" '.state = "running" | .pid = $p' "$ta/111111111111.json" > "$ta/111111111111.json.new" &&
    mv -f "$ta/111111111111.json.new" "$ta/111111111111.json"
  opfixture_run '
    TAMAX=0
    out=$(testaction optimize f.test.sh 2>"$STUB/msg3") || exit 1
    [ "$out" = 111111111111 ] && grep -q "skipped f.test.sh.*already running" "$STUB/msg3" || exit 2'
  # Dead running pid must not wedge the file.
  (exit 0) & dead=$!; wait "$dead"
  jq -c --argjson p "$dead" '.pid = $p' "$ta/111111111111.json" > "$ta/111111111111.json.new" &&
    mv -f "$ta/111111111111.json.new" "$ta/111111111111.json"
  opfixture_run '
    TAMAX=0
    out=$(testaction optimize f.test.sh) || exit 1
    [ "$out" != 111111111111 ] || exit 2'
  # Concurrent taenqueue optimize calls under queue.lock must create only one record for g.test.sh.
  opfixture_run '
    TAMAX=0 cli=claude model=m effort=medium
    ch="{\"agent\":\"codex\",\"model\":\"x\",\"effort\":\"medium\"}"
    sha=$(git -C "$MAIN" rev-parse HEAD)
    taenqueue optimize g.test.sh "$sha" "$ch" false > "$STUB/r1" 2>/dev/null & p1=$!
    taenqueue optimize g.test.sh "$sha" "$ch" false > "$STUB/r2" 2>/dev/null & p2=$!
    wait "$p1" "$p2" || exit 1
    [ "$(cat "$STUB/r1")" = "$(cat "$STUB/r2")" ] || exit 2
    jq -se "map(select(.file == \"g.test.sh\")) | length == 1" "$TESTACTS"/*.json || exit 3'
}

# Bug: bulk oprun() invoked LLMs on sub-1.5 CPU s files with no shared helper, or wrongly skipped null/>=1.5/shared/explicit runs.
t_opcpufloor() {
  local ta id1 id2 id3 id4 id5 id6
  opfixture
  mkdir -p "$R/helpers"
  echo 'echo shared' > "$R/helpers/shared.sh"
  echo 'echo solo' > "$R/helpers/solo.sh"
  echo 'echo null' > "$R/null.test.sh"
  echo 'echo slow' > "$R/slow.test.sh"
  echo 'source helpers/shared.sh' > "$R/h1.test.sh"
  echo 'source helpers/shared.sh' > "$R/h2.test.sh"
  echo 'source helpers/solo.sh' > "$R/solo.test.sh"
  git -C "$R" add helpers/shared.sh helpers/solo.sh null.test.sh slow.test.sh h1.test.sh h2.test.sh solo.test.sh &&
    git -C "$R" commit -qm cpufloor || fail "cpufloor files"
  cat > "$STUB/cpu-cmd" <<EOF
#!/usr/bin/env bash
f=\$1
c=\$(cat "$STUB/cpu-\$f" 2>/dev/null || echo 0.4)
if [ "\$c" != null ]; then printf "TESTRUN sec\t%s\t1.0\t%s\n" "\$f" "\$c"; fi
EOF
  chmod +x "$STUB/cpu-cmd"
  tune --arg cmd "bash $STUB/cpu-cmd" '.test.fileCommand = $cmd'
  git -C "$R" add -f .conveyor/project.json && git -C "$R" commit -qm cpufloor-cmd || fail "cpufloor cmd"
  echo 0.4 > "$STUB/cpu-f.test.sh"
  echo null > "$STUB/cpu-null.test.sh"
  echo 1.5 > "$STUB/cpu-slow.test.sh"
  echo 0.4 > "$STUB/cpu-h1.test.sh"
  echo 0.4 > "$STUB/cpu-solo.test.sh"
  ta=$ST/testactions
  fx_in '
    . "$HERE/lib/testdebug.sh" && . "$HERE/lib/suiteplan.sh" && . "$HERE/lib/optimizeplan.sh" && . "$HERE/lib/codeaudit.sh" || exit 1
    tasess() {
      printf "%s %s\n" "$1" "$2" >> "$STUB/calls"
      echo "PLAN: {\"verdict\":\"KEEP\",\"slowOnPurpose\":\"checked\"}" >> "$7"
    }
    testaction optimize-bulk f.test.sh > "$STUB/id1" || exit 1; wait
    testaction optimize-bulk null.test.sh > "$STUB/id2" || exit 1; wait
    testaction optimize-bulk slow.test.sh > "$STUB/id3" || exit 1; wait
    testaction optimize-bulk h1.test.sh > "$STUB/id4" || exit 1; wait
    testaction optimize-bulk solo.test.sh > "$STUB/id5" || exit 1; wait'
  [ "$RC" = 0 ] || fail "cpufloor bulk runs failed ($RC): $(cat "$T/$CASE/run.out"; tail -n 4 "$ta"/*.err)"
  id1=$(cat "$STUB/id1") id2=$(cat "$STUB/id2") id3=$(cat "$STUB/id3") id4=$(cat "$STUB/id4") id5=$(cat "$STUB/id5")
  jq -e --arg fb "$(git -C "$R" rev-parse HEAD:f.test.sh)" \
    '.state == "done" and .verdict == "KEEP" and .outcome == "too-fast" and (.slowOnPurpose | contains("too-fast")) and .blobs == {"f.test.sh": $fb}' \
    "$ta/$id1.json" >/dev/null || fail "sub-1.5s bulk file did not short-circuit cleanly: $(cat "$ta/$id1.json")"
  jq -e '.state == "done" and .verdict == "KEEP" and .outcome == "too-fast"' "$ta/$id5.json" >/dev/null ||
    fail "single-file helper should still short-circuit: $(cat "$ta/$id5.json")"
  # Exactly 3 LLM calls: null.test.sh, slow.test.sh (1.5 CPU s), and h1.test.sh (multi-file shared helper).
  [ "$(wc -l < "$STUB/calls")" -eq 3 ] || fail "expected 3 LLM calls (null, >=1.5, shared-helper), got: $(cat "$STUB/calls")"
  for id in "$id2" "$id3" "$id4"; do
    jq -e '.state == "done" and .verdict == "KEEP" and .slowOnPurpose == "checked"' "$ta/$id.json" >/dev/null ||
      fail "eligible file $id was skipped: $(cat "$ta/$id.json")"
  done
  # Unrelated commit keeps bulk too-fast cache; explicit single-file request bypasses it and invokes tasess().
  echo other > "$R/other.txt"
  git -C "$R" add other.txt && git -C "$R" commit -qm other || fail "other commit"
  fx_in '
    . "$HERE/lib/testdebug.sh" && . "$HERE/lib/suiteplan.sh" && . "$HERE/lib/optimizeplan.sh" && . "$HERE/lib/codeaudit.sh" || exit 1
    tasess() {
      printf "%s %s\n" "$1" "$2" >> "$STUB/calls"
      echo "PLAN: {\"verdict\":\"KEEP\",\"slowOnPurpose\":\"explicit\"}" >> "$7"
    }
    [ "$(testaction optimize-bulk f.test.sh)" = "'"$id1"'" ] || exit 1
    testaction optimize f.test.sh > "$STUB/id6" || exit 2; wait'
  [ "$RC" = 0 ] || fail "explicit bypass failed ($RC): $(cat "$T/$CASE/run.out")"
  id6=$(cat "$STUB/id6")
  [ "$id6" != "$id1" ] && [ "$(wc -l < "$STUB/calls")" -eq 4 ] &&
    jq -e '.state == "done" and .verdict == "KEEP" and .slowOnPurpose == "explicit"' "$ta/$id6.json" >/dev/null ||
    fail "explicit optimize reused bulk too-fast skip: $id6 $(cat "$ta/$id6.json")"
  # tc_allreads error must fail safe (return 0 from opshared) instead of silently skipping.
  mkdir -p "$ST/testcache/v1"
  fx_in '
    . "$HERE/lib/optimizeplan.sh" || exit 1
    tc_allreads() { return 1; }
    opshared "$MAIN" f.test.sh 2>"$STUB/warn" || exit 1
    grep -q "warning: cannot read test dependency manifests" "$STUB/warn" || exit 2'
  [ "$RC" = 0 ] || fail "tc_allreads failure did not fail safe ($RC): $(cat "$T/$CASE/run.out")"
}

# Bug: opshared() fell through from tc_allreads manifests to bare substring/word grep, failing to short-circuit standalone sub-1.5s files matching stubs/gh or helpers/heals.sh.
t_opsharedfp() {
  local ta id1 id2 id3
  opfixture
  mkdir -p "$R/conveyor/tests/stubs" "$R/conveyor/tests/helpers"
  # stub: fixture file named gh in the test repo to reproduce E1 substring matching against "caught"
  echo '#!/usr/bin/env bash' > "$R/conveyor/tests/stubs/gh"
  echo 'echo heals' > "$R/conveyor/tests/helpers/heals.sh"
  echo 'echo shared' > "$R/conveyor/tests/helpers/shared.sh"
  echo 'echo solo' > "$R/conveyor/tests/helpers/solo.sh"
  echo '"$HERE/tests/stubs/gh" pr view' > "$R/conveyor/tests/ghlimit.test.sh"
  echo 'source helpers/heals.sh' > "$R/conveyor/tests/healscommands.test.sh"
  printf '// snapshot caught up\nconst x = {"Self-heals": 1};\n' > "$R/machine.test.mjs"
  printf '// solo comment only\n' > "$R/wordonly.test.sh"
  echo 'source helpers/solo.sh' > "$R/solo.test.sh"
  echo 'source helpers/shared.sh' > "$R/h1.test.sh"
  echo 'source helpers/shared.sh' > "$R/h2.test.sh"
  git -C "$R" add -f conveyor/tests machine.test.mjs wordonly.test.sh solo.test.sh h1.test.sh h2.test.sh &&
    git -C "$R" commit -qm sharedfp || fail "sharedfp files"
  cat > "$STUB/cpu-cmd" <<'EOF'
#!/usr/bin/env bash
printf "TESTRUN sec\t%s\t1.0\t0.4\n" "$1"
EOF
  chmod +x "$STUB/cpu-cmd"
  tune --arg cmd "bash $STUB/cpu-cmd" '.test.fileCommand = $cmd'
  git -C "$R" add -f .conveyor/project.json && git -C "$R" commit -qm sharedfp-cmd || fail "sharedfp cmd"
  ta=$ST/testactions
  # Without testcache/v1: standalone caught/Self-heals and bare-word solo files must short-circuit; shared path must not.
  fx_in '
    . "$HERE/lib/testdebug.sh" && . "$HERE/lib/suiteplan.sh" && . "$HERE/lib/optimizeplan.sh" && . "$HERE/lib/codeaudit.sh" || exit 1
    tasess() {
      printf "%s %s\n" "$1" "$2" >> "$STUB/calls"
      echo "PLAN: {\"verdict\":\"KEEP\",\"slowOnPurpose\":\"checked\"}" >> "$7"
    }
    testaction optimize-bulk machine.test.mjs > "$STUB/id1" || exit 1; wait
    testaction optimize-bulk solo.test.sh > "$STUB/id2" || exit 1; wait
    testaction optimize-bulk h1.test.sh > "$STUB/id3" || exit 1; wait'
  [ "$RC" = 0 ] || fail "sharedfp bulk runs failed ($RC): $(cat "$T/$CASE/run.out"; tail -n 4 "$ta"/*.err)"
  id1=$(cat "$STUB/id1") id2=$(cat "$STUB/id2") id3=$(cat "$STUB/id3")
  jq -e '.state == "done" and .verdict == "KEEP" and .outcome == "too-fast"' "$ta/$id1.json" >/dev/null ||
    fail "standalone file matching gh/heals substrings did not short-circuit: $(cat "$ta/$id1.json")"
  jq -e '.state == "done" and .verdict == "KEEP" and .outcome == "too-fast"' "$ta/$id2.json" >/dev/null ||
    fail "solo helper matched bare-word comment in wordonly.test.sh: $(cat "$ta/$id2.json")"
  [ "$(wc -l < "$STUB/calls")" -eq 1 ] &&
    jq -e '.state == "done" and .verdict == "KEEP" and .slowOnPurpose == "checked"' "$ta/$id3.json" >/dev/null ||
    fail "expected exactly 1 LLM call for h1.test.sh, got: $(cat "$STUB/calls")"
  # With testcache/v1 manifest for machine.test.mjs (no shared helper): must return 1 without calling testreaders.
  mkdir -p "$ST/testcache/v1"
  fx_in '
    . "$HERE/lib/optimizeplan.sh" || exit 1
    testreaders() { echo "unexpected testreaders" >&2; touch "$STUB/tr-called"; return 0; }
    tc_allreads() {
      printf "d1\t-\tmachine.test.mjs\tmachine.test.mjs\n"
      printf "d2\t-\th1.test.sh\tconveyor/tests/helpers/shared.sh\th1.test.sh\n"
    }
    if opshared "$MAIN" machine.test.mjs; then exit 1; fi
    [ ! -e "$STUB/tr-called" ] || exit 2
    if opshared "$MAIN" h1.test.sh; then exit 3; fi
    tc_allreads() {
      printf "d1\t-\th1.test.sh\tconveyor/tests/helpers/shared.sh\th1.test.sh\n"
      printf "d2\t-\th2.test.sh\tconveyor/tests/helpers/shared.sh\th2.test.sh\n"
    }
    opshared "$MAIN" h1.test.sh || exit 4
    # Same-directory JS import matches; regex metacharacters are escaped.
    printf "import { x } from '\''./view.helpers.mjs'\'';\n" |
      jq -eRrs --arg f "d/a.test.mjs" --arg h "d/view.helpers.mjs" "$RX$OPREFS"'\''oprefs($f; $h)'\'' >/dev/null || exit 5
    if printf "source helpers/axb.sh\n" |
      jq -eRrs --arg f "t.test.sh" --arg h "helpers/a+b.sh" "$RX$OPREFS"'\''oprefs($f; $h)'\'' >/dev/null; then exit 6; fi
    printf "source helpers/a+b.sh\n" |
      jq -eRrs --arg f "t.test.sh" --arg h "helpers/a+b.sh" "$RX$OPREFS"'\''oprefs($f; $h)'\'' >/dev/null || exit 7'
  [ "$RC" = 0 ] || fail "manifest/oprefs check failed ($RC): $(cat "$T/$CASE/run.out")"
}

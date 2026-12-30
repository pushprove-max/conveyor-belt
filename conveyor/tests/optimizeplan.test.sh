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

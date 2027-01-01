#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Tests for hooks/agy-hook.sh live agent state emission to conveyor-term tmux options.
set -euo pipefail

bridge=$(cd "${BASH_SOURCE[0]%/*}" && pwd)/agy-hook.sh
root=$(cd "${BASH_SOURCE[0]%/*}/.." && pwd -P)
T=$(mktemp -d)
stop_waiter() {
  PYTHONPATH="$root/conveyor" CONVEYOR_FOREMAN_DIR="$T/fd" \
    python3 -S -c 'import os; from pylib.foreman import common, common_claim; common.FD = os.environ["CONVEYOR_FOREMAN_DIR"]; common_claim._waiter_stop("")' >/dev/null 2>&1 || true
}
cleanup() {
  stop_waiter
  rm -rf "$T"
}
trap cleanup EXIT

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
eq() { [ "$1" = "$2" ] || fail "$3: got [$1], want [$2]"; }

git init -q "$T/repo"
pin=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
mkdir -p "$T/home" "$T/config" "$T/repo/.conveyor" "$T/data/conveyor/versions" "$T/state" "$T/fd" "$T/shm" "$T/conveyor-term"
ln -s "$root" "$T/data/conveyor/versions/$pin"
printf '{"plugin":{"commit":"%s"}}\n' "$pin" > "$T/repo/.conveyor/project.json"
# Avoid reading host config or starting real watchers during SessionStart/PreInvocation tests.
export HOME="$T/home" XDG_CONFIG_HOME="$T/config" XDG_DATA_HOME="$T/data" XDG_STATE_HOME="$T/state"
export CLAUDE_CONFIG_DIR="$T/home" CONVEYOR_FOREMAN_DIR="$T/fd" CLAUDE_PLUGIN_OPTION_boardAutoOpen=false
export CONVEYOR_FOREMAN_WATCHERS="exec sleep 120" CONVEYOR_FOREMAN_LOOK=1 CONVEYOR_FOREMAN_ASK="exit 1"
export CONVEYOR_TEST_SHM="$T/shm" CONVEYOR_FOREMAN_SESSION_PID=$$
unset ANTIGRAVITY_APP_DATA_DIR ANTIGRAVITY_ROOT_CONVERSATION_ID CONVEYOR_HOST_FILE CONVEYOR_MAIN CLAUDE_PROJECT_DIR
unset CONVEYOR_CARD CONVEYOR_LANE CONVEYOR_DEADLINE CONVEYOR_TESTSTEPONLY CONVEYOR_GUARD_STATE

ct_sock=$T/conveyor-term/tmux.sock
python3 -S -c 'import os, socket, sys; p = sys.argv[1]; os.path.exists(p) and os.unlink(p); s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.bind(p); s.close()' "$ct_sock"

export CONVEYOR_TERM_TMUX_BIN="${bridge%/*}/term-state-tmux.helpers.sh"
export TERM_STATE_TEST_OPTS="$T/opts" TERM_STATE_TEST_LOG="$T/tmux.log"
export TMUX="$ct_sock,1,0"
export TMUX_PANE=%5

reset_log() { rm -f "$T/tmux.log"; }
opt_get() { [ -f "$T/opts/$1" ] && cat "$T/opts/$1" || printf ''; }
expect_state() {
  local label=$1 want_s=$2 want_d=$3 got_s got_d
  if [ -z "$want_s" ]; then
    [ ! -e "$T/tmux.log" ] || fail "$label unexpectedly wrote tmux state: $(cat "$T/tmux.log")"
    return 0
  fi
  [ -s "$T/tmux.log" ] || fail "$label did not write tmux state"
  eq "$(grep -c '^CALL$' "$T/tmux.log")" "1" "$label tmux write count"
  got_s=$(awk '/^ARG:@conveyor_agent_state$/{getline; sub(/^ARG:/,""); print}' "$T/tmux.log")
  got_d=$(awk '/^ARG:@conveyor_agent_detail$/{getline; sub(/^ARG:/,""); print}' "$T/tmux.log")
  eq "$got_s" "$want_s" "$label state"
  eq "$got_d" "$want_d" "$label detail"
}

run_agy() {
  local ev=$1 payload=$2
  bash "$bridge" "$ev" <<<"$payload"
}

# Bug caught: agy-hook.sh must emit idle/working/waiting transitions before foreman "$sid" early returns
# (Fast/Research lanes have no foreman session) and keep stdout strictly clean JSON.
reset_log
rm -rf "$T/opts"
out=$(run_agy SessionStart "$(jq -cn --arg d "$T/repo" '{conversationId:"s1",cwd:$d,transcriptPath:""}')")
jq -e 'type == "object"' <<<"$out" >/dev/null || fail "SessionStart stdout not JSON: $out"
expect_state SessionStart idle ''
eq "$(opt_get @conveyor_agent_session)" "s1" "SessionStart records owner"
stop_waiter
rm -f "$T/fd/session"

reset_log
out=$(run_agy PreInvocation "$(jq -cn --arg d "$T/repo" '{conversationId:"s1",cwd:$d,transcriptPath:"",invocationNum:0,lastUserInput:"hi"}')")
jq -e 'type == "object"' <<<"$out" >/dev/null || fail "PreInvocation(0) stdout not JSON: $out"
expect_state PreInvocation-0 working ''
stop_waiter
rm -f "$T/fd/session"

reset_log
out=$(run_agy PreInvocation "$(jq -cn --arg d "$T/repo" '{conversationId:"s1",cwd:$d,transcriptPath:"",invocationNum:2}')")
eq "$out" '{}' "PreInvocation reactive non-foreman reply"
expect_state PreInvocation-reactive working ''

reset_log
out=$(run_agy PreToolUse "$(jq -cn --arg d "$T/repo" '{conversationId:"s1",cwd:$d,transcriptPath:"",toolCall:{name:"ask_question",id:"q1",args:{questions:[]}}}')")
eq "$out" '{"decision":"allow"}' "PreToolUse ask_question reply"
expect_state PreToolUse-ask_question waiting question
# Complete q1 before invoking run_command (active prompts block bare working updates).
reset_log
run_agy PostToolUse "$(jq -cn --arg d "$T/repo" '{conversationId:"s1",cwd:$d,transcriptPath:"",toolCall:{name:"ask_question",id:"q1",args:{questions:[]}},toolResponse:"ok"}')" >/dev/null
expect_state PostToolUse-ask_question working ''

# Bug caught (#4015 D3): run_command goes through run_shared_guards() on hooks/hooks.json; without excluding
# hooks/term-state.sh, guard.sh also invokes term-state.sh claude PreToolUse and writes state twice.
reset_log
out=$(run_agy PreToolUse "$(jq -cn --arg d "$T/repo" '{conversationId:"s1",cwd:$d,transcriptPath:"",toolCall:{name:"run_command",id:"b1",args:{CommandLine:"echo ok"}}}')")
eq "$out" '{"decision":"allow"}' "PreToolUse run_command reply"
expect_state PreToolUse-run_command working ''

# Fast lane web reads must pass both the native Antigravity bridge and Claude's shared hooks.
(
  export CLAUDE_PLUGIN_ROOT=$root CONVEYOR_PROJECT_DIR=$T/repo
  git -C "$T/repo" config --worktree protocol.allow never
  web_call() {
    local call=$1 payload=$2
    out=$(run_agy PreToolUse "$(jq -cn --arg d "$T/repo" --argjson call "$call" '{conversationId:"s1",cwd:$d,toolCall:$call}')")
    eq "$out" '{"decision":"allow"}' "Antigravity refused $call"
    out=$(jq -c --arg d "$T/repo" '. + {cwd:$d,session_id:"s1",hook_event_name:"PreToolUse"}' <<<"$payload" |
      bash "$root/conveyor/opencode/guard.sh" "$root/hooks/hooks.json" 2>&1) || fail "Claude refused $payload: $out"
  }
  for cmd in "curl https://example.com" "git clone https://example.com/repo.git" "gh api repos/example/repo"; do
    web_call "$(jq -cn --arg c "$cmd" '{name:"run_command",args:{CommandLine:$c}}')" \
      "$(jq -cn --arg c "$cmd" '{tool_name:"Bash",tool_input:{command:$c}}')"
  done
  web_call '{"name":"search_web","args":{"query":"example"}}' '{"tool_name":"WebSearch","tool_input":{"query":"example"}}'
  web_call '{"name":"read_url_content","args":{"Url":"https://example.com"}}' '{"tool_name":"WebFetch","tool_input":{"url":"https://example.com"}}'
  git -C "$T/repo" config --worktree --unset protocol.allow
)

reset_log
out=$(run_agy PostToolUse "$(jq -cn --arg d "$T/repo" '{conversationId:"s1",cwd:$d,transcriptPath:"",toolCall:{name:"run_command",id:"b1",args:{CommandLine:"echo ok"}},toolResponse:{output:"ok"}}')")
eq "$out" '{}' "PostToolUse run_command reply"
expect_state PostToolUse working ''

# A reactive pass must not mark background work as a finished turn.
expect_background() {
  eq "$out" '{"decision":""}' "$1 reply"
  expect_state "$1" working ''
  eq "$(opt_get @conveyor_agent_note)" "Running background task" "$1 note"
}
normal_stop=$(jq -cn --arg d "$T/repo" '{conversationId:"s1",cwd:$d,transcriptPath:"",terminationReason:"NO_TOOL_CALL",continuationActive:false}')
reactive_stop=$(jq -c '.continuationActive = true' <<<"$normal_stop")
reset_log
out=$(run_agy Stop "$reactive_stop")
expect_background Stop-reactive

reset_log
out=$(run_agy Stop "$normal_stop")
eq "$out" '{"decision":""}' "Stop pass reply"
expect_state Stop-pass done ''

reset_log
out=$(run_agy Stop "$(jq -c '.terminationReason = "USER_CANCELED"' <<<"$normal_stop")")
eq "$out" '{"decision":""}' "Stop non-NO_TOOL_CALL reply"
expect_state Stop-other idle ''

# A continuing Stop must restore working before the next tool call.
printf 's1\n' > "$T/fd/session"
stop_with_native() (
  local native_out=$1 payload=$2
  bash() {
    if [[ ${1:-} == */foreman.sh && ${2:-} == native ]]; then
      printf '%s' "$native_out"
      return 0
    fi
    command bash "$@"
  }
  # shellcheck source=hooks/agy-hook.sh
  . "$bridge" Stop <<<"$payload"
)
reset_log
out=$(stop_with_native 're-arm wait' "$normal_stop")
jq -e '.decision == "continue" and .reason == "re-arm wait"' <<<"$out" >/dev/null || fail "Stop continue reply: $out"
expect_state Stop-continue working ''

reset_log
out=$(stop_with_native '' "$normal_stop")
eq "$out" '{"decision":""}' "Stop foreman pass reply"
expect_state Stop-foreman-pass done ''
reset_log
out=$(stop_with_native '' "$reactive_stop")
expect_background Stop-foreman-reactive
rm -f "$T/fd/session"

# Canceling background work must go straight to idle even from working.
reset_log
out=$(run_agy Stop "$(jq -c '.terminationReason = "USER_CANCELED"' <<<"$reactive_stop")")
eq "$out" '{"decision":""}' "Stop canceled during background work reply"
expect_state Stop-canceled-reactive idle ''

# Bug caught (#4015 D1): subagent hooks (parentConversationId, rootConversationId != conversationId, or
# ANTIGRAVITY_ROOT_CONVERSATION_ID), other conversation IDs, and headless agy -p/--print runs must leave
# the parent pane's state, detail, and @conveyor_agent_session unchanged across every event.
reset_log
run_agy PreToolUse "$(jq -cn --arg d "$T/repo" '{conversationId:"s1",cwd:$d,transcriptPath:"",toolCall:{name:"ask_question",id:"q0",args:{questions:[]}}}')" >/dev/null
expect_state seed-parent-waiting waiting question
assert_parent_unchanged() {
  expect_state "$1" '' ''
  eq "$(opt_get @conveyor_agent_state)" "waiting" "$1 kept state"
  eq "$(opt_get @conveyor_agent_detail)" "question" "$1 kept detail"
  eq "$(opt_get @conveyor_agent_session)" "s1" "$1 kept owner"
}

for ev_payload in \
  "SessionStart:$(jq -cn --arg d "$T/repo" '{conversationId:"child",parentConversationId:"s1",cwd:$d,transcriptPath:""}')" \
  "PreInvocation:$(jq -cn --arg d "$T/repo" '{conversationId:"child",parentConversationId:"s1",cwd:$d,transcriptPath:"",invocationNum:0}')" \
  "PreToolUse:$(jq -cn --arg d "$T/repo" '{conversationId:"child",parentConversationId:"s1",cwd:$d,transcriptPath:"",toolCall:{name:"run_command",id:"b1",args:{CommandLine:"echo ok"}}}')" \
  "PostToolUse:$(jq -cn --arg d "$T/repo" '{conversationId:"child",parentConversationId:"s1",cwd:$d,transcriptPath:"",toolCall:{name:"run_command",id:"b1",args:{CommandLine:"echo ok"}}}')" \
  "Stop:$(jq -cn --arg d "$T/repo" '{conversationId:"child",parentConversationId:"s1",cwd:$d,transcriptPath:"",terminationReason:"NO_TOOL_CALL",continuationActive:false}')"; do
  ev=${ev_payload%%:*}
  pl=${ev_payload#*:}
  reset_log
  run_agy "$ev" "$pl" >/dev/null
  assert_parent_unchanged "subagent-parent-$ev"
  reset_log
  run_agy "$ev" "$(jq -c 'del(.parentConversationId) + {rootConversationId:"s1"}' <<<"$pl")" >/dev/null
  assert_parent_unchanged "subagent-root-$ev"
  reset_log
  ANTIGRAVITY_ROOT_CONVERSATION_ID=s1 run_agy "$ev" "$(jq -c 'del(.parentConversationId)' <<<"$pl")" >/dev/null
  assert_parent_unchanged "subagent-env-root-$ev"
  if [ "$ev" != SessionStart ]; then
    reset_log
    run_agy "$ev" "$(jq -c 'del(.parentConversationId) + {conversationId:"other"}' <<<"$pl")" >/dev/null
    assert_parent_unchanged "other-conv-$ev"
  fi
done

mkdir -p "$T/psbin"
cat > "$T/psbin/ps" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "${TEST_PS_LINE:-1 pts/1 bash}"
EOF
chmod +x "$T/psbin/ps"
for ps_line in '1 pts/1 /bin/agy -p ""' '1 pts/1 agy --print ""'; do
  for ev_payload in \
    "SessionStart:$(jq -cn --arg d "$T/repo" '{conversationId:"headless",cwd:$d,transcriptPath:""}')" \
    "PreInvocation:$(jq -cn --arg d "$T/repo" '{conversationId:"headless",cwd:$d,transcriptPath:"",invocationNum:0}')" \
    "PreToolUse:$(jq -cn --arg d "$T/repo" '{conversationId:"headless",cwd:$d,transcriptPath:"",toolCall:{name:"run_command",id:"b1",args:{CommandLine:"echo ok"}}}')" \
    "PostToolUse:$(jq -cn --arg d "$T/repo" '{conversationId:"headless",cwd:$d,transcriptPath:"",toolCall:{name:"run_command",id:"b1",args:{CommandLine:"echo ok"}}}')" \
    "Stop:$(jq -cn --arg d "$T/repo" '{conversationId:"headless",cwd:$d,transcriptPath:"",terminationReason:"NO_TOOL_CALL",continuationActive:false}')"; do
    ev=${ev_payload%%:*}
    pl=${ev_payload#*:}
    reset_log
    PATH="$T/psbin:$PATH" TEST_PS_LINE="$ps_line" CONVEYOR_FOREMAN_SESSION_PID=99999 run_agy "$ev" "$pl" >/dev/null
    assert_parent_unchanged "headless-$ev-$ps_line"
  done
done

# Bug caught (#4513): agy-hook.sh must bind @conveyor_agent_transcript and clear stale bindings on SessionStart replacement.
reset_log
rm -rf "$T/opts"
out=$(run_agy SessionStart "$(jq -cn --arg d "$T/repo" '{conversationId:"agy-1",cwd:$d,transcriptPath:"/tmp/agy/brain/agy-1.jsonl"}')")
jq -e 'type == "object"' <<<"$out" >/dev/null || fail "SessionStart with transcriptPath stdout not JSON: $out"
eq "$(opt_get @conveyor_agent_transcript)" "/tmp/agy/brain/agy-1.jsonl" "agy SessionStart binds transcript"
stop_waiter
rm -f "$T/fd/session"
reset_log
out=$(run_agy SessionStart "$(jq -cn --arg d "$T/repo" '{conversationId:"agy-2",cwd:$d,transcriptPath:""}')")
jq -e 'type == "object"' <<<"$out" >/dev/null || fail "SessionStart replacement stdout not JSON: $out"
eq "$(opt_get @conveyor_agent_transcript)" "" "agy SessionStart replacement clears stale transcript"
stop_waiter
rm -f "$T/fd/session"

# Bug caught (#4515 slice 1): agy-hook.sh must publish ask_question as structured prompt JSON,
# protect replacement prompts from late PostToolUse events, and clear on matching PostToolUse, PreInvocation(0), or Stop.
reset_log
rm -rf "$T/opts"
run_agy SessionStart "$(jq -cn --arg d "$T/repo" '{conversationId:"agy-p",cwd:$d,transcriptPath:""}')" >/dev/null
run_agy PreToolUse "$(jq -cn --arg d "$T/repo" '{conversationId:"agy-p",cwd:$d,transcriptPath:"",toolCall:{name:"ask_question",id:"q1",args:{questions:[{question:"Deploy?",options:["Yes","No"],is_multi_select:false}]}}}')" >/dev/null
qp1=$(opt_get @conveyor_agent_prompt)
jq -e '.id == "agy:q1" and .rev == 1 and .kind == "question" and .cli == "antigravity" and .body == "Deploy?" and (.choices | length) == 2 and .allowOther == true' <<<"$qp1" >/dev/null || fail "bad agy prompt q1: $qp1"
run_agy PreToolUse "$(jq -cn --arg d "$T/repo" '{conversationId:"agy-p",cwd:$d,transcriptPath:"",toolCall:{name:"ask_question",id:"q2",args:{questions:[{header:"Scope",question:"Which?",options:[{label:"A",description:"opt A"},{label:"B",description:"opt B"}],is_multi_select:true}]}}}')" >/dev/null
qp2=$(opt_get @conveyor_agent_prompt)
jq -e '.id == "agy:q2" and .rev == 2 and .title == "Scope" and .multiSelect == true' <<<"$qp2" >/dev/null || fail "bad agy prompt q2: $qp2"
run_agy PostToolUse "$(jq -cn --arg d "$T/repo" '{conversationId:"agy-p",cwd:$d,transcriptPath:"",toolCall:{name:"ask_question",id:"q1",args:{questions:[]}},toolResponse:"Yes"}')" >/dev/null
eq "$(opt_get @conveyor_agent_prompt)" "$qp2" "late PostToolUse q1 preserved q2"
run_agy PostToolUse "$(jq -cn --arg d "$T/repo" '{conversationId:"agy-p",cwd:$d,transcriptPath:"",toolCall:{name:"ask_question",id:"q2",args:{questions:[]}},toolResponse:"A"}')" >/dev/null
eq "$(opt_get @conveyor_agent_prompt)" "" "matching PostToolUse q2 cleared prompt"
eq "$(opt_get @conveyor_agent_prompt_rev)" "2" "rev stayed monotonic after clear"
run_agy PreToolUse "$(jq -cn --arg d "$T/repo" '{conversationId:"agy-p",cwd:$d,transcriptPath:"",toolCall:{name:"ask_question",id:"q3",args:{questions:[
  {question:"Continue?",options:["Go"]}, {question:"Which?",options:["A","B"],is_multi_select:true},
  {question:"When?",options:["Now","Later"]}]}}}')" >/dev/null
qp3=$(opt_get @conveyor_agent_prompt)
jq -e '(.questions | length) == 3 and .questions[0].choices[0].label == "Go" and
  .questions[1].multiSelect and .questions[2].choices[1].label == "Later"' <<<"$qp3" >/dev/null ||
  fail "Antigravity lost choices in a three-question call: $qp3"
run_agy PreInvocation "$(jq -cn --arg d "$T/repo" '{conversationId:"agy-p",cwd:$d,transcriptPath:"",invocationNum:0,lastUserInput:"stop"}')" >/dev/null
eq "$(opt_get @conveyor_agent_prompt)" "" "PreInvocation(0) cleared prompt"
run_agy PreToolUse "$(jq -cn --arg d "$T/repo" '{conversationId:"agy-p",cwd:$d,transcriptPath:"",toolCall:{name:"ask_question",id:"q4",args:{questions:[{question:"Retry?",options:["Go"]}]}}}')" >/dev/null
run_agy Stop "$(jq -cn --arg d "$T/repo" '{conversationId:"agy-p",cwd:$d,transcriptPath:"",terminationReason:"NO_TOOL_CALL",continuationActive:false}')" >/dev/null
eq "$(opt_get @conveyor_agent_prompt)" "" "Stop cleared prompt"
stop_waiter
rm -f "$T/fd/session"

echo "ok"

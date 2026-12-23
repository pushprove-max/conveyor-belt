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
mkdir -p "$T/home" "$T/config" "$T/repo/.conveyor" "$T/data/conveyor/versions" "$T/state" "$T/fd" "$T/shm" "$T/bin" "$T/conveyor-term"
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

cat > "$T/bin/tmux" <<EOF
#!/usr/bin/env bash
{
  printf 'CALL\n'
  for a in "\$@"; do printf 'ARG:%s\n' "\$a"; done
  printf 'END\n'
} >> "$T/tmux.log"
exit 0
EOF
chmod +x "$T/bin/tmux"

export CONVEYOR_TERM_TMUX_BIN="$T/bin/tmux"
export TMUX="$ct_sock,1,0"
export TMUX_PANE=%5

reset_log() { rm -f "$T/tmux.log"; }
expect_state() {
  local label=$1 want_s=$2 want_d=$3 got_s got_d
  if [ -z "$want_s" ]; then
    [ ! -e "$T/tmux.log" ] || fail "$label unexpectedly wrote tmux state: $(cat "$T/tmux.log")"
    return 0
  fi
  [ -s "$T/tmux.log" ] || fail "$label did not write tmux state"
  eq "$(grep -c '^CALL$' "$T/tmux.log")" "1" "$label tmux call count"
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
out=$(run_agy SessionStart "$(jq -cn --arg d "$T/repo" '{conversationId:"s1",cwd:$d,transcriptPath:""}')")
jq -e 'type == "object"' <<<"$out" >/dev/null || fail "SessionStart stdout not JSON: $out"
expect_state SessionStart idle ''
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

reset_log
out=$(run_agy PreToolUse "$(jq -cn --arg d "$T/repo" '{conversationId:"s1",cwd:$d,transcriptPath:"",toolCall:{name:"run_command",id:"b1",args:{CommandLine:"echo ok"}}}')")
eq "$out" '{"decision":"allow"}' "PreToolUse run_command reply"
expect_state PreToolUse-run_command working ''

reset_log
out=$(run_agy PostToolUse "$(jq -cn --arg d "$T/repo" '{conversationId:"s1",cwd:$d,transcriptPath:"",toolCall:{name:"run_command",id:"b1",args:{CommandLine:"echo ok"}},toolResponse:{output:"ok"}}')")
eq "$out" '{}' "PostToolUse run_command reply"
expect_state PostToolUse working ''

reset_log
out=$(run_agy Stop "$(jq -cn --arg d "$T/repo" '{conversationId:"s1",cwd:$d,transcriptPath:"",terminationReason:"NO_TOOL_CALL",continuationActive:false}')")
eq "$out" '{"decision":""}' "Stop pass reply"
expect_state Stop-pass idle ''

reset_log
out=$(run_agy Stop "$(jq -cn --arg d "$T/repo" '{conversationId:"s1",cwd:$d,transcriptPath:"",terminationReason:"USER_CANCELED",continuationActive:false}')")
eq "$out" '{"decision":""}' "Stop non-NO_TOOL_CALL reply"
expect_state Stop-other idle ''

# Bug caught: Stop returning decision:"continue" must NOT overwrite working state with idle;
# Stop returning empty decision from a foreman session must emit idle.
printf 's1\n' > "$T/fd/session"
stop_with_native() (
  local native_out=$1
  bash() {
    if [[ ${1:-} == */foreman.sh && ${2:-} == native ]]; then
      printf '%s' "$native_out"
      return 0
    fi
    command bash "$@"
  }
  # shellcheck source=hooks/agy-hook.sh
  . "$bridge" Stop <<<"$(jq -cn --arg d "$T/repo" '{conversationId:"s1",cwd:$d,transcriptPath:"",terminationReason:"NO_TOOL_CALL",continuationActive:false}')"
)
reset_log
out=$(stop_with_native 're-arm wait')
jq -e '.decision == "continue" and .reason == "re-arm wait"' <<<"$out" >/dev/null || fail "Stop continue reply: $out"
expect_state Stop-continue '' ''

reset_log
out=$(stop_with_native '')
eq "$out" '{"decision":""}' "Stop foreman pass reply"
expect_state Stop-foreman-pass idle ''
rm -f "$T/fd/session"

# Bug caught: subagent hooks (parentConversationId or rootConversationId != conversationId or ANTIGRAVITY_ROOT_CONVERSATION_ID)
# must not overwrite the parent pane's tmux state on any event, including PreToolUse and PostToolUse.
for ev_payload in \
  "SessionStart:$(jq -cn --arg d "$T/repo" '{conversationId:"child",parentConversationId:"s1",cwd:$d,transcriptPath:""}')" \
  "PreInvocation:$(jq -cn --arg d "$T/repo" '{conversationId:"child",parentConversationId:"s1",cwd:$d,transcriptPath:"",invocationNum:0}')" \
  "PreToolUse:$(jq -cn --arg d "$T/repo" '{conversationId:"child",parentConversationId:"s1",cwd:$d,transcriptPath:"",toolCall:{name:"ask_question",id:"q1",args:{}}}')" \
  "PostToolUse:$(jq -cn --arg d "$T/repo" '{conversationId:"child",rootConversationId:"s1",cwd:$d,transcriptPath:"",toolCall:{name:"run_command",id:"b1",args:{CommandLine:"echo ok"}}}')" \
  "Stop:$(jq -cn --arg d "$T/repo" '{conversationId:"child",parentConversationId:"s1",cwd:$d,transcriptPath:"",terminationReason:"NO_TOOL_CALL",continuationActive:false}')"; do
  ev=${ev_payload%%:*}
  pl=${ev_payload#*:}
  reset_log
  run_agy "$ev" "$pl" >/dev/null
  expect_state "subagent-$ev" '' ''
done

reset_log
ANTIGRAVITY_ROOT_CONVERSATION_ID=s1 run_agy PreToolUse \
  "$(jq -cn --arg d "$T/repo" '{conversationId:"child",cwd:$d,transcriptPath:"",toolCall:{name:"ask_question",id:"q2",args:{}}}')" >/dev/null
expect_state subagent-env-root '' ''

echo "ok"
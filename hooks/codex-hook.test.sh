#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
set -eu
bridge=$(cd "${BASH_SOURCE[0]%/*}" && pwd)/codex-hook.sh
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
git init -q "$tmp"
mkdir "$tmp/.conveyor"
echo '{}' > "$tmp/.conveyor/project.json"
export CONVEYOR_FOREMAN_DIR=$tmp/state CONVEYOR_FOREMAN_SESSION_PID=$$

# Record both the claim and waiter dispatch without starting a background waiter.
bash() {
  echo "$2" >> "$tmp/calls"
  if [[ $2 == start ]]; then echo '{"systemMessage":"Foreman"}'; fi
}
ps() { echo "$process"; }
start() (
  process=$1
  # shellcheck source=hooks/codex-hook.sh
  . "$bridge" SessionStart <<<"{\"cwd\":\"$tmp\",\"session_id\":\"one\",\"source\":\"${2:-startup}\"}"
)

# An exec job can inherit a terminal and still steal the interactive session.
for process in 'pts/1 /bin/codex exec review' '?? codex' 'pts/1 codex --non-interactive'; do
  [[ $(start "$process") == '{}' && ! -e $tmp/calls ]] || { echo "unexpected startup for $process"; exit 1; }
done
[[ $(start 'pts/1 codex' subagent) == '{}' && ! -e $tmp/calls ]] || { echo 'subagent claimed'; exit 1; }

# A top-level session must still get instructions and check the waiter.
start 'pts/1 codex' | jq -e '.hookSpecificOutput.additionalContext == "Foreman"'
[[ $(cat "$tmp/calls") == $'start\n--check' ]]

# Bug caught (#3677): codex-hook.sh skipped shared hooks.json Fast-lane Bash and Edit/Write guards.
unset -f bash ps
unset CONVEYOR_CARD CONVEYOR_LANE CONVEYOR_DEADLINE CONVEYOR_TESTSTEPONLY CONVEYOR_GUARD_STATE
root=$(cd "${BASH_SOURCE[0]%/*}/.." && pwd -P)
pin=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
mkdir -p "$tmp/data/conveyor/versions" "$tmp/shm" "$tmp/src" "$tmp/.claude/rules"
ln -s "$root" "$tmp/data/conveyor/versions/$pin"
printf '{"plugin":{"commit":"%s"}}\n' "$pin" > "$tmp/.conveyor/project.json"
printf 'echo a\n' > "$tmp/src/app.sh"
printf '{"name":"alpha","dependencies":{"existing":"1.0.0"}}\n' > "$tmp/package.json"
printf '# Sample\n' > "$tmp/.claude/rules/sample.md"
git -C "$tmp" add src/app.sh package.json .claude/rules/sample.md

pretool() {
  local payload=$1
  XDG_DATA_HOME=$tmp/data XDG_STATE_HOME=$tmp/state CONVEYOR_TEST_SHM=$tmp/shm \
    bash "$bridge" PreToolUse <<<"$payload"
}
expect_deny() {
  local label=$1 payload=$2 needle=$3 out
  out=$(pretool "$payload")
  jq -e --arg n "$needle" '.hookSpecificOutput.permissionDecision == "deny" and
    (.hookSpecificOutput.permissionDecisionReason | contains($n))' <<<"$out" >/dev/null || {
    echo "expected deny ($needle) for $label, payload=$payload, got=$out" >&2
    exit 1
  }
}
expect_allow() {
  local label=$1 payload=$2 out
  out=$(pretool "$payload")
  jq -e '. == {}' <<<"$out" >/dev/null || {
    echo "expected allow ({}) for $label, payload=$payload, got=$out" >&2
    exit 1
  }
}

expect_deny git-safety \
  "$(jq -cn --arg d "$tmp" '{cwd:$d,session_id:"one",tool_name:"Bash",tool_input:{command:"git push --force"}}')" \
  'force push'
expect_deny bash-guardrails \
  "$(jq -cn --arg d "$tmp" '{cwd:$d,session_id:"one",tool_name:"Bash",tool_input:{command:"sed -i '\''s/a/b/'\'' src/app.sh"}}')" \
  'in-place write'
expect_deny machine-service-guard \
  "$(jq -cn --arg d "$tmp" '{cwd:$d,session_id:"one",tool_name:"Bash",tool_input:{command:"systemctl --user restart conveyor-machine.service"}}')" \
  'conveyor-machine'
expect_deny dependency-bash \
  "$(jq -cn --arg d "$tmp" '{cwd:$d,session_id:"one",tool_name:"Bash",tool_input:{command:"npm install left-pad"}}')" \
  'dependency'
expect_deny dependency-write \
  "$(jq -cn --arg d "$tmp" --arg f "$tmp/package.json" '{cwd:$d,session_id:"one",tool_name:"Write",tool_input:{file_path:$f,content:"{\"dependencies\":{\"existing\":\"1.0.0\",\"left-pad\":\"1.0.0\"}}\n"}}')" \
  'left-pad'
expect_deny ruling-cite-edit \
  "$(jq -cn --arg d "$tmp" '{cwd:$d,session_id:"one",tool_name:"Edit",tool_input:{file_path:".claude/rules/sample.md",old_string:"# Sample",new_string:"# Sample\nRule (ruling:fake-id)"}}')" \
  'ruling id'
expect_deny apply-patch-dep \
  "$(jq -cn --arg d "$tmp" --arg p $'*** Begin Patch\n*** Update File: package.json\n@@\n-{"name":"alpha","dependencies":{"existing":"1.0.0"}}\n+{"name":"alpha","dependencies":{"existing":"1.0.0","left-pad":"1.0.0"}}\n*** End Patch\n' '{cwd:$d,session_id:"one",tool_name:"apply_patch",tool_input:{input:$p}}')" \
  'left-pad'
expect_deny apply-patch-ruling \
  "$(jq -cn --arg d "$tmp" --arg p $'*** Begin Patch\n*** Update File: .claude/rules/sample.md\n@@\n-# Sample\n+# Sample\n+Rule (ruling:fake-id)\n*** End Patch\n' '{cwd:$d,session_id:"one",tool_name:"apply_patch",tool_input:{input:$p}}')" \
  'ruling id'
expect_deny apply-patch-malformed \
  "$(jq -cn --arg d "$tmp" '{cwd:$d,session_id:"one",tool_name:"apply_patch",tool_input:{input:"not a patch"}}')" \
  'Begin Patch'

expect_allow benign-bash \
  "$(jq -cn --arg d "$tmp" '{cwd:$d,session_id:"one",tool_name:"Bash",tool_input:{command:"echo ok"}}')"
# Bug caught (#3679): bash_guard_payload failed on any string workdir, breaking workdir resolution in Bash pretool checks.
# dependency-addition-guard.sh denies `npm ci` only when the resolved folder holds a symlinked node_modules.
mkdir -p "$tmp/sub/pkg" "$tmp/shared-nm"
ln -s "$tmp/shared-nm" "$tmp/sub/pkg/node_modules"
expect_deny bash-workdir-rel-deny \
  "$(jq -cn --arg d "$tmp/sub" '{cwd:$d,session_id:"one",tool_name:"Bash",tool_input:{command:"npm ci",workdir:"pkg"}}')" \
  'would replace node_modules'
expect_deny bash-workdir-abs-deny \
  "$(jq -cn --arg d "$tmp/sub" --arg w "$tmp/sub/pkg" '{cwd:$d,session_id:"one",tool_name:"Bash",tool_input:{command:"npm ci",workdir:$w}}')" \
  'would replace node_modules'
expect_allow bash-workdir-rel-allow \
  "$(jq -cn --arg d "$tmp/sub/pkg" '{cwd:$d,session_id:"one",tool_name:"Bash",tool_input:{command:"npm ci",workdir:".."}}')"
expect_allow benign-write \
  "$(jq -cn --arg d "$tmp" --arg f "$tmp/notes.txt" '{cwd:$d,session_id:"one",tool_name:"Write",tool_input:{file_path:$f,content:"hello\n"}}')"
expect_allow readonly-read \
  "$(jq -cn --arg d "$tmp" --arg f "$tmp/package.json" '{cwd:$d,session_id:"one",tool_name:"Read",tool_input:{file_path:$f}}')"

# Bug caught (#4005): codex-hook.sh must emit idle/working transitions (including before CONVEYOR_CODEX_RESEARCH_GUARD
# early pass) and never emit idle when Stop drain continues, or overwrite state from subagent/exec hooks.
mkdir -p "$tmp/bin" "$tmp/conveyor-term"
ct_sock=$tmp/conveyor-term/tmux.sock
python3 -S -c 'import os, socket, sys; p = sys.argv[1]; os.path.exists(p) and os.unlink(p); s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.bind(p); s.close()' "$ct_sock"
cat > "$tmp/bin/tmux" <<EOF
#!/usr/bin/env bash
{
  printf 'CALL\n'
  for a in "\$@"; do printf 'ARG:%s\n' "\$a"; done
  printf 'END\n'
} >> "$tmp/tmux.log"
exit 0
EOF
chmod +x "$tmp/bin/tmux"
export CONVEYOR_TERM_TMUX_BIN="$tmp/bin/tmux" TMUX="$ct_sock,1,0" TMUX_PANE=%6

expect_state() {
  local label=$1 want_s=$2 got_s
  if [ -z "$want_s" ]; then
    [ ! -e "$tmp/tmux.log" ] || { echo "unexpected tmux write for $label: $(cat "$tmp/tmux.log")" >&2; exit 1; }
    return 0
  fi
  [ -s "$tmp/tmux.log" ] || { echo "missing tmux write for $label" >&2; exit 1; }
  [ "$(grep -c '^CALL$' "$tmp/tmux.log")" = 1 ] || { echo "expected 1 tmux call for $label: $(cat "$tmp/tmux.log")" >&2; exit 1; }
  got_s=$(awk '/^ARG:@conveyor_agent_state$/{getline; sub(/^ARG:/,""); print}' "$tmp/tmux.log")
  [ "$got_s" = "$want_s" ] || { echo "state mismatch for $label: got [$got_s], want [$want_s]" >&2; exit 1; }
}

run_state_case() (
  local ev=$1 payload=$2 process=${3:-pts/1 codex} drain_text=${4:-}
  mkdir -p "$CONVEYOR_FOREMAN_DIR/pending"
  rm -f "$CONVEYOR_FOREMAN_DIR/session" "$CONVEYOR_FOREMAN_DIR/pending"/*.wake
  if [ -n "$drain_text" ]; then
    printf 'one\n' > "$CONVEYOR_FOREMAN_DIR/session"
    printf '%s\n' "$drain_text" > "$CONVEYOR_FOREMAN_DIR/pending/1.wake"
  fi
  bash() {
    case ${2:-} in
      start) echo '{"systemMessage":"Foreman"}' ;;
      --pending) [ -n "$drain_text" ] && printf '1.wake\0' ;;
    esac
    return 0
  }
  ps() { echo "$process"; }
  rm -f "$tmp/tmux.log"
  # shellcheck source=hooks/codex-hook.sh
  . "$bridge" "$ev" <<<"$payload"
)

run_state_case SessionStart "{\"cwd\":\"$tmp\",\"session_id\":\"one\",\"source\":\"startup\"}" 'pts/1 codex' >/dev/null
expect_state SessionStart-top idle
run_state_case SessionStart "{\"cwd\":\"$tmp\",\"session_id\":\"one\",\"source\":\"startup\",\"agent_id\":\"sub-1\"}" 'pts/1 codex' >/dev/null
expect_state SessionStart-subagent ''
run_state_case SessionStart "{\"cwd\":\"$tmp\",\"session_id\":\"one\",\"source\":\"startup\"}" 'pts/1 codex exec review' >/dev/null
expect_state SessionStart-exec ''
run_state_case UserPromptSubmit "{\"cwd\":\"$tmp\",\"session_id\":\"one\",\"prompt\":\"hi\"}" >/dev/null
expect_state UserPromptSubmit working
run_state_case PreToolUse "{\"cwd\":\"$tmp\",\"session_id\":\"one\",\"tool_name\":\"Bash\",\"tool_input\":{\"command\":\"echo ok\"}}" >/dev/null
expect_state PreToolUse working

# Research-lane early pass with CONVEYOR_CODEX_RESEARCH_GUARD=1 must still emit working.
rm -f "$tmp/tmux.log"
rwt=$tmp-research
trap 'rm -rf "$tmp" "$rwt"' EXIT
git -C "$tmp" -c user.email=t@example.com -c user.name=t commit -q -m init
git -C "$tmp" worktree add -q --detach "$rwt" HEAD
mkdir -p "$rwt/reports"
: > "$rwt/reports/.gitignore"
out=$(XDG_DATA_HOME=$tmp/data XDG_STATE_HOME=$tmp/state CONVEYOR_TEST_SHM=$tmp/shm CONVEYOR_CODEX_RESEARCH_GUARD=1 \
  bash "$bridge" PreToolUse <<<"$(jq -cn --arg d "$rwt" '{cwd:$d,session_id:"one",tool_name:"Bash",tool_input:{command:"git status"}}')")
jq -e '. == {}' <<<"$out" >/dev/null || { echo "research early pass changed: $out" >&2; exit 1; }
expect_state PreToolUse-research-early-pass working

run_state_case PostToolUse "{\"cwd\":\"$tmp\",\"session_id\":\"one\",\"tool_name\":\"Read\",\"tool_input\":{}}" >/dev/null
expect_state PostToolUse working

out=$(run_state_case Stop "{\"cwd\":\"$tmp\",\"session_id\":\"one\",\"stop_hook_active\":false}" 'pts/1 codex' '')
jq -e '. == {}' <<<"$out" >/dev/null || { echo "Stop empty drain reply: $out" >&2; exit 1; }
expect_state Stop-idle idle

out=$(run_state_case Stop "{\"cwd\":\"$tmp\",\"session_id\":\"one\",\"stop_hook_active\":true}" 'pts/1 codex' 'ignored')
jq -e '. == {}' <<<"$out" >/dev/null || { echo "Stop active reply: $out" >&2; exit 1; }
expect_state Stop-active-idle idle

out=$(run_state_case Stop "{\"cwd\":\"$tmp\",\"session_id\":\"one\",\"stop_hook_active\":false}" 'pts/1 codex' 'pending wake')
jq -e '.decision == "block" and .reason == "pending wake"' <<<"$out" >/dev/null || { echo "Stop block reply: $out" >&2; exit 1; }
expect_state Stop-block ''

# Subagent payloads on non-SessionStart events must not overwrite parent pane state.
for ev in UserPromptSubmit PreToolUse PostToolUse Stop; do
  run_state_case "$ev" "{\"cwd\":\"$tmp\",\"session_id\":\"sub\",\"agent_id\":\"sub-1\",\"stop_hook_active\":false,\"tool_name\":\"Read\"}" >/dev/null
  expect_state "subagent-agent_id-$ev" ''
  run_state_case "$ev" "{\"cwd\":\"$tmp\",\"session_id\":\"sub\",\"parent_session_id\":\"one\",\"stop_hook_active\":false,\"tool_name\":\"Read\"}" >/dev/null
  expect_state "subagent-parent_session_id-$ev" ''
done

# Bug caught (#4005): nested `codex exec`, `--non-interactive`, and headless runs inherit TMUX/TMUX_PANE without
# agent_id/parent_session_id and must not overwrite the parent pane's state on any event.
for process in 'pts/1 /bin/codex exec -s read-only review' '?? codex' 'pts/1 codex --non-interactive'; do
  for ev in UserPromptSubmit PreToolUse PostToolUse Stop; do
    run_state_case "$ev" "{\"cwd\":\"$tmp\",\"session_id\":\"exec-1\",\"stop_hook_active\":false,\"tool_name\":\"Read\"}" "$process" >/dev/null
    expect_state "headless-$ev-$process" ''
  done
done

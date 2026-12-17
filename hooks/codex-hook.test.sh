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

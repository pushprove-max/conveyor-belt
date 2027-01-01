#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: research lane.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/agy.sh"

# A malformed research model used to reach the lane settings; it must be refused before any worktree is made.
t_researchmodel() {
  local out
  setup '[]'
  tune '.lanes.research = {model:"-bad", effort:"medium"}'
  out=$(loop lane research create 2>&1) && fail "lane research create accepted malformed model -bad"
  [[ $out == *"not a well-formed model name"* ]] \
    || fail "lane research create did not refuse malformed model -bad: $out"
  [ ! -e "$R-research" ] || fail "lane research create made a worktree for -bad"
}

# Research launches used to suppress user and project MCP servers.
t_researchmcp() {
  local pin=1234567890123456789012345678901234567890 engine w out
  agysetup '[]'
  local -x XDG_DATA_HOME="$STUB/data home" CODEX_HOME=$STUB/codex-home
  engine=$XDG_DATA_HOME/conveyor/versions/$pin/conveyor
  w=$R-research
  mkdir -p "$engine/lanes" "$CODEX_HOME"
  local -x PATH=$STUB/sandbox:$PATH TMPDIR=$STUB
  researchver "${engine%/conveyor}"
  researchtimeout
  tune --arg pin "$pin" '.plugin = {commit:$pin} | .lanes.research = {model:"m", effort:"high"}
    | .models = (.models // {})'
  researchexec_stubs
  out=$(loop lane research create 2>&1) || fail "$out"
  researchlaunch claude "$out" | jq -e '.env.CLAUDE_CODE_TMPDIR != null and
    .args == ["--permission-mode", "auto"]' >/dev/null &&
    jq -e '.model == "m" and .effortLevel == "high" and .enableAllProjectMcpServers and (has("mcpServers") | not)' "$w/.claude/settings.local.json" >/dev/null ||
    fail "default Claude launch blocks MCP: $out"

  tune '.lanes.research.cli = "codex" | .lanes.research.model = "x"'
  printf '%s\n' '[mcp_servers.mail]' 'command="mail"' > "$CODEX_HOME/config.toml"
  chmod u+w "$w" && mkdir "$w/.codex"
  printf '%s\n' '[mcp_servers.drive]' 'command="drive"' > "$w/.codex/config.toml"
  out=$(loop lane research create 2>&1) || fail "$out"
  checkcodexlaunch "$out" && jq -e '.args | all(startswith("mcp_servers.") | not)' "$STUB/exec-codex.json" >/dev/null ||
    fail "Codex misses guard hook or overrides MCP: $out"

  tune '.lanes.research = {cli:"opencode", model:"opencode:p/model", effort:"high"}'
  chmod u+w "$w" && mkdir -p "$XDG_CONFIG_HOME/opencode"
  echo '{"mcp":{"mail":{"type":"local","command":["mail"]}}}' > "$XDG_CONFIG_HOME/opencode/opencode.json"
  echo '{"mcp":{"drive":{"type":"local","command":["drive"]}},}' > "$w/opencode.jsonc"
  out=$(loop lane research create 2>&1) || fail "$out"
  researchlaunch opencode "$out" | jq -e --arg cfg "$ST/lanes/research-config" '
    .env.XDG_CONFIG_HOME == ($cfg + "/research.ochome") and .env.OPENCODE_CONFIG == ($cfg + "/research.opencode.json")
    and .env.OPENCODE_DISABLE_PROJECT_CONFIG == "1" and .env.CONVEYOR_GUARD_SETTINGS == ($cfg + "/research.settings")
    and .env.CONVEYOR_RESEARCH_CLI == "opencode" and .args == ["--auto"]' >/dev/null &&
    jq -e --arg p "file://$engine/opencode/v2" '.model == "p/model#high" and .mcp.mail.command == ["mail"] and .mcp.drive.command == ["drive"] and .plugin == [$p] and .permission == {skill: "deny"}' "$ST/lanes/research-config/research.opencode.json" >/dev/null ||
    fail "OpenCode misses project or global MCP or misses v2 guard plugin: $out"

  tune '.lanes.research = {cli:"antigravity", model:"gem-1", effort:"high"}'
  chmod u+w "$w" && mkdir "$w/.agents"
  echo '{"mcpServers":{"mail":{"command":"mail"}}}' > "$w/.agents/mcp_config.json"
  out=$(loop lane research create 2>&1) || fail "$out"
  researchlaunch agy "$out" | jq -e '.args == ["--model","gem-1","--effort","high","--mode","auto"]' >/dev/null &&
    jq -e '.mcpServers.mail.command == "mail"' "$w/.agents/mcp_config.json" >/dev/null ||
    fail "agy lost workspace MCP: $out"

  # Interactive hooks lost the Research lane before the shared service guard saw the restart.
  local restart='systemctl --user restart conveyor-machine.service' hooks=${engine%/conveyor}/hooks
  local -x CONVEYOR_FOREMAN_SESSION_PID=$$
  out=$(jq -cn --arg d "$w" --arg c "$restart" '{cwd:$d,session_id:"c1",tool_name:"Bash",tool_input:{command:$c}}' |
    bash "$hooks/codex-hook.sh" PreToolUse)
  jq -e '.hookSpecificOutput.permissionDecision == "allow"' <<<"$out" >/dev/null ||
    fail "direct Codex Research hook refused $restart: $out"
  out=$(jq -cn --arg d "$w" --arg c "$restart" '{cwd:$d,conversationId:"a1",toolCall:{name:"run_command",args:{CommandLine:$c}}}' |
    CONVEYOR_PROJECT_DIR=$(jq -er '.env.CONVEYOR_PROJECT_DIR' "$STUB/exec-agy.json") \
    CONVEYOR_RESEARCH_CLI=$(jq -er '.env.CONVEYOR_RESEARCH_CLI' "$STUB/exec-agy.json") \
    bash "$hooks/agy-hook.sh" PreToolUse)
  jq -e '.decision == "allow"' <<<"$out" >/dev/null || fail "Antigravity Research hook refused $restart: $out"
}

# Bug caught (follow-up to #3676): `lane research create` for opencode left $ld/ochome empty with no
# conveyor-foreman.js, no opencode-hook.sh launcher, and no link to conveyor/host.json, so starting OpenCode with the
# printed command never ran researchlane(), left the worktree at its old commit, and injected no research lane rules.
t_researchopencodestart() {
  local pin=1234567890123456789012345678901234567890 ver out cmd w c1 c2 c3 short2 short3 res
  setup '[]'
  local -x XDG_DATA_HOME="$STUB/data home"
  ver=$XDG_DATA_HOME/conveyor/versions/$pin
  mkdir -p "$ver/conveyor/lanes" "$XDG_CONFIG_HOME/conveyor" "$XDG_CONFIG_HOME/opencode/plugins"
  local -x PATH=$STUB/sandbox:$PATH TMPDIR=$STUB
  researchver "$ver"
  researchtimeout
  printf '{"mcp":{"ambient":{"type":"local","command":["false"]}}}\n' > "$XDG_CONFIG_HOME/opencode/opencode.json"
  printf 'export default { id: "user-other", async setup() {} }\n' > "$XDG_CONFIG_HOME/opencode/plugins/user-other.js"
  jq -n --arg m "$R" '{records:[{repo:"alpha",main:$m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  tune --arg pin "$pin" '.plugin = {commit:$pin}
    | .lanes.research = {cli:"opencode", model:"opencode:p/model", effort:"high"}'
  # stub: load OpenCode plugins from $XDG_CONFIG_HOME/opencode/plugins and run session.created -> context end-to-end
  cat > "$STUB/opencode" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
[ "${1:-}" != --version ] || { echo 'opencode v2.4.4'; exit 0; }
[ "$*" != 'run --help' ] || { printf '%s\n' '  --standalone' '  --archived'; exit 0; }
[ "${OPENCODE_DISABLE_PROJECT_CONFIG:-}" = 1 ] && [ "${OPENCODE_DISABLE_CLAUDE_CODE:-}" = 1 ] || { echo "missing isolation env" >&2; exit 1; }
jq -e '.mcp.ambient.command == ["false"]' "${OPENCODE_CONFIG:?}" >/dev/null || { echo "lost user MCP" >&2; exit 1; }
[ ! -e "$XDG_CONFIG_HOME/opencode/opencode.json" ] || { echo "leaked user opencode.json" >&2; exit 1; }
node --input-type=module -e '
import { existsSync, readdirSync } from "node:fs"
import { join } from "node:path"
import { pathToFileURL } from "node:url"
const dir = join(process.env.XDG_CONFIG_HOME || "", "opencode", "plugins")
const files = existsSync(dir) ? readdirSync(dir).filter(f => f.endsWith(".js")).sort() : []
const plugins = [], system = []
for (const file of files) {
  const { default: plugin } = await import(pathToFileURL(join(dir, file)))
  plugins.push(plugin.id)
  const hooks = {}
  let done
  const finished = new Promise(resolve => { done = resolve })
  async function* subscribe() {
    yield { type: "session.created", info: { id: "ses_res" } }
    await hooks.context({ sessionID: "ses_res", system })
    done()
  }
  await plugin.setup({ location: { directory: process.cwd() }, signal: AbortSignal.abort(), event: { subscribe }, session: { hook(k, v) { hooks[k] = v } } })
  await finished
}
console.log(JSON.stringify({ plugins, system: system.map(x => x.text) }))
'
EOF
  chmod +x "$STUB/opencode"

  c1=$(git -C "$R" rev-parse HEAD)
  out=$(loop lane research create 2>&1) || fail "create failed: $out"
  cmd=$(sed -n 's/^conveyor: start the research lane with: //p' <<<"$out")
  [ -n "$cmd" ] || fail "missing printed launch command: $out"
  w=$R-research
  echo v2 > "$R/a.txt" && git -C "$R" add a.txt && git -C "$R" commit -qm v2 && git -C "$R" push -q origin main
  c2=$(git -C "$R" rev-parse HEAD); short2=$(git -C "$R" rev-parse --short HEAD)

  res=$(PATH=$STUB:$PATH bash -c "$cmd") || fail "printed opencode command failed: $res"
  [ "$(jq -c '.plugins' <<<"$res")" = '["conveyor-foreman"]' ] || fail "expected only conveyor-foreman loaded: $res"
  [ "$(git -C "$w" rev-parse HEAD)" = "$c2" ] || fail "worktree stayed at $(git -C "$w" rev-parse HEAD), expected $c2 ($c1 was old): $res"
  [ ! -w "$w/a.txt" ] || fail "tracked file a.txt became writable after main-follow"
  jq -e --arg at "# Your code is main at $short2." '(.system | join("\n")) as $s
    | ($s | contains("Research lane:")) and ($s | contains("Tracked files in this worktree are read-only; write only under reports/research/."))
      and ($s | contains("reports/research/<today, YYYY-MM-DD>/<name>.md")) and ($s | contains("research-file --tell"))
      and ($s | contains($at)) and ($s | contains("Bash runs in a sandbox") | not)
      and ($s | contains("This session is now the Foreman") | not)' <<<"$res" >/dev/null \
    || fail "missing research lane start rules: $res"

  # Custom lanes.research.worktree in host.json must also work through the linked conveyor/ config under ochome.
  w=$T/$CASE/custom-res
  jq --arg w "$w" 'del(.records[0].lanes.research) | .lanes.research.worktree = $w' "$XDG_CONFIG_HOME/conveyor/host.json" > "$XDG_CONFIG_HOME/conveyor/host.new" \
    && mv "$XDG_CONFIG_HOME/conveyor/host.new" "$XDG_CONFIG_HOME/conveyor/host.json"
  out=$(loop lane research create 2>&1) || fail "custom create failed: $out"
  cmd=$(sed -n 's/^conveyor: start the research lane with: //p' <<<"$out")
  echo v3 > "$R/a.txt" && git -C "$R" add a.txt && git -C "$R" commit -qm v3 && git -C "$R" push -q origin main
  c3=$(git -C "$R" rev-parse HEAD); short3=$(git -C "$R" rev-parse --short HEAD)
  res=$(PATH=$STUB:$PATH bash -c "$cmd") || fail "custom printed opencode command failed: $res"
  [ "$(git -C "$w" rev-parse HEAD)" = "$c3" ] && jq -e --arg at "# Your code is main at $short3." '(.system | join("\n")) | contains($at)' <<<"$res" >/dev/null \
    || fail "custom worktree did not follow main via linked host.json: $res"
}

. "$(dirname "${BASH_SOURCE[0]}")/helpers/research.sh"

checkcodexlaunch() {
  researchlaunch codex "$1" | jq -e '.env.CONVEYOR_CODEX_RESEARCH_GUARD == "1" and
    .args[:11] == ["--sandbox","danger-full-access","--model","x","-c","model_reasoning_effort=high",
      "--enable","hooks","--dangerously-bypass-hook-trust","--disable","unified_exec_tty"]
    and .args[11] == "-c" and (.args[12] | startswith("hooks.PreToolUse="))' >/dev/null
}

checkcodexparity() { # <version dir> <worktree> <lane dir> <config dir> <quoted research-file>
  local ver=$1 w=$2 ld=$3 cfg=$4 rfq=$5 jail=$1/conveyor/lanes/research-bash out bad cmd hook rc
  tune '.lanes.research = {cli:"codex", model:"x", effort:"high"}'
  # Bug caught (E2, E3): Codex used --sandbox workspace-write (blocking research-file network/locks) and relied on
  # CODEX_HOME/hooks.json from foreman setup instead of passing -c hooks.PreToolUse=codex/guard.mjs directly.
  rm -f "$CODEX_HOME/hooks.json"
  out=$(loop lane research create 2>&1) || fail "codex create failed without foreman setup: $out"
  checkcodexlaunch "$out" || fail "codex launch missing direct guard hook or sandbox config: $out"
  [ ! -w "$w/a.txt" ] || fail "tracked file a.txt became writable under codex create"
  hook=$(python3 -I -c 'import json, sys, tomllib
cfg = json.load(sys.stdin)["args"][12]
print(tomllib.loads("h = " + cfg.split("=", 1)[1])["h"][0]["hooks"][0]["command"])' < "$STUB/exec-codex.json") || fail "could not parse codex hook from launch: $out"
  checkcodexquestions "$hook" "$w"
  for cmd in "git status" "${RESEARCH_COMMANDS[@]}" "$rfq --tell hi" "chmod u+w a.txt && printf x > a.txt"; do
    out=$(jq -cn --arg d "$w" --arg c "$cmd" '{session_id:"c1",cwd:$d,hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c}}' | bash -c "$hook" 2>&1) \
      || fail "codex guard hook denied allowed Bash ($cmd): $out"
    jq -e '.hookSpecificOutput.permissionDecision == "allow"' <<<"$out" >/dev/null || fail "codex guard hook missing allow ($cmd): $out"
    checkwrapped "codex-guard($cmd)" "$(jq -r '.hookSpecificOutput.updatedInput.command // empty' <<<"$out")" "$jail" "$w/reports/research" "$ld" "$cmd"
  done
  out=$(jq -cn --arg d "$w" --arg p $'*** Begin Patch\n*** Add File: reports/research/2026-12-17/p.md\n+hi\n*** End Patch\n' \
    '{session_id:"c1",cwd:$d,hook_event_name:"PreToolUse",tool_name:"apply_patch",tool_input:{input:$p}}' | bash -c "$hook" 2>&1) \
    || fail "codex guard hook denied reports/research/ apply_patch: $out"
  for bad in \
    "$(jq -cn --arg d "$w" --arg p $'*** Begin Patch\n*** Update File: reports/project.txt\n@@\n-project\n+x\n*** End Patch\n' '{session_id:"c1",cwd:$d,hook_event_name:"PreToolUse",tool_name:"apply_patch",tool_input:{input:$p}}')" \
    "$(jq -cn --arg d "$w" --arg p $'*** Begin Patch\n*** Update File: a.txt\n@@\n-one\n+two\n*** End Patch\n' '{session_id:"c1",cwd:$d,hook_event_name:"PreToolUse",tool_name:"apply_patch",tool_input:{input:$p}}')" \
    "$(jq -cn --arg d "$w" --arg p "*** Begin Patch"$'\n'"*** Add File: $cfg/research.settings"$'\n'"+{}"$'\n'"*** End Patch"$'\n' '{session_id:"c1",cwd:$d,hook_event_name:"PreToolUse",tool_name:"apply_patch",tool_input:{input:$p}}')"; do
    rc=0; out=$(bash -c "$hook" <<<"$bad" 2>&1) || rc=$?
    [ "$rc" = 2 ] || fail "codex guard hook allowed denied call (rc=$rc, $bad): $out"
    [[ $out == *"research lane"* ]] || fail "codex gave the wrong refusal for $bad: $out"
  done
  # Fail closed when codex lacks --dangerously-bypass-hook-trust (cxready).
  local oldcx=$T/$CASE/oldcodex; mkdir -p "$oldcx"
  # stub: older codex without --dangerously-bypass-hook-trust to test fail-closed create()
  printf '#!/usr/bin/env bash\n[ "${1:-}" = --version ] && { echo "codex-cli 0.1.0"; exit 0; }\necho "Usage: codex exec"\n' > "$oldcx/codex"
  chmod +x "$oldcx/codex"
  out=$(PATH=$oldcx:$PATH loop lane research create 2>&1) && fail "codex create succeeded on codex without hook trust bypass: $out"
  [[ $out == *"--dangerously-bypass-hook-trust"* ]] || fail "codex create failure did not explain missing hook flag: $out"
  # Fallback hooks/codex-hook.sh: skips duplicate guard under CONVEYOR_CODEX_RESEARCH_GUARD=1, enforces when unset.
  local -x CONVEYOR_FOREMAN_SESSION_PID=$$
  out=$(CONVEYOR_CODEX_RESEARCH_GUARD=1 bash "$ver/hooks/codex-hook.sh" PreToolUse \
    <<<"$(jq -cn --arg d "$w" '{cwd:$d,session_id:"c1",tool_name:"Bash",tool_input:{command:"git status"}}')")
  jq -e '. == {}' <<<"$out" >/dev/null || fail "codex-hook.sh did not pass when CONVEYOR_CODEX_RESEARCH_GUARD=1: $out"
  out=$(bash "$ver/hooks/codex-hook.sh" PreToolUse <<<"$(jq -cn --arg d "$w" '{cwd:$d,session_id:"c1",tool_name:"Bash",tool_input:{command:"git status"}}')")
  jq -e '.hookSpecificOutput.permissionDecision == "allow"' <<<"$out" >/dev/null || fail "codex-hook.sh did not allow wrapped Bash: $out"
  checkwrapped "codex-hook(git status)" "$(jq -r '.hookSpecificOutput.updatedInput.command // empty' <<<"$out")" "$jail" "$w/reports/research" "$ld" "git status"
  out=$(bash "$ver/hooks/codex-hook.sh" PreToolUse <<<"$(jq -cn --arg d "$w" --arg f "$w/reports/research/2026-12-17/r.md" '{cwd:$d,session_id:"c1",tool_name:"Write",tool_input:{file_path:$f,content:"hi"}}')")
  jq -e '. == {}' <<<"$out" >/dev/null || fail "codex-hook.sh denied Write under reports/research/: $out"
  out=$(bash "$ver/hooks/codex-hook.sh" PreToolUse <<<"$(jq -cn --arg d "$w" '{cwd:$d,session_id:"c1",tool_name:"Bash",tool_input:{command:"git commit -m x"}}')")
  checkwrapped "codex-hook(git commit)" "$(jq -r '.hookSpecificOutput.updatedInput.command // empty' <<<"$out")" "$jail" "$w/reports/research" "$ld" "git commit -m x"
  out=$(bash "$ver/hooks/codex-hook.sh" PreToolUse <<<"$(jq -cn --arg d "$R" '{cwd:$d,session_id:"c1",tool_name:"Bash",tool_input:{command:"python3 -c \"print(1)\""}}')")
  jq -e '. == {}' <<<"$out" >/dev/null || fail "codex-hook.sh applied research guard in main checkout: $out"
}

# Bug caught (#3678): Antigravity, OpenCode and Codex Research lane sessions used read-only/deny-all configs that
# blocked reports/ writes and research-file, or lacked research-bash sandboxing and standalone Codex guard hooks.
t_researchparity() {
  local pin=2234567890123456789012345678901234567890 ver w ld cfg out rfq
  agysetup '[]'
  local -x XDG_DATA_HOME="$STUB/data home" CODEX_HOME=$STUB/codex-home
  ver=$XDG_DATA_HOME/conveyor/versions/$pin
  w=$R-research
  ld=$ST/lanes/research
  cfg=$ST/lanes/research-config
  mkdir -p "$CODEX_HOME"
  # Tracked project reports used to stop even a read-only command in every CLI.
  local -x TMPDIR=$T/$CASE/tmp
  mkdir -p "$TMPDIR" "$R/reports"
  printf '.agents/\n.claude/\n' >> "$R/.gitignore"
  echo project > "$R/reports/project.txt"
  echo unrelated > "$R/reports/.gitignore"
  echo '{"name":"example"}' > "$R/package.json"
  echo x > "$R/README.md"
  git -C "$R" add reports .gitignore package.json README.md && git -C "$R" commit -qm reports || fail "track project reports"
  # SessionStart follows origin/main. Use the local fixture branch that contains the project reports.
  git -C "$R" remote set-url origin "$R" || fail "set the fixture's main as the research lane origin"
  local realpath_env=$PATH
  local -x PATH=$STUB/sandbox:$PATH
  researchver "$ver"
  researchtimeout
  rfq=$(printf %q "$ver/conveyor/lanes/research-file")
  tune --arg pin "$pin" '.plugin = {commit:$pin}
    | .models = (.models // {})'

  # Research rejected clones and Codex web tools even when the sandbox allowed network reads.
  local RESEARCH_COMMANDS=("curl https://example.com" "git clone --depth 1 https://example.com/repo.git reports/research/repo" "gh api repos/example/repo"
    "git commit -m x" "git push origin main" "reports/research/evil.sh" "bash reports/research/script.sh")
  # The guard used to parse report text as commands and refuse ordinary Python, grep and Git reads.
  local name REPORT_COMMAND report
  report=$(cat <<'READS'
{
set -e
command -v python3
python3 -c "print(1)"
python3 -m json.tool package.json
# fixed limit: reproduce the exact timeout and redirection the lane refused.
timeout 60 git log -1 2>/dev/null
/usr/bin/grep x README.md
git worktree list
git stash list
git config --get remote.origin.url
cat <<'REPORT'
| command | purpose |
| --- | --- |
| git push | publish |
REPORT
cat reports/project.txt
} > reports/research/
READS
  )
  for name in agy oc codex; do
    REPORT_COMMAND=$report$name.md
    RESEARCH_COMMANDS[7]=$REPORT_COMMAND
    "check${name}parity" "$ver" "$w" "$ld" "$cfg" "$rfq"
    checkreport "$name"
  done
  PATH=$realpath_env checkrealsandbox "$w" "$ld" "$cfg"

  # Claude Code behavior stays unchanged: CLAUDE_CODE_SHELL is still required when CONVEYOR_RESEARCH_CLI is unset or claude.
  tune '.lanes.research = {cli:"claude", model:"m", effort:"high"}'
  out=$(loop lane research create 2>&1) || fail "claude create failed: $out"
  jq -e --arg j "$ver/conveyor/lanes/research-bash" '.env.CLAUDE_CODE_SHELL == $j' "$w/.claude/settings.local.json" >/dev/null \
    || fail "claude settings lost CLAUDE_CODE_SHELL"
  REPORT_COMMAND=${report}claude.md
  RESEARCH_COMMANDS[7]=$REPORT_COMMAND
  checkclaudequestions "$w"
  checkclaudeweb "$ver" "$w" "${RESEARCH_COMMANDS[@]}"
  checkreport claude
  out=$(CLAUDE_CODE_SHELL=/bin/bash CONVEYOR_RESEARCH_CLI='' bash "$ver/conveyor/lanes/research.sh" guard \
    <<<"$(jq -cn --arg d "$w" '{cwd:$d,tool_name:"Bash",tool_input:{command:"git status"}}')")
  jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains("sandboxed shell"))' <<<"$out" >/dev/null \
    || fail "claude guard did not require CLAUDE_CODE_SHELL when CONVEYOR_RESEARCH_CLI is unset: $out"
  # A missing lane folder must never leave a CLI free to run the original command.
  for name in antigravity codex opencode; do
    out=$(CONVEYOR_RESEARCH_CLI=$name CONVEYOR_RESEARCH_DIR='' CONVEYOR_RESEARCH_REPORTS=$w/reports/research \
      bash "$ver/conveyor/lanes/research.sh" guard <<<'{"tool_name":"Bash","tool_input":{"command":"git status"}}')
    jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains("sandboxed shell"))' <<<"$out" >/dev/null \
      || fail "$name guard allowed git status without the lane folder: $out"
  done
}

# Bug caught (#3678): research-file required fd 7/6 from research-bash and failed in non-Claude Research lane sessions.
t_researchfiledirect() {
  local w ld bin out calls startf wake
  setup '[]'
  w=$R-research
  ld=$ST/lanes/research
  git -C "$R" remote set-url origin https://github.com/example/alpha.git || git -C "$R" remote add origin https://github.com/example/alpha.git
  git -C "$R" worktree add -q --detach "$w" HEAD || fail "worktree add failed"
  mkdir -p "$w/reports/research" "$ld" "$XDG_CONFIG_HOME/conveyor"
  echo '*' > "$w/reports/research/.gitignore"
  bin=$STUB/rf-bin
  mkdir -p "$bin"
  # stub: gh records arguments and returns a fake issue link so filing tests never reach GitHub.
  cat > "$bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$STUB/rf-gh"
if [ "$2" = view ]; then
  jq -cn --argjson n "$3" '{number:$n,url:"https://github.com/example/alpha/issues/\($n)",
    state:(if $n == 99 then "OPEN" else "CLOSED" end),stateReason:"COMPLETED"}'
  exit
fi
if [ "$2" = edit ]; then cat "$5" > "$STUB/rf-body"; else cat "$6" > "$STUB/rf-body"; fi
echo 'https://github.com/example/alpha/issues/99'
EOF
  chmod +x "$bin/gh"
  calls=$STUB/rf-calls
  startf=$STUB/rf-start
  echo queue > "$startf"
  jq -cn --arg m "$R" '{records:[{repo:"alpha", main:$m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  local -x CONVEYOR_FOREMAN_ASK="echo \"\$CONVEYOR_REPO \$CONVEYOR_CMD\" >> \"$calls\"; case \$CONVEYOR_CMD in control) printf '{\"start\":\"%s\"}\n' \"\$(cat \"$startf\")\" ;; 'control start '*) set -- \$CONVEYOR_CMD; echo \"\$3\" > \"$startf\" ;; 'control adopt'*) echo '{\"held\":[99]}' ;; 'plugin-issue --judge') echo 'project: own code' ;; esac"
  local -x PATH="$bin:$PATH"

  # A missing page mockup used to reach gh. A failed store must stop it too.
  local body=$'Benefit: cuts scan time.\n.claude/dashboard/index.html\n## Done when\n- Scan completes in 1s.'
  mkdir -p "$R/.claude/dashboard"
  touch "$R/.claude/dashboard/index.html" "$R/.claude/dashboard/example.js"
  git -C "$R" add -f .claude/dashboard/index.html .claude/dashboard/example.js
  tune '.review.pageFiles=[".claude/dashboard/"]'
  echo '<html>private design</html>' > "$w/reports/research/tabs.html"
  echo 'private notes' > "$w/notes.txt"
  local -x CONVEYOR_RESEARCH_DIR=$ld
  out=$(cd "$w" && "$SRC/lanes/research-file" "Page" <<<"$body" 2>&1) && fail "filed without mockup"
  [[ $out == *--mockup*reports/research/tabs.html* ]] || fail "missing candidate: $out"
  out=$(cd "$w" && "$SRC/lanes/research-file" "Path" <<<'reports/research/tabs.html' 2>&1) && fail "filed private path"
  [[ $out == *--attach*reports/research/tabs.html* ]] || fail "missing path: $out"
  out=$(cd "$w" && "$SRC/lanes/research-file" "Dependency" <<<'Depends on #12 (text)' 2>&1) && fail "filed unread dependency"
  [[ $out == *'Depends on: #12'* ]] || fail "missing dependency form: $out"
  out=$(cd "$w" && "$SRC/lanes/research-file" "Dependency" <<<'Benefit: the tabs match the mockup. Depends on: #4344' 2>&1) && fail "filed inline dependency"
  [[ $out == *'line 1: write Depends on: #12'* ]] || fail "missing inline dependency form: $out"
  out=$(cd "$w" && "$SRC/lanes/research-file" "Folder" <<<"${body%/index.html*}" 2>&1) && fail "filed page folder without mockup"
  [[ $out == *'.claude/dashboard/ needs --mockup'* ]] || fail "missed folder without slash: $out"
  touch "$ST/mockups"
  out=$(cd "$w" && "$SRC/lanes/research-file" "Notes" --attach notes.txt <<<"$body" --no-mockup "data only" 2>&1) && fail "filed on store failure"
  [[ $out == *'store failed'* && ! -e "$STUB/rf-gh" ]] || fail "gh ran or wrong refusal: $out"
  rm -f "$ST/mockups"

  # The issue starts held and its card gets the actual inputs, while gh gets only the names.
  # Prose, tracked basenames and folders used to be refused as private paths.
  body+=$'\nCheck CI/CD and/or example.js in .claude/dashboard. Part 1/3 runs 24/7.\nDepends on the host setting\nDepends on: #7, #9, other-org/tools#3'
  echo '<nav><button onclick="document.title=1">Tests</button></nav><button onclick="document.title=2">Patterns</button>' > "$w/reports/research/tabs.html"
  out=$(cd "$w" && CONVEYOR_RESEARCH_CLI=antigravity "$SRC/lanes/research-file" "Speed up scan" \
    --mockup reports/research/tabs.html --view-click initial --view-click Tests --view-click 'Tests > Patterns' --attach notes.txt --last <<<"$body" 2>&1) || fail "direct research-file failed: $out"
  local posted
  posted=$(cat "$STUB/rf-body")
  # The host has no local engine. Both pages must open Patterns; steps with no view or no audit= compare the wrong pane.
  [[ $posted == *'node "$CONVEYOR_ENGINE/../.claude/scripts/mockup-diff.mjs"'*'--mockup-click Tests --page-click Tests --mockup-click Patterns --page-click Patterns'*'bash "$CONVEYOR_ENGINE"/conveyor.sh'* ]] || fail "wrong host commands: $posted"
  [[ $posted == *mockup-diff.mjs*'Take pictures with '*'shots "$PWD.mockup.html" .claude/dashboard/index.html'*'name the view in the page argument of both commands'*'&audit=perf'*'Mockup: stored'*'Attached: notes.txt'* && $posted != *private* ]] || fail "wrong posted text: $posted"
  ( . "$SRC/lib/mockup.sh"; MOCKUPS=$ST/mockups cardmockup "$w" 99 "$(jq -cn --arg body "$posted" '{body:$body}')" ) || fail "card copy failed"
  cmp "$w/reports/research/tabs.html" "$w.mockup.html" && cmp "$w/notes.txt" "$w.attachments.d/notes.txt" || fail "wrong card inputs"
  [[ $out == *'https://github.com/example/alpha/issues/99'* ]] || fail "missing issue URL: $out"
  grep -qxF 'alpha control start held' "$calls" && grep -qxF 'alpha control adopt 99' "$calls" && grep -qxF 'alpha control start queue filed' "$calls" \
    || fail "direct research-file did not hold/adopt/restore: $(cat "$calls")"
  [ "$(cat "$startf")" = queue ] || fail "start did not return to queue: $(cat "$startf")"

  # A body edit must accept the generated commands and still check the page they name.
  local edited
  edited=$(sed '/^Mockup: stored/,$d' <<<"$posted")
  out=$(cd "$w" && "$SRC/lanes/research-file" --edit 99 --mockup reports/research/tabs.html --attach notes.txt \
    --view-click initial --view-click Tests --view-click 'Tests > Patterns' <<<"${edited/scan time/scan duration}" 2>&1) || fail "cannot edit generated steps: $out"
  grep -q 'scan duration' "$STUB/rf-body" || fail "body edit was not posted"

  # Updating an open issue must leave the running card's first copy alone and keep its covered views.
  echo '<html>second design</html>' > "$w/reports/research/tabs.html"
  out=$(cd "$w" && "$SRC/lanes/research-file" --mockup-update 99 reports/research/tabs.html 2>&1) || fail "mockup update: $out"
  cmp "$w/reports/research/tabs.html" "$ST/mockups/99.html" && grep -q 'Patterns' "$w.mockup.html" || fail "wrong updated mockup"
  local index=${ld%/*}/research-filer/issue-99.json
  jq -e '.covered == ["initial","Tests","Tests > Patterns"]' "$index" >/dev/null || fail "mockup update dropped covered views"
  # A follow-up inherits the updated mockup and the attachments from the original filing.
  fx_in 'cardmockup "$STUB/child" 100 "{\"body\":\"Follow-up to #99 (Conveyor card c1-99)\"}"'
  [ "$RC" = 0 ] && cmp "$ST/mockups/99.html" "$STUB/child.mockup.html" && cmp "$w/notes.txt" "$STUB/child.attachments.d/notes.txt" || fail "follow-up lost parent files"
  fx_in 'SLICEP=100 SLICEJ="{\"body\":\"Follow-up of #99: slice 1 of 2. Conveyor card c1-99\"}"
    cardmockup "$STUB/grandchild" 101 "{\"body\":\"Follow-up to #100 (Conveyor card c1-100)\"}"'
  [ "$RC" = 0 ] && cmp "$ST/mockups/99.html" "$STUB/grandchild.mockup.html" && cmp "$w/notes.txt" "$STUB/grandchild.attachments.d/notes.txt" || fail "follow-up of a slice lost ancestor files"
  out=$(cd "$w" && "$SRC/lanes/research-file" --mockup-update 98 reports/research/tabs.html 2>&1) && fail "updated completed issue"
  [[ $out == *'#98 is already completed'* && ! -f "$ST/mockups/98.html" ]] || fail "missing completed issue: $out"

  # An explicit withdrawal must remove both the next card's spec and the views counted for later filings.
  out=$(cd "$w" && "$SRC/lanes/research-file" --edit 99 --no-mockup "data only" <<<"$body" 2>&1) || fail "withdraw mockup: $out"
  grep -qxF 'Mockup: none (data only)' "$STUB/rf-body" && [ ! -e "$ST/mockups/99.html" ] && [ ! -e "$ST/mockups/99.bundle" ] && [ ! -e "$index" ] \
    || fail "withdrawn mockup still approved or counted"
  check_lane_attachments "$w"

  # 2. Invalid issue body (missing Done when) is refused before gh runs.
  rm -f "$STUB/rf-gh"
  out=$(cd "$w" && CONVEYOR_RESEARCH_CLI=opencode CONVEYOR_RESEARCH_DIR=$ld bash "$SRC/lanes/research-file" "Bad issue" \
    <<<'Benefit: something.' 2>&1) && fail "direct research-file accepted issue without Done when: $out"
  [ ! -e "$STUB/rf-gh" ] || fail "gh ran despite refused body"

  # 3. Direct --tell sends a wake to the project's Foreman pending directory (works even with CONVEYOR_RESEARCH_DIR unset, as in Codex).
  out=$(cd "$w" && env -u CONVEYOR_RESEARCH_DIR CONVEYOR_RESEARCH_CLI=codex bash "$SRC/lanes/research-file" --tell "Found a bottleneck" 2>&1) \
    || fail "direct research-file --tell failed: $out"
  wake=$(cat "$ST/foreman/pending"/*.wake 2>/dev/null)
  [[ $wake == *'Message from the research lane: Found a bottleneck'* ]] || fail "missing Foreman wake: $wake"

  # 4. Direct mode still refuses under CONVEYOR_RESEARCH_CLI=claude and outside a research worktree.
  out=$(cd "$w" && CONVEYOR_RESEARCH_CLI=claude bash "$SRC/lanes/research-file" --tell "no pipe" 2>&1) \
    && fail "research-file allowed direct mode for claude: $out"
  [[ $out == *'no filer here'* ]] || fail "unexpected claude error: $out"
  out=$(cd "$R" && CONVEYOR_RESEARCH_CLI=codex bash "$SRC/lanes/research-file" --tell "in main" 2>&1) \
    && fail "research-file allowed direct mode in main checkout: $out"
  [[ $out == *'no filer here'* ]] || fail "unexpected main-checkout error: $out"
}

# Bug caught (SSOT audit): lanenote() was duplicated in lib/lane.sh and lanes/research.sh with drifted comments and
# interfaces instead of one shared conveyor/lib/lanenote.sh helper sourced by both. Verifies the single shared
# definition, real fast/research create callers, symlink/NUL record matching, lock-before-read, and error messages.
t_lanenote() {
  local pin=3234567890123456789012345678901234567890 engine host link out fb realflock pid
  setup '[]'
  local -x XDG_DATA_HOME="$STUB/data home"
  engine=$XDG_DATA_HOME/conveyor/versions/$pin/conveyor
  mkdir -p "$engine/lanes" "$XDG_CONFIG_HOME/conveyor"
  local -x PATH=$STUB/sandbox:$PATH TMPDIR=$STUB
  researchver "${engine%/conveyor}"
  researchtimeout
  tune --arg pin "$pin" '.plugin = {commit:$pin} | .lanes.research = {model:"m", effort:"high"}'

  # 1. Single shared helper: lib/lanenote.sh defines lanenote, lib/lane.sh loads it from there, and no second copy exists.
  [ -f "$SRC/lib/lanenote.sh" ] || fail "missing shared helper conveyor/lib/lanenote.sh"
  out=$(bash -c 'shopt -s extdebug; . "$1/lib/lane.sh" && declare -F lanenote' _ "$SRC" 2>&1) \
    || fail "lib/lane.sh did not provide lanenote: $out"
  [[ $out == *" $SRC/lib/lanenote.sh" ]] || fail "lib/lane.sh loaded lanenote from wrong file: $out"
  # Source-tree check: no runtime call can exhaustively prove no other file under conveyor/ defines a duplicate lanenote().
  out=$(grep -rnE '^[[:space:]]*(function[[:space:]]+)?lanenote[[:space:]]*\(\)' "$SRC" --exclude='*.test.sh')
  [ "$(wc -l <<<"$out")" = 1 ] && [[ $out == "$SRC/lib/lanenote.sh:"* ]] \
    || fail "expected lanenote() defined only in conveyor/lib/lanenote.sh, got: $out"

  # 2. Direct helper edge cases: missing host file returns 0 without creating it; non-existent main directory returns 1.
  host=$XDG_CONFIG_HOME/conveyor/host.json
  ( . "$SRC/lib/lanenote.sh" && lanenote "$host" fast "$R" "$R-fast-lane" ) \
    || fail "lanenote failed when host file does not exist"
  [ ! -e "$host" ] && [ ! -e "$host.lock" ] || fail "lanenote created host or lock file when host file was missing"
  ( . "$SRC/lib/lanenote.sh" && lanenote "$host" fast "$T/$CASE/no-such-dir" "$R-fast-lane" ) \
    && fail "lanenote accepted non-existent main directory"

  # 3. Real callers with symlinked main and a sibling record containing tab/newline, plus lock-before-read check.
  link=$T/$CASE/main-link; ln -s "$R" "$link"
  jq -cn --arg odd $'/tmp/a\tb\nc' --arg m "$link/." '{records:[{repo:"odd",main:$odd},{repo:"alpha",main:$m}]}' > "$host"
  fb=$T/$CASE/flockbin; mkdir -p "$fb"; mkfifo "$T/$CASE/flock.ready"
  realflock=$(type -P flock)
  printf '#!/usr/bin/env bash\nif [[ /dev/fd/9 -ef %q ]]; then echo ready > %q; fi\nexec %q "$@"\n' \
    "$host.lock" "$T/$CASE/flock.ready" "$realflock" > "$fb/flock"
  chmod +x "$fb/flock"
  ( exec 9>>"$host.lock" && "$realflock" 9 || exit 1
    ( PATH=$fb:$PATH loop lane fast create >"$T/$CASE/fast.out" 2>&1 ) 9>&- &
    pid=$!
    # Open both ends so the timer also covers a caller that never reaches the host lock.
    read -r -t "$(loadlimit 10)" _ <> "$T/$CASE/flock.ready" || { exec 9>&-; kill "$pid" 2>/dev/null; wait "$pid"; exit 1; }
    jq '.mode = "pause"' "$host" > "$host.tmp" && mv "$host.tmp" "$host"
    exec 9>&-
    wait "$pid"
  ) || fail "lane fast create failed under lock contention: $(cat "$T/$CASE/fast.out" 2>/dev/null)"
  jq -e --arg w "$R-fast-lane" '.mode == "pause" and .records[1].lanes.fast.worktree == $w and (.records[0].lanes // null) == null' "$host" >/dev/null \
    || fail "lane fast create lost concurrent update or wrote wrong record: $(cat "$host")"

  # Re-running lane fast create (already-exists path) also updates lanes.fast.worktree.
  jq 'del(.records[1].lanes)' "$host" > "$host.tmp" && mv "$host.tmp" "$host"
  out=$(loop lane fast create 2>&1) || fail "re-run lane fast create failed: $out"
  jq -e --arg w "$R-fast-lane" '.records[1].lanes.fast.worktree == $w' "$host" >/dev/null \
    || fail "re-run lane fast create did not write lanes.fast.worktree: $(cat "$host")"

  # Real research caller writes lanes.research.worktree while preserving lanes.fast.worktree.
  out=$(loop lane research create 2>&1) || fail "lane research create failed: $out"
  jq -e --arg f "$R-fast-lane" --arg r "$R-research" \
    '.records[1].lanes.fast.worktree == $f and .records[1].lanes.research.worktree == $r' "$host" >/dev/null \
    || fail "lane research create did not write lanes.research.worktree alongside fast: $(cat "$host")"

  # 4. Missing record stderr messages (exit 0) for both lanes.
  echo '{"records":[{"repo":"other","main":"/no/such/path"}]}' > "$host"
  out=$(loop lane fast create 2>&1 >/dev/null) || fail "lane fast create failed on missing record: $out"
  [[ $out == *"conveyor: the host file $host has no record of this checkout: the Board shows this lane once a record's lanes.fast.worktree names $R-fast-lane"* ]] \
    || fail "wrong missing-record message for fast lane: $out"
  out=$(loop lane research create 2>&1 >/dev/null) || fail "lane research create failed on missing record: $out"
  [[ $out == *"conveyor: the host file $host has no record of this checkout: the Board shows this lane once a record's lanes.research.worktree names $R-research"* ]] \
    || fail "wrong missing-record message for research lane: $out"

  # 5. Check both lanes' write errors and the fast lane's temp-file cleanup.
  # Fast lane keeps lanes:"bad" so lanepath() succeeds while lanenote()'s jq write fails and removes $host.lane.$$.
  jq -cn --arg m "$R" '{records:[{repo:"alpha",main:$m,lanes:"bad"}]}' > "$host"
  out=$(loop lane fast create 2>&1 >/dev/null) && fail "lane fast create succeeded on unwritable lanes object: $out"
  [[ $out == *"conveyor: the lane's folder $R-fast-lane could not be written into the host file $host: the Board does not show this lane"* ]] \
    || fail "wrong write-failure message for fast lane: $out"
  compgen -G "$host.lane.*" >/dev/null && fail "left behind temp file after fast lane write failure: $(ls "$host.lane."*)"
  # Research lane validates host.json lanes before lanenote(), so use valid host.json and a directory at $host.lock.
  jq -cn --arg m "$R" '{records:[{repo:"alpha",main:$m}]}' > "$host" && rm -f "$host.lock" && mkdir -p "$host.lock"
  out=$(loop lane research create 2>&1 >/dev/null) && fail "lane research create succeeded on unwritable host lock: $out"
  [[ $out == *"conveyor: the lane's folder $R-research could not be written into the host file $host: the Board does not show this lane"* ]] \
    || fail "wrong write-failure message for research lane: $out"
  return 0
}

# Bug caught (#3758): conveyor/lanes/research.sh read only top-level .lanes.research.worktree, ignoring the matching
# project record's records[].lanes.research.worktree on multi-project hosts.
t_researchrecordwt() {
  local pin=6234567890123456789012345678901234567890 engine host other link other_wt rec_wt top_wt out
  setup '[]'
  local -x XDG_DATA_HOME="$STUB/data home"
  engine=$XDG_DATA_HOME/conveyor/versions/$pin/conveyor
  host=$XDG_CONFIG_HOME/conveyor/host.json
  mkdir -p "$engine/lanes" "$XDG_CONFIG_HOME/conveyor"
  local -x PATH=$STUB/sandbox:$PATH TMPDIR=$STUB
  researchver "${engine%/conveyor}"
  researchtimeout
  tune --arg pin "$pin" '.plugin = {commit:$pin} | .lanes.research = {model:"m", effort:"high"}'

  other=$T/$CASE/other; mkdir -p "$other"
  link=$T/$CASE/main-link; ln -s "$R" "$link"
  other_wt=$T/$CASE/other-wt; rec_wt=$T/$CASE/rec-wt; top_wt=$T/$CASE/top-wt
  jq -cn --arg om "$other" --arg ow "$other_wt" --arg m "$link/." --arg rw "$rec_wt" --arg tw "$top_wt" \
    '{records:[{repo:"other",main:$om,lanes:{research:{worktree:$ow}}},{repo:"alpha",main:$m,lanes:{research:{worktree:$rw}}}],lanes:{research:{worktree:$tw}}}' > "$host"

  # 1. Matching record's worktree (matched via symlink + trailing /.) beats top-level and sibling record.
  out=$(loop lane research create 2>&1) || fail "record create failed: $out"
  [ -d "$rec_wt" ] && [ ! -e "$top_wt" ] && [ ! -e "$other_wt" ] && [ ! -e "$R-research" ] \
    || fail "expected record worktree $rec_wt (not $top_wt, $other_wt, or $R-research): $out"
  jq -e --arg ow "$other_wt" --arg rw "$rec_wt" \
    '.records[0].lanes.research.worktree == $ow and .records[1].lanes.research.worktree == $rw' "$host" >/dev/null \
    || fail "record worktrees changed unexpectedly: $(cat "$host")"

  # 2. Empty per-record worktree falls back to top-level .lanes.research.worktree without touching sibling record.
  jq '.records[1].lanes.research.worktree = ""' "$host" > "$host.new" && mv "$host.new" "$host"
  out=$(loop lane research create 2>&1) || fail "top-level fallback create failed: $out"
  [ -d "$top_wt" ] && [ ! -e "$other_wt" ] && [ ! -e "$R-research" ] \
    || fail "expected top-level fallback worktree $top_wt: $out"
  jq -e --arg ow "$other_wt" --arg tw "$top_wt" \
    '.records[0].lanes.research.worktree == $ow and .records[1].lanes.research.worktree == $tw' "$host" >/dev/null \
    || fail "top-level fallback did not preserve sibling or record lane: $(cat "$host")"

  # 3. Absent record and top-level worktrees fall back to $R-research.
  jq 'del(.records[1].lanes.research, .lanes)' "$host" > "$host.new" && mv "$host.new" "$host"
  out=$(loop lane research create 2>&1) || fail "default fallback create failed: $out"
  [ -d "$R-research" ] && [ ! -e "$other_wt" ] \
    || fail "expected default fallback worktree $R-research: $out"
  return 0
}

# Bug caught (#3767): start() read only CONVEYOR_INTERACTIVE_CLI (matching agy) while guard() read only
# CONVEYOR_RESEARCH_CLI (matching antigravity), so either env var alone or both together gave mismatched modes.
t_researchclienv() {
  local row r i exp s_out g_out s_mode g_mode d=$T/$CASE rdir=$T/$CASE/r ldir=$T/$CASE/ld ev
  mkdir -p "$rdir" "$ldir"
  for row in "antigravity|-|nonclaude" "codex|-|nonclaude" "opencode|-|nonclaude" "agy|-|nonclaude" \
    "-|agy|nonclaude" "-|codex|nonclaude" "-|opencode|nonclaude" "=|agy|nonclaude" "=|codex|nonclaude" \
    "claude|codex|claude" "unknown|codex|claude" "opencode|agy|nonclaude" "agy|claude|nonclaude" "-|-|claude" "=|=|claude"; do
    IFS='|' read -r r i exp <<<"$row"
    ev=(env -u CONVEYOR_RESEARCH_CLI -u CONVEYOR_INTERACTIVE_CLI -u CONVEYOR_LANE "CLAUDE_CODE_SHELL=/bin/bash" "CONVEYOR_RESEARCH_REPORTS=$rdir" "CONVEYOR_RESEARCH_DIR=$ldir")
    [ "$r" = - ] || ev+=("CONVEYOR_RESEARCH_CLI=${r#=}")
    [ "$i" = - ] || ev+=("CONVEYOR_INTERACTIVE_CLI=${i#=}")
    s_out=$("${ev[@]}" bash "$SRC/lanes/research.sh" start <<<"$(jq -cn --arg d "$d" '{source:"compact",cwd:$d}')")
    g_out=$("${ev[@]}" bash "$SRC/lanes/research.sh" guard <<<"$(jq -cn --arg d "$d" '{cwd:$d,tool_name:"Bash",tool_input:{command:"git status"}}')")
    s_mode=bad
    [[ $s_out == *"Shell commands can reach the network"* && $s_out != *"Bash has no network"* ]] ||
      fail "CLI env ($r, $i): start misstates shell network access: $s_out"
    [[ $s_out == *"git clone"*"under reports/research/"* ]] ||
      fail "CLI env ($r, $i): start omits a writable clone destination: $s_out"
    [[ $s_out == *"Tracked files in this worktree are read-only"* && $s_out != *"Bash runs in a sandbox"* ]] && s_mode=nonclaude
    [[ $s_out == *"Bash runs in a sandbox"* ]] && s_mode=claude
    g_mode=bad
    jq -e '.hookSpecificOutput.updatedInput.command | strings | contains("research-bash")' <<<"$g_out" >/dev/null 2>&1 && g_mode=nonclaude
    jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains("is not the one Claude Code runs here"))' <<<"$g_out" >/dev/null 2>&1 && g_mode=claude
    [ "$s_mode" = "$exp" ] && [ "$g_mode" = "$exp" ] || fail "CLI env ($r, $i): want $exp, got start=$s_mode guard=$g_mode (start=$s_out guard=$g_out)"
  done
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: research lane.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/agy.sh"

# A stale research model used to reach the lane settings and fail only when Claude started.
t_researchmodel() {
  local out models
  setup '[]'
  tune '.lanes.research = {model:"claude-stale", effort:"medium"}'
  models=$(jq -r '.models.allowed.claude | join(", ")' "$R/.conveyor/project.json")
  out=$(loop lane research create 2>&1) && fail "lane research create accepted claude-stale"
  [[ $out == *"the research lane's model claude-stale is not one of the models in force ($models)"* ]] \
    || fail "lane research create did not name claude-stale and the Claude models ($models): $out"
  [ ! -e "$R-research" ] || fail "lane research create made a worktree for claude-stale"
}

# A bare launch inherited external write tools. Check the command and files together as the lane changes CLI.
t_researchmcp() {
  local pin=1234567890123456789012345678901234567890 engine w out hook
  agysetup '[]'
  local -x XDG_DATA_HOME="$STUB/data home" CODEX_HOME=$STUB/codex-home
  engine=$XDG_DATA_HOME/conveyor/versions/$pin/conveyor
  w=$R-research
  mkdir -p "$engine/lanes" "$CODEX_HOME"
  # The probe needs a working shell even on hosts without a sandbox.
  ln -s "$(type -P true)" "$engine/lanes/research-bash"
  ln -s "$SRC/agy" "$SRC/codex" "$SRC/opencode" "$engine/"
  tune --arg pin "$pin" '.plugin = {commit:$pin} | .lanes.research = {model:"m", effort:"high"}
    | .models.allowed += {"codex-builder":["x"], opencode:["opencode:p/model"], antigravity:["gem-1"]}'
  out=$(loop lane research create 2>&1) || fail "$out"
  [[ $out == *"&& claude --strict-mcp-config --mcp-config /dev/null --permission-mode auto" ]] &&
    jq -e '.model == "m" and .effortLevel == "high" and .enableAllProjectMcpServers == false and .mcpServers == {}' "$w/.claude/settings.local.json" >/dev/null ||
    fail "default Claude launch inherits MCP: $out"

  tune '.lanes.research.cli = "codex" | .lanes.research.model = .models.allowed.codex[0]'
  out=$(loop lane research create 2>&1) && fail "accepted a reviewer-only Codex model"
  [[ $out == *"not one of the models in force (x)"* ]] || fail "wrong builder list: $out"
  tune '.lanes.research.model = "x"'
  printf '%s\n' '[mcp_servers.mail]' 'command="mail"' > "$CODEX_HOME/config.toml"
  chmod u+w "$w" && mkdir "$w/.codex"
  printf '%s\n' '[mcp_servers.drive]' 'command="drive"' > "$w/.codex/config.toml"
  out=$(loop lane research create 2>&1) || fail "$out"
  [[ $out == *"CONVEYOR_CODEX_RESEARCH_GUARD=1 codex --sandbox danger-full-access --model x -c model_reasoning_effort=high --enable hooks --dangerously-bypass-hook-trust --disable unified_exec_tty -c hooks.PreToolUse="* ]] \
    && [[ $out == *"-c mcp_servers.drive.enabled=false"*"-c mcp_servers.mail.enabled=false"* ]] ||
    fail "Codex misses guard hook or inherits project or home MCP: $out"

  tune '.lanes.research = {cli:"opencode", model:"opencode:p/model", effort:"high"}'
  out=$(loop lane research create 2>&1) || fail "$out"
  [[ $out == *"XDG_CONFIG_HOME=$ST/lanes/research-config/research.ochome OPENCODE_CONFIG=$ST/lanes/research-config/research.opencode.json OPENCODE_DISABLE_PROJECT_CONFIG=1"*"CONVEYOR_GUARD_SETTINGS=$ST/lanes/research-config/research.settings"*"CONVEYOR_RESEARCH_CLI=opencode"*'opencode --model p/model#high --auto' ]] &&
    jq -e --arg p "file://$engine/opencode/v2" '.mcp == {} and .plugin == [$p] and .permission == {skill: "deny"}' "$ST/lanes/research-config/research.opencode.json" >/dev/null ||
    fail "OpenCode inherits project or global MCP or misses v2 guard plugin: $out"

  tune '.lanes.research = {cli:"antigravity", model:"gem-1", effort:"high"}'
  chmod u+w "$w" && mkdir "$w/.agents"
  ln -s "$CODEX_HOME/config.toml" "$w/.agents/mcp_config.json"
  out=$(loop lane research create 2>&1) && fail "agy followed an MCP link outside the lane"
  [[ $out == *"cannot replace"* ]] && grep -q mail "$CODEX_HOME/config.toml" || fail "unsafe MCP write: $out"
  rm "$w/.agents/mcp_config.json"
  out=$(loop lane research create 2>&1) || fail "$out"
  [[ $out == *"agy --model gem-1 --effort high --mode auto" ]] && jq -e '.mcpServers == {}' "$w/.agents/mcp_config.json" >/dev/null ||
    fail "agy inherits workspace MCP: $out"
  hook=$(jq -er '.[].PreToolUse[] | select(.matcher == "*") | .hooks[].command' "$w/.agents/hooks.json") || fail "missing agy guard"
  bash -c "$hook" <<<'{"toolCall":{"name":"call_mcp_tool","args":{"ServerName":"mail","ToolName":"send"}}}' |
    jq -e '.decision == "deny" and (.reason | contains("MCP call"))' >/dev/null || fail "agy allowed ambient mail: $hook"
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
  ln -s "$SRC/../hooks" "$ver/hooks"
  local p
  for p in "$SRC"/*; do [ "${p##*/}" = lanes ] || ln -s "$p" "$ver/conveyor/"; done
  for p in "$SRC"/lanes/*; do [ "${p##*/}" = research-bash ] || ln -s "$p" "$ver/conveyor/lanes/"; done
  ln -s "$(type -P true)" "$ver/conveyor/lanes/research-bash"
  printf '{"mcp":{"ambient":{"type":"local","command":["false"]}}}\n' > "$XDG_CONFIG_HOME/opencode/opencode.json"
  printf 'export default { id: "user-other", async setup() {} }\n' > "$XDG_CONFIG_HOME/opencode/plugins/user-other.js"
  jq -n --arg m "$R" '{records:[{repo:"alpha",main:$m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  tune --arg pin "$pin" '.plugin = {commit:$pin} | .models.allowed.opencode = ["opencode:p/model"]
    | .lanes.research = {cli:"opencode", model:"opencode:p/model", effort:"high"}'
  # stub: load OpenCode plugins from $XDG_CONFIG_HOME/opencode/plugins and run session.created -> context end-to-end
  cat > "$STUB/opencode" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
[ "${1:-}" != --version ] || { echo 'opencode v2.4.4'; exit 0; }
[ "$*" != 'run --help' ] || { printf '%s\n' '  --standalone' '  --archived'; exit 0; }
[ "${OPENCODE_DISABLE_PROJECT_CONFIG:-}" = 1 ] && [ "${OPENCODE_DISABLE_CLAUDE_CODE:-}" = 1 ] || { echo "missing isolation env" >&2; exit 1; }
jq -e '.mcp == {}' "${OPENCODE_CONFIG:?}" >/dev/null || { echo "mcp not empty" >&2; exit 1; }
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
    | ($s | contains("Research lane:")) and ($s | contains("Tracked files in this worktree are read-only; write only under reports/."))
      and ($s | contains("reports/<today, YYYY-MM-DD>/<name>.md")) and ($s | contains("research-file --tell"))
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

# Build a self-contained installed engine copy under $1 so shim.sh path-escape checks pass and research-file is untracked.
researchver() { # <version dir>
  local ver=$1
  mkdir -p "$ver/conveyor" "$ver/hooks"
  cp -a "$SRC/../shim.sh" "$ver/"
  cp -a "$SRC/../hooks/." "$ver/hooks/"
  cp -a "$SRC/conveyor.sh" "$SRC/commands" "$SRC/lib" "$SRC/lanes" "$SRC/foreman" "$SRC/agy" "$SRC/codex" "$SRC/opencode" "$SRC/pylib" "$SRC/jq" "$SRC/guards" "$SRC/schema" "$ver/conveyor/"
  # The probe needs a working shell even on hosts without a sandbox.
  rm -f "$ver/conveyor/lanes/research-bash"
  ln -s "$(type -P true)" "$ver/conveyor/lanes/research-bash"
}

checkwrapped() { # <label> <wrapped command> <jail path> <reports dir> <lane dir> <orig command>
  local label=$1 cmd=$2 jail=$3 r=$4 ld=$5 orig=$6 q
  q=$(jq -rn --arg c "$orig" '$c | @sh')
  [[ $cmd == *"CONVEYOR_RESEARCH_REPORTS="* && $cmd == *"$r"* && $cmd == *"CONVEYOR_RESEARCH_DIR="* && $cmd == *"$ld"* && $cmd == *"exec "*"$jail"*" -c -- $q" ]] \
    || fail "$label did not wrap command in research-bash ($jail): $cmd"
}

checkagyparity() { # <version dir> <worktree> <lane dir> <config dir> <quoted research-file>
  local ver=$1 w=$2 ld=$3 cfg=$4 rfq=$5 jail=$1/conveyor/lanes/research-bash out hook bad cmd
  tune '.lanes.research = {cli:"antigravity", model:"gem-1", effort:"high"}'
  out=$(loop lane research create 2>&1) || fail "antigravity create failed: $out"
  [ -s "$cfg/research.settings" ] || fail "antigravity create wrote no research.settings in $cfg"
  jq -e '.["conveyor-card-guard"].Stop == null' "$w/.agents/hooks.json" >/dev/null || fail "antigravity research lane wrote a card Stop hook"
  [ ! -w "$w/a.txt" ] || fail "tracked file a.txt is writable in research lane"
  printf '#!/bin/sh\necho hi\n' > "$w/reports/evil.sh" && chmod +x "$w/reports/evil.sh"
  hook=$(jq -er '.[].PreToolUse[] | select(.matcher == "*") | .hooks[].command' "$w/.agents/hooks.json") || fail "missing agy hook"
  out=$(bash -c "$hook" <<<"$(jq -cn --arg f "$w/a.txt" '{toolCall:{name:"read_file",args:{Path:$f}}}')")
  jq -e '.decision == "auto_approve"' <<<"$out" >/dev/null || fail "agy denied read_file on tracked file: $out"
  out=$(bash -c "$hook" <<<"$(jq -cn --arg f "$w/reports/2026-12-17/r.md" '{toolCall:{name:"write_file",args:{Path:$f,Content:"hi"}}}')")
  [ -z "$out" ] || fail "agy denied write_file under reports/: $out"
  # Bug caught (E1): Antigravity Bash calls ran unsandboxed, letting shell writes clobber research.settings or tracked files.
  for cmd in "git status" "$rfq --tell hello" "printf '{}' > '$cfg/research.settings'" "chmod u+w a.txt && printf x > a.txt"; do
    out=$(bash -c "$hook" <<<"$(jq -cn --arg c "$cmd" '{toolCall:{name:"run_command",args:{CommandLine:$c}}}')")
    jq -e '.decision == "auto_approve"' <<<"$out" >/dev/null || fail "agy did not approve wrapped run_command ($cmd): $out"
    checkwrapped "agy($cmd)" "$(jq -r '.overwrite.CommandLine // empty' <<<"$out")" "$jail" "$w/reports" "$ld" "$cmd"
  done
  for bad in \
    "$(jq -cn --arg f "$w/a.txt" '{toolCall:{name:"write_file",args:{Path:$f,Content:"x"}}}')" \
    "$(jq -cn --arg f "$cfg/research.settings" '{toolCall:{name:"write_file",args:{Path:$f,Content:"{}"}}}')" \
    "$(jq -cn --arg f "$w/.agents/hooks.json" '{toolCall:{name:"write_file",args:{Path:$f,Content:"{}"}}}')" \
    '{"toolCall":{"name":"run_command","args":{"CommandLine":"git commit -m x"}}}' \
    '{"toolCall":{"name":"run_command","args":{"CommandLine":"git push origin main"}}}' \
    '{"toolCall":{"name":"run_command","args":{"CommandLine":"python3 -c \"print(1)\""}}}' \
    '{"toolCall":{"name":"run_command","args":{"CommandLine":"reports/evil.sh"}}}'; do
    out=$(bash -c "$hook" <<<"$bad" 2>/dev/null)
    jq -e '.decision == "deny"' <<<"$out" >/dev/null || fail "agy allowed $bad: $out"
  done
  fx_in 'AGY_GUARD=$SRC/agy/guard.mjs agyready "'"$w"'" --settings "'"$cfg/missing.settings"'"'
  [ "$RC" != 0 ] || fail "agyready --settings accepted a missing file"
  fx_in 'AGY_GUARD=$SRC/agy/guard.mjs agyready "'"$w"'" bogus'
  [ "$RC" != 0 ] || fail "agyready accepted an unknown mode"
}

checkocparity() { # <version dir> <worktree> <lane dir> <config dir> <quoted research-file>
  local ver=$1 w=$2 ld=$3 cfg=$4 rfq=$5 jail=$1/conveyor/lanes/research-bash out
  tune '.lanes.research = {cli:"opencode", model:"opencode:p/model", effort:"high"}'
  # Bug caught (E4): opencodesettings() skipped ocready()/ocmajor(), letting OpenCode 1.x or a 2.x without
  # --standalone start with shell and edit tools unguarded because opencode/v2 only loads on OpenCode 2.x.
  echo 1.4.0 > "$STUB/opencode-version"
  out=$(loop lane research create 2>&1) && { rm -f "$STUB/opencode-version"; fail "opencode create accepted OpenCode 1.4.0: $out"; }
  rm -f "$STUB/opencode-version"
  [[ $out == *"OpenCode 1.4.0 is 1.x, and Conveyor runs OpenCode 2.x"* ]] && [ ! -e "$cfg/research.opencode.json" ] \
    || fail "opencode create on 1.4.0 did not refuse via ocmajor() without writing config: $out"
  echo '  --archived' > "$STUB/opencode-help"
  out=$(loop lane research create 2>&1) && { rm -f "$STUB/opencode-help"; fail "opencode create accepted 2.x without --standalone: $out"; }
  rm -f "$STUB/opencode-help"
  [[ $out == *"lists no --standalone"* ]] || fail "opencode create without --standalone did not refuse via ocmajor(): $out"
  out=$(loop lane research create 2>&1) || fail "opencode create failed: $out"
  [[ $out == *"CONVEYOR_GUARD_SETTINGS=$cfg/research.settings"* ]] && [[ $out == *"CONVEYOR_PROJECT_DIR=$w"* ]] \
    && [[ $out == *"CONVEYOR_RESEARCH_CLI=opencode"* ]] && [[ $out == *"CONVEYOR_RESEARCH_REPORTS=$w/reports"* ]] \
    && [[ $out == *"CONVEYOR_RESEARCH_DIR=$ld"* ]] || fail "opencode launch missing guard env: $out"
  out=$(CONVEYOR_GUARD_SETTINGS=$cfg/research.settings CONVEYOR_PROJECT_DIR=$w \
    CONVEYOR_RESEARCH_CLI=opencode CONVEYOR_RESEARCH_REPORTS=$w/reports CONVEYOR_RESEARCH_DIR=$ld \
    node --input-type=module -e '
      import { pathToFileURL } from "node:url"
      const [srv, w, cfg, jail, rfq] = process.argv.slice(1)
      const mod = (await import(pathToFileURL(srv).href)).default
      let before
      await mod.setup({ tool: { hook: (_n, fn) => { before = fn } } })
      const ok = async (label, call) => { try { await before(call) } catch (e) { console.error(`ALLOW_FAIL ${label}: ${e.message}`); process.exit(1) } }
      const okWrap = async (label, cmd) => {
        const call = { tool: "shell", sessionID: "s1", input: { command: cmd } }
        await ok(label, call)
        if (!call.input.command.includes(jail) || !call.input.command.includes(" -c -- ") || !call.input.command.includes("CONVEYOR_RESEARCH_REPORTS=")) {
          console.error(`WRAP_FAIL ${label}: ${call.input.command}`); process.exit(1)
        }
      }
      const no = async (label, call) => { try { await before(call); console.error(`DENY_FAIL ${label}: allowed`); process.exit(1) } catch {} }
      await ok("read-tracked", { tool: "read", sessionID: "s1", input: { path: `${w}/a.txt` } })
      await ok("write-report", { tool: "write", sessionID: "s1", input: { path: `${w}/reports/2026-12-17/r.md`, content: "ok" } })
      await ok("patch-report", { tool: "patch", sessionID: "s1", input: { patchText: "*** Begin Patch\n*** Add File: reports/2026-12-17/p.md\n+ok\n*** End Patch\n" } })
      await okWrap("git-status", "git status")
      await okWrap("research-file", `${rfq} --tell hi`)
      await okWrap("settings-shell-write", `printf "{}" > "${cfg}/research.settings"`)
      await no("write-tracked", { tool: "write", sessionID: "s1", input: { path: `${w}/a.txt`, content: "x" } })
      await no("write-settings", { tool: "write", sessionID: "s1", input: { path: `${cfg}/research.settings`, content: "{}" } })
      await no("write-opencode-cfg", { tool: "write", sessionID: "s1", input: { path: `${cfg}/research.opencode.json`, content: "{}" } })
      await no("patch-tracked", { tool: "patch", sessionID: "s1", input: { patchText: "*** Begin Patch\n*** Update File: a.txt\n@@\n-one\n+two\n*** End Patch\n" } })
      await no("git-commit", { tool: "shell", sessionID: "s1", input: { command: "git commit -m x" } })
      await no("git-push", { tool: "shell", sessionID: "s1", input: { command: "git push origin main" } })
      await no("python-c", { tool: "shell", sessionID: "s1", input: { command: "python3 -c \"print(1)\"" } })
      await no("untracked-script", { tool: "shell", sessionID: "s1", input: { command: "reports/evil.sh" } })
      await no("mcp-tool", { tool: "mcp_mail_send", sessionID: "s1", input: {} })
      console.log("OPENCODE_OK")
    ' "$ver/conveyor/opencode/v2/server.mjs" "$w" "$cfg" "$jail" "$rfq" 2>&1) || fail "opencode v2 guard failed: $out"
  [[ $out == *OPENCODE_OK* ]] || fail "opencode v2 guard unexpected output: $out"
}

checkcodexparity() { # <version dir> <worktree> <lane dir> <config dir> <quoted research-file>
  local ver=$1 w=$2 ld=$3 cfg=$4 rfq=$5 jail=$1/conveyor/lanes/research-bash out bad cmd hook rc
  tune '.lanes.research = {cli:"codex", model:"x", effort:"high"}'
  # Bug caught (E2, E3): Codex used --sandbox workspace-write (blocking research-file network/locks) and relied on
  # CODEX_HOME/hooks.json from foreman setup instead of passing -c hooks.PreToolUse=codex/guard.mjs directly.
  rm -f "$CODEX_HOME/hooks.json"
  out=$(loop lane research create 2>&1) || fail "codex create failed without foreman setup: $out"
  [[ $out == *"CONVEYOR_CODEX_RESEARCH_GUARD=1 codex --sandbox danger-full-access --model x -c model_reasoning_effort=high --enable hooks --dangerously-bypass-hook-trust --disable unified_exec_tty -c hooks.PreToolUse="* ]] \
    || fail "codex launch missing direct guard hook or sandbox config: $out"
  [ ! -w "$w/a.txt" ] || fail "tracked file a.txt became writable under codex create"
  # Extract the exact hooks.PreToolUse command from the printed launch and run it directly as Codex does.
  hook=$(python3 -I -c 'import shlex, sys, tomllib
toks = shlex.split(sys.argv[1].split(" && ", 1)[1])
cfg = next(toks[i + 1] for i, t in enumerate(toks) if t == "-c" and toks[i + 1].startswith("hooks.PreToolUse="))
print(tomllib.loads("h = " + cfg.split("=", 1)[1])["h"][0]["hooks"][0]["command"])' "$out") || fail "could not parse codex hook from launch: $out"
  for cmd in "git status" "$rfq --tell hi" "chmod u+w a.txt && printf x > a.txt"; do
    out=$(jq -cn --arg d "$w" --arg c "$cmd" '{session_id:"c1",cwd:$d,hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:$c}}' | bash -c "$hook" 2>&1) \
      || fail "codex guard hook denied allowed Bash ($cmd): $out"
    jq -e '.hookSpecificOutput.permissionDecision == "allow"' <<<"$out" >/dev/null || fail "codex guard hook missing allow ($cmd): $out"
    checkwrapped "codex-guard($cmd)" "$(jq -r '.hookSpecificOutput.updatedInput.command // empty' <<<"$out")" "$jail" "$w/reports" "$ld" "$cmd"
  done
  out=$(jq -cn --arg d "$w" --arg p $'*** Begin Patch\n*** Add File: reports/2026-12-17/p.md\n+hi\n*** End Patch\n' \
    '{session_id:"c1",cwd:$d,hook_event_name:"PreToolUse",tool_name:"apply_patch",tool_input:{input:$p}}' | bash -c "$hook" 2>&1) \
    || fail "codex guard hook denied reports/ apply_patch: $out"
  for bad in \
    "$(jq -cn --arg d "$w" --arg p $'*** Begin Patch\n*** Update File: a.txt\n@@\n-one\n+two\n*** End Patch\n' '{session_id:"c1",cwd:$d,hook_event_name:"PreToolUse",tool_name:"apply_patch",tool_input:{input:$p}}')" \
    "$(jq -cn --arg d "$w" --arg p "*** Begin Patch"$'\n'"*** Add File: $cfg/research.settings"$'\n'"+{}"$'\n'"*** End Patch"$'\n' '{session_id:"c1",cwd:$d,hook_event_name:"PreToolUse",tool_name:"apply_patch",tool_input:{input:$p}}')" \
    "$(jq -cn --arg d "$w" '{session_id:"c1",cwd:$d,hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"git commit -m x"}}')" \
    "$(jq -cn --arg d "$w" '{session_id:"c1",cwd:$d,hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"git push origin main"}}')" \
    "$(jq -cn --arg d "$w" '{session_id:"c1",cwd:$d,hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"python3 -c \"print(1)\""}}')" \
    "$(jq -cn --arg d "$w" '{session_id:"c1",cwd:$d,hook_event_name:"PreToolUse",tool_name:"Bash",tool_input:{command:"reports/evil.sh"}}')" \
    "$(jq -cn --arg d "$w" '{session_id:"c1",cwd:$d,hook_event_name:"PreToolUse",tool_name:"mcp_mail_send",tool_input:{}}')"; do
    rc=0; out=$(bash -c "$hook" <<<"$bad" 2>&1) || rc=$?
    [ "$rc" = 2 ] || fail "codex guard hook allowed denied call (rc=$rc, $bad): $out"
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
  checkwrapped "codex-hook(git status)" "$(jq -r '.hookSpecificOutput.updatedInput.command // empty' <<<"$out")" "$jail" "$w/reports" "$ld" "git status"
  out=$(bash "$ver/hooks/codex-hook.sh" PreToolUse <<<"$(jq -cn --arg d "$w" --arg f "$w/reports/2026-12-17/r.md" '{cwd:$d,session_id:"c1",tool_name:"Write",tool_input:{file_path:$f,content:"hi"}}')")
  jq -e '. == {}' <<<"$out" >/dev/null || fail "codex-hook.sh denied Write under reports/: $out"
  out=$(bash "$ver/hooks/codex-hook.sh" PreToolUse <<<"$(jq -cn --arg d "$w" '{cwd:$d,session_id:"c1",tool_name:"Bash",tool_input:{command:"git commit -m x"}}')")
  jq -e '.hookSpecificOutput.permissionDecision == "deny"' <<<"$out" >/dev/null || fail "codex-hook.sh allowed git commit in research lane: $out"
  out=$(bash "$ver/hooks/codex-hook.sh" PreToolUse <<<"$(jq -cn --arg d "$R" '{cwd:$d,session_id:"c1",tool_name:"Bash",tool_input:{command:"python3 -c \"print(1)\""}}')")
  jq -e '. == {}' <<<"$out" >/dev/null || fail "codex-hook.sh applied research guard in main checkout: $out"
}

# Real OS sandbox check when bwrap/sandbox-exec can run on this host: proves wrapped Bash commands cannot overwrite
# research.settings, tracked files, or main checkout while reports/ writes and research-file --tell succeed via fd 7/6.
checkrealsandbox() { # <worktree> <lane dir> <config dir>
  local w=$1 ld=$2 cfg=$3 pd orig wrapped out wake cmd
  pd=$(mktemp -d) && git init -q "$pd/w" && mkdir -p "$pd/w/reports" "$pd/ld" "$pd/tmp" || return 0
  if ! CONVEYOR_RESEARCH_REPORTS=$pd/w/reports CONVEYOR_RESEARCH_DIR=$pd/ld TMPDIR=$pd/tmp \
    timeout "$(loadlimit 10)" "$SRC/lanes/research-bash" -c true >/dev/null 2>&1; then
    rm -rf "$pd"; return 0
  fi
  rm -rf "$pd"
  local tmp=$T/$CASE/rbtmp; mkdir -p "$tmp"
  orig=$(cat "$cfg/research.settings")
  for cmd in \
    "printf '{}' > '$cfg/research.settings'" \
    "chmod u+w a.txt && printf x > a.txt" \
    "printf x > '$R/a.txt'"; do
    out=$(CONVEYOR_RESEARCH_CLI=antigravity CONVEYOR_RESEARCH_REPORTS=$w/reports CONVEYOR_RESEARCH_DIR=$ld \
      bash "$SRC/lanes/research.sh" guard <<<"$(jq -cn --arg d "$w" --arg c "$cmd" '{cwd:$d,tool_name:"Bash",tool_input:{command:$c}}')")
    wrapped=$(jq -er '.hookSpecificOutput.updatedInput.command' <<<"$out") || fail "guard did not wrap ($cmd): $out"
    (cd "$w" && TMPDIR=$tmp bash -c "$wrapped") >/dev/null 2>&1 && fail "research-bash allowed forbidden write ($cmd)"
  done
  [ "$(cat "$cfg/research.settings")" = "$orig" ] || fail "research.settings was modified inside research-bash"
  grep -qxF one "$w/a.txt" && grep -qxF one "$R/a.txt" || fail "tracked file was modified inside research-bash"
  out=$(CONVEYOR_RESEARCH_CLI=codex CONVEYOR_RESEARCH_REPORTS=$w/reports CONVEYOR_RESEARCH_DIR=$ld \
    bash "$SRC/lanes/research.sh" guard <<<"$(jq -cn --arg d "$w" '{cwd:$d,tool_name:"Bash",tool_input:{command:"echo ok > reports/sb.md"}}')")
  wrapped=$(jq -er '.hookSpecificOutput.updatedInput.command' <<<"$out") || fail "guard did not wrap reports write: $out"
  (cd "$w" && TMPDIR=$tmp bash -c "$wrapped") || fail "research-bash blocked reports/ write"
  [ "$(cat "$w/reports/sb.md")" = ok ] || fail "reports/sb.md content wrong"
  out=$(CONVEYOR_RESEARCH_CLI=codex CONVEYOR_RESEARCH_REPORTS=$w/reports CONVEYOR_RESEARCH_DIR=$ld \
    bash "$SRC/lanes/research.sh" guard <<<"$(jq -cn --arg d "$w" --arg c "$(printf %q "$SRC/lanes/research-file") --tell 'sandbox wake'" '{cwd:$d,tool_name:"Bash",tool_input:{command:$c}}')")
  wrapped=$(jq -er '.hookSpecificOutput.updatedInput.command' <<<"$out") || fail "guard did not wrap research-file --tell: $out"
  (cd "$w" && TMPDIR=$tmp CONVEYOR_MAIN=$R bash -c "$wrapped") >/dev/null || fail "research-file --tell failed inside research-bash"
  wake=$(cat "$ST/foreman/pending"/*.wake 2>/dev/null)
  [[ $wake == *'Message from the research lane: sandbox wake'* ]] || fail "missing Foreman wake from research-bash fd 7/6: $wake"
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
  researchver "$ver"
  rfq=$(printf %q "$ver/conveyor/lanes/research-file")
  tune --arg pin "$pin" '.plugin = {commit:$pin}
    | .models.allowed += {"codex-builder":["x"], opencode:["opencode:p/model"], antigravity:["gem-1"]}'

  checkagyparity "$ver" "$w" "$ld" "$cfg" "$rfq"
  checkocparity "$ver" "$w" "$ld" "$cfg" "$rfq"
  checkcodexparity "$ver" "$w" "$ld" "$cfg" "$rfq"
  checkrealsandbox "$w" "$ld" "$cfg"

  # Claude Code behavior stays unchanged: CLAUDE_CODE_SHELL is still required when CONVEYOR_RESEARCH_CLI is unset or claude.
  tune '.lanes.research = {cli:"claude", model:"m", effort:"high"}'
  out=$(loop lane research create 2>&1) || fail "claude create failed: $out"
  jq -e --arg j "$ver/conveyor/lanes/research-bash" '.env.CLAUDE_CODE_SHELL == $j' "$w/.claude/settings.local.json" >/dev/null \
    || fail "claude settings lost CLAUDE_CODE_SHELL"
  out=$(CLAUDE_CODE_SHELL=/bin/bash CONVEYOR_RESEARCH_CLI='' bash "$ver/conveyor/lanes/research.sh" guard \
    <<<"$(jq -cn --arg d "$w" '{cwd:$d,tool_name:"Bash",tool_input:{command:"git status"}}')")
  jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains("sandboxed shell"))' <<<"$out" >/dev/null \
    || fail "claude guard did not require CLAUDE_CODE_SHELL when CONVEYOR_RESEARCH_CLI is unset: $out"
}

# Bug caught (#3678): research-file required fd 7/6 from research-bash and failed in non-Claude Research lane sessions.
t_researchfiledirect() {
  local w ld bin out calls startf wake
  setup '[]'
  w=$R-research
  ld=$ST/lanes/research
  git -C "$R" remote set-url origin https://github.com/example/alpha.git || git -C "$R" remote add origin https://github.com/example/alpha.git
  git -C "$R" worktree add -q --detach "$w" HEAD || fail "worktree add failed"
  mkdir -p "$w/reports" "$ld" "$XDG_CONFIG_HOME/conveyor"
  echo '*' > "$w/reports/.gitignore"
  bin=$STUB/rf-bin
  mkdir -p "$bin"
  # stub: gh records arguments and returns a fake issue link so filing tests never reach GitHub.
  cat > "$bin/gh" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$STUB/rf-gh"
echo 'https://github.com/example/alpha/issues/99'
EOF
  chmod +x "$bin/gh"
  calls=$STUB/rf-calls
  startf=$STUB/rf-start
  echo queue > "$startf"
  jq -cn --arg m "$R" '{records:[{repo:"alpha", main:$m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  local -x CONVEYOR_FOREMAN_ASK="echo \"\$CONVEYOR_REPO \$CONVEYOR_CMD\" >> \"$calls\"; case \$CONVEYOR_CMD in control) printf '{\"start\":\"%s\"}\n' \"\$(cat \"$startf\")\" ;; 'control start '*) set -- \$CONVEYOR_CMD; echo \"\$3\" > \"$startf\" ;; 'control adopt'*) echo '{\"held\":[99]}' ;; 'plugin-issue --judge') echo 'project: own code' ;; esac"
  local -x PATH="$bin:$PATH"

  # 1. Direct issue filing from the research worktree holds the issue and restores queue.
  out=$(cd "$w" && CONVEYOR_RESEARCH_CLI=antigravity CONVEYOR_RESEARCH_DIR=$ld bash "$SRC/lanes/research-file" "Speed up scan" \
    <<<$'Benefit: cuts scan time.\n## Done when\n- Scan completes in 1s.\n' 2>&1) || fail "direct research-file failed: $out"
  [[ $out == *'https://github.com/example/alpha/issues/99'* ]] || fail "missing issue URL: $out"
  grep -qxF 'alpha control start held' "$calls" && grep -qxF 'alpha control adopt 99' "$calls" && grep -qxF 'alpha control start queue filed' "$calls" \
    || fail "direct research-file did not hold/adopt/restore: $(cat "$calls")"
  [ "$(cat "$startf")" = queue ] || fail "start did not return to queue: $(cat "$startf")"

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
  ln -s "$(type -P true)" "$engine/lanes/research-bash"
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
  printf '#!/usr/bin/env bash\necho ready > %q\nexec %q "$@"\n' "$T/$CASE/flock.ready" "$realflock" > "$fb/flock"
  chmod +x "$fb/flock"
  ( exec 9>>"$host.lock" && "$realflock" 9 || exit 1
    ( PATH=$fb:$PATH loop lane fast create >"$T/$CASE/fast.out" 2>&1 ) 9>&- &
    pid=$!
    read -r -t 10 _ < "$T/$CASE/flock.ready" || { exec 9>&-; kill "$pid" 2>/dev/null; wait "$pid"; exit 1; }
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

  # 5. Write failure stderr messages (exit 1) and temp-file cleanup for both lanes.
  # Valid top-level JSON so lanepath() and research.sh read host.json, while .records[0].lanes="bad" makes lanenote's jq write fail.
  jq -cn --arg m "$R" '{records:[{repo:"alpha",main:$m,lanes:"bad"}]}' > "$host"
  out=$(loop lane fast create 2>&1 >/dev/null) && fail "lane fast create succeeded on unwritable lanes object: $out"
  [[ $out == *"conveyor: the lane's folder $R-fast-lane could not be written into the host file $host: the Board does not show this lane"* ]] \
    || fail "wrong write-failure message for fast lane: $out"
  out=$(loop lane research create 2>&1 >/dev/null) && fail "lane research create succeeded on unwritable lanes object: $out"
  [[ $out == *"conveyor: the lane's folder $R-research could not be written into the host file $host: the Board does not show this lane"* ]] \
    || fail "wrong write-failure message for research lane: $out"
  compgen -G "$host.lane.*" >/dev/null && fail "left behind temp file after write failure: $(ls "$host.lane."*)"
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
  # The probe needs a working shell even on hosts without a sandbox.
  ln -s "$(type -P true)" "$engine/lanes/research-bash"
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
    [[ $s_out == *"Tracked files in this worktree are read-only"* && $s_out != *"Bash runs in a sandbox"* && $s_out != *"Bash has no network"* ]] && s_mode=nonclaude
    [[ $s_out == *"Bash runs in a sandbox"* && $s_out == *"Bash has no network"* ]] && s_mode=claude
    g_mode=bad
    jq -e '.hookSpecificOutput.updatedInput.command | strings | contains("research-bash")' <<<"$g_out" >/dev/null 2>&1 && g_mode=nonclaude
    jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | contains("is not the one Claude Code runs here"))' <<<"$g_out" >/dev/null 2>&1 && g_mode=claude
    [ "$s_mode" = "$exp" ] && [ "$g_mode" = "$exp" ] || fail "CLI env ($r, $i): want $exp, got start=$s_mode guard=$g_mode (start=$s_out guard=$g_out)"
  done
}

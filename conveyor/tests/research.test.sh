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
  ln -s "$SRC/agy" "$SRC/opencode" "$engine/"
  tune --arg pin "$pin" '.plugin = {commit:$pin} | .lanes.research = {model:"m", effort:"high"}
    | .models.allowed += {"codex-builder":["x"], opencode:["opencode:p/model"], antigravity:["gem-1"]}'
  out=$(loop lane research create 2>&1) || fail "$out"
  [[ $out == *"&& claude --strict-mcp-config --mcp-config /dev/null" ]] &&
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
  [[ $out == *"codex --sandbox read-only --model x -c model_reasoning_effort=high"*"-c mcp_servers.drive.enabled=false"*"-c mcp_servers.mail.enabled=false"* ]] ||
    fail "Codex inherits project or home MCP: $out"

  tune '.lanes.research = {cli:"opencode", model:"opencode:p/model", effort:"high"}'
  out=$(loop lane research create 2>&1) || fail "$out"
  [[ $out == *"XDG_CONFIG_HOME=$ST/lanes/research/ochome OPENCODE_CONFIG=$ST/lanes/research/opencode.json OPENCODE_DISABLE_PROJECT_CONFIG=1"*'opencode --model p/model#high' ]] &&
    jq -e '.mcp == {}' "$ST/lanes/research/opencode.json" >/dev/null || fail "OpenCode inherits project or global MCP: $out"

  tune '.lanes.research = {cli:"antigravity", model:"gem-1", effort:"high"}'
  chmod u+w "$w" && mkdir "$w/.agents"
  ln -s "$CODEX_HOME/config.toml" "$w/.agents/mcp_config.json"
  out=$(loop lane research create 2>&1) && fail "agy followed an MCP link outside the lane"
  [[ $out == *"cannot replace"* ]] && grep -q mail "$CODEX_HOME/config.toml" || fail "unsafe MCP write: $out"
  rm "$w/.agents/mcp_config.json"
  out=$(loop lane research create 2>&1) || fail "$out"
  [[ $out == *"agy --model gem-1 --effort high" ]] && jq -e '.mcpServers == {}' "$w/.agents/mcp_config.json" >/dev/null ||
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
  jq --arg w "$w" '.lanes.research.worktree = $w' "$XDG_CONFIG_HOME/conveyor/host.json" > "$XDG_CONFIG_HOME/conveyor/host.new" \
    && mv "$XDG_CONFIG_HOME/conveyor/host.new" "$XDG_CONFIG_HOME/conveyor/host.json"
  out=$(loop lane research create 2>&1) || fail "custom create failed: $out"
  cmd=$(sed -n 's/^conveyor: start the research lane with: //p' <<<"$out")
  echo v3 > "$R/a.txt" && git -C "$R" add a.txt && git -C "$R" commit -qm v3 && git -C "$R" push -q origin main
  c3=$(git -C "$R" rev-parse HEAD); short3=$(git -C "$R" rev-parse --short HEAD)
  res=$(PATH=$STUB:$PATH bash -c "$cmd") || fail "custom printed opencode command failed: $res"
  [ "$(git -C "$w" rev-parse HEAD)" = "$c3" ] && jq -e --arg at "# Your code is main at $short3." '(.system | join("\n")) | contains($at)' <<<"$res" >/dev/null \
    || fail "custom worktree did not follow main via linked host.json: $res"
}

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

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 180
# Engine cases: guard-preserving `lane research exec --cli <cli>`.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Install recording stubs for claude, codex, opencode, and agy so exec captures cwd, argv, and guard env.
researchexec_stubs() {
  # stub: record exact exec'd cwd, argv, and guard/isolation env vars instead of calling real CLIs.
  cat > "$STUB/record-cli" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
name=${1:?}; shift
if [ "$name" = claude ] && [ "${1:-}" = --version ]; then echo '2.1.329 (Claude Code)'; exit 0; fi
if [ "$name" = codex ] && [ "${1:-}" = --version ]; then echo 'codex-cli 0.200.0'; exit 0; fi
if [ "$name" = codex ] && [ "$*" = 'exec --help' ]; then echo '  --dangerously-bypass-hook-trust'; exit 0; fi
if [ "$name" = opencode ] && [ "${1:-}" = --version ]; then echo 'opencode v2.4.4'; exit 0; fi
if [ "$name" = opencode ] && [ "$*" = 'run --help' ]; then printf '%s\n' '  --standalone' '  --archived'; exit 0; fi
python3 -I -c '
import json, os, sys
keys = [
  "CONVEYOR_CODEX_RESEARCH_GUARD",
  "XDG_CONFIG_HOME",
  "OPENCODE_CONFIG",
  "OPENCODE_CONFIG_DIR",
  "OPENCODE_CONFIG_CONTENT",
  "OPENCODE_CLI_CONFIG_CONTENT",
  "OPENCODE_PERMISSION",
  "OPENCODE_DISABLE_PROJECT_CONFIG",
  "OPENCODE_DISABLE_CLAUDE_CODE",
  "CONVEYOR_GUARD_SETTINGS",
  "CONVEYOR_PROJECT_DIR",
  "CONVEYOR_RESEARCH_CLI",
  "CONVEYOR_RESEARCH_REPORTS",
  "CONVEYOR_RESEARCH_DIR",
]
out = {
  "cwd": os.getcwd(),
  "args": sys.argv[3:],
  "env": {k: os.environ.get(k) for k in keys},
}
with open(sys.argv[1], "w", encoding="utf-8") as f:
  json.dump(out, f)
' "$STUB/exec-$name.json" "$name" "$@"
EOF
  chmod +x "$STUB/record-cli"
  local c
  for c in claude codex opencode agy; do
    # stub: wrapper invokes record-cli so each CLI's exec contract is captured without network calls.
    printf '#!/usr/bin/env bash\nexec "%s/record-cli" %s "$@"\n' "$STUB" "$c" > "$STUB/$c"
    chmod +x "$STUB/$c"
  done
}

# Verify guarded Claude research lane exec refuses Claude < 2.1.329, then restore the recording wrapper.
researchexec_oldclaude() { # <worktree>
  # stub: old claude 2.1.328 to verify guarded Claude research launch enforces 2.1.329.
  printf '#!/usr/bin/env bash\n[ "${1:-}" = --version ] && { echo "2.1.328 (Claude Code)"; exit 0; }\nexit 9\n' > "$STUB/claude"
  chmod +x "$STUB/claude"
  local out
  out=$(cd "$1" && loop lane research exec --cli claude 2>&1) && fail "claude exec accepted 2.1.328: $out"
  grep -qF 'Claude Code 2.1.329 or later for the card guards (found 2.1.328' <<<"$out" \
    || fail "claude exec did not report 2.1.329 refusal: $out"
  # stub: restore recording claude wrapper for the rest of the test.
  printf '#!/usr/bin/env bash\nexec "%s/record-cli" claude "$@"\n' "$STUB" > "$STUB/claude"
  chmod +x "$STUB/claude"
}

# Verify `lane research exec --cli <cli> --mode yolo` for one CLI while keeping research guards intact.
researchexec_yolo() { # <cli> <jq assertion>
  local cli=$1 expr=$2 rec
  rec=$STUB/exec-$([ "$cli" = antigravity ] && echo agy || echo "$cli").json
  loop lane research exec --cli "$cli" --mode yolo > "$STUB/exec-$cli-yolo.out" 2>&1 \
    || fail "$cli exec yolo failed: $(cat "$STUB/exec-$cli-yolo.out")"
  jq -e "$expr" "$rec" >/dev/null || fail "$cli exec yolo wrong argv or guard state: $(cat "$rec")"
}

# Verify `lane research exec --cli <cli> --mode yolo` across all four CLIs using the prepared worktree.
researchexec_check_yolo() {
  tune '.lanes.research = {cli:"claude", model:"m", effort:"high"}'
  researchexec_yolo claude '.args == ["--strict-mcp-config", "--mcp-config", "/dev/null", "--permission-mode", "bypassPermissions"]'
  tune '.lanes.research = {cli:"codex", model:"x", effort:"high"}'
  researchexec_yolo codex '(.args | index("--dangerously-bypass-approvals-and-sandbox") != null)
     and (.args | index("--sandbox") != null and index("danger-full-access") != null)
     and (.args | any(startswith("hooks.PreToolUse=")))'
  tune '.lanes.research = {cli:"opencode", model:"opencode:p/model", effort:"high"}'
  researchexec_yolo opencode '.args == ["--model", "p/model#high", "--auto"] and .env.OPENCODE_PERMISSION == null'
  tune '.lanes.research = {cli:"antigravity", model:"gem-1", effort:"high"}'
  researchexec_yolo antigravity '.args == ["--model", "gem-1", "--effort", "high", "--dangerously-skip-permissions"]'
}

# Bug caught (#3712): `conveyor/lanes/research.sh` only printed a launch command after cliwire(), so there was no
# exec subcommand that prepares per-CLI settings/hooks/env and execs Claude, Codex, OpenCode, or Antigravity directly
# without parsing printed shell strings.
t_researchexec() {
  local pin=4234567890123456789012345678901234567890 engine ver w ld cfg out rec hook
  setup '[]'
  local -x XDG_DATA_HOME="$STUB/data home" CODEX_HOME=$STUB/codex-home
  ver=$XDG_DATA_HOME/conveyor/versions/$pin
  engine=$ver/conveyor
  w=$R-research
  ld=$ST/lanes/research
  cfg=$ST/lanes/research-config
  mkdir -p "$engine/lanes" "$CODEX_HOME"
  # The probe needs a working shell even on hosts without a sandbox.
  ln -s "$(type -P true)" "$engine/lanes/research-bash"
  ln -s "$SRC/agy" "$SRC/codex" "$SRC/opencode" "$engine/"
  researchexec_stubs

  tune --arg pin "$pin" '.plugin = {commit:$pin} | .lanes.research = {cli:"claude", model:"m", effort:"high"}
    | .models.allowed += {"codex-builder":["x"], opencode:["opencode:p/model"], antigravity:["gem-1"]}'

  # 1. Claude: prepare settings, hooks, env, and exec from inside the research worktree.
  out=$(loop lane research create 2>&1) || fail "claude create failed: $out"
  (cd "$w" && loop lane research exec --cli claude) > "$STUB/exec-claude.out" 2>&1 \
    || fail "claude exec failed: $(cat "$STUB/exec-claude.out")"
  rec=$STUB/exec-claude.json
  jq -e --arg w "$(cd "$w" && pwd -P)" \
    '.cwd == $w and .args == ["--strict-mcp-config", "--mcp-config", "/dev/null", "--permission-mode", "auto"]' "$rec" >/dev/null \
    || fail "claude exec wrong cwd or argv: $(cat "$rec")"
  researchexec_oldclaude "$w"
  jq -e --arg j "$engine/lanes/research-bash" --arg r "$w/reports" --arg ld "$ld" \
    '.model == "m" and .effortLevel == "high" and .enableAllProjectMcpServers == false and .mcpServers == {}
     and .env.CLAUDE_CODE_SHELL == $j and .env.CONVEYOR_RESEARCH_REPORTS == $r and .env.CONVEYOR_RESEARCH_DIR == $ld
     and (.hooks.SessionStart | length == 1) and (.hooks.PreToolUse | length == 2)
     and (.hooks.PostToolUse | length == 1) and (.hooks.PostToolUseFailure | length == 1)' \
    "$w/.claude/settings.local.json" >/dev/null || fail "claude settings missing guard hooks/env"
  [ ! -w "$w/a.txt" ] || fail "claude exec left tracked file writable"

  # 2. Codex: guard hook passed directly via -c hooks.PreToolUse, research env set, home/project MCP disabled.
  printf '%s\n' '[mcp_servers.mail]' 'command="mail"' > "$CODEX_HOME/config.toml"
  chmod u+w "$w" && mkdir -p "$w/.codex"
  printf '%s\n' '[mcp_servers.drive]' 'command="drive"' > "$w/.codex/config.toml"
  tune '.lanes.research = {cli:"codex", model:"x", effort:"high"}'
  loop lane research exec --cli codex > "$STUB/exec-codex.out" 2>&1 \
    || fail "codex exec failed: $(cat "$STUB/exec-codex.out")"
  rec=$STUB/exec-codex.json
  jq -e --arg w "$(cd "$w" && pwd -P)" \
    '.cwd == $w and .env.CONVEYOR_CODEX_RESEARCH_GUARD == "1"
     and (.args | index("--sandbox") != null and index("danger-full-access") != null)
     and (.args | index("--enable") != null and index("hooks") != null)
     and (.args | index("--dangerously-bypass-hook-trust") != null)
     and (.args | index("--disable") != null and index("unified_exec_tty") != null)
     and (.args | any(startswith("hooks.PreToolUse=")))
     and (.args | any(. == "mcp_servers.mail.enabled=false"))
     and (.args | any(. == "mcp_servers.drive.enabled=false"))
     and (.args | any(. == "approvals_reviewer=\"auto_review\""))' "$rec" >/dev/null \
    || fail "codex exec missing guard hook, env, or MCP disable: $(cat "$rec")"
  jq -e '.hooks.PreToolUse | length == 2' "$cfg/research.settings" >/dev/null \
    || fail "codex exec did not write research.settings PreToolUse hooks"
  [ ! -w "$w/a.txt" ] || fail "codex exec left tracked file writable"

  # 3. OpenCode: isolated config/home, ambient override env vars stripped, guard plugin and env vars set.
  tune '.lanes.research = {cli:"opencode", model:"opencode:p/model", effort:"high"}'
  OPENCODE_CONFIG_DIR=/bad/dir OPENCODE_CONFIG_CONTENT='{}' OPENCODE_CLI_CONFIG_CONTENT='{}' OPENCODE_PERMISSION=allow \
    loop lane research exec --cli opencode > "$STUB/exec-opencode.out" 2>&1 \
    || fail "opencode exec failed: $(cat "$STUB/exec-opencode.out")"
  rec=$STUB/exec-opencode.json
  jq -e --arg w "$(cd "$w" && pwd -P)" --arg cfg "$cfg" --arg ld "$ld" \
    '.cwd == $w and .args == ["--model", "p/model#high", "--auto"]
     and .env.OPENCODE_CONFIG_DIR == null and .env.OPENCODE_CONFIG_CONTENT == null
     and .env.OPENCODE_CLI_CONFIG_CONTENT == null and .env.OPENCODE_PERMISSION == null
     and .env.XDG_CONFIG_HOME == ($cfg + "/research.ochome")
     and .env.OPENCODE_CONFIG == ($cfg + "/research.opencode.json")
     and .env.OPENCODE_DISABLE_PROJECT_CONFIG == "1"
     and .env.OPENCODE_DISABLE_CLAUDE_CODE == "1"
     and .env.CONVEYOR_GUARD_SETTINGS == ($cfg + "/research.settings")
     and .env.CONVEYOR_PROJECT_DIR == $w
     and .env.CONVEYOR_RESEARCH_CLI == "opencode"
     and .env.CONVEYOR_RESEARCH_REPORTS == ($w + "/reports")
     and .env.CONVEYOR_RESEARCH_DIR == $ld' "$rec" >/dev/null \
    || fail "opencode exec missing isolation/guard env: $(cat "$rec")"
  jq -e --arg p "file://$engine/opencode/v2" '.mcp == {} and .plugin == [$p] and .permission == {skill: "deny"}' \
    "$cfg/research.opencode.json" >/dev/null || fail "opencode exec config missing v2 guard plugin"
  [ ! -w "$w/a.txt" ] || fail "opencode exec left tracked file writable"

  # 4. Antigravity: empty workspace MCP config, guard hook wired to $cfg/research.settings, exec'd with model/effort.
  tune '.lanes.research = {cli:"antigravity", model:"gem-1", effort:"high"}'
  loop lane research exec --cli antigravity > "$STUB/exec-agy.out" 2>&1 \
    || fail "antigravity exec failed: $(cat "$STUB/exec-agy.out")"
  rec=$STUB/exec-agy.json
  jq -e --arg w "$(cd "$w" && pwd -P)" '.cwd == $w and .args == ["--model", "gem-1", "--effort", "high", "--mode", "auto"]' "$rec" >/dev/null \
    || fail "antigravity exec wrong cwd or argv: $(cat "$rec")"
  researchexec_check_yolo
  jq -e '.mcpServers == {}' "$w/.agents/mcp_config.json" >/dev/null || fail "antigravity exec missing empty mcp_config.json"
  hook=$(jq -er '.[].PreToolUse[] | select(.matcher == "*") | .hooks[].command' "$w/.agents/hooks.json") \
    || fail "antigravity exec missing hooks.json"
  [[ $hook == *"agy/guard.mjs"* && $hook == *"research.settings"* ]] || fail "antigravity hook missing guard/settings: $hook"
  [ ! -w "$w/a.txt" ] || fail "antigravity exec left tracked file writable"
}

# Bug caught (#3712): starting from the default pack, `lane research exec` must refuse missing/invalid CLIs,
# extra arguments, a missing worktree, or a --cli that disagrees with lanes.research.cli instead of bypassing guards
# or inventing an unconfigured model/effort.
t_researchexecrefuse() {
  local pin=5234567890123456789012345678901234567890 engine out
  setup '[]'
  local -x XDG_DATA_HOME="$STUB/data home"
  engine=$XDG_DATA_HOME/conveyor/versions/$pin/conveyor
  mkdir -p "$engine/lanes"
  # The probe needs a working shell even on hosts without a sandbox.
  ln -s "$(type -P true)" "$engine/lanes/research-bash"
  tune --arg pin "$pin" '.plugin = {commit:$pin} | .lanes.research = {model:"m", effort:"high"}'

  for bad in "lane research exec" "lane research exec --cli" "lane research exec --cli shell-local" "lane research exec --cli claude extra" "lane research exec --cli claude --mode" "lane research exec --cli claude --mode manual" "lane research exec --cli claude --mode auto extra" "lane research exec --cli claude --bad auto"; do
    # shellcheck disable=SC2086
    out=$(loop $bad 2>&1) && fail "accepted invalid invocation: $bad ($out)"
  done

  out=$(loop lane research exec --cli codex 2>&1) && fail "accepted mismatched --cli codex on claude pack: $out"
  [[ $out == *"lanes.research"* && $out == *"set to claude, not codex"* && $out == *"--cli claude"* ]] \
    || fail "mismatch refusal missing actionable guidance: $out"

  out=$(loop lane research exec --cli claude 2>&1) && fail "accepted missing research worktree: $out"
  [[ $out == *"does not exist"* && $out == *"conveyor.sh lane research create"* ]] \
    || fail "missing worktree refusal missing create command: $out"
}

# Bug caught: lane research create created a worktree, .claude/settings.local.json, and host lanenote even when
# claude was absent, and exec --cli claude touched worktree modes/settings before refusing a missing claude binary.
t_researchclaudeabsent() {
  local pin=6234567890123456789012345678901234567890 engine w noclaude out
  setup '[]'
  noclaude=$(. "$SRC/tests/helpers/doctor.sh" && without claude) || fail "without claude failed"
  local -x XDG_DATA_HOME="$STUB/data home"
  engine=$XDG_DATA_HOME/conveyor/versions/$pin/conveyor
  w=$R-research
  mkdir -p "$engine/lanes" "$XDG_CONFIG_HOME/conveyor"
  ln -s "$(type -P true)" "$engine/lanes/research-bash"
  echo '{"records":[]}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  tune --arg pin "$pin" '.plugin = {commit:$pin} | .lanes.research = {cli:"claude", model:"m", effort:"high"}'
  # 1. create with claude absent skips cleanly with zero side effects.
  out=$(PATH=$noclaude loop lane research create 2>&1) || fail "create without claude failed: $out"
  grep -qxF 'conveyor: research lane (claude) skipped: Claude Code is not installed' <<<"$out" \
    && [ ! -e "$w" ] && [ ! -e "$ST/lanes/research" ] \
    || fail "create without claude created worktree/state or wrong output: $out"
  # 2. exec with existing worktree and claude absent refuses before writing .claude/settings.local.json.
  git -C "$R" worktree add -q --detach "$w" HEAD || fail "worktree add failed"
  out=$(cd "$w" && PATH=$noclaude loop lane research exec --cli claude 2>&1) && fail "exec without claude succeeded: $out"
  [[ $out == *'research lane (claude) cannot launch: Claude Code is not installed'* ]] \
    && [ ! -e "$w/.claude/settings.local.json" ] \
    || fail "exec without claude wrote settings or wrong error: $out"
  # 3. Standalone Claude research lane works with claude present and no plugin installed/active.
  researchexec_stubs
  git -C "$R" worktree remove --force "$w" || fail "worktree remove failed"
  local -x CLAUDE_CONFIG_DIR="$T/$CASE/no-plugin-claude"
  mkdir -p "$CLAUDE_CONFIG_DIR/plugins"
  echo '{"version":2,"plugins":{}}' > "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"
  ( unset CLAUDE_PLUGIN_ROOT; loop lane research create ) > "$STUB/rc-create.out" 2>&1 \
    || fail "standalone claude create failed: $(cat "$STUB/rc-create.out")"
  (cd "$w" && unset CLAUDE_PLUGIN_ROOT && loop lane research exec --cli claude) > "$STUB/rc-exec.out" 2>&1 \
    || fail "standalone claude exec failed: $(cat "$STUB/rc-exec.out")"
  jq -e '.args == ["--strict-mcp-config", "--mcp-config", "/dev/null", "--permission-mode", "auto"]' "$STUB/exec-claude.json" >/dev/null \
    || fail "standalone claude exec args mismatch: $(cat "$STUB/exec-claude.json")"
}

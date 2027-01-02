#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: guard-preserving `lane research exec --cli <cli>`.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/research.sh"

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
  researchexec_yolo claude '.args == ["--permission-mode", "bypassPermissions"]'
  tune '.lanes.research = {cli:"codex", model:"x", effort:"high"}'
  researchexec_yolo codex '(.args | index("--dangerously-bypass-approvals-and-sandbox") != null)
     and (.args | index("--sandbox") != null and index("danger-full-access") != null)
     and (.args | any(startswith("hooks.PreToolUse=")))'
  tune '.lanes.research = {cli:"opencode", model:"opencode:p/model", effort:"high"}'
  researchexec_yolo opencode '.args == ["--auto"] and .model == "p/model#high" and .env.OPENCODE_PERMISSION == null'
  tune '.lanes.research = {cli:"antigravity", model:"gem-1", effort:"high"}'
  researchexec_yolo antigravity '.args == ["--model", "gem-1", "--effort", "high", "--dangerously-skip-permissions"]'
}

# Verify Antigravity suffixed slugs, folded base names, and pack effort handling in research lane exec.
researchexec_check_agy_effort() {
  local out
  # Bug caught (#3861): suffixed Antigravity slug from clis.json passes no conflicting --effort, folded base name
  # with no --effort is accepted when its effort slugs are listed (unlisted suffix is still refused), and --effort
  # overrides lanes.research.effort for unsuffixed models.
  jq -n '{clis:{antigravity:["gemini-4-neon-low", "gemini-4-neon-high"]}}' > "$ST/clis.json"
  loop lane research exec --cli antigravity --model gemini-4-neon-high --mode auto > "$STUB/exec-agy-slug.out" 2>&1 \
    || fail "antigravity slug exec failed: $(cat "$STUB/exec-agy-slug.out")"
  jq -e '.args == ["--model", "gemini-4-neon-high", "--mode", "auto"]' "$STUB/exec-agy.json" >/dev/null \
    || fail "antigravity slug exec wrong argv: $(cat "$STUB/exec-agy.json")"
  loop lane research exec --cli antigravity --model gemini-4-neon --mode auto > "$STUB/exec-agy-folded.out" 2>&1 \
    || fail "antigravity folded model exec failed: $(cat "$STUB/exec-agy-folded.out")"
  jq -e '.args == ["--model", "gemini-4-neon", "--effort", "high", "--mode", "auto"]' "$STUB/exec-agy.json" >/dev/null \
    || fail "antigravity folded model exec wrong argv: $(cat "$STUB/exec-agy.json")"
  # Conflicting --effort with a suffixed slug is still refused; unlisted suffix is allowed under explicit --cli.
  out=$(loop lane research exec --cli antigravity --model gemini-4-neon-high --effort low --mode auto 2>&1) \
    && fail "antigravity accepted conflicting --effort with suffixed slug: $out"

  # Bug caught (#3864): with a pack effort (medium) that conflicts with the model's suffix (-high), passing
  # --effort medium caused agy to switch models; suffixed slugs omit --effort, while unsuffixed models keep it.
  tune '.lanes.research.effort = "medium"'
  loop lane research exec --cli antigravity --model gemini-4-neon-high > "$STUB/exec-agy-med-slug.out" 2>&1 \
    || fail "antigravity suffixed slug with pack effort medium failed: $(cat "$STUB/exec-agy-med-slug.out")"
  jq -e '.args == ["--model", "gemini-4-neon-high", "--mode", "auto"]' "$STUB/exec-agy.json" >/dev/null \
    || fail "antigravity suffixed slug passed --effort with pack effort medium: $(cat "$STUB/exec-agy.json")"
  loop lane research exec --cli antigravity --model gemini-4-neon > "$STUB/exec-agy-med-base.out" 2>&1 \
    || fail "antigravity unsuffixed model with pack effort medium failed: $(cat "$STUB/exec-agy-med-base.out")"
  jq -e '.args == ["--model", "gemini-4-neon", "--effort", "medium", "--mode", "auto"]' "$STUB/exec-agy.json" >/dev/null \
    || fail "antigravity unsuffixed model dropped --effort medium: $(cat "$STUB/exec-agy.json")"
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
  local -x PATH=$STUB/sandbox:$PATH TMPDIR=$STUB
  researchver "${engine%/conveyor}"
  researchtimeout
  researchexec_stubs

  tune --arg pin "$pin" '.plugin = {commit:$pin} | .lanes.research = {cli:"claude", model:"m", effort:"high"}
    | .models = (.models // {})'

  # 1. Claude: prepare settings, hooks, env, and exec from inside the research worktree.
  out=$(loop lane research create 2>&1) || fail "claude create failed: $out"
  research_compact_project
  # A start must not leave settings that break the next start.
  local start
  for start in 1 2; do
    (cd "$w" && loop lane research exec --cli claude) > "$STUB/exec-claude.out" 2>&1 \
      || fail "claude start $start failed: $(cat "$STUB/exec-claude.out")"
  done
  rec=$STUB/exec-claude.json
  jq -e --arg w "$(cd "$w" && pwd -P)" \
    '.cwd == $w and .args == ["--permission-mode", "auto"]' "$rec" >/dev/null \
    || fail "claude exec wrong cwd or argv: $(cat "$rec")"
  researchexec_oldclaude "$w"
  jq -e --arg j "$engine/lanes/research-bash" --arg r "$w/reports/research" --arg ld "$ld" \
    '.model == "m" and .effortLevel == "high" and .enableAllProjectMcpServers and (has("mcpServers") | not)
     and .env.CLAUDE_CODE_SHELL == $j and .env.CONVEYOR_RESEARCH_REPORTS == $r and .env.CONVEYOR_RESEARCH_DIR == $ld
     and (.hooks.SessionStart | length == 1) and (.hooks.PreToolUse | map(.matcher) == ["Bash","Read","Edit|Write|MultiEdit|NotebookEdit"])
     and (.hooks.PostToolUse | map([.matcher // null, (.hooks | map(.args[-1]))]) == [["Bash",["filed"]],[null,["conveyor/browser/auto-watch.sh"]]]) and (.hooks.PostToolUseFailure | length == 1)' \
    "$w/.claude/settings.local.json" >/dev/null || fail "claude settings missing guard hooks/env"
  [ ! -w "$w/a.txt" ] || fail "claude exec left tracked file writable"
  research_compact_create

  # 2. Codex: guard hook passed directly via -c hooks.PreToolUse, research env set, home/project MCP enabled.
  printf '%s\n' '[mcp_servers.mail]' 'command="mail"' > "$CODEX_HOME/config.toml"
  chmod u+w "$w" && mkdir -p "$w/.codex"
  printf '%s\n' '[mcp_servers.drive]' 'command="drive"' > "$w/.codex/config.toml"
  tune '.lanes.research = {cli:"codex", model:"x", effort:"high"}'
  loop lane research exec --cli codex > "$STUB/exec-codex.out" 2>&1 \
    || fail "codex exec failed: $(cat "$STUB/exec-codex.out")"
  rec=$STUB/exec-codex.json
  jq -e --arg w "$(cd "$w" && pwd -P)" \
    '.cwd == $w and .env.CONVEYOR_CODEX_RESEARCH_GUARD == "1" and (.args | index("model_auto_compact_token_limit=240000"))
     and (.args | index("--sandbox") != null and index("danger-full-access") != null)
     and (.args | index("--enable") != null and index("hooks") != null)
     and (.args | index("--dangerously-bypass-hook-trust") != null)
     and (.args | index("--disable") != null and index("unified_exec_tty") != null)
     and (.args | any(startswith("hooks.PreToolUse=")))
     and (.args | all(startswith("mcp_servers.") | not))
     and (.args | any(. == "approvals_reviewer=\"auto_review\""))' "$rec" >/dev/null \
    || fail "codex exec wrong guard, env or MCP settings: $(cat "$rec")"
  jq -e '.hooks.PreToolUse | map(.matcher) == ["Bash","Read","Edit|Write|MultiEdit|NotebookEdit"]' "$cfg/research.settings" >/dev/null \
    || fail "codex exec did not write research.settings PreToolUse hooks"
  [ ! -w "$w/a.txt" ] || fail "codex exec left tracked file writable"

  # 3. OpenCode: isolated config/home, ambient override env vars stripped, guard plugin and env vars set.
  tune '.lanes.research = {cli:"opencode", model:"opencode:p/model", effort:"high"}'
  RESEARCH_BOARD="$SRC/../.claude/scripts" \
    OPENCODE_CONFIG_DIR=/bad/dir OPENCODE_CONFIG_CONTENT='{}' OPENCODE_CLI_CONFIG_CONTENT='{}' OPENCODE_PERMISSION=allow \
    loop lane research exec --cli opencode > "$STUB/exec-opencode.out" 2>&1 \
    || fail "opencode exec failed: $(cat "$STUB/exec-opencode.out")"
  rec=$STUB/exec-opencode.json
  [ "$ld/opencode-unmetered" -nt "$STUB/yesterday" ] || fail "OpenCode exit lost today's lane spend after midnight"
  jq -e --arg w "$(cd "$w" && pwd -P)" --arg cfg "$cfg" --arg ld "$ld" \
    '.cwd == $w and .args == ["--auto"] and .model == "p/model#high"
     and .env.OPENCODE_CONFIG_DIR == null and .env.OPENCODE_CONFIG_CONTENT == null
     and .env.OPENCODE_CLI_CONFIG_CONTENT == null and .env.OPENCODE_PERMISSION == null
     and .env.XDG_CONFIG_HOME == ($cfg + "/research.ochome")
     and .env.OPENCODE_CONFIG == ($cfg + "/research.opencode.json")
     and .env.OPENCODE_DISABLE_PROJECT_CONFIG == "1"
     and .env.OPENCODE_DISABLE_CLAUDE_CODE == "1"
     and .env.CONVEYOR_GUARD_SETTINGS == ($cfg + "/research.settings")
     and .env.CONVEYOR_PROJECT_DIR == $w
     and .env.CONVEYOR_RESEARCH_CLI == "opencode"
     and .env.CONVEYOR_RESEARCH_REPORTS == ($w + "/reports/research")
     and .env.CONVEYOR_RESEARCH_DIR == $ld' "$rec" >/dev/null \
    || fail "opencode exec missing isolation/guard env: $(cat "$rec")"
  jq -e --arg p "file://$engine/opencode/v2" '.plugin == [$p] and .permission == {skill: "deny"}' \
    "$cfg/research.opencode.json" >/dev/null || fail "opencode exec config missing v2 guard plugin"
  [ ! -w "$w/a.txt" ] || fail "opencode exec left tracked file writable"
  # The CLI signals its waiting parent after ageing the mark to simulate a terminal hangup after midnight.
  local hup=0
  RESEARCH_BOARD="$SRC/../.claude/scripts" RESEARCH_HANGUP=1 loop lane research exec --cli opencode > "$STUB/hangup" 2>&1 || hup=$?
  [ "$hup" = 129 ] && [ "$ld/opencode-unmetered" -nt "$STUB/yesterday" ] ||
    fail "hangup after midnight lost the last active day (exit $hup): $(cat "$STUB/hangup")"

  # 4. Antigravity: guard hook wired to $cfg/research.settings, exec'd with model/effort.
  tune '.lanes.research = {cli:"antigravity", model:"gem-1", effort:"high"}'
  loop lane research exec --cli antigravity > "$STUB/exec-agy.out" 2>&1 \
    || fail "antigravity exec failed: $(cat "$STUB/exec-agy.out")"
  rec=$STUB/exec-agy.json
  [ -f "$ld/antigravity-unmetered" ] || fail "Antigravity research launch would show zero lane spend"
  researchexec_check_scratch
  jq -e --arg w "$(cd "$w" && pwd -P)" '.cwd == $w and .env.AGY_CLI_AUTO_COMPACT_OVERRIDE == "600000" and .args == ["--model", "gem-1", "--effort", "high", "--mode", "auto"]' "$rec" >/dev/null \
    || fail "antigravity exec wrong cwd or argv: $(cat "$rec")"
  researchexec_check_yolo
  [ ! -e "$w/.agents/mcp_config.json" ] || fail "antigravity exec wrote MCP settings"
  hook=$(jq -er '.[].PreToolUse[] | select(.matcher == "*") | .hooks[].command' "$w/.agents/hooks.json") \
    || fail "antigravity exec missing hooks.json"
  [[ $hook == *"agy/guard.mjs"* && $hook == *"research.settings"* ]] || fail "antigravity hook missing guard/settings: $hook"
  [ ! -w "$w/a.txt" ] || fail "antigravity exec left tracked file writable"
}

# Non-Claude launches used to inherit the shared temp folder or have nowhere to write.
researchexec_check_scratch() {
  local client scratch
  for client in claude codex opencode agy; do
    scratch=$(jq -er '.env.TMPDIR' "$STUB/exec-$client.json") || fail "$client has no TMPDIR"
    [[ ${scratch%/*} == "$TMPDIR" && -d $scratch && -w $scratch ]] ||
      fail "$client has no writable private scratch folder under $TMPDIR: $scratch"
  done
}

# Bug caught (#3712, #3853): starting from the default pack, `lane research exec` must refuse missing/invalid CLIs,
# missing/empty/duplicate flags, extra arguments, or a missing worktree instead of bypassing guards or inventing an
# unconfigured model/effort; omitting --model defaults to lanes.research.model and validates against the target CLI.
t_researchexecrefuse() {
  local pin=5234567890123456789012345678901234567890 engine out
  setup '[]'
  local -x XDG_DATA_HOME="$STUB/data home"
  engine=$XDG_DATA_HOME/conveyor/versions/$pin/conveyor
  mkdir -p "$engine/lanes"
  local -x PATH=$STUB/sandbox:$PATH TMPDIR=$STUB
  researchver "${engine%/conveyor}"
  tune --arg pin "$pin" '.plugin = {commit:$pin} | .lanes.research = {model:"m", effort:"high"}'

  for bad in \
    "lane research exec" \
    "lane research exec --cli" \
    "lane research exec --cli shell-local" \
    "lane research exec --cli claude extra" \
    "lane research exec --cli claude --model" \
    "lane research exec --cli claude --model m --model m2" \
    "lane research exec --cli claude --model m --cli codex" \
    "lane research exec --cli claude --model m --mode auto extra" \
    "lane research exec --model m" \
    "lane research exec --cli claude --effort" \
    "lane research exec --cli claude --effort ultra" \
    "lane research exec --cli claude --effort high --effort low" \
    "lane research exec --cli claude --mode" \
    "lane research exec --cli claude --mode manual" \
    "lane research exec --cli claude --mode auto --mode yolo" \
    "lane research exec --cli claude --mode auto extra" \
    "lane research exec --cli claude --bad auto"; do
    # shellcheck disable=SC2086
    out=$(loop $bad 2>&1) && fail "accepted invalid invocation: $bad ($out)"
  done

  out=$(loop lane research exec --cli claude --model "" 2>&1) && fail "accepted empty --model: $out"

  # Bug caught (#3917 E5): without --model, --cli codex must refuse instead of launching Codex on Claude's lanes.research.model.
  out=$(loop lane research exec --cli codex 2>&1) && fail "accepted claude model m for --cli codex without --model: $out"
  [[ $out == *"--cli codex requires --model"* ]] \
    || fail "unexpected refusal for --cli codex without --model: $out"

  out=$(loop lane research exec --cli claude 2>&1) && fail "accepted missing research worktree: $out"
  [[ $out == *"does not exist"* && $out == *"conveyor.sh lane research create"* ]] \
    || fail "missing worktree refusal missing create command: $out"
}

# Bug caught (#3853): `lane research exec --cli codex --model <m>` in a pack with lanes.research.cli: claude was
# refused for want_cli != lane_cli, validated lanes.research.model instead of --model, and claudesettings() wrote
# $lane.model instead of $model.
t_researchexecoverride() {
  local pin=7234567890123456789012345678901234567890 engine ver w ld cfg out rec
  setup '[]'
  local -x XDG_DATA_HOME="$STUB/data home" CODEX_HOME=$STUB/codex-home
  ver=$XDG_DATA_HOME/conveyor/versions/$pin
  engine=$ver/conveyor
  w=$R-research
  ld=$ST/lanes/research
  cfg=$ST/lanes/research-config
  mkdir -p "$engine/lanes" "$CODEX_HOME"
  local -x PATH=$STUB/sandbox:$PATH TMPDIR=$STUB
  researchver "${engine%/conveyor}"
  researchtimeout
  researchexec_stubs

  tune --arg pin "$pin" '.plugin = {commit:$pin} | .lanes.research = {cli:"claude", model:"m", effort:"high"}
    | .models = (.models // {})'
  out=$(loop lane research create 2>&1) || fail "claude create failed: $out"

  # 1. Codex override from a Claude pack: execs Codex with guards, env, MCP enabled, and lanes.research.effort kept.
  printf '%s\n' '[mcp_servers.mail]' 'command="mail"' > "$CODEX_HOME/config.toml"
  chmod u+w "$w" && mkdir -p "$w/.codex"
  printf '%s\n' '[mcp_servers.drive]' 'command="drive"' > "$w/.codex/config.toml"
  loop lane research exec --cli codex --model x > "$STUB/exec-codex-ov.out" 2>&1 \
    || fail "codex override exec failed: $(cat "$STUB/exec-codex-ov.out")"
  rec=$STUB/exec-codex.json
  jq -e --arg w "$(cd "$w" && pwd -P)" \
    '.cwd == $w and .env.CONVEYOR_CODEX_RESEARCH_GUARD == "1"
     and (.args | index("--model") as $i | $i != null and .[$i + 1] == "x")
     and (.args | any(. == "model_reasoning_effort=high"))
     and (.args | index("--sandbox") != null and index("danger-full-access") != null)
     and (.args | index("--enable") != null and index("hooks") != null)
     and (.args | index("--dangerously-bypass-hook-trust") != null)
     and (.args | index("--disable") != null and index("unified_exec_tty") != null)
     and (.args | any(startswith("hooks.PreToolUse=")))
     and (.args | all(startswith("mcp_servers.") | not))
     and (.args | any(. == "approvals_reviewer=\"auto_review\""))' "$rec" >/dev/null \
    || fail "codex override exec wrong argv, env, or MCP settings: $(cat "$rec")"
  jq -e '.hooks.PreToolUse | map(.matcher) == ["Bash","Read","Edit|Write|MultiEdit|NotebookEdit"]' "$cfg/research.settings" >/dev/null \
    || fail "codex override exec did not write research.settings PreToolUse hooks"
  [ ! -w "$w/a.txt" ] || fail "codex override exec left tracked file writable"
  jq -e '.lanes.research == {cli:"claude", model:"m", effort:"high"}' "$R/.conveyor/project.json" >/dev/null \
    || fail "exec mutated lanes.research in pack"

  # 2. Refuses a malformed model name for --cli codex (explicit CLI accepts any well-formed model name).
  out=$(loop lane research exec --cli codex --model -bad 2>&1) && fail "codex exec accepted malformed model -bad: $out"
  [[ $out == *"not a well-formed model name"* ]] || fail "wrong refusal for malformed model -bad: $out"

  # 3. Claude --model override writes the overridden model into .claude/settings.local.json (not $lane.model).
  loop lane research exec --cli claude --model m2 > "$STUB/exec-claude-ov.out" 2>&1 \
    || fail "claude override exec failed: $(cat "$STUB/exec-claude-ov.out")"
  jq -e '.model == "m2" and .effortLevel == "high"' "$w/.claude/settings.local.json" >/dev/null \
    || fail "claude override wrote wrong settings: $(cat "$w/.claude/settings.local.json")"

  # 4. OpenCode (--model + --mode yolo) and Antigravity (--mode before --model) overrides keep guards and effort.
  OPENCODE_CONFIG_DIR=/bad/dir OPENCODE_PERMISSION=allow \
    loop lane research exec --cli opencode --model opencode:p/model --mode yolo > "$STUB/exec-oc-ov.out" 2>&1 \
    || fail "opencode override exec failed: $(cat "$STUB/exec-oc-ov.out")"
  jq -e --arg cfg "$cfg" '.args == ["--auto"] and .model == "p/model#high"
    and .env.OPENCODE_CONFIG_DIR == null and .env.OPENCODE_PERMISSION == null
    and .env.CONVEYOR_GUARD_SETTINGS == ($cfg + "/research.settings")
    and .env.CONVEYOR_RESEARCH_CLI == "opencode"' "$STUB/exec-opencode.json" >/dev/null \
    || fail "opencode override wrong argv or env: $(cat "$STUB/exec-opencode.json")"

  loop lane research exec --cli antigravity --mode auto --model gem-1 > "$STUB/exec-agy-ov.out" 2>&1 \
    || fail "antigravity override exec failed: $(cat "$STUB/exec-agy-ov.out")"
  jq -e '.args == ["--model", "gem-1", "--effort", "high", "--mode", "auto"]' "$STUB/exec-agy.json" >/dev/null \
    || fail "antigravity override wrong argv: $(cat "$STUB/exec-agy.json")"

  # 5. Antigravity effort/slug checks (#3861, #3864) and Codex --effort override.
  researchexec_check_agy_effort
  loop lane research exec --cli codex --model x --effort low --mode auto > "$STUB/exec-cx-eff.out" 2>&1 \
    || fail "codex effort override failed: $(cat "$STUB/exec-cx-eff.out")"
  jq -e '.args | any(. == "model_reasoning_effort=low")' "$STUB/exec-codex.json" >/dev/null \
    || fail "codex effort override wrong argv: $(cat "$STUB/exec-codex.json")"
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
  local -x PATH=$STUB/sandbox:$PATH TMPDIR=$STUB
  researchver "${engine%/conveyor}"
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
  # 3. With claude present, create needs no plugin. A session does (#4777): with none on, exec started a plain one.
  researchtimeout
  researchexec_stubs
  git -C "$R" worktree remove --force "$w" || fail "worktree remove failed"
  local -x CLAUDE_CONFIG_DIR="$T/$CASE/no-plugin-claude"
  mkdir -p "$CLAUDE_CONFIG_DIR/plugins"
  echo '{"version":2,"plugins":{}}' > "$CLAUDE_CONFIG_DIR/plugins/installed_plugins.json"
  ( unset CLAUDE_PLUGIN_ROOT; loop lane research create ) > "$STUB/rc-create.out" 2>&1 \
    || fail "standalone claude create failed: $(cat "$STUB/rc-create.out")"
  echo '[]' > "$STUB/claude-plugins"
  out=$(cd "$w" && unset CLAUDE_PLUGIN_ROOT && loop lane research exec --cli claude 2>&1) && fail "exec started with no plugin: $out"
  [[ $out == *"the Conveyor plugin is not on in $w"*'/plugin install conveyor-belt@conveyor-belt'* && ! -e $STUB/exec-claude.json ]] \
    || fail "exec with no plugin started a session or lost the reason: $out"
  rm "$STUB/claude-plugins"
  (cd "$w" && unset CLAUDE_PLUGIN_ROOT && loop lane research exec --cli claude) > "$STUB/rc-exec.out" 2>&1 \
    || fail "claude exec with the plugin on failed: $(cat "$STUB/rc-exec.out")"
  jq -e '.args == ["--permission-mode", "auto"]' "$STUB/exec-claude.json" >/dev/null \
    || fail "claude exec args mismatch: $(cat "$STUB/exec-claude.json")"
}

# Bug caught (#3860): lane research create left an existing Research lane worktree on a branch instead of detaching
# HEAD at the same commit (or refusing when tracked files have changes), leaving the Board exit-5 advice broken.
t_researchdetach() {
  local pin=8234567890123456789012345678901234567890 engine w c1 out
  setup '[]'
  local -x XDG_DATA_HOME="$STUB/data home"
  engine=$XDG_DATA_HOME/conveyor/versions/$pin/conveyor
  w=$R-research
  mkdir -p "$engine/lanes"
  local -x PATH=$STUB/sandbox:$PATH TMPDIR=$STUB
  researchver "${engine%/conveyor}"
  researchtimeout
  researchexec_stubs
  tune --arg pin "$pin" '.plugin = {commit:$pin} | .lanes.research = {cli:"claude", model:"m", effort:"high"}'

  git -C "$R" worktree add -q -b research "$w" HEAD || fail "worktree add failed"
  c1=$(git -C "$w" rev-parse HEAD)

  # 1. Tracked change on branch: refuse with the expected message, stay on branch, write no settings.
  echo dirty > "$w/a.txt"
  out=$(loop lane research create 2>&1) && fail "create detached a worktree with tracked changes: $out"
  grep -qxF "conveyor: the research lane's worktree $w is on research with 1 changed file; commit or drop them, or run create with --new-folder" <<<"$out" \
    || fail "unexpected dirty-branch message: $out"
  [ "$(git -C "$w" symbolic-ref -q --short HEAD)" = research ] || fail "worktree left branch research despite tracked changes"
  [ "$(cat "$w/a.txt")" = dirty ] || fail "tracked change was lost"
  [ ! -e "$w/.claude/settings.local.json" ] || fail "create wrote settings despite tracked changes"

  # 2. Clean branch (with untracked report and read-only files/dir): detach HEAD at same commit, keep branch.
  git -C "$w" checkout -q -- a.txt
  mkdir -p "$w/reports" && echo note > "$w/reports/note.md"
  chmod a-w "$w/a.txt" "$w"
  out=$(loop lane research create 2>&1) || fail "create failed on clean branch: $out"
  grep -qxF "conveyor: put the research lane's worktree $w on a detached HEAD (it was on research)" <<<"$out" \
    || fail "missing detach message: $out"
  git -C "$w" symbolic-ref -q HEAD >/dev/null && fail "worktree is still on a branch after create"
  [ "$(git -C "$w" rev-parse HEAD)" = "$c1" ] || fail "HEAD moved from $c1 to $(git -C "$w" rev-parse HEAD)"
  [ "$(git -C "$R" rev-parse --verify refs/heads/research)" = "$c1" ] || fail "branch research was deleted or moved"
  [ "$(cat "$w/reports/note.md")" = note ] || fail "untracked report was lost"
  [ -f "$w/.claude/settings.local.json" ] || fail "create did not write settings after detaching"
  [ ! -w "$w/a.txt" ] || fail "tracked file a.txt remained writable after create"

  # 3. Already detached: re-running create succeeds without printing the detach message.
  out=$(loop lane research create 2>&1) || fail "re-run create failed on detached HEAD: $out"
  [[ $out != *"put the research lane's worktree"* ]] || fail "create printed detach message when already detached: $out"
  ! git -C "$w" symbolic-ref -q HEAD >/dev/null && [ "$(git -C "$w" rev-parse HEAD)" = "$c1" ] \
    || fail "re-run create changed detached HEAD"
}

# Bug caught (#4011 slice 1): lane research create had no --cli/--model/--effort flags to save host-file choices
# without editing .conveyor/project.json, failed first setups could leave saved choices behind, and research.sh
# ignored host-file lanes.research cli/model/effort or skipped invalid-pack errors.
t_researchhostflags() {
  local pin=9234567890123456789012345678901234567890 engine host w out pack_before
  setup '[]'
  local -x XDG_DATA_HOME="$STUB/data home"
  engine=$XDG_DATA_HOME/conveyor/versions/$pin/conveyor
  host=$XDG_CONFIG_HOME/conveyor/host.json
  w=$R-research
  mkdir -p "$engine/lanes" "$XDG_CONFIG_HOME/conveyor"
  local -x PATH=$STUB/sandbox:$PATH TMPDIR=$STUB
  researchver "${engine%/conveyor}"
  researchexec_stubs
  tune --arg pin "$pin" '.plugin = {commit:$pin} | del(.lanes)'
  jq -cn --arg m "$R" '{records:[{repo:"alpha",main:$m}]}' > "$host"
  jq -n '{at:now,clis:{codex:["gpt-6.2-sol","cx-alt"],antigravity:["gemini-4-neon-low","gemini-4-neon-high"]}}' > "$ST/clis.json"
  pack_before=$(cat "$R/.conveyor/project.json")

  # 1. Refused flags (unlisted model, unsupported effort, missing model/effort, conflicting agy effort) save nothing.
  for bad in \
    "lane research create --cli codex --model no-such-model --effort high" \
    "lane research create --cli antigravity --model gemini-4-neon --effort max" \
    "lane research create --cli antigravity --model gemini-4-neon-high --effort low" \
    "lane research create --cli codex" \
    "lane research create --cli codex --model gpt-6.2-sol" \
    "lane research create --cli codex --model gpt-6.2-sol --effort high --mode auto" \
    "lane research create --cli bogus --model m --effort high" \
    "lane research create --cli codex --model gpt-6.2-sol --model cx-alt --effort high"; do
    # shellcheck disable=SC2086
    out=$(loop $bad 2>&1) && fail "create accepted invalid args: $bad ($out)"
    jq -e '.records[0].lanes == null' "$host" >/dev/null || fail "failed create ($bad) saved host choice: $(cat "$host")"
  done

  # 2. Failed first setup (dirty branch on existing worktree) leaves no saved choice in host.json.
  git -C "$R" worktree add -q -b research "$w" HEAD || fail "worktree add failed"
  echo dirty > "$w/a.txt"
  out=$(loop lane research create --cli codex --model gpt-6.2-sol --effort high 2>&1) \
    && fail "create succeeded on dirty branch: $out"
  jq -e '.records[0].lanes == null' "$host" >/dev/null || fail "dirty-branch failure saved host choice: $(cat "$host")"
  git -C "$w" checkout -q -- a.txt

  # 3. Missing host record when saving flags fails loudly without touching project.json.
  echo '{"records":[{"repo":"other","main":"/no/such/path"}]}' > "$host"
  out=$(loop lane research create --cli codex --model gpt-6.2-sol --effort high 2>&1) \
    && fail "create with flags succeeded with missing host record: $out"
  [[ $out == *"has no record of this checkout; cannot save"* ]] || fail "unexpected missing-record error: $out"
  [ "$(cat "$R/.conveyor/project.json")" = "$pack_before" ] || fail "create mutated project.json"

  # 4. Valid flags save cli/model/effort beside worktree in host.json without changing project.json or tracked files.
  jq -cn --arg m "$R" '{records:[{repo:"alpha",main:$m}]}' > "$host"
  out=$(loop lane research create --cli codex --model gpt-6.2-sol --effort high 2>&1) || fail "flag create failed: $out"
  jq -e --arg w "$w" '.records[0].lanes.research == {worktree:$w,cli:"codex",model:"gpt-6.2-sol",effort:"high"}' "$host" >/dev/null \
    || fail "host.json did not record research choice: $(cat "$host")"
  [ "$(cat "$R/.conveyor/project.json")" = "$pack_before" ] || fail "flag create mutated project.json"
  [ -z "$(git -C "$R" status --porcelain)" ] || fail "flag create dirtied main checkout: $(git -C "$R" status --porcelain)"

  # 5. Re-running create with no flags uses and preserves the host choice; exec also reads host choice.
  out=$(loop lane research create 2>&1) || fail "re-run create failed: $out"
  [[ $out == *"--model gpt-6.2-sol --effort high"* ]] || fail "re-run create lost host choice: $out"
  jq -e --arg w "$w" '.records[0].lanes.research == {worktree:$w,cli:"codex",model:"gpt-6.2-sol",effort:"high"}' "$host" >/dev/null \
    || fail "re-run create cleared host choice: $(cat "$host")"
  loop lane research exec --cli codex > "$STUB/hf-exec.out" 2>&1 || fail "host-only exec failed: $(cat "$STUB/hf-exec.out")"
  jq -e '.args | (index("--model") as $i | $i != null and .[$i + 1] == "gpt-6.2-sol") and any(. == "model_reasoning_effort=high")' \
    "$STUB/exec-codex.json" >/dev/null || fail "host-only exec wrong model/effort: $(cat "$STUB/exec-codex.json")"

  # 6. Host choice takes precedence over pack lanes.research; suffixed Antigravity slug clears stale effort.
  tune '.lanes.research = {cli:"claude", model:"pack-model", effort:"low"}'
  out=$(loop lane research create 2>&1) || fail "create with host+pack failed: $out"
  [[ $out == *"--model gpt-6.2-sol --effort high"* ]] || fail "pack beat host choice: $out"
  out=$(loop lane research create --cli antigravity --model gemini-4-neon-high 2>&1) || fail "agy slug create failed: $out"
  jq -e --arg w "$w" '.records[0].lanes.research == {worktree:$w,cli:"antigravity",model:"gemini-4-neon-high"}' "$host" >/dev/null \
    || fail "agy slug create kept stale effort or wrong choice: $(cat "$host")"

  # 7. Invalid pack lanes.research still fails even when host.json holds a valid choice.
  tune '.lanes.research = {cli:"bash", model:"m", effort:"low"}'
  out=$(loop lane research create 2>&1) && fail "invalid pack was hidden by host choice: $out"
  [[ $out == *"conveyor pack:"* ]] || fail "invalid pack did not emit pack fault: $out"

  # 8. With no host choice, Research uses the pack's custom model.
  jq -cn --arg m "$R" '{records:[{repo:"alpha",main:$m}]}' > "$host"
  tune '.lanes.research = {cli:"codex", model:"custom-pack-model", effort:"low"}'
  out=$(loop lane research create 2>&1) || fail "pack-only create failed: $out"
  [[ $out == *"--model custom-pack-model --effort low"* ]] || fail "pack-only create wrong model/effort: $out"

  # 9. Bug caught (#4011 slice 1 E3): --effort alone must still check the model list and model's supported efforts.
  out=$(loop lane research create --effort high 2>&1) && fail "create --effort saved unlisted pack model: $out"
  [[ $out == *"not offered by codex"* ]] || fail "unexpected error for --effort on unlisted pack model: $out"
  jq -e '.records[0].lanes.research.effort == null' "$host" >/dev/null || fail "failed --effort saved to host: $(cat "$host")"
  tune '.lanes.research = {cli:"antigravity", model:"gemini-4-neon", effort:"low"}'
  out=$(loop lane research create --effort max 2>&1) && fail "create --effort max saved unsupported agy effort: $out"
  [[ $out == *"Effort max is not supported for gemini-4-neon on antigravity"* ]] || fail "unexpected error for --effort max: $out"
  jq -e '.records[0].lanes.research.effort == null' "$host" >/dev/null || fail "failed agy --effort max saved to host: $(cat "$host")"

  # 10. Bug caught (#4011 slice 1 E5): invalid host lanes.research blames host file, not pack.
  jq -cn --arg m "$R" '{records:[{repo:"alpha",main:$m,lanes:{research:{cli:"bash"}}}]}' > "$host"
  out=$(loop lane research create 2>&1) && fail "create succeeded on invalid host lanes.research: $out"
  [[ $out == *"lanes.research in host file $host is invalid"* && $out != *"pack"* ]] \
    || fail "invalid host lanes.research blamed wrong file: $out"
  return 0
}

# Bug caught (#4011 slice 1 E1): on remote SSH host.json setups, research.sh saved the lane choice into the remote
# record via git remote matching, then looked up only by local main and could never read it back.
t_researchhostremote() {
  local pin=9234567890123456789012345678901234567891 engine host sb w out
  setup '[]'
  local -x XDG_DATA_HOME="$STUB/data home"
  engine=$XDG_DATA_HOME/conveyor/versions/$pin/conveyor
  host=$XDG_CONFIG_HOME/conveyor/host.json
  sb=$T/$CASE/sshbin; w=$R-research
  mkdir -p "$engine/lanes" "$XDG_CONFIG_HOME/conveyor" "$sb"
  local -x PATH=$STUB/sandbox:$PATH TMPDIR=$STUB
  researchver "${engine%/conveyor}"
  researchtimeout
  researchexec_stubs
  git -C "$R" remote add origin 'git@github.com:org/app.git' 2>/dev/null \
    || git -C "$R" remote set-url origin 'git@github.com:org/app.git'
  # stub: simulate remote SSH host returning the matching record's git remote URL.
  printf '#!/usr/bin/env bash\n[ "${SSH_TEST_MODE:-ok}" = ok ] || exit 255\nprintf "0\\thttps://github.com/org/app.git\\n"\n' > "$sb/ssh"
  chmod +x "$sb/ssh"
  tune --arg pin "$pin" '.plugin = {commit:$pin} | del(.lanes)'
  jq -cn '{host:"buildbox",ssh:"buildbox",main:"/srv/app",records:[{repo:"app",main:"/srv/app"}]}' > "$host"
  jq -n '{at:now,clis:{codex:["gpt-6.2-sol"]}}' > "$ST/clis.json"

  out=$(PATH=$sb:$PATH loop lane research create --cli codex --model gpt-6.2-sol --effort high 2>&1) \
    || fail "remote flag create failed: $out"
  jq -e --arg w "$w" '.records[0].lanes.research == {worktree:$w,cli:"codex",model:"gpt-6.2-sol",effort:"high"}' "$host" >/dev/null \
    || fail "remote create did not save choice: $(cat "$host")"

  # With worktree registered, re-run create and exec read host choice locally even when SSH fails, and beat pack.
  tune '.lanes.research = {cli:"claude", model:"pack-model", effort:"low"}'
  out=$(PATH=$sb:$PATH SSH_TEST_MODE=fail loop lane research create 2>&1) || fail "remote re-run create failed: $out"
  [[ $out == *"--model gpt-6.2-sol --effort high"* ]] || fail "remote create lost host choice: $out"
  PATH=$sb:$PATH SSH_TEST_MODE=fail loop lane research exec --cli codex > "$STUB/rh-exec.out" 2>&1 \
    || fail "remote exec failed: $(cat "$STUB/rh-exec.out")"
  jq -e '.args | (index("--model") as $i | $i != null and .[$i + 1] == "gpt-6.2-sol") and any(. == "model_reasoning_effort=high")' \
    "$STUB/exec-codex.json" >/dev/null || fail "remote exec wrong model/effort: $(cat "$STUB/exec-codex.json")"

  # Without a local worktree, SSH remote matching still reads the host choice over pack.
  chmod -R u+w "$w" && git -C "$R" worktree remove --force "$w" || fail "worktree remove failed"
  # A custom folder must survive create and be the CLI's working directory.
  local before
  w=$R-custom
  before=$(jq -c --arg w "$w" '.records[0].lanes.research.worktree = $w' "$host")
  printf '%s\n' "$before" > "$host"
  out=$(PATH=$sb:$PATH SSH_TEST_MODE=ok loop lane research create 2>&1) || fail "remote SSH fallback create failed: $out"
  [[ $out == *"--model gpt-6.2-sol --effort high"* ]] || fail "remote SSH fallback lost host choice: $out"
  [ -d "$w" ] && [ ! -e "$R-research" ] && [ "$(jq -c . "$host")" = "$before" ] || fail "remote create replaced $w: $out"
  out=$(PATH=$sb:$PATH loop lane research exec --cli codex 2>&1) || fail "remote custom exec failed: $out"
  jq -e --arg w "$(cd "$w" && pwd -P)" '.cwd == $w' "$STUB/exec-codex.json" >/dev/null || fail "exec ignored $w"

  # Bug caught: with jq outside the build host's SSH PATH, the lookup read origin (a fork) in place of the remote that
  # the pack names. No record matched, so a create with no flags refused a lane that the host file alone configures.
  mkdir -p "$sb/sys" "$sb/brew" "$sb/build/.conveyor"
  ln -s "$(type -P git)" "$(type -P sh)" "$sb/sys/" && ln -s "$(type -P jq)" "$sb/brew/" || fail "no build host"
  git init -q "$sb/build" && git -C "$sb/build" remote add origin 'git@github.com:fork/app.git' \
    && git -C "$sb/build" remote add upstream 'git@github.com:org/app.git' || fail "no build checkout"
  echo '{"remote":"upstream"}' > "$sb/build/.conveyor/project.json"
  # stub: ssh runs the command as a Mac does, where jq is only in the Homebrew folder.
  printf '#!/usr/bin/env bash\ncmd=${*: -1} brew=%q\nPATH=%q exec sh -c "${cmd//\\/opt\\/homebrew\\/bin/$brew}"\n' "$sb/brew" "$sb/sys" > "$sb/ssh"
  chmod -R u+w "$w" && git -C "$R" worktree remove --force "$w" || fail "worktree remove failed"
  tune 'del(.lanes)'
  before=$(jq -c --arg m "$sb/build" '.records[0].main = $m' "$host")
  printf '%s\n' "$before" > "$host"
  out=$(PATH=$sb:$PATH loop lane research create 2>&1) || fail "create refused the host file's lane: $out"
  [[ $out == *"--model gpt-6.2-sol --effort high"* ]] && [ -d "$w" ] || fail "create lost the host file's lane: $out"

  # An existing remote lane must not displace the local main record that lanenote writes.
  before=$(jq -c --arg m "$R" '.records += [{repo:"local",main:$m,lanes:.records[0].lanes}]
    | .records[1].lanes.research.worktree = ($m + "-local")' "$host")
  printf '%s\n' "$before" > "$host"
  out=$(PATH=$sb:$PATH loop lane research create 2>&1) || fail "local main create failed: $out"
  [ -d "$R-local" ] && [ "$(jq -c . "$host")" = "$before" ] || fail "remote lane displaced local main: $out"
  return 0
}

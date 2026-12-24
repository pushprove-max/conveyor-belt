#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0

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

# Catch a refusal by Claude's configured hooks, including a matcher that starts covering web tools.
checkclaudeweb() {
  local ver=$1 w=$2 payload out settings=$STUB/claude-web.json
  shift 2
  local -x CLAUDE_CODE_SHELL CONVEYOR_PROJECT_DIR=$w
  local -x CONVEYOR_RESEARCH_REPORTS=$w/reports CONVEYOR_RESEARCH_DIR=$ST/lanes/research
  # Older saved commands skip refresh. SessionStart must repair the shell for the next launch.
  local file=$w/.claude/settings.local.json start
  jq '.env.CLAUDE_CODE_SHELL = "/bin/false"' "$file" > "$settings" && cat "$settings" > "$file" ||
    fail "set stale shell for direct Claude start"
  start=$(jq -er '.hooks.SessionStart[0].hooks[0] | [.command, .args[]] | @sh' "$file") || fail "read Claude start hook"
  CLAUDE_CODE_SHELL=$(jq -er '.env.CLAUDE_CODE_SHELL' "$file") || fail "read stale Claude shell"
  (cd "$w" && bash -c "$start" <<<"$(jq -cn --arg d "$w" '{source:"startup",cwd:$d}')") ||
    fail "direct Claude start failed"
  CLAUDE_CODE_SHELL=$(jq -er '.env.CLAUDE_CODE_SHELL' "$file") || fail "read restarted Claude shell"
  [ "$CLAUDE_CODE_SHELL" -ef "$ver/conveyor/lanes/research-bash" ] || fail "direct start left the stale shell in place"
  # guard.sh reads shell commands, while Claude receives a command and its arguments separately.
  jq '.hooks.PreToolUse[].hooks[] |= (.command = ([.command, .args[]] | @sh) | .onFailure = "block")' \
    "$w/.claude/settings.local.json" > "$settings" || fail "cannot read Claude hooks"
  local calls=('{"tool_name":"WebSearch","tool_input":{"query":"example"}}'
    '{"tool_name":"WebFetch","tool_input":{"url":"https://example.com"}}')
  for payload in "$@"; do
    calls+=("$(jq -cn --arg c "$payload" '{tool_name:"Bash",tool_input:{command:$c}}')")
  done
  for payload in "${calls[@]}"; do
    out=$(jq -c --arg d "$w" '. + {cwd:$d,hook_event_name:"PreToolUse",session_id:"s1"}' <<<"$payload" |
      bash "$ver/conveyor/opencode/guard.sh" "$settings" 2>&1) || fail "Claude refused $payload: $out"
  done
}

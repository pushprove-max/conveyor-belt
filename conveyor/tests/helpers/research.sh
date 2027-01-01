#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0

# Slash prose used to block filing, and only parents with HTML passed attachments to their children.
check_lane_attachments() {
  local w=$1 out body
  mkdir -p "$R/.claude/dashboard-old"
  touch "$R/.claude/dashboard-old/data"
  git -C "$R" add -f .claude/dashboard-old/data
  body=$'Benefit: Compare p50/p95 for Claude/Codex/OpenCode 24/7.\nCompare Opus 4.5/4.6 at 50%/90%.\nCompare C++/Rust and C#/Java at +/-5.\nRead notes.txt and **.claude/dashboard-old/data**.\nSee **https://github.com/example/alpha/issues/7**.\nExample: `Depends on: #12`\n## Done when\n- Both times appear.'
  out=$(cd "$w" && "$SRC/lanes/research-file" "Times" --attach notes.txt <<<"$body" 2>&1) || fail "refused slash prose: $out"
  fx_in 'cardmockup "$STUB/part" 101 "{\"body\":\"Follow-up of #99: slice 1 of 2. Conveyor card c1-99\"}" &&
    cardmockup "$STUB/review" 102 "{\"body\":\"Follow-up to #99 (Conveyor card c1-99)\"}"'
  [ "$RC" = 0 ] && cmp "$w/notes.txt" "$STUB/part.attachments.d/notes.txt" &&
    cmp "$w/notes.txt" "$STUB/review.attachments.d/notes.txt" && [ ! -e "$ST/mockups/99.html" ] || fail "lost parent attachments or invented a mockup"

  # The nearer notes win even when the approved HTML comes with older notes.
  echo '<p>approved</p>' > "$ST/mockups/7.html"
  mkdir "$ST/mockups/lane-old"
  echo 'old notes' > "$ST/mockups/lane-old/notes.txt"
  echo lane-old > "$ST/mockups/7.bundle"
  fx_in 'SLICEP=99 SLICEJ="{\"body\":\"Follow-up to #7 (Conveyor card c1-7)\"}"
    cardmockup "$STUB/nested" 103 "{\"body\":\"Follow-up of #99: slice 1 of 2. Conveyor card c1-99\"}"'
  [ "$RC" = 0 ] && cmp "$w/notes.txt" "$STUB/nested.attachments.d/notes.txt" &&
    cmp "$ST/mockups/7.html" "$STUB/nested.mockup.html" || fail "parent files hid the ancestor mockup"

  # A body replacement without --attach left stale files for later children.
  out=$(cd "$w" && "$SRC/lanes/research-file" --edit 99 <<<"${body/notes.txt and /}" 2>&1) || fail "drop attachments: $out"
  [ ! -e "$ST/mockups/99.bundle" ] || fail "removed notes still bound to #99"
}

rf_auth_stub() {
  # stub: records token env var name and argv for issue view/edit/create, refusing any wrong token.
  cat > "$STUB/rf-bin/gh" <<'EOF'
#!/usr/bin/env bash
tok=none; [ -z "${GH_TOKEN:-}" ] || tok=GH_TOKEN
printf '%s\t%s\n' "$tok" "$*" >> "$RF_GHLOG"
[ "${GH_TOKEN:-}" = "${RF_TOK:-}" ] || { echo "HTTP 401: Bad credentials for ${GH_TOKEN:-ambient}" >&2; exit 1; }
case "${1:-}:${2:-}" in
  issue:view) jq -cn --argjson n "${3:-0}" '{number:$n, url:"https://github.com/example/alpha/issues/\($n)"}' ;;
  issue:edit) echo "https://github.com/example/alpha/issues/${3:-0}" ;;
  issue:create) echo "https://github.com/example/alpha/issues/9" ;;
  api:graphql) echo '{"data":{"repository":{"nameWithOwner":"example/alpha","issues":{"nodes":[],"pageInfo":{"hasNextPage":false,"endCursor":null}}}}}' ;;
  *) echo "unexpected gh call: $*" >&2; exit 1 ;;
esac
EOF
  chmod +x "$STUB/rf-bin/gh"
}

# Install recording stubs for claude, codex, opencode, and agy so exec captures cwd, argv, and guard env.
researchexec_stubs() {
  # stub: record exact exec'd cwd, argv, and guard/isolation env vars instead of calling real CLIs.
  cat > "$STUB/record-cli" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
name=${1:?}; shift
if [ "$name" = claude ] && [ "${1:-}" = --version ]; then echo '2.1.329 (Claude Code)'; exit 0; fi
if [ "$name" = claude ] && [ "$*" = 'plugin list --json' ]; then # as stubs/claude, whose place this takes
  cat "$STUB/claude-plugins" 2>/dev/null || echo '[{"id":"conveyor-belt@conveyor-belt","enabled":true}]'
  exit 0
fi
if [ "$name" = codex ] && [ "${1:-}" = --version ]; then echo 'codex-cli 0.200.0'; exit 0; fi
if [ "$name" = codex ] && [ "$*" = 'exec --help' ]; then echo '  --dangerously-bypass-hook-trust'; exit 0; fi
if [ "$name" = opencode ] && [ "${1:-}" = --version ]; then echo 'opencode v2.4.4'; exit 0; fi
if [ "$name" = opencode ] && [ "$*" = 'run --help' ]; then printf '%s\n' '  --standalone' '  --archived'; exit 0; fi
# Interactive OpenCode rejects the model flag that works with run.
if [ "$name" = opencode ] && [ "${1:-}" != run ]; then
  for arg in "$@"; do
    [[ $arg != --model && $arg != --model=* ]] || { echo "Unrecognized flag: --model" >&2; exit 1; }
  done
fi
python3 -I -c '
import json, os, sys
keys = [
  "TMPDIR",
  "CLAUDE_CODE_TMPDIR",
  "AGY_CLI_AUTO_COMPACT_OVERRIDE",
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
if sys.argv[2] == "opencode":
  # A still-running lane must not turn into zero spend when the Board crosses midnight.
  if os.environ.get("RESEARCH_BOARD"):
    sys.path.insert(0, os.environ["RESEARCH_BOARD"])
    import dashboard_limit as limit
    lane = os.environ["CONVEYOR_RESEARCH_DIR"]
    yesterday = os.path.join(os.environ["STUB"], "yesterday")
    open(yesterday, "w").close()
    os.utime(yesterday, (1, 1))
    os.utime(os.path.join(lane, "opencode-unmetered"), (1, 1))
    host = {"stateDir": os.path.dirname(os.path.dirname(lane))}
    row = limit._requests.outside_cost([], host, os.getcwd(), 86400, 86401, [], None)["Lanes"]
    assert row["tokens"] == 0 and row["usd"] == 0.0 and not row.get("unmetered"), row
  with open(os.environ["OPENCODE_CONFIG"], encoding="utf-8") as config:
    out["model"] = json.load(config).get("model")
with open(sys.argv[1], "w", encoding="utf-8") as f:
  json.dump(out, f)
' "$STUB/exec-$name.json" "$name" "$@"
if [ "${RESEARCH_HANGUP:-}" = 1 ]; then kill -HUP "$PPID"; fi
EOF
  chmod +x "$STUB/record-cli"
  local c
  for c in claude codex opencode agy; do
    # stub: wrapper invokes record-cli so each CLI's exec contract is captured without network calls.
    printf '#!/usr/bin/env bash\nexec "%s/record-cli" %s "$@"\n' "$STUB" "$c" > "$STUB/$c"
    chmod +x "$STUB/$c"
  done
}

# Inspect the actual CLI arguments, since create now prints a checked exec command.
researchlaunch() {
  local cmd
  cmd=$(sed -n 's/^conveyor: start the research lane with: //p' <<<"$2")
  [ -n "$cmd" ] && bash -c "$cmd" </dev/null >&2 && cat "$STUB/exec-$1.json"
}

# Real OS sandbox check when bwrap/sandbox-exec can run on this host: proves wrapped Bash commands cannot overwrite
# research.settings, tracked files, or main checkout while reports/research/ writes and research-file --tell succeed via fd 7/6.
checkrealsandbox() { # <worktree> <lane dir> <config dir>
  local w=$1 ld=$2 cfg=$3 pd orig wrapped out wake cmd
  pd=$(mktemp -d) && git init -q "$pd/w" && mkdir -p "$pd/w/reports/research" "$pd/ld" "$pd/tmp" || return 0
  if ! CONVEYOR_RESEARCH_REPORTS=$pd/w/reports/research CONVEYOR_RESEARCH_DIR=$pd/ld TMPDIR=$pd/tmp \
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
    out=$(CONVEYOR_RESEARCH_CLI=antigravity CONVEYOR_RESEARCH_REPORTS=$w/reports/research CONVEYOR_RESEARCH_DIR=$ld \
      bash "$SRC/lanes/research.sh" guard <<<"$(jq -cn --arg d "$w" --arg c "$cmd" '{cwd:$d,tool_name:"Bash",tool_input:{command:$c}}')")
    wrapped=$(jq -er '.hookSpecificOutput.updatedInput.command' <<<"$out") || fail "guard did not wrap ($cmd): $out"
    (cd "$w" && TMPDIR=$tmp bash -c "$wrapped") >/dev/null 2>&1 && fail "research-bash allowed forbidden write ($cmd)"
  done
  [ "$(cat "$cfg/research.settings")" = "$orig" ] || fail "research.settings was modified inside research-bash"
  grep -qxF one "$w/a.txt" && grep -qxF one "$R/a.txt" || fail "tracked file was modified inside research-bash"
  out=$(CONVEYOR_RESEARCH_CLI=codex CONVEYOR_RESEARCH_REPORTS=$w/reports/research CONVEYOR_RESEARCH_DIR=$ld \
    bash "$SRC/lanes/research.sh" guard <<<"$(jq -cn --arg d "$w" '{cwd:$d,tool_name:"Bash",tool_input:{command:"echo ok > reports/research/sb.md"}}')")
  wrapped=$(jq -er '.hookSpecificOutput.updatedInput.command' <<<"$out") || fail "guard did not wrap reports/research write: $out"
  (cd "$w" && TMPDIR=$tmp bash -c "$wrapped") || fail "research-bash blocked reports/research/ write"
  [ "$(cat "$w/reports/research/sb.md")" = ok ] || fail "reports/research/sb.md content wrong"
  out=$(CONVEYOR_RESEARCH_CLI=codex CONVEYOR_RESEARCH_REPORTS=$w/reports/research CONVEYOR_RESEARCH_DIR=$ld \
    bash "$SRC/lanes/research.sh" guard <<<"$(jq -cn --arg d "$w" --arg c "$(printf %q "$SRC/lanes/research-file") --tell 'sandbox wake'" '{cwd:$d,tool_name:"Bash",tool_input:{command:$c}}')")
  wrapped=$(jq -er '.hookSpecificOutput.updatedInput.command' <<<"$out") || fail "guard did not wrap research-file --tell: $out"
  (cd "$w" && TMPDIR=$tmp CONVEYOR_MAIN=$R bash -c "$wrapped") >/dev/null || fail "research-file --tell failed inside research-bash"
  wake=$(cat "$ST/foreman/pending"/*.wake 2>/dev/null)
  [[ $wake == *'Message from the research lane: sandbox wake'* ]] || fail "missing Foreman wake from research-bash fd 7/6: $wake"
}

research_compact_project() {
  mkdir -p "$XDG_CONFIG_HOME/conveyor"
  echo '{}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  chmod u+w "$w/.claude" || fail "cannot prepare the project settings"
  echo '{"env":{"CLAUDE_CODE_AUTO_COMPACT_WINDOW":"200000"}}' > "$w/.claude/settings.json"
}

research_compact_create() {
  local file=$w/.claude/settings.local.json host=$XDG_CONFIG_HOME/conveyor/host.json out
  jq -e '.env.CLAUDE_CODE_AUTO_COMPACT_WINDOW == "400000"' "$file" >/dev/null ||
    fail "Research did not override the project window in the local settings at launch"
  jq '.compact = {claude:350000, antigravity:600000}' "$host" > "$STUB/config" && cat "$STUB/config" > "$host" ||
    fail "cannot set the host limits"
  jq '.env.KEEP = "yes" | .language = "English"' "$file" > "$STUB/local" && cat "$STUB/local" > "$file" ||
    fail "cannot add other settings"
  out=$(loop lane research create 2>&1) || fail "repeat create failed: $out"
  jq -e '.env.CLAUDE_CODE_AUTO_COMPACT_WINDOW == "350000" and .env.KEEP == "yes" and .language == "English"
    and .hooks.PreToolUse[0] and .model == "m"' "$file" >/dev/null ||
    fail "repeat create lost the host limit or other settings"
}

# Build a self-contained installed engine copy under $1 so shim.sh path-escape checks pass and research-file is untracked.
researchver() { # <version dir>
  local ver=$1
  mkdir -p "$ver/conveyor" "$ver/hooks"
  cp -a "$SRC/../shim.sh" "$ver/"
  cp -a "$SRC/../hooks/." "$ver/hooks/"
  cp -a "$SRC/conveyor.sh" "$SRC/commands" "$SRC/lib" "$SRC/lanes" "$SRC/foreman" "$SRC/agy" "$SRC/codex" "$SRC/opencode" "$SRC/pylib" "$SRC/jq" "$SRC/guards" "$SRC/schema" "$ver/conveyor/"
  # Exercise research-bash even where the OS sandbox cannot start.
  . "$SRC/tests/helpers/engine.sh"
  local G=$STUB/sandbox
  mkdir -p "$G"
  sandboxstubs
  ln -s "$(type -P true)" "$G/curl"
}

# The report and broker probes each start two sandboxes under one timer on a busy test host.
researchtimeout() {
  export RESEARCH_TEST_LIMIT
  RESEARCH_TEST_LIMIT=$(loadlimit 15)
  printf '%s\n' '#!/bin/bash' 'if [[ $* == *research-check.py* ]]; then set -- "${@:1:2}" "$RESEARCH_TEST_LIMIT" "${@:4}"; fi' \
    "exec \"$(type -P timeout)\" \"\$@\"" > "$STUB/timeout"
  chmod +x "$STUB/timeout" || fail "install Research probe timer"
}

checkwrapped() { # <label> <wrapped command> <jail path> <reports dir> <lane dir> <orig command>
  local label=$1 cmd=$2 jail=$3 r=$4 ld=$5 orig=$6 q
  q=$(jq -rn --arg c "$orig" '$c | @sh')
  [[ $cmd == *"CONVEYOR_RESEARCH_REPORTS="* && $cmd == *"$r"* && $cmd == *"CONVEYOR_RESEARCH_DIR="* && $cmd == *"$ld"* && $cmd == *"exec "*"$jail"*" -c -- $q" ]] \
    || fail "$label did not wrap command in research-bash ($jail): $cmd"
  if [ "$orig" = "$REPORT_COMMAND" ]; then
    (cd "$w" && bash -c "$cmd") || fail "$label failed to write a report"
  fi
}

checkreport() {
  local report=$w/reports/research/$1.md
  grep -qxF '| git push | publish |' "$report" && grep -qx project "$report" || fail "$1 did not write the command table and project text"
  grep -qx project "$w/reports/project.txt" && grep -qx unrelated "$w/reports/.gitignore" ||
    fail "$1 changed the project's reports"
  local status
  status=$(git -C "$w" status --porcelain) && [ -z "$status" ] || fail "$1 left changes: $status"
}

# Catch a refusal by Claude's configured hooks, including a matcher that starts covering web tools.
checkclaudeweb() {
  local ver=$1 w=$2 payload out settings=$STUB/claude-web.json
  shift 2
  local -x CLAUDE_CODE_SHELL CONVEYOR_PROJECT_DIR=$w
  local -x CONVEYOR_RESEARCH_REPORTS CONVEYOR_RESEARCH_DIR=$ST/lanes/research
  # Older saved commands skip refresh. SessionStart must repair the shell for the next launch.
  local file=$w/.claude/settings.local.json start
  CONVEYOR_RESEARCH_REPORTS=$(jq -er '.env.CONVEYOR_RESEARCH_REPORTS' "$file") || fail "Claude reports missing"
  jq '.env.CLAUDE_CODE_SHELL = "/bin/false"' "$file" > "$settings" && cat "$settings" > "$file" ||
    fail "set stale shell for direct Claude start"
  start=$(jq -er '.hooks.SessionStart[0].hooks[0] | [.command, .args[]] | @sh' "$file") || fail "read Claude start hook"
  CLAUDE_CODE_SHELL=$(jq -er '.env.CLAUDE_CODE_SHELL' "$file") || fail "read stale Claude shell"
  (cd "$w" && bash -c "$start" <<<"$(jq -cn --arg d "$w" '{source:"startup",cwd:$d}')") ||
    fail "direct Claude start failed"
  CLAUDE_CODE_SHELL=$(jq -er '.env.CLAUDE_CODE_SHELL' "$file") || fail "read restarted Claude shell"
  [ "$CLAUDE_CODE_SHELL" -ef "$ver/conveyor/lanes/research-bash" ] || fail "direct start left the stale shell in place"
  jq -f "$ver/conveyor/lanes/research-hooks.jq" \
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
  (cd "$w" && "$CLAUDE_CODE_SHELL" -c "$REPORT_COMMAND") || fail "Claude report command failed"
  payload=$(jq -cn --arg d "$w" '{cwd:$d,tool_name:"Write",tool_input:{file_path:($d+"/reports/project.txt"),content:"x"}}')
  out=$(bash "$ver/conveyor/opencode/guard.sh" "$settings" <<<"$payload" 2>&1) && fail "Claude allowed $payload"
  [[ $out == *"reports/project.txt"*"reports/research/"* ]] || fail "Claude refused $payload for the wrong reason: $out"
}

# A linked lane was mistaken for a card. Only its parent sees the question.
checkclaudequestions() {
  local -x CONVEYOR_PROJECT_DIR=$1 CONVEYOR_LANE='' CONVEYOR_RESEARCH_REPORTS=''
  local guard=$SRC/guards/worker-ask-guard.sh ask='{"tool_name":"AskUserQuestion"}' out
  out=$(bash "$guard" <<<"$ask" 2>&1)
  [ "$?" = 2 ] || fail "card did not block $ask: $out"
  [[ $out == BLOCKED:* ]] || fail "Git error before card refusal for $ask: $out"
  CONVEYOR_RESEARCH_REPORTS=$(jq -er '.env.CONVEYOR_RESEARCH_REPORTS' "$1/.claude/settings.local.json") || fail "missing Research reports folder"
  out=$(bash "$guard" <<<"$ask" 2>&1) || fail "Research refused $ask: $out"
  ask='{"tool_name":"AskUserQuestion","agent_id":"child"}'
  out=$(bash "$guard" <<<"$ask" 2>&1)
  [ "$?" = 2 ] || fail "Research did not block $ask: $out"
}

# Research used to refuse unknown and MCP tools like a card. Only the parent may ask questions.
checkcodexquestions() {
  local -x CONVEYOR_CODEX_RESEARCH_GUARD=1
  local tool ask out
  for tool in schedule mcp__mail__send request_user_input request_user_input_async; do
    ask=$(jq -cn --arg t "$tool" '{tool_name:$t,tool_input:{}}')
    out=$(bash -c "$1" <<<"$ask" 2>&1) || fail "Codex refused $ask: $out"
    out=$(node "$SRC/codex/guard.mjs" "$SRC/card-settings.json" "$2" <<<"$ask" 2>&1)
    [ "$?" = 2 ] && [[ $out == *"card session"* ]] || fail "Codex card did not refuse $ask: $out"
    [[ $tool == request_user_input* ]] || continue
    ask=$(jq -c '.agent_id="child"' <<<"$ask")
    out=$(bash -c "$1" <<<"$ask" 2>&1)
    [ "$?" = 2 ] && [[ $out == *"research lane"* ]] || fail "Codex did not refuse $ask: $out"
  done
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
  researchexec_stubs
  researchlaunch opencode "$out" | jq -e --arg w "$w" --arg cfg "$cfg" --arg ld "$ld" '
    .env.CONVEYOR_GUARD_SETTINGS == ($cfg + "/research.settings") and .env.CONVEYOR_PROJECT_DIR == $w
    and .env.CONVEYOR_RESEARCH_CLI == "opencode" and .env.CONVEYOR_RESEARCH_REPORTS == ($w + "/reports/research")
    and .env.CONVEYOR_RESEARCH_DIR == $ld' >/dev/null || fail "opencode launch missing guard env: $out"
  out=$(REPORT_CMD=$REPORT_COMMAND CARD_SETTINGS=$SRC/card-settings.json CONVEYOR_GUARD_SETTINGS=$cfg/research.settings CONVEYOR_PROJECT_DIR=$w \
    CONVEYOR_RESEARCH_CLI=opencode CONVEYOR_RESEARCH_REPORTS=$w/reports/research CONVEYOR_RESEARCH_DIR=$ld \
    node --input-type=module -e '
      import { pathToFileURL } from "node:url"
      import { execFileSync } from "node:child_process"
      const [srv, w, cfg, jail, rfq] = process.argv.slice(1)
      const mod = (await import(pathToFileURL(srv).href)).default
      let before
      async function* subscribe() {
        yield { type: "session.created", properties: { info: { id: "parent" } } }
        yield { type: "session.created", properties: { info: { id: "child", parentID: "parent" } } }
      }
      await mod.setup({ tool: { hook: (_n, fn) => { before = fn } }, event: { subscribe } })
      await new Promise(resolve => setImmediate(resolve))
      const ok = async (label, call) => { try { await before(call) } catch (e) { console.error(`ALLOW_FAIL ${label}: ${e.message}`); process.exit(1) } }
      const okWrap = async (label, cmd) => {
        const call = { tool: "shell", sessionID: "s1", input: { command: cmd } }
        await ok(label, call)
        if (cmd === process.env.REPORT_CMD) execFileSync("bash", ["-c", call.input.command], { cwd: w })
        if (!call.input.command.includes(jail) || !call.input.command.includes(" -c -- ") || !call.input.command.includes("CONVEYOR_RESEARCH_REPORTS=")) {
          console.error(`WRAP_FAIL ${label}: ${call.input.command}`); process.exit(1)
        }
      }
      const no = async (label, call) => {
        try { await before(call) } catch (e) {
          if (e.message.includes("research lane")) return
          throw Error(`DENY_FAIL ${label}: ${e.message}`)
        }
        throw Error(`DENY_FAIL ${label}: allowed`)
      }
      // Only the lane parent can ask the owner, even though its children share the plugin.
      const ask = { tool: "question", sessionID: "parent", callID: "c1", input: {} }
      // Unknown and MCP tools used to hit the card refusal in Research.
      const tools = ["question", "schedule", "mcp_mail_send"]
      for (const tool of tools) await ok(tool, { ...ask, tool })
      await no("question sessionID=child", { ...ask, sessionID: "child", callID: "c2" })
      const settings = process.env.CONVEYOR_GUARD_SETTINGS
      process.env.CONVEYOR_GUARD_SETTINGS = process.env.CARD_SETTINGS
      for (const tool of tools) {
        try { await before({ ...ask, tool }); throw Error("card allowed " + tool) }
        catch (e) { if (!e.message.includes(tool + " is not one a card session may use")) throw e }
      }
      process.env.CONVEYOR_GUARD_SETTINGS = settings
      await ok("read-tracked", { tool: "read", sessionID: "s1", input: { path: `${w}/a.txt` } })
      await ok("write-report", { tool: "write", sessionID: "s1", input: { path: `${w}/reports/research/2026-12-17/r.md`, content: "ok" } })
      await ok("patch-report", { tool: "patch", sessionID: "s1", input: { patchText: "*** Begin Patch\n*** Add File: reports/research/2026-12-17/p.md\n+ok\n*** End Patch\n" } })
      await okWrap("git-status", "git status")
      for (const cmd of process.argv.slice(6)) await okWrap(cmd, cmd)
      await ok("websearch", { tool: "websearch", sessionID: "s1", input: { query: "example" } })
      await ok("webfetch", { tool: "webfetch", sessionID: "s1", input: { url: "https://example.com" } })
      await okWrap("research-file", `${rfq} --tell hi`)
      await okWrap("settings-shell-write", `printf "{}" > "${cfg}/research.settings"`)
      await no("write-tracked", { tool: "write", sessionID: "s1", input: { path: `${w}/a.txt`, content: "x" } })
      await no("write-project-report", { tool: "write", sessionID: "s1", input: { path: `${w}/reports/project.txt`, content: "x" } })
      await no("write-settings", { tool: "write", sessionID: "s1", input: { path: `${cfg}/research.settings`, content: "{}" } })
      await no("write-opencode-cfg", { tool: "write", sessionID: "s1", input: { path: `${cfg}/research.opencode.json`, content: "{}" } })
      await no("patch-tracked", { tool: "patch", sessionID: "s1", input: { patchText: "*** Begin Patch\n*** Update File: a.txt\n@@\n-one\n+two\n*** End Patch\n" } })
      // --continue used to refuse the parent question when no session.created arrived.
      const hooks = {}
      const hook = (name, fn) => { hooks[name] = fn }
      await mod.setup({ tool: { hook }, session: { hook, prompt() {} }, event: { async *subscribe() {} } })
      await hooks.prompt({ sessionID: "child", parentID: "ses_continue", text: "child" })
      await hooks.prompt({ sessionID: "child", text: "again" })
      await hooks.prompt({ sessionID: "ses_continue", text: "continue" })
      await hooks.prompt({ sessionID: "unrelated", text: "other" })
      before = hooks["execute.before"]
      await ok("resumed question", { ...ask, sessionID: "ses_continue" })
      for (const sessionID of ["child", "unrelated"]) {
        await no(`question sessionID=${sessionID}`, { ...ask, sessionID })
      }
      console.log("OPENCODE_OK")
    ' "$ver/conveyor/opencode/v2/server.mjs" "$w" "$cfg" "$jail" "$rfq" "${RESEARCH_COMMANDS[@]}" 2>&1) || fail "opencode v2 guard failed: $out"
  [[ $out == *OPENCODE_OK* ]] || fail "opencode v2 guard unexpected output: $out"
}

checkagyparity() { # <version dir> <worktree> <lane dir> <config dir> <quoted research-file>
  local ver=$1 w=$2 ld=$3 cfg=$4 rfq=$5 jail=$1/conveyor/lanes/research-bash out hook bad cmd
  tune '.lanes.research = {cli:"antigravity", model:"gem-1", effort:"high"}'
  out=$(loop lane research create 2>&1) || fail "antigravity create failed: $out"
  [ -s "$cfg/research.settings" ] || fail "antigravity create wrote no research.settings in $cfg"
  jq -e '.["conveyor-card-guard"].Stop == null' "$w/.agents/hooks.json" >/dev/null || fail "antigravity research lane wrote a card Stop hook"
  [ ! -w "$w/a.txt" ] || fail "tracked file a.txt is writable in research lane"
  printf '#!/bin/sh\necho hi\n' > "$w/reports/research/evil.sh" && chmod +x "$w/reports/research/evil.sh"
  hook=$(jq -er '.[].PreToolUse[] | select(.matcher == "*") | .hooks[].command' "$w/.agents/hooks.json") || fail "missing agy hook"
  out=$(bash -c "$hook" <<<"$(jq -cn --arg f "$w/a.txt" '{toolCall:{name:"read_file",args:{Path:$f}}}')")
  jq -e '.decision == "auto_approve"' <<<"$out" >/dev/null || fail "agy denied read_file on tracked file: $out"
  out=$(bash -c "$hook" <<<"$(jq -cn --arg f "$w/reports/research/2026-12-17/r.md" '{toolCall:{name:"write_file",args:{Path:$f,Content:"hi"}}}')")
  [ -z "$out" ] || fail "agy denied write_file under reports/research/: $out"
  # Bug caught (E1): Antigravity Bash calls ran unsandboxed, letting shell writes clobber research.settings or tracked files.
  for cmd in "git status" "${RESEARCH_COMMANDS[@]}" "$rfq --tell hello" "printf '{}' > '$cfg/research.settings'" "chmod u+w a.txt && printf x > a.txt"; do
    out=$(bash -c "$hook" <<<"$(jq -cn --arg c "$cmd" '{toolCall:{name:"run_command",args:{CommandLine:$c}}}')")
    jq -e '.decision == "auto_approve"' <<<"$out" >/dev/null || fail "agy did not approve wrapped run_command ($cmd): $out"
    checkwrapped "agy($cmd)" "$(jq -r '.overwrite.CommandLine // empty' <<<"$out")" "$jail" "$w/reports/research" "$ld" "$cmd"
  done
  # The card allowlist blocked ask_question in the owner's terminal.
  cmd='{"toolCall":{"name":"ask_question","args":{}}}'
  out=$(bash -c "$hook" <<<"$cmd")
  jq -e '.decision == "auto_approve"' <<<"$out" >/dev/null || fail "agy refused $cmd: $out"
  out=$(node "$SRC/agy/guard.mjs" "$SRC/card-settings.json" "$w" <<<"$cmd" 2>/dev/null)
  jq -e '.decision == "deny" and (.reason | contains("card session"))' <<<"$out" >/dev/null || fail "agy card did not refuse $cmd: $out"
  cmd=$(jq -c '.parentConversationId="parent"' <<<"$cmd")
  out=$(bash -c "$hook" <<<"$cmd" 2>/dev/null)
  jq -e '.decision == "deny"' <<<"$out" >/dev/null || fail "agy allowed $cmd: $out"
  for cmd in '{"name":"search_web","args":{"query":"example"}}' '{"name":"read_url_content","args":{"Url":"https://example.com"}}'; do
    out=$(bash -c "$hook" <<<"{\"toolCall\":$cmd}")
    jq -e '.decision == "auto_approve"' <<<"$out" >/dev/null || fail "agy refused $cmd: $out"
  done
  for bad in \
    "$(jq -cn --arg f "$w/reports/project.txt" '{toolCall:{name:"write_file",args:{Path:$f,Content:"x"}}}')" \
    "$(jq -cn --arg f "$w/a.txt" '{toolCall:{name:"write_file",args:{Path:$f,Content:"x"}}}')" \
    "$(jq -cn --arg f "$cfg/research.settings" '{toolCall:{name:"write_file",args:{Path:$f,Content:"{}"}}}')" \
    "$(jq -cn --arg f "$w/.agents/hooks.json" '{toolCall:{name:"write_file",args:{Path:$f,Content:"{}"}}}')"; do
    out=$(bash -c "$hook" <<<"$bad" 2>/dev/null)
    jq -e '.decision == "deny"' <<<"$out" >/dev/null || fail "agy allowed $bad: $out"
  done
  # Unknown tools and both forms of MCP call used to be refused in Research.
  for cmd in '{"toolCall":{"name":"schedule"}}' '{"toolCall":{"name":"mcp_mail_send"}}' \
    '{"toolCall":{"name":"call_mcp_tool","args":{"ServerName":"mail","ToolName":"send"}}}'; do
    out=$(bash -c "$hook" <<<"$cmd")
    jq -e '.decision == "auto_approve"' <<<"$out" >/dev/null || fail "agy refused $cmd: $out"
    out=$(node "$SRC/agy/guard.mjs" "$SRC/card-settings.json" "$w" <<<"$cmd" 2>/dev/null)
    jq -e '.decision == "deny" and (.reason | test("card session|MCP call"))' <<<"$out" >/dev/null || fail "agy card allowed $cmd: $out"
  done
  fx_in 'AGY_GUARD=$SRC/agy/guard.mjs agyready "'"$w"'" --settings "'"$cfg/missing.settings"'"'
  [ "$RC" != 0 ] || fail "agyready --settings accepted a missing file"
  fx_in 'AGY_GUARD=$SRC/agy/guard.mjs agyready "'"$w"'" bogus'
  [ "$RC" != 0 ] || fail "agyready accepted an unknown mode"
}

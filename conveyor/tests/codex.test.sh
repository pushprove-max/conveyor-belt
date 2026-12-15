#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the builder seat on Codex (README.md, Codex builder): its launch and sandbox, its live record and usage,
# its guards, its stop, Claude's limit, and a Claude build beside it unchanged.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$(dirname "${BASH_SOURCE[0]}")/helpers/codex.sh" # cxsetup(), cxstart(), cxwarm(), cxhooks()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/guardspawn.sh" # gsprep(), gshook()

# Bugs: a Codex builder model is run on Claude Code, or Codex is not given the card's prompt or the guard hook of the
# code the card runs; its events leave the live record empty (no turns, action or usage, its running total unread) or
# are read as a Claude stream; its line has no tokens or usage; the session file Codex kept stays; the card does not
# land. t_codexlaunch checks the rest of what Codex is given.
t_codexbuild() {
  cxsetup; export -f cxstart cxrollof
  # One turn: a command starts and holds until the case has read the live record ($STUB/go).
  cat > "$STUB/cx-cmd" <<'EOF'
ls -d "$PWD".code/*/conveyor > "$STUB/cx-code" 2> /dev/null
cxstart th-1 1000 600 40
echo '{"type":"item.started","item":{"id":"item_1","type":"command_execution","command":"/bin/bash -lc '"'"'echo two >> a.txt'"'"'","status":"in_progress"}}'
echo two >> a.txt
echo '{"type":"item.completed","item":{"id":"item_1","type":"command_execution","command":"echo two >> a.txt","exit_code":0,"status":"completed"}}'
for i in $(seq 1200); do [ -e "$STUB/go" ] && break; sleep 0.1; done # sleep: the session holds until the case has read its live record
echo '{"type":"item.completed","item":{"id":"item_2","type":"file_change","changes":[{"path":"b.txt","kind":"add"}],"status":"completed"}}'
echo '{"type":"item.completed","item":{"id":"item_3","type":"agent_message","text":"done"}}'
echo '{"type":"turn.completed","usage":{"input_tokens":5000,"cached_input_tokens":4000,"output_tokens":90,"reasoning_output_tokens":30}}'
EOF
  loop run > "$STUB/log" 2>&1 & run=$! # loop: the live record is written while watch() follows the session, and the card's prompt, its line, landing and cleanup are the loop's
  wait_until "jq -e '.turns == 1 and .usage != null' '$T/$CASE'/cards/*.live" || { : > "$STUB/go"; wait $run; fail "the live record never counted the first item and the running total: $(cat "$STUB/log")"; }
  live=$(jq -c '{step, model, turns, action, usage, last: (.last | type)}' "$T/$CASE"/cards/*.live)
  : > "$STUB/go"; wait $run || fail "run exited non-zero: $(cat "$STUB/log")"
  c=$(st 'select(.step == "picked") | .card'); wt=$T/$CASE/cards/$c
  [ "$live" = '{"step":"build","model":"cx-1","turns":1,"action":"command: /bin/bash -lc '"'"'echo two >> a.txt'"'"'","usage":{"input":400,"write":0,"write1h":0,"read":600,"output":40},"last":"string"}' ] \
    || fail "the live record of the Codex build: $live"
  # The guard hook comes from the code the card runs: its copy of its commit (<worktree>.code/<commit>/conveyor,
  # cardload()) when the stub saw one, the engine folder when it saw none (an install, or a checkout whose engine files
# differ from the loop's commit: copyon(), lib/install.sh; a checkout whose engine files are that commit's gets a copy).
  code=$(cat "$STUB/cx-code")
  # The hook is one TOML value, read as Codex parses it: one PreToolUse hook on every tool, on the card's settings.
  hook=$(grep '^hooks.PreToolUse=' "$STUB/cx-args")
  [ "$(cxhooks "$hook")" \
    = "$(jq -cn --arg c "node '${code:-$SRC}/codex/guard.mjs' '$wt.settings' '$wt'" '[{matcher: "*", hooks: [{type: "command", command: $c, timeout: 600}]}]')" ] \
    || fail "Codex was not given the guard hook on every tool from the card's code (${code:-$SRC}): $hook"
  [ "$(head -n 1 "$STUB/cx-brief")" = '# Rules' ] && grep -q "^Conveyor card $c\. " "$STUB/cx-brief" && grep -qF 'body of 7' "$STUB/cx-brief" || fail "Codex was not given the card's prompt: $(head -c 300 "$STUB/cx-brief")"
  # Bug (#1980): session1() gave a Codex session the claude wait text (waittext() on the wrong CLI); Codex has no
  # background run that wakes it, so its brief keeps the header's wait loop and per-test limit.
  # fixed limit: the brief's own text, which the case looks for word for word
  grep -qF 'Check it every 3 to 4' "$STUB/cx-brief" && grep -qF 'each under `timeout 600`' "$STUB/cx-brief" && ! grep -qF 'run_in_background' "$STUB/cx-brief" \
    || fail "the Codex build brief does not hold the header's wait loop: $(grep -n 'minutes\|timeout' "$STUB/cx-brief")"
  [ "$(st 'select(.step == "build") | [.model, .effort, .tokens, .usage, .stats.turns, .stats.tools] | tojson')" \
    = '["cx-1","medium",{"claude":0,"codex":1090},{"input":1000,"write":0,"write1h":0,"read":4000,"output":90},3,{"command_execution":1,"file_change":1}]' ] \
    || fail "the build line: $(st 'select(.step == "build")')"
  [ ! -e "$STUB/sessions" ] || fail "Claude Code ran for a Codex model: $(cat "$STUB/sessions")"
  [ -z "$(find "$CODEX_HOME/sessions" -name 'rollout-*')" ] || fail "the session file Codex kept was left behind"
  [ "$(st 'select(.step == "landed") | .issue')" = 7 ] || fail "the card did not land: $(st '"\(.step) \(.reason)"')"
  [ "$(loop snapshot --fresh | jq -c '.modelSettings.builder | [.model, .effort, .agent, (.efforts | length)]')" = '["cx-1","medium","codex",5]' ] \
    || fail "the Board's builder settings are not Codex's: $(loop snapshot --fresh | jq -c .modelSettings.builder)"
}

# Bugs: a Codex build that `control stop` ends before its turn completed loses what it used so far (its running total,
# in the session file Codex keeps), or is read as a Claude stream; a Codex review stopped after thread.started and
# before any usage gets the fallback stopped line with no model, though the live file names it, so the Board cannot
# price it at the median of that model's reviews (estimate_rest()). stopped() is called as the loop calls it on a
# stop: card c2-8 a build whose output cxstart() opened (900 in, 100 cached, 8 out), c1-7 a review with no session file.
t_codexstop() {
  local c=$T/$CASE/cards
  setup '[]'; export CODEX_HOME=$T/$CASE/codex-home; mkdir -p "$c/c1-7" "$c/c2-8" "$CODEX_HOME/sessions/2026"
  jq -cn '({card: "c1-7", issue: 7, of: "review"}, {card: "c2-8", issue: 8, of: "build"})
    + {time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, sha: "", reason: "", step: "start", result: ""}' >> "$ST/cards.jsonl"
  echo '{"type":"thread.started","thread_id":"th-1"}' > "$c/c1-7.events"; cxstart th-2 900 100 8 > "$c/c2-8.out"
  echo '{"model":"cx-1"}' | tee "$c/c1-7.live" > "$c/c2-8.live"
  fx_in 'stopped c1-7 7 && stopped c2-8 8'; [ "$RC" = 0 ] || fail "stopped() exited $RC: $(cat "$T/$CASE/run.out")"
  [ "$(st 'select(.step == "build") | [.result, .model, .tokens.codex, .usage]' | jq -c .)" \
    = '["stopped","cx-1",808,{"input":800,"write":0,"write1h":0,"read":100,"output":8}]' ] \
    || fail "the stopped Codex build's spend is not recorded: $(st 'select(.step == "build")')"
  [ "$(st 'select(.step == "review") | [.result, .model, has("unread")]' | jq -c .)" = '["stopped","cx-1",true]' ] \
    || fail "the stopped Codex review's line, with events only thread.started and live file {\"model\":\"cx-1\"}, does not name its model: $(st 'select(.step == "review")')"
}

# Bugs: Codex runs outside the worktree, on another model or effort, without the card's prompt, with no sandbox, with
# /tmp or $TMPDIR taken out of the sandbox (the brief's background runs, `mktemp -d` in the engine's test runner and
# the default test slots folder then fail) or without the host's test slots folder writable (a test run takes no
# slot), without the guard hook or with hooks waiting on a trust prompt, or with a terminal for its commands
# (`write_stdin` then types a command into a running shell, and Codex runs no PreToolUse hook for it, so the command
# gets past every guard). Through that hook, run as Codex runs it (the command its arguments name, through a shell, the
# call on stdin): a command the Bash guardrails refuse runs, or is refused without the guard's message (Codex reads a
# refusal from exit 2 and stderr); a command they rewrite (an unbounded search) runs as written; one they allow is
# refused; a subagent is let through; apply_patch, Codex's file tool, goes unscreened. session() is called as card()
# calls it for a build, on the card's settings (cardsettings()): what Codex is given needs no loop run.
t_codexlaunch() {
  command -v node >/dev/null || fail "node is needed to run the guard hook as Codex would"
  cxsetup; fx_wt : b.txt one; local wt=$FXWT g
  # The host's own test slots folder, which is not under /tmp's default one.
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo "{\"testSlots\": 1, \"testSlotsDir\": \"$T/$CASE/slots\"}" > "$XDG_CONFIG_HOME/conveyor/host.json"
  # The calls, one a line: the tool and its input, as Codex names them. The test run asks for a larger heap than the
  # cap, which the guard refuses: one with no heap flag is run capped, not refused.
  jq -cn '["Bash", {command: "node --max-old-space-size=8192 --test a.test.js"}], ["Bash", {command: "rg two"}], ["Bash", {command: "cat a.txt"}], ["spawn_agent", {message: "x"}],
    ["apply_patch", {command: "*** Begin Patch\n*** Update File: a.txt\n@@\n-one\n+three\n*** End Patch"}],
    ["apply_patch", {command: "*** Begin Patch\n*** Add File: b.txt\n+x\n*** Add File: package.json\n+{\"dependencies\": {\"leftpad\": \"1.0.0\"}}\n*** End Patch"}]' > "$STUB/calls"
  cat > "$STUB/cx-cmd" <<'EOF'
cmd=$(python3 -I -c 'import sys, tomllib; print(tomllib.loads("h = " + sys.argv[1].split("=", 1)[1])["h"][0]["hooks"][0]["command"])' "$(grep '^hooks.PreToolUse=' "$STUB/cx-args")")
while IFS= read -r c; do
  jq -c --arg d "$PWD" '{session_id: "s1", cwd: $d, hook_event_name: "PreToolUse", tool_name: .[0], tool_input: .[1]}' <<<"$c" \
    | bash -c "$cmd" > "$STUB/o" 2> "$STUB/e"; rc=$?; echo "$(jq -r '.[0]' <<<"$c") rc=$rc out=$(cat "$STUB/o") err=$(head -n 1 "$STUB/e")" >> "$STUB/cx-guard"
done < "$STUB/calls"
echo two >> a.txt
echo '{"type":"thread.started","thread_id":"th-3"}'
echo '{"type":"turn.completed","usage":{"input_tokens":10,"cached_input_tokens":0,"output_tokens":1}}'
EOF
  fx_in 'cardsettings "$FXWT.settings" && session "$FXWT" "Build issue 7."'; [ "$RC" = 0 ] || fail "the Codex build session exited $RC: $(cat "$T/$CASE/run.out")"
  [ "$(grep -v '^hooks.PreToolUse=' "$STUB/cx-args")" = "$(printf '%s\n' exec --json -s workspace-write -c 'approvals_reviewer="auto_review"' -C "$wt" --add-dir "$T/$CASE/slots" --add-dir "$wt.briefs" -c 'notify=[]' -m cx-1 -c 'model_reasoning_effort="medium"' \
      -c 'web_search="disabled"' -c model_auto_compact_token_limit=240000 \
      --enable hooks --dangerously-bypass-hook-trust --disable unified_exec_tty -c -)" ] && [ "$(cat "$STUB/cx-pwd")" = "$wt" ] && [ "$(cat "$STUB/cx-brief")" = 'Build issue 7.' ] \
    || fail "Codex was not run on the model, in the worktree, writing in it, /tmp, \$TMPDIR, the test slots folder and the card's briefs folder, with hooks on, no terminal for its commands and the prompt: $(cat "$STUB/cx-args" "$STUB/cx-pwd" "$STUB/cx-brief")"
  # The hook is one TOML value (as Codex parses it): one PreToolUse hook on every tool, the guard hook on the card's settings.
  [ "$(cxhooks "$(grep '^hooks.PreToolUse=' "$STUB/cx-args")")" \
    = "$(jq -cn --arg c "node '$SRC/codex/guard.mjs' '$wt.settings' '$wt'" '[{matcher: "*", hooks: [{type: "command", command: $c, timeout: 600}]}]')" ] \
    || fail "Codex was not given the guard hook on every tool: $(grep '^hooks.PreToolUse=' "$STUB/cx-args")"
  g=$(cat "$STUB/cx-guard")
  grep -qx 'Bash rc=2 out= err=BLOCKED: Use node --max-old-space-size=4096 --test <file> and remove any larger heap flag.' <<<"$g" \
    || fail "the call Bash {command: node --max-old-space-size=8192 --test a.test.js} was not refused with the guard's message: $g"
  grep -qxF "Bash rc=0 out=$(jq -cn --arg c "( set -o pipefail; { 'rg' 'two' '$wt'; } 2>&1 | { head -n 200; cat >/dev/null; } )" \
      '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "allow", updatedInput: {command: $c}}}') err=" <<<"$g" \
    || fail "an unbounded search was not rewritten as the guard rewrites it: $g"
  grep -qx 'Bash rc=0 out= err=' <<<"$g" && grep -q '^spawn_agent rc=2 out= err=conveyor: the tool spawn_agent is not one a card session may use' <<<"$g" \
    || fail "an allowed command was refused, or a subagent let through: $g"
  grep -qx 'apply_patch rc=0 out= err=' <<<"$g" \
    && grep -qx "apply_patch rc=2 out= err=BLOCKED: adding a new dependency ('leftpad' in NEW file $wt/package.json) requires the owner's explicit approval first." <<<"$g" \
    || fail "apply_patch was not screened file by file: $g"
}

# The hook's fast path (unguarded, screen.mjs) and Serena's search tools. Bugs: an update_plan or view_image call no
# hook and no deny rule covers still spawns guard.sh; a view_image the deny rules cover, or an update_plan a hook's
# matcher names, is allowed unscreened; a Serena search tool is refused, or runs without the hooks that match it; a
# Serena tool that writes, or another server's tool, is let through; SERENAREAD that is missing, empty or on two lines
# in lib/serena.sh lets an MCP tool through. The hook is run directly, as Codex runs it, from a copy of the engine's
# codex/, opencode/, lib/serena.sh and lib/guardfail.sh (guard.sh's guardname()), so the case can change that line; a `bash` first on PATH counts each spawn of guard.sh.
t_codexfastpath() {
  command -v node >/dev/null || fail "node is needed to run the guard hook as Codex would"
  d=$T/$CASE; w=$d/wt; e=$d/eng; mkdir -p "$w/sub" "$d/bin" "$e/lib"
  cp -R "$SRC/codex" "$SRC/opencode" "$e/" && cp "$SRC/lib/serena.sh" "$SRC/lib/guardfail.sh" "$e/lib/" || fail "the engine copy could not be made"
  eval "$(grep '^SERENAREAD=' "$SRC/lib/serena.sh")" && [ "${#SERENAREAD[@]}" -gt 1 ] || fail "lib/serena.sh has no SERENAREAD of more than one tool"
  gsprep "$d" || fail "the refusing hook and the bash that counts guard.sh's runs could not be made in $d"
  jq -n --argjson b "$(gshook "$d" Bash)" '{permissions: {deny: ["Read(**/secret.txt)"]}, hooks: {PreToolUse: [$b]}}' > "$d/s.json"
  jq -n --argjson t "$(gshook "$d" 'TodoWrite|mcp__serena__find_symbol')" '{hooks: {PreToolUse: [$t]}}' > "$d/todo.json"
  jq -n --argjson r "$(gshook "$d" '.*')" '{hooks: {PreToolUse: [$r]}}' > "$d/regex.json"
  # <settings> <tool> <input>: one line, the settings' name, the call, the spawns of guard.sh, the exit and stderr's first line.
  call() {
    local n rc; n=$(wc -l < "$d/spawns")
    jq -cn --arg d "$w" --arg t "$2" --argjson i "$3" '{session_id: "s1", cwd: $d, hook_event_name: "PreToolUse", tool_name: $t, tool_input: $i}' \
      | (cd "$w" && PATH=$d/bin:$PATH node "$e/codex/guard.mjs" "$d/$1.json" "$w") > /dev/null 2> "$d/err"; rc=$?
    echo "$1 $2 $3 spawns $(($(wc -l < "$d/spawns") - n)) rc=$rc $(head -n 1 "$d/err")"
  }
  out=$(call s update_plan '{"plan":[{"step":"x","status":"pending"}]}'; call s view_image '{"path":"a.png"}'
    call s view_image '{"path":"sub/secret.txt"}'; call todo update_plan '{"plan":[]}'; call regex view_image '{"path":"a.png"}'
    for t in "${SERENAREAD[@]}"; do call s "mcp__serena__$t" '{"name_path":"f"}'; done; call todo mcp__serena__find_symbol '{"name_path":"f"}'
    call s mcp__serena__replace_symbol_body '{"name_path":"f","body":"x"}'; call s mcp__other__find_symbol '{"name_path":"f"}')
  grep -qxF 's update_plan {"plan":[{"step":"x","status":"pending"}]} spawns 0 rc=0 ' <<<"$out" && grep -qxF 's view_image {"path":"a.png"} spawns 0 rc=0 ' <<<"$out" \
    || fail "update_plan, or view_image {path: a.png}, which no hook and no deny rule of s.json covers, was refused or spawned guard.sh: $out"
  grep -qxF "s view_image {\"path\":\"sub/secret.txt\"} spawns 1 rc=2 conveyor: the card's settings deny Read(**/secret.txt): $w/sub/secret.txt is not to be read or written in a card session" <<<"$out" \
    && grep -qxF 'todo update_plan {"plan":[]} spawns 1 rc=2 hooked' <<<"$out" && grep -qxF 'regex view_image {"path":"a.png"} spawns 1 rc=2 hooked' <<<"$out" \
    || fail "view_image {path: sub/secret.txt} under s.json's Read(**/secret.txt), update_plan under todo.json's TodoWrite hook, or view_image under regex.json's .* hook, was not refused through guard.sh: $out"
  # Each of Serena's search tools, not the first one alone (Bug caught: a hook that reads one name of SERENAREAD).
  for t in "${SERENAREAD[@]}"; do grep -qxF "s mcp__serena__$t {\"name_path\":\"f\"} spawns 1 rc=0 " <<<"$out" || fail "mcp__serena__$t {name_path: f} was refused under s.json: $out"; done
  grep -qxF 'todo mcp__serena__find_symbol {"name_path":"f"} spawns 1 rc=2 hooked' <<<"$out" || fail "mcp__serena__find_symbol {name_path: f} was not refused by todo.json's hook on it: $out"
  grep -qF 's mcp__serena__replace_symbol_body {"name_path":"f","body":"x"} spawns 0 rc=2 conveyor: the tool mcp__serena__replace_symbol_body is not one a card session may use' <<<"$out" \
    && grep -qF 's mcp__other__find_symbol {"name_path":"f"} spawns 0 rc=2 conveyor: the tool mcp__other__find_symbol is not one a card session may use' <<<"$out" \
    || fail "mcp__serena__replace_symbol_body, or mcp__other__find_symbol, was let through: $out"
  # SERENAREAD as the hook cannot read it: no line, an empty list, two lines. The refusal names the line it rejects
  # (bug caught: one message for all three, with no line number, so a duplicate could not be found).
  grep -v '^SERENAREAD=' "$SRC/lib/serena.sh" > "$d/rest"; n=$(($(wc -l < "$d/rest") + 1))
  for v in "|no line sets it" "SERENAREAD=()|line $n is \"SERENAREAD=()\"" \
    $'SERENAREAD=(find_symbol)\nSERENAREAD=(replace_symbol_body)'"|lines $n and $((n + 1)) each set it"; do
    cp "$d/rest" "$e/lib/serena.sh"; [ -z "${v%|*}" ] || printf '%s\n' "${v%|*}" >> "$e/lib/serena.sh"
    o=$(call s mcp__serena__find_symbol '{"name_path":"f"}'); grep -qF "spawns 0 rc=2 conveyor: the list of Serena's search tools (one line SERENAREAD=(<tool> ...) in $e/lib/serena.sh) cannot be read (${v#*|})" <<<"$o" \
      || fail "with lib/serena.sh's SERENAREAD lines [${v%|*}], mcp__serena__find_symbol was not refused naming (${v#*|}): $o"
  done
}

# Bugs: a Codex build starts and runs unguarded with a Codex that cannot run hooks headless, or with the guard hook
# (CONVEYOR_CODEX_GUARD) missing; the card is blocked without saying why. Both refusals leave session1() by the one
# `cxready ... || { echo "$f"; return 1; }`, whose text card() records as the block reason: the loop run of one shows
# that record for both, and a direct session() call shows the other refusal fails with its own text.
t_codexnohooks() {
  cxsetup; echo 'echo two >> a.txt' > "$STUB/cx-cmd"
  # loop: the engine reads CONVEYOR_CODEX_GUARD at its start, and card() records the block: a session() call shows neither
  CONVEYOR_CODEX_GUARD=$T/$CASE/nosuch/guard.mjs loop run > "$STUB/log" 2>&1
  [ ! -e "$STUB/cx-args" ] && grep -qF "the Codex guard hook $T/$CASE/nosuch/guard.mjs (or opencode/screen.mjs or opencode/guard.sh beside it) is missing" <<<"$(st 'select(.step == "blocked") | .reason')" \
    || fail "Codex started with the guard hook missing, or the block does not say why: $(st 'select(.step == "blocked") | .reason')"
  fx_wt : b.txt one; echo '{}' > "$FXWT.settings"; : > "$STUB/cx-old"
  engine_once 'session "$FXWT" "Build issue 7."' > "$T/$CASE/old.out" 2>&1; local rc=$?
  [ "$rc" = 1 ] && [ ! -e "$STUB/cx-args" ] && grep -qF 'cannot run hooks in a headless session (its exec has no --dangerously-bypass-hook-trust): a Codex session would run without the command guards, so it does not start' "$T/$CASE/old.out" \
    || fail "a Codex that cannot run hooks headless started, or did not fail (exit $rc) saying why: $(cat "$T/$CASE/old.out")"
}

# Bugs: with Codex builder models allowed, a Claude build is launched otherwise than before (its arguments, its
# settings, its effort), or is run by Codex; its line is read as a Codex session's. session() is called as card()
# calls it for a build: its fields are the build line's.
t_codexclaude() {
  cxsetup; fx_wt : b.txt one; seatset model m
  fx_in 'echo "{}" > "$FXWT.settings"; session "$FXWT" "Build issue 7."'; [ "$RC" = 0 ] || fail "the Claude build session exited $RC: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/sessions")" = "-p --model m --effort medium --permission-mode bypassPermissions --disallowedTools Agent,ScheduleWakeup,CronCreate,CronDelete,CronList,Monitor,RemoteTrigger,PushNotification,SendMessage,ListAgents,Workflow,NotebookEdit --setting-sources  --strict-mcp-config --settings $FXWT.settings --output-format stream-json --verbose" ] \
    || fail "the Claude build was not launched as before: $(cat "$STUB/sessions")"
  [ ! -e "$STUB/cx-args" ] || fail "Codex ran the Claude build: $(cat "$STUB/cx-args")"
  [ "$(tail -n 1 "$T/$CASE/run.out" | jq -c '[.model, .effort, .tokens, .usage]')" = '["m","medium",{"claude":35},{"input":10,"write":20,"write1h":0,"read":999,"output":5}]' ] \
    || fail "the Claude build's fields: $(cat "$T/$CASE/run.out")"
}

# Bugs: Claude's weekly limit holds back a card whose builder is Codex (with a Codex reviewer, no Claude session runs);
# or, the other way, it stops holding back a Claude builder's card. The loop's state is read as each turn of the loop
# reads it before a pick (lib/run.sh: state() of the guard's reading, guardread() ask), on each builder seat.
t_codexlimit() {
  cxsetup; tune '.tunables.limitTtl = 0'; export CONVEYOR_LIMIT_CMD='echo "{\"seven_day\":{\"utilization\":95}}"'
  loop control guard 90 >/dev/null; local turn='c=$(cat "$CONTROL") && state "$c" "$(guardread "$c" ask | jq -r ".pct // empty")"'
  seatset model m; [ "$(engine_once "$turn" 2>&1)" = 'paused by guard' ] || fail "a Claude builder's card was not held at the limit: $(engine_once "$turn" 2>&1)"
  seatset model cx-1; [ "$(engine_once "$turn" 2>&1)" = running ] || fail "Claude's limit held back the Codex builder's card: $(engine_once "$turn" 2>&1)"
}

# Bug: a Codex build the API refused (in Codex's own words, "exceeded retry limit, last status: 429") was read as
# Claude's stream, so as no API error: the card blocked at once, nothing was marked, and the loop went on picking cards
# into the outage. It runs again, as a Claude session does, and the refused try's tokens are on its line. session() is
# called as card() calls it for a build: its fields are the build line's, and its exit 0 lets the card go on.
t_codexapi() {
  cxsetup; tune '.tunables.apiPause = 0.1'; echo 1 > "$STUB/refuse"; fx_wt : b.txt one
  # shellcheck disable=SC2016
  printf '%s\n' 'echo x >> "$STUB/cx-tries"; n=$(cat "$STUB/refuse"); echo "{\"type\":\"thread.started\",\"thread_id\":\"th-5\"}"' \
    '[ "$n" -le 0 ] || { echo 0 > "$STUB/refuse"; echo "{\"type\":\"error\",\"message\":\"exceeded retry limit, last status: 429 Too Many Requests\"}"' \
    '  echo "{\"type\":\"turn.failed\",\"error\":{\"message\":\"exceeded retry limit, last status: 429 Too Many Requests\"}}"; exit 1; }' \
    'echo two >> a.txt; echo "{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":10,\"cached_input_tokens\":0,\"output_tokens\":1}}"' > "$STUB/cx-cmd"
  fx_in 'echo "{}" > "$FXWT.settings"; session "$FXWT" "Build issue 7."'
  [ "$(wc -l < "$STUB/cx-tries")" = 2 ] && [ "$RC" = 0 ] \
    || fail "a Codex build the API refused once was not run again to a good end: $(wc -l < "$STUB/cx-tries") tries, exit $RC, $(cat "$T/$CASE/run.out")"
  jq -e numbers "$ST/apierror" >/dev/null 2>&1 || fail "a Codex build the API refused marked no API error"
  [ "$(tail -n 1 "$T/$CASE/run.out" | jq -c .tokens)" = '{"codex":11}' ] || fail "the build's fields: $(cat "$T/$CASE/run.out")"
}
# Bug: a Codex build the API refused at all 5 tries failed with the last 60 lines of Codex's error words below its
# reason, and block() posts that tail in the issue's GitHub comment: a password in a URL of them went public. The
# reason names the status alone; Codex's words stay in the card's files, on stdout and on stderr alike. Bug too: its
# stderr ending "; its events are kept in <URL>" was read by keptnote() as a review's kept events file, and the URL
# went into the reason's first line.
t_codexapiwords() {
  cxsetup; tune '.tunables.apiPause = 0.02'; fx_wt : b.txt one
  # shellcheck disable=SC2016 # expanded in the codex stub
  printf '%s\n' 'echo x >> "$STUB/cx-tries"; echo "{\"type\":\"thread.started\",\"thread_id\":\"th-7\"}"' \
    'echo "{\"type\":\"error\",\"message\":\"exceeded retry limit, last status: 429 Too Many Requests at https://demo:pw123@example.com/\"}"' \
    'echo "API Error: 429; its events are kept in https://demo:pw123@example.com/" >&2; exit 1' > "$STUB/cx-cmd"
  fx_in 'echo "{}" > "$FXWT.settings"; session "$FXWT" "Build the issue."; echo "rc=$?"'
  [ "$(wc -l < "$STUB/cx-tries")" = 5 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = rc=1 ] \
    && grep -q '^the model API refused (429) at each of 5 tries' <<<"$(head -n 1 "$T/$CASE/run.out")" \
    || fail "a Codex build the API kept refusing did not fail after 5 tries naming the status: $(wc -l < "$STUB/cx-tries") tries, $(cat "$T/$CASE/run.out")"
  ! grep -qE 'pw123|example\.com|exceeded retry limit' "$T/$CASE/run.out" || fail "the refused Codex build's reason holds Codex's words: $(cat "$T/$CASE/run.out")"
}
# Bug: a Codex build whose subscription login failed, and that the API then refused through the fallback proxy at
# all 5 tries, kept the words below bothsaid()'s first line (Codex's own, from both routes) on its reason, which
# block() posts to GitHub. The reason keeps the login's cause from that first line and no word of Codex's. session1()
# is a stub that answers as two such routes do, not the real proxy fallback: only apitries()'s reason is under test here.
t_codexapiproxy() {
  cxsetup; tune '.tunables.apiPause = 0.02'; fx_wt : b.txt one
  # shellcheck disable=SC2016 # expanded in the engine shell (fx_in)
  fx_in 'session1() { echo x >> "$STUB/cx-tries"; : > "$1.out.codex"; echo "{\"step\":\"build\",\"sec\":1}" > "$1.spent"; : > "$1.err"
      echo "{\"type\":\"error\",\"message\":\"exceeded retry limit, last status: 429 Too Many Requests\"}" > "$1.out"
      printf "%s\n" "on the subscription login, the Codex sign-in expired (exit 1): run codex login; through the proxy, session failed (exit 1)" \
        "token expired at https://demo:pw123@example.com/" "API Error: 429; its events are kept in https://demo:pw123@example.com/"; return 1; }
    apitries "$FXWT" build "$FXWT.out" session1 "$FXWT" "Build the issue." build builder; echo "rc=$?"'
  [ "$(wc -l < "$STUB/cx-tries")" = 5 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = rc=1 ] \
    && grep -q '^the model API refused (429) at each of 5 tries, .*, through the proxy; on the subscription login, the Codex sign-in expired (exit 1)' <<<"$(head -n 1 "$T/$CASE/run.out")" \
    || fail "a Codex build refused through the proxy did not fail after 5 tries naming the status and the login's cause: $(wc -l < "$STUB/cx-tries") tries, $(cat "$T/$CASE/run.out")"
  ! grep -qE 'pw123|example\.com|token expired' "$T/$CASE/run.out" || fail "the Codex build refused through the proxy holds Codex's words in its reason: $(cat "$T/$CASE/run.out")"
}
# Bug: apitries() read the builder seat once, before the first try. A Claude build the API refused 4 times, its seat
# moved to Codex (`control model`) in the wait before the fifth try, ran that try on Codex, but its words were read as
# Claude's: with no result event the reason took Codex's stderr, and block() posts the reason on GitHub. The reason
# of the fifth refusal names the status alone.
t_codexapiswitch() {
  cxsetup; tune '.tunables.apiPause = 0.02'; fx_wt : b.txt one; seatset model m
  # shellcheck disable=SC2016 # expanded in the claude stub
  echo 'echo x >> "$STUB/cl-tries"; echo "{\"type\":\"result\",\"is_error\":true,\"result\":\"API Error: 529 Overloaded\",\"usage\":{\"input_tokens\":3,\"output_tokens\":1}}"; exit 1' > "$STUB/build"
  # shellcheck disable=SC2016 # expanded in the codex stub
  echo 'echo x >> "$STUB/cx-tries"; echo "API Error: 429 https://demo:pw123@example.com/" >&2; exit 1' > "$STUB/cx-cmd"
  # shellcheck disable=SC2016 # expanded in the engine shell (fx_in)
  local moved='sleep() { [ "${FUNCNAME[1]}" != apitries ] || [ "$try" != 4 ] || { jq ".model.model = \"cx-1\"" "$CONTROL" > "$CONTROL.new" && mv "$CONTROL.new" "$CONTROL"; }; command sleep "$@"; }; ' # sleep: the engine's wait before the fifth try, which moves the seat as `control model codex` does
  # shellcheck disable=SC2016 # expanded in the engine shell (fx_in)
  fx_in "$moved"'echo "{}" > "$FXWT.settings"; session "$FXWT" "Build the issue."; echo "rc=$?"'
  [ "$(wc -l < "$STUB/cl-tries")" = 4 ] && [ "$(wc -l < "$STUB/cx-tries")" = 1 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = rc=1 ] \
    && grep -q '^the model API refused (429) at each of 5 tries' <<<"$(head -n 1 "$T/$CASE/run.out")" \
    || fail "a Claude build moved to Codex before its fifth refused try did not run 4 Claude tries, 1 Codex try and fail naming the status: $(wc -l < "$STUB/cl-tries") and $(wc -l < "$STUB/cx-tries") tries, $(cat "$T/$CASE/run.out")"
  ! grep -qE 'pw123|example\.com' "$T/$CASE/run.out" || fail "the fifth refusal, on Codex, put Codex's words in the reason: $(cat "$T/$CASE/run.out")"
}

# Bug (#495): a build that changes nothing and leaves no reply was blocked as "nothing to review", with no word that it
# said nothing and no sign of what went wrong. Its reason says it left no reply and names the kept folder, and the end
# of its error output is the line's tail. A Codex turn that completes with no agent_message is such a session.
# session() and then nochange() are called as card() calls them for a build that made no change.
t_codexnoreply() {
  cxsetup; fx_wt : b.txt one; local c=c7
  printf '%s\n' 'echo "{\"type\":\"thread.started\",\"thread_id\":\"th-6\"}"' 'echo "early warning" >&2; echo "model stream closed early" >&2' \
    'echo "{\"type\":\"turn.completed\",\"usage\":{\"input_tokens\":10,\"cached_input_tokens\":0,\"output_tokens\":1}}"' > "$STUB/cx-cmd"
  fx_in 'echo "{}" > "$FXWT.settings"; session "$FXWT" brief > /dev/null && nochange c7 7 "$FXWT" brief'
  [ "$(st 'select(.issue == 7 and .step == "blocked") | .reason')" = "the session made no change, so there is nothing to review. Its session's output and errors are kept in kept/$c/. The session ended well (exit 0) but left no reply." ] \
    || fail "the no-reply build was not blocked saying it left no reply: $(st 'select(.issue == 7) | [.step, .reason] | join(" ")')"
  [ "$(st 'select(.issue == 7 and .step == "blocked") | .tail')" = $'early warning\nmodel stream closed early' ] \
    || fail "the blocked line's tail is not the session's error output: $(st 'select(.issue == 7 and .step == "blocked") | .tail')"
  grep -q 'model stream closed early' "$ST/kept/$c/$c.err" && [ -s "$ST/kept/$c/$c.out" ] || fail "the session's output and errors are not in kept/$c/: $(ls "$ST/kept/$c" 2>&1)"
}

# A Codex home of the case's own whose config.toml, with <toml> given, holds it (none without); and a codex on PATH
# that keeps the arguments of its last call, one a line, in $STUB/mcp-args, then runs the shared stub.
mcpsetup() { # [toml]
  setup "[$(issue 7 2026-01-01)]"; mkdir -p "$T/$CASE/bin" "$T/$CASE/cards"
  export CODEX_HOME=$T/$CASE/mcp-home; mkdir -p "$CODEX_HOME"; [ -z "${1:-}" ] || printf '%s\n' "$1" > "$CODEX_HOME/config.toml"
  # stub: the shared stub reads and drops its arguments; this one keeps them for the case
  printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\n" "$@" > "$STUB/mcp-args"' 'exec "$STUB/codex" "$@"' > "$T/$CASE/bin/codex"
  chmod +x "$T/$CASE/bin/codex"; export PATH=$T/$CASE/bin:$PATH
}
# Each header in a form TOML allows: a comment after it, spaces inside its brackets, a quoted name, both parts quoted
# (bug: ["mcp_servers".'web'] kept its server on).
MCPTOML=$'model = "x"\n[mcp_servers.serena] # local\ncommand = "serena"\n[ mcp_servers."node_repl" ]\ncommand = "/opt/node_repl"\n[mcp_servers.node_repl.env]\nA = "1"\n["mcp_servers".\'web\']\nurl = "https://example.com/mcp"'
# mcpcheck <what ran> <name>[:<stand-in>]...: its last codex call (or CODEX_PX, in $STUB/mcp-args) turned off each
# <name>, sorted, each with -c, after its <stand-in> setting (command="true") when one is given, and nothing else of
# mcp_servers.
mcpcheck() {
  local w=$1 n a want='' off=''; shift
  for n in "$@"; do
    for a in ${n#"${n%%:*}"} enabled=false; do a=mcp_servers.${n%%:*}.${a#:}; want+=$a$'\n'; off+=" -c $a"; done
  done
  [ "$(grep '^mcp_servers' "$STUB/mcp-args")" = "${want%$'\n'}" ] && [[ " $(tr '\n' ' ' < "$STUB/mcp-args")" == *"$off "* ]] \
    || fail "$w, with a Codex config.toml of the servers serena ('# local' after its header), node_repl (quoted, spaced) and web (both parts quoted) and node_repl's env sub-table, did not start codex with${off} alone: $(tr '\n' ' ' < "$STUB/mcp-args") $(cat "$T/$CASE/run.out")"
}
# Bug (#2161): only the Codex builder turned web search off; a Codex review, judge and pick question searched the web
# while it read a diff or the queued issues (slower, a different answer each time, and queries out of the host). Bug
# too: a Codex review or judge passed no compaction limit, so it compacted only at Codex's model default and sent an
# ever larger prompt on each request. argcheck <what ran> <setting>...: its last codex call had -c <setting> for each;
# t_codexmcpnone and t_codexmcpjudge give it web_search="disabled" for a review, a judge and a pick question, and
# model_auto_compact_token_limit=240000 for a review and judge, as a build has (t_codexlaunch).
argcheck() {
  local s; for s in "${@:2}"; do [[ $'\n'"$(cat "$STUB/mcp-args" 2>/dev/null)"$'\n' == *$'\n-c\n'"$s"$'\n'* ]] \
    || fail "$1 did not start codex with -c $s: $(tr '\n' ' ' < "$STUB/mcp-args" 2>&1) $(cat "$T/$CASE/run.out")"; done
}
CXNOWEB='web_search="disabled"' CXCOMPACT=model_auto_compact_token_limit=240000
# Bug: the route, seat and pick calls started read-only Codex without its automatic approval reviewer.
CXREVIEWER='approvals_reviewer="auto_review"'
# Bug (#1824): a Codex review loaded every MCP server of the user's Codex config (a slow or broken one held up each
# review), as Codex has no --strict-mcp-config. Each server the config names is turned off, also with a comment after
# its header (bug: such a server stayed on), a sub-table is no server, and a project config there but unreadable (a
# folder here) is named in the log. The route check (doctor's) turns them off too.
t_codexmcpoff() {
  mcpsetup "$MCPTOML"
  engine_once 'w=$CARDS/c7-7 && git -C "$MAIN" worktree add -q --detach "$w" && mkdir -p "$w/.codex/config.toml" && codexreview "$w" brief instructions m low' > "$T/$CASE/run.out" 2>&1
  mcpcheck "codexreview <worktree> brief instructions m low" node_repl serena web
  grep -qxF "codex config not read: $T/$CASE/cards/c7-7/.codex/config.toml" "$T/$CASE/run.out" \
    || fail "a review whose worktree's .codex/config.toml cannot be read (a folder) did not log it: $(cat "$T/$CASE/run.out")"
  rm -f "$STUB/mcp-args"
  engine_once 'routecall codex ""' > "$T/$CASE/run.out" 2>&1
  mcpcheck 'routecall codex ""' node_repl serena web
  argcheck 'routecall codex ""' "$CXREVIEWER"
  rm -f "$STUB/mcp-args"
  engine_once 'startcheck "{\"seat\":\"builder\",\"cli\":\"codex\",\"model\":\"m\",\"account\":\"\"}"' > "$T/$CASE/run.out" 2>&1
  argcheck 'startcheck on Codex' "$CXREVIEWER"
}
# Bug (#1824): with no Codex config file, a session must get no mcp_servers setting (and no log line).
t_codexmcpnone() {
  mcpsetup
  fx_in 'w=$CARDS/c7-7 && git -C "$MAIN" worktree add -q --detach "$w" && codexreview "$w" brief instructions m low'
  [ -s "$STUB/mcp-args" ] && ! grep -q 'mcp_servers\|codex config not read' "$STUB/mcp-args" "$T/$CASE/run.out" \
    || fail "codexreview with no Codex config.toml started codex with an mcp_servers setting, or none ran: $(tr '\n' ' ' < "$STUB/mcp-args" 2>&1) $(cat "$T/$CASE/run.out")"
  argcheck "codexreview <worktree> brief instructions m low" "$CXNOWEB" "$CXCOMPACT"
}
# Bug (#1824): as t_codexmcpoff, for the review's judge (judgecall()) and the pick's judge (askmodel()) on Codex; the
# judge's worktree has its own .codex/config.toml, whose servers (proj, and pweb with a url) are turned off too (bug: a
# readable project config's servers stayed on), and whose env sub-table, with a url in it, is no server. Codex reads
# that file only in a project it trusts, and does not start when a setting makes a server with no command or url
# (invalid transport), so each project-only server gets a stand-in of its own kind (bug: enabled=false alone stopped
# Codex in a fresh worktree). The stub cannot show Codex's refusal; the arguments that prevent it are checked.
t_codexmcpjudge() {
  mcpsetup "$MCPTOML"; tune '.models.allowed["codex-builder"] = ["cx-1"]'
  engine_once 'w=$CARDS/c7-7 && git -C "$MAIN" worktree add -q --detach "$w" && mkdir -p "$w/.codex" && printf "%s\n" "[mcp_servers.proj]" "command = \"p\"" "[mcp_servers.proj.env]" "url = \"e\"" "[mcp_servers.pweb]" "url = \"https://example.com/p\"" > "$w/.codex/config.toml" \
    && CALLSEAT="{\"agent\":\"codex\",\"model\":\"x\",\"effort\":\"low\"}" judgecall "$w" instructions findings' > "$T/$CASE/run.out" 2>&1
  mcpcheck "judgecall <worktree with .codex/config.toml of the servers proj and pweb> instructions findings, on Codex model x" \
    node_repl 'proj:command="true"' 'pweb:url="http://127.0.0.1:9"' serena web
  argcheck "judgecall <worktree> instructions findings, on Codex model x" "$CXNOWEB" "$CXCOMPACT"
  echo '{"ok":1}' > "$STUB/codex-answer"; seatset model cx-1; rm -f "$STUB/mcp-args"
  engine_once 'd=$(mktemp -d) && askmodel "$d" 60 low "" question' > "$T/$CASE/run.out" 2>&1
  mcpcheck 'askmodel <folder> 60 low "" question, on the Codex builder cx-1' node_repl serena web
  argcheck 'askmodel <folder> 60 low "" question, on the Codex builder cx-1' "$CXNOWEB" "$CXREVIEWER"
}
# Bug (#1824): a session through the Codex proxy (codexProxy, kind proxy) keeps the proxy's provider settings and gets
# the same MCP shutoff after them (bug: the proxy route could drop it while every login-route case passed).
t_codexmcpproxy() {
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && jq -n '{codexProxy: {kind: "proxy", baseUrl: "http://127.0.0.1:9/v1", roles: {reviewer: "proxy"}}}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  mcpsetup "$MCPTOML"
  fx_in 'cd "$(mktemp -d)" && PROXY_ROLE=reviewer codexargs && printf "%s\n" "${CODEX_PX[@]}" > "$STUB/mcp-args"'
  grep -qxF "model_provider=\"conveyor-proxy\"" "$STUB/mcp-args" || fail "PROXY_ROLE=reviewer codexargs, with codexProxy of kind proxy for the reviewer, gave no proxy provider: $(tr '\n' ' ' < "$STUB/mcp-args") $(cat "$T/$CASE/run.out")"
  mcpcheck 'PROXY_ROLE=reviewer codexargs (codexProxy of kind proxy for the reviewer)' node_repl serena web
}
# As mcpsetup, with a codex on PATH that, as a Codex of today does, lists --ignore-user-config and --ignore-rules in its
# exec --help and prints $STUB/features as its `features list`; each call of those two adds a line to $STUB/caps-calls.
# Its features list fails when $CODEX_HOME has a config.toml, as Codex's does on one it cannot load.
isosetup() { # [toml]
  mcpsetup "${1:-}"
  local s=('#!/usr/bin/env bash' 'case "${1:-} ${2:-}" in'
    '  "exec --help") echo help >> "$STUB/caps-calls"; printf "      %s\n" --dangerously-bypass-hook-trust --ignore-user-config --ignore-rules; exit 0 ;;'
    '  "features list") echo features >> "$STUB/caps-calls"; [ ! -e "$CODEX_HOME/config.toml" ] || { echo "error loading config.toml" >&2; exit 1; }; cat "$STUB/features"; exit 0 ;;'
    'esac' 'printf "%s\n" "$@" > "$STUB/mcp-args"' 'exec "$STUB/codex" "$@"')
  # stub: the shared stub's exec --help is an older Codex's, with neither option, and it has no features list
  printf '%s\n' "${s[@]}" > "$T/$CASE/bin/codex"
}
# Bug (#2162): a Codex review read the host user's $CODEX_HOME/config.toml: its notify hook ran on each card's turns, and
# its plugins, skills and provider came with it. A Codex that can reads none of it (--ignore-user-config,
# --ignore-rules, no notify, plugins and skill_search off), gives the model no skill of the host's (Codex still finds
# $HOME/.agents/skills with --ignore-user-config), reads its features with none of the user's config (bug: a
# config.toml it could not load made features list fail, and plugins stayed on), its login route keeps a 60 s stream idle limit (the
# built-in provider waits 300 s), only the project's servers get stand-ins (the home file's are not read, so turning
# them off would name servers with no command, and Codex would not start), and Serena's settings, by the rule Serena,
# still come after all of it (bug: an earlier setting would turn Serena off again).
t_codexiso() {
  isosetup "$MCPTOML"; printf '%s\n' 'plugins       stable  true' 'skill_search  stable  true' 'apps  stable  true' > "$STUB/features"
  jq -c '.rules.serena = ["review"]' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  printf '%s\n' '#!/usr/bin/env bash' '[ "$*" != "start-mcp-server --help" ] || echo "  --agent-interface [tools|repl]"' > "$T/$CASE/bin/serena"; chmod +x "$T/$CASE/bin/serena"
  fx_in 'w=$CARDS/c7-7 && git -C "$MAIN" worktree add -q --detach "$w" && mkdir -p "$w/.codex" && printf "%s\n" "[mcp_servers.proj]" "command = \"p\"" > "$w/.codex/config.toml" && codexreview "$w" brief instructions m low'
  local a; a=" $(tr '\n' ' ' < "$STUB/mcp-args" 2>/dev/null)"
  [[ $a == *' -c notify=[] --ignore-user-config --ignore-rules --disable plugins --disable skill_search -c skills.include_instructions=false -c skills.bundled.enabled=false -c model_provider="conveyor-openai" -c model_providers.conveyor-openai={name = "OpenAI", wire_api = "responses", requires_openai_auth = true, stream_idle_timeout_ms = 60000} -c mcp_servers.proj.command="true" -c mcp_servers.proj.enabled=false -c mcp_servers.serena.command="'"$T/$CASE/bin/serena"'" -c mcp_servers.serena.args='* ]] \
    && [[ $a == *' -c mcp_servers.serena.enabled=true -m m '* ]] && [[ $a != *node_repl* && $a != *mcp_servers.web* ]] \
    || fail "codexreview <worktree with .codex/config.toml of the server proj> brief instructions m low, on a Codex with --ignore-user-config, --ignore-rules and the features plugins and skill_search, and the rule Serena on review, did not start codex apart from the user's config, on a 60 s stream idle limit, with proj off and Serena on after it: $a $(cat "$T/$CASE/run.out")"
}
# Bug (#2162): the Codex check ran once a session, and a feature Codex has removed or does not list was still given to
# --disable (Codex refuses an unknown feature, so the session would not start). Sessions read the Codex once, each in
# a subshell of its own as a review, build and judge run (bug: each subshell read it again); a Codex updated in place,
# behind the link on PATH, is read again; on the proxy route the proxy's provider keeps a 60 s stream idle limit and
# gets no login provider of the engine's.
t_codexisocache() {
  isosetup; printf '%s\n' 'plugins  removed  false' 'skill_search_v2  stable  true' > "$STUB/features"
  mv "$T/$CASE/bin/codex" "$T/$CASE/codex-real" && ln -s "$T/$CASE/codex-real" "$T/$CASE/bin/codex"
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && jq -n '{codexProxy: {kind: "proxy", baseUrl: "http://127.0.0.1:9/v1", roles: {builder: "subscription", reviewer: "proxy"}}}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  fx_in 'cd "$(mktemp -d)" && (codexargs) && (codexargs) && codexargs && echo "${CODEX_PX[*]}" && touch -t 200101010000 "$T/$CASE/codex-real" && PROXY_ROLE=reviewer codexargs && echo "${CODEX_PX[*]}"'
  [ "$(tr '\n' ' ' < "$STUB/caps-calls")" = 'help features help features ' ] \
    || fail "codexargs in two subshells and then once, then once after the file the codex link leads to changed, did not read exec --help and features list once each time: $(cat "$STUB/caps-calls") $(cat "$T/$CASE/run.out")"
  [ "$(sed -n 1p "$T/$CASE/run.out")" = '-c notify=[] --ignore-user-config --ignore-rules -c skills.include_instructions=false -c skills.bundled.enabled=false -c model_provider="conveyor-openai" -c model_providers.conveyor-openai={name = "OpenAI", wire_api = "responses", requires_openai_auth = true, stream_idle_timeout_ms = 60000}' ] \
    || fail "codexargs, on a Codex whose features list has plugins removed and no skill_search, gave other settings: $(cat "$T/$CASE/run.out")"
  [ "$(sed -n 2p "$T/$CASE/run.out")" = '-c model_provider="conveyor-proxy" -c model_providers.conveyor-proxy={name = "conveyor-proxy", base_url = "http://127.0.0.1:9/v1", env_key = "CONVEYOR_PROXY_NOKEY", wire_api = "responses", stream_idle_timeout_ms = 60000} -c notify=[] --ignore-user-config --ignore-rules -c skills.include_instructions=false -c skills.bundled.enabled=false' ] \
    || fail "PROXY_ROLE=reviewer codexargs, with codexProxy of kind proxy for the reviewer, did not keep the proxy's provider with a 60 s stream idle limit alone: $(cat "$T/$CASE/run.out")"
}
# Bug (#2162): a Codex that reads no config.toml in a session runs on its own login there, while model resolution
# (codexmodel()) and doctor's routes (routes()) still took the provider that file names (codexproxy()): a reviewer's
# family name resolved on the proxy's model list and doctor named that proxy, for sessions that never reach it.
t_codexisoprov() {
  isosetup $'model_provider = "px"\n[model_providers.px]\nbase_url = "http://127.0.0.1:9/v1"\nenv_key = "PX_KEY"'
  fx_in 'codexproxy; echo "rc=$?"'
  [ "$(cat "$T/$CASE/run.out")" = rc=0 ] \
    || fail "codexproxy, on a Codex with --ignore-user-config and a config.toml naming the provider px at http://127.0.0.1:9/v1, named a provider: $(cat "$T/$CASE/run.out")"
}
# Bug (#2162): an older Codex has no --ignore-user-config (or no --ignore-rules) and refuses it, so a session there
# must start as before: each server of the user's config off (codexmcpoff()), the notify hook off, and no option or
# provider it cannot take.
t_codexisoold() {
  mcpsetup "$MCPTOML"
  engine_once 'cd "$(mktemp -d)" && codexargs && printf "%s\n" "${CODEX_PX[@]}" > "$STUB/mcp-args"' > "$T/$CASE/run.out" 2>&1
  mcpcheck 'codexargs, on a Codex whose exec --help has no --ignore-user-config' node_repl serena web
  local a; a=" $(tr '\n' ' ' < "$STUB/mcp-args") "
  [[ $a == ' -c notify=[] '* && $a != *--ignore-* && $a != *--disable* && $a != *model_provider* ]] \
    || fail "codexargs, on a Codex whose exec --help has no --ignore-user-config, gave an option it cannot take or no notify=[]: $a"
  # stub: a Codex with --ignore-user-config alone, which would still run the user's .rules files
  printf '%s\n' '#!/usr/bin/env bash' '[ "$*" != "exec --help" ] || { echo "      --ignore-user-config"; exit 0; }' 'exec "$STUB/codex" "$@"' > "$T/$CASE/bin/codex"
  engine_once 'cd "$(mktemp -d)" && codexargs && printf "%s\n" "${CODEX_PX[@]}" > "$STUB/mcp-args"' > "$T/$CASE/run.out" 2>&1
  mcpcheck 'codexargs, on a Codex whose exec --help has --ignore-user-config and no --ignore-rules' node_repl serena web
}
# The answers of a Codex judge with --output-schema: an accept with its cost, a decline with a null cost (the strict
# form's optional field) and an outside one, with spaces to fold.
CXDECISIONS='{"decisions":[{"n":1,"decision":"ACCEPT","effect":"harm","reason":"a real   bug","cost":"none"},{"n":2,"decision":"DECLINE","decline_kind":"claim wrong","reason":"the line is not there","cost":null},{"n":3,"decision":"OUTSIDE","effect":"cleanup","reason":"older code","cost":null}]}'
# schemacheck <what ran> <path> <want>: the last codex call had --output-schema <path> (<want> yes) or no --output-schema (no).
schemacheck() {
  local a; a=$'\n'"$(cat "$STUB/mcp-args" 2>/dev/null)"$'\n'
  if [ "$3" = yes ]; then [[ $a == *$'\n--output-schema\n'"$2"$'\n'* ]] || fail "$1 did not start codex with --output-schema $2: $(tr '\n' ' ' <<<"$a") $(cat "$T/$CASE/run.out")"
  else [[ $a != *--output-schema* ]] || fail "$1 started codex with --output-schema: $(tr '\n' ' ' <<<"$a") $(cat "$T/$CASE/run.out")"; fi
}
# Bug (#2163): a Codex judge answered in free text that could drift, and findings were left undecided. On a Codex whose
# exec --help lists --output-schema, the review's judge gets the judge's schema in the strict form Codex asks for (each
# property required: else the API refuses it), from a file gone after the call, and its JSON answer becomes the exact
# F<n> lines judged() reads; a plain-text answer stays as it is; a judge of another step (its own answer form) gets no
# schema; a read of the same Codex an earlier engine kept, before it read --output-schema, is read again (bug: the
# kept read would turn the schema off until Codex is updated). askmodel() gives a caller's schema the same way, and
# none to a caller that gives none.
t_codexjudgeschema() {
  mcpsetup; tune '.models.allowed["codex-builder"] = ["cx-1"]'
  local s=('#!/usr/bin/env bash' '[ "${1:-} ${2:-}" != "exec --help" ] || { echo "      --output-schema <FILE>"; exit 0; }'
    'printf "%s\n" "$@" > "$STUB/mcp-args"; p=; for a in "$@"; do [ "$p" != --output-schema ] || cp "$a" "$STUB/schema-seen"; p=$a; done' 'exec "$STUB/codex" "$@"')
  # stub: the shared stub's exec --help has no --output-schema, and it keeps no copy of the schema file it is given
  printf '%s\n' "${s[@]}" > "$T/$CASE/bin/codex"
  local w=$T/$CASE/cards/c7-7 j='CALLSEAT="{\"agent\":\"codex\",\"model\":\"x\",\"effort\":\"low\"}" judgecall "$CARDS/c7-7" instructions findings >/dev/null'
  printf '%s' "$CXDECISIONS" > "$STUB/codex-answer"
  engine_once 'printf "%s\n\n" "$(p_filekey "$(p_realpath "$(type -P codex)")")" > "${STATE%/*}/codexcaps" && git -C "$MAIN" worktree add -q --detach "$CARDS/c7-7" && '"$j" > "$T/$CASE/run.out" 2>&1
  schemacheck "judgecall <worktree> instructions findings (a kept read of this codex with no caps2 in its key)" "$w.rv/judge.schema.json" yes
  jq -e '[.. | objects | select(.properties | type == "object") | .required == (.properties | keys_unsorted)] | all and length == 4' "$STUB/schema-seen" >/dev/null \
    && [ "$(jq -c '.properties.decisions.items.anyOf | map(.properties.cost.type)' "$STUB/schema-seen")" = '["string",["string","null"],["string","null"]]' ] \
    || fail "judgecall on Codex gave a schema where an object does not require each of its properties, or an optional cost may not be null: $(cat "$STUB/schema-seen" 2>&1)"
  # Bug: an optional heal (an enum) was made nullable by type alone, so its enum still refused null and the judge had
  # to name a heal for every ACCEPT and OUTSIDE, also one that is not self-heals.
  [ "$(jq -c '.properties.decisions.items.anyOf | map(.properties.heal.enum // [] | index(null) != null)' "$STUB/schema-seen")" = '[true,false,true]' ] \
    || fail "judgecall on Codex gave a schema whose optional heal does not allow null in its enum: $(cat "$STUB/schema-seen" 2>&1)"
  [ ! -e "$w.rv" ] || fail "judgecall on Codex left its schema folder $w.rv: $(ls -A "$w.rv")"
  [ "$(cat "$w.judge")" = $'F1 ACCEPT: harm: a real bug. Cost to every card: none\nF2 DECLINE: claim wrong: the line is not there\nF3 OUTSIDE: cleanup: older code' ] \
    || fail "judgecall on Codex, answered $CXDECISIONS, did not write the F<n> lines judged() reads: $(cat "$w.judge" 2>&1)"
  printf 'F1 ACCEPT: harm: in plain text\n' > "$STUB/codex-answer"; engine_once "$j" > "$T/$CASE/run.out" 2>&1
  [ "$(cat "$w.judge")" = 'F1 ACCEPT: harm: in plain text' ] && [ ! -e "$w.rv" ] \
    || fail "judgecall on Codex with --output-schema, answered in plain text, did not keep the answer as it is, or left $w.rv: $(cat "$w.judge" 2>&1)"
  engine_once "CALLSTEP=heals $j" > "$T/$CASE/run.out" 2>&1; schemacheck "CALLSTEP=heals judgecall <worktree> instructions findings" '' no
  echo '{"ok":1}' > "$STUB/codex-answer"; seatset model cx-1
  engine_once 'd=$(mktemp -d) && askmodel "$d" 60 low "" question "{\"type\":\"object\",\"properties\":{\"ok\":{\"type\":\"integer\"}}}" && echo "dir=$d"' > "$T/$CASE/run.out" 2>&1
  local d; d=$(sed -n 's/^dir=//p' "$T/$CASE/run.out")
  schemacheck 'askmodel <folder> 60 low "" question <a schema of an optional integer ok>' "$d/schema.json" yes
  [ "$(jq -c '[.required, .properties.ok.type]' "$STUB/schema-seen")" = '[["ok"],["integer","null"]]' ] \
    || fail "askmodel on Codex did not give the schema of an optional integer ok with ok required and null allowed: $(cat "$STUB/schema-seen" 2>&1)"
  engine_once 'd=$(mktemp -d) && askmodel "$d" 60 low "" question' > "$T/$CASE/run.out" 2>&1; schemacheck 'askmodel <folder> 60 low "" question' '' no
}
# Bug (#2163): a Codex whose exec --help has no --output-schema refuses the option and would not start. Its judge and
# askmodel() get none (askmodel() with a schema still asks), and its answer stays as it is, even one that reads as JSON.
t_codexjudgeold() {
  mcpsetup; tune '.models.allowed["codex-builder"] = ["cx-1"]'; local w=$T/$CASE/cards/c7-7
  printf '%s' "$CXDECISIONS" > "$STUB/codex-answer"
  engine_once 'git -C "$MAIN" worktree add -q --detach "$CARDS/c7-7" && CALLSEAT="{\"agent\":\"codex\",\"model\":\"x\",\"effort\":\"low\"}" judgecall "$CARDS/c7-7" instructions findings' > "$T/$CASE/run.out" 2>&1
  schemacheck 'judgecall <worktree> instructions findings, on a Codex with no --output-schema' '' no
  [ "$(cat "$w.judge")" = "$CXDECISIONS" ] && [ ! -e "$w.rv" ] \
    || fail "judgecall on a Codex with no --output-schema changed its answer, or made $w.rv: $(cat "$w.judge" 2>&1)"
  seatset model cx-1
  engine_once 'd=$(mktemp -d) && askmodel "$d" 60 low "" question "{\"type\":\"object\"}" && cat "$d/answer"' > "$T/$CASE/run.out" 2>&1
  schemacheck 'askmodel <folder> 60 low "" question <a schema>, on a Codex with no --output-schema' '' no
  grep -qF '"decisions"' "$T/$CASE/run.out" || fail "askmodel with a schema on a Codex with no --output-schema gave no answer: $(cat "$T/$CASE/run.out")"
}

# The Codex outputs a cacheHit case reads, in folder <dir>: two, two completed turns (3000 input, 2000 of them cache
# reads); nocache, a turn with no cache reads; zero, a turn with no input; none, no event. CXRUN: a running total of
# the session file, taken when no turn completed (stopped() and codexreview() pass it as $run).
CXRUN='{"input_tokens":400,"cached_input_tokens":100,"output_tokens":3}'
# A record's stats.cacheHit, and "no cacheHit" where it has none: a null share is written, not left out (#2164).
CXHIT='(.stats // {}) | if has("cacheHit") then .cacheHit else "no cacheHit" end'
cxhitfiles() { # <dir>
  local u='{"type":"turn.completed","usage":{"input_tokens":%s,"cached_input_tokens":%s,"output_tokens":5}}\n'
  # shellcheck disable=SC2059 # $u is the format, one usage line
  mkdir -p "$1" && printf "$u$u" 1000 600 2000 1400 > "$1/two" && printf "$u" 500 0 > "$1/nocache" \
    && printf "$u" 0 0 > "$1/zero" && : > "$1/none" || fail "the Codex outputs could not be written in $1"
}
# Bug (#2164): a Codex build's record held no stats.cacheHit (codexread.jq), so the Board and metrics showed its
# prompt-cache share as unknown. It is the cache reads over all input, to 3 places, summed over the turns, read from
# the running total when no turn completed, and null with no input or no usage; tokens and usage stay as they were.
t_codexcachehit() {
  local d=$T/$CASE/out f got=''; cxhitfiles "$d"
  for f in two nocache zero none; do
    got+="$(jq -cRn --arg m cx-1 --arg e low --argjson s 1 --argjson run null "$CPDEFS$(<"$SRC/jq/codexusage.jq")$(<"$SRC/jq/codexread.jq")" "$d/$f" | jq -c "$CXHIT") "
  done
  got+=$(jq -cRn --arg m cx-1 --arg e low --argjson s 1 --argjson run "$CXRUN" "$CPDEFS$(<"$SRC/jq/codexusage.jq")$(<"$SRC/jq/codexread.jq")" "$d/none" | jq -c "$CXHIT")
  [ "$got" = '0.667 0 null null 0.25' ] \
    || fail "codexread.jq on two, nocache, zero and none (\$run null), then none with \$run $CXRUN: stats.cacheHit $got, not 0.667 0 null null 0.25"
  got=$(jq -cRn --arg m cx-1 --arg e low --argjson s 1 --argjson run null "$CPDEFS$(<"$SRC/jq/codexusage.jq")$(<"$SRC/jq/codexread.jq")" "$d/two" | jq -c '[.tokens, .usage]')
  [ "$got" = '[{"codex":1010},{"input":1000,"write":0,"write1h":0,"read":2000,"output":10}]' ] \
    || fail "codexread.jq on two: its tokens and usage changed: $got"
}
# Bug (#2164): a Codex review's record held no stats.cacheHit (REVIEWREAD, lib/session.sh), as a Codex build's did not.
# The same share as codexread.jq's; a review with no usage still gives no record (none).
t_codexcachehitreview() {
  setup '[]'; cxhitfiles "$T/$CASE/out"
  fx_in 'cxhit() { jq -cRn --arg m cx-1 --arg e low --argjson s 1 --argjson run "$1" "$REVIEWREAD" "$2" | jq -c "$CXHIT"; }
    for f in two nocache zero none; do x=$(cxhit null "$T/$CASE/out/$f"); printf "%s " "${x:-none}"; done; cxhit "$CXRUN" "$T/$CASE/out/none"'
  [ "$(cat "$T/$CASE/run.out")" = '0.667 0 null none 0.25' ] \
    || fail "REVIEWREAD on two, nocache, zero and none (\$run null), then none with \$run $CXRUN: stats.cacheHit $(cat "$T/$CASE/run.out"), not 0.667 0 null none 0.25"
}

# Issue 2165. Bugs: a warm Codex fix ran fresh, or resumed (`codex exec resume <thread_id>`) without the sandbox,
# worktree, write folders, hooks, model, effort or config flags a fresh session has, or its line lacks resumedFix, or the
# record then lost the thread or its session file (cxwarm() checks the build's record). Issue 3274: either call still
# held approval_policy, under which Codex refuses each `rm -f` of the Bash guard's wrapper.
t_codexresume() {
  cxwarm :; local wt=$T/$CASE/cards/c7 a b; a=$(sed -n 1p "$STUB/cx-calls"); b=$(sed -n 2p "$STUB/cx-calls")
  [[ $b == "exec -s workspace-write -c approvals_reviewer=\"auto_review\" -C $wt "*" --add-dir $wt.briefs resume th-1 --json "* ]] && [ "${b/ resume th-1 --json/}" = "${a/exec --json /exec }" ] && [[ $a$b != *approval_policy* ]] \
    || fail "the warm Codex fix did not resume th-1 with the build's flags:"$'\n'"build: $a"$'\n'"fix:   $b"
  [ "$(jq -c '[.resumedFix, .resumeLost]' "$T/$CASE/fix")" = '[true,null]' ] && grep -qF 'the fix brief' "$STUB/cx-brief" \
    || fail "the resumed Codex fix's line or prompt: $(cat "$T/$CASE/fix"); $(head -c 300 "$STUB/cx-brief")"
  [ "$(jq -c '[.id, .agent, .step]' "$T/$CASE/rec")" = '["th-1","codex","fix"]' ] && [ -s "$(cxrollof th-1)" ] \
    || fail "the record after the resumed fix: $(cat "$T/$CASE/rec"); th-1's session file: $(ls "$(cxrollof th-1)" 2>&1)"
}
# Bug: a Codex fix resumed a Claude session's record of the same model name, which Codex cannot resume.
t_codexresumeclaude() {
  cxwarm 'cl ".agent = \"claude\""'
  [[ $(sed -n 2p "$STUB/cx-calls") == "exec --json "* ]] || fail "a Codex fix resumed a Claude record: $(cat "$STUB/cx-calls")"
}
# Bug: a resumed Codex fix whose thread Codex no longer keeps (it completed no turn) failed the step, did not run once
# more fresh, or its line does not say so; or the record still named the lost thread, whose session file stayed.
t_codexresumelost() {
  cxwarm 'echo "echo \"thread th-1 not found\" >&2; exit 1" > "$STUB/cx-resume"'
  [ "$(wc -l < "$STUB/cx-calls")" = 3 ] && [[ $(sed -n 2p "$STUB/cx-calls") == *" resume th-1 "* ]] && [[ $(sed -n 3p "$STUB/cx-calls") == "exec --json "* ]] \
    || fail "a lost Codex resume did not run once more fresh: $(cat "$STUB/cx-calls")"
  [ "$(jq -c '[.resumeLost, .resumedFix]' "$T/$CASE/fix")" = '[true,null]' ] || fail "the fix line does not say its resume was lost: $(cat "$T/$CASE/fix")"
  [ "$(jq -r .id "$T/$CASE/rec")" = th-3 ] && [ ! -e "$(cxrollof th-1)" ] || fail "the record after the fresh fix: $(cat "$T/$CASE/rec"); th-1's file: $(ls "$(cxrollof th-1)" 2>&1)"
}

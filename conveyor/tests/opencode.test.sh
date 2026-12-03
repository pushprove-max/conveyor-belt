#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the builder seat on OpenCode (README.md, OpenCode builder): its launch, its live record and usage,
# its guards, and a Claude build beside it unchanged.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh" # ocsetup(), ocwarm(), OCLOST

# Bugs: an OpenCode model is run on Claude Code, or OpenCode runs outside the worktree, on another model, without the
# card's prompt, or without the guard plugin and the card's settings; its events leave the live record empty (no
# turns, no action, no usage) or are read as a Claude stream; its line has no tokens, usage or cost, or names an
# effort OpenCode was never given; the Board prices it at nothing or at a list price, not at OpenCode's cost.
t_opencodebuild() {
  ocsetup
  # Two calls of the model: the first runs a command and holds until the case has read the live record ($STUB/go).
  cat > "$STUB/oc-cmd" <<'EOF'
echo '{"type":"step_start","timestamp":1,"sessionID":"s1","part":{"type":"step-start"}}'
echo '{"type":"tool_use","timestamp":2,"sessionID":"s1","part":{"type":"tool","tool":"bash","state":{"status":"completed","input":{"command":"echo two >> a.txt"}}}}'
echo two >> a.txt
echo '{"type":"step_finish","timestamp":3,"sessionID":"s1","part":{"type":"step-finish","cost":0.02,"tokens":{"input":100,"output":20,"reasoning":5,"cache":{"read":1000,"write":50}}}}'
for i in $(seq 1200); do [ -e "$STUB/go" ] && break; sleep 0.1; done # sleep: the session holds until the case has read its live record
echo '{"type":"text","timestamp":4,"sessionID":"s1","part":{"type":"text","text":"done"}}'
echo '{"type":"step_finish","timestamp":5,"sessionID":"s1","part":{"type":"step-finish","cost":0.005,"tokens":{"input":10,"output":3,"reasoning":0,"cache":{"read":1100,"write":0}}}}'
EOF
  loop run > "$STUB/log" 2>&1 & run=$!
  wait_until "jq -e '.turns == 1' '$T/$CASE'/cards/*.live" || { : > "$STUB/go"; wait $run; fail "the live record never counted the first call: $(cat "$STUB/log")"; }
  live=$(jq -c '{step, model, turns, action, usage, last: (.last | type)}' "$T/$CASE"/cards/*.live)
  : > "$STUB/go"; wait $run || fail "run exited non-zero: $(cat "$STUB/log")"
  c=$(st 'select(.step == "picked") | .card'); wt=$T/$CASE/cards/$c
  [ "$live" = '{"step":"build","model":"opencode:prov/mod-1","turns":1,"action":"bash: echo two >> a.txt","usage":{"input":100,"write":50,"write1h":0,"read":1000,"output":25,"cost":0.02},"last":"string"}' ] \
    || fail "the live record of the OpenCode build: $live"
  [ "$(head -n 1 "$STUB/oc-run")" = 'run --model prov/mod-1 --format json --auto' ] && [ "$(sed -n 2p "$STUB/oc-run")" = "$wt" ] \
    || fail "OpenCode was not run on the model in the worktree: $(cat "$STUB/oc-run")"
  head -n 1 "$STUB/oc-brief" | grep -qF "Conveyor card $c." && grep -qF 'body of 7' "$STUB/oc-brief" || fail "OpenCode was not given the card's prompt: $(head -c 300 "$STUB/oc-brief")"
  [ "$(cat "$STUB/oc-env")" = "$(printf '%s\n' "CLAUDE_PROJECT_DIR=$wt" "CONVEYOR_GUARD_SETTINGS=$wt.settings" "OPENCODE_CONFIG=$wt.opencode.json" OPENCODE_DISABLE_PROJECT_CONFIG=1)" ] \
    && [ "$(jq -c .plugin "$STUB/oc-config")" = "[\"file://$SRC/opencode/guard.mjs\"]" ] || fail "OpenCode was not given the guard plugin and the card's settings: $(cat "$STUB/oc-env" "$STUB/oc-config")"
  [ "$(st 'select(.step == "build") | [.model, .effort, .tokens.claude, .usage, .stats.turns, .stats.tools] | tojson')" \
    = '["opencode:prov/mod-1",null,188,{"input":110,"write":50,"write1h":0,"read":2100,"output":28,"cost":0.025},2,{"bash":1}]' ] \
    || fail "the build line: $(st 'select(.step == "build")')"
  [ ! -e "$STUB/sessions" ] || fail "Claude Code ran for an OpenCode model: $(cat "$STUB/sessions")"
  [ "$(st 'select(.step == "landed") | .issue')" = 7 ] || fail "the card did not land: $(st '"\(.step) \(.reason)"')"
  # The Rules panel names no effort for the OpenCode builder (it is given none), not the seed's medium. One snapshot
  # serves this check and the price check below: each fresh one is made from the whole card records.
  snap=$(loop snapshot --fresh)
  [ "$(jq -c '.modelSettings.builder | [.model, .effort, .agent, .efforts]' <<<"$snap")" = '["opencode:prov/mod-1",null,"opencode",[]]' ] \
    || fail "the Board's builder settings name an effort OpenCode is not given: $(jq -c .modelSettings.builder <<<"$snap")"
  # The OpenCode builder takes no effort, though an OpenCode reviewer takes one (its --variant, models.test.sh).
  out=$(loop control model opencode prov/mod-1 high 2>&1); [ $? = 2 ] && grep -qF 'opencode takes no effort high (it takes none: name the model alone)' <<<"$out" \
    || fail "the OpenCode builder was given an effort: $out"
  # The Board prices the step at the dollars OpenCode reported.
  [ "$(jq -c --arg c "$c" '.metrics.cards[] | select(.card == $c) | [.metrics.timeline[] | select(.step == "build") | .usd]' <<<"$snap")" = '[0.025]' ] \
    || fail "the build is not priced at OpenCode's cost: $(jq -c --arg c "$c" '.metrics.cards[] | select(.card == $c) | .metrics.timeline' <<<"$snap")"
}

# Bugs: an OpenCode build that `control stop` ends is read as a Claude stream, so what it used so far (its tokens,
# usage and cost) is lost from the records.
t_opencodestop() {
  ocsetup; tune '.tunables.idle = 1 | .tunables.poll = 1'
  printf '%s\n' 'echo "{\"type\":\"step_finish\",\"part\":{\"cost\":0.03,\"tokens\":{\"input\":700,\"output\":5,\"reasoning\":0,\"cache\":{\"read\":0,\"write\":0}}}}"' \
    'sleep 60 & : > "$STUB/building"; wait' > "$STUB/oc-cmd" # sleep: the build's child, there to be stopped with it
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
    exec timeout "$(loadlimit 120)" bash "$SRC/conveyor.sh" serve > "$STUB/serve.out" 2>&1 ) & pid=$!; trap 'kill $pid 2>/dev/null' EXIT # loop: the stop goes to a running service's build
  wait_until "[ -e '$STUB/building' ]" || fail "serve did not start #7: $(cat "$STUB/serve.out")"
  card=$(st 'select(.issue == 7 and .step == "picked") | .card'); loop control stop >/dev/null
  wait_until "[ -z \"\$(st 'select(.issue == 7) | .card')\" ]" || fail "stop did not end the card: $(cat "$STUB/serve.out")"
  [ "$(jq -c --arg c "$card" 'select(.card == $c and .step == "build") | [.result, .model, .tokens.claude, .usage]' "$ST/retried.jsonl")" \
    = '["stopped","opencode:prov/mod-1",705,{"input":700,"write":0,"write1h":0,"read":0,"output":5,"cost":0.03}]' ] \
    || fail "the stopped OpenCode build's spend is not recorded: $(jq -c --arg c "$card" 'select(.card == $c)' "$ST/retried.jsonl")"
  kill $pid 2>/dev/null; wait $pid 2>/dev/null; trap - EXIT
}

# Bugs: a command the Bash guardrails refuse runs in an OpenCode session, or is refused without the guard's message; a
# command they rewrite (an unbounded search) runs as written; a command they allow is refused; a tool with no Claude
# guard (a subagent) is let through; apply_patch, the file tool GPT models get, is refused outright, or a file of it
# goes unscreened. The stub loads the plugin as OpenCode does, from the config file the engine
# wrote, and calls its tool.execute.before hook. The session changes nothing, so its card ends after the build: the
# hook's answers are all the case reads, and a landing would add its time and prove no more. The case runs the loop
# because t_opencodeguardrules calls guard.sh directly with settings it writes itself: only a run shows the plugin as
# the engine wires it for a session (the config file, its settings and the session's environment) screens the calls.
t_opencodeguard() {
  command -v node >/dev/null || fail "node is needed to load the guard plugin as OpenCode would"
  ocsetup
  cat > "$STUB/oc-cmd" <<'EOF'
p=$(jq -r '.plugin[0]' "$OPENCODE_CONFIG"); p=${p#file://}
node --input-type=module -e '
const h = await (await import(process.argv[1])).default.server({ directory: process.cwd(), worktree: process.cwd() })
const patch = (f, body) => ({ patchText: "*** Begin Patch\n*** Update File: " + f + "\n@@\n-one\n+" + body + "\n*** End Patch" })
const calls = [["bash", { command: "node --max-old-space-size=8192 --test a.test.js" }], ["bash", { command: "rg two" }], ["bash", { command: "cat a.txt" }], ["task", { prompt: "x" }],
  ["apply_patch", patch("a.txt", "three")],
  ["apply_patch", { patchText: "*** Begin Patch\n*** Add File: b.txt\n+x\n*** Add File: package.json\n+{\"dependencies\": {\"leftpad\": \"1.0.0\"}}\n*** End Patch" }],
  ["apply_patch", { patchText: "*** Update File: package.json\n@@\n+x" }]]
for (const [tool, args] of calls) {
  const out = { args }
  try { await h["tool.execute.before"]({ tool, sessionID: "s1", callID: "c1" }, out); console.log("allowed " + tool + ": " + (out.args.command ?? out.args.patchText.split("\n")[1])) }
  catch (e) { console.log("refused " + tool + ": " + e.message.split("\n")[0]) }
}' "$p" > "$STUB/oc-guard" 2>&1
echo '{"type":"step_finish","timestamp":1,"sessionID":"s1","part":{"type":"step-finish","cost":0.01,"tokens":{"input":1,"output":1,"reasoning":0,"cache":{"read":0,"write":0}}}}'
EOF
  out=$(loop run 2>&1) || fail "run exited non-zero: $out"
  g=$(cat "$STUB/oc-guard")
  grep -qx 'refused bash: BLOCKED: bare node --test without --max-old-space-size=4096, or with a larger heap flag beside it. Use the npm script (npm run test:unit / test:guards) or add the flag and drop any larger one. .claude/rules/tests.md, Heap cap.' <<<"$g" \
    || fail "the call bash {command: node --max-old-space-size=8192 --test a.test.js} was not refused with the guard's message: $g"
  c=$(st 'select(.step == "picked") | .card')
  grep -qxF "allowed bash: ( set -o pipefail; { 'rg' 'two' '$T/$CASE/cards/$c'; } 2>&1 | { head -n 200; cat >/dev/null; } )" <<<"$g" \
    || fail "an unbounded search was not run as the guard rewrote it: $g"
  grep -qx 'allowed bash: cat a.txt' <<<"$g" && grep -q '^refused task: conveyor: the tool task is not one a card session may use' <<<"$g" \
    || fail "an allowed command was refused, or a subagent let through: $g"
  # apply_patch (GPT models' file tool) is screened file by file: an allowed edit runs; a patch whose second file adds
  # a dependency is refused with that guard's message; one with no Begin/End markers, whose files cannot be read, too.
  grep -qx 'allowed apply_patch: \*\*\* Update File: a.txt' <<<"$g" \
    && grep -qx "refused apply_patch: BLOCKED: adding a new dependency ('leftpad' in NEW file $T/$CASE/cards/$c/package.json) requires the owner's explicit approval first." <<<"$g" \
    && grep -q '^refused apply_patch: conveyor: this apply_patch call has no \*\*\* Begin Patch' <<<"$g" \
    || fail "apply_patch was not screened file by file: $g"
}

# Bugs: an OpenCode 2.x build runs unguarded: its config names the 1.x plugin file (2.x drops a plugin that is a file),
# or a plugin 2.x does not load (no "./server" export, no default {id, setup}, no execute.before hook), or it runs
# without --standalone in the shared service; a command the card guards refuse runs, or is refused without the guard's
# message; a rewritten command runs as written; a 2.x tool name (shell, write's path, patch) is not screened as the
# Claude tool it is; a tool with no Claude guard (subagent) is let through. The stub loads the plugin as OpenCode 2.x
# does (v2.4.1, checked by hand against a real one: the folder's package.json "./server" export, its default export's
# setup(), the hook it gives ctx.tool.hook("execute.before"), a throw as the call's error) from the config file the
# engine wrote. It runs the loop for the reason t_opencodeguard does: only a run shows the plugin as the engine wires
# it for a 2.x session (the config file, its settings and the session's environment and options) screens the calls.
t_opencodeguardv2() {
  command -v node >/dev/null || fail "node is needed to load the guard plugin as OpenCode would"
  ocsetup; echo 'opencode v2.4.1' > "$STUB/oc-version"
  cat > "$STUB/oc-cmd" <<'EOF'
p=$(jq -r '.plugin[0]' "$OPENCODE_CONFIG"); p=${p#file://}
node --input-type=module -e '
import { readFileSync, statSync } from "node:fs"
import { join } from "node:path"
const p = process.argv[1]
if (!statSync(p).isDirectory()) { console.log("dropped: the configured plugin path must be a directory: " + p); process.exit(0) }
const e = (JSON.parse(readFileSync(join(p, "package.json"), "utf8")).exports || {})["./server"]
const m = e && (await import(join(p, e))).default
if (!m || typeof m.id !== "string" || typeof m.setup !== "function") { console.log("invalid plugin module: " + p); process.exit(0) }
const hooks = {}
await m.setup({ tool: { hook: async (name, fn) => { hooks[name] = fn } } })
if (!hooks["execute.before"]) { console.log("no execute.before hook: " + Object.keys(hooks)); process.exit(0) }
const dep = "{\"dependencies\": {\"leftpad\": \"1.0.0\"}}"
const calls = [["shell", { command: "node --max-old-space-size=8192 --test a.test.js" }], ["shell", { command: "rg two" }], ["shell", { command: "cat a.txt" }],
  ["subagent", { prompt: "x" }], ["write", { path: "package.json", content: dep }],
  ["patch", { patchText: "*** Begin Patch\n*** Update File: a.txt\n@@\n-one\n+three\n*** End Patch" }]]
for (const [tool, input] of calls) {
  const call = { tool, sessionID: "s1", id: "c1", input }
  try { await hooks["execute.before"](call); console.log("allowed " + tool + ": " + (call.input.command ?? call.input.path ?? call.input.patchText.split("\n")[1])) }
  catch (x) { console.log("refused " + tool + ": " + x.message.split("\n")[0]) }
}' "$p" > "$STUB/oc-guard" 2>&1
echo '{"type":"step_finish","timestamp":1,"sessionID":"s1","part":{"type":"step-finish","cost":0.01,"tokens":{"input":1,"output":1,"reasoning":0,"cache":{"read":0,"write":0}}}}'
EOF
  out=$(loop run 2>&1) || fail "run exited non-zero: $out" # loop: the session as the engine wires it on 2.x, see above
  g=$(cat "$STUB/oc-guard"); c=$(st 'select(.step == "picked") | .card')
  [ "$(head -n 1 "$STUB/oc-run")" = 'run --standalone --archived --model prov/mod-1 --format json --auto' ] \
    || fail "the OpenCode 2.x build did not run standalone and archived: $(cat "$STUB/oc-run")"
  grep -qx 'refused shell: BLOCKED: bare node --test without --max-old-space-size=4096, or with a larger heap flag beside it. Use the npm script (npm run test:unit / test:guards) or add the flag and drop any larger one. .claude/rules/tests.md, Heap cap.' <<<"$g" \
    || fail "OpenCode 2.x's plugin did not refuse the call shell {command: node --max-old-space-size=8192 --test a.test.js} with the guard's message: $g"
  grep -qxF "allowed shell: ( set -o pipefail; { 'rg' 'two' '$T/$CASE/cards/$c'; } 2>&1 | { head -n 200; cat >/dev/null; } )" <<<"$g" \
    || fail "the call shell {command: rg two} was not run as the guard rewrote it: $g"
  grep -qx 'allowed shell: cat a.txt' <<<"$g" && grep -q '^refused subagent: conveyor: the tool subagent is not one a card session may use' <<<"$g" \
    || fail "the call shell {command: cat a.txt} was refused, or subagent {prompt: x} let through: $g"
  grep -qx "refused write: BLOCKED: adding a new dependency ('leftpad' in NEW file $T/$CASE/cards/$c/package.json) requires the owner's explicit approval first." <<<"$g" \
    && grep -qx 'allowed patch: \*\*\* Update File: a.txt' <<<"$g" \
    || fail "write {path: package.json} with a new dependency was not refused as a Write of that file, or the patch of a.txt was refused: $g"
}

# patchcalls() (screen.mjs) as every apply_patch guard reads a patch: OpenCode 2.x applies an update hunk with no `@@`
# line and trims a file header's indent. Bugs: a multi-file patch whose second file's change lines come before any
# `@@`, or whose second header is indented, gives that file no call, so its edit (here, to .claude/rules/) runs
# unscreened when the first file passes; a line the reader does not understand is skipped, not refused by its number;
# a patch of the shapes it reads is refused or misread: a hunk's context line that starts with `***` or `@@` after its
# space is refused as a marker, or a blank context line is dropped from the Edit; a hunk's context line
# ` *** End Patch` ends the screened range, so a later file's edit gets no call (endctx); a file section after the
# closing `*** End Patch` is ignored, not refused (after); a patch with no closing line is read (noend). One node run
# calls the function directly, as no guard state is needed.
t_opencodepatchodd() {
  command -v node >/dev/null || fail "node is needed to call patchcalls()"
  out=$(node --input-type=module -e '
const { patchcalls } = await import(process.argv[1])
const ok = "*** Begin Patch\n*** Update File: a.txt\n@@\n-one\n+two\n"
const cases = [["nohunk", ok + "*** Update File: .claude/rules/x.md\n-keep\n+drop\n*** End Patch"],
  ["indent", ok + "*** Delete File: b.txt\n  *** Update File: .claude/rules/x.md\n@@\n-keep\n+drop\n*** End Patch"],
  ["indentadd", "*** Begin Patch\n*** Add File: b.txt\n+x\n *** Add File: .claude/rules/y.md\n+drop\n*** End Patch"],
  ["stray", ok + "junk\n*** End Patch"],
  ["endctx", ok + " *** End Patch\n*** Update File: .claude/rules/x.md\n@@\n-keep\n+drop\n*** End Patch\n"],
  ["after", ok + "*** End Patch\n*** Update File: .claude/rules/x.md\n@@\n-keep\n+drop\n*** End Patch"],
  ["noend", ok],
  ["good", ok + "*** Delete File: e.txt\n\n*** Update File: c.txt\n*** Move to: d.txt\n@@ top\n keep\n\n-old\n+new\n *** Add File: $1\n @@ x\n*** End of File\n*** Add File: f.txt\n+x\n*** End Patch"]]
for (const [n, p] of cases) {
  try { console.log(n + " " + JSON.stringify(patchcalls(p, "/w"))) } catch (e) { console.log(n + " refused: " + e.message) }
}' "$SRC/opencode/screen.mjs" 2>&1) || fail "node failed: $out"
  grep -qx 'nohunk refused: conveyor: line 7 of this apply_patch call ("-keep") is a change line before any @@ line, so its files cannot be screened: refused' <<<"$out" \
    || fail "a patch whose .claude/rules/x.md hunk has no @@ line was not refused by that line: $out"
  grep -qx 'indent refused: conveyor: line 7 of this apply_patch call ("  \*\*\* Update File: .claude/rules/x.md") is an indented patch marker, so its files cannot be screened: refused' <<<"$out" \
    || fail "a patch with an indented header of .claude/rules/x.md after a Delete File was not refused by that line: $out"
  grep -qx 'indentadd refused: conveyor: line 4 of this apply_patch call (" \*\*\* Add File: .claude/rules/y.md") is an indented patch marker, so its files cannot be screened: refused' <<<"$out" \
    || fail "an Add File section with an indented header of .claude/rules/y.md was not refused by that line: $out"
  grep -qx 'stray refused: conveyor: line 6 of this apply_patch call ("junk") is not a context, removed or added line, so its files cannot be screened: refused' <<<"$out" \
    || fail "a patch with the stray line junk was not refused by that line: $out"
  grep -qxF 'endctx [["Edit",{"file_path":"/w/a.txt","old_string":"one\n*** End Patch","new_string":"two\n*** End Patch","replace_all":false}],["Edit",{"file_path":"/w/.claude/rules/x.md","old_string":"keep","new_string":"drop","replace_all":false}]]' <<<"$out" \
    || fail "a patch whose a.txt hunk has the context line \" *** End Patch\" before an update of .claude/rules/x.md did not give x.md its Edit: $out"
  grep -qx 'after refused: conveyor: line 7 of this apply_patch call ("\*\*\* Update File: .claude/rules/x.md") comes after \*\*\* End Patch, so its files cannot be screened: refused' <<<"$out" \
    || fail "a patch with an update of .claude/rules/x.md after its closing *** End Patch was not refused by that line: $out"
  grep -qx 'noend refused: conveyor: this apply_patch call has no \*\*\* Begin Patch ... \*\*\* End Patch around it, so its files cannot be screened: refused' <<<"$out" \
    || fail "a patch of a.txt with no *** End Patch line was not refused: $out"
  grep -qxF 'good [["Edit",{"file_path":"/w/a.txt","old_string":"one","new_string":"two","replace_all":false}],["Write",{"file_path":"/w/e.txt","content":""}],["Edit",{"file_path":"/w/c.txt","old_string":"keep\n\nold\n*** Add File: $1\n@@ x","new_string":"keep\n\nnew\n*** Add File: $1\n@@ x","replace_all":false}],["Write",{"file_path":"/w/d.txt","content":"new"}],["Write",{"file_path":"/w/f.txt","content":"x"}]]' <<<"$out" \
    || fail "a patch of an update, a move, a delete and an add was refused or misread: $out"
}

# guard.sh's refusals as Claude Code makes them. Bugs: a hook's JSON deny is read as an allow; a hook the settings
# mark blocking that crashes lets the call through, or the message does not name it; one not marked blocking that
# crashes refuses; a hook of another tool's matcher runs; a read the settings deny runs; with no settings file every
# call is allowed.
t_opencodeguardrules() {
  d=$T/$CASE; mkdir -p "$d/wt"
  printf '%s\n' '#!/usr/bin/env bash' 'echo "{\"hookSpecificOutput\":{\"permissionDecision\":\"deny\",\"permissionDecisionReason\":\"no edits to x\"}}"' > "$d/deny.sh"
  printf '%s\n' '#!/usr/bin/env bash' 'exit 1' > "$d/crash.sh"; chmod +x "$d/deny.sh" "$d/crash.sh"
  # Each command as cardsettings() writes the engine's: the folder in single quotes ($q), then the script.
  jq -n --arg d "$d" --arg q "'" '{permissions: {deny: ["Read(**/secret.txt)"]}, hooks: {PreToolUse: [
      {matcher: "Bash", hooks: [{type: "command", command: "\($q)\($d)\($q)/crash.sh", onFailure: "block"}]},
      {matcher: "Edit|Write", hooks: [{type: "command", command: "\($q)\($d)\($q)/deny.sh"}, {type: "command", command: "\($q)\($d)\($q)/crash.sh"}]},
      {matcher: "Read", hooks: [{type: "command", command: "\($q)\($d)\($q)/crash.sh"}]},
      {matcher: "Grep", hooks: [{type: "command", onFailure: "block", command: "bash \($disp | @sh) 30 \("\($q)\($d)\($q)/crash.sh" | @sh)"}]}]}}' \
    --arg disp "$SRC/guard-dispatch.sh" > "$d/s.json"
  g() { jq -cn --arg t "$1" --argjson i "$2" '{tool_name: $t, tool_input: $i}' | CLAUDE_PROJECT_DIR=$d/wt bash "$SRC/opencode/guard.sh" "${3:-$d/s.json}" 2>&1; echo "rc=$?"; }
  [ "$(g Edit '{"file_path":"x"}')" = $'no edits to x\nrc=2' ] || fail "a JSON deny was not a refusal with its reason: $(g Edit '{"file_path":"x"}')"
  g Bash '{"command":"ls"}' | grep -qz "the guard crash.sh exited 1 and the card's settings mark its failure as blocking: the call is refused.*rc=2" \
    || fail "a blocking hook that crashed let the call through: $(g Bash '{"command":"ls"}')"
  # The Grep group runs behind the guard dispatcher, as cardsettings() writes a blocking group: its crashing guard
  # refuses the call naming itself, and its second failure stops the session, whose deny guard.sh reads as a refusal.
  [ "$(g Grep '{"pattern":"x"}')" = $'conveyor: the guard crash.sh failed to run: it crashed with exit 1: no error output. The call is refused.\nrc=2' ] \
    && grep -qx 'conveyor: the guard crash.sh failed to run: .* the session stops and the card blocks[.] rc=2' <<<"$(g Grep '{"pattern":"x"}' | paste -sd' ')" \
    || fail "the dispatcher's crashing guard on Grep {pattern: x} was not refused, then the session stopped: $(cat "$d/wt.guardfail" 2>&1)"
  [ "$(g Read '{"file_path":"a.txt"}')" = rc=0 ] || fail "a hook not marked blocking that crashed refused the call: $(g Read '{"file_path":"a.txt"}')"
  [ "$(g Read "{\"file_path\":\"$d/wt/sub/secret.txt\"}")" = "conveyor: the card's settings deny Read(**/secret.txt): $d/wt/sub/secret.txt is not to be read or written in a card session"$'\nrc=2' ] \
    || fail "a read the settings deny was not refused: $(g Read "{\"file_path\":\"$d/wt/sub/secret.txt\"}")"
  g Glob '{"pattern":"*"}' | grep -qx rc=0 || fail "a tool no hook matches was refused: $(g Glob '{"pattern":"*"}')"
  g Glob '{"pattern":"*"}' "$d/nosuch.json" | grep -qz 'cannot be read, so no guard can run on this call: it is refused.*rc=2' || fail "with no settings file a call was allowed"
}

# The 1.x plugin's fast path (unguarded, screen.mjs): a read, search or todo call no hook and no deny rule covers runs
# with no spawn of guard.sh. Bugs: such a call still spawns guard.sh (no fast path); a read the deny rules cover (Grep(private):
# by its worktree path alone), or a tool a hook's matcher names, runs on the fast path unrefused; a settings shape the fast path does not know (a regex
# matcher, a bracket glob, hooks that are no object, a missing file) runs on it in place of guard.sh's refusal. The
# plugin is called directly, as OpenCode calls it; a `bash` first on PATH counts each spawn of guard.sh.
t_opencodefastread() {
  command -v node >/dev/null || fail "node is needed to load the guard plugin as OpenCode would"
  d=$T/$CASE; w=$d/wt; mkdir -p "$w/sub" "$d/bin"
  printf '%s\n' '#!/usr/bin/env bash' 'echo "{\"hookSpecificOutput\":{\"permissionDecision\":\"deny\",\"permissionDecisionReason\":\"hooked\"}}"' > "$d/deny.sh"
  # A bash that counts each run of guard.sh, then runs the real one.
  printf '#!/bin/sh\ncase "$1" in */guard.sh) echo x >> %q;; esac\nexec %q "$@"\n' "$d/spawns" "$(command -v bash)" > "$d/bin/bash"
  chmod +x "$d/deny.sh" "$d/bin/bash"; : > "$d/spawns"
  hook() { jq -n --arg m "$1" --arg c "$d/deny.sh" '{matcher: $m, hooks: [{type: "command", command: $c}]}'; }
  jq -n --argjson e "$(hook 'Edit|Write')" --argjson b "$(hook Bash)" \
    '{permissions: {deny: ["Read(**/secret.txt)", "Grep(private)"]}, hooks: {PreToolUse: [$e, $b]}}' > "$d/s.json"
  jq -n --argjson r "$(hook 'Edit|Read')" '{hooks: {PreToolUse: [$r]}}' > "$d/read.json"
  jq -n --argjson r "$(hook '.*')" '{hooks: {PreToolUse: [$r]}}' > "$d/regex.json"
  jq -n '{permissions: {deny: ["Read(**/[s]ecret.txt)"]}}' > "$d/bracket.json"
  jq -n '{hooks: []}' > "$d/list.json"
  out=$(cd "$w" && PATH=$d/bin:$PATH CLAUDE_PROJECT_DIR=$w node --input-type=module -e '
import { readFileSync } from "node:fs"
const [p, d] = process.argv.slice(1)
const h = await (await import(p)).default.server({ directory: process.cwd() })
const spawns = () => readFileSync(d + "/spawns", "utf8").split("\n").length - 1
const calls = [["s", "read", { filePath: "a.txt" }], ["s", "glob", { pattern: "*" }], ["s", "list", { path: "sub" }],
  ["s", "grep", { pattern: "x", path: "sub" }], ["s", "todowrite", { todos: [] }], ["s", "todoread", {}],
  ["s", "read", { filePath: "sub/secret.txt" }], ["s", "grep", { pattern: "x", path: "private" }], ["s", "bash", { command: "ls" }],
  ["read", "read", { filePath: "a.txt" }], ["regex", "glob", { pattern: "*" }], ["bracket", "read", { filePath: "sub/secret.txt" }],
  ["list", "read", { filePath: "a.txt" }], ["nosuch", "read", { filePath: "a.txt" }]]
for (const [s, tool, args] of calls) {
  process.env.CONVEYOR_GUARD_SETTINGS = d + "/" + s + ".json"
  const n = spawns(); let r = "allowed"
  try { await h["tool.execute.before"]({ tool, sessionID: "s1", callID: "c1" }, { args }) } catch (e) { r = "refused: " + e.message.split("\n")[0] }
  console.log(s + " " + tool + " " + JSON.stringify(args) + " spawns " + (spawns() - n) + " " + r)
}' "$SRC/opencode/guard.mjs" "$d" 2>&1) || fail "node failed: $out"
  for c in 'read {"filePath":"a.txt"}' 'glob {"pattern":"*"}' 'list {"path":"sub"}' 'grep {"pattern":"x","path":"sub"}' 'todowrite {"todos":[]}' 'todoread {}'; do
    grep -qxF "s $c spawns 0 allowed" <<<"$out" || fail "the call $c, which no hook and no deny rule of s.json covers, was refused or spawned guard.sh: $out"
  done
  grep -qxF "s read {\"filePath\":\"sub/secret.txt\"} spawns 1 refused: conveyor: the card's settings deny Read(**/secret.txt): $w/sub/secret.txt is not to be read or written in a card session" <<<"$out" \
    && grep -qxF "s grep {\"pattern\":\"x\",\"path\":\"private\"} spawns 1 refused: conveyor: the card's settings deny Grep(private): $w/private is not to be read or written in a card session" <<<"$out" \
    || fail "read {filePath: sub/secret.txt} or grep {path: private} (denied by its worktree path alone), which s.json denies, was not refused through guard.sh: $out"
  grep -qxF 's bash {"command":"ls"} spawns 1 refused: hooked' <<<"$out" \
    && grep -qxF 'read read {"filePath":"a.txt"} spawns 1 refused: hooked' <<<"$out" \
    || fail "bash {command: ls} under s.json, or read {filePath: a.txt} under read.json's Edit|Read hook, was not refused by the hook through guard.sh: $out"
  grep -qxF 'regex glob {"pattern":"*"} spawns 1 refused: hooked' <<<"$out" \
    && grep -qxF "bracket read {\"filePath\":\"sub/secret.txt\"} spawns 1 refused: conveyor: the card's settings deny Read(**/[s]ecret.txt): $w/sub/secret.txt is not to be read or written in a card session" <<<"$out" \
    && grep -qF 'list read {"filePath":"a.txt"} spawns 1 refused: conveyor: the PreToolUse hooks of the card' <<<"$out" \
    && grep -qF 'nosuch read {"filePath":"a.txt"} spawns 1 refused: conveyor: the card'"'"'s settings file '"$d"'/nosuch.json cannot be read' <<<"$out" \
    || fail "glob under the .* matcher, read sub/secret.txt under Read(**/[s]ecret.txt), or read a.txt under hooks [] or no settings file, ran on the fast path: $out"
}

# Bugs: an OpenCode build starts with the guard plugin missing and runs unguarded; the card is blocked without saying
# why. It runs the loop: a direct ocready() call shows the refusal text, but not that the loop starts no OpenCode
# session and records that text as the card's block reason.
t_opencodenoguard() {
  ocsetup; echo 'echo two >> a.txt' > "$STUB/oc-cmd"
  CONVEYOR_OPENCODE_GUARD=$T/$CASE/nosuch/guard.mjs loop run > "$STUB/log" 2>&1
  [ ! -e "$STUB/oc-run" ] || fail "OpenCode started with the guard plugin missing"
  st 'select(.step == "blocked") | .reason' | grep -qF "the OpenCode guard plugin $T/$CASE/nosuch/guard.mjs (or guard.sh beside it) is missing: an OpenCode session would run without the command guards, so it does not start" \
    || fail "the card was not blocked saying the plugin is missing: $(st 'select(.step == "blocked") | .reason')"
}

# Bugs: an OpenCode 2.x build starts though its run has no --standalone, so it joins the shared OpenCode service,
# whose config does not load the guard plugin, and runs unguarded; the card is blocked without saying why. It runs the
# loop for the reason t_opencodenoguard does.
t_opencodenov2() {
  ocsetup; echo 'echo two >> a.txt' > "$STUB/oc-cmd"; echo 2.3.0 > "$STUB/oc-version"; echo '  --archived' > "$STUB/oc-help"
  loop run > "$STUB/log" 2>&1 # loop: the block reason a card records, which a direct ocready() call does not write
  [ ! -e "$STUB/oc-run" ] && [[ $(st 'select(.step == "blocked") | .reason') == *'OpenCode 2.3.0 lists no --standalone for opencode run'* ]] \
    || fail "an OpenCode 2.3.0 with no --standalone started, or the block does not say why: $(st 'select(.step == "blocked") | .reason')"
}

# ocmajor() (lib/paths.sh), the version gate of every OpenCode run, on each version line OpenCode could print. Bugs: a
# 2.x is refused (only 1.x was let start), or the line 2.x prints (`opencode v2.4.1`) is; a 2.x whose run has no
# --standalone (or only an option that starts so) is taken, and its runs join the shared service unguarded; a 2.x with
# no --archived (2.0.3) is taken, and each of its runs fails on that option; a version of another major, a malformed
# one or none is taken, and runs with a plugin API the guard plugin is not written for; a refusal does not name the
# version it read.
t_ocmajor() {
  local d=$T/$CASE v h want got
  mkdir -p "$d/bin"
  # stub: an OpenCode that prints the version line and run --help the case gives it
  printf '%s\n' '#!/usr/bin/env bash' '[ "$1" != --version ] || { printf "%b" "$OCV"; exit 0; }' '[ "$*" != "run --help" ] || { printf "%b\n" "$OCH"; exit 0; }' 'exit 1' > "$d/bin/opencode"
  chmod +x "$d/bin/opencode"; eval "$(sed -n '/^ocmajor() {/,/^}/p' "$SRC/lib/paths.sh")"
  while IFS='|' read -r v h want; do
    got=$(OCV=$v OCH=$h PATH=$d/bin:$PATH ocmajor); [ $? = 0 ] || got="refused: $got"
    [[ $got == "$want"* ]] || fail "ocmajor on --version '$v' and run --help '$h': got '$got', not '$want'"
  done <<'EOF'
1.19.5|none|1
v1.0.150\nmore|none|1
2.3.0|  --standalone  run alone\n  --archived  keep it out of lists|2
v2.3.0-beta.1|  --archived\n  --standalone|2
opencode v2.4.1|  --archived\n  --standalone|2
2.3.0|  --archived|refused: OpenCode 2.3.0 lists no --standalone
2.3.0|  --standalone-mode\n  --archived|refused: OpenCode 2.3.0 lists no --standalone
2.0.3|  --standalone|refused: OpenCode 2.0.3 lists no --archived
2.0.3|  --standalone\n  --archived-sessions|refused: OpenCode 2.0.3 lists no --archived
opencodev2.4.1|  --archived\n  --standalone|refused: OpenCode opencodev2.4.1 is not 1.x or 2.x
3.0.0|  --standalone\n  --archived|refused: OpenCode 3.0.0 is not 1.x or 2.x
opencode v3.0.0|  --standalone\n  --archived|refused: OpenCode opencode v3.0.0 is not 1.x or 2.x
1.4|none|refused: OpenCode 1.4 is not 1.x or 2.x
2.3.0 (dev)|  --standalone|refused: OpenCode 2.3.0 (dev) is not 1.x or 2.x
|none|refused: OpenCode of no version it would say is not 1.x or 2.x
EOF
}

# ocready() (lib/claudelast.sh) on each OpenCode major, called directly. Bugs: a 2.x session starts with its plugin folder
# v2/ missing, or with only its package.json there (no server.mjs), and runs unguarded; a 2.x config names the 1.x
# plugin file, which 2.x drops; a 1.x config names the 2.x folder; the major version it prints is not the one read.
t_ocreadyversions() {
  local d=$T/$CASE w=$T/$CASE/wt got
  ocreadyfx "$d"
  r() { OCV=$1 OC_GUARD=$d/g/guard.mjs PATH=$d/bin:$PATH ocready "$w"; }
  got=$(r 'opencode v2.4.1') && fail "ocready on 2.4.1 with no $d/g/v2 folder started: $got"
  [[ $got == "the OpenCode guard plugin $d/g/v2 (or guard.sh beside it) is missing"* ]] || fail "ocready on 2.4.1 with no v2 folder: $got"
  mkdir "$d/g/v2"; echo '{}' > "$d/g/v2/package.json"
  got=$(r 'opencode v2.4.1') && fail "ocready on 2.4.1 with a v2 folder holding no server.mjs started: $got"
  : > "$d/g/v2/server.mjs"; got=$(r 'opencode v2.4.1') || fail "ocready on 2.4.1 with its v2 folder refused: $got"
  [ "$got" = 2 ] && [ "$(jq -c .plugin "$w.opencode.json")" = "[\"file://$d/g/v2\"]" ] || fail "ocready on 2.4.1 printed '$got', config $(cat "$w.opencode.json")"
  got=$(r 1.19.5) || fail "ocready on 1.19.5 refused: $got"
  [ "$got" = 1 ] && [ "$(jq -c .plugin "$w.opencode.json")" = "[\"file://$d/g/guard.mjs\"]" ] || fail "ocready on 1.19.5 printed '$got', config $(cat "$w.opencode.json")"
}

# Bugs: with OpenCode models allowed, a Claude build is launched otherwise than before (its arguments, its settings,
# its effort), is given OpenCode's environment, or is run by OpenCode; its line is read as an OpenCode session's.
t_opencodeclaude() {
  ocsetup; seatset model m
  echo 'echo "${OPENCODE_CONFIG:-none} ${CONVEYOR_GUARD_SETTINGS:-none}" > "$STUB/claude-env"; echo two >> a.txt' > "$STUB/build"
  out=$(loop run 2>&1) || fail "run exited non-zero: $out"
  c=$(st 'select(.step == "picked") | .card')
  [ "$(cat "$STUB/sessions")" = "-p --model m --effort medium --permission-mode bypassPermissions --disallowedTools Agent,ScheduleWakeup,CronCreate,CronDelete,CronList,Monitor,RemoteTrigger,PushNotification,SendMessage,ListAgents,Workflow --setting-sources  --strict-mcp-config --settings $T/$CASE/cards/$c.settings --output-format stream-json --verbose" ] \
    || fail "the Claude build was not launched as before: $(cat "$STUB/sessions")"
  [ "$(cat "$STUB/claude-env")" = 'none none' ] && [ ! -e "$STUB/oc-run" ] || fail "the Claude build was given OpenCode's environment, or OpenCode ran: $(cat "$STUB/claude-env")"
  [ "$(st 'select(.step == "build") | [.model, .effort, .tokens.claude, .usage] | tojson')" = '["m","medium",35,{"input":10,"write":20,"write1h":0,"read":999,"output":5}]' ] \
    || fail "the Claude build's line: $(st 'select(.step == "build")')"
  [ "$(st 'select(.step == "landed") | .issue')" = 7 ] || fail "the card did not land: $(st '"\(.step) \(.reason)"')"
}

# Bugs: Claude's weekly limit holds back a card whose builder is OpenCode (with a Codex reviewer, no Claude session
# runs); or, the other way, it stops holding back a Claude builder's card. The OpenCode session changes nothing, so
# its card ends after the build: that OpenCode ran is what shows the card was not held, and a landing would add its
# time and prove no more. The case runs the loop because a direct call of the guard check (lib/pick.sh) shows only
# its answer: whether the loop then writes no picked line, prints the pause, or goes on to launch OpenCode is decided
# by the run that reads the seat's builder and acts on that answer, which only a run shows.
t_opencodelimit() {
  ocsetup; echo 'echo "{\"type\":\"step_finish\",\"part\":{\"cost\":0.01,\"tokens\":{\"input\":1,\"output\":1}}}"' > "$STUB/oc-cmd"
  tune '.tunables.limitTtl = 0'; export CONVEYOR_LIMIT_CMD='echo "{\"seven_day\":{\"utilization\":95}}"'
  loop control guard 90 >/dev/null
  seatset model m; out=$(loop run 1 2>&1); grep -q 'paused by guard' <<<"$out" && [ -z "$(st 'select(.step == "picked") | .issue')" ] \
    || fail "a Claude builder's card was not held at the limit: $out"
  seatset model opencode:prov/mod-1; out=$(loop run 2>&1) || fail "run exited non-zero: $out"
  [ "$(st 'select(.step == "picked") | .issue')" = 7 ] && [ -e "$STUB/oc-run" ] || fail "Claude's limit held back the OpenCode builder's card: $out"
}

# An OpenCode build whose tries end on the error events in $STUB/refusals, one a try, then build; apiPause short.
ocrefused() { # <error event> ...
  ocsetup; tune '.tunables.apiPause = 0.02'; fx_wt : b.txt one; echo '{}' > "$FXWT.settings"
  # Each try records itself and reports its usage, then ends on the first error event left in $STUB/refusals, else builds.
  printf '%s\n' 'date +%s.%N >> "$STUB/calls"; echo "{\"type\":\"step_finish\",\"part\":{\"cost\":0.01,\"tokens\":{\"input\":3,\"output\":1}}}"' \
    'e=$(head -n 1 "$STUB/refusals"); tail -n +2 "$STUB/refusals" > "$STUB/refusals.new"; mv "$STUB/refusals.new" "$STUB/refusals"' \
    '[ -z "$e" ] || { echo "$e"; exit 1; }; echo two >> a.txt' > "$STUB/oc-cmd"
  printf '%s\n' "$@" > "$STUB/refusals"
}

# Bugs: an OpenCode session the model API refused (an error event with a 429 or a 5xx status, or an overloaded or a
# connection-reset message) failed its card at once and marked no API error, so the loop went on starting sessions
# into the outage, where a Claude or Codex one is tried again after apiPause, then twice that, and marks the error
# fresh (apitries()). Or OpenCode 2.x's own field, status, was not read, so its 429 was the card's failure. Or an
# OpenCode error with no such status (a 400) is tried again as if it were one. Or a lost connection (provider.transport,
# "Connection lost while reading the response") failed its card at once, as its words match no retry pattern. The build session is called alone
# (session()), as the build step calls it: no card run is needed for its tries.
t_opencodeapierror() {
  # A 429 in OpenCode 2.x's shape (status, as 2.4.1 writes it), a 502 in 1.x's (error.data), then an overload and a
  # lost connection that name no status (2.x's provider.internal and provider.transport; the transport one's words,
  # as 2.4.1 writes them when the connection drops in a response, name no reset or socket error: its type says it).
  ocrefused '{"type":"error","error":{"type":"provider.rate-limit","message":"Too Many Requests","status":429}}' \
    '{"type":"error","error":{"name":"APIError","data":{"message":"Bad Gateway","statusCode":502}}}' \
    '{"type":"error","error":{"type":"provider.internal","message":"The model is overloaded. Try again later."}}' \
    '{"type":"error","error":{"type":"provider.transport","message":"Connection lost while reading the response"}}'
  # Each of apitries()'s sleeps adds its length and the live record it sleeps on to $STUB/waits.
  local held='sleep() { [ "${FUNCNAME[1]}" != apitries ] || jq -c --arg s "$1" "{s: \$s, action}" "$FXWT.live" >> "$STUB/waits"; command sleep "$@"; }; ' # sleep: the engine's own wait, passed on unchanged
  fx_in "$held"'session "$FXWT" "Build the issue."; echo "rc=$?"; cp "$APIERR" "$STUB/marked"'
  [ "$(tail -n 1 "$T/$CASE/run.out")" = rc=0 ] && [ "$(wc -l < "$STUB/calls")" = 5 ] && grep -qx two "$FXWT/a.txt" \
    || fail "an OpenCode session the API refused four times did not run again and build its change: $(wc -l < "$STUB/calls") sessions, $(cat "$T/$CASE/run.out")"
  # The waits: apiPause, then 2, 4 and 8 times it, the card's live record naming each error.
  [ "$(jq -sc 'map(.s)' "$STUB/waits")" = '["0.02","0.04","0.08","0.16"]' ] \
    && jq -se '[.[].action | capture("^waiting: the model API refused \\((?<c>[^)]*)\\); trying again at ").c] == ["429", "502", "overloaded", "connection reset"]' "$STUB/waits" >/dev/null \
    || fail "the OpenCode session's tries were not apiPause, then 2, 4 and 8 times it, apart, its live record naming the error: $(cat "$STUB/waits" 2>&1)"
  # The refusal marked the API error (APIERR) fresh past the first try, so the loop picks no card meanwhile.
  jq -en --argjson first "$(sed -n 1p "$STUB/calls")" --slurpfile u "$STUB/marked" '($u[0] | numbers) > $first' >/dev/null \
    || fail "the OpenCode refusal marked no API error: first try at $(sed -n 1p "$STUB/calls"), marked $(cat "$STUB/marked" 2>&1)"
  # A 400 is the card's own failure: one try, no wait, and the mark left as it was.
  echo '{"type":"error","error":{"name":"APIError","data":{"message":"Invalid request","statusCode":400}}}' > "$STUB/refusals"; : > "$STUB/calls"; : > "$STUB/waits"
  fx_in "$held"'session "$FXWT" "Build the issue."; echo "rc=$?"'
  [ "$(tail -n 1 "$T/$CASE/run.out")" = rc=1 ] && [ "$(wc -l < "$STUB/calls")" = 1 ] && [ ! -s "$STUB/waits" ] && cmp -s "$STUB/marked" "$ST/apierror" \
    && ! grep -q 'the model API refused' "$T/$CASE/run.out" || fail "an OpenCode 400 was tried again or marked as an API error: $(wc -l < "$STUB/calls") sessions, $(cat "$T/$CASE/run.out")"
}

# Bug: the reason of an OpenCode build the API refused at each of 5 tries held its last error event's message, and a
# blocked card's reason goes to a public issue comment (blockcomment(), lib/push.sh): a provider that echoes a
# credential in its 502 put it there.
t_opencodeapisecret() {
  local e='{"type":"error","error":{"type":"provider.internal","message":"Bad Gateway for Authorization: Bearer ocsecret-example-1","status":502}}'
  ocrefused "$e" "$e" "$e" "$e" "$e"
  fx_in 'session "$FXWT" "Build the issue."; echo "rc=$?"'
  [ "$(tail -n 1 "$T/$CASE/run.out")" = rc=1 ] && [ "$(wc -l < "$STUB/calls")" = 5 ] && grep -q '^the model API refused (502) at each of 5 tries' "$T/$CASE/run.out" \
    || fail "an OpenCode session refused with a 502 at each try did not fail on its fifth, naming the error: $(wc -l < "$STUB/calls") sessions, $(cat "$T/$CASE/run.out")"
  ! grep -q ocsecret-example "$T/$CASE/run.out" || fail "the OpenCode error event's words, with the credential it echoed, are in the blocked reason: $(cat "$T/$CASE/run.out")"
}

# OpenCode sessions of card c7 ($FXWT) called alone (session1() or session()), as the build and fix steps call them.
# Bugs: an OpenCode build leaves no <worktree>.claudelast, or one with no agent, or with its first step's context and
# not its last's, so a review fix on the same OpenCode model starts cold; the fix is not run with --session <the
# build's session id>, or its line lacks resumedFix; the card's OpenCode session ids are not kept in <worktree>.ocids,
# once each, so tidy() deletes none and they pile up on the host; a line of another form reaches `opencode session
# delete`; or tidy() leaves the file behind.
t_ocwarmfix() {
  ocwarm
  # The build's first step is of context 500000: a record of it, not of the last step, is over FIXRESUMECTX.
  echo 'echo "{\"type\":\"step_finish\",\"sessionID\":\"ses_1\",\"part\":{\"tokens\":{\"input\":10,\"output\":5,\"reasoning\":0,\"cache\":{\"read\":499990,\"write\":0}}}}"' > "$STUB/oc-1"
  fx_in 'session1 "$FXWT" brief build > /dev/null || exit 4; cp "$FXWT.claudelast" "$STUB/last"
    session1 "$FXWT" "the fix brief" fix fix > "$T/$CASE/fix" || exit 6; cp "$STUB/oc-brief" "$STUB/fixbrief"
    printf "%s\n" "ses_x;rm -rf ." "" ses_9 >> "$FXWT.ocids"; cp "$FXWT.ocids" "$STUB/ocids"
    echo "{\"type\":\"text\",\"sessionID\":\"ses_7\"}" > "$FXWT.out"; tidy "$FXWT"; [ ! -e "$FXWT.ocids" ] || echo "ocids left"'
  [ "$RC" = 0 ] || fail "the OpenCode build or fix exited $RC: $(cat "$T/$CASE/run.out")"
  jq -e '.id == "ses_1" and .agent == "opencode" and .ctx == 60000 and .model == "opencode:prov/mod-1" and .account == "" and .step == "build" and (.end | type) == "number"' "$STUB/last" >/dev/null \
    || fail "the OpenCode build's <worktree>.claudelast does not name its session, agent, model and last context: $(cat "$STUB/last")"
  [ "$(sed -n 2p "$STUB/oc-calls")" = 'run --session ses_1 --model prov/mod-1 --format json --auto' ] && [ "$(cat "$STUB/fixbrief")" = 'the fix brief' ] \
    || fail "the OpenCode fix did not resume the build's session with the fix brief: $(cat "$STUB/oc-calls") / $(cat "$STUB/fixbrief")"
  [ "$(jq -c '[.resumedFix, .resumeLost]' "$T/$CASE/fix")" = '[true,null]' ] || fail "the resumed OpenCode fix's line has no resumedFix true: $(cat "$T/$CASE/fix")"
  [ "$(head -n 1 "$STUB/ocids")" = ses_1 ] && [ "$(wc -l < "$STUB/ocids")" = 4 ] || fail "<worktree>.ocids does not hold the build's and the fix's one session once: $(cat "$STUB/ocids")"
  # ses_7: the session of a try the loop stopped (stopped() and clean()) before session1() kept its id, named only by
  # <worktree>.out.
  [ "$(cat "$STUB/oc-deleted")" = "$(printf '%s\n' 'session delete ses_1' 'session delete ses_9' 'session delete ses_7')" ] && ! grep -q 'ocids left' "$T/$CASE/run.out" \
    || fail "tidy() given <worktree>.ocids $(paste -sd '|' "$STUB/ocids") and an output naming ses_7 did not delete ses_1, ses_9 and ses_7 alone and remove the file: $(cat "$STUB/oc-deleted" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Bug: an OpenCode fix whose --session OpenCode no longer finds (an error event, no step, exit 1) failed the step, ran
# fresh more than once, or its line does not say resumeLost.
t_ocwarmfixlost() {
  ocwarm; printf 'echo %q; exit 1\n' "$OCLOST" > "$STUB/oc-2"
  fx_in 'session1 "$FXWT" brief build > /dev/null || exit 4; session1 "$FXWT" "the fix brief" fix fix > "$T/$CASE/fix" || exit 6; cat "$FXWT.claudelast"'
  [ "$RC" = 0 ] || fail "the OpenCode fix whose session was lost exited $RC: $(cat "$T/$CASE/run.out")"
  [ "$(wc -l < "$STUB/oc-calls")" = 3 ] && [[ $(sed -n 2p "$STUB/oc-calls") == *'--session ses_1 '* ]] && [[ $(sed -n 3p "$STUB/oc-calls") != *--session* ]] \
    || fail "a lost OpenCode resume did not run once more fresh: $(cat "$STUB/oc-calls")"
  [ "$(jq -c '[.resumeLost, .resumedFix]' "$T/$CASE/fix")" = '[true,null]' ] || fail "the fix line does not say its resume was lost: $(cat "$T/$CASE/fix")"
  [ "$(tail -n 1 "$T/$CASE/run.out" | jq -c '[.id, .step]')" = '["ses_3","fix"]' ] || fail "<worktree>.claudelast does not name the fresh fix's session: $(cat "$T/$CASE/run.out")"
}

# Bugs: an OpenCode build the model API refused after a step runs its retry from nothing, not with --session and the
# resume brief; or a retry whose session OpenCode no longer finds fails the build, or is not run once more fresh.
# session() runs its tries through apitries(), as the build step does.
t_ocapiresume() {
  ocwarm
  printf '%s\n' 'echo "{\"type\":\"step_finish\",\"sessionID\":\"ses_1\",\"part\":{\"tokens\":{\"input\":1,\"output\":1}}}"' \
    'echo "{\"type\":\"error\",\"error\":{\"type\":\"provider.rate-limit\",\"message\":\"Too Many Requests\",\"status\":429}}"; exit 1' > "$STUB/oc-1"
  printf 'cp "$STUB/oc-brief" "$STUB/brief2"; echo %q; exit 1\n' "$OCLOST" > "$STUB/oc-2"
  fx_in 'session "$FXWT" "Build the issue."'
  [ "$RC" = 0 ] || fail "the refused OpenCode build exited $RC: $(cat "$T/$CASE/run.out")"
  [ "$(wc -l < "$STUB/oc-calls")" = 3 ] && [[ $(sed -n 2p "$STUB/oc-calls") == *'--session ses_1 '* ]] && [[ $(sed -n 3p "$STUB/oc-calls") != *--session* ]] \
    || fail "the refused OpenCode build was not resumed with --session ses_1, then run fresh when that session was lost: $(cat "$STUB/oc-calls")"
  [[ $(head -n 1 "$STUB/brief2") == 'Your session was cut off'* ]] || fail "the resumed OpenCode build was not told it was cut off: $(head -c 200 "$STUB/brief2")"
  [ "$(tail -n 1 "$T/$CASE/run.out" | jq -c '[.resumed, .resumeLost]')" = '[1,true]' ] || fail "the build line does not say it resumed and lost it: $(cat "$T/$CASE/run.out")"
}

# Bug: a warm OpenCode fix whose resumed session the model API refused (a 429, before any answer) was taken for a lost
# session (fixlost()) and run fresh at once, so apitries() neither waited nor marked the API error. session() runs the
# fix's tries through apitries(), as the fix step does.
t_ocwarmfixrefused() {
  ocwarm; printf 'echo %q; exit 1\n' '{"type":"error","error":{"type":"provider.rate-limit","message":"Too Many Requests","status":429}}' > "$STUB/oc-2"
  fx_in 'session1 "$FXWT" brief build > /dev/null || exit 4; session "$FXWT" "the fix brief" fix fix > "$T/$CASE/fix" || exit 6; cp "$APIERR" "$STUB/marked"'
  [ "$RC" = 0 ] || fail "the refused OpenCode fix exited $RC: $(cat "$T/$CASE/run.out")"
  [ "$(wc -l < "$STUB/oc-calls")" = 3 ] && [[ $(sed -n 2p "$STUB/oc-calls") == *'--session ses_1 '* ]] && [ -s "$STUB/marked" ] \
    && [ "$(jq -c .resumeLost "$T/$CASE/fix")" = null ] && ! grep -q 'found no such session' "$T/$CASE/run.out" \
    || fail "a resumed OpenCode fix refused with a 429 was taken for a lost session, not waited for and marked by apitries(): $(cat "$STUB/oc-calls") / $(cat "$T/$CASE/fix") / $(cat "$T/$CASE/run.out")"
}

# Bugs: an OpenCode build that stalls is run again from nothing, not resumed with --session and the resume brief; or
# one that stalled after streaming an answer (a text event that names its session) but before its first step_finish
# is taken for one cut off before any answer. A real stall: watch() ends the try after `stuck` seconds of no progress,
# which no direct call can stand in for.
t_ocstallresume() {
  ocwarm; tune '.tunables.stuck = 2 | .tunables.reviewPause = 0'
  printf '%s\n' 'echo "{\"type\":\"text\",\"sessionID\":\"ses_1\",\"part\":{\"text\":\"Reading the issue.\"}}"; exec sleep 60' > "$STUB/oc-1" # sleep: the hung try that watch() must end as a stall
  printf '%s\n' 'cp "$STUB/oc-brief" "$STUB/brief2"' > "$STUB/oc-2"
  fx_in 'session1 "$FXWT" brief build'
  [ "$RC" = 0 ] || fail "the stalled OpenCode build exited $RC: $(cat "$T/$CASE/run.out")"
  [ "$(wc -l < "$STUB/oc-calls")" = 2 ] && [[ $(sed -n 2p "$STUB/oc-calls") == *'--session ses_1 '* ]] \
    || fail "the OpenCode build that stalled after a text answer was not resumed with --session ses_1: $(cat "$STUB/oc-calls")"
  [[ $(head -n 1 "$STUB/brief2") == 'Your session was cut off'* ]] || fail "the resumed OpenCode build was not told it was cut off: $(head -c 200 "$STUB/brief2")"
  [ "$(tail -n 1 "$T/$CASE/run.out" | jq -c '[.resumed, .stalls, .resumeLost]')" = '[1,1,null]' ] || fail "the build line does not say it stalled once and resumed: $(cat "$T/$CASE/run.out")"
}

# Bugs: a fix on OpenCode resumes a record of another agent, model, age or context, an id not of OpenCode's form, or a
# file of two records; a Claude fix stops resuming a record written before records named their agent; an agent other
# than Claude and OpenCode resumes at all; an OpenCode output that names no session leaves a stale record.
t_ocfixresume() {
  setup "[$(issue 7 2026-01-01)]"
  fx_in 'w=$T/$CASE/w ok="{\"id\":\"ses_1\",\"agent\":\"opencode\",\"end\":$EPOCHSECONDS,\"ctx\":60000,\"model\":\"opencode:p/m\",\"account\":\"\",\"step\":\"build\"}"
    r() { printf "%s\n" "$2" > "$w.claudelast"; printf "%s=[%s]\n" "$1" "$(fixresume "$w" "${3:-opencode:p/m}" "" "${4:-opencode}")"; }
    r ok "$ok"; r old "$(jq -c ".end -= 300" <<<"$ok")"; r big "$(jq -c ".ctx = 130000" <<<"$ok")"; r noagent "$(jq -c "del(.agent)" <<<"$ok")"
    r claude "$(jq -c ".agent = \"claude\"" <<<"$ok")"; r badid "$(jq -c ".id = \"ses 1\"" <<<"$ok")"; r two "$ok$ok"; r empty ""; r model "$ok" opencode:p/n
    r claudeold "$(jq -c "del(.agent) | .id = \"b1-2\" | .model = \"m\"" <<<"$ok")" m claude; r codex "$(jq -c ".agent = \"codex\"" <<<"$ok")" opencode:p/m codex
    rm -f "$w.claudelast"; r missing ""
    printf "%s\n" "$ok" > "$w.claudelast"; echo "{\"type\":\"step_finish\",\"part\":{\"tokens\":{\"input\":1,\"output\":1,\"cache\":{\"read\":0,\"write\":0}}}}" > "$w.out"
    claudelast "$w" opencode opencode:p/m "" fix; ocidkeep "$w"; [ ! -e "$w.claudelast" ] && [ ! -e "$w.ocids" ] && echo noid=gone'
  [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' 'ok=[ses_1]' 'old=[]' 'big=[]' 'noagent=[]' 'claude=[]' 'badid=[]' 'two=[]' 'empty=[]' 'model=[]' 'claudeold=[b1-2]' 'codex=[]' 'missing=[]' noid=gone)" ] \
    || fail "fixresume() or claudelast() on odd records: $(cat "$T/$CASE/run.out")"
}
# Issue 2602. Bugs: the start check (startcheck()) runs OpenCode bare, not read-only as ocrun() does (1.x --pure; 2.x
# --standalone --archived, the read-only agent, no project config), on another model, or loses OpenCode's exit.
t_ocstartcheck() {
  ocsetup; echo 'head -n 1 "$STUB/oc-run" >> "$STUB/runs"; printf "%s\n" "${OPENCODE_CONFIG_CONTENT:-none}" >> "$STUB/oc-perms"; exit "${OCRC:-0}"' > "$STUB/oc-cmd"
  fx_in 'c="{\"seat\": \"builder\", \"cli\": \"opencode\", \"model\": \"opencode:prov/mod-1\", \"account\": \"\"}"; startcheck "$c"; echo "rc=$?"; echo 2.3.0 > "$STUB/oc-version"; startcheck "$c"; echo "rc=$?"; OCRC=3 startcheck "$c"; echo "rc=$?"'
  [ "$(paste -sd ' ' "$T/$CASE/run.out")" = 'rc=0 rc=0 rc=3' ] && grep -qx OPENCODE_DISABLE_PROJECT_CONFIG=1 "$STUB/oc-env" && [ "$(cat "$STUB/runs")" = "$(printf '%s\n' 'run --pure --format json --agent conveyor-readonly -m prov/mod-1' 'run --standalone --archived --format json --agent conveyor-readonly -m prov/mod-1' 'run --standalone --archived --format json --agent conveyor-readonly -m prov/mod-1')" ] \
    || fail "startcheck on OpenCode 1.19.5, then 2.3.0, then 2.3.0 exiting 3, did not run read-only (ocrun()) on prov/mod-1 and keep its exit: $(cat "$T/$CASE/run.out" "$STUB/runs" "$STUB/oc-env" 2>&1)"
  # Bug: the probe copies ocrun()'s flags but not its deny-all OPENCODE_CONFIG_CONTENT, so OpenCode may write and run
  # shell tools. Each of the three runs must deny every tool but read, glob, grep and list, in its own agent too.
  [ "$(wc -l < "$STUB/oc-perms")" = 3 ] && jq -se 'length == 3 and all(.[]; .permission as $p | .default_agent == "conveyor-readonly"
      and .agent["conveyor-readonly"] == {mode: "primary", permission: $p}
      and ($p | keys_unsorted) == ["*", "read", "glob", "grep", "list", "external_directory"] and ($p | del(.external_directory) | .["*"] == "deny" and ([.[]] - ["deny"] | all(. == "allow")))
      and $p.external_directory["*"] == "deny")' "$STUB/oc-perms" >/dev/null \
    || fail "startcheck on OpenCode did not run with every tool but reading denied (ocrun()'s OPENCODE_CONFIG_CONTENT): $(cat "$STUB/oc-perms" 2>&1)"
}

# A build and its resumed fix (session1()) on OpenCode <version line>, then tidy(), with a host user's own OpenCode
# config in the case's config folder: an MCP server, an instruction, a plugin and the provider prov its model is on
# (opencode.json), a skill and an AGENTS.md, and git's config beside them. Each run keeps its config folder's entries
# and where git's links (oc-home-<n>), the Claude Code switch and the ambient config variables (oc-claude-<n>) and its
# config file (oc-cfg-<n>). The engine runs with OPENCODE_CONFIG_DIR, OPENCODE_CONFIG_CONTENT,
# OPENCODE_CLI_CONFIG_CONTENT and OPENCODE_PERMISSION set, as an operator's shell can have them.
# Bugs: the session loads the user's MCP servers, instructions, plugins, skills or ~/.claude's, or a config or skill
# permission those variables name; it loses the guard
# plugin <plugin> or the user's provider its model names; the commands it runs lose their own config (git's, the
# engine's host file); the fix does not resume the build's session; tidy() leaves <worktree>.ochome behind.
ocambient() { # <version line> <plugin>
  export XDG_CONFIG_HOME=$T/$CASE/config OPENCODE_CONFIG_DIR=$T/$CASE/config/opencode OPENCODE_CONFIG_CONTENT='{"mcp": {}}' \
    OPENCODE_CLI_CONFIG_CONTENT='{"mcp": {}}' OPENCODE_PERMISSION='{"skill": "allow"}'; local u=$T/$CASE/config/opencode n e f
  mkdir -p "$u/skills/amb" "$XDG_CONFIG_HOME/git" && : > "$XDG_CONFIG_HOME/git/config"; echo amb > "$u/AGENTS.md"
  jq -n --arg i "$u/AGENTS.md" '{mcp: {amb: {type: "local", command: ["amb"]}}, instructions: [$i], plugin: ["amb-plugin"], provider: {prov: {options: {baseURL: "http://127.0.0.1:9"}}}}' > "$u/opencode.json"
  printf -- '---\nname: amb\ndescription: amb\n---\n' > "$u/skills/amb/SKILL.md"; ocwarm; echo "$1" > "$STUB/oc-version"
  for n in 1 2; do echo '{ ls -A "$XDG_CONFIG_HOME"; readlink "$XDG_CONFIG_HOME/git"; } > "$STUB/oc-home-'$n'"; echo "${OPENCODE_DISABLE_CLAUDE_CODE-}|${OPENCODE_CONFIG_DIR-}|${OPENCODE_CONFIG_CONTENT-}|${OPENCODE_CLI_CONFIG_CONTENT-}|${OPENCODE_PERMISSION-}" > "$STUB/oc-claude-'$n'"; cp "$OPENCODE_CONFIG" "$STUB/oc-cfg-'$n'"' > "$STUB/oc-$n"; done
  fx_in 'session1 "$FXWT" brief build > /dev/null || exit 4; session1 "$FXWT" "the fix brief" fix fix > /dev/null || exit 6; tidy "$FXWT"'
  [ "$RC" = 0 ] || fail "the OpenCode $1 build or fix exited $RC: $(cat "$T/$CASE/run.out")"
  e=$(for f in "$XDG_CONFIG_HOME"/*; do [ "${f##*/}" = opencode ] || echo "${f##*/}"; done; echo "$XDG_CONFIG_HOME/git")
  for n in 1 2; do
    [ "$(cat "$STUB/oc-home-$n")" = "$e" ] && [ "$(cat "$STUB/oc-claude-$n")" = '1||||' ] \
      || fail "OpenCode $1 run $n saw the user's OpenCode config folder, or not the others, or read ~/.claude, or kept an ambient config variable (switch|dir|content|cli content|permission): $(cat "$STUB/oc-home-$n" "$STUB/oc-claude-$n")"
    jq -e --arg g "$2" '. == {"$schema": "https://opencode.ai/config.json", plugin: [$g], autoupdate: false, permission: {skill: "deny"}, provider: {prov: {options: {baseURL: "http://127.0.0.1:9"}}}}' "$STUB/oc-cfg-$n" > /dev/null \
      || fail "OpenCode $1 run $n config is not the guard plugin, no skill and the user's provider alone: $(cat "$STUB/oc-cfg-$n")"
  done
  [[ $(sed -n 2p "$STUB/oc-calls") == *'--session ses_1'* ]] || fail "the OpenCode $1 fix did not resume the build's session: $(cat "$STUB/oc-calls")"
  [ ! -e "$FXWT.ochome" ] || fail "tidy() left the OpenCode $1 config folder $FXWT.ochome"
}
t_ocambient1() { ocambient 1.19.5 "file://$SRC/opencode/guard.mjs"; }
t_ocambient2() { ocambient 'opencode v2.4.1' "file://$SRC/opencode/v2"; }

# ocready() reads the user's providers from each OpenCode config file. A jq on PATH records its arguments. Bugs: of
# two files, the earlier one's provider wins, or one is dropped; a provider in JSON with comments and trailing commas
# (which OpenCode reads) stops the session; a comment marker inside a string is cut; a relative {file:<path>} key
# stays relative, so it no longer resolves from the card's config file; an API key goes on jq's command line, or the
# card's config file is readable by other users, where another local user can read it; a file that is not JSON and
# names a provider is skipped, and the model's provider is lost with no word why; no user config folder stops it.
t_ocambientread() {
  local d=$T/$CASE w=$T/$CASE/wt got u=$T/$CASE/config/opencode q
  ocreadyfx "$d"; mkdir -p "$u"; q=$(type -P jq); r() { hash -r; OCV=1.19.5 XDG_CONFIG_HOME=$1 OC_GUARD=$d/g/guard.mjs PATH=$d/bin:$PATH ocready "$w"; }
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> %q\nexec %q "$@"\n' "$d/jq-args" "$q" > "$d/bin/jq"; chmod +x "$d/bin/jq"
  got=$(r "$d/none") && [ "$(jq -c 'has("provider")' "$w.opencode.json")" = false ] && [ -z "$(ls -A "$w.ochome")" ] || fail "ocready with no user config folder: $got"
  echo '{"provider": {"a": {"x": 1}, "b": {"x": 1}}}' > "$u/config.json"; echo '{"provider": {"b": {"x": 2}}, "mcp": {}}' > "$u/opencode.json"
  printf '// mine\n{"provider": {"b": {"k": "sk-SECRET1", "f": "{file:keys/k}", "g": "{file:/abs/k}", "u": "http://h/* , ] */",}, /* x */},\n "mcp": {},}\n' > "$u/opencode.jsonc"
  got=$(r "$T/$CASE/config") && [ "$(jq -c .provider "$w.opencode.json")" = "$(jq -cn --arg f "{file:$u/keys/k}" '{a: {x: 1}, b: {x: 2, k: "sk-SECRET1", f: $f, g: "{file:/abs/k}", u: "http://h/* , ] */"}}')" ] \
    || fail "ocready on two provider files and a commented one with a relative key file: $got $(cat "$w.opencode.json")"
  [[ $(ls -l "$w.opencode.json") == -rw-------* ]] || fail "ocready wrote the card's config, which holds a provider key, readable by others: $(ls -l "$w.opencode.json")"
  [ -s "$d/jq-args" ] && ! grep -q SECRET1 "$d/jq-args" || fail "ocready put the user's provider key on jq's command line (or ran no jq on PATH): $(cat "$d/jq-args" 2>/dev/null)"
  printf '{"provider": ' > "$u/opencode.jsonc"
  got=$(r "$T/$CASE/config") && fail "ocready on a cut $u/opencode.jsonc that names a provider started: $got"
  [[ $got == "the OpenCode user config $u/opencode.jsonc names a provider and is not JSON (with comments) that holds one object"* ]] && [ ! -e "$w.opencode.json" ] \
    || fail "ocready on a cut provider file, or it left a config file: $got"
}

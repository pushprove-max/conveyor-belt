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
ls -d "$PWD".code/*/conveyor > "$STUB/oc-code" 2> /dev/null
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
  [ "$(head -n 1 "$STUB/oc-run")" = 'run --standalone --archived --model prov/mod-1 --format json --auto' ] && [ "$(sed -n 2p "$STUB/oc-run")" = "$wt" ] \
    || fail "OpenCode was not run on the model in the worktree: $(cat "$STUB/oc-run")"
  [ "$(head -n 1 "$STUB/oc-brief")" = '# Rules' ] && grep -q "^Conveyor card $c\. " "$STUB/oc-brief" && grep -qF 'body of 7' "$STUB/oc-brief" || fail "OpenCode was not given the card's prompt: $(head -c 300 "$STUB/oc-brief")"
  # The plugin is from the code the card runs: its copy of its commit (<worktree>.code/<commit>/conveyor, cardload())
  # when the stub saw one, the engine folder when it saw none.
  code=$(cat "$STUB/oc-code" 2>/dev/null)
  [ "$(cat "$STUB/oc-env")" = "$(printf '%s\n' "CLAUDE_PROJECT_DIR=$wt" "CONVEYOR_GUARD_SETTINGS=$wt.settings" "OPENCODE_CONFIG=$wt.opencode.json" OPENCODE_DISABLE_PROJECT_CONFIG=1)" ] \
    && [ "$(jq -c .plugin "$STUB/oc-config")" = "[\"file://${code:-$SRC}/opencode/v2\"]" ] || fail "OpenCode was not given the guard plugin and the card's settings: $(cat "$STUB/oc-env" "$STUB/oc-config")"
  [ "$(st 'select(.step == "build") | [.model, .effort, .tokens.claude, .usage, .stats.turns, .stats.tools] | tojson')" \
    = '["opencode:prov/mod-1",null,188,{"input":110,"write":50,"write1h":0,"read":2100,"output":28,"cost":0.025},2,{"bash":1}]' ] \
    || fail "the build line: $(st 'select(.step == "build")')"
  # Bug (#3053): the line named no CLI, and its tokens under claude read as a Claude Code session: cli names the seat's.
  [ "$(st 'select(.step == "build") | .cli')" = opencode ] || fail "the OpenCode build line's cli is not opencode: $(st 'select(.step == "build")')"
  [ ! -e "$STUB/sessions" ] || fail "Claude Code ran for an OpenCode model: $(cat "$STUB/sessions")"
  [ "$(st 'select(.step == "landed") | .issue')" = 7 ] || fail "the card did not land: $(st '"\(.step) \(.reason)"')"
  # The Rules panel names Default effort ("") for an OpenCode builder set with none, not the seed's medium, and offers
  # it OpenCode's six efforts (its model variants), as an OpenCode reviewer. Bug: the builder seat was offered none.
  # One snapshot serves this check and the price check below: each fresh one is made from the whole card records.
  snap=$(loop snapshot --fresh)
  [ "$(jq -c '.modelSettings.builder | [.model, .effort, .agent, .efforts, .clis.opencode.efforts]' <<<"$snap")" \
    = '["opencode:prov/mod-1","","opencode",["minimal","low","medium","high","xhigh","max"],["minimal","low","medium","high","xhigh","max"]]' ] \
    || fail "the Board's builder settings do not offer the OpenCode builder its six efforts at Default effort: $(jq -c .modelSettings.builder <<<"$snap")"
  # Bug: `control model` refused the OpenCode builder the efforts the Board offers it, so the Board could not save one;
  # or it took a name that is none of OpenCode's efforts.
  out=$(loop control model opencode prov/mod-1 turbo 2>&1); [ $? = 2 ] && grep -qF 'opencode takes no effort turbo (it takes minimal, low, medium, high, xhigh, max)' <<<"$out" \
    || fail "the OpenCode builder took an effort OpenCode has not: $out"
  out=$(loop control model opencode prov/mod-1 high 2>&1) && [ "$(jq -c .model "$ST/control.json")" = '{"cli":"opencode","model":"prov/mod-1","effort":"high"}' ] \
    || fail "the OpenCode builder's effort high, offered on the Board, was not saved: $out / $(jq -c .model "$ST/control.json")"
  # The Board prices the step at the dollars OpenCode reported.
  [ "$(jq -c --arg c "$c" '.metrics.cards[] | select(.card == $c) | [.metrics.timeline[] | select(.step == "build") | .usd]' <<<"$snap")" = '[0.025]' ] \
    || fail "the build is not priced at OpenCode's cost: $(jq -c --arg c "$c" '.metrics.cards[] | select(.card == $c) | .metrics.timeline' <<<"$snap")"
}

# Bugs (issue 3066): `control model|fix|test-fix opencode <model> <effort>` saved an effort the model has not ("Variant
# unavailable") or a model name OpenCode refuses (one with no provider), so every card then failed to start; or it ran
# OpenCode to check a model the host lists, set with no effort.
t_opencodeeffortset() {
  ocsetup
  # stub: each check run is counted (oc-checks); medium is no variant of prov/mod-1, and mod-1 is no model.
  cat > "$STUB/oc-cmd" <<'EOF'
echo "$*" >> "$STUB/oc-checks"
case " $* " in
  *' -m prov/mod-1#medium '*) echo '{"type":"error","error":{"type":"provider.no-route","message":"Variant unavailable for prov/mod-1: medium"}}'; exit 1 ;;
  *' -m mod-1 '* | *' -m mod-1#'*) echo '{"type":"error","error":{"type":"unknown","message":"Invalid model reference: mod-1"}}'; exit 1 ;;
esac
echo '{"type":"text","part":{"type":"text","text":"OK"}}'
EOF
  before=$(cat "$ST/control.json")
  out=$(loop control model opencode prov/mod-1 medium 2>&1); rc=$?
  [ "$rc" = 2 ] && grep -qF 'prov/mod-1 has no effort medium on OpenCode. Pick another effort, or Default effort.' <<<"$out" \
    && [ "$(cat "$ST/control.json")" = "$before" ] || fail "an effort OpenCode refuses (Variant unavailable) was not refused, or the record changed: $rc $out"
  [ "$(cat "$STUB/oc-checks")" = 'run --standalone --archived --format json -m prov/mod-1#medium' ] && [ "$(cat "$STUB/oc-brief")" = 'Reply with the one word OK.' ] \
    || fail "the check was not one OpenCode run of the model at the effort: $(cat "$STUB/oc-checks" "$STUB/oc-brief")"
  # With an effort too (bug: a model OpenCode refuses was saved when an effort came with it): the check runs mod-1#high.
  for s in model fix test-fix; do for e in '' high; do
    out=$(loop control "$s" opencode mod-1 ${e:+"$e"} 2>&1); rc=$?
    [ "$rc" = 2 ] && grep -qF 'OpenCode has no model mod-1. A model is <provider>/<model>, as `opencode models` lists it.' <<<"$out" \
      && [ "$(cat "$ST/control.json")" = "$before" ] && [ "$(tail -n 1 "$STUB/oc-checks")" = "run --standalone --archived --format json -m mod-1${e:+#$e}" ] \
      || fail "control $s ${e:-with no effort} took a model OpenCode refuses (Invalid model reference): $rc $out / $(tail -n 1 "$STUB/oc-checks")"
  done; done
  rm -f "$STUB/oc-checks"
  out=$(loop control model opencode prov/mod-1 2>&1) && [ ! -e "$STUB/oc-checks" ] || fail "a listed model with no effort was run to check it: $out $(cat "$STUB/oc-checks" 2>/dev/null)"
  for s in model:model fix:fix test-fix:testFix; do
    out=$(loop control "${s%%:*}" opencode prov/mod-1 high 2>&1) && [ "$(jq -c --arg k "${s#*:}" '.[$k]' "$ST/control.json")" = '{"cli":"opencode","model":"prov/mod-1","effort":"high"}' ] \
      && [ "$(tail -n 1 "$STUB/oc-checks")" = 'run --standalone --archived --format json -m prov/mod-1#high' ] \
      || fail "control ${s%%:*} did not save the effort OpenCode takes after one check run: $out / $(jq -c . "$ST/control.json") / $(cat "$STUB/oc-checks")"
  done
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

# Bugs: an OpenCode 2.x build runs unguarded: its config names a plugin file (2.x drops a plugin that is a file),
# or a plugin 2.x does not load (no "./server" export, no default {id, setup}, no execute.before hook), or it runs
# without --standalone in the shared service; a command the card guards refuse runs, or is refused without the guard's
# message; a rewritten command runs as written; a 2.x tool name (shell, write's path, patch) is not screened as the
# Claude tool it is; a tool with no Claude guard (subagent) is let through. The stub loads the plugin as OpenCode 2.x
# does (v2.4.1, checked by hand against a real one: the folder's package.json "./server" export, its default export's
# setup(), the hook it gives ctx.tool.hook("execute.before"), a throw as the call's error) from the config file the
# engine wrote. It runs the loop because t_opencodeguardrules calls guard.sh directly: only a run shows the plugin as
# the engine wires it for a 2.x session (the config file, its settings and the session's environment and options) screens the calls.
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
echo '{"type":"text","timestamp":1,"sessionID":"s1","part":{"type":"text","text":"Done."}}'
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
# space is refused as a marker, or a blank context line is dropped from the Edit; a hunk's context line ` *** End Patch`
# ends the screened range, so a later file's edit gets no call (endctx); a file section after the closing line is
# ignored, not refused (after); a last line ` *** End Patch` after an update (OpenCode 2.x trims it: the close) is
# context, the patch refused, and blank lines after `*** End of File` (skipped by OpenCode) give an Edit of "\n" (endsp).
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
  ["endsp", ok + " *** End Patch\n*** Update File: .claude/scripts/requirements.txt\n@@\n+# x\n*** End of File\n\n\n *** End Patch"],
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
  grep -qxF 'endsp [["Edit",{"file_path":"/w/a.txt","old_string":"one\n*** End Patch","new_string":"two\n*** End Patch","replace_all":false}],["Edit",{"file_path":"/w/.claude/scripts/requirements.txt","old_string":"","new_string":"# x","replace_all":false}]]' <<<"$out" \
    || fail "a patch closed by \" *** End Patch\" whose requirements.txt append has blank lines after *** End of File was refused or misread: $out"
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
  # Each command as cardsettings() writes the engine's ($q quotes the folder); the Grep group is its own (occardhooks()).
  pre=$(occardhooks "$d/main" "$(jq -n --arg d "$d" --arg q "'" '{hooks: {PreToolUse: [{matcher: "Grep", hooks: [{type: "command", command: "\($q)\($d)\($q)/crash.sh", onFailure: "block", timeout: 30}]}]}}')") \
    || fail "cardsettings() did not write the Grep group: $pre"
  jq -n --arg d "$d" --arg q "'" --argjson g "$pre" '{permissions: {deny: ["Read(**/secret.txt)"]}, hooks: {PreToolUse: ([
      {matcher: "Bash", hooks: [{type: "command", command: "\($q)\($d)\($q)/crash.sh", onFailure: "block"}]},
      {matcher: "Edit|Write", hooks: [{type: "command", command: "\($q)\($d)\($q)/deny.sh"}, {type: "command", command: "\($q)\($d)\($q)/crash.sh"}]},
      {matcher: "Read", hooks: [{type: "command", command: "\($q)\($d)\($q)/crash.sh"}]}] + $g)}}' > "$d/s.json"
  g() { jq -cn --arg t "$1" --argjson i "$2" '{tool_name: $t, tool_input: $i}' | CLAUDE_PROJECT_DIR=$d/wt bash "$SRC/opencode/guard.sh" "${3:-$d/s.json}" 2>&1; echo "rc=$?"; }
  [ "$(g Edit '{"file_path":"x"}')" = $'no edits to x\nrc=2' ] || fail "a JSON deny was not a refusal with its reason: $(g Edit '{"file_path":"x"}')"
  grep -qz "the guard crash.sh exited 1 and the card's settings mark its failure as blocking: the call is refused.*rc=2" <<<"$(g Bash '{"command":"ls"}')" \
    || fail "a blocking hook that crashed let the call through: $(g Bash '{"command":"ls"}')"
  # The Grep group runs behind the guard dispatcher, as cardsettings() writes a blocking group: its crashing guard
  # refuses the call naming itself, and its second failure stops the session, whose deny guard.sh reads as a refusal.
  [ "$(g Grep '{"pattern":"x"}')" = $'conveyor: the guard crash.sh failed to run: it crashed with exit 1: no error output. The call is refused.\nrc=2' ] \
    && grep -qx 'conveyor: the guard crash.sh failed to run: .* the session stops and the card blocks[.] rc=2' <<<"$(g Grep '{"pattern":"x"}' | paste -sd' ')" \
    || fail "the dispatcher's crashing guard on Grep {pattern: x} was not refused, then the session stopped: $(cat "$d/wt.guardfail" 2>&1)"
  [ "$(g Read '{"file_path":"a.txt"}')" = rc=0 ] || fail "a hook not marked blocking that crashed refused the call: $(g Read '{"file_path":"a.txt"}')"
  [ "$(g Read "{\"file_path\":\"$d/wt/sub/secret.txt\"}")" = "conveyor: the card's settings deny Read(**/secret.txt): $d/wt/sub/secret.txt is not to be read or written in a card session"$'\nrc=2' ] \
    || fail "a read the settings deny was not refused: $(g Read "{\"file_path\":\"$d/wt/sub/secret.txt\"}")"
  grep -qx rc=0 <<<"$(g Glob '{"pattern":"*"}')" || fail "Glob {pattern: *}, which no hook matches, was refused: $(g Glob '{"pattern":"*"}')"
  grep -qz 'cannot be read, so no guard can run on this call: it is refused.*rc=2' <<<"$(g Glob '{"pattern":"*"}' "$d/nosuch.json")" \
    || fail "with no settings file the call Glob {pattern: *} was allowed: $(g Glob '{"pattern":"*"}' "$d/nosuch.json")"
}

# Bugs: an OpenCode build starts with the guard plugin missing and runs unguarded; the card is blocked without saying
# why. It runs the loop: a direct ocready() call shows the refusal text, but not that the loop starts no OpenCode
# session and records that text as the card's block reason.
t_opencodenoguard() {
  ocsetup; echo 'echo two >> a.txt' > "$STUB/oc-cmd"
  CONVEYOR_OPENCODE_PLUGIN=$T/$CASE/nosuch/v2 loop run > "$STUB/log" 2>&1 # loop: the block reason a card records, which a direct ocready() call does not write
  [ ! -e "$STUB/oc-run" ] || fail "OpenCode started with the guard plugin missing"
  grep -qF "the OpenCode guard plugin $T/$CASE/nosuch/v2 (or guard.sh beside it) is missing: an OpenCode session would run without the command guards, so it does not start" <<<"$(st 'select(.step == "blocked") | .reason')" \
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

# Issue 3067: Conveyor runs OpenCode 2.x only. Bugs: an OpenCode 1.x is still taken (ocmajor() prints 1), so a 1.x
# session starts on the 1.x paths no check machine runs; or it is refused without the line that says to install 2.x;
# or the build blocks without that line as its reason. The shared stand-in (stubs/opencode) in its 1.x mode. It runs the
# loop for the reason t_opencodenoguard does.
t_opencodev1refused() {
  local want='OpenCode 1.4.0 is 1.x, and Conveyor runs OpenCode 2.x: install a 2.x release (npm install -g @opencode/cli), or take the OpenCode models out of models.allowed'
  setup "[$(issue 7 2026-01-01)]"; echo ok > "$STUB/opencode-answer"; echo 1.4.0 > "$STUB/opencode-version"
  tune '.models.allowed.opencode = ["opencode:p/m"]'; seatset model opencode:p/m
  fx_in 'ocmajor; echo "rc=$?"'
  [ "$(cat "$T/$CASE/run.out")" = "$want"$'\nrc=1' ] || fail "ocmajor on the stand-in's 1.4.0 did not fail with the 2.x install line: $(cat "$T/$CASE/run.out")"
  loop run > "$STUB/log" 2>&1 # loop: the block reason a card records, which a direct ocready() call does not write
  ! grep -q '^run ' "$STUB/sessions" 2>/dev/null && [[ $(st 'select(.step == "blocked") | .reason') == *"$want"* ]] \
    || fail "a build on OpenCode 1.4.0 started, or its block does not give the 2.x install line: $(cat "$STUB/sessions" 2>&1) / $(st 'select(.step == "blocked") | .reason')"
}

# ocmajor() (lib/paths.sh), the version gate of every OpenCode run, on each version line OpenCode could print. Bugs: a
# 1.x is taken (Conveyor runs 2.x only), or refused without the 2.x install line; a 2.x is refused, or the line 2.x
# prints (`opencode v2.4.1`) is; a 2.x whose run has no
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
1.19.5|none|refused: OpenCode 1.19.5 is 1.x, and Conveyor runs OpenCode 2.x: install a 2.x release (npm install -g @opencode/cli), or take the OpenCode models out of models.allowed
v1.0.150\nmore|none|refused: OpenCode v1.0.150 is 1.x, and Conveyor runs OpenCode 2.x: install a 2.x release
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
# v2/ missing, or with only its package.json there (no server.mjs), and runs unguarded; a 2.x config names a plugin
# file, which 2.x drops; a 1.x is taken, not refused with ocmajor()'s 2.x install line; it still prints a major
# version, which no caller reads now that OpenCode 2.x is the only one.
t_ocreadyversions() {
  local d=$T/$CASE w=$T/$CASE/wt got
  ocreadyfx "$d"
  r() { OCV=$1 OC_PLUGIN=$d/g/v2 PATH=$d/bin:$PATH ocready "$w"; }
  got=$(r 'opencode v2.4.1') && fail "ocready on 2.4.1 with no $d/g/v2 folder started: $got"
  [[ $got == "the OpenCode guard plugin $d/g/v2 (or guard.sh beside it) is missing"* ]] || fail "ocready on 2.4.1 with no v2 folder: $got"
  mkdir "$d/g/v2"; echo '{}' > "$d/g/v2/package.json"
  got=$(r 'opencode v2.4.1') && fail "ocready on 2.4.1 with a v2 folder holding no server.mjs started: $got"
  : > "$d/g/v2/server.mjs"; got=$(r 'opencode v2.4.1') || fail "ocready on 2.4.1 with its v2 folder refused: $got"
  [ -z "$got" ] && [ "$(jq -c .plugin "$w.opencode.json")" = "[\"file://$d/g/v2\"]" ] || fail "ocready on 2.4.1 printed '$got', config $(cat "$w.opencode.json")"
  got=$(r 1.19.5) && fail "ocready on 1.19.5 started: $got"
  [[ $got == 'OpenCode 1.19.5 is 1.x, and Conveyor runs OpenCode 2.x: install a 2.x release (npm install -g @opencode/cli)'* ]] || fail "ocready on 1.19.5 was not refused with the 2.x install line: $got"
}

# Bugs: with OpenCode models allowed, a Claude build is launched otherwise than before (its arguments, its settings,
# its effort), is given OpenCode's environment, or is run by OpenCode; its line is read as an OpenCode session's.
t_opencodeclaude() {
  ocsetup; seatset model m
  echo 'echo "${OPENCODE_CONFIG:-none} ${CONVEYOR_GUARD_SETTINGS:-none}" > "$STUB/claude-env"; echo two >> a.txt' > "$STUB/build"
  out=$(loop run 2>&1) || fail "run exited non-zero: $out"
  c=$(st 'select(.step == "picked") | .card')
  # The tools a build may not use are the engine's list (BUILDNOTOOLS, lib/session.sh), read there: sessionenv.test.sh checks its tools.
  nt=$(sed -n 's/^BUILDNOTOOLS=//p' "$SRC/lib/session.sh"); [ -n "$nt" ] || fail "no BUILDNOTOOLS line in lib/session.sh"
  [ "$(cat "$STUB/sessions")" = "-p --model m --effort medium --permission-mode bypassPermissions --disallowedTools $nt --setting-sources  --strict-mcp-config --settings $T/$CASE/cards/$c.settings --output-format stream-json --verbose" ] \
    || fail "the Claude build was not launched as before: $(cat "$STUB/sessions")"
  [ "$(cat "$STUB/claude-env")" = 'none none' ] && [ ! -e "$STUB/oc-run" ] || fail "the Claude build was given OpenCode's environment, or OpenCode ran: $(cat "$STUB/claude-env")"
  [ "$(st 'select(.step == "build") | [.model, .effort, .tokens.claude, .usage, .cli] | tojson')" = '["m","medium",35,{"input":10,"write":20,"write1h":0,"read":999,"output":5},"claude"]' ] \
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
  # A 429 and a 502 in OpenCode 2.x's shape (status, as 2.4.1 writes it), then an overload and a
  # lost connection that name no status (2.x's provider.internal and provider.transport; the transport one's words,
  # as 2.4.1 writes them when the connection drops in a response, name no reset or socket error: its type says it).
  ocrefused '{"type":"error","error":{"type":"provider.rate-limit","message":"Too Many Requests","status":429}}' \
    '{"type":"error","error":{"type":"provider.internal","message":"Bad Gateway","status":502}}' \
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
  echo '{"type":"error","error":{"type":"provider.bad-request","message":"Invalid request","status":400}}' > "$STUB/refusals"; : > "$STUB/calls"; : > "$STUB/waits"
  fx_in "$held"'session "$FXWT" "Build the issue."; echo "rc=$?"'
  [ "$(tail -n 1 "$T/$CASE/run.out")" = rc=1 ] && [ "$(wc -l < "$STUB/calls")" = 1 ] && [ ! -s "$STUB/waits" ] && cmp -s "$STUB/marked" "$ST/apierror" \
    && ! grep -q 'the model API refused' "$T/$CASE/run.out" || fail "an OpenCode 400 was tried again or marked as an API error: $(wc -l < "$STUB/calls") sessions, $(cat "$T/$CASE/run.out")"
  # Issue 3067: OpenCode 1.x's error shape (error.data.statusCode) is no longer read: its 502 is the card's own
  # failure too. Bug: APISAID still read 1.x's error.data, a reading no OpenCode Conveyor runs writes.
  echo '{"type":"error","error":{"name":"APIError","data":{"message":"Bad Gateway","statusCode":502}}}' > "$STUB/refusals"; : > "$STUB/calls"; : > "$STUB/waits"
  fx_in "$held"'session "$FXWT" "Build the issue."; echo "rc=$?"'
  [ "$(tail -n 1 "$T/$CASE/run.out")" = rc=1 ] && [ "$(wc -l < "$STUB/calls")" = 1 ] && [ ! -s "$STUB/waits" ] && cmp -s "$STUB/marked" "$ST/apierror" \
    && ! grep -q 'the model API refused' "$T/$CASE/run.out" || fail "an error event in OpenCode 1.x's shape (error.data.statusCode 502) was still read as an API error: $(wc -l < "$STUB/calls") sessions, $(cat "$T/$CASE/run.out")"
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
  [ "$(sed -n 2p "$STUB/oc-calls")" = 'run --standalone --archived --session ses_1 --model prov/mod-1 --format json --auto' ] && [ "$(cat "$STUB/fixbrief")" = 'the fix brief' ] \
    || fail "the OpenCode fix did not resume the build's session with the fix brief: $(cat "$STUB/oc-calls") / $(cat "$STUB/fixbrief")"
  [ "$(jq -c '[.resumedFix, .resumeLost]' "$T/$CASE/fix")" = '[true,null]' ] || fail "the resumed OpenCode fix's line has no resumedFix true: $(cat "$T/$CASE/fix")"
  [ "$(head -n 1 "$STUB/ocids")" = ses_1 ] && [ "$(wc -l < "$STUB/ocids")" = 4 ] || fail "<worktree>.ocids does not hold the build's and the fix's one session once: $(cat "$STUB/ocids")"
  # ses_7: the session of a try the loop stopped (stopped() and clean()) before session1() kept its id, named only by
  # <worktree>.out.
  [ "$(cat "$STUB/oc-deleted")" = "$(printf '%s\n' 'session delete ses_1' 'session delete ses_9' 'session delete ses_7')" ] && ! grep -q 'ocids left' "$T/$CASE/run.out" \
    || fail "tidy() given <worktree>.ocids $(paste -sd '|' "$STUB/ocids") and an output naming ses_7 did not delete ses_1, ses_9 and ses_7 alone and remove the file: $(cat "$STUB/oc-deleted" 2>&1) $(cat "$T/$CASE/run.out")"
}

# Issue 3066. Bugs: an OpenCode builder seat set to effort high starts its build, or the fix round that resumes it,
# with no variant (--model <provider>/<model> alone: session1() dropped the effort), its line keeps no effort, or a
# seat with no effort passes a variant all the same (the seed's medium) or names an effort on its line.
t_ocbuildeffort() {
  ocwarm; jq -c '.model.effort = "high"' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  fx_in 'session1 "$FXWT" brief build > "$T/$CASE/build" || exit 4; session1 "$FXWT" "the fix brief" fix fix > "$T/$CASE/fix" || exit 6'
  [ "$RC" = 0 ] || fail "the OpenCode build or fix at effort high exited $RC: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/oc-calls")" = "$(printf '%s\n' 'run --standalone --archived --model prov/mod-1#high --format json --auto' \
    'run --standalone --archived --session ses_1 --model prov/mod-1#high --format json --auto')" ] \
    || fail "the OpenCode build and its fix round did not run at the seat's effort high (#high): $(cat "$STUB/oc-calls")"
  [ "$(jq -r .effort "$T/$CASE/build")/$(jq -r .effort "$T/$CASE/fix")" = high/high ] \
    || fail "the OpenCode build and fix lines do not keep the effort high: $(cat "$T/$CASE/build" "$T/$CASE/fix")"
  jq -c '.model.effort = null' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"; : > "$STUB/oc-calls"
  fx_in 'session1 "$FXWT" brief build > "$T/$CASE/build" || exit 4'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/oc-calls")" = 'run --standalone --archived --model prov/mod-1 --format json --auto' ] && [ "$(jq -c 'has("effort")' "$T/$CASE/build")" = false ] \
    || fail "an OpenCode builder seat with no effort passed a variant, or its line names an effort: $RC $(cat "$STUB/oc-calls") $(cat "$T/$CASE/build")"
}

# Issue 3066. Bug: an OpenCode build whose model has no variant of the seat's effort (OpenCode's provider.no-route
# "Variant unavailable" error event, exit 1) is not read as a session that did not start (nostart()) with that
# reason, or is run again (at another effort, or as an API error) so a second session starts.
t_ocvariantgone() {
  ocwarm; jq -c '.model.effort = "medium"' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  printf 'echo %q; exit 1\n' '{"type":"error","error":{"type":"provider.no-route","message":"Variant unavailable for prov/mod-1: medium"}}' > "$STUB/oc-1"
  fx_in 'session "$FXWT" "Build the issue."; echo "rc=$?"; cp "$FXWT.spent" "$STUB/spent"'
  [ "$(tail -n 1 "$T/$CASE/run.out")" = rc=1 ] && [ "$(cat "$STUB/oc-calls")" = 'run --standalone --archived --model prov/mod-1#medium --format json --auto' ] \
    || fail "an OpenCode build refused with Variant unavailable did not fail after its one session: $(cat "$STUB/oc-calls") / $(cat "$T/$CASE/run.out")"
  grep -qF "OpenCode has no effort of the builder's for the model opencode:prov/mod-1 (Variant unavailable) (exit 1): set the builder to another effort, or Default effort" "$T/$CASE/run.out" \
    && grep -qF 'Variant unavailable for prov/mod-1: medium' "$T/$CASE/run.out" && [ "$(jq -c '.start | [.seat, .cli, .model]' "$STUB/spent")" = '["builder","opencode","opencode:prov/mod-1"]' ] \
    || fail "the Variant unavailable build was not read as not started with that reason: $(cat "$T/$CASE/run.out") / $(cat "$STUB/spent" 2>&1)"
  # Bug: the check session that puts the card back (startagain(): startnow(), then startcheck()) ran the model with no
  # variant, which answers, so the card was put back to meet "Variant unavailable" again at the same effort. Run 2 is
  # the check at medium, which OpenCode refuses again; run 3, after the seat is set to no effort, runs with none.
  printf 'echo %q; exit 1\n' '{"type":"error","error":{"type":"provider.no-route","message":"Variant unavailable for prov/mod-1: medium"}}' > "$STUB/oc-2"
  fx_in 's=$(startnow "$(jq -c .start "$STUB/spent")") || exit 4; startcheck "$s"; echo "check=$?"
    jq -c ".model.effort = null" "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"; s=$(startnow "$(jq -c .start "$STUB/spent")") || exit 5; startcheck "$s"; echo "check=$?"'
  [ "$RC" = 0 ] && [ "$(paste -sd ' ' "$T/$CASE/run.out")" = 'check=1 check=0' ] && [[ $(sed -n 2p "$STUB/oc-calls") == *' -m prov/mod-1#medium'* ]] && [[ $(sed -n 3p "$STUB/oc-calls") == *' -m prov/mod-1' ]] \
    || fail "the check session after Variant unavailable did not run at the seat's effort (medium, then none): $RC $(cat "$T/$CASE/run.out") / $(cat "$STUB/oc-calls")"
}

# Issue 3066. Bug: a warm OpenCode fix whose resumed session OpenCode refused at the seat's effort ("Variant
# unavailable", no answer, exit 1) was taken for a lost session (fixlost()) and run once more fresh at the same variant,
# so a second session started; it is a session that did not start (nostart()) with that reason.
t_ocwarmfixvariant() {
  ocwarm; jq -c '.model.effort = "medium"' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  printf 'echo %q; exit 1\n' '{"type":"error","error":{"type":"provider.no-route","message":"Variant unavailable for prov/mod-1: medium"}}' > "$STUB/oc-2"
  fx_in 'session1 "$FXWT" brief build > /dev/null || exit 4; session "$FXWT" "the fix brief" fix fix; echo "rc=$?"'
  [ "$(tail -n 1 "$T/$CASE/run.out")" = rc=1 ] && [ "$(wc -l < "$STUB/oc-calls")" = 2 ] && [[ $(sed -n 2p "$STUB/oc-calls") == *'--session ses_1 --model prov/mod-1#medium '* ]] \
    && grep -qF "OpenCode has no effort of the fix's for the model opencode:prov/mod-1 (Variant unavailable)" "$T/$CASE/run.out" && ! grep -q 'found no such session' "$T/$CASE/run.out" \
    || fail "a warm OpenCode fix refused with Variant unavailable started a second session, or was not read as not started: $(cat "$STUB/oc-calls") / $(cat "$T/$CASE/run.out")"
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
# Issue 2602. Bugs: the start check (startcheck()) runs OpenCode bare, not read-only as ocrun() does (--standalone
# --archived, the read-only agent, no project config), on another model, or loses OpenCode's exit.
t_ocstartcheck() {
  ocsetup; echo 'head -n 1 "$STUB/oc-run" >> "$STUB/runs"; printf "%s\n" "${OPENCODE_CONFIG_CONTENT:-none}" >> "$STUB/oc-perms"; exit "${OCRC:-0}"' > "$STUB/oc-cmd"
  fx_in 'c="{\"seat\": \"builder\", \"cli\": \"opencode\", \"model\": \"opencode:prov/mod-1\", \"account\": \"\"}"; startcheck "$c"; echo "rc=$?"; OCRC=3 startcheck "$c"; echo "rc=$?"'
  [ "$(paste -sd ' ' "$T/$CASE/run.out")" = 'rc=0 rc=3' ] && grep -qx OPENCODE_DISABLE_PROJECT_CONFIG=1 "$STUB/oc-env" && [ "$(cat "$STUB/runs")" = "$(printf '%s\n' 'run --standalone --archived --format json --agent conveyor-readonly -m prov/mod-1' 'run --standalone --archived --format json --agent conveyor-readonly -m prov/mod-1')" ] \
    || fail "startcheck on OpenCode v2.4.4, then on it exiting 3, did not run read-only (ocrun()) on prov/mod-1 and keep its exit: $(cat "$T/$CASE/run.out" "$STUB/runs" "$STUB/oc-env" 2>&1)"
  # Bug: the probe copies ocrun()'s flags but not its deny-all OPENCODE_CONFIG_CONTENT, so OpenCode may write and run
  # shell tools. Each of the two runs must deny every tool but read, glob, grep and list, in its own agent too.
  [ "$(wc -l < "$STUB/oc-perms")" = 2 ] && jq -se 'length == 2 and all(.[]; .permission as $p | .default_agent == "conveyor-readonly"
      and .agent["conveyor-readonly"] == {mode: "primary", permission: $p}
      and ($p | keys_unsorted) == ["*", "read", "glob", "grep", "list", "external_directory"] and ($p | del(.external_directory) | .["*"] == "deny" and ([.[]] - ["deny"] | all(. == "allow")))
      and $p.external_directory["*"] == "deny")' "$STUB/oc-perms" >/dev/null \
    || fail "startcheck on OpenCode did not run with every tool but reading denied (ocrun()'s OPENCODE_CONFIG_CONTENT): $(cat "$STUB/oc-perms" 2>&1)"
}

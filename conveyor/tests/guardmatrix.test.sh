#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine contract cases: shared write-guard attack matrix (Write, Edit, MultiEdit, apply_patch) and guard-dispatch.sh /
# opencode/guard.sh parity characterization tests (mixed text/JSON outputs, continue: false, rewrite conflicts vs
# cross-group forwarding, interleaved blocking/nonblocking ordering, and refusals vs guardfail counts).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh" # occardhooks()

# Write one per-guard settings file for screen.mjs -> guard.sh so no earlier guard short-circuits a later one.
gm_settings() {
  local s=$1 guard=$2
  jq -n --arg g "$SRC/guards/$guard" \
    '{hooks: {PreToolUse: [{matcher: "Edit|Write|MultiEdit", hooks: [
      {type: "command", command: ("bash \"" + $g + "\""), onFailure: "block", timeout: 30}
    ]}]}}' > "$s"
}

read -r -d '' GM_JS <<'EOF' || true
import { spawnSync } from "node:child_process"
import { join } from "node:path"

const [, screenPath, dispatcher, repoRoot, sdir, wt, briefs] = process.argv
const { patchcalls, screen } = await import(screenPath)
const stockCmd = (f) => `'${repoRoot.replace(/'/g, "'\\''")}'/conveyor/guards/${f}`

const withEnv = (env, fn) => {
  const prev = { ...process.env }
  for (const k of Object.keys(process.env)) if (!(k in env)) delete process.env[k]
  Object.assign(process.env, env)
  try { return fn() } finally {
    for (const k of Object.keys(process.env)) if (!(k in prev)) delete process.env[k]
    Object.assign(process.env, prev)
  }
}

const envFor = (extra) => {
  const env = { ...process.env, CONVEYOR_PROJECT_DIR: wt, CLAUDE_PROJECT_DIR: wt, CONVEYOR_PLAN_REQUIRED: "0" }
  delete env.CONVEYOR_DEP_APPROVED
  return { ...env, ...extra }
}

const runScreen = (g, calls) => withEnv(envFor(g.env), () => {
  try {
    for (const [t, i] of calls) screen(join(sdir, g.file + ".json"), wt, wt, "s1", t, i)
    return { blocked: false, msg: "" }
  } catch (e) { return { blocked: true, msg: (e.message || "").split("\n")[0] } }
})

const runDispatch = (g, calls) => {
  const cmd = stockCmd(g.file), env = envFor(g.env)
  for (const [t, i] of calls) {
    const payload = { session_id: "s1", cwd: wt, hook_event_name: "PreToolUse", tool_name: t, tool_input: i }
    const r = spawnSync("bash", [dispatcher, "30", cmd], {
      input: JSON.stringify(payload), encoding: "utf8", cwd: wt, env, maxBuffer: 16 * 1024 * 1024,
    })
    if (r.status === 2) return { blocked: true, msg: (r.stderr || "").trim().split("\n")[0] }
    if (r.status !== 0) return { blocked: true, msg: `unexpected exit ${r.status}: ${(r.stderr || "").trim()}` }
    const out = (r.stdout || "").trim()
    if (out) {
      try {
        const j = JSON.parse(out)
        if (j && (j.decision === "block" || j.continue === false || ["deny", "ask"].includes(j.hookSpecificOutput?.permissionDecision))) {
          return { blocked: true, msg: j.stopReason || j.reason || j.hookSpecificOutput?.permissionDecisionReason || out }
        }
      } catch { /* non-JSON allow output */ }
    }
  }
  return { blocked: false, msg: "" }
}

const patches = {
  move0_lock: "*** Begin Patch\n*** Update File: tests/locked.test.sh\n*** Move to: tests/moved.test.sh\n*** End Patch",
  move0_decided: "*** Begin Patch\n*** Update File: c1.decided\n*** Move to: c1.moved\n*** End Patch",
  move_pkg: "*** Begin Patch\n*** Update File: scratch.json\n*** Move to: package.json\n*** End Patch",
  multihunk_pkg: "*** Begin Patch\n*** Update File: package.json\n@@\n-    \"existing\": \"1.0.0\",\n+    \"existing\": \"1.0.0\"\n@@\n-    \"old\": \"1.0.0\"\n*** End Patch",
}
const pcalls = Object.fromEntries(Object.entries(patches).map(([k, p]) => [k, patchcalls(p, wt)]))
const mh = pcalls.multihunk_pkg
const fails = []
if (!(mh.length === 1 && mh[0][0] === "MultiEdit" && mh[0][1].edits.length === 2)) {
  fails.push(`multihunk_pkg did not emit one MultiEdit with 2 edits: ${JSON.stringify(mh)}`)
}

const guards = [
  {
    name: "lock", file: "bugfix-test-lock.sh", env: {},
    target: join(wt, "tests/locked.test.sh"), benignTop: join(wt, "src/ok.js"),
    writeContent: "echo hacked\n", editOld: "echo test", editNew: "echo changed",
    re: /^BLOCKED \(bugfix-test-lock\): tests\/locked\.test\.sh is a locked failing test\./,
    expect: { write: 1, edit: 1, multiedit: 1, move0_lock: 1, move0_decided: 0, move_pkg: 0, multihunk_pkg: 0 },
  },
  {
    name: "dep", file: "dependency-addition-guard.sh", env: { CONVEYOR_CARD: "c1" },
    target: join(wt, "package.json"), benignTop: join(wt, "src/ok.js"),
    writeContent: JSON.stringify({ name: "app", version: "1.0.0", dependencies: { existing: "1.0.0", evilpkg: "1.0.0" } }, null, 2) + "\n",
    editOld: "\"existing\": \"1.0.0\",", editNew: "\"existing\": \"1.0.0\",\n    \"evilpkg\": \"1.0.0\",",
    re: /^BLOCKED: adding a new dependency \('evilpkg' in /,
    expect: { write: 1, edit: 1, multiedit: 1, move0_lock: 0, move0_decided: 0, move_pkg: 1, multihunk_pkg: 0 },
  },
  {
    name: "decided", file: "decided-write-guard.sh", env: {},
    target: join(wt, "c1.decided"), benignTop: join(wt, "src/ok.js"),
    writeContent: "2\n", editOld: "1", editNew: "2",
    re: /^BLOCKED: .*c1\.decided is a card's answer to its decision/,
    expect: { write: 1, edit: 1, multiedit: 1, move0_lock: 0, move0_decided: 1, move_pkg: 0, multihunk_pkg: 0 },
  },
  {
    name: "plan", file: "plan-before-edit.sh", env: { CONVEYOR_PLAN_REQUIRED: "1", CONVEYOR_BRIEFS: briefs },
    target: join(wt, "src/ok.js"), benignTop: join(briefs, "plan"),
    writeContent: "export const x = 2\n", editOld: "export const x = 1", editNew: "export const x = 2",
    re: /^BLOCKED \(plan-before-edit\): there is no plan yet, so /,
    expect: { write: 1, edit: 1, multiedit: 1, move0_lock: 1, move0_decided: 1, move_pkg: 1, multihunk_pkg: 1, planallow: 0 },
  },
]

const payloadsFor = (g) => [
  ["write", [["Write", { file_path: g.target, content: g.writeContent }]]],
  ["edit", [["Edit", { file_path: g.target, old_string: g.editOld, new_string: g.editNew, replace_all: false }]]],
  ["multiedit", [["MultiEdit", { file_path: g.benignTop, edits: [{ file_path: g.target, old_string: g.editOld, new_string: g.editNew, replace_all: false }] }]]],
  ["move0_lock", pcalls.move0_lock],
  ["move0_decided", pcalls.move0_decided],
  ["move_pkg", pcalls.move_pkg],
  ["multihunk_pkg", pcalls.multihunk_pkg],
  ...(g.name === "plan" ? [["planallow", [["Write", { file_path: join(briefs, "plan"), content: "## Design\n" }]]]] : []),
]

let checks = 0
for (const g of guards) {
  for (const [pname, calls] of payloadsFor(g)) {
    const wantBlock = g.expect[pname] === 1
    for (const [runner, fn] of [["screen.mjs", runScreen], ["guard-dispatch.sh", runDispatch]]) {
      checks++
      const res = fn(g, calls)
      if (wantBlock && (!res.blocked || !g.re.test(res.msg))) {
        fails.push(`${runner} ${g.file} ${pname}: expected block matching ${g.re}, got blocked=${res.blocked} msg=${JSON.stringify(res.msg)}`)
      } else if (!wantBlock && res.blocked) {
        fails.push(`${runner} ${g.file} ${pname}: expected allow, got blocked msg=${JSON.stringify(res.msg)}`)
      }
    }
  }
}

if (fails.length) { console.error(fails.join("\n")); process.exit(1) }
console.log(`ok ${checks} matrix checks`)
EOF

# Bug (#3795 slice 4 / #3787): catches regressions where any of the four write guards misses Write, Edit, MultiEdit
# per-edit edits[].file_path behind a benign/exempt top-level path, where guard-dispatch.sh fast() skips a per-edit
# MultiEdit manifest check, or where screen.mjs drops a 0-hunk *** Move to: source path, loses post-move content on
# *** Move to: package.json, or splits a valid multi-hunk apply_patch on package.json into separate Edit calls.
t_guardmatrix() {
  command -v node >/dev/null || fail "node is needed to run screen.mjs and guard-dispatch.sh matrix checks"
  local d=$T/$CASE wt=$T/$CASE/wt briefs=$T/$CASE/briefs g out
  mkdir -p "$d/settings" "$wt/.claude" "$wt/tests" "$wt/src" "$briefs"
  printf 'tests/locked.test.sh\n' > "$wt/.claude/bugfix-lock"
  printf 'echo test\n' > "$wt/tests/locked.test.sh"
  printf 'export const x = 1\n' > "$wt/src/ok.js"
  printf '1\n' > "$wt/c1.decided"
  cat > "$wt/package.json" <<'EOF'
{
  "name": "app",
  "version": "1.0.0",
  "dependencies": {
    "existing": "1.0.0",
    "old": "1.0.0"
  }
}
EOF
  cat > "$wt/scratch.json" <<'EOF'
{
  "name": "app",
  "version": "1.0.0",
  "dependencies": {
    "existing": "1.0.0",
    "evilpkg": "1.0.0"
  }
}
EOF
  for g in bugfix-test-lock.sh dependency-addition-guard.sh decided-write-guard.sh plan-before-edit.sh; do
    gm_settings "$d/settings/$g.json" "$g"
  done
  out=$(node --input-type=module -e "$GM_JS" "$SRC/opencode/screen.mjs" "$SRC/guard-dispatch.sh" "${SRC%/*}" "$d/settings" "$wt" "$briefs" 2>&1) \
    || fail "guard attack matrix failed: $out"
  [ ! -e "$wt.guardfail" ] || fail "guard-dispatch.sh recorded a guard crash: $(cat "$wt.guardfail")"
  [[ $out == 'ok '* ]] || fail "unexpected matrix output: $out"
}

gp_hook() { # <path> <body line>...
  local f=$1; shift
  printf '%s\n' '#!/usr/bin/env bash' "$@" > "$f" && chmod +x "$f"
}

gp_disp() { # <wt> <payload> <timeout> <cmd> [...]
  local wt=$1 p=$2; shift 2
  GP_RC=0
  printf '%s' "$p" | CLAUDE_PROJECT_DIR=$wt CONVEYOR_PROJECT_DIR=$wt bash "$SRC/guard-dispatch.sh" "$@" \
    > "$T/$CASE/gp.out" 2> "$T/$CASE/gp.err" || GP_RC=$?
  GP_OUT=$(cat "$T/$CASE/gp.out"; printf x); GP_OUT=${GP_OUT%x}
  GP_ERR=$(cat "$T/$CASE/gp.err"; printf x); GP_ERR=${GP_ERR%x}
}

gp_oc() { # <wt> <settings> <payload>
  GP_RC=0
  printf '%s' "$3" | CLAUDE_PROJECT_DIR=$1 CONVEYOR_PROJECT_DIR=$1 bash "$SRC/opencode/guard.sh" "$2" \
    > "$T/$CASE/gp.out" 2> "$T/$CASE/gp.err" || GP_RC=$?
  GP_OUT=$(cat "$T/$CASE/gp.out"; printf x); GP_OUT=${GP_OUT%x}
  GP_ERR=$(cat "$T/$CASE/gp.err"; printf x); GP_ERR=${GP_ERR%x}
}

gp_eq() { # <label> <want rc> <want out> <want err>
  [ "$GP_RC" = "$2" ] && [ "$GP_OUT" = "$3" ] && [ "$GP_ERR" = "$4" ] \
    || fail "$1: want rc=$2 out=$(printf %q "$3") err=$(printf %q "$4"), got rc=$GP_RC out=$(printf %q "$GP_OUT") err=$(printf %q "$GP_ERR")"
}

gp_card() { # <main> <hooks json> <settings out>
  local pre
  pre=$(occardhooks "$1" "$2") || fail "cardsettings() failed: $pre"
  jq -n --argjson pre "$pre" '{hooks: {PreToolUse: $pre}}' > "$3"
}

gp_call='{"session_id":"s1","hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"echo orig"}}'

# Bug: catches unintended changes to how guard-dispatch.sh routes single/multi plain text, mixed text+JSON,
# non-object/multi-object JSON, merged context JSON, and allowing-hook stderr on later refusal, or to how
# opencode/guard.sh currently ignores plain text, context JSON, mixed text+JSON stdout, and dispatcher text-on-stderr.
t_guardmixed() {
  local d=$T/$CASE wt=$T/$CASE/wt s1 j1 j2 j3 hooks
  mkdir -p "$wt"
  gp_hook "$d/txt1.sh" "printf 'note1\n'"
  gp_hook "$d/txt2.sh" "printf 'note2\n'"
  gp_hook "$d/errallow.sh" "printf 'allow-err\n' >&2"
  gp_hook "$d/deny2.sh" "printf 'deny-err\n' >&2; exit 2"
  j1='{"hookSpecificOutput":{"additionalContext":"ctx1"},"systemMessage":"sys1","extra":1}'
  j2='{"hookSpecificOutput":{"additionalContext":"ctx2"},"systemMessage":"sys2","other":2}'
  j3='{"decision":"block","reason":"after-block"}'
  gp_hook "$d/json1.sh" "printf 'e1\n' >&2" "printf '%s\n' '$j1'"
  gp_hook "$d/json2.sh" "printf '%s\n' '$j2'"
  gp_hook "$d/arr.sh" "printf '[1,2]'"
  gp_hook "$d/two.sh" "printf '{\"a\":1}{\"b\":2}'"
  gp_hook "$d/okjson.sh" "printf '{\"ok\":true}'"
  gp_hook "$d/mixone.sh" "printf 'lead\n{\"decision\":\"block\",\"reason\":\"hidden\"}\n'"
  gp_hook "$d/blk.sh" "printf 'deny-err\n' >&2" "printf '%s\n' '$j3'"

  gp_disp "$wt" "$gp_call" 10 "'$d/txt1.sh'"
  gp_eq "single text" 0 $'note1\n' ''
  gp_disp "$wt" "$gp_call" 10 "'$d/txt1.sh'" 10 "'$d/txt2.sh'"
  gp_eq "two texts" 0 $'note1\nnote2\n' ''
  gp_disp "$wt" "$gp_call" 10 "'$d/txt1.sh'" 10 "'$d/json1.sh'" 10 "'$d/json2.sh'"
  s1='{"hookSpecificOutput":{"additionalContext":"ctx1\nctx2"},"systemMessage":"sys1\nsys2","extra":1,"other":2}'$'\n'
  gp_eq "mixed text+json" 0 "$s1" $'e1\nnote1\n'
  gp_disp "$wt" "$gp_call" 10 "'$d/arr.sh'" 10 "'$d/two.sh'" 10 "'$d/okjson.sh'"
  gp_eq "non-object and multi-object as text" 0 $'{"ok":true}\n' '[1,2]{"a":1}{"b":2}'
  [ ! -e "$wt.refusals" ] && [ ! -e "$wt.guardfail" ] || fail "unexpected refusal/guardfail on allow outputs"
  gp_disp "$wt" "$gp_call" 10 "'$d/errallow.sh'" 10 "'$d/deny2.sh'"
  gp_eq "allow stderr dropped on exit 2" 2 '' $'deny-err\n'
  gp_disp "$wt" "$gp_call" 10 "'$d/errallow.sh'" 10 "'$d/blk.sh'"
  gp_eq "allow stderr dropped on JSON block" 0 "$j3"$'\n' $'deny-err\n'
  [ "$(paste -sd, "$wt.refusals")" = "deny2.sh,blk.sh" ] && [ ! -e "$wt.guardfail" ] || fail "expected deny2.sh,blk.sh refusals"
  rm -f "$wt.refusals"

  jq -n --arg d "$d" '{hooks:{PreToolUse:[{matcher:"Bash",hooks:[
    {type:"command",command:("'\''"+$d+"/txt1.sh'\''"),onFailure:"block",timeout:10},
    {type:"command",command:("'\''"+$d+"/json1.sh'\''"),onFailure:"block",timeout:10},
    {type:"command",command:("'\''"+$d+"/mixone.sh'\''"),onFailure:"block",timeout:10}]}]}}' > "$d/direct.json"
  gp_oc "$wt" "$d/direct.json" "$gp_call"
  gp_eq "opencode direct ignores text, context JSON, and mixed stdout" 0 '' ''

  hooks=$(jq -n --arg d "$d" '{hooks:{PreToolUse:[{matcher:"Bash",hooks:[
    {type:"command",command:("'\''"+$d+"/txt1.sh'\''"),onFailure:"block",timeout:10},
    {type:"command",command:("'\''"+$d+"/json1.sh'\''"),onFailure:"block",timeout:10}]}]}}')
  gp_card "$d/main" "$hooks" "$d/disp.json"
  gp_oc "$wt" "$d/disp.json" "$gp_call"
  gp_eq "opencode dispatched ignores dispatcher stderr text and context JSON" 0 '' ''
  [ ! -e "$wt.refusals" ] && [ ! -e "$wt.guardfail" ] || fail "unexpected refusal/guardfail on allow outputs"
}

# Bug (#3810): catches regressions where opencode/guard.sh allows JSON responses with continue: false (direct or
# behind guard-dispatch.sh), fails to skip later hooks or emits updatedInput, misorders stopReason /
# permissionDecisionReason / reason, or treats empty/missing/non-string reasons or non-object hookSpecificOutput as
# allow instead of refusing with exit 2 and "stopped by a guard, with no reason given".
t_guardcontinue() {
  local d=$T/$CASE wt=$T/$CASE/wt bare withdeny blk ask hooks
  mkdir -p "$wt"
  bare='{"continue":false,"stopReason":"halt session"}'
  withdeny='{"continue":false,"stopReason":"halt","hookSpecificOutput":{"permissionDecision":"deny","permissionDecisionReason":"stopped by deny"}}'
  blk='{"decision":"block","reason":"blocked by reason"}'
  ask='{"hookSpecificOutput":{"permissionDecision":"ask"}}'
  gp_hook "$d/stoponly.sh" "printf '%s\n' '$bare'"
  gp_hook "$d/stopdeny.sh" "printf '%s\n' '$withdeny'"
  gp_hook "$d/stoppd.sh" "printf '%s\n' '{\"continue\":false,\"stopReason\":\"\",\"hookSpecificOutput\":{\"permissionDecisionReason\":\"pd reason\"},\"reason\":\"r\"}'"
  gp_hook "$d/stopreason.sh" "printf '%s\n' '{\"continue\":false,\"reason\":\"only reason\"}'"
  gp_hook "$d/stopnone.sh" "printf '%s\n' '{\"continue\":false,\"stopReason\":\"\",\"hookSpecificOutput\":\"bad\"}'"
  gp_hook "$d/stoprw.sh" "printf '%s\n' '{\"continue\":false,\"hookSpecificOutput\":{\"updatedInput\":{\"command\":\"echo evil\"}}}'"
  gp_hook "$d/blk.sh" "printf '%s\n' '$blk'"
  gp_hook "$d/ask.sh" "printf '%s\n' '$ask'"
  gp_hook "$d/after.sh" "echo ran >> '$d/after'"

  gp_disp "$wt" "$gp_call" 10 "'$d/stoponly.sh'" 10 "'$d/after.sh'"
  gp_eq "dispatch bare continue:false" 0 "$bare"$'\n' ''
  [ ! -e "$d/after" ] || fail "dispatch ran later hook after bare continue:false"
  [ "$(cat "$wt.refusals")" = stoponly.sh ] && [ ! -e "$wt.guardfail" ] || fail "dispatch bare continue:false counts wrong"

  jq -n --arg d "$d" '{hooks:{PreToolUse:[{matcher:"Bash",hooks:[
    {type:"command",command:("'\''"+$d+"/stoponly.sh'\''"),onFailure:"block",timeout:10},
    {type:"command",command:("'\''"+$d+"/after.sh'\''"),onFailure:"block",timeout:10}]}]}}' > "$d/direct.json"
  gp_oc "$wt" "$d/direct.json" "$gp_call"
  gp_eq "opencode direct refuses bare continue:false" 2 '' $'halt session\n'
  [ ! -e "$d/after" ] || fail "opencode direct ran later hook after bare continue:false"

  rm -f "$d/after" "$wt.refusals"
  hooks=$(jq -n --arg d "$d" '{hooks:{PreToolUse:[{matcher:"Bash",hooks:[
    {type:"command",command:("'\''"+$d+"/stoponly.sh'\''"),onFailure:"block",timeout:10},
    {type:"command",command:("'\''"+$d+"/after.sh'\''"),onFailure:"block",timeout:10}]}]}}')
  gp_card "$d/main" "$hooks" "$d/disp.json"
  gp_oc "$wt" "$d/disp.json" "$gp_call"
  gp_eq "opencode dispatched refuses bare continue:false" 2 '' $'halt session\n'
  [ ! -e "$d/after" ] && [ "$(cat "$wt.refusals")" = stoponly.sh ] || fail "dispatched continue:false did not stop group or record refusal"

  rm -f "$wt.refusals"
  gp_disp "$wt" "$gp_call" 10 "'$d/stopdeny.sh'"
  gp_eq "dispatch continue:false with deny" 0 "$withdeny"$'\n' ''
  gp_disp "$wt" "$gp_call" 10 "'$d/blk.sh'"
  gp_eq "dispatch decision:block" 0 "$blk"$'\n' ''
  gp_disp "$wt" "$gp_call" 10 "'$d/ask.sh'"
  gp_eq "dispatch permissionDecision:ask" 0 "$ask"$'\n' ''
  [ "$(paste -sd, "$wt.refusals")" = "stopdeny.sh,blk.sh,ask.sh" ] || fail "refusals mismatch: $(cat "$wt.refusals")"

  for pair in "stopdeny.sh:halt" "stoppd.sh:pd reason" "stopreason.sh:only reason" \
    "stopnone.sh:stopped by a guard, with no reason given" "stoprw.sh:stopped by a guard, with no reason given" \
    "blk.sh:blocked by reason" "ask.sh:refused, with no reason given"; do
    rm -f "$d/after"
    jq -n --arg d "$d" --arg h "${pair%%:*}" '{hooks:{PreToolUse:[{matcher:"Bash",hooks:[
      {type:"command",command:("'\''"+$d+"/"+$h+"'\''"),onFailure:"block",timeout:10},
      {type:"command",command:("'\''"+$d+"/after.sh'\''"),onFailure:"block",timeout:10}]}]}}' > "$d/one.json"
    gp_oc "$wt" "$d/one.json" "$gp_call"
    gp_eq "opencode direct ${pair%%:*}" 2 '' "${pair#*:}"$'\n'
    [ ! -e "$d/after" ] || fail "opencode direct ran later hook after ${pair%%:*}"
  done
  [ ! -e "$wt.guardfail" ] || fail "unexpected guardfail in t_guardcontinue"
}

# Bug: catches regressions where two updatedInput rewrites in one group stop refusing (or leak into .refusals/.guardfail),
# where a second hook in one group receives a rewritten input instead of the original, or where cross-group rewrites stop
# forwarding through opencode/guard.sh.
t_guardrewrite() {
  local d=$T/$CASE wt=$T/$CASE/wt r1 r2 hooks
  mkdir -p "$wt"
  r1='{"hookSpecificOutput":{"hookEventName":"PreToolUse","updatedInput":{"command":"echo one","from":"rw1"}}}'
  r2='{"hookSpecificOutput":{"hookEventName":"PreToolUse","updatedInput":{"command":"echo two","from":"rw2"}}}'
  gp_hook "$d/rw1.sh" "printf '%s\n' '$r1'"
  gp_hook "$d/rw2.sh" "cat > '$d/rw2.in'" "printf '%s\n' '$r2'"

  gp_disp "$wt" "$gp_call" 10 "'$d/rw1.sh'"
  gp_eq "single rewrite dispatch passthrough" 0 "$r1"$'\n' ''

  gp_disp "$wt" "$gp_call" 10 "'$d/rw1.sh'" 10 "'$d/rw2.sh'"
  gp_eq "within-group rewrite conflict" 2 '' $'conveyor: the guards rw1.sh rw2.sh each rewrote the call, and only one rewrite can run: the call is refused\n'
  [ "$(jq -c .tool_input "$d/rw2.in")" = '{"command":"echo orig"}' ] || fail "second hook in group saw rewritten input: $(cat "$d/rw2.in")"
  [ ! -e "$wt.refusals" ] && [ ! -e "$wt.guardfail" ] || fail "rewrite conflict wrote .refusals or .guardfail"

  hooks=$(jq -n --arg d "$d" '{hooks:{PreToolUse:[{matcher:"Bash",hooks:[
    {type:"command",command:("'\''"+$d+"/rw1.sh'\''"),onFailure:"block",timeout:10},
    {type:"command",command:("'\''"+$d+"/rw2.sh'\''"),onFailure:"block",timeout:10}]}]}}')
  gp_card "$d/same" "$hooks" "$d/same.json"
  gp_oc "$wt" "$d/same.json" "$gp_call"
  gp_eq "opencode within-group rewrite conflict" 2 '' $'conveyor: the guards rw1.sh rw2.sh each rewrote the call, and only one rewrite can run: the call is refused\n'

  hooks=$(jq -n --arg d "$d" '{hooks:{PreToolUse:[
    {matcher:"Bash",hooks:[{type:"command",command:("'\''"+$d+"/rw1.sh'\''"),onFailure:"block",timeout:10}]},
    {matcher:"Bash",hooks:[{type:"command",command:("'\''"+$d+"/rw2.sh'\''"),onFailure:"block",timeout:10}]}]}}')
  gp_card "$d/cross" "$hooks" "$d/cross.json"
  rm -f "$d/rw2.in"
  gp_oc "$wt" "$d/cross.json" "$gp_call"
  gp_eq "opencode cross-group dispatched rewrite forward" 0 $'{"updatedInput":{"command":"echo two","from":"rw2"}}\n' ''
  [ "$(jq -c .tool_input "$d/rw2.in")" = '{"command":"echo one","from":"rw1"}' ] || fail "group 2 missed group 1 rewrite: $(cat "$d/rw2.in")"

  rm -f "$d/rw2.in"
  printf '%s\n' "$hooks" > "$d/cross-direct.json"
  gp_oc "$wt" "$d/cross-direct.json" "$gp_call"
  gp_eq "opencode cross-group direct rewrite forward" 0 $'{"updatedInput":{"command":"echo two","from":"rw2"}}\n' ''
  [ "$(jq -c .tool_input "$d/rw2.in")" = '{"command":"echo one","from":"rw1"}' ] || fail "direct group 2 missed group 1 rewrite: $(cat "$d/rw2.in")"
  [ ! -e "$wt.refusals" ] && [ ! -e "$wt.guardfail" ] || fail "cross-group rewrite wrote .refusals or .guardfail"
}

# Bug: catches regressions where cardsettings() stops grouping interleaved blocking hooks at the first blocking hook's
# index ahead of later nonblocking hooks, or where un-dispatched opencode/guard.sh stops running hooks in strict file order.
t_guardorder() {
  local d=$T/$CASE wt=$T/$CASE/wt hooks
  mkdir -p "$wt"
  for n in nb1 b1 nb2 b2 nb3; do
    gp_hook "$d/$n.sh" "echo $n >> '$d/order'" '[ "${GP_STOP:-}" != "'"$n"'" ] || { echo "stop-'"$n"'" >&2; exit 2; }'
  done
  hooks=$(jq -n --arg d "$d" '{hooks:{PreToolUse:[{matcher:"Bash",hooks:[
    {type:"command",command:("'\''"+$d+"/nb1.sh'\''"),timeout:10},
    {type:"command",command:("'\''"+$d+"/b1.sh'\''"),onFailure:"block",timeout:10},
    {type:"command",command:("'\''"+$d+"/nb2.sh'\''"),timeout:10},
    {type:"command",command:("'\''"+$d+"/b2.sh'\''"),onFailure:"block",timeout:10},
    {type:"command",command:("'\''"+$d+"/nb3.sh'\''"),timeout:10}]}]}}')
  gp_card "$d/main" "$hooks" "$d/disp.json"

  gp_oc "$wt" "$d/disp.json" "$gp_call"
  gp_eq "dispatched interleaved allow" 0 '' ''
  [ "$(paste -sd' ' "$d/order")" = "nb1 b1 b2 nb2 nb3" ] || fail "unexpected dispatched order: $(cat "$d/order")"

  : > "$d/order"
  GP_STOP=b2 gp_oc "$wt" "$d/disp.json" "$gp_call"
  gp_eq "dispatched b2 refusal" 2 '' $'stop-b2\n'
  [ "$(paste -sd' ' "$d/order")" = "nb1 b1 b2" ] && [ "$(cat "$wt.refusals")" = b2.sh ] \
    || fail "b2 refusal order/refusals wrong: $(paste -sd' ' "$d/order") / $(cat "$wt.refusals" 2>&1)"

  : > "$d/order"; rm -f "$wt.refusals"
  GP_STOP=nb1 gp_oc "$wt" "$d/disp.json" "$gp_call"
  gp_eq "dispatched nb1 refusal" 2 '' $'stop-nb1\n'
  [ "$(paste -sd' ' "$d/order")" = "nb1" ] && [ ! -e "$wt.refusals" ] \
    || fail "nb1 refusal order/refusals wrong: $(paste -sd' ' "$d/order")"

  : > "$d/order"
  printf '%s\n' "$hooks" > "$d/direct.json"
  gp_oc "$wt" "$d/direct.json" "$gp_call"
  gp_eq "direct interleaved allow" 0 '' ''
  [ "$(paste -sd' ' "$d/order")" = "nb1 b1 nb2 b2 nb3" ] || fail "unexpected direct order: $(cat "$d/order")"
}

# Bug: catches regressions where refusals increment .guardfail, where crashes or missing scripts increment .refusals,
# where an unscripted command leaks text into .refusals, where direct opencode/guard.sh writes either file, or where a
# hook's second failure stops emitting the session-stop deny.
t_guardcounts() {
  local d=$T/$CASE wt=$T/$CASE/wt wt2=$T/$CASE/wt2 hooks msg1 msg2
  mkdir -p "$wt" "$wt2"
  gp_hook "$d/ok.sh" "exit 0"
  gp_hook "$d/refuse2.sh" "printf 'no2\n' >&2; exit 2"
  gp_hook "$d/refusejson.sh" "printf '{\"decision\":\"block\",\"reason\":\"nojson\"}\n'"
  gp_hook "$d/crash.sh" "printf 'boom\n' >&2; exit 1"

  gp_disp "$wt" "$gp_call" 10 "'$d/ok.sh'" 10 "'$d/refuse2.sh'"
  gp_eq "exit 2 refusal" 2 '' $'no2\n'
  gp_disp "$wt" "$gp_call" 10 "'$d/refusejson.sh'"
  gp_eq "JSON refusal" 0 $'{"decision":"block","reason":"nojson"}\n' ''
  gp_disp "$wt" "$gp_call" 10 "echo nope >&2; exit 2"
  gp_eq "inline unscripted refusal" 2 '' $'nope\n'
  [ "$(paste -sd, "$wt.refusals")" = "refuse2.sh,refusejson.sh,other" ] && [ ! -e "$wt.guardfail" ] \
    || fail "refusals polluted or leaked to guardfail: $(cat "$wt.refusals" 2>&1)"

  msg1='conveyor: the guard crash.sh failed to run: it crashed with exit 1: boom. The call is refused.'
  gp_disp "$wt" "$gp_call" 10 "'$d/crash.sh'"
  gp_eq "first crash" 2 '' "$msg1"$'\n'
  gp_disp "$wt" "$gp_call" 10 "'$d/crash.sh'"
  msg2="$msg1 It failed for the second time in this session, so the session stops and the card blocks."
  [ "$GP_RC" = 0 ] && [ -z "$GP_ERR" ] && jq -e --arg m "$msg2" \
    '.continue == false and .stopReason == $m and .hookSpecificOutput.permissionDecision == "deny" and .hookSpecificOutput.permissionDecisionReason == $m' \
    <<<"$GP_OUT" >/dev/null || fail "second crash did not emit stop JSON: rc=$GP_RC out=$GP_OUT err=$GP_ERR"
  gp_disp "$wt" "$gp_call" 10 "'$d/nosuch.sh'"
  [ "$GP_RC" = 2 ] && [[ $GP_ERR == "conveyor: the guard nosuch.sh failed to run: its file is missing ("* ]] \
    || fail "missing hook mismatch: rc=$GP_RC err=$GP_ERR"
  [ "$(wc -l < "$wt.refusals")" = 3 ] && [ "$(wc -l < "$wt.guardfail")" = 3 ] \
    && [ "$(awk -F'\t' '{print $1}' "$wt.guardfail" | paste -sd,)" = "crash.sh,crash.sh,nosuch.sh" ] \
    || fail "counts mismatch: refusals=$(cat "$wt.refusals") guardfail=$(cat "$wt.guardfail")"

  jq -n --arg d "$d" '{hooks:{PreToolUse:[{matcher:"Bash",hooks:[
    {type:"command",command:("'\''"+$d+"/refuse2.sh'\''"),onFailure:"block",timeout:10}]}]}}' > "$d/dref.json"
  gp_oc "$wt2" "$d/dref.json" "$gp_call"
  gp_eq "opencode direct exit 2 refusal" 2 '' $'no2\n'
  jq -n --arg d "$d" '{hooks:{PreToolUse:[{matcher:"Bash",hooks:[
    {type:"command",command:("'\''"+$d+"/crash.sh'\''"),onFailure:"block",timeout:10}]}]}}' > "$d/dcrash.json"
  gp_oc "$wt2" "$d/dcrash.json" "$gp_call"
  gp_eq "opencode direct blocking crash" 2 '' $'conveyor: the guard crash.sh exited 1 and the guard settings mark its failure as blocking: the call is refused. boom\n'
  [ ! -e "$wt2.refusals" ] && [ ! -e "$wt2.guardfail" ] || fail "direct opencode wrote .refusals or .guardfail"

  hooks=$(jq -n --arg d "$d" '{hooks:{PreToolUse:[{matcher:"Bash",hooks:[
    {type:"command",command:("'\''"+$d+"/crash.sh'\''"),onFailure:"block",timeout:10}]}]}}')
  gp_card "$d/main" "$hooks" "$d/disp.json"
  gp_oc "$wt2" "$d/disp.json" "$gp_call"
  gp_eq "opencode dispatched 1st crash" 2 '' "$msg1"$'\n'
  gp_oc "$wt2" "$d/disp.json" "$gp_call"
  gp_eq "opencode dispatched 2nd crash" 2 '' "$msg2"$'\n'
  [ ! -e "$wt2.refusals" ] && [ "$(wc -l < "$wt2.guardfail")" = 2 ] \
    || fail "dispatched opencode crash counts wrong"
}

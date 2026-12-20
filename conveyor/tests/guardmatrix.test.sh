#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine contract case: shared write-guard attack matrix running Write, Edit, MultiEdit (benign top-level file_path with
# sensitive edits[].file_path), 0-hunk apply_patch *** Move to:, *** Move to: onto package.json, and valid multi-hunk
# apply_patch on package.json through both conveyor/opencode/screen.mjs (patchcalls() + screen()) and
# conveyor/guard-dispatch.sh (stock command form so fast() is exercised) against bugfix-test-lock.sh,
# dependency-addition-guard.sh, decided-write-guard.sh, and plan-before-edit.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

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

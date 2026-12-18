#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the fast path of the OpenCode 2.x guard plugin (README.md, OpenCode builder): a read, grep or glob call
# that no guard of the card's settings covers runs with no spawn of guard.sh (unguarded, ../opencode/screen.mjs).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$(dirname "${BASH_SOURCE[0]}")/helpers/guardspawn.sh" # gsprep(), gshook()

# Bugs: a 2.x read, glob or grep call that no hook and no deny rule covers still spawns guard.sh (no fast path); a read
# or grep the deny rules cover (Grep(private): by its worktree path alone), or a read a hook's matcher names, runs on
# the fast path unrefused; a settings shape the fast path does not know (a regex matcher, a bracket glob, hooks that
# are no object, a missing file) runs on it in place of guard.sh's refusal; a shell, edit, write or patch call skips
# guard.sh. The plugin's execute.before hook is called directly, as OpenCode 2.x calls it; a `bash` first on PATH
# counts each spawn of guard.sh.
t_ocfastpath() {
  command -v node >/dev/null || fail "node is needed to load the guard plugin as OpenCode would"
  d=$T/$CASE; w=$d/wt; mkdir -p "$w/sub" "$d/bin"
  gsprep "$d" || fail "the refusing hook and the bash that counts guard.sh's runs could not be made in $d"
  jq -n --argjson e "$(gshook "$d" 'Edit|Write')" --argjson b "$(gshook "$d" Bash)" \
    '{permissions: {deny: ["Read(**/secret.txt)", "Grep(private)"]}, hooks: {PreToolUse: [$e, $b]}}' > "$d/s.json"
  jq -n --argjson r "$(gshook "$d" 'Edit|Read')" '{hooks: {PreToolUse: [$r]}}' > "$d/read.json"
  jq -n --argjson r "$(gshook "$d" '.*')" '{hooks: {PreToolUse: [$r]}}' > "$d/regex.json"
  jq -n '{permissions: {deny: ["Read(**/[s]ecret.txt)"]}}' > "$d/bracket.json"
  jq -n '{hooks: []}' > "$d/list.json"
  out=$(cd "$w" && PATH=$d/bin:$PATH CLAUDE_PROJECT_DIR=$w node --input-type=module -e '
import { readFileSync } from "node:fs"
const [p, d] = process.argv.slice(1)
const hooks = {}
await (await import(p)).default.setup({ tool: { hook: async (name, fn) => { hooks[name] = fn } } })
const spawns = () => readFileSync(d + "/spawns", "utf8").split("\n").length - 1
const patch = "*** Begin Patch\n*** Update File: a.txt\n@@\n-one\n+two\n*** End Patch"
const calls = [["s", "read", { path: "a.txt" }], ["s", "glob", { pattern: "*" }], ["s", "grep", { pattern: "x", path: "sub" }],
  ["s", "read", { path: "sub/secret.txt" }], ["s", "grep", { pattern: "x", path: "private" }], ["s", "shell", { command: "ls" }],
  ["s", "edit", { path: "a.txt", oldString: "one", newString: "two" }], ["s", "write", { path: "a.txt", content: "x" }],
  ["s", "patch", { patchText: patch }], ["read", "read", { path: "a.txt" }], ["regex", "glob", { pattern: "*" }],
  ["bracket", "read", { path: "sub/secret.txt" }], ["list", "read", { path: "a.txt" }], ["nosuch", "read", { path: "a.txt" }]]
for (const [s, tool, input] of calls) {
  process.env.CONVEYOR_GUARD_SETTINGS = d + "/" + s + ".json"
  const n = spawns(); let r = "allowed"
  try { await hooks["execute.before"]({ tool, sessionID: "s1", id: "c1", input }) } catch (e) { r = "refused: " + e.message.split("\n")[0] }
  console.log(s + " " + tool + " " + (tool === "patch" ? "a.txt" : JSON.stringify(input)) + " spawns " + (spawns() - n) + " " + r)
}' "$SRC/opencode/v2/server.mjs" "$d" 2>&1) || fail "node failed: $out"
  for c in 'read {"path":"a.txt"}' 'glob {"pattern":"*"}' 'grep {"pattern":"x","path":"sub"}'; do
    grep -qxF "s $c spawns 0 allowed" <<<"$out" || fail "the call $c, which no hook and no deny rule of s.json covers, was refused or spawned guard.sh: $out"
  done
  grep -qxF "s read {\"path\":\"sub/secret.txt\"} spawns 1 refused: conveyor: the card's settings deny Read(**/secret.txt): $w/sub/secret.txt is not to be read or written in a card session" <<<"$out" \
    && grep -qxF "s grep {\"pattern\":\"x\",\"path\":\"private\"} spawns 1 refused: conveyor: the card's settings deny Grep(private): $w/private is not to be read or written in a card session" <<<"$out" \
    || fail "read {path: sub/secret.txt} or grep {path: private} (denied by its worktree path alone), which s.json denies, was not refused through guard.sh: $out"
  for c in 'shell {"command":"ls"}' 'edit {"path":"a.txt","oldString":"one","newString":"two"}' 'write {"path":"a.txt","content":"x"}' 'patch a.txt'; do
    grep -qxF "s $c spawns 1 refused: hooked" <<<"$out" || fail "the call $c under s.json's Bash and Edit|Write hooks was not refused by the hook through guard.sh: $out"
  done
  grep -qxF 'read read {"path":"a.txt"} spawns 1 refused: hooked' <<<"$out" && grep -qxF 'regex glob {"pattern":"*"} spawns 1 refused: hooked' <<<"$out" \
    || fail "read a.txt under read.json's Edit|Read hook, or glob under regex.json's .* matcher, ran on the fast path: $out"
  grep -qxF "bracket read {\"path\":\"sub/secret.txt\"} spawns 1 refused: conveyor: the card's settings deny Read(**/[s]ecret.txt): $w/sub/secret.txt is not to be read or written in a card session" <<<"$out" \
    && grep -qF 'list read {"path":"a.txt"} spawns 1 refused: conveyor: the PreToolUse hooks of the guard settings file' <<<"$out" \
    && grep -qF 'nosuch read {"path":"a.txt"} spawns 1 refused: conveyor: the guard settings file '"$d"'/nosuch.json cannot be read' <<<"$out" \
    || fail "read sub/secret.txt under Read(**/[s]ecret.txt), or read a.txt under hooks [] or no settings file, ran on the fast path: $out"
}

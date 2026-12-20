#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: apply_patch screening in conveyor/opencode/screen.mjs (patchcalls()) through the real card guards
# bugfix-test-lock.sh and dependency-addition-guard.sh (guard.sh). Covers 0-hunk *** Move to: of locked tests,
# reconstructed post-move target content on *** Move to:, multi-hunk *** Update File: as one MultiEdit payload, and
# fail-closed refusals on malformed or ambiguous moves.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Write a minimal settings file wiring bugfix-test-lock.sh and dependency-addition-guard.sh on Edit|Write|MultiEdit.
ps_settings() {
  local s=$1
  jq -n --arg g1 "$SRC/guards/bugfix-test-lock.sh" --arg g2 "$SRC/guards/dependency-addition-guard.sh" \
    '{hooks: {PreToolUse: [{matcher: "Edit|Write|MultiEdit", hooks: [
      {type: "command", command: ("bash \"" + $g1 + "\""), onFailure: "block", timeout: 30},
      {type: "command", command: ("bash \"" + $g2 + "\""), onFailure: "block", timeout: 30}
    ]}]}}' > "$s"
}

# Run named patch cases in one Node process: patchcalls() + screen() through guard.sh.
# Each line of stdout is: <name> ok | refused: <first line>
ps_run() {
  local wt=$1 settings=$2 js=$3
  node --input-type=module -e "$js" "$SRC/opencode/screen.mjs" "$settings" "$wt" 2>&1
}

# Bug (#3787): a 0-hunk *** Move to: emitted only Write for the destination path and dropped the source path, so
# bugfix-test-lock.sh never blocked moving a locked test file (including via sub/../).
t_patchmovelock() {
  command -v node >/dev/null || fail "node is needed to run patchcalls() and screen()"
  local d=$T/$CASE wt=$T/$CASE/wt out
  mkdir -p "$wt/.claude" "$wt/tests" "$wt/sub"
  ps_settings "$d/s.json"
  printf 'tests/locked.test.sh\n' > "$wt/.claude/bugfix-lock"
  printf 'echo test\n' > "$wt/tests/locked.test.sh"
  printf 'echo free\n' > "$wt/tests/free.test.sh"
  out=$(ps_run "$wt" "$d/s.json" '
const { patchcalls, screen } = await import(process.argv[1])
const [, , settings, wt] = process.argv
const cases = [
  ["direct", "*** Begin Patch\n*** Update File: tests/locked.test.sh\n*** Move to: tests/other.test.sh\n*** End Patch"],
  ["dotdot", "*** Begin Patch\n*** Update File: sub/../tests/locked.test.sh\n*** Move to: tests/other.test.sh\n*** End Patch"],
  ["free", "*** Begin Patch\n*** Update File: tests/free.test.sh\n*** Move to: tests/free2.test.sh\n*** End Patch"],
]
for (const [n, p] of cases) {
  try {
    for (const [t, i] of patchcalls(p, wt)) screen(settings, wt, wt, "s1", t, i)
    console.log(n + " ok")
  } catch (e) { console.log(n + " refused: " + e.message.split("\n")[0]) }
}
') || fail "node failed: $out"
  grep -qx 'direct refused: BLOCKED (bugfix-test-lock): tests/locked.test.sh is a locked failing test. Fix the code, not the test.' <<<"$out" \
    || fail "0-hunk move of locked test was not blocked: $out"
  grep -qx 'dotdot refused: BLOCKED (bugfix-test-lock): tests/locked.test.sh is a locked failing test. Fix the code, not the test.' <<<"$out" \
    || fail "0-hunk move of locked test via sub/../ was not blocked: $out"
  grep -qx 'free ok' <<<"$out" || fail "0-hunk move of unlocked test was falsely blocked: $out"
}

# Bug (#3787): *** Move to: emitted only the hunk's + lines instead of the reconstructed post-move file content, so
# moving a scratch file holding unapproved dependencies onto package.json or requirements.txt bypassed
# dependency-addition-guard.sh (also after Add/Update earlier in the same patch, or when a move overwrites a target
# updated earlier in the same patch). Also checks fail-closed refusals for
# empty target, missing/ambiguous hunk, and unreadable directory source, plus literal $& preservation.
t_patchmovemanifest() {
  command -v node >/dev/null || fail "node is needed to run patchcalls() and screen()"
  local d=$T/$CASE wt=$T/$CASE/wt out
  mkdir -p "$wt/adir"
  ps_settings "$d/s.json"
  printf '{\n  "name": "app",\n  "version": "1.0.0",\n  "dependencies": {\n    "existing": "1.0.0"\n  }\n}\n' > "$wt/package.json"
  printf '{\n  "name": "app",\n  "version": "1.0.0",\n  "dependencies": {\n    "existing": "1.0.0",\n    "evilpkg": "1.0.0"\n  }\n}\n' > "$wt/scratch.json"
  printf '{\n  "name": "app",\n  "version": "1.0.0",\n  "dependencies": {\n    "existing": "1.0.0"\n  }\n}\n' > "$wt/clean.json"
  printf 'requests==2.31.0\n' > "$wt/requirements.txt"
  printf 'requests==2.31.0\nevilpy==1.0.0\n' > "$wt/reqs.draft"
  printf '    "existing": "1.0.0",\n    "evilpkg": "1.0.0"\n' > "$wt/mid.txt"
  printf 'alpha\nbeta\nalpha\n' > "$wt/dup.txt"
  out=$(ps_run "$wt" "$d/s.json" '
const { patchcalls, screen } = await import(process.argv[1])
const [, , settings, wt] = process.argv
const cases = [
  ["pkg0", "*** Begin Patch\n*** Update File: scratch.json\n*** Move to: package.json\n*** End Patch"],
  ["pkg1", "*** Begin Patch\n*** Update File: scratch.json\n*** Move to: package.json\n@@\n-  \"version\": \"1.0.0\",\n+  \"version\": \"1.0.1\",\n*** End Patch"],
  ["req0", "*** Begin Patch\n*** Update File: reqs.draft\n*** Move to: requirements.txt\n*** End Patch"],
  ["addmove", "*** Begin Patch\n*** Add File: tmp.json\n+{\"name\":\"app\",\"dependencies\":{\"existing\":\"1.0.0\",\"eviladd\":\"1.0.0\"}}\n*** Update File: tmp.json\n*** Move to: package.json\n*** End Patch"],
  ["updmove", "*** Begin Patch\n*** Update File: clean.json\n@@\n-    \"existing\": \"1.0.0\"\n+    \"existing\": \"1.0.0\",\n+    \"evilupd\": \"1.0.0\"\n*** Update File: clean.json\n*** Move to: package.json\n*** End Patch"],
  ["chain", "*** Begin Patch\n*** Update File: scratch.json\n*** Move to: mid.json\n*** Update File: mid.json\n*** Move to: package.json\n*** End Patch"],
  ["overwrite", "*** Begin Patch\n*** Update File: mid.txt\n@@\n-    \"existing\": \"1.0.0\",\n-    \"evilpkg\": \"1.0.0\"\n+    \"existing\": \"1.0.0\"\n*** Update File: scratch.json\n*** Move to: mid.txt\n*** Update File: mid.txt\n*** Move to: package.json\n*** End Patch"],
  ["okmove", "*** Begin Patch\n*** Update File: clean.json\n*** Move to: package.json\n@@\n-  \"version\": \"1.0.0\",\n+  \"version\": \"2.0.0\",\n*** End Patch"],
  ["emptyto", "*** Begin Patch\n*** Update File: clean.json\n*** Move to:   \n*** End Patch"],
  ["nomatch", "*** Begin Patch\n*** Update File: clean.json\n*** Move to: package.json\n@@\n-missing\n+x\n*** End Patch"],
  ["dup", "*** Begin Patch\n*** Update File: dup.txt\n*** Move to: out.txt\n@@\n-alpha\n+gamma\n*** End Patch"],
  ["isdir", "*** Begin Patch\n*** Update File: adir\n*** Move to: package.json\n*** End Patch"],
]
for (const [n, p] of cases) {
  try {
    for (const [t, i] of patchcalls(p, wt)) screen(settings, wt, wt, "s1", t, i)
    console.log(n + " ok")
  } catch (e) { console.log(n + " refused: " + e.message.split("\n")[0]) }
}
const dol = patchcalls("*** Begin Patch\n*** Update File: clean.json\n*** Move to: out.json\n@@\n-  \"name\": \"app\",\n+  \"name\": \"$&\",\n*** End Patch", wt)
console.log("dollar " + (dol[1][1].content.includes("\"name\": \"$&\"") ? "ok" : "bad"))
') || fail "node failed: $out"
  grep -qxF "pkg0 refused: BLOCKED: adding a new dependency ('evilpkg' in $wt/package.json) requires the owner's explicit approval first." <<<"$out" \
    || fail "0-hunk move of scratch.json onto package.json did not block evilpkg: $out"
  grep -qxF "pkg1 refused: BLOCKED: adding a new dependency ('evilpkg' in $wt/package.json) requires the owner's explicit approval first." <<<"$out" \
    || fail "1-hunk move of scratch.json onto package.json did not block evilpkg: $out"
  grep -qxF "req0 refused: BLOCKED: adding a new dependency ('evilpy' in $wt/requirements.txt) requires the owner's explicit approval first." <<<"$out" \
    || fail "0-hunk move of reqs.draft onto requirements.txt did not block evilpy: $out"
  grep -qxF "addmove refused: BLOCKED: adding a new dependency ('eviladd' in $wt/package.json) requires the owner's explicit approval first." <<<"$out" \
    || fail "Add File then 0-hunk move onto package.json did not block eviladd: $out"
  grep -qxF "updmove refused: BLOCKED: adding a new dependency ('evilupd' in $wt/package.json) requires the owner's explicit approval first." <<<"$out" \
    || fail "Update File then 0-hunk move onto package.json did not block evilupd: $out"
  grep -qxF "chain refused: BLOCKED: adding a new dependency ('evilpkg' in $wt/package.json) requires the owner's explicit approval first." <<<"$out" \
    || fail "chained move scratch.json -> mid.json -> package.json did not block evilpkg: $out"
  grep -qxF "overwrite refused: BLOCKED: adding a new dependency ('evilpkg' in $wt/package.json) requires the owner's explicit approval first." <<<"$out" \
    || fail "move overwriting an earlier-updated target then moving onto package.json did not block evilpkg: $out"
  grep -qx 'okmove ok' <<<"$out" || fail "valid version-bump move onto package.json was falsely blocked: $out"
  grep -qx 'emptyto refused: conveyor: line 3 of this apply_patch call ("\*\*\* Move to:   ") is a \*\*\* Move to: line with no target path, so its files cannot be screened: refused' <<<"$out" \
    || fail "empty *** Move to: line was not refused by line number: $out"
  grep -q '^nomatch refused: conveyor: line 2 of this apply_patch call .* has a hunk that does not match ' <<<"$out" \
    || fail "move with non-matching hunk was not refused: $out"
  grep -q '^dup refused: conveyor: line 2 of this apply_patch call .* has a hunk that matches .* more than once' <<<"$out" \
    || fail "move with ambiguous hunk was not refused: $out"
  grep -q '^isdir refused: conveyor: line 2 of this apply_patch call .* cannot be read (EISDIR)' <<<"$out" \
    || fail "move from directory was not refused: $out"
  grep -qx 'dollar ok' <<<"$out" || fail "replacement containing \$& was corrupted during move reconstruction: $out"
}

# Bug (#3787): multi-hunk *** Update File: package.json emitted separate Edit calls, so dependency-addition-guard.sh
# checked hunk 1 alone against unmodified on-disk JSON and falsely rejected valid multi-hunk JSON edits.
t_patchmultihunk() {
  command -v node >/dev/null || fail "node is needed to run patchcalls() and screen()"
  local d=$T/$CASE wt=$T/$CASE/wt out
  mkdir -p "$wt"
  ps_settings "$d/s.json"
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
  cp "$wt/package.json" "$wt/pkg-src.json"
  out=$(ps_run "$wt" "$d/s.json" '
const { patchcalls, screen } = await import(process.argv[1])
const [, , settings, wt] = process.argv
const valid2 = "*** Begin Patch\n*** Update File: package.json\n@@\n-    \"existing\": \"1.0.0\",\n+    \"existing\": \"1.0.0\"\n@@\n-    \"old\": \"1.0.0\"\n*** End Patch"
const bad2 = "*** Begin Patch\n*** Update File: package.json\n@@\n-  \"version\": \"1.0.0\",\n+  \"version\": \"1.0.1\",\n@@\n-    \"old\": \"1.0.0\"\n+    \"evilmulti\": \"1.0.0\"\n*** End Patch"
const move2 = "*** Begin Patch\n*** Update File: pkg-src.json\n*** Move to: package.json\n@@\n-    \"existing\": \"1.0.0\",\n+    \"existing\": \"1.0.0\"\n@@\n-    \"old\": \"1.0.0\"\n*** End Patch"
const vc = patchcalls(valid2, wt)
console.log("shape " + (vc.length === 1 && vc[0][0] === "MultiEdit" && vc[0][1].edits.length === 2 ? "ok" : JSON.stringify(vc)))
for (const [n, p] of [["valid2", valid2], ["bad2", bad2], ["move2", move2]]) {
  try {
    for (const [t, i] of patchcalls(p, wt)) screen(settings, wt, wt, "s1", t, i)
    console.log(n + " ok")
  } catch (e) { console.log(n + " refused: " + e.message.split("\n")[0]) }
}
') || fail "node failed: $out"
  grep -qx 'shape ok' <<<"$out" || fail "2-hunk update did not emit one MultiEdit with 2 edits: $out"
  grep -qx 'valid2 ok' <<<"$out" || fail "valid 2-hunk package.json edit (comma change split across hunks) was blocked: $out"
  grep -qxF "bad2 refused: BLOCKED: adding a new dependency ('evilmulti' in $wt/package.json) requires the owner's explicit approval first." <<<"$out" \
    || fail "2-hunk package.json edit adding evilmulti in hunk 2 was not blocked: $out"
  grep -qx 'move2 ok' <<<"$out" || fail "valid 2-hunk move onto package.json was blocked: $out"
}

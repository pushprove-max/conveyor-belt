// SPDX-License-Identifier: Apache-2.0
// What the guards of a card session that is not Claude's share (README.md, OpenCode builder and Codex builder): the
// OpenCode guard plugin (guard.mjs) and the Codex guard hook (../codex/guard.mjs) each give a call here, in the shape
// Claude Code gives a PreToolUse hook, and guard.sh beside this file runs the card's guards on it.
import { spawnSync } from "node:child_process"
import { dirname, isAbsolute, join, resolve } from "node:path"
import { fileURLToPath } from "node:url"

const RUNNER = join(dirname(fileURLToPath(import.meta.url)), "guard.sh")

// A path made absolute from the worktree, as a Claude hook reads it.
export const abs = (dir, p) => (typeof p === "string" && p !== "" && !isAbsolute(p) ? resolve(dir, p) : p)

// apply_patch's patch text as the Claude calls that make the same change, read as OpenCode 1.x's parsePatch and
// Codex's apply_patch read it (an optional heredoc around it, the lines between `*** Begin Patch` and
// `*** End Patch`): an added file is a Write of its contents, an updated one an Edit of each chunk's old lines to its
// new ones, and its `*** Move to:` a Write of those new lines to that path, a deleted file a Write of nothing to it.
// A patch that does not read as one, or names no file, is refused: its files could not be screened. So is a line the
// reader does not know, a change line before its update's first `@@` line (OpenCode 2.x applies one), and a marker
// with an indent outside an update's hunks (OpenCode 2.x trims it): each is refused by its line number, as its file
// could go unscreened. In a hunk, a line that starts with a space is context, whatever follows it (` *** End Patch`
// too: it does not close the patch), and a blank line is a context line of nothing, as OpenCode 2.x reads both. The
// patch closes at the first `*** End Patch` outside a hunk's context; a line after it that is not blank is refused.
export function patchcalls(text, d) {
  const t = String(text ?? "").trim()
  const h = t.match(/^(?:cat\s+)?<<['"]?(\w+)['"]?\s*\n([\s\S]*?)\n\1\s*$/)
  const lines = (h ? h[2] : t).split("\n")
  const b = lines.findIndex((l) => l.trim() === "*** Begin Patch"), e = lines.length
  const none = () => { throw new Error("conveyor: this apply_patch call has no *** Begin Patch ... *** End Patch around it, so its files cannot be screened: refused") }
  if (b < 0) none()
  const calls = [], head = /^\*\*\* (Add|Delete|Update) File:(.*)$/, end = (i) => lines[i].trim() === "*** End Patch"
  const refuse = (i, why) => { throw new Error(`conveyor: line ${i + 1} of this apply_patch call (${JSON.stringify(lines[i].slice(0, 120))}) ${why}, so its files cannot be screened: refused`) }
  const marked = (i) => { if (/^\s/.test(lines[i]) && /^(?:\*\*\*|@@)/.test(lines[i].trim())) refuse(i, "is an indented patch marker") }
  let i = b + 1
  for (; i < e && !end(i); ) {
    if (lines[i].trim() === "") { i++; continue }
    marked(i)
    const m = lines[i].match(head), path = m && m[2].trim()
    if (!path) refuse(i, "is not a file header")
    const file = abs(d, path)
    i++
    if (m[1] === "Delete") { calls.push(["Write", { file_path: file, content: "" }]); continue }
    if (m[1] === "Add") {
      const c = []
      for (; i < e && !lines[i].startsWith("***") && !end(i); i++) {
        if (lines[i].startsWith("+")) c.push(lines[i].slice(1))
        else if (lines[i] !== "") { marked(i); refuse(i, "is not an added line") }
      }
      calls.push(["Write", { file_path: file, content: c.join("\n") }])
      continue
    }
    let to = null
    if (i < e && lines[i].startsWith("*** Move to:")) { to = lines[i].slice("*** Move to:".length).trim(); i++ }
    const added = []
    let chunk = null
    const close = () => { if (chunk) calls.push(["Edit", { file_path: file, old_string: chunk.o.join("\n"), new_string: chunk.n.join("\n"), replace_all: false }]) }
    for (; i < e && !(lines[i].startsWith("***") && lines[i] !== "*** End of File"); i++) {
      const l = lines[i] === "" ? " " : lines[i]
      if (l.startsWith("@@")) { close(); chunk = { o: [], n: [] }; continue }
      if (l === "*** End of File") continue
      if (!/^[ +-]/.test(l)) refuse(i, "is not a context, removed or added line")
      if (!chunk) refuse(i, "is a change line before any @@ line")
      if (l.startsWith(" ")) { chunk.o.push(l.slice(1)); chunk.n.push(l.slice(1)) }
      else if (l.startsWith("-")) chunk.o.push(l.slice(1))
      else { chunk.n.push(l.slice(1)); added.push(l.slice(1)) }
    }
    close()
    if (to) calls.push(["Write", { file_path: abs(d, to), content: added.join("\n") }])
  }
  if (i >= e) none()
  for (let j = i + 1; j < e; j++) if (lines[j].trim() !== "") refuse(j, "comes after *** End Patch")
  if (!calls.length) throw new Error("conveyor: this apply_patch call names no file, so it cannot be screened: refused")
  return calls
}

// One call through guard.sh: nothing when the guards allow it, the rewritten input when a hook rewrote it; a throw
// with the guard's message when they refuse it or cannot run.
export function screen(settings, dir, cwd, sessionID, tool, input) {
  const payload = { session_id: sessionID, cwd, hook_event_name: "PreToolUse", tool_name: tool, tool_input: input }
  const r = spawnSync("bash", [RUNNER, settings], {
    input: JSON.stringify(payload), encoding: "utf8", cwd: dir, maxBuffer: 16 * 1024 * 1024,
    env: { ...process.env, CLAUDE_PROJECT_DIR: dir },
  })
  if (r.status === 2) throw new Error((r.stderr || "").trim() || "conveyor: refused by a card guard, with no reason given")
  if (r.status !== 0) throw new Error(`conveyor: the card guards could not run (${r.error ? r.error.message : `exit ${r.status}`}): refused. ${(r.stderr || "").trim().slice(-400)}`)
  const out = (r.stdout || "").trim()
  if (!out) return null
  try { return JSON.parse(out).updatedInput || null } catch { throw new Error("conveyor: the card guards answered with what is not JSON: refused") }
}

// SPDX-License-Identifier: Apache-2.0
// What the guards of a card session that is not Claude's share (README.md, OpenCode builder and Codex builder): the
// OpenCode guard plugin (v2/server.mjs) and the Codex guard hook (../codex/guard.mjs) each give a call here, in the shape
// Claude Code gives a PreToolUse hook, and guard.sh beside this file runs the card's guards on it.
import { spawnSync } from "node:child_process"
import { readFileSync, statSync } from "node:fs"
import { dirname, isAbsolute, join, resolve } from "node:path"
import { fileURLToPath } from "node:url"

const RUNNER = join(dirname(fileURLToPath(import.meta.url)), "guard.sh")

// Only the Research launcher writes this setting. Child calls reach the same hook as the parent.
export const researchLane = (settings) =>
  settings !== "--readonly" && JSON.parse(readFileSync(settings, "utf8")).conveyorLane === "research"

// Unmapped tools (including MCP) pass in Research. Only the parent can ask the owner.
export function laneTool(settings, tool, childQuestion) {
  if (!researchLane(settings)) return false
  if (typeof tool !== "string" || !tool.trim() || childQuestion)
    throw new Error(`conveyor: the research lane does not allow the tool ${tool}`)
  return true
}

// A path made absolute from the worktree, as a Claude hook reads it.
export const abs = (dir, p) => (typeof p === "string" && p !== "" && !isAbsolute(p) ? resolve(dir, p) : p)

// apply_patch's patch text as the Claude calls that make the same change, read as OpenCode 1.x's parsePatch and
// Codex's apply_patch read it (an optional heredoc around it, the lines between `*** Begin Patch` and
// `*** End Patch`): an added file is a Write of its contents, an updated one an Edit for one chunk or a MultiEdit for
// two or more chunks, a deleted file a Write of nothing to it, and `*** Move to:` adds a Write of the reconstructed
// post-move content when the source exists or was staged earlier in the patch (else the chunk's added lines). A
// 0-hunk `*** Move to:` also emits a Write of nothing for the source path so path guards screen it.
// A patch that does not read as one, or names no file, is refused: its files could not be screened. So is a line the
// reader does not know, a change line before its update's first `@@` line (OpenCode 2.x applies one), an empty
// `*** Move to:` target, a move whose source cannot be read or whose hunks do not match uniquely, and a marker
// with an indent outside an update's hunks (OpenCode 2.x trims it): each is refused by its line number, as its file
// could go unscreened. In a hunk, a line that starts with a space is context, whatever follows it (` *** End Patch`
// too, but on the last line), and a blank line is a context line of nothing, as OpenCode 2.x reads both; a blank line
// between an update's header, its `*** End of File` and its next `@@` is no line of a chunk, as OpenCode 2.x skips it.
// The patch closes at its last line that is not blank, which, its indent taken off as OpenCode 2.x does, is
// `*** End Patch`; an `*** End Patch` before it outside a hunk's context is refused at the next line that is not blank.
// When `markEmptyDelete` is true, an update chunk that removes lines with no `+` line carries `delete_lines: true`
// so callers can distinguish line deletion from replacing a line with a single blank line (`+`).
export function patchcalls(text, d, { markEmptyDelete = false } = {}) {
  const t = String(text ?? "").trim()
  const h = t.match(/^(?:cat\s+)?<<['"]?(\w+)['"]?\s*\n([\s\S]*?)\n\1\s*$/)
  const lines = (h ? h[2] : t).split("\n")
  const b = lines.findIndex((l) => l.trim() === "*** Begin Patch"), e = lines.findLastIndex((l) => l.trim() !== "")
  const none = () => { throw new Error("conveyor: this apply_patch call has no *** Begin Patch ... *** End Patch around it, so its files cannot be screened: refused") }
  if (b < 0 || e <= b || lines[e].trim() !== "*** End Patch") none()
  const calls = [], head = /^\*\*\* (Add|Delete|Update) File:(.*)$/, end = (i) => lines[i].trim() === "*** End Patch"
  const refuse = (i, why) => { throw new Error(`conveyor: line ${i + 1} of this apply_patch call (${JSON.stringify(lines[i].slice(0, 120))}) ${why}, so its files cannot be screened: refused`) }
  const marked = (i) => { if (/^\s/.test(lines[i]) && /^(?:\*\*\*|@@)/.test(lines[i].trim())) refuse(i, "is an indented patch marker") }
  // Track content staged by earlier sections of this patch so a move after Add/Update/Delete/Move screens the full target.
  const state = new Map(), prior = new Map()
  const readSource = (file, hdr, to) => {
    try { return readFileSync(file, "utf8") } catch (err) {
      if (err && err.code === "ENOENT") return null
      refuse(hdr, `moves ${file} to ${to}, and ${file} cannot be read (${err.code || err.message})`)
    }
  }
  const applyChunks = (base, list, hdr, file, to) => {
    let out = base
    for (const c of list) {
      const oldStr = c.o.join("\n"), newStr = c.n.join("\n")
      if (oldStr === "") {
        if (newStr !== "") out = out === "" ? newStr : out + (out.endsWith("\n") ? "" : "\n") + newStr
        continue
      }
      const idx = out.indexOf(oldStr)
      if (idx < 0) refuse(hdr, `has a hunk that does not match ${file}, so the move to ${to} cannot be screened`)
      if (out.indexOf(oldStr, idx + 1) >= 0) refuse(hdr, `has a hunk that matches ${file} more than once, so the move to ${to} cannot be screened`)
      out = out.slice(0, idx) + newStr + out.slice(idx + oldStr.length)
    }
    return out
  }
  let i = b + 1
  for (; i < e; ) {
    if (lines[i].trim() === "") { i++; continue }
    if (end(i)) refuse(lines.findIndex((l, j) => j > i && l.trim() !== ""), "comes after *** End Patch")
    marked(i)
    const hdr = i, m = lines[i].match(head), path = m && m[2].trim()
    if (!path) refuse(i, "is not a file header")
    const file = abs(d, path)
    i++
    if (m[1] === "Delete") {
      calls.push(["Write", { file_path: file, content: "" }])
      state.set(file, null); prior.delete(file)
      continue
    }
    if (m[1] === "Add") {
      const c = []
      for (; i < e && !lines[i].startsWith("***") && !end(i); i++) {
        if (lines[i].startsWith("+")) c.push(lines[i].slice(1))
        else if (lines[i] !== "") { marked(i); refuse(i, "is not an added line") }
      }
      const content = c.join("\n")
      calls.push(["Write", { file_path: file, content }])
      state.set(file, content); prior.delete(file)
      continue
    }
    let to = null
    if (i < e && lines[i].startsWith("*** Move to:")) {
      to = lines[i].slice("*** Move to:".length).trim()
      if (!to) refuse(i, "is a *** Move to: line with no target path")
      i++
    }
    const added = [], chunks = []
    let chunk = null
    const close = () => { if (chunk) { chunks.push(chunk); chunk = null } }
    for (; i < e && !(lines[i].startsWith("***") && lines[i] !== "*** End of File"); i++) {
      if (!chunk && lines[i].trim() === "") continue
      const l = lines[i] === "" ? " " : lines[i]
      if (l.startsWith("@@")) { close(); chunk = { o: [], n: [] }; continue }
      if (l === "*** End of File") { close(); continue }
      if (!/^[ +-]/.test(l)) refuse(i, "is not a context, removed or added line")
      if (!chunk) refuse(i, "is a change line before any @@ line")
      if (l.startsWith(" ")) { chunk.o.push(l.slice(1)); chunk.n.push(l.slice(1)) }
      else if (l.startsWith("-")) chunk.o.push(l.slice(1))
      else { chunk.n.push(l.slice(1)); added.push(l.slice(1)) }
    }
    close()
    const del = (c) => (markEmptyDelete && c.o.length > 0 && c.n.length === 0 ? { delete_lines: true } : {})
    if (chunks.length === 1) calls.push(["Edit", { file_path: file, old_string: chunks[0].o.join("\n"), new_string: chunks[0].n.join("\n"), replace_all: false, ...del(chunks[0]) }])
    else if (chunks.length > 1) calls.push(["MultiEdit", { file_path: file, edits: chunks.map((c) => ({ old_string: c.o.join("\n"), new_string: c.n.join("\n"), replace_all: false, ...del(c) })) }])
    else if (to) calls.push(["Write", { file_path: file, content: "" }])
    if (to) {
      const target = abs(d, to)
      const base = state.has(file) ? state.get(file) : readSource(file, hdr, to)
      const content = base !== null ? applyChunks(base, [...(prior.get(file) ?? []), ...chunks], hdr, file, to) : added.join("\n")
      calls.push(["Write", { file_path: target, content }])
      state.set(file, null); prior.delete(file); state.set(target, content); prior.delete(target)
    } else if (chunks.length) {
      const prev = prior.get(file) ?? []
      prior.set(file, [...prev, ...chunks])
    }
  }
  if (!calls.length) throw new Error("conveyor: this apply_patch call names no file, so it cannot be screened: refused")
  return calls
}

// The tools a call of which can run with no guard.sh (unguarded below): Claude's names for OpenCode's read, search and
// todo tools.
const QUIET = new Set(["Read", "Grep", "Glob", "LS", "TodoWrite", "TodoRead"])
// A PreToolUse matcher this reader understands: one tool name, or names joined by `|`. A deny glob it understands has
// no character of a bash pattern but `*` (which matches any text, `/` too, as in guard.sh's [[ == ]]).
const NAMES = /^[A-Za-z0-9_]+(\|[A-Za-z0-9_]+)*$/
const PLAIN = /^[^?[\]\\()|\n\r]+$/
const plainobj = (v) => v !== null && typeof v === "object" && !Array.isArray(v)
const list = (v) => (v === undefined || v === null ? [] : Array.isArray(v) ? v : null)

// Whether a call of a read, search or todo tool runs with no spawn of guard.sh, as guard.sh would allow it
// (settingsclear()). Any other tool is false: the call goes through guard.sh, which refuses it or runs its hooks.
export const unguarded = (settings, dir, tool, input) => QUIET.has(tool) && settingsclear(settings, dir, tool, input)

// Whether no guard of the card's settings file can act on a call of Claude's tool `tool`, the one reader of that file
// for every guard that skips guard.sh (unguarded() above, the Antigravity hook ../agy/guard.mjs): true only when the
// file reads whole in shapes this reader fully understands, no PreToolUse matcher can match the tool and no deny rule
// of the tool matches the path it names (as given, or relative to the worktree), each as guard.sh reads them. Any
// other shape, or a match, is false: guard.sh decides on the call.
export function settingsclear(settings, dir, tool, input) {
  let s
  try {
    if (!statSync(settings).isFile() || !statSync(dir).isDirectory()) return false
    s = JSON.parse(readFileSync(settings, "utf8"))
  } catch { return false }
  if (!plainobj(s) || ![undefined, null].includes(s.hooks) && !plainobj(s.hooks)) return false
  if (![undefined, null].includes(s.permissions) && !plainobj(s.permissions)) return false
  const hooks = list(s.hooks && s.hooks.PreToolUse), deny = list(s.permissions && s.permissions.deny)
  if (!hooks || !deny) return false
  for (const h of hooks)
    if (!plainobj(h) || typeof h.matcher !== "string" || !NAMES.test(h.matcher) || h.matcher.split("|").includes(tool)) return false
  // guard.sh reads the path as jq's `.file_path // .path`: a null or false file_path gives way to path.
  const v = input.file_path === undefined || input.file_path === null || input.file_path === false ? input.path : input.file_path
  const p = typeof v === "string" ? v : ""
  // A control character in the path (bash drops a NUL and trailing newlines from it) is left to guard.sh.
  if (/[\x00-\x1f]/.test(p)) return false
  for (const d of deny) {
    if (typeof d !== "string" || /[\n\r]/.test(d)) return false
    const m = /^([A-Za-z]+)\((.+)\)$/.exec(d)
    if (!m || m[1] !== tool || p === "") continue
    if (!PLAIN.test(m[2])) return false
    const g = new RegExp("^" + m[2].split("*").map((x) => x.replace(/[.*+?^${}()|[\]\\/]/g, "\\$&")).join("[\\s\\S]*") + "$")
    if (g.test(p) || (p.startsWith(dir + "/") && g.test(p.slice(dir.length + 1)))) return false
  }
  return true
}

// One call through guard.sh: nothing when the guards allow it, the rewritten input when a hook rewrote it; a throw
// with the guard's message when they refuse it or cannot run.
export function screen(settings, dir, cwd, sessionID, tool, input) {
  const payload = { session_id: sessionID, cwd, hook_event_name: "PreToolUse", tool_name: tool, tool_input: input }
  const r = spawnSync("bash", [RUNNER, settings], {
    input: JSON.stringify(payload), encoding: "utf8", cwd: dir, maxBuffer: 16 * 1024 * 1024,
    env: { ...process.env, CONVEYOR_PROJECT_DIR: dir, CLAUDE_PROJECT_DIR: dir },
  })
  if (r.status === 2) throw new Error((r.stderr || "").trim() || "conveyor: refused by a guard, with no reason given")
  if (r.status !== 0) throw new Error(`conveyor: the guards could not run (${r.error ? r.error.message : `exit ${r.status}`}): refused. ${(r.stderr || "").trim().slice(-400)}`)
  const out = (r.stdout || "").trim()
  if (!out) return null
  try { return JSON.parse(out).updatedInput || null } catch { throw new Error("conveyor: the guards answered with what is not JSON: refused") }
}

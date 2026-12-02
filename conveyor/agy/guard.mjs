// SPDX-License-Identifier: Apache-2.0
// The guard hook of an Antigravity (agy) card session (lib/agy.sh). agyready() writes it into the worktree's
// .agents/hooks.json, the workspace hooks file agy reads, as agy's one PreToolUse hook on every tool, and no agy
// session starts without it. agy gives it each call as {toolCall: {name, args}, workspacePaths, ...} on stdin; it
// hands the call, in the shape Claude Code gives a PreToolUse hook, to ../opencode/guard.sh (through screen.mjs),
// which runs the hooks of the card's settings file, the one a Claude session of the card runs with. It answers as agy
// reads a PreToolUse hook: a refused call is {"decision": "deny", reason} on stdout (agy runs no such call, and tells
// the model the reason); a call the card's guards allowed is nothing. A call that no guard could act on (its tool has
// no PreToolUse hook in the settings file and its path hits none of the file's permissions.deny rules: guarded()) is
// {"decision": "auto_approve"}, with no guard.sh started. A command a hook rewrote runs as rewritten:
// {"decision": "auto_approve", "overwrite": {"CommandLine": <the rewrite>}}, which agy merges into the call's
// arguments. Any other rewrite is
// refused: only a command's is put back, as in ../opencode/guard.mjs. A tool this file does not
// map to one of Claude's is refused, as is a call on the hooks file itself and any call when the guards cannot run:
// never run unguarded.
// With --readonly in place of the settings file (a review, a judge call, a test action or an ask: agyro(), lib/agy.sh),
// no card hook runs: a read (read_file, view_file), a listing (list_dir) or a search (find_by_name, grep_search) that
// names its path, inside the worktree or the folder <worktree>.rv beside it (noshell(), lib/review.sh) once its
// symbolic links are followed, is {"decision": "auto_approve"}, and every other call is refused.
// Usage: node guard.mjs <the card's settings file | --readonly> <worktree> < <the call>
import { lstatSync, readFileSync, readlinkSync, statSync, writeSync } from "node:fs"
import { dirname, isAbsolute, resolve } from "node:path"
import { abs, screen } from "../opencode/screen.mjs"

const [settings, dir] = process.argv.slice(2)
// Written at once (writeSync): a pipe written the other way may not be flushed before the exit.
const no = (why) => {
  const r = String(why).trim()
  writeSync(1, JSON.stringify({ decision: "deny", reason: r }) + "\n"); writeSync(2, r + "\n"); process.exit(0)
}
const yes = (overwrite) => {
  writeSync(1, JSON.stringify(overwrite ? { decision: "auto_approve", overwrite } : { decision: "auto_approve" }) + "\n"); process.exit(0)
}

// agy's tools (its hooks page names them and their arguments) by Claude's name for them, each with the input a Claude
// hook reads: the file tools agy has now (read_file, write_file, edit_file) and the older names it had for them. A
// subagent, a schedule, a message, a permission asked for, a task's input and the rest are not here, and are refused:
// a card session runs no subagent and asks nobody. Each is given at, which makes a path of the call the path a hook
// reads (absolute), or keeps it as the call gave it (for lead()).
const TOOLS = {
  run_command: ["Bash", (a) => ({ command: a.CommandLine })],
  read_file: ["Read", (a, at) => ({ file_path: at(a.Path) })],
  write_file: ["Write", (a, at) => ({ file_path: at(a.Path), content: a.Content })],
  edit_file: ["Edit", (a, at) => ({ file_path: at(a.Path), old_string: a.Target, new_string: a.Replacement,
    replace_all: a.replace_all === true })],
  view_file: ["Read", (a, at) => ({ file_path: at(a.AbsolutePath) })],
  list_dir: ["LS", (a, at) => ({ path: at(a.DirectoryPath) })],
  find_by_name: ["Glob", (a, at) => ({ pattern: a.Pattern, path: at(a.SearchDirectory) })],
  grep_search: ["Grep", (a, at) => ({ pattern: a.Query, path: at(a.SearchPath) })],
  write_to_file: ["Write", (a, at) => ({ file_path: at(a.TargetFile), content: a.CodeContent })],
  replace_file_content: ["Edit", (a, at) => ({ file_path: at(a.TargetFile), old_string: a.TargetContent, new_string: a.ReplacementContent,
    replace_all: a.AllowMultiple === true })],
  multi_replace_file_content: ["MultiEdit", (a, at) => ({ file_path: at(a.TargetFile), edits: (Array.isArray(a.ReplacementChunks) ? a.ReplacementChunks : [])
    .map((c) => ({ old_string: c && c.TargetContent, new_string: c && c.ReplacementContent, replace_all: !!(c && c.AllowMultiple === true) })) })],
  search_web: ["WebSearch", (a) => ({ query: a.query })],
  read_url_content: ["WebFetch", (a) => ({ url: a.Url })],
}
// The file tools: each names the file it writes, or it is refused (no guard could read which file).
const WRITES = new Set(["write_file", "edit_file", "write_to_file", "replace_file_content", "multi_replace_file_content"])
// The tools a read-only session may use (--readonly).
const READS = new Set(["read_file", "view_file", "list_dir", "find_by_name", "grep_search"])
// The file system's own name for the file or folder p (its device and inode), or null when there is none.
const id = (p) => { try { const s = statSync(p); return `${s.dev}:${s.ino}` } catch { return null } }
// Whether the path p (absolute, or from the folder base), walked as the file system walks it (lead()), is one of the
// files or folders whose ids are in the set ids, or inside one: decided by the id of each folder it passes through,
// never by comparing names, so a name in another case (a case-insensitive volume), a link or a hard link counts as the
// file it is. Null when the path cannot be walked (a link loop): the caller refuses it.
const through = (base, p, ids) => {
  const w = lead(base, p)
  if (w === null) return null
  for (let q = w; ; q = dirname(q)) {
    if (ids.has(id(q))) return true
    if (dirname(q) === q) return false
  }
}
// Where the path p (absolute, or from the folder base) leads, walked part by part as the file system walks it and as
// p_realpath() in lib/portable.sh walks it: each link that exists is replaced by its target before the parts after it,
// so a `..` after a link (in the path or in a link's target) leaves the link's target, not the folder the link is in.
// realpathSync and resolve() take `..` off as text first, and so can lead somewhere else. A part that does not exist (a
// file a write makes, a dangling link's target) is kept as named. Null after 40 links (a loop).
const lead = (base, p) => {
  const todo = (isAbsolute(p) ? p : resolve(base) + "/" + p).split("/")
  let out = "", n = 0
  while (todo.length) {
    const part = todo.shift()
    if (part === "" || part === ".") continue
    if (part === "..") { out = out.slice(0, Math.max(out.lastIndexOf("/"), 0)); continue }
    let t = ""
    try { if (lstatSync(out + "/" + part).isSymbolicLink()) t = readlinkSync(out + "/" + part) } catch { /* not there */ }
    if (t === "") { out += "/" + part; continue }
    if (++n > 40) return null
    if (isAbsolute(t)) out = ""
    todo.unshift(...t.split("/"))
  }
  return out || "/"
}
// Whether ../opencode/guard.sh could act on a call of Claude's tool t with this input, read from the card's settings
// file as guard.sh reads it: a PreToolUse hook whose matcher matches t, or a permissions.deny rule t(<pattern>) whose
// pattern matches the path the call names (as given, or relative to the worktree). It reads only the shapes it fully
// knows: a matcher of tool names joined by |, and a pattern whose only special characters are * and ?. Any other shape,
// and a settings file it cannot read, counts as guarded, so guard.sh decides on the call.
const guarded = (t, input) => {
  let s
  try { s = JSON.parse(readFileSync(settings, "utf8")) } catch { return true }
  const obj = (v) => v !== null && typeof v === "object" && !Array.isArray(v)
  const or = (v, d) => (v === undefined || v === null || v === false ? d : v) // jq's //
  if (!obj(s) || ![s.hooks, s.permissions].every((v) => v === undefined || obj(v))) return true
  const pre = or(s.hooks?.PreToolUse, []), deny = or(s.permissions?.deny, [])
  if (!Array.isArray(pre) || !Array.isArray(deny)) return true
  for (const h of pre) {
    if (!obj(h)) continue
    const m = or(h.matcher, "")
    if (typeof m !== "string" || !/^[A-Za-z0-9_]+(\|[A-Za-z0-9_]+)*$/.test(m) || m.split("|").includes(t)) return true
  }
  const p = or(input.file_path, input.path)
  if (typeof p !== "string" || p === "") return false
  const rel = p.startsWith(dir + "/") ? p.slice(dir.length + 1) : p
  for (const d of deny) {
    if (typeof d !== "string") continue
    if (d.includes("\n")) return true
    const r = /^([A-Za-z]+)\((.+)\)$/.exec(d)
    if (!r || r[1] !== t) continue
    if (/[[\]\\()]/.test(r[2])) return true
    const re = new RegExp("^" + [...r[2]].map((c) => (c === "*" ? ".*" : c === "?" ? "." : c.replace(/[.*+?^${}()|[\]\\/]/g, "\\$&"))).join("") + "$", "su")
    if (re.test(p) || re.test(rel)) return true
  }
  return false
}

try {
  if (!settings) no("conveyor: no card settings file is named for the agy guard hook, so no guard can run: refused")
  if (!dir) no("conveyor: no worktree is named for the agy guard hook: refused")
  let call
  try { call = JSON.parse(readFileSync(0, "utf8")) } catch { no("conveyor: the call agy gave the guard hook is not JSON: refused") }
  const tc = call && typeof call.toolCall === "object" && call.toolCall ? call.toolCall : {}
  const tool = tc.name, args = tc.args && typeof tc.args === "object" ? tc.args : {}
  const map = TOOLS[tool]
  if (!map) no(`conveyor: the tool ${tool} is not one a card session may use (it may use ${Object.keys(TOOLS).join(", ")}): refused`)
  // A command run in another folder (its Cwd) is screened from that folder, as Claude Code's cwd.
  const cwd = abs(dir, tool === "run_command" && typeof args.Cwd === "string" && args.Cwd !== "" ? args.Cwd : dir)
  const input = map[1](args, (p) => abs(cwd, p)), given = map[1](args, (p) => p)
  if (settings === "--readonly") {
    if (!READS.has(tool)) no(`conveyor: this session only reads: the tool ${tool} is refused (it may use ${[...READS].join(", ")})`)
    // Checked where the path leads (through()), both with its `..` taken off first and as the call gave it: either one
    // outside the worktree and the folder beside it is refused, as is a path that leads to no file.
    const p = input.file_path ?? input.path, g = given.file_path ?? given.path, root = resolve(dir)
    const roots = new Set([root, root + ".rv"].map(id).filter((x) => x !== null))
    const forms = [p, g].filter((x) => typeof x === "string" && x !== "")
    const to = [...new Set(forms.map((x) => lead(cwd, x)).filter((x) => x !== null && x !== p))]
    if (forms.length < 2 || forms.some((x) => { const w = lead(cwd, x); return w === null || id(w) === null || through(cwd, x, roots) !== true }))
      no(`conveyor: this session reads only in ${root} and ${root}.rv, and this ${tool} call names ${typeof p === "string" && p !== "" ? p : "no path"}${to.length ? `, which leads to ${to.join(" and ")}` : ""}: refused`)
    yes()
  }
  if (WRITES.has(tool) && (typeof input.file_path !== "string" || input.file_path === ""))
    no(`conveyor: this ${tool} call names no file (Path or TargetFile), so no guard can screen it: refused`)
  // The hooks file is the guard: a call on it, or on the folder it is in, could undo it. A command is refused when it
  // names .agents anywhere; a file tool when its path, with its `..` taken off first or as the call gave it, leads to
  // the hooks file (a hard link to it too) or into the worktree's .agents folder (through()), or cannot be walked, or
  // when the folder cannot be found.
  const folder = id(abs(dir, ".agents")), hooks = new Set([folder, id(abs(dir, ".agents/hooks.json"))].filter((x) => x !== null))
  const inhooks = (p) => folder === null || through(cwd, p, hooks) !== false
  if (tool === "run_command" ? String(input.command ?? "").includes(".agents")
    : [input.file_path, input.path, given.file_path, given.path].some((p) => typeof p === "string" && p !== "" && inhooks(p)))
    no("conveyor: this call names .agents/, which holds the card's guard hook (.agents/hooks.json): refused")
  if (!guarded(map[0], input)) yes()
  const rewrite = screen(settings, dir, cwd, call.conversationId, map[0], input)
  if (!rewrite) process.exit(0)
  // A command a guard rewrote (bounded, or wrapped, as a guard that counts its runs records it) runs as rewritten:
  // agy merges overwrite into the call's arguments before it runs it.
  if (map[0] === "Bash" && typeof rewrite.command === "string") yes({ CommandLine: rewrite.command })
  no(`conveyor: a card guard rewrote this ${tool} call, and only a command's rewrite can be given back here: refused`)
} catch (e) {
  no(e && e.message ? e.message : `conveyor: the agy guard hook failed (${e}): refused`)
}

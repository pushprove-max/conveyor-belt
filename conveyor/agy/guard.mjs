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
import { readFileSync, realpathSync, writeSync } from "node:fs"
import { relative, isAbsolute, resolve } from "node:path"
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
// a card session runs no subagent and asks nobody.
const TOOLS = {
  run_command: ["Bash", (a) => ({ command: a.CommandLine })],
  read_file: ["Read", (a, d) => ({ file_path: abs(d, a.Path) })],
  write_file: ["Write", (a, d) => ({ file_path: abs(d, a.Path), content: a.Content })],
  edit_file: ["Edit", (a, d) => ({ file_path: abs(d, a.Path), old_string: a.Target, new_string: a.Replacement,
    replace_all: a.replace_all === true })],
  view_file: ["Read", (a, d) => ({ file_path: abs(d, a.AbsolutePath) })],
  list_dir: ["LS", (a, d) => ({ path: abs(d, a.DirectoryPath) })],
  find_by_name: ["Glob", (a, d) => ({ pattern: a.Pattern, path: abs(d, a.SearchDirectory) })],
  grep_search: ["Grep", (a, d) => ({ pattern: a.Query, path: abs(d, a.SearchPath) })],
  write_to_file: ["Write", (a, d) => ({ file_path: abs(d, a.TargetFile), content: a.CodeContent })],
  replace_file_content: ["Edit", (a, d) => ({ file_path: abs(d, a.TargetFile), old_string: a.TargetContent, new_string: a.ReplacementContent,
    replace_all: a.AllowMultiple === true })],
  multi_replace_file_content: ["MultiEdit", (a, d) => ({ file_path: abs(d, a.TargetFile), edits: (Array.isArray(a.ReplacementChunks) ? a.ReplacementChunks : [])
    .map((c) => ({ old_string: c && c.TargetContent, new_string: c && c.ReplacementContent, replace_all: !!(c && c.AllowMultiple === true) })) })],
  search_web: ["WebSearch", (a) => ({ query: a.query })],
  read_url_content: ["WebFetch", (a) => ({ url: a.Url })],
}
// The file tools: each names the file it writes, or it is refused (no guard could read which file).
const WRITES = new Set(["write_file", "edit_file", "write_to_file", "replace_file_content", "multi_replace_file_content"])
// The tools a read-only session may use (--readonly).
const READS = new Set(["read_file", "view_file", "list_dir", "find_by_name", "grep_search"])
// Whether the absolute path p is the folder base or inside it.
const under = (base, p) => { const r = relative(base, p); return r === "" || (!r.startsWith("..") && !isAbsolute(r)) }
// The path with every symbolic link in it followed, or null when it cannot be (it does not exist).
const real = (p) => { try { return realpathSync(p) } catch { return null } }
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
  const input = map[1](args, cwd)
  if (settings === "--readonly") {
    if (!READS.has(tool)) no(`conveyor: this session only reads: the tool ${tool} is refused (it may use ${[...READS].join(", ")})`)
    // Checked where the path leads, its links followed: a link in the worktree to a file outside it is refused, as
    // is a path that leads nowhere.
    const p = input.file_path ?? input.path, root = resolve(dir), rp = typeof p === "string" && isAbsolute(p) ? real(p) : null
    const ok = rp !== null && [root, root + ".rv"].some((b) => { const rb = real(b); return rb !== null && under(rb, rp) })
    if (!ok)
      no(`conveyor: this session reads only in ${root} and ${root}.rv, and this ${tool} call names ${typeof p === "string" && p !== "" ? p : "no path"}${rp !== null && rp !== p ? `, which leads to ${rp}` : ""}: refused`)
    yes()
  }
  if (WRITES.has(tool) && (typeof input.file_path !== "string" || input.file_path === ""))
    no(`conveyor: this ${tool} call names no file (Path or TargetFile), so no guard can screen it: refused`)
  // The hooks file is the guard: a call on it, or on the folder it is in, could undo it. A command is refused when it
  // names .agents anywhere; a file tool when its path is in the worktree's .agents folder.
  const inhooks = (p) => under(abs(dir, ".agents"), p)
  if (tool === "run_command" ? String(input.command ?? "").includes(".agents")
    : [input.file_path, input.path].some((p) => typeof p === "string" && p !== "" && inhooks(p)))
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

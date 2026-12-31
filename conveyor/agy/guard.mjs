// SPDX-License-Identifier: Apache-2.0
// The guard hook of an Antigravity (agy) card session (lib/agy.sh). agyready() writes it into the worktree's
// .agents/hooks.json, the workspace hooks file agy reads, as agy's one PreToolUse hook on every tool, and no agy
// session starts without it. agy gives it each call as {toolCall: {name, args}, workspacePaths, ...} on stdin; it
// hands the call, in the shape Claude Code gives a PreToolUse hook, to ../opencode/guard.sh (through screen.mjs),
// which runs the hooks of the card's settings file, the one a Claude session of the card runs with. It answers as agy
// reads a PreToolUse hook: a refused call is {"decision": "deny", reason} on stdout (agy runs no such call, and tells
// the model the reason); a call the card's guards allowed is nothing. A call that no guard could act on (its tool has
// no PreToolUse hook in the settings file and its path hits none of its permissions.deny rules: screen.mjs settingsclear()) is
// {"decision": "auto_approve"}, with no guard.sh started. A command a hook rewrote runs as rewritten:
// {"decision": "auto_approve", "overwrite": {"CommandLine": <the rewrite>}}, which agy merges into the call's
// arguments. Any other rewrite is
// refused: only a command's is put back, as in ../opencode/v2/server.mjs. A tool this file does not
// map to one of Claude's is refused, as is a call on the hooks file itself and any call when the guards cannot run:
// never run unguarded.
// With --readonly in place of the settings file (a review, a judge call, a test action or an ask: agyro(), lib/agy.sh),
// no card hook runs: a read (read_file, view_file), a listing (list_dir) or a search (find_by_name, grep_search) that
// names its path, inside the worktree or the folder <worktree>.rv beside it (noshell(), lib/review.sh) once its
// symbolic links are followed, is {"decision": "auto_approve"}, as is a read (read_file, view_file) of the one
// oversized prompt file <worktree>.in/prompt.md (agyexec(), lib/agy.sh) when neither folder nor file is a symbolic
// link, as is a command (run_command) that is one search the
// read-only screen knows (readcmd()): rg, grep, find, ls, cb-ast run or git diff, show, log or grep, with only
// the flags it lists and its paths and folder in the worktree or <worktree>.rv. Outside Research, MCP calls are
// refused (./mcp.mjs). Only a session with an answer form can submit it with finish.
// Usage: node guard.mjs <the card's settings file | --readonly> <worktree> < <the call>
// The same answer in-process: decide() (its tests call it, one Node for many calls).
import { execFileSync } from "node:child_process"
import { lstatSync, readFileSync, readlinkSync, statSync, writeFileSync, writeSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { dirname, isAbsolute, resolve } from "node:path"
import { abs, laneTool, researchLane, screen, settingsclear } from "../opencode/screen.mjs"
import { ismcp, mcpwhy } from "./mcp.mjs"

// An answer ends decide() at once: no() refuses the call, yes() approves it (with its overwrite).
class Answer { constructor(a) { this.a = a } }
const no = (why) => { throw new Answer({ decision: "deny", reason: String(why).trim() }) }
const yes = (overwrite) => { throw new Answer(overwrite ? { decision: "auto_approve", overwrite } : { decision: "auto_approve" }) }

// agy's tools (its hooks page names them and their arguments) by Claude's name for them, each with the input a Claude
// hook reads: the file tools agy has now (read_file, write_file, edit_file) and the older names it had for them.
// Each mapping here gets at, which makes a path absolute for the hook or keeps it as given (for lead()).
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
// Use the guard reader for redirects, substitutions and commands handed to another shell.
const reader = fileURLToPath(new URL("../guards/lib/cmd-reader.sh", import.meta.url))
const commandPaths = (command) => {
  const result = execFileSync("bash", ["-c", '. "$1" && cmd_read "$(cat)" paths "$2"', "agy", reader, searchFlags],
    { input: command, encoding: "utf8", stdio: "pipe" })
  const records = result.split("\0")
  if (records.pop() !== "") no("conveyor: incomplete command path record: refused")
  return records
}

// The words of the command line c as a shell splits them, or why it is refused (a string). It knows only plain words,
// '...' and "..." with no $, ` or \ inside: any other shell syntax (a chain, a pipe, a redirect, a substitution, a
// glob, an escape, a tilde, a comment, a newline) is refused, as the shell would then do more than run one command.
const words = (c) => {
  if (typeof c !== "string" || c.trim() === "") return "it is empty"
  if (/[\n\r\0]/.test(c)) return "it holds a newline"
  const out = []
  let w = null, q = "", prev = ""
  for (const ch of c) {
    if (q === "'") { if (ch === "'") q = ""; else w += ch; continue }
    if (q === '"') {
      if ("$`\\!".includes(ch)) return `it holds ${ch} inside "..."`
      if (ch === '"') q = ""; else w += ch
      continue
    }
    if (ch === " " || ch === "\t") { if (w !== null) out.push(w); w = null; prev = ""; continue }
    if (ch === "'" || ch === '"') { q = ch; w ??= ""; continue }
    if (";&|".includes(ch)) return `it chains or pipes commands (${ch})`
    if ("<>".includes(ch)) return `it redirects (${ch})`
    if ("$`".includes(ch)) return `it substitutes or expands (${ch})`
    if ("\\(){}*?[]!".includes(ch) || ("~#".includes(ch) && (w === null || prev === "" || "=:".includes(prev))))
      return `it holds shell syntax (${ch})`
    w = (w ?? "") + ch; prev = ch
  }
  if (q) return "a quote is not closed"
  if (w !== null) out.push(w)
  return out
}
// The commands a read-only session may run (--readonly), each by its flags: s, the short ones that take no value (in a
// group, -rn); v, the short ones that take one (-e x, or -A3); long and lv, the long ones that take none and one
// (--glob x or --glob=x); pat, a pattern first (none when -e gives it); rev, a revision may come before --. Only
// these flags are known: any other is refused, among them the ones that write or run a command (find's -exec and
// -delete, -o, -i, git's --output) and the ones that follow a link out of the folder (rg -L, grep -R).
const SEARCHES = {
  rg: { s: "SswxFlcvnNH", v: "egtTABCm", long: ["smart-case", "fixed-strings", "word-regexp", "line-number", "no-heading",
    "files-with-matches", "count", "hidden", "no-ignore"], lv: ["regexp", "glob", "type", "max-count", "context"], pat: true },
  grep: { s: "rnlcvwxFEHhs", v: "eABCm", long: ["recursive", "line-number", "files-with-matches", "count", "fixed-strings",
    "word-regexp"], lv: ["regexp", "include", "exclude", "exclude-dir"], pat: true },
  ls: { s: "laAhRtrS1dF", v: "", long: [], lv: [] },
  "cb-ast run": { s: "", v: "plABC", long: ["json"], lv: ["pattern", "lang"] },
  "git diff": { s: "", v: "U", long: ["stat", "name-only", "name-status", "cached", "staged", "no-color"], lv: [], rev: true },
  "git show": { s: "s", v: "", long: ["stat", "name-only", "name-status", "oneline", "no-color", "patch"], lv: ["format", "pretty"], rev: true },
  "git log": { s: "ps", v: "n", long: ["stat", "name-only", "name-status", "oneline", "no-color", "patch", "follow"],
    lv: ["format", "pretty", "max-count", "since", "until", "author", "grep"], rev: true },
  "git grep": { s: "nlcvwFE", v: "eABC", long: ["cached", "line-number"], lv: [], pat: true, rev: true },
}
// Builders can use more search flags than read-only sessions. Keep their extra flags out of readcmd().
const searchFlags = JSON.stringify(Object.fromEntries(Object.entries(SEARCHES).filter(([, f]) => f.pat)
  .map(([name, f]) => [name, { ...f,
    s: f.s + "iohHqPLa" + ({ grep: "Rz", rg: "Uz", "git grep": "" }[name]),
    v: f.v + (name === "rg" ? "M" : ""),
    long: [...f.long, "ignore-case", "only-matching", "quiet", "text", "files-without-match",
      "invert-match", "line-regexp", "with-filename", "no-filename",
      ...(name === "rg" ? ["pcre2", "multiline", "search-zip", "follow", "case-sensitive", "no-line-number",
        "heading", "no-ignore-vcs", "no-ignore-parent", "no-config", "trim", "stats", "count-matches", "null", "null-data"]
        : ["color", "perl-regexp", "basic-regexp", "extended-regexp", "silent", "no-messages", "null",
          ...(name === "grep" ? ["dereference-recursive", "null-data", "no-ignore-case", "byte-offset"] : ["no-color"])])],
    lv: [...f.lv, "after-context", "before-context",
      ...(name === "rg" ? ["color", "max-depth", "max-columns", "iglob"] : ["max-count", "context"])] }])))
// find's tests and their values (path: the value is a path); its paths come before the first test.
const FIND = { "-name": 1, "-iname": 1, "-path": 1, "-ipath": 1, "-type": 1, "-maxdepth": 1, "-mindepth": 1, "-size": 1,
  "-mtime": 1, "-mmin": 1, "-newer": "path", "-print": 0, "-empty": 0, "-not": 0, "-a": 0, "-and": 0 }
const RUNS = "rg, grep, find, ls, cb-ast run or git diff (with --cached or two revisions), show, log or grep, as one " +
  "command with no chain, pipe, redirect or substitution and only the flags the guard knows"
// A git revision as given before -- (HEAD~2, main..HEAD, a1b2c3, HEAD:a.txt).
const REV = /^[A-Za-z0-9_@][A-Za-z0-9_./~^@:+-]*$/
// Why the command c, run in the folder cwd, is refused for a read-only session, or "" when it is one search the session
// may run: words() splits it, the command and its flags are among SEARCHES (or FIND), and each path it names, as given and
// with its `..` taken off, leads into a folder of roots (through()). A path need not exist (a search of a gone file only
// fails). git runs only in the worktree (root), and only when it is a git checkout: never in <worktree>.rv, where git
// would look for a repository in the folders above it. Bug it fixes: git status, and a git diff with no --cached and
// fewer than two revisions (a range a..b is two), read the work tree and write the index when its stat data is stale,
// as it is in a test action's worktree made read-only: they are refused (git's optional-locks setting does not stop
// git diff's write).
const readcmd = (c, cwd, root, roots) => {
  const ws = words(c)
  if (typeof ws === "string") return ws
  const inside = (x) => x !== "" && [abs(cwd, x), x].every((f) => through(cwd, f, roots) === true)
  const name = ws[0] === "git" || ws[0] === "cb-ast" ? `${ws[0]} ${ws[1] ?? ""}` : ws[0]
  const args = ws.slice(name.includes(" ") ? 2 : 1)
  const paths = []
  if (ws[0] === "git" && !SEARCHES[name]) return `${name} is not a read-only git command it knows`
  if (name.startsWith("git ") && (id(root + "/.git") === null || through(cwd, cwd, new Set([id(root)])) !== true))
    return `git runs only in ${root}, a git checkout`
  if (name === "find") {
    let i = 0
    for (; i < args.length && !args[i].startsWith("-"); i++) paths.push(args[i])
    for (; i < args.length; i++) {
      const k = FIND[args[i]]
      if (k === undefined) return `find's ${args[i]} is not one it knows`
      if (k === 0) continue
      if (++i >= args.length) return `find's ${args[i - 1]} has no value`
      if (k === "path") paths.push(args[i])
    }
  } else {
    const f = SEARCHES[name]
    if (!f) return `${name} is not a search command it knows`
    let pat = !f.pat, ended = false, index = false, revs = 0
    const pos = []
    for (let i = 0; i < args.length; i++) {
      const a = args[i]
      if (ended || !a.startsWith("-") || a === "-") { pos.push([a, ended]); continue }
      if (a === "--") { ended = true; continue }
      if (a.startsWith("--")) {
        const [k, ...v] = a.slice(2).split("=")
        if (k === "cached" || k === "staged") index = true
        if (f.long.includes(k) && !v.length) continue
        if (!f.lv.includes(k)) return `the flag ${a} is not one it knows for ${name}`
        if (!v.length && ++i >= args.length) return `the flag ${a} has no value`
        if (k === "regexp") pat = true
        continue
      }
      for (let j = 1; j < a.length; j++) {
        if (f.s.includes(a[j])) continue
        if (!f.v.includes(a[j])) return `the flag -${a[j]} (in ${a}) is not one it knows for ${name}`
        if (j === a.length - 1 && ++i >= args.length) return `the flag -${a[j]} has no value`
        if (a[j] === "e") pat = true
        break
      }
    }
    for (const [a, ended] of pos) {
      if (!pat) { pat = true; continue }
      if (f.rev && !ended) {
        const w = lead(cwd, a)
        if (w === null) return `the path ${a} cannot be walked (a link loop)`
        if (id(w) === null) {
          if (!REV.test(a)) return `${a} is neither a path in the folder nor a revision`
          revs += a.includes("..") ? 2 : 1
          continue
        }
      }
      paths.push(a)
    }
    if (name === "git diff" && !index && revs < 2)
      return "git diff with no --cached and fewer than two revisions reads the work tree, and writes the index as it does"
  }
  const out = paths.find((p) => !inside(p))
  return out === undefined ? "" : `the path ${out} is not in ${root} or ${root}.rv`
}

// Whether a call reads the one oversized prompt file <worktree>.in/prompt.md (agyexec(), lib/agy.sh), neither the
// folder nor the file a symbolic link, checked both as given and with `..` taken off.
const promptfile = (tool, cwd, root, forms) => {
  if (tool !== "read_file" && tool !== "view_file") return false
  if (forms.length < 2) return false
  const d = root + ".in", f = d + "/prompt.md"
  let pid
  try {
    if (lstatSync(d).isSymbolicLink() || lstatSync(f).isSymbolicLink()) return false
    const s = statSync(f)
    if (!s.isFile()) return false
    pid = `${s.dev}:${s.ino}`
  } catch { return false }
  return forms.every((x) => { const w = lead(cwd, x); return w !== null && id(w) === pid })
}
// The answer to the call read() gives, for the settings file (or --readonly) and worktree dir: a refusal
// {decision: "deny", reason}, an approval {decision: "auto_approve"[, overwrite]}, or null, a call the card's guards
// allowed.
export const decide = (settings, dir, read) => { try {
  if (!settings) no("conveyor: no guard settings file is named for the agy guard hook, so no guard can run: refused")
  if (!dir) no("conveyor: no worktree is named for the agy guard hook: refused")
  let call
  try { call = JSON.parse(read()) } catch { no("conveyor: the call agy gave the guard hook is not JSON: refused") }
  const tc = call && typeof call.toolCall === "object" && call.toolCall ? call.toolCall : {}
  const tool = tc.name, args = tc.args && typeof tc.args === "object" ? tc.args : {}
  if (tool === "finish" && settings === "--readonly" && process.env.CONVEYOR_AGY_FORM === "1") yes()
  const map = Object.hasOwn(TOOLS, tool) && TOOLS[tool]
  if (!map && laneTool(settings, tool, tool === "ask_question" &&
    (call.parentConversationId || [call.rootConversationId, process.env.ANTIGRAVITY_ROOT_CONVERSATION_ID]
      .some((root) => root && root !== call.conversationId)))) yes()
  if (ismcp(tool)) no(`conveyor: ${mcpwhy(tool, args)}`)
  if (!map) no(`conveyor: the tool ${tool} is not one a card session may use (it may use ${Object.keys(TOOLS).join(", ")}): refused`)
  // A command run in another folder (its Cwd) is screened from that folder, as Claude Code's cwd.
  const cwd = abs(dir, tool === "run_command" && typeof args.Cwd === "string" && args.Cwd !== "" ? args.Cwd : dir)
  const input = map[1](args, (p) => abs(cwd, p)), given = map[1](args, (p) => p)
  if (settings === "--readonly") {
    const root = resolve(dir), roots = new Set([root, root + ".rv"].map(id).filter((x) => x !== null))
    // A command: one search (readcmd()), run in a folder (its Cwd, as given and with its `..` taken off) inside them.
    if (tool === "run_command") {
      const c = input.command, gc = typeof args.Cwd === "string" && args.Cwd !== "" ? args.Cwd : dir
      const why = [cwd, gc].every((f) => through(dir, f, roots) === true) ? readcmd(c, cwd, root, roots)
        : `its folder ${gc} is not in ${root} or ${root}.rv`
      if (why) no(`conveyor: this session only reads: the tool run_command is refused for the command ${JSON.stringify(c)}: ${why}. It may run ${RUNS}, on paths in ${root} and ${root}.rv`)
      yes()
    }
    if (!READS.has(tool)) no(`conveyor: this session only reads: the tool ${tool} is refused (it may use ${[...READS].join(", ")}, and run_command for a search)`)
    // Checked where the path leads (through()), both with its `..` taken off first and as the call gave it: either one
    // outside the worktree and the folder beside it is refused, as is a path that leads to no file.
    const p = input.file_path ?? input.path, g = given.file_path ?? given.path
    const forms = [p, g].filter((x) => typeof x === "string" && x !== "")
    const to = [...new Set(forms.map((x) => lead(cwd, x)).filter((x) => x !== null && x !== p))]
    if (promptfile(tool, cwd, root, forms)) yes()
    if (forms.length < 2 || forms.some((x) => { const w = lead(cwd, x); return w === null || id(w) === null || through(cwd, x, roots) !== true }))
      no(`conveyor: this session reads only in ${root} and ${root}.rv, and this ${tool} call names ${typeof p === "string" && p !== "" ? p : "no path"}${to.length ? `, which leads to ${to.join(" and ")}` : ""}: refused`)
    yes()
  }
  if (WRITES.has(tool) && (typeof input.file_path !== "string" || input.file_path === ""))
    no(`conveyor: this ${tool} call names no file (Path or TargetFile), so no guard can screen it: refused`)
  // Check command paths and file tools against the same folder and hooks file, including links.
  const folder = id(abs(dir, ".agents")), hooks = new Set([folder, id(abs(dir, ".agents/hooks.json"))].filter((x) => x !== null))
  const inhooks = (p) => folder === null || through(cwd, p, hooks) !== false
  const namesHooks = /(?:^|[^\w]|\$\w+)\.agents(?:$|[^\w.-])/
  const UNREAD = /[$`*?\[{}~]/
  const BADVAL = /[\s\x00-\x1f\x7f$`*?\[{}~]/
  const expand = (p, vars, tainted, allowVars, isVal) => {
    let out = p
    if (out === "~" || out.startsWith("~/")) {
      const h = process.env.HOME
      // Tilde never word-splits in bash, so spaces in HOME are safe here.
      if (tainted.has("HOME") || tainted.has("*") || typeof h !== "string" || !isAbsolute(h) || /[\x00-\x1f\x7f$`*?\[{}~]/.test(h))
        return null
      out = h + out.slice(1)
    } else if (out.startsWith("~")) return null
    let bad = false
    out = out.replace(/\$([A-Za-z_][A-Za-z0-9_]*)|\$\{([A-Za-z_][A-Za-z0-9_]*)\}/g, (_, a, b) => {
      const name = a || b
      if (name === "HOME") {
        const h = process.env.HOME
        if (tainted.has("HOME") || tainted.has("*") || typeof h !== "string" || !isAbsolute(h) || BADVAL.test(h)) { bad = true; return "" }
        return h
      }
      if (name === "PWD") {
        if (tainted.has("PWD") || tainted.has("*") || !isAbsolute(cwd) || BADVAL.test(cwd)) { bad = true; return "" }
        return cwd
      }
      if (!allowVars || tainted.has(name) || tainted.has("*") || !vars.has(name)) { bad = true; return "" }
      return vars.get(name)
    })
    if (bad || (isVal ? out === "" || BADVAL.test(out) : UNREAD.test(out))) return null
    return out
  }
  const commandBlocked = () => {
    const records = commandPaths(input.command)
    const tainted = new Set(), vars = new Map()
    for (const record of records) {
      if (record.startsWith("taint:")) tainted.add(record.slice(6))
    }
    for (const record of records) {
      const p = record.slice(record.indexOf(":") + 1)
      if (record.startsWith("taint:")) continue
      if (record.startsWith("var:")) {
        const eq = p.indexOf("="), name = eq > 0 ? p.slice(0, eq) : ""
        const tag = eq > 0 ? p.slice(eq + 1, eq + 3) : "", raw = eq > 0 ? p.slice(eq + 3) : ""
        if (!name || tainted.has(name) || tainted.has("*") || (tag !== "u:" && tag !== "q:")) continue
        const val = tag === "u:" ? expand(raw, vars, tainted, false, true) : (raw !== "" && !BADVAL.test(raw) ? raw : null)
        if (val === null || (!isAbsolute(val) && (tainted.has("PWD") || tainted.has("*")))) continue
        vars.set(name, val)
        continue
      }
      if (record.startsWith("code:")) {
        if (inhooks(p) || namesHooks.test(p)) return true
        continue
      }
      // Only a search pattern can treat an escaped dot as regex text. Paths include find, awk and sed arguments.
      if (record.startsWith("pattern:")) {
        if (inhooks(p) || (/[$`*?\[{}]|(?:^|[:=])~/.test(p) && /(?:^|[^\w\\]|\$\w+)\.agents(?:$|[^\w.-])/.test(p))) return true
        continue
      }
      if (record.startsWith("path:") || record.startsWith("subpath:")) {
        if (inhooks(p)) return true
        // When global taint is set (e.g. IFS, eval, nameref), a plain path holding .agents can split into it.
        if (tainted.has("*") && namesHooks.test(p)) return true
        const exp = record.startsWith("path:") ? expand(p, vars, tainted, true, false) : null
        if (exp !== null) {
          if (inhooks(exp)) return true
        } else if (UNREAD.test(p) && namesHooks.test(p)) return true
        continue
      }
      no("conveyor: unknown command path record: refused")
    }
    return false
  }
  const blocked = tool === "run_command" ? commandBlocked()
    : [input.file_path, input.path, given.file_path, given.path].some((p) => typeof p === "string" && p !== "" && inhooks(p))
  if (blocked)
    no(`conveyor: this call names .agents/, which holds the ${researchLane(settings) ? "research lane" : "card"}'s guard hook (.agents/hooks.json): refused`)
  if (settingsclear(settings, dir, map[0], input)) yes()
  const rewrite = screen(settings, dir, cwd, call.conversationId, map[0], input)
  // Research records opened mockups through a Read hook. Keep auto-approval after that hook allows the read.
  if (!rewrite && map[0] === "Read" && researchLane(settings)) yes()
  if (!rewrite) return null
  // A command a guard rewrote (bounded, or wrapped, as a guard that counts its runs records it) runs as rewritten:
  // agy merges overwrite into the call's arguments before it runs it.
  if (map[0] === "Bash" && typeof rewrite.command === "string") yes({ CommandLine: rewrite.command })
  no(`conveyor: a guard rewrote this ${tool} call, and only a command's rewrite can be given back here: refused`)
} catch (e) {
  if (e instanceof Answer) return e.a
  return { decision: "deny", reason: String(e && e.message ? e.message : `conveyor: the agy guard hook failed (${e}): refused`).trim() }
} }

// The hook agy runs; not when decide() is imported. A Node with no import.meta.main runs it all the same, never
// leaving a call unanswered. Written at once (writeSync): a pipe written the other way may not be flushed before the exit.
if (import.meta.main !== false) {
  const [settings, dir, refused] = process.argv.slice(2)
  let input
  const a = decide(settings, dir, () => (input = readFileSync(0, "utf8")))
  if (a) writeSync(1, JSON.stringify(a) + "\n")
  if (a && a.decision === "deny") writeSync(2, a.reason + "\n")
  // agy can omit the hook's reason from its events. Keep only the first refused tool name.
  if (refused && a?.decision === "deny") {
    try {
      const name = JSON.parse(input)?.toolCall?.name
      if (typeof name === "string" && /^[\w.-]+$/.test(name)) writeFileSync(refused, name, { flag: "wx" })
    } catch (e) {
      if (e.code !== "EEXIST" && !(e instanceof SyntaxError)) writeSync(2, String(e) + "\n")
    }
  }
  process.exit(0)
}

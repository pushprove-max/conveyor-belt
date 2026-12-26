// SPDX-License-Identifier: Apache-2.0
// The guard hook of a Codex card session (README.md, Codex builder). session.sh gives it to every Codex build, fix and
// rebase session as Codex's one PreToolUse hook, matching every tool (`-c hooks.PreToolUse=...`), and starts none
// without it. Codex gives it each call as Claude Code gives a PreToolUse hook (tool_name, tool_input, cwd on stdin),
// and it hands the call, as the Claude calls that do the same, to ../opencode/guard.sh, which runs the hooks of the
// card's settings file, the one a Claude session of the card runs with. It answers as Codex reads a PreToolUse hook:
// a refused call is exit 2 with the guard's message on stderr (Codex runs no such call, and tells the model the
// message); a command a hook rewrote is {"hookSpecificOutput": {permissionDecision: "allow", updatedInput}}, and
// Codex runs the rewrite; an allowed call is exit 0 and nothing. An update_plan or view_image call that no hook's
// matcher and no deny rule of the settings covers is allowed with no spawn of guard.sh (unguarded, screen.mjs); a
// settings shape that reader does not know goes to guard.sh. A tool this file does not map to one of Claude's is
// refused, as is any call when the guards cannot run: never run unguarded.
// Usage: node guard.mjs <the card's settings file> <worktree> < <the call>
import { readFileSync, writeSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { abs, laneTool, patchcalls, screen, unguarded } from "../opencode/screen.mjs"

const [settings, dir] = process.argv.slice(2)
// Written at once (writeSync): a pipe written the other way may not be flushed before the exit.
const no = (why) => { writeSync(2, String(why).trim() + "\n"); process.exit(2) }

// Codex's tools by Claude's name for them, each with the input a Claude hook reads. Codex runs every shell command
// as Bash (exec_command, its tool_input the command). apply_patch, its file tool, is screened file by file below.
// Codex runs no hook for write_stdin (keys sent to a command already running), so this file never sees it: session.sh
// runs commands without a terminal (--disable unified_exec_tty), their input closed, so Codex refuses any keys sent to
// one and the tool can only wait for output. laneTool adds questions and subagent tools only in a research lane.
// serenaread handles Serena's search tools separately.
const TOOLS = {
  Bash: ["Bash", (a) => ({ command: a.command, description: a.description, timeout: a.timeout })],
  update_plan: ["TodoWrite", (a) => ({ todos: a.plan })],
  view_image: ["Read", (a, d) => ({ file_path: abs(d, a.path) })],
}

// The MCP tools a card session may call: mcp__serena__<tool> for each tool of SERENAREAD, Serena's search tools, read
// from its shared validated JSON source ../data/serena-tools.json (shared with ../lib/serena.sh). Every other MCP tool
// writes, runs a command or changes Serena, and is refused; so is every MCP call when that JSON cannot be read or
// fails validation.
const SERENATOOLS = fileURLToPath(new URL("../data/serena-tools.json", import.meta.url))
const TOOL_RE = /^[a-z_]+$/

const checktoollist = (obj, key, src) => {
  const list = obj[key]
  if (!Array.isArray(list) || list.length === 0) no(`conveyor: ${key} in ${src} must be a nonempty JSON array, so no MCP tool may be used: refused`)
  const seen = new Set()
  for (let i = 0; i < list.length; i++) {
    const t = list[i]
    if (typeof t !== "string" || !TOOL_RE.test(t)) no(`conveyor: ${key}[${i}] in ${src} is not a permitted tool name (${JSON.stringify(t)}), so no MCP tool may be used: refused`)
    if (seen.has(t)) no(`conveyor: ${key}[${i}] in ${src} repeats tool ${t}, so no MCP tool may be used: refused`)
    seen.add(t)
  }
  return seen
}

const serenaread = () => {
  let raw, data
  try { raw = readFileSync(SERENATOOLS, "utf8") } catch (e) {
    no(`conveyor: the Serena tool list ${SERENATOOLS} cannot be read (${e.code || e.message}), so no MCP tool may be used: refused`)
  }
  try { data = JSON.parse(raw) } catch (e) {
    no(`conveyor: the Serena tool list ${SERENATOOLS} is not valid JSON (${e.message}), so no MCP tool may be used: refused`)
  }
  if (data === null || typeof data !== "object" || Array.isArray(data))
    no(`conveyor: the Serena tool list ${SERENATOOLS} must be a JSON object, so no MCP tool may be used: refused`)
  const keys = Object.keys(data).sort()
  if (keys.length !== 2 || keys[0] !== "SERENAREAD" || keys[1] !== "SERENAWRITE")
    no(`conveyor: the Serena tool list ${SERENATOOLS} must contain only SERENAREAD and SERENAWRITE (got ${keys.join(",") || "none"}), so no MCP tool may be used: refused`)
  const read = checktoollist(data, "SERENAREAD", SERENATOOLS)
  const write = checktoollist(data, "SERENAWRITE", SERENATOOLS)
  for (const t of read) if (write.has(t)) no(`conveyor: tool ${t} in ${SERENATOOLS} appears in both SERENAREAD and SERENAWRITE, so no MCP tool may be used: refused`)
  return [...read].map((t) => `mcp__serena__${t}`)
}

try {
  if (!settings) no("conveyor: no guard settings file is named for the Codex guard hook, so no guard can run: refused")
  if (!dir) no("conveyor: no worktree is named for the Codex guard hook: refused")
  let call
  try { call = JSON.parse(readFileSync(0, "utf8")) } catch { no("conveyor: the call Codex gave the guard hook is not JSON: refused") }
  const tool = call && call.tool_name, args = (call && call.tool_input && typeof call.tool_input === "object") ? call.tool_input : {}
  // A command run in another folder (its workdir) is screened from that folder, as Claude Code's cwd.
  const cwd = abs(dir, tool === "Bash" && typeof args.workdir === "string" && args.workdir !== "" ? args.workdir
    : typeof call.cwd === "string" && call.cwd !== "" ? call.cwd : dir)
  if (tool === "apply_patch") {
    // Every file of the patch is screened; one refused refuses the patch, and a rewrite cannot be put back into it.
    for (const [t, i] of patchcalls(args.command ?? args.input ?? args.patch, cwd))
      if (screen(settings, dir, cwd, call.session_id, t, i)) no(`conveyor: a guard rewrote the ${t} of ${i.file_path} in this apply_patch call, and only a command's rewrite can be applied here: refused`)
    process.exit(0)
  }
  // A Serena search call has Claude's name for it already (mcp__serena__<tool>), and its input as Codex gives it.
  const map = TOOLS[tool] ?? (typeof tool === "string" && tool.startsWith("mcp__") && serenaread().includes(tool) ? [tool, (a) => a] : null)
    ?? laneTool(settings, tool, {
      request_user_input: "AskUserQuestion", request_user_input_async: "AskUserQuestion",
      web_search: "WebSearch", web_fetch: "WebFetch",
      spawn_agent: "Agent", send_input: "SendMessage", resume_agent: "Agent", wait: "TaskOutput", close_agent: "TaskStop",
      collaborationspawn_agent: "Agent", collaborationwait_agent: "TaskOutput", collaborationsend_message: "SendMessage",
      collaborationfollowup_task: "Agent", collaborationlist_agents: "TaskList", collaborationinterrupt_agent: "TaskStop",
    }, call.agent_id || call.parent_session_id || call.source === "subagent")
  if (!map) no(`conveyor: the tool ${tool} is not one a card session may use (it may use ${[...Object.keys(TOOLS), "apply_patch"].join(", ")}, and of MCP tools only Serena's search tools): refused`)
  const input = map[1](args, cwd)
  // An update_plan or view_image call no hook and no deny rule of the settings can touch is allowed with no spawn of guard.sh.
  if (unguarded(settings, dir, map[0], input)) process.exit(0)
  const rewrite = screen(settings, dir, cwd, call.session_id, map[0], input)
  if (!rewrite) process.exit(0)
  // Only a command's rewrite can be put back into Codex's call as it was meant; any other is refused.
  if (map[0] !== "Bash" || typeof rewrite.command !== "string") no(`conveyor: a guard rewrote this ${tool} call, and only a command's rewrite can be applied here: refused`)
  writeSync(1, JSON.stringify({ hookSpecificOutput: { hookEventName: "PreToolUse", permissionDecision: "allow", updatedInput: { ...args, command: rewrite.command } } }) + "\n")
} catch (e) {
  no(e && e.message ? e.message : `conveyor: the Codex guard hook failed (${e}): refused`)
}

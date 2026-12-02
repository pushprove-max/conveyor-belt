// SPDX-License-Identifier: Apache-2.0
// The guard plugin of an OpenCode 2.x card session (README.md, OpenCode builder): ../guard.mjs for OpenCode 2.x's
// plugin API. OpenCode 2.x loads a configured plugin only as a folder, from the "./server" export of its package.json;
// session.sh names this folder as the one `plugin` of the config file OPENCODE_CONFIG names (ocready()) and starts no
// 2.x session without it. Its setup() hooks each tool call (ctx.tool.hook("execute.before")) and gives the call to
// ../guard.sh, in the shape Claude Code gives a PreToolUse hook (tool_name, tool_input), and guard.sh runs the card's
// guards on it: the hooks of the card's settings file. A call they refuse fails here with their message (a throw:
// OpenCode 2.x makes it the call's Tool.Error, runs no tool whose before hook fails, and tells the model the message);
// a command a hook rewrote runs as rewritten. A tool this file does not map to one of Claude's is refused, as is any
// call when the guards cannot run: never run unguarded.
import { abs, patchcalls, screen } from "../screen.mjs"

// OpenCode 2.x's tools by Claude's name for them, each with the input a Claude hook reads (a path made absolute from
// the worktree). patch (2.x's apply_patch, the same patch text) is screened file by file below (patchcalls,
// ../screen.mjs). subagent, question, skill, the media, session, worktree, automation and MCP tools are not here: a
// card session runs no subagent and asks nobody, and the rest are refused.
const TOOLS = {
  shell: ["Bash", (a) => ({ command: a.command, timeout: a.timeout, run_in_background: a.background === true })],
  edit: ["Edit", (a, d) => ({ file_path: abs(d, a.path), old_string: a.oldString, new_string: a.newString, replace_all: a.replaceAll === true })],
  write: ["Write", (a, d) => ({ file_path: abs(d, a.path), content: a.content })],
  read: ["Read", (a, d) => ({ file_path: abs(d, a.path), offset: a.offset, limit: a.limit })],
  grep: ["Grep", (a, d) => ({ pattern: a.pattern, path: abs(d, a.path), glob: a.include })],
  glob: ["Glob", (a, d) => ({ pattern: a.pattern, path: abs(d, a.path) })],
  webfetch: ["WebFetch", (a) => ({ url: a.url, format: a.format })],
  websearch: ["WebSearch", (a) => ({ query: a.query })],
}

// The hook of one call: OpenCode 2.x gives {tool, sessionID, input, ...} and runs the call with the input left in it.
// The worktree is the one the engine names (CLAUDE_PROJECT_DIR, as for a Claude session), else OpenCode's folder.
function before(call) {
  const dir = process.env.CLAUDE_PROJECT_DIR || process.cwd()
  const tool = call && call.tool, map = TOOLS[tool]
  if (!map && tool !== "patch") throw new Error(`conveyor: the tool ${tool} is not one a card session may use (it may use ${Object.keys(TOOLS).join(", ")}, patch): refused`)
  const settings = process.env.CONVEYOR_GUARD_SETTINGS
  if (!settings) throw new Error("conveyor: no card settings file is named (CONVEYOR_GUARD_SETTINGS), so no guard can run: refused")
  const input = (call && call.input) || {}
  if (!map) {
    // Every file of the patch is screened; one refused refuses the patch, and a rewrite cannot be put back into it.
    for (const [t, i] of patchcalls(input.patchText, dir))
      if (screen(settings, dir, dir, call.sessionID, t, i)) throw new Error(`conveyor: a card guard rewrote the ${t} of ${i.file_path} in this patch call, and only a command's rewrite can be applied here: refused`)
    return
  }
  // A command run in another folder (shell's workdir) is screened from that folder, as Claude Code's cwd.
  const cwd = map[0] === "Bash" && typeof input.workdir === "string" && input.workdir !== "" ? abs(dir, input.workdir) : dir
  const rewrite = screen(settings, dir, cwd, call.sessionID, map[0], map[1](input, dir))
  if (!rewrite) return
  // Only a command's rewrite can be put back into OpenCode's call as it was meant; any other is refused.
  if (map[0] === "Bash" && typeof rewrite.command === "string") call.input = { ...input, command: rewrite.command }
  else throw new Error(`conveyor: a card guard rewrote this ${tool} call, and only a command's rewrite can be applied here: refused`)
}

// One default export, {id, setup}: the shape OpenCode 2.x's loader takes as a server plugin.
export default { id: "conveyor-guard", setup: async (ctx) => { await ctx.tool.hook("execute.before", before) } }

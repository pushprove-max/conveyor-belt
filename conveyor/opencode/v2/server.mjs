// SPDX-License-Identifier: Apache-2.0
// The guard plugin of an OpenCode 2.x card session (README.md, OpenCode builder), written for OpenCode 2.x's
// plugin API. OpenCode 2.x loads a configured plugin only as a folder, from the "./server" export of its package.json;
// session.sh names this folder as the one `plugin` of the config file OPENCODE_CONFIG names (ocready()) and starts no
// 2.x session without it. Its setup() hooks each tool call (ctx.tool.hook("execute.before")) and gives each call but
// the unguarded ones below to ../guard.sh, in the shape Claude Code gives a PreToolUse hook (tool_name, tool_input), and guard.sh runs the card's
// guards on it: the hooks of the card's settings file. A call they refuse fails here with their message (a throw:
// OpenCode 2.x makes it the call's Tool.Error, runs no tool whose before hook fails, and tells the model the message);
// a command a hook rewrote runs as rewritten. A read, grep or glob call that no hook matcher and no deny rule of the
// settings covers is allowed with no spawn of guard.sh (unguarded, ../screen.mjs). A tool this file does not map to
// one of Claude's is refused, as is any call that goes to guard.sh when the guards cannot run (a settings file
// unguarded() cannot read sends the call to guard.sh, which refuses it).
import { abs, laneTool, patchcalls, screen, unguarded } from "../screen.mjs"
import { decide } from "../../agy/guard.mjs"

// OpenCode 2.x's tools by Claude's name for them, each with the input a Claude hook reads (a path made absolute from
// the worktree). patch (2.x's apply_patch, the same patch text) is screened file by file below (patchcalls,
// ../screen.mjs).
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

// Tool mapping for --readonly mode (test-action scans via ocrun() ro-shell), delegated to agy/guard.mjs decide().
// Pass raw paths so decide()'s lead() walks symlinks before collapsing .. segments.
const ROTOOLS = {
  shell: ["run_command", (a, d) => ({ CommandLine: a.command, Cwd: typeof a.workdir === "string" && a.workdir !== "" ? a.workdir : d })],
  read: ["read_file", (a) => ({ Path: typeof a.path === "string" && a.path !== "" ? a.path : "" })],
  grep: ["grep_search", (a) => ({ Query: a.pattern, SearchPath: a.path || "." })],
  glob: ["find_by_name", (a) => ({ Pattern: a.pattern, SearchDirectory: a.path || "." })],
  list: ["list_dir", (a) => ({ DirectoryPath: a.path || "." })],
}

// The hook of one call: OpenCode 2.x gives {tool, sessionID, input, ...} and runs the call with the input left in it.
// The worktree is the one the engine names (CONVEYOR_PROJECT_DIR or CLAUDE_PROJECT_DIR), else OpenCode's folder.
function before(call, topLevel) {
  const dir = process.env.CONVEYOR_PROJECT_DIR || process.env.CLAUDE_PROJECT_DIR || process.cwd()
  const tool = call && call.tool
  const settings = process.env.CONVEYOR_GUARD_SETTINGS
  if (!settings) throw new Error("conveyor: no guard settings file is named (CONVEYOR_GUARD_SETTINGS), so no guard can run: refused")
  const input = (call && call.input) || {}
  if (settings === "--readonly") {
    const rmap = Object.hasOwn(ROTOOLS, tool) && ROTOOLS[tool]
    const name = rmap ? rmap[0] : tool
    const args = rmap ? rmap[1](input, dir) : input
    const ans = decide("--readonly", dir, () => JSON.stringify({ toolCall: { name, args } }))
    if (ans && ans.decision === "deny") throw new Error(ans.reason)
    return
  }
  if (tool === "patch") {
    // Every file of the patch is screened; one refused refuses the patch, and a rewrite cannot be put back into it.
    for (const [t, i] of patchcalls(input.patchText, dir))
      if (screen(settings, dir, dir, call.sessionID, t, i)) throw new Error(`conveyor: a guard rewrote the ${t} of ${i.file_path} in this patch call, and only a command's rewrite can be applied here: refused`)
    return
  }
  const map = Object.hasOwn(TOOLS, tool) && TOOLS[tool]
  if (!map && laneTool(settings, tool, tool === "question" && !topLevel.has(call.sessionID))) return
  if (!map) throw new Error(`conveyor: the tool ${tool} is not one a card session may use (it may use ${Object.keys(TOOLS).join(", ")}, patch): refused`)
  // A command run in another folder (shell's workdir) is screened from that folder, as Claude Code's cwd.
  const cwd = map[0] === "Bash" && typeof input.workdir === "string" && input.workdir !== "" ? abs(dir, input.workdir) : dir
  const mapped = map[1](input, dir)
  // A read or search call no hook and no deny rule of the settings can touch is allowed with no spawn of guard.sh.
  if (unguarded(settings, dir, map[0], mapped)) return
  const rewrite = screen(settings, dir, cwd, call.sessionID, map[0], mapped)
  if (!rewrite) return
  // Only a command's rewrite can be put back into OpenCode's call as it was meant; any other is refused.
  if (map[0] === "Bash" && typeof rewrite.command === "string") call.input = { ...input, command: rewrite.command }
  else throw new Error(`conveyor: a guard rewrote this ${tool} call, and only a command's rewrite can be applied here: refused`)
}

// One default export, {id, setup}: the shape OpenCode 2.x's loader takes as a server plugin.
export default { id: "conveyor-guard", setup }

async function setup(ctx) {
  // execute.before carries only the session ID. Only a known top-level session may ask.
  const topLevel = new Set()
  const id = ctx.session?.id ?? ctx.sessionID ?? ctx.session_id
  const parent = ctx.session?.parentID ?? ctx.parentID ?? ctx.info?.parentID
  if (id && !parent) topLevel.add(id)
  if (process.env.CONVEYOR_RESEARCH_CLI === "opencode") {
    // With --continue only the first non-child prompt may identify the resumed session.
    let resumeChildren = !id && !parent ? new Set() : null
    function identify(id, parentID, created) {
      if (typeof id !== "string" || !id) return
      if (parentID) {
        resumeChildren?.add(id)
        topLevel.delete(id)
      } else if (created || resumeChildren?.has(id) === false) {
        resumeChildren = null
        topLevel.add(id)
      }
    }
    listen(ctx, topLevel, identify).catch(error => {
      if (!ctx.signal?.aborted) console.error("conveyor-guard", error)
    })
    if (resumeChildren) await ctx.session?.hook?.("prompt", async payload => {
      identify(payload.sessionID, payload.parentID ?? payload.info?.parentID, false)
    })
  }
  await ctx.tool.hook("execute.before", call => before(call, topLevel))
}

async function listen(ctx, topLevel, identify) {
  for await (const event of ctx.event.subscribe({ signal: ctx.signal })) {
    const props = event.properties ?? event.data ?? event
    const info = props.info ?? props
    const id = props.sessionID ?? info.id
    if (!id) continue
    if (event.type === "session.deleted") topLevel.delete(id)
    if (event.type === "session.created") identify(id, props.parentID ?? info.parentID, true)
  }
}

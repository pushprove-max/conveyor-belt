// SPDX-License-Identifier: Apache-2.0
// The agy guard hook's decision on an MCP tool call (./guard.mjs). agy calls an MCP tool as call_mcp_tool {ServerName,
// ToolName, Arguments} (a lazy tool, agy's default) or as mcp_<server>_<tool> (an eager one). Only a read-only session
// (a review or judge) may call one: a tool of the server serena that Conveyor gave it (serenaagy(), lib/serena.sh), and
// only one of that server's enabledTools (SERENAREAD). Every other MCP call is refused. A call's paths are not checked
// here (a search with no path reads the whole project): serenaagy() writes the file only for a worktree with no
// symbolic link out of it and <worktree>.rv, which Serena would follow.
import { lstatSync, readFileSync } from "node:fs"

// Whether agy's tool name is an MCP call.
export const ismcp = (tool) => tool === "call_mcp_tool" || (typeof tool === "string" && tool.startsWith("mcp_"))

// The tools of the Serena that Conveyor gave the session in the worktree dir, or why it gave none (a string).
// serenaagy() writes the same bytes to <worktree>.mcp.json, beside the worktree, where no session can write, and to
// <worktree>/.agents/mcp_config.json, the file agy reads. The server is Conveyor's only when the two are the same,
// neither .agents nor the file agy reads is a symbolic link, and the file is the one server serena with enabledTools a
// list of names. A file of the project's own (tracked, or one left from another session) is not Conveyor's.
const served = (dir) => {
  let ours, theirs
  try { ours = readFileSync(dir + ".mcp.json", "utf8") } catch { return "Conveyor gave this session no Serena" }
  try {
    if (lstatSync(dir + "/.agents").isSymbolicLink() || lstatSync(dir + "/.agents/mcp_config.json").isSymbolicLink())
      return "the worktree's .agents/mcp_config.json is a symbolic link"
    theirs = readFileSync(dir + "/.agents/mcp_config.json", "utf8")
  } catch { return "the worktree's .agents/mcp_config.json cannot be read" }
  if (ours !== theirs) return "the worktree's .agents/mcp_config.json is not the one Conveyor wrote"
  let c
  try { c = JSON.parse(ours) } catch { return "Conveyor's MCP file is not JSON" }
  const obj = (v) => v !== null && typeof v === "object" && !Array.isArray(v)
  const s = obj(c) ? c.mcpServers : null, t = obj(s) && obj(s.serena) ? s.serena.enabledTools : null
  if (!obj(s) || Object.keys(s).join(",") !== "serena" || !Array.isArray(t) || !t.every((x) => typeof x === "string"))
    return "Conveyor's MCP file is not the one server serena with a list of its tools"
  return t
}

// Why the MCP call tool(args) is refused, in a read-only session (readonly) or not, with the worktree dir; "" when it may run.
export const mcpwhy = (tool, args, readonly, dir) => {
  const a = args !== null && typeof args === "object" ? args : {}
  const named = tool === "call_mcp_tool" ? `${tool} (server ${JSON.stringify(a.ServerName)}, tool ${JSON.stringify(a.ToolName)})` : tool
  if (!readonly) return `the MCP call ${named} is refused: only a review or judge may call an MCP tool`
  const tools = served(dir)
  if (typeof tools === "string") return `the MCP call ${named} is refused: ${tools}`
  const t = tool === "call_mcp_tool" ? (a.ServerName === "serena" ? a.ToolName : null)
    : tool.startsWith("mcp_serena_") ? tool.slice("mcp_serena_".length) : null
  return typeof t === "string" && tools.includes(t) ? ""
    : `the MCP call ${named} is refused: a card session may call only the server serena's tools ${tools.join(", ")}`
}

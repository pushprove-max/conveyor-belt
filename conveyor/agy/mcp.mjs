// SPDX-License-Identifier: Apache-2.0
// The agy guard hook's decision on an MCP tool call (./guard.mjs). agy calls an MCP tool as call_mcp_tool {ServerName,
// ToolName, Arguments} (a lazy tool, agy's default) or as mcp_<server>_<tool> (an eager one). Outside Research a
// session may call no MCP tool: every call_mcp_tool and mcp_* call is refused.

// Whether agy's tool name is an MCP call.
export const ismcp = (tool) => tool === "call_mcp_tool" || (typeof tool === "string" && tool.startsWith("mcp_"))

// Why the MCP call tool(args) is refused.
export const mcpwhy = (tool, args) => {
  const a = args !== null && typeof args === "object" ? args : {}
  const named = tool === "call_mcp_tool" ? `${tool} (server ${JSON.stringify(a.ServerName)}, tool ${JSON.stringify(a.ToolName)})` : tool
  return `the MCP call ${named} is refused: card sessions may not use MCP tools`
}

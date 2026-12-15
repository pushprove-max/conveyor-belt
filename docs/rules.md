# The Serena rule

For Antigravity, you can turn on [Serena](configuration.md#the-rule-serena) for any of the five roles
(`build`, `fix`, `testfix`, `review` and `judge`).

The guard allows only `find_symbol`, `find_referencing_symbols` and `get_symbols_overview` on the `serena` server.
It blocks all other MCP calls, including writes. If `.agents/mcp_config.json` differs by even one byte from
Conveyor's copy beside the worktree, the guard blocks all MCP calls.

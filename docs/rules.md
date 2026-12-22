# The Serena rule

For Antigravity, you can turn on [Serena](configuration.md#the-rule-serena) for any of the five roles
(`build`, `fix`, `testfix`, `review` and `judge`).

The guard allows only `find_symbol`, `find_referencing_symbols` and `get_symbols_overview` on the `serena` server.
It blocks all other MCP calls, including writes. If `.agents/mcp_config.json` differs by even one byte from
Conveyor's copy beside the worktree, the guard blocks all MCP calls.

# Self-heals on Antigravity

On the Rules tab, open **Models & AI** and choose **antigravity** and a model under **Self-heals**.
Every project can use every Antigravity model that `agy models` lists, the built-in defaults, or another name in **Other…**.

Both check readers and the fix judge run `agy` in a read-only sandbox. The fixer and the larger
model can edit files in their worktrees. Leave the effort at **Default effort** to use the
model's own effort. Conveyor then omits `--effort`.

To set the models from the command line, use [`control heals`](commands.md). You can also
set the [default fix models](configuration.md#self-heals-fix) in the pack.

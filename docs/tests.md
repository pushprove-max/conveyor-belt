# Debug a test case

On the Board, open **Tests** and click **Debug** next to a failed or flaky case. Choose a CLI, model and effort
for each of up to three debuggers. You can use Claude, Codex, Antigravity or OpenCode 2.x on the build machine.

From the command line, run `conveyor.sh testaction debug <test file> <case> <cli>:<model>:<effort> [...]`.
Use `claude`, `codex`, `antigravity` or `opencode` for the CLI. For OpenCode, include the provider in the model name.

Each debugger has 45 minutes (2,700 seconds) to run the case and try a fix in its own detached worktree.
OpenCode uses a writable 2.x session with the Conveyor guard plugin. The Board shows each report and diff.
Your checkout stays unchanged.

# CLI adapter rules

- A change to how one CLI runs a session is made for each CLI: `claude`, `codex`, `opencode` (v1 and v2) and `agy`.
  When one CLI cannot do it, say so in a comment and in the reply. Test each CLI.
- Credentials are removed from output in one place only. Each exit path goes through that place: success, failure,
  timeout, a signal and a crash of the CLI. Test that a token does not show in the log or the record on each path.
- Read the CLI's version and its output shape. Refuse a shape you do not know, and name the line.

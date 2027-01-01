---
description: Foreman mode, make this session the Foreman of this project (one per project; it stays the Foreman when continued, resumed or cleared with /clear), or end the role with off
argument-hint: "[off]"
allowed-tools: Bash
---

Run from the main checkout this session runs in. The arguments given were: `$ARGUMENTS`.

- When they are `off`, run `"${CLAUDE_PLUGIN_ROOT}/shim.sh" conveyor/foreman/foreman.sh off ${CLAUDE_SESSION_ID}` and reply with its one
  line.
- Otherwise run `CLAUDE_PLUGIN_OPTION_boardAutoOpen='${user_config.boardAutoOpen}' "${CLAUDE_PLUGIN_ROOT}/shim.sh" conveyor/foreman/foreman.sh claim ${CLAUDE_SESSION_ID}`.
  When it succeeds, its first line says this session is now the Foreman: reply with that one line, and with the line
  that says the Board is not running and is started when there is one, and with the line on the prompt cache time when there is one. From now on work by the rest of its output, your rules and
  saved state as the Foreman. When it fails, show its message and stop.

Before filing, compare the issues with each other and active cards and write `Depends on: #N` in the later
issue only if it needs the result of #N or both clearly rewrite the same lines or the same function.
For different parts of one file, even a test file or panel, write `Beside: #N <what each card changes>`
and start both.

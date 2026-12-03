# CLI adapter rules

The exit-path table is `conveyor/tests/helpers/cliredact.sh`: rows `CR_CLIS` (claude, codex, opencode v1 and v2,
agy), columns `CR_CODES` (success, failure, timeout, SIGTERM, crash). `cr_check` runs engine code at each cell with a
token in the CLI's words, failing when the token shows in its log or record. Its runners are in
`conveyor/tests/cliexits.test.sh`.

- A change to how a CLI runs or ends, or to what of its words the engine logs or records, adds its runner there, with
  a case per row.
- A new CLI, or a version that runs differently, is a new row; a new way a run ends is a new column.
- The table's cases pass: each cell's step succeeds on exit 0, any other exit blocks the card with its reason and an
  issue comment, and the token shows in neither its log nor its record (the card's lines and that comment).

# CODEXREAD in session.sh: the fields of a Codex build, fix or rebase session's line, from its output (`codex exec
# --json`: one event a line, thread.started, turn.*, item.* and error), as SESSIONREAD gives a Claude session's.
# CPDEFS (lib/claudelast.sh) goes before it: its cpcodex is the one test of a compacted line.
# Arguments: $m, $e, $s, and $run: the running total the session file Codex keeps held (rollout()), a resumed try's
# less the total its thread held before it (cxsince()), null when none was read. A turn.completed event holds the turn's usage, {input_tokens (cache reads among them),
# cached_input_tokens, output_tokens (reasoning among them)}; a session cut off before its turn completed has none,
# and $run is taken instead. tokens is the fresh ones (input and output) under codex, as a Codex review's. usage is the
# split as a Claude session's: Codex reports no cache writes (write and write1h 0). turns are the items it completed
# (its messages, commands and file changes; not the notices Codex gives as error items), tools its commands, file
# changes and other calls by kind, cacheHit the share of input read from the cache (null when no input).
# ok requires a completed turn with usage and no failed turn. Only reconnect errors before the last completion are allowed.
[inputs | fromjson? // empty | objects] as $all
  | ([range(0; $all | length) as $i | select($all[$i].type == "turn.completed") | $i] | last) as $lastDone
  | ($all | map(select(.type == "turn.completed") | .usage | objects)) as $t
  | (if ($t | length) > 0 then $t elif ($run | type) == "object" then [$run] else [] end) as $u
  | ([$all[] | select(.type == "item.completed") | .item.type // "item" | tostring | select(. != "error")]) as $it
  | (if ($u | length) == 0 then null
     else $u | {input: (map((.input_tokens // 0) - (.cached_input_tokens // 0)) | add), read: (map(.cached_input_tokens // 0) | add), output: (map(.output_tokens // 0) | add)} end) as $k
  # The lines of the session file Codex keeps of the thread (--rawfile roll: rollout(), lib/claudelast.sh), none when it
  # was not given.
  | ([$ARGS.named.roll | strings | splits("\n") | fromjson? // empty | objects]) as $rl
  # diag, as SESSIONREAD's: counts and names alone, never the text of a command or its output. toolOutMax and
  # toolOutBytes, the largest and the total bytes of the output of the commands and MCP calls it completed; from the
  # session file, when given: compactions, its compacted lines (the thread's, so a resumed try's count holds the earlier
  # tries' too); cli, the Codex version its session_meta line names; serviceTier, the last service_tier a session_meta or
  # turn_context line, or a thread_settings_applied event_msg line's thread_settings, names, as the
  # Board reads it (a Codex that reads the user's config.toml, codexcaps() with no isolate, can request one).
  | (try ({}
      + ([$all[] | select(.type == "item.completed") | .item | objects
          | if .type == "command_execution" then .aggregated_output | strings | utf8bytelength
            elif .type == "mcp_tool_call" and .result != null then .result | tojson | utf8bytelength else empty end]
        | if length == 0 then {} else {toolOutMax: max, toolOutBytes: add} end)
      + (if ($rl | length) == 0 then {} else {compactions: ([$rl[] | select(cpcodex)] | length)} end)
      + ((first($rl[] | select(.type == "session_meta") | .payload.cli_version? | strings | select(test("^[0-9A-Za-z][0-9A-Za-z.+_-]{0,39}$"))) | {cli: .}) // {})
      + (([$rl[] | if .type == "event_msg" and .payload.type? == "thread_settings_applied" then .payload.thread_settings.service_tier?
            elif .type | IN("session_meta", "turn_context") then .payload.service_tier? else empty end
          | strings | select(test("^[A-Za-z0-9_-]{1,40}$"))] | last | {serviceTier: strings}) // {})) catch {}) as $dg
  | {model: $m, effort: $e, sec: $s}
    + (if $dg == {} then {} else {diag: $dg} end)
    + (if $k == null then {unread: (if ($all | length) == 0 then "the session output holds no event" else "the session output holds no token usage" end)}
       else $k | {tokens: {codex: (.input + .output)}, usage: {input, write: 0, write1h: 0, read, output}} end)
    + {stats: {turns: ($it | length), tools: ($it | map(select(IN("agent_message", "reasoning", "item") | not)) | group_by(.) | map({key: .[0], value: length}) | from_entries),
         cacheHit: (if $k != null and ($k.input + $k.read) > 0 then $k.read / ($k.input + $k.read) * 1000 | round / 1000 else null end)},
       ok: (($t | length) > 0 and all($all[]; .type != "turn.failed")
         and all(range(0; $all | length); . as $i | $all[$i]
           | .type != "error" or ($i < $lastDone and ((.message // "") | type == "string" and test("^Reconnecting\\.\\.\\. [0-9]+/[0-9]+")))))}

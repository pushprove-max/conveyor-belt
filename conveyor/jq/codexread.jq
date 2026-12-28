# SPDX-License-Identifier: Apache-2.0
# CODEXREAD in session.sh: the fields of a Codex build, fix or rebase session's line, from its output (`codex exec
# --json`: one event a line, thread.started, turn.*, item.* and error), as SESSIONREAD gives a Claude session's.
# CPDEFS (lib/claudelast.sh) goes before it: its cpcodex is the one test of a compacted line.
# Arguments: $m, $e, $s, and $run: the running total the session file Codex keeps held (rollout()), a resumed try's
# base is in $ARGS.named.cxb, null when none was read. codexusage.jq splits each
# turn.completed event's input into fresh input, cache writes and reads. A session cut off before its turn
# completed uses $run instead. tokens counts fresh input, writes and output. turns are the items it completed
# (its messages, commands and file changes; not the notices Codex gives as error items), tools its commands, file
# changes and other calls by kind, cacheHit the share of input read from the cache (null when no input).
# ok requires a completed turn with usage and no failed turn. Only reconnect errors before the last completion are allowed.
[inputs | fromjson? // empty | objects] as $all
  | ([range(0; $all | length) as $i | select($all[$i].type == "turn.completed") | $i] | last) as $lastDone
  | ($all | map(select(.type == "turn.completed") | .usage | objects)) as $t
  | ($all | map(select(.type == "thread.started")) | first | .thread_id) as $id
  | ($ARGS.named.cxb | if .id == $id then .total else null end) as $base
  | ([$base | objects] | codexusage) as $b
  | ([$run | objects] | codexusage) as $end
  | ($t | codexusage | codexround($b; $end)) as $k
  | ([$all[] | select(.type == "item.completed") | .item.type // "item" | tostring | select(. != "error")]) as $it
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
  | ([$rl[] | select(.payload.type? == "token_count") | .payload.info.model_context_window | numbers | select(. > 0)] | last) as $window
  | ([$it | length, 1] | max) as $calls
  | {model: $m, effort: $e, sec: $s}
    + (if $window != null and $k != null and ($k.input + $k.write + $k.read) > $calls * $window
       then {countingFault: "Codex counting fault for \($m). \($k.input + $k.write + $k.read) input tokens in \($calls) calls exceed the context window of \($window) per call."}
       else {} end)
    + (if $id == null or ($k == null and $b == null) then {} else
        {cxThread: {id: $id, total: {
          input_tokens: ([$k, $b | objects | .input, .read, .write] | add),
          cached_input_tokens: ([$k, $b | objects | .read] | add),
          cache_write_input_tokens: ([$k, $b | objects | .write] | add),
          output_tokens: ([$k, $b | objects | .output] | add)}}} end)
    + (if $dg == {} then {} else {diag: $dg} end)
    + (if $k == null then {unread: (if $end != null then "the Codex session total is below the saved thread counts"
                                    elif ($all | length) == 0 then "the session output holds no event" else "the session output holds no token usage" end)}
       else $k | {tokens: codextokens, usage: {input, write, write1h: 0, read, output}} end)
    + {stats: {turns: ($it | length), tools: ($it | map(select(IN("agent_message", "reasoning", "item") | not)) | group_by(.) | map({key: .[0], value: length}) | from_entries),
         cacheHit: ($k | codexhit)},
       ok: (($t | length) > 0 and all($all[]; .type != "turn.failed")
         and all(range(0; $all | length); . as $i | $all[$i]
           | .type != "error" or ($i < $lastDone and ((.message // "") | type == "string" and test("^Reconnecting\\.\\.\\. [0-9]+/[0-9]+")))))}

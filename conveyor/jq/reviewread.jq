# SPDX-License-Identifier: Apache-2.0
# What a Codex review's events say of it: its tokens and split (the turns completed, else $run, the running
# total its session file held), and its turns and tool calls by kind (the items that are not a message or reasoning), and cacheHit, the share of input read from the cache (null when no input).
# cacheFirst uses the first request in the rollout, else the first completed turn. A running total cannot stand in for either.
[inputs | fromjson? // empty] as $all
  | ([$all[] | select(.type == "item.completed") | .item.type // "item"]) as $it
  | ($all | map(select(.type == "turn.completed") | .usage | objects)) as $t
  | (if ($t | length) > 0 then $t elif $run != null then [$run] else [] end)
  | ((first($ARGS.named.roll | strings | splits("\n") | fromjson? | objects
      | select(.type == "token_usage_record") | .payload | objects | .usage | objects)
      | select((.input_tokens | type) == "number" and (.cached_input_tokens | type) == "number"))
      // $t[0]) as $first
  | codexusage | select(. != null or $first != null)
  | (if . == null then {unread: "the review output holds no token usage"}
     else {tokens: codextokens, usage: .} end)
    + {model: $m, effort: $e, sec: $s, stats: {cacheHit: (if . == null then null else codexhit end),
    turns: ($t | length), tools: ($it | map(select(IN("agent_message", "reasoning", "item") | not)) | group_by(.) | map({key: .[0], value: length}) | from_entries)}}
    + (if $first == null then {} else {cacheFirst: ($first | {input: (.input_tokens // 0), cached: (.cached_input_tokens // 0)})} end)

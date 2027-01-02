# AGYREAD in lib/agy.sh (AGYUSE's agyuse, agysum and agydone before it): the fields of an agy session's line, from its output
# (`agy -p --output-format stream-json`: one event a line, {event, <its name>: {...}}), as OPENCODEREAD gives an
# OpenCode session's. Arguments: $m, $e, $s, and for a resumed call agyb (by name, below). effort is $e, the one agy was
# given (--effort), and left out when it was given none. The model is the one the init event names (agy names it there
# when --model is given), else $m. The usage is the last result event's (agy sums it over the turns, and over earlier
# turns of a resumed conversation: when agyb, {id, total} from agybase() in lib/claudelast.sh, names the same
# conversation id, its input, read and output come off the result's agyuse split, never under 0), else, with no result,
# the sum of the usage of each step that ended (step_update, state DONE; its own steps, so no base comes off). agyuse
# splits it: input_tokens with the cache reads (cache_read_tokens) in it or without them, and output_tokens the thinking
# ones (total_tokens is input and output). tokens is the fresh ones
# (input with no cache reads, and output), under claude: the key of the sessions' tokens, whichever program runs them.
# usage is the split as a Claude session's, with no cost: agy reports none, so the Board prices the step from this
# split at its model's price (card_costs), and a model with no price leaves it unpriced, never guessed; agy reports no
# cache writes (write and write1h 0). stats: its turns (num_turns), its tool calls by tool (each tool step that ended)
# and the cache hit (the cache reads of all input). ok: the result's status is SUCCESS. With no result and no step
# usage, or a result with no whole usage, unread says why. agyId, the conversation id, only when the caller names agyid
# true (planspend()): a card line has no such field, and the records refuse a line with one.
[inputs | fromjson? // empty | objects] as $all
  | def n: if type == "number" then . else null end;
  ([$all[] | select(.event == "result") | .result | objects] | last) as $r
  | ($r.usage? | objects // null) as $u
  | [$all[] | agydone | agyuse] as $steps
  | (($r.conversation_id? | strings | select(. != ""))
      // first($all[] | (.conversation_id?, .step_update.conversation_id?, .result.conversation_id?) | strings | select(. != ""))
      // null) as $cid
  | ((try ($ARGS.named.agyb | select(type == "object" and (.id | type) == "string" and .id == $cid) | .total | objects) catch null) // null) as $b
  | (if $r != null then
       (if $u == null or ($u.input_tokens | n) == null or ($u.output_tokens | n) == null then null
        else $u | agyuse
          | if $b == null then .
            else {input: ([.input - (($b.input | numbers) // 0), 0] | max), write: 0, write1h: 0,
                  read: ([.read - (($b.read | numbers) // 0), 0] | max),
                  output: ([.output - (($b.output | numbers) // 0), 0] | max)} end end)
     elif ($steps | length) > 0 then $steps | agysum else null end) as $k
  | {model: ([$all[] | select(.event == "init") | .init.model? | strings] | last // $m), sec: $s} + (if $e == "" then {} else {effort: $e} end)
    + (if $k != null then {tokens: {claude: ($k.input + $k.output)}, usage: $k}
       elif $r != null then {unread: "the agy result holds no whole token usage"}
       else {unread: (if ($all | length) == 0 then "the agy output holds no event" else "the agy output holds no result" end)} end)
    + (if $cid != null and $ARGS.named.agyid == true then {agyId: $cid} else {} end)
    + {stats: {turns: ($r.num_turns? | n),
        tools: ([$all[] | select(.event == "step_update") | .step_update | objects | select(.step_type == "tool" and .state == "DONE") | .tool_name | strings]
          | group_by(.) | map({key: .[0], value: length}) | from_entries),
        cacheHit: (if $k == null or $k.input + $k.read == 0 then null else $k.read / ($k.input + $k.read) * 1000 | round / 1000 end)},
       ok: ($r.status? == "SUCCESS")}

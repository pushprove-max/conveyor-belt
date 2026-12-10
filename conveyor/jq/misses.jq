# The prompt-cache misses of a Claude step (cachemisses(), lib/claudelast.sh), read from its session's transcript (one
# JSON event a line, jq -Rn): {tool: {n, tokens}, wait: {n, tokens}, prefix: {n, tokens}}, n the requests whose cache
# read fell short of the prompt the request before had cached (its cache read and write), tokens what those requests
# wrote to the cache again. A request is an answer of the model (an assistant event with a message id and a usage; an
# answer is several events with one id, the usage of its last one counts), at the time of its first event; a subagent's
# events (isSidechain) are not the session's. The cause comes from the gap to the request before, against $ttl (the
# step's cache time, in seconds): prefix when the gap is under it (the prompt start changed); tool when it is not and a
# tool result came back in the gap (a tool call ran that long); wait when it is not and none did (a wait on a
# background run). Only the requests whose id $ids names (the step's own output) are counted; one before them, of an
# earlier step of the same session, is the request before the first of them. A request with no readable time is no
# gap. Prints nothing when no request of $ids is in the transcript.
# secs: the whole seconds of a request's time, through ts (ISOTS, lib/claudelast.sh, which cachemisses() puts before
# this program); null when it does not read.
def secs: first(ts | floor) // null;
def num: if type == "number" then . else 0 end;
[inputs | fromjson? | objects | select(.isSidechain != true)]
| reduce .[] as $x ({reqs: [], tool: false};
    ($x.message | if type == "object" then . else {} end) as $m
    | if $x.type == "assistant" and ($m.id | type) == "string" and ($m.usage | type) == "object" then
        if (.reqs | length) > 0 and .reqs[-1].id == $m.id then .reqs[-1].u = $m.usage
        else .reqs += [{id: $m.id, t: ($x.timestamp | if type == "string" then secs else null end), u: $m.usage, tool: .tool}] | .tool = false end
      elif $x.type == "user" and any($m.content | arrays | .[]; type == "object" and .type == "tool_result") then .tool = true
      else . end)
| .reqs as $r
| select(any($r[]; .id as $i | any($ids[]; . == $i)))
| [range(1; $r | length) as $k | $r[$k - 1] as $p | $r[$k] as $c
    | select(($c.id as $i | any($ids[]; . == $i)) and $p.t != null and $c.t != null
      and ($c.u.cache_read_input_tokens | num) < ($p.u.cache_read_input_tokens | num) + ($p.u.cache_creation_input_tokens | num))
    | {cause: (if $c.t - $p.t < $ttl then "prefix" elif $c.tool then "tool" else "wait" end), tokens: ($c.u.cache_creation_input_tokens | num)}]
| reduce .[] as $x ({tool: {n: 0, tokens: 0}, wait: {n: 0, tokens: 0}, prefix: {n: 0, tokens: 0}}; .[$x.cause].n += 1 | .[$x.cause].tokens += $x.tokens)

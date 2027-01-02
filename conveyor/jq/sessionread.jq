# SESSIONREAD in conveyor.sh: the fields of a session's line, from its stream-json output. Arguments: $m, $e, $s, and for a resumed call clb (by name, below).
# CPDEFS (lib/claudelast.sh) goes before it: its cpclaude is the one test of a compact_boundary event.
[inputs | fromjson? // empty | objects] as $all
  | def n: if type == "number" then . else 0 end;
    def add0: reduce .[] as $u ({input_tokens: 0, output_tokens: 0, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, h: 0};
      .input_tokens += ($u.input_tokens | n) | .output_tokens += ($u.output_tokens | n)
      | .cache_creation_input_tokens += ($u.cache_creation_input_tokens | n) | .cache_read_input_tokens += ($u.cache_read_input_tokens | n)
      | .h += ([$u.cache_creation | objects | .ephemeral_1h_input_tokens] | first // 0 | n));
    def usable: (.input_tokens | type) == "number" and (.output_tokens | type) == "number";
    def answered: map(select(.type == "assistant" and (.message.usage | type) == "object" and (.message.id | type) == "string"))
      | group_by(.message.id) | map(last.message);
    def answers: answered | map(.usage);
  ([$all[] | .type] | rindex("result")) as $lr
  | [$all[] | select(.type == "result")] as $rs
  | ($rs | last // {}) as $r
  # The answers after the last result (all of them when there is none): a turn a timeout or a stop cut off.
  | (try (if $lr == null then $all else $all[($lr + 1):] end | answered | map(select(.usage | usable))) catch []) as $tailmsg
  | (try (([$rs[] | .usage | objects | select(usable)]) as $ru
      | ($tailmsg | map(.usage)) as $tail
      | if ($ru | length) == 0 and ($tail | length) == 0 then null else $ru + $tail | add0 end) catch null) as $u
  | ([$rs[] | select((.usage | type) != "object" or (.usage | usable | not))] | length) as $bad
  # The 1-hour cache writes of each model that ran, from its answers (each answer names its model): the result says
  # each model's cache writes, not which of them last an hour, and the hour rate is twice the 5-minute one.
  | (try ($all | answered | map(select((.model | type) == "string")) | group_by(.model)
      | map({key: .[0].model, value: (map([.usage.cache_creation | objects | .ephemeral_1h_input_tokens] | first // 0 | n) | add)}) | from_entries) catch null) as $h1
  # By model: the last result's modelUsage, plus the answers after it, each under the model it names (an
  # answer naming none under the model launched): a turn cut off after a result, or a session cut off before
  # its first, is priced at the models that ran it, and none of its tokens is left out of the split.
  # A resumed call's modelUsage is its session's totals so far: the totals that session had before the call (the
  # named argument clb, {id, total}: clbase(), lib/claudelast.sh) come off each model's when the result is of the
  # session clb names, so each model has the call's own tokens, and a model whose totals did not move did not run in it.
  | def bymodel: with_entries(.value |= {input: (.inputTokens? | n),
          write: (.cacheCreationInputTokens? | n), read: (.cacheReadInputTokens? | n), output: (.outputTokens? | n)});
    ((try ($ARGS.named.clb | select(type == "object" and (.id | type) == "string" and .id == $r.session_id) | .total | objects | bymodel) catch null) // null) as $clb
  | (try ((if ($r.modelUsage | type) == "object" then $r.modelUsage | bymodel
            | if $clb == null then . else with_entries(.key as $k | ($clb[$k] // null) as $b
                | if $b == null then . else .value |= with_entries(.value = ([.value - ($b[.key] // 0), 0] | max)) end
                | select($b == null or (.value | add) > 0)) end else {} end)
      | reduce $tailmsg[] as $a (.; (if ($a.model | type) == "string" and $a.model != "" then $a.model else $m end) as $k
          | .[$k] = ((.[$k] // {input: 0, write: 0, read: 0, output: 0}) | .input += ($a.usage.input_tokens | n) | .output += ($a.usage.output_tokens | n)
            | .write += ($a.usage.cache_creation_input_tokens | n) | .read += ($a.usage.cache_read_input_tokens | n)))
      # <synthetic> is what Claude Code names on a message no model answered (the note a cut-off session ends with): no model ran, and it has no price.
      | del(.["<synthetic>"])
      | if length == 0 then null
        else with_entries(.key as $k | .value += (if $h1 != null and ($h1[$k] | type) == "number" then {write1h: $h1[$k]} else {} end)) end) catch null) as $bm
  # The cache read and write of the session's first answer that has usage (a message no model answered excluded): what the session
  # started from, as the Fix steps of one card are compared by how much of their write is the start they share. None when no answer has usage.
  | (try ([$all[] | select(.type == "assistant" and (.message.model | . != "<synthetic>") and (.message.usage | type) == "object" and (.message.usage | usable))] | .[0] | if . == null then null else .message.usage | {read: (.cache_read_input_tokens | n), write: (.cache_creation_input_tokens | n)} end) catch null) as $cf
  # The session's requests (each answer once, by message.id; a message no model answered excluded) and its cache reads
  # by the request's context (input + cache write + cache read): under 50K, 50K to 150K, over 150K. None when no answer has usage.
  | (try ($all | answered | map(select(.model != "<synthetic>" and (.usage | usable)) | .usage
      | {c: ((.input_tokens | n) + (.cache_creation_input_tokens | n) + (.cache_read_input_tokens | n)), read: (.cache_read_input_tokens | n)})
      | if length == 0 then null else {requests: length, readBands: (reduce .[] as $q ({lt50k: {n: 0, read: 0}, k50to150k: {n: 0, read: 0}, gt150k: {n: 0, read: 0}};
          (if $q.c < 50000 then "lt50k" elif $q.c <= 150000 then "k50to150k" else "gt150k" end) as $b | .[$b].n += 1 | .[$b].read += $q.read))} end) catch null) as $rq
  # The session's tool calls by name (each call once: the events of one answer can repeat it).
  | (try ([$all[] | select(.type == "assistant") | .message.content | arrays | .[] | objects | select(.type == "tool_use")]
      | (map(select(.id != null)) | unique_by(.id)) + map(select(.id == null)) | map(.name | strings) | group_by(.) | map({key: .[0], value: length}) | from_entries) catch null) as $called
  # diag: what the session's events say of its tools, its context and its CLI, as counts and names alone (never the
  # text of a prompt, a command or a tool's output), read before the transcript is removed: toolsExposed, the tools the
  # init event offered; toolsExtra, each tool beyond the core ones (core: the file, search, shell and web tools a build
  # works with) the init event offered or the session called, with its calls (0: offered, never called); compactions,
  # its compact_boundary events; toolOutMax and toolOutBytes, the largest and the total bytes of its tool results (each
  # result once); cli, the Claude Code version the init event names. A name or version of other characters is left out.
  | (try (first($all[] | select(.type == "system" and .subtype == "init")) // null) catch null) as $init
  | (try ([$all[] | select(.type == "user") | .message.content | arrays | .[] | objects | select(.type == "tool_result")]
      | (map(select(.tool_use_id != null)) | unique_by(.tool_use_id)) + map(select(.tool_use_id == null))
      | map(.content | if type == "string" then utf8bytelength
          elif type == "array" then map(if type == "object" and .type == "text" and (.text | type) == "string" then .text | utf8bytelength else tojson | utf8bytelength end) | add // 0
          else 0 end)) catch []) as $outs
  | (try ({}
      + ($init | if (.tools? | type) == "array" then {toolsExposed: (.tools | length)} else {} end)
      + ((([$init | .tools? | arrays | .[] | strings] | map({key: ., value: 0}) | from_entries) + ($called // {}))
          | with_entries(select((.key | IN("Bash", "Read", "Edit", "Write", "MultiEdit", "Glob", "Grep", "WebFetch", "WebSearch") | not) and (.key | test("^[A-Za-z0-9_.:-]{1,128}$"))))
          | if length == 0 then {} else {toolsExtra: .} end)
      + (if ($all | length) == 0 then {} else {compactions: ([$all[] | select(cpclaude)] | length)} end)
      + (if ($outs | length) == 0 then {} else {toolOutMax: ($outs | max), toolOutBytes: ($outs | add)} end)
      + (($init | .claude_code_version? | strings | select(test("^[0-9A-Za-z][0-9A-Za-z.+_-]{0,39}$")) | {cli: .}) // {})) catch {}) as $dg
  # ok: a clean end, by an allowlist: the last result says is_error false and a subtype of success or none (a stub, or
  # an older Claude Code, gives none); no answer of a model (<synthetic> is none) follows it, with usage or not; and
  # neither it nor the last answer of a model stopped at max_tokens. Any other shape (a budget or turn limit's
  # subtype, a turn cut off after the result, a reply cut off) is no clean end, however is_error reads.
  # cause: why ok is false, the first of these that failed, with the event that failed it (its number among the
  # output's events, and its message id), for session1()'s failure reason (lib/session.sh); null when ok is true.
  | def modelsaid: .type == "assistant" and (.message | type) == "object" and .message.model != "<synthetic>";
    def ev($i): "event \($i + 1)" + (($all[$i].message.id? | strings | select(test("^[A-Za-z0-9_-]{1,64}$")) | ", message \(.)") // "");
    (($r.subtype | strings | select(test("^[a-z_]{1,64}$")) | "subtype \(.)") // "a subtype other than success") as $st
  | (try (if $lr == null then {cause: "the session output holds no result event"}
      elif $r.is_error != false then {cause: ("its last result (\(ev($lr))) " + (if $r.is_error == true then "says is_error true" else "does not say is_error false" end)
        + (if $r.subtype == null or $r.subtype == "success" then "" else ", \($st)" end))}
      elif ($r.subtype == null or $r.subtype == "success") | not then {cause: "its last result (\(ev($lr))) has \($st)"}
      else (first(range($lr + 1; $all | length) as $i | select($all[$i] | modelsaid) | $i) // null) as $a
        | ([range(0; $all | length) as $i | select($all[$i] | modelsaid) | $i] | last) as $l
        | if $a != null then {cause: "a model answered after the last result (\(ev($lr))), in \(ev($a)): a turn cut off after it"}
          elif $r.stop_reason == "max_tokens" then {cause: "its last result (\(ev($lr))) stopped at max_tokens: its reply was cut off", causeKind: "max_tokens"}
          elif $l != null and $all[$l].message.stop_reason == "max_tokens" then {cause: "the last answer of a model (\(ev($l))) stopped at max_tokens: its reply was cut off", causeKind: "max_tokens"}
          else {cause: null} end end) catch {cause: "the session output could not be read as a clean end"}) as $end
  | $end.cause as $cause
  | ($end.causeKind // null) as $causeKind
  | ($cause == null) as $ok
  | {model: $m, effort: $e, sec: $s}
    + (if $u == null then {unread: (if ($all | length) == 0 then "the session output holds no event" else "the session output holds no token usage" end)}
       else {tokens: {claude: ($u.input_tokens + $u.cache_creation_input_tokens + $u.output_tokens)},
         usage: {input: $u.input_tokens, write: ($u.cache_creation_input_tokens - $u.h), write1h: $u.h, read: $u.cache_read_input_tokens, output: $u.output_tokens}}
         # A result whose usage cannot be read beside one that can: the usage kept is part of what the session used,
         # so the step is said unread (its tokens missing, priced at that part as an estimate) and keeps the part it has.
         + (if $bad > 0 then {unread: "\($bad) of \($rs | length) results hold no readable token usage, so the usage recorded is only part of it"} else {} end) end)
    + (if $cf == null then {} else {cacheFirst: $cf} end)
    + (if $dg == {} then {} else {diag: $dg} end)
    + {stats: (try ({
        turns: ([$rs[].num_turns | numbers] | if length == 0 then null else add end),
        apiSec: ([$rs[].duration_api_ms | numbers] | if length == 0 then null else max / 1000 | round end),
        tools: $called,
        refused: ([$rs[] | .permission_denials | arrays | length] | if length == 0 then null else add end),
        cacheHit: (if $u == null then null else $u.cache_read_input_tokens as $d | ($u.input_tokens + $u.cache_creation_input_tokens + $d) as $a
          | if $a > 0 then $d / $a * 1000 | round / 1000 else null end end),
        models: (if $bm == null then null else $bm | keys end), byModel: $bm} + ($rq // {})) catch null),
       ok: $ok}
    # cause and causeKind (above), which each writer of a step line takes off with ok, as the record check refuses them.
    + (if $cause == null then {} else {cause: $cause} end)
    + (if $causeKind == null then {} else {causeKind: $causeKind} end)

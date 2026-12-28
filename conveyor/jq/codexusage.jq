# SPDX-License-Identifier: Apache-2.0
# Clamp each turn before summing so excess cache counts cannot cancel another turn's input.
def codexusage:
  map((.cached_input_tokens // 0) as $read
    | (.cache_write_input_tokens // 0) as $write
    | {input: ([0, ((.input_tokens // 0) - $read - $write)] | max),
       write: $write, read: $read, output: (.output_tokens // 0)})
  | if length == 0 then null
    else {input: (map(.input) | add), write: (map(.write) | add),
          read: (map(.read) | add), output: (map(.output) | add)}
    end;
# A completed turn can report either its own usage or the whole thread. A rollout is always cumulative.
def codexround($b; $end):
  . as $turn
  | if $b == null then $turn // $end
    elif $turn == null and $end == null then null
    elif $turn != null and (any($b | keys[]; . as $key | $turn[$key] < $b[$key])
         or all($b | keys[]; . as $key | $turn[$key] + $b[$key] == $end[$key])) then $turn
    else ($turn // $end) | with_entries(.value -= $b[.key])
      | if any(.[]; . < 0) then null else . end
    end;
def codextokens: {codex: (.input + .write + .output)};
# Fresh tokens on a card line, including the separate Codex safety checks.
def cardlinetokens:
  (.tokens.claude // 0) + (.tokens.codex // 0)
  + (if .step == "blocked" and (.spent | type) == "object" then .spent else . end
     | [.stats.approvals.parts[]? | .usage | codextokens | .codex] | add // 0);
def codexhit:
  (.input + .write + .read) as $total
  | if $total > 0 then .read / $total * 1000 | round / 1000 else null end;

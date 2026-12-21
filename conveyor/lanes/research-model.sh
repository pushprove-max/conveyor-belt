#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# research-model.sh -- sourced, never run: shared model and effort validation for lanes/research.sh and
# lanes/research-ask (using OKMODELS, MODELS0, EFFORTS from lib/paths.sh and agyeffortsuffix() from lib/agy.sh).

# Print the host's configured models for <cli> (clis.json, else MODELS0) as a JSON array, prefixing opencode entries.
research_host_models() { # <cli>
  local cli=$1 clis_file clis_json='{}'
  clis_file=${CONVEYOR_STATE_DIR:-${STATE%/*}}/clis.json
  [ ! -f "$clis_file" ] || clis_json=$(jq -c '.clis | objects' "$clis_file" 2>/dev/null) || clis_json='{}'
  jq -cn --argjson h "$clis_json" --argjson d "$MODELS0" --arg cli "$cli" '
    ($h[$cli] | if type == "array" and length > 0 then . else $d[$cli] // [] end)
    | if $cli == "opencode" then map(strings | if startswith("opencode:") then . else "opencode:" + . end) else map(strings) end
  ' || printf '[]\n'
}

# Print the effective effort for <cli>/<model>; for an Antigravity model with an effort suffix, refuse a conflicting
# explicit <want_effort> (exit 2) and otherwise print empty so --effort is omitted.
research_agy_effort() { # <cli> <model> <want_effort> <effort>
  local cli=$1 model=$2 want_effort=$3 effort=$4 s
  if [ "$cli" = antigravity ] && s=$(agyeffortsuffix "$model"); then
    if [ -n "$want_effort" ] && [ "$s" != "$want_effort" ]; then
      echo "conveyor: antigravity model $model conflicts with --effort $want_effort" >&2
      return 2
    fi
    return 0
  fi
  printf '%s\n' "$effort"
}

# Validate <model> against the models in force for <cli> under <mode>:
#   create: okmodels("builder")[$cli] only
#   exec:   okmodels("builder")[$cli] + host models (clis.json or MODELS0) when <want_model> is non-empty
#   ask:    okmodels("builder")[$cli] + okmodels("reviewer")[$cli] + host models (clis.json or MODELS0)
research_check_model() { # <create|exec|ask> <models> <cli> <model> <want_model>
  local mode=$1 models=$2 cli=$3 model=$4 want_model=$5 host_models='[]' err
  if { [ "$mode" = exec ] && [ -n "$want_model" ]; } || [ "$mode" = ask ]; then
    host_models=$(research_host_models "$cli") || host_models='[]'
  fi
  err=$(jq -er --arg mode "$mode" --arg model "$model" --arg cli "$cli" --argjson host "$host_models" --argjson e "$EFFORTS" "$OKMODELS"'
    (((okmodels("builder")[$cli] | arrays) + (if $mode == "ask" then (okmodels("reviewer")[$cli] | arrays) else [] end) + $host)
      | reduce .[] as $x ([]; if index($x) then . else . + [$x] end)) as $all
    | $all | if any(.[]; . == $model)
        or ($cli == "antigravity" and ($model | agybase($e)) == $model and ($model | agyeffs($e; {antigravity: $all}) | length > 0))
      then ""
      else "\($model) is not one of the models in force (\(if length == 0 then "none" else join(", ") end))" end' <<<"$models") \
    || { echo "conveyor: could not read the $cli models in force for the research lane" >&2; return 1; }
  [ -z "$err" ] || { echo "conveyor: the research lane's model $err" >&2; return 1; }
}

# Validate <effort> against EFFORTS[$cli]; return 2 on invalid effort.
research_check_effort() { # <cli> <effort>
  jq -en --arg cli "$1" --arg e "$2" "$EFFORTS | .[\$cli] // [] | index(\$e) != null" >/dev/null 2>&1 \
    || { echo "conveyor: invalid research lane effort '${2}' for ${1}" >&2; return 2; }
}

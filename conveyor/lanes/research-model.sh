#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# research-model.sh -- sourced, never run: shared model and effort validation for lanes/research.sh and
# lanes/research-ask (using MODELCAT, MODELS0, EFFORTS from lib/paths.sh and agyeffortsuffix() from lib/agy.sh).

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

# Validate <model> shape for <cli> under <mode> (create, exec, ask). No list restricts which models a lane may run.
research_check_model() { # <create|exec|ask> <catalogue> <cli> <model> <want_model>
  local cli=$3 model=$4
  case $cli in
    opencode) [[ $model =~ ^opencode:[^/[:space:]]+/[^[:space:]]+$ ]] || { echo "conveyor: an OpenCode model is named opencode:<provider>/<model>, not $model" >&2; return 1; } ;;
    antigravity) [[ $model =~ ^[A-Za-z0-9][A-Za-z0-9._:-]*$ ]] || { echo "conveyor: \"$model\" is not a valid antigravity model" >&2; return 1; } ;;
    claude | codex) [[ $model =~ ^[A-Za-z0-9][]A-Za-z0-9._:/@[-]{0,191}$ ]] || { echo "conveyor: \"$model\" is not a well-formed model name" >&2; return 1; } ;;
    *) echo "conveyor: unknown CLI $cli" >&2; return 1 ;;
  esac
}

# Validate <effort> against EFFORTS[$cli]; return 2 on invalid effort.
research_check_effort() { # <cli> <effort>
  jq -en --arg cli "$1" --arg e "$2" "$EFFORTS | .[\$cli] // [] | index(\$e) != null" >/dev/null 2>&1 \
    || { echo "conveyor: invalid research lane effort '${2}' for ${1}" >&2; return 2; }
}

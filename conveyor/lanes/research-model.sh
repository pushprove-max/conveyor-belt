#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# research-model.sh -- sourced, never run: shared model and effort validation for lanes/research.sh and
# lanes/research-ask (using EFFORTS from lib/paths.sh and agyeffortsuffix() from lib/agy.sh).

# Print the models the host reported for <cli>, with the same prefixes as the Board.
research_host_models() { # <cli>
  local file=${CONVEYOR_STATE_DIR:-${STATE%/*}}/clis.json
  python3 -IS -c '
import json, sys
sys.path.insert(0, sys.argv[1])
from pylib.control import seats
from pylib.snapshot.hostcli import _clisread
path, cli = sys.argv[2:]
try:
    report = _clisread(path)
except (OSError, ValueError) as exc:
    sys.exit(f"conveyor: cannot read {cli} models from {path}: {exc}")
models = report.get("clis", {}).get(cli)
if not isinstance(models, list):
    sys.exit(f"conveyor: No model list for {cli} in {path}. Run conveyor.sh clis to refresh it.")
print(json.dumps(seats._norm_models(cli, models)))
' "${HERE%/lanes}" "$file" "$1"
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

# Validate <model> (and optional <effort>) against the host's model list for <cli> in clis.json.
# Accepts Antigravity folded base models (checking effort via modeleffs) and listed raw effort slugs.
research_check_listed_model() { # <cli> <model> [effort]
  local cli=$1 model=$2 effort=${3:-} host_models
  host_models=$(research_host_models "$cli") || return 1
  python3 -IS -c '
import json, sys
sys.path.insert(0, sys.argv[1])
from pylib.control import seats
cli, model, effort = sys.argv[2], sys.argv[3], sys.argv[4]
raw_list = json.loads(sys.argv[5])
efforts_map = json.loads(sys.argv[6])
if cli == "antigravity":
    by_model = seats.byagy({}, efforts_map, {"antigravity": raw_list})
    if model not in by_model:
        print(f"conveyor: Model {model} is not offered by {cli}.", file=sys.stderr)
        sys.exit(1)
    if effort and effort not in by_model[model]:
        print(f"conveyor: Effort {effort} is not supported for {model} on {cli}.", file=sys.stderr)
        sys.exit(1)
else:
    if model not in raw_list:
        print(f"conveyor: Model {model} is not offered by {cli}.", file=sys.stderr)
        sys.exit(1)
    if effort:
        allowed = list(seats.modeleffs(model, cli, efforts_map, {}) or [])
        if effort not in allowed:
            print(f"conveyor: Effort {effort} is not supported for {model} on {cli}.", file=sys.stderr)
            sys.exit(1)
' "${HERE%/lanes}" "$cli" "$model" "$effort" "$host_models" "$EFFORTS"
}

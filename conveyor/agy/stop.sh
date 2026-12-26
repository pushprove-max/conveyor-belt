#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# The Stop hook of an agy build, fix or rebase session: agyready() (lib/agy.sh) writes it into the worktree's
# .agents/hooks.json, with the worktree as its one argument. It runs the Claude session's Stop hook, ../lintstop.sh, in
# that worktree (its CLAUDE_PROJECT_DIR), agy's continuationActive (true once a Stop hook kept the session going) given
# to it as stop_hook_active. When lintstop.sh keeps the session going (exit 2), this prints
# {"decision": "continue", "reason": <its findings>}, which agy hands the session; else {}, and the session ends. An
# input that is not a JSON object, with continuationActive missing, true or false, runs no lint: {}, the reason on stderr.
# Usage: stop.sh <worktree> < <agy's Stop hook input JSON>
set -uo pipefail
here=.; [[ ${BASH_SOURCE[0]} != */* ]] || here=${BASH_SOURCE[0]%/*}
in=$(cat)
[ -n "${1:-}" ] || { echo '{}'; echo 'conveyor: the agy Stop hook was given no worktree, so no lint ran' >&2; exit 0; }
a=$(jq 'if type == "object" and (.continuationActive | . == null or type == "boolean")
  then .continuationActive // false else error end' <<<"$in" 2>/dev/null)
[[ $a == true || $a == false ]] \
  || { echo '{}'; printf 'conveyor: the agy Stop hook input is not one object with continuationActive true, false or missing, so no lint ran: %s\n' "${in:0:200}" >&2; exit 0; }
e=$(mktemp) || { echo '{}'; exit 0; }
trap 'rm -f "$e"' EXIT
# Only the final step can be this turn's reply. Earlier turns can already have Done-when lines.
payload=$(jq -cn --argjson a "$a" '{stop_hook_active: $a}')
if [[ $a == false && ${CONVEYOR_DW_ACTIVE:-[]} != '[]' && ! -f "$1/.conveyor/decision.json" ]]; then
  path=$(jq -r '.transcriptPath | strings' <<<"$in")
  if [[ -f $path ]] && reply=$(tail -n 1 < "$path" | jq -ce '
    select(.type == "PLANNER_RESPONSE" and (.tool_calls | length) == 0 and (.truncated_fields | length) == 0)
    | {stop_hook_active:false, last_assistant_message:(.content | strings)}'); then
    payload=$reply
  else
    printf 'conveyor: could not check Done-when lines. No complete final reply at transcriptPath %s\n' "${path:-<missing>}" >&2
  fi
fi
printf '%s\n' "$payload" |
  CLAUDE_PROJECT_DIR=$1 bash "$here/../lintstop.sh" 2> "$e"; rc=$?
if [ "$rc" = 2 ]; then jq -cn --rawfile r "$e" '{decision: "continue", reason: $r}'
else cat "$e" >&2; echo '{}'; fi

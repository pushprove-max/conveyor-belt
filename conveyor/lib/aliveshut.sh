# SPDX-License-Identifier: Apache-2.0
# health()'s JSON in <file> (lib/views.sh), printed with each stuck and longWait entry's alive given shut: true when `conveyor.sh shut
# <card>` ends that card (stuckcard() and shutends(), lib/stuck.sh, as shutopen() asks them), false when shut leaves it
# (its land step with no cap wait, its filing of follow-ups, records it cannot read). Bug (issue 2585): health, the
# Foreman's watcher and retry named shut for a card that shut leaves open. Only a card with alive is asked of: with none,
# the file is printed as it is. Sourced by lib/views.sh.
aliveshut() { # <file>
  local c s k=''
  grep -qF '"alive":{' "$1" || { cat "$1"; return; }
  for c in $(jq -r '[.stuck[]?, .longWait[]? | objects | select(.alive | type == "object") | .card | strings] | unique | .[]' "$1"); do
    read -r _ s _ < <(stuckcard "$c" any) && shutends "$c" "$s" >/dev/null 2>&1 && k+=$c$'\n'
  done
  jq -c --arg k "$k" '($k | split("\n") | map(select(. != ""))) as $k
    | reduce ("stuck", "longWait") as $l (.; if (.[$l] | type) == "array" then .[$l] |= map(if (.alive | type) == "object" then .alive.shut = (.card | IN($k[])) else . end) else . end)' "$1"
}

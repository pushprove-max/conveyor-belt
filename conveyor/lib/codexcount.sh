# SPDX-License-Identifier: Apache-2.0
. "${BASH_SOURCE[0]%/*}/codexchecks.sh" || return 1
CODEXUSAGE=$(<"$CODE/jq/codexusage.jq") || return 1
CODEXREAD=$CPDEFS$CODEXUSAGE$(<"$CODE/jq/codexread.jq")$CXCHECKS
REVIEWREAD=$CODEXUSAGE$(<"$CODE/jq/reviewread.jq")$CXCHECKS || return 1

# Freeze the thread's counts before launch. A stalled try may be newer than the last saved step.
cxbase() { # <output> <id> <rollout or empty> <thread record> [last try]
  local total saved
  rm -f "$1.cxbase" || return 1
  [ -n "$2" ] || return 0
  if [ -n "$3" ]; then total=$(cxtotal "$3"); fi
  if [ -s "$4" ]; then saved=$(jq -c --arg id "$2" 'select(.id == $id) | .cxTotal | objects' "$4") || return 1; fi
  jq -cn --arg id "$2" --arg file "$3" --argjson now "${total:-null}" --argjson saved "${saved:-null}" --argjson prev "${5:-null}" '
    [$now, $saved, ($prev | select(.id == $id) | .total) | objects]
    | {id: $id, file: $file, total: max_by(.input_tokens + .output_tokens)}' > "$1.cxbase"
}
cxbaseof() { if [ -s "$1.cxbase" ]; then cat "$1.cxbase"; else echo null; fi; }
cxwatchbase() { # <output file>, once thread.started identifies the resumed thread
  jq -cn --arg id "$(cxthread "$1")" "$CODEXUSAGE"'[inputs | select(.id == $id) | .total | objects] | codexusage' "$1.cxbase"
}
# Report each try before retries are folded into one step.
cxfault() { # <fields> <card or plan> <issue>
  [[ $1 == *'"countingFault"'* ]] || return 0
  local fault
  fault=$(jq -r .countingFault <<<"$1")
  declare -F healsadd >/dev/null || . "$HERE/lib/followups.sh" || return 1
  healsadd "$2" "$3" "" "The round counts more input than the model can hold." "$fault" review >/dev/null \
    || echo "conveyor: could not add to self-heals: $fault" >&2
}

# Keep the thread record for claudelast and the next try. Only the round belongs on a card line.
cxfields() { # <card> <issue>, updates the caller's f and cxThread
  cxfault "$f" "$1" "$2"
  cxThread=$(jq -c '.cxThread' <<<"$f") || return 1
  f=$(jq -c 'del(.cxThread, .countingFault)' <<<"$f")
}

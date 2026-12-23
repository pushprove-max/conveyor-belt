#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Write live agent activity state to conveyor-term tmux session options.
# Usage:
#   term-state.sh set <idle|working|waiting|clear> [detail]
#   term-state.sh claude <event>   (reads Claude hook JSON on stdin)
set -uo pipefail

guard_socket() {
  local mid
  [ -n "${TMUX:-}" ] && [ -n "${TMUX_PANE:-}" ] || return 1
  sock=${TMUX%%,*}
  [ -n "$sock" ] && [[ $sock == /* ]] &&
    [[ $sock != */.. && $sock != */../* && $sock != *$'\n'* && $sock != *$'\r'* ]] || return 1
  if [ "${CONVEYOR_TERM:-}" != 1 ]; then
    case $sock in
      */conveyor-term/tmux.sock) ;;
      /tmp/ct-*/tmux.sock)
        mid=${sock#/tmp/ct-}
        mid=${mid%/tmux.sock}
        [ -n "$mid" ] && [[ $mid != */* ]] || return 1 ;;
      *)
        [ -n "${CONVEYOR_TERM_SOCKET:-}" ] && [ "$sock" = "$CONVEYOR_TERM_SOCKET" ] || return 1 ;;
    esac
  fi
  [ ! -L "$sock" ] && [ -S "$sock" ] && [ -O "$sock" ]
}

resolve_tmux() {
  local here=${BASH_SOURCE[0]%/*}
  [ "$here" != "${BASH_SOURCE[0]}" ] || here=.
  # shellcheck source=../.claude/scripts/dashboard_term_service.sh
  . "$here/../.claude/scripts/dashboard_term_service.sh" >/dev/null 2>&1 || return 1
  term_tmux_bin 2>/dev/null
}

sanitize_detail() {
  local s=${1:-} LC_ALL=C
  [ -n "$s" ] || return 0
  if [[ $s =~ ^[A-Za-z0-9._:/-]{1,40}$ ]]; then
    printf '%s' "$s"
    return 0
  fi
  # Strip C0/DEL/C1 controls, bidi controls (U+061C, U+200E-200F, U+202A-202E, U+2066-2069),
  # and zero-width/invisible format chars (U+00AD, U+034F, U+180E, U+200B-200D, U+2060-2064, U+FEFF).
  jq -rn --arg s "$s" '
    $s | [explode[] |
      select((. >= 0 and . <= 8) or (. >= 14 and . <= 31) or
        (. >= 127 and . <= 132) or (. >= 134 and . <= 159) or
        . == 173 or . == 847 or . == 1564 or . == 6158 or
        (. >= 8203 and . <= 8207) or (. >= 8234 and . <= 8238) or
        (. >= 8288 and . <= 8292) or (. >= 8294 and . <= 8297) or
        . == 65279 | not) |
      if (. >= 9 and . <= 13) or . == 133 or . == 160 or
         . == 8232 or . == 8233 or . == 12288 then 32 else . end
    ] | implode | gsub(" +"; " ") | sub("^ "; "") | sub(" $"; "") | .[0:40] | sub(" $"; "")
  ' 2>/dev/null
}

write_state() {
  local state=$1 detail=$2 tmux_bin now
  tmux_bin=$(resolve_tmux) || return 0
  now=${EPOCHSECONDS:-$(date +%s 2>/dev/null)}
  [ -n "$now" ] || return 0
  env -u TMUX "$tmux_bin" -N -S "$sock" \
    set-option -t "$TMUX_PANE" @conveyor_agent_state "$state" \; \
    set-option -t "$TMUX_PANE" @conveyor_agent_detail "$detail" \; \
    set-option -t "$TMUX_PANE" @conveyor_agent_at "$now" \
    >/dev/null 2>&1 || true
}

write_clear() {
  local tmux_bin
  tmux_bin=$(resolve_tmux) || return 0
  env -u TMUX "$tmux_bin" -N -S "$sock" \
    set-option -u -t "$TMUX_PANE" @conveyor_agent_state \; \
    set-option -u -t "$TMUX_PANE" @conveyor_agent_detail \; \
    set-option -u -t "$TMUX_PANE" @conveyor_agent_at \
    >/dev/null 2>&1 || true
}

claude_mode() {
  local event=$1 input parsed state detail=''
  input=$(cat 2>/dev/null) || return 0
  [ -n "$input" ] || return 0
  parsed=$(jq -r --arg event "$event" '
    def non_empty: if . == null or . == false or . == "" then false else (tostring | length > 0) end;
    if type != "object" then empty
    elif (.agent_id | non_empty) or (.parent_session_id | non_empty) then empty
    elif $event == "SessionStart" or $event == "Stop" then "idle\t"
    elif $event == "UserPromptSubmit" or $event == "PostToolUse" or $event == "PostToolUseFailure" then "working\t"
    elif $event == "PreToolUse" then
      if (.tool_name // "") == "AskUserQuestion" then "waiting\tquestion" else "working\t" end
    elif $event == "PermissionRequest" then "waiting\tpermission"
    elif $event == "Notification" then
      (.notification_type // "") as $nt |
      if $nt == "permission_prompt" then "waiting\tpermission"
      elif $nt == "elicitation_dialog" then "waiting\tquestion"
      elif $nt == "idle_prompt" then "idle\t"
      else empty end
    else empty end
  ' <<<"$input" 2>/dev/null) || return 0
  [ -n "$parsed" ] || return 0
  IFS=$'\t' read -r state detail <<<"$parsed"
  write_state "$state" "${detail:-}"
}

sock=''
guard_socket || exit 0
case ${1:-} in
  set)
    case ${2:-} in
      clear) write_clear ;;
      idle | working | waiting)
        detail=$(sanitize_detail "${3:-}") || detail=''
        write_state "$2" "$detail"
        ;;
    esac
    ;;
  claude)
    claude_mode "${2:-}"
    ;;
esac
exit 0

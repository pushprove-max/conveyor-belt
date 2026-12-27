#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Write live agent activity state to conveyor-term tmux session options.
# Usage:
#   term-state.sh set [--session <id>] [--start] <idle|working|waiting|clear> [detail]
#   term-state.sh claude <event>   (reads Claude hook JSON on stdin)
set -uo pipefail

guard_socket() {
  local mid
  [ -n "${TMUX:-}" ] && [ -n "${TMUX_PANE:-}" ] || return 1
  sock=${TMUX%%,*}
  [ -n "$sock" ] && [[ $sock == /* ]] &&
    [[ $sock != */.. && $sock != */../* && $sock != *$'\n'* && $sock != *$'\r'* ]] || return 1
  case $sock in
    */conveyor-term/tmux.sock) ;;
    /tmp/ct-*/tmux.sock)
      mid=${sock#/tmp/ct-}
      mid=${mid%/tmux.sock}
      [ -n "$mid" ] && [[ $mid != */* ]] || return 1 ;;
    *)
      [ -n "${CONVEYOR_TERM_SOCKET:-}" ] && [ "$sock" = "$CONVEYOR_TERM_SOCKET" ] || return 1 ;;
  esac
  [ ! -L "$sock" ] && [ -S "$sock" ] && [ -O "$sock" ]
}

resolve_tmux() {
  local here=${BASH_SOURCE[0]%/*}
  [ "$here" != "${BASH_SOURCE[0]}" ] || here=.
  # shellcheck source=../.claude/scripts/dashboard_term_service.sh
  . "$here/../.claude/scripts/dashboard_term_service.sh" >/dev/null 2>&1 || return 1
  term_tmux_bin 2>/dev/null
}

read_owner() {
  env -u TMUX "$1" -N -S "$sock" \
    show-option -t "$TMUX_PANE" -qv @conveyor_agent_session 2>/dev/null
}

# Reject headless -p/--print runs of Claude Code and Antigravity and `opencode run` (Codex checks itself in codex-hook.sh).
cli_interactive_session() {
  local p=${CONVEYOR_FOREMAN_SESSION_PID:-$PPID} ppid _ cli args i hops=0
  local -a words
  while [[ ${p:-1} =~ ^[1-9][0-9]*$ ]] && [ "$p" -gt 1 ] && [ "$hops" -lt 8 ]; do
    read -r ppid _ cli args < <(ps -ww -o ppid= -o tty= -o args= -p "$p" 2>/dev/null) || return 0
    case ${cli##*/} in
      bash | sh | dash | zsh | -bash | -sh | -zsh)
        [ -z "${CONVEYOR_FOREMAN_SESSION_PID:-}" ] || break
        [[ ${ppid:-} =~ ^[1-9][0-9]*$ ]] && [ "$ppid" != "$p" ] || break
        p=$ppid
        hops=$((hops + 1))
        continue
        ;;
      claude | claude-* | agy | agy-*)
        read -ra words <<<"$args"
        for ((i=0; i<${#words[@]}; i++)); do
          case ${words[i]} in
            -p | --print) return 1 ;;
            -- | -) break ;;
            --model | --fallback-model | --permission-mode | --allowedTools | --allowed-tools | \
            --disallowedTools | --disallowed-tools | --tools | --append-system-prompt | \
            --append-system-prompt-file | --system-prompt | --system-prompt-file | --mcp-config | \
            --output-format | --input-format | --max-turns | --max-budget-usd | --json-schema | \
            --session-id | --resume | -r | --add-dir | --plugin-dir | --settings | --setting-sources | \
            --agent | --agents | --debug-file | --effort | --betas | --print-timeout) ((++i)) ;;
            -*) ;;
            *) break ;;
          esac
        done
        ;;
      opencode | opencode-*)
        read -ra words <<<"$args"
        for ((i=0; i<${#words[@]}; i++)); do
          case ${words[i]} in
            # A shared service can inherit a pane from an unrelated interactive client.
            run | service) return 1 ;;
            -- | -) break ;;
            --server | --session | -s | --prompt | -p | --log-level | --completions) ((++i)) ;;
            -*) ;;
            *) break ;;
          esac
        done
        ;;
    esac
    break
  done
  return 0
}

write_state() {
  local state=$1 detail=${2:-} sid=${3:-} is_start=${4:-0} check_owner=${5:-0}
  local tmux_bin now owner='' write_owner=0
  case $detail in
    permission | question | auth) ;;
    *) detail='' ;;
  esac
  tmux_bin=$(resolve_tmux) || return 0
  if [ "$check_owner" = 1 ]; then
    if [ "$is_start" = 1 ] && [ -n "$sid" ]; then
      write_owner=1
    else
      owner=$(read_owner "$tmux_bin") || return 0
      if [ -n "$owner" ] && [ "$owner" != "$sid" ]; then
        return 0
      fi
      [ -z "$owner" ] && [ -n "$sid" ] && write_owner=1
    fi
  fi
  now=${EPOCHSECONDS:-$(date +%s 2>/dev/null)}
  [ -n "$now" ] || return 0
  if [ "$write_owner" = 1 ]; then
    env -u TMUX "$tmux_bin" -N -S "$sock" \
      set-option -t "$TMUX_PANE" @conveyor_agent_state "$state" \; \
      set-option -t "$TMUX_PANE" @conveyor_agent_detail "$detail" \; \
      set-option -t "$TMUX_PANE" @conveyor_agent_at "$now" \; \
      set-option -t "$TMUX_PANE" @conveyor_agent_session "$sid" \
      >/dev/null 2>&1 || true
  else
    env -u TMUX "$tmux_bin" -N -S "$sock" \
      set-option -t "$TMUX_PANE" @conveyor_agent_state "$state" \; \
      set-option -t "$TMUX_PANE" @conveyor_agent_detail "$detail" \; \
      set-option -t "$TMUX_PANE" @conveyor_agent_at "$now" \
      >/dev/null 2>&1 || true
  fi
}

write_clear() {
  local sid=${1:-} tmux_bin owner=''
  tmux_bin=$(resolve_tmux) || return 0
  if [ -n "$sid" ]; then
    owner=$(read_owner "$tmux_bin") || return 0
    if [ -n "$owner" ] && [ "$owner" != "$sid" ]; then
      return 0
    fi
  fi
  env -u TMUX "$tmux_bin" -N -S "$sock" \
    set-option -u -t "$TMUX_PANE" @conveyor_agent_state \; \
    set-option -u -t "$TMUX_PANE" @conveyor_agent_detail \; \
    set-option -u -t "$TMUX_PANE" @conveyor_agent_at \; \
    set-option -u -t "$TMUX_PANE" @conveyor_agent_session \
    >/dev/null 2>&1 || true
}

claude_mode() {
  local event=$1 input parsed state='' detail='' sid='' is_start=0
  input=$(cat 2>/dev/null) || return 0
  [ -n "$input" ] || return 0
  cli_interactive_session || return 0
  parsed=$(jq -r --arg event "$event" '
    def non_empty: if . == null or . == false or . == "" then false else (tostring | length > 0) end;
    def valid_sid:
      if . == null or . == "" then ""
      elif type == "string" and (test("[\t\r\n]") | not) then .
      else error("bad session_id") end;
    if type != "object" then empty
    elif (.agent_id | non_empty) or (.parent_session_id | non_empty) or ((.source // "") == "subagent") then empty
    else
      (if $event == "SessionStart" or $event == "Stop" then ["idle", ""]
       elif $event == "UserPromptSubmit" or $event == "PostToolUse" or $event == "PostToolUseFailure" then ["working", ""]
       elif $event == "PreToolUse" then
         if (.tool_name // "") == "AskUserQuestion" then ["waiting", "question"] else ["working", ""] end
       elif $event == "PermissionRequest" then ["waiting", "permission"]
       elif $event == "Notification" then
         (.notification_type // "") as $nt |
         if $nt == "permission_prompt" then ["waiting", "permission"]
         elif $nt == "elicitation_dialog" then ["waiting", "question"]
         elif $nt == "idle_prompt" then ["idle", ""]
         else empty end
       else empty end) as [$s, $d] |
      "\($s)\n\($d)\n\(.session_id | valid_sid)"
    end
  ' <<<"$input" 2>/dev/null) || return 0
  [ -n "$parsed" ] || return 0
  { IFS= read -r state; IFS= read -r detail; IFS= read -r sid; } <<<"$parsed"
  [ -n "$state" ] || return 0
  [ "$event" != SessionStart ] || is_start=1
  write_state "$state" "${detail:-}" "$sid" "$is_start" 1
}

sock=''
guard_socket || exit 0
sid=''
is_start=0
check_owner=0
case ${1:-} in
  set)
    shift
    while [ $# -gt 0 ]; do
      case $1 in
        --session)
          [ $# -ge 2 ] || exit 0
          sid=$2
          check_owner=1
          shift 2
          ;;
        --start)
          is_start=1
          shift
          ;;
        *) break ;;
      esac
    done
    [[ $sid != *$'\n'* && $sid != *$'\r'* && $sid != *$'\t'* ]] || exit 0
    [ "$check_owner" = 1 ] && [ -z "$sid" ] && exit 0
    if [ "$check_owner" = 1 ]; then
      cli_interactive_session || exit 0
    fi
    case ${1:-} in
      clear) write_clear "$sid" ;;
      idle | working | waiting) write_state "$1" "${2:-}" "$sid" "$is_start" "$check_owner" ;;
    esac
    ;;
  claude)
    claude_mode "${2:-}"
    ;;
esac
exit 0

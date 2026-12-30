#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Write live agent activity state to conveyor-term tmux session options.
# Usage:
#   term-state.sh set [--session <id>] [--start] [--stop] [--note <text>] <idle|working|done|waiting|clear> [detail]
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

read_opt() {
  env -u TMUX "$1" -N -S "$sock" \
    show-option -p -t "$TMUX_PANE" -qv "$2" 2>/dev/null
}

read_owner() {
  read_opt "$1" @conveyor_agent_session
}

sanitize_note_jq='
  def clean_note:
    if type != "string" then ""
    else
      gsub("\u001b\\][^\u0007\u001b]*(\u0007|\u001b\\\\)"; "") |
      gsub("\u001b\\[[0-?]*[ -/]*[@-~]"; "") |
      gsub("[\t\r\n]+"; " ") |
      gsub("[\u0000-\u001f\u007f-\u009f\u061c\u200b-\u200f\u202a-\u202e\u2060-\u206f\ufeff]"; "") |
      gsub("  +"; " ") |
      sub("^ +"; "") | sub(" +$"; "") |
      if utf8bytelength <= 80 then .
      else
        reduce (explode[]) as $cp ({s:"", b:0, stop:false};
          if .stop then .
          else
            ([$cp] | implode) as $c | ($c | utf8bytelength) as $cb |
            if .b + $cb <= 80 then {s:(.s + $c), b:(.b + $cb), stop:false}
            else {s:.s, b:.b, stop:true} end
          end) | .s | sub(" +$"; "")
      end
    end;
'

sanitize_note() {
  local raw=${1:-}
  [ -n "$raw" ] || return 0
  jq -r "${sanitize_note_jq} clean_note" <<<"$(jq -Rn --arg v "$raw" '$v')" 2>/dev/null || true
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

tmux_escape_semi() {
  local v=$1
  # tmux treats a trailing unescaped ';' in an argv token as a command separator.
  case $v in
    *';') printf '%s\\;' "${v%';'}" ;;
    *) printf '%s' "$v" ;;
  esac
}

valid_transcript_path() {
  local p=$1
  [ -n "$p" ] && [[ $p == /* ]] &&
    [[ $p != */.. && $p != */../* && $p != *$'\n'* && $p != *$'\r'* && $p != *$'\t'* ]]
}

write_state() {
  local state=$1 detail=${2:-} sid=${3:-} is_start=${4:-0} check_owner=${5:-0} note=${6:-} from_stop=${7:-0} transcript=${8:-}
  local tmux_bin now owner='' cur_state='' write_owner=0 done_at=''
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
  if [ "$from_stop" = 1 ]; then
    cur_state=$(read_opt "$tmux_bin" @conveyor_agent_state) || cur_state=''
    if [ "$cur_state" = working ]; then
      state=done
    else
      state=idle
    fi
  fi
  now=${EPOCHSECONDS:-$(date +%s 2>/dev/null)}
  [ -n "$now" ] || return 0
  [ "$state" != done ] || done_at=$now
  if [ -n "$note" ]; then
    note=$(sanitize_note "$note")
    note=$(tmux_escape_semi "$note")
  fi
  if [ -n "$transcript" ]; then
    if valid_transcript_path "$transcript"; then
      transcript=$(tmux_escape_semi "$transcript")
    else
      transcript=''
    fi
  fi
  local -a cmd=(
    set-option -p -t "$TMUX_PANE" @conveyor_agent_state "$state" \;
    set-option -p -t "$TMUX_PANE" @conveyor_agent_detail "$detail" \;
    set-option -p -t "$TMUX_PANE" @conveyor_agent_at "$now" \;
    set-option -p -t "$TMUX_PANE" @conveyor_agent_done_at "$done_at" \;
    set-option -p -t "$TMUX_PANE" @conveyor_agent_note "$note"
  )
  if [ "$write_owner" = 1 ]; then
    cmd+=( \; set-option -p -t "$TMUX_PANE" @conveyor_agent_session "$sid" )
  fi
  if [ -n "$transcript" ]; then
    cmd+=( \; set-option -p -t "$TMUX_PANE" @conveyor_agent_transcript "$transcript" )
  elif [ "$write_owner" = 1 ]; then
    cmd+=( \; set-option -p -u -t "$TMUX_PANE" @conveyor_agent_transcript )
  fi
  env -u TMUX "$tmux_bin" -N -S "$sock" "${cmd[@]}" >/dev/null 2>&1 || true
}

write_bind() {
  local sid=$1 cli=$2 fdir=$3 tmux_bin
  case $cli in
    claude | codex | opencode | antigravity) ;;
    *) return 0 ;;
  esac
  valid_transcript_path "$fdir" || return 0
  tmux_bin=$(resolve_tmux) || return 0
  fdir=$(tmux_escape_semi "$fdir")
  env -u TMUX "$tmux_bin" -N -S "$sock" \
    set-option -p -t "$TMUX_PANE" @conveyor_foreman_dir "$fdir" \; \
    set-option -p -t "$TMUX_PANE" @conveyor_foreman_cli "$cli" \; \
    set-option -p -t "$TMUX_PANE" @conveyor_foreman_session "$sid" \; \
    set-option -p -t "$TMUX_PANE" @conveyor_agent_session "$sid" \; \
    set-option -p -u -t "$TMUX_PANE" @conveyor_agent_transcript \
    >/dev/null 2>&1 || true
}

write_unbind() {
  local sid=$1 tmux_bin owner='' agent_owner=''
  local -a cmd
  tmux_bin=$(resolve_tmux) || return 0
  owner=$(read_opt "$tmux_bin" @conveyor_foreman_session) || return 0
  if [ -n "$sid" ] && [ -n "$owner" ] && [ "$owner" != "$sid" ]; then
    return 0
  fi
  cmd=(
    set-option -p -u -t "$TMUX_PANE" @conveyor_foreman_dir \;
    set-option -p -u -t "$TMUX_PANE" @conveyor_foreman_cli \;
    set-option -p -u -t "$TMUX_PANE" @conveyor_foreman_session
  )
  agent_owner=$(read_opt "$tmux_bin" @conveyor_agent_session) || agent_owner=''
  if [ -z "$agent_owner" ] || { [ -n "$owner" ] && [ "$agent_owner" = "$owner" ]; } || { [ -n "$sid" ] && [ "$agent_owner" = "$sid" ]; }; then
    cmd+=( \; set-option -p -u -t "$TMUX_PANE" @conveyor_agent_session )
  fi
  env -u TMUX "$tmux_bin" -N -S "$sock" "${cmd[@]}" >/dev/null 2>&1 || true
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
    set-option -p -u -t "$TMUX_PANE" @conveyor_agent_state \; \
    set-option -p -u -t "$TMUX_PANE" @conveyor_agent_detail \; \
    set-option -p -u -t "$TMUX_PANE" @conveyor_agent_at \; \
    set-option -p -u -t "$TMUX_PANE" @conveyor_agent_session \; \
    set-option -p -u -t "$TMUX_PANE" @conveyor_agent_done_at \; \
    set-option -p -u -t "$TMUX_PANE" @conveyor_agent_note \; \
    set-option -p -u -t "$TMUX_PANE" @conveyor_agent_transcript \
    >/dev/null 2>&1 || true
}

claude_mode() {
  local event=$1 input parsed state='' detail='' sid='' transcript='' note='' is_start=0 from_stop=0
  input=$(cat 2>/dev/null) || return 0
  [ -n "$input" ] || return 0
  cli_interactive_session || return 0
  parsed=$(jq -r --arg event "$event" "${sanitize_note_jq}"'
    def non_empty: if . == null or . == false or . == "" then false else (tostring | length > 0) end;
    def valid_sid:
      if . == null or . == "" then ""
      elif type == "string" and (test("[\t\r\n]") | not) then .
      else error("bad session_id") end;
    def valid_transcript:
      if type == "string" and startswith("/") and (test("[\t\r\n]") | not) then .
      else "" end;
    def basename: if type == "string" and length > 0 then (split("/") | last) else "" end;
    def tool_note:
      (.tool_name // "" | strings) as $t |
      (if (.tool_input | type) == "object" then .tool_input else {} end) as $ti |
      if $t == "AskUserQuestion" then
        ((($ti.questions | arrays | first | objects | .header) // $ti.question // "") | strings) as $q |
        if $q != "" then "Ask: \($q)" else "AskUserQuestion" end
      elif $t == "Bash" then
        (($ti.command // "") | strings) as $c |
        if $c != "" then "Bash: \($c)" else "Bash" end
      elif ($t == "Edit" or $t == "Write" or $t == "MultiEdit" or $t == "Read" or $t == "NotebookEdit") then
        (($ti.file_path // $ti.notebook_path // $ti.path // "") | basename) as $f |
        if $f != "" then "\($t): \($f)" else $t end
      elif $t != "" then $t
      else "" end;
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
      (if $event == "PreToolUse" or $event == "PostToolUse" or $event == "PostToolUseFailure" or $event == "PermissionRequest" then tool_note
       elif $event == "Notification" and ((.notification_type // "") | IN("permission_prompt", "elicitation_dialog")) then ((.message // "") | strings)
       elif $event == "Stop" then ((.last_assistant_message // "") | strings)
       else "" end | clean_note) as $n |
      "\($s)\n\($d)\n\(.session_id | valid_sid)\n\(.transcript_path | valid_transcript)\n\($n)"
    end
  ' <<<"$input" 2>/dev/null) || return 0
  [ -n "$parsed" ] || return 0
  { IFS= read -r state; IFS= read -r detail; IFS= read -r sid; IFS= read -r transcript; IFS= read -r note || true; } <<<"$parsed"
  [ -n "$state" ] || return 0
  [ "$event" != SessionStart ] || is_start=1
  [ "$event" != Stop ] || from_stop=1
  write_state "$state" "${detail:-}" "$sid" "$is_start" 1 "$note" "$from_stop" "$transcript"
}

sock=''
guard_socket || exit 0
sid=''
note=''
transcript=''
foreman_cli=''
foreman_dir=''
is_start=0
from_stop=0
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
        --stop)
          from_stop=1
          shift
          ;;
        --note)
          [ $# -ge 2 ] || exit 0
          note=$2
          shift 2
          ;;
        --transcript)
          [ $# -ge 2 ] || exit 0
          transcript=$2
          shift 2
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
      idle | working | done | waiting) write_state "$1" "${2:-}" "$sid" "$is_start" "$check_owner" "$note" "$from_stop" "$transcript" ;;
    esac
    ;;
  bind)
    shift
    while [ $# -gt 0 ]; do
      case $1 in
        --session)
          [ $# -ge 2 ] || exit 0
          sid=$2
          shift 2
          ;;
        --cli)
          [ $# -ge 2 ] || exit 0
          foreman_cli=$2
          shift 2
          ;;
        --foreman-dir)
          [ $# -ge 2 ] || exit 0
          foreman_dir=$2
          shift 2
          ;;
        *) break ;;
      esac
    done
    [ -n "$sid" ] && [[ $sid != *$'\n'* && $sid != *$'\r'* && $sid != *$'\t'* ]] || exit 0
    write_bind "$sid" "$foreman_cli" "$foreman_dir"
    ;;
  unbind)
    shift
    while [ $# -gt 0 ]; do
      case $1 in
        --session)
          [ $# -ge 2 ] || exit 0
          sid=$2
          shift 2
          ;;
        *) break ;;
      esac
    done
    [ -n "$sid" ] && [[ $sid != *$'\n'* && $sid != *$'\r'* && $sid != *$'\t'* ]] || exit 0
    write_unbind "$sid"
    ;;
  claude)
    claude_mode "${2:-}"
    ;;
esac
exit 0

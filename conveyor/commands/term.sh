# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh term <list|read|send|wait>`: list, inspect, message, and wait on managed conveyor-term sessions.
# Routes every tmux call through .claude/scripts/dashboard_term_service.sh (0700 owner and non-symlink socket checks,
# -N no auto-spawn, env -u TMUX) and delegates list/wait state reading to .claude/scripts/dashboard_term_state.py so
# CLI state and multi-pane waiting aggregation match GET /api/terms?state=1. Sourced by conveyor.sh.

TERMCMD_DEFAULT_LINES=200
TERMCMD_MAX_LINES=10000
TERMCMD_DEFAULT_TIMEOUT=300
TERMCMD_MAX_TIMEOUT=86400

termcmd_usage() {
  cat >&2 <<'EOF'
usage: conveyor.sh term list [--json]
       conveyor.sh term read <id> [--lines <N>] [--pane <pane-id>]
       conveyor.sh term send <id> --text <string> [--enter] [--interrupt] [--pane <pane-id>]
       conveyor.sh term wait <id> --for <idle|waiting|done|exit> [--timeout <seconds>]
EOF
}

termcmd_valid_id() {
  [[ $1 =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]]
}

termcmd_valid_pane() {
  [[ $1 =~ ^%[0-9]+$ ]]
}

termcmd_valid_int() { # <val> <min> <max>
  local v=$1 lo=$2 hi=$3
  [[ $v =~ ^[1-9][0-9]*$ ]] || return 1
  [ "${#v}" -le 9 ] || return 1
  [ "$((v))" -ge "$lo" ] && [ "$((v))" -le "$hi" ]
}

termcmd_require_target() { # <svc> <id> <pane-or-empty> <out-var>
  local svc=$1 id=$2 pane=$3 out_var=$4 panes
  bash "$svc" tmux has-session -t "=$id" || return $?
  if [ -n "$pane" ]; then
    panes=$(bash "$svc" tmux list-panes -s -t "=$id" -F '#{pane_id}') || return $?
    if ! grep -qxF -- "$pane" <<<"$panes"; then
      echo "conveyor term: pane $pane does not belong to session $id" >&2
      return 1
    fi
    printf -v "$out_var" '%s' "$pane"
  else
    printf -v "$out_var" '%s' "=$id:"
  fi
}

termcmd_list() { # <svc> <state_py> [args...]
  local svc=$1 state_py=$2 want_json=0
  shift 2
  while [ $# -gt 0 ]; do
    case $1 in
      --json)
        [ "$want_json" = 0 ] || { termcmd_usage; return 2; }
        want_json=1
        shift ;;
      *)
        termcmd_usage; return 2 ;;
    esac
  done
  if [ "$want_json" = 1 ]; then
    python3 "$state_py" "$svc" list --json
  else
    python3 "$state_py" "$svc" list
  fi
}

termcmd_read() { # <svc> [args...]
  local svc=$1 id='' pane='' lines=$TERMCMD_DEFAULT_LINES has_lines=0 has_pane=0 target='' out=''
  shift
  if [ $# -lt 1 ] || ! termcmd_valid_id "$1"; then
    echo "conveyor term: invalid or missing session id: ${1:-<empty>}" >&2
    termcmd_usage
    return 2
  fi
  id=$1
  shift
  while [ $# -gt 0 ]; do
    case $1 in
      --lines)
        [ "$has_lines" = 0 ] && [ $# -ge 2 ] || { termcmd_usage; return 2; }
        if ! termcmd_valid_int "$2" 1 "$TERMCMD_MAX_LINES"; then
          echo "conveyor term: --lines must be an integer from 1 to $TERMCMD_MAX_LINES: $2" >&2
          return 2
        fi
        has_lines=1
        lines=$2
        shift 2 ;;
      --pane)
        [ "$has_pane" = 0 ] && [ $# -ge 2 ] || { termcmd_usage; return 2; }
        if ! termcmd_valid_pane "$2"; then
          echo "conveyor term: invalid pane id (expected %<digits>): $2" >&2
          return 2
        fi
        has_pane=1
        pane=$2
        shift 2 ;;
      *)
        termcmd_usage; return 2 ;;
    esac
  done
  termcmd_require_target "$svc" "$id" "$pane" target || return $?
  out=$(bash "$svc" tmux capture-pane -p -J -S "-$lines" -t "$target") || return $?
  if [ -n "$out" ]; then
    printf '%s\n' "$out" | tail -n "$lines"
  fi
}

termcmd_send() { # <svc> [args...]
  local svc=$1 id='' pane='' text='' has_text=0 has_enter=0 has_interrupt=0 has_pane=0 target='' dead=''
  shift
  if [ $# -lt 1 ] || ! termcmd_valid_id "$1"; then
    echo "conveyor term: invalid or missing session id: ${1:-<empty>}" >&2
    termcmd_usage
    return 2
  fi
  id=$1
  shift
  while [ $# -gt 0 ]; do
    case $1 in
      --text)
        [ "$has_text" = 0 ] && [ $# -ge 2 ] || { termcmd_usage; return 2; }
        has_text=1
        text=$2
        shift 2 ;;
      --enter)
        [ "$has_enter" = 0 ] || { termcmd_usage; return 2; }
        has_enter=1
        shift ;;
      --interrupt)
        [ "$has_interrupt" = 0 ] || { termcmd_usage; return 2; }
        has_interrupt=1
        shift ;;
      --pane)
        [ "$has_pane" = 0 ] && [ $# -ge 2 ] || { termcmd_usage; return 2; }
        if ! termcmd_valid_pane "$2"; then
          echo "conveyor term: invalid pane id (expected %<digits>): $2" >&2
          return 2
        fi
        has_pane=1
        pane=$2
        shift 2 ;;
      *)
        termcmd_usage; return 2 ;;
    esac
  done
  if [ "$has_interrupt" = 0 ] && [ "$has_enter" = 0 ] && { [ "$has_text" = 0 ] || [ -z "$text" ]; }; then
    echo "conveyor term: send requires non-empty --text, --enter, or --interrupt" >&2
    termcmd_usage
    return 2
  fi
  termcmd_require_target "$svc" "$id" "$pane" target || return $?
  dead=$(bash "$svc" tmux display-message -p -t "$target" '#{pane_dead}') || return $?
  case $dead in
    0) ;;
    1)
      echo "conveyor term: target pane in session $id is dead; refusing to send input" >&2
      return 1 ;;
    *)
      echo "conveyor term: unexpected pane_dead value for session $id: $dead" >&2
      return 1 ;;
  esac
  if [ "$has_interrupt" = 1 ]; then
    bash "$svc" tmux send-keys -t "$target" C-c || return $?
  fi
  if [ "$has_text" = 1 ] && [ -n "$text" ]; then
    # Escape trailing semicolon so tmux does not treat it as a command separator (matches _tmux_escape_arg).
    [[ $text != *\; ]] || text="${text%\;}\\;"
    bash "$svc" tmux send-keys -t "$target" -l -- "$text" || return $?
  fi
  if [ "$has_enter" = 1 ]; then
    bash "$svc" tmux send-keys -t "$target" Enter || return $?
  fi
}

termcmd_wait() { # <svc> <state_py> [args...]
  local svc=$1 state_py=$2 id='' target_state='' timeout=$TERMCMD_DEFAULT_TIMEOUT has_for=0 has_timeout=0
  shift 2
  if [ $# -lt 1 ] || ! termcmd_valid_id "$1"; then
    echo "conveyor term: invalid or missing session id: ${1:-<empty>}" >&2
    termcmd_usage
    return 2
  fi
  id=$1
  shift
  while [ $# -gt 0 ]; do
    case $1 in
      --for)
        [ "$has_for" = 0 ] && [ $# -ge 2 ] || { termcmd_usage; return 2; }
        case $2 in
          idle|waiting|done|exit) target_state=$2 ;;
          *)
            echo "conveyor term: --for must be idle, waiting, done, or exit: $2" >&2
            return 2 ;;
        esac
        has_for=1
        shift 2 ;;
      --timeout)
        [ "$has_timeout" = 0 ] && [ $# -ge 2 ] || { termcmd_usage; return 2; }
        if ! termcmd_valid_int "$2" 1 "$TERMCMD_MAX_TIMEOUT"; then
          echo "conveyor term: --timeout must be an integer from 1 to $TERMCMD_MAX_TIMEOUT: $2" >&2
          return 2
        fi
        has_timeout=1
        timeout=$2
        shift 2 ;;
      *)
        termcmd_usage; return 2 ;;
    esac
  done
  if [ "$has_for" = 0 ]; then
    echo "conveyor term: wait requires --for <idle|waiting|done|exit>" >&2
    termcmd_usage
    return 2
  fi
  python3 "$state_py" "$svc" wait "$id" "$target_state" "$timeout"
}

termcmd_main() {
  local svc=${HERE%/*}/.claude/scripts/dashboard_term_service.sh
  local state_py=${HERE%/*}/.claude/scripts/dashboard_term_state.py
  if [ ! -f "$svc" ] || [ ! -f "$state_py" ]; then
    echo "conveyor term: missing terminal helper scripts ($svc, $state_py)" >&2
    return 1
  fi
  if [ $# -lt 1 ]; then
    termcmd_usage
    return 2
  fi
  local sub=$1
  shift
  case $sub in
    list) termcmd_list "$svc" "$state_py" "$@" ;;
    read) termcmd_read "$svc" "$@" ;;
    send) termcmd_send "$svc" "$@" ;;
    wait) termcmd_wait "$svc" "$state_py" "$@" ;;
    *) termcmd_usage; return 2 ;;
  esac
}

shift
termcmd_main "$@"

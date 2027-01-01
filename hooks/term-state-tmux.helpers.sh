#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Shared stateful tmux stub for hook tests that call hooks/term-state.sh.
# Requires TERM_STATE_TEST_OPTS (option state dir) and TERM_STATE_TEST_LOG (write call log path).
set -euo pipefail

state_dir=${TERM_STATE_TEST_OPTS:?}
log_file=${TERM_STATE_TEST_LOG:?}
mkdir -p "$state_dir"
if [ "${4:-}" = show-option ]; then
  shift 4
  [ "${1:-}" = -p ] && shift
  [ "${1:-}" = -t ] && shift 2
  [ "${1:-}" = -qv ] && shift
  [ -f "$state_dir/${1:-}" ] && cat "$state_dir/${1:-}"
  exit 0
fi
if [ "${4:-}" = display-message ]; then
  shift 4
  [ "${1:-}" = -p ] && shift
  [ "${1:-}" = -t ] && shift 2
  fmt=${1:-}
  if [[ $fmt == *'#{pane_pid}'* ]]; then
    ppid_val=${TERM_STATE_TEST_PANE_PID:-}
    [ -z "$ppid_val" ] && [ -f "$state_dir/pane_pid" ] && ppid_val=$(cat "$state_dir/pane_pid")
    cli_val=''
    [ -f "$state_dir/@conveyor_cli" ] && cli_val=$(cat "$state_dir/@conveyor_cli")
    if [[ $fmt == *'#{@conveyor_cli}'* ]]; then
      printf '%s\t%s\n' "$ppid_val" "$cli_val"
    else
      printf '%s\n' "$ppid_val"
    fi
    exit 0
  fi
fi
# The limit of the real tmux: it puts the words of a command, each with its end byte, in one message of 16,384 bytes.
size=$(LC_ALL=C; n=20; for a in "${@:4}"; do n=$((n + ${#a} + 1)); done; echo "$n")
[ "$size" -le 16384 ] || { echo 'command too long' >&2; exit 1; }
{
  printf 'CALL\nTMUX=%s\n' "${TMUX-<unset>}"
  for a in "$@"; do printf 'ARG:%s\n' "$a"; done
  printf 'END\n'
} >> "$log_file"
shift 3 2>/dev/null || exit 0
while [ $# -gt 0 ]; do
  if [ "$1" = set-option ]; then
    shift
    [ "${1:-}" = -p ] && shift
    expand=0
    [ "${1:-}" = -F ] && { expand=1; shift; }
    if [ "${1:-}" = -u ]; then
      shift 3
      rm -f "$state_dir/$1"
      shift
    else
      shift 2
      opt=$1 val=$2
      shift 2
      if [ "$expand" = 1 ]; then
        # The one format shape the hook uses: the first option if it is set, else the second.
        [[ $val =~ ^'#{?'(@[a-z_]+)',#{'(@[a-z_]+)'},#{'(@[a-z_]+)'}}'$ ]] ||
          { echo "tmux stub: unknown format $val" >&2; exit 1; }
        src=${BASH_REMATCH[3]}
        [ -z "$(cat "$state_dir/${BASH_REMATCH[1]}" 2>/dev/null)" ] || src=${BASH_REMATCH[2]}
        val=$(cat "$state_dir/$src" 2>/dev/null) || val=''
      fi
      printf '%s\n' "$val" > "$state_dir/$opt"
    fi
  else
    shift
  fi
done
exit 0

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
    if [ "${1:-}" = -u ]; then
      shift 3
      rm -f "$state_dir/$1"
      shift
    else
      shift 2
      opt=$1 val=$2
      shift 2
      printf '%s\n' "$val" > "$state_dir/$opt"
    fi
  else
    shift
  fi
done
exit 0

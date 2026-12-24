#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
send_wake() {
  "$CODEX_BIN" queue --thread "$1" --message "$2" --resume || return 1
  if [ -n "${TMUX_PANE:-}" ]; then
    timeout -k 1 2 bash "${here:?}/../../hooks/term-state.sh" set --session "$1" working >/dev/null 2>&1 || true
  fi
}

. "${BASH_SOURCE[0]%/*}/relay.sh"

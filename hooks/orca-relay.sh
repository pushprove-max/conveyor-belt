#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
send_wake() {
  local wake=$2
  if [ -n "${ORCA_AGENT_SESSION_ID:-}" ]; then
    env -u ORCA_AGENT_SESSION_ID -u ORCA_AGENT_SESSION_SPAWN_TOKEN -u ORCA_STRUCTURED_SESSION \
      "$ORCA_CLI_COMMAND" agent send "orca_session_id:$ORCA_AGENT_SESSION_ID" "$wake" --json
  else
    env -u ORCA_TERMINAL_HANDLE "$ORCA_CLI_COMMAND" orchestration send --to "$ORCA_TERMINAL_HANDLE" \
      --subject "Conveyor wake" --body "$wake" --json
  fi
}

. "${BASH_SOURCE[0]%/*}/relay.sh"

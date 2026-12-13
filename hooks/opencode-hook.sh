#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
set -uo pipefail
pass() { exit 0; }
hook=$(cat)
pid=$(jq -r '.session_pid // empty' <<<"$hook") || pass
if [[ $pid =~ ^[1-9][0-9]*$ ]]; then
  export CONVEYOR_FOREMAN_SESSION_PID=$pid
fi
. "${BASH_SOURCE[0]%/*}/interactive.sh"

case ${1:-} in
  start)
    hook=$(jq -c '.source = "startup"' <<<"$hook") || pass
    context start
    ;;
  prompt) context words ;;
  check) check ;;
  drain) drain ;;
esac

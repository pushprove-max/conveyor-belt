#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
set -uo pipefail
pass() { exit 0; }
hook=$(cat)
pid=$(jq -r '.session_pid // empty' <<<"$hook") || pass
if [[ $pid =~ ^[1-9][0-9]*$ ]]; then
  export CONVEYOR_FOREMAN_SESSION_PID=$pid
fi
export CONVEYOR_INTERACTIVE_CLI=opencode
. "${BASH_SOURCE[0]%/*}/interactive.sh"

case ${1:-} in
  start)
    hook=$(jq -c '.source = "startup"' <<<"$hook") || pass
    context start
    ;;
  prompt) context words ;;
  check) check ;;
  drain) drain ;;
  wait)
    foreman "${sid:?}" || pass
    export CONVEYOR_NO_NOTIFY=1
    exec bash "${here:?}/waiter.sh" <<<"$hook"
    ;;
  ack|requeue)
    if [ "$1" = requeue ]; then
      file=$PENDING/opencode-relay-$EPOCHSECONDS-$$
      mkdir -p "$PENDING" && jq -er '.wake | strings | select(length > 0)' <<<"$hook" > "$file.tmp" &&
        mv "$file.tmp" "$file.wake" || exit 1
      printf '%s\n' "$file.wake"
    fi
    rm -f "$PENDING"/*.wake.sent-"$sid.$CONVEYOR_FOREMAN_SESSION_PID"
    ;;
esac

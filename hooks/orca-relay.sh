#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Run the Stop waiter outside the interactive turn.
here=$(cd "${BASH_SOURCE[0]%/*}/../conveyor/foreman" && pwd -P) || exit 1
. "$here/lib.sh"
sid=$1
printf '%s %s %s\n' "$$" "$sid" "$CONVEYOR_FOREMAN_SESSION_PID" > "$FD/orca-relay.pid" || exit 1
lockfree

send_wake() {
  if [ -n "${ORCA_AGENT_SESSION_ID:-}" ]; then
    env -u ORCA_AGENT_SESSION_ID -u ORCA_AGENT_SESSION_SPAWN_TOKEN -u ORCA_STRUCTURED_SESSION \
      "$ORCA_CLI_COMMAND" agent send "orca_session_id:$ORCA_AGENT_SESSION_ID" "$wake" --json
  else
    env -u ORCA_TERMINAL_HANDLE "$ORCA_CLI_COMMAND" orchestration send --to "$ORCA_TERMINAL_HANDLE" \
      --subject "Conveyor wake" --body "$wake" --json
  fi
}

hook=$(jq -cn --arg s "$sid" '{session_id: $s}') || exit 1
failures=0
file=
while kill -0 "$CONVEYOR_FOREMAN_SESSION_PID" && foreman "$sid"; do
  # Leave the held waiter in place until a prompt drains the failed send.
  if [ -n "$file" ] && [ -f "$file.wake" ]; then
    sleep 2
    continue
  fi
  wake=$(bash "$here/waiter.sh" <<<"$hook" 2>&1 >/dev/null)
  status=$?
  [ "$status" != 0 ] || exit 0
  if [ "$status" != 2 ] || [ -z "$wake" ]; then
    ((++failures < 5)) || exit 1
    sleep 5
    continue
  fi
  failures=0
  for attempt in 1 2 3; do
    send_wake && break
    if [ "$attempt" = 3 ]; then
      file=$PENDING/orca-relay-$EPOCHSECONDS-$$
      mkdir -p "$PENDING" && printf '%s\n' "$wake" > "$file.tmp" && mv "$file.tmp" "$file.wake" || exit 1
    else
      sleep 5
    fi
  done
  # A takeover can replay sent copies before the next waiter starts.
  rm -f "$PENDING"/*.wake.sent-"$sid.$CONVEYOR_FOREMAN_SESSION_PID" || exit 1
  sleep 2
done

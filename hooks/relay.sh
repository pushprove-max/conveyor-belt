#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Run the Stop waiter outside the interactive turn.
unset ORCA_PROVIDER_TREE
here=$(cd "${BASH_SOURCE[0]%/*}/../conveyor/foreman" && pwd) || exit 1
. "$here/lib.sh"
waiter_install "$here/waiter.sh"
relay=${0##*/}
relay=${relay%.sh}
sid=$1
printf '%s %s %s\n' "$$" "$sid" "$CONVEYOR_FOREMAN_SESSION_PID" > "$FD/$relay.pid" || exit 1
lockfree

hook=$(jq -cn --arg s "$sid" '{session_id: $s}') || exit 1
failures=0
file=
while kill -0 "$CONVEYOR_FOREMAN_SESSION_PID" && foreman "$sid"; do
  # Leave the held waiter in place until a prompt drains the failed send.
  if [ -n "$file" ] && [ -f "$file.wake" ]; then
    agy_chat_closed && exit 0
    sleep 2
    continue
  fi
  if new=$(moved); then
    FROM=$new
    here=$VERSIONS/$FROM/conveyor/foreman
  fi
  wake=$(CONVEYOR_NO_NOTIFY=1 bash "$here/waiter.sh" <<<"$hook" 2>&1 >/dev/null)
  status=$?
  [ "$status" != 0 ] || exit 0
  if [ "$status" != 2 ] || [ -z "$wake" ]; then
    ((++failures < 5)) || exit 1
    sleep 5
    continue
  fi
  failures=0
  for attempt in 1 2 3; do
    send_wake "$sid" "$wake" && break
    if [ "$attempt" = 3 ]; then
      file=$PENDING/$relay-$EPOCHSECONDS-$$
      mkdir -p "$PENDING" && printf '%s\n' "$wake" > "$file.tmp" && mv "$file.tmp" "$file.wake" || exit 1
    else
      sleep 5
    fi
  done
  # A takeover can replay sent copies before the next waiter starts.
  rm -f "$PENDING"/*.wake.sent-"$sid.$CONVEYOR_FOREMAN_SESSION_PID" || exit 1
  sleep 2
done

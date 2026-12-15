#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# A held wake used to wait silently for the next prompt.
set -eu
here=$(cd "$(dirname "$0")" && pwd -P)
. "$here/../lib/portable.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME=$tmp XDG_CONFIG_HOME=$tmp XDG_DATA_HOME=$tmp PATH=$tmp:$PATH
unset DISPLAY WAYLAND_DISPLAY CONVEYOR_NO_NOTIFY
cd "$tmp"
cat > notify-send <<'SH'
#!/bin/bash
printf '%s\n' "${0##*/}" "$@" >> "$HOME/calls"
if [ -p "$HOME/sent" ]; then echo sent > "$HOME/sent"; fi
SH
chmod +x notify-send
ln -s notify-send osascript

# A headless or opted-out session must not launch either desktop tool.
P_OS=Linux
p_notify Conveyor hidden
WAYLAND_DISPLAY=wayland CONVEYOR_NO_NOTIFY=1 p_notify Conveyor hidden
P_OS=Darwin
CONVEYOR_NO_NOTIFY=1 p_notify Conveyor hidden
p_notify Conveyor ''
wait
[ ! -e calls ]

# Wake text must remain an argument even when it starts with an option or contains quotes.
for P_OS in Darwin Linux; do
  WAYLAND_DISPLAY=wayland p_notify Conveyor '-"wake"'
  wait
  tool=notify-send
  [ "$P_OS" != Darwin ] || tool=osascript
  [ "$(head -1 calls)" = "$tool" ]
  [ "$(tail -3 calls)" = $'--\nConveyor\n-"wake"' ]
  rm calls
done
echo 'ok desktop dispatch and silent modes'

# Each watcher restart marks another pass through the real waiter's notification check.
export CONVEYOR_FOREMAN=1 CONVEYOR_FOREMAN_DIR=$tmp DISPLAY=:1 CONVEYOR_FOREMAN_PAUSE=0
unset CONVEYOR_FOREMAN_DOWN
# Reap watchers that exit before wait -n starts.
export CONVEYOR_FOREMAN_LOOK=1
mkdir pending
export CONVEYOR_FOREMAN_WATCHERS='bash -c "$WATCH"'
run_session() {
  sleep 60 & session=$! # sleep: stand-in session, ended by the last watcher
  trap 'kill "$session" 2>/dev/null || :; rm -rf "$tmp"' EXIT
  CONVEYOR_FOREMAN_SESSION_PID=$session bash "$@"
  kill "$session" 2>/dev/null || :
  wait "$session" || :
  trap 'rm -rf "$tmp"' EXIT
}

# Each push waiter must inherit the opt-out so its held successor cannot duplicate a push.
export WATCH='echo "${CONVEYOR_NO_NOTIFY:-}" > relay-env
kill "$CONVEYOR_FOREMAN_SESSION_PID"'
for relay in orca codex; do
  run_session "$here/../../hooks/$relay-relay.sh" s1
  [ "$(<relay-env)" = 1 ]
  rm relay-env
done
git init -q
mkdir .conveyor
echo '{}' > .conveyor/project.json
run_session "$here/../../hooks/opencode-hook.sh" wait <<<'{"cwd":".","session_id":"s1"}'
[ "$(<relay-env)" = 1 ]
echo 'ok Orca, Codex and OpenCode push relays disable desktop notifications'

# A stale relay's first poll could erase wake keys recorded by the newer install.
old=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
new=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
versions=$XDG_DATA_HOME/conveyor/versions
for commit in "$old" "$new"; do
  mkdir -p "$versions/$commit"
  ln -s "$here/.." "$versions/$commit/conveyor"
done
echo "{\"plugin\":{\"commit\":\"$new\"}}" > .conveyor/project.json
export WATCH='read -r _ commit _ < waiter.pid
echo "$commit" >> polls
kill "$CONVEYOR_FOREMAN_SESSION_PID"'
CONVEYOR_MAIN=$tmp run_session "$versions/$old/conveyor/foreman/waiter.sh" <<<'{"session_id":"s1"}'
[ "$(head -1 polls)" = "$new" ]
echo 'ok only the new waiter polls after an update'

# The terminal also uses the held loop. A restart proves it handled the wake without a desktop alert.
export WATCH='if [ -f pending/terminal.wake ]; then
  touch restarted
  kill "$CONVEYOR_FOREMAN_SESSION_PID"
else
  echo terminal > pending/terminal.wake
fi'
# EOF tells the waiter the terminal has closed.
mkfifo terminal-input
run_session "$here/waiter.sh" --terminal s1 <>terminal-input
[ -e restarted ] && [ ! -e notify.batch ] && [ ! -e calls ] || exit 1
rm pending/terminal.wake
echo 'ok terminal wake stays silent'

mkfifo sent
exec 8<>sent
echo s1 > session
export CONVEYOR_INTERACTIVE_CLI=agy
bash "$here/foreman.sh" native Stop s1 >/dev/null
jq --argjson pid "$$" --arg started "$(p_started "$$")" \
  '{session,generation,heartbeat,$pid,$started}' delivery.json > wait-consumer.json
echo private > pending/a.wake
# An armed chat gets time to acknowledge. A quiet tick must alert after the deadline.
export WATCH='
if [ ! -e checked ]; then
  touch checked
elif [ ! -e aged ]; then
  [ ! -e notify.batch ] || touch early
  touch -t 200001010000 pending/a.wake
  read -rt 5 _ <&8 || touch missed
  touch aged
elif [ ! -e repeated ]; then
  touch repeated
else
  rm wait-consumer.json pending/a.wake
  echo secret > pending/b.wake
  read -rt 5 _ <&8 || touch missed
  echo other > session
fi'
run_session "$here/waiter.sh" --held 7>>waiter.lock <<<'{"session_id":"s1"}'
[ ! -e early ] && [ ! -e missed ] && [ "$(<notify.batch)" = b.wake ] || exit 1
[ "$(grep -A1 '^Conveyor$' calls | grep -vE '^(Conveyor|--)$')" = $'Foreman needs attention: 1 wake waiting\nForeman needs attention: 1 wake waiting' ]
echo 'ok no early, repeated or private alert, even when the next batch has the same count'

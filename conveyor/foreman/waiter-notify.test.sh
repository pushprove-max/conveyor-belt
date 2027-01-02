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
run_session "$here/../../hooks/codex-relay.sh" s1
[ "$(<relay-env)" = 1 ]
rm relay-env
git init -q
mkdir .conveyor
echo '{}' > .conveyor/project.json
run_session "$here/../../hooks/opencode-hook.sh" wait <<<'{"cwd":".","session_id":"s1"}'
[ "$(<relay-env)" = 1 ]
echo 'ok Codex and OpenCode push relays disable desktop notifications'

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

# Bug caught (self-heals h8f729fe2e3a4): each stop reset the 23-hour Renew timer, so an active Foreman with daily stops
# never received a weekly pitfalls wake when its saved item was overdue or missing for 7+ days.
unset CONVEYOR_INTERACTIVE_CLI
rm -f delivery.json wait-consumer.json notify.batch waiter.pid watchers.pid watchers.down last-wake.txt sent-stop pitfalls.at
rm -rf pending && mkdir pending
echo s1 > session
cat > state.md <<'MD'
- 2020-01-01 pitfalls: run conveyor.sh pitfalls again (foreman.sh procedures, Findings that repeat)
MD
export WATCH='sleep 60' # sleep: stand-in quiet watcher while waiter checks pitfalls
sleep 60 & psess=$! # sleep: stand-in session for the overdue pitfalls wake check
trap 'kill "$psess" 2>/dev/null || :; rm -rf "$tmp"' EXIT
set +e
CONVEYOR_FOREMAN_SESSION_PID=$psess CONVEYOR_FOREMAN_RENEW=82800 CONVEYOR_FOREMAN_LOOK=1 \
  bash "$here/waiter.sh" <<<'{"session_id":"s1","stop_hook_active":false}' > /dev/null 2> pitfalls.err
rc=$?
set -e
[ "$rc" = 2 ] && grep -q '^Pitfalls: ' pitfalls.err && [ -s pitfalls.at ] || { echo "overdue pitfalls did not wake (rc $rc): $(cat pitfalls.err)" >&2; exit 1; }
# A second stop within the cooldown must not re-wake (waiter stops once its watcher ends the session).
export WATCH='kill "$CONVEYOR_FOREMAN_SESSION_PID"'
CONVEYOR_FOREMAN_SESSION_PID=$psess CONVEYOR_FOREMAN_RENEW=82800 CONVEYOR_FOREMAN_LOOK=1 \
  bash "$here/waiter.sh" <<<'{"session_id":"s1","stop_hook_active":false}' > /dev/null 2> pitfalls2.err
[ ! -s pitfalls2.err ] || { echo "pitfalls woke again within cooldown: $(cat pitfalls2.err)" >&2; exit 1; }
wait "$psess" || :
# Missing pitfalls item with pitfalls.at older than 7 days must also wake without waiting for Renew.
rm -f state.md last-wake.txt sent-stop
echo $(( $(date +%s) - 8 * 86400 )) > pitfalls.at
export WATCH='sleep 60' # sleep: stand-in quiet watcher while waiter checks pitfalls
sleep 60 & psess=$! # sleep: stand-in session for the missing pitfalls item check
trap 'kill "$psess" 2>/dev/null || :; rm -rf "$tmp"' EXIT
set +e
CONVEYOR_FOREMAN_SESSION_PID=$psess CONVEYOR_FOREMAN_RENEW=82800 CONVEYOR_FOREMAN_LOOK=1 \
  bash "$here/waiter.sh" <<<'{"session_id":"s1","stop_hook_active":false}' > /dev/null 2> pitfalls3.err
rc=$?
set -e
kill "$psess" 2>/dev/null || :
wait "$psess" || :
trap 'rm -rf "$tmp"' EXIT
[ "$rc" = 2 ] && grep -q '^Pitfalls: ' pitfalls3.err || { echo "missing pitfalls item did not wake after 7 days (rc $rc): $(cat pitfalls3.err)" >&2; exit 1; }
echo 'ok active Foreman gets weekly pitfalls wake without waiting for Renew'

# Bug caught (#4979 E1): automatic Claude/Codex/OpenCode wakes went through waiter.sh without running words,
# so a running Foreman missed updated owner-rules.md on a wake turn.
rm -rf pending && mkdir pending
rm -f last-wake.txt sent-stop owner-rules-digest
fake_eng=$tmp/rules-engine
mkdir -p "$fake_eng/conveyor/foreman"
cp -a "$here/." "$fake_eng/conveyor/foreman/"
ln -s "$here/../lib" "$fake_eng/conveyor/lib"
cp -a "$here/../pylib" "$fake_eng/conveyor/pylib"
ln -s "$here/../conveyor.sh" "$fake_eng/conveyor/conveyor.sh"
printf '# Owner rules A\n' > "$fake_eng/conveyor/foreman/owner-rules.md"
PYTHONPATH="$fake_eng/conveyor" python3 -S -c '
import sys
from pylib.foreman import common, context
common.FHERE, common.FD, common.MARK = sys.argv[1], sys.argv[2], sys.argv[2] + "/session"
context.record_owner_rules("s1", context.owner_rules_text())
' "$fake_eng/conveyor/foreman" "$tmp"
printf '# Owner rules B\n' > "$fake_eng/conveyor/foreman/owner-rules.md"
printf 'wake line one\n' > pending/1.wake
export WATCH='sleep 60' # sleep: stand-in quiet watcher while waiter delivers the wake
sleep 60 & wsess=$! # sleep: stand-in session for wake owner-rules update check
trap 'kill "$wsess" 2>/dev/null || :; rm -rf "$tmp"' EXIT
set +e
CONVEYOR_FOREMAN_SESSION_PID=$wsess CONVEYOR_MAIN=$tmp CONVEYOR_FOREMAN_DIR=$tmp \
  bash "$fake_eng/conveyor/foreman/waiter.sh" <<<'{"session_id":"s1","stop_hook_active":false}' > /dev/null 2> rules1.err
rc=$?
set -e
[ "$rc" = 2 ] || { echo "wake with changed owner rules did not exit 2 (rc $rc): $(cat rules1.err)" >&2; exit 1; }
grep -q '^wake line one$' rules1.err && grep -q '^# Owner rules updated' rules1.err && grep -q '^# Owner rules B$' rules1.err \
  || { echo "wake did not include updated owner rules: $(cat rules1.err)" >&2; exit 1; }
[ "$(cat last-wake.txt)" = "wake line one" ] || { echo "last-wake.txt included owner rules: $(cat last-wake.txt)" >&2; exit 1; }
kill "$wsess" 2>/dev/null || :
wait "$wsess" || :
printf 'wake line two\n' > pending/2.wake
sleep 60 & wsess=$! # sleep: stand-in session for second wake owner-rules check
trap 'kill "$wsess" 2>/dev/null || :; rm -rf "$tmp"' EXIT
set +e
CONVEYOR_FOREMAN_SESSION_PID=$wsess CONVEYOR_MAIN=$tmp CONVEYOR_FOREMAN_DIR=$tmp \
  bash "$fake_eng/conveyor/foreman/waiter.sh" <<<'{"session_id":"s1","stop_hook_active":false}' > /dev/null 2> rules2.err
rc=$?
set -e
kill "$wsess" 2>/dev/null || :
wait "$wsess" || :
trap 'rm -rf "$tmp"' EXIT
[ "$rc" = 2 ] && grep -q '^wake line two$' rules2.err && ! grep -q 'Owner rules' rules2.err \
  || { echo "second wake repeated owner rules (rc $rc): $(cat rules2.err)" >&2; exit 1; }
echo 'ok waiter wake delivers changed owner rules once without polluting last-wake.txt'

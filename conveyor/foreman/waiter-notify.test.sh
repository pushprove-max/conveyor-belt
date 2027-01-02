#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# A held wake used to wait silently for the next prompt.
set -eu
here=$(cd "$(dirname "$0")" && pwd -P)
. "$here/../lib/portable.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME=$tmp XDG_CONFIG_HOME=$tmp XDG_DATA_HOME=$tmp PATH=$tmp:$PATH PYTHONDONTWRITEBYTECODE=1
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
printf 'wake line two\n' > pending/2.wake
set +e
CONVEYOR_FOREMAN_SESSION_PID=$wsess CONVEYOR_MAIN=$tmp CONVEYOR_FOREMAN_DIR=$tmp \
  bash "$fake_eng/conveyor/foreman/waiter.sh" <<<'{"session_id":"s1","stop_hook_active":false}' > /dev/null 2> rules2.err
rc=$?
set -e
{ read -r hpid _ < waiter.pid && kill "$hpid"; } 2>/dev/null || :
flock -w 5 waiter.lock true || :
kill "$wsess" 2>/dev/null || :
wait "$wsess" || :
trap 'rm -rf "$tmp"' EXIT
[ "$rc" = 2 ] && grep -q '^wake line two$' rules2.err && ! grep -q 'Owner rules' rules2.err \
  || { echo "second wake repeated owner rules (rc $rc): $(cat rules2.err)" >&2; exit 1; }
echo 'ok waiter wake delivers changed owner rules once without polluting last-wake.txt'

# Bug caught (F2 / E1): a running waiter from this version reloads to the new install before delivering a wake so
# the wake carries the new install's owner rules. (A waiter started from before this reload check existed cannot run
# new-install code in memory on its first wake before its look timer; the next prompt or Stop delivers the new rules.)
rm -rf pending && mkdir pending
rm -f last-wake.txt sent-stop owner-rules-digest owner-rules.sent-* waiter.pid watchers.pid watchers.down
old_r=1111111111111111111111111111111111111111
new_r=2222222222222222222222222222222222222222
for commit in "$old_r" "$new_r"; do
  mkdir -p "$versions/$commit/conveyor/foreman"
  cp -a "$here/." "$versions/$commit/conveyor/foreman/"
  ln -s "$here/../lib" "$versions/$commit/conveyor/lib"
  cp -a "$here/../pylib" "$versions/$commit/conveyor/pylib"
  ln -s "$here/../conveyor.sh" "$versions/$commit/conveyor/conveyor.sh"
done
printf '# Owner rules A\n' > "$versions/$old_r/conveyor/foreman/owner-rules.md"
printf '# Owner rules B\n' > "$versions/$new_r/conveyor/foreman/owner-rules.md"
# Record which version ran rules-update so the test proves the new waiter delivered the wake.
mv "$versions/$old_r/conveyor/foreman/foreman.sh" "$versions/$old_r/conveyor/foreman/foreman.real.sh"
cat > "$versions/$old_r/conveyor/foreman/foreman.sh" <<'SH'
#!/usr/bin/env bash
printf 'old\n' >> "$CONVEYOR_FOREMAN_DIR/rules-caller"
exec bash "${BASH_SOURCE[0]%/*}/foreman.real.sh" "$@"
SH
chmod +x "$versions/$old_r/conveyor/foreman/foreman.sh"
PYTHONPATH="$versions/$old_r/conveyor" python3 -S -c '
import sys
from pylib.foreman import common, context
common.FHERE, common.FD, common.MARK = sys.argv[1], sys.argv[2], sys.argv[2] + "/session"
context.record_owner_rules("s1", context.owner_rules_text())
' "$versions/$old_r/conveyor/foreman" "$tmp"
echo "{\"plugin\":{\"commit\":\"$old_r\"}}" > .conveyor/project.json
mkfifo move-ready move-go
export WATCH='[ -p move-ready ] && echo ready > move-ready && [ -p move-go ] && read -r _ < move-go && printf "wake after upgrade\n" > pending/1.wake || sleep 60' # sleep: stand-in quiet watcher if handoff restarts after pipes are removed
sleep 60 & msess=$! # sleep: stand-in session while testing upgrade-before-deliver
trap 'kill "$msess" 2>/dev/null || :; rm -rf "$tmp"' EXIT
CONVEYOR_FOREMAN_SESSION_PID=$msess CONVEYOR_MAIN=$tmp CONVEYOR_FOREMAN_DIR=$tmp CONVEYOR_FOREMAN_LOOK=60 \
  bash "$versions/$old_r/conveyor/foreman/waiter.sh" <<<'{"session_id":"s1","stop_hook_active":false}' > /dev/null 2> move.err &
mwaiter=$!
read -r _ < move-ready
echo "{\"plugin\":{\"commit\":\"$new_r\"}}" > .conveyor/project.json
echo go > move-go
set +e
wait "$mwaiter"
rc=$?
set -e
# Stop the handoff waiter started by the test before cleaning up and moving to the next case.
{ read -r hpid _ < waiter.pid && kill "$hpid"; } 2>/dev/null || :
flock -w 5 waiter.lock true || :
kill "$msess" 2>/dev/null || :
wait "$msess" || :
trap 'rm -rf "$tmp"' EXIT
[ "$rc" = 2 ] && grep -q '^wake after upgrade$' move.err && grep -q '^# Owner rules B$' move.err && [ ! -e rules-caller ] \
  || { echo "upgrade-before-deliver failed (rc $rc, caller $(cat rules-caller 2>/dev/null || true)): $(cat move.err)" >&2; exit 1; }
rm -f move-ready move-go rules-caller
echo 'ok running waiter moves to new install before delivering wake with new owner rules'

# Bug caught (E1): a #4979 waiter already running calls rules-update without --defer; it must still emit B without
# advancing owner-rules-digest so a Stop refusal cannot lose the update.
rm -rf pending && mkdir pending
rm -f owner-rules-digest owner-rules.sent-* owner-rules.confirmed-* refused-stops sent-stop
printf '# Owner rules A\n' > "$versions/$old_r/conveyor/foreman/owner-rules.md"
PYTHONPATH="$versions/$old_r/conveyor" python3 -S -c '
import sys
from pylib.foreman import common, context
common.FHERE, common.FD, common.MARK = sys.argv[1], sys.argv[2], sys.argv[2] + "/session"
context.record_owner_rules("s1", context.owner_rules_text())
' "$versions/$old_r/conveyor/foreman" "$tmp"
digest_before=$(<owner-rules-digest)
legacy_out=$(CONVEYOR_FOREMAN_DIR="$tmp" bash "$versions/$new_r/conveyor/foreman/foreman.sh" rules-update s1)
grep -q '^# Owner rules B$' <<<"$legacy_out" && [ "$(<owner-rules-digest)" = "$digest_before" ] \
  || { echo "legacy #4979 rules-update did not preserve digest: out=$legacy_out digest=$(<owner-rules-digest)" >&2; exit 1; }
echo 'ok legacy rules-update without --defer emits new rules without losing digest on refusal'

# Bug caught (F4): when stop.sh refused the Stop at which waiter.sh appended rules B, the next Stop requeued the
# original .wake without B while owner-rules-digest already recorded B.
rm -rf pending && mkdir pending
rm -f last-wake.txt sent-stop owner-rules-digest owner-rules.sent-* refused-stops waiter.pid watchers.pid watchers.down
printf '{"type":"assistant","uuid":"stop-u1"}\n' > transcript.jsonl
printf '# Owner rules A\n' > "$fake_eng/conveyor/foreman/owner-rules.md"
PYTHONPATH="$fake_eng/conveyor" python3 -S -c '
import sys
from pylib.foreman import common, context
common.FHERE, common.FD, common.MARK = sys.argv[1], sys.argv[2], sys.argv[2] + "/session"
context.record_owner_rules("s1", context.owner_rules_text())
' "$fake_eng/conveyor/foreman" "$tmp"
printf '# Owner rules B\n' > "$fake_eng/conveyor/foreman/owner-rules.md"
printf 'wake refused once\n' > pending/1.wake
export WATCH='sleep 60' # sleep: stand-in quiet watcher while waiter delivers the wake
sleep 60 & rsess=$! # sleep: stand-in session for Stop refusal replay check
trap 'kill "$rsess" 2>/dev/null || :; rm -rf "$tmp"' EXIT
set +e
CONVEYOR_FOREMAN_SESSION_PID=$rsess CONVEYOR_MAIN=$tmp CONVEYOR_FOREMAN_DIR=$tmp \
  bash "$fake_eng/conveyor/foreman/waiter.sh" <<<'{"session_id":"s1","stop_hook_active":false,"transcript_path":"'"$tmp"'/transcript.jsonl"}' > /dev/null 2> ref1.err
rc=$?
set -e
[ "$rc" = 2 ] && grep -q '^wake refused once$' ref1.err && grep -q '^# Owner rules B$' ref1.err \
  || { echo "Stop 1 did not deliver wake + rules B (rc $rc): $(cat ref1.err)" >&2; exit 1; }
printf 'stop-u1\n' > refused-stops
set +e
CONVEYOR_FOREMAN_SESSION_PID=$rsess CONVEYOR_MAIN=$tmp CONVEYOR_FOREMAN_DIR=$tmp \
  bash "$fake_eng/conveyor/foreman/waiter.sh" <<<'{"session_id":"s1","stop_hook_active":true,"transcript_path":"'"$tmp"'/transcript.jsonl"}' > /dev/null 2> ref2.err
rc=$?
set -e
[ "$rc" = 2 ] && grep -q '^wake refused once$' ref2.err && grep -q '^# Owner rules B$' ref2.err \
  || { echo "Stop 2 replay after refusal lost rules B (rc $rc): $(cat ref2.err)" >&2; exit 1; }
printf 'wake after accept\n' > pending/2.wake
set +e
CONVEYOR_FOREMAN_SESSION_PID=$rsess CONVEYOR_MAIN=$tmp CONVEYOR_FOREMAN_DIR=$tmp \
  bash "$fake_eng/conveyor/foreman/waiter.sh" <<<'{"session_id":"s1","stop_hook_active":false,"transcript_path":"'"$tmp"'/transcript.jsonl"}' > /dev/null 2> ref3.err
rc=$?
set -e
kill "$rsess" 2>/dev/null || :
wait "$rsess" || :
trap 'rm -rf "$tmp"' EXIT
[ "$rc" = 2 ] && grep -q '^wake after accept$' ref3.err && ! grep -q 'Owner rules' ref3.err \
  || { echo "Stop 3 repeated rules B after accepted Stop 2 (rc $rc): $(cat ref3.err)" >&2; exit 1; }
{ read -r hpid _ < waiter.pid && kill "$hpid"; } 2>/dev/null || :
flock -w 5 waiter.lock true || :
echo 'ok Stop refusal replays owner rules update and accepted Stop commits digest once'

# Bug caught (F3): waiter.sh held waiter.lock while its rules-update child blocked on claim.lock, causing
# foreman off (which holds claim.lock and signals SIGTERM) to report that the waiter did not stop.
rm -rf pending && mkdir pending
rm -f last-wake.txt sent-stop owner-rules-digest owner-rules.sent-* refused-stops waiter.pid watchers.pid watchers.down
echo s1 > session
off_eng=$tmp/off-engine
mkdir -p "$off_eng/conveyor/foreman"
cp -a "$here/." "$off_eng/conveyor/foreman/"
ln -s "$here/../lib" "$off_eng/conveyor/lib"
cp -a "$here/../pylib" "$off_eng/conveyor/pylib"
ln -s "$here/../conveyor.sh" "$off_eng/conveyor/conveyor.sh"
mv "$off_eng/conveyor/foreman/foreman.sh" "$off_eng/conveyor/foreman/foreman.real.sh"
cat > "$off_eng/conveyor/foreman/foreman.sh" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = rules-update ]; then
  echo in-rules > "$CONVEYOR_FOREMAN_DIR/off-in-rules"
  read -r _ < "$CONVEYOR_FOREMAN_DIR/off-go-rules"
fi
exec bash "${BASH_SOURCE[0]%/*}/foreman.real.sh" "$@"
SH
chmod +x "$off_eng/conveyor/foreman/foreman.sh"
mkfifo off-in-rules off-go-rules off-locked
printf 'wake during off\n' > pending/1.wake
export WATCH='sleep 60' # sleep: stand-in quiet watcher while testing foreman off during deliver
sleep 60 & osess=$! # sleep: stand-in session while foreman off stops waiter
trap 'kill "$osess" 2>/dev/null || :; rm -rf "$tmp"' EXIT
CONVEYOR_FOREMAN_SESSION_PID=$osess CONVEYOR_MAIN=$tmp CONVEYOR_FOREMAN_DIR=$tmp \
  bash "$off_eng/conveyor/foreman/waiter.sh" <<<'{"session_id":"s1","stop_hook_active":false}' > /dev/null 2> off-w.err &
owaiter=$!
read -r _ < off-in-rules
PYTHONPATH="$off_eng/conveyor" CONVEYOR_MAIN=$tmp CONVEYOR_FOREMAN_DIR=$tmp python3 -S -c '
import sys
from pylib.foreman import common, common_claim, start
common.init()
orig_end = common_claim._waiter_end
def paused_end(sid, pid, wsid):
    with open(common.FD + "/off-locked", "w", encoding="utf-8") as f:
        f.write("1\n")
    return orig_end(sid, pid, wsid)
common_claim._waiter_end = paused_end
sys.exit(start.off())
' > off.out 2> off.err &
opid=$!
read -r _ < off-locked
# Do NOT unblock off-go-rules before foreman off finishes: TERM must stop the rules-update child immediately.
set +e
wait "$opid"
off_rc=$?
wait "$owaiter"
set -e
kill "$osess" 2>/dev/null || :
wait "$osess" || :
trap 'rm -rf "$tmp"' EXIT
[ "$off_rc" = 0 ] && grep -q '^Foreman mode is off' off.out && ! grep -q 'did not stop' off.err \
  || { echo "foreman off failed during rules-update (rc $off_rc): out=$(cat off.out) err=$(cat off.err)" >&2; exit 1; }
rm -f off-in-rules off-go-rules off-locked
echo 'ok foreman off stops waiter cleanly when running during rules-update'

# Bug caught (E2): when claim.lock is temporarily held during a wake (e.g. watcher renewing a note over SSH),
# waiter.sh must wait and deliver the new rules instead of silently dropping them; a failed --commit must keep the
# record as owner-rules.confirmed-* for the next Stop to retry.
rm -rf pending && mkdir pending
rm -f last-wake.txt sent-stop owner-rules-digest owner-rules.sent-* owner-rules.confirmed-* refused-stops waiter.pid watchers.pid watchers.down
echo s1 > session
lock_eng=$tmp/lock-engine
mkdir -p "$lock_eng/conveyor/foreman"
cp -a "$here/." "$lock_eng/conveyor/foreman/"
ln -s "$here/../lib" "$lock_eng/conveyor/lib"
cp -a "$here/../pylib" "$lock_eng/conveyor/pylib"
ln -s "$here/../conveyor.sh" "$lock_eng/conveyor/conveyor.sh"
printf '# Owner rules A\n' > "$lock_eng/conveyor/foreman/owner-rules.md"
PYTHONPATH="$lock_eng/conveyor" python3 -S -c '
import sys
from pylib.foreman import common, context
common.FHERE, common.FD, common.MARK = sys.argv[1], sys.argv[2], sys.argv[2] + "/session"
context.record_owner_rules("s1", context.owner_rules_text())
' "$lock_eng/conveyor/foreman" "$tmp"
printf '# Owner rules B\n' > "$lock_eng/conveyor/foreman/owner-rules.md"
mv "$lock_eng/conveyor/foreman/foreman.sh" "$lock_eng/conveyor/foreman/foreman.real.sh"
cat > "$lock_eng/conveyor/foreman/foreman.sh" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = rules-update ] && [ "${2:-}" = s1 ] && [ -p "$CONVEYOR_FOREMAN_DIR/lock-in-rules" ]; then
  echo in > "$CONVEYOR_FOREMAN_DIR/lock-in-rules"
fi
if [ "${1:-}" = rules-update ] && [ "${2:-}" = --commit ] && [ -e "$CONVEYOR_FOREMAN_DIR/fail-commit-once" ]; then
  rm -f "$CONVEYOR_FOREMAN_DIR/fail-commit-once"
  echo "simulated commit failure" >&2
  exit 1
fi
exec bash "${BASH_SOURCE[0]%/*}/foreman.real.sh" "$@"
SH
chmod +x "$lock_eng/conveyor/foreman/foreman.sh"
mkfifo lock-in-rules
printf 'wake under lock\n' > pending/1.wake
export WATCH='sleep 60' # sleep: stand-in quiet watcher while waiter waits for claim.lock
sleep 60 & lsess=$! # sleep: stand-in session for claim.lock contention wake check
trap 'kill "$lsess" 2>/dev/null || :; rm -rf "$tmp"' EXIT
exec 6>>claim.lock
flock -x 6
CONVEYOR_FOREMAN_SESSION_PID=$lsess CONVEYOR_MAIN=$tmp CONVEYOR_FOREMAN_DIR=$tmp \
  bash "$lock_eng/conveyor/foreman/waiter.sh" <<<'{"session_id":"s1","stop_hook_active":false}' > /dev/null 2> lock1.err &
lwaiter=$!
read -r _ < lock-in-rules
rm -f lock-in-rules
flock -u 6
exec 6>&-
set +e
wait "$lwaiter"
rc=$?
set -e
{ read -r hpid _ < waiter.pid && kill "$hpid"; } 2>/dev/null || :
flock -w 5 waiter.lock true || :
[ "$rc" = 2 ] && grep -q '^wake under lock$' lock1.err && grep -q '^# Owner rules B$' lock1.err \
  || { echo "wake under claim.lock dropped owner rules (rc $rc): $(cat lock1.err)" >&2; exit 1; }
# Fail --commit once: waiter keeps owner-rules.confirmed-*, and deliver() resolves it without resending B.
touch fail-commit-once
printf 'wake retry commit 1\n' > pending/2.wake
set +e
CONVEYOR_FOREMAN_SESSION_PID=$lsess CONVEYOR_MAIN=$tmp CONVEYOR_FOREMAN_DIR=$tmp \
  bash "$lock_eng/conveyor/foreman/waiter.sh" <<<'{"session_id":"s1","stop_hook_active":false}' > /dev/null 2> lock2.err
rc=$?
set -e
{ read -r hpid _ < waiter.pid && kill "$hpid"; } 2>/dev/null || :
flock -w 5 waiter.lock true || :
kill "$lsess" 2>/dev/null || :
wait "$lsess" || :
trap 'rm -rf "$tmp"' EXIT
[ "$rc" = 2 ] && grep -q '^wake retry commit 1$' lock2.err && ! grep -q 'Owner rules' lock2.err \
  && ! [ -e "owner-rules.confirmed-s1.$lsess" ] && ! [ -e "owner-rules.sent-s1.$lsess" ] \
  && [ "$(<owner-rules-digest)" = "s1 $(PYTHONPATH="$lock_eng/conveyor" python3 -S -c 'import sys; from pylib.foreman import common, context; common.FHERE=sys.argv[1]; print(context.owner_rules_digest(context.owner_rules_text()))' "$lock_eng/conveyor/foreman")" ] \
  || { echo "failed --commit was not preserved and resolved (rc $rc): err=$(cat lock2.err) files=$(ls owner-rules.* 2>/dev/null)" >&2; exit 1; }
echo 'ok waiter waits for claim.lock and resolves failed --commit without resending rules'

# Bug caught (#4979 F4 / E3): deliver() ran pending_check/pending_run before waiting on claim.lock in rules-update,
# so an idle wake that turned busy during the lock wait was still sent stale. Uses the real idle-fresh.sh.
rm -rf pending && mkdir pending
rm -f last-wake.txt sent-stop owner-rules-digest owner-rules.sent-* owner-rules.pending.* owner-rules.confirmed-* refused-stops waiter.pid watchers.pid watchers.down idle-busy stale-checked
echo s1 > session
stale_repo=${tmp##*/}
stale_eng=$tmp/stale-engine
mkdir -p "$stale_eng/conveyor/foreman"
cp -a "$here/." "$stale_eng/conveyor/foreman/"
ln -s "$here/../lib" "$stale_eng/conveyor/lib"
cp -a "$here/../pylib" "$stale_eng/conveyor/pylib"
ln -s "$here/../conveyor.sh" "$stale_eng/conveyor/conveyor.sh"
mv "$stale_eng/conveyor/foreman/foreman.sh" "$stale_eng/conveyor/foreman/foreman.real.sh"
cat > "$stale_eng/conveyor/foreman/foreman.sh" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = rules-update ] && [ "${2:-}" = s1 ] && [ -p "$CONVEYOR_FOREMAN_DIR/stale-in-rules" ]; then
  echo in > "$CONVEYOR_FOREMAN_DIR/stale-in-rules"
fi
exec bash "${BASH_SOURCE[0]%/*}/foreman.real.sh" "$@"
SH
chmod +x "$stale_eng/conveyor/foreman/foreman.sh"
export CONVEYOR_FOREMAN_ASK='case "${CONVEYOR_CMD:-}" in snapshot*) if [ -e "$CONVEYOR_FOREMAN_DIR/idle-busy" ]; then echo busy > "$CONVEYOR_FOREMAN_DIR/stale-checked"; printf "{\"belt\":[],\"queue\":{\"next\":[1]},\"controlNewer\":false,\"recordsNewer\":false}\n"; else echo idle > "$CONVEYOR_FOREMAN_DIR/stale-checked"; printf "{\"belt\":[],\"queue\":{\"next\":[]},\"controlNewer\":false,\"recordsNewer\":false}\n"; fi ;; *) exit 1 ;; esac'
mkfifo stale-in-rules
printf 'Conveyor: %s: idle\n%s: Conveyor is idle: nothing in flight and nothing to pick\n' "$stale_repo" "$stale_repo" > pending/1.wake
export WATCH='kill "$CONVEYOR_FOREMAN_SESSION_PID"'
sleep 60 & ssess=$! # sleep: stand-in session for stale wake after claim.lock wait
trap 'kill "$ssess" 2>/dev/null || :; rm -rf "$tmp"' EXIT
exec 6>>claim.lock
flock -x 6
CONVEYOR_FOREMAN_SESSION_PID=$ssess CONVEYOR_MAIN=$tmp CONVEYOR_FOREMAN_DIR=$tmp \
  bash "$stale_eng/conveyor/foreman/waiter.sh" <<<'{"session_id":"s1","stop_hook_active":false}' > /dev/null 2> stale.err &
swaiter=$!
read -r _ < stale-in-rules
rm -f stale-in-rules
touch idle-busy
flock -u 6
exec 6>&-
set +e
wait "$swaiter"
src=$?
set -e
{ read -r hpid _ < waiter.pid && kill "$hpid"; } 2>/dev/null || :
flock -w 5 waiter.lock true || :
kill "$ssess" 2>/dev/null || :
wait "$ssess" || :
trap 'rm -rf "$tmp"' EXIT
pending_left=(owner-rules.pending.*)
[ "$src" = 0 ] && [ "$(cat stale-checked 2>/dev/null || true)" = busy ] && ! grep -q 'Conveyor is idle' stale.err \
  && [ ! -e pending/1.wake ] && [ ! -e "${pending_left[0]}" ] \
  || { echo "stale idle wake was sent after claim.lock wait (rc $src, checked=$(cat stale-checked 2>/dev/null || true), err=$(cat stale.err), pending=${pending_left[*]})" >&2; exit 1; }
echo 'ok waiter rechecks wake freshness after waiting on claim.lock'

# Bug caught (#4979 E2): deliver() returned early when pending/ held only a .later file held back by idle_fresh.py,
# so the idle wake never reached pending_check to be restored and delivered on the next Stop.
rm -rf pending && mkdir pending
rm -f last-wake.txt sent-stop owner-rules-digest owner-rules.sent-* owner-rules.pending.* owner-rules.confirmed-* refused-stops waiter.pid watchers.pid watchers.down idle-busy stale-checked
printf 'Conveyor: %s: idle\n%s: Conveyor is idle: nothing in flight and nothing to pick\n' "$stale_repo" "$stale_repo" > pending/1.later
sleep 60 & lsess_lat=$! # sleep: stand-in session for .later wake delivery
trap 'kill "$lsess_lat" 2>/dev/null || :; rm -rf "$tmp"' EXIT
set +e
CONVEYOR_FOREMAN_SESSION_PID=$lsess_lat CONVEYOR_MAIN=$tmp CONVEYOR_FOREMAN_DIR=$tmp \
  bash "$stale_eng/conveyor/foreman/waiter.sh" <<<'{"session_id":"s1","stop_hook_active":false}' > /dev/null 2> later.err
lrc_lat=$?
set -e
{ read -r hpid _ < waiter.pid && kill "$hpid"; } 2>/dev/null || :
flock -w 5 waiter.lock true || :
kill "$lsess_lat" 2>/dev/null || :
wait "$lsess_lat" || :
trap 'rm -rf "$tmp"' EXIT
unset CONVEYOR_FOREMAN_ASK
[ "$lrc_lat" = 2 ] && [ "$(cat stale-checked 2>/dev/null || true)" = idle ] && grep -q 'Conveyor is idle' later.err \
  && [ ! -e pending/1.later ] && [ -e "pending/1.wake.sent-s1.$lsess_lat" ] \
  || { echo "pending .later idle wake was skipped (rc $lrc_lat, checked=$(cat stale-checked 2>/dev/null || true), err=$(cat later.err), pending=$(ls pending 2>/dev/null))" >&2; exit 1; }
echo 'ok waiter delivers idle wake held back in .later'

# Bug caught (#4979 F2): when a legacy #4979 record names a wake that failed to reach stderr (never dropped),
# the next Stop must not commit the digest; when the wake was accepted and dropped, it must commit.
rm -rf pending && mkdir pending
rm -f last-wake.txt sent-stop owner-rules-digest owner-rules.sent-* owner-rules.confirmed-* refused-stops waiter.pid watchers.pid watchers.down
printf '# Owner rules A\n' > "$lock_eng/conveyor/foreman/owner-rules.md"
PYTHONPATH="$lock_eng/conveyor" python3 -S -c '
import sys
from pylib.foreman import common, context
common.FHERE, common.FD, common.MARK = sys.argv[1], sys.argv[2], sys.argv[2] + "/session"
context.record_owner_rules("s1", context.owner_rules_text())
' "$lock_eng/conveyor/foreman" "$tmp"
digest_a=$(<owner-rules-digest)
printf '# Owner rules B\n' > "$lock_eng/conveyor/foreman/owner-rules.md"
digest_b="s1 $(PYTHONPATH="$lock_eng/conveyor" python3 -S -c 'import sys; from pylib.foreman import common, context; common.FHERE=sys.argv[1]; print(context.owner_rules_digest(context.owner_rules_text()))' "$lock_eng/conveyor/foreman")"
export WATCH='kill "$CONVEYOR_FOREMAN_SESSION_PID"'
sleep 60 & lsess2=$! # sleep: stand-in session for legacy Stop commit check
trap 'kill "$lsess2" 2>/dev/null || :; rm -rf "$tmp"' EXIT
# Failed stderr (1.wake still in pending, not .sent-*): Stop must not commit B, must resend B with wake 1.
printf 'legacy wake 1\n' > pending/1.wake
CONVEYOR_FOREMAN_DIR="$tmp" CONVEYOR_FOREMAN_SESSION_PID=$lsess2 bash "$lock_eng/conveyor/foreman/foreman.real.sh" rules-update s1 > /dev/null
[ "$(<owner-rules-digest)" = "$digest_a" ] && [ -f "owner-rules.sent-s1.$lsess2" ] \
  || { echo "legacy rules-update did not write sent record while keeping digest A" >&2; exit 1; }
set +e
CONVEYOR_FOREMAN_SESSION_PID=$lsess2 CONVEYOR_MAIN=$tmp CONVEYOR_FOREMAN_DIR=$tmp \
  bash "$lock_eng/conveyor/foreman/waiter.sh" <<<'{"session_id":"s1","stop_hook_active":false}' > /dev/null 2> leg1.err
lrc1=$?
set -e
{ read -r hpid _ < waiter.pid && kill "$hpid"; } 2>/dev/null || :
flock -w 5 waiter.lock true || :
[ "$lrc1" = 2 ] && grep -q '^# Owner rules B$' leg1.err \
  || { echo "failed legacy wake skipped resending B (rc $lrc1): $(cat leg1.err)" >&2; exit 1; }
# Reset to A, simulate accepted legacy wake (2.wake moved to .sent-*): Stop must commit B without resending.
rm -rf pending && mkdir pending
rm -f owner-rules.sent-* owner-rules.confirmed-*
printf '%s\n' "$digest_a" > owner-rules-digest
printf 'legacy wake 2\n' > pending/2.wake
CONVEYOR_FOREMAN_DIR="$tmp" CONVEYOR_FOREMAN_SESSION_PID=$lsess2 bash "$lock_eng/conveyor/foreman/foreman.real.sh" rules-update s1 > /dev/null
mv -f pending/2.wake "pending/2.wake.sent-s1.$lsess2"
printf 'k-leg\n' > sent-stop
set +e
CONVEYOR_FOREMAN_SESSION_PID=$lsess2 CONVEYOR_MAIN=$tmp CONVEYOR_FOREMAN_DIR=$tmp \
  bash "$lock_eng/conveyor/foreman/waiter.sh" <<<'{"session_id":"s1","stop_hook_active":false}' > /dev/null 2> leg2.err
lrc2=$?
set -e
{ read -r hpid _ < waiter.pid && kill "$hpid"; } 2>/dev/null || :
flock -w 5 waiter.lock true || :
kill "$lsess2" 2>/dev/null || :
wait "$lsess2" || :
trap 'rm -rf "$tmp"' EXIT
[ "$lrc2" = 0 ] && [ "$(<owner-rules-digest)" = "$digest_b" ] && ! grep -q 'Owner rules' leg2.err \
  || { echo "accepted legacy wake was not committed on next Stop (rc $lrc2, digest=$(<owner-rules-digest)): $(cat leg2.err)" >&2; exit 1; }
echo 'ok Stop handles legacy rules-update sent records accurately'

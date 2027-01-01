#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Tests for hooks/term-state.sh: fast-path socket guards, detail allowlist, tmux option writes, clear,
# term_tmux_bin() fallback resolution, failure suppression, and claude <event> mapping.
set -euo pipefail

script=$(cd "${BASH_SOURCE[0]%/*}" && pwd)/term-state.sh
# shellcheck source=.conveyor/tests/loadlimit-helper.sh
. "${script%/*}/../.conveyor/tests/loadlimit-helper.sh" # loadlimit: a time limit scaled by the run's load factor
# shellcheck source=.claude/scripts/__tests__/socket_fixture.sh
. "${script%/*}/../.claude/scripts/__tests__/socket_fixture.sh"
socket_test_dirs '/conveyor-term/foreign.sock'
trap socket_finish EXIT

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
eq() { [ "$1" = "$2" ] || fail "$3: got [$1], want [$2]"; }

# Create a real AF_UNIX listening socket path inside $T.
make_sock() {
  mkdir -p "${1%/*}"
  python3 -S -c 'import os, socket, sys; p = sys.argv[1]; os.path.exists(p) and os.unlink(p); s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.bind(p); s.close()' "$1"
}

mkdir -p "$T/bin" "$T/spy" "$T/alt" "$T/conveyor-term" "$T/other"
ct_sock=$T/conveyor-term/tmux.sock
other_sock=$T/other/tmux.sock
alt_sock=$T/alt/custom.sock
make_sock "$ct_sock"
make_sock "$other_sock"
make_sock "$alt_sock"
ln -s "$ct_sock" "$T/conveyor-term/link.sock"
: > "$T/conveyor-term/regular.sock"

# Spy jq and tmux record invocations and never run writes when guards should short-circuit.
cat > "$T/spy/jq" <<EOF
#!/usr/bin/env bash
echo "jq \$*" >> "$T/spy.log"
exec "$(command -v jq)" "\$@"
EOF
cat > "$T/spy/tmux" <<EOF
#!/usr/bin/env bash
echo "tmux \$*" >> "$T/spy.log"
exit 0
EOF
chmod +x "$T/spy/jq" "$T/spy/tmux"

tmux_stub=${script%/*}/term-state-tmux.helpers.sh
export TERM_STATE_TEST_OPTS="$T/opts" TERM_STATE_TEST_LOG="$T/tmux.log"

cat > "$T/bin/tmux-fail" <<'EOF'
#!/usr/bin/env bash
echo "loud stdout"
echo "loud stderr" >&2
exit 1
EOF
chmod +x "$T/bin/tmux-fail"

cat > "$T/bin/tmux-path" <<EOF
#!/usr/bin/env bash
printf 'PATH_TMUX:%s\n' "\$*" >> "$T/path.log"
EOF
chmod +x "$T/bin/tmux-path"

reset_logs() { rm -f "$T/spy.log" "$T/tmux.log" "$T/path.log"; }
reset_opts() { rm -rf "$T/opts"; }
opt_get() { [ -f "$T/opts/$1" ] && cat "$T/opts/$1" || printf ''; }

# Bug caught: hooks running outside conveyor-term (or with unsafe socket paths) must exit 0 with zero jq/tmux spawns.
reset_logs
env -u TMUX -u CONVEYOR_TERM -u CONVEYOR_TERM_SOCKET TMUX_PANE=%1 PATH="$T/spy:$PATH" \
  bash "$script" set working "ignored"
env -u CONVEYOR_TERM -u CONVEYOR_TERM_SOCKET TMUX="$ct_sock,123,0" TMUX_PANE='' PATH="$T/spy:$PATH" \
  bash "$script" set working "ignored"
env -u CONVEYOR_TERM -u CONVEYOR_TERM_SOCKET TMUX="$other_sock,123,0" TMUX_PANE=%1 PATH="$T/spy:$PATH" \
  bash "$script" set working "ignored"
env -u CONVEYOR_TERM -u CONVEYOR_TERM_SOCKET TMUX="relative/conveyor-term/tmux.sock,1,0" TMUX_PANE=%1 PATH="$T/spy:$PATH" \
  bash "$script" set working "ignored"
env -u CONVEYOR_TERM -u CONVEYOR_TERM_SOCKET TMUX="$T/conveyor-term/../conveyor-term/tmux.sock,1,0" TMUX_PANE=%1 PATH="$T/spy:$PATH" \
  bash "$script" set working "ignored"
env -u CONVEYOR_TERM -u CONVEYOR_TERM_SOCKET TMUX="$T/conveyor-term/link.sock,1,0" TMUX_PANE=%1 PATH="$T/spy:$PATH" \
  bash "$script" set working "ignored"
env -u CONVEYOR_TERM -u CONVEYOR_TERM_SOCKET TMUX="$T/conveyor-term/regular.sock,1,0" TMUX_PANE=%1 PATH="$T/spy:$PATH" \
  bash "$script" set working "ignored"
env -u CONVEYOR_TERM_SOCKET CONVEYOR_TERM=1 TMUX="$T/conveyor-term/link.sock,1,0" TMUX_PANE=%1 PATH="$T/spy:$PATH" \
  bash "$script" set working "ignored"
env -u CONVEYOR_TERM_SOCKET CONVEYOR_TERM=1 TMUX="$T/conveyor-term/regular.sock,1,0" TMUX_PANE=%1 PATH="$T/spy:$PATH" \
  bash "$script" set working "ignored"
env -u CONVEYOR_TERM TMUX="$other_sock,1,0" CONVEYOR_TERM_SOCKET="$alt_sock" TMUX_PANE=%1 PATH="$T/spy:$PATH" \
  bash "$script" claude SessionStart <<<'{"session_id":"s"}'
env -u CONVEYOR_TERM -u CONVEYOR_TERM_SOCKET TMUX="$other_sock,1,0" TMUX_PANE=%1 PATH="$T/spy:$PATH" \
  bash "$script" claude SessionStart <<<'{"session_id":"s"}'
env -u CONVEYOR_TERM -u CONVEYOR_TERM_SOCKET TMUX="$T/conveyor-term/missing.sock,1,0" TMUX_PANE=%1 PATH="$T/spy:$PATH" \
  bash "$script" set working "missing"
[ ! -e "$T/spy.log" ] || fail "guard spawned jq/tmux: $(cat "$T/spy.log")"

# /tmp/ct-<name>/tmux.sock must reject nested subpaths like /tmp/ct-foo/sub/tmux.sock.
ct_nested=$SOCKET_FIXTURE/sub/tmux.sock
make_sock "$ct_nested"
env -u CONVEYOR_TERM -u CONVEYOR_TERM_SOCKET TMUX="$ct_nested,1,0" TMUX_PANE=%1 PATH="$T/spy:$PATH" \
  bash "$script" set working "nested"
[ ! -e "$T/spy.log" ] || fail "nested /tmp/ct-*/sub/tmux.sock was allowed: $(cat "$T/spy.log")"
ct_single=$SOCKET_FIXTURE/tmux.sock
make_sock "$ct_single"
CONVEYOR_TERM_TMUX_BIN="$tmux_stub" env -u CONVEYOR_TERM -u CONVEYOR_TERM_SOCKET TMUX="$ct_single,7,0" TMUX_PANE=%2 \
  bash "$script" set idle
[ -s "$T/tmux.log" ] || fail "single-segment /tmp/ct-*/tmux.sock was refused"

# Bug caught: wrong-owner sockets must be rejected when not owned by the current user.
# Non-root cannot chown temp sockets in $TMPDIR; run the real [ -O ] check when UID is 0.
if [ "$(id -u)" -eq 0 ]; then
  foreign_sock=$T/conveyor-term/foreign.sock
  make_sock "$foreign_sock"
  chown 65534 "$foreign_sock"
  reset_logs
  env -u CONVEYOR_TERM -u CONVEYOR_TERM_SOCKET TMUX="$foreign_sock,1,0" TMUX_PANE=%1 PATH="$T/spy:$PATH" \
    bash "$script" set working "foreign"
  [ ! -e "$T/spy.log" ] || fail "foreign-owned socket was allowed: $(cat "$T/spy.log")"
fi

# Bug caught: set must write pane-scoped (-p) @conveyor_agent_* options in ONE tmux -N -S "$sock" call targeting -t "$TMUX_PANE".
reset_logs
CONVEYOR_TERM_TMUX_BIN="$tmux_stub" env -u CONVEYOR_TERM -u CONVEYOR_TERM_SOCKET TMUX="$ct_sock,42,0" TMUX_PANE=%9 \
  bash "$script" set waiting "question"
calls=$(grep -c '^CALL$' "$T/tmux.log")
eq "$calls" "1" "set runs exactly one tmux call"
log=$(cat "$T/tmux.log")
want=$'CALL\nTMUX=<unset>\nARG:-N\nARG:-S\nARG:'"$ct_sock"$'\nARG:set-option\nARG:-p\nARG:-t\nARG:%9\nARG:@conveyor_agent_state\nARG:waiting\nARG:;\nARG:set-option\nARG:-p\nARG:-t\nARG:%9\nARG:@conveyor_agent_detail\nARG:question\nARG:;\nARG:set-option\nARG:-p\nARG:-t\nARG:%9\nARG:@conveyor_agent_at\n'
[[ $log == "$want"* ]] || fail "unexpected tmux argv for set: $log"
at=$(sed -n 's/^ARG:\([0-9][0-9]*\)$/\1/p' "$T/tmux.log" | tail -n 1)
[[ $at =~ ^[0-9]{10,}$ ]] || fail "missing epoch timestamp in @conveyor_agent_at: $log"

# Bug caught: CONVEYOR_TERM=1 alone (or with mismatched CONVEYOR_TERM_SOCKET) must not allow custom sockets,
# while exact CONVEYOR_TERM_SOCKET matches allow custom owned sockets.
reset_logs
CONVEYOR_TERM=1 CONVEYOR_TERM_TMUX_BIN="$tmux_stub" env -u CONVEYOR_TERM_SOCKET TMUX="$alt_sock,1,0" TMUX_PANE=%3 \
  PATH="$T/spy:$PATH" bash "$script" set working
[ ! -e "$T/spy.log" ] || fail "CONVEYOR_TERM=1 alone bypassed socket check: $(cat "$T/spy.log")"
CONVEYOR_TERM=1 CONVEYOR_TERM_SOCKET="$alt_sock" CONVEYOR_TERM_TMUX_BIN="$tmux_stub" TMUX="$other_sock,1,0" TMUX_PANE=%3 \
  PATH="$T/spy:$PATH" bash "$script" set working
[ ! -e "$T/spy.log" ] || fail "CONVEYOR_TERM=1 with mismatched CONVEYOR_TERM_SOCKET wrote: $(cat "$T/spy.log")"
reset_logs
CONVEYOR_TERM_SOCKET="$alt_sock" CONVEYOR_TERM_TMUX_BIN="$tmux_stub" env -u CONVEYOR_TERM TMUX="$alt_sock,1,0" TMUX_PANE=%3 \
  bash "$script" set idle
eq "$(grep -c '^CALL$' "$T/tmux.log")" "1" "CONVEYOR_TERM_SOCKET writes to exact matching socket"

# Bug caught (#4015 D2): a personal tmux server inheriting CONVEYOR_TERM=1 and CONVEYOR_TERM_SOCKET
# must receive no @conveyor_* option when term-state.sh runs inside one of its panes.
if real_tmux=$(command -v tmux 2>/dev/null); then
  personal_sock=$T/personal/tmux.sock
  fifo=$T/personal.fifo
  mkdir -p "$T/personal"
  mkfifo "$fifo"
  trap 'env -u TMUX "$real_tmux" -N -S "$personal_sock" kill-server >/dev/null 2>&1 || true; socket_finish' EXIT
  env -u TMUX CONVEYOR_TERM=1 CONVEYOR_TERM_SOCKET="$alt_sock" CONVEYOR_TERM_TMUX_BIN="$real_tmux" \
    "$real_tmux" -S "$personal_sock" -f /dev/null start-server \; \
    set-option -s exit-empty off \; set-option -gw remain-on-exit on \; \
    new-session -d -s personal \
    "bash -c 'bash \"\$1\" set waiting permission; printf \"%s|%s|%s|%s\\n\" \"\${CONVEYOR_TERM:-}\" \"\${CONVEYOR_TERM_SOCKET:-}\" \"\${TMUX%%,*}\" \"\${TMUX_PANE:-}\" > \"\$2\"' _ '$script' '$fifo'" \
    || fail "could not start personal tmux server"
  IFS='|' read -r got_ct got_cts got_tmux_sock got_pane < <(timeout "$(loadlimit 10)" cat "$fifo") \
    || fail "personal tmux pane did not finish"
  eq "$got_ct" "1" "personal pane inherited CONVEYOR_TERM=1"
  eq "$got_cts" "$alt_sock" "personal pane inherited CONVEYOR_TERM_SOCKET"
  eq "$got_tmux_sock" "$personal_sock" "personal pane TMUX points at personal server"
  [ -n "$got_pane" ] || fail "personal pane had empty TMUX_PANE"
  # Confirm server stayed alive so show-options reads live state rather than failing on an exited server.
  env -u TMUX "$real_tmux" -N -S "$personal_sock" display-message -p '#{pid}' >/dev/null \
    || fail "personal tmux server exited before options were inspected"
  pane_opts=$(env -u TMUX "$real_tmux" -N -S "$personal_sock" show-options -t "$got_pane") \
    || fail "could not read personal pane options"
  global_opts=$(env -u TMUX "$real_tmux" -N -S "$personal_sock" show-options -g) \
    || fail "could not read personal global options"
  server_opts=$(env -u TMUX "$real_tmux" -N -S "$personal_sock" show-options -s) \
    || fail "could not read personal server options"
  for scope_opts in "$pane_opts" "$global_opts" "$server_opts"; do
    case $scope_opts in
      *@conveyor_*) fail "personal tmux server received @conveyor_* option: $scope_opts" ;;
    esac
  done
  env -u TMUX "$real_tmux" -N -S "$personal_sock" kill-server >/dev/null 2>&1 || true
fi

# Bug caught (#4015 D5): detail must use the fixed allowlist (permission, question, auth);
# any unknown word, whitespace, newline, or control junk must be written as empty string.
for allowed_d in permission question auth; do
  reset_logs
  CONVEYOR_TERM_TMUX_BIN="$tmux_stub" env -u CONVEYOR_TERM TMUX="$ct_sock,1,0" TMUX_PANE=%1 \
    bash "$script" set waiting "$allowed_d"
  got_detail=$(awk '/^ARG:@conveyor_agent_detail$/{getline; sub(/^ARG:/,""); print}' "$T/tmux.log")
  eq "$got_detail" "$allowed_d" "allowlisted detail '$allowed_d' preserved"
done
for bad_d in "unknown" "perm" "PERMISSION" "permission " $'permission\n' $' \x07\u200b\u202e\t ' ""; do
  reset_logs
  CONVEYOR_TERM_TMUX_BIN="$tmux_stub" env -u CONVEYOR_TERM TMUX="$ct_sock,1,0" TMUX_PANE=%1 \
    bash "$script" set waiting "$bad_d"
  got_detail=$(awk '/^ARG:@conveyor_agent_detail$/{getline; sub(/^ARG:/,""); print}' "$T/tmux.log")
  eq "$got_detail" "" "non-allowlisted detail written as empty"
done

# Bug caught: clear must unset all nine pane-scoped activity options in one tmux call.
reset_logs
CONVEYOR_TERM_TMUX_BIN="$tmux_stub" env -u CONVEYOR_TERM TMUX="$ct_sock,1,0" TMUX_PANE=%4 \
  bash "$script" clear >/dev/null 2>&1 || true
[ ! -e "$T/tmux.log" ] || fail "unknown mode 'clear' wrote options"
CONVEYOR_TERM_TMUX_BIN="$tmux_stub" env -u CONVEYOR_TERM TMUX="$ct_sock,1,0" TMUX_PANE=%4 \
  bash "$script" set clear
eq "$(grep -c '^CALL$' "$T/tmux.log")" "1" "set clear runs exactly one tmux call"
want_clear=$'CALL\nTMUX=<unset>\nARG:-N\nARG:-S\nARG:'"$ct_sock"$'\nARG:set-option\nARG:-p\nARG:-u\nARG:-t\nARG:%4\nARG:@conveyor_agent_state\nARG:;\nARG:set-option\nARG:-p\nARG:-u\nARG:-t\nARG:%4\nARG:@conveyor_agent_detail\nARG:;\nARG:set-option\nARG:-p\nARG:-u\nARG:-t\nARG:%4\nARG:@conveyor_agent_at\nARG:;\nARG:set-option\nARG:-p\nARG:-u\nARG:-t\nARG:%4\nARG:@conveyor_agent_session\nARG:;\nARG:set-option\nARG:-p\nARG:-u\nARG:-t\nARG:%4\nARG:@conveyor_agent_done_at\nARG:;\nARG:set-option\nARG:-p\nARG:-u\nARG:-t\nARG:%4\nARG:@conveyor_agent_last_done_at\nARG:;\nARG:set-option\nARG:-p\nARG:-u\nARG:-t\nARG:%4\nARG:@conveyor_agent_note\nARG:;\nARG:set-option\nARG:-p\nARG:-u\nARG:-t\nARG:%4\nARG:@conveyor_agent_transcript\nARG:;\nARG:set-option\nARG:-p\nARG:-u\nARG:-t\nARG:%4\nARG:@conveyor_agent_prompt\nEND'
eq "$(cat "$T/tmux.log")" "$want_clear" "set clear unsets all nine pane-scoped activity options"

# Bug caught: tmux failure must exit 0 with stdout and stderr suppressed.
out=$(CONVEYOR_TERM_TMUX_BIN="$T/bin/tmux-fail" env -u CONVEYOR_TERM TMUX="$ct_sock,1,0" TMUX_PANE=%1 \
  bash "$script" set working "x" 2>&1) || fail "non-zero exit on tmux failure"
eq "$out" "" "stdout/stderr suppressed on tmux failure"
out=$(CONVEYOR_TERM_TMUX_BIN="$T/bin/no-such-tmux" env -u CONVEYOR_TERM TMUX="$ct_sock,1,0" TMUX_PANE=%1 \
  bash "$script" set working "x" 2>&1) || fail "non-zero exit on invalid CONVEYOR_TERM_TMUX_BIN"
eq "$out" "" "stdout/stderr suppressed on invalid CONVEYOR_TERM_TMUX_BIN"

# Bug caught: resolve_tmux must fall back to PATH tmux when CONVEYOR_TERM_TMUX_BIN is unset.
reset_logs
mv "$T/bin/tmux-path" "$T/bin/tmux-p"
mkdir -p "$T/pathbin"
ln -s "$T/bin/tmux-p" "$T/pathbin/tmux"
env -u CONVEYOR_TERM_TMUX_BIN -u CONVEYOR_TERM TMUX="$ct_sock,1,0" TMUX_PANE=%1 PATH="$T/pathbin:$PATH" \
  bash "$script" set idle
[ -s "$T/path.log" ] || fail "did not fall back to PATH tmux"

# Bug caught: claude mode mappings and subagent filtering.
claude_expect() {
  local event=$1 payload=$2 want_s=$3 want_d=$4 got_s got_d
  reset_logs
  reset_opts
  CONVEYOR_TERM_TMUX_BIN="$tmux_stub" env -u CONVEYOR_TERM TMUX="$ct_sock,1,0" TMUX_PANE=%7 \
    bash "$script" claude "$event" <<<"$payload"
  if [ -z "$want_s" ]; then
    [ ! -e "$T/tmux.log" ] || fail "claude $event unexpectedly wrote: $(cat "$T/tmux.log")"
    return 0
  fi
  eq "$(grep -c '^CALL$' "$T/tmux.log")" "1" "claude $event writes once"
  got_s=$(awk '/^ARG:@conveyor_agent_state$/{getline; sub(/^ARG:/,""); print}' "$T/tmux.log")
  got_d=$(awk '/^ARG:@conveyor_agent_detail$/{getline; sub(/^ARG:/,""); print}' "$T/tmux.log")
  eq "$got_s" "$want_s" "claude $event state"
  eq "$got_d" "$want_d" "claude $event detail"
}
claude_expect SessionStart '{}' idle ''
claude_expect UserPromptSubmit '{}' working ''
claude_expect PreToolUse '{"tool_name":"AskUserQuestion"}' waiting question
claude_expect PreToolUse '{"tool_name":"Bash"}' working ''
claude_expect PostToolUse '{"tool_name":"Bash"}' working ''
claude_expect PostToolUseFailure '{"tool_name":"Bash"}' working ''
claude_expect PermissionRequest '{}' waiting permission
claude_expect Notification '{"notification_type":"permission_prompt"}' waiting permission
claude_expect Notification '{"notification_type":"elicitation_dialog"}' waiting question
claude_expect Notification '{"notification_type":"idle_prompt"}' idle ''
claude_expect Notification '{"notification_type":"other"}' '' ''
claude_expect Stop '{}' idle ''
# Bug caught (#4505): Stop after working must write done and @conveyor_agent_done_at, and note must strip ANSI/bidi/control and cap at 80 bytes.
reset_logs
reset_opts
CONVEYOR_TERM_TMUX_BIN="$tmux_stub" env -u CONVEYOR_TERM TMUX="$ct_sock,1,0" TMUX_PANE=%7 \
  bash "$script" claude PreToolUse <<<"$(jq -cn --arg cmd $'\x1b[31mgit\u202e push\norigin main \u200b'"$(printf 'x%.0s' {1..90})" '{session_id:"s-done",tool_name:"Bash",tool_input:{command:$cmd}}')"
eq "$(opt_get @conveyor_agent_state)" "working" "PreToolUse sets working"
got_note=$(opt_get @conveyor_agent_note)
[[ $got_note == "Bash: git push origin main "* ]] || fail "unexpected sanitized note: [$got_note]"
[ "$(LC_ALL=C printf '%s' "$got_note" | wc -c)" -le 80 ] || fail "note exceeded 80 bytes: [$got_note]"
reset_logs
CONVEYOR_TERM_TMUX_BIN="$tmux_stub" env -u CONVEYOR_TERM TMUX="$ct_sock,1,0" TMUX_PANE=%7 \
  bash "$script" claude Stop <<<'{"session_id":"s-done"}'
eq "$(opt_get @conveyor_agent_state)" "done" "Stop after working sets done"
[[ $(opt_get @conveyor_agent_done_at) =~ ^[0-9]{10,}$ ]] || fail "Stop after working missing @conveyor_agent_done_at"
# Bug caught (#4762): idle_prompt erased the end of the turn, so the unread mark went before the owner opened the session.
printf '1700000000\n' > "$T/opts/@conveyor_agent_done_at"
CONVEYOR_TERM_TMUX_BIN="$tmux_stub" env -u CONVEYOR_TERM TMUX="$ct_sock,1,0" TMUX_PANE=%7 \
  bash "$script" claude Notification <<<'{"session_id":"s-done","notification_type":"idle_prompt"}'
eq "$(opt_get @conveyor_agent_state)" "idle" "idle_prompt after a finished turn sets idle"
eq "$(opt_get @conveyor_agent_done_at)" "1700000000" "idle_prompt after a finished turn keeps its end"
# Bug caught (#4762): a new prompt or session erased the end of the last turn, so its unread mark went before the owner
# opened the session. done_at is empty then, so a wait for done does not match the turn before.
last_done=$(opt_get @conveyor_agent_last_done_at)
[[ $last_done =~ ^[0-9]{10,}$ ]] || fail "Stop after working missing @conveyor_agent_last_done_at"
for event in UserPromptSubmit SessionStart; do
  printf '%s\n' "$last_done" > "$T/opts/@conveyor_agent_done_at"
  CONVEYOR_TERM_TMUX_BIN="$tmux_stub" env -u CONVEYOR_TERM TMUX="$ct_sock,1,0" TMUX_PANE=%7 \
    bash "$script" claude "$event" <<<'{"session_id":"s-done"}'
  eq "$(opt_get @conveyor_agent_done_at)" "" "$event empties the end of the turn just finished"
  eq "$(opt_get @conveyor_agent_last_done_at)" "$last_done" "$event keeps the end of the last turn"
done
claude_expect SessionStart '{"agent_id":null,"parent_session_id":""}' idle ''
claude_expect PreToolUse '{"tool_name":"AskUserQuestion","agent_id":"sub-1"}' '' ''
claude_expect Stop '{"parent_session_id":"parent-1"}' '' ''
claude_expect Stop 'not-json' '' ''

# Bug caught (#4015 D1): owning session in @conveyor_agent_session must block subagent, other-session,
# missing-session, and headless claude -p/--print writes across every Claude event while allowing
# mid-session adoption when unset, clear removal, scoped clear, and Foreman REPL writes without a session ID.
run_ts() {
  CONVEYOR_TERM_TMUX_BIN="$tmux_stub" env -u CONVEYOR_TERM TMUX="$ct_sock,1,0" TMUX_PANE=%7 \
    bash "$script" "$@"
}
assert_parent_unchanged() {
  local label=$1
  [ ! -e "$T/tmux.log" ] || fail "$label unexpectedly wrote tmux state: $(cat "$T/tmux.log")"
  eq "$(opt_get @conveyor_agent_state)" "waiting" "$label kept state"
  eq "$(opt_get @conveyor_agent_detail)" "question" "$label kept detail"
  eq "$(opt_get @conveyor_agent_session)" "parent-1" "$label kept owner"
}

reset_logs
reset_opts
run_ts claude SessionStart <<<'{"session_id":"parent-1"}'
eq "$(opt_get @conveyor_agent_state)" "idle" "claude SessionStart sets idle"
eq "$(opt_get @conveyor_agent_session)" "parent-1" "claude SessionStart saves owner"
reset_logs
run_ts claude PreToolUse <<<'{"session_id":"parent-1","tool_name":"AskUserQuestion"}'
eq "$(opt_get @conveyor_agent_state)" "waiting" "parent AskUserQuestion sets waiting"
eq "$(opt_get @conveyor_agent_detail)" "question" "parent AskUserQuestion sets detail"
eq "$(opt_get @conveyor_agent_session)" "parent-1" "parent AskUserQuestion keeps owner"

for ev_pl in \
  'SessionStart:{"source":"startup"}' \
  'UserPromptSubmit:{}' \
  'PreToolUse:{"tool_name":"Bash"}' \
  'PreToolUse:{"tool_name":"AskUserQuestion"}' \
  'PostToolUse:{"tool_name":"Bash"}' \
  'PostToolUseFailure:{"tool_name":"Bash"}' \
  'PermissionRequest:{}' \
  'Notification:{"notification_type":"permission_prompt"}' \
  'Notification:{"notification_type":"elicitation_dialog"}' \
  'Notification:{"notification_type":"idle_prompt"}' \
  'Stop:{}'; do
  ev=${ev_pl%%:*}
  base=${ev_pl#*:}
  reset_logs
  run_ts claude "$ev" <<<"$(jq -c '. + {session_id:"sub-1",agent_id:"a-1"}' <<<"$base")"
  assert_parent_unchanged "claude-agent_id-$ev"
  reset_logs
  run_ts claude "$ev" <<<"$(jq -c '. + {session_id:"sub-1",parent_session_id:"parent-1"}' <<<"$base")"
  assert_parent_unchanged "claude-parent_session_id-$ev"
  if [ "$ev" = SessionStart ]; then
    reset_logs
    run_ts claude "$ev" <<<"$(jq -c '. + {session_id:"sub-1",source:"subagent"}' <<<"$base")"
    assert_parent_unchanged "claude-source-subagent-$ev"
  else
    reset_logs
    run_ts claude "$ev" <<<"$(jq -c '. + {session_id:"other-1"}' <<<"$base")"
    assert_parent_unchanged "claude-other-session-$ev"
    reset_logs
    run_ts claude "$ev" <<<"$base"
    assert_parent_unchanged "claude-missing-session-$ev"
  fi
done

# Stub ps reports headless claude -p/--print and interactive claude command lines.
mkdir -p "$T/psbin"
cat > "$T/psbin/ps" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "${TEST_PS_LINE:-1 pts/1 bash}"
EOF
chmod +x "$T/psbin/ps"

for ps_line in '1 pts/1 /bin/claude -p hi' '1 pts/1 claude --print hi' '1 pts/1 claude --model opus -p hi'; do
  for ev_pl in \
    'SessionStart:{"session_id":"headless-1","source":"startup"}' \
    'UserPromptSubmit:{"session_id":"headless-1"}' \
    'PreToolUse:{"session_id":"headless-1","tool_name":"Bash"}' \
    'PostToolUse:{"session_id":"headless-1","tool_name":"Bash"}' \
    'PostToolUseFailure:{"session_id":"headless-1","tool_name":"Bash"}' \
    'PermissionRequest:{"session_id":"headless-1"}' \
    'Notification:{"session_id":"headless-1","notification_type":"permission_prompt"}' \
    'Stop:{"session_id":"headless-1"}'; do
    ev=${ev_pl%%:*}
    pl=${ev_pl#*:}
    reset_logs
    PATH="$T/psbin:$PATH" TEST_PS_LINE="$ps_line" CONVEYOR_FOREMAN_SESSION_PID=99999 \
      run_ts claude "$ev" <<<"$pl"
    assert_parent_unchanged "claude-headless-$ev-$ps_line"
  done
done

# Interactive claude with a positional mentioning -p or -r <id> is not rejected as headless.
reset_logs
PATH="$T/psbin:$PATH" TEST_PS_LINE='1 pts/1 claude --model opus -r parent-1' CONVEYOR_FOREMAN_SESSION_PID=99999 \
  run_ts claude UserPromptSubmit <<<'{"session_id":"parent-1"}'
eq "$(opt_get @conveyor_agent_state)" "working" "interactive claude -r allowed"
reset_logs
PATH="$T/psbin:$PATH" TEST_PS_LINE='1 pts/1 claude "fix -p flag"' CONVEYOR_FOREMAN_SESSION_PID=99999 \
  run_ts claude PreToolUse <<<'{"session_id":"parent-1","tool_name":"AskUserQuestion"}'
eq "$(opt_get @conveyor_agent_state)" "waiting" "interactive claude positional -p allowed"

# Bug caught (E1): headless `opencode run` (even with --start) must leave the owning session's state and owner unchanged.
# A shared OpenCode service inherits the pane of the session that started it.
for ps_line in '1 ? opencode service' '1 pts/1 opencode run x' '1 pts/1 /bin/opencode --standalone run x' '1 pts/1 opencode --session oc-1 run x'; do
  for args in '--session oc-1 --start idle' '--session oc-1 working' '--session oc-1 clear'; do
    reset_logs
    # shellcheck disable=SC2086
    PATH="$T/psbin:$PATH" TEST_PS_LINE="$ps_line" CONVEYOR_FOREMAN_SESSION_PID=99999 \
      run_ts set $args
    assert_parent_unchanged "opencode-headless-$ps_line-$args"
  done
done

# Interactive OpenCode sessions (including --continue and --prompt) can still claim the pane.
reset_logs
PATH="$T/psbin:$PATH" TEST_PS_LINE='1 pts/1 opencode --continue' CONVEYOR_FOREMAN_SESSION_PID=99999 \
  run_ts set --session oc-top --start idle
eq "$(opt_get @conveyor_agent_state)" "idle" "interactive opencode --continue writes idle"
eq "$(opt_get @conveyor_agent_session)" "oc-top" "interactive opencode --continue records owner"
reset_logs
PATH="$T/psbin:$PATH" TEST_PS_LINE='1 pts/1 opencode --prompt run tests' CONVEYOR_FOREMAN_SESSION_PID=99999 \
  run_ts set --session oc-top working
eq "$(opt_get @conveyor_agent_state)" "working" "interactive opencode --prompt allowed"
reset_logs
run_ts set --session parent-1 --start waiting question
eq "$(opt_get @conveyor_agent_session)" "parent-1" "restore parent-1 owner"

# Empty --session is rejected and cannot bypass ownership or clear an owned pane.
reset_logs
run_ts set --session "" idle
run_ts set --session "" clear
assert_parent_unchanged "empty-session-flag"

# Scoped clear from another session must leave the owning session intact.
reset_logs
run_ts set --session other-1 working
assert_parent_unchanged "set-other-session"
reset_logs
run_ts set --session other-1 clear
assert_parent_unchanged "clear-other-session"

# Foreman REPL writes without a CLI session ID keep working and preserve @conveyor_agent_session.
reset_logs
run_ts set working
eq "$(opt_get @conveyor_agent_state)" "working" "Foreman REPL write works on owned pane"
eq "$(opt_get @conveyor_agent_session)" "parent-1" "Foreman REPL write preserves owner"

# Qualifying non-SessionStart event adopts owner when @conveyor_agent_session is unset (mid-session install).
reset_logs
run_ts set --session parent-1 clear
eq "$(opt_get @conveyor_agent_state)" "" "scoped clear unsets state"
eq "$(opt_get @conveyor_agent_detail)" "" "scoped clear unsets detail"
eq "$(opt_get @conveyor_agent_at)" "" "scoped clear unsets at"
eq "$(opt_get @conveyor_agent_session)" "" "scoped clear unsets session"
reset_logs
run_ts claude PreToolUse <<<'{"session_id":"mid-1","tool_name":"Bash"}'
eq "$(opt_get @conveyor_agent_state)" "working" "mid-session event writes state"
eq "$(opt_get @conveyor_agent_session)" "mid-1" "mid-session event adopts owner"

# Unscoped clear (Foreman REPL) removes @conveyor_agent_session along with activity options.
reset_logs
run_ts set clear
eq "$(opt_get @conveyor_agent_state)" "" "REPL clear unsets state"
eq "$(opt_get @conveyor_agent_session)" "" "REPL clear unsets session"

# Qualifying SessionStart from a new top-level interactive session replaces @conveyor_agent_session.
reset_logs
run_ts claude SessionStart <<<'{"session_id":"new-top"}'
eq "$(opt_get @conveyor_agent_state)" "idle" "new top-level SessionStart writes idle"
eq "$(opt_get @conveyor_agent_session)" "new-top" "new top-level SessionStart updates owner"

# Bug caught (#4505 E5): trailing ';' in a hook note must be escaped so tmux does not split the batched set-option call.
for raw_semi in ';' 'a;'; do
  reset_logs
  CONVEYOR_TERM_TMUX_BIN="$tmux_stub" env -u CONVEYOR_TERM TMUX="$ct_sock,1,0" TMUX_PANE=%7 \
    bash "$script" set --note "$raw_semi" working
  got_note=$(awk '/^ARG:@conveyor_agent_note$/{getline; sub(/^ARG:/,""); print}' "$T/tmux.log")
  eq "$got_note" "${raw_semi%';'}\;" "escaped trailing semicolon for note '$raw_semi'"
done

# Bug caught: hooks/hooks.json must register term-state.sh claude <event> with timeout 5 on all 8 events
# without disturbing positional Bash PreToolUse guards checked by conveyor/pylib/foreman/actions.py.
hooks_json=$(cd "${BASH_SOURCE[0]%/*}" && pwd)/hooks.json
for ev in SessionStart UserPromptSubmit PreToolUse PostToolUse PostToolUseFailure PermissionRequest Notification Stop; do
  jq -e --arg ev "$ev" '
    [.hooks[$ev][] | select((.matcher // null) == null) | .hooks[]
      | select(.type == "command" and .command == "\"${CLAUDE_PLUGIN_ROOT}\"/hooks/term-state.sh claude \($ev)" and .timeout == 5)]
    | length == 1
  ' "$hooks_json" >/dev/null || fail "hooks/hooks.json missing matcher-less timeout:5 term-state hook for $ev"
done
jq -e '
  (.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[0:5] | map(.command))
  == [
    "CONVEYOR_HOOK=1 \"${CLAUDE_PLUGIN_ROOT}\"/shim.sh conveyor/guards/git-safety.sh",
    "CONVEYOR_HOOK=1 \"${CLAUDE_PLUGIN_ROOT}\"/shim.sh conveyor/guards/bash-guardrails.sh",
    "CONVEYOR_HOOK=1 \"${CLAUDE_PLUGIN_ROOT}\"/shim.sh conveyor/guards/machine-service-guard.sh",
    "CONVEYOR_HOOK=1 \"${CLAUDE_PLUGIN_ROOT}\"/shim.sh conveyor/guards/adversarial-review-gate.sh",
    "CONVEYOR_HOOK=1 \"${CLAUDE_PLUGIN_ROOT}\"/shim.sh conveyor/guards/dependency-addition-guard.sh"
  ]
' "$hooks_json" >/dev/null || fail "hooks/hooks.json PreToolUse Bash guard order changed"

# Bug caught (#4513): @conveyor_agent_transcript must be written under owner checks, reject unsafe paths,
# clear on SessionStart replacement, and Foreman bind/unbind must survive set clear without leaking stale transcripts.
reset_logs
reset_opts
run_ts claude SessionStart <<<'{"session_id":"tr-1","transcript_path":"/tmp/claude/projects/p/tr-1.jsonl"}'
eq "$(opt_get @conveyor_agent_transcript)" "/tmp/claude/projects/p/tr-1.jsonl" "claude SessionStart records transcript"
run_ts claude PreToolUse <<<'{"session_id":"other-1","tool_name":"Bash","transcript_path":"/tmp/evil.jsonl"}'
eq "$(opt_get @conveyor_agent_transcript)" "/tmp/claude/projects/p/tr-1.jsonl" "non-owner cannot overwrite transcript"
run_ts claude PreToolUse <<<'{"session_id":"sub-1","agent_id":"a-1","tool_name":"Bash","transcript_path":"/tmp/sub.jsonl"}'
eq "$(opt_get @conveyor_agent_transcript)" "/tmp/claude/projects/p/tr-1.jsonl" "subagent cannot overwrite transcript"
run_ts claude PreToolUse <<<'{"session_id":"tr-1","tool_name":"Bash","transcript_path":"relative/bad.jsonl"}'
eq "$(opt_get @conveyor_agent_transcript)" "/tmp/claude/projects/p/tr-1.jsonl" "relative transcript ignored"
run_ts claude SessionStart <<<'{"session_id":"tr-2"}'
eq "$(opt_get @conveyor_agent_transcript)" "" "SessionStart replacement clears stale transcript"
run_ts claude SessionStart <<<'{"session_id":"tr-2","transcript_path":"/tmp/claude/projects/p/tr-2.jsonl"}'
eq "$(opt_get @conveyor_agent_transcript)" "/tmp/claude/projects/p/tr-2.jsonl" "tr-2 records transcript"
run_ts bind --session fm-codex-1 --cli codex --foreman-dir /tmp/foreman-dir
eq "$(opt_get @conveyor_foreman_dir)" "/tmp/foreman-dir" "bind sets @conveyor_foreman_dir"
eq "$(opt_get @conveyor_foreman_cli)" "codex" "bind sets @conveyor_foreman_cli"
eq "$(opt_get @conveyor_foreman_session)" "fm-codex-1" "bind sets @conveyor_foreman_session"
eq "$(opt_get @conveyor_agent_session)" "fm-codex-1" "bind sets @conveyor_agent_session"
eq "$(opt_get @conveyor_agent_transcript)" "" "bind clears stale @conveyor_agent_transcript"
run_ts unbind --session fm-other-2
eq "$(opt_get @conveyor_foreman_dir)" "/tmp/foreman-dir" "mismatched unbind leaves @conveyor_foreman_dir"
eq "$(opt_get @conveyor_agent_session)" "fm-codex-1" "mismatched unbind leaves @conveyor_agent_session"
run_ts set clear
eq "$(opt_get @conveyor_foreman_dir)" "/tmp/foreman-dir" "set clear preserves @conveyor_foreman_dir"
eq "$(opt_get @conveyor_foreman_cli)" "codex" "set clear preserves @conveyor_foreman_cli"
run_ts bind --session fm-codex-1 --cli codex --foreman-dir /tmp/foreman-dir
run_ts unbind --session fm-codex-1
eq "$(opt_get @conveyor_foreman_dir)" "" "matching unbind clears @conveyor_foreman_dir"
eq "$(opt_get @conveyor_foreman_cli)" "" "matching unbind clears @conveyor_foreman_cli"
eq "$(opt_get @conveyor_foreman_session)" "" "matching unbind clears @conveyor_foreman_session"
eq "$(opt_get @conveyor_agent_session)" "" "matching unbind clears @conveyor_agent_session"
# Bug caught (#4513 E6): unbind must not clobber a newer @conveyor_agent_session written by another session.
run_ts bind --session fm-codex-2 --cli codex --foreman-dir /tmp/foreman-dir
run_ts claude SessionStart <<<'{"session_id":"new-owner"}'
run_ts unbind --session fm-codex-2
eq "$(opt_get @conveyor_foreman_session)" "" "unbind clears @conveyor_foreman_session"
eq "$(opt_get @conveyor_agent_session)" "new-owner" "unbind preserves newer @conveyor_agent_session"

# Bug caught (#4515 slice 1): Claude prompts must publish canonical JSON with monotonic rev,
# block late clears from earlier prompt IDs/revs/bare working events, respect owner isolation,
# allow Notification --if-empty-prompt only when empty, and clear on matching completion/Stop/UserPromptSubmit/clear.
reset_logs
reset_opts
run_ts claude SessionStart <<<'{"session_id":"p-owner"}'
run_ts claude PermissionRequest <<<'{"session_id":"p-owner","tool_use_id":"tu-1","tool_name":"Bash","tool_input":{"command":"\u001b[31mgit status\u202e"}}'
p1=$(opt_get @conveyor_agent_prompt)
jq -e '.id == "claude:tu-1" and .rev == 1 and .kind == "permission" and .cli == "claude" and .title == "Bash" and .command == "git status" and (.choices | length) == 3 and .multiSelect == false and .allowOther == false' <<<"$p1" >/dev/null || fail "bad claude permission prompt: $p1"
eq "$(opt_get @conveyor_agent_prompt_rev)" "1" "first prompt rev is 1"
# Notification must not overwrite an existing structured prompt or bump rev.
run_ts claude Notification <<<'{"session_id":"p-owner","notification_type":"permission_prompt","message":"fallback"}'
eq "$(opt_get @conveyor_agent_prompt)" "$p1" "notification preserved structured prompt"
eq "$(opt_get @conveyor_agent_prompt_rev)" "1" "notification did not bump rev"
# Foreign session cannot overwrite or clear the active prompt.
run_ts claude PermissionRequest <<<'{"session_id":"other","tool_use_id":"tu-x","tool_name":"Bash","tool_input":{"command":"evil"}}'
run_ts claude PostToolUse <<<'{"session_id":"other","tool_use_id":"tu-1","tool_name":"Bash"}'
eq "$(opt_get @conveyor_agent_prompt)" "$p1" "foreign session could not touch prompt"
# Bare working event (without clear flag) must not clear an active prompt.
run_ts set --session p-owner working
eq "$(opt_get @conveyor_agent_prompt)" "$p1" "bare working preserved active prompt"
eq "$(opt_get @conveyor_agent_state)" "waiting" "bare working preserved waiting state"
# Replacement AskUserQuestion bumps rev to 2; late PostToolUse for tu-1 must NOT clear tu-2.
run_ts claude PreToolUse <<<'{"session_id":"p-owner","tool_use_id":"tu-2","tool_name":"AskUserQuestion","tool_input":{"questions":[{"header":"Mode","question":"Pick one?","options":[{"label":"Fast","description":"Quick"},{"label":"Full","description":"Thorough"}],"multiSelect":false}]}}'
p2=$(opt_get @conveyor_agent_prompt)
jq -e '.id == "claude:tu-2" and .rev == 2 and .kind == "question" and .cli == "claude" and .title == "Mode" and .body == "Pick one?" and (.choices | length) == 2 and .allowOther == true' <<<"$p2" >/dev/null || fail "bad claude question prompt: $p2"
eq "$(opt_get @conveyor_agent_prompt_rev)" "2" "replacement prompt bumped rev to 2"
run_ts claude PostToolUse <<<'{"session_id":"p-owner","tool_use_id":"tu-1","tool_name":"Bash"}'
eq "$(opt_get @conveyor_agent_prompt)" "$p2" "late PostToolUse for tu-1 preserved tu-2"
eq "$(opt_get @conveyor_agent_state)" "waiting" "late PostToolUse preserved waiting state"
# Stale --prompt-rev must not clear a same-ID replacement prompt.
run_ts set --session p-owner --clear-prompt claude:tu-2 --prompt-rev 1 working
eq "$(opt_get @conveyor_agent_prompt)" "$p2" "stale rev clear preserved tu-2"
# Matching PostToolUse clears tu-2 and leaves @conveyor_agent_prompt_rev monotonic.
run_ts claude PostToolUse <<<'{"session_id":"p-owner","tool_use_id":"tu-2","tool_name":"AskUserQuestion"}'
eq "$(opt_get @conveyor_agent_prompt)" "" "matching PostToolUse cleared tu-2"
eq "$(opt_get @conveyor_agent_state)" "working" "matching PostToolUse restored working"
eq "$(opt_get @conveyor_agent_prompt_rev)" "2" "clear preserved monotonic rev"
# ID-less PermissionRequest uses auto-generated id and clears only on matching tool+command.
run_ts claude PermissionRequest <<<'{"session_id":"p-owner","tool_name":"Bash","tool_input":{"command":"ls"}}'
p3=$(opt_get @conveyor_agent_prompt)
jq -e '.id == "claude-perm-3" and .rev == 3 and .command == "ls"' <<<"$p3" >/dev/null || fail "bad id-less prompt: $p3"
run_ts claude PostToolUse <<<'{"session_id":"p-owner","tool_name":"Bash","tool_input":{"command":"pwd"}}'
eq "$(opt_get @conveyor_agent_prompt)" "$p3" "mismatched command preserved id-less prompt"
run_ts claude PostToolUse <<<'{"session_id":"p-owner","tool_name":"Bash","tool_input":{"command":"ls"}}'
eq "$(opt_get @conveyor_agent_prompt)" "" "matching tool+command cleared id-less prompt"
# Stop, UserPromptSubmit, SessionStart, and set clear all unset prompt while keeping rev monotonic.
run_ts claude PermissionRequest <<<'{"session_id":"p-owner","tool_use_id":"tu-4","tool_name":"Bash","tool_input":{"command":"echo 1"}}'
eq "$(opt_get @conveyor_agent_prompt_rev)" "4" "rev incremented to 4"
run_ts claude Stop <<<'{"session_id":"p-owner"}'
eq "$(opt_get @conveyor_agent_prompt)" "" "Stop cleared prompt"
eq "$(opt_get @conveyor_agent_prompt_rev)" "4" "Stop kept monotonic rev"
run_ts claude PermissionRequest <<<'{"session_id":"p-owner","tool_use_id":"tu-5","tool_name":"Bash","tool_input":{"command":"echo 2"}}'
run_ts claude UserPromptSubmit <<<'{"session_id":"p-owner"}'
eq "$(opt_get @conveyor_agent_prompt)" "" "UserPromptSubmit cleared prompt"
run_ts claude PermissionRequest <<<'{"session_id":"p-owner","tool_use_id":"tu-6","tool_name":"Bash","tool_input":{"command":"echo 3"}}'
run_ts set --session p-owner clear
eq "$(opt_get @conveyor_agent_prompt)" "" "clear unset prompt"
eq "$(opt_get @conveyor_agent_prompt_rev)" "6" "clear kept monotonic rev"
# Notification when empty creates ambiguous prompt with empty choices.
run_ts claude SessionStart <<<'{"session_id":"p-owner"}'
run_ts claude Notification <<<'{"session_id":"p-owner","notification_type":"elicitation_dialog","message":"Need input"}'
p7=$(opt_get @conveyor_agent_prompt)
jq -e '.id == "claude-ask-7" and .rev == 7 and .kind == "question" and .choices == [] and .body == "Need input"' <<<"$p7" >/dev/null || fail "bad notification prompt: $p7"
# Bug caught (E2): PostToolUse with tool_use_id must clear an auto-ID PermissionRequest or Notification fallback prompt
# when matching, without letting a late PostToolUse with a different tool_use_id clear an explicit-ID replacement.
run_ts claude PostToolUse <<<'{"session_id":"p-owner","tool_use_id":"toolu_b1","tool_name":"Bash","tool_input":{"command":"ls"}}'
eq "$(opt_get @conveyor_agent_prompt)" "$p7" "unrelated Bash PostToolUse preserved elicitation_dialog prompt"
run_ts claude PostToolUse <<<'{"session_id":"p-owner","tool_use_id":"toolu_q1","tool_name":"AskUserQuestion"}'
eq "$(opt_get @conveyor_agent_prompt)" "" "AskUserQuestion PostToolUse with tool_use_id cleared elicitation_dialog prompt"
eq "$(opt_get @conveyor_agent_state)" "working" "elicitation_dialog clear restored working"
run_ts claude PermissionRequest <<<'{"session_id":"p-owner","tool_name":"Bash","tool_input":{"command":"ls"}}'
p8=$(opt_get @conveyor_agent_prompt)
jq -e '.id == "claude-perm-8" and .rev == 8 and .command == "ls"' <<<"$p8" >/dev/null || fail "bad auto-id perm prompt: $p8"
run_ts claude PostToolUse <<<'{"session_id":"p-owner","tool_use_id":"toolu_1","tool_name":"Bash","tool_input":{"command":"pwd"}}'
eq "$(opt_get @conveyor_agent_prompt)" "$p8" "mismatched command with tool_use_id preserved auto-id perm prompt"
run_ts claude PostToolUse <<<'{"session_id":"p-owner","tool_use_id":"toolu_1","tool_name":"Bash","tool_input":{"command":"ls"}}'
eq "$(opt_get @conveyor_agent_prompt)" "" "matching PostToolUse with tool_use_id cleared auto-id perm prompt"
eq "$(opt_get @conveyor_agent_state)" "working" "auto-id perm clear restored working"
run_ts claude PermissionRequest <<<'{"session_id":"p-owner","tool_use_id":"tu-9","tool_name":"Bash","tool_input":{"command":"ls"}}'
p9=$(opt_get @conveyor_agent_prompt)
run_ts claude PostToolUse <<<'{"session_id":"p-owner","tool_use_id":"toolu_old","tool_name":"Bash","tool_input":{"command":"ls"}}'
eq "$(opt_get @conveyor_agent_prompt)" "$p9" "late PostToolUse with different tool_use_id preserved explicit-id prompt"
run_ts claude Stop <<<'{"session_id":"p-owner"}'
run_ts claude Notification <<<'{"session_id":"p-owner","notification_type":"permission_prompt","message":"Approve?"}'
run_ts claude PostToolUse <<<'{"session_id":"p-owner","tool_use_id":"toolu_2","tool_name":"Bash","tool_input":{"command":"ls"}}'
eq "$(opt_get @conveyor_agent_prompt)" "" "Bash PostToolUse with tool_use_id cleared permission_prompt notification"
eq "$(opt_get @conveyor_agent_state)" "working" "permission_prompt clear restored working"

# Bug caught (#4547): PermissionRequest for AskUserQuestion arrives after PreToolUse and must not replace
# the question prompt or lose its options/line breaks, while PermissionRequest for Bash still makes a permission prompt.
reset_logs
reset_opts
run_ts claude SessionStart <<<'{"session_id":"p-ask"}'
run_ts claude PreToolUse <<<'{"session_id":"p-ask","tool_use_id":"tu-q1","tool_name":"AskUserQuestion","tool_input":{"questions":[{"header":"Docs","question":"Check this:\nhttps://example.com/a\nProceed?","options":[{"label":"Yes","description":"See\nhttps://example.com/yes"},{"label":"No","description":"Skip"}],"multiSelect":false}]}}'
pq=$(opt_get @conveyor_agent_prompt)
jq -e '
  .id == "claude:tu-q1" and .rev == 1 and .kind == "question" and .cli == "claude" and
  .body == "Check this:\nhttps://example.com/a\nProceed?" and
  (.choices | length) == 2 and
  .choices[0].label == "Yes" and .choices[0].description == "See\nhttps://example.com/yes" and
  .choices[1].label == "No"
' <<<"$pq" >/dev/null || fail "bad multiline AskUserQuestion prompt: $pq"
reset_logs
run_ts claude PermissionRequest <<<'{"session_id":"p-ask","tool_use_id":"tu-q1","tool_name":"AskUserQuestion","tool_input":{}}'
eq "$(opt_get @conveyor_agent_prompt)" "$pq" "PermissionRequest for AskUserQuestion preserved question prompt"
eq "$(opt_get @conveyor_agent_prompt_rev)" "1" "PermissionRequest for AskUserQuestion did not bump rev"
eq "$(opt_get @conveyor_agent_state)" "waiting" "PermissionRequest for AskUserQuestion kept waiting state"
eq "$(opt_get @conveyor_agent_detail)" "question" "PermissionRequest for AskUserQuestion kept question detail"
run_ts claude PermissionRequest <<<'{"session_id":"p-ask","tool_use_id":"tu-b1","tool_name":"Bash","tool_input":{"command":"ls"}}'
pb=$(opt_get @conveyor_agent_prompt)
jq -e '.id == "claude:tu-b1" and .rev == 2 and .kind == "permission" and .title == "Bash" and (.choices | length) == 3' <<<"$pb" >/dev/null || fail "PermissionRequest for Bash did not produce permission prompt: $pb"

# Bug caught (#4698): PreToolUse for AskUserQuestion with 2-4 questions must preserve all questions with
# headers, bodies, options, and multiSelect flags; changing any question must change both id and rev;
# PermissionRequest preserves it; PostToolUse with base tool_use_id clears it; >4 questions stays ambiguous.
reset_logs
reset_opts
run_ts claude SessionStart <<<'{"session_id":"p-multi"}'
run_ts claude PreToolUse <<<'{"session_id":"p-multi","tool_use_id":"tu-m1","tool_name":"AskUserQuestion","tool_input":{"questions":[{"header":"Scope","question":"Which scope?","options":[{"label":"UI","description":"Board only"},{"label":"API","description":"Server only"}],"multiSelect":false},{"header":"Colors","question":"Pick colors?\nhttps://example.com/c","options":[{"label":"Red","description":"Warm"},{"label":"Blue","description":"Cool"}],"multiSelect":true},{"header":"Note","question":"Add detail?","options":[{"label":"None","description":"Skip"},{"label":"Link","description":"Attach URL"}],"multiSelect":false}]}}'
pm1=$(opt_get @conveyor_agent_prompt)
jq -e '
  (.id | test("^claude:tu-m1:[0-9a-f]{8}$")) and .rev == 1 and .kind == "question" and .cli == "claude" and
  .title == "Scope" and (.choices | length) == 2 and
  (.questions | length) == 3 and
  .questions[0].header == "Scope" and .questions[0].multiSelect == false and (.questions[0].choices | length) == 2 and
  .questions[1].header == "Colors" and .questions[1].multiSelect == true and .questions[1].body == "Pick colors?\nhttps://example.com/c" and
  .questions[2].header == "Note" and .questions[2].allowOther == true and .questions[2].choices[1].label == "Link"
' <<<"$pm1" >/dev/null || fail "bad 3-question AskUserQuestion prompt: $pm1"
pm1_id=$(jq -r '.id' <<<"$pm1")
run_ts claude PermissionRequest <<<'{"session_id":"p-multi","tool_use_id":"tu-m1","tool_name":"AskUserQuestion","tool_input":{}}'
eq "$(opt_get @conveyor_agent_prompt)" "$pm1" "PermissionRequest for multi-question AskUserQuestion preserved prompt"
eq "$(opt_get @conveyor_agent_prompt_rev)" "1" "PermissionRequest for multi-question AskUserQuestion kept rev"
run_ts claude PreToolUse <<<'{"session_id":"p-multi","tool_use_id":"tu-m1","tool_name":"AskUserQuestion","tool_input":{"questions":[{"header":"Scope","question":"Which scope?","options":[{"label":"UI","description":"Board only"},{"label":"API","description":"Server only"}],"multiSelect":false},{"header":"Colors","question":"Pick theme colors?","options":[{"label":"Green","description":"Calm"},{"label":"Blue","description":"Cool"}],"multiSelect":true},{"header":"Note","question":"Add detail?","options":[{"label":"None","description":"Skip"},{"label":"Link","description":"Attach URL"}],"multiSelect":false}]}}'
pm2=$(opt_get @conveyor_agent_prompt)
pm2_id=$(jq -r '.id' <<<"$pm2")
[ "$pm2_id" != "$pm1_id" ] || fail "changing question 2 did not change prompt id: $pm1_id"
eq "$(opt_get @conveyor_agent_prompt_rev)" "2" "changing question 2 bumped rev"
run_ts claude PostToolUse <<<'{"session_id":"p-multi","tool_use_id":"tu-m1","tool_name":"AskUserQuestion"}'
eq "$(opt_get @conveyor_agent_prompt)" "" "PostToolUse with base tool_use_id cleared multi-question prompt"
eq "$(opt_get @conveyor_agent_state)" "working" "PostToolUse restored working after multi-question prompt"
run_ts claude PreToolUse <<<'{"session_id":"p-multi","tool_use_id":"tu-m5","tool_name":"AskUserQuestion","tool_input":{"questions":[{"header":"1","question":"Q1","options":[{"label":"A"}]},{"header":"2","question":"Q2","options":[{"label":"A"}]},{"header":"3","question":"Q3","options":[{"label":"A"}]},{"header":"4","question":"Q4","options":[{"label":"A"}]},{"header":"5","question":"Q5","options":[{"label":"A"}]}]}}'
pm5=$(opt_get @conveyor_agent_prompt)
jq -e '.id == "claude:tu-m5" and .choices == [] and (has("questions") | not) and .allowOther == false' <<<"$pm5" >/dev/null || fail "5-question prompt did not fall back to ambiguous: $pm5"

# Bugs caught: the size check must reserve the 9-byte ":<8-hex>" multi-question id suffix, and its limit must be 14000, not
# 16384: tmux refuses the longer command (the stub does too), so the whole prompt was lost. 13991 bytes before the hash
# stay as they are, at 14000; 13996 and 16375 bytes lose the descriptions and no question.
make_sized_ask() {
  python3 -S - "$1" "$2" <<'PY'
import json, sys
target = int(sys.argv[1])
tuid = sys.argv[2]
qs = [{
    "header": f"H{qi}",
    "question": '"' * 700,
    "options": [{"label": '"' * 100, "description": ""} for _ in range(4)],
    "multiSelect": False,
} for qi in range(4)]
def norm_len(qs):
    norm_qs = [{
        "header": q["header"], "body": q["question"],
        "choices": [{"id": str(i+1), "label": o["label"], "description": o["description"]} for i, o in enumerate(q["options"])],
        "multiSelect": False, "allowOther": True,
    } for q in qs]
    obj = {
        "id": f"claude:{tuid}", "rev": 1, "kind": "question", "cli": "claude",
        "title": "H0", "command": "", "body": norm_qs[0]["body"],
        "choices": norm_qs[0]["choices"], "multiSelect": False, "allowOther": True,
        "questions": norm_qs,
    }
    return len(json.dumps(obj, separators=(",", ":"), ensure_ascii=False).encode("utf-8"))
rem = target - norm_len(qs)
assert rem >= 0, rem
# Use JSON-escaped quotes (2 bytes each) on questions[1..3] so top-level choices are untouched.
for qi in range(1, 4):
    for oi in range(4):
        if rem <= 0:
            break
        n_q = min(200, rem // 2)
        desc = '"' * n_q
        rem -= n_q * 2
        if rem == 1 and n_q < 200:
            desc += "a"
            rem -= 1
        qs[qi]["options"][oi]["description"] = desc
assert rem == 0 and norm_len(qs) == target, (rem, norm_len(qs), target)
print(json.dumps({"session_id": "p-size", "tool_use_id": tuid, "tool_name": "AskUserQuestion", "tool_input": {"questions": qs}}, separators=(",", ":")))
PY
}
reset_logs
reset_opts
run_ts claude SessionStart <<<'{"session_id":"p-size"}'
make_sized_ask 13991 tu-s1 | run_ts claude PreToolUse
ps1=$(opt_get @conveyor_agent_prompt)
python3 -S - "$ps1" "${script%/*}/../.claude/scripts" <<'PY' || fail "13991-byte pre-hash prompt failed exact-14000 check"
import sys
sys.path.insert(0, sys.argv[2])
from dashboard_server_term_prompt import normalize_prompt
raw = sys.argv[1]
n = len(raw.encode("utf-8"))
assert n == 14000, f"expected exact 14000, got {n}"
p = normalize_prompt(raw)
assert p is not None and len(p["questions"]) == 4, p
assert any(c["description"] for q in p["questions"][1:] for c in q["choices"]), "descriptions should stay at exact 14000"
PY
# A long transcript path used to push all four questions out of tmux.
reset_opts
make_sized_ask 13991 tu-s1 | jq '.transcript_path = (("/" + ("a" * 99)) * 25)' | run_ts claude PreToolUse
opt_get @conveyor_agent_prompt | jq -se '(.[0].questions | length) == 4' >/dev/null || fail "long transcript lost the picker"
[ "$(opt_get @conveyor_agent_transcript | wc -c)" -eq 2501 ] || fail "lost the long transcript"
for size in 13996 16375; do
  reset_opts
  run_ts claude SessionStart <<<'{"session_id":"p-size"}'
  make_sized_ask "$size" tu-s2 | run_ts claude PreToolUse
  ps2=$(opt_get @conveyor_agent_prompt)
  python3 -S - "$ps2" "${script%/*}/../.claude/scripts" <<'PY' || fail "$size-byte pre-hash prompt was lost, too large or failed normalize_prompt"
import sys
sys.path.insert(0, sys.argv[2])
from dashboard_server_term_prompt import normalize_prompt
raw = sys.argv[1]
n = len(raw.encode("utf-8"))
assert 0 < n <= 14000, f"expected 1 to 14000, got {n}"
p = normalize_prompt(raw)
assert p is not None and len(p["questions"]) == 4, p
assert p["id"].startswith("claude:tu-s2:") and len(p["id"]) == len("claude:tu-s2:") + 8, p["id"]
assert all(not c["description"] for q in p["questions"] for c in q["choices"]), "descriptions should be stripped to fit"
PY
done
# Bug caught (#4828): a long question was cut at 800 with no mark. Now only the longest bodies give way, before any
# description, with a line that says so, and the prompt leaves tmux room for the other options of its command.
reset_opts
run_ts claude SessionStart <<<'{"session_id":"p-long"}'
jq -nc '{session_id: "p-long", tool_use_id: "tu-l", tool_name: "AskUserQuestion", tool_input: {questions:
  [("a" * 7000), ("b" * 8000), ("c" * 900)] | map({header: "H", question: ., options: [{label: "L", description: "why"}]})}}' |
  run_ts claude PreToolUse
pl=$(opt_get @conveyor_agent_prompt)
jq -e '(tojson | utf8bytelength) <= 14000 and (.questions | length) == 3
  and all(.questions[]; .choices[0].description == "why")
  and all(.questions[0, 1]; (.body | length) > 5000 and (.body | endswith("…\nThe rest is in Term.")))
  and .questions[2].body == "c" * 900' <<<"$pl" >/dev/null || fail "long questions were cut wrong: ${pl:0:300}"
# Bug caught (#4828): the server took any text with the cut's ending for the start of a longer question. Only the hook's
# hash of the whole text counts, and the server must get the same hash from that text, line breaks and "é" included.
jq -nc '{session_id: "p-long", tool_use_id: "tu-h", tool_name: "AskUserQuestion", tool_input: {questions:
  [{header: "H", question: ("Été?  \r\n" + "é " * 4500 + "end"), options: [{label: "L"}]}]}}' | run_ts claude PreToolUse
python3 -S - "$(opt_get @conveyor_agent_prompt)" "${script%/*}/../.claude/scripts" <<'PY' || fail "the hash of a cut question is wrong"
import sys
sys.path.insert(0, sys.argv[2])
from dashboard_server_term_prompt import normalize_prompt, prompt_asks
p, text = normalize_prompt(sys.argv[1]), "Été?  \r\n" + "é " * 4500 + "end"
assert p["body"].endswith("…\nThe rest is in Term.") and prompt_asks(p, text) and not prompt_asks(p, text + "s"), p
PY

# Bug caught (#4632): a CLI running as a child inside another CLI's pane (cross-CLI or same-CLI, with or
# without -p) must change none of @conveyor_agent_* or @conveyor_foreman_*; process walk is cached once per
# (session_id, caller_pid); /clear claims the pane with its new session; ps failure falls back to @conveyor_cli.
mkdir -p "$T/walkbin"
cat > "$T/walkbin/ps" <<'EOF'
#!/usr/bin/env bash
if [ "${TEST_PS_FAIL:-0}" = 1 ]; then
  exit 1
fi
case " $* " in
  *" -A "*)
    printf 'walk\n' >> "${TEST_PS_LOG:?}"
    printf '%s\n' "${TEST_PS_PROCS:-}"
    ;;
  *" -p "*)
    target=''
    while [ $# -gt 0 ]; do
      if [ "$1" = -p ]; then target=${2:-}; shift 2; continue; fi
      shift
    done
    awk -v t="$target" '$1 == t && !found { $1 = ""; sub(/^ +/, ""); pp = $1; $1 = ""; sub(/^ +/, ""); out = pp " pts/1 " $0; found = 1 } END { if (found) print out; else exit 1 }' <<<"${TEST_PS_PROCS:-}"
    ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$T/walkbin/ps"
walk_count() { [ -f "$T/ps-walk.log" ] && wc -l < "$T/ps-walk.log" | tr -d ' ' || printf '0'; }
run_walk() {
  local procs=$1 pane_pid=$2
  shift 2
  PATH="$T/walkbin:$PATH" TEST_PS_PROCS="$procs" TEST_PS_LOG="$T/ps-walk.log" \
    TERM_STATE_TEST_PANE_PID="$pane_pid" \
    CONVEYOR_TERM_TMUX_BIN="$tmux_stub" env -u CONVEYOR_TERM TMUX="$ct_sock,1,0" TMUX_PANE=%7 \
    bash "$script" "$@"
}
assert_agy_owner_intact() {
  local label=$1
  [ ! -e "$T/tmux.log" ] || fail "$label unexpectedly wrote tmux state: $(cat "$T/tmux.log")"
  eq "$(opt_get @conveyor_agent_session)" "agy-top" "$label kept session"
  eq "$(opt_get @conveyor_agent_transcript)" "/tmp/agy/brain/agy-top/transcript.jsonl" "$label kept transcript"
  eq "$(opt_get @conveyor_agent_state)" "working" "$label kept state"
  eq "$(opt_get @conveyor_agent_note)" "Read: notes.md" "$label kept note"
}

# 1. Antigravity pane with child Claude session (no -p flag): start, working, waiting, and end change nothing.
agy_procs=$'100 1 bash\n101 100 /usr/local/bin/agy\n105 101 bash -c claude\n106 105 /usr/local/bin/claude\n107 106 python3 foreman.py'
rm -rf "$T/conveyor-term/owner-cache" "$T/ps-walk.log"
reset_logs
reset_opts
mkdir -p "$T/opts"
printf 'antigravity\n' > "$T/opts/@conveyor_cli"
CONVEYOR_INTERACTIVE_CLI=agy CONVEYOR_FOREMAN_SESSION_PID=101 \
  run_walk "$agy_procs" 100 set --session agy-top --start --transcript /tmp/agy/brain/agy-top/transcript.jsonl --note "Read: notes.md" working
eq "$(opt_get @conveyor_agent_session)" "agy-top" "agy owner claimed pane"
eq "$(opt_get @conveyor_agent_transcript)" "/tmp/agy/brain/agy-top/transcript.jsonl" "agy owner wrote transcript"
eq "$(walk_count)" "1" "agy SessionStart walked once"
reset_logs
CONVEYOR_INTERACTIVE_CLI=agy CONVEYOR_FOREMAN_SESSION_PID=101 \
  run_walk "$agy_procs" 100 set --session agy-top --note "Read: notes.md" working
eq "$(walk_count)" "1" "agy follow-up reused cache without walking"
reset_logs
for ev_pl in \
  'SessionStart:{"session_id":"inner-cl","transcript_path":"/tmp/claude/inner-cl.jsonl"}' \
  'UserPromptSubmit:{"session_id":"inner-cl"}' \
  'PreToolUse:{"session_id":"inner-cl","tool_name":"Bash","tool_input":{"command":"ls"}}' \
  'PostToolUse:{"session_id":"inner-cl","tool_name":"Bash"}' \
  'Stop:{"session_id":"inner-cl"}'; do
  ev=${ev_pl%%:*}
  pl=${ev_pl#*:}
  CONVEYOR_FOREMAN_SESSION_PID=106 run_walk "$agy_procs" 100 claude "$ev" <<<"$pl"
  assert_agy_owner_intact "agy-inner-claude-$ev"
done
eq "$(walk_count)" "2" "inner claude walked once across all 5 hooks (deny cached)"

# Inner bind from child Claude inside Antigravity pane must not write @conveyor_foreman_* or @conveyor_agent_*.
reset_logs
CONVEYOR_FOREMAN_SESSION_PID=107 run_walk "$agy_procs" 100 bind --session inner-fm --cli claude --foreman-dir /tmp/inner-fm
assert_agy_owner_intact "agy-inner-bind"
eq "$(opt_get @conveyor_foreman_dir)" "" "inner bind did not set @conveyor_foreman_dir"
eq "$(opt_get @conveyor_foreman_cli)" "" "inner bind did not set @conveyor_foreman_cli"
eq "$(opt_get @conveyor_foreman_session)" "" "inner bind did not set @conveyor_foreman_session"

# Bug caught (E1): a Python Foreman running directly inside Antigravity (pane_pid shell or agy itself)
# sees only one CLI on the walk, so bind and unscoped set must still be rejected.
agy_py_procs=$'100 1 bash\n101 100 /usr/local/bin/agy\n109 101 python3 foreman.py'
for tp in 100 101; do
  reset_logs
  CONVEYOR_FOREMAN_SESSION_PID=109 run_walk "$agy_py_procs" "$tp" bind --session inner-py-fm --cli codex --foreman-dir /tmp/inner-py-fm
  assert_agy_owner_intact "agy-direct-py-bind-tp$tp"
  eq "$(opt_get @conveyor_foreman_dir)" "" "direct py bind (tp=$tp) did not set @conveyor_foreman_dir"
  eq "$(opt_get @conveyor_foreman_cli)" "" "direct py bind (tp=$tp) did not set @conveyor_foreman_cli"
  eq "$(opt_get @conveyor_foreman_session)" "" "direct py bind (tp=$tp) did not set @conveyor_foreman_session"
  reset_logs
  CONVEYOR_FOREMAN_SESSION_PID=109 run_walk "$agy_py_procs" "$tp" set working
  assert_agy_owner_intact "agy-direct-py-set-working-tp$tp"
  reset_logs
  CONVEYOR_FOREMAN_SESSION_PID=109 run_walk "$agy_py_procs" "$tp" set clear
  assert_agy_owner_intact "agy-direct-py-set-clear-tp$tp"
done

# Cross-CLI set --session (codex child inside agy pane) must write nothing.
codex_in_agy=$'100 1 bash\n101 100 agy\n108 101 codex'
reset_logs
CONVEYOR_INTERACTIVE_CLI=codex CONVEYOR_FOREMAN_SESSION_PID=108 \
  run_walk "$codex_in_agy" 100 set --session inner-cx --start idle
assert_agy_owner_intact "agy-inner-codex"

# /clear on pane's own Antigravity CLI claims pane with new session id and caches it.
reset_logs
CONVEYOR_INTERACTIVE_CLI=agy CONVEYOR_FOREMAN_SESSION_PID=101 \
  run_walk "$agy_procs" 100 set --session agy-cleared --start --transcript /tmp/agy/brain/agy-cleared/transcript.jsonl idle
eq "$(opt_get @conveyor_agent_session)" "agy-cleared" "agy /clear claimed pane with new session"
eq "$(opt_get @conveyor_agent_transcript)" "/tmp/agy/brain/agy-cleared/transcript.jsonl" "agy /clear updated transcript"

# 2. Claude pane with child Claude session (same CLI name, no -p flag, new id and reused parent id).
cl_procs=$'200 1 bash\n201 200 claude\n205 201 bash -c claude\n206 205 claude'
rm -rf "$T/conveyor-term/owner-cache" "$T/ps-walk.log"
reset_logs
reset_opts
mkdir -p "$T/opts"
printf 'claude\n' > "$T/opts/@conveyor_cli"
CONVEYOR_FOREMAN_SESSION_PID=201 run_walk "$cl_procs" 200 claude SessionStart <<<'{"session_id":"cl-top","transcript_path":"/tmp/claude/cl-top.jsonl"}'
eq "$(opt_get @conveyor_agent_session)" "cl-top" "claude owner claimed pane"
eq "$(walk_count)" "1" "claude SessionStart walked once"
CONVEYOR_FOREMAN_SESSION_PID=201 run_walk "$cl_procs" 200 claude PreToolUse <<<'{"session_id":"cl-top","tool_name":"Bash"}'
eq "$(walk_count)" "1" "claude follow-up reused cache"
reset_logs
for ev_pl in \
  'SessionStart:{"session_id":"cl-inner","transcript_path":"/tmp/claude/cl-inner.jsonl"}' \
  'UserPromptSubmit:{"session_id":"cl-inner"}' \
  'Stop:{"session_id":"cl-inner"}' \
  'SessionStart:{"session_id":"cl-top","transcript_path":"/tmp/claude/cl-hijack.jsonl"}' \
  'PreToolUse:{"session_id":"cl-top","tool_name":"Bash"}'; do
  ev=${ev_pl%%:*}
  pl=${ev_pl#*:}
  CONVEYOR_FOREMAN_SESSION_PID=206 run_walk "$cl_procs" 200 claude "$ev" <<<"$pl"
  [ ! -e "$T/tmux.log" ] || fail "claude-inner-$ev unexpectedly wrote: $(cat "$T/tmux.log")"
done
eq "$(opt_get @conveyor_agent_session)" "cl-top" "claude inner runs kept parent session"
eq "$(opt_get @conveyor_agent_transcript)" "/tmp/claude/cl-top.jsonl" "claude inner runs kept parent transcript"
eq "$(opt_get @conveyor_agent_state)" "working" "claude inner runs kept parent state"
# Parent can still write after inner run tried --resume with parent's session_id (allow cache intact).
reset_logs
CONVEYOR_FOREMAN_SESSION_PID=201 run_walk "$cl_procs" 200 claude Stop <<<'{"session_id":"cl-top"}'
eq "$(opt_get @conveyor_agent_state)" "done" "parent claude Stop still wrote after inner resume attempt"
# /clear on parent Claude claims the pane with the new session id.
reset_logs
CONVEYOR_FOREMAN_SESSION_PID=201 run_walk "$cl_procs" 200 claude SessionStart <<<'{"session_id":"cl-after-clear","transcript_path":"/tmp/claude/cl-after-clear.jsonl"}'
eq "$(opt_get @conveyor_agent_session)" "cl-after-clear" "claude /clear claimed pane with new session"
eq "$(opt_get @conveyor_agent_transcript)" "/tmp/claude/cl-after-clear.jsonl" "claude /clear updated transcript"

# Direct Python Foreman inside a Claude pane must also be rejected, while a top-level Python Foreman pane still works.
cl_py_procs=$'200 1 bash\n201 200 claude\n207 201 python3 foreman.py'
reset_logs
CONVEYOR_FOREMAN_SESSION_PID=207 run_walk "$cl_py_procs" 200 bind --session inner-cl-fm --cli codex --foreman-dir /tmp/inner-cl-fm
[ ! -e "$T/tmux.log" ] || fail "claude direct py bind unexpectedly wrote: $(cat "$T/tmux.log")"
eq "$(opt_get @conveyor_agent_session)" "cl-after-clear" "claude direct py bind kept parent session"
reset_logs
CONVEYOR_FOREMAN_SESSION_PID=207 run_walk "$cl_py_procs" 200 set clear
[ ! -e "$T/tmux.log" ] || fail "claude direct py set clear unexpectedly wrote: $(cat "$T/tmux.log")"
eq "$(opt_get @conveyor_agent_session)" "cl-after-clear" "claude direct py set clear kept parent session"

fm_procs=$'300 1 bash\n301 300 python3 foreman.py'
rm -rf "$T/conveyor-term/owner-cache" "$T/ps-walk.log"
reset_logs
reset_opts
mkdir -p "$T/opts"
printf 'codex\n' > "$T/opts/@conveyor_cli"
CONVEYOR_FOREMAN_SESSION_PID=301 run_walk "$fm_procs" 300 bind --session fm-top --cli codex --foreman-dir /tmp/fm-top
eq "$(opt_get @conveyor_foreman_session)" "fm-top" "top-level python foreman bind succeeded"
CONVEYOR_FOREMAN_SESSION_PID=301 run_walk "$fm_procs" 300 set working
eq "$(opt_get @conveyor_agent_state)" "working" "top-level python foreman set working succeeded"
CONVEYOR_FOREMAN_SESSION_PID=301 run_walk "$fm_procs" 300 set clear
eq "$(opt_get @conveyor_agent_state)" "" "top-level python foreman set clear succeeded"

# 3. Process read failure falls back to comparing caller CLI against @conveyor_cli and does not cache.
rm -rf "$T/conveyor-term/owner-cache" "$T/ps-walk.log"
reset_logs
reset_opts
mkdir -p "$T/opts"
printf 'antigravity\n' > "$T/opts/@conveyor_cli"
printf 'agy-safe\n' > "$T/opts/@conveyor_agent_session"
printf 'idle\n' > "$T/opts/@conveyor_agent_state"
TEST_PS_FAIL=1 CONVEYOR_FOREMAN_SESSION_PID=106 run_walk "" 100 claude SessionStart <<<'{"session_id":"cl-fail","transcript_path":"/tmp/claude/fail.jsonl"}'
[ ! -e "$T/tmux.log" ] || fail "ps failure allowed claude in antigravity pane"
eq "$(opt_get @conveyor_agent_session)" "agy-safe" "ps failure kept antigravity owner"
[ ! -e "$T/conveyor-term/owner-cache/p7" ] || fail "ps failure must not write owner cache"
TEST_PS_FAIL=1 CONVEYOR_INTERACTIVE_CLI=agy CONVEYOR_FOREMAN_SESSION_PID=101 run_walk "" 100 set --session agy-ok --start working
eq "$(opt_get @conveyor_agent_session)" "agy-ok" "ps failure still allowed matching antigravity CLI"
[ ! -e "$T/conveyor-term/owner-cache/p7" ] || fail "ps failure must not cache fallback allow"

# Bug caught (E2): opencode-hook.sh state must pass CONVEYOR_INTERACTIVE_CLI=opencode so ps failure
# rejects an inner OpenCode run in an Antigravity pane instead of failing open.
reset_logs
reset_opts
mkdir -p "$T/opts"
printf 'antigravity\n' > "$T/opts/@conveyor_cli"
printf 'agy-safe\n' > "$T/opts/@conveyor_agent_session"
printf 'idle\n' > "$T/opts/@conveyor_agent_state"
PATH="$T/walkbin:$PATH" TEST_PS_FAIL=1 TEST_PS_LOG="$T/ps-walk.log" \
  TERM_STATE_TEST_PANE_PID=100 \
  CONVEYOR_TERM_TMUX_BIN="$tmux_stub" env -u CONVEYOR_TERM TMUX="$ct_sock,1,0" TMUX_PANE=%7 \
  bash "${script%/*}/opencode-hook.sh" state <<<'{"session_id":"oc-fail","session_pid":106,"state":"working","start":true}'
[ ! -e "$T/tmux.log" ] || fail "ps failure allowed opencode-hook.sh state in antigravity pane"
eq "$(opt_get @conveyor_agent_session)" "agy-safe" "ps failure opencode state kept antigravity owner"
eq "$(opt_get @conveyor_agent_state)" "idle" "ps failure opencode state kept antigravity state"
[ ! -e "$T/conveyor-term/owner-cache/p7" ] || fail "ps failure opencode state must not cache"
printf 'opencode\n' > "$T/opts/@conveyor_cli"
PATH="$T/walkbin:$PATH" TEST_PS_FAIL=1 TEST_PS_LOG="$T/ps-walk.log" \
  TERM_STATE_TEST_PANE_PID=100 \
  CONVEYOR_TERM_TMUX_BIN="$tmux_stub" env -u CONVEYOR_TERM TMUX="$ct_sock,1,0" TMUX_PANE=%7 \
  bash "${script%/*}/opencode-hook.sh" state <<<'{"session_id":"oc-ok","session_pid":106,"state":"working","start":true}'
eq "$(opt_get @conveyor_agent_session)" "oc-ok" "ps failure still allowed matching opencode state"
eq "$(opt_get @conveyor_agent_state)" "working" "ps failure allowed matching opencode state write"
[ ! -e "$T/conveyor-term/owner-cache/p7" ] || fail "ps failure opencode allow must not cache"

echo "ok"

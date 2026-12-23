#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Tests for hooks/term-state.sh: fast-path socket guards, sanitization, tmux option writes, clear,
# term_tmux_bin() fallback resolution, failure suppression, and claude <event> mapping.
set -euo pipefail

script=$(cd "${BASH_SOURCE[0]%/*}" && pwd)/term-state.sh
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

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

# Stub tmux records one invocation per block (one ARG: line per argv element) plus whether TMUX was unset.
cat > "$T/bin/tmux" <<EOF
#!/usr/bin/env bash
{
  printf 'CALL\nTMUX=%s\n' "\${TMUX-<unset>}"
  for a in "\$@"; do printf 'ARG:%s\n' "\$a"; done
  printf 'END\n'
} >> "$T/tmux.log"
exit 0
EOF
chmod +x "$T/bin/tmux"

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
ct_nested=/tmp/ct-test-$$/sub/tmux.sock
# Only test nested /tmp path if it does not already exist.
if [ ! -e "/tmp/ct-test-$$" ]; then
  trap 'rm -rf "$T" "/tmp/ct-test-$$"' EXIT
  make_sock "$ct_nested"
  env -u CONVEYOR_TERM -u CONVEYOR_TERM_SOCKET TMUX="$ct_nested,1,0" TMUX_PANE=%1 PATH="$T/spy:$PATH" \
    bash "$script" set working "nested"
  [ ! -e "$T/spy.log" ] || fail "nested /tmp/ct-*/sub/tmux.sock was allowed: $(cat "$T/spy.log")"
  ct_single=/tmp/ct-test-$$/tmux.sock
  make_sock "$ct_single"
  CONVEYOR_TERM_TMUX_BIN="$T/bin/tmux" env -u CONVEYOR_TERM -u CONVEYOR_TERM_SOCKET TMUX="$ct_single,7,0" TMUX_PANE=%2 \
    bash "$script" set idle
  [ -s "$T/tmux.log" ] || fail "single-segment /tmp/ct-*/tmux.sock was refused"
fi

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

# Bug caught: set must write all three @conveyor_agent_* options in ONE tmux -N -S "$sock" call targeting -t "$TMUX_PANE".
reset_logs
CONVEYOR_TERM_TMUX_BIN="$T/bin/tmux" env -u CONVEYOR_TERM -u CONVEYOR_TERM_SOCKET TMUX="$ct_sock,42,0" TMUX_PANE=%9 \
  bash "$script" set waiting "question"
calls=$(grep -c '^CALL$' "$T/tmux.log")
eq "$calls" "1" "set runs exactly one tmux call"
log=$(cat "$T/tmux.log")
want=$'CALL\nTMUX=<unset>\nARG:-N\nARG:-S\nARG:'"$ct_sock"$'\nARG:set-option\nARG:-t\nARG:%9\nARG:@conveyor_agent_state\nARG:waiting\nARG:;\nARG:set-option\nARG:-t\nARG:%9\nARG:@conveyor_agent_detail\nARG:question\nARG:;\nARG:set-option\nARG:-t\nARG:%9\nARG:@conveyor_agent_at\n'
[[ $log == "$want"* ]] || fail "unexpected tmux argv for set: $log"
at=$(sed -n 's/^ARG:\([0-9][0-9]*\)$/\1/p' "$T/tmux.log" | tail -n 1)
[[ $at =~ ^[0-9]{10,}$ ]] || fail "missing epoch timestamp in @conveyor_agent_at: $log"

# Bug caught: CONVEYOR_TERM=1 and CONVEYOR_TERM_SOCKET allow custom owned sockets.
reset_logs
CONVEYOR_TERM=1 CONVEYOR_TERM_TMUX_BIN="$T/bin/tmux" TMUX="$alt_sock,1,0" TMUX_PANE=%3 \
  bash "$script" set working
eq "$(grep -c '^CALL$' "$T/tmux.log")" "1" "CONVEYOR_TERM=1 writes to custom socket"
reset_logs
CONVEYOR_TERM_SOCKET="$alt_sock" CONVEYOR_TERM_TMUX_BIN="$T/bin/tmux" env -u CONVEYOR_TERM TMUX="$alt_sock,1,0" TMUX_PANE=%3 \
  bash "$script" set idle
eq "$(grep -c '^CALL$' "$T/tmux.log")" "1" "CONVEYOR_TERM_SOCKET writes to exact matching socket"

# Bug caught: unsanitized detail leaks control, bidi, zero-width, uncollapsed whitespace, or >40 chars.
detail_in=$(printf ' \x07\x1b\x7f\u0085\u009b\u00ad\u034f\u061c\u180e\u200b\u200c\u200d\u200e\u200f\u202a\u202e\u2060\u2064\u2066\u2069\ufeffa\tb\nc   d  ')
reset_logs
CONVEYOR_TERM_TMUX_BIN="$T/bin/tmux" env -u CONVEYOR_TERM TMUX="$ct_sock,1,0" TMUX_PANE=%1 \
  bash "$script" set waiting "$detail_in"
got_detail=$(awk '/^ARG:@conveyor_agent_detail$/{getline; sub(/^ARG:/,""); print}' "$T/tmux.log")
eq "$got_detail" "a b c d" "control/bidi/zero-width stripped and whitespace collapsed"

# All-stripped detail becomes empty string.
reset_logs
CONVEYOR_TERM_TMUX_BIN="$T/bin/tmux" env -u CONVEYOR_TERM TMUX="$ct_sock,1,0" TMUX_PANE=%1 \
  bash "$script" set waiting "$(printf ' \x07\u200b\u202e\t ')"
got_empty=$(awk '/^ARG:@conveyor_agent_detail$/{getline; sub(/^ARG:/,""); print}' "$T/tmux.log")
eq "$got_empty" "" "detail with only control/bidi/zero-width/whitespace becomes empty"

# 40-char cap on multibyte UTF-8 and trailing-space trim after truncation.
utf8_in=$(printf 'é%.0s' {1..50})
reset_logs
CONVEYOR_TERM_TMUX_BIN="$T/bin/tmux" env -u CONVEYOR_TERM TMUX="$ct_sock,1,0" TMUX_PANE=%1 \
  bash "$script" set working "$utf8_in"
got_utf8=$(awk '/^ARG:@conveyor_agent_detail$/{getline; sub(/^ARG:/,""); print}' "$T/tmux.log")
got_len=$(jq -rn --arg s "$got_utf8" '$s | length')
eq "$got_len" "40" "multibyte UTF-8 detail capped at 40 code points"

space_cut="$(printf 'a%.0s' {1..39}) b"
reset_logs
CONVEYOR_TERM_TMUX_BIN="$T/bin/tmux" env -u CONVEYOR_TERM TMUX="$ct_sock,1,0" TMUX_PANE=%1 \
  bash "$script" set working "$space_cut"
got_cut=$(awk '/^ARG:@conveyor_agent_detail$/{getline; sub(/^ARG:/,""); print}' "$T/tmux.log")
eq "$got_cut" "$(printf 'a%.0s' {1..39})" "trailing space trimmed after 40-char cap"

# Bug caught: clear must unset all three options in one tmux call.
reset_logs
CONVEYOR_TERM_TMUX_BIN="$T/bin/tmux" env -u CONVEYOR_TERM TMUX="$ct_sock,1,0" TMUX_PANE=%4 \
  bash "$script" clear >/dev/null 2>&1 || true
[ ! -e "$T/tmux.log" ] || fail "unknown mode 'clear' wrote options"
CONVEYOR_TERM_TMUX_BIN="$T/bin/tmux" env -u CONVEYOR_TERM TMUX="$ct_sock,1,0" TMUX_PANE=%4 \
  bash "$script" set clear
eq "$(grep -c '^CALL$' "$T/tmux.log")" "1" "set clear runs exactly one tmux call"
want_clear=$'CALL\nTMUX=<unset>\nARG:-N\nARG:-S\nARG:'"$ct_sock"$'\nARG:set-option\nARG:-u\nARG:-t\nARG:%4\nARG:@conveyor_agent_state\nARG:;\nARG:set-option\nARG:-u\nARG:-t\nARG:%4\nARG:@conveyor_agent_detail\nARG:;\nARG:set-option\nARG:-u\nARG:-t\nARG:%4\nARG:@conveyor_agent_at\nEND'
eq "$(cat "$T/tmux.log")" "$want_clear" "set clear unsets all three options"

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
  CONVEYOR_TERM_TMUX_BIN="$T/bin/tmux" env -u CONVEYOR_TERM TMUX="$ct_sock,1,0" TMUX_PANE=%7 \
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
claude_expect SessionStart '{"agent_id":null,"parent_session_id":""}' idle ''
claude_expect PreToolUse '{"tool_name":"AskUserQuestion","agent_id":"sub-1"}' '' ''
claude_expect Stop '{"parent_session_id":"parent-1"}' '' ''
claude_expect Stop 'not-json' '' ''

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

echo "ok"

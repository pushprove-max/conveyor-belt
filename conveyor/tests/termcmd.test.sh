#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: `conveyor.sh term <list|read|send|wait>` (commands/term.sh) against an isolated 0700 tmux socket.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

tcmd_start_tmux() { # <dir-var> <sock-var>
  command -v tmux >/dev/null || fail "tmux is required for termcmd tests"
  local _d _sock
  # Short path under /tmp so macOS sockaddr_un.sun_path (103 bytes) is never exceeded.
  _d=$(mktemp -d "${TMPDIR:-/tmp}/cterm.XXXXXX") || fail "cannot create temp socket dir"
  chmod 700 "$_d" || fail "cannot chmod 700 $_d"
  _sock=$_d/tmux.sock
  if [ "${#_sock}" -gt 103 ]; then
    rm -rf "$_d"
    _d=$(mktemp -d /tmp/cterm.XXXXXX) || fail "cannot create short temp socket dir"
    chmod 700 "$_d" || fail "cannot chmod 700 $_d"
    _sock=$_d/tmux.sock
  fi
  env -u TMUX tmux -S "$_sock" new-session -d -s ct-init -x 40 -y 10 "cat" || { rm -rf "$_d"; fail "cannot start isolated tmux"; }
  env -u TMUX tmux -N -S "$_sock" set-option -s exit-empty off || fail "set exit-empty off"
  env -u TMUX tmux -N -S "$_sock" set-option -s exit-unattached off || fail "set exit-unattached off"
  env -u TMUX tmux -N -S "$_sock" set-option -gw remain-on-exit on || fail "set remain-on-exit on"
  env -u TMUX tmux -N -S "$_sock" kill-session -t =ct-init || fail "kill init session"
  printf -v "$1" '%s' "$_d"
  printf -v "$2" '%s' "$_sock"
}

tcmd_stop_tmux() { # <dir> <sock>
  local _d=${1:-} _sock=${2:-}
  if [ -n "$_sock" ] && [ -S "$_sock" ]; then
    env -u TMUX tmux -N -S "$_sock" kill-server >/dev/null 2>&1 || true
  fi
  [ -z "$_d" ] || rm -rf "$_d"
}

tcmd_run() { # <sock> <args...>
  local _sock=$1
  shift
  (cd "$R" && CONVEYOR_TERM_SOCKET="$_sock" loop term "$@")
}

tcmd_wait_dead() { # <sock> <target>
  local _sock=$1 _target=$2
  # Poll tmux directly: tmux sets #{pane_dead}=1 only after reaping the child, and `cat` killed by C-c cannot signal wait-for.
  WAIT_CEILING=5 wait_until "[ \"\$(env -u TMUX tmux -N -S '$_sock' display-message -p -t '$_target' '#{pane_dead}' 2>/dev/null)\" = 1 ]" \
    || fail "pane $_target did not become dead"
}

tcmd_wait_capture() { # <sock> <target> <needle>
  local _sock=$1 _target=$2 _needle=$3
  # Poll capture-pane: `cat` echoing sent keys cannot signal wait-for, and scripted output reaches tmux's buffer asynchronously.
  WAIT_CEILING=5 wait_until "_cap=\$(env -u TMUX tmux -N -S '$_sock' capture-pane -p -J -t '$_target' 2>/dev/null) && grep -qF -- '$_needle' <<<\"\$_cap\"" \
    || fail "pane $_target never showed '$_needle'"
}

# Bug it catches: `term list` diverged from api/terms?state=1 (missing fields, wrong multi-pane waiting aggregation,
# dead session reporting stale state or non-zero paneCount, or unsafe/missing socket silently returning []).
t_termcmdlist() {
  setup '[]'
  local tcmd_d='' tcmd_sock='' out='' rc=0 now p2=''
  tcmd_start_tmux tcmd_d tcmd_sock
  trap 'tcmd_stop_tmux "${tcmd_d:-}" "${tcmd_sock:-}"' EXIT
  now=$(date +%s)

  # Empty running server returns [] with --json and nothing without it (exit 0).
  out=$(tcmd_run "$tcmd_sock" list --json 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$out" = '[]' ] || fail "empty server list --json: rc=$rc out=$out"
  out=$(tcmd_run "$tcmd_sock" list 2>&1); rc=$?
  [ "$rc" = 0 ] && [ -z "$out" ] || fail "empty server list plain: rc=$rc out=$out"

  # Session 1: done with note and metadata.
  env -u TMUX tmux -N -S "$tcmd_sock" new-session -d -s ct-done -x 80 -y 24 "cat" || fail "new ct-done"
  env -u TMUX tmux -N -S "$tcmd_sock" set-option -t =ct-done: @conveyor_kind foreman || fail "opt kind"
  env -u TMUX tmux -N -S "$tcmd_sock" set-option -t =ct-done: @conveyor_repo demo || fail "opt repo"
  env -u TMUX tmux -N -S "$tcmd_sock" set-option -t =ct-done: @conveyor_cli claude || fail "opt cli"
  env -u TMUX tmux -N -S "$tcmd_sock" set-option -t =ct-done: @conveyor_label "Demo Foreman" || fail "opt label"
  env -u TMUX tmux -N -S "$tcmd_sock" set-option -t =ct-done: @conveyor_agent_state done || fail "opt state"
  env -u TMUX tmux -N -S "$tcmd_sock" set-option -t =ct-done: @conveyor_agent_at "$now" || fail "opt at"
  env -u TMUX tmux -N -S "$tcmd_sock" set-option -t =ct-done: @conveyor_agent_done_at "$now" || fail "opt done_at"
  env -u TMUX tmux -N -S "$tcmd_sock" set-option -t =ct-done: @conveyor_agent_note "Checks passed" || fail "opt note"

  # Session 2: two live panes; active pane is working, background pane is waiting (must win aggregation).
  env -u TMUX tmux -N -S "$tcmd_sock" new-session -d -s ct-multi -x 80 -y 24 "cat" || fail "new ct-multi"
  env -u TMUX tmux -N -S "$tcmd_sock" set-option -t =ct-multi: @conveyor_kind lane-fast || fail "opt multi kind"
  env -u TMUX tmux -N -S "$tcmd_sock" set-option -p -t =ct-multi: @conveyor_agent_state working || fail "opt p1 state"
  env -u TMUX tmux -N -S "$tcmd_sock" set-option -p -t =ct-multi: @conveyor_agent_at "$now" || fail "opt p1 at"
  p2=$(env -u TMUX tmux -N -S "$tcmd_sock" split-window -d -P -F '#{pane_id}' -t =ct-multi: "cat") || fail "split ct-multi"
  env -u TMUX tmux -N -S "$tcmd_sock" set-option -p -t "$p2" @conveyor_agent_state waiting || fail "opt p2 state"
  env -u TMUX tmux -N -S "$tcmd_sock" set-option -p -t "$p2" @conveyor_agent_detail permission || fail "opt p2 detail"
  env -u TMUX tmux -N -S "$tcmd_sock" set-option -p -t "$p2" @conveyor_agent_at "$now" || fail "opt p2 at"
  env -u TMUX tmux -N -S "$tcmd_sock" set-option -p -t "$p2" @conveyor_agent_note "Approve command" || fail "opt p2 note"

  # Session 3: dead session (remain-on-exit keeps it with dead=true, paneCount=0, state=null).
  env -u TMUX tmux -N -S "$tcmd_sock" new-session -d -s ct-dead -x 80 -y 24 "exit 0" || fail "new ct-dead"
  tcmd_wait_dead "$tcmd_sock" "=ct-dead:"

  out=$(tcmd_run "$tcmd_sock" list --json 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "term list --json failed (rc=$rc): $out"
  jq -e '
    length == 3
    and (map(select(.id == "ct-done")) | length == 1)
    and (first(.[] | select(.id == "ct-done")) |
      .repo == "demo" and .kind == "foreman" and .cli == "claude" and .label == "Demo Foreman"
      and .state == "done" and .detail == null and .note == "Checks passed"
      and .paneCount == 1 and .dead == false and .attachedCount == 0)
    and (first(.[] | select(.id == "ct-multi")) |
      .state == "waiting" and .detail == "permission" and .note == "Approve command"
      and .paneCount == 2 and .dead == false and .attachedCount == 0)
    and (first(.[] | select(.id == "ct-dead")) |
      .state == null and .detail == null and .note == null
      and .paneCount == 0 and .dead == true and .attachedCount == 0)
  ' <<<"$out" >/dev/null || fail "term list --json mismatch: $out"

  # Plain table output includes key fields.
  out=$(tcmd_run "$tcmd_sock" list 2>&1); rc=$?
  [ "$rc" = 0 ] && grep -qF 'ct-done' <<<"$out" && grep -qF 'waiting' <<<"$out" && grep -qF 'Checks passed' <<<"$out" \
    || fail "term list table failed (rc=$rc): $out"

  # Unsafe socket dir mode (0755 instead of 0700) is refused non-zero.
  chmod 755 "$tcmd_d"
  out=$(tcmd_run "$tcmd_sock" list --json 2>&1); rc=$?
  chmod 700 "$tcmd_d"
  [ "$rc" != 0 ] && grep -qF '0700' <<<"$out" || fail "term list accepted non-0700 socket dir (rc=$rc): $out"

  # Missing socket is refused non-zero (never swallowed as []).
  out=$(tcmd_run "$tcmd_d/missing.sock" list --json 2>&1); rc=$?
  [ "$rc" != 0 ] || fail "term list swallowed missing socket (rc=$rc): $out"

  # Invalid flags exit 2.
  out=$(tcmd_run "$tcmd_sock" list --bogus 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "term list --bogus exit $rc, want 2: $out"

  tcmd_stop_tmux "$tcmd_d" "$tcmd_sock"
  trap - EXIT
}

# Bug it catches: `term read` wrapped lines instead of passing -J, ignored --lines, allowed cross-session --pane
# targeting, matched session prefixes instead of =<id>, or accepted invalid --lines/--pane values.
t_termcmdread() {
  setup '[]'
  local tcmd_d='' tcmd_sock='' out='' rc=0 p_other='' long_line
  tcmd_start_tmux tcmd_d tcmd_sock
  trap 'tcmd_stop_tmux "${tcmd_d:-}" "${tcmd_sock:-}"' EXIT

  long_line='LONGSTART_0123456789_0123456789_0123456789_0123456789_0123456789_LONGEND'
  env -u TMUX tmux -N -S "$tcmd_sock" new-session -d -s ct-read1 -x 30 -y 10 \
    "printf '%s\n' '$long_line'; i=1; while [ \$i -le 70 ]; do printf 'LINE_%02d\n' \$i; i=\$((i+1)); done; cat" \
    || fail "new ct-read1"
  p_other=$(env -u TMUX tmux -N -S "$tcmd_sock" new-session -d -P -F '#{pane_id}' -s ct-read2 -x 30 -y 10 \
    "printf 'OTHER_SESSION\n'; cat") || fail "new ct-read2"
  tcmd_wait_capture "$tcmd_sock" "=ct-read1:" "LINE_70"
  tcmd_wait_capture "$tcmd_sock" "$p_other" "OTHER_SESSION"

  # Unwrapped capture of a long line (> 30 cols) with --lines 100.
  out=$(tcmd_run "$tcmd_sock" read ct-read1 --lines 100 2>&1); rc=$?
  [ "$rc" = 0 ] && grep -qF "$long_line" <<<"$out" || fail "term read did not unwrap long line (rc=$rc): $out"

  # --lines 50 returns at most 50 lines ending at the recent output.
  out=$(tcmd_run "$tcmd_sock" read ct-read1 --lines 50 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(wc -l <<<"$out")" -le 50 ] && grep -qF 'LINE_70' <<<"$out" \
    && ! grep -qF 'LONGSTART_' <<<"$out" || fail "term read --lines 50 wrong (rc=$rc, lines=$(wc -l <<<"$out")): $out"

  # Exact =<id> matching rejects prefix-only id `ct-read`.
  out=$(tcmd_run "$tcmd_sock" read ct-read --lines 50 2>&1); rc=$?
  [ "$rc" != 0 ] || fail "term read matched prefix ct-read instead of exact =ct-read"

  # --pane targeting works for own pane and refuses another session's pane.
  out=$(tcmd_run "$tcmd_sock" read ct-read2 --pane "$p_other" --lines 10 2>&1); rc=$?
  [ "$rc" = 0 ] && grep -qF 'OTHER_SESSION' <<<"$out" || fail "term read --pane own failed (rc=$rc): $out"
  out=$(tcmd_run "$tcmd_sock" read ct-read1 --pane "$p_other" --lines 10 2>&1); rc=$?
  [ "$rc" != 0 ] && grep -qF 'does not belong to session ct-read1' <<<"$out" \
    || fail "term read allowed cross-session pane (rc=$rc): $out"

  # Validation rejects out-of-range --lines and malformed --pane.
  for bad in '0' '10001' 'abc'; do
    out=$(tcmd_run "$tcmd_sock" read ct-read1 --lines "$bad" 2>&1); rc=$?
    [ "$rc" = 2 ] || fail "term read --lines $bad exit $rc, want 2: $out"
  done
  out=$(tcmd_run "$tcmd_sock" read ct-read1 --pane 0 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "term read --pane 0 exit $rc, want 2: $out"

  tcmd_stop_tmux "$tcmd_d" "$tcmd_sock"
  trap - EXIT
}

# Bug it catches: `term send` dropped trailing semicolons, failed to send literal input/interrupt, sent keys to a
# dead pane instead of refusing cleanly, or allowed prefix-only session or cross-session pane targeting.
t_termcmdsend() {
  setup '[]'
  local tcmd_d='' tcmd_sock='' out='' rc=0 p_other='' p_live=''
  tcmd_start_tmux tcmd_d tcmd_sock
  trap 'tcmd_stop_tmux "${tcmd_d:-}" "${tcmd_sock:-}"' EXIT

  p_live=$(env -u TMUX tmux -N -S "$tcmd_sock" new-session -d -P -F '#{pane_id}' -s ct-live -x 80 -y 24 "cat") || fail "new ct-live"
  p_other=$(env -u TMUX tmux -N -S "$tcmd_sock" new-session -d -P -F '#{pane_id}' -s ct-other -x 80 -y 24 "cat") || fail "new ct-other"
  env -u TMUX tmux -N -S "$tcmd_sock" new-session -d -s ct-dead -x 80 -y 24 "exit 0" || fail "new ct-dead"
  tcmd_wait_dead "$tcmd_sock" "=ct-dead:"

  # Literal text with trailing semicolon + --enter reaches the live pane intact.
  out=$(tcmd_run "$tcmd_sock" send ct-live --text "echo hi;" --enter 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "term send live failed (rc=$rc): $out"
  tcmd_wait_capture "$tcmd_sock" "=ct-live:" "echo hi;"

  # --text starting with '-' is treated as literal text, not a tmux flag.
  out=$(tcmd_run "$tcmd_sock" send ct-live --text "-literal" --enter 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "term send leading dash failed (rc=$rc): $out"
  tcmd_wait_capture "$tcmd_sock" "=ct-live:" "-literal"

  # --interrupt delivers C-c and exits `cat`.
  out=$(tcmd_run "$tcmd_sock" send ct-live --interrupt 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "term send --interrupt failed (rc=$rc): $out"
  tcmd_wait_dead "$tcmd_sock" "=ct-live:"

  # Dead pane is refused with a clear error and non-zero exit code.
  out=$(tcmd_run "$tcmd_sock" send ct-dead --text "echo nope" --enter 2>&1); rc=$?
  [ "$rc" != 0 ] && grep -qF 'is dead' <<<"$out" || fail "term send dead pane not refused (rc=$rc): $out"

  # Cross-session pane and prefix-only session id are refused.
  out=$(tcmd_run "$tcmd_sock" send ct-other --text "hi" --pane "$p_live" 2>&1); rc=$?
  [ "$rc" != 0 ] && grep -qF 'does not belong to session ct-other' <<<"$out" \
    || fail "term send cross-session pane not refused (rc=$rc): $out"
  out=$(tcmd_run "$tcmd_sock" send ct-oth --text "hi" 2>&1); rc=$?
  [ "$rc" != 0 ] || fail "term send matched prefix ct-oth"

  # Missing action or unknown flag exits 2.
  out=$(tcmd_run "$tcmd_sock" send ct-other 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "term send empty exit $rc, want 2: $out"
  out=$(tcmd_run "$tcmd_sock" send ct-other --text "hi" --bogus 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "term send --bogus exit $rc, want 2: $out"

  tcmd_stop_tmux "$tcmd_d" "$tcmd_sock"
  trap - EXIT
}

# Bug it catches (#4762 E9): the hook before the update wrote only @conveyor_agent_done_at, so the first prompt that
# `term send` gave Codex after the update erased the end of an unread turn, and the Board's unread mark went.
t_termcmdsendunread() {
  setup '[]'
  local tcmd_d='' tcmd_sock='' out='' rc=0 pane='' prompt d=$T/$CASE
  tcmd_start_tmux tcmd_d tcmd_sock
  trap 'tcmd_stop_tmux "${tcmd_d:-}" "${tcmd_sock:-}"' EXIT
  mkfifo "$d/hooked" || fail "mkfifo"
  # stub: the real Codex needs an account. This one has its process name and calls the real hook for each prompt it reads.
  cat > "$d/tui.sh" <<'EOF'
export CONVEYOR_FOREMAN_SESSION_PID=$$
while read -r text; do
  jq -cn --arg cwd "$PWD" --arg text "$text" '{cwd:$cwd,session_id:"s-old",prompt:$text}' |
    bash "$1" UserPromptSubmit >/dev/null 2>&1
  echo "$text" > "$2"
done
EOF
  pane=$(env -u TMUX tmux -N -S "$tcmd_sock" new-session -d -P -F '#{pane_id}' -s ct-old -x 80 -y 24 -c "$R" \
    -e "CONVEYOR_TERM_SOCKET=$tcmd_sock" -e "CONVEYOR_FOREMAN_DIR=$d/foreman" \
    "exec bash -c 'exec -a codex bash \"\$@\"' _ '$d/tui.sh' '$SRC/../hooks/codex-hook.sh' '$d/hooked'") || fail "new ct-old"
  # All that the old hook left for a finished turn.
  env -u TMUX tmux -N -S "$tcmd_sock" set-option -p -t "$pane" @conveyor_agent_state done \; \
    set-option -p -t "$pane" @conveyor_agent_at 1700000000 \; \
    set-option -p -t "$pane" @conveyor_agent_done_at 1700000000 \; \
    set-option -p -t "$pane" @conveyor_agent_session s-old || fail "old hook options"

  # The second prompt finds done_at empty, and must not erase the end that the first one saved.
  for prompt in first second; do
    out=$(tcmd_run "$tcmd_sock" send ct-old --text "$prompt" --enter 2>&1); rc=$?
    [ "$rc" = 0 ] || fail "term send $prompt failed (rc=$rc): $out"
    out=$(timeout "$(loadlimit 20)" cat "$d/hooked") && [ "$out" = "$prompt" ] || fail "Codex hook did not end for the $prompt prompt: $out"
    # The read that the Board and `term list` share.
    out=$(CONVEYOR_TERM_SOCKET=$tcmd_sock python3 -B -c '
import sys, time
sys.path.insert(0, sys.argv[1])
import dashboard_term_state as s
row, = s._cli_batch_sessions(sys.argv[1] + "/dashboard_term_service.sh", time.monotonic() + 20)
print(row.get("agentState"), s._term_iso_epoch(row.get("agentDoneAt")), row.get("agentLaterTurn"))
' "$SRC/../.claude/scripts" 2>&1)
    [ "$out" = "working 1700000000 True" ] || fail "the $prompt prompt lost the end of the unread turn: $out"
  done

  tcmd_stop_tmux "$tcmd_d" "$tcmd_sock"
  trap - EXIT
}

# Bug it catches: `term wait` failed to exit 0 on matching state, did not exit 124 on timeout, hung instead of
# failing when a session died/disappeared while waiting for a live state, or missed dead sessions on --for exit.
t_termcmdwait() {
  setup '[]'
  local tcmd_d='' tcmd_sock='' out='' rc=0 now state
  tcmd_start_tmux tcmd_d tcmd_sock
  trap 'tcmd_stop_tmux "${tcmd_d:-}" "${tcmd_sock:-}"' EXIT
  now=$(date +%s)

  env -u TMUX tmux -N -S "$tcmd_sock" new-session -d -s ct-done -x 80 -y 24 "cat" || fail "new ct-done"
  env -u TMUX tmux -N -S "$tcmd_sock" set-option -t =ct-done: @conveyor_agent_state done || fail "opt done"
  env -u TMUX tmux -N -S "$tcmd_sock" set-option -t =ct-done: @conveyor_agent_at "$now" || fail "opt done at"

  env -u TMUX tmux -N -S "$tcmd_sock" new-session -d -s ct-work -x 80 -y 24 "cat" || fail "new ct-work"
  env -u TMUX tmux -N -S "$tcmd_sock" set-option -t =ct-work: @conveyor_agent_state working || fail "opt work"
  env -u TMUX tmux -N -S "$tcmd_sock" set-option -t =ct-work: @conveyor_agent_at "$now" || fail "opt work at"

  env -u TMUX tmux -N -S "$tcmd_sock" new-session -d -s ct-dead -x 80 -y 24 "exit 0" || fail "new ct-dead"
  tcmd_wait_dead "$tcmd_sock" "=ct-dead:"

  # Matches done immediately (exit 0).
  out=$(tcmd_run "$tcmd_sock" wait ct-done --for done --timeout 5 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "term wait --for done failed (rc=$rc): $out"

  # Bug it catches (#4762): a wait for done that starts over a minute after the turn ended hung, as the state is idle then.
  env -u TMUX tmux -N -S "$tcmd_sock" set-option -t =ct-done: @conveyor_agent_done_at "$((now - 3600))" || fail "opt old done_at"
  for state in done idle; do
    out=$(tcmd_run "$tcmd_sock" wait ct-done --for "$state" --timeout 2 2>&1); rc=$?
    [ "$rc" = 0 ] || fail "term wait --for $state an hour after the turn failed (rc=$rc): $out"
  done

  # Timeout exits 124 when session stays working.
  out=$(tcmd_run "$tcmd_sock" wait ct-work --for done --timeout 1 2>&1); rc=$?
  [ "$rc" = 124 ] && grep -qF 'timed out' <<<"$out" || fail "term wait timeout exit $rc, want 124: $out"

  # --for exit succeeds on both dead (remain-on-exit) and missing sessions.
  out=$(tcmd_run "$tcmd_sock" wait ct-dead --for exit --timeout 2 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "term wait --for exit dead failed (rc=$rc): $out"
  out=$(tcmd_run "$tcmd_sock" wait ct-absent --for exit --timeout 2 2>&1); rc=$?
  [ "$rc" = 0 ] || fail "term wait --for exit absent failed (rc=$rc): $out"

  # Non-exit waits fail immediately with non-zero exit when session is dead or absent.
  out=$(tcmd_run "$tcmd_sock" wait ct-dead --for done --timeout 5 2>&1); rc=$?
  [ "$rc" = 1 ] && grep -qF 'exited before reaching state done' <<<"$out" \
    || fail "term wait dead --for done exit $rc, want 1: $out"
  out=$(tcmd_run "$tcmd_sock" wait ct-absent --for done --timeout 5 2>&1); rc=$?
  [ "$rc" = 1 ] && grep -qF 'disappeared before reaching state done' <<<"$out" \
    || fail "term wait absent --for done exit $rc, want 1: $out"

  # Invalid --for / --timeout exit 2.
  out=$(tcmd_run "$tcmd_sock" wait ct-done --for bogus --timeout 5 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "term wait --for bogus exit $rc, want 2: $out"
  out=$(tcmd_run "$tcmd_sock" wait ct-done --for done --timeout 0 2>&1); rc=$?
  [ "$rc" = 2 ] || fail "term wait --timeout 0 exit $rc, want 2: $out"

  tcmd_stop_tmux "$tcmd_d" "$tcmd_sock"
  trap - EXIT
}

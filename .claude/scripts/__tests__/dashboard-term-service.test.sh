#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Unit and lifecycle checks for .claude/scripts/dashboard_term_service.sh (issue #3699).
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT=$HERE/../dashboard_term_service.sh
# shellcheck source=conveyor/tests/wait.sh
. "$HERE/../../../conveyor/tests/wait.sh"
# shellcheck source=.claude/scripts/dashboard_term_service.sh
. "$SCRIPT"

T=$(cd "$(mktemp -d "${TMPDIR:-/tmp}"/cts.XXXXXX)" && pwd -P)
REAL_TMUX_PID=''
cleanup() {
  if [ -n "$REAL_TMUX_PID" ]; then
    kill -TERM "$REAL_TMUX_PID" 2>/dev/null || true
    wait "$REAL_TMUX_PID" 2>/dev/null || true
  fi
  rm -rf "$T"
}
trap cleanup EXIT

fails=0
checks=0
fail() { echo "FAIL [dashboard-term-service]: $*" >&2; fails=$((fails + 1)); }
check_eq() {
  checks=$((checks + 1))
  [ "$1" = "$2" ] || fail "$3: got '$1', want '$2'"
}
check_has() {
  checks=$((checks + 1))
  grep -qF -- "$2" <<<"$1" || fail "$3: missing '$2'"
}
check_lacks() {
  checks=$((checks + 1))
  ! grep -qE -- "$2" <<<"$1" || fail "$3: unexpected match '$2'"
}

# Helper: writes a stub tmux binary supporting -N and configurable window-size/no-start behaviour.
make_tmux_stub() {
  local dest=$1 mode=${2:-ok} log=${3:-}
  cat > "$dest" <<EOF
#!/usr/bin/env bash
if [ -n "$log" ]; then
  { printf 'TMUX=%s\n' "\${TMUX-<unset>}"; printf '%s\n' "\$@"; } > "$log"
fi
case "$mode" in
  no-n)
    printf 'tmux: unknown option -- N\nusage: tmux [-2CDlVv]\n' >&2
    exit 1 ;;
  bad-n)
    printf 'unexpected launcher error\n' >&2
    exit 1 ;;
  no-ws)
    for a in "\$@"; do
      if [ "\$a" = "window-size" ]; then
        printf 'unknown option: window-size\n' >&2
        exit 1
      fi
    done ;;
esac
if [ "\${1:-}" = -N ] && [ "\${2:-}" = -S ] && [ "\${3:-}" = /dev/null/conveyor-term-probe ]; then
  printf 'error connecting to /dev/null/conveyor-term-probe (Not a directory)\n' >&2
  exit 1
fi
exit 0
EOF
  chmod +x "$dest"
}

make_infocmp_stub() {
  local dest=$1 rc=$2
  cat > "$dest" <<EOF
#!/usr/bin/env bash
exit $rc
EOF
  chmod +x "$dest"
}

# Case 1 (D1): Linux systemd unit generation & install.
# Bug it catches: conveyor-term systemd unit inheriting Board's 256M MemoryMax cap, omitting -D / Type=simple /
# Restart=on-failure / RuntimeDirectory=conveyor-term / RuntimeDirectoryMode=0700, or restarting an active unit on reinstall.
case_systemd_unit_and_install() {
  local d=$T/linux
  mkdir -p "$d/home" "$d/config" "$d/run" "$d/bin"
  make_tmux_stub "$d/bin/tmux" ok
  make_infocmp_stub "$d/bin/infocmp" 0
  cat > "$d/bin/systemctl" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$d/systemctl.log"
if [ "\${2:-}" = is-active ]; then
  [ -e "$d/active" ] && exit 0 || exit 3
fi
exit 0
EOF
  chmod +x "$d/bin/systemctl"

  env -u CONVEYOR_TERM_SOCKET -u CONVEYOR_TERM_SOCKET_DIR -u CONVEYOR_TERM_CONFIG \
    CONVEYOR_HOST_OS=Linux HOME="$d/home" XDG_CONFIG_HOME="$d/config" XDG_RUNTIME_DIR="$d/run" \
    CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" \
    bash "$SCRIPT" install || { fail "linux install failed"; return; }

  local unit_file=$d/config/systemd/user/conveyor-term.service unit_text
  checks=$((checks + 1))
  [ -f "$unit_file" ] || { fail "systemd unit file not written: $unit_file"; return; }
  unit_text=$(<"$unit_file")
  check_has "$unit_text" 'Type=simple' "systemd Type=simple"
  check_has "$unit_text" 'Restart=on-failure' "systemd Restart=on-failure"
  check_has "$unit_text" 'RuntimeDirectory=conveyor-term' "systemd RuntimeDirectory"
  check_has "$unit_text" 'RuntimeDirectoryMode=0700' "systemd RuntimeDirectoryMode"
  check_has "$unit_text" "ExecStart=\"$d/bin/tmux\" -S \"%t/conveyor-term/tmux.sock\" -f \"$d/config/conveyor/conveyor-term.conf\" -D" "systemd ExecStart -D"
  check_lacks "$unit_text" 'MemoryMax|256M' "systemd unit must have no MemoryMax or 256M cap"

  local st
  st=$(term_stat_uid_mode "$d/run/conveyor-term") || st=''
  check_eq "${st##* }" "700" "linux socket dir mode is 0700"

  local sc_log
  sc_log=$(<"$d/systemctl.log")
  check_has "$sc_log" '--user daemon-reload' "systemd install reloads daemon"
  check_has "$sc_log" '--user enable conveyor-term.service' "systemd install enables unit"
  check_has "$sc_log" '--user start conveyor-term.service' "systemd install starts inactive unit"

  # Reinstall while already active must NOT restart or start again (preserves live shells).
  : > "$d/active"
  : > "$d/systemctl.log"
  env -u CONVEYOR_TERM_SOCKET -u CONVEYOR_TERM_SOCKET_DIR -u CONVEYOR_TERM_CONFIG \
    CONVEYOR_HOST_OS=Linux HOME="$d/home" XDG_CONFIG_HOME="$d/config" XDG_RUNTIME_DIR="$d/run" \
    CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" \
    bash "$SCRIPT" install || { fail "linux reinstall while active failed"; return; }
  sc_log=$(<"$d/systemctl.log")
  check_lacks "$sc_log" '--user (re)?start ' "reinstall must not restart an active conveyor-term service"
}

# Case 2 (D1): macOS launchd plist generation & install.
# Bug it catches: macOS launchd plist missing RunAtLoad, KeepAlive, ThrottleInterval=10, absolute TMUX_BIN, -D,
# XML escaping of special chars, or failing to tighten/verify ~/Library/Caches/conveyor-term to 0700.
case_launchd_unit_and_install() {
  local d=$T/macos
  mkdir -p "$d/home&mac/Library/Caches/conveyor-term" "$d/config" "$d/bin"
  chmod 755 "$d/home&mac/Library/Caches/conveyor-term"
  make_tmux_stub "$d/bin/tmux" ok
  make_infocmp_stub "$d/bin/infocmp" 0
  cat > "$d/bin/launchctl" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$d/launchctl.log"
if [ "\${1:-}" = print ]; then
  [ -e "$d/loaded" ] && exit 0 || exit 113
fi
exit 0
EOF
  chmod +x "$d/bin/launchctl"

  env -u CONVEYOR_TERM_SOCKET -u CONVEYOR_TERM_SOCKET_DIR -u CONVEYOR_TERM_CONFIG \
    CONVEYOR_HOST_OS=Darwin HOME="$d/home&mac" XDG_CONFIG_HOME="$d/config" \
    CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" \
    bash "$SCRIPT" install || { fail "macos install failed"; return; }

  local plist=$d/home\&mac/Library/LaunchAgents/com.conveyor.term.plist plist_text
  checks=$((checks + 1))
  [ -f "$plist" ] || { fail "launchd plist not written: $plist"; return; }
  plist_text=$(<"$plist")
  check_has "$plist_text" '<key>Label</key><string>com.conveyor.term</string>' "launchd label"
  check_has "$plist_text" '<key>RunAtLoad</key><true/>' "launchd RunAtLoad"
  check_has "$plist_text" '<key>KeepAlive</key><true/>' "launchd KeepAlive"
  check_has "$plist_text" '<key>ThrottleInterval</key><integer>10</integer>' "launchd ThrottleInterval=10"
  check_has "$plist_text" "<string>$d/bin/tmux</string><string>-S</string><string>$d/home&amp;mac/Library/Caches/conveyor-term/tmux.sock</string><string>-f</string><string>$d/config/conveyor/conveyor-term.conf</string><string>-D</string>" "launchd ProgramArguments with absolute TMUX_BIN, escaped socket, and -D"
  check_lacks "$plist_text" 'MemoryMax|256M' "launchd plist must have no 256M cap"

  local st lc_log
  st=$(term_stat_uid_mode "$d/home&mac/Library/Caches/conveyor-term") || st=''
  check_eq "${st##* }" "700" "macos socket dir tightened and verified to 0700"

  lc_log=$(<"$d/launchctl.log")
  check_has "$lc_log" 'bootstrap ' "macos install bootstraps unloaded agent"

  # Reinstall while already loaded must NOT bootout or re-bootstrap (preserves live shells).
  : > "$d/loaded"
  : > "$d/launchctl.log"
  env -u CONVEYOR_TERM_SOCKET -u CONVEYOR_TERM_SOCKET_DIR -u CONVEYOR_TERM_CONFIG \
    CONVEYOR_HOST_OS=Darwin HOME="$d/home&mac" XDG_CONFIG_HOME="$d/config" \
    CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" \
    bash "$SCRIPT" install || { fail "macos reinstall while loaded failed"; return; }
  lc_log=$(<"$d/launchctl.log")
  check_lacks "$lc_log" 'bootout|bootstrap' "macos reinstall must not bootout/bootstrap loaded agent"

  # Relative TMUX_BIN must be rejected so launchd never writes a non-absolute binary path.
  local err='' rc=0
  err=$(CONVEYOR_HOST_OS=Darwin HOME="$d/home&mac" XDG_CONFIG_HOME="$d/config" \
    CONVEYOR_TERM_TMUX_BIN="tmux" PATH="$d/bin:$PATH" \
    bash "$SCRIPT" render-unit 2>&1) || rc=$?
  check_eq "$rc" "1" "relative CONVEYOR_TERM_TMUX_BIN rejected"
  check_has "$err" 'refusing unsafe path' "relative TMUX_BIN error text"

  # Uninstall boots out agent and removes plist without deleting any socket file directly.
  python3 -c 'import socket, sys; s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.bind(sys.argv[1]); s.close()' \
    "$d/home&mac/Library/Caches/conveyor-term/tmux.sock"
  : > "$d/launchctl.log"
  env -u CONVEYOR_TERM_SOCKET -u CONVEYOR_TERM_SOCKET_DIR -u CONVEYOR_TERM_CONFIG \
    CONVEYOR_HOST_OS=Darwin HOME="$d/home&mac" XDG_CONFIG_HOME="$d/config" \
    PATH="$d/bin:$PATH" bash "$SCRIPT" uninstall || { fail "macos uninstall failed"; return; }
  lc_log=$(<"$d/launchctl.log")
  check_has "$lc_log" 'bootout ' "macos uninstall calls launchctl bootout"
  checks=$((checks + 1))
  [ ! -e "$plist" ] || fail "macos uninstall did not remove plist"
  checks=$((checks + 1))
  [ -S "$d/home&mac/Library/Caches/conveyor-term/tmux.sock" ] || fail "macos uninstall unlinked socket directly"
}

# Case 3 (D1): Symlink, wrong-owner, and non-0700 socket directory/file refusal.
# Bug it catches: following symlinked socket dirs/files (existing or dangling), accepting a directory owned by another
# UID, or letting term_tmux run against a group/world-accessible socket directory.
case_socket_symlink_owner_mode_guards() {
  local d=$T/sec err='' rc=0
  mkdir -p "$d/home/Library/Caches" "$d/config" "$d/run" "$d/target" "$d/bin"
  make_tmux_stub "$d/bin/tmux" ok
  make_infocmp_stub "$d/bin/infocmp" 0
  printf '#!/usr/bin/env bash\necho "SHOULD NOT RUN" > "%s/ran"\nexit 0\n' "$d" > "$d/bin/systemctl"
  printf '#!/usr/bin/env bash\necho "SHOULD NOT RUN" > "%s/ran"\nexit 0\n' "$d" > "$d/bin/launchctl"
  chmod +x "$d/bin/systemctl" "$d/bin/launchctl"

  # 3a: Existing symlink socket dir on Linux.
  ln -s "$d/target" "$d/run/conveyor-term"
  rc=0
  err=$(env -u CONVEYOR_TERM_SOCKET -u CONVEYOR_TERM_SOCKET_DIR \
    CONVEYOR_HOST_OS=Linux HOME="$d/home" XDG_CONFIG_HOME="$d/config" XDG_RUNTIME_DIR="$d/run" \
    CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" \
    bash "$SCRIPT" install 2>&1) || rc=$?
  check_eq "$rc" "1" "existing symlink socket dir refused on Linux install"
  check_has "$err" 'refusing symlink socket directory' "symlink socket dir error text"
  checks=$((checks + 1))
  [ ! -e "$d/ran" ] || fail "systemctl ran despite symlink socket dir"

  # 3b: Dangling symlink socket dir on macOS.
  ln -s "$d/nonexistent-target" "$d/home/Library/Caches/conveyor-term"
  rc=0
  err=$(env -u CONVEYOR_TERM_SOCKET -u CONVEYOR_TERM_SOCKET_DIR \
    CONVEYOR_HOST_OS=Darwin HOME="$d/home" XDG_CONFIG_HOME="$d/config" \
    CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" \
    bash "$SCRIPT" install 2>&1) || rc=$?
  check_eq "$rc" "1" "dangling symlink socket dir refused on macOS install"
  check_has "$err" 'refusing symlink socket directory' "dangling symlink error text"
  checks=$((checks + 1))
  [ ! -e "$d/nonexistent-target" ] || fail "dangling symlink target was created"

  # 3c: Symlink socket file refused by term_tmux.
  mkdir -p "$d/sockdir"
  chmod 700 "$d/sockdir"
  ln -s "$d/other.sock" "$d/sockdir/tmux.sock"
  rc=0
  err=$(CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" \
    bash "$SCRIPT" tmux list-sessions 2>&1) || rc=$?
  check_eq "$rc" "1" "symlink socket file refused by term_tmux"
  check_has "$err" 'refusing symlink socket' "symlink socket file error text"

  # 3d: Wrong-owner socket directory refused (hermetic stat stub returning uid 99999).
  mkdir -p "$d/wrong-owner-bin" "$d/owned-dir"
  chmod 700 "$d/owned-dir"
  printf '#!/usr/bin/env bash\nprintf "99999 700\\n"\n' > "$d/wrong-owner-bin/stat"
  chmod +x "$d/wrong-owner-bin/stat"
  rc=0
  err=$(CONVEYOR_TERM_SOCKET_DIR="$d/owned-dir" PATH="$d/wrong-owner-bin:$PATH" \
    bash -c '. "$1"; term_ensure_socket_dir "$2"' _ "$SCRIPT" "$d/owned-dir" 2>&1) || rc=$?
  check_eq "$rc" "1" "wrong-owner socket dir refused by term_ensure_socket_dir"
  check_has "$err" 'not owned by uid' "wrong-owner error text"

  # 3e: Loose permissions (0755) rejected by read-only term_verify_socket_dir / term_tmux.
  mkdir -p "$d/loose-dir"
  chmod 755 "$d/loose-dir"
  rc=0
  err=$(CONVEYOR_TERM_SOCKET_DIR="$d/loose-dir" CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" \
    bash "$SCRIPT" tmux list-sessions 2>&1) || rc=$?
  check_eq "$rc" "1" "non-0700 socket dir refused by term_tmux"
  check_has "$err" 'want 0700' "non-0700 mode error text"

  # 3f: BSD stat fallback uses %OMp%OLp so setgid 2700 is caught rather than masked as 700.
  mkdir -p "$d/bsd-stat-bin"
  cat > "$d/bsd-stat-bin/stat" <<'EOF'
#!/usr/bin/env bash
if [ "${1:-}" = -c ]; then exit 1; fi
if [ "${1:-}" = -f ] && [ "${2:-}" = '%u %OMp%OLp' ]; then
  printf '%s 2700\n' "$(id -u)"
  exit 0
fi
exit 1
EOF
  chmod +x "$d/bsd-stat-bin/stat"
  rc=0
  err=$(PATH="$d/bsd-stat-bin:$PATH" \
    bash -c '. "$1"; term_verify_socket_dir "$2"' _ "$SCRIPT" "$d/owned-dir" 2>&1) || rc=$?
  check_eq "$rc" "1" "BSD stat fallback rejects setgid 2700 socket dir"
  check_has "$err" 'want 0700' "BSD stat setgid error text"
}

# Case 4 (D1, D3): Generated config options, terminfo fallback, and capability probes.
# Bug it catches: missing required tmux config directives, broken tmux-256color -> screen-256color fallback,
# failing to gate out old tmux without -N, or failing to omit window-size latest when unsupported.
case_config_terminfo_and_probes() {
  local d=$T/cfg cfg_ok cfg_fb cfg_nows err='' rc=0
  mkdir -p "$d/bin-ok" "$d/bin-fb" "$d/bin-nows" "$d/bin-non" "$d/bin-badn" "$d/out"
  make_tmux_stub "$d/bin-ok/tmux" ok
  make_infocmp_stub "$d/bin-ok/infocmp" 0
  make_tmux_stub "$d/bin-fb/tmux" ok
  make_infocmp_stub "$d/bin-fb/infocmp" 1
  make_tmux_stub "$d/bin-nows/tmux" no-ws
  make_infocmp_stub "$d/bin-nows/infocmp" 0
  make_tmux_stub "$d/bin-non/tmux" no-n
  make_tmux_stub "$d/bin-badn/tmux" bad-n

  # 4a: Full config when terminfo and window-size latest are supported.
  CONVEYOR_TERM_TMUX_BIN="$d/bin-ok/tmux" CONVEYOR_TERM_CONFIG="$d/out/ok.conf" PATH="$d/bin-ok:$PATH" \
    bash "$SCRIPT" write-config || { fail "write-config ok failed"; return; }
  cfg_ok=$(<"$d/out/ok.conf")
  check_has "$cfg_ok" 'set-option -s exit-empty off' "config exit-empty off"
  check_has "$cfg_ok" 'set-option -s exit-unattached off' "config exit-unattached off"
  check_has "$cfg_ok" 'set-option -g status off' "config status off"
  check_has "$cfg_ok" 'set-option -g mouse off' "config mouse off"
  check_has "$cfg_ok" 'set-option -g history-limit 10000' "config history-limit 10000"
  check_has "$cfg_ok" 'set-option -s escape-time 10' "config escape-time 10"
  check_has "$cfg_ok" 'set-option -s set-clipboard off' "config set-clipboard off"
  check_has "$cfg_ok" 'set-option -g prefix None' "config prefix None"
  check_has "$cfg_ok" 'unbind-key C-b' "config unbind-key C-b"
  check_has "$cfg_ok" 'set-option -g default-terminal "tmux-256color"' "config default-terminal tmux-256color"
  check_has "$cfg_ok" 'set-option -gw window-size latest' "config window-size latest when probed"

  local st
  st=$(term_stat_uid_mode "$d/out/ok.conf") || st=''
  check_eq "${st##* }" "600" "written config file mode is 0600"

  # 4b: Terminfo fallback to screen-256color when tmux-256color is absent.
  cfg_fb=$(CONVEYOR_TERM_TMUX_BIN="$d/bin-fb/tmux" PATH="$d/bin-fb:$PATH" bash "$SCRIPT" render-config)
  check_has "$cfg_fb" 'set-option -g default-terminal "screen-256color"' "terminfo fallback to screen-256color"
  check_lacks "$cfg_fb" 'tmux-256color' "no tmux-256color when terminfo is absent"

  # 4c: window-size latest omitted when tmux probe fails.
  cfg_nows=$(CONVEYOR_TERM_TMUX_BIN="$d/bin-nows/tmux" PATH="$d/bin-nows:$PATH" bash "$SCRIPT" render-config)
  check_lacks "$cfg_nows" 'window-size latest' "window-size latest omitted when probe fails"

  # 4d: Old tmux lacking -N is refused by probe.
  rc=0
  err=$(CONVEYOR_TERM_TMUX_BIN="$d/bin-non/tmux" bash "$SCRIPT" probe 2>&1) || rc=$?
  check_eq "$rc" "1" "probe rejects tmux without -N"
  check_has "$err" 'does not support -N' "missing -N error text"

  # 4e: Unrecognized error shape is refused by -N probe allowlist.
  rc=0
  err=$(CONVEYOR_TERM_TMUX_BIN="$d/bin-badn/tmux" bash "$SCRIPT" probe 2>&1) || rc=$?
  check_eq "$rc" "1" "probe rejects unrecognized tmux error output"

  # 4f: Symlink config path refused without modifying target.
  printf 'original\n' > "$d/out/real.conf"
  ln -s "$d/out/real.conf" "$d/out/link.conf"
  rc=0
  err=$(CONVEYOR_TERM_TMUX_BIN="$d/bin-ok/tmux" CONVEYOR_TERM_CONFIG="$d/out/link.conf" PATH="$d/bin-ok:$PATH" \
    bash "$SCRIPT" write-config 2>&1) || rc=$?
  check_eq "$rc" "1" "symlink config path refused"
  check_eq "$(<"$d/out/real.conf")" "original" "symlink config target untouched"
}

# Case 5 (D2): term_tmux passes -N -S "$SOCKET", unsets TMUX, and fails cleanly when socket is absent.
# Bug it catches: Board client calls omitting -N -S or auto-spawning an unmanaged tmux server when socket is absent.
case_term_tmux_args_and_absent() {
  local d=$T/client err='' rc=0
  mkdir -p "$d/sockdir" "$d/bin"
  chmod 700 "$d/sockdir"
  make_tmux_stub "$d/bin/tmux" ok "$d/tmux.args"

  # 5a: Absent socket fails cleanly without invoking tmux or creating a socket.
  rc=0
  err=$(CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" \
    bash -c '. "$1"; term_tmux list-sessions' _ "$SCRIPT" 2>&1) || rc=$?
  check_eq "$rc" "1" "term_tmux fails cleanly when socket is absent"
  check_has "$err" 'socket absent' "absent socket error text"
  checks=$((checks + 1))
  [ ! -e "$d/tmux.args" ] || fail "term_tmux invoked tmux even though socket was absent"
  checks=$((checks + 1))
  [ ! -e "$d/sockdir/tmux.sock" ] || fail "term_tmux created a socket when absent"

  # 5b: Present Unix socket -> term_tmux invokes tmux with -N -S "$SOCKET" and unsets TMUX.
  python3 -c 'import socket, sys; s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.bind(sys.argv[1]); s.close()' "$d/sockdir/tmux.sock"
  TMUX="/tmp/outer,123,0" CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" \
    bash -c '. "$1"; term_tmux list-sessions -F "#{session_name}"' _ "$SCRIPT" \
    || { fail "term_tmux failed with stub and present socket"; return; }
  local want_args
  want_args=$(printf 'TMUX=<unset>\n-N\n-S\n%s\nlist-sessions\n-F\n#{session_name}' "$d/sockdir/tmux.sock")
  check_eq "$(<"$d/tmux.args")" "$want_args" "term_tmux passes -N -S <socket> and unsets TMUX"

  # 5c: Empty args to term_tmux fails with exit 2.
  rc=0
  CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" \
    bash -c '. "$1"; term_tmux' _ "$SCRIPT" 2>/dev/null || rc=$?
  check_eq "$rc" "2" "term_tmux with no subcommand returns 2"
}

# Case 6 (D1, D2, D3): End-to-end verification against real tmux (when installed).
# Bug it catches: generated config rejected by real tmux -D, real tmux auto-spawning on absent or stale socket,
# or term_run unlinking an active server's socket.
case_real_tmux_lifecycle() {
  local real_tmux
  real_tmux=$(command -v tmux 2>/dev/null) || return 0
  local d=$T/real sock err='' rc=0
  mkdir -p "$d/sockdir" "$d/cfg"
  chmod 700 "$d/sockdir"
  sock=$d/sockdir/tmux.sock

  # 6a: Probe succeeds on real tmux.
  CONVEYOR_TERM_TMUX_BIN="$real_tmux" bash "$SCRIPT" probe >/dev/null \
    || { fail "real tmux probe failed ($real_tmux)"; return; }

  # 6b: Absent socket + real tmux new-session -d fails cleanly and never auto-spawns.
  rc=0
  CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_TMUX_BIN="$real_tmux" \
    bash -c '. "$1"; term_tmux new-session -d -s should-not-spawn' _ "$SCRIPT" 2>/dev/null || rc=$?
  check_eq "$rc" "1" "real tmux term_tmux fails cleanly on absent socket"
  checks=$((checks + 1))
  [ ! -e "$sock" ] || fail "real tmux auto-spawned socket on absent socket"

  # 6c: Stale (unbound) socket + real tmux new-session -d fails cleanly (thanks to -N) and never auto-spawns.
  python3 -c 'import socket, sys; s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.bind(sys.argv[1]); s.close()' "$sock"
  rc=0
  err=$(CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_TMUX_BIN="$real_tmux" \
    bash -c '. "$1"; term_tmux new-session -d -s stale-no-spawn' _ "$SCRIPT" 2>&1) || rc=$?
  check_eq "$rc" "1" "real tmux term_tmux -N refuses auto-spawn on stale socket"
  checks=$((checks + 1))
  ! CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_TMUX_BIN="$real_tmux" term_socket_active "$sock" "$real_tmux" \
    || fail "real tmux server was auto-spawned on stale socket"

  # 6d: Foreground term_run starts real tmux -D cleanly on top of stale socket and loads all required options.
  CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_CONFIG="$d/cfg/conveyor-term.conf" \
    CONVEYOR_TERM_TMUX_BIN="$real_tmux" \
    bash "$SCRIPT" run </dev/null >"$d/run.out" 2>"$d/run.err" &
  REAL_TMUX_PID=$!
  # Real foreground tmux server startup; wait_until checks socket liveness with bounded ceiling.
  WAIT_CEILING=15 wait_until "term_socket_active '$sock' '$real_tmux'" "cat '$d/run.err'" \
    || { fail "real tmux foreground server did not become active"; return; }

  local opts_s opts_g srv_pid inode_before inode_after
  opts_s=$(CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_TMUX_BIN="$real_tmux" \
    bash -c '. "$1"; term_tmux show-options -s' _ "$SCRIPT")
  opts_g=$(CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_TMUX_BIN="$real_tmux" \
    bash -c '. "$1"; term_tmux show-options -g' _ "$SCRIPT")
  check_has "$opts_s" 'exit-empty off' "live tmux exit-empty off"
  check_has "$opts_s" 'exit-unattached off' "live tmux exit-unattached off"
  check_has "$opts_s" 'escape-time 10' "live tmux escape-time 10"
  check_has "$opts_s" 'set-clipboard off' "live tmux set-clipboard off"
  check_has "$opts_g" 'status off' "live tmux status off"
  check_has "$opts_g" 'mouse off' "live tmux mouse off"
  check_has "$opts_g" 'history-limit 10000' "live tmux history-limit 10000"
  check_has "$opts_g" 'prefix None' "live tmux prefix None"
  check_eq "$(<"$d/run.err")" "" "real tmux -D loaded config with zero stderr"

  # 6e: Active socket is never unlinked when a second term_run is attempted.
  srv_pid=$(CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_TMUX_BIN="$real_tmux" \
    bash -c '. "$1"; term_tmux display-message -p "#{pid}"' _ "$SCRIPT")
  inode_before=$(python3 -c 'import os, sys; print(os.lstat(sys.argv[1]).st_ino)' "$sock")
  rc=0
  err=$(CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_CONFIG="$d/cfg/conveyor-term.conf" \
    CONVEYOR_TERM_TMUX_BIN="$real_tmux" bash "$SCRIPT" run 2>&1) || rc=$?
  check_eq "$rc" "1" "second term_run refuses to replace active server"
  check_has "$err" 'already active' "active socket refusal text"
  inode_after=$(python3 -c 'import os, sys; print(os.lstat(sys.argv[1]).st_ino)' "$sock")
  check_eq "$inode_after" "$inode_before" "active socket inode preserved (not unlinked)"
  check_eq "$(CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_TMUX_BIN="$real_tmux" \
    bash -c '. "$1"; term_tmux display-message -p "#{pid}"' _ "$SCRIPT")" "$srv_pid" "original tmux server still serving"

  kill -TERM "$REAL_TMUX_PID" 2>/dev/null || true
  wait "$REAL_TMUX_PID" 2>/dev/null || true
  REAL_TMUX_PID=''
}

case_systemd_unit_and_install
case_launchd_unit_and_install
case_socket_symlink_owner_mode_guards
case_config_terminfo_and_probes
case_term_tmux_args_and_absent
case_real_tmux_lifecycle

[ "$fails" -eq 0 ] || exit 1
echo "PASS: dashboard-term-service ($checks checks)"

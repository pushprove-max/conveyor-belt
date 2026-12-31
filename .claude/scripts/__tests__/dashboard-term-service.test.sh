#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Unit and lifecycle checks for .claude/scripts/dashboard_term_service.sh (issue #3699).
set -euo pipefail
unset CONVEYOR_TERM_SOCKET

HERE=$(cd "$(dirname "$0")" && pwd)
SCRIPT=$HERE/../dashboard_term_service.sh
# shellcheck source=conveyor/tests/wait.sh
. "$HERE/../../../conveyor/tests/wait.sh"
# shellcheck source=.conveyor/tests/loadlimit-helper.sh
. "$HERE/../../../.conveyor/tests/loadlimit-helper.sh" # loadlimit: a time limit scaled by the run's load factor
# shellcheck source=.claude/scripts/dashboard_term_service.sh
. "$SCRIPT"
# shellcheck source=.claude/scripts/__tests__/dashboard-term-service.helpers.sh
. "$HERE/dashboard-term-service.helpers.sh"
# shellcheck source=.claude/scripts/__tests__/dashboard-term-service.guards.sh
. "$HERE/dashboard-term-service.guards.sh"

REAL_TMUX_PID=''
ENSURE_TMUX_SOCK=''
# shellcheck source=.claude/scripts/__tests__/socket_fixture.sh
. "$HERE/socket_fixture.sh"
socket_test_dirs '/macos/home&mac/Library/Caches/conveyor-term/tmux.sock'
# Isolate every term_run / run --service call from the host user's live browser runtime directory.
export CB_BROWSER_STATE_DIR=$T/br-state CB_BROWSER_PROFILES_DIR=$T/br-prof
cleanup() {
  if [ -n "$ENSURE_TMUX_SOCK" ]; then
    env -u TMUX tmux -N -S "$ENSURE_TMUX_SOCK" kill-server >/dev/null 2>&1 || true
  fi
  if [ -n "$REAL_TMUX_PID" ]; then
    kill -TERM "$REAL_TMUX_PID" 2>/dev/null || true
    wait "$REAL_TMUX_PID" 2>/dev/null || true
  fi
  socket_finish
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

# Case 1 (D1, D3): Linux systemd unit generation & install.
# Bug it catches: conveyor-term systemd unit inheriting Board's 8G MemoryMax cap, bypassing term_run's
# active-socket guard in ExecStart, dropping UTF-8 locale/SHELL env vars, allowing CR/LF injection,
# deleting the active socket dir on clean exit, or restarting an active unit on reinstall.
case_systemd_unit_and_install() {
  local d=$T/linux script_real
  script_real=$(cd "$(dirname "$SCRIPT")" && pwd -P)/${SCRIPT##*/}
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
    LANG=en_US.UTF-8 LC_CTYPE=en_US.UTF-8 LC_ALL=C.UTF-8 SHELL=/bin/zsh \
    bash "$SCRIPT" install || { fail "linux install failed"; return; }

  local unit_file=$d/config/systemd/user/conveyor-term.service unit_text
  checks=$((checks + 1))
  [ -f "$unit_file" ] || { fail "systemd unit file not written: $unit_file"; return; }
  unit_text=$(<"$unit_file")
  check_has "$unit_text" 'Type=simple' "systemd Type=simple"
  check_has "$unit_text" 'Restart=on-failure' "systemd Restart=on-failure"
  check_has "$unit_text" 'RuntimeDirectory=conveyor-term' "systemd RuntimeDirectory"
  check_has "$unit_text" 'RuntimeDirectoryMode=0700' "systemd RuntimeDirectoryMode"
  check_has "$unit_text" 'RuntimeDirectoryPreserve=yes' "systemd RuntimeDirectoryPreserve=yes"
  check_has "$unit_text" "ExecStart=\"$BASH\" \"$script_real\" run --service" "systemd ExecStart routes through run --service"
  check_has "$unit_text" "Environment=\"CONVEYOR_TERM_TMUX_BIN=$d/bin/tmux\"" "systemd forwards CONVEYOR_TERM_TMUX_BIN"
  check_has "$unit_text" "Environment=\"CONVEYOR_TERM_CONFIG=$d/config/conveyor/conveyor-term.conf\"" "systemd forwards CONVEYOR_TERM_CONFIG"
  check_has "$unit_text" 'Environment="LANG=en_US.UTF-8"' "systemd forwards LANG"
  check_has "$unit_text" 'Environment="LC_CTYPE=en_US.UTF-8"' "systemd forwards LC_CTYPE"
  check_has "$unit_text" 'Environment="LC_ALL=C.UTF-8"' "systemd forwards LC_ALL"
  check_has "$unit_text" 'Environment="SHELL=/bin/zsh"' "systemd forwards SHELL"
  check_lacks "$unit_text" 'MemoryMax|256M' "systemd unit must have no MemoryMax or 256M cap"

  # CR/LF in forwarded locale or SHELL env vars must be refused.
  local err='' rc=0
  err=$(CONVEYOR_HOST_OS=Linux HOME="$d/home" XDG_CONFIG_HOME="$d/config" \
    CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" LANG=$'en_US.UTF-8\nEvil=1' \
    bash "$SCRIPT" render-unit 2>&1) || rc=$?
  check_eq "$rc" "1" "systemd rejects newline in LANG"
  check_has "$err" 'refusing LANG containing newline' "systemd LANG newline error"
  rc=0
  err=$(CONVEYOR_HOST_OS=Linux HOME="$d/home" XDG_CONFIG_HOME="$d/config" \
    CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" SHELL=$'/bin/zsh\rEvil=1' \
    bash "$SCRIPT" render-unit 2>&1) || rc=$?
  check_eq "$rc" "1" "systemd rejects CR in SHELL"
  check_has "$err" 'refusing SHELL containing newline' "systemd SHELL CR error"

  # Custom CONVEYOR_TERM_SOCKET_DIR is forwarded for run --service.
  local custom_unit
  custom_unit=$(CONVEYOR_HOST_OS=Linux HOME="$d/home" XDG_CONFIG_HOME="$d/config" \
    CONVEYOR_TERM_SOCKET_DIR="$d/custom-sock/" CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" \
    bash "$SCRIPT" render-unit) || { fail "systemd custom socket dir render failed"; return; }
  check_has "$custom_unit" "Environment=\"CONVEYOR_TERM_SOCKET_DIR=$d/custom-sock\"" "systemd forwards stripped CONVEYOR_TERM_SOCKET_DIR"

  local st
  st=$(term_stat_uid_mode "$unit_file") || st=''
  check_eq "${st##* }" "600" "systemd unit file mode is 0600 (umask 077)"
  st=$(term_stat_uid_mode "$d/run/conveyor-term") || st=''
  check_eq "${st##* }" "700" "linux socket dir mode is 0700"

  # Custom socket paths must omit RuntimeDirectory / RuntimeDirectoryMode.
  local custom_sock_unit custom_dir_unit
  custom_sock_unit=$(CONVEYOR_HOST_OS=Linux HOME="$d/home" XDG_CONFIG_HOME="$d/config" \
    CONVEYOR_TERM_SOCKET="$d/custom/t.sock" CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" \
    bash "$SCRIPT" render-unit)
  check_lacks "$custom_sock_unit" 'RuntimeDirectory' "systemd omits RuntimeDirectory for CONVEYOR_TERM_SOCKET"
  check_has "$custom_sock_unit" "Environment=\"CONVEYOR_TERM_SOCKET=$d/custom/t.sock\"" "systemd forwards custom CONVEYOR_TERM_SOCKET"
  custom_dir_unit=$(CONVEYOR_HOST_OS=Linux HOME="$d/home" XDG_CONFIG_HOME="$d/config" \
    CONVEYOR_TERM_SOCKET_DIR="$d/customdir" CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" \
    bash "$SCRIPT" render-unit)
  check_lacks "$custom_dir_unit" 'RuntimeDirectory' "systemd omits RuntimeDirectory for CONVEYOR_TERM_SOCKET_DIR"
  check_has "$custom_dir_unit" "Environment=\"CONVEYOR_TERM_SOCKET_DIR=$d/customdir\"" "systemd forwards custom CONVEYOR_TERM_SOCKET_DIR"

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

# Case 2 (D1, D3): macOS launchd plist generation & install.
# Bug it catches: macOS launchd plist missing RunAtLoad, SuccessfulExit=false KeepAlive, ThrottleInterval=10,
# routing through run --service, UTF-8 locale/SHELL forwarding, CR/LF rejection, XML escaping of special chars,
# or failing to tighten/verify ~/Library/Caches/conveyor-term to 0700.
case_launchd_unit_and_install() {
  local d=$T/macos script_real
  script_real=$(cd "$(dirname "$SCRIPT")" && pwd -P)/${SCRIPT##*/}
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
    LANG=en_US.UTF-8 LC_CTYPE=en_US.UTF-8 LC_ALL=C.UTF-8 SHELL=/bin/zsh \
    bash "$SCRIPT" install || { fail "macos install failed"; return; }

  local plist=$d/home\&mac/Library/LaunchAgents/com.conveyor.term.plist plist_text
  checks=$((checks + 1))
  [ -f "$plist" ] || { fail "launchd plist not written: $plist"; return; }
  plist_text=$(<"$plist")
  check_has "$plist_text" '<key>Label</key><string>com.conveyor.term</string>' "launchd label"
  check_has "$plist_text" '<key>RunAtLoad</key><true/>' "launchd RunAtLoad"
  check_has "$plist_text" '<key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>' "launchd KeepAlive avoids looping on exit 0"
  check_has "$plist_text" '<key>ThrottleInterval</key><integer>10</integer>' "launchd ThrottleInterval=10"
  check_has "$plist_text" "<key>ProgramArguments</key><array><string>$BASH</string><string>$script_real</string><string>run</string><string>--service</string></array>" "launchd ProgramArguments routes through run --service"
  check_has "$plist_text" "<key>CONVEYOR_TERM_TMUX_BIN</key><string>$d/bin/tmux</string>" "launchd forwards CONVEYOR_TERM_TMUX_BIN"
  check_has "$plist_text" "<key>CONVEYOR_TERM_SOCKET</key><string>$d/home&amp;mac/Library/Caches/conveyor-term/tmux.sock</string>" "launchd forwards XML-escaped CONVEYOR_TERM_SOCKET"
  check_has "$plist_text" "<key>CONVEYOR_TERM_CONFIG</key><string>$d/config/conveyor/conveyor-term.conf</string>" "launchd forwards CONVEYOR_TERM_CONFIG"
  check_has "$plist_text" '<key>LANG</key><string>en_US.UTF-8</string>' "launchd forwards LANG"
  check_has "$plist_text" '<key>LC_CTYPE</key><string>en_US.UTF-8</string>' "launchd forwards LC_CTYPE"
  check_has "$plist_text" '<key>LC_ALL</key><string>C.UTF-8</string>' "launchd forwards LC_ALL"
  check_has "$plist_text" '<key>SHELL</key><string>/bin/zsh</string>' "launchd forwards SHELL"
  check_lacks "$plist_text" 'MemoryMax|256M' "launchd plist must have no 256M cap"

  # CR/LF in PATH or forwarded locale/SHELL must be refused on launchd too.
  local err='' rc=0
  err=$(CONVEYOR_HOST_OS=Darwin HOME="$d/home&mac" XDG_CONFIG_HOME="$d/config" \
    CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH"$'\n/bad' \
    "$BASH" "$SCRIPT" render-unit 2>&1) || rc=$?
  check_eq "$rc" "1" "launchd rejects newline in PATH"
  check_has "$err" 'refusing PATH containing newline' "launchd PATH newline error"
  rc=0
  err=$(CONVEYOR_HOST_OS=Darwin HOME="$d/home&mac" XDG_CONFIG_HOME="$d/config" \
    CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" LC_CTYPE=$'en_US.UTF-8\rbad' \
    bash "$SCRIPT" render-unit 2>&1) || rc=$?
  check_eq "$rc" "1" "launchd rejects CR in LC_CTYPE"
  check_has "$err" 'refusing LC_CTYPE containing newline' "launchd LC_CTYPE CR error"

  local st lc_log
  st=$(term_stat_uid_mode "$plist") || st=''
  check_eq "${st##* }" "600" "launchd plist mode is 0600 (umask 077)"
  st=$(term_stat_uid_mode "$d/home&mac/Library/Caches/conveyor-term") || st=''
  check_eq "${st##* }" "700" "macos socket dir tightened and verified to 0700"

  lc_log=$(<"$d/launchctl.log")
  check_has "$lc_log" 'bootstrap ' "macos install bootstraps unloaded agent"

  # Reinstall with unchanged plist while already loaded and active must NOT bootout or re-bootstrap (preserves live shells).
  : > "$d/loaded"
  : > "$d/launchctl.log"
  python3 -c 'import socket, sys; s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.bind(sys.argv[1]); s.close()' \
    "$d/home&mac/Library/Caches/conveyor-term/tmux.sock"
  env -u CONVEYOR_TERM_SOCKET -u CONVEYOR_TERM_SOCKET_DIR -u CONVEYOR_TERM_CONFIG \
    CONVEYOR_HOST_OS=Darwin HOME="$d/home&mac" XDG_CONFIG_HOME="$d/config" \
    CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" \
    LANG=en_US.UTF-8 LC_CTYPE=en_US.UTF-8 LC_ALL=C.UTF-8 SHELL=/bin/zsh \
    bash "$SCRIPT" install || { fail "macos reinstall while loaded failed"; return; }
  lc_log=$(<"$d/launchctl.log")
  check_lacks "$lc_log" 'bootout|bootstrap' "macos reinstall must not bootout/bootstrap loaded active agent"
  rm -f "$d/home&mac/Library/Caches/conveyor-term/tmux.sock"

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
  # Read-only show-environment probe passes; any mutating systemctl call fails this symlink guard test.
  cat > "$d/bin/systemctl" <<EOF
#!/usr/bin/env bash
case " \$* " in *" show-environment "*) exit 0 ;; esac
echo "SHOULD NOT RUN: \$*" > "$d/ran"
exit 0
EOF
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
# Bug it catches: stripped tmux prefix/status/focus/extended-keys/passthrough/terminal-features/user-config directives,
# emitting tmux 3.3+/3.4+ options on tmux 3.2, broken tmux-256color -> screen-256color fallback,
# failing to gate out old tmux without -N, or failing to omit window-size latest when unsupported.
case_config_terminfo_and_probes() {
  local d=$T/cfg cfg_ok cfg_fb cfg_nows cfg_32 cfg_noek err='' rc=0
  mkdir -p "$d/bin-ok" "$d/bin-fb" "$d/bin-nows" "$d/bin-32" "$d/bin-noek" "$d/bin-non" "$d/bin-badn" "$d/out"
  make_tmux_stub "$d/bin-ok/tmux" ok
  make_infocmp_stub "$d/bin-ok/infocmp" 0
  make_tmux_stub "$d/bin-fb/tmux" ok
  make_infocmp_stub "$d/bin-fb/infocmp" 1
  make_tmux_stub "$d/bin-nows/tmux" no-ws
  make_infocmp_stub "$d/bin-nows/infocmp" 0
  make_tmux_stub "$d/bin-32/tmux" tmux32
  make_infocmp_stub "$d/bin-32/infocmp" 0
  make_tmux_stub "$d/bin-noek/tmux" no-extkeys
  make_infocmp_stub "$d/bin-noek/infocmp" 0
  make_tmux_stub "$d/bin-non/tmux" no-n
  make_tmux_stub "$d/bin-badn/tmux" bad-n

  # 4a: Full config when terminfo and tmux 3.6 features are supported.
  CONVEYOR_TERM_TMUX_BIN="$d/bin-ok/tmux" CONVEYOR_TERM_CONFIG="$d/out/ok.conf" PATH="$d/bin-ok:$PATH" \
    bash "$SCRIPT" write-config || { fail "write-config ok failed"; return; }
  cfg_ok=$(<"$d/out/ok.conf")
  check_has "$cfg_ok" 'set-option -s exit-empty off' "config exit-empty off"
  check_has "$cfg_ok" 'set-option -s exit-unattached off' "config exit-unattached off"
  check_has "$cfg_ok" 'set-option -gw remain-on-exit on' "config remain-on-exit on"
  check_has "$cfg_ok" 'set-option -g status on' "config status on"
  check_has "$cfg_ok" 'set-option -g mouse on' "config mouse on"
  check_has "$cfg_ok" 'set-option -g history-limit 10000' "config history-limit 10000"
  check_has "$cfg_ok" 'set-option -s escape-time 10' "config escape-time 10"
  check_has "$cfg_ok" 'set-option -s focus-events on' "config focus-events on"
  # set-clipboard on lets plain app-originated OSC 52 writes work; ct-term.js ignores browser ? queries,
  # while tmux answers ? locally from its own top paste buffer.
  check_has "$cfg_ok" 'set-option -s set-clipboard on' "config set-clipboard on"
  check_lacks "$cfg_ok" 'prefix None|unbind-key C-b' "config preserves default tmux prefix"
  check_has "$cfg_ok" 'set-option -g default-terminal "tmux-256color"' "config default-terminal tmux-256color"
  check_has "$cfg_ok" 'set-environment -g CONVEYOR_TERM 1' "config sets CONVEYOR_TERM=1"
  check_has "$cfg_ok" 'set-option -gw window-size latest' "config window-size latest when probed"
  check_has "$cfg_ok" 'set-option -s extended-keys on' "config extended-keys on when probed"
  check_has "$cfg_ok" 'set-option -gw allow-passthrough on' "config allow-passthrough on when probed"
  check_has "$cfg_ok" "set-option -as terminal-features 'xterm*:RGB:hyperlinks:usstyle'" "config xterm terminal-features"
  check_has "$cfg_ok" "set-option -as terminal-features 'tmux*:RGB:hyperlinks:usstyle'" "config tmux terminal-features"
  check_eq "$(tail -n 1 "$d/out/ok.conf")" 'source-file -q ~/.tmux.conf' "config sources ~/.tmux.conf last"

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

  # 4c2: tmux 3.2 omits allow-passthrough and hyperlinks while keeping RGB:usstyle and extended-keys.
  cfg_32=$(CONVEYOR_TERM_TMUX_BIN="$d/bin-32/tmux" PATH="$d/bin-32:$PATH" bash "$SCRIPT" render-config)
  check_lacks "$cfg_32" 'allow-passthrough|hyperlinks' "tmux 3.2 omits allow-passthrough and hyperlinks"
  check_has "$cfg_32" "set-option -as terminal-features 'xterm*:RGB:usstyle'" "tmux 3.2 keeps xterm RGB:usstyle"
  check_has "$cfg_32" "set-option -as terminal-features 'tmux*:RGB:usstyle'" "tmux 3.2 keeps tmux RGB:usstyle"
  check_has "$cfg_32" 'set-option -s extended-keys on' "tmux 3.2 keeps extended-keys on"

  # 4c3: extended-keys omitted when tmux probe rejects it.
  cfg_noek=$(CONVEYOR_TERM_TMUX_BIN="$d/bin-noek/tmux" PATH="$d/bin-noek:$PATH" bash "$SCRIPT" render-config)
  check_lacks "$cfg_noek" 'extended-keys' "extended-keys omitted when probe fails"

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

# Case 4b (#4015): render-config exports CONVEYOR_TERM_SOCKET (escaped for tmux) only for non-default sockets
# and refuses invalid values; a managed server on a custom socket path propagates it so hooks/term-state.sh can write state there.
# Bug it catches: removing the CONVEYOR_TERM=1 bypass breaking managed servers on custom socket paths,
# exporting CONVEYOR_TERM_SOCKET for the default socket (making board/service installs treat it as custom),
# special characters breaking tmux config parsing, or bad CONVEYOR_TERM_SOCKET being silently omitted.
case_config_socket_env_and_term_state() {
  local d=$T/cfg-sock cfg_sock cfg_def special_sock err='' rc=0 real_tmux
  mkdir -p "$d/bin-ok" "$d/out" "$d/run" "$d/home"
  make_tmux_stub "$d/bin-ok/tmux" ok
  make_infocmp_stub "$d/bin-ok/infocmp" 0

  # Default Linux and macOS sockets (even when CONVEYOR_TERM_SOCKET pins the default path, as launchd does)
  # must not export CONVEYOR_TERM_SOCKET into managed panes.
  cfg_def=$(CONVEYOR_HOST_OS=Linux XDG_RUNTIME_DIR="$d/run" CONVEYOR_TERM_TMUX_BIN="$d/bin-ok/tmux" PATH="$d/bin-ok:$PATH" \
    bash "$SCRIPT" render-config) || { fail "render-config for default Linux socket failed"; return; }
  check_lacks "$cfg_def" 'CONVEYOR_TERM_SOCKET' "config omits CONVEYOR_TERM_SOCKET for default Linux socket"
  cfg_def=$(CONVEYOR_HOST_OS=Linux XDG_RUNTIME_DIR="$d/run" CONVEYOR_TERM_SOCKET="$d/run/conveyor-term/tmux.sock" \
    CONVEYOR_TERM_TMUX_BIN="$d/bin-ok/tmux" PATH="$d/bin-ok:$PATH" \
    bash "$SCRIPT" render-config) || { fail "render-config for explicit default Linux socket failed"; return; }
  check_lacks "$cfg_def" 'CONVEYOR_TERM_SOCKET' "config omits CONVEYOR_TERM_SOCKET when matching default Linux socket"
  cfg_def=$(CONVEYOR_HOST_OS=Darwin HOME="$d/home" CONVEYOR_TERM_SOCKET="$d/home/Library/Caches/conveyor-term/tmux.sock" \
    CONVEYOR_TERM_TMUX_BIN="$d/bin-ok/tmux" PATH="$d/bin-ok:$PATH" \
    bash "$SCRIPT" render-config) || { fail "render-config for explicit default macOS socket failed"; return; }
  check_lacks "$cfg_def" 'CONVEYOR_TERM_SOCKET' "config omits CONVEYOR_TERM_SOCKET when matching default macOS socket"

  cfg_sock=$(CONVEYOR_TERM_SOCKET_DIR="$d/sdir/" CONVEYOR_TERM_TMUX_BIN="$d/bin-ok/tmux" PATH="$d/bin-ok:$PATH" \
    bash "$SCRIPT" render-config) || { fail "render-config with CONVEYOR_TERM_SOCKET_DIR failed"; return; }
  check_has "$cfg_sock" "set-environment -g CONVEYOR_TERM_SOCKET '$d/sdir/tmux.sock'" "config sets CONVEYOR_TERM_SOCKET from dir"
  special_sock="$d/a'b \$c/my.sock"
  cfg_sock=$(CONVEYOR_TERM_SOCKET="$special_sock" CONVEYOR_TERM_TMUX_BIN="$d/bin-ok/tmux" PATH="$d/bin-ok:$PATH" \
    bash "$SCRIPT" render-config) || { fail "render-config with special CONVEYOR_TERM_SOCKET failed"; return; }
  check_has "$cfg_sock" "set-environment -g CONVEYOR_TERM_SOCKET '$d/a'\''b \$c/my.sock'" "config single-quote escapes CONVEYOR_TERM_SOCKET"
  rc=0
  err=$(CONVEYOR_TERM_SOCKET="relative/bad.sock" CONVEYOR_TERM_TMUX_BIN="$d/bin-ok/tmux" PATH="$d/bin-ok:$PATH" \
    bash "$SCRIPT" render-config 2>&1) || rc=$?
  check_eq "$rc" "1" "render-config rejects invalid CONVEYOR_TERM_SOCKET"
  check_has "$err" 'refusing unsafe path' "invalid CONVEYOR_TERM_SOCKET error text"

  if real_tmux=$(command -v tmux 2>/dev/null); then
    local custom_dir=$d/custom custom_sock custom_cfg fifo term_state_sh got_cts pane_id
    mkdir -p "$custom_dir"
    chmod 700 "$custom_dir"
    custom_sock=$custom_dir/custom.sock
    custom_cfg=$d/out/custom.conf
    fifo=$d/custom.fifo
    mkfifo "$fifo"
    term_state_sh=$HERE/../../../hooks/term-state.sh
    ENSURE_TMUX_SOCK=$custom_sock
    CONVEYOR_TERM_SOCKET="$custom_sock" CONVEYOR_TERM_CONFIG="$custom_cfg" CONVEYOR_TERM_TMUX_BIN="$real_tmux" \
      bash "$SCRIPT" write-config || { fail "write-config for custom socket failed"; return; }
    env -u TMUX -u CONVEYOR_TERM -u CONVEYOR_TERM_SOCKET CONVEYOR_TERM_TMUX_BIN="$real_tmux" \
      "$real_tmux" -S "$custom_sock" -f "$custom_cfg" new-session -d -s managed \
      "bash -c 'bash \"\$1\" set waiting permission; printf \"%s|%s\\n\" \"\${CONVEYOR_TERM_SOCKET:-}\" \"\${TMUX_PANE:-}\" > \"\$2\"' _ '$term_state_sh' '$fifo'" \
      || { fail "could not start managed custom-socket tmux server"; return; }
    IFS='|' read -r got_cts pane_id < <(timeout "$(loadlimit 10)" cat "$fifo") \
      || { fail "managed custom-socket pane did not finish"; return; }
    check_eq "$got_cts" "$custom_sock" "managed pane received CONVEYOR_TERM_SOCKET from config"
    check_eq "$(env -u TMUX "$real_tmux" -N -S "$custom_sock" show-option -p -t "$pane_id" -qv @conveyor_agent_state)" \
      "waiting" "term-state wrote waiting state on custom managed socket"
    check_eq "$(env -u TMUX "$real_tmux" -N -S "$custom_sock" show-option -p -t "$pane_id" -qv @conveyor_agent_detail)" \
      "permission" "term-state wrote permission detail on custom managed socket"
    env -u TMUX "$real_tmux" -N -S "$custom_sock" kill-server >/dev/null 2>&1 || true
    ENSURE_TMUX_SOCK=''
  fi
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
  mkdir -p "$d/sockdir" "$d/cfg" "$d/home"
  chmod 700 "$d/sockdir"
  sock=$d/sockdir/tmux.sock
  # Verify ~/.tmux.conf overrides load after managed defaults without touching the host's ~/.tmux.conf.
  printf 'set-option -g base-index 1\n' > "$d/home/.tmux.conf"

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
  HOME="$d/home" CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_CONFIG="$d/cfg/conveyor-term.conf" \
    CONVEYOR_TERM_TMUX_BIN="$real_tmux" \
    bash "$SCRIPT" run </dev/null >"$d/run.out" 2>"$d/run.err" &
  REAL_TMUX_PID=$!
  # Real foreground tmux server startup; wait_until checks socket liveness with bounded ceiling.
  WAIT_CEILING=15 wait_until "term_socket_active '$sock' '$real_tmux'" "cat '$d/run.err'" \
    || { fail "real tmux foreground server did not become active"; return; }

  local opts_s opts_g opts_w srv_pid inode_before inode_after
  opts_s=$(CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_TMUX_BIN="$real_tmux" \
    bash -c '. "$1"; term_tmux show-options -s' _ "$SCRIPT")
  opts_g=$(CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_TMUX_BIN="$real_tmux" \
    bash -c '. "$1"; term_tmux show-options -g' _ "$SCRIPT")
  opts_w=$(CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_TMUX_BIN="$real_tmux" \
    bash -c '. "$1"; term_tmux show-options -gw' _ "$SCRIPT")
  check_has "$opts_s" 'exit-empty off' "live tmux exit-empty off"
  check_has "$opts_s" 'exit-unattached off' "live tmux exit-unattached off"
  check_has "$opts_s" 'escape-time 10' "live tmux escape-time 10"
  check_has "$opts_s" 'focus-events on' "live tmux focus-events on"
  check_has "$opts_s" 'set-clipboard on' "live tmux set-clipboard on"
  check_has "$opts_s" 'extended-keys on' "live tmux extended-keys on"
  check_has "$opts_s" 'xterm*:RGB:' "live tmux xterm RGB terminal-features"
  check_has "$opts_s" 'tmux*:RGB:' "live tmux tmux RGB terminal-features"
  check_has "$opts_s" ':usstyle' "live tmux usstyle terminal-features"
  if term_tmux_version_at_least "$real_tmux" 3 4; then
    check_has "$opts_s" ':hyperlinks:' "live tmux hyperlinks terminal-features"
  fi
  if term_tmux_version_at_least "$real_tmux" 3 3; then
    check_has "$opts_w" 'allow-passthrough on' "live tmux allow-passthrough on"
  fi
  check_has "$opts_g" 'status on' "live tmux status on"
  check_has "$opts_g" 'mouse on' "live tmux mouse on"
  check_has "$opts_g" 'history-limit 10000' "live tmux history-limit 10000"
  check_has "$opts_g" 'prefix C-b' "live tmux default prefix C-b"
  check_has "$opts_g" 'base-index 1' "live tmux loaded ~/.tmux.conf override"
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

  # 6f/6g: run --service guards against active sockets and symlinks without restarting or replacing the server.
  check_run_service_guard "$d" "$real_tmux" "$sock" "$srv_pid" "$inode_before"

  kill -TERM "$REAL_TMUX_PID" 2>/dev/null || true
  wait "$REAL_TMUX_PID" 2>/dev/null || true
  REAL_TMUX_PID=''
}

# Helper for case_real_tmux_lifecycle (6f, 6g): verifies run --service active-socket exit 0, unknown flag exit 2,
# and symlink socket directory refusal against the already-running real tmux server.
check_run_service_guard() {
  local d=$1 real_tmux=$2 sock=$3 srv_pid=$4 inode_before=$5 err='' inode_after='' rc=0
  # 6f: run --service exits 0 on an active socket (prevents systemd/launchd restart loops) without touching it,
  # and unknown run flags are refused with exit 2.
  err=$(CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_CONFIG="$d/cfg/conveyor-term.conf" \
    CONVEYOR_TERM_TMUX_BIN="$real_tmux" bash "$SCRIPT" run --service 2>&1) || rc=$?
  check_eq "$rc" "0" "run --service exits 0 on active socket"
  check_has "$err" 'already active' "run --service logs active socket message"
  inode_after=$(python3 -c 'import os, sys; print(os.lstat(sys.argv[1]).st_ino)' "$sock")
  check_eq "$inode_after" "$inode_before" "run --service preserves active socket inode"
  check_eq "$(CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_TMUX_BIN="$real_tmux" \
    bash -c '. "$1"; term_tmux display-message -p "#{pid}"' _ "$SCRIPT")" "$srv_pid" "run --service keeps original tmux server"
  rc=0
  err=$(CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_CONFIG="$d/cfg/conveyor-term.conf" \
    CONVEYOR_TERM_TMUX_BIN="$real_tmux" bash "$SCRIPT" run --bogus 2>&1) || rc=$?
  check_eq "$rc" "2" "run rejects unknown option"
  check_has "$err" 'unknown run option' "run unknown option error"

  # 6g: run --service still refuses symlink socket dirs instead of returning 0.
  ln -s "$d/sockdir" "$d/linkdir"
  rc=0
  err=$(CONVEYOR_TERM_SOCKET_DIR="$d/linkdir" CONVEYOR_TERM_CONFIG="$d/cfg/conveyor-term.conf" \
    CONVEYOR_TERM_TMUX_BIN="$real_tmux" bash "$SCRIPT" run --service 2>&1) || rc=$?
  check_eq "$rc" "1" "run --service still refuses symlink socket dir"
  check_has "$err" 'refusing symlink socket directory' "run --service symlink error"
}

# Case 7 (D1, D3): On-demand term_ensure_server creates a private 0700 socket dir, starts tmux detached, and is idempotent.
# Bug it catches: ensure failing to create a missing 0700 socket dir / 0600 config, failing to keep tmux alive with
# exit-empty off, restarting an active server on repeat ensure, or following a symlinked socket directory.
case_term_ensure_server() {
  local real_tmux
  real_tmux=$(command -v tmux 2>/dev/null) || return 0
  local d=$T/ensure sock_dir sock cfg st srv_pid inode_before inode_after rc=0 err=''
  mkdir -p "$d/bin" "$d/cfg" "$d/target" "$d/home"
  # Force the direct detached tmux path so this case never depends on or creates units in the host's user bus.
  printf '#!/usr/bin/env bash\nexit 1\n' > "$d/bin/systemctl"
  printf '#!/usr/bin/env bash\necho "unexpected systemd-run call in direct-start test" >&2\nexit 1\n' > "$d/bin/systemd-run"
  chmod +x "$d/bin/systemctl" "$d/bin/systemd-run"
  sock_dir=$d/sockdir
  sock=$sock_dir/tmux.sock
  cfg=$d/cfg/conveyor-term.conf
  ENSURE_TMUX_SOCK=$sock

  # 7a: Missing socket dir + absent server -> ensure creates 0700 dir, 0600 config, and starts detached tmux
  # inheriting UTF-8 locale and SHELL (no LC_ALL=C forced onto start-server).
  HOME="$d/home" CONVEYOR_TERM_SOCKET_DIR="$sock_dir" CONVEYOR_TERM_CONFIG="$cfg" CONVEYOR_TERM_TMUX_BIN="$real_tmux" \
    LANG=en_US.UTF-8 LC_CTYPE=en_US.UTF-8 LC_ALL=en_US.UTF-8 SHELL=/bin/zsh \
    PATH="$d/bin:$PATH" bash "$SCRIPT" ensure || { fail "ensure failed to start detached tmux server"; return; }
  st=$(term_stat_uid_mode "$sock_dir") || st=''
  check_eq "${st##* }" "700" "ensure creates socket dir with mode 0700"
  st=$(term_stat_uid_mode "$cfg") || st=''
  check_eq "${st##* }" "600" "ensure writes managed config with mode 0600"
  checks=$((checks + 1))
  term_socket_active "$sock" "$real_tmux" || { fail "ensure did not leave active tmux server"; return; }

  local opts_s srv_env
  opts_s=$(CONVEYOR_TERM_SOCKET_DIR="$sock_dir" CONVEYOR_TERM_TMUX_BIN="$real_tmux" \
    bash -c '. "$1"; term_tmux show-options -s' _ "$SCRIPT")
  check_has "$opts_s" 'exit-empty off' "ensure server has exit-empty off"
  check_has "$opts_s" 'exit-unattached off' "ensure server has exit-unattached off"
  srv_env=$(CONVEYOR_TERM_SOCKET_DIR="$sock_dir" CONVEYOR_TERM_TMUX_BIN="$real_tmux" \
    bash -c '. "$1"; term_tmux show-environment -g' _ "$SCRIPT")
  check_has "$srv_env" 'LANG=en_US.UTF-8' "ensure server inherits LANG"
  check_has "$srv_env" 'LC_CTYPE=en_US.UTF-8' "ensure server inherits LC_CTYPE"
  check_has "$srv_env" 'LC_ALL=en_US.UTF-8' "ensure server inherits LC_ALL"
  check_has "$srv_env" 'SHELL=/bin/zsh' "ensure server inherits SHELL"
  check_lacks "$srv_env" '^LC_ALL=C$' "ensure server must not force LC_ALL=C"

  # 7b: Repeat ensure is idempotent (same PID and socket inode).
  srv_pid=$(CONVEYOR_TERM_SOCKET_DIR="$sock_dir" CONVEYOR_TERM_TMUX_BIN="$real_tmux" \
    bash -c '. "$1"; term_tmux display-message -p "#{pid}"' _ "$SCRIPT")
  inode_before=$(python3 -c 'import os, sys; print(os.lstat(sys.argv[1]).st_ino)' "$sock")
  CONVEYOR_TERM_SOCKET_DIR="$sock_dir" CONVEYOR_TERM_CONFIG="$cfg" CONVEYOR_TERM_TMUX_BIN="$real_tmux" \
    PATH="$d/bin:$PATH" bash "$SCRIPT" ensure || { fail "repeat ensure failed"; return; }
  inode_after=$(python3 -c 'import os, sys; print(os.lstat(sys.argv[1]).st_ino)' "$sock")
  check_eq "$inode_after" "$inode_before" "repeat ensure keeps active socket inode"
  check_eq "$(CONVEYOR_TERM_SOCKET_DIR="$sock_dir" CONVEYOR_TERM_TMUX_BIN="$real_tmux" \
    bash -c '. "$1"; term_tmux display-message -p "#{pid}"' _ "$SCRIPT")" "$srv_pid" "repeat ensure keeps same tmux PID"

  env -u TMUX "$real_tmux" -N -S "$sock" kill-server >/dev/null 2>&1 || true
  ENSURE_TMUX_SOCK=''

  # 7c: Symlink socket directory refused by ensure.
  ln -s "$d/target" "$d/linkdir"
  rc=0
  err=$(CONVEYOR_TERM_SOCKET_DIR="$d/linkdir" CONVEYOR_TERM_CONFIG="$cfg" CONVEYOR_TERM_TMUX_BIN="$real_tmux" \
    PATH="$d/bin:$PATH" bash "$SCRIPT" ensure 2>&1) || rc=$?
  check_eq "$rc" "1" "ensure refuses symlink socket directory"
  check_has "$err" 'refusing symlink socket directory' "ensure symlink error text"
  checks=$((checks + 1))
  [ ! -e "$d/target/tmux.sock" ] || fail "ensure created socket inside symlink target"
}

# Case 8 (D1, D3): Linux ensure starts conveyor-term outside dashboard.service (via unit or systemd-run --user --scope).
# Bug it catches: term_ensure_server spawning tmux directly inside dashboard.service where restart kills all shells and
# MemoryMax=8G caps terminals, ignoring an installed conveyor-term.service, or silently falling back inside the unit.
case_term_ensure_server_systemd() {
  local d=$T/ensure-sd err='' rc=0 sd_log sc_log
  make_systemd_ensure_stubs "$d"

  # 8a: When conveyor-term.service is installed (default socket/config), ensure starts that unit directly.
  : > "$d/config/systemd/user/conveyor-term.service"
  rm -f "$d/systemctl.log" "$d/systemd-run.log" "$d/tmux-start.log"
  env -u CONVEYOR_TERM_SOCKET -u CONVEYOR_TERM_SOCKET_DIR -u CONVEYOR_TERM_CONFIG \
    CONVEYOR_HOST_OS=Linux HOME="$d/home" XDG_CONFIG_HOME="$d/config" XDG_RUNTIME_DIR="$d/run" \
    CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" \
    bash "$SCRIPT" ensure || { fail "ensure with installed conveyor-term.service failed"; return; }
  sc_log=$(<"$d/systemctl.log")
  check_has "$sc_log" '--user start conveyor-term.service' "ensure starts installed conveyor-term.service"
  checks=$((checks + 1))
  [ ! -e "$d/systemd-run.log" ] || fail "ensure invoked systemd-run despite installed conveyor-term.service"
  checks=$((checks + 1))
  [ ! -e "$d/tmux-start.log" ] || fail "ensure invoked tmux start-server directly despite installed unit"

  # 8b: Without an installed unit, ensure launches tmux inside systemd-run --user --scope --collect
  # and preserves UTF-8 locale and SHELL (no LC_ALL=C forced).
  rm -f "$d/config/systemd/user/conveyor-term.service" "$d/run/conveyor-term/tmux.sock"
  rm -f "$d/systemctl.log" "$d/systemd-run.log" "$d/tmux-start.log"
  TMUX="/tmp/outer,1,0" LANG=en_US.UTF-8 LC_CTYPE=en_US.UTF-8 LC_ALL=C.UTF-8 SHELL=/bin/zsh \
    env -u CONVEYOR_TERM_SOCKET -u CONVEYOR_TERM_SOCKET_DIR -u CONVEYOR_TERM_CONFIG \
    CONVEYOR_HOST_OS=Linux HOME="$d/home" XDG_CONFIG_HOME="$d/config" XDG_RUNTIME_DIR="$d/run" \
    CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" \
    bash "$SCRIPT" ensure || { fail "ensure via systemd-run --user --scope failed"; return; }
  sd_log=$(<"$d/systemd-run.log")
  check_has "$sd_log" '--user --scope --quiet --collect' "ensure uses systemd-run --user --scope --quiet --collect"
  check_has "$sd_log" '-- env -u TMUX' "ensure unsets TMUX inside transient scope"
  check_has "$sd_log" 'LANG=en_US.UTF-8' "systemd-run inherits LANG"
  check_has "$sd_log" 'LC_CTYPE=en_US.UTF-8' "systemd-run inherits LC_CTYPE"
  check_has "$sd_log" 'LC_ALL=C.UTF-8' "systemd-run inherits LC_ALL"
  check_has "$sd_log" 'SHELL=/bin/zsh' "systemd-run inherits SHELL"
  check_lacks "$sd_log" '^LC_ALL=C$' "systemd-run must not force LC_ALL=C"
  check_has "$sd_log" "start-server" "ensure passes start-server to tmux inside scope"
  check_has "$(<"$d/tmux-start.log")" "-S $d/run/conveyor-term/tmux.sock" "scoped tmux used private socket path"

  # 8c: Inside dashboard.service, systemd-run failure must fail loudly without spawning tmux inside the unit.
  rm -f "$d/run/conveyor-term/tmux.sock" "$d/systemd-run.log" "$d/tmux-start.log"
  : > "$d/sdrun-fail"
  rc=0
  err=$(env -u CONVEYOR_TERM_SOCKET -u CONVEYOR_TERM_SOCKET_DIR -u CONVEYOR_TERM_CONFIG \
    CONVEYOR_HOST_OS=Linux HOME="$d/home" XDG_CONFIG_HOME="$d/config" XDG_RUNTIME_DIR="$d/run" \
    CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" \
    bash -c '. "$1"; term_in_systemd_unit() { return 0; }; term_ensure_server' _ "$SCRIPT" 2>&1) || rc=$?
  check_eq "$rc" "1" "ensure inside dashboard.service fails when systemd-run fails"
  check_has "$err" 'Failed to connect to bus' "ensure preserves systemd-run error"
  checks=$((checks + 1))
  [ ! -e "$d/tmux-start.log" ] || fail "ensure fell back to tmux start-server inside dashboard.service"
  rm -f "$d/sdrun-fail"

  # 8d: Inside dashboard.service, missing systemd-run must fail loudly naming dashboard_term_service.sh install.
  rm -f "$d/run/conveyor-term/tmux.sock" "$d/tmux-start.log"
  rc=0
  err=$(env -u CONVEYOR_TERM_SOCKET -u CONVEYOR_TERM_SOCKET_DIR -u CONVEYOR_TERM_CONFIG \
    CONVEYOR_HOST_OS=Linux HOME="$d/home" XDG_CONFIG_HOME="$d/config" XDG_RUNTIME_DIR="$d/run" \
    CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" \
    bash -c '. "$1"; term_in_systemd_unit() { return 0; }; command() { [ "${1:-}" = -v ] && [ "${2:-}" = systemd-run ] && return 1; builtin command "$@"; }; term_ensure_server' _ "$SCRIPT" 2>&1) || rc=$?
  check_eq "$rc" "1" "ensure inside dashboard.service fails when systemd-run is missing"
  check_has "$err" 'dashboard_term_service.sh install' "missing systemd-run error names install step"
  checks=$((checks + 1))
  [ ! -e "$d/tmux-start.log" ] || fail "ensure spawned tmux inside dashboard.service without systemd-run"
}

# Case 15 (D3, #3809): Linux term_install probes systemd --user before creating socket dir, config, or unit file.
# Bug it catches: term_install creating socket dir/config/unit files or invoking systemctl daemon-reload/enable/start
# when systemd --user is absent (e.g. WSL2 without systemd=true) instead of printing the foreground run command.
case_systemd_absent_install() {
  local d=$T/no-systemd err='' rc=0 script_real
  script_real=$(cd "$(dirname "$SCRIPT")" && pwd -P)/${SCRIPT##*/}
  mkdir -p "$d/home" "$d/config" "$d/bin"
  cat > "$d/bin/systemctl" <<EOF
#!/usr/bin/env bash
case " \$* " in *" show-environment "*) exit 1 ;; esac
echo "\$*" >> "$d/mutated"
exit 1
EOF
  chmod +x "$d/bin/systemctl"

  rc=0
  err=$(env -u CONVEYOR_TERM_SOCKET -u CONVEYOR_TERM_SOCKET_DIR -u CONVEYOR_TERM_CONFIG \
    CONVEYOR_HOST_OS=Linux HOME="$d/home" XDG_CONFIG_HOME="$d/config" XDG_RUNTIME_DIR="$d/run" \
    PATH="$d/bin:$PATH" bash "$SCRIPT" install 2>&1) || rc=$?
  check_eq "$rc" "1" "term_install exits 1 when systemd --user is absent"
  check_has "$err" 'systemd --user is not available' "term_install explains systemd --user is absent"
  check_has "$err" "bash $script_real run" "term_install prints foreground run command"
  checks=$((checks + 1))
  [ ! -e "$d/mutated" ] || fail "term_install ran mutating systemctl: $(cat "$d/mutated")"
  checks=$((checks + 1))
  [ ! -e "$d/run/conveyor-term" ] || fail "term_install created socket dir without systemd --user"
  checks=$((checks + 1))
  [ ! -e "$d/config/conveyor/conveyor-term.conf" ] || fail "term_install wrote config without systemd --user"
  checks=$((checks + 1))
  [ ! -e "$d/config/systemd/user/conveyor-term.service" ] || fail "term_install wrote unit file without systemd --user"
}

# Bug it catches (#3880): conveyor-term systemd/launchd units dropping CLI/agent config env vars when set
# (or emitting empty entries when unset), breaking Fast/Research lane sibling CLIs.
case_forward_cli_env() {
  local d=$T/fwd-env os out unset_out k val
  mkdir -p "$d/home" "$d/config" "$d/bin"
  make_tmux_stub "$d/bin/tmux" ok
  local pairs=(
    "XDG_DATA_HOME:$d/data"
    "XDG_STATE_HOME:$d/state"
    "XDG_CACHE_HOME:$d/cache"
    "CODEX_HOME:$d/codex"
    "CLAUDE_CONFIG_DIR:$d/claude"
    "ANTIGRAVITY_APP_DATA_DIR:$d/agy"
    "ORCA_CLI_COMMAND:$d/bin/orca"
    "CB_BROWSER_STATE_DIR:$d/br-state"
    "CB_BROWSER_PROFILES_DIR:$d/br-prof"
  )
  local pat='XDG_DATA_HOME|XDG_STATE_HOME|XDG_CACHE_HOME|CODEX_HOME|CLAUDE_CONFIG_DIR|ANTIGRAVITY_APP_DATA_DIR|ORCA_CLI_COMMAND|CB_BROWSER_STATE_DIR|CB_BROWSER_PROFILES_DIR'
  for os in Linux Darwin; do
    out=$(CONVEYOR_HOST_OS=$os HOME="$d/home" XDG_CONFIG_HOME="$d/config" \
      XDG_DATA_HOME="$d/data" XDG_STATE_HOME="$d/state" XDG_CACHE_HOME="$d/cache" \
      CODEX_HOME="$d/codex" CLAUDE_CONFIG_DIR="$d/claude" \
      ANTIGRAVITY_APP_DATA_DIR="$d/agy" ORCA_CLI_COMMAND="$d/bin/orca" \
      CB_BROWSER_STATE_DIR="$d/br-state" CB_BROWSER_PROFILES_DIR="$d/br-prof" \
      CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" \
      bash "$SCRIPT" render-unit) || { fail "$os forward env render failed"; continue; }
    for pair in "${pairs[@]}"; do
      k=${pair%%:*}; val=${pair#*:}
      if [ "$os" = Linux ]; then
        check_has "$out" "Environment=\"$k=$val\"" "$os forwards $k"
      else
        check_has "$out" "<key>$k</key><string>$val</string>" "$os forwards $k"
      fi
    done
    unset_out=$(env -u XDG_DATA_HOME -u XDG_STATE_HOME -u XDG_CACHE_HOME -u CODEX_HOME \
      -u CLAUDE_CONFIG_DIR -u ANTIGRAVITY_APP_DATA_DIR -u ORCA_CLI_COMMAND \
      -u CB_BROWSER_STATE_DIR -u CB_BROWSER_PROFILES_DIR \
      CONVEYOR_HOST_OS=$os HOME="$d/home" XDG_CONFIG_HOME="$d/config" \
      CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" \
      bash "$SCRIPT" render-unit) || { fail "$os unset env render failed"; continue; }
    check_lacks "$unset_out" "$pat" "$os omits unset CLI/agent env vars"
  done
}

case_systemd_unit_and_install
case_launchd_unit_and_install
case_forward_cli_env
case_socket_symlink_owner_mode_guards
case_config_terminfo_and_probes
case_config_socket_env_and_term_state
case_term_tmux_args_and_absent
case_real_tmux_lifecycle
case_term_ensure_server
case_term_ensure_server_systemd
case_macos_long_home_and_socket_limit
case_launchd_env_reload_and_headless
case_probe_cleanup_trap
case_service_lock
case_probe_cache
case_live_reload_and_macos_recovery
case_systemd_absent_install

[ "$fails" -eq 0 ] || exit 1
# Emit `ok <case>` so testfails() pairs passes with `FAIL [dashboard-term-service]:` in bug-proof checks.
echo "ok dashboard-term-service"
echo "PASS: dashboard-term-service ($checks checks)"

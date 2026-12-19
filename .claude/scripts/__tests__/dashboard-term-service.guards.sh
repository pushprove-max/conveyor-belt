# SPDX-License-Identifier: Apache-2.0
# Regression cases for issue #3761, sourced by .claude/scripts/__tests__/dashboard-term-service.test.sh.

# Case 9 (#3761): macOS long-HOME <104-byte socket path fallback, UTF-8 byte length, and fallback owner/symlink guards.
# Bug it catches: macOS accounts with $HOME > 64 bytes (or multibyte UTF-8 > 64 bytes) failing sun_path (104 bytes),
# accepting symlinked or wrong-owner /tmp/ct-<uid> fallback dirs, or accepting explicit socket paths >= 104 bytes.
case_macos_long_home_and_socket_limit() {
  local d=$T/sunpath suffix='/Library/Caches/conveyor-term/tmux.sock' uid home64 home65 home_utf8 got err='' rc=0
  local fake_uid=$((999000 + ($$ % 900))) fb_link fb_own long_sock
  mkdir -p "$d/bin" "$d/idbin" "$d/ownbin" "$d/target" "$d/config"
  make_tmux_stub "$d/bin/tmux" ok
  make_infocmp_stub "$d/bin/infocmp" 0
  uid=$(id -u)

  # 64-byte HOME -> 103-byte socket path stays at default.
  home64=/$(printf 'a%.0s' {1..63})
  check_eq "$(term_byte_len "$home64$suffix")" "103" "64-byte HOME produces 103-byte default socket path"
  got=$(env -u CONVEYOR_TERM_SOCKET -u CONVEYOR_TERM_SOCKET_DIR CONVEYOR_HOST_OS=Darwin HOME="$home64" \
    bash "$SCRIPT" socket-path)
  check_eq "$got" "$home64$suffix" "103-byte macOS default socket path stays at default"

  # 65-byte HOME -> 104-byte socket path falls back to /tmp/ct-<uid>/tmux.sock.
  home65=/$(printf 'a%.0s' {1..64})
  check_eq "$(term_byte_len "$home65$suffix")" "104" "65-byte HOME produces 104-byte default socket path"
  got=$(env -u CONVEYOR_TERM_SOCKET -u CONVEYOR_TERM_SOCKET_DIR CONVEYOR_HOST_OS=Darwin HOME="$home65" \
    bash "$SCRIPT" socket-path)
  check_eq "$got" "/tmp/ct-$uid/tmux.sock" "104-byte macOS default socket path falls back to /tmp/ct-<uid>"

  # Multibyte UTF-8 HOME: 63 chars (62 ASCII + 1 two-byte char = 64 bytes? use 62 ASCII + 2 two-byte = 64 chars / 66 bytes).
  home_utf8=/$(printf 'a%.0s' {1..61})éé
  check_eq "$(term_byte_len "$home_utf8$suffix")" "105" "multibyte UTF-8 HOME byte count exceeds 103"
  got=$(env -u CONVEYOR_TERM_SOCKET -u CONVEYOR_TERM_SOCKET_DIR CONVEYOR_HOST_OS=Darwin HOME="$home_utf8" \
    bash "$SCRIPT" socket-path)
  check_eq "$got" "/tmp/ct-$uid/tmux.sock" "multibyte UTF-8 macOS HOME falls back based on bytes, not chars"

  # Symlinked /tmp/ct-<fake_uid> fallback dir must be refused.
  fb_link=/tmp/ct-$fake_uid
  if [ ! -e "$fb_link" ] && [ ! -L "$fb_link" ]; then
    ln -s "$d/target" "$fb_link"
    FAKE_CT_DIRS+=("$fb_link")
    printf '#!/usr/bin/env bash\nprintf "%s\\n"\n' "$fake_uid" > "$d/idbin/id"
    chmod +x "$d/idbin/id"
    rc=0
    err=$(env -u CONVEYOR_TERM_SOCKET -u CONVEYOR_TERM_SOCKET_DIR CONVEYOR_HOST_OS=Darwin HOME="$home65" \
      PATH="$d/idbin:$PATH" bash "$SCRIPT" socket-path 2>&1) || rc=$?
    check_eq "$rc" "1" "symlink fallback socket dir refused"
    check_has "$err" 'refusing symlink fallback socket directory' "symlink fallback error text"
    rm -f "$fb_link"
  else
    fail "test fake fallback path already existed: $fb_link"
  fi

  # Wrong-owner /tmp/ct-<fake_uid> fallback dir must be refused.
  fb_own=/tmp/ct-$((fake_uid + 1))
  if [ ! -e "$fb_own" ] && [ ! -L "$fb_own" ]; then
    mkdir -m 700 "$fb_own"
    FAKE_CT_DIRS+=("$fb_own")
    printf '#!/usr/bin/env bash\nprintf "%s\\n"\n' "$((fake_uid + 1))" > "$d/ownbin/id"
    printf '#!/usr/bin/env bash\nprintf "99999 700\\n"\n' > "$d/ownbin/stat"
    chmod +x "$d/ownbin/id" "$d/ownbin/stat"
    rc=0
    err=$(env -u CONVEYOR_TERM_SOCKET -u CONVEYOR_TERM_SOCKET_DIR CONVEYOR_HOST_OS=Darwin HOME="$home65" \
      PATH="$d/ownbin:$PATH" bash "$SCRIPT" socket-path 2>&1) || rc=$?
    check_eq "$rc" "1" "wrong-owner fallback socket dir refused"
    check_has "$err" 'not owned by uid' "wrong-owner fallback error text"
    rm -rf "$fb_own"
  else
    fail "test fake fallback owner path already existed: $fb_own"
  fi

  # Explicit CONVEYOR_TERM_SOCKET >= 104 bytes is refused loudly (never silently redirected).
  long_sock=/$(printf 'b%.0s' {1..98})/s.sock
  check_eq "$(term_byte_len "$long_sock")" "106" "explicit long_sock is 106 bytes"
  rc=0
  err=$(CONVEYOR_TERM_SOCKET="$long_sock" bash "$SCRIPT" socket-path 2>&1) || rc=$?
  check_eq "$rc" "1" "explicit 106-byte CONVEYOR_TERM_SOCKET refused"
  check_has "$err" 'max 103' "explicit long socket error names 103-byte limit"

  # Explicit CONVEYOR_TERM_SOCKET_DIR producing >= 104 bytes is refused by systemd render-unit.
  rc=0
  err=$(CONVEYOR_HOST_OS=Linux HOME="$d/target" XDG_CONFIG_HOME="$d/config" \
    CONVEYOR_TERM_SOCKET_DIR="/$(printf 'c%.0s' {1..95})" CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" \
    bash "$SCRIPT" render-unit 2>&1) || rc=$?
  check_eq "$rc" "1" "systemd render-unit refuses socket dir producing >103-byte socket"
  check_has "$err" 'max 103' "systemd long socket error names 103-byte limit"
}

# Case 10 (#3761): launchd env newline rejection, changed-plist reload vs active guard, and headless SSH handling.
# Bug it catches: launchd plist allowing CR/LF env injection, failing to reload an updated plist when stopped,
# booting out active sessions on reinstall, or failing unrecoverably/swallowing real errors in headless SSH.
case_launchd_env_reload_and_headless() {
  local d=$T/ldenv err='' rc=0 k nl=$'\n' cr=$'\r' lc_log plist
  mkdir -p "$d/home/Library/LaunchAgents" "$d/config" "$d/sockdir" "$d/bin"
  chmod 700 "$d/sockdir"
  make_tmux_stub "$d/bin/tmux" ok
  make_infocmp_stub "$d/bin/infocmp" 0

  # 10a: CR/LF in PATH, XDG_CONFIG_HOME, TERMINFO, or TERMINFO_DIRS is refused by term_render_launchd.
  local bash_bin
  bash_bin=$(command -v bash)
  for k in PATH XDG_CONFIG_HOME TERMINFO TERMINFO_DIRS; do
    rc=0
    err=$(CONVEYOR_HOST_OS=Darwin HOME="$d/home" XDG_CONFIG_HOME="$d/config" \
      CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_CONFIG="$d/config/ct.conf" \
      CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" \
      env "$k=/safe/val${nl}INJECT=1" "$bash_bin" "$SCRIPT" render-unit 2>&1) || rc=$?
    check_eq "$rc" "1" "launchd rejects LF in $k"
    check_has "$err" "refusing $k containing newline" "launchd LF error for $k"
    rc=0
    err=$(CONVEYOR_HOST_OS=Darwin HOME="$d/home" XDG_CONFIG_HOME="$d/config" \
      CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_CONFIG="$d/config/ct.conf" \
      CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" \
      env "$k=/safe/val${cr}INJECT=1" "$bash_bin" "$SCRIPT" render-unit 2>&1) || rc=$?
    check_eq "$rc" "1" "launchd rejects CR in $k"
    check_has "$err" "refusing $k containing newline" "launchd CR error for $k"
  done

  # 10b: Changed plist while loaded and server stopped -> bootout + bootstrap reloads it.
  make_launchctl_reload_stub "$d"
  plist=$d/home/Library/LaunchAgents/com.conveyor.term.plist
  printf '<plist>stale</plist>\n' > "$plist"
  : > "$d/loaded"
  : > "$d/launchctl.log"
  CONVEYOR_HOST_OS=Darwin HOME="$d/home" XDG_CONFIG_HOME="$d/config" \
    CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" \
    bash "$SCRIPT" install || { fail "launchd reload of changed stopped plist failed"; return; }
  lc_log=$(<"$d/launchctl.log")
  check_has "$lc_log" 'bootout ' "changed stopped plist triggers bootout"
  check_has "$lc_log" 'bootstrap ' "changed stopped plist triggers bootstrap"

  # 10c: Changed plist while loaded and server active -> warns without booting out live server.
  printf '<plist>stale-again</plist>\n' > "$plist"
  : > "$d/loaded"
  : > "$d/launchctl.log"
  python3 -c 'import socket, sys; s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.bind(sys.argv[1]); s.close()' "$d/sockdir/tmux.sock"
  err=$(CONVEYOR_HOST_OS=Darwin HOME="$d/home" XDG_CONFIG_HOME="$d/config" \
    CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" \
    bash "$SCRIPT" install 2>&1) || { fail "launchd install with changed active plist failed"; return; }
  lc_log=$(<"$d/launchctl.log")
  check_lacks "$lc_log" 'bootout|bootstrap' "changed active plist must not bootout live server"
  check_has "$err" 'while server is active' "changed active plist warns user"
  rm -f "$d/sockdir/tmux.sock"

  # 10d: Headless SSH (gui/$uid unavailable) writes plist, warns naming ensure, and exits 0.
  rm -f "$d/loaded" "$plist"
  : > "$d/headless"
  rc=0
  err=$(CONVEYOR_HOST_OS=Darwin HOME="$d/home" XDG_CONFIG_HOME="$d/config" \
    CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" \
    bash "$SCRIPT" install 2>&1) || rc=$?
  check_eq "$rc" "0" "headless SSH install succeeds with warning"
  check_has "$err" 'dashboard_term_service.sh ensure' "headless SSH warning names ensure step"
  checks=$((checks + 1))
  [ -f "$plist" ] || fail "headless SSH install did not write plist"
  rm -f "$d/headless"

  # 10e: Real launchctl bootstrap error inside a live gui/$uid domain still fails loudly.
  : > "$d/bad-plist"
  rc=0
  err=$(CONVEYOR_HOST_OS=Darwin HOME="$d/home" XDG_CONFIG_HOME="$d/config" \
    CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" \
    bash "$SCRIPT" install 2>&1) || rc=$?
  check_eq "$rc" "1" "real launchctl bootstrap error fails install"
  check_has "$err" 'launchctl refused' "real launchctl error names refused unit"
  check_has "$err" 'Input/output error' "real launchctl error preserves stderr"
}

# Case 11 (#3761): term_probe_window_size cleans up $probe_dir on normal exit and SIGTERM, preserving caller traps.
# Bug it catches: probe leaking temporary directories under /tmp (or TMPDIR) on exit/interrupt or clobbering traps.
case_probe_cleanup_trap() {
  local d=$T/probe marker=$T/probe/dir.txt pdir='' pid='' rc=0 kept=''
  mkdir -p "$d"

  # 11a: Normal return removes probe_dir and preserves caller EXIT trap.
  cat > "$d/tmux-fast" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
  if [ "\${prev:-}" = -S ]; then printf '%s\n' "\${a%/*}" > "$marker"; fi
  prev=\$a
done
exit 0
EOF
  chmod +x "$d/tmux-fast"
  kept=$(CONVEYOR_TERM_CONFIG="$d/cfg/conveyor-term.conf" bash -c '. "$1"; trap "echo CALLER_TRAP" EXIT; term_probe_window_size "$2"; trap -p EXIT' _ "$SCRIPT" "$d/tmux-fast")
  check_has "$kept" 'CALLER_TRAP' "term_probe_window_size preserves caller EXIT trap"
  pdir=$(<"$marker")
  checks=$((checks + 1))
  [ -n "$pdir" ] && [ ! -e "$pdir" ] || fail "term_probe_window_size leaked probe_dir on normal exit: $pdir"

  # 11b: SIGTERM mid-probe interrupts immediately and removes probe_dir.
  rm -f "$marker"
  cat > "$d/tmux-slow" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
  if [ "\${prev:-}" = -S ]; then printf '%s\n' "\${a%/*}" > "$marker"; fi
  prev=\$a
done
[ "\${1:-}" = -N ] && exit 0
exec sleep 30 # sleep: block probe stub until SIGTERM interrupts it
EOF
  chmod +x "$d/tmux-slow"
  CONVEYOR_TERM_CONFIG="$d/cfg/conveyor-term.conf" bash -c '. "$1"; term_probe_window_size "$2"' _ "$SCRIPT" "$d/tmux-slow" >/dev/null 2>&1 &
  pid=$!
  # Wait for stub to create probe_dir and write its path to $marker before sending SIGTERM.
  WAIT_CEILING=10 wait_until "[ -s '$marker' ]" "echo 'marker not written'" || { kill -TERM "$pid" 2>/dev/null || true; fail "probe stub did not start"; return; }
  pdir=$(<"$marker")
  checks=$((checks + 1))
  [ -d "$pdir" ] || { kill -TERM "$pid" 2>/dev/null || true; fail "probe_dir missing before SIGTERM: $pdir"; return; }
  kill -TERM "$pid"
  wait "$pid" 2>/dev/null || rc=$?
  check_eq "$rc" "143" "term_probe_window_size exits 143 on SIGTERM"
  checks=$((checks + 1))
  [ ! -e "$pdir" ] || fail "term_probe_window_size leaked probe_dir after SIGTERM: $pdir"
}

# Case 12 (#3761): Portable mkdir lock serializes callers, recovers stale dead-PID locks, refuses symlink locks,
# keeps term_run locked until tmux -D answers before releasing while live, and drops .lock before starting units.
# Bug it catches: check-then-act races in term_run/term_install/term_ensure_server, permanent lockouts after crash,
# symlink-following on .lock, term_run deadlocking ensure/install while tmux stays live, or ensure/install
# deadlocking against `run --service` spawned by systemd/launchd.
case_service_lock() {
  local d=$T/lock err='' rc=0 dead_pid='' p1='' p2=''
  local order=$d/order.log
  mkdir -p "$d/sockdir" "$d/cfg" "$d/target" "$d/bin"
  chmod 700 "$d/sockdir"

  # 12a: Stale dead-PID lock is reclaimed and cleanly released.
  mkdir -p "$d/sockdir/.lock"
  (exit 0) &
  dead_pid=$!
  wait "$dead_pid"
  printf '%s\n' "$dead_pid" > "$d/sockdir/.lock/pid"
  term_lock_acquire "$d/sockdir" || { fail "term_lock_acquire did not recover stale PID $dead_pid"; return; }
  checks=$((checks + 1))
  [ -d "$d/sockdir/.lock" ] || fail "term_lock_acquire did not hold .lock"
  term_lock_release "$d/sockdir"
  checks=$((checks + 1))
  [ ! -e "$d/sockdir/.lock" ] || fail "term_lock_release did not remove .lock"

  # 12b: Symlink .lock is refused.
  ln -s "$d/target" "$d/sockdir/.lock"
  rc=0
  err=$(term_lock_acquire "$d/sockdir" 2>&1) || rc=$?
  check_eq "$rc" "1" "term_lock_acquire refuses symlink .lock"
  check_has "$err" 'refusing symlink lock path' "symlink lock error text"
  rm -f "$d/sockdir/.lock"

  # 12c: Two concurrent callers serialize strictly through term_lock_acquire (deterministic barrier, zero sleep).
  : > "$order"
  mkfifo "$d/go"
  mkdir -p "$d/lockbin"
  printf '#!/usr/bin/env bash\n: > "%s/h2-waiting"\nexec "%s" "$@"\n' "$d" "$(command -v sleep)" > "$d/lockbin/sleep"
  chmod +x "$d/lockbin/sleep"
  bash -c '
    . "$1"
    term_lock_acquire "$2" || exit 1
    printf "h1_enter\n" >> "$3"
    : > "$4"
    read -r _ < "$5"
    printf "h1_exit\n" >> "$3"
    term_lock_release "$2"
  ' _ "$SCRIPT" "$d/sockdir" "$order" "$d/h1-ready" "$d/go" &
  p1=$!
  WAIT_CEILING=10 wait_until "[ -e '$d/h1-ready' ]" "echo 'h1 did not acquire'" || { kill -TERM "$p1" 2>/dev/null || true; fail "h1 did not acquire lock"; return; }
  PATH="$d/lockbin:$PATH" bash -c '
    . "$1"
    term_lock_acquire "$2" || exit 1
    printf "h2_enter\n" >> "$3"
    printf "h2_exit\n" >> "$3"
    term_lock_release "$2"
  ' _ "$SCRIPT" "$d/sockdir" "$order" &
  p2=$!
  WAIT_CEILING=10 wait_until "[ -e '$d/h2-waiting' ]" "echo 'h2 did not contend on lock'" || { printf 'go\n' > "$d/go" || true; kill -TERM "$p1" "$p2" 2>/dev/null || true; fail "h2 did not wait on lock"; return; }
  check_lacks "$(<"$order")" 'h2_enter' "second caller waited while first held lock"
  printf 'go\n' > "$d/go"
  wait "$p1" || fail "lock holder 1 failed"
  wait "$p2" || fail "lock holder 2 failed"
  check_eq "$(tr '\n' ',' < "$order")" "h1_enter,h1_exit,h2_enter,h2_exit," "concurrent callers serialize strictly under lock"
  checks=$((checks + 1))
  [ ! -e "$d/sockdir/.lock" ] || fail "lock dir left behind after concurrent callers exited"

  # 12d: term_run holds $sock_dir/.lock across tmux -D startup until the socket answers, then releases it while live.
  check_term_run_lock_handoff "$d"

  # 12e: ensure and install release $sock_dir/.lock before starting conveyor-term units that run `run --service`.
  check_unit_start_releases_lock "$d"
}

# Helper for case_service_lock (12d): verifies term_run holds $sock_dir/.lock across tmux -D startup until the
# socket answers, then releases it while tmux -D is still running so future ensure/install calls never block.
check_term_run_lock_handoff() {
  local d=$1 run_pid='' run_rc=0
  mkfifo "$d/release"
  make_infocmp_stub "$d/bin/infocmp" 0
  cat > "$d/bin/tmux" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = -V ]; then printf 'tmux 3.6\n'; exit 0; fi
if [ "\${1:-}" = -N ] && [ "\${2:-}" = -S ] && [ "\${3:-}" = /dev/null/conveyor-term-probe ]; then
  printf 'error connecting to /dev/null/conveyor-term-probe (Not a directory)\n' >&2
  exit 1
fi
if [ "\${1:-}" = -N ] && [ "\${2:-}" = -S ] && [ "\${3:-}" = "$d/sockdir/tmux.sock" ] && [ "\${4:-}" = display-message ]; then
  printf '%s\n' "\$\$"
  exit 0
fi
for a in "\$@"; do
  if [ "\$a" = -D ]; then
    [ -d "$d/sockdir/.lock" ] && printf 'LOCKED\n' > "$d/startup-lock.state" || printf 'UNLOCKED\n' > "$d/startup-lock.state"
    python3 -c 'import socket, sys; s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.bind(sys.argv[1]); s.close()' "$d/sockdir/tmux.sock"
    read -r _ < "$d/release"
  fi
done
exit 0
EOF
  chmod +x "$d/bin/tmux"
  CONVEYOR_TERM_SOCKET_DIR="$d/sockdir" CONVEYOR_TERM_CONFIG="$d/cfg/conveyor-term.conf" \
    CONVEYOR_TERM_TMUX_BIN="$d/bin/tmux" PATH="$d/bin:$PATH" \
    bash "$SCRIPT" run &
  run_pid=$!
  WAIT_CEILING=10 wait_until "[ -s '$d/startup-lock.state' ]" "echo 'tmux -D stub did not start'" \
    || { kill -TERM "$run_pid" 2>/dev/null || true; wait "$run_pid" 2>/dev/null || true; fail "term_run stub did not start"; return; }
  check_eq "$(<"$d/startup-lock.state")" "LOCKED" "term_run holds lock while tmux -D starts"
  WAIT_CEILING=10 wait_until "[ ! -e '$d/sockdir/.lock' ]" "echo 'lock not released after socket active'" \
    || { printf 'stop\n' > "$d/release" 2>/dev/null || true; kill -TERM "$run_pid" 2>/dev/null || true; wait "$run_pid" 2>/dev/null || true; fail "term_run kept lock after socket became active"; return; }
  checks=$((checks + 1))
  kill -0 "$run_pid" 2>/dev/null || fail "term_run exited before lock release check completed"
  printf 'stop\n' > "$d/release"
  wait "$run_pid" || run_rc=$?
  check_eq "$run_rc" "0" "term_run exits 0 after tmux -D stops"
  checks=$((checks + 1))
  [ ! -e "$d/sockdir/.lock" ] || fail "lock dir left behind after term_run exited"
  rm -f "$d/sockdir/tmux.sock" "$d/release"
}

# Helper: writes tmux, systemctl (spawning real `run --service`), and launchctl stubs for check_unit_start_releases_lock.
make_unit_lock_stubs() {
  local sd=$1
  mkdir -p "$sd/home/Library/Caches" "$sd/config/systemd/user" "$sd/run/conveyor-term" "$sd/bin"
  chmod 700 "$sd/run/conveyor-term"
  : > "$sd/config/systemd/user/conveyor-term.service"
  mkfifo "$sd/release"
  make_infocmp_stub "$sd/bin/infocmp" 0
  cat > "$sd/bin/tmux" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = -V ]; then printf 'tmux 3.6\n'; exit 0; fi
if [ "\${1:-}" = -N ] && [ "\${2:-}" = -S ] && [ "\${3:-}" = /dev/null/conveyor-term-probe ]; then
  printf 'error connecting to /dev/null/conveyor-term-probe (Not a directory)\n' >&2
  exit 1
fi
if [ "\${1:-}" = -N ] && [ "\${2:-}" = -S ] && [ "\${3:-}" = "$sd/run/conveyor-term/tmux.sock" ] && [ "\${4:-}" = display-message ]; then
  [ -S "\$3" ] && { printf '%s\n' "\$\$"; exit 0; } || exit 1
fi
for a in "\$@"; do
  if [ "\$a" = -D ]; then
    python3 -c 'import socket, sys; s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.bind(sys.argv[1]); s.close()' "$sd/run/conveyor-term/tmux.sock"
    read -r _ < "$sd/release"
  fi
done
exit 0
EOF
  cat > "$sd/bin/systemctl" <<EOF
#!/usr/bin/env bash
if [ "\${2:-}" = is-active ]; then exit 3; fi
if [ "\${2:-}" = start ] && [ "\${3:-}" = conveyor-term.service ]; then
  [ -d "$sd/run/conveyor-term/.lock" ] && printf 'LOCKED\n' > "$sd/sc-lock.state" || printf 'UNLOCKED\n' > "$sd/sc-lock.state"
  (
    env -u CONVEYOR_TERM_SOCKET -u CONVEYOR_TERM_SOCKET_DIR -u CONVEYOR_TERM_CONFIG \
      CONVEYOR_HOST_OS=Linux HOME="$sd/home" XDG_CONFIG_HOME="$sd/config" XDG_RUNTIME_DIR="$sd/run" \
      CONVEYOR_TERM_TMUX_BIN="$sd/bin/tmux" PATH="$sd/bin:$PATH" \
      bash "$SCRIPT" run --service > "$sd/run-svc.log" 2>&1
    printf '%s\n' "\$?" > "$sd/run-svc.rc"
  ) &
  printf '%s\n' "\$!" > "$sd/run-svc.pid"
fi
exit 0
EOF
  cat > "$sd/bin/launchctl" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = print ]; then exit 113; fi
if [ "\${1:-}" = bootstrap ]; then
  [ -d "$sd/home/Library/Caches/conveyor-term/.lock" ] && printf 'LOCKED\n' > "$sd/lc-lock.state" || printf 'UNLOCKED\n' > "$sd/lc-lock.state"
  exit 0
fi
exit 0
EOF
  chmod +x "$sd/bin/tmux" "$sd/bin/systemctl" "$sd/bin/launchctl"
}

# Helper for case_service_lock (12e): verifies ensure and install release $sock_dir/.lock before starting a
# systemd/launchd unit whose ExecStart/RunAtLoad invokes `run --service` (which acquires the same lock).
check_unit_start_releases_lock() {
  local d=$1 sd="$1/unit-lock" svc_pid='' svc_rc=0 rc=0 err=''
  make_unit_lock_stubs "$sd"

  # Linux ensure with installed unit: systemctl start invokes real `run --service`, which must not deadlock on .lock.
  env -u CONVEYOR_TERM_SOCKET -u CONVEYOR_TERM_SOCKET_DIR -u CONVEYOR_TERM_CONFIG \
    CONVEYOR_HOST_OS=Linux HOME="$sd/home" XDG_CONFIG_HOME="$sd/config" XDG_RUNTIME_DIR="$sd/run" \
    CONVEYOR_TERM_TMUX_BIN="$sd/bin/tmux" PATH="$sd/bin:$PATH" \
    bash "$SCRIPT" ensure 2>"$sd/ensure.err" || rc=$?
  svc_pid=$(cat "$sd/run-svc.pid" 2>/dev/null || true)
  if [ -n "$svc_pid" ]; then
    printf 'stop\n' > "$sd/release" 2>/dev/null || true
    WAIT_CEILING=10 wait_until "[ -s '$sd/run-svc.rc' ]" "echo 'run --service did not exit'" \
      || kill -TERM "$svc_pid" 2>/dev/null || true
    svc_rc=$(cat "$sd/run-svc.rc" 2>/dev/null || echo missing)
  fi
  err=$(cat "$sd/ensure.err" 2>/dev/null || true)
  check_eq "$rc" "0" "ensure succeeds when systemd unit spawns real run --service${err:+ ($err)}"
  check_eq "$(cat "$sd/sc-lock.state" 2>/dev/null || true)" "UNLOCKED" "ensure releases .lock before systemctl start"
  check_eq "$svc_rc" "0" "run --service started by systemctl exits 0"
  checks=$((checks + 1))
  [ ! -e "$sd/run/conveyor-term/.lock" ] || fail "lock dir left behind after ensure + run --service"

  # Linux install: releases .lock before systemctl start.
  rm -f "$sd/run/conveyor-term/tmux.sock" "$sd/sc-lock.state" "$sd/run-svc.pid" "$sd/run-svc.log" "$sd/run-svc.rc"
  rc=0; svc_rc=0
  env -u CONVEYOR_TERM_SOCKET -u CONVEYOR_TERM_SOCKET_DIR -u CONVEYOR_TERM_CONFIG \
    CONVEYOR_HOST_OS=Linux HOME="$sd/home" XDG_CONFIG_HOME="$sd/config" XDG_RUNTIME_DIR="$sd/run" \
    CONVEYOR_TERM_TMUX_BIN="$sd/bin/tmux" PATH="$sd/bin:$PATH" \
    bash "$SCRIPT" install >/dev/null 2>&1 || rc=$?
  svc_pid=$(cat "$sd/run-svc.pid" 2>/dev/null || true)
  if [ -n "$svc_pid" ]; then
    WAIT_CEILING=10 wait_until "[ -S '$sd/run/conveyor-term/tmux.sock' ]" "echo 'install run --service did not bind socket'" \
      || { kill -TERM "$svc_pid" 2>/dev/null || true; fail "install run --service did not bind socket"; }
    printf 'stop\n' > "$sd/release" 2>/dev/null || true
    WAIT_CEILING=10 wait_until "[ -s '$sd/run-svc.rc' ]" "echo 'install run --service did not exit'" \
      || kill -TERM "$svc_pid" 2>/dev/null || true
    svc_rc=$(cat "$sd/run-svc.rc" 2>/dev/null || echo missing)
  fi
  check_eq "$rc" "0" "linux install succeeds when systemctl start spawns run --service"
  check_eq "$(cat "$sd/sc-lock.state" 2>/dev/null || true)" "UNLOCKED" "linux install releases .lock before systemctl start"
  check_eq "$svc_rc" "0" "run --service started by linux install exits 0"

  # Darwin install: releases .lock before launchctl bootstrap.
  rc=0
  env -u CONVEYOR_TERM_SOCKET -u CONVEYOR_TERM_SOCKET_DIR -u CONVEYOR_TERM_CONFIG \
    CONVEYOR_HOST_OS=Darwin HOME="$sd/home" XDG_CONFIG_HOME="$sd/config" \
    CONVEYOR_TERM_TMUX_BIN="$sd/bin/tmux" PATH="$sd/bin:$PATH" \
    bash "$SCRIPT" install >/dev/null 2>&1 || rc=$?
  check_eq "$rc" "0" "darwin install succeeds when bootstrap runs with unlocked sock dir"
  check_eq "$(cat "$sd/lc-lock.state" 2>/dev/null || true)" "UNLOCKED" "darwin install releases .lock before launchctl bootstrap"
  rm -f "$sd/run/conveyor-term/tmux.sock" "$sd/release"
}

# Case 13 (#3767): term_probe_window_size caches probe results beside conveyor-term config keyed by (bin, mtime_ns).
# Bug it catches: spawning a real tmux server on every doctor/setup/board/render-config call, reusing stale cache
# after a tmux binary upgrade (mtime_ns change) or different binary path, following a symlinked cache file, caching
# non-option probe/server failures as `no`, or breaking when dashboard_term_service.sh is run by bare name.
case_probe_cache() {
  local d=$T/pcache cfg=$T/pcache/cfg/conveyor-term.conf cache=$T/pcache/cfg/conveyor-term-probe.cache calls=$T/pcache/calls
  mkdir -p "$d/bin1" "$d/bin2" "$d/cfg"
  # stub: counts start-server invocations and simulates tmux option rejection or server error on stderr.
  cat > "$d/bin1/tmux" <<EOF
#!/usr/bin/env bash
case " \$* " in *" start-server "*)
  echo call >> "$calls"
  if [ "\${PROBE_RC:-0}" -ne 0 ] && [ -n "\${PROBE_ERR-unknown value: latest}" ]; then
    printf '%s\n' "\${PROBE_ERR-unknown value: latest}" >&2
  fi
  ;;
esac
exit "\${PROBE_RC:-0}"
EOF
  cp "$d/bin1/tmux" "$d/bin2/tmux"
  chmod +x "$d/bin1/tmux" "$d/bin2/tmux"

  # 13a: First call probes and writes cache; second call with same bin+mtime_ns reuses cache (no spawn).
  CONVEYOR_TERM_CONFIG="$cfg" bash -c '. "$1"; term_probe_window_size "$2"' _ "$SCRIPT" "$d/bin1/tmux" \
    || { fail "first cached probe failed"; return; }
  check_eq "$(wc -l < "$calls" | tr -d ' ')" "1" "first probe spawns tmux once"
  checks=$((checks + 1))
  [ -f "$cache" ] || { fail "probe cache file was not created"; return; }
  CONVEYOR_TERM_CONFIG="$cfg" bash -c '. "$1"; term_probe_window_size "$2"' _ "$SCRIPT" "$d/bin1/tmux" \
    || { fail "second cached probe failed"; return; }
  check_eq "$(wc -l < "$calls" | tr -d ' ')" "1" "second probe reuses cache without spawning tmux"

  # 13b: Different binary path invalidates cache.
  CONVEYOR_TERM_CONFIG="$cfg" bash -c '. "$1"; term_probe_window_size "$2"' _ "$SCRIPT" "$d/bin2/tmux" \
    || { fail "different-path probe failed"; return; }
  check_eq "$(wc -l < "$calls" | tr -d ' ')" "2" "different tmux path invalidates probe cache"

  # 13c: mtime_ns change invalidates cache and caches `no` result (rc 1) on repeat call.
  touch -t 202501010000 "$d/bin2/tmux"
  local rc=0
  CONVEYOR_TERM_CONFIG="$cfg" PROBE_RC=1 bash -c '. "$1"; term_probe_window_size "$2"' _ "$SCRIPT" "$d/bin2/tmux" || rc=$?
  check_eq "$rc" "1" "probe returns 1 when tmux rejects window-size latest"
  check_eq "$(wc -l < "$calls" | tr -d ' ')" "3" "mtime change invalidates probe cache"
  rc=0
  CONVEYOR_TERM_CONFIG="$cfg" PROBE_RC=0 bash -c '. "$1"; term_probe_window_size "$2"' _ "$SCRIPT" "$d/bin2/tmux" || rc=$?
  check_eq "$rc" "1" "cached 'no' result reused without re-spawning"
  check_eq "$(wc -l < "$calls" | tr -d ' ')" "3" "cached 'no' result does not spawn tmux"

  # 13d: Symlink cache file is refused (does not clobber target and falls back to probing).
  printf 'keep\n' > "$d/target"
  rm -f "$cache"
  ln -s "$d/target" "$cache"
  CONVEYOR_TERM_CONFIG="$cfg" bash -c '. "$1"; term_probe_window_size "$2"' _ "$SCRIPT" "$d/bin1/tmux" \
    || { fail "probe failed when cache path is symlink"; return; }
  check_eq "$(<"$d/target")" "keep" "symlink cache target untouched"
  check_eq "$(wc -l < "$calls" | tr -d ' ')" "4" "symlink cache forces direct probe"

  # 13e: Non-option probe/server failure (rc 2) is not cached as `no`.
  rm -f "$cache"
  rc=0
  CONVEYOR_TERM_CONFIG="$cfg" PROBE_RC=1 PROBE_ERR='error creating /tmp/s (Permission denied)' \
    bash -c '. "$1"; term_probe_window_size "$2"' _ "$SCRIPT" "$d/bin1/tmux" || rc=$?
  check_eq "$rc" "2" "non-option server error returns 2"
  checks=$((checks + 1))
  [ ! -e "$cache" ] || fail "non-option failure must not populate probe cache"
  CONVEYOR_TERM_CONFIG="$cfg" PROBE_RC=0 bash -c '. "$1"; term_probe_window_size "$2"' _ "$SCRIPT" "$d/bin1/tmux" \
    || { fail "probe did not retry after non-option failure"; return; }
  check_eq "$(wc -l < "$calls" | tr -d ' ')" "6" "non-option failure retries tmux probe on next call"

  # 13f: Running dashboard_term_service.sh by bare name from its directory still sources dashboard_term_probe.sh.
  local pout
  pout=$(cd "$(dirname "$SCRIPT")" && CONVEYOR_TERM_CONFIG="$cfg" CONVEYOR_TERM_TMUX_BIN="$d/bin1/tmux" \
    bash "$(basename "$SCRIPT")" probe 2>&1) || { fail "bare-name probe failed: $pout"; return; }
  check_has "$pout" 'window_size_latest=yes' "bare-name script invocation loads probe helper"
}

# Case 14 (#3781): Live tmux config reload on install/write-config and macOS stopped-but-loaded recovery.
# Bug it catches: updated conveyor-term.conf sitting inert on disk until tmux restarts, write-config sourcing an
# unrelated override config into a live default server, or macOS install returning 0 on a loaded-but-stopped job.
case_live_reload_and_macos_recovery() {
  local d=$T/reload real_tmux sock_dir sock cfg srv_pid lc_log
  mkdir -p "$d/home" "$d/config" "$d/run/conveyor-term" "$d/bin"
  chmod 700 "$d/run/conveyor-term"
  cfg=$d/config/conveyor/conveyor-term.conf

  # 14a/14b/14c: Live reload against a real tmux server when tmux is installed.
  if real_tmux=$(command -v tmux 2>/dev/null); then
    sock_dir=$d/run/conveyor-term
    sock=$sock_dir/tmux.sock
    ENSURE_TMUX_SOCK=$sock
    printf '#!/usr/bin/env bash\nexit 0\n' > "$d/bin/systemctl"
    chmod +x "$d/bin/systemctl"
    env -u TMUX "$real_tmux" -S "$sock" -f /dev/null new-session -d -s keepme \
      || { fail "could not start real tmux session for reload check"; return; }
    env -u TMUX "$real_tmux" -N -S "$sock" set-option -s exit-empty off \
      && env -u TMUX "$real_tmux" -N -S "$sock" set-option -g mouse off \
      || { fail "could not configure real tmux session for reload check"; return; }
    srv_pid=$(env -u TMUX "$real_tmux" -N -S "$sock" display-message -p '#{pid}')

    # 14a: install reloads config live without killing the session or changing server PID.
    CONVEYOR_HOST_OS=Linux HOME="$d/home" XDG_CONFIG_HOME="$d/config" XDG_RUNTIME_DIR="$d/run" \
      CONVEYOR_TERM_TMUX_BIN="$real_tmux" PATH="$d/bin:$PATH" \
      bash "$SCRIPT" install || { fail "install live-reload failed"; return; }
    check_eq "$(env -u TMUX "$real_tmux" -N -S "$sock" show-option -gv mouse)" "on" "install applied mouse on live"
    check_eq "$(env -u TMUX "$real_tmux" -N -S "$sock" display-message -p '#{pid}')" "$srv_pid" "install kept live tmux PID"
    check_has "$(env -u TMUX "$real_tmux" -N -S "$sock" list-sessions -F '#S')" "keepme" "install kept live session"

    # 14b: write-config with explicit socket reloads config live without killing the session.
    env -u TMUX "$real_tmux" -N -S "$sock" set-option -g mouse off || fail "could not reset mouse off"
    HOME="$d/home" XDG_CONFIG_HOME="$d/config" CONVEYOR_TERM_SOCKET_DIR="$sock_dir" CONVEYOR_TERM_CONFIG="$cfg" \
      CONVEYOR_TERM_TMUX_BIN="$real_tmux" bash "$SCRIPT" write-config || { fail "write-config live-reload failed"; return; }
    check_eq "$(env -u TMUX "$real_tmux" -N -S "$sock" show-option -gv mouse)" "on" "write-config applied mouse on live"
    check_eq "$(env -u TMUX "$real_tmux" -N -S "$sock" display-message -p '#{pid}')" "$srv_pid" "write-config kept live tmux PID"

    # 14c: write-config with an override CONVEYOR_TERM_CONFIG and no socket env leaves default server untouched.
    env -u TMUX "$real_tmux" -N -S "$sock" set-option -g mouse off || fail "could not reset mouse off for override check"
    env -u CONVEYOR_TERM_SOCKET -u CONVEYOR_TERM_SOCKET_DIR \
      HOME="$d/home" XDG_CONFIG_HOME="$d/config" XDG_RUNTIME_DIR="$d/run" \
      CONVEYOR_TERM_CONFIG="$d/other.conf" CONVEYOR_TERM_TMUX_BIN="$real_tmux" \
      bash "$SCRIPT" write-config || { fail "override write-config failed"; return; }
    check_eq "$(env -u TMUX "$real_tmux" -N -S "$sock" show-option -gv mouse)" "off" "override write-config did not reload default server"

    env -u TMUX "$real_tmux" -N -S "$sock" kill-server >/dev/null 2>&1 || true
    # shellcheck disable=SC2034 # read by cleanup() in dashboard-term-service.test.sh
    ENSURE_TMUX_SOCK=''
  fi

  # 14d: macOS unchanged plist with loaded=1 and stopped server runs bootout + bootstrap.
  local dm=$T/macos-recover
  mkdir -p "$dm/home/Library/LaunchAgents" "$dm/config" "$dm/sockdir" "$dm/bin"
  chmod 700 "$dm/sockdir"
  make_tmux_stub "$dm/bin/tmux" ok
  make_infocmp_stub "$dm/bin/infocmp" 0
  make_launchctl_reload_stub "$dm"
  CONVEYOR_HOST_OS=Darwin HOME="$dm/home" XDG_CONFIG_HOME="$dm/config" \
    CONVEYOR_TERM_SOCKET_DIR="$dm/sockdir" CONVEYOR_TERM_TMUX_BIN="$dm/bin/tmux" PATH="$dm/bin:$PATH" \
    bash "$SCRIPT" install || { fail "initial macOS install failed"; return; }
  : > "$dm/loaded"
  : > "$dm/launchctl.log"
  CONVEYOR_HOST_OS=Darwin HOME="$dm/home" XDG_CONFIG_HOME="$dm/config" \
    CONVEYOR_TERM_SOCKET_DIR="$dm/sockdir" CONVEYOR_TERM_TMUX_BIN="$dm/bin/tmux" PATH="$dm/bin:$PATH" \
    bash "$SCRIPT" install || { fail "macOS stopped-but-loaded install failed"; return; }
  lc_log=$(<"$dm/launchctl.log")
  check_has "$lc_log" 'bootout ' "unchanged loaded stopped plist triggers bootout"
  check_has "$lc_log" 'bootstrap ' "unchanged loaded stopped plist triggers bootstrap"
}

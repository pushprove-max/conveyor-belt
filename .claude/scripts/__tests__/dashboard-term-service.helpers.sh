#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Shared stub builders for .claude/scripts/__tests__/dashboard-term-service.test.sh.

# Helper: writes a stub tmux binary supporting -N, -V, and configurable option-probe/no-start behaviour.
make_tmux_stub() {
  local dest=$1 mode=${2:-ok} log=${3:-}
  cat > "$dest" <<EOF
#!/usr/bin/env bash
if [ -n "$log" ]; then
  { printf 'TMUX=%s\n' "\${TMUX-<unset>}"; printf '%s\n' "\$@"; } > "$log"
fi
if [ "\${1:-}" = -V ]; then
  case "$mode" in
    tmux32) printf 'tmux 3.2a\n' ;;
    *) printf 'tmux 3.6\n' ;;
  esac
  exit 0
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
  tmux32)
    for a in "\$@"; do
      if [ "\$a" = "allow-passthrough" ]; then
        printf 'invalid option: allow-passthrough\n' >&2
        exit 1
      fi
    done ;;
  no-extkeys)
    for a in "\$@"; do
      if [ "\$a" = "extended-keys" ]; then
        printf 'invalid option: extended-keys\n' >&2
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

# Helper: writes stub tmux, infocmp, systemctl, and systemd-run binaries for case_term_ensure_server_systemd.
make_systemd_ensure_stubs() {
  local d=$1
  mkdir -p "$d/home" "$d/config/systemd/user" "$d/run" "$d/bin"
  make_infocmp_stub "$d/bin/infocmp" 0

  # Stub tmux binds the Unix socket on real start-server calls (ignoring window-size probe calls using /dev/null).
  cat > "$d/bin/tmux" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = -N ] && [ "\${2:-}" = -S ] && [ "\${3:-}" = /dev/null/conveyor-term-probe ]; then
  printf 'error connecting to /dev/null/conveyor-term-probe (Not a directory)\n' >&2
  exit 1
fi
sock=''
args=("\$@")
for ((i = 0; i < \${#args[@]}; i++)); do
  if [ "\${args[i]}" = -S ] && [ \$((i + 1)) -lt \${#args[@]} ]; then
    sock=\${args[i + 1]}
  fi
done
case " \$* " in
  *" -f /dev/null "*) exit 0 ;;
  *" start-server "*)
    printf '%s\n' "\$*" >> "$d/tmux-start.log"
    python3 -c 'import os, socket, sys; p = sys.argv[1]; os.path.exists(p) and os.unlink(p); s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.bind(p); s.close()' "\$sock"
    exit 0 ;;
  *" display-message "*)
    [ -S "\$sock" ] && { printf '4242\n'; exit 0; } || exit 1 ;;
esac
exit 0
EOF
  chmod +x "$d/bin/tmux"

  cat > "$d/bin/systemctl" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$d/systemctl.log"
if [ "\${2:-}" = start ] && [ "\${3:-}" = conveyor-term.service ]; then
  mkdir -p -m 700 "$d/run/conveyor-term"
  python3 -c 'import os, socket, sys; p = sys.argv[1]; os.path.exists(p) and os.unlink(p); s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.bind(p); s.close()' "$d/run/conveyor-term/tmux.sock"
  exit 0
fi
exit 0
EOF
  chmod +x "$d/bin/systemctl"

  cat > "$d/bin/systemd-run" <<EOF
#!/usr/bin/env bash
printf 'TMUX=%s\nLANG=%s\nLC_CTYPE=%s\nLC_ALL=%s\nSHELL=%s\n%s\n' "\${TMUX-<unset>}" "\${LANG-<unset>}" "\${LC_CTYPE-<unset>}" "\${LC_ALL-<unset>}" "\${SHELL-<unset>}" "\$*" >> "$d/systemd-run.log"
[ -e "$d/sdrun-fail" ] && { echo "Failed to connect to bus" >&2; exit 1; }
while [ "\$#" -gt 0 ]; do
  if [ "\$1" = "--" ]; then shift; exec "\$@"; fi
  shift
done
exit 2
EOF
  chmod +x "$d/bin/systemd-run"
}

# Helper: writes a stub launchctl supporting reload, headless SSH, and bootstrap-error scenarios.
make_launchctl_reload_stub() {
  local d=$1
  cat > "$d/bin/launchctl" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$d/launchctl.log"
if [ "\${1:-}" = print ] && [[ "\${2:-}" == */com.conveyor.term ]]; then
  [ -e "$d/loaded" ] && exit 0 || exit 113
fi
if [ "\${1:-}" = print ]; then
  [ -e "$d/headless" ] && { echo "Could not find domain for uid" >&2; exit 113; }
  exit 0
fi
if [ "\${1:-}" = bootout ]; then
  rm -f "$d/loaded"
  exit 0
fi
if [ "\${1:-}" = bootstrap ]; then
  if [ -e "$d/headless" ]; then
    echo "Bootstrap failed: 125: Domain does not support specified action" >&2
    exit 125
  fi
  if [ -e "$d/bad-plist" ]; then
    echo "Bootstrap failed: 5: Input/output error" >&2
    exit 5
  fi
  : > "$d/loaded"
  exit 0
fi
exit 0
EOF
  chmod +x "$d/bin/launchctl"
}

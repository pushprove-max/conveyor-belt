#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Dedicated per-user conveyor-term foreground tmux service and private 0700 socket lifecycle.
# Sourceable for term_tmux() and lifecycle helpers, or runnable directly:
#   dashboard_term_service.sh <install|uninstall|run|ensure|render-unit|render-config|write-config|probe|socket-path|tmux>

TERM_SERVICE_NAME=conveyor-term
TERM_SYSTEMD_UNIT=conveyor-term.service
# Twin of LABEL_PREFIX (com.conveyor.) in dashboard_service.sh: a change to one is made to both.
TERM_LAUNCHD_LABEL=com.conveyor.term
# Optional environment variables forwarded into generated systemd and launchd units.
TERM_FORWARD_ENV=(XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME CODEX_HOME CLAUDE_CONFIG_DIR ANTIGRAVITY_APP_DATA_DIR ORCA_CLI_COMMAND TERMINFO TERMINFO_DIRS LANG LC_CTYPE LC_ALL SHELL CB_BROWSER_STATE_DIR CB_BROWSER_PROFILES_DIR)
# macOS sockaddr_un.sun_path is 104 bytes including the trailing NUL terminator.
TERM_SOCKET_MAX_BYTES=103

# CONVEYOR_HOST_OS drives either OS branch in tests (twin of host_os in dashboard.sh: a change to one is made to both).
term_host_os() { printf '%s' "${CONVEYOR_HOST_OS:-$(uname -s)}"; }

# term_systemd_ok -- returns 0 when systemctl is on PATH and a systemd --user manager answers.
term_systemd_ok() {
  command -v systemctl >/dev/null 2>&1 && systemctl --user show-environment >/dev/null 2>&1
}

# Escape & < > for launchd plist XML (& escaped for bash 5.2+ replacement rules; twin of xml in dashboard.sh: a change to one is made to both).
term_xml() {
  local s=${1//&/\&amp;}
  s=${s//</\&lt;}
  printf '%s' "${s//>/\&gt;}"
}

# Systemd escaping: % -> %% everywhere, \ and " inside quotes, and $ -> $$ in ExecStart.
term_sd_pct() { printf '%s' "${1//%/%%}"; }
term_sd_quote() {
  local s
  s=$(term_sd_pct "$1")
  s=${s//\\/\\\\}
  printf '%s' "${s//\"/\\\"}"
}
term_sd_exec() {
  local s
  s=$(term_sd_quote "$1")
  printf '%s' "${s//\$/\$\$}"
}

# term_verify_path_safe <path> -- rejects empty, non-absolute, '..' traversal, and control newlines.
term_verify_path_safe() {
  local p=${1:-}
  if [ -n "$p" ] && [[ $p == /* ]] && [[ $p != */.. && $p != */../* && $p != *$'\n'* && $p != *$'\r'* ]]; then
    return 0
  fi
  echo "conveyor-term: refusing unsafe path: ${p:-<empty>}" >&2
  return 1
}

# term_stat_uid_mode <abs-path> -- prints "<uid> <octal-mode>" without following symlinks (GNU or BSD stat).
term_stat_uid_mode() {
  local p=${1:-} out=''
  term_verify_path_safe "$p" || return 1
  if ! out=$(LC_ALL=C stat -c '%u %a' "$p" 2>/dev/null); then
    out=$(LC_ALL=C stat -f '%u %OMp%OLp' "$p" 2>/dev/null) || return 1
  fi
  [[ $out =~ ^[0-9]+[[:space:]]+[0-7]+$ ]] || return 1
  printf '%s\n' "$out"
}

# term_tmux_bin -- resolves and validates an absolute executable path for tmux.
term_tmux_bin() {
  local bin=${CONVEYOR_TERM_TMUX_BIN:-} cand
  if [ -z "$bin" ]; then
    bin=$(command -v tmux 2>/dev/null) || bin=''
    if [ -z "$bin" ] && [ "$(term_host_os)" = Darwin ]; then
      for cand in /opt/homebrew/bin/tmux /usr/local/bin/tmux; do
        if [ -f "$cand" ] && [ -x "$cand" ]; then bin=$cand; break; fi
      done
    fi
  fi
  if [ -z "$bin" ]; then
    echo "conveyor-term: tmux not found on PATH" >&2
    return 1
  fi
  term_verify_path_safe "$bin" || return 1
  if [ ! -f "$bin" ] || [ ! -x "$bin" ]; then
    echo "conveyor-term: tmux binary is not executable: $bin" >&2
    return 1
  fi
  printf '%s\n' "$bin"
}

# term_strip_slashes <path> -- strips trailing slashes (returns empty string for '/').
term_strip_slashes() {
  local p=${1:-}
  while [[ $p == */ ]]; do p=${p%/}; done
  printf '%s' "$p"
}

# term_byte_len <str> -- prints byte length under LC_ALL=C (for Unix sun_path limits).
term_byte_len() {
  local LC_ALL=C
  printf '%s' "${#1}"
}

# term_verify_socket_len <socket-path> -- rejects Unix socket paths >= 104 bytes (macOS sun_path limit).
term_verify_socket_len() {
  local sock=${1:-} len
  len=$(term_byte_len "$sock")
  if [ "$len" -gt "$TERM_SOCKET_MAX_BYTES" ]; then
    echo "conveyor-term: socket path is $len bytes (max $TERM_SOCKET_MAX_BYTES for Unix sun_path): $sock; set a shorter CONVEYOR_TERM_SOCKET/CONVEYOR_TERM_SOCKET_DIR or unset it" >&2
    return 1
  fi
  return 0
}

# term_check_fallback_dir <dir> -- refuses symlinks, non-dirs, or wrong-owner fallback socket directories.
term_check_fallback_dir() {
  local dir=${1:-} st uid me
  if [ -L "$dir" ]; then
    echo "conveyor-term: refusing symlink fallback socket directory: $dir" >&2
    return 1
  fi
  if [ -e "$dir" ]; then
    if [ ! -d "$dir" ]; then
      echo "conveyor-term: fallback socket directory path exists and is not a directory: $dir" >&2
      return 1
    fi
    st=$(term_stat_uid_mode "$dir") || { echo "conveyor-term: cannot stat fallback socket directory: $dir" >&2; return 1; }
    uid=${st%% *}; me=$(id -u)
    if [ ! -O "$dir" ] || [ "$uid" != "$me" ]; then
      echo "conveyor-term: refusing fallback socket directory not owned by uid $me: $dir (owner uid $uid)" >&2
      return 1
    fi
  fi
  return 0
}

# term_socket_dir -- resolves the per-user private socket directory for conveyor-term.
term_socket_dir() {
  local dir='' uid
  if [ -n "${CONVEYOR_TERM_SOCKET_DIR:-}" ]; then
    dir=$(term_strip_slashes "$CONVEYOR_TERM_SOCKET_DIR")
  elif [ -n "${CONVEYOR_TERM_SOCKET:-}" ]; then
    term_verify_path_safe "$CONVEYOR_TERM_SOCKET" || return 1
    dir=$(term_strip_slashes "${CONVEYOR_TERM_SOCKET%/*}")
  elif [ "$(term_host_os)" = Darwin ]; then
    term_verify_path_safe "${HOME:-}" || return 1
    dir=$(term_strip_slashes "$HOME")/Library/Caches/$TERM_SERVICE_NAME
    if [ "$(term_byte_len "$dir/tmux.sock")" -gt "$TERM_SOCKET_MAX_BYTES" ]; then
      uid=$(id -u)
      dir=/tmp/ct-$uid
      term_check_fallback_dir "$dir" || return 1
    fi
  elif [ -n "${XDG_RUNTIME_DIR:-}" ]; then
    term_verify_path_safe "$XDG_RUNTIME_DIR" || return 1
    dir=$(term_strip_slashes "$XDG_RUNTIME_DIR")/$TERM_SERVICE_NAME
  elif [ -n "${RUNTIME_DIRECTORY:-}" ]; then
    dir=$(term_strip_slashes "${RUNTIME_DIRECTORY%%:*}")
  else
    uid=$(id -u)
    if [ -d "/run/user/$uid" ]; then
      dir=/run/user/$uid/$TERM_SERVICE_NAME
    else
      echo "conveyor-term: XDG_RUNTIME_DIR is unset and /run/user/$uid does not exist" >&2
      return 1
    fi
  fi
  term_verify_path_safe "$dir" || return 1
  printf '%s\n' "$dir"
}

# term_socket_path -- resolves the tmux Unix socket path inside the private socket directory.
term_socket_path() {
  local sock=${CONVEYOR_TERM_SOCKET:-} dir
  if [ -n "$sock" ]; then
    term_verify_path_safe "$sock" || return 1
    case $sock in */) echo "conveyor-term: socket path must name a file: $sock" >&2; return 1 ;; esac
    term_verify_path_safe "$(term_strip_slashes "${sock%/*}")" || return 1
    term_verify_socket_len "$sock" || return 1
    printf '%s\n' "$sock"
    return 0
  fi
  dir=$(term_socket_dir) || return 1
  sock=$dir/tmux.sock
  term_verify_socket_len "$sock" || return 1
  printf '%s\n' "$sock"
}

# term_config_path -- resolves the managed tmux config path (persists across reboots).
term_config_path() {
  local cfg=${CONVEYOR_TERM_CONFIG:-} base
  if [ -z "$cfg" ]; then
    base=$(term_strip_slashes "${XDG_CONFIG_HOME:-${HOME:+$HOME/.config}}")
    term_verify_path_safe "$base" || return 1
    cfg=$base/conveyor/$TERM_SERVICE_NAME.conf
  fi
  term_verify_path_safe "$cfg" || return 1
  term_verify_path_safe "$(term_strip_slashes "${cfg%/*}")" || return 1
  printf '%s\n' "$cfg"
}

# term_unit_path -- resolves the OS user-service unit or launchd plist path.
term_unit_path() {
  if [ "$(term_host_os)" = Darwin ]; then
    local home
    home=$(term_strip_slashes "${HOME:-}")
    term_verify_path_safe "$home" || return 1
    printf '%s/Library/LaunchAgents/%s.plist\n' "$home" "$TERM_LAUNCHD_LABEL"
  else
    local conf
    conf=$(term_strip_slashes "${XDG_CONFIG_HOME:-${HOME:+$HOME/.config}}")
    term_verify_path_safe "$conf" || return 1
    printf '%s/systemd/user/%s\n' "$conf" "$TERM_SYSTEMD_UNIT"
  fi
}

# term_verify_socket_dir <dir> -- strict read-only verification: real directory, owned by user, mode 0700.
term_verify_socket_dir() {
  local dir=${1:-} st uid mode me
  term_verify_path_safe "$dir" || return 1
  if [ -L "$dir" ]; then
    echo "conveyor-term: refusing symlink socket directory: $dir" >&2
    return 1
  fi
  if [ ! -d "$dir" ]; then
    echo "conveyor-term: socket directory is missing or not a directory: $dir" >&2
    return 1
  fi
  st=$(term_stat_uid_mode "$dir") || { echo "conveyor-term: cannot stat socket directory: $dir" >&2; return 1; }
  uid=${st%% *}; mode=${st##* }; me=$(id -u)
  if [ ! -O "$dir" ] || [ "$uid" != "$me" ]; then
    echo "conveyor-term: refusing socket directory not owned by uid $me: $dir (owner uid $uid)" >&2
    return 1
  fi
  if [ "$((8#$mode))" -ne "$((8#0700))" ]; then
    echo "conveyor-term: refusing socket directory with mode $mode (want 0700): $dir" >&2
    return 1
  fi
  return 0
}

# term_ensure_socket_dir <dir> -- creates a private 0700 socket dir if absent, refusing symlinks and wrong owners.
term_ensure_socket_dir() {
  local dir=${1:-} st uid mode me
  term_verify_path_safe "$dir" || return 1
  if [ -L "$dir" ]; then
    echo "conveyor-term: refusing symlink socket directory: $dir" >&2
    return 1
  fi
  if [ -e "$dir" ] && [ ! -d "$dir" ]; then
    echo "conveyor-term: socket directory path exists and is not a directory: $dir" >&2
    return 1
  fi
  if [ ! -e "$dir" ]; then
    (umask 077 && mkdir -p -- "$dir") || { echo "conveyor-term: cannot create socket directory: $dir" >&2; return 1; }
  fi
  if [ -L "$dir" ] || [ ! -d "$dir" ]; then
    echo "conveyor-term: refusing symlink or non-directory socket path: $dir" >&2
    return 1
  fi
  st=$(term_stat_uid_mode "$dir") || { echo "conveyor-term: cannot stat socket directory: $dir" >&2; return 1; }
  uid=${st%% *}; mode=${st##* }; me=$(id -u)
  if [ ! -O "$dir" ] || [ "$uid" != "$me" ]; then
    echo "conveyor-term: refusing socket directory not owned by uid $me: $dir (owner uid $uid)" >&2
    return 1
  fi
  if [ "$((8#$mode))" -ne "$((8#0700))" ]; then
    chmod 700 -- "$dir" || { echo "conveyor-term: cannot set 0700 on socket directory: $dir" >&2; return 1; }
  fi
  term_verify_socket_dir "$dir"
}

# term_verify_socket_file <socket> -- rejects symlinks, non-socket entries, and wrong-owner socket files.
term_verify_socket_file() {
  local sock=${1:-} st uid me
  term_verify_path_safe "$sock" || return 1
  if [ -L "$sock" ]; then
    echo "conveyor-term: refusing symlink socket: $sock" >&2
    return 1
  fi
  [ -e "$sock" ] || return 0
  if [ ! -S "$sock" ]; then
    echo "conveyor-term: path exists and is not a socket: $sock" >&2
    return 1
  fi
  st=$(term_stat_uid_mode "$sock") || { echo "conveyor-term: cannot stat socket: $sock" >&2; return 1; }
  uid=${st%% *}; me=$(id -u)
  if [ ! -O "$sock" ] || [ "$uid" != "$me" ]; then
    echo "conveyor-term: refusing socket not owned by uid $me: $sock (owner uid $uid)" >&2
    return 1
  fi
  return 0
}

# term_socket_active [socket] [tmux_bin] -- returns 0 iff an active tmux server answers on the socket.
term_socket_active() {
  local sock=${1:-} bin=${2:-}
  [ -n "$sock" ] || sock=$(term_socket_path) || return 1
  [ -n "$bin" ] || bin=$(term_tmux_bin) || return 1
  [ ! -L "$sock" ] && [ -S "$sock" ] || return 1
  LC_ALL=C env -u TMUX "$bin" -N -S "$sock" display-message -p '#{pid}' >/dev/null 2>&1
}

# term_default_terminal -- prefers tmux-256color when its terminfo entry exists, else screen-256color.
term_default_terminal() {
  if command -v infocmp >/dev/null 2>&1 && infocmp tmux-256color >/dev/null 2>&1; then
    printf '%s\n' 'tmux-256color'
  else
    printf '%s\n' 'screen-256color'
  fi
}

# term_lock_acquire <dir> -- portable mkdir-based lock ($dir/.lock) with stale-PID recovery (bounded wait).
term_lock_acquire() {
  local dir=${1:-} lock pid_file holder tries=0 me=$BASHPID
  term_verify_path_safe "$dir" || return 1
  lock=$dir/.lock
  pid_file=$lock/pid
  if [ -L "$lock" ]; then
    echo "conveyor-term: refusing symlink lock path: $lock" >&2
    return 1
  fi
  while [ "$tries" -lt 100 ]; do
    if mkdir -- "$lock" 2>/dev/null; then
      printf '%s\n' "$me" > "$pid_file" || { rmdir -- "$lock" 2>/dev/null || true; return 1; }
      return 0
    fi
    if [ -L "$lock" ]; then
      echo "conveyor-term: refusing symlink lock path: $lock" >&2
      return 1
    fi
    holder=''
    if [ -f "$pid_file" ] && [ ! -L "$pid_file" ]; then
      IFS= read -r holder < "$pid_file" 2>/dev/null || holder=''
    fi
    if [[ $holder =~ ^[0-9]+$ ]] && ! kill -0 "$holder" 2>/dev/null; then
      rm -f -- "$pid_file"
      rmdir -- "$lock" 2>/dev/null || true
      tries=$((tries + 1))
      continue
    fi
    if [[ ! $holder =~ ^[0-9]+$ ]] && [ "$tries" -ge 10 ] && [ -d "$lock" ]; then
      rm -f -- "$pid_file"
      rmdir -- "$lock" 2>/dev/null || true
      tries=$((tries + 1))
      continue
    fi
    tries=$((tries + 1))
    sleep 0.05
  done
  echo "conveyor-term: timed out waiting for lock $lock${holder:+ (held by pid $holder)}" >&2
  return 1
}

# term_lock_release <dir> -- releases $dir/.lock if held by the current shell process.
term_lock_release() {
  local dir=${1:-} lock pid_file holder me=$BASHPID
  [ -n "$dir" ] || return 0
  lock=$dir/.lock
  pid_file=$lock/pid
  if [ -L "$lock" ] || [ ! -d "$lock" ]; then return 0; fi
  holder=''
  if [ -f "$pid_file" ] && [ ! -L "$pid_file" ]; then
    IFS= read -r holder < "$pid_file" 2>/dev/null || holder=''
  fi
  if [ "$holder" = "$me" ]; then
    rm -f -- "$pid_file"
    rmdir -- "$lock" 2>/dev/null || true
  fi
}

# shellcheck source=dashboard_term_probe.sh
. "$(dirname "${BASH_SOURCE[0]}")/dashboard_term_probe.sh"

# term_render_config [tmux_bin] [socket_path] -- prints the managed tmux configuration for conveyor-term.
term_render_config() {
  local bin=${1:-} sock=${2:-} default_sock='' default_term tf=RGB:usstyle
  [ -n "$bin" ] || bin=$(term_tmux_bin) || return 1
  if [ -n "$sock" ]; then
    sock=$(CONVEYOR_TERM_SOCKET="$sock" term_socket_path) || return 1
  elif [ -n "${CONVEYOR_TERM_SOCKET:-}${CONVEYOR_TERM_SOCKET_DIR:-}" ]; then
    sock=$(term_socket_path) || return 1
  else
    sock=$(term_socket_path 2>/dev/null) || sock=''
  fi
  if [ -n "$sock" ]; then
    default_sock=$(CONVEYOR_TERM_SOCKET='' CONVEYOR_TERM_SOCKET_DIR='' term_socket_path 2>/dev/null) || default_sock=''
  fi
  default_term=$(term_default_terminal)
  cat <<EOF
# Managed by Conveyor standalone terminal service ($TERM_SERVICE_NAME)
# Service invariants: keep exit-empty off and exit-unattached off so sessions survive disconnects.
set-option -s exit-empty off
set-option -s exit-unattached off
set-option -gw remain-on-exit on
set-option -g status on
set-option -g mouse on
set-option -g history-limit 10000
set-option -s escape-time 10
set-option -s focus-events on
# Allow plain app-originated OSC 52 writes inside panes; ct-term.js ignores browser clipboard ? queries.
# Tradeoff: tmux's 'on' answers ? locally from tmux's own top paste buffer ('external' drops plain OSC 52 writes).
set-option -s set-clipboard on
set-option -g default-terminal "$default_term"
set-environment -g CONVEYOR_TERM 1
EOF
  if [ -n "$sock" ] && [ "$sock" != "$default_sock" ]; then
    printf "set-environment -g CONVEYOR_TERM_SOCKET '%s'\n" "${sock//\'/"'\\''"}"
  fi
  if term_probe_window_size "$bin"; then
    printf 'set-option -gw window-size latest\n'
  fi
  if term_probe_option "$bin" -s extended-keys on; then
    printf 'set-option -s extended-keys on\n'
  fi
  if term_probe_option "$bin" -gw allow-passthrough on; then
    printf 'set-option -gw allow-passthrough on\n'
  fi
  # tmux accepts unknown terminal-features names without error, so gate hyperlinks on tmux 3.4+.
  if term_tmux_version_at_least "$bin" 3 4; then
    tf=RGB:hyperlinks:usstyle
  fi
  if term_probe_option "$bin" -as terminal-features "xterm*:$tf"; then
    printf "set-option -as terminal-features 'xterm*:%s'\n" "$tf"
    printf "set-option -as terminal-features 'tmux*:%s'\n" "$tf"
  fi
  cat <<'EOF'
# Load user overrides after managed defaults; keep exit-empty off and exit-unattached off in ~/.tmux.conf.
source-file -q ~/.tmux.conf
EOF
}

# term_write_config [config_path] [tmux_bin] [socket_path] -- atomically writes the managed 0600 tmux config.
term_write_config() {
  local cfg=${1:-} bin=${2:-} sock=${3:-} tmp
  [ -n "$cfg" ] || cfg=$(term_config_path) || return 1
  [ -n "$bin" ] || bin=$(term_tmux_bin) || return 1
  term_verify_path_safe "$cfg" || return 1
  if [ -L "$cfg" ] || [ -d "$cfg" ]; then
    echo "conveyor-term: refusing symlink or directory config path: $cfg" >&2
    return 1
  fi
  mkdir -p -- "${cfg%/*}" || return 1
  tmp=$(umask 077 && mktemp "${cfg}.new.XXXXXX") || return 1
  if ! term_render_config "$bin" "$sock" > "$tmp" || ! chmod 600 "$tmp" || ! mv -f "$tmp" "$cfg"; then
    rm -f "$tmp"
    return 1
  fi
}

# term_reload_config <sock> <cfg> <tmux_bin> -- applies managed config to an active server without killing sessions.
term_reload_config() {
  local sock=$1 cfg=$2 bin=$3
  term_socket_active "$sock" "$bin" || return 0
  env -u TMUX "$bin" -N -S "$sock" source-file "$cfg"
}

# term_write_config_reload [config_path] [tmux_bin] -- writes managed tmux config and reloads an active server.
term_write_config_reload() {
  local cfg=${1:-} bin=${2:-} sock='' sock_dir='' reload=0
  [ -n "$cfg" ] || cfg=$(term_config_path) || return 1
  [ -n "$bin" ] || bin=$(term_tmux_bin) || return 1
  if [ -n "${CONVEYOR_TERM_SOCKET:-}${CONVEYOR_TERM_SOCKET_DIR:-}" ]; then
    sock=$(term_socket_path) || return 1
    reload=1
  elif [ -z "${1:-}${CONVEYOR_TERM_CONFIG:-}" ]; then
    sock=$(term_socket_path 2>/dev/null) || sock=''
    [ -z "$sock" ] || reload=1
  fi
  term_write_config "$cfg" "$bin" "$sock" || return 1
  [ "$reload" -eq 1 ] || return 0
  sock_dir=${sock%/*}
  [ -e "$sock" ] || [ -L "$sock" ] || return 0
  term_verify_socket_dir "$sock_dir" || return 1
  term_verify_socket_file "$sock" || return 1
  term_reload_config "$sock" "$cfg" "$bin"
}

# term_verify_env_val <name> <value> [label] -- rejects CR/LF characters in generated unit environment values.
term_verify_env_val() {
  local name=$1 val=$2 label=${3:-conveyor-term}
  if [[ $val == *$'\n'* || $val == *$'\r'* ]]; then
    echo "$label: refusing $name containing newline" >&2
    return 1
  fi
}

# term_bash_bin -- validates the absolute executable path in $BASH.
term_bash_bin() {
  local bin=${BASH:-}
  term_verify_path_safe "$bin" || return 1
  if [ ! -f "$bin" ] || [ ! -x "$bin" ]; then
    echo "conveyor-term: bash binary is not executable: $bin" >&2
    return 1
  fi
  printf '%s\n' "$bin"
}

# term_script_path -- resolves the absolute path to dashboard_term_service.sh.
term_script_path() {
  local self=${BASH_SOURCE[0]:-} dir base
  [ -n "$self" ] || { echo "conveyor-term: cannot resolve dashboard_term_service.sh path" >&2; return 1; }
  dir=$(cd "$(dirname "$self")" && pwd -P) || return 1
  base=${self##*/}
  term_verify_path_safe "$dir/$base" || return 1
  printf '%s/%s\n' "$dir" "$base"
}

# term_render_systemd [tmux_bin] [config_path] -- prints the Linux systemd user unit (no MemoryMax cap).
term_render_systemd() {
  local bin=${1:-} cfg=${2:-} bash_bin script k extra='' rt_dir=''
  [ -n "$bin" ] || bin=$(term_tmux_bin) || return 1
  [ -n "$cfg" ] || cfg=$(term_config_path) || return 1
  bash_bin=$(term_bash_bin) || return 1
  script=$(term_script_path) || return 1
  term_verify_path_safe "$bin" || return 1
  term_verify_path_safe "$cfg" || return 1
  term_verify_path_safe "${HOME:-}" || return 1
  term_verify_env_val PATH "${PATH:-}" || return 1
  extra+="Environment=\"CONVEYOR_TERM_TMUX_BIN=$(term_sd_quote "$bin")\""$'\n'
  extra+="Environment=\"CONVEYOR_TERM_CONFIG=$(term_sd_quote "$cfg")\""$'\n'
  if [ -n "${CONVEYOR_TERM_SOCKET:-}" ]; then
    term_verify_path_safe "$CONVEYOR_TERM_SOCKET" || return 1
    case $CONVEYOR_TERM_SOCKET in */) echo "conveyor-term: socket path must name a file: $CONVEYOR_TERM_SOCKET" >&2; return 1 ;; esac
    term_verify_path_safe "$(term_strip_slashes "${CONVEYOR_TERM_SOCKET%/*}")" || return 1
    term_verify_socket_len "$CONVEYOR_TERM_SOCKET" || return 1
    extra+="Environment=\"CONVEYOR_TERM_SOCKET=$(term_sd_quote "$CONVEYOR_TERM_SOCKET")\""$'\n'
  elif [ -n "${CONVEYOR_TERM_SOCKET_DIR:-}" ]; then
    local sdir
    sdir=$(term_strip_slashes "$CONVEYOR_TERM_SOCKET_DIR")
    term_verify_path_safe "$sdir" || return 1
    term_verify_socket_len "$sdir/tmux.sock" || return 1
    extra+="Environment=\"CONVEYOR_TERM_SOCKET_DIR=$(term_sd_quote "$sdir")\""$'\n'
  else
    rt_dir=$'RuntimeDirectory='"$TERM_SERVICE_NAME"$'\nRuntimeDirectoryMode=0700\nRuntimeDirectoryPreserve=yes\n'
  fi
  for k in "${TERM_FORWARD_ENV[@]}"; do
    [ -n "${!k:-}" ] || continue
    term_verify_env_val "$k" "${!k}" || return 1
    extra+="Environment=\"$k=$(term_sd_quote "${!k}")\""$'\n'
  done
  cat <<EOF
[Unit]
Description=Conveyor standalone terminal tmux server

[Service]
Type=simple
${rt_dir}ExecStart="$(term_sd_exec "$bash_bin")" "$(term_sd_exec "$script")" run --service
Environment="PATH=$(term_sd_quote "$PATH")"
Environment="HOME=$(term_sd_quote "$HOME")"
${extra}Restart=on-failure
RestartSec=5

[Install]
WantedBy=default.target
EOF
}

# term_render_launchd [tmux_bin] [socket_path] [config_path] -- prints the macOS launchd agent plist.
term_render_launchd() {
  local bin=${1:-} sock=${2:-} cfg=${3:-} bash_bin script home log k extra=''
  term_verify_env_val PATH "${PATH:-}" || return 1
  [ -n "$bin" ] || bin=$(term_tmux_bin) || return 1
  [ -n "$sock" ] || sock=$(CONVEYOR_HOST_OS=Darwin term_socket_path) || return 1
  [ -n "$cfg" ] || cfg=$(term_config_path) || return 1
  bash_bin=$(term_bash_bin) || return 1
  script=$(term_script_path) || return 1
  home=$(term_strip_slashes "${HOME:-}")
  term_verify_path_safe "$bin" || return 1
  term_verify_path_safe "$sock" || return 1
  term_verify_socket_len "$sock" || return 1
  term_verify_path_safe "$cfg" || return 1
  term_verify_path_safe "$home" || return 1
  log=$home/Library/Logs/$TERM_SERVICE_NAME.log
  extra+="<key>CONVEYOR_TERM_TMUX_BIN</key><string>$(term_xml "$bin")</string>"
  extra+="<key>CONVEYOR_TERM_SOCKET</key><string>$(term_xml "$sock")</string>"
  extra+="<key>CONVEYOR_TERM_CONFIG</key><string>$(term_xml "$cfg")</string>"
  for k in "${TERM_FORWARD_ENV[@]}"; do
    [ -n "${!k:-}" ] || continue
    term_verify_env_val "$k" "${!k}" || return 1
    extra+="<key>$k</key><string>$(term_xml "${!k}")</string>"
  done
  cat <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$TERM_LAUNCHD_LABEL</string>
<key>ProgramArguments</key><array><string>$(term_xml "$bash_bin")</string><string>$(term_xml "$script")</string><string>run</string><string>--service</string></array>
<key>EnvironmentVariables</key><dict><key>PATH</key><string>$(term_xml "$PATH")</string><key>HOME</key><string>$(term_xml "$HOME")</string>$extra</dict>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
<key>ThrottleInterval</key><integer>10</integer>
<key>StandardOutPath</key><string>$(term_xml "$log")</string>
<key>StandardErrorPath</key><string>$(term_xml "$log")</string>
</dict></plist>
EOF
}

# term_launchd_apply <unit> <uid> <sock> <bin> <plist_changed> -- loads or reloads launchd plist safely.
term_launchd_apply() {
  local unit=$1 uid=$2 sock=$3 bin=$4 plist_changed=$5 loaded=0 boot_out='' dom_out='' dom_rc=0
  if launchctl print "gui/$uid/$TERM_LAUNCHD_LABEL" >/dev/null 2>&1; then
    loaded=1
  fi
  if [ "$loaded" -eq 1 ]; then
    if [ "$plist_changed" -eq 0 ]; then
      if term_socket_active "$sock" "$bin"; then
        return 0
      fi
    elif term_socket_active "$sock" "$bin"; then
      echo "conveyor-term: updated $unit while server is active; run launchctl bootout gui/$uid/$TERM_LAUNCHD_LABEL && launchctl bootstrap gui/$uid $unit after ending sessions" >&2
      return 0
    fi
    launchctl bootout "gui/$uid/$TERM_LAUNCHD_LABEL" 2>/dev/null || true
    # bootout returns before the job is gone; bootstrapping in that window fails (error 5).
    for _ in $(seq 50); do
      launchctl print "gui/$uid/$TERM_LAUNCHD_LABEL" >/dev/null 2>&1 || break
      sleep 0.1
    done
  fi
  boot_out=$(launchctl bootstrap "gui/$uid" "$unit" 2>&1) && return 0
  dom_out=$(launchctl print "gui/$uid" 2>&1) || dom_rc=$?
  if [ "$dom_rc" -ne 0 ]; then
    case "$dom_out"$'\n'"$boot_out" in
      *'Domain does not support'*|*'Could not find domain'*)
        echo "conveyor-term: wrote $unit; launchd gui/$uid domain is unavailable (headless session); run dashboard_term_service.sh ensure to start now or re-run install in a GUI session" >&2
        return 0 ;;
    esac
  fi
  echo "conveyor-term: launchctl refused $unit${boot_out:+: $boot_out}" >&2
  return 1
}

# term_browser_start -- starts browserd.py as a direct child of the caller (never in $(...)) and sets browser_pid.
term_browser_start() {
  browser_pid=''
  local self script py='' cand rc=0
  self=$(term_script_path 2>/dev/null) || return 1
  script=${self%/*}/../../conveyor/browser/browserd.py
  [ -f "$script" ] || return 1
  for cand in python3 python /opt/homebrew/bin/python3 /usr/local/bin/python3; do
    command -v "$cand" >/dev/null 2>&1 || continue
    "$cand" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 9) else 1)' </dev/null >/dev/null 2>&1 || continue
    py=$cand; break
  done
  [ -n "$py" ] || return 1
  "$py" -B -c 'import json, os, sys
script = os.path.abspath(sys.argv[1])
root = os.path.dirname(os.path.dirname(os.path.dirname(script)))
if root not in sys.path: sys.path.insert(0, root)
from conveyor.browser import browserd, cli, slots
sock = browserd.default_control_socket()
if len(os.fsencode(str(sock))) > slots.MAX_SOCKET_BYTES:
    print(f"conveyor-term: browser socket path exceeds {slots.MAX_SOCKET_BYTES} bytes: {sock}", file=sys.stderr)
    sys.exit(2)
try:
    present = slots.check_private_socket(sock)
except OSError as exc:
    print(f"conveyor-term: unsafe browser socket path {sock}: {exc}", file=sys.stderr)
    sys.exit(2)
if present:
    conn = cli.UnixHTTPConnection(str(sock), timeout=1.0)
    try:
        conn.request("GET", "/health", headers={"X-Conveyor-Browser": "1"})
        resp = conn.getresponse()
        raw = resp.read()
        data = json.loads(raw.decode("utf-8")) if raw else {}
        if resp.status == 200 and data.get("ok"):
            sys.exit(1)
    except (OSError, ValueError):
        pass
    finally:
        conn.close()
try:
    slots.ensure_private_dir(sock.parent)
except OSError as exc:
    print(f"conveyor-term: unsafe browser runtime dir {sock.parent}: {exc}", file=sys.stderr)
    sys.exit(2)
sys.exit(0)' "$script" </dev/null >/dev/null || rc=$?
  [ "$rc" -eq 0 ] || return 1
  "$py" -B "$script" </dev/null >/dev/null 2>&1 &
  browser_pid=$!
}

# term_run [--service] -- prepares verified 0700 socket dir and config under lock, runs tmux in foreground (-D)
# while holding the lock until the socket answers (so ensure/install cannot race startup), then releases it.
# With --service (used by systemd/launchd), exits 0 if a server is already active so service managers do not loop.
term_run() {
  local service_mode=0 bin sock sock_dir cfg tmux_pid='' browser_pid='' locked=0 rc=0 tries=0
  local prev_exit prev_int prev_term prev_hup
  if [ "$#" -gt 0 ]; then
    if [ "$#" -eq 1 ] && [ "$1" = --service ]; then
      service_mode=1
    else
      echo "conveyor-term: unknown run option: $*" >&2
      return 2
    fi
  fi
  bin=$(term_tmux_bin) || return 1
  term_probe_no_start "$bin" || return 1
  sock=$(term_socket_path) || return 1
  sock_dir=${sock%/*}
  cfg=$(term_config_path) || return 1
  term_ensure_socket_dir "$sock_dir" || return 1
  prev_exit=$(trap -p EXIT)
  prev_int=$(trap -p INT)
  prev_term=$(trap -p TERM)
  prev_hup=$(trap -p HUP)
  trap '[ -n "${browser_pid:-}" ] && { kill -TERM "$browser_pid" 2>/dev/null || true; wait "$browser_pid" 2>/dev/null || true; browser_pid=""; }; [ -n "${tmux_pid:-}" ] && { kill -TERM "$tmux_pid" 2>/dev/null || true; wait "$tmux_pid" 2>/dev/null || true; tmux_pid=""; }; [ "${locked:-0}" -eq 1 ] && { term_lock_release "$sock_dir"; locked=0; }' EXIT
  trap '[ -n "${browser_pid:-}" ] && { kill -TERM "$browser_pid" 2>/dev/null || true; wait "$browser_pid" 2>/dev/null || true; browser_pid=""; }; [ -n "${tmux_pid:-}" ] && { kill -INT "$tmux_pid" 2>/dev/null || true; wait "$tmux_pid" 2>/dev/null || true; tmux_pid=""; }; exit 130' INT
  trap '[ -n "${browser_pid:-}" ] && { kill -TERM "$browser_pid" 2>/dev/null || true; wait "$browser_pid" 2>/dev/null || true; browser_pid=""; }; [ -n "${tmux_pid:-}" ] && { kill -TERM "$tmux_pid" 2>/dev/null || true; wait "$tmux_pid" 2>/dev/null || true; tmux_pid=""; }; exit 143' TERM
  trap '[ -n "${browser_pid:-}" ] && { kill -TERM "$browser_pid" 2>/dev/null || true; wait "$browser_pid" 2>/dev/null || true; browser_pid=""; }; [ -n "${tmux_pid:-}" ] && { kill -HUP "$tmux_pid" 2>/dev/null || true; wait "$tmux_pid" 2>/dev/null || true; tmux_pid=""; }; exit 129' HUP
  term_lock_acquire "$sock_dir" || rc=1
  if [ "$rc" -eq 0 ]; then
    locked=1
    term_verify_socket_file "$sock" || rc=1
  fi
  if [ "$rc" -eq 0 ] && term_socket_active "$sock" "$bin"; then
    if [ "$service_mode" -eq 1 ]; then
      echo "conveyor-term: tmux server is already active on $sock; leaving existing server running" >&2
      term_lock_release "$sock_dir"
      locked=0
      eval "${prev_exit:-trap - EXIT}"
      eval "${prev_int:-trap - INT}"
      eval "${prev_term:-trap - TERM}"
      eval "${prev_hup:-trap - HUP}"
      return 0
    fi
    echo "conveyor-term: tmux server is already active on $sock; refusing to replace or unlink active socket" >&2
    rc=1
  fi
  if [ "$rc" -eq 0 ]; then
    term_write_config "$cfg" "$bin" "$sock" || rc=1
  fi
  if [ "$rc" -eq 0 ]; then
    env -u TMUX "$bin" -S "$sock" -f "$cfg" -D &
    tmux_pid=$!
    while kill -0 "$tmux_pid" 2>/dev/null && ! term_socket_active "$sock" "$bin"; do
      tries=$((tries + 1))
      if [ "$tries" -ge 200 ]; then
        echo "conveyor-term: timed out waiting for tmux socket $sock to become active" >&2
        kill -TERM "$tmux_pid" 2>/dev/null || true
        wait "$tmux_pid" 2>/dev/null || true
        tmux_pid=''
        rc=1
        break
      fi
      sleep 0.05
    done
    term_lock_release "$sock_dir"
    locked=0
    if [ -n "$tmux_pid" ]; then
      term_browser_start || browser_pid=''
      wait "$tmux_pid" || rc=$?
      tmux_pid=''
      if [ -n "$browser_pid" ]; then
        kill -TERM "$browser_pid" 2>/dev/null || true
        wait "$browser_pid" 2>/dev/null || true
        browser_pid=''
      fi
    fi
  fi
  if [ "$locked" -eq 1 ]; then
    term_lock_release "$sock_dir"
    locked=0
  fi
  if [ -n "$prev_exit" ]; then eval "$prev_exit"; else trap - EXIT; fi
  if [ -n "$prev_int" ]; then eval "$prev_int"; else trap - INT; fi
  if [ -n "$prev_term" ]; then eval "$prev_term"; else trap - TERM; fi
  if [ -n "$prev_hup" ]; then eval "$prev_hup"; else trap - HUP; fi
  return "$rc"
}

# term_install -- installs the per-user conveyor-term service without restarting an already-running server.
term_install() {
  (
    umask 077
    local bin sock sock_dir cfg unit tmp='' uid locked=0 plist_changed=1 self='' qself=''
    if [ "$(term_host_os)" != Darwin ] && ! term_systemd_ok; then
      self=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)/${BASH_SOURCE[0]##*/}
      printf -v qself '%q' "$self"
      echo "conveyor-term: systemd --user is not available; no unit was written or service stopped" >&2
      echo "conveyor-term: run conveyor-term in the foreground instead:" >&2
      echo "  bash $qself run" >&2
      exit 1
    fi
    bin=$(term_tmux_bin) || exit 1
    term_probe_no_start "$bin" || exit 1
    sock=$(term_socket_path) || exit 1
    sock_dir=${sock%/*}
    cfg=$(term_config_path) || exit 1
    term_ensure_socket_dir "$sock_dir" || exit 1
    trap '[ "$locked" -eq 1 ] && term_lock_release "$sock_dir"; [ -n "$tmp" ] && rm -f "$tmp"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    term_lock_acquire "$sock_dir" || exit 1
    locked=1
    term_verify_socket_file "$sock" || exit 1
    term_write_config "$cfg" "$bin" "$sock" || exit 1
    term_reload_config "$sock" "$cfg" "$bin" || exit 1
    unit=$(term_unit_path) || exit 1
    if [ -L "$unit" ] || [ -d "$unit" ]; then
      echo "conveyor-term: refusing symlink or directory unit path: $unit" >&2
      exit 1
    fi
    mkdir -p -- "${unit%/*}" || exit 1
    tmp=$(mktemp "${unit}.new.XXXXXX") || exit 1
    if [ "$(term_host_os)" = Darwin ]; then
      mkdir -p -- "$(term_strip_slashes "${HOME:-}")/Library/Logs" || exit 1
      term_render_launchd "$bin" "$sock" "$cfg" > "$tmp" || exit 1
      if [ -f "$unit" ] && cmp -s "$tmp" "$unit"; then plist_changed=0; fi
      mv -f "$tmp" "$unit" || exit 1
      tmp=''
      uid=$(id -u)
      # Release .lock before launchctl bootstrap: RunAtLoad runs `run --service`, which acquires it.
      term_lock_release "$sock_dir"
      locked=0
      term_launchd_apply "$unit" "$uid" "$sock" "$bin" "$plist_changed" || exit 1
    else
      term_render_systemd "$bin" "$cfg" > "$tmp" || exit 1
      mv -f "$tmp" "$unit" || exit 1
      tmp=''
      systemctl --user daemon-reload || exit 1
      systemctl --user enable "$TERM_SYSTEMD_UNIT" || exit 1
      if ! systemctl --user is-active --quiet "$TERM_SYSTEMD_UNIT"; then
        # Release .lock before systemctl start: conveyor-term.service runs `run --service`, which acquires it.
        term_lock_release "$sock_dir"
        locked=0
        systemctl --user start "$TERM_SYSTEMD_UNIT" || exit 1
      fi
    fi
  )
}

# term_uninstall -- stops and removes the per-user conveyor-term unit without unlinking any socket directly.
term_uninstall() {
  local unit
  unit=$(term_unit_path) || return 1
  if [ "$(term_host_os)" = Darwin ]; then
    launchctl bootout "gui/$(id -u)/$TERM_LAUNCHD_LABEL" 2>/dev/null || true
    rm -f "$unit"
  else
    systemctl --user disable --now "$TERM_SYSTEMD_UNIT" 2>/dev/null || true
    rm -f "$unit"
    systemctl --user daemon-reload
  fi
}

# term_in_systemd_unit -- returns 0 when running inside the Board's systemd service cgroup (dashboard.service).
term_in_systemd_unit() {
  [ -r /proc/self/cgroup ] || return 1
  grep -qE ':([^:]*)/dashboard\.service$' /proc/self/cgroup 2>/dev/null
}

# term_has_systemd_unit -- returns 0 when Linux default env has an installed conveyor-term.service; 2 on path error.
term_has_systemd_unit() {
  local unit=''
  [ "$(term_host_os)" = Linux ] || return 1
  [ -z "${CONVEYOR_TERM_SOCKET:-}${CONVEYOR_TERM_SOCKET_DIR:-}${CONVEYOR_TERM_CONFIG:-}" ] || return 1
  unit=$(term_unit_path) || return 2
  [ -f "$unit" ]
}

# term_start_server <bin> <sock> <cfg> [unit_rc] -- starts conveyor-term outside dashboard.service on Linux so
# sessions survive Board restarts and stay outside dashboard.service's MemoryMax cap.
term_start_server() {
  local bin=$1 sock=$2 cfg=$3 unit_rc=${4:-}
  if [ "$(term_host_os)" = Linux ]; then
    if [ -z "$unit_rc" ]; then
      unit_rc=0
      term_has_systemd_unit || unit_rc=$?
    fi
    [ "$unit_rc" -eq 2 ] && return 1
    if [ "$unit_rc" -eq 0 ]; then
      if ! command -v systemctl >/dev/null 2>&1; then
        echo "conveyor-term: $TERM_SYSTEMD_UNIT is installed but systemctl was not found" >&2
        return 1
      fi
      systemctl --user start "$TERM_SYSTEMD_UNIT" || return 1
      for _ in $(seq 50); do
        term_socket_active "$sock" "$bin" && return 0
        sleep 0.1
      done
      return 0
    fi
    if term_in_systemd_unit || {
      command -v systemd-run >/dev/null 2>&1 && term_systemd_ok
    }; then
      if ! command -v systemd-run >/dev/null 2>&1; then
        echo "conveyor-term: systemd-run is missing; run dashboard_term_service.sh install so sessions survive Board restarts" >&2
        return 1
      fi
      systemd-run --user --scope --quiet --collect \
        --description="Conveyor standalone terminal tmux server" \
        -- env -u TMUX "$bin" -S "$sock" -f "$cfg" start-server || term_socket_active "$sock" "$bin" || return 1
      return 0
    fi
  fi
  env -u TMUX "$bin" -S "$sock" -f "$cfg" start-server || term_socket_active "$sock" "$bin" || return 1
}

# term_ensure_server -- ensures a detached conveyor-term tmux server is running on the private 0700 socket.
term_ensure_server() {
  local bin sock sock_dir cfg unit_rc=0 locked=0
  bin=$(term_tmux_bin) || return 1
  term_probe_no_start "$bin" || return 1
  sock=$(term_socket_path) || return 1
  sock_dir=${sock%/*}
  term_ensure_socket_dir "$sock_dir" || return 1
  (
    trap '[ "$locked" -eq 1 ] && term_lock_release "$sock_dir"' EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    term_lock_acquire "$sock_dir" || exit 1
    locked=1
    term_verify_socket_file "$sock" || exit 1
    if term_socket_active "$sock" "$bin"; then
      exit 0
    fi
    cfg=$(term_config_path) || exit 1
    term_write_config "$cfg" "$bin" "$sock" || exit 1
    term_has_systemd_unit || unit_rc=$?
    [ "$unit_rc" -eq 2 ] && exit 1
    if [ "$unit_rc" -eq 0 ]; then
      # Release .lock before systemctl start: conveyor-term.service runs `run --service`, which acquires it.
      term_lock_release "$sock_dir"
      locked=0
    fi
    term_start_server "$bin" "$sock" "$cfg" "$unit_rc" || exit 1
    term_verify_socket_file "$sock" || exit 1
    term_socket_active "$sock" "$bin" || {
      echo "conveyor-term: tmux server did not stay active on $sock" >&2
      exit 1
    }
  )
}

# term_tmux <args...> -- runs tmux against the verified conveyor-term socket with -N so clients never auto-spawn.
term_tmux() {
  local bin sock sock_dir
  if [ "$#" -eq 0 ]; then
    echo "conveyor-term: term_tmux requires a tmux subcommand" >&2
    return 2
  fi
  bin=$(term_tmux_bin) || return 1
  sock=$(term_socket_path) || return 1
  sock_dir=${sock%/*}
  term_verify_socket_dir "$sock_dir" || return 1
  term_verify_socket_file "$sock" || return 1
  if [ ! -S "$sock" ]; then
    echo "conveyor-term: tmux socket absent: $sock (conveyor-term service is not running)" >&2
    return 1
  fi
  env -u TMUX "$bin" -N -S "$sock" "$@"
}

# term_probe -- verifies tmux binary, -N support, window-size latest, and default-terminal terminfo.
term_probe() {
  local bin ws=no dt
  bin=$(term_tmux_bin) || return 1
  term_probe_no_start "$bin" || return 1
  if term_probe_window_size "$bin"; then ws=yes; fi
  dt=$(term_default_terminal)
  printf 'tmux=%s\nno_start=yes\nwindow_size_latest=%s\ndefault_terminal=%s\n' "$bin" "$ws" "$dt"
}

term_service_main() {
  case "${1:-}" in
    install) shift; term_install "$@" ;;
    uninstall) shift; term_uninstall "$@" ;;
    run) shift; term_run "$@" ;;
    ensure) shift; term_ensure_server "$@" ;;
    render-unit)
      shift
      if [ "$(term_host_os)" = Darwin ]; then term_render_launchd "$@"
      else term_render_systemd "$@"; fi ;;
    render-config) shift; term_render_config "$@" ;;
    write-config) shift; term_write_config_reload "$@" ;;
    probe) shift; term_probe "$@" ;;
    socket-path) shift; term_socket_path "$@" ;;
    tmux) shift; term_tmux "$@" ;;
    *)
      echo "usage: dashboard_term_service.sh <install|uninstall|run|ensure|render-unit|render-config|write-config|probe|socket-path|tmux>" >&2
      return 2 ;;
  esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -uo pipefail
  term_service_main "$@"
fi

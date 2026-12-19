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
TERM_FORWARD_ENV=(XDG_CONFIG_HOME TERMINFO TERMINFO_DIRS LANG LC_CTYPE LC_ALL SHELL)

# CONVEYOR_HOST_OS drives either OS branch in tests (twin of host_os in dashboard.sh: a change to one is made to both).
term_host_os() { printf '%s' "${CONVEYOR_HOST_OS:-$(uname -s)}"; }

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

# term_socket_dir -- resolves the per-user private socket directory for conveyor-term.
term_socket_dir() {
  local dir=''
  if [ -n "${CONVEYOR_TERM_SOCKET_DIR:-}" ]; then
    dir=$(term_strip_slashes "$CONVEYOR_TERM_SOCKET_DIR")
  elif [ -n "${CONVEYOR_TERM_SOCKET:-}" ]; then
    term_verify_path_safe "$CONVEYOR_TERM_SOCKET" || return 1
    dir=$(term_strip_slashes "${CONVEYOR_TERM_SOCKET%/*}")
  elif [ "$(term_host_os)" = Darwin ]; then
    term_verify_path_safe "${HOME:-}" || return 1
    dir=$(term_strip_slashes "$HOME")/Library/Caches/$TERM_SERVICE_NAME
  elif [ -n "${XDG_RUNTIME_DIR:-}" ]; then
    term_verify_path_safe "$XDG_RUNTIME_DIR" || return 1
    dir=$(term_strip_slashes "$XDG_RUNTIME_DIR")/$TERM_SERVICE_NAME
  elif [ -n "${RUNTIME_DIRECTORY:-}" ]; then
    dir=$(term_strip_slashes "${RUNTIME_DIRECTORY%%:*}")
  else
    local uid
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
    printf '%s\n' "$sock"
    return 0
  fi
  dir=$(term_socket_dir) || return 1
  printf '%s/tmux.sock\n' "$dir"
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

# term_probe_no_start [tmux_bin] -- verifies tmux supports -N (no auto-start) without spawning any server.
term_probe_no_start() {
  local bin=${1:-} out='' rc=0
  [ -n "$bin" ] || bin=$(term_tmux_bin) || return 1
  out=$(LC_ALL=C env -u TMUX "$bin" -N -S /dev/null/conveyor-term-probe list-sessions 2>&1) || rc=$?
  if [ "$rc" -eq 0 ]; then return 0; fi
  case $out in
    *'error connecting to '*|*'no server running on '*)
      case $out in
        *'unknown option'*|*'invalid option'*|*'illegal option'*|*'usage:'*) ;;
        *) return 0 ;;
      esac ;;
  esac
  echo "conveyor-term: $bin does not support -N (requires tmux 3.2+): ${out%%$'\n'*}" >&2
  return 1
}

# term_tmux_version_at_least <tmux_bin> <major> <minor> -- returns 0 iff tmux -V reports major.minor or newer.
term_tmux_version_at_least() {
  local bin=${1:-} req_maj=${2:-} req_min=${3:-} out='' got_maj got_min
  [ -n "$bin" ] && [ -n "$req_maj" ] && [ -n "$req_min" ] || return 1
  out=$(LC_ALL=C "$bin" -V 2>/dev/null) || return 1
  [[ $out =~ ([0-9]+)\.([0-9]+) ]] || return 1
  got_maj=${BASH_REMATCH[1]}
  got_min=${BASH_REMATCH[2]}
  (( 10#$got_maj > 10#$req_maj || (10#$got_maj == 10#$req_maj && 10#$got_min >= 10#$req_min) ))
}

# term_probe_option <tmux_bin> <scope> <option> <value> -- returns 0 iff tmux accepts the set-option directive.
term_probe_option() {
  local bin=${1:-} scope=${2:-} opt=${3:-} val=${4:-} base probe_dir sock rc=0
  [ -n "$bin" ] || bin=$(term_tmux_bin) || return 1
  base=$(term_strip_slashes "${TMPDIR:-/tmp}")
  if [ -z "$base" ] || [ ! -d "$base" ] || [ "${#base}" -gt 85 ]; then base=/tmp; fi
  probe_dir=$(umask 077 && mktemp -d "$base/ct-p.XXXXXX") || return 1
  sock=$probe_dir/s
  LC_ALL=C env -u TMUX "$bin" -S "$sock" -f /dev/null start-server \; set-option "$scope" "$opt" "$val" >/dev/null 2>&1 || rc=$?
  LC_ALL=C env -u TMUX "$bin" -N -S "$sock" kill-server >/dev/null 2>&1 || true
  rm -rf "$probe_dir"
  return "$rc"
}

# term_probe_window_size [tmux_bin] -- returns 0 iff tmux accepts window-size latest.
term_probe_window_size() {
  term_probe_option "${1:-}" -gw window-size latest
}

# term_render_config [tmux_bin] -- prints the managed tmux configuration for conveyor-term.
term_render_config() {
  local bin=${1:-} default_term tf=RGB:usstyle
  [ -n "$bin" ] || bin=$(term_tmux_bin) || return 1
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
EOF
  if term_probe_option "$bin" -gw window-size latest; then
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

# term_write_config [config_path] [tmux_bin] -- atomically writes the managed 0600 tmux config.
term_write_config() {
  local cfg=${1:-} bin=${2:-} tmp
  [ -n "$cfg" ] || cfg=$(term_config_path) || return 1
  [ -n "$bin" ] || bin=$(term_tmux_bin) || return 1
  term_verify_path_safe "$cfg" || return 1
  if [ -L "$cfg" ] || [ -d "$cfg" ]; then
    echo "conveyor-term: refusing symlink or directory config path: $cfg" >&2
    return 1
  fi
  mkdir -p -- "${cfg%/*}" || return 1
  tmp=$(umask 077 && mktemp "${cfg}.new.XXXXXX") || return 1
  if ! term_render_config "$bin" > "$tmp" || ! chmod 600 "$tmp" || ! mv -f "$tmp" "$cfg"; then
    rm -f "$tmp"
    return 1
  fi
}

# term_verify_env_val <name> <value> -- rejects CR/LF characters in generated unit environment values.
term_verify_env_val() {
  local name=$1 val=$2
  if [[ $val == *$'\n'* || $val == *$'\r'* ]]; then
    echo "conveyor-term: refusing $name containing newline" >&2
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
  local bin=${1:-} cfg=${2:-} bash_bin script k extra=''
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
    extra+="Environment=\"CONVEYOR_TERM_SOCKET=$(term_sd_quote "$CONVEYOR_TERM_SOCKET")\""$'\n'
  elif [ -n "${CONVEYOR_TERM_SOCKET_DIR:-}" ]; then
    local sdir
    sdir=$(term_strip_slashes "$CONVEYOR_TERM_SOCKET_DIR")
    term_verify_path_safe "$sdir" || return 1
    extra+="Environment=\"CONVEYOR_TERM_SOCKET_DIR=$(term_sd_quote "$sdir")\""$'\n'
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
RuntimeDirectory=$TERM_SERVICE_NAME
RuntimeDirectoryMode=0700
RuntimeDirectoryPreserve=yes
ExecStart="$(term_sd_exec "$bash_bin")" "$(term_sd_exec "$script")" run --service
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
  [ -n "$bin" ] || bin=$(term_tmux_bin) || return 1
  [ -n "$sock" ] || sock=$(CONVEYOR_HOST_OS=Darwin term_socket_path) || return 1
  [ -n "$cfg" ] || cfg=$(term_config_path) || return 1
  bash_bin=$(term_bash_bin) || return 1
  script=$(term_script_path) || return 1
  home=$(term_strip_slashes "${HOME:-}")
  term_verify_path_safe "$bin" || return 1
  term_verify_path_safe "$sock" || return 1
  term_verify_path_safe "$cfg" || return 1
  term_verify_path_safe "$home" || return 1
  term_verify_env_val PATH "${PATH:-}" || return 1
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

# term_run [--service] -- prepares verified 0700 socket dir and config, then execs tmux in foreground (-D).
# With --service (used by systemd/launchd), exits 0 if a server is already active so service managers do not loop.
term_run() {
  local service_mode=0 bin sock sock_dir cfg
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
  term_verify_socket_file "$sock" || return 1
  if term_socket_active "$sock" "$bin"; then
    if [ "$service_mode" -eq 1 ]; then
      echo "conveyor-term: tmux server is already active on $sock; leaving existing server running" >&2
      return 0
    fi
    echo "conveyor-term: tmux server is already active on $sock; refusing to replace or unlink active socket" >&2
    return 1
  fi
  term_write_config "$cfg" "$bin" || return 1
  exec env -u TMUX "$bin" -S "$sock" -f "$cfg" -D
}

# term_install -- installs the per-user conveyor-term service without restarting an already-running server.
term_install() {
  local bin sock sock_dir cfg unit tmp uid
  bin=$(term_tmux_bin) || return 1
  term_probe_no_start "$bin" || return 1
  sock=$(term_socket_path) || return 1
  sock_dir=${sock%/*}
  cfg=$(term_config_path) || return 1
  term_ensure_socket_dir "$sock_dir" || return 1
  term_verify_socket_file "$sock" || return 1
  term_write_config "$cfg" "$bin" || return 1
  unit=$(term_unit_path) || return 1
  if [ -L "$unit" ] || [ -d "$unit" ]; then
    echo "conveyor-term: refusing symlink or directory unit path: $unit" >&2
    return 1
  fi
  mkdir -p -- "${unit%/*}" || return 1
  tmp=$(mktemp "${unit}.new.XXXXXX") || return 1
  if [ "$(term_host_os)" = Darwin ]; then
    mkdir -p -- "$(term_strip_slashes "${HOME:-}")/Library/Logs" || { rm -f "$tmp"; return 1; }
    if ! term_render_launchd "$bin" "$sock" "$cfg" > "$tmp" || ! mv -f "$tmp" "$unit"; then
      rm -f "$tmp"; return 1
    fi
    uid=$(id -u)
    if ! launchctl print "gui/$uid/$TERM_LAUNCHD_LABEL" >/dev/null 2>&1; then
      launchctl bootstrap "gui/$uid" "$unit" || { echo "conveyor-term: launchctl refused $unit" >&2; return 1; }
    fi
  else
    if ! term_render_systemd "$bin" "$cfg" > "$tmp" || ! mv -f "$tmp" "$unit"; then
      rm -f "$tmp"; return 1
    fi
    systemctl --user daemon-reload || return 1
    systemctl --user enable "$TERM_SYSTEMD_UNIT" || return 1
    if ! systemctl --user is-active --quiet "$TERM_SYSTEMD_UNIT"; then
      systemctl --user start "$TERM_SYSTEMD_UNIT" || return 1
    fi
  fi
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

# term_start_server <bin> <sock> <cfg> -- starts conveyor-term outside dashboard.service on Linux so sessions survive
# Board restarts and stay outside dashboard.service's MemoryMax cap.
term_start_server() {
  local bin=$1 sock=$2 cfg=$3 unit=''
  if [ "$(term_host_os)" = Linux ]; then
    if [ -z "${CONVEYOR_TERM_SOCKET:-}${CONVEYOR_TERM_SOCKET_DIR:-}${CONVEYOR_TERM_CONFIG:-}" ]; then
      unit=$(term_unit_path) || return 1
      if [ -f "$unit" ]; then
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
    fi
    if term_in_systemd_unit || {
      command -v systemd-run >/dev/null 2>&1 && command -v systemctl >/dev/null 2>&1 \
        && systemctl --user show-environment >/dev/null 2>&1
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
  local bin sock sock_dir cfg
  bin=$(term_tmux_bin) || return 1
  term_probe_no_start "$bin" || return 1
  sock=$(term_socket_path) || return 1
  sock_dir=${sock%/*}
  term_ensure_socket_dir "$sock_dir" || return 1
  term_verify_socket_file "$sock" || return 1
  if term_socket_active "$sock" "$bin"; then
    return 0
  fi
  cfg=$(term_config_path) || return 1
  term_write_config "$cfg" "$bin" || return 1
  term_start_server "$bin" "$sock" "$cfg" || return 1
  term_verify_socket_file "$sock" || return 1
  term_socket_active "$sock" "$bin" || {
    echo "conveyor-term: tmux server did not stay active on $sock" >&2
    return 1
  }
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
    write-config) shift; term_write_config "$@" ;;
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

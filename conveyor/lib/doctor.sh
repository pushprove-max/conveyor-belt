# SPDX-License-Identifier: Apache-2.0
# Standalone terminal diagnostics for doctor() and setup() (lib/setup.sh), sourced lazily by both.
# Reads the private terminal policy file beside the Board auth store (never host.json or committed config),
# and checks tmux availability, -D/-N flags, tmux-256color terminfo, and conveyor-term socket liveness
# through .claude/scripts/dashboard_term_service.sh when terminal mode is enabled.

# The private terminal policy file beside the Board auth store (twin of TERM_POLICY in
# .claude/scripts/dashboard_server_term_policy.py). Never reads host.json or committed project configuration.
termpolicy() {
  local a
  declare -F boardauth >/dev/null || . "${BASH_SOURCE[0]%/*}/install.sh" || return 1
  a=$(boardauth) && [ -n "$a" ] || return 1
  printf '%s/dashboard-term.json\n' "$(dirname "$a")"
}

# Reads the terminal mode from <policy-file> (default: termpolicy()).
# Prints `local` when the file is absent (p_absent); prints `off`, `local`, or `admin-mfa` from a valid policy file
# (twin of TERM_MODES and TERM_DEFAULT_POLICY in .claude/scripts/dashboard_server_term_policy.py).
# Returns 2 when the policy file exists but jq is not on PATH; returns 1 (naming the file and defect on stdout)
# for a symlink, unreadable/non-regular file, invalid JSON, or any mode outside the allowlist.
termmode() {
  local f=${1:-} m
  [ -n "$f" ] || f=$(termpolicy) || { echo "the terminal policy path could not be resolved"; return 1; }
  if p_absent "$f"; then
    echo local
    return 0
  fi
  if [ -L "$f" ]; then
    echo "$f is a symlink (refusing symlink terminal policy file)"
    return 1
  fi
  if [ ! -f "$f" ] || [ ! -r "$f" ]; then
    echo "$f is not a readable regular file"
    return 1
  fi
  type -P jq >/dev/null || return 2
  if ! jq -es 'length == 1 and (.[0] | type == "object")' "$f" >/dev/null 2>&1; then
    echo "$f is not a single JSON object"
    return 1
  fi
  m=$(jq -r 'if (.mode | type) == "string" then .mode else empty end' "$f" 2>/dev/null) || m=''
  case $m in
    off|local|admin-mfa) printf '%s\n' "$m"; return 0 ;;
    *) echo "$f sets mode ${m:-<missing or non-string>} (expected off, local, or admin-mfa)"; return 1 ;;
  esac
}

# Verifies tmux <bin> supports -D (foreground server mode) without spawning any tmux server.
termfgprobe() { # <tmux_bin>
  local bin=${1:-} out='' rc=0
  [ -n "$bin" ] || { echo "tmux binary path is empty"; return 1; }
  out=$(LC_ALL=C env -u TMUX "$bin" -D -S /dev/null/conveyor-term-probe -f /dev/null </dev/null 2>&1) || rc=$?
  if [ "$rc" -eq 0 ]; then return 0; fi
  case $out in
    *'error connecting to '*|*'no server running on '*|*'error creating '*)
      case $out in
        *'unknown option'*|*'invalid option'*|*'illegal option'*|*'usage:'*) ;;
        *) return 0 ;;
      esac ;;
  esac
  echo "$bin does not support -D: ${out%%$'\n'*}"
  return 1
}

# Doctor's standalone terminal checks: prints default local when dashboard-term.json is absent, and stays silent
# when explicit mode is off. When mode is local (including default absent) or admin-mfa, verifies tmux availability,
# -D and -N flags, tmux-256color terminfo, and conveyor-term socket liveness via .claude/scripts/dashboard_term_service.sh.
termdoctor() {
  local f mode rc=0 svc srv out line bin='' no_start='' ws='' dt='' e sock pid bad=0
  svc=${HERE%/*}/.claude/scripts/dashboard_term_service.sh
  srv=${HERE%/*}/.claude/scripts/dashboard_server.py
  f=$(termpolicy) || { echo "missing: a valid terminal policy path; fix: check CONVEYOR_DASHBOARD_AUTH or CONVEYOR_RULING_LOG"; return 1; }
  mode=$(termmode "$f") || rc=$?
  if [ "$rc" = 2 ]; then
    echo "not checked: standalone terminals: the terminal policy file $f is read with jq"
    return 0
  elif [ "$rc" != 0 ]; then
    echo "missing: a valid terminal policy file ($mode); fix: rewrite $f with $BOARD_VENV/bin/python3 $srv terminals off, or terminals local --owner <admin>, or terminals admin-mfa --owner <admin> --origin <https-url>"
    return 1
  fi
  if p_absent "$f"; then
    echo "ok: standalone terminals default to local on loopback ($f is absent; run $BOARD_VENV/bin/python3 $srv terminals off to disable)"
  fi
  [ "$mode" != off ] || return 0
  if [ ! -f "$svc" ]; then
    echo "not checked: standalone terminals: this copy of Conveyor has no $svc"
    return 0
  fi
  if ! out=$(bash "$svc" probe 2>&1); then
    case $out in
      *'tmux not found'*|*'not executable'*)
        echo "missing: tmux, for standalone terminals${out:+ (${out//$'\n'/; })}; fix: install tmux 3.2 or newer (brew install tmux, or sudo apt install tmux)" ;;
      *'does not support -N'*)
        echo "missing: tmux with -N support, for standalone terminals${out:+ (${out//$'\n'/; })}; fix: install tmux 3.2 or newer (brew install tmux, or sudo apt install tmux)" ;;
      *)
        echo "missing: tmux prerequisites, for standalone terminals${out:+ (${out//$'\n'/; })}; fix: install tmux 3.2 or newer and run bash $svc probe" ;;
    esac
    return 1
  fi
  while IFS= read -r line; do
    case $line in
      tmux=?*)
        [ -z "$bin" ] || { echo "missing: valid probe output from $svc (duplicate line: $line); fix: run bash $svc probe"; return 1; }
        bin=${line#tmux=} ;;
      no_start=yes)
        [ -z "$no_start" ] || { echo "missing: valid probe output from $svc (duplicate line: $line); fix: run bash $svc probe"; return 1; }
        no_start=yes ;;
      window_size_latest=yes|window_size_latest=no)
        [ -z "$ws" ] || { echo "missing: valid probe output from $svc (duplicate line: $line); fix: run bash $svc probe"; return 1; }
        ws=${line#window_size_latest=} ;;
      default_terminal=tmux-256color|default_terminal=screen-256color)
        [ -z "$dt" ] || { echo "missing: valid probe output from $svc (duplicate line: $line); fix: run bash $svc probe"; return 1; }
        dt=${line#default_terminal=} ;;
      *)
        echo "missing: valid probe output from $svc (unexpected line: $line); fix: run bash $svc probe"
        return 1 ;;
    esac
  done <<<"$out"
  if [ -z "$bin" ] || [ "$no_start" != yes ] || [ -z "$dt" ]; then
    echo "missing: tmux probe details from $svc${out:+ (${out//$'\n'/; })}; fix: run bash $svc probe"
    return 1
  fi
  if e=$(termfgprobe "$bin"); then
    echo "ok: tmux ($bin), with -D and -N support, for standalone terminals"
  else
    echo "missing: tmux with -D support, for standalone terminals ($e); fix: install tmux 3.2 or newer (brew install tmux, or sudo apt install tmux)"
    bad=1
  fi
  if [ "$dt" = tmux-256color ]; then
    echo "ok: tmux-256color terminfo, for standalone terminals"
  else
    echo "warning: tmux-256color terminfo is missing (conveyor-term uses $dt); fix: install ncurses-term (Linux) or Homebrew ncurses (macOS)"
  fi
  if ! sock=$(bash "$svc" socket-path 2>&1); then
    echo "missing: the conveyor-term socket path${sock:+ (${sock//$'\n'/; })}; fix: set XDG_RUNTIME_DIR or CONVEYOR_TERM_SOCKET, then run bash $svc install"
    bad=1
  elif pid=$(bash "$svc" tmux display-message -p '#{pid}' 2>&1) && [[ $pid =~ ^[0-9]+$ ]]; then
    echo "ok: the conveyor-term service (socket $sock, pid $pid)"
  else
    echo "missing: the conveyor-term service is not running on $sock${pid:+ (${pid//$'\n'/; })}; fix: run bash $svc install"
    bad=1
  fi
  return "$bad"
}

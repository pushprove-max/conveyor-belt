# SPDX-License-Identifier: Apache-2.0
# Sourced by lib/install.sh: probes a working systemd --user manager and prints foreground commands when absent.

# Probes a working systemd --user manager via dashboard_term_service.sh's shared term_systemd_ok().
# Returns 0 on Darwin (no systemd --user manager) or when available, 1 when absent, or 2 (with an error printed)
# if the helper script is missing. Respects CONVEYOR_HOST_OS like host_os() and term_host_os().
systemd_user_ok() {
  [ "${CONVEYOR_HOST_OS:-$(uname -s)}" != Darwin ] || return 0
  local svc=${HERE%/*}/.claude/scripts/dashboard_term_service.sh
  [ -f "$svc" ] || { echo "conveyor: systemd probe helper missing: $svc" >&2; return 2; }
  # shellcheck source=/dev/null # resolved relative to $HERE at runtime
  (set --; . "$svc" && term_systemd_ok)
}
# Prints the foreground conveyor-term command when terminal mode is enabled, or a policy error note.
nosystemd_term_cmd() { # <dashboard_term_service.sh>
  local svc=$1 tf mode rc=0 qsvc
  declare -F termmode >/dev/null || . "${BASH_SOURCE[0]%/*}/doctor.sh" || return 0
  tf=$(termpolicy) || { echo "conveyor: could not resolve terminal policy path; run conveyor.sh doctor before starting conveyor-term" >&2; return 0; }
  mode=$(termmode "$tf") || rc=$?
  if [ "$rc" = 2 ]; then
    echo "conveyor: could not check terminal policy $tf without jq; install jq and run conveyor.sh doctor before starting conveyor-term" >&2
  elif [ "$rc" != 0 ]; then
    echo "conveyor: could not read terminal policy $tf${mode:+ ($mode)}; run conveyor.sh doctor before starting conveyor-term" >&2
  elif [ "$mode" != off ]; then
    printf -v qsvc '%q' "$svc"
    echo "  $(printf %q "$BASH") $qsvc run  # conveyor-term" >&2
  fi
}
# Prints foreground replacement commands when systemd --user is absent.
nosystemd_hint() { # <repo> <machine_code> <board_script> <term_svc>
  local repo=$1 code=$2 board_s=$3 term_s=$4 dash_svc=${HERE%/*}/.claude/scripts/dashboard_service.sh qbash qcode board_cmd
  [ -f "$dash_svc" ] || { echo "conveyor: board foreground helper missing: $dash_svc" >&2; return 2; }
  printf -v qbash '%q' "$BASH"
  # shellcheck source=/dev/null # resolved relative to $HERE at runtime
  board_cmd=$(set --; . "$dash_svc" && board_fg_cmd "$repo" "$board_s") || return 2
  echo "conveyor: systemd --user is not available; no service was stopped or unit written" >&2
  echo "conveyor: run these in the foreground instead:" >&2
  if [ -n "$code" ]; then
    printf -v qcode '%q' "$code"
    echo "  conveyor machine  # or: $qbash $qcode machine" >&2
  fi
  echo "  $board_cmd" >&2
  nosystemd_term_cmd "$term_s"
}

# Normalizes duplicate slashes and trailing slashes (preserving "/") without following symlinks.
service_norm_dir() { # <dir>
  local d=$1
  while [[ $d == *//* ]]; do d=${d//\/\//\/}; done
  while [ "$d" != / ] && [ "${d%/}" != "$d" ]; do d=${d%/}; done
  printf '%s' "$d"
}

# True when <dir> equals or is under $HOME/.claude, checked lexically (catches symlinks inside ~/.claude/ pointing out)
# and via p_realpath (catches symlinks pointing in, .. traversal, and symlinked $HOME).
service_is_claude_dir() { # <dir> <claude_raw> <claude_real>
  local d craw=$2 creal=$3 rp
  [ -n "$craw" ] || return 1
  d=$(service_norm_dir "$1")
  case $d in "$craw"|"$craw/"*) return 0 ;; esac
  [ -n "$creal" ] || return 1
  rp=$(p_realpath "$1") || return 1
  case $rp in "$creal"|"$creal/"*) return 0 ;; esac
  return 1
}

# Single-pass systemd unescape for Environment="PATH=..." (\\, \", %%) or unquoted Environment=PATH=... (%%).
service_sd_unescape() { # <value> <quoted:0|1>
  local val=$1 quoted=$2 out='' i=0 ch nxt
  while [ "$i" -lt "${#val}" ]; do
    ch=${val:i:1}
    nxt=${val:i+1:1}
    if [ "$quoted" = 1 ] && [ "$ch" = '\' ] && { [ "$nxt" = '\' ] || [ "$nxt" = '"' ]; }; then
      out+=$nxt; i=$((i + 2))
    elif [ "$ch" = '%' ] && [ "$nxt" = '%' ]; then
      out+='%'; i=$((i + 2))
    else
      out+=$ch; i=$((i + 1))
    fi
  done
  printf '%s' "$out"
}

# Prints PATH from an existing systemd user unit (Linux) or launchd plist (macOS).
# Returns 0 with PATH on stdout when found; returns 1 when the file is absent or has no PATH entry.
service_existing_path() { # <unit-file> <host_os>
  local f=$1 os=$2 line val
  [ -f "$f" ] || return 1
  if [ "$os" = Darwin ]; then
    python3 -c '
import plistlib, sys
try:
    with open(sys.argv[1], "rb") as fh:
        data = plistlib.load(fh)
except Exception as exc:
    sys.stderr.write(f"conveyor: warning: could not read existing PATH from {sys.argv[1]} ({exc})\n")
    sys.exit(1)
env = data.get("EnvironmentVariables") if isinstance(data, dict) else None
path = env.get("PATH") if isinstance(env, dict) else None
if isinstance(path, str):
    sys.stdout.write(path)
    sys.exit(0)
sys.exit(1)
' "$f"
    return $?
  fi
  line=$(grep -E '^Environment=("PATH=|PATH=)' "$f" | tail -n 1) || return 1
  if [[ $line == 'Environment="PATH='*'"' ]]; then
    val=${line#'Environment="PATH='}
    service_sd_unescape "${val%'"'}" 1
    return 0
  elif [[ $line == 'Environment=PATH='* ]]; then
    service_sd_unescape "${line#'Environment=PATH='}" 0
    return 0
  fi
  return 1
}

# Tool binary names Conveyor's machine service needs: reuses req_names() (lib/requires.sh), skipping macOS formula
# names (handled via P_GNUTOOLS on Darwin), plus gh, node, and optional AI CLIs for every project served.
service_tools() {
  local n list=' '
  declare -F req_names >/dev/null || . "${BASH_SOURCE[0]%/*}/requires.sh" || return 1
  for n in $(req_names) gh node claude codex opencode agy; do
    case $n in coreutils|findutils|gnu-sed|grep) continue ;; esac
    case $list in *" $n "*) ;; *) list="$list$n "; printf '%s\n' "$n" ;; esac
  done
}

# True when colon-separated <path> contains an executable regular file named <tool>.
service_has_tool() { # <path> <tool>
  local p=$1 t=$2 d
  local -a dirs=()
  [ -n "$p" ] && [ -n "$t" ] || return 1
  IFS=':' read -r -a dirs <<<"$p"
  for d in "${dirs[@]}"; do
    [ -n "$d" ] && [ -f "$d/$t" ] && [ -x "$d/$t" ] && return 0
  done
  return 1
}

# True when colon-separated <path> has a */opt/<pkg>/libexec/gnubin folder providing executable <tool>.
service_has_gnutool() { # <path> <pkg> <tool>
  local p=$1 pkg=$2 t=$3 d
  local -a dirs=()
  [ -n "$p" ] && [ -n "$pkg" ] && [ -n "$t" ] || return 1
  IFS=':' read -r -a dirs <<<"$p"
  for d in "${dirs[@]}"; do
    case $(service_norm_dir "$d") in
      */opt/"$pkg"/libexec/gnubin) [ -f "$d/$t" ] && [ -x "$d/$t" ] && return 0 ;;
    esac
  done
  return 1
}

# True when <dir> provides a tool in <tools> or (on Darwin) a P_GNUTOOLS entry that <cur_path> lacks.
service_dir_adds_tool() { # <dir> <cur_path> <host_os> <tools...>
  local d=$1 cur=$2 os=$3 t spec pkg nd
  shift 3
  for t in "$@"; do
    if ! service_has_tool "$cur" "$t" && [ -f "$d/$t" ] && [ -x "$d/$t" ]; then
      return 0
    fi
  done
  if [ "$os" = Darwin ]; then
    nd=$(service_norm_dir "$d")
    for spec in $P_GNUTOOLS; do
      pkg=${spec%%:*}; t=${spec#*:}
      if ! service_has_gnutool "$cur" "$pkg" "$t"; then
        case $nd in
          */opt/"$pkg"/libexec/gnubin) [ -f "$d/$t" ] && [ -x "$d/$t" ] && return 0 ;;
        esac
      fi
    done
  fi
  return 1
}

# The user's standard folders of language tools that exist on this machine, one a line: cargo's, each GOPATH entry's
# bin (GOPATH is a list, as PATH is), and Go's own. service_build_path() puts them on the service's PATH; tooldoctor()
# (lib/doctor.sh) reads them to say that install-service adds one.
service_user_dirs() {
  local d
  local -a gp=()
  IFS=':' read -r -a gp <<<"${GOPATH:-${HOME:+$HOME/go}}"
  for d in "${CARGO_HOME:-${HOME:+$HOME/.cargo}}" "${gp[@]}" "${P_HOSTROOT:-}/usr/local/go"; do
    [[ $d == /* ]] && [ -d "$d/bin" ] && printf '%s\n' "$d/bin"
  done
  return 0
}

# Builds the service unit PATH from <unit-file>'s existing PATH (if any) and <caller-path> for <host_os>.
# Omits empty, nonexistent, and ~/.claude/ folders; appends caller folders only when they add a needed tool
# missing from an existing unit PATH, then the user's standard tool folders (service_user_dirs), last so no tool in use
# changes; warns on stderr naming any needed tool left missing by omitting ~/.claude/.
service_build_path() { # <unit-file> <caller-path> <host_os>
  local unit=$1 caller=$2 os=$3 craw='' creal='' existing='' has_existing=0
  local tools_out='' out='' omitted='' d nd x dup spec pkg t
  local -a tool_arr=() ex_dirs=() caller_dirs=() user_dirs=() out_dirs=() omitted_dirs=() missing=()
  if [ -n "${HOME:-}" ]; then
    craw=$(service_norm_dir "$HOME/.claude")
    creal=$(p_realpath "$craw") || creal=''
  fi
  tools_out=$(service_tools) || return 1
  [ -z "$tools_out" ] || mapfile -t tool_arr <<<"$tools_out"
  if existing=$(service_existing_path "$unit" "$os"); then
    has_existing=1
    IFS=':' read -r -a ex_dirs <<<"$existing"
    for d in "${ex_dirs[@]}"; do
      [ -n "$d" ] && [ -d "$d" ] || continue
      if service_is_claude_dir "$d" "$craw" "$creal"; then
        omitted_dirs+=("$d")
        continue
      fi
      nd=$(service_norm_dir "$d"); dup=0
      for x in "${out_dirs[@]}"; do [ "$(service_norm_dir "$x")" != "$nd" ] || { dup=1; break; }; done
      [ "$dup" = 1 ] || out_dirs+=("$d")
    done
  fi
  out=$(IFS=':'; printf '%s' "${out_dirs[*]}")
  IFS=':' read -r -a caller_dirs <<<"$caller"
  for d in "${caller_dirs[@]}"; do
    [ -n "$d" ] && [ -d "$d" ] || continue
    if service_is_claude_dir "$d" "$craw" "$creal"; then
      omitted_dirs+=("$d")
      continue
    fi
    nd=$(service_norm_dir "$d"); dup=0
    for x in "${out_dirs[@]}"; do [ "$(service_norm_dir "$x")" != "$nd" ] || { dup=1; break; }; done
    [ "$dup" = 0 ] || continue
    if [ "$has_existing" = 1 ] && ! service_dir_adds_tool "$d" "$out" "$os" "${tool_arr[@]}"; then
      continue
    fi
    out_dirs+=("$d")
    out=$(IFS=':'; printf '%s' "${out_dirs[*]}")
  done
  mapfile -t user_dirs < <(service_user_dirs)
  for d in "${user_dirs[@]}"; do
    ! service_is_claude_dir "$d" "$craw" "$creal" || continue
    nd=$(service_norm_dir "$d"); dup=0
    for x in "${out_dirs[@]}"; do [ "$(service_norm_dir "$x")" != "$nd" ] || { dup=1; break; }; done
    [ "$dup" = 1 ] || out_dirs+=("$d")
  done
  out=$(IFS=':'; printf '%s' "${out_dirs[*]}")
  if [ "${#omitted_dirs[@]}" -gt 0 ]; then
    omitted=$(IFS=':'; printf '%s' "${omitted_dirs[*]}")
    for t in "${tool_arr[@]}"; do
      if ! service_has_tool "$out" "$t" && service_has_tool "$omitted" "$t"; then
        missing+=("$t")
      fi
    done
    if [ "$os" = Darwin ]; then
      for spec in $P_GNUTOOLS; do
        pkg=${spec%%:*}; t=${spec#*:}
        if ! service_has_gnutool "$out" "$pkg" "$t" && service_has_gnutool "$omitted" "$pkg" "$t"; then
          dup=0
          for x in "${missing[@]}"; do [ "$x" != "$t" ] || { dup=1; break; }; done
          [ "$dup" = 1 ] || missing+=("$t")
        fi
      done
    fi
    if [ "${#missing[@]}" -gt 0 ]; then
      echo "conveyor: warning: omitted folder(s) under ~/.claude/ from service PATH; missing tool(s): ${missing[*]}" >&2
    fi
  fi
  printf '%s' "$out"
}

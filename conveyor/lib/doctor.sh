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

# jq validator for dashboard-term.json (twin of TERM_MODES, term_policy_state(), and _term_validate_mode_origin() in
# .claude/scripts/dashboard_server_term_policy.py). Extracted to keep termmode() short and readable.
TERMMODE_JQ='
    def valid_port($p):
      ($p | test("^[1-9][0-9]{0,4}$")) and (($p | tonumber) <= 65535) and (($p | tonumber) != 443);
    def valid_ipv4($h):
      ($h | split(".")) as $parts
      | ($parts | length == 4) and ($parts | all(test("^(0|[1-9][0-9]{0,2})$") and (tonumber <= 255)));
    def valid_dns($h):
      ($h | length <= 253)
      and ($h | split(".") | any(test("^[0-9]+$") | not))
      and ($h | test("^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*$"));
    def valid_ipv6($h):
      if ($h | test(":::")) or ($h | test("^[0-9a-f:.]+$") | not) then false
      else
        ($h | split("::")) as $halves
        | if ($halves | length) > 2 or ($h | contains(":") | not) then false
          else
            ($halves[0] | split(":") | map(select(. != ""))) as $left
            | ((if ($halves | length) == 2 then $halves[1] else "" end) | split(":") | map(select(. != ""))) as $right
            | ($left + $right) as $all
            | if ($halves | length) == 2 and (($h | startswith("::") | not) and ($halves[0] | endswith(":"))) then false
              elif ($halves | length) == 2 and (($h | endswith("::") | not) and ($halves[1] | startswith(":"))) then false
              elif ($halves | length) == 1 and (($h | startswith(":")) or ($h | endswith(":"))) then false
              elif ($all | length) > 0 and ($all[-1] | contains(".")) then
                valid_ipv4($all[-1]) and ($all[:-1] | all(test("^[0-9a-f]{1,4}$")))
                and (if ($halves | length) == 2 then ($all[:-1] | length) < 6 else ($all[:-1] | length) == 6 end)
              else
                ($all | all(test("^[0-9a-f]{1,4}$")))
                and (if ($halves | length) == 2 then ($all | length) < 8 else ($all | length) == 8 end)
              end
          end
      end;
    def ipv6_loopback($h):
      if $h == "::1" then true
      elif ($h | test("^::ffff:[0-9.]+$")) then
        valid_ipv4($h[7:]) and ($h[7:] | startswith("127."))
      elif ($h | test("^::ffff:7f[0-9a-f]{2}:(0|[1-9a-f][0-9a-f]{0,3})$")) then
        true
      else
        false
      end;
    def valid_origin($o; $loopback):
      if ($o | type) != "string" or ($o | startswith("https://") | not) then false
      else
        ($o[8:]) as $netloc
        | if $netloc == "" or ($netloc | test("[/?#@\\\\]")) or ($netloc | explode | any(. <= 32 or . >= 127)) then false
          else
            (if ($netloc | startswith("[")) then
               ($netloc | capture("^\\[(?<host>[^\\]]+)\\](?::(?<port>.*))?$") // null)
             else
               ($netloc | capture("^(?<host>[^:]+)(?::(?<port>.*))?$") // null)
             end) as $c
            | if $c == null then false
              elif $c.port != null and (valid_port($c.port) | not) then false
              elif ($netloc | startswith("[")) then
                valid_ipv6($c.host) and (($loopback | not) or ipv6_loopback($c.host))
              elif valid_ipv4($c.host) then
                ($loopback | not) or ($c.host | startswith("127."))
              elif valid_dns($c.host) then
                ($loopback | not) or $c.host == "localhost"
              else
                false
              end
          end
      end;
    if length != 1 or (.[0] | type != "object") then
      "err:\($f) is not a single JSON object"
    else
      .[0] as $p
      | ($p.mode) as $m
      | if ($m | type) != "string" or (($m == "off" or $m == "local" or $m == "admin-mfa") | not) then
          "err:\($f) sets mode \(if ($m | type) == "string" and $m != "" then $m else "<missing or non-string>" end) (expected off, local, or admin-mfa)"
        elif $m == "off" then
          "ok:off"
        elif ($p.owner | type) != "string" or ($p.owner | test("^[A-Za-z0-9._-]{1,40}$") | not) then
          "err:\($f) has missing or invalid owner for mode \($m)"
        elif ($p.epoch | type) != "number" or ($p.epoch | isfinite | not) or ($p.epoch | floor != .) then
          "err:\($f) has missing or invalid epoch for mode \($m) (expected integer)"
        elif ($p.mfaDigest | type) != "string" or ($p.mfaDigest | length) != 64 then
          "err:\($f) has missing or invalid mfaDigest for mode \($m) (expected 64-character digest)"
        elif $m == "admin-mfa" and ($p.origin == null or $p.origin == "") then
          "err:\($f) is missing origin for mode admin-mfa"
        elif $m == "admin-mfa" and (valid_origin($p.origin; false) | not) then
          "err:\($f) has invalid origin for mode admin-mfa (expected exact https origin)"
        elif $m == "local" and $p.origin != null and (valid_origin($p.origin; true) | not) then
          "err:\($f) has invalid origin for mode local (expected exact loopback https origin)"
        else
          "ok:\($m)"
        end
    end
'

# Reads the terminal mode from <policy-file> (default: termpolicy()).
# Prints `local` when the file is absent (p_absent); prints `off`, `local`, or `admin-mfa` from a valid policy file
# (twin of TERM_MODES, TERM_DEFAULT_POLICY, term_policy_state(), and _term_validate_mode_origin() in
# .claude/scripts/dashboard_server_term_policy.py).
# Returns 2 when the policy file exists but jq is not on PATH; returns 1 (naming the file and defect on stdout)
# for a symlink, unreadable/non-regular file, invalid JSON, unknown mode, or missing/invalid owner, epoch, mfaDigest,
# or origin fields.
termmode() {
  local f=${1:-} res=''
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
  res=$(jq -rs --arg f "$f" "$TERMMODE_JQ" "$f" 2>/dev/null) || { echo "$f is not a single JSON object"; return 1; }
  case $res in
    ok:off|ok:local|ok:admin-mfa) printf '%s\n' "${res#ok:}"; return 0 ;;
    err:*) printf '%s\n' "${res#err:}"; return 1 ;;
    *) echo "$f is not a single JSON object"; return 1 ;;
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
  local f mode rc=0 svc srv out line bin='' no_start='' ws='' dt='' e sock pid bad=0 qf qpy qsrv qsvc
  svc=${HERE%/*}/.claude/scripts/dashboard_term_service.sh
  srv=${HERE%/*}/.claude/scripts/dashboard_server.py
  printf -v qsvc '%q' "$svc"
  printf -v qsrv '%q' "$srv"
  printf -v qpy '%q' "$BOARD_VENV/bin/python3"
  f=$(termpolicy) || { echo "missing: a valid terminal policy path; fix: check CONVEYOR_DASHBOARD_AUTH or CONVEYOR_RULING_LOG"; return 1; }
  printf -v qf '%q' "$f"
  mode=$(termmode "$f") || rc=$?
  if [ "$rc" = 2 ]; then
    echo "not checked: standalone terminals: the terminal policy file $f is read with jq"
    return 0
  elif [ "$rc" != 0 ]; then
    echo "missing: a valid terminal policy file ($mode); fix: rewrite $qf with $qpy $qsrv terminals off, or terminals local --owner <admin>, or terminals admin-mfa --owner <admin> --origin <https-url>"
    return 1
  fi
  if p_absent "$f"; then
    echo "ok: standalone terminals default to local on loopback ($f is absent; run $qpy $qsrv terminals off to disable)"
  fi
  [ "$mode" != off ] || return 0
  if [ ! -f "$svc" ]; then
    echo "not checked: standalone terminals: this copy of Conveyor has no $svc"
    return 0
  fi
  if ! out=$(bash "$svc" probe 2>&1); then
    case $out in
      *'tmux not found'*)
        echo "missing: tmux, for standalone terminals${out:+ (${out//$'\n'/; })}; fix: install tmux 3.2 or newer (brew install tmux, or sudo apt install tmux)" ;;
      *'not executable'*)
        echo "missing: an executable tmux binary, for standalone terminals${out:+ (${out//$'\n'/; })}; fix: check CONVEYOR_TERM_TMUX_BIN and its execute permission" ;;
      *'does not support -N'*)
        echo "missing: tmux with -N support, for standalone terminals${out:+ (${out//$'\n'/; })}; fix: install tmux 3.2 or newer (brew install tmux, or sudo apt install tmux)" ;;
      *)
        echo "missing: tmux prerequisites, for standalone terminals${out:+ (${out//$'\n'/; })}; fix: install tmux 3.2 or newer and run bash $qsvc probe" ;;
    esac
    return 1
  fi
  while IFS= read -r line; do
    case $line in
      tmux=?*)
        [ -z "$bin" ] || { echo "missing: valid probe output from $svc (duplicate line: $line); fix: run bash $qsvc probe"; return 1; }
        bin=${line#tmux=} ;;
      no_start=yes)
        [ -z "$no_start" ] || { echo "missing: valid probe output from $svc (duplicate line: $line); fix: run bash $qsvc probe"; return 1; }
        no_start=yes ;;
      window_size_latest=yes|window_size_latest=no)
        [ -z "$ws" ] || { echo "missing: valid probe output from $svc (duplicate line: $line); fix: run bash $qsvc probe"; return 1; }
        ws=${line#window_size_latest=} ;;
      default_terminal=tmux-256color|default_terminal=screen-256color)
        [ -z "$dt" ] || { echo "missing: valid probe output from $svc (duplicate line: $line); fix: run bash $qsvc probe"; return 1; }
        dt=${line#default_terminal=} ;;
      *)
        echo "missing: valid probe output from $svc (unexpected line: $line); fix: run bash $qsvc probe"
        return 1 ;;
    esac
  done <<<"$out"
  if [ -z "$bin" ] || [ "$no_start" != yes ] || [ -z "$dt" ]; then
    echo "missing: tmux probe details from $svc${out:+ (${out//$'\n'/; })}; fix: run bash $qsvc probe"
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
    echo "missing: the conveyor-term socket path${sock:+ (${sock//$'\n'/; })}; fix: set XDG_RUNTIME_DIR or CONVEYOR_TERM_SOCKET, then run bash $qsvc install"
    bad=1
  elif pid=$(bash "$svc" tmux display-message -p '#{pid}' 2>&1) && [[ $pid =~ ^[0-9]+$ ]]; then
    echo "ok: the conveyor-term service (socket $sock, pid $pid)"
  else
    echo "missing: the conveyor-term service is not running on $sock${pid:+ (${pid//$'\n'/; })}; fix: run bash $qsvc install"
    bad=1
  fi
  return "$bad"
}

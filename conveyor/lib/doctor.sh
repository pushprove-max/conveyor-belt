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

# WSL2 mount check: inspects actual filesystem types (via p_fstype(), never hardcoded /mnt/*) across checkout,
# worktree, state, $VERSIONS, and TMPDIR (plus $CALLED when distinct), warning on Windows-mounted 9p/drvfs filesystems.
wslmountdoctor() {
  local i fs warned=0 checked=0 unchecked=0
  local labels=(checkout worktree state versions TMPDIR)
  local paths=("${MAIN:-}" "${CARDS:-}" "${ST:-}" "${VERSIONS:-}" "${TMPDIR:-/tmp}")
  local fixes=(
    "move the checkout to the Linux ext4 filesystem in WSL2"
    "set CONVEYOR_CARDS or move the project folder to the Linux ext4 filesystem in WSL2"
    "set stateDir in the host file to a folder on the Linux ext4 filesystem in WSL2"
    "move XDG_DATA_HOME to the Linux ext4 filesystem in WSL2"
    "set TMPDIR to a folder on the Linux ext4 filesystem in WSL2 (such as /tmp)"
  )
  if [ -n "${CALLED:-}" ] && [ "$CALLED" != "${MAIN:-}" ] && [ "$CALLED" != "${CARDS:-}" ]; then
    labels+=("current worktree")
    paths+=("$CALLED")
    fixes+=("move the worktree to the Linux ext4 filesystem in WSL2")
  fi
  for i in "${!labels[@]}"; do
    [ -n "${paths[i]}" ] || continue
    if ! fs=$(p_fstype "${paths[i]}"); then
      unchecked=$((unchecked + 1))
      continue
    fi
    checked=$((checked + 1))
    case $fs in
      9p|drvfs)
        echo "warning: ${labels[i]} (${paths[i]}) is on a Windows-mounted filesystem ($fs), which slows git, builds, and tests; fix: ${fixes[i]}"
        warned=1 ;;
    esac
  done
  if [ "$warned" = 0 ] && [ "$unchecked" = 0 ] && [ "$checked" -gt 0 ]; then
    echo "ok: WSL2 filesystem mounts (checkout, worktree, state, versions, and TMPDIR are not on 9p/drvfs)"
  elif [ "$warned" = 0 ] && [ "$unchecked" -gt 0 ]; then
    echo "not checked: WSL2 filesystem mounts (could not read mount type via findmnt or /proc/mounts)"
  fi
}

# WSL2 bwrap user-namespace probe (used by both research-bash and buildersandbox.sh).
wslbwrapdoctor() {
  local bin out='' rc=0
  if ! bin=$(type -P bwrap 2>/dev/null); then
    echo "warning: bwrap (bubblewrap) is not installed, so research-bash and buildersandbox.sh cannot isolate sessions; fix: install bubblewrap (sudo apt install bubblewrap)"
    return 0
  fi
  out=$(timeout 5 "$bin" --unshare-user --unshare-pid --ro-bind / / --dev /dev --proc /proc -- true </dev/null 2>&1) || rc=$?
  if [ "$rc" = 0 ]; then
    echo "ok: bwrap user namespaces ($bin), for research-bash and buildersandbox.sh"
  else
    out=${out%%$'\n'*}
    echo "warning: bwrap cannot create user namespaces (${out:-exit $rc}); research-bash and buildersandbox.sh need them; fix: enable unprivileged user namespaces in WSL2 or check AppArmor settings"
  fi
}

# WSL2 /dev/shm sizing probe reusing testtmpfsinfo() from testtmpfs.sh (no duplicated parsing or size rules).
wslshmdoctor() {
  local TTF_HOST TTF_SHM TTF_MODE TTF_DIR TTF_SLOTS TTF_NEED_KB TTF_TOTAL_KB TTF_AVAIL_KB TTF_SHM_OK TTF_ERR
  declare -F testtmpfsinfo >/dev/null || . "${BASH_SOURCE[0]%/*}/testtmpfs.sh" || return 0
  if ! testtmpfsinfo; then
    echo "warning: testtmpfs configuration problem ($TTF_ERR); fix: check testTmpfs and testTmpMB in $TTF_HOST"
    return 0
  fi
  case $TTF_MODE in
    false)
      echo "note: $TTF_SHM is not used for tests (testTmpfs is false; tests use /tmp)" ;;
    path)
      echo "ok: testtmpfs uses $TTF_DIR" ;;
    auto)
      if [ "$TTF_DIR" = "$TTF_SHM" ]; then
        echo "ok: $TTF_SHM ($((TTF_AVAIL_KB / 1024)) MB free of $((TTF_TOTAL_KB / 1024)) MB, meets $((TTF_NEED_KB / 1024)) MB for testtmpfs with $TTF_SLOTS slot(s))"
      elif [ "$TTF_SHM_OK" = 0 ]; then
        echo "warning: $TTF_SHM is unavailable or not writable for testtmpfs, so tests fall back to /tmp; fix: check the $TTF_SHM mount in WSL2 or set testTmpfs in $TTF_HOST"
      elif [[ $TTF_AVAIL_KB =~ ^[0-9]+$ && $TTF_TOTAL_KB =~ ^[0-9]+$ ]]; then
        echo "warning: $TTF_SHM has $((TTF_AVAIL_KB / 1024)) MB free ($((TTF_TOTAL_KB / 1024)) MB total), below the $((TTF_NEED_KB / 1024)) MB testtmpfs needs for $TTF_SLOTS slot(s), so tests fall back to /tmp; fix: increase $TTF_SHM (or memory in .wslconfig), lower testTmpMB, or set testTmpfs to false or a Linux ext4 folder in $TTF_HOST"
      else
        echo "warning: $TTF_SHM is unavailable or not writable for testtmpfs, so tests fall back to /tmp; fix: check the $TTF_SHM mount in WSL2 or set testTmpfs in $TTF_HOST"
      fi ;;
  esac
}

# WSL2 optional sh-accel probe for gcc and libjq.so.1 (mirrors dlopen("libjq.so.1") in conveyor_builtins.c).
wslacceldoctor() {
  local has_gcc=0 has_libjq=0
  ! type -P gcc >/dev/null 2>&1 || has_gcc=1
  if ! type -P python3 >/dev/null 2>&1; then
    if [ "$has_gcc" = 1 ]; then echo "ok: optional gcc, for sh-accel builtins"
    else echo "note: optional gcc is not installed, so Conveyor runs without sh-accel builtins; fix: install build-essential (sudo apt install build-essential)"; fi
    echo "not checked: optional libjq.so.1 (python3 is required to probe it)"
    return 0
  fi
  ! python3 -S -c 'import ctypes; ctypes.CDLL("libjq.so.1")' >/dev/null 2>&1 || has_libjq=1
  if [ "$has_gcc" = 1 ] && [ "$has_libjq" = 1 ]; then
    echo "ok: optional gcc and libjq.so.1, for sh-accel builtins"
    return 0
  fi
  if [ "$has_gcc" = 1 ]; then echo "ok: optional gcc, for sh-accel builtins"
  else echo "note: optional gcc is not installed, so Conveyor runs without sh-accel builtins; fix: install build-essential (sudo apt install build-essential)"; fi
  if [ "$has_libjq" = 1 ]; then echo "ok: optional libjq.so.1, for the sh-accel jq builtin"
  else echo "note: optional libjq.so.1 is not installed, so the sh-accel jq builtin is skipped and PATH jq is used; fix: install libjq1 (sudo apt install libjq1)"; fi
}

# WSL2 Chromium probe reusing shotsbin() and shotsnote() from conveyor/commands/shots.sh.
wslchromiumdoctor() {
  local bin
  declare -F shotsbin >/dev/null || . "${BASH_SOURCE[0]%/*}/../commands/shots.sh" || return 0
  if bin=$(shotsbin); then
    echo "ok: Chromium for conveyor.sh shots ($bin)"
  else
    shotsnote
  fi
}

# WSL2 diagnostics for doctor() (lib/setup.sh): mount types, bwrap user namespaces, /dev/shm sizing,
# optional gcc/libjq.so.1, and Chromium (shots.sh). tmux is checked by req_report() and termdoctor().
wsldoctor() {
  wslmountdoctor
  wslbwrapdoctor
  wslshmdoctor
  wslacceldoctor
  wslchromiumdoctor
}

# First Python 3.9+ executable on PATH (shared by termaiddoctor and browserdoctor).
py39bin() {
  local py found=''
  for py in python3 python; do
    found=$(type -P "$py" 2>/dev/null) || continue
    "$found" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 9) else 1)' </dev/null >/dev/null 2>&1 || { found=''; continue; }
    printf '%s\n' "$found"
    return 0
  done
  return 1
}

# Bundled termaid check for Mermaid rendering in Claude Code replies and /terminal (reads vendor/termaid/VERSION and
# checks for Python 3.9+ on PATH; never runs termaid or uvx, never fails doctor, and always returns 0).
termaiddoctor() {
  local verfile ver='' found=''
  verfile=${HERE:-${BASH_SOURCE[0]%/*}/..}/vendor/termaid/VERSION
  if [ -f "$verfile" ] && [ -r "$verfile" ]; then
    IFS= read -r ver < "$verfile" || [ -n "$ver" ] || ver=''
    ver=${ver%$'\r'}
  fi
  if [ -z "$ver" ] || [[ ! $ver =~ [^[:space:]] ]]; then
    echo "warning: bundled termaid version file is missing or empty ($verfile)"
    return 0
  fi
  if found=$(py39bin); then
    echo "ok: termaid $ver (bundled; Python 3.9+ at $found)"
  else
    echo "note: termaid $ver (bundled), needs Python 3.9 or later on PATH for Mermaid rendering"
  fi
}

# Per-terminal browser status check: delegates discovery and hints to conveyor/browser/launch.py and checks
# browserd.sock /health without starting any daemon or browser. Always returns 0.
browserdoctor() {
  local base py='' bdir out=''
  base=${HERE:-${BASH_SOURCE[0]%/*}/..}
  bdir=$base/browser
  if [ ! -f "$bdir/launch.py" ] || [ ! -f "$bdir/browserd.py" ]; then
    echo "not checked: terminal browser: this copy of Conveyor has no $bdir"
    return 0
  fi
  if ! py=$(py39bin); then
    echo "note: terminal browser needs Python 3.9 or later on PATH"
    return 0
  fi
  out=$("$py" -B -c '
import json, os, sys
root = os.path.dirname(os.path.dirname(os.path.abspath(sys.argv[1])))
if root not in sys.path:
    sys.path.insert(0, root)
from conveyor.browser import browserd, cli, launch, slots
try:
    b = launch.discover_browser()
    if b:
        print(f"ok: terminal browser binary ({b})")
    else:
        print(f"note: terminal browser binary not found; {launch.missing_browser_hint()}")
except launch.BrowserNotFoundError as exc:
    print(f"warning: terminal browser binary invalid ({exc})")
sock = browserd.default_control_socket()
try:
    present = slots.check_private_socket(sock)
except OSError as exc:
    print(f"warning: terminal browser daemon socket {sock} is unsafe ({exc})")
    sys.exit(0)
if not present:
    print(f"note: terminal browser daemon is not running ({sock}; starts automatically with conveyor-term)")
    sys.exit(0)
conn = cli.UnixHTTPConnection(str(sock), timeout=1.5)
try:
    conn.request("GET", "/health", headers={"X-Conveyor-Browser": "1"})
    resp = conn.getresponse()
    raw = resp.read()
    if resp.status == 200:
        data = json.loads(raw.decode("utf-8")) if raw else {}
        cnt = data.get("count", 0)
        print(f"ok: terminal browser daemon running ({sock}, {cnt} reserved)")
    else:
        print(f"warning: terminal browser daemon at {sock} did not answer /health cleanly")
except (OSError, ValueError) as exc:
    print(f"warning: terminal browser daemon socket {sock} is unreachable ({exc})")
finally:
    conn.close()
' "$bdir" 2>&1) || {
    echo "warning: terminal browser status check failed (${out//$'\n'/; })"
    return 0
  }
  [ -z "$out" ] || printf '%s\n' "$out"
  return 0
}

# The program that a shell starts first for <command>, past variables set before it and the wrappers env, exec, nohup,
# time and timeout <time>. Fails for any other shape (a shell builtin such as cd or command, a variable, a quoted
# program, a PATH the command sets itself): what it starts is then not known without running it. A command that first
# ends itself with an error when `command -v <tool>` finds nothing needs that tool. A start that ends the command with an
# error when `[ -x <path> ]` fails is passed over, to the program after it (setup's ready ESLint entry, lib/setup.sh).
toolword() { # <command>
  local s=$1
  local guard_re='^[[:space:]]*\[[[:space:]]+-x[[:space:]]+[A-Za-z0-9._+/-]+[[:space:]]+\][[:space:]]*\|\|[[:space:]]*(\{[^{}]*[;[:space:]]exit[[:space:]]+[1-9][0-9]*[[:space:]]*;[[:space:]]*\}|exit[[:space:]]+[1-9][0-9]*)[[:space:]]*;(.*)$'
  local need_re='^[[:space:]]*command[[:space:]]+-v[[:space:]]+([A-Za-z0-9._+-]+)[[:space:]]*(>[[:space:]]*/dev/null[[:space:]]*(2>&1[[:space:]]*)?)?\|\|[[:space:]]*(\{[^{}]*[;[:space:]])?exit[[:space:]]+[1-9]'
  local set_re='^([A-Za-z_][A-Za-z0-9_]*)=("[^"\\`(]*"|'"'[^']*'"'|[^[:space:]"'"'"'\\`;&|()<>]*)[[:space:]]+(.*)$'
  local wrap_re='^(env|exec|nohup|time|timeout[[:space:]]+[0-9.]+[smhd]?)[[:space:]]+([^-[:space:]].*)$'
  local word_re='^(~/)?([A-Za-z0-9._+/-]+)([[:space:];&|].*)?$'
  if [[ $s =~ $need_re ]]; then printf '%s\n' "${BASH_REMATCH[1]}"; return 0; fi
  [[ ! $s =~ $guard_re ]] || s=${BASH_REMATCH[2]}
  while :; do
    s=${s#"${s%%[![:space:]]*}"}
    if [[ $s =~ $set_re ]]; then
      [ "${BASH_REMATCH[1]}" != PATH ] || return 1
      s=${BASH_REMATCH[3]}
    elif [[ $s =~ $wrap_re ]]; then s=${BASH_REMATCH[2]}
    else break; fi
  done
  # A wrapper still here has options, which can take values: the program after them is not known.
  case ${s%%[[:space:]]*} in env|nohup|timeout) return 1 ;; esac
  [[ $s =~ $word_re ]] || return 1
  s=${BASH_REMATCH[1]:+$HOME/}${BASH_REMATCH[2]}
  # A clean bash is asked, as this one has the engine's functions and may have jq loaded as a builtin.
  ! env -i "$BASH" --norc -c 'case $(type -t -- "$1") in builtin|keyword) ;; *) exit 1 ;; esac' _ "$s" || return 1
  printf '%s\n' "$s"
}

# The PATH of the user's login shell, started with a clean environment, so this shell's own PATH is not in it. What the
# shell's startup files print is passed over. Fails when SHELL is not set or the shell gives no PATH in 10 s.
loginpath() {
  local o
  [ -n "${SHELL:-}" ] && [ -x "$SHELL" ] || return 1
  o=$(timeout 10 env -i HOME="${HOME:-}" USER="${USER:-}" LOGNAME="${LOGNAME:-}" SHELL="$SHELL" TERM=dumb \
    "$SHELL" -lc 'printf "\nconveyor-path=%s\n" "$PATH"' 2>/dev/null </dev/null) || return 1
  o=$(sed -n 's/^conveyor-path=//p' <<<"$o" | tail -n 1)
  [ -n "$o" ] && printf '%s\n' "$o"
}

# tooldoctor() for a project whose loop runs on the build machine the host file names: the engine of the project's
# checkout there makes the check (doctor --project-tools), over ssh in a login shell, as an operator there would. Each
# line it prints names the machine. With no answer, a `missing:` line says why, as the cards' tools are then not known.
remotetools() { # <needed tools>
  local t m cmd out rc=0 lines why
  t=$(host_ssh_target "$HOST") \
    || { echo "missing: a valid ssh target in the host file $HOST, to look for the project's tools ($1) on the build machine; fix: correct its ssh setting"; return 1; }
  declare -F lanenote_remote_match >/dev/null || . "${BASH_SOURCE[0]%/*}/lanenote.sh" || return 1
  m=$(lanenote_remote_match "$HOST" "$MAIN") \
    || { echo "missing: the project's checkout on the build machine $t, to look for its tools ($1): $t does not answer over ssh, or not exactly one record of $HOST has this project's git remote there; fix: check ssh $t and the records"; return 1; }
  m=${m#*$'\t'}
  cmd=$(CONVEYOR_MAIN=$MAIN bash -c '. "$1" > /dev/null && engine_at "$2"' _ "$HERE/foreman/lib.sh" "$m") && [ -n "$cmd" ] || return 1
  # Homebrew's folders first: a Mac's ssh session can have only /usr/bin, with no jq and bash 3.2.
  printf -v cmd 'PATH=/opt/homebrew/bin:/usr/local/bin:$PATH; %s && CONVEYOR_MAIN=%q bash "$e" doctor --project-tools' "$cmd" "$m"
  printf -v cmd 'bash -lc %q' "$cmd"
  out=$(timeout -k 2 60 ssh -o BatchMode=yes -o ConnectTimeout=5 -- "$t" "$cmd" 2>&1 </dev/null) || rc=$?
  lines=$(grep -E '^(missing|not checked|note): ' <<<"$out" | sed -E "s/^(missing|not checked|note): /\1: on the build machine $t: /")
  [ -z "$lines" ] || printf '%s\n' "$lines"
  [ "$rc" != 0 ] || return 0
  [ "$rc" != 1 ] || ! grep -q '^missing: ' <<<"$lines" || return 1
  why=$(grep . <<<"$out" | tail -n 1 | cut -c1-200)
  case $rc in 124|137) why='no answer in 60 s' ;; esac
  echo "missing: an answer from the build machine $t on the project's tools ($1): ${why:-exit $rc}; fix: check ssh $t, and update Conveyor in $m there if it is older than the one here"
  return 1
}

# doctor()'s check that the loop finds the project's tools: the program of each command of the pack (toolword) and the
# tool a manifest in the project's root needs. It starts none of them. A name is looked up on the PATH of the machine's
# running Conveyor, read from its process (p_env), as a unit file written since it started is not what it runs with;
# else on the PATH in the service's file; with no service, on this shell's, which it says. A path is looked up in the
# project. When the loop runs on another machine, the check is made there (remotetools), except with --here, which that
# machine is asked with. One `missing:` line for each tool not found, and 1 when there is one.
tooldoctor() { # [--here]
  local tc tfc tf ws l c n=0 i w u='' pid='' p='' where d at login='' why fix rc=0 err hrc=0
  local -a labels=() cmds=() order=() unread=() dirs=() udirs=()
  local -A need=()
  packget test.command tc test.fileCommand tfc test.full tf worktree.setup ws lint l \
    || { echo "missing: readable test, worktree and lint fields in the pack $PACK; fix: correct them"; return 1; }
  labels=(test.command test.fileCommand test.full worktree.setup); cmds=("$tc" "$tfc" "$tf" "$ws")
  while IFS= read -r c; do
    n=$((n + 1)); labels+=("lint command $n"); cmds+=("$(jq -r '.run // empty' <<<"$c")")
  done < <([ -z "$l" ] || jq -c '.commands // [] | .[]' <<<"$l")
  for i in "${!cmds[@]}"; do
    [[ ${cmds[i]} == *[![:space:]]* ]] || continue
    w=$(toolword "${cmds[i]}") || { unread+=("${labels[i]}"); continue; }
    [ -n "${need[$w]:-}" ] || order+=("$w")
    need[$w]+="${need[$w]:+, }${labels[i]}"
  done
  for c in Cargo.toml:cargo go.mod:go; do
    [ -f "$MAIN/${c%%:*}" ] || continue
    w=${c#*:}
    [ -n "${need[$w]:-}" ] || order+=("$w")
    need[$w]+="${need[$w]:+, }${c%%:*}"
  done
  if [ "${1:-}" != --here ] && [ ${#order[@]} != 0 ]; then
    declare -F host_is_remote >/dev/null || . "${BASH_SOURCE[0]%/*}/hostlocal.sh" || return 1
    err=$(host_is_remote "$HOST" 2>&1) || hrc=$?
    case $hrc in
      0) remotetools "${order[*]}"; return ;;
      1) ;;
      *) echo "missing: a valid host file, to know which machine to look for the project's tools on (${err##*$'\n'}); fix: correct $HOST"; return 1 ;;
    esac
  fi
  [ ${#unread[@]} = 0 ] || { printf -v w '%s, ' "${unread[@]}"; echo "not checked: the program of ${w%, }: it cannot be read from the command without running it"; }
  [ ${#order[@]} != 0 ] || return 0

  # Only this system's kind of service file counts: one left from another system runs nothing here.
  p_darwin || : # sets P_OS
  [ "${CONVEYOR_HOST_OS:-$P_OS}" = Darwin ] && w=plist || w=service
  u=$(services | cut -f1 | grep "/conveyor-machine\.$w\$" | sed -n 1p)
  [ -z "$u" ] || IFS=$'\t' read -r _ pid _ < <(machinestate)
  if [ -n "$pid" ]; then
    where="the PATH of the machine's running Conveyor (pid $pid)"
    p=$(p_env "$pid" PATH) && [ -n "$p" ] \
      || { echo "missing: $where, which could not be read, to look for the project's tools (${order[*]}); fix: run conveyor.sh doctor again, as the user that runs it"; return 1; }
  elif [ -n "$u" ]; then
    where="the PATH of the service $u"
    [[ $u == *.plist ]] && w=Darwin || w=Linux
    p=$(service_existing_path "$u" "$w") && [ -n "$p" ] \
      || { echo "missing: a PATH that can be read in the service's file $u, to look for the project's tools (${order[*]}); fix: run conveyor.sh install-service in $MAIN, which writes it"; return 1; }
  else
    p=$PATH; where="this shell's PATH"
    echo "note: this machine has no conveyor-machine service, so the project's tools are looked for on this shell's PATH"
  fi
  p=$(PATH=$p; p_path; printf '%s' "$PATH") # as conveyor.sh sets it when the service starts it

  mapfile -t udirs < <(service_user_dirs)
  for w in "${order[@]}"; do
    if [[ $w == */* ]]; then
      at=$w; [[ $w == /* ]] || at=$MAIN/${w#./}
      [ ! -f "$at" ] || [ ! -x "$at" ] || continue
      if [ ! -e "$at" ] && [ -n "$ws" ] && git -C "$MAIN" check-ignore -q -- "$at" 2>/dev/null; then
        echo "not checked: $w, for ${need[$w]}: git ignores it and it is not in $MAIN; worktree.setup may make it in each card's worktree"
        continue
      fi
      rc=1; echo "missing: $w, for ${need[$w]}: $at is not a program that can run; fix: add it and make it executable, or correct the command in $PACK"
      continue
    fi
    ! service_has_tool "$p" "$w" || continue
    rc=1; at=''; why=''
    [ -n "$login" ] || login=$(loginpath) || login=none
    if [ "$login" = none ]; then why=" (the PATH of your login shell could not be read)"
    else
      IFS=':' read -r -a dirs <<<"$login"
      for d in "${dirs[@]}"; do ! service_has_tool "$d" "$w" || { at=$d; why=", but in $d, which is on the PATH of your login shell"; break; }; done
    fi
    [ -n "$at" ] || for d in "${udirs[@]}"; do ! service_has_tool "$d" "$w" || { at=$d; why=", but in $d"; break; }; done
    if [ -z "$at" ]; then fix="install $w in a folder of that PATH, then run conveyor.sh doctor again"
    elif [ -z "$u" ]; then fix="put $at on this shell's PATH, then run conveyor.sh doctor again"
    else
      fix=''
      grep -qxF -- "$at" <<<"$(printf '%s\n' "${udirs[@]}")" || fix="add $at to the PATH in $u, then "
      # launchd keeps the file it loaded until the agent is taken out; systemd reads it again at a restart.
      if [[ $u == *.plist ]]; then fix+="run launchctl bootout gui/$(id -u)/conveyor-machine while no card runs, then conveyor.sh install-service in $MAIN"
      else fix+="run conveyor.sh install-service in $MAIN, then conveyor.sh machine-restart, which waits for the cards that run"; fi
    fi
    echo "missing: $w, for ${need[$w]}: it is not on $where$why; fix: $fix"
  done
  return $rc
}

# Advisory check for doctor() and setup(): notes when a root ESLint flat config does not ignore conveyor/state/**,
# so project lint does not walk Conveyor's state folder (issue #3990). Never fails doctor or setup.
eslint_state_note() { # [<checkout dir>]
  local d=${1:-$MAIN} f cfg=''
  for f in eslint.config.js eslint.config.mjs eslint.config.cjs eslint.config.ts eslint.config.mts eslint.config.cts; do
    [ -f "$d/$f" ] && [ -r "$d/$f" ] && [ ! -L "$d/$f" ] || continue
    cfg=$f; break
  done
  [ -n "$cfg" ] || return 0
  if ! awk '!/^[[:space:]]*(\/\/|\*)/ && /['\''"](\*\*\/)?conveyor\/state(\/\*\*|\/)?['\''"]/ { f=1; exit } END { exit !f }' "$d/$cfg" 2>/dev/null; then
    echo "note: $cfg does not leave out conveyor/state/**; add { ignores: ['conveyor/state/**'] } to it so ESLint skips Conveyor's state folder"
  fi
}

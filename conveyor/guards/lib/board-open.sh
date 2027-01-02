#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Sourced, never run. board_open <the project's main checkout>: opens the Board in the browser, once, starting it
# first when nothing serves its port. Sourced by the SessionStart hook board-open.sh (a fresh start) and by
# `foreman.sh claim` (a session made the Foreman), so both open it by the same check, start and opener. The /plugin
# config option boardAutoOpen (on by default), as CLAUDE_PLUGIN_OPTION_boardAutoOpen; "false" turns it off. The Board's
# Open at start choice in Customize (open.json in the folder of the Board installed on this machine, board_dir_, which
# its server's POST /open-at-start writes) set to Off turns it off too, in every project; a missing or unreadable file,
# or no Board job here, is On. It opens at most once per Claude Code process
# (board_once_): a /clear, resume or compact in that process, and any claim in it, opens no second tab.
# The URL is always https://localhost:<port>/ (the port read as dashboard.sh reads it): "No login on this device" lets
# this machine in there with no password, and no other name is opened. Nothing opens unless the port answers with the
# Board's login page, under the Board's own certificate. When nothing listens there, `conveyor.sh board` starts the
# Board from the checkout (CONVEYOR_BOARD_START_CMD, when set, runs in its place), its output goes to a file, one line
# says so and names the file, and the tab opens once the Board answers. The check, the start and the opener (open on
# macOS; wslview, cmd.exe, xdg-open on WSL; xdg-open elsewhere) run in the background, holding the caller half a second
# at most for the check (and half a second at most for the opener's fallback line when the Board answers).
if ! declare -F p_wsl >/dev/null 2>&1; then
  . "${BASH_SOURCE[0]%/*}/../../lib/portable.sh" || return 1
fi
# board_cc_pid_: the Claude Code process this runs under, found as the Foreman's cc_pid (conveyor/pylib/foreman/common.py) finds it: the nearest
# ancestor with a sessions/<pid>.json (Claude Code's file for a running session); prints nothing when there is none.
board_cc_pid_() {
  local p cc=${CLAUDE_CONFIG_DIR:-$HOME/.claude}
  for p in $(LC_ALL=C ps -A -o pid= -o ppid= 2>/dev/null | awk -v p="$PPID" '{ pp[$1] = $2 }
    END { while (p + 0 > 1 && !(p in seen)) { seen[p]; print p; p = pp[p] } }'); do
    [ ! -f "$cc/sessions/$p.json" ] || { printf '%s' "$p"; return 0; }
  done
  return 1
}
# board_dir_: the folder of the Board installed on this machine (`dashboard.sh --install`: the Mac's launchd plist, else
# the systemd user unit), where its server keeps open.json beside time.json. One Board serves every project here, so
# this is never the calling project's state folder. Named from the job's script and the overrides the job keeps, never
# this session's: the job's CONVEYOR_DASHBOARD_DIR, else the external Board folder (`state-dir --dashboard`, or `dashboard/` in the state folder on an older engine) of the job's CONVEYOR_MAIN, else
# of the git common dir of the job's scripts folder. Prints nothing when it cannot be named. It runs the shared
# hooks/units-feed-dir.sh helper, as hooks/units.tsx and desktop/units-mcp/server.py do, so the three never drift.
# The Foreman's Conveyor watcher reads the Board's idle.json from it too (conveyor/foreman/pollwait.sh).
board_dir_() { board_feed_; return 0; }
# board_service_: the dashboard.sh the Board's job on this machine runs (the same hooks/units-feed-dir.sh helper, its
# service argument: the Mac's launchd plist, else the systemd user unit), one line; nothing and a failure when none is
# named, or when the service names more than one line (a path with a newline, two ExecStart lines): its first line is
# not the script the service runs. `conveyor.sh shots` trusts that plugin's Board page (shotsboards, conveyor/commands/shots.sh).
board_service_() {
  local s
  s=$(board_feed_ service) && [ -n "$s" ] && [[ $s != *$'\n'* ]] || return 4
  printf '%s\n' "$s"
}
# board_feed_ [<argument>]: runs the shared hooks/units-feed-dir.sh helper with the argument, its stderr dropped.
board_feed_() {
  local s=${BASH_SOURCE[0]%/*}/../../../hooks/units-feed-dir.sh
  [ -f "$s" ] || { echo "board-open: missing shared helper $s" >&2; return 1; }
  bash "$s" "$@" 2>/dev/null
}
# board_id_ <pid>: the process as "<pid> <start time>" (ps's lstart), so a pid the OS gives to a new process (after a
# reboot, or once pids wrap) does not name the old one. Read in UTC, as ps gives lstart in the caller's TZ: starts in
# other time zones must give one process the same id. board_live_ <id>: whether that same process still runs.
board_id_() { local s; s=$(LC_ALL=C TZ=UTC0 ps -o lstart= -p "$1" 2>/dev/null) && read -r s <<<"$s"; printf '%s %s' "$1" "$s"; }
board_live_() { [ -n "${1%% *}" ] && [ "$(board_id_ "${1%% *}")" = "$1" ]; }
# board_break_ <lock> <dead id read from it>: removes the lock if it is still the abandoned one. Two starts can read
# the same dead id, and the first may take the lock over before the second acts, so only one start may break a lock
# at a time: the one that holds flock on <lock>.break, a file beside the lock that is never removed (a removed file
# would let a second breaker lock a new one). A start that finds it held leaves the lock to its holder. The holder
# reads the id again, so a lock taken since names another id and is left alone, and keeps flock through the rename
# and the removal. Its mv and rm hold the lock file open too, so a breaker killed while its mv runs still holds off
# the next breaker until that mv ends: a late mv can never move a lock taken after it. The lock is renamed before it
# is removed, so a breaker that dies in the removal leaves no half lock.
board_break_() {
  {
    flock -n 9 || return 0
    [ "$(cat "$1/pid" 2>/dev/null)" = "$2" ] && ! board_live_ "$2" || return 0
    mv "$1" "$1.gone.$BASHPID" && rm -rf "$1.gone.$BASHPID"
  } 9>>"$1.break" 2>/dev/null
}
# board_take_ <lock>: makes the lock and writes its taker's id (board_id_) in it, under the same flock board_break_
# takes, so no breaker reads the lock between the two. A lock with no id is then one whose taker died between them
# (a crash or a reboot while ps ran), and it is broken as a lock with a dead id is. With no flock on the machine,
# board_break_ breaks nothing, and the take runs without it. A flock held by another start fails the take, as a
# lock held does: board_once_ tries again.
board_take_() {
  {
    ! command -v flock >/dev/null || flock -n 9 || return 1
    mkdir "$1" 2>/dev/null || return 1
    board_id_ "$BASHPID" > "$1/pid"
    return 0
  } 9>>"$1.break" 2>/dev/null
}
# board_once_ <main checkout>: whether this call may open the Board. The record is conveyor/state/board-opened in the
# main checkout, one line "<pid> <ISO time>" per open, the 20 newest kept; this is its one reader and writer. A line
# that names the current Claude Code process, while that process runs, means it opened already: no (1). Else the
# line is written, before the opener runs, and the answer is yes. No Claude Code process found (a call from a
# shell): yes, and nothing is written. The read and the replace are under one lock (the folder board-opened.lock,
# holding its taker's id, board_id_), so two Claude Code starts at once cannot each copy the old record and drop the other's
# line. A lock whose taker has gone, or that holds no id (board_take_), is taken over; one still held after 3 s leaves the record alone, and the Board opens.
board_once_() {
  local pid f=$1/conveyor/state/board-opened i held
  pid=$(board_cc_pid_) && [ -n "$pid" ] || return 0
  mkdir -p "${f%/*}" 2>/dev/null || return 0
  for i in {1..60}; do
    board_take_ "$f.lock" && break
    held=$(cat "$f.lock/pid" 2>/dev/null)
    board_live_ "$held" || board_break_ "$f.lock" "$held"
    [ "$i" != 60 ] || return 0
    sleep 0.05 # sleep: another start holds the lock for the few milliseconds of its read and replace
  done
  if awk -v p="$pid" '$1 == p { f = 1 } END { exit !f }' "$f" 2>/dev/null && kill -0 "$pid" 2>/dev/null; then
    rm -rf "$f.lock"
    return 1
  fi
  { tail -n 19 "$f" 2>/dev/null; printf '%s %s\n' "$pid" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"; } > "$f.$$" \
    && mv "$f.$$" "$f" || rm -f "$f.$$"
  rm -rf "$f.lock"
  return 0
}
# board_port [<port>]: prints a validated Board port in 1..65535 (default: CONVEYOR_DASHBOARD_PORT, or 8790 when unset or
# empty). Rejects empty explicit arguments, non-ASCII-digit, leading-zero, newline, or out-of-range values (exit 2).
board_port() {
  local LC_ALL=C p
  if [ $# -gt 0 ]; then p=$1
  else p=${CONVEYOR_DASHBOARD_PORT:-8790}; fi
  if [[ $p == *$'\n'* || ! $p =~ ^[1-9][0-9]{0,4}$ ]] || [ "$p" -gt 65535 ]; then
    echo "conveyor: invalid Board port '$p' (expected 1..65535)" >&2
    return 2
  fi
  printf '%s\n' "$p"
}
# board_url: the address board_open and `conveyor board --open` open, https://localhost:<port>/, the port
# validated by board_port. Pulse links to the Board by the same address (hooks/units.tsx nameBoardUrl).
board_url() {
  local port
  port=$(board_port) || return $?
  printf 'https://localhost:%s/\n' "$port"
}
# board_url_valid <url>: 0 when <url> is exactly https://localhost:<port>/ with a valid port (board_port).
board_url_valid() {
  local LC_ALL=C u=${1-} port
  if [[ $u == *$'\n'* || ! $u =~ ^https://localhost:([1-9][0-9]{0,4})/$ ]]; then
    echo "conveyor: invalid Board URL '$u' (expected https://localhost:<1..65535>/)" >&2
    return 2
  fi
  port=${BASH_REMATCH[1]}
  board_port "$port" >/dev/null
}
# board_auth: the Board's login store, where dashboard_server.py keeps it (beside dashboard-tls/cert.pem).
board_auth() {
  printf '%s\n' "${CONVEYOR_DASHBOARD_AUTH:-$(dirname "${CONVEYOR_RULING_LOG:-$HOME/.claude/rulings/conveyor.jsonl}")/dashboard-auth.json}"
}
# board_opener: the browser opener command(s) for this OS, one per line (open on macOS; wslview, cmd.exe, xdg-open on
# WSL; xdg-open elsewhere). Uses p_darwin and p_wsl from conveyor/lib/portable.sh.
board_opener() {
  if p_darwin; then
    printf 'open\n'
  elif p_wsl; then
    printf 'wslview\ncmd.exe\nxdg-open\n'
  else
    printf 'xdg-open\n'
  fi
}
# board_page <port> [<auth file>]: checks https://127.0.0.1:<port>/login under the Board's own self-signed certificate
# (beside the login store). Only the Board's own login page counts: another service on the port is not the Board.
# -q (it must come first) skips the user's curl configuration, whose `insecure` would drop that check. curl's exit 7 is
# a refused connection: nothing listens, so the Board is down and is started; any other service on the port is left
# alone. Before the first start there is no certificate yet, and curl refuses a --cacert file that does not exist
# (exit 2), so /dev/null is passed in its place: a closed port still gives 7. A TLS or certificate failure (a listener
# that fails the check) is "cert <curl exit>".
board_page() {
  local port auth page rc ca
  port=$(board_port "${1-}") || return $?
  auth=${2:-$(board_auth)}
  ca=$(dirname "$auth")/dashboard-tls/cert.pem
  [ -f "$ca" ] || ca=/dev/null
  page=$(curl -q -s --cacert "$ca" --max-time 2 "https://127.0.0.1:$port/login"); rc=$?
  case $rc in
    0) [[ $page == *'<title>Conveyor Board</title>'* ]] && echo board || echo none ;;
    7) echo down ;;
    35|51|53|54|58|59|60|64|66|77|80|82|83|90|91) echo "cert $rc" ;;
    *) echo none ;;
  esac
}
# Shared post-start readiness wait limit (seconds/tries at 1s interval) for board_open and `conveyor board --open`.
BOARD_WAIT_TRIES=60
# board_cert_msg <url> <curl exit>: certificate-failure message shared by board_open and `conveyor board --open`.
board_cert_msg() {
  printf "conveyor: something answers on %s but fails the check of the Board's certificate (curl exit %s), so it was not opened; fix: run conveyor.sh board in the project's checkout, which replaces a certificate that does not name its curve and restarts the Board\n" "$1" "$2"
}
# board_opener_usable_ <opener>: true when <opener> is on PATH and not a cmd.exe blocked by disabled WSLInterop.
board_opener_usable_() {
  local interop=${P_HOSTROOT-}/proc/sys/fs/binfmt_misc/WSLInterop line=''
  if [ "$1" = cmd.exe ] && [ -e "$interop" ] && [ -r "$interop" ]; then
    IFS= read -r line < "$interop" || :
    [ "$line" != disabled ] || return 1
  fi
  command -v "$1" >/dev/null 2>&1
}
# board_has_opener_: true when at least one opener from board_opener is usable right now.
board_has_opener_() {
  local opener
  while IFS= read -r opener; do
    if [ -n "$opener" ] && board_opener_usable_ "$opener"; then
      return 0
    fi
  done < <(board_opener)
  return 1
}
# board_launch <url>: validates <url> (board_url_valid) and tries each OS opener from board_opener in order. On WSL,
# cmd.exe runs as `cmd.exe /d /c start "" <url>` and is skipped when WSLInterop explicitly says disabled. Always prints
# the URL to open when every opener fails or none is on PATH. Returns 2 on invalid URL, 0 when an opener succeeds, 127
# when no opener is on PATH (or all were skipped), or the last opener's non-zero exit status.
board_launch() {
  local url=${1-} opener rc=127 ran=0
  board_url_valid "$url" || return $?
  while IFS= read -r opener; do
    [ -n "$opener" ] && board_opener_usable_ "$opener" || continue
    ran=1
    rc=0
    if [ "$opener" = cmd.exe ]; then
      cmd.exe /d /c start "" "$url" </dev/null >/dev/null 2>&1 || rc=$?
    else
      "$opener" "$url" </dev/null >/dev/null 2>&1 || rc=$?
    fi
    [ "$rc" -ne 0 ] || return 0
  done < <(board_opener)
  echo "conveyor: could not open the browser automatically; open $url"
  [ "$ran" = 1 ] || return 127
  return "$rc"
}
# board_open <main checkout>: automatic-open wrapper for the SessionStart hook and `foreman.sh claim`. Keeps the
# plugin option boardAutoOpen, the Board's Open at start setting (open.json), and once-per-process session dedupe
# (board_once_); delegates URL/port validation, TLS probing, and browser launch to the shared helpers above.
board_open() {
  [ "${CLAUDE_PLUGIN_OPTION_boardAutoOpen:-true}" != false ] || return 0
  local port auth url verdict msg='' log here main dir
  # The main checkout of the one given (a worktree's is its git common dir's), else the one given.
  main=$(git -C "${1:-.}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
  case $main in */.git) main=${main%/.git} ;; *) main=$(cd "${1:-.}" 2>/dev/null && pwd -P) || main=${1:-.} ;; esac
  dir=$(board_dir_)
  [ -z "$dir" ] || ! jq -e '.openAtStart == false' "$dir/open.json" >/dev/null 2>&1 || return 0
  url=$(board_url) || return $?
  port=${url%/}; port=${port##*:}
  board_once_ "$main" || return 0
  here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
  auth=$(board_auth)
  # The check runs in the background and opens the tab itself once the page answers; the caller waits half a second
  # at most for its verdict (and, when the Board answers, half a second at most for a launch fallback line), so a
  # listener or opener that hangs cannot hold it. A port with nothing listening refuses at once, so that case is named
  # in one line; a slower verdict is not waited for, and nothing opens unless it is the Board. The check keeps none of
  # the caller's streams, so the caller's end is not held by it.
  exec 3< <(
    exec </dev/null 2>/dev/null
    verdict=$(board_page "$port" "$auth"); echo "$verdict"
    [ "$verdict" != board ] || board_launch "$url"
  )
  read -r -t 0.5 -u 3 verdict || verdict=
  [ "$verdict" != board ] || read -r -t 0.5 -u 3 msg || msg=
  exec 3<&-
  case $verdict in
    board) [ -z "$msg" ] || printf '%s\n' "$msg" ;;
    none) echo "conveyor: the Board is not running (nothing serves $url), so it was not opened" ;;
    cert\ *) board_cert_msg "$url" "${verdict#cert }" ;;
    down)
      find -H "${TMPDIR:-/tmp}" -maxdepth 1 -type f -name 'conveyor-board-start.*' -user "$(id -u)" -mtime +0 -delete 2>/dev/null || :
      log=$(mktemp "${TMPDIR:-/tmp}/conveyor-board-start.XXXXXX") || log=/dev/null
      if board_has_opener_; then
        echo "conveyor: the Board is not running (nothing serves $url), so conveyor.sh board starts it; it opens when it answers (the start's output: $log)"
      else
        echo "conveyor: the Board is not running (nothing serves $url), so conveyor.sh board starts it (the start's output: $log)"
        echo "conveyor: could not open the browser automatically; open $url"
      fi
      # The start, then up to a minute for the Board to answer, in the background with none of the caller's streams.
      (
        exec </dev/null >"$log" 2>&1
        cd "${1:-.}" || exit 1
        if [ -n "${CONVEYOR_BOARD_START_CMD:-}" ]; then bash -c "$CONVEYOR_BOARD_START_CMD"
        else "$BASH" "$here/../../conveyor.sh" board; fi || exit 1
        for ((i = 1; i <= BOARD_WAIT_TRIES; i++)); do
          [ "$(board_page "$port" "$auth" 2>/dev/null)" != board ] || { board_launch "$url"; exit 0; }
          sleep 1 # sleep: the started Board's server takes a moment to listen
        done
        echo "conveyor: the Board did not answer on $url within a minute, so it was not opened"
      ) &
      ;;
  esac
  return 0
}

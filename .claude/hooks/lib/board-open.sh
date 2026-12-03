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
# macOS, xdg-open elsewhere) run in the background, holding the caller half a second at most.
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
# this session's: the job's CONVEYOR_DASHBOARD_DIR, else dashboard/ in the state folder of the job's CONVEYOR_MAIN, else
# of the git common dir of the job's scripts folder. Prints nothing when it cannot be named. A copy of FEED_DIR in
# hooks/units.tsx, which reads time.json from the same folder: keep the two in step. The Foreman's Conveyor watcher
# reads the Board's idle.json from it too (conveyor/foreman/pollwait.sh).
board_dir_() (
  local j s h m d k v keys='CONVEYOR_DASHBOARD_DIR CONVEYOR_MAIN XDG_CONFIG_HOME XDG_DATA_HOME'
  unset CONVEYOR_DASHBOARD_DIR CONVEYOR_MAIN XDG_CONFIG_HOME XDG_DATA_HOME
  if [ "$(uname -s)" = Darwin ]; then
    j=$HOME/Library/LaunchAgents/com.conveyor.dashboard.plist
    s=$(plutil -extract ProgramArguments.1 raw -o - "$j" 2>/dev/null) || exit 0
    for k in $keys; do v=$(plutil -extract "EnvironmentVariables.$k" raw -o - "$j" 2>/dev/null) && export "$k=$v"; done
  else
    j=$HOME/.config/systemd/user/dashboard.service
    s=$(sed -n 's/^ExecStart="[^"]*" "\(.*\)" --loop$/\1/p' "$j" 2>/dev/null)
    for k in $keys; do v=$(sed -n "s/^Environment=\"$k=\(.*\)\"\$/\1/p" "$j" 2>/dev/null) && [ -n "$v" ] && export "$k=$v"; done
  fi
  [ -z "${CONVEYOR_DASHBOARD_DIR:-}" ] || { printf '%s\n' "$CONVEYOR_DASHBOARD_DIR"; exit 0; }
  case $s in /*/scripts/dashboard.sh) h=$(dirname "$s") ;; *) exit 0 ;; esac
  m=${CONVEYOR_MAIN:-}
  if [ -z "$m" ]; then
    m=$(git -C "$h" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
    case $m in */.git) m=$(dirname "$m") ;; *) exit 0 ;; esac
  fi
  d=$(CONVEYOR_MAIN=$m bash "$(dirname "$(dirname "$h")")/conveyor/conveyor.sh" state-dir 2>/dev/null) && [ -n "$d" ] || exit 0
  printf '%s/dashboard\n' "$d"
)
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
# board_url: the address board_open opens, https://localhost:<port>/, the port read as dashboard.sh reads it. /units
# links to the Board by the same address (hooks/units.tsx nameBoardUrl).
board_url() { printf 'https://localhost:%s/\n' "${CONVEYOR_DASHBOARD_PORT:-8790}"; }
board_open() {
  [ "${CLAUDE_PLUGIN_OPTION_boardAutoOpen:-true}" != false ] || return 0
  local port auth opener=xdg-open url verdict log here main dir
  url=$(board_url); port=${url%/}; port=${port##*:}
  here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
  # The main checkout of the one given (a worktree's is its git common dir's), else the one given.
  main=$(git -C "${1:-.}" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)
  case $main in */.git) main=${main%/.git} ;; *) main=$(cd "${1:-.}" 2>/dev/null && pwd -P) || main=${1:-.} ;; esac
  dir=$(board_dir_)
  [ -z "$dir" ] || ! jq -e '.openAtStart == false' "$dir/open.json" >/dev/null 2>&1 || return 0
  board_once_ "$main" || return 0
  auth=${CONVEYOR_DASHBOARD_AUTH:-$(dirname "${CONVEYOR_RULING_LOG:-$HOME/.claude/rulings/conveyor.jsonl}")/dashboard-auth.json}
  [ "$(uname -s)" != Darwin ] || opener=open
  # Only the Board's own login page counts: another service on the port is not the Board. The connection must present
  # the Board's own self-signed certificate, found where dashboard_server.py keeps it (beside the login store), so
  # another HTTPS service cannot pass by serving the same page. -q (it must come first) skips the user's curl
  # configuration, whose `insecure` would drop that check. curl's exit 7 is a refused connection: nothing listens, so
  # the Board is down and is started; any other service on the port is left alone. Before the first start there is no
  # certificate yet, and curl refuses a --cacert file that does not exist (exit 2), so /dev/null is passed in its place:
  # a closed port still gives 7. A TLS or certificate failure (a listener that fails the check) is "cert <curl exit>".
  board_page_() {
    local page rc ca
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
  # The check runs in the background and opens the tab itself once the page answers; the caller waits half a second
  # at most for its verdict, so a listener that answers slowly or never (a full accept queue) cannot hold it. A port
  # with nothing listening refuses at once, so that case is named in one line; a slower verdict is not waited for,
  # and nothing opens unless it is the Board. The check keeps none of the caller's streams, so the caller's end is not
  # held by it.
  exec 3< <(
    exec </dev/null 2>/dev/null
    verdict=$(board_page_); echo "$verdict"
    [ "$verdict" != board ] || ( "$opener" "$url" >/dev/null & )
  )
  read -r -t 0.5 -u 3 verdict || verdict=
  exec 3<&-
  case $verdict in
    none) echo "conveyor: the Board is not running (nothing serves $url), so it was not opened" ;;
    cert\ *) echo "conveyor: something answers on $url but fails the check of the Board's certificate (curl exit ${verdict#cert }), so it was not opened; fix: run conveyor.sh board in the project's checkout, which replaces a certificate that does not name its curve and restarts the Board" ;;
    down)
      log=$(mktemp "${TMPDIR:-/tmp}/conveyor-board-start.XXXXXX") || log=/dev/null
      echo "conveyor: the Board is not running (nothing serves $url), so conveyor.sh board starts it; it opens when it answers (the start's output: $log)"
      # The start, then up to a minute for the Board to answer, in the background with none of the caller's streams.
      (
        exec </dev/null >"$log" 2>&1
        cd "${1:-.}" || exit 1
        if [ -n "${CONVEYOR_BOARD_START_CMD:-}" ]; then bash -c "$CONVEYOR_BOARD_START_CMD"
        else "$BASH" "$here/../../../conveyor/conveyor.sh" board; fi || exit 1
        for _ in {1..60}; do
          [ "$(board_page_ 2>/dev/null)" != board ] || { "$opener" "$url" >/dev/null 2>&1; exit 0; }
          sleep 1 # sleep: the started Board's server takes a moment to listen
        done
        echo "conveyor: the Board did not answer on $url within a minute, so it was not opened"
      ) &
      ;;
  esac
  return 0
}

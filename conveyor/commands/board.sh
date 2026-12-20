# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh board [--password-file <file>] [--open]`: the Board installed as this user's service, for the project
# whose checkout it runs in (board(), lib/install.sh). With --open, validates the Board port (1..65535), starts the
# Board if nothing listens (or if --password-file was given), waits for verified TLS readiness via the shared helpers
# in guards/lib/board-open.sh (bypassing automatic-open preferences and session dedupe), opens it in the browser, and
# prints the URL if opening fails. Sourced by conveyor.sh.
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/pick.sh" || exit 1
. "$HERE/lib/run.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/install.sh" || exit 1
. "$HERE/guards/lib/board-open.sh" || exit 1

board_usage() {
  echo "usage: conveyor.sh board [--password-file <file>] [--open]" >&2
}

board_open_now() { # <has_pw: 0|1> [password file]
  local has_pw=$1 pw=${2-} url port auth verdict='' i
  url=$(board_url) || return $?
  port=${url%/}; port=${port##*:}
  auth=$(board_auth)
  if [ "$has_pw" = 1 ]; then
    board "$pw" || return $?
  else
    verdict=$(board_page "$port" "$auth") || return $?
    case $verdict in
      board) ;;
      cert\ *)
        board_cert_msg "$url" "${verdict#cert }" >&2
        return 1 ;;
      none)
        echo "conveyor: something answers on $url that is not the Board, so it was not opened" >&2
        return 1 ;;
      down)
        if [ -n "${CONVEYOR_BOARD_START_CMD:-}" ]; then
          bash -c "$CONVEYOR_BOARD_START_CMD" || return $?
        else
          board || return $?
        fi ;;
    esac
  fi
  if [ "$verdict" != board ]; then
    for ((i = 1; i <= BOARD_WAIT_TRIES; i++)); do
      verdict=$(board_page "$port" "$auth") || return $?
      [ "$verdict" != board ] || break
      [ "$i" -eq "$BOARD_WAIT_TRIES" ] || sleep 1 # sleep: the started Board's server takes a moment to listen
    done
    case $verdict in
      board) ;;
      cert\ *)
        board_cert_msg "$url" "${verdict#cert }" >&2
        return 1 ;;
      *)
        echo "conveyor: the Board did not answer with verified TLS on $url within a minute, so it was not opened" >&2
        return 1 ;;
    esac
  fi
  if ! board_launch "$url"; then
    echo "conveyor: could not open the browser automatically; open $url"
  fi
  return 0
}

board_pw='' board_has_pw=0 board_want_open=0
shift
while [ $# -gt 0 ]; do
  case $1 in
    --open)
      [ "$board_want_open" = 0 ] || { board_usage; exit 2; }
      board_want_open=1
      shift ;;
    --password-file)
      [ "$board_has_pw" = 0 ] && [ $# -ge 2 ] && [ -n "$2" ] || { board_usage; exit 2; }
      board_has_pw=1
      board_pw=$2
      shift 2 ;;
    *)
      board_usage; exit 2 ;;
  esac
done
if [ "$board_want_open" = 1 ]; then
  board_open_now "$board_has_pw" "$board_pw"
elif [ "$board_has_pw" = 1 ]; then
  board "$board_pw"
else
  board
fi

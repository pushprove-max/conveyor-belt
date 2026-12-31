#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The machine and loop load the Bash builtins. Only matching cards share the loop server.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serve.sh" # serveeng(), nojobs()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/shaccel.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/splitusd.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# loop: only run owns the child and decides whether a failed turn reaches a pick.
t_recordrestart() {
  setup '[]'
  serveeng "$SRC" 'nojobs
    unset CONVEYOR_STDB_DIRECT
    # A card must not see the socket inherited from the loop before exec.
    export CONVEYOR_STDB_SOCK=$STUB/old/sock
    checksession() {
      ! printenv CONVEYOR_STDB_SOCK && [[ " ${tmpbinds[*]} " != *" $recorddir/sock "* ]]
    }
    cardload() {
      [ "$1" = other ] && [ -z "${CONVEYOR_STDB_SOCK:-}${recorddir:-}" ]
    }
    startpicked() {
      if [ "$1" = other ]; then
        [ -z "${CONVEYOR_STDB_SOCK:-}${recorddir:-}" ] || exit 8
        return
      fi
      [ "$CONVEYOR_STDB_SOCK" = "$(<"$STUB/server")/sock" ] && [ -z "${recorddir:-}" ] || exit 7
      # Project checks and test selectors must not inherit the loop socket.
      ! printenv CONVEYOR_STDB_SOCK || exit 16
      if [ "$1" = gone ]; then
        stdb ask card c7 | jq -es "map(.issue) == [7]" || exit 11
        return
      fi
      # Stop the server after the append but before the writer returns. A live builtin must do the write.
      written() {
        if [[ $* == *" append cards"* ]]; then
          p_alive "$recordpid" "$recordborn" && kill -KILL "$recordpid" || exit 5
          echo written >> "$STUB/writes"
        fi
      }
      if [ "$(type -t stdb_rpc)" = builtin ]; then
        stdb_rpc() { builtin stdb_rpc "$@" && written "$@"; }
      else
        shaccel_host && exit 12
        python3() { command python3 "$@" && written "$@"; }
      fi
      record c7 7 picked ok
    }
    pushstart() {
      [ "$(printenv CONVEYOR_STDB_SOCK)" = "$recorddir/sock" ] && [ -S "$CONVEYOR_STDB_SOCK" ] || exit 3
      echo "$recorddir" > "$STUB/server"
      # Even a session launched with a live socket must get neither its path nor its mount.
      apitries "$STUB/work" build "$STUB/out" checksession || exit 4
      wakeloop() { :; }
      ( CARDNEW=other cardrun other 7 )
      [ "$(<"$CARDS/other.exit")" = 0 ] || exit 14
      ( CARDNEW= cardrun c7 7 )
      [ "$(<"$CARDS/c7.exit")" = 0 ] && [ "$(<"$STUB/writes")" = written ] || exit 9
      wait "$recordpid" 2>/dev/null
      ( CARDNEW= cardrun gone 7 )
      [ "$(<"$CARDS/gone.exit")" = 0 ] || exit 15
    }
    turnended() { jq -es "map(.issue) == [7]" <<< "$TURNOPEN" || exit 6; exit 0; }
    run 1' > "$STUB/run.out" 2>&1 && grep -q "restarting the record server" "$STUB/run.out" \
    || fail "the loop lost the open card after its server died: $(tail "$STUB/run.out")"
  [ ! -e "$(<"$STUB/server")" ] || fail "the loop left its restarted server socket behind"
}

# loop: only run decides whether to pick after the record server fails to start.
t_recordnostart() {
  setup '[{"number":7,"title":"build"}]'
  serveeng "$SRC" 'nojobs
    unset CONVEYOR_SH_ACCEL_SO BASH_ENV CONVEYOR_SH_ACCEL_LOADER CONVEYOR_SH_ACCEL_CACHED_BY_LOADER CONVEYOR_SH_ACCEL_NO_COMPILE
    # A failed start must not pick through an inherited socket or direct reads.
    export CONVEYOR_STDB_SOCK=$STUB/old/sock
    export CONVEYOR_SH_ACCEL_CACHED_ONLY=1 XDG_CACHE_HOME=$STUB/empty
    if [ "$(type -t jq)" = builtin ]; then enable -d jq; fi
    recordlaunch() { return 1; }
    turnpickstep() { touch "$STUB/picked"; exit 0; }
    run 1' > "$STUB/run.out" 2>&1 && fail "run continued without the record server"
  [ ! -e "$STUB/picked" ] && grep -q "record server" "$ST/record.error" && grep -q "failed to start" "$STUB/run.out" \
    || fail "record server failure did not stop picks and reach Health: $(tail "$STUB/run.out")"
}

# Fallback waited for a busy push or left its worker asking the dead socket.
t_recordpushfallback() {
  setup '[]'
  serveeng "$SRC" '
    recorddir=$STUB recordtried="" recordpid="" CONVEYOR_STDB_SOCK=$STUB/dead
    recordstart() { return 1; }
    pushread() { :; }; pushsave() { :; }; check() { :; }; packturn() { :; }; restartdue() { :; }
    pushturn() {
      if [ ! -e "$STUB/started" ]; then
        : > "$STUB/started"
        : > "$PUSHSTATE.busy"
        ( ev_signal pushing && ev_wait resume 10 && echo pushed > "$STUB/pushed" ) & pusher=$!
        return 0
      fi
      recordask owed > "$STUB/owed" || return $?
      echo direct > "$STUB/read"
    }
    ev_open pushing && ev_open resume && pushstart && ev_wait pushing 10 && pushbusy &&
      ! ( recordretry ) && grep -q "could not restart" "$ST/record.error" &&
      ev_signal resume && pushjoin finish &&
      [ -s "$STUB/pushed" ] && [ -s "$STUB/read" ] && [ ! -e "$recorddir/failed" ]
  ' > "$STUB/run.out" 2>&1 || fail "record fallback blocked on a push or lost direct reads: $(tail "$STUB/run.out")"
}

# Startup must replace stale builds only when the owner allows compilation.
t_machineaccel() {
  shaccel_host || return 0
  setup '[]'
  serveeng "$SRC" '
    . "$SRC/lib/machine.sh"
    unset CONVEYOR_SH_ACCEL_SO BASH_ENV CONVEYOR_SH_ACCEL_LOADER CONVEYOR_SH_ACCEL_CACHED_BY_LOADER CONVEYOR_SH_ACCEL_NO_COMPILE
    unset CONVEYOR_SH_ACCEL_CACHED_ONLY
    export XDG_CACHE_HOME=$STUB/cache
    if [ "$(type -t jq)" = builtin ]; then enable -d jq; fi
    subreaper() { return 0; }
    MACH=$STUB/machine
    machinegone() {
      [[ $CONVEYOR_SH_ACCEL_SO == "$STUB/cache/conveyor/"builtins-*.so ]] && [ -f "$CONVEYOR_SH_ACCEL_SO" ] || exit 2
      [ "$(type -t jq)" = builtin ] && [ "$(type -t stdb_rpc)" = builtin ] && jq -en "true" || exit 3
      exit 0
    }
    ( machineloop ) || exit 4
    export CONVEYOR_SH_ACCEL_CACHED_ONLY=1
    ( machineloop ) || exit 5
    . "$HERE/tools/sh-accel/load.sh" --cached-only
    # An inherited path with the right Bash version but the wrong hash must not win on restart.
    old=$CONVEYOR_SH_ACCEL_SO
    export CONVEYOR_SH_ACCEL_SO=${old%-*}-old.so
    ln "$old" "$CONVEYOR_SH_ACCEL_SO" && unlink "$old" || exit 6
    . "$BASH_ENV"
    ( runaccel && [ "${CONVEYOR_SH_ACCEL_CACHED_ONLY:-}" = 1 ] && [ ! -e "$old" ] &&
      [ -z "${CONVEYOR_SH_ACCEL_SO:-}" ] && ! type -t stdb_rpc ) || exit 8
    unset CONVEYOR_SH_ACCEL_CACHED_ONLY
    machinegone() {
      [ "$CONVEYOR_SH_ACCEL_SO" = "$old" ] && [ -f "$old" ] && [ "$(type -t stdb_rpc)" = builtin ] || exit 7
      exit 0
    }
    machineloop' || fail "machine did not build and reload jq and stdb_rpc"
}

# An engine test must exercise the worktree's Python even when its card uses the loop server,
# and must not inherit per-terminal CB_BROWSER_* variables from the caller.
t_cardtestsocket() {
  setup '[]'
  fx_wt : probe.sh '! printenv CONVEYOR_STDB_SOCK && ! printenv CB_BROWSER_URL && ! printenv CB_BROWSER_STATE_DIR && ! printenv CB_BROWSER_PROFILES_DIR && ! printenv CB_BROWSER_BIN'
  fx_in 'export CONVEYOR_STDB_SOCK=$STUB/loop CB_BROWSER_URL=http://127.0.0.1:20999 CB_BROWSER_STATE_DIR=/tmp/cb-s CB_BROWSER_PROFILES_DIR=/tmp/cb-p CB_BROWSER_BIN=/bin/true
    testonce "$FXWT" "bash probe.sh" && [ "$CONVEYOR_STDB_SOCK" = "$STUB/loop" ] && [ "$CB_BROWSER_URL" = "http://127.0.0.1:20999" ]'
  [ "$RC" = 0 ] || fail "testonce leaked loop socket or CB_BROWSER_* vars, or removed them from caller: $(cat "$T/$CASE/run.out" "$FXWT.test")"
}

# Post-landing and project checks must run the worktree's Python, not the loop's record server.
# Bug it catches: checks(), treecheck() or postworker() left CONVEYOR_STDB_SOCK exported to subprocesses,
# or removed it from the worker's or caller's shell.
t_checksocket() {
  setup '[]'
  fx_wt : probe.sh '! printenv CONVEYOR_STDB_SOCK'
  printf '#!/usr/bin/env bash\n! printenv CONVEYOR_STDB_SOCK\n' > "$STUB/probe.sh"
  tune --arg c "$STUB/probe.sh" '.test.checkCommand = "bash probe.sh" | .checks = [$c]'
  fx_in 'declare -F postworker > /dev/null || . "$HERE/lib/postcheck.sh"
    export CONVEYOR_STDB_SOCK=$STUB/loop
    treecheck "$FXWT" && [ "${CONVEYOR_STDB_SOCK:-}" = "$STUB/loop" ] &&
    checks "$FXWT" && [ "${CONVEYOR_STDB_SOCK:-}" = "$STUB/loop" ] &&
    post=$STUB/post && : > "$post.running" &&
    locked() { return 0; } &&
    postrun() {
      ! printenv CONVEYOR_STDB_SOCK >/dev/null || { echo "postrun: leaked" >&2; return 2; }
      [ "${CONVEYOR_STDB_SOCK:-}" = "$STUB/loop" ] || { echo "postrun: unset" >&2; return 2; }
      : > "$STUB/post.ok"
    } &&
    ( postworker base good tip && [ "${CONVEYOR_STDB_SOCK:-}" = "$STUB/loop" ] ) &&
    [ -f "$STUB/post.ok" ]'
  [ "$RC" = 0 ] || fail "checks, treecheck or postworker leaked CONVEYOR_STDB_SOCK or removed it from the shell: $(cat "$T/$CASE/run.out")"
}

# A card's price must keep its own pack's rate while the loop prices the day in the same daemon. Bug caught: dayspent put
# its rate in the price tables with no lock, between a stepswork call's prices and its sum.
t_recorddaylock() {
  zyg_ok && type -t stdb_rpc > /dev/null || return 0 # no daemon client on this host
  local d=$T/$CASE
  setup '[]'; USDMODEL=m usdline c5 5 build 2 # 100000 output tokens
  usdoverlap 'RATE=30; TZ=UTC CONVEYOR_NOW=1793534400 dayspent > "$T/$CASE/30"' # noon of the day of usdline's step
  [ "$(cat "$d/run.out")" = held ] && [ "$(jq -r '"\(.usd + 0) at \(.basis.m.output)"' "$d/10")" = '1 at 10' ] && [ "$(jq '.usd + 0' "$d/30")" = 3 ] \
    || fail "a card's price at 10 dollars and the day's at 30 did not each keep their rate: $(cat "$d/run.out" "$d/10" "$d/30" "$d/hold.err")"
}

# An issue at its dollar limit must stay stopped when the loop restarts the record server. Bug caught: recordretry()
# killed the daemon after it took the issue's pricing call, the spend read as unknown, and the session started.
t_recordretryusd() {
  zyg_ok && type -t stdb_rpc > /dev/null || return 0 # no daemon client on this host
  local d=$T/$CASE
  setup '[]'; loop control rules issueusd=63 cardusd=off > /dev/null && usdissue || fail "the issue could not be made"
  pricehold "$d" 1 # usdstop prices the card, then its issue: the second call is held
  fx_in 'declare -F recordretry > /dev/null || . "$HERE/lib/runjobs.sh"
    export CONVEYOR_STDB_SOCK=$HOLDSOCK; unset CONVEYOR_STDB_DIRECT
    ( USDISSUE=5 usdstop /x/c5; echo "rc=$?" ) > "$T/$CASE/stop" 2>&1 & stop=$!
    read -r -t 60 x <> "$T/$CASE/ev"; echo "$x"
    recordstart() { :; }
    recorddir=$T/$CASE recordtried="" recordpid=$HOLDPID recordborn=$(p_started "$HOLDPID"); recordretry; wait "$stop"'
  priceholdend
  grep -qx held "$d/run.out" && grep -q 'did not price the steps' "$d/stop" && grep -q 'limit of issue #5: its cards spent $63 of $63' "$d/stop" && grep -qx 'rc=1' "$d/stop" \
    || fail "a restart of the record server let an issue at its limit start a session: $(cat "$d/run.out" "$d/stop" "$d/hold.err")"
}

# A restart must finish an accepted append exactly once, even when TERM arrives before its reply.
t_recorddrain() {
  shaccel_host || return 0
  setup '[]'
  serveeng "$SRC" '
    unset CONVEYOR_STDB_DIRECT
    runaccel
    recorddir=$(mktemp -d /tmp/conveyor-records.XXXXXXXX) || exit 1
    export CONVEYOR_STDB_SOCK=$recorddir/sock
    mkfifo "$STUB/accepted" || exit 2
    recordlaunch() {
      PYTHONPATH="$HERE" exec python3 -S -c "
import sys, threading
from pylib import daemon
request = daemon.request
def pause(c):
    with open(sys.argv[3], \"w\") as f:
        print(\"accepted\", file=f)
    threading.main_thread().join()
    request(c)
daemon.request = pause
# Keep the short loop timeout without sending USR1 when the handshake FIFO changes.
daemon.serve(sys.argv[1], int(sys.argv[2]), [daemon.__file__])
" "$CONVEYOR_STDB_SOCK" "$1" "$STUB/accepted"
    }
    trap recordend EXIT
    recordstart || exit 3
    row=$(line c7 7 picked ok) || exit 5
    ( unset recorddir; stdb append cards <<< "$row" ) &
    writer=$!
    read -rt 10 ready <> "$STUB/accepted" && [ "$ready" = accepted ] || exit 4
    recordend
    wait "$writer" || exit 6
    stdb ask card c7 | jq -es "map(.issue) == [7]"' \
    || fail "the loop stopped during a card append and lost the reply or repeated the write (exit $?)"
}

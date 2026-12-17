#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the blind reviewer seats of a plan review (prvblind() of lib/planreview.sh): no seat reads another's
# output while they run, and each seat's output and exit is read however early it ends.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Follow-up of 3237 (F1). Bug it catches: prvblind() held each seat's output file open in the review's shell while the
# seats ran, so a seat read another's output through /proc/<review>/fd/<n> (Linux). Seat 1 writes its output, then
# runs on until seat 2 has read each file the review's shell holds open (FIFO barriers a and b). With no /proc (macOS)
# there is no such read to make.
t_planblindrunning() {
  local d lim
  [ -d /proc/self/fd ] || return 0
  setup '[]'
  d=$T/$CASE lim=$(loadlimit 30); mkfifo "$d/a" "$d/b"
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 9
    me=$BASHPID prvstopped="" prvlive=()
    peek() { local f v; v=$(for f in /proc/"$me"/fd/*; do [ ! -f "$f" ] || cat "$f"; done 2> /dev/null); [[ $v == *out-of-seat-1* ]]; }
    prvseat() { if [ "$2" = 1 ]; then echo out-of-seat-1; echo > "'"$d"'/a"; timeout '"$lim"' head -n 1 "'"$d"'/b" > /dev/null; return 0; fi
      timeout '"$lim"' head -n 1 "'"$d"'/a" > /dev/null; if peek; then echo seen; else echo blind; fi; echo > "'"$d"'/b"; }
    prvblind s wt "{\"seat\":1,\"cli\":\"c\",\"model\":\"m\",\"effort\":\"e\"}" "{\"seat\":2,\"cli\":\"c\",\"model\":\"m\",\"effort\":\"e\"}"
    echo "rc=$? one=${prvo[1]} two=${prvo[2]}"'
  [ "$(tail -n 1 "$d/run.out")" = "rc=0 one=out-of-seat-1 two=blind" ] \
    || fail "seat 2 read seat 1's output through the review's descriptors while both ran: $(cat "$d/run.out")"
}
# Follow-up of 3237 (E2). Bug it catches: prvblind() waited for its seats with `wait -n`, which before bash 5.3 can miss
# a seat that ended before the wait began; the next wait gave 127 and the review failed before it priced its seats.
# Seat 1 ends and is reaped before seat 2 starts: the review's read of seat 2's settings (jqget()) is held until then.
# wait_until: the reap of seat 1 has no event to wait on.
t_planblindearly() {
  local d lim
  setup '[]'
  d=$T/$CASE lim=$(loadlimit 30)
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 9
    prvstopped="" prvlive=(); eval "first_$(declare -f jqget)"
    jqget() { [ "$1" = "${1/\"seat\":2/}" ] || WAIT_CEILING='"$lim"' wait_until "[ -s '"$d"'/p ] && ! kill -0 \$(cat '"$d"'/p)" > /dev/null 2>&1; first_jqget "$@"; }
    prvseat() { [ "$2" != 1 ] || echo "$BASHPID" > "'"$d"'/p"; echo "out-$2"; return "$2"; }
    prvblind s wt "{\"seat\":1,\"cli\":\"c\",\"model\":\"m\",\"effort\":\"e\"}" "{\"seat\":2,\"cli\":\"c\",\"model\":\"m\",\"effort\":\"e\"}"
    echo "rc=$? one=${prvo[1]}/${prvrc[1]} two=${prvo[2]}/${prvrc[2]}"'
  [ "$(tail -n 1 "$d/run.out")" = "rc=0 one=out-1/1 two=out-2/2" ] \
    || fail "a seat that ended before the review's wait began was lost: $(cat "$d/run.out")"
}
# Follow-up of 3237 (F1). Bug it catches: prvblind() kept each seat's output open in the review's shell until every
# seat had ended, so a seat that still ran read an ended seat's output through /proc/<review>/fd/<n> (Linux). Seat 1
# ends at once; seat 2 runs until the review's shell holds no descriptor that gives seat 1's output (blind), or for
# the bound (seen). wait_until: the review's close of seat 1's descriptors has no event to wait on. With no /proc
# (macOS) there is no such read to make.
t_planreviewblindfds() {
  local lim
  [ -d /proc/self/fd ] || return 0
  setup '[]'
  lim=$(loadlimit 30)
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 9
    me=$BASHPID prvstopped="" prvlive=()
    peek() { local f v; v=$(for f in /proc/"$me"/fd/*; do [[ $(readlink "$f") != *conveyor-seat.* ]] || cat "$f"; done 2> /dev/null); [[ $v == *out-of-seat-1* ]]; }
    prvseat() { [ "$2" = 2 ] || { echo out-of-seat-1; return 0; }; if WAIT_CEILING='"$lim"' wait_until "! peek" > /dev/null 2>&1; then echo blind; else echo seen; fi; }
    prvblind s wt "{\"seat\":1,\"cli\":\"c\",\"model\":\"m\",\"effort\":\"e\"}" "{\"seat\":2,\"cli\":\"c\",\"model\":\"m\",\"effort\":\"e\"}"
    echo "rc=$? one=${prvo[1]} two=${prvo[2]}"'
  [ "$(tail -n 1 "$T/$CASE/run.out")" = "rc=0 one=out-of-seat-1 two=blind" ] \
    || fail "seat 2 could read seat 1's output through the review's descriptors after seat 1 ended: $(cat "$T/$CASE/run.out")"
}

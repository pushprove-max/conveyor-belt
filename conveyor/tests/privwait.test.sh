#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 90
# Engine case: how long privmode() (lib/privmode.sh) waits for another caller's ask of the repository's visibility.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/privvis.sh" # privheld()

# Bug it catches: privmode() waited for its lock with no limit, so callers stood in a line behind a gh ask that hangs
# until its timeout, and the third of three waited out two of them before its own (the Board's request ran out first).
# A holds the lock in a gh ask that waits on the case (go); B, with PRIVVIS_WAIT of 1, must give up the wait, ask
# GitHub itself and end while A still waits: B's ask is the one the stub has by then (A's is held before the stub). With
# no limit, B is still in the lock when its 20 s run out.
t_privwait() {
  local D=$T/$CASE/w ev='' bev='' ain go bdone pa pb asked
  setup '[]'
  # The first visibility ask (A's) tells the case and waits for go.
  privheld "$D" "$D/bin"; mkfifo "$D/b-done" || fail "the case's fifo was not made"
  # Opened read-write, so no open of a FIFO here waits for its other end.
  exec {ain}<>"$D/a-in" {go}<>"$D/go" {bdone}<>"$D/b-done"
  ( PATH=$D/bin:$PATH la_eng privmode > "$D/a.out" 2>&1 ) & pa=$!
  read -r -t 60 -u "$ain" ev
  ( PATH=$D/bin:$PATH la_eng eval 'PRIVVIS_WAIT=1; privmode' > "$D/b.out" 2>&1; echo 'done' > "$D/b-done" ) & pb=$!
  read -r -t 20 -u "$bdone" bev
  asked=$(wc -l < "$STUB/visibility-asked" 2>&1)
  echo go >&"$go"; wait "$pa" "$pb"
  exec {ain}>&- {go}>&- {bdone}>&-
  [ "$ev $bev" = "a done" ] && [ "$(cat "$D/b.out")" = public ] && [ "$asked" = 1 ] \
    || fail "B behind A's held ask: A's ask '$ev', B's end '$bev' (done while A waits is right), B gave '$(cat "$D/b.out")', the stub had $asked ask(s) by then, not B's one"
}

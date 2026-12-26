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

# The jq redirect used a different PID from mv, leaving the old time and a file per ask.
t_privsave() {
  local f D=$T/$CASE
  setup '[]'; f=$ST/privacy-visibility.json
  # Cleanup used to mark a linked state folder clean without visiting it.
  mv "$ST" "$D/state" && ln -s "$D/state" "$ST" || fail "could not link state folder"
  touch "$f.1" "$f.9226" "$f.3.keep" || fail "could not seed visibility leftovers"
  echo PUBLIC > "$STUB/visibility"
  CONVEYOR_NOW=1700000000 la_eng privmode fresh >/dev/null || fail "visibility read failed"
  jq -e '.visibility == "public" and (.at | fromdate) == 1700000000' "$f" >/dev/null || fail "visibility time was not saved"
  [ -f "$f.3.keep" ] && [ "$(find "$D/state" -maxdepth 1 -name 'privacy-visibility.json.*' ! -name '*.lock' ! -name '*.keep' -print)" = "" ] \
    || fail "visibility cleanup missed temporary files or removed a nonnumeric sibling"
  touch "$f.2" && CONVEYOR_NOW=1700000001 la_eng privmode fresh >/dev/null || fail "second visibility read failed"
  [ -f "$f.2" ] && jq -e '(.at | fromdate) == 1700000001' "$f" >/dev/null || fail "second save repeated cleanup or lost the new time"
}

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

# Self-heals entry hcb4a91dec9e8. Bug it catches: PRIVVIS_WAIT was 30 s, equal to the hardcoded 30 s gh repo view
# timeout, so a caller waiting on a hung lock could spend 30 s on the lock plus 30 s on gh repo view plus >30 s on
# gh issue create, exceeding the Board's 90 s GH_LIMIT. With a single 30 s total budget, lock wait + gh timeout <= 30 s.
t_privwaitbudget() {
  local D=$T/$CASE/w out w g
  setup '[]'
  mkdir -p "$D" || fail "the fixture folder"
  # Simulate a lock wait that consumes the full PRIVVIS_WAIT (incrementing SECONDS without sleeping) and record the
  # timeout passed to gh repo view: default PRIVVIS_WAIT must leave room for gh, and waited + gh_timeout <= 30.
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'flock() { [ "$1" = -w ] || return 0; SECONDS=$((SECONDS + $2)); echo "wait=$2" >> "'"$D/log"'"; return 1; }
    timeout() { echo "gh=$1" >> "'"$D/log"'"; shift; "$@"; }
    privmode >/dev/null'
  out=$(paste -sd' ' "$D/log" 2>/dev/null)
  w=$(sed -n 's/.*wait=\([0-9]*\).*/\1/p' <<<"$out")
  g=$(sed -n 's/.*gh=\([0-9]*\).*/\1/p' <<<"$out")
  [ "$RC" = 0 ] && [ -n "$w" ] && [ -n "$g" ] && [ "$w" -lt 30 ] && [ "$((w + g))" -le 30 ] \
    || fail "privmode() lock wait + gh timeout exceeded 30 s total budget (exit $RC): $out"
}

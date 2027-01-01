#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the buildPrompt of a build line that `control stop` writes (stopped(), lib/session.sh): the value the
# build's session started with (session1()'s <worktree>.out.prompt, from the card's CARDCTL), not the control record's
# at the stop.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: a Claude build started under one Build prompt and stopped by `control stop` after the record changed
# got the record's value at the stop on its stopped build line (stopped() has no CARDCTL), so perf's builds by prompt
# counted it under the wrong value. Each build runs through session() with CARDCTL set; while it runs (the claude stub
# held on a FIFO after its init event) the record is set to the other value and stopped() is called as the loop calls
# it on a stop (run.sh), then the stub ends. A third, started lean, is stopped after session() has ended (the Done-when
# check's window, before the build's line), the record by then full: session() removing the mark as it ended gave full.
t_buildpromptkept() {
  setup "[$(issue 7 2026-01-01)]"; seatset model m; fx_wt : b.txt one; issue 7 2026-01-01 > "$T/$CASE/issue7"
  fx_settings
  G=$STUB sandboxstubs
  mkfifo "$T/$CASE/ready" "$T/$CASE/go" || fail "the case's FIFOs"
  printf 'echo %q; echo > %q; read -r _ < %q\n' '{"type":"system","subtype":"init","session_id":"s"}' "$T/$CASE/ready" "$T/$CASE/go" > "$STUB/build"
  fx_in 'p=$(cardprompt c7 "the header" "$(cardrules "$(cat "$T/$CASE/issue7")")" "the brief") || exit 3
    for r in "lean full during" "full lean during" "lean full after"; do set -- $r; record c7 7 start ok "{\"of\":\"build\"}" || exit 4 # the start line began() writes
      CARDCTL=$(ctl | jq -c --arg v "$1" ".buildPrompt = \$v") session "$FXWT" "$p" build builder > /dev/null & s=$!
      read -r _ < "$T/$CASE/ready"; loop control build-prompt "$2" > /dev/null || exit 5
      if [ "$3" = during ]; then stopped c7 7; echo > "$T/$CASE/go"; wait "$s"; else echo > "$T/$CASE/go"; wait "$s"; stopped c7 7; fi
    done'
  [ "$(st 'select(.step == "build") | "\(.result) \(.buildPrompt)"' | paste -sd ' ')" = 'stopped lean stopped full stopped lean' ] \
    || fail "builds started lean, full and lean, stopped after the record changed to the other value (the third after its session ended):their build lines lack the buildPrompt they started with (exit $RC): $(st 'select(.step == "build")') $(cat "$T/$CASE/run.out")"
}

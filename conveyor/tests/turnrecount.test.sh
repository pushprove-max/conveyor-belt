#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: what the loop's turn (lib/run.sh) counts again after its count: a `land-branch` card started before
# the pick commits (pickrun(), lib/pick.sh), and the machine hold's look on a moved pin (turncount(), pinends()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/revive.sh" # gonecard()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/serve.sh" # serveeng(), nojobs()
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Review finding E2 of self-heals entry h8532fbcface7. Bug it catches: the turn's ordinary pick checked the cap only
# against the turn's count, so a `land-branch` card that started during the same-file check (overlap(), outside the
# records' lock) was missed: at cap 2 with one loop card building, the pick started #7 as a third card. The stand-in
# overlap() writes that card's worktree line (an open card of #9 naming a live process) when the check runs.
t_pickcapother() {
  local alive
  setup "[$(issue 7 2026-01-01)]"; loop control cap 2 > /dev/null || fail "cap 2 was refused"
  sleep 600 & alive=$! # sleep: the land-branch command's process, alive
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'cd "$R" || exit 8; cardrun() { echo "started: issue $2"; }; asked() { cat "$STUB/issues.json"; }
    overlap() { gonecard c20260101T000000-t-9 9 '"$alive"' "$(p_started '"$alive"')"; OVL=$1; }
    declare -A shuts=() took=() mine=([999999]="cA 5"); asking="" urgent="" building=1 others=0 cap=2 left=5 pct="" now=running inuse=1 running=1 sampled=$SECONDS old="" nopack="" nocli="" mhold="" bhold="" guard="" serve=1 pusher="" started=0 waits="" ctl=$(ctl) issues="" OVLTURN=open
    turnask > /dev/null 2>&1; [ "$asking" = 1 ] || echo "the turn did not ask"; turnpick'
  kill $alive 2>/dev/null; wait $alive 2>/dev/null
  ! grep -q 'did not ask' "$T/$CASE/run.out" || fail "the case's turn did not reach its pick: $(cat "$T/$CASE/run.out")"
  [ -n "$(st 'select(.issue == 9 and .step == "worktree")')" ] || fail "the same-file check was not run, so no land-branch card started during it: $(cat "$T/$CASE/run.out")"
  [ -z "$(st 'select(.issue == 7)')" ] || fail "cap 2, one loop card and a land-branch card started during the same-file check: the pick started #7 as a third card: $(st 'select(.issue == 7) | .step' | tr '\n' ' ') $(cat "$T/$CASE/run.out")"
}

# Review finding E1 of self-heals entry ha03a28f7f155. Bug it catches: with a moved pin, no card and no push, each turn
# started a new machine hold look once the last had taken tunables.poll seconds, before the exit on the moved pin could
# see the last one end, so a run whose look kept failing never ended. Each look here takes longer than the poll (1 s)
# and leaves one line; the hold stands until the third look, so the bug shows as 3 lines, the fix as 1.
t_runoldprobeonce() {
  setup "[]"; rm -f "$STUB/probed"; tune '.tunables.poll = 1'
  slowprobe() { sleep 1.2; echo look >> "$STUB/probed"; } # sleep: a look longer than the poll, which a new turn may outrun
  # run() itself: the look's start and the exit on a moved pin are two parts of its turns.
  serveeng "$SRC" "nojobs; $(declare -f slowprobe)"'; stale() { return 0; }; relwait() { return 1; }
    machineheld() { [ ! -e "$STUB/probed" ] || [ "$(wc -l < "$STUB/probed")" -lt 3 ] || return 0; echo "the machine hold stands"; }
    machineprobe() { slowprobe; }; run 1' > "$STUB/run.out" 2>&1
  unset -f slowprobe
  [ "$(wc -l < "$STUB/probed" 2>/dev/null)" = 1 ] || fail "run 1 with a moved pin and a failing machine hold look started $(wc -l < "$STUB/probed" 2>/dev/null) looks, not one, before it ended: $(cat "$STUB/run.out")"
}

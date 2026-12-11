#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases: the control record's handHeld, the issues of startSeen the owner held with `control hold` (handheld(),
# pylib/control/core.py), which the Board shows as "Held by you", not "New, not released" (yourhold(),
# pylib/snapshot/snapopen.py). The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and
# runs its cases; run alone, this file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/deps.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/startrule.sh"

# Held since #4: #5, #6 and #7 held by the start rule when first seen (held and startSeen, no handHeld).
handstart() {
  startsetup; ctl start held >/dev/null
  add "$(issue 5 2000-01-01T00:00:00Z P2),$(issue 6 2000-01-01T00:00:00Z P2),$(issue 7 2000-01-01T00:00:00Z P2)"; readopen
  [ "$(jq -c '[.held, .startSeen, .handHeld]' "$C")" = '[[5,6,7],[5,6,7],null]' ] || fail "the start rule's holds: $(cat "$C")"
}
closeissue() { jq -c --argjson n "$1" 'map(select(.number != $n))' "$STUB/issues.json" > "$STUB/i" && mv "$STUB/i" "$STUB/issues.json"; } # <issue>

# Bug: `control hold 6` of #6, held already with no handHeld (as a record from before handHeld keeps an issue released
# and then held), left it out of handHeld, so the Board still showed "New, not released"; the owner could not correct it.
# #5, which the owner did not hold, stays new.
t_handheldagain() {
  handstart
  ctl hold 6 >/dev/null || fail "control hold 6 exited non-zero"
  out=$(loop snapshot --fresh) || fail "snapshot exited non-zero"
  [ "$(jq -c '[.open.held[] | select(.issue == 5 or .issue == 6) | [.issue, (.reasons[] | select(.kind == "you") | .new)]]' <<<"$out")" = '[[5,true],[6,null]]' ] \
    || fail "after control hold 6 of a held #6, #6 is not held by you or #5 is not new: $(jq -c '.open.held' <<<"$out"); record $(cat "$C")"
}
# Bug: a hold dropped by another writer than `control release` stayed in handHeld. #6, held by the owner, then closed
# (#7 open, higher): the shell's adopt() (readopen) drops its hold, and its handHeld entry too. #5 the same, through
# the snapshot's fresh read (adopted(), pylib/snapshot/records.py).
t_handheldclosed() {
  handstart
  ctl hold 6 >/dev/null; [ "$(jq -c .handHeld "$C")" = '[6]' ] || fail "control hold 6 did not put #6 in handHeld: $(cat "$C")"
  # The record read before the list (adopted()'s <seen>), as a turn's pick gives it: only then are closed ones dropped.
  closeissue 6; fx_in 'locked adopt "$(cat "$STUB/issues.json")" "$(cat "$CONTROL")"'
  [ "$RC" = 0 ] && [ "$(jq -c '[.held, .handHeld]' "$C")" = '[[5,7],null]' ] || fail "#6 closed, adopt() (exit $RC) kept it in handHeld: $(cat "$C"); $(cat "$T/$CASE/run.out")"
  ctl hold 5 >/dev/null; closeissue 5
  loop snapshot --fresh >/dev/null || fail "snapshot after #5 closed exited non-zero"
  [ "$(jq -c '[.held, .handHeld]' "$C")" = '[[7],null]' ] || fail "#5 closed, the snapshot kept it in handHeld: $(cat "$C")"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases: the control record's handHeld, the issues the owner held with `control hold` (handheld(),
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

# A hold from Up Next lost its owner when the default queue start left the issue out of startSeen.
t_handheldqueue() {
  startsetup
  ctl hold 4 >/dev/null || fail "control hold 4 exited non-zero"
  jq -e '.held == [4] and .handHeld == [4] and .startSeen == []' "$C" >/dev/null \
    || fail "control hold 4 lost the owner of the queued issue: $(cat "$C")"
}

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
# Bug: migration lost owner holds from before Board rulings named a project.
t_handheldparents() {
  local -x CONVEYOR_RULING_LOG=$T/$CASE/rulings.jsonl
  local out
  handstart
  jq '.handHeld = .held' "$C" > "$C.old" && mv "$C.old" "$C" || fail "cannot seed legacy holds"
  jq 'map(if .number == 5 or .number == 6 then .parts = [{number: 7}] else . end)' "$STUB/issues.json" > "$ST/issues.json"
  printf '%s\n' '{"source":"dashboard","question":"Board control: hold 15 6"}' \
    '{"source":"dashboard","repo":"other","question":"Board control: hold 5"}' > "$CONVEYOR_RULING_LOG"
  out=$(ctl) || fail "reading legacy holds: $out"
  jq -e '.held == [5,6,7] and .handHeld == [6,7] and .planHeld == [5]' <<<"$out" >/dev/null \
    || fail "control misclassified a parent or an ordinary hold: $out"
  # A cache hit must not start another migration for an unchanged record.
  fx_in 'ctlread && { python3() { return 1; }; ctlread; }'
  [ "$RC" = 0 ] || fail "ctlread repeated the migration on a cache hit"
  ctl guard 40 >/dev/null || fail "cannot save migrated holds"
  jq -e '.handHeld == [6,7] and .planHeld == [5]' "$C" >/dev/null || fail "Python writer lost migrated holds: $(cat "$C")"
  closeissue 5
  fx_in 'locked adopt "$(cat "$STUB/issues.json")" "$(cat "$CONTROL")"'
  [ "$RC" = 0 ] && jq -e '.planHeld == [] and .handHeld == [6,7]' "$C" >/dev/null || fail "closed parent kept its plan hold: $(cat "$C")"
  # A fresh owner hold on a parent must survive without a local Board ruling, including over SSH.
  echo '[{"number":6,"parts":[{"number":7}]}]' > "$ST/issues.json"
  : > "$CONVEYOR_RULING_LOG"
  ctl release 6 7 >/dev/null && ctl hold 6 >/dev/null && out=$(ctl) && jq -e '.handHeld == [6] and .planHeld == []' <<<"$out" >/dev/null \
    || fail "owner hold on a parent became a plan hold: $out"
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

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: a batch's test run reuses the tests each card of it passed (batch(), batchkeep()). Its fixture
# (reusesetup) and helpers serve the batch's other reuse cases too, each in a file of its own (batchreuse*.test.sh):
# each is a whole batch run, and together they were over the test step's CPU budget for one file.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/batch.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/batchreuse.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/wait.sh"

# The owner (2026-11-13): card #323, its change unchanged since its tests passed, ran its 219 cases three more times in
# batch runs. Two cards that each passed alone, on changes unchanged since, with no case selected by both (a.txt and
# b.txt, the files they share, select none): their batch lands with no test run, and #7's test line says no case ran
# and the seven passes were kept. #7's x.txt selects two whole files, w.test's three cases and x.test's two: the count
# keeps all five, not four (five shared evenly between the two files, rounded down, lost one).
t_batchreusenone() {
  reusesetup "[$(issue 7 2026-01-01),$(issue 8 2026-01-02)]" 'x.txt w.test' 'x.txt x.test' 'y.txt y.test'
  echo 'w.test w1 w2 w3' >> "$STUB/cases"
  out=$(loop run 2>&1) || fail "run exited non-zero: $out"
  c7=$(cardof 7); c8=$(cardof 8)
  [ "$(runs)" = "8 y1 y2,7 w1 w2 w3 x1 x2," ] && [ "$(wc -l < "$STUB/tests")" = 2 ] || fail "a test run beside the two cards' own: $(runs): $out"
  grep -q "card $c7: its batch of 2 runs no case, each having passed on its cards' changes (7 kept)" <<<"$out" || fail "#7 did not say its batch runs no case, seven kept: $out"
  landedtogether "$c8 $c7" || fail "the two cards did not land as one batch: $(st 'select(.step == "landed")')"
  # Its slotWait, the wait of its own run for a slot, outlives the batch's norun(), which clears its wait. Bug: with
  # no wait on the line, the running hours (rates(), jq/metrics.jq) counted the step's wait for a slot as work.
  [ "$(st 'select(.issue == 7 and .step == "test") | [.result, .selected.cases, .selected.kept, .wait, (.slotWait | type)] | tojson' | tail -n 1)" = '["pass",0,7,null,"number"]' ] \
    || fail "#7's last test line does not say no case ran, seven passes were kept and the step's wait for a slot: $(st 'select(.issue == 7 and .step == "test")')"
  loop check || fail "the record check refuses the test line of a batch that ran no case"
  [ "$(sed -n '1p;$p' "$R/a.txt" | tr '\n' ' ')" = "seven eight " ] && [ "$(cat "$R/x.txt" "$R/y.txt" | tr '\n' ' ')" = "x y " ] \
    && [ -z "$(ls "$T/$CASE/cards")" ] || fail "main does not hold both changes, or a worktree or mark is left: $(ls "$T/$CASE/cards")"
}

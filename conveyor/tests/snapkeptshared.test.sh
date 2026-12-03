#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the kept copy of the card records and the row summary beside it (cards.jsonl.copy, its .at and
# cards.jsonl.rows) that one build of the snapshot writes and the other reads on from: the bash build (snapcopy() and
# snaprows(), lib/snapshot.sh) and pylib.snapshot's (records.keepcopy(), rowsio.keptrows()). Its own file, as
# snapkept.test.sh is at the size limit of a case file.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The fixture (snapkept_setup, snapkept_line) is in helpers/snapkept.sh; snapfresh, a build by SNAPBUILD's build, in
# helpers/snapboth.sh.
. "$(dirname "${BASH_SOURCE[0]}")/helpers/snapkept.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/snapboth.sh"

# The bash build keeps the copy and the summary (snapkept_setup); after one new line the Python build must read on past
# them, and after one more the bash build past the Python build's. Each build that cannot says so on stderr ("made
# anew from the whole card records"). Bug it catches: a summary key or a copy's lineage that one build writes and the
# other does not read as its own (a key worked out in Python alone) made each switch between the builds rebuild every
# row from the whole records, minutes of work on a long history, with no failure to show it.
t_snapkeptshared() {
  local out
  SNAPBUILD='sh' snapkept_setup
  snapkept_line c9 3 picked ok 06 '{"title": "nine"}' >> "$ST/cards.jsonl"
  out=$(SNAPBUILD=py snapfresh 2> "$T/$CASE/py.err" < /dev/null) || fail "the Python build exited non-zero: $(cat "$T/$CASE/py.err")"
  jq -e '.belt | map(.card) | index("c9")' <<<"$out" > /dev/null || fail "the Python build does not show the new card c9: $(jq -c '[.belt[].card]' <<<"$out")"
  ! grep -q 'whole card records' "$T/$CASE/py.err" || fail "the Python build did not read on past the bash build's kept files: $(cat "$T/$CASE/py.err")"
  # The summary the bash build reads next must be the one the Python build wrote: only it has a row of c9. Without
  # this, a Python build that never puts its summary in place (no os.replace() in rowsio.keptrows()) leaves the bash
  # build's own, which bash reads on from with no rebuild notice, and the last check passes.
  grep -q '^"c9"	' "$ST/cards.jsonl.rows" || fail "the Python build did not keep its row summary: no row of c9 in $(cut -c1-200 "$ST/cards.jsonl.rows")"
  snapkept_line c9 3 build ok 07 >> "$ST/cards.jsonl"
  out=$(SNAPBUILD='sh' snapfresh 2> "$T/$CASE/sh.err" < /dev/null) || fail "the bash build exited non-zero: $(cat "$T/$CASE/sh.err")"
  jq -e '.belt | map(.card) | index("c9")' <<<"$out" > /dev/null || fail "the bash build does not show the card c9: $(jq -c '[.belt[].card]' <<<"$out")"
  ! grep -q 'whole card records' "$T/$CASE/sh.err" || fail "the bash build did not read on past the Python build's kept files: $(cat "$T/$CASE/sh.err")"
}

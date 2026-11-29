#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the count of the test files a card's list leaves out by the cap, when the changed-tests command names
# one of them for the change (listcmd(), lib/cardlist.sh; alsoin(), lib/testlist.sh). Its own file, with the fixture of
# testcache.test.sh (cachelistsetup, cachelistrun), which is near the size limit of a case file.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  exec bash "$(dirname "$0")/../conveyor.test.sh"

# The changed-tests command (sel.sh) selects no file and names <file> in the file CONVEYOR_TEST_ALSO; main holds sel.sh.
alsoleftsel() { # <file>
  printf '%s\n' ': > "$CONVEYOR_TEST_LIST"' '[ -z "${CONVEYOR_TEST_ALSO:-}" ] || echo '"$1"' > "$CONVEYOR_TEST_ALSO"' > "$R/sel.sh"
  tune '.test.changed = "sel.sh" | .test.command = "bash sel.sh"'
}

# Card c7 changes only doc.md, to which the test map gives l0 to l6: the cap keeps l0 to l4, and the command names
# l6.test.sh, which runs. The list says one file was left out, not two. Bug it catches: a file the cap left out that the
# command names (a caller's case file that .conveyor/test-changed.sh callersof gives) ran, and .testlist still counted
# it as left out (CAPLEFT).
t_alsoleftlinked() {
  setup '[]'
  local i ls=()
  for i in 0 1 2 3 4 5 6; do echo x > "$R/l$i.test.sh"; ls+=("l$i.test.sh"); done; echo d > "$R/doc.md"; alsoleftsel l6.test.sh
  cachelistsetup "${ls[@]}" doc.md sel.sh
  echo two >> "$T/$CASE/cards/c7/doc.md" && git -C "$T/$CASE/cards/c7" add -A || fail "the card's change could not be staged"
  LASTPASS=$'z.test.sh\tz.txt' cachelistrun 'testsel() { printf "%s\n" "{\"by\": \"map\"}" '"${ls[*]}"'; }
    listcmd "$wt" && echo $TEST_FILES > "$T/$CASE/got"; jq -c "[.files, .left]" "$wt.testlist" > "$T/$CASE/rec"'
  [ "$(cat "$T/$CASE/got" 2>&1)" = "l0.test.sh l1.test.sh l2.test.sh l3.test.sh l4.test.sh l6.test.sh" ] && [ "$(cat "$T/$CASE/rec" 2>&1)" = '[6,1]' ] \
    || fail "doc.md changed, the map gives l0 to l6 and the command names l6.test.sh: the list is '$(cat "$T/$CASE/got" 2>&1)' and [files, left] is $(cat "$T/$CASE/rec" 2>&1), want l0 to l4 and l6 and [6,1]: $(head -c 600 "$T/$CASE/run.out")"
}
# Card c7 changes the case t_one of its own o.test.sh and src.txt, to which the test map gives m0 to m6: the cap keeps
# m0 to m4, and the command names m6.test.sh, which runs. The list and its note say one map file did not run, not two.
# Bug it catches: as above, for a card with a test file of its own (mleft, the note's MAPLEFT).
t_alsoleftmap() {
  setup '[]'
  local i ms=()
  printf 't_one() {\n  :\n}\n' > "$R/o.test.sh"; echo s > "$R/src.txt"; alsoleftsel m6.test.sh
  for i in 0 1 2 3 4 5 6; do echo x > "$R/m$i.test.sh"; ms+=("m$i.test.sh"); done; cachelistsetup o.test.sh src.txt sel.sh "${ms[@]}"
  printf 't_one() {\n  echo one\n}\n' > "$T/$CASE/cards/c7/o.test.sh" && echo two >> "$T/$CASE/cards/c7/src.txt" \
    && git -C "$T/$CASE/cards/c7" add -A || fail "the card's change could not be staged"
  LASTPASS=$'z.test.sh\tz.txt' cachelistrun 'testsel() { printf "%s\n" "{\"by\": \"map\"}" o.test.sh '"${ms[*]}"'; }
    listcmd "$wt" && echo $TEST_FILES > "$T/$CASE/got"'
  [ "$(cat "$T/$CASE/got" 2>&1)" = "o.test.sh m0.test.sh m1.test.sh m2.test.sh m3.test.sh m4.test.sh m6.test.sh" ] \
    && jq -e '.left == 1 and .why == "the card ran 1 changed case of 1 test file, and 5 more test files for the other files that the change touches (1 of the 7 did not run, as a card runs at most 5 of them, those that failed most recently first), and 1 test file that the test command names for the change"' \
      "$T/$CASE/cards/c7.testlist" > /dev/null \
    || fail "o.test.sh's t_one and src.txt changed, the map gives m0 to m6 and the command names m6.test.sh: the list is '$(cat "$T/$CASE/got" 2>&1)', want o.test.sh, m0 to m4 and m6, and .testlist is $(cat "$T/$CASE/cards/c7.testlist" 2>&1), want left 1 and a note of 1 of the 7 not run: $(head -c 600 "$T/$CASE/run.out")"
}

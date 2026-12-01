#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: a test link that names one case of a test file, `<file>#<case>` in .conveyor/test-links.json
# (linksto(), changecases() and linkcasesin(), lib/testlist.sh; listcmd(), lib/cardlist.sh). Its own file, with the
# fixture of testcache.test.sh (cachelistsetup, cachelistrun), which is near the size limit of a case file.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcache.sh"

# The links key t/*.test.sh links each test file of t/ to the case t_xtwo of t/x.test.sh (t/x.test.sh#xtwo), as this
# repository links each engine case file to testcountrunner.test.sh#casefnclash. Card c7 changes t_aone of
# t/a.test.sh: its list is t/a.test.sh and t/x.test.sh, with the cases aone and xtwo alone, and its note counts one
# changed case of one file. The card then changes t_xone of t/x.test.sh: it runs xone and xtwo, not the file whole.
# Then it changes only src.txt, which "src.txt" links to t/x.test.sh#xtwo (a card with no test file of its own): it
# runs xtwo alone. The links of a change give each file's cases (changecases()): two cases of one file, no case of a
# file that a link names whole too, none of a file that is gone, and no link with a case of another shape after the #,
# which the error names. Bug it catches: a link could name only a whole file, so each change to an engine case file
# ran all of testcountrunner.test.sh for its one case t_casefnclash; and a `<file>#<case>` link, read as a file
# name, linked nothing.
t_testcachelinkcase() {
  setup '[]'
  local w=$T/$CASE/cards/c7 one two
  one=$'t/a.test.sh\taone\nt/x.test.sh\txtwo'; two=$'t/x.test.sh\txone\nt/x.test.sh\txtwo'
  mkdir -p "$R/t" && printf 't_aone() {\n  :\n}\nt_atwo() {\n  :\n}\n' > "$R/t/a.test.sh" && printf 't_xone() {\n  :\n}\nt_xtwo() {\n  :\n}\n' > "$R/t/x.test.sh" \
    && echo src > "$R/src.txt" && echo y > "$R/t/y.test.sh" || fail "main's files could not be written"
  linkset '{"t/*.test.sh": ["t/x.test.sh#xtwo"], "src.txt": ["t/x.test.sh#xtwo"]}'; cachelistsetup t/a.test.sh t/x.test.sh t/y.test.sh src.txt
  printf 't_aone() {\n  echo one\n}\nt_atwo() {\n  :\n}\n' > "$w/t/a.test.sh" && git -C "$w" add -A || fail "the card's change could not be staged"
  LASTPASS='' cachelistrun 'listcmd "$wt" && printf "%s|%s" "$(echo $TEST_FILES)" "$TEST_CASES" > "$T/$CASE/got"
    echo "{\"t/a.test.sh\": [\"t/x.test.sh#xone\", \"t/x.test.sh#xtwo\", \"t/y.test.sh#yone\", \"t/y.test.sh\", \"t/gone.test.sh#one\", \"t/x.test.sh#bad case\", \"t/x.test.sh#\"]}" > "$wt/.conveyor/test-links.json"
    changecases "$wt" > "$T/$CASE/cases" 2> "$T/$CASE/err"; git -C "$wt" checkout -q -- .conveyor/test-links.json'
  [ "$(cat "$T/$CASE/got" 2>&1)" = "t/a.test.sh t/x.test.sh|$one" ] \
    || fail "a change to t_aone of t/a.test.sh did not run aone and only the case xtwo of t/x.test.sh, which t/*.test.sh links by case (files|cases): $(cat "$T/$CASE/got" "$T/$CASE/run.out" 2>&1)"
  jq -e '.why | startswith("the card ran 1 changed case of 1 test file")' "$T/$CASE/cards/c7.testlist" > /dev/null \
    || fail "the note counts the linked case xtwo as a changed case of the card's own: $(cat "$T/$CASE/cards/c7.testlist" 2>&1)"
  [ "$(cat "$T/$CASE/cases" 2>&1)" = $'t/x.test.sh\txone\nt/x.test.sh\txtwo' ] \
    || fail "the links of t/a.test.sh (two cases of t/x.test.sh, t/y.test.sh whole and by case, a gone file, two bad cases) did not give xone and xtwo alone: $(cat "$T/$CASE/cases" 2>&1)"
  grep -qF 't/x.test.sh#bad case is no' "$T/$CASE/err" && grep -qF 't/x.test.sh# is no' "$T/$CASE/err" \
    || fail "a link with a case of another shape after the # was not refused with an error that names it: $(cat "$T/$CASE/err" 2>&1)"
  cp "$R/t/a.test.sh" "$w/t/a.test.sh" && printf 't_xone() {\n  echo one\n}\nt_xtwo() {\n  :\n}\n' > "$w/t/x.test.sh" && git -C "$w" add -A || fail "the card's change to t/x.test.sh could not be staged"
  LASTPASS='' cachelistrun 'listcmd "$wt" && printf "%s|%s" "$(echo $TEST_FILES)" "$TEST_CASES" > "$T/$CASE/xgot"'
  [ "$(cat "$T/$CASE/xgot" 2>&1)" = "t/x.test.sh|$two" ] \
    || fail "a change to t_xone of t/x.test.sh, which t/*.test.sh links to its own case xtwo, did not run xone and xtwo alone (files|cases): $(cat "$T/$CASE/xgot" "$T/$CASE/run.out" 2>&1)"
  cp "$R/t/x.test.sh" "$w/t/x.test.sh" && echo two >> "$w/src.txt" && git -C "$w" add -A || fail "the card's change to src.txt could not be staged"
  LASTPASS='' cachelistrun 'listcmd "$wt" && printf "%s|%s" "$(echo $TEST_FILES)" "$TEST_CASES" > "$T/$CASE/sgot"'
  [ "$(cat "$T/$CASE/sgot" 2>&1)" = $'t/x.test.sh|t/x.test.sh\txtwo' ] \
    || fail "a change to src.txt alone, which links t/x.test.sh#xtwo, did not run the case xtwo alone (files|cases): $(cat "$T/$CASE/sgot" "$T/$CASE/run.out" 2>&1)"
}

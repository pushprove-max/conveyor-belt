#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the readers of a card's change that its list adds or runs whole (readersin() and pyreaders(),
# lib/testlist.sh), whose math is pylib.testsel readers' (#2193), and its bash twin (readerssh()) under
# CONVEYOR_PY_VERIFY=1. Its own file, with the fixture of testcache.test.sh (cachelistsetup, cachelistrun), which is
# at the size limit of a case file.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcache.sh"

# pysetup: card c7 changes t_one of its own j.test.sh and k.test.sh, and e.txt, which the last pass of k.test.sh read
# (LASTPASS, for cachelistrun): its list runs j.test.sh's t_one alone and k.test.sh whole (t_testcachewhole).
pysetup() {
  setup '[]'
  local f
  for f in j k; do printf 't_one() {\n  :\n}\nt_two() {\n  :\n}\n' > "$R/$f.test.sh"; done; echo e > "$R/e.txt"; cachelistsetup j.test.sh k.test.sh e.txt
  for f in j k; do printf 't_one() {\n  echo one\n}\nt_two() {\n  :\n}\n' > "$T/$CASE/cards/c7/$f.test.sh"; done
  echo two >> "$T/$CASE/cards/c7/e.txt" && git -C "$T/$CASE/cards/c7" add -A || fail "the card's change could not be staged"
  # shellcheck disable=SC2034 # read by cachelistrun
  LASTPASS=$'j.test.sh\tf.txt\nk.test.sh\te.txt'
}
# The list's files and cases (files|cases), as t_testcachewhole reads them.
PYGOT='listcmd "$wt" && printf "%s|%s" "$TEST_FILES" "$TEST_CASES" > "$T/$CASE/got"'

# Under CONVEYOR_PY_VERIFY=1, pylib.testsel readers and its bash twin give the same on this fixture, and the list runs
# k.test.sh whole. Bug it catches (E7): readersin() made the list from cachereaders() in bash, never asking
# pylib.testsel; with cachereaders() giving no reader here, a list made in bash does not run k.test.sh whole.
t_testcachepyreaders() {
  pysetup
  CONVEYOR_PY_VERIFY=1 cachelistrun "$PYGOT"
  [ "$(cat "$T/$CASE/got" 2>&1)" = $'j.test.sh\nk.test.sh|j.test.sh\tone' ] && ! grep -q CONVEYOR_PY_VERIFY "$T/$CASE/run.out" \
    || fail "CONVEYOR_PY_VERIFY=1, e.txt changed, which k.test.sh read: the list (files|cases) is not k.test.sh whole and j.test.sh's t_one, or the twin differs: $(cat "$T/$CASE/got" "$T/$CASE/run.out" 2>&1)"
  cachelistrun 'cachereaders() { :; }; '"$PYGOT"
  [ "$(cat "$T/$CASE/got" 2>&1)" = $'j.test.sh\nk.test.sh|j.test.sh\tone' ] \
    || fail "with cachereaders() giving no reader, the list did not run k.test.sh whole: it was not pylib.testsel's: $(cat "$T/$CASE/got" "$T/$CASE/run.out" 2>&1)"
}

# Under CONVEYOR_PY_VERIFY=1, a bash twin that gives another answer makes the list add no reader, and the run says both
# answers. Bug it catches: a twin never compared, so the parity of D2 was never checked for readersin().
t_testcachepyverify() {
  pysetup
  CONVEYOR_PY_VERIFY=1 cachelistrun 'readerssh() { echo "{}"; }; '"$PYGOT"
  [ "$(cat "$T/$CASE/got" 2>&1)" = $'j.test.sh\nk.test.sh|j.test.sh\tone\nk.test.sh\tone' ] \
    && grep -qE '^conveyor: CONVEYOR_PY_VERIFY: the readers of the change in .*/c7: pylib.testsel readers gives \{.*"whole":\["k.test.sh"\].*\}, its bash twin \(readerssh\(\)\) \{\}, so the list adds none$' "$T/$CASE/run.out" \
    || fail "CONVEYOR_PY_VERIFY=1 and a twin that gives {}: the list (files|cases) ran k.test.sh, or the run did not name both answers: $(cat "$T/$CASE/got" "$T/$CASE/run.out" 2>&1)"
}

# A $TESTCACHE line of a shape pylib.testsel readers does not know is refused: the list adds no reader, and the run
# names the line. Bug it catches: such a line was read past with no word, and a pass it held was lost unseen.
t_testcachepyrefused() {
  pysetup
  cachelistrun 'echo bad >> "$TESTCACHE"; '"$PYGOT"
  [ "$(cat "$T/$CASE/got" 2>&1)" = $'j.test.sh\nk.test.sh|j.test.sh\tone\nk.test.sh\tone' ] \
    && grep -qE '^conveyor: pylib.testsel readers could not read the readers of the change in .*/c7 \(exit 3\), so the list adds none: testsel: testpasses.tsv line 3: ' "$T/$CASE/run.out" \
    || fail "a \$TESTCACHE line 'bad': the list (files|cases) ran k.test.sh, or the run did not name line 3: $(cat "$T/$CASE/got" "$T/$CASE/run.out" 2>&1)"
}

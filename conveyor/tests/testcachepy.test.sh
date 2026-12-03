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

# A card edits line 2 of s.js. $TESTLINES holds a row of s.js (lines 1,3 ran) for v.test.sh, from a tree whose h.sh,
# an input of v.test.sh's last pass, is another version, and one for u.test.sh from the card's HEAD tree. Bug it
# catches (pyreaders()): pylib.testsel readers read the row of the other h.sh, found line 2 off it, and left
# v.test.sh out of the readers, though its own h.sh can run line 2. u.test.sh, whose row is of HEAD's tree, stays out:
# its row still says which lines it ran. Under CONVEYOR_PY_VERIFY=1, so the bash twin (readerssh()) must agree.
t_testcachepystalerow() {
  setup '[]'
  local w=$T/$CASE/cards/c7 tb b
  echo v > "$R/v.test.sh"; echo u > "$R/u.test.sh"; echo h > "$R/h.sh"; printf '%s\n' one two three > "$R/s.js"
  cachelistsetup v.test.sh u.test.sh h.sh s.js
  b=$(git -C "$R" rev-parse HEAD:s.js) && echo 'h, its other version' > "$w/h.sh" && git -C "$w" add -A && tb=$(git -C "$w" write-tree) \
    && echo h > "$w/h.sh" && printf '%s\n' one TWO three > "$w/s.js" && git -C "$w" add -A || fail "the card's change could not be staged"
  LASTPASS=$'v.test.sh\ts.js\th.sh\nu.test.sh\ts.js\th.sh' CONVEYOR_PY_VERIFY=1 \
    cachelistrun 'printf "%s\ts.js\t%s\t1,3\t1,3\t%s\n" v.test.sh '"$b $tb"' u.test.sh '"$b"' "$(git -C "$wt" rev-parse "HEAD^{tree}")" > "$TESTLINES" || exit 1
      fs=(); pyreaders "$wt" "M	s.js"; echo "rc=$? readers=$(jq -r ".readers | join(\" \")" <<<"$READERS")" > "$T/$CASE/got"'
  [ "$(cat "$T/$CASE/got" 2>&1)" = 'rc=0 readers=v.test.sh' ] \
    || fail "pyreaders \$wt 'M s.js' (line 2 edited), with v.test.sh's row of s.js (lines 1,3) from a tree of another h.sh and u.test.sh's from HEAD's tree: the readers are not v.test.sh alone, or the twin differs: $(cat "$T/$CASE/got" "$T/$CASE/run.out" 2>&1)"
}

# The fixture of t_testcachepystalerow, and the card adds a.txt, which no test read. The list adds v.test.sh as a
# reader of s.js; its reason must say so. Bug it catches (listreasons()): the reason read every row of $TESTLINES, the
# stale one of v.test.sh too, so found v.test.sh no reader of s.js and named the change's first file: reader:a.txt.
t_testcachepystalereason() {
  setup '[]'
  local w=$T/$CASE/cards/c7 tb b
  echo v > "$R/v.test.sh"; echo u > "$R/u.test.sh"; echo h > "$R/h.sh"; printf '%s\n' one two three > "$R/s.js"
  cachelistsetup v.test.sh u.test.sh h.sh s.js
  b=$(git -C "$R" rev-parse HEAD:s.js) && echo 'h, its other version' > "$w/h.sh" && git -C "$w" add -A && tb=$(git -C "$w" write-tree) \
    && echo h > "$w/h.sh" && printf '%s\n' one TWO three > "$w/s.js" && echo a > "$w/a.txt" && git -C "$w" add -A || fail "the card's change could not be staged"
  LASTPASS=$'v.test.sh\ts.js\th.sh\nu.test.sh\ts.js\th.sh' \
    cachelistrun 'printf "%s\ts.js\t%s\t1,3\t1,3\t%s\n" v.test.sh '"$b $tb"' u.test.sh '"$b"' "$(git -C "$wt" rev-parse "HEAD^{tree}")" > "$TESTLINES" || exit 1
      listcmd "$wt" && jq -r ".reasons[\"v.test.sh\"]" "$wt.testlist" > "$T/$CASE/got"'
  [ "$(cat "$T/$CASE/got" 2>&1)" = 'reader:s.js' ] \
    || fail "listcmd \$wt with a.txt added and line 2 of s.js edited, v.test.sh's row of s.js from a tree of another h.sh: v.test.sh's reason is not reader:s.js: $(cat "$T/$CASE/got" "$T/$CASE/run.out" 2>&1)"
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

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the passes of the test results cache that cachereaders() (lib/testlines.sh) does not read, a pass of
# more inputs than cachewhole() allows and a test file's read of another test file, the note cachekeep()
# (lib/testcache.sh) writes of the first, and the links linkslive() (lib/testlist.sh) keeps for both. Its own file, with
# the fixture of testcache.test.sh (cachelistsetup, cachelistrun), which is near the size limit of a case file.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcache.sh"

# Main tracks 120-odd files. The pass of w.test.sh read each of them; of k.test.sh, e.txt and 54 more (over
# TESTCACHE_WHOLE, under half); of n.test.sh, e.txt and the test files conveyor/e2e.test.sh, x.test.mjs, y.test.py and
# hooks/sources.test.tsx. A change to e.txt picks k.test.sh and n.test.sh, not w.test.sh, and a change to one of those four
# test files picks no test file (cachereaders()). A run that keeps the passes of w.test.sh and k.test.sh names w.test.sh
# alone in its log (cachekeep()). The test links give e.txt k.test.sh and w.test.sh, and x.test.mjs and
# hooks/sources.test.tsx n.test.sh: a change to e.txt keeps the link to w.test.sh alone, and a change to x.test.mjs or
# hooks/sources.test.tsx keeps its link (linksto(), linkslive()). Bugs it catches: one test whose trace named 1,560 of 1,561
# tracked files ran on every card; a change to conveyor/e2e.test.sh ran 16 test files whose traces named it, and a
# change to hooks/sources.test.tsx each test whose pass read it, as a test file was one of .test.sh, .mjs or .py alone;
# and a link to a test file whose pass the cache no longer reads was dropped, so the test it links ran for no change.
t_testcachewholepass() {
  setup '[]'
  local i w k l=$T/$CASE/cards/c7.testlog/run.log
  for i in n k w; do echo "$i" > "$R/$i.test.sh"; done; echo e > "$R/e.txt"; echo x > "$R/x.test.mjs"; echo y > "$R/y.test.py"; mkdir -p "$R/hooks" && echo s > "$R/hooks/sources.test.tsx"
  for i in $(seq 118); do echo "$i" > "$R/f$i"; done
  mkdir -p "$R/conveyor" && echo e2e > "$R/conveyor/e2e.test.sh" && git -C "$R" add -f conveyor/e2e.test.sh || fail "conveyor/e2e.test.sh could not be added"
  linkset '{"e.txt": ["k.test.sh", "w.test.sh"], "x.test.mjs": ["n.test.sh"], "hooks/sources.test.tsx": ["n.test.sh"]}'
  cachelistsetup n.test.sh k.test.sh w.test.sh e.txt x.test.mjs y.test.py hooks/sources.test.tsx $(seq -f 'f%g' 118)
  w=$(git -C "$R" ls-files | paste -sd '\t' -); k=e.txt$(printf '\tf%d' $(seq 54))
  mkdir -p "${l%/*}" && { printf -- '-- ok %s\n' w.test.sh k.test.sh; printf 'TESTRUN inputs\t%s\t%s\n' w.test.sh "$w" k.test.sh "$k"; } > "$l" && : > "${l%/*/*}/c7.test" || fail "the run's log could not be written"
  LASTPASS=$'w.test.sh\t'"$w"$'\nk.test.sh\t'"$k"$'\nn.test.sh\te.txt\tconveyor/e2e.test.sh\tx.test.mjs\ty.test.py\thooks/sources.test.tsx' cachelistrun '
    cachereaders $'"'"'M\te.txt'"'"' "$wt" > "$T/$CASE/got"
    for f in conveyor/e2e.test.sh x.test.mjs y.test.py hooks/sources.test.tsx; do printf "%s: %s\n" "$f" "$(cachereaders "M	$f" "$wt" | paste -sd " " -)"; done > "$T/$CASE/tests"
    for f in e.txt x.test.mjs hooks/sources.test.tsx; do printf "%s: %s\n" "$f" "$(echo "$f" | linksto "$wt" | paste -sd " " -)"; done > "$T/$CASE/links"
    cachekeep "$wt"'
  [ "$(cat "$T/$CASE/got" 2>&1)" = $'k.test.sh\nn.test.sh' ] || fail "a change to e.txt did not pick k.test.sh and n.test.sh alone, with w.test.sh's pass of every tracked file: '$(cat "$T/$CASE/got" 2>&1)' $(cat "$T/$CASE/run.out")"
  [ "$(cat "$T/$CASE/tests" 2>&1)" = $'conveyor/e2e.test.sh: \nx.test.mjs: \ny.test.py: \nhooks/sources.test.tsx: ' ] \
    || fail "a change to a test file that n.test.sh's and w.test.sh's passes read picked a test file (<changed file>: <picked>): $(cat "$T/$CASE/tests" "$T/$CASE/run.out" 2>&1)"
  [ "$(cat "$T/$CASE/links" 2>&1)" = $'e.txt: w.test.sh\nx.test.mjs: n.test.sh\nhooks/sources.test.tsx: n.test.sh' ] \
    || fail "the links kept are not e.txt's to w.test.sh, whose pass names every tracked file, and x.test.mjs's and hooks/sources.test.tsx's to n.test.sh (<changed file>: <linked>): $(cat "$T/$CASE/links" "$T/$CASE/run.out" 2>&1)"
  [ "$(cut -d' ' -f1-3 "${l%/*/*}/c7.test" 2>&1)" = 'conveyor: w.test.sh read' ] || fail "the run's log does not name w.test.sh's pass of every tracked file alone: $(cat "${l%/*/*}/c7.test" "$T/$CASE/run.out" 2>&1)"
}

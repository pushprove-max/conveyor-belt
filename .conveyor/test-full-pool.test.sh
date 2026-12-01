#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# This project's full test suite (.conveyor/test-full.sh) with a pool command (CONVEYOR_SUITE_POOL, the protocol of the
# pack's test.poolCommand) for the files CONVEYOR_SUITE_POOLFILES names. Bug (#2049): the suite started a fresh process
# for every file, so each paid its runtime's start again. In parallel mode on a pool of two slots, two pool files that
# each wait until both have begun run on two persistent workers, beside a file run alone, and the output and the run's
# log have each file's lines as a file run alone has them. A pool command with no files named for it runs nothing.
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
# shellcheck source=.conveyor/tests/loadlimit-helper.sh
. "$HERE/tests/loadlimit-helper.sh" # loadlimit: a time limit scaled by the run's load factor
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
AT=@
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t${AT}example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t${AT}example.com
fails=0
no() { echo "not ok - $1"; fails=1; }

# A scratch repo with the real script and fileeach.sh, and three files: lib/x.pool.test.sh and lib/y.pool.test.sh each
# mark that they began and wait (up to 10 s times the load factor) until two marks are there, y then fails; lib/z.test.sh
# runs alone. The pool command notes each worker as it starts and runs each path it reads with bash.
R=$T/r; mkdir -p "$R/.conveyor" "$R/lib" "$R/conveyor/lib"
cp "$HERE/test-full.sh" "$HERE/test-share.sh" "$R/.conveyor/" && cp "$HERE/../conveyor/lib/fileeach.sh" "$R/conveyor/lib/"
for f in x y; do
  printf '%s\n' "mkdir -p '$T/at'; : > '$T/at/$f'; i=0" \
    "while [ \"\$(ls '$T/at' | wc -l)\" -lt 2 ] && [ \$i -lt $(loadlimit 200) ]; do i=\$((i + 1)); sleep 0.05; done" \
    "echo '$f saw' \$(ls '$T/at' | wc -l)" > "$R/lib/$f.pool.test.sh" # sleep: each file waits for the other in its own shell
done
echo 'exit 1' >> "$R/lib/y.pool.test.sh"
echo 'echo "z ran"' > "$R/lib/z.test.sh"
printf '%s\n' "echo \$\$ >> '$T/workers'" 'while IFS= read -r f; do' '  echo "== $f"; if bash "$f"; then r=ok; else r=FAIL; fi' \
  '  printf "TESTRUN sec\t%s\t0.1\t0.0\n" "$f"; echo "-- $r $f"' 'done' > "$T/pool.sh"
git -C "$R" init -q && git -C "$R" add -A && git -C "$R" commit -qm init
mkdir "$T/log" "$T/config"

# This runs the whole suite script: the code under test is its top-level run, which picks the pool's files out of
# the list, runs them through fileeach() on the slots, and names them in its own log; no function of it does all that.
(cd "$R" && unset CONVEYOR_TEST_SLOT CONVEYOR_CARD CONVEYOR_TEST_WHOLE && XDG_CONFIG_HOME=$T/config CONVEYOR_TEST_POOL=2:$T/slots \
  CONVEYOR_TEST_SLOTS=$HERE/../conveyor/lib/slots.sh CONVEYOR_TEST_LOG=$T/log CONVEYOR_SUITE_MODE=parallel \
  CONVEYOR_SUITE_POOL="bash $T/pool.sh" CONVEYOR_SUITE_POOLFILES='*.pool.test.sh' timeout "$(loadlimit 60)" bash .conveyor/test-full.sh) > "$T/out" 2>&1; rc=$?
[ $rc = 1 ] || no "the suite with a failing pool file did not exit 1 (exit $rc; 124: it hung): $(cat "$T/out")"
[ "$(wc -l < "$T/workers" 2>/dev/null)" = 2 ] || no "the two pool files on a pool of two slots did not run on two workers: $(cat "$T/workers" 2>&1)"
want='TESTRUN cases=3|TESTRUN files=3|== lib/x.pool.test.sh|x saw 2|TESTRUN sec lib/x.pool.test.sh 0.1 0.0|-- ok lib/x.pool.test.sh|== lib/y.pool.test.sh|y saw 2|TESTRUN sec lib/y.pool.test.sh 0.1 0.0|-- FAIL lib/y.pool.test.sh|== lib/z.test.sh|z ran|'
[ "$(grep -v '^TESTRUN sec.lib/z\|^-- ok lib/z' "$T/out" | tr '\n\t' '| ')" = "$want" ] \
  || no "the pool files' output is not each file's whole, with its own time and result, before the file run alone: $(cat "$T/out")"
grep -q $'^TESTRUN sec\tlib/z.test.sh\t' "$T/out" && grep -qxF -- '-- ok lib/z.test.sh' "$T/out" || no "the file run alone has no time or result line: $(cat "$T/out")"
[ "$(tr '\n' '|' < "$T/log/test-full.log" 2>&1)" = 'TESTRUN cases=3|TESTRUN files=3|== lib/x.pool.test.sh|-- ok lib/x.pool.test.sh|== lib/y.pool.test.sh|-- FAIL lib/y.pool.test.sh|== lib/z.test.sh|-- ok lib/z.test.sh|' ] \
  || no "the run's log does not name each file and its result in the output's order: $(cat "$T/log/test-full.log" 2>&1)"
[ -e "$T/log/cases/ok/lib:x.pool.test.sh" ] && [ -e "$T/log/cases/failed/lib:y.pool.test.sh" ] \
  || no "the pool files are not named as cases of their own in the test log: $(find "$T/log/cases" -type f 2>&1)"

# A pool command with no files named for it: nothing runs, and the reason names the setting that is missing.
out=$(cd "$R" && CONVEYOR_SUITE_POOL="bash $T/pool.sh" bash .conveyor/test-full.sh 2>&1); rc=$?
[ $rc = 2 ] && grep -qF 'CONVEYOR_SUITE_POOLFILES is not' <<<"$out" && [ "$(wc -l < "$T/workers")" = 2 ] \
  || no "a pool command with no CONVEYOR_SUITE_POOLFILES did not stop the run with the reason (exit $rc): $out"
[ "$fails" = 0 ] && echo "ok - files named for a pool command run on its persistent workers, each printed as a file run alone"
exit $fails

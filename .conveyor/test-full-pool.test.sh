#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# This project's full test suite (.conveyor/test-full.sh) with a pool command (CONVEYOR_SUITE_POOL, the protocol of the
# pack's test.poolCommand) for the files CONVEYOR_SUITE_POOLFILES names. Bug (#2049): the suite started a fresh process
# for every file, so each paid its runtime's start again. In parallel mode on a pool of two slots, two pool files that
# each wait until both have begun run on two persistent workers, beside a file run alone, and the output and the run's
# log have each file's lines as a file run alone has them. A pool command with no files named for it runs nothing.
# With no pool command set, the Board's test files run on one Board pool that holds no slot, and a run of a failed
# case alone runs it by node, off the pool. With no room for a share of the temp space, the pool does not start, and
# one that writes past its share fails. A pool file is stopped at its own time limit, and the output keeps no line of
# a file the suite did not select.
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

# Two more pool files, run alone in a suite of their own (CONVEYOR_SUITE_FILES): lib/t.slow.test.sh has a time limit of
# 1 s of its own (its `# timeout: 1` line, as engine case files have) and would sleep 30 s; lib/n.slow.test.sh prints
# the `TESTRUN sec` and `-- ok` lines of lib/inner.test.sh, a file the suite did not select, as a file that runs a
# suite of its own does. Bugs it catches: the pool gave its files no time limit of their own (fileeach() was given no
# FILELIMIT), so t.slow ran its 30 s and passed; and the pool's output kept another file's lines, so the suite
# reported a time for lib/inner.test.sh.
mkdir -p "$R/conveyor/lib" && cp "$HERE/../conveyor/lib/testrun.sh" "$R/conveyor/lib/"
printf '%s\n' '# timeout: 1' 'sleep 30 # sleep: a file that runs past its own time limit' > "$R/lib/t.slow.test.sh"
printf '%s\n' 'printf "TESTRUN sec\tlib/inner.test.sh\t9.9\t9.9\n-- ok lib/inner.test.sh\n"' > "$R/lib/n.slow.test.sh"
git -C "$R" add -A && git -C "$R" commit -qm slow && printf '%s\n' lib/t.slow.test.sh lib/n.slow.test.sh > "$T/slow.list"
mkdir "$T/slog"
(cd "$R" && unset CONVEYOR_TEST_SLOT CONVEYOR_CARD CONVEYOR_TEST_WHOLE CONVEYOR_SUITE_MODE && XDG_CONFIG_HOME=$T/config \
  CONVEYOR_TEST_LOG=$T/slog CONVEYOR_SUITE_FILES=$T/slow.list CONVEYOR_SUITE_POOL="bash $T/pool.sh" CONVEYOR_SUITE_POOLFILES='*.slow.test.sh' \
  timeout "$(loadlimit 60)" bash .conveyor/test-full.sh) > "$T/sout" 2>&1; rc=$?
[ $rc = 1 ] && grep -q '^conveyor: lib/t\.slow\.test\.sh timed out: it ran past its time limit' "$T/sout" \
  && grep -qxF -- '-- FAIL lib/t.slow.test.sh' "$T/sout" && grep -qxF -- '-- ok lib/n.slow.test.sh' "$T/sout" \
  || no "a pool file with a # timeout: 1 line that sleeps 30 s was not stopped at its own limit (exit $rc; 124: the suite's own limit): $(cat "$T/sout")"
! grep -q 'lib/inner' "$T/sout" || no "the pool's output kept the lines of lib/inner.test.sh, a file the suite did not select: $(cat "$T/sout")"
# The run's log and case log keep lib/n.slow.test.sh, which passed, as passed beside the pool file that timed out. Bug
# it catches: the pool exits 124 with a `-- timeout` line and no `-- FAIL` line, and poolrun() read that exit as the
# pool's own failure, so it logged the passing file as failed.
grep -qxF -- '-- ok lib/n.slow.test.sh' "$T/slog/test-full.log" && grep -qxF -- '-- FAIL lib/t.slow.test.sh' "$T/slog/test-full.log" \
  && [ -e "$T/slog/cases/ok/lib:n.slow.test.sh" ] && [ ! -e "$T/slog/cases/failed/lib:n.slow.test.sh" ] && [ -e "$T/slog/cases/failed/lib:t.slow.test.sh" ] \
  || no "beside a pool file that timed out, the passing pool file is not logged as passed (run log: $(tr '\n' '|' < "$T/slog/test-full.log" 2>&1); case log: $(find "$T/slog/cases" -type f 2>&1))"

# With no pool command set, the Board's test files (.claude/scripts/__tests__/*.test.mjs) run through one Board pool
# (run-board-pool.mjs) even in parallel mode on two slots, and it holds no slot; another file still runs alone. Bug
# (#2049): each Board file started node and loaded jsdom again. A stand-in pool notes each start, the slot it was given,
# and the files it read, and passes each file; each Board file notes each case it runs.
B=$T/b; D=$B/.claude/scripts/__tests__; mkdir -p "$B/.conveyor" "$B/conveyor/lib" "$B/lib" "$D"
cp "$R/.conveyor/test-full.sh" "$R/.conveyor/test-share.sh" "$B/.conveyor/" && cp "$R/conveyor/lib/fileeach.sh" "$B/conveyor/lib/"
printf '%s\n' "import fs from 'node:fs'; import readline from 'node:readline';" \
  "fs.appendFileSync('$T/board', \`\${process.pid} \${process.env.CONVEYOR_TEST_SLOT || 'no slot'}\\n\`);" \
  "if (process.env.POOL_FILL) { for (const i of [1, 2]) fs.writeFileSync(\`\${process.env.TMPDIR}/f\${i}\`, Buffer.alloc(614400));" \
  '  await new Promise((r) => setTimeout(r, 30000)); }' \
  'for await (const f of readline.createInterface({ input: process.stdin })) {' \
  "  fs.appendFileSync('$T/board.files', \`\${f}\\n\`); console.log(\`== \${f}\\nTESTRUN sec\\t\${f}\\t0.1\\t0.0\\n-- ok \${f}\`);" \
  '}' > "$D/run-board-pool.mjs"
for f in p q; do
  printf '%s\n' "import { test } from 'node:test'; import fs from 'node:fs';" \
    "test('$f one', () => fs.appendFileSync('$T/ran', '$f one\\n'));" "test('$f two', () => fs.appendFileSync('$T/ran', '$f two\\n'));" > "$D/$f.test.mjs"
done
echo 'echo "z ran"' > "$B/lib/z.test.sh"
git -C "$B" init -q && git -C "$B" add -A && git -C "$B" commit -qm init
# The whole suite script: the code under test is its top-level choice of the pool and of its slots, as above.
(cd "$B" && unset CONVEYOR_TEST_SLOT CONVEYOR_CARD CONVEYOR_TEST_WHOLE CONVEYOR_SUITE_POOL CONVEYOR_SUITE_POOLFILES \
  && XDG_CONFIG_HOME=$T/config CONVEYOR_TEST_POOL=2:$T/slots CONVEYOR_TEST_SLOTS=$HERE/../conveyor/lib/slots.sh \
  CONVEYOR_SUITE_MODE=parallel timeout "$(loadlimit 60)" bash .conveyor/test-full.sh) > "$T/bout" 2>&1; rc=$?
[ $rc = 0 ] || no "the suite with the Board pool did not pass (exit $rc; 124: it hung): $(cat "$T/bout")"
[ "$(cut -d' ' -f2- "$T/board" 2>&1)" = 'no slot' ] \
  || no "the Board's files did not run on one Board pool that holds no slot (each start and its slot): $(cat "$T/board" 2>&1)"
[ "$(sort "$T/board.files" 2>&1 | tr '\n' ' ')" = '.claude/scripts/__tests__/p.test.mjs .claude/scripts/__tests__/q.test.mjs ' ] \
  || no "the Board pool was not given each Board file: $(cat "$T/board.files" 2>&1)"
grep -qxF 'z ran' "$T/bout" && grep -qxF -- '-- ok lib/z.test.sh' "$T/bout" || no "the other file did not run alone: $(cat "$T/bout")"
# A run of a failed case alone runs it by node's name pattern, not on the pool.
printf 'fail\t.claude/scripts/__tests__/p.test.mjs\tp two\n' > "$T/rerun"
(cd "$B" && unset CONVEYOR_TEST_SLOT CONVEYOR_CARD CONVEYOR_TEST_WHOLE CONVEYOR_SUITE_POOL CONVEYOR_SUITE_POOLFILES \
  && CONVEYOR_TEST_RERUN=$T/rerun timeout "$(loadlimit 60)" bash .conveyor/test-full.sh) > "$T/bout" 2>&1; rc=$?
[ $rc = 0 ] && [ "$(wc -l < "$T/board")" = 1 ] && [ "$(cat "$T/ran" 2>&1)" = 'p two' ] \
  || no "the run of the failed case 'p two' alone did not run it alone by node, off the pool (exit $rc; pool starts: $(wc -l < "$T/board"); cases run: $(cat "$T/ran" 2>&1)): $(cat "$T/bout")"
# A share of 9,999,999 MB (the host file's testTmpMB), which no space here holds: the Board pool does not start, as a
# file run alone does not, and each Board file fails with the reason. Bug: the pool's files started with no room check.
mkdir -p "$T/noroom/conveyor" && echo '{"testTmpMB": 9999999}' > "$T/noroom/conveyor/host.json" && : > "$T/board"
(cd "$B" && unset CONVEYOR_TEST_SLOT CONVEYOR_CARD CONVEYOR_TEST_WHOLE CONVEYOR_SUITE_POOL CONVEYOR_SUITE_POOLFILES \
  && XDG_CONFIG_HOME=$T/noroom timeout "$(loadlimit 60)" bash .conveyor/test-full.sh) > "$T/bout" 2>&1; rc=$?
[ $rc = 1 ] && [ ! -s "$T/board" ] && grep -q "^test-full: the pool's files did not start: .*testTmpMB, 9999999 MB" "$T/bout" \
  && grep -qxF -- '-- FAIL .claude/scripts/__tests__/p.test.mjs' "$T/bout" && grep -qxF -- '-- FAIL .claude/scripts/__tests__/q.test.mjs' "$T/bout" \
  || no "with no room for a share (testTmpMB 9999999), the Board pool started or its files did not fail with the reason (exit $rc; pool starts: $(wc -l < "$T/board")): $(cat "$T/bout")"
# A share of 1 MB, and a Board pool that writes two files of 600 KB in its temp folder once it has started (POOL_FILL),
# then waits 30 s before it reads a file: the guard of its share stops the running pool before it reads one, and fails
# the pool's files with the reason. Bugs it catches: the pool's files ran outside the share's guard once they had room
# to start (no share_run), so a pool past its share passed; and no live guard (share_guard) stopped the pool, so it ran
# on past its share and only the size check once it ended failed it.
mkdir -p "$T/one/conveyor" && echo '{"testTmpMB": 1}' > "$T/one/conveyor/host.json" && read_before=$(wc -l < "$T/board.files")
(cd "$B" && unset CONVEYOR_TEST_SLOT CONVEYOR_CARD CONVEYOR_TEST_WHOLE CONVEYOR_SUITE_POOL CONVEYOR_SUITE_POOLFILES \
  && POOL_FILL=1 XDG_CONFIG_HOME=$T/one timeout "$(loadlimit 60)" bash .conveyor/test-full.sh) > "$T/bout" 2>&1; rc=$?
[ $rc = 1 ] && [ -s "$T/board" ] && [ "$(wc -l < "$T/board.files")" = "$read_before" ] \
  && grep -qE "^test-full: the pool's files wrote [0-9]+ KB in its temp folder, and its share of the space under .* is 1024 KB \\(the host file's testTmpMB, 1 MB\\): it fails\$" "$T/bout" \
  || no "a running Board pool that wrote 1,200 KB in its temp folder past its share of 1 MB was not stopped before it read a file, or did not fail with the reason (exit $rc; 124: nothing stopped it; pool starts: $(wc -l < "$T/board"); files it read: $(($(wc -l < "$T/board.files") - read_before))): $(cat "$T/bout")"
[ "$fails" = 0 ] && echo "ok - files named for a pool command run on its persistent workers, each printed as a file run alone"
exit $fails

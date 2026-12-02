#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the engine's own runner's per-file report (../conveyor.test.sh --per-file-report <case file>...): the
# cases of the files it is given run in one pool, and each file is reported as its last case ends, as a run of that
# file alone is (`== <file>`, its output, `TESTRUN sec`, `-- ok|FAIL <file>`); and the full suite's
# (.conveyor/test-full.sh) run of its engine case files in one such run.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bug it catches: the runner had no per-file mode, so a pool of area files ran each file in a runner of its own (or
# took --per-file-report for a case name, exit 2). The runner, run with --per-file-report on three of four fixture
# case files (a.test.sh named twice) and three test slots, sources each named file once and runs no case of the
# fourth; it prints for each file, as named, one block: `== <file>`, the output of each of its cases and no other's, a
# `TESTRUN sec<TAB><file><TAB><seconds><TAB><CPU seconds>` line and `-- ok <file>`, or `-- FAIL <file>` for c.test.sh,
# whose case fails; the run's log names each case in cases/. A path that is not a case file is refused, named.
# The real runner on fixture files: the mode is the runner's own top level, which no direct call reaches.
t_perfilereport() {
  local d=$T/$CASE s f rc got want
  s=$d/src; mkdir -p "$s/tests" "$d/log" || fail "the fixture could not be made"
  export XDG_CONFIG_HOME=$d/config PFRT_DIR=$d
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo "{\"testSlots\": 3, \"testSlotsDir\": \"$d/slots\"}" > "$XDG_CONFIG_HOME/conveyor/host.json"
  # The engine as it is, with only the four fixture case files in its tests/ (and the files lib.sh sources from tests/
  # and the stub CLIs its setup copies).
  for f in "$SRC"/*; do [ "${f##*/}" = tests ] || ln -s "$f" "$s/"; done
  ln -s "$SRC/tests/lib.sh" "$SRC/tests/wait.sh" "$SRC/tests/zygcall.sh" "$SRC/tests/casemarks.sh" "$SRC/tests/zygote.sh" "$SRC/tests/ckpt.sh" "$SRC/tests/stubs" "$s/tests/"
  printf '%s\n' '# timeout: 60' 'echo x >> "$PFRT_DIR/a.sourced"' 't_fxa1() { echo "a1 says"; }' 't_fxa2() { echo "a2 says"; }' > "$s/tests/a.test.sh"
  printf '%s\n' '# timeout: 60' 't_fxb1() { echo "b1 says"; }' > "$s/tests/b.test.sh"
  printf '%s\n' '# timeout: 60' 't_fxc1() { fail "c1 broke"; }' > "$s/tests/c.test.sh"
  printf '%s\n' '# timeout: 60' 't_fxd1() { : > "$PFRT_DIR/d.ran"; }' > "$s/tests/d.test.sh"
  ( cd "$s" && CONVEYOR_TEST_LOG=$d/log timeout "$(loadlimit 60)" bash conveyor.test.sh --per-file-report tests/a.test.sh tests/b.test.sh tests/c.test.sh tests/a.test.sh ) > "$d/out" 2>&1; rc=$?
  [ $rc = 1 ] || fail "--per-file-report on a.test.sh b.test.sh c.test.sh a.test.sh, with c's case failing, did not exit 1 (exit $rc): $(cat "$d/out")"
  [ "$(grep -c . "$d/a.sourced" 2>/dev/null)" = 1 ] || fail "--per-file-report with a.test.sh named twice did not source it once ($(grep -c . "$d/a.sourced" 2>/dev/null) times): $(cat "$d/out")"
  [ ! -e "$d/d.ran" ] && ! grep -q 'd\.test\.sh\|fxd1' "$d/out" || fail "--per-file-report on a, b and c ran the unnamed d.test.sh: $(cat "$d/out")"
  # Each file's block, from its `== <file>` line to its end line, with the seconds made a mark: in any order, but whole.
  got=$(awk '/^== / { f = substr($0, 4); b = $0; next } f != "" { b = b "|" $0 } /^-- (ok|FAIL) / { print b; f = "" }' "$d/out" \
    | sed -E 's/\t[0-9]+\.[0-9]\t[0-9]+\.[0-9]\|/\tS\tC|/; s/\t/>/g' | sort)
  want="== tests/a.test.sh|a1 says|ok fxa1|a2 says|ok fxa2|TESTRUN sec>tests/a.test.sh>S>C|-- ok tests/a.test.sh
== tests/b.test.sh|b1 says|ok fxb1|TESTRUN sec>tests/b.test.sh>S>C|-- ok tests/b.test.sh
== tests/c.test.sh|FAIL [fxc1]: c1 broke|TESTRUN sec>tests/c.test.sh>S>C|-- FAIL tests/c.test.sh"
  [ "$got" = "$want" ] || fail "--per-file-report on a.test.sh b.test.sh c.test.sh a.test.sh did not report each file once, whole, as it was named; got:
$got
the output: $(cat "$d/out")"
  got=$(cd "$d/log/cases" && find . -type f | sort | tr '\n' ' ')
  [ "$got" = './failed/fxc1 ./ok/fxa1 ./ok/fxa2 ./ok/fxb1 ' ] || fail "--per-file-report on a, b and c did not name each case in the log's cases/: $got"
  ( cd "$s" && timeout "$(loadlimit 60)" bash conveyor.test.sh --per-file-report tests/b.test.sh lib.sh ) > "$d/bad" 2>&1; rc=$?
  [ $rc = 2 ] && grep -q "^--per-file-report lib.sh: not a case file of " "$d/bad" && ! grep -q '^ok fxb1' "$d/bad" \
    || fail "--per-file-report tests/b.test.sh lib.sh, lib.sh no case file, was not refused with exit 2 naming it (exit $rc): $(cat "$d/bad")"
}

# Bug it catches: the full suite (.conveyor/test-full.sh) ran each engine case file in a process of its own, a runner's
# setup a file. It now runs them all in one `conveyor/conveyor.test.sh --per-file-report` run, and its output, totals
# and run log stay as they were: `TESTRUN cases=` of every case and the other file, `TESTRUN files=` of every file,
# each case file's `== <file>`, `TESTRUN sec` and `-- ok|FAIL <file>` once and the runner's own count left out, and
# each file by its result in test-full.log. Each case file notes its runner's process when it is sourced: one process
# for the three. A run of failed cases alone (CONVEYOR_TEST_RERUN) still runs a named case by itself, and a case file
# whose `fail` line names no case whole, in the batch. Serial mode (t_perfilesuite) and parallel mode
# (t_perfilesuitepar), whose files each run in a worker and are printed and logged once it ends (reap), alike.
# The real suite and runner on a fixture checkout: the batch is the suite's top level, which no direct call reaches.
# pfs_fixture <dir> <slots>: the fixture checkout, <dir>/repo, with the real suite, the engine, three case files (c's
# second case fails) and one other test file; each notes in <dir> that it ran. The host has <slots> test slots, and
# c's cases are the slowest (conveyor.slowest): on one slot the runner ends c before a and b, not in the suite's order.
pfs_fixture() {
  local d=$1 r=$1/repo f
  mkdir -p "$r/conveyor/tests" "$r/.conveyor" "$r/lib" "$d/log" || fail "the fixture could not be made"
  export XDG_CONFIG_HOME=$d/config PFRT_DIR=$d
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo "{\"testSlots\": $2, \"testSlotsDir\": \"$d/slots\", \"testTmpMB\": 256}" > "$XDG_CONFIG_HOME/conveyor/host.json"
  cp "$SRC/../.conveyor/test-full.sh" "$SRC/../.conveyor/test-share.sh" "$r/.conveyor/" || fail "the suite could not be copied"
  # The engine as it is, with only the fixture case files in its tests/ (and the files lib.sh sources from tests/ and
  # the stub CLIs its setup copies), and no test file of its own but the runner, which the suite would run.
  for f in "$SRC"/*; do case ${f##*/} in conveyor.test.sh) ln -s "$f" "$r/conveyor/" ;; tests | *.test.sh | conveyor.slowest) ;; *) ln -s "$f" "$r/conveyor/" ;; esac; done
  printf '%s\n' 'fxc1 9' 'fxc2 8' > "$r/conveyor/conveyor.slowest"
  ln -s "$SRC/tests/lib.sh" "$SRC/tests/wait.sh" "$SRC/tests/zygcall.sh" "$SRC/tests/casemarks.sh" "$SRC/tests/zygote.sh" "$SRC/tests/ckpt.sh" "$SRC/tests/stubs" "$r/conveyor/tests/"
  for f in a b c; do
    printf '%s\n' '# timeout: 60' "echo \"$f \$\$\" >> \"\$PFRT_DIR/sourced\"" "t_fx${f}1() { echo \"$f says\"; }" > "$r/conveyor/tests/$f.test.sh"
  done
  echo 't_fxc2() { fail "c2 broke"; }' >> "$r/conveyor/tests/c.test.sh"
  echo 'echo other >> "$PFRT_DIR/other"' > "$r/lib/fxo.test.sh"
  git -C "$r" init -q && git -C "$r" add -A && git -C "$r" -c user.name=t -c user.email=t@example.com commit -qm init || fail "the fixture repo could not be made"
}
# One whole run of the fixture's suite in <mode>, with a test log folder, and its checks. The run holds no slot of
# this case's (CONVEYOR_TEST_SLOT and the rest unset), as the test step's run of the suite holds none.
pfs_whole() { # <dir> <mode>
  local d=$1 r=$1/repo rc got want
  ( cd "$r" && unset CONVEYOR_TEST_SLOT CONVEYOR_CARD CONVEYOR_TEST_WHOLE CONVEYOR_TEST_POOL \
    && CONVEYOR_SUITE_MODE=$2 CONVEYOR_TEST_LOG=$d/log timeout "$(loadlimit 90)" bash .conveyor/test-full.sh ) > "$d/out" 2>&1; rc=$?
  [ $rc = 1 ] || fail "the $2 suite with c.test.sh's case failing did not exit 1 (exit $rc): $(cat "$d/out")"
  got=$(cut -d' ' -f2 "$d/sourced" 2>/dev/null | sort -u | wc -l)
  [ "$(cut -d' ' -f1 "$d/sourced" 2>/dev/null | sort | tr '\n' ' ')" = 'a b c ' ] && [ "$got" = 1 ] \
    || fail "the suite did not source each engine case file once, all in one runner process: $(cat "$d/sourced" 2>&1) $(cat "$d/out")"
  [ "$(cat "$d/other" 2>&1)" = other ] || fail "the suite did not run lib/fxo.test.sh once: $(cat "$d/other" 2>&1)"
  [ "$(head -2 "$d/out" | tr '\n' ' ')" = 'TESTRUN cases=5 TESTRUN files=4 ' ] && [ "$(grep -c '^TESTRUN cases=' "$d/out")" = 1 ] \
    || fail "the suite's totals are not of its 4 cases and 1 other file, once: $(grep TESTRUN "$d/out")"
  got=$(grep -E '^(== |-- (ok|FAIL) |TESTRUN sec)' "$d/out" | sed -E 's/\t[0-9]+\.[0-9]\t[0-9]+\.[0-9]$/\tS\tC/; s/\t/>/g' | sort)
  want=$(printf '%s\n' '-- FAIL conveyor/tests/c.test.sh' '-- ok conveyor/tests/a.test.sh' '-- ok conveyor/tests/b.test.sh' '-- ok lib/fxo.test.sh' \
    '== conveyor/tests/a.test.sh' '== conveyor/tests/b.test.sh' '== conveyor/tests/c.test.sh' '== lib/fxo.test.sh' \
    'TESTRUN sec>conveyor/tests/a.test.sh>S>C' 'TESTRUN sec>conveyor/tests/b.test.sh>S>C' 'TESTRUN sec>conveyor/tests/c.test.sh>S>C' 'TESTRUN sec>lib/fxo.test.sh>S>C' | sort)
  [ "$got" = "$want" ] || fail "the suite did not print each file's lines once; got:
$got
the output: $(cat "$d/out")"
  got=$(grep -v '^TESTRUN' "$d/log/test-full.log" 2>&1 | sort | tr '\n' ' ')
  [ "$got" = '-- FAIL conveyor/tests/c.test.sh -- ok conveyor/tests/a.test.sh -- ok conveyor/tests/b.test.sh -- ok lib/fxo.test.sh == conveyor/tests/a.test.sh == conveyor/tests/b.test.sh == conveyor/tests/c.test.sh == lib/fxo.test.sh ' ] \
    || fail "the suite's run log does not name each file by its result: $got"
  # Bug it catches: the run log named the batch's files in the suite's order, not the order the runner printed them, so
  # testfails() gave a failed case's line to the file printed before it. The log's files are in the output's order.
  got=$(grep -v '^TESTRUN' "$d/log/test-full.log" 2>&1 | grep -o 'conveyor/tests/.*' | uniq | tr '\n' ' ')
  want=$(grep -E '^(== |-- (ok|FAIL) )' "$d/out" | grep -o 'conveyor/tests/.*' | uniq | tr '\n' ' ')
  [ "$got" = "$want" ] || fail "the $2 suite's run log does not name the engine case files in the order it printed them: log $got, output $want"
  got=$(cd "$d/log/cases" && find . -type f | sort | tr '\n' ' ')
  [ "$got" = './failed/fxc2 ./ok/fxa1 ./ok/fxb1 ./ok/fxc1 ./ok/lib:fxo.test.sh ' ] || fail "the suite's log does not name each case, and the other file, by its result: $got"
}
t_perfilesuitepar() {
  pfs_fixture "$T/$CASE" 3
  pfs_whole "$T/$CASE" parallel
}
t_perfilesuite() {
  local d=$T/$CASE r=$T/$CASE/repo got
  pfs_fixture "$d" 1
  pfs_whole "$d" serial
  # On one slot, c's cases (the slowest) run first: the runner prints c before a and b, so the log order check above
  # sees an order that is not the suite's.
  [ "$(grep -m1 -o '^== conveyor/tests/.*' "$d/out")" = '== conveyor/tests/c.test.sh' ] \
    || fail "on one slot the runner did not print c.test.sh first, so the run log's order was not checked: $(cat "$d/out")"
  # Bug it catches: the batch ran every engine case file, not only those CONVEYOR_SUITE_FILES lists.
  rm -f "$d/sourced" "$d/other"; printf '%s\n' conveyor/tests/b.test.sh lib/fxo.test.sh > "$d/files"
  ( cd "$r" && CONVEYOR_SUITE_FILES=$d/files timeout "$(loadlimit 90)" bash .conveyor/test-full.sh ) > "$d/some" 2>&1
  [ "$(cut -d' ' -f1 "$d/sourced" 2>/dev/null | tr '\n' ' ')" = 'b ' ] && [ "$(cat "$d/other" 2>&1)" = other ] \
    && grep -qx 'TESTRUN files=2' "$d/some" && grep -qx -- '-- ok conveyor/tests/b.test.sh' "$d/some" \
    || fail "a run of CONVEYOR_SUITE_FILES (b.test.sh and lib/fxo.test.sh) did not run those two files alone: $(cat "$d/sourced" 2>&1) $(cat "$d/some")"
  # The run of failed cases alone: b's case by itself (CONVEYOR_SHELL_TEST_CASE), c whole in the batch, a not at all.
  rm -f "$d/sourced"; printf 'fail\tconveyor/tests/b.test.sh\tfxb1\nfail\tconveyor/tests/c.test.sh\n' > "$d/rerun"
  ( cd "$r" && CONVEYOR_TEST_RERUN=$d/rerun timeout "$(loadlimit 90)" bash .conveyor/test-full.sh ) > "$d/again" 2>&1
  got=$(grep -E '^(ok|FAIL \[)' "$d/again" | sed 's/^FAIL \[\([a-z0-9]*\)\].*/FAIL \1/' | sort | tr '\n' ' ')
  [ "$got" = 'FAIL fxc2 ok fxb1 ok fxc1 ' ] && grep -qx -- '-- FAIL conveyor/tests/c.test.sh' "$d/again" && grep -qx 'TESTRUN files=2' "$d/again" \
    && [ "$(cut -d' ' -f1 "$d/sourced" 2>/dev/null | sort | tr '\n' ' ')" = 'b c ' ] \
    || fail "a run alone of b's fxb1 and of c whole did not run those cases alone: $got $(cat "$d/again")"
}

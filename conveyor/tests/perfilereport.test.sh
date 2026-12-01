#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the engine's own runner's per-file report (../conveyor.test.sh --per-file-report <case file>...): the
# cases of the files it is given run in one pool, and each file is reported as its last case ends, as a run of that
# file alone is (`== <file>`, its output, `TESTRUN sec`, `-- ok|FAIL <file>`).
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
  # The engine as it is, with only the four fixture case files in its tests/ (and the stub CLIs lib.sh's setup copies).
  for f in "$SRC"/*; do [ "${f##*/}" = tests ] || ln -s "$f" "$s/"; done
  ln -s "$SRC/tests/lib.sh" "$SRC/tests/wait.sh" "$SRC/tests/stubs" "$s/tests/"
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

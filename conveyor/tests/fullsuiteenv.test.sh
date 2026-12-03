#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the mode and the most files at once that the Board's full test run (fullrun(), lib/fulltest.sh) tells
# its test command, from the control record's suiteMode and suiteAtOnce, as release-prep tells its suite.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fulltest.sh"

# The helpers are named fse*: every case file is sourced into one shell, so a name another file uses would replace its.
# fserun <out> <control record> [<VAR=value> ...]: one fullrun() of main's commit with the control record given, the
# caller's environment the assignments given (with no CONVEYOR_SUITE_* of the runner's own); the stand-in full test
# command (the pack's test.full), run by the real tests(), writes the two variables it sees to <out>, "none" for one unset.
fserun() {
  local out=$1 rec=$2 a
  shift 2
  tune --arg c "echo \"\${CONVEYOR_SUITE_MODE-none} \${CONVEYOR_SUITE_AT_ONCE-none}\" > '$out'; echo '-- ok a.test.sh'" '.test.full = $c' || fail "the pack's test.full could not be set"
  ( unset CONVEYOR_SUITE_MODE CONVEYOR_SUITE_AT_ONCE; for a in "$@"; do export "${a?}"; done
    export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; cd "$R" && . "$SRC/conveyor.sh" state-dir > /dev/null \
      && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names || exit 1
    mkdir -p "$CARDS/fulltest" && printf '%s\n' "$rec" > "$CONTROL" || exit 1 # the folder fulltest() makes before it calls fullrun()
    deps() { :; }; slot_pool() { :; }; suitereuse() { return 1; }; suitekeep() { return 1; }
    fullrun run "$(git rev-parse HEAD)" 'test.full' '' ) > "$out.run" 2>&1
}

# Bug caught (#2708): fullrun() read suiteAtOnce only for its slot budget and told the test command neither the mode
# nor the count, so .conveyor/test-full.sh ran its files one at a time with the record at parallel, 8 at once.
t_fullsuiteenv() {
  setup '[]'; mkdir -p "$T/$CASE"
  fserun "$T/$CASE/env" '{"suiteMode": "parallel", "suiteAtOnce": 3}'
  [ "$(cat "$T/$CASE/env" 2>&1)" = 'parallel 3' ] \
    || fail "with the record at parallel, 3 at once, the full test command saw '$(cat "$T/$CASE/env" 2>&1)', not 'parallel 3': $(ftl .) $(tail -c 300 "$T/$CASE/env.run")"
}

# Bug caught (#2708): a record that names no suiteMode must still give the command serial (its default), never an
# empty or a stale mode; and a caller's own CONVEYOR_SUITE_MODE and CONVEYOR_SUITE_AT_ONCE (a run started by hand with
# them) are kept over the record's, so the run runs as asked.
t_fullsuiteenvkept() {
  setup '[]'; mkdir -p "$T/$CASE"
  fserun "$T/$CASE/none" '{}'
  [ "$(cat "$T/$CASE/none" 2>&1)" = 'serial 2' ] \
    || fail "with no suiteMode in the record (the record {}), the full test command saw '$(cat "$T/$CASE/none" 2>&1)', not 'serial 2': $(ftl .) $(tail -c 300 "$T/$CASE/none.run")"
  fserun "$T/$CASE/own" '{"suiteMode": "parallel", "suiteAtOnce": 3}' CONVEYOR_SUITE_MODE=serial CONVEYOR_SUITE_AT_ONCE=5
  [ "$(cat "$T/$CASE/own" 2>&1)" = 'serial 5' ] \
    || fail "with the caller's CONVEYOR_SUITE_MODE=serial CONVEYOR_SUITE_AT_ONCE=5 and the record at parallel, 3, the full test command saw '$(cat "$T/$CASE/own" 2>&1)', not 'serial 5': $(ftl .) $(tail -c 300 "$T/$CASE/own.run")"
}

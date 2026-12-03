#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the mode and the most files at once that the Board's full test run (fullrun(), lib/fulltest.sh) tells
# its test command, from the control record's suiteMode and suiteAtOnce, as release-prep tells its suite; and the
# time limit of its first pass, sized from the last whole run on record (fulllimit(), lib/fulllimit.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fulltest.sh"

# The helpers are named fse*: every case file is sourced into one shell, so a name another file uses would replace its.
# fserun <out> <control record> [<VAR=value> ...]: one fullrun() of main's commit with the control record given, the
# caller's environment the assignments given (with no CONVEYOR_SUITE_* of the runner's own); the stand-in full test
# command (the pack's test.full), run by the real tests(), writes the two variables it sees to <out>, "none" for one unset,
# and the run's limit (testonce()'s <worktree>.limit, in the folder above the worktree it runs in) to <out>.limit; it
# exits CONVEYOR_FSE_EXIT, 0 when unset (124: as timeout ends a run stopped at its limit).
fserun() {
  local out=$1 rec=$2 a
  shift 2
  tune --arg c "echo \"\${CONVEYOR_SUITE_MODE-none} \${CONVEYOR_SUITE_AT_ONCE-none}\" > '$out'; cat \"../\${PWD##*/}.limit\" > '$out.limit'; echo '-- ok a.test.sh'; exit \${CONVEYOR_FSE_EXIT:-0}" '.test.full = $c' || fail "the pack's test.full could not be set"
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

# Bug caught (#2719): the full test's first pass ran under the card's testTimeout (3,600 s), so a suite of more than an
# hour was stopped with about 2,250 cases unrun. With a whole run of 5,000 s on record, the real fullrun() must give
# its test command 10,000 s, whatever the card's TEST_TIMEOUT. (The load factor is held at 1: testonce() scales it.)
t_fulllimitrun() {
  setup '[]'; mkdir -p "$T/$CASE" "$ST"
  printf '%s\n' '{"how": "full", "sha": "abc", "wall": 5000, "files": {}}' > "$ST/suiteruns.jsonl"
  fserun "$T/$CASE/env" '{}' TEST_TIMEOUT=3600 CONVEYOR_LOAD_FACTOR=1
  [ "$(cat "$T/$CASE/env.limit" 2>&1)" = 10000 ] \
    || fail "with a whole run of 5000 s on record and TEST_TIMEOUT=3600, the full test's first pass had the limit '$(cat "$T/$CASE/env.limit" 2>&1)', not 10000: $(tail -c 300 "$T/$CASE/env.run")"
  # The pass that ended normally is recorded as a whole run, with its wall: the next pass's limit is sized from it.
  [ "$(jq -sc 'map([.how, (.wall | type)])' "$ST/suiteruns.jsonl" 2>&1)" = '[["full","number"],["full","number"]]' ] \
    || fail "a full test pass that ended normally was not recorded with its wall: $(cat "$ST/suiteruns.jsonl" 2>&1)"
}

# Bug caught (#2719 review): a pass stopped at its time limit (exit 124, cases unrun) was recorded with its wall, the
# limit's seconds, as a whole run, so the next pass's limit was 2 times that cut time, not the 14,400 s with no whole
# run on record. The real fullrun() runs a stand-in suite that exits as timeout does: its record has wall null, and
# the next limit is still 14,400 s.
t_fulllimitcut() {
  setup '[]'; mkdir -p "$T/$CASE" "$ST" && . "$SRC/lib/fulllimit.sh" || fail "the fixture could not be made"
  fserun "$T/$CASE/env" '{}' CONVEYOR_FSE_EXIT=124 CONVEYOR_LOAD_FACTOR=1
  [ "$(jq -sc 'map([.how, .wall])' "$ST/suiteruns.jsonl" 2>&1)" = '[["full",null]]' ] \
    || fail "a full test pass whose suite command exited 124 was recorded with a wall: $(cat "$ST/suiteruns.jsonl" 2>&1) $(tail -c 300 "$T/$CASE/env.run")"
  [ "$(SUITERUNS=$ST/suiteruns.jsonl fulllimit)" = 14400 ] || fail "after a pass stopped at its limit, the next limit is $(SUITERUNS=$ST/suiteruns.jsonl fulllimit), not 14400"
}

# Bug caught (#2719): fulllimit() must read only the last whole run's wall (a run of some files has wall null), keep
# at least 3,600 s, and give 14,400 s with no whole run on record: no file, an empty one, or no line it can read.
t_fulllimit() {
  local d=$T/$CASE
  mkdir -p "$d" && . "$SRC/lib/fulllimit.sh" || fail "the fixture could not be made"
  local SUITERUNS=$d/runs
  fslim() { # <name> <expected> [<line>...]: fulllimit() with the runs file of those lines (none: no file)
    local n=$1 want=$2 got; shift 2
    rm -f "$SUITERUNS"; [ "$n" = none ] || printf '%s\n' "$@" > "$SUITERUNS"
    [ "$n" != empty ] || : > "$SUITERUNS"
    got=$(fulllimit)
    [ "$got" = "$want" ] || fail "fulllimit() with the runs file '$n' ($(tr '\n' ' ' < "$SUITERUNS" 2>&1)) gave '$got', not $want"
  }
  fslim none 14400
  fslim empty 14400
  fslim one 10000 '{"wall": 5000}'
  fslim many 10000 '{"wall": 900}' '{"wall": 5000}' '{"wall": null}' 'not json' '{"wall": 12.5}' '{"wall": "7000"}' '[1]'
  fslim short 3600 '{"wall": 1000}'
  fslim nowall 14400 '{"wall": null}' '{"how": "full"}'
  unset -f fslim
  # Bug caught (#2719 review): a run stopped at its limit (124) or by a signal (143) must record no wall; one that ended
  # by itself, passed (0) or failed (1), records its seconds.
  local e got
  for e in 0:10 1:10 124: 143:; do
    got=$(fullwall $((EPOCHSECONDS - 10)) "${e%%:*}")
    [ "$got" = "${e#*:}" ] || fail "fullwall() of a run 10 s long that exited ${e%%:*} gave '$got', not '${e#*:}'"
  done
}

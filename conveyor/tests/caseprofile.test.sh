#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fulltest.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/packrunners.sh"

# A missing CPU measurement must not change the legacy record or turn into a zero.
t_casecpuformat() {
  local old='{"file":"a","case":"one","result":"ok","sec":0.000001}'
  [ "$(caserec a one ok 1)" = "$old" ] || fail "four arguments changed the case record"
  [ "$(caserec a one ok 1 bad)" = "$old" ] || fail "invalid CPU became a measurement"
  [ "$(caserec a one ok 1 1008)" = "${old%\}},\"cpu\":1.008}" ] || fail "CPU milliseconds were not converted to seconds"
}

# The Board's CPU wrapper must start the real runner or the profile loses CPU times and slowest-first case order.
t_caseprofilecpu() {
  setup '[]'
  local f=conveyor/tests/sample.test.sh out
  ftengine "$R" || fail "could not prepare the case runner"
  packcopy .conveyor/test-file.sh
  tune --arg cmd "$(. "$SRC/lib/testfiles.sh" && cputwrap '"$CONVEYOR_TEST_FILE"' 'bash .conveyor/test-file.sh')" '.test.fileCommand = $cmd'
  printf '%s\n' '[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_FILE=$0 exec bash conveyor/conveyor.test.sh' \
    't_fast() { :; }' 't_slow() { jq -n "range(100000)" >/dev/null; }' > "$R/$f"
  out=$(cd "$R" && unset CONVEYOR_TEST_TIME && bash "$SRC/tools/caseprofile.sh" "$f") || fail "profile failed for $f: $out"
  jq -e --arg f "$f" --arg sha "$(ftmain)" '
    .file == $f and .sha == $sha and .wallSec > 0 and (.fileSec | type == "number") and (.fileCpu | type == "number")
    and .confidence == "per-case" and .caseCount == 2 and ([.cases[].case] | sort == ["fast","slow"])
    and .cases[0].sec >= .cases[1].sec and all(.cases[]; .result == "ok" and (.sec | type == "number")
      and (.cpu | type == "number"))' <<<"$out" >/dev/null || fail "missing or unsorted case times: $out"
}

# A bare KeyError leaves the user without the pack path and the missing setting.
t_caseprofilemissingcommand() {
  setup '[]'
  local out
  tune 'del(.test.fileCommand)'
  if out=$(cd "$R" && bash "$SRC/tools/caseprofile.sh" a.txt 2>&1); then
    fail "profile ran without test.fileCommand"
  fi
  [[ $out == *test.fileCommand* && $out == *.conveyor/project.json* ]] || fail "unclear missing command error: $out"
}

# A runner in a one-slot pool waits on itself if Python passes the number but closes its lock.
t_caseprofileslot() {
  setup '[]'
  tune --arg cmd 'flock -n "${CONVEYOR_TEST_SLOT%%.*}" && test -f' '.test.fileCommand = $cmd'
  ( cd "$R" && exec {fd}>>"$STUB/slot" && flock "$fd" &&
    CONVEYOR_TEST_SLOT=$fd.t bash "$SRC/tools/caseprofile.sh" a.txt ) >/dev/null ||
    fail "caseprofile closed the home slot before test.fileCommand"
}

# A custom command with no records must not acquire synthetic cases or lose its file times.
t_caseprofilefileonly() {
  setup '[]'
  local out
  tune --arg cmd 'printf "TESTRUN sec\t%s\t9.5\t3.2\n"' '.test.fileCommand = $cmd'
  out=$(cd "$R" && bash "$SRC/tools/caseprofile.sh" a.txt) || fail "profile failed for a.txt: $out"
  jq -e '.confidence == "file-only" and .caseCount == 0 and .cases == [] and .fileSec == 9.5 and .fileCpu == 3.2' \
    <<<"$out" >/dev/null || fail "wrong profile without case records: $out"
}

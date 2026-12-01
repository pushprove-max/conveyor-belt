#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the engine's own runner's part in how far a running test run has got (../conveyor.test.sh, lib.sh
# run_case). Its own file, apart from testcount.test.sh's live record and snapshot cases: together they were over the
# test step's CPU budget for one file.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/gitfence.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# The engine's own runner gives the loop its count: run on two chosen cases (the probes below, one made to fail) in a
# loop's test log folder, it prints `TESTRUN cases=2` and names each case as it ends, in cases/ok or cases/failed, with
# no running mark left. A runner that printed no count left its card's track.tests null; one that wrote no records
# counted 0 done for ever.
t_testcountrunner() {
  local d=$T/$CASE
  export XDG_CONFIG_HOME=$d/config
  mkdir -p "$d/log" "$XDG_CONFIG_HOME/conveyor" && echo "{\"testSlots\": 2, \"testSlotsDir\": \"$d/slots\"}" > "$XDG_CONFIG_HOME/conveyor/host.json"
  CONVEYOR_TESTCOUNT_PROBE=1 CONVEYOR_TEST_LOG=$d/log CONVEYOR_SHELL_TEST_CASE='testcountok testcountbad' timeout "$(loadlimit 120)" bash "$SRC/conveyor.test.sh" > "$d/run.out" 2>&1 \
    && fail "a run with a failing case passed: $(cat "$d/run.out")"
  grep -qx 'TESTRUN cases=2' "$d/run.out" || fail "the runner did not print its case count: $(cat "$d/run.out")"
  [ "$(cd "$d/log/cases" && find . -type f | sort | tr '\n' ' ')" = './failed/testcountbad ./ok/testcountok ' ] \
    || fail "the cases ended are not named as passed and failed: $(cd "$d/log/cases" && find . | sort | tr '\n' ' ')"
}
# The probes the case above runs: they pass in any other run.
t_testcountok() { :; }
t_testcountbad() { [ -z "${CONVEYOR_TESTCOUNT_PROBE:-}" ] || fail "made to fail, for testcountrunner"; }

# A case that runs a case of its own (run_case, as t_machineleft does, its inner case made to fail) is one case of a
# loop's test run: the inner one was named in the run's records too, one more done and failed than were selected. A
# case run as the runner runs each (run_case, with the loop's test log folder), whose own inner case fails, is named
# alone, as passed. Apart from t_testcountrunner, whose runner ran it as a probe: the inner case's keeper made that
# run the file's longest.
# Bug it catches (#1629, review): the inner case's keeper made the run's failed mark (CASE_RED, case_keep) that the
# outer case's keeper was given, so a card's run of files that stops at its first failure stopped on a case that passed.
t_testcountinner() {
  local d=$T/$CASE
  mkdir -p "$d/log"
  t_testcount_outer() { # no case of the runner's (no t_ name has a _), nor is the one it runs
    mkdir -p "$T/testcountinner/in"; ( T=$T/testcountinner/in; CASE=testcount_inner; run_case ) > /dev/null 2>&1
    [ "$(cat "$T/testcountinner/in/testcount_inner.rc")" = 1 ] || fail "the case inside did not run and fail"
  }
  t_testcount_inner() { exit 1; }
  ( export CONVEYOR_TEST_LOG=$d/log CASE_RED=$d/red; CASE=testcount_outer; run_case ) > "$d/out" 2>&1
  grep -qx 'ok testcount_outer' "$d/out" || fail "the case that ran a case of its own did not pass: $(cat "$d/out")"
  [ "$(cd "$d/log/cases" && find . -type f | sort | tr '\n' ' ')" = './ok/testcount_outer ' ] \
    || fail "a case run inside a case is named in the run's records: $(cd "$d/log/cases" && find . | sort | tr '\n' ' ')"
  [ ! -e "$d/red" ] || fail "the failed inner case made the run's failed mark of the case that passed: $(cat "$d/out")"
}

# A case run as the runner runs each, in a loop's test log folder, writes its record {file, case, result, sec} as one
# valid JSON line, its case's name kept whole though it needs escaping (a quote, a backslash, a tab), and starts no jq
# for it: a jq on the PATH that counts its calls is called by none. The case's name has no t_ function, so it fails.
# Bug it catches: the record was written with a `jq -cn` for each case, one process start more for every case of every
# run; a printf with the strings not escaped wrote a line the loop's reader (testrun.sh testfails()) drops.
t_caserecnojq() {
  local d=$T/$CASE name=$'rec"q\\b\tt' real
  real=$(type -P jq)
  mkdir -p "$d/log" "$d/bin" "$d/t"
  # stub: a jq that counts its calls, then runs the real one, so a call of it is seen and still does its work
  printf '#!/usr/bin/env bash\necho x >> "%s"\nexec "%s" "$@"\n' "$d/jqcalls" "$real" > "$d/bin/jq" && chmod +x "$d/bin/jq"
  ( export CONVEYOR_TEST_LOG=$d/log CASE_RED=$d/red PATH=$d/bin:$PATH CASE_RUNFILE=$'dir\\one".test.sh'; T=$d/t CASE=$name; run_case ) > "$d/out" 2>&1
  [ ! -e "$d/jqcalls" ] || fail "run_case started jq $(wc -l < "$d/jqcalls") time(s) for case $(printf %q "$name"): $(cat "$d/out")"
  [ "$(wc -l < "$d/log/results/$name")" = 1 ] || fail "the record of case $(printf %q "$name") is not one line: $(cat "$d/log/results/$name")"
  jq -e --arg c "$name" --arg f $'dir\\one".test.sh' '.case == $c and .file == $f and .result == "fail" and (.sec | type == "number" and . >= 0) and (keys == ["case", "file", "result", "sec"])' \
    "$d/log/results/$name" > /dev/null || fail "the record of case $(printf %q "$name") is not valid JSON {file, case, result, sec}: $(cat "$d/log/results/$name")"
  # Its odd data, written by caserec() alone: a name with a newline and a control character, no time, a time that is
  # not a number, a whole one, and the ends ok and timeout; each row <case>|<file>|<end>|<microseconds>|<record>.
  local rec got
  for rec in $'a\nb\x01c|f|ok||{"file":"f","case":"a\\nb\\u0001c","result":"ok","sec":0}' \
    'c|f|timeout|1x|{"file":"f","case":"c","result":"fail","sec":0}' \
    'c|f|ok|1234567|{"file":"f","case":"c","result":"ok","sec":1.234567}' '||failed|0|{"file":"","case":"","result":"fail","sec":0}'; do
    IFS='|' read -r -d '' -a got <<<"$rec"; got[4]=${got[4]%$'\n'}
    caserec "${got[1]}" "${got[0]}" "${got[2]}" "${got[3]}" | jq -se --argjson w "${got[4]}" '. == [$w]' > /dev/null \
      || fail "caserec $(printf '%q ' "${got[1]}" "${got[0]}" "${got[2]}" "${got[3]}")wrote $(caserec "${got[1]}" "${got[0]}" "${got[2]}" "${got[3]}"), not ${got[4]}"
  done
}

# Bug (#35): releaserun.test.sh defined reusesetup(), the name of batchreuse.test.sh's fixture. The runner loads every
# case file into one shell, so the later definition replaced the batch one, and four batchreuse cases failed on main.
# tools/fnclash.sh fails on a fixture of two case files that both define helperx(), and names both files and helperx;
# a definition inside a heredoc (a script a case writes) is not one. A file that defines t_twice() twice fails it too:
# the runner ran the second alone and took a run of every case for less than whole (ff95d35c2). The files the runner
# loads pass it.
t_casefnclash() {
  local d=$T/$CASE/fx out
  mkdir -p "$d" || fail "the fixture could not be made"
  printf '%s\n' 'helperx() { :; }' 't_one() { helperx; }' "cat > x <<'EOF'" 'only() { :; }' 'EOF' > "$d/one.test.sh"
  printf '%s\n' 'helperx() { echo two; }' 'only2() { :; }' 'cat > y <<-EOF' 'only() { :; }' '	EOF' 'only2x() { :; }' > "$d/two.test.sh"
  out=$(bash "$SRC/tools/fnclash.sh" "$d/one.test.sh" "$d/two.test.sh" 2>&1); [ $? = 1 ] && [ "$out" = "helperx: one.test.sh two.test.sh" ] \
    || fail "two case files that both define helperx() were not named as a clash: $out"
  printf '%s\n' 't_twice() { :; }' 't_twice() { echo second; }' > "$d/three.test.sh"
  out=$(bash "$SRC/tools/fnclash.sh" "$d/three.test.sh" 2>&1); [ $? = 1 ] && [ "$out" = "t_twice: three.test.sh three.test.sh" ] \
    || fail "a case file that defines t_twice() twice was not named as a clash: $out"
  out=$(bash "$SRC/tools/fnclash.sh" "$SRC/tests/lib.sh" "$SRC"/tests/*.test.sh "$SRC"/tests/helpers/*.sh 2>&1) \
    || fail "a function is defined twice in the files the runner loads (the case files and the helpers they source): $out"
}

# The fixture engine of the two cases below (fxengine()): its tests/ holds the real testcases.test.sh and fx.test.sh,
# an unrelated case file that marks $T/$CASE/other when it is sourced.
# Why the real runner, run whole: which case files it sources is seen only in a run of it, from its first line.
runnerfx() {
  fxengine "$T/$CASE" "t_fxother() { :; }"$'\n'": > '$T/$CASE/other'"
  ln -s "$SRC/tests/testcases.test.sh" "$T/$CASE/src/tests/" || fail "the fixture could not be made"
}
# Bug it catches (#2054): a case file run alone (bash tests/<file>.test.sh, its self-exec line) had the runner source
# every case file of tests/, so the file could call another file's helpers and pass alone, and a whole run of the
# files that define them hid it. Run alone, the file names itself (CONVEYOR_SHELL_TEST_FILE), and the runner sources
# tests/lib.sh and that one file. A value that is not a case file of the runner's tests/ exits 2 and names the value.
t_runnerfileonly() {
  local d=$T/$CASE f out rc
  runnerfx
  for f in "$d/fx.test.sh" "$d/src/tests/lib.sh" "$d/src/tests/none.test.sh" "$d/src/tests/../tests/Fx.test.sh"; do
    out=$(CONVEYOR_SHELL_TEST_FILE=$f timeout "$(loadlimit 60)" bash "$d/src/conveyor.test.sh" 2>&1); rc=$?
    [ "$rc" = 2 ] && [[ $out == *"CONVEYOR_SHELL_TEST_FILE=$f: not a case file of "* ]] \
      || fail "CONVEYOR_SHELL_TEST_FILE=$f did not exit 2 naming it (exit $rc): $out"
  done
  [ ! -e "$d/other" ] || fail "a refused CONVEYOR_SHELL_TEST_FILE still sourced fx.test.sh"
  # fx.test.sh defines tfcasenames too: a self-exec line that named its cases but not its file (no
  # CONVEYOR_SHELL_TEST_FILE) had the runner source each file that defines them, fx.test.sh with it.
  echo 't_tfcasenames() { :; }' >> "$d/src/tests/fx.test.sh" || fail "the fixture could not be made"
  timeout "$(loadlimit 120)" bash "$d/src/tests/testcases.test.sh" > "$d/run.out" 2>&1 \
    || fail "bash tests/testcases.test.sh failed: $(cat "$d/run.out")"
  [ ! -e "$d/other" ] || fail "bash tests/testcases.test.sh sourced fx.test.sh, an unrelated case file: $(cat "$d/run.out")"
  grep -qx 'ok tfcasenames' "$d/run.out" && ! grep -q 'fxother' "$d/run.out" \
    || fail "bash tests/testcases.test.sh did not run its own cases alone: $(cat "$d/run.out")"
}
# Bug it catches (#2054): a run of named cases (conveyor.test.sh <case>, no file named) sourced every case file. It
# sources the files that define the cases named, and still finds the one file that defines each: named cases of two
# files source both.
t_runnercaseonly() {
  local d=$T/$CASE
  runnerfx
  timeout "$(loadlimit 120)" bash "$d/src/conveyor.test.sh" tfcasenames > "$d/run.out" 2>&1 \
    || fail "conveyor.test.sh tfcasenames failed: $(cat "$d/run.out")"
  grep -qx 'ok tfcasenames' "$d/run.out" || fail "conveyor.test.sh tfcasenames did not run the case: $(cat "$d/run.out")"
  [ ! -e "$d/other" ] || fail "conveyor.test.sh tfcasenames sourced fx.test.sh, which does not define it: $(cat "$d/run.out")"
  CONVEYOR_SHELL_TEST_CASE=tfcasenames,fxother timeout "$(loadlimit 120)" bash "$d/src/conveyor.test.sh" > "$d/run2.out" 2>&1 \
    && grep -qx 'ok tfcasenames' "$d/run2.out" && grep -qx 'ok fxother' "$d/run2.out" && [ -e "$d/other" ] \
    || fail "CONVEYOR_SHELL_TEST_CASE=tfcasenames,fxother did not source both files and run both cases: $(cat "$d/run2.out")"
}
# Bug it catches (#2054): a helper's area in the Test step's map (test-changed.sh --map) named only the case files that
# source it, not those that source it through another helper (setupprogress.test.sh reaches helpers/install.sh through
# helpers/setup.sh), so a change to that helper ran none of them. Each case file is followed through the helpers it
# sources, and each helper it reaches must have the file in its area's tests.
t_helperareas() {
  local d=$T/$CASE t h miss seen next
  local src='s|^\. "$(dirname "${BASH_SOURCE\[0\]}")/\(helpers/\)\{0,1\}\([a-z0-9]*\.sh\)"$|\2|p'
  mkdir -p "$d" && (cd "$SRC/.." && bash .conveyor/test-changed.sh --map) > "$d/map.json" || fail "test-changed.sh --map failed"
  # Each case file and each helper it reaches, one pair a line: the helpers a file sources, then theirs, each once.
  for t in "$SRC"/tests/*.test.sh; do
    seen=" "; next=$(sed -n "$src" "$t")
    while [ -n "$next" ]; do
      h=${next%%$'\n'*}; [ "$h" = "$next" ] && next= || next=${next#*$'\n'}
      case $seen in *" $h "*) continue ;; esac
      seen+="$h "; echo "${t##*/} $h"
      next+=$'\n'$(sed -n "$src" "$SRC/tests/helpers/$h"); next=$(grep . <<<"$next")
    done
  done > "$d/pairs"
  [ -s "$d/pairs" ] || fail "no case file sources a helper: the source lines were not read"
  miss=$(jq -rR --slurpfile m "$d/map.json" 'split(" ") as [$t, $h] | "conveyor/tests/helpers/\($h)" as $f
    | [$m[0].areas[] | select(.files | index($f))] as $a
    | if $a == [] then "\($t) -> helpers/\($h): no area names the helper"
      elif any($a[]; .tests == "all" or (.tests // [] | index($t))) then empty
      else "\($t) -> helpers/\($h): not in the helper area'"'"'s tests" end' "$d/pairs")
  [ -z "$miss" ] || fail "test-changed.sh --map: a case file is missing from the area of a helper it reaches: $miss"
}

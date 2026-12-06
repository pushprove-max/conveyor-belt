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
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fileeach.sh"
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

# Bug it catches (#2176): a test file stopped at its `# timeout:` line (fileeach.sh ends the file's whole group) left
# its running cases' marks in <worktree>.testlog/cases/, so testcases() read them as cases still running and the
# loop's health named the card stuck on them long after. A card's run (siderun) of slow.test.sh, whose runner runs the
# fixture case fxsleep, which sleeps past the file's limit: the run times out, fxsleep is named in cases/timedout and
# cases/failed, its mark is gone, and testcases() on the worktree prints []. The fixture engine's runner is run whole
# under the real run of files: only that run shows what a file's timeout leaves of its cases' marks.
t_testcounttimeout() {
  local d=$T/$CASE w=$T/$CASE/wt n=t_ rc got
  sidewt 1
  fxengine "$d" "${n}fxsleep() { sleep 60; }" # sleep: the case runs past its file's time limit
  printf '%s\n' "# timeout: $(loadlimit 5)" "CONVEYOR_SHELL_TEST_CASE=fxsleep exec bash '$d/src/conveyor.test.sh'" > "$w/slow.test.sh"
  SIDELIMIT=60 siderun slow.test.sh > "$d/out" 2>&1; rc=$?
  [ "$rc" = 124 ] || fail "siderun slow.test.sh, its case fxsleep past the file's limit, did not time out (exit $rc): $(cat "$d/out" "$w.test")"
  [ "$(cd "$w.testlog/cases" && find . -type f | sort | tr '\n' ' ')" = './failed/fxsleep ./timedout/fxsleep ' ] \
    || fail "siderun slow.test.sh, stopped at its limit, did not leave fxsleep named timed out and failed alone, with no running mark: $(cd "$w.testlog/cases" && find . | sort | tr '\n' ' ') $(cat "$w.test")"
  got=$(tc_running "$w")
  [ "$got" = '[]' ] || fail "testcases $w, after siderun slow.test.sh was stopped at its limit, printed $got, not []"
}
# What the loop reads as the cases still running in worktree <w>'s test run (session.sh testcases()).
tc_running() { ( . "$SRC/lib/portable.sh"; eval "$(sed -n '/^testcases() {/,/^}/p' "$SRC/lib/session.sh")"; testcases "$1" ); }

# Bug it catches (#2176, review): a case ended by another file's first failure (fileeach.sh fe_halt) was named timed
# out and failed when its running mark went, so the loop's count had one failure more than the run. slow.test.sh's
# fxsleep runs on until bad.test.sh fails once fxsleep has begun, and the fast run stops slow.test.sh: fxsleep is named
# neither, its mark is gone, and testcases() prints []. The stop comes once slow.test.sh's limit second has begun but
# before its timeout (#2176, review): the case still is named neither. The fixture engine's runner is run whole under the real run of
# files: only that run sends the stop a first failure sends to the other file's cases.
t_testcounthalt() {
  local d=$T/$CASE w=$T/$CASE/wt n=t_ rc got
  sidewt 2
  fxengine "$d" "${n}fxsleep() { : > '$d/begun'; sleep 60; }" # sleep: the case runs on until the stop ends it
  echo "{\"testSlots\": 2, \"testSlotsDir\": \"$d/slots\"}" > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the pool of two"
  # Its limit's second (CONVEYOR_TEST_END) already begun, with its timeout (60 s) still to come: the stop comes in
  # that gap, as a first failure can at the end of a file's limit.
  printf '%s\n' '# timeout: 60' "CONVEYOR_TEST_END=\$EPOCHSECONDS CONVEYOR_SHELL_TEST_CASE=fxsleep exec bash '$d/src/conveyor.test.sh'" > "$w/slow.test.sh"
  echo "i=0; while [ ! -e '$d/begun' ] && [ \$i -lt $(loadlimit 400) ]; do i=\$((i + 1)); sleep 0.05; done; echo 'FAIL [bad]: made to fail'; exit 1" > "$w/bad.test.sh" # sleep: bad.test.sh fails once fxsleep has begun
  SIDEFAST=1 SIDELIMIT=60 siderun slow.test.sh bad.test.sh > "$d/out" 2>&1; rc=$?
  [ "$rc" != 0 ] && [ "$(jq -c '.notRun' "$T/$CASE/fails")" = '["slow.test.sh"]' ] \
    || fail "siderun slow.test.sh bad.test.sh, bad.test.sh failed, did not stop slow.test.sh as not run (exit $rc): $(cat "$T/$CASE/fails" "$d/out" "$w.test")"
  [ -z "$(cd "$w.testlog/cases" && find . -type f)" ] \
    || fail "siderun slow.test.sh bad.test.sh, slow.test.sh stopped by bad.test.sh's failure, left fxsleep named or running: $(cd "$w.testlog/cases" && find . | sort | tr '\n' ' ') $(cat "$w.test")"
  got=$(tc_running "$w")
  [ "$got" = '[]' ] || fail "testcases $w, after siderun slow.test.sh bad.test.sh stopped slow.test.sh, printed $got, not []"
}

# Bug it catches (#2176, review): a case whose status was written (case_keep) but whose cleanup still ran when its file's
# limit stopped the file kept its running mark. fxleft passes 1 s before its file's limit (CONVEYOR_TEST_END) and
# leaves a process that ignores TERM, so its cleanup takes 3 s and the limit falls in it: fxleft is named passed, by
# the status it wrote, its mark is gone, and testcases() prints []. The fixture engine's runner is run whole under the
# real run of files: only that run stops a file at its limit.
t_testcountcleanup() {
  local d=$T/$CASE w=$T/$CASE/wt n=t_ rc got
  sidewt 1
  fxengine "$d" "${n}fxleft() { sleep \$((CONVEYOR_TEST_END - EPOCHSECONDS - 1)); ( trap '' TERM; exec sleep 30 ) & }" # sleep: to 1 s before the file's limit, then a leftover that ignores TERM, so the case's cleanup takes 3 s
  printf '%s\n' "# timeout: $(loadlimit 4)" "CONVEYOR_SHELL_TEST_CASE=fxleft exec bash '$d/src/conveyor.test.sh'" > "$w/left.test.sh"
  SIDELIMIT=60 siderun left.test.sh > "$d/out" 2>&1; rc=$?
  [ "$rc" = 124 ] || fail "siderun left.test.sh, its limit in fxleft's cleanup, did not time out (exit $rc): $(cat "$d/out" "$w.test")"
  [ "$(cd "$w.testlog/cases" && find . -type f | sort | tr '\n' ' ')" = './ok/fxleft ' ] \
    || fail "siderun left.test.sh, stopped at its limit in fxleft's cleanup, did not leave fxleft named passed alone, with no running mark: $(cd "$w.testlog/cases" && find . | sort | tr '\n' ' ') $(cat "$w.test")"
  got=$(tc_running "$w")
  [ "$got" = '[]' ] || fail "testcases $w, after siderun left.test.sh was stopped in fxleft's cleanup, printed $got, not []"
}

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
  # Slurped (-s), so the line must hold one JSON value. Bug it catches: `null {...}` on one line passed, as jq -e reads the last value only.
  jq -se --arg c "$name" --arg f $'dir\\one".test.sh' 'length == 1 and (.[0] | type == "object" and .case == $c and .file == $f and .result == "fail" and (.sec | type == "number" and . >= 0) and (keys == ["case", "file", "result", "sec"]))' \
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

# Bug it catches: the scan read only the files the test runner loads, so two engine files that conveyor.sh sources
# into one shell could define one name (commands/retry.sh's again() replaced the again() of lib/donewhen.sh, which
# card.sh calls). tools/fnclash.sh --production names both file:line of a clash across two lib files, also below a
# comment that holds a heredoc sign (such a comment once started a heredoc that hid the rest of its file), and a clash
# of a foreman/ file with no marker (a scan that skipped foreman/ missed it); a *.test.sh and a definition under
# `# fnclash: allow <name>: <why>` are not read; a marker with no name, over no definition, or over a definition of
# another name (it would hide a new clash) exits 2 naming its line. The engine's own files pass it.
t_prodfnclash() {
  local d=$T/$CASE/eng out rc
  mkdir -p "$d/lib" "$d/commands" "$d/foreman" || fail "the fixture could not be made"
  printf '%s\n' '# a << outside quotes' 'dupfn() { :; }' > "$d/lib/a.sh"
  printf '%s\n' 'dupfn() { echo b; }' > "$d/lib/b.sh"
  printf '%s\n' 'dupfn() { :; }' > "$d/lib/b.test.sh"
  printf '%s\n' '# fnclash: allow dupfn: the Foreman runs in a shell of its own' 'dupfn() { :; }' > "$d/foreman/f.sh"
  printf '%s\n' 'fmn() { :; }' > "$d/commands/g.sh"
  printf '%s\n' 'fmn() { :; }' > "$d/foreman/g.sh"
  out=$(bash "$SRC/tools/fnclash.sh" --production "$d" 2>&1); rc=$?
  [ $rc = 1 ] && [ "$out" = "dupfn: $d/lib/a.sh:2 $d/lib/b.sh:1"$'\n'"fmn: $d/commands/g.sh:1 $d/foreman/g.sh:1" ] \
    || fail "dupfn() in lib/a.sh:2 and lib/b.sh:1, and fmn() in commands/g.sh:1 and foreman/g.sh:1, were not named as two clashes of both lines (exit $rc): $out"
  printf '%s\n' '# fnclash: allow it has no name' 'other() { :; }' > "$d/commands/c.sh"
  printf '%s\n' '# fnclash: allow other: it is a variable' 'x=1' > "$d/commands/d.sh"
  printf '%s\n' '# fnclash: allow other: it runs alone' 'fmn() { :; }' > "$d/commands/e.sh"
  out=$(bash "$SRC/tools/fnclash.sh" --production "$d" 2>&1); rc=$?
  [ $rc = 2 ] && [[ $out == *"$d/commands/c.sh:1: not the allow marker"* ]] \
    && [[ $out == *"$d/commands/d.sh:1: the allow marker is not directly above a function definition"* ]] \
    && [[ $out == *"$d/commands/e.sh:1: the allow marker names other, not the function fmn below it"* ]] \
    || fail "a marker with no name (c.sh:1), one over no definition (d.sh:1) and one over another name (e.sh:1) were not refused by line (exit $rc): $out"
  out=$(bash "$SRC/tools/fnclash.sh" --production "$SRC" 2>&1) \
    || fail "a function is defined twice in the engine's lib/, commands/ and foreman/ files: $out"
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
# Also catches: a case file named with a hyphen (antigravity-opt.test.sh) could not run alone, as the runner refused it.
t_runnerfileonly() {
  local d=$T/$CASE f out rc
  runnerfx
  # A name with a hyphen at an end or two together is refused by its name alone: the files exist.
  for f in fx- -fx fx--a; do printf '%s\n' '# timeout: 30' > "$d/src/tests/$f.test.sh" || fail "the fixture could not be made"; done
  for f in "$d/fx.test.sh" "$d/src/tests/lib.sh" "$d/src/tests/none.test.sh" "$d/src/tests/../tests/Fx.test.sh" \
    "$d/src/tests/fx-.test.sh" "$d/src/tests/-fx.test.sh" "$d/src/tests/fx--a.test.sh"; do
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
  # A case file with a hyphen in its name (antigravity-opt.test.sh) run alone: the runner refused the name, exit 2.
  printf '%s\n' '# timeout: 30' "$(sed -n '/^\[ "${BASH_SOURCE\[0\]}" != "\$0" \]/,/exec bash/p' "$SRC/tests/testcases.test.sh")" \
    't_fxhyphen() { :; }' > "$d/src/tests/fx-opt.test.sh" || fail "the fixture could not be made"
  timeout "$(loadlimit 60)" bash "$d/src/tests/fx-opt.test.sh" > "$d/hyphen.out" 2>&1 \
    || fail "bash tests/fx-opt.test.sh failed: $(cat "$d/hyphen.out")"
  grep -qx 'ok fxhyphen' "$d/hyphen.out" && [ ! -e "$d/other" ] \
    || fail "bash tests/fx-opt.test.sh did not run its own case alone: $(cat "$d/hyphen.out")"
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
# sources, and each helper it reaches must have the file in its area's tests. The map check of test-changed.sh
# (mapcheck(), issue 2173) is the one reader of the source lines; .conveyor/test-changed-map.test.sh's p_mchkhelper
# and p_mchkform show it fails on a missing map line and on a form it cannot follow.
t_helperareas() {
  local out miss
  # Why the real script on this checkout: the case is of this tree's own source lines and map, which only the map
  # check reads; a fixture would check a copy of them.
  out=$(cd "$SRC/.." && bash .conveyor/test-changed.sh --check 2>&1)
  grep -q '^coverage map' <<<"$out" || fail "test-changed.sh --check did not run to its end: $out"
  miss=$(grep -E ': sources conveyor/tests/helpers/|: a line that sources a helper in a form' <<<"$out")
  [ -z "$miss" ] || fail "test-changed.sh --check: a case file is missing from the area of a helper it reaches: $miss"
}

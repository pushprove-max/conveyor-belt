#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 180
# Engine cases: the test cache of the full test suite (lib/fullcache.sh fullcached()): with the pack's test.cache
# "manifest", Run full test suite keeps off a file whose kept pass still holds, runs the others under the read-manifest
# tracer and keeps their passes; `full-test --no-cache` runs each file; a spot-checked kept pass that fails warns and
# runs the suite again with no cache. The tracer is Linux and gcc only: on another machine each case returns at once
# (testcachedeps.test.sh t_depsnone checks that the cache is then off). ftended and ftl are fulltest.test.sh's.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fulltest.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaseboard.sh"

# fcsetup: runsetup, with the pack's test.full the committed .conveyor/test-full.sh, test.cache "manifest" and
# test.fullPerFile true. That runner keeps the per-file contract: it skips the files CONVEYOR_SUITE_CACHED lists, and
# with CONVEYOR_DEPS_DIR runs each tracked t/*.test.sh under the tracer, its manifest there. It notes each file it runs
# in $STUB/ran, `traced` after one run under the tracer and `alone` after one of a run of failed cases alone. It runs
# each by bash's full path ($BASH): a bash started by name looks for itself in each PATH folder, and one under the home
# folder is an X line, so no pass would be kept on a machine with such a PATH. A file that fails writes a case mark
# naming it (a line in $CONVEYOR_TEST_LOG/results, case "it"): the judge runs a failed case again only under its known
# file (fullown(), lib/fulllimit.sh).
# t/f1 looks for a path outside the repository (an X line: it is not hermetic), t/f2 fails when FCFAIL is set (an input
# the tracer cannot see), t/f3 reads src/s3.txt, t/f4 reads nothing else. The tracer is built once for the file, in
# $T/depscache, not in the home folder. Then a first Run full test suite, which passes; got: the files it ran (fcagain).
# With file: test.fullPerFile false and test.fileCommand the committed .conveyor/run-one.sh, which notes the file it
# runs in $STUB/ran with `one` (and `traced` with the tracer loaded) and runs it by bash's full path.
fcsetup() { # [file]
  export XDG_CACHE_HOME=$T/depscache
  # A case that sets no testCacheSpotCheck gets 0: the default (5) spot-checks a random kept file, so what such a case
  # sees run would change from one run to the next.
  [ -e "$XDG_CONFIG_HOME/conveyor/host.json" ] || { mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo '{"testCacheSpotCheck": 0}' > "$XDG_CONFIG_HOME/conveyor/host.json"; } || fail "the host file"
  runsetup true
  tune '.test.full = "bash .conveyor/test-full.sh" | .test.cache = "manifest" | .test.fullPerFile = true'
  [ "${1:-}" != file ] || tune '.test.fullPerFile = false | .test.fileCommand = "\"$BASH\" .conveyor/run-one.sh"'
  printf '%s\n' 'echo "$1 one${LD_PRELOAD:+ traced}" >> "$STUB/ran"; "$BASH" "$1"' > "$R/.conveyor/run-one.sh" || fail "the fixture"
  mkdir -p "$R/t" "$R/src" && printf '%s\n' \
    'fs=$(git ls-files "t/*.test.sh"); [ -z "${CONVEYOR_SUITE_FILES:-}" ] || fs=$(grep -xFf "$CONVEYOR_SUITE_FILES" <<<"$fs")' \
    '[ -z "${CONVEYOR_SUITE_CACHED:-}" ] || fs=$(grep -vxFf "$CONVEYOR_SUITE_CACHED" <<<"$fs")' \
    'echo "TESTRUN files=$(grep -c . <<<"$fs")"; rc=0' \
    'for f in $fs; do echo "$f${CONVEYOR_DEPS_DIR:+ traced}${CONVEYOR_TEST_RERUN:+ alone}" >> "$STUB/ran"' \
    '  if if [ -n "${CONVEYOR_DEPS_DIR:-}" ]; then LD_PRELOAD=$CONVEYOR_DEPS_LIB CONVEYOR_DEPS_ROOT=$PWD CONVEYOR_DEPS_OUT=$CONVEYOR_DEPS_DIR/${f//\//:} "$BASH" "$f"; else "$BASH" "$f"; fi' \
    '  then echo "-- ok $f"; else echo "-- FAIL $f"; rc=1; mkdir -p "$CONVEYOR_TEST_LOG/results" &&' \
    '    printf "{\"file\": \"%s\", \"case\": \"it\", \"result\": \"fail\"}\n" "$f" > "$CONVEYOR_TEST_LOG/results/${f//\//:}"; fi; done; exit $rc' > "$R/.conveyor/test-full.sh" \
    && echo '[ ! -e /conveyor-fullcache-none ]' > "$R/t/f1.test.sh" && echo '[ -z "${FCFAIL:-}" ]' > "$R/t/f2.test.sh" \
    && echo 'read -r x < src/s3.txt' > "$R/t/f3.test.sh" && echo 'exit 0' > "$R/t/f4.test.sh" && echo one > "$R/src/s3.txt" \
    && git -C "$R" add -f .conveyor/test-full.sh .conveyor/run-one.sh t src && git -C "$R" commit -qm 'the suite' && git -C "$R" push -q origin main \
    || fail "the fixture could not be made"
  fcagain; [ "$(ftl .state)" = '"passed"' ] || fail "the first full-test did not pass: $(cat "$ST/fulltest.jsonl" "$ST/fulltest.jsonl.log")"
}
# fcagain [<full-test option>]: Run full test suite and waits for its end. The record of the suite runs ($SUITES) is
# kept: with test.cache "manifest" or --no-cache the run must not reuse it (suitereuse()), and these cases catch a run
# that does. Sets got, the files under t/ the runner ran, one a line joined by | (the fixture's own a.test.sh runs too
# with test.fileCommand, which runs each test file of the commit). The run starts with no BASH_ENV: with the pack's
# test.shellAccel on, this runner's BASH_ENV (tools/sh-accel/load.sh, zygcall.sh) is read by each bash the run starts,
# under the tracer too, and its read of that file and of the builtins in the home folder is an X line, so no pass would
# be kept.
fcagain() {
  rm -f "$STUB/ran"
  (unset BASH_ENV; loop full-test "$@") > "$T/$CASE.b" 2>&1 || fail "full-test $* did not start: $(cat "$T/$CASE.b")"
  ftended $(($(ftlines) + 1)); got=$(grep '^t/' "$STUB/ran" 2>/dev/null | paste -sd'|')
}

# Bug it catches (#2055 D1): a full suite run with test.cache "manifest" ran every file again after an edit none of
# them read, or kept off a file whose input changed (src/s3.txt, read by t/f3), one marked noCache (t/f2) or one that
# is not hermetic (t/f1); and `--no-cache` still kept a file off, or reused the green run on the same commit and ran
# nothing.
t_fullcachehit() {
  local got
  [ "$(uname -s)" = Linux ] && command -v gcc > /dev/null || return 0 # the tracer is Linux and gcc only (above)
  fcsetup
  [ "$got" = 't/f1.test.sh traced|t/f2.test.sh traced|t/f3.test.sh traced|t/f4.test.sh traced' ] \
    || fail "the first full-test, with nothing kept: want each file run under the tracer, got '$got': $(cat "$ST/fulltest.jsonl.log")"
  tune '.test.files["t/f2.test.sh"].noCache = true'
  echo two > "$R/src/s3.txt" && echo x > "$R/src/other.txt" && git -C "$R" add src && git -C "$R" commit -qm 'an edit' \
    || fail "the edit could not be committed"
  fcagain
  [ "$got" = 't/f1.test.sh traced|t/f2.test.sh traced|t/f3.test.sh traced' ] \
    || fail "full-test after src/s3.txt and src/other.txt changed, t/f2 noCache and t/f1 not hermetic: want t/f1, t/f2 and t/f3 run under the tracer and t/f4 kept off, got '$got': $(cat "$ST/fulltest.jsonl.log")"
  grep -qxF -- '-- ok t/f4.test.sh (cached)' "$ST/fulltest.jsonl.log" || fail "the run's log has no line '-- ok t/f4.test.sh (cached)': $(cat "$ST/fulltest.jsonl.log")"
  [ "$(ftl 'select(.kind == "run") | .state' | tail -n 1)" = '"passed"' ] || fail "the run with t/f4 kept off did not pass: $(cat "$ST/fulltest.jsonl")"
  [ "$(tail -n 1 "$ST/suites.jsonl" | jq -cS '.files')" = '{"t/f1.test.sh":"ok","t/f2.test.sh":"ok","t/f3.test.sh":"ok","t/f4.test.sh":"ok"}' ] \
    || fail "the suite's record does not hold t/f4 as passed, under its own name: $(cat "$ST/suites.jsonl")"
  # Bug it catches: the run with t/f4 kept off by the cache gave a wall time, so the Suite speed box (suitetimed,
  # lib/suiteplan.sh) took a run of some files as the newest full-suite run. Only fcsetup's run of every file is timed.
  [ "$(jq -sc 'map(.wall | type)' "$ST/suiteruns.jsonl" 2>&1)" = '["number","null"]' ] \
    || fail "the wall times of the full run and of the run with t/f4 kept off: want [number, null], got: $(cat "$ST/suiteruns.jsonl" 2>&1)"
  fcagain --no-cache
  [ "$got" = 't/f1.test.sh|t/f2.test.sh|t/f3.test.sh|t/f4.test.sh' ] || fail "full-test --no-cache: want each file run with no tracer, got '$got'"
  ! grep -q '(cached)' "$ST/fulltest.jsonl.log" || fail "full-test --no-cache kept a file off: $(cat "$ST/fulltest.jsonl.log")"
  grep -qF 'the test cache is not used: full-test --no-cache' "$ST/fulltest.jsonl.log" || fail "full-test --no-cache does not say why the cache is not used: $(cat "$ST/fulltest.jsonl.log")"
  # Bug it catches: a run with no cache list at all (--no-cache writes none) ran every file and was not timed, so the
  # Suite speed box kept an older run as the newest full-suite run.
  [ "$(jq -sc 'map(.wall | type)' "$ST/suiteruns.jsonl" 2>&1)" = '["number","null","number"]' ] \
    || fail "the wall times of the full run, the run with t/f4 kept off and the run with --no-cache: want [number, null, number], got: $(cat "$ST/suiteruns.jsonl" 2>&1)"
}

# Bug it catches (#2055 D2): a kept pass that no longer holds (t/f2 fails on an input the tracer cannot see) kept the
# file off for good: with testCacheSpotCheck 100 each kept file runs as well; t/f2's failure is a cache-integrity
# warning, its kept passes go, and the suite runs again with no cache, whose red result is the run's. The cases run
# alone after it (their CONVEYOR_TEST_RERUN list) are never given a kept pass: t/f4, kept by the cache, runs in them.
# The run is on the commit of fcsetup's green run, which the suite's record holds: reused, it ran nothing.
t_fullcachespot() {
  local got k
  [ "$(uname -s)" = Linux ] && command -v gcc > /dev/null || return 0 # the tracer is Linux and gcc only (above)
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo '{"testCacheSpotCheck": 100}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the host file"
  fcsetup
  FCFAIL=1 fcagain
  grep -qF 'cache-integrity warning: the test cache kept t/f2.test.sh as passed, and it failed when run again' "$ST/fulltest.jsonl.log" \
    || fail "no cache-integrity warning names t/f2.test.sh: $(cat "$ST/fulltest.jsonl.log")"
  [ "$(cut -d'|' -f1-8 <<<"$got")" = 't/f1.test.sh traced|t/f2.test.sh traced|t/f3.test.sh traced|t/f4.test.sh traced|t/f1.test.sh|t/f2.test.sh|t/f3.test.sh|t/f4.test.sh' ] \
    || fail "want each kept file spot-checked under the tracer, then each file run again with no cache, got '$got'"
  [ "$(ftl 'select(.kind == "run") | .state' | tail -n 1)" = '"failed"' ] || fail "the run whose uncached run failed is not red: $(cat "$ST/fulltest.jsonl")"
  grep -qxF 't/f4.test.sh alone' "$STUB/ran" || fail "the run of t/f2 alone was given t/f4 as kept by the cache: $(cat "$STUB/ran")"
  ! grep -q '(cached)' "$ST/fulltest.jsonl.log" || fail "a file was kept off in a run whose spot check failed: $(cat "$ST/fulltest.jsonl.log")"
  k=$(printf %s t/f2.test.sh | sha256sum | cut -c1-16)
  ! compgen -G "$ST/testcache/v1/$k-*" > /dev/null || fail "the kept pass of t/f2.test.sh that failed is still kept: $(ls "$ST/testcache/v1")"
  k=$(printf %s t/f4.test.sh | sha256sum | cut -c1-16)
  compgen -G "$ST/testcache/v1/$k-*" > /dev/null || fail "the kept pass of t/f4.test.sh, which held, was removed: $(ls "$ST/testcache/v1")"
}

# Bug it catches (the owner's option 1, for a pack with no test.fullPerFile): a project whose test.full keeps no
# per-file contract got no cache, or ran test.full whole with the cache on. Each file not kept off runs alone through
# test.fileCommand (the committed .conveyor/run-one.sh, run by bash's full path as in fcsetup) under the tracer, and the
# next run keeps off each hermetic file whose pass was kept (all but t/f1), not by the reuse of the green run on the
# same commit.
t_fullcachefile() {
  local got
  [ "$(uname -s)" = Linux ] && command -v gcc > /dev/null || return 0 # the tracer is Linux and gcc only (above)
  fcsetup file
  [ "$(tr '|' '\n' <<<"$got" | sort | paste -sd'|')" = 't/f1.test.sh one traced|t/f2.test.sh one traced|t/f3.test.sh one traced|t/f4.test.sh one traced' ] \
    || fail "the first full-test with test.fileCommand: want each file run alone by it under the tracer, got '$got': $(cat "$ST/fulltest.jsonl.log")"
  fcagain
  [ "$got" = 't/f1.test.sh one traced' ] || fail "the second full-test with test.fileCommand: want t/f1 (not hermetic) alone run, got '$got': $(cat "$ST/fulltest.jsonl.log")"
  for f in t/f2.test.sh t/f3.test.sh t/f4.test.sh; do
    grep -qxF -- "-- ok $f (cached)" "$ST/fulltest.jsonl.log" || fail "the run's log has no line '-- ok $f (cached)': $(cat "$ST/fulltest.jsonl.log")"
  done
  [ "$(ftl 'select(.kind == "run") | .state' | tail -n 1)" = '"passed"' ] || fail "the run with test.fileCommand did not pass: $(cat "$ST/fulltest.jsonl")"
  # Bug it catches: a run whose cache list holds more than one file (here three) was timed as a run of every file.
  [ "$(jq -sc 'map(.wall | type)' "$ST/suiteruns.jsonl" 2>&1)" = '["number","null"]' ] \
    || fail "the wall times of the full run and of the run with three files kept off: want [number, null], got: $(cat "$ST/suiteruns.jsonl" 2>&1)"
}

# Bug it catches: the kept files' lines went into a file of the run's empty log folder, so the suite's progress
# (suiteprog(), which reads that folder in place of the output once it holds a file) lost the files of a runner that
# reports to its output alone: 1 file done of 1, not 4 of 4. Direct calls: no tracer, no run.
t_fullcachekeptprog() {
  local d=$T/kp got
  mkdir -p "$d/wt.testlog" && printf '%s\n' 'TESTRUN files=3' '-- ok t/f1.test.sh' '-- ok t/f2.test.sh' '-- ok t/f3.test.sh' > "$d/wt.test" || fail "the fixture"
  # shellcheck source=/dev/null # testlogs(), fullkept() and suiteprog() alone, from the engine's lib files
  source <(sed -n '/^testlogs() {/,/^}/p' "$SRC/lib/session.sh"; sed -n '/^fullkept() {/,/^}/p' "$SRC/lib/fullcache.sh"; sed -n '/^suiteprog() {/,/^}/p' "$SRC/lib/fulltest.sh")
  fullkept "$d/wt" t/f4.test.sh > /dev/null
  got=$(suiteprog "$d/wt" | jq -c '.files | {done, of}')
  [ "$got" = '{"done":4,"of":4}' ] || fail "fullkept $d/wt t/f4.test.sh, a runner that reports to its output alone: want 4 files done of 4, got $got"
  mkdir -p "$d/l/wt.testlog" && printf '%s\n' 'TESTRUN files=1' '-- ok t/f1.test.sh' > "$d/l/wt.testlog/run" && : > "$d/l/wt.test" || fail "the fixture"
  fullkept "$d/l/wt" t/f4.test.sh > /dev/null
  got=$(suiteprog "$d/l/wt" | jq -c '.files | {done, of}')
  [ "$got" = '{"done":2,"of":2}' ] || fail "fullkept $d/l/wt t/f4.test.sh, a runner that writes its log folder: want 2 files done of 2, got $got"
}

# Bug it catches: a testCacheSpotCheck that is not a whole number from 0 to 100 read as some other share (a string
# "50"): the cache is not used, the run says why, and every file runs with no tracer.
t_fullcachespotbad() {
  local got
  [ "$(uname -s)" = Linux ] && command -v gcc > /dev/null || return 0 # the tracer is Linux and gcc only (above)
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo '{"testCacheSpotCheck": "50"}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the host file"
  fcsetup
  grep -qF "the test cache is not used: the host file's testCacheSpotCheck ($XDG_CONFIG_HOME/conveyor/host.json) is '?\"50\"': it must be a whole number from 0 to 100" "$ST/fulltest.jsonl.log" \
    || fail "a testCacheSpotCheck of \"50\" is not refused by name: $(cat "$ST/fulltest.jsonl.log")"
  [ "$got" = 't/f1.test.sh|t/f2.test.sh|t/f3.test.sh|t/f4.test.sh' ] || fail "with testCacheSpotCheck \"50\": want each file run with no tracer, got '$got'"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# This project's full test suite (.conveyor/test-full.sh) under the per-file contract of the test cache (the pack's
# test.fullPerFile, conveyor/lib/fullcache.sh fullcached()). Bugs it catches (#2055, the owner's option 2): a file
# CONVEYOR_SUITE_CACHED lists still ran; two engine case files ran in one runner process, or two pool files in one
# worker, so one read manifest mixed their reads; a file's manifest named PATH folders (a program started by name looks
# for itself there), so no pass could be kept; and a list or tracer setting the contract does not hold (a list that is
# not a file, a folder with no library) ran files as if the cache were off.
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
# shellcheck source=.conveyor/tests/loadlimit-helper.sh
. "$HERE/tests/loadlimit-helper.sh" # loadlimit: a time limit scaled by the run's load factor
[ "$(uname -s)" = Linux ] && command -v gcc > /dev/null || { echo "ok - skipped: the read-manifest tracer is Linux and gcc only"; exit 0; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
AT=@
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t${AT}example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t${AT}example.com
fails=0
no() { echo "not ok - $1"; fails=1; }

# A scratch repo with the real script: lib/a and lib/b read a file of their own, lib/c is listed as kept by the
# cache, two engine case files (conveyor/tests/x and y) read a file of their own, and lib/p is a file of the pool,
# whose command (pool.sh) notes that it started. The tracer is built in $T, not in the home folder.
R=$T/r; mkdir -p "$R/.conveyor" "$R/lib" "$R/conveyor/tests"
cp "$HERE/test-full.sh" "$HERE/test-share.sh" "$R/.conveyor/"
for f in a b; do echo "read -r x < lib/$f.txt" > "$R/lib/$f.test.sh"; echo "$f" > "$R/lib/$f.txt"; done
for f in x y; do echo "read -r x < conveyor/tests/$f.txt" > "$R/conveyor/tests/$f.test.sh"; echo "$f" > "$R/conveyor/tests/$f.txt"; done
# x writes its time as the engine's runner does (CONVEYOR_TEST_TIMES: case_times(), its slot's Zygote's CPU included).
echo '[ -z "${CONVEYOR_TEST_TIMES:-}" ] || printf "x.test.sh\t7.5\t3.2\n" > "$CONVEYOR_TEST_TIMES"' >> "$R/conveyor/tests/x.test.sh"
echo 'exit 0' > "$R/lib/c.test.sh"; echo 'exit 0' > "$R/lib/p.test.sh"
echo ': > pool.started; exit 1' > "$R/pool.sh"; echo pool.started > "$R/.gitignore"
git -C "$R" init -q && git -C "$R" add -A && git -C "$R" commit -qm init
so=$(XDG_CACHE_HOME=$T/cache bash -c '. "$1/portable.sh" && STATE=$2/st/c.jsonl && . "$1/testcache.sh" && cachedeps' _ "$HERE/../conveyor/lib" "$T") \
  || { echo "not ok - the tracer did not build: $so"; exit 1; }
echo lib/c.test.sh > "$T/cached"; mkdir "$T/deps"
# suite <env>...: the real suite runner on the scratch repo, in serial mode, with the env given; its output in $T/out.
suite() {
  (cd "$R" && unset CONVEYOR_TEST_SLOT CONVEYOR_CARD CONVEYOR_TEST_WHOLE CONVEYOR_TEST_LOG CONVEYOR_SUITE_MODE CONVEYOR_TEST_RERUN \
    && env XDG_CONFIG_HOME="$T/config" CONVEYOR_SUITE_POOL='bash pool.sh' CONVEYOR_SUITE_POOLFILES='lib/p*.test.sh' "$@" \
      timeout "$(loadlimit 120)" bash .conveyor/test-full.sh) > "$T/out" 2>&1
}

suite CONVEYOR_SUITE_CACHED="$T/cached" CONVEYOR_DEPS_DIR="$T/deps" CONVEYOR_DEPS_LIB="$so"; rc=$?
[ "$rc" = 0 ] || no "the run under the per-file contract exited $rc, not 0: $(cat "$T/out")"
for f in lib/a.test.sh lib/b.test.sh lib/p.test.sh conveyor/tests/x.test.sh conveyor/tests/y.test.sh; do
  grep -qxF -- "-- ok $f" "$T/out" || no "$f did not pass in the run under the per-file contract: $(cat "$T/out")"
done
! grep -qF 'lib/c.test.sh' "$T/out" || no "lib/c.test.sh, which CONVEYOR_SUITE_CACHED lists, ran: $(cat "$T/out")"
grep -qxF 'TESTRUN files=5' "$T/out" || no "the run does not count the 5 files it runs (lib/c kept off): $(grep TESTRUN "$T/out")"
# Bug it catches (E5): an engine case file run alone was reported by the shell's own `times`, with no CPU of the
# Zygote, which the runner does not wait for; its time is the runner's line of it.
grep -qxF $'TESTRUN sec\tconveyor/tests/x.test.sh\t7.5\t3.2' "$T/out" \
  || no "conveyor/tests/x.test.sh, whose runner wrote its time 7.5 s and 3.2 CPU s, was not reported so: $(grep 'TESTRUN sec' "$T/out")"
[ ! -e "$R/pool.started" ] || no "the pool's command started under the per-file contract: one worker would run two files in one process"
for p in lib/a:lib/b conveyor/tests/x:conveyor/tests/y lib/b:lib/a conveyor/tests/y:conveyor/tests/x; do
  own=${p%%:*} other=${p#*:} m=$T/deps/${own//\//:}.test.sh
  grep -qxF "F $own.txt" "$m" 2>/dev/null || no "the manifest of $own.test.sh ($m) does not name its own read, $own.txt: $(cat "$m" 2>&1)"
  ! grep -qF "$other." "$m" 2>/dev/null || no "the manifest of $own.test.sh holds the reads of $other.test.sh, run in the same process: $(cat "$m")"
done
[ -s "$T/deps/lib:p.test.sh" ] || no "the pool's file lib/p.test.sh has no manifest of its own: $(ls "$T/deps")"
[ ! -e "$T/deps/lib:c.test.sh" ] || no "lib/c.test.sh, kept off, has a manifest"
! grep -h '^X ' "$T"/deps/* | grep -q '/bash$' || no "a manifest names a PATH folder's bash (the file's program started by name): $(grep -h '^X ' "$T"/deps/*)"

suite CONVEYOR_DEPS_DIR="$T/deps"; rc=$?
[ "$rc" = 2 ] && grep -qF "CONVEYOR_DEPS_DIR ('$T/deps') must be a folder and CONVEYOR_DEPS_LIB ('') a file, set together; nothing run" "$T/out" \
  || no "CONVEYOR_DEPS_DIR with no CONVEYOR_DEPS_LIB: want exit 2 naming both, got exit $rc: $(cat "$T/out")"
suite CONVEYOR_SUITE_CACHED="$T/none"; rc=$?
[ "$rc" = 2 ] && grep -qF "CONVEYOR_SUITE_CACHED is '$T/none', not a file; nothing run" "$T/out" \
  || no "a CONVEYOR_SUITE_CACHED that is no file: want exit 2 naming it, got exit $rc: $(cat "$T/out")"
[ "$fails" = 0 ] && echo "ok - the per-file contract of the test cache"
exit "$fails"

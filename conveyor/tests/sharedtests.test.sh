#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 180
# Engine cases: a card's passes on a main that moved, by the test cache (claim.sh sharedtests(); fullcache.sh
# cardtrace(), cardstore(); fileeach.sh under the tracer). With the pack's test.cache "manifest", a card's run runs
# each file under the read-manifest tracer and keeps each file it passed whole; once main moves, a file whose reads
# main did not change keeps its pass, and one whose reads it changed runs again. A file of the pack's noCache never
# uses a kept pass. The tracer is Linux and gcc only: on another machine the cases that need it return at once
# (testcachedeps.test.sh t_depsnone checks that the cache is then off).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcache.sh"

# shsetup [<jq filter of the pack>]: main holds a.test.sh, which reads a.txt, and b.test.sh, which reads b.txt; the
# pack's test map gives both to c.txt and d.txt, its test.cache is "manifest" and its test.fileCommand the committed
# .conveyor/run-one.sh, which logs a `TESTRUN case` line for each `t_<case>() {` case of the file, as the project's
# runner does for a file it runs whole, notes `<card> <file>` in $STUB/ran and runs the file by bash's full path (a bash
# started by name looks for itself in each PATH folder, and one under the home folder would make each manifest impure).
# The filter, when given, changes the pack too. Card c7 changes d.txt and its test step (cacherun) runs both files
# under the tracer, which is built once for the case, in $T/$CASE/depscache, not in the home folder; both pass.
shsetup() {
  export XDG_CACHE_HOME=$T/$CASE/depscache
  setup "$(jq -cs . <(issue 7 2026-01-01))"
  mkdir -p "$R/.conveyor" && printf '%s\n' 'r="^t_([a-z0-9]+)[(][)] [{]"; while IFS= read -r l; do [[ $l =~ $r ]] && printf "TESTRUN case\t%s\t%s\n" "$1" "${BASH_REMATCH[1]}"; done < "$1" >> "$CONVEYOR_TEST_LOG/cases.${1%%.*}"' \
      'echo "${PWD##*/} $1" >> "$STUB/ran"; "$BASH" "$1"' > "$R/.conveyor/run-one.sh" \
    && printf '%s\n' 't_one() { :; }' 'read -r x < a.txt' > "$R/a.test.sh" && printf '%s\n' 't_two() { :; }' 'read -r x < b.txt' > "$R/b.test.sh" && echo a > "$R/a.txt" && echo b > "$R/b.txt" \
    && echo '{"c.txt": ["a.test.sh", "b.test.sh"], "d.txt": ["a.test.sh", "b.test.sh"]}' > "$R/areas.json" \
    && git -C "$R" add -f .conveyor/run-one.sh a.test.sh b.test.sh a.txt b.txt areas.json && git -C "$R" commit -qm 'the tests' && git -C "$R" push -q origin main \
    || fail "the fixture could not be made"
  tune '.test.map = "areas.json" | .test.cache = "manifest" | .test.fileCommand = "\"$BASH\" .conveyor/run-one.sh"'
  [ -z "${1:-}" ] || tune "$1"
  git -C "$R" worktree add -q --detach "$T/$CASE/cards/c7" && echo d > "$T/$CASE/cards/c7/d.txt" && git -C "$T/$CASE/cards/c7" add -A \
    || fail "card c7's worktree could not be made"
  cacherun c7 || fail "c7's first test step failed: $(cat "$T/$CASE/c7.out" "$T/$CASE/cards/c7.test" 2>&1)"
  [ "$(sort "$STUB/ran" | paste -sd'|')" = 'c7 a.test.sh|c7 b.test.sh' ] || fail "c7's first test step did not run a.test.sh and b.test.sh: $(cat "$STUB/ran" 2>&1)"
}
# shmove <file>...: main changes each file, and c7's change is brought onto main as it is now. Sets n, the lines of
# $STUB/ran before c7's next step.
shmove() {
  local w=$T/$CASE/cards/c7 f
  for f in "$@"; do echo moved >> "$R/$f"; done
  git -C "$R" add -- "$@" && git -C "$R" commit -qm "main changes $*" \
    && git -C "$w" diff --cached --binary --no-renames > "$w.patch" && git -C "$w" reset -q --hard main && git -C "$w" apply --index "$w.patch" \
    || fail "c7's change could not be brought onto main as it is now"
  n=$(wc -l < "$STUB/ran")
}
shkept() { compgen -G "$ST/testcache/v1/$(printf %s "$1" | sha256sum | cut -c1-16)-*" > /dev/null; } # <test file>: a pass of it is kept

# Bugs it catches (#2055 D3): once main moved, a card's run ran again a test file whose reads main did not touch
# (b.test.sh: main changed a.txt and c.txt, and the test map gives it to c.txt), as main's change selected it; and a
# file whose read main changed (a.test.sh reads a.txt) kept its pass. The step line names why each did or did not run:
# for b.test.sh, both the run its pass came from and that main changed none of its reads (the bug: testrec() put the
# commit alone in place of the why). The runner logs each case of the files it runs whole: the bug, cardstore() then
# took them for files run only in part and kept no pass.
t_sharedmain() {
  local w=$T/$CASE/cards/c7 at n
  [ "$(uname -s)" = Linux ] && command -v gcc > /dev/null || return 0 # the tracer is Linux and gcc only (above)
  shsetup
  shkept a.test.sh && shkept b.test.sh || fail "c7's first run kept no pass of a.test.sh or b.test.sh in the test cache: $(ls "$ST/testcache/v1" 2>&1; cat "$T/$CASE/c7.out")"
  at=$(git -C "$w" rev-parse HEAD); shmove a.txt c.txt
  cacherun c7 || fail "c7's test step on main as it is now failed: $(cat "$T/$CASE/c7.out" "$w.test" 2>&1)"
  [ "$(tail -n +"$((n + 1))" "$STUB/ran" | paste -sd'|')" = 'c7 a.test.sh' ] \
    || fail "after main changed a.txt and c.txt, c7's step did not run a.test.sh alone: $(cat "$STUB/ran" "$w.test" 2>&1)"
  [ "$(jq -c '[.why["a.test.sh"], .why["b.test.sh"]]' "$w.rec")" = "[[\"main changed a file its last pass read, so the test runs again\"],[\"kept from the run at $at: main changed no file its last pass read, so the test does not run again\"]]" ] \
    || fail "the step line does not say a.test.sh ran for a read main changed and b.test.sh was kept from the run at $at as main changed none of its reads: $(cat "$w.rec")"
}

# Bug it catches (#2172): after the fast resolver merged a conflict in d.txt, which main added too, while main alone
# changed b.txt, sharedtests() checked each kept pass against the whole worktree and dropped b.test.sh's (it reads
# b.txt), so b.test.sh ran again: only the tests of the merged file may run again, and neither test reads d.txt.
# The real test step (cacherun) runs: the drop happens only under the tracer's kept manifests, in tests()'s own order.
t_sharedfastfit() {
  local w=$T/$CASE/cards/c7 n
  [ "$(uname -s)" = Linux ] && command -v gcc > /dev/null || return 0 # the tracer is Linux and gcc only (above)
  shsetup
  echo main > "$R/d.txt" && echo moved >> "$R/b.txt" && git -C "$R" add d.txt b.txt && git -C "$R" commit -qm 'main adds d.txt, changes b.txt' \
    && git -C "$w" reset -q --hard main && printf '%s\n' main d > "$w/d.txt" && git -C "$w" add -A \
    && printf 'tree\t%s\nd.txt\n' "$(git -C "$w" write-tree)" > "$w.fastfit" || fail "main's move and the fast resolver's merge of d.txt could not be made"
  n=$(wc -l < "$STUB/ran")
  cacherun c7 || fail "c7's test step after the fast resolver's merge of d.txt failed: $(cat "$T/$CASE/c7.out" "$w.test" 2>&1)"
  [ -z "$(tail -n +"$((n + 1))" "$STUB/ran")" ] \
    || fail "after the fast resolver merged d.txt (.fastfit: d.txt), which no test reads, and main alone changed b.txt, c7's step ran a test again: $(tail -n +"$((n + 1))" "$STUB/ran")"
  grep -qxF $'TESTRUN why\tb.test.sh\tmain changed a file its last pass read with no conflict, and the fast resolver merged no file it read, so the test does not run again' "$w.testlog/cache" \
    || fail "the run's log does not say b.test.sh was kept as main changed its read b.txt with no conflict: $(cat "$w.testlog/cache" 2>&1)"
}
# The other side (#2172): when the fast resolver merged b.txt, which b.test.sh reads, b.test.sh runs again, its why
# saying main changed a file it read; a.test.sh, whose read a.txt nothing changed, does not. Bug it catches: a list
# narrowed to the merged files kept off a test that reads one of them.
t_sharedfastfitread() {
  local w=$T/$CASE/cards/c7 n
  [ "$(uname -s)" = Linux ] && command -v gcc > /dev/null || return 0 # the tracer is Linux and gcc only (above)
  shsetup
  echo main >> "$R/b.txt" && git -C "$R" commit -qam 'main changes b.txt' \
    && git -C "$w" diff --cached --binary --no-renames > "$w.patch" && git -C "$w" reset -q --hard main && git -C "$w" apply --index "$w.patch" \
    && echo card >> "$w/b.txt" && git -C "$w" add -A \
    && printf 'tree\t%s\nb.txt\n' "$(git -C "$w" write-tree)" > "$w.fastfit" || fail "main's move and the fast resolver's merge of b.txt could not be made"
  n=$(wc -l < "$STUB/ran")
  cacherun c7 || fail "c7's test step after the fast resolver's merge of b.txt failed: $(cat "$T/$CASE/c7.out" "$w.test" 2>&1)"
  [ "$(tail -n +"$((n + 1))" "$STUB/ran" | paste -sd'|')" = 'c7 b.test.sh' ] \
    || fail "after the fast resolver merged b.txt (.fastfit: b.txt), c7's step did not run b.test.sh alone: $(tail -n +"$((n + 1))" "$STUB/ran"; cat "$w.rec")"
}

# Bugs it catches (#2055 D3): a file of the pack's noCache (b.test.sh) had its pass kept in the test cache, or kept
# off once main moved, though main touched no file it reads; a.test.sh, which is not noCache, is kept off.
t_sharednocache() {
  local w=$T/$CASE/cards/c7 n
  [ "$(uname -s)" = Linux ] && command -v gcc > /dev/null || return 0 # the tracer is Linux and gcc only (above)
  shsetup '.test.files["b.test.sh"].noCache = true'
  shkept a.test.sh || fail "c7's first run kept no pass of a.test.sh: $(ls "$ST/testcache/v1" 2>&1; cat "$T/$CASE/c7.out")"
  ! shkept b.test.sh || fail "c7's first run kept a pass of b.test.sh, whose test.files entry sets noCache: $(ls "$ST/testcache/v1")"
  shmove c.txt
  cacherun c7 || fail "c7's test step on main as it is now failed: $(cat "$T/$CASE/c7.out" "$w.test" 2>&1)"
  [ "$(tail -n +"$((n + 1))" "$STUB/ran" | paste -sd'|')" = 'c7 b.test.sh' ] \
    || fail "after main changed c.txt, with b.test.sh noCache, c7's step did not run b.test.sh alone: $(cat "$STUB/ran" "$w.test" 2>&1)"
}

# Bug it catches: the tracer records the project's runner reading back what it wrote to the run's own log folder
# (<worktree>.testlog), an X line, so tc_store() kept no pass of any file of a card's run. A direct call of cardstore():
# the cases' folder is under /tmp, which the tracer never records, so a real run cannot make such a line here. a.test.sh
# read the log folder and a file in it: kept. b.test.sh read a path that only starts with that folder's name: not kept.
# c.test.sh, whose case lines name one of its two cases (a run of part of it), is not kept either.
t_sharedownlog() {
  # shellcheck disable=SC2034 # LASTPASS is read by cachelistrun (helpers/testcache.sh): no older pass
  local code LASTPASS=''
  [ "$(uname -s)" = Linux ] && command -v gcc > /dev/null || return 0 # the tracer is Linux and gcc only (above)
  export XDG_CACHE_HOME=$T/$CASE/depscache
  setup '[]'
  echo 't_one() { :; }' > "$R/a.test.sh"; echo 't_one() { :; }' > "$R/b.test.sh"; printf '%s\n' 't_one() { :; }' 't_two() { :; }' > "$R/c.test.sh"; echo x > "$R/x.txt"
  cachelistsetup a.test.sh b.test.sh c.test.sh x.txt
  code='mkdir -p "$wt.deps" "$wt.testlog" && for f in a b c; do printf "F %s.test.sh\nF x.txt\n" "$f" > "$wt.deps/$f.test.sh"; done
    printf "X %s\nX %s/checks/sel.out\n" "$wt.testlog" "$wt.testlog" >> "$wt.deps/a.test.sh"; printf "X %s/x\n" "$wt.testlogs" >> "$wt.deps/b.test.sh"
    printf -- "-- ok %s\n" a.test.sh b.test.sh c.test.sh > "$wt.test"; printf "TESTRUN case\tc.test.sh\tone\n" > "$wt.testlog/cases"
    cardstore "$wt" 1'
  cachelistrun "$code"
  shkept a.test.sh || fail "cardstore kept no pass of a.test.sh, whose only reads outside the checkout were of the run's log folder: $(ls "$ST/testcache/v1" 2>&1; cat "$T/$CASE/run.out")"
  ! shkept b.test.sh || fail "cardstore kept a pass of b.test.sh, which read $T/$CASE/cards/c7.testlogs/x, outside the checkout: $(cat "$T/$CASE/run.out")"
  ! shkept c.test.sh || fail "cardstore kept a pass of c.test.sh, whose run ran one of its two cases: $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#2055 D3): the older test results cache (testcache.sh cacheoff()) kept off a file of the pack's
# noCache whose inputs were the same as at a kept pass. Direct calls: k.test.sh's pass with input e.txt is kept with
# the hash it has in the worktree, so the cache keeps it off until noCache is set.
t_sharedoldnocache() {
  # shellcheck disable=SC2034 # LASTPASS is read by cachelistrun (helpers/testcache.sh): none, the code writes $TESTCACHE with real hashes
  local w=$T/$CASE/cards/c7 code LASTPASS=''
  setup '[]'
  echo k > "$R/k.test.sh"; echo e > "$R/e.txt"; cachelistsetup k.test.sh e.txt
  code='printf "k.test.sh\te.txt\n" | cachesums "$wt" | while IFS=$'"'\t'"' read -r h l; do printf "%s\tc0\t%s\n" "$h" "$l"; done > "$TESTCACHE"
    rm -f "$wt.rerun"; TEST_FILES=k.test.sh cacheoff "$wt" > "$T/$CASE/why"'
  cachelistrun "$code"
  grep -qxF $'off\tk.test.sh' "$w.rerun" || fail "cacheoff with a kept pass of k.test.sh and no noCache did not keep it off: $(cat "$w.rerun" "$T/$CASE/run.out" 2>&1)"
  tune '.test.files["k.test.sh"].noCache = true'
  cachelistrun "$code"
  ! grep -q 'k.test.sh' "$w.rerun" 2>/dev/null || fail "cacheoff kept k.test.sh off, whose test.files entry sets noCache: $(cat "$w.rerun")"
  grep -qxF $'TESTRUN why\tk.test.sh\tits test.files entry sets noCache, so no kept pass of it is used and the test runs' "$T/$CASE/why" \
    || fail "cacheoff does not say k.test.sh runs for its noCache: $(cat "$T/$CASE/why" "$T/$CASE/run.out")"
}

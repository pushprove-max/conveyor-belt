#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the contract of the test-management features Conveyor ships to other projects, each seen from a small
# made-up external project (pmsetup): the read-manifest test cache of the full suite (lib/testcache.sh tc_check(),
# tc_store(), through lib/fullcache.sh fullcached()), the flaky-test record that keeps a case off card runs and not off
# the full run (lib/flaky.sh flakyoff(), through lib/testrun.sh tests()), the check of a suite machine over ssh
# (lib/suitehost.sh, through `conveyor.sh suite-machine check`), and a card's file and case results on the Board's
# Tests page (pylib/snapshot/tests.py, through `conveyor.sh snapshot`). Kept as a Release-Tier guard of that code: the
# other case files of these features test this repository's own use of them. No case reaches the network, a real ssh
# or devbox, or gcc: the project's runner, ssh and the read-manifest tracer are stand-ins.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/suitehost.sh"

# The external project's own test runner, the pack's test.fileCommand (through the fixture's $STUB/file-cmd, which
# sources $STUB/test-cmd) and its test.full: it runs the file CONVEYOR_TEST_FILE names, else each t/*.test.sh but those
# CONVEYOR_SUITE_CACHED lists. Each `t_<case>() {` line of a file is a case; one its list (CONVEYOR_TEST_RERUN) marks
# `off` does not run. It notes `<worktree folder> <file>: <case>` in $STUB/ran for each case it runs; the case flips
# fails once when $STUB/red is there (it removes the file). Its log gives each file's `== `, `TESTRUN sec` (1.5 s, 1.25 s of CPU) and `-- ok` or
# `-- FAIL` lines. With CONVEYOR_DEPS_DIR it writes each file's read manifest there as the tracer would: the file, and
# each path its `# reads: <path>` line names.
# shellcheck disable=SC2016 # expanded by the runner's shell
PMRUN='L=$CONVEYOR_TEST_LOG/pm-${CONVEYOR_TEST_FILE//\//:}.log rc=0
fs=${CONVEYOR_TEST_FILE:-$(git ls-files "t/*.test.sh")}
[ -z "${CONVEYOR_SUITE_CACHED:-}" ] || fs=$(grep -vxFf "$CONVEYOR_SUITE_CACHED" <<<"$fs")
for f in $fs; do
  echo "== $f"; echo "== $f" >> "$L"; bad=
  for c in $(sed -n "s/^t_\([a-z]*\)() {.*/\1/p" "$f"); do
    ! grep -qxF "off	$f	$c" "${CONVEYOR_TEST_RERUN:-/dev/null}" 2> /dev/null || continue
    echo "${PWD##*/} $f: $c" >> "$STUB/ran"
    if [ "$c" = flips ] && rm "$STUB/red" 2> /dev/null; then echo "FAIL [$c]: it flipped"; bad=1; else echo "ok $c"; fi
  done
  [ -z "${CONVEYOR_DEPS_DIR:-}" ] || { echo "F $f"; sed -n "s/^# reads: /F /p" "$f"; } > "$CONVEYOR_DEPS_DIR/${f//\//:}"
  printf "TESTRUN sec\t%s\t1.5\t1.25\n" "$f" >> "$L"
  if [ -n "$bad" ]; then echo "-- FAIL $f" >> "$L"; rc=1; else echo "-- ok $f" >> "$L"; fi
done
exit $rc'

# pmsetup: the engine's fixture (setup) with the external project on main: t/a.test.sh (case reads, which reads
# src/a.txt) and t/b.test.sh (cases steady and flips), both linked to src/a.txt, and its runner (PMRUN) as the pack's
# test.fileCommand and test.full. Without the file a card's Test step gives this case file (CONVEYOR_TEST_FILE): PMRUN
# took it as the one file of each full run, which then ran no case (t_pmcache, t_pmflaky failed only in a Test step).
pmsetup() {
  unset CONVEYOR_TEST_FILE
  setup '[]'
  mkdir -p "$R/t" "$R/src" && printf '# reads: src/a.txt\nt_reads() { read -r x < src/a.txt; }\n' > "$R/t/a.test.sh" \
    && printf 't_steady() { :; }\nt_flips() { :; }\n' > "$R/t/b.test.sh" && echo one > "$R/src/a.txt" \
    && printf '%s\n' "$PMRUN" > "$STUB/test-cmd" && git -C "$R" add t src || fail "the external project could not be made"
  linkset '{"src/a.txt": ["t/a.test.sh", "t/b.test.sh"]}'
  tune '.test.full = ". \"$STUB/test-cmd\""'
}
# pmwt <name> [<change>]: a worktree of main, cards/<name>, with <change> (a shell edit) made in it and staged.
pmwt() {
  git -C "$R" worktree add -q --detach "$T/$CASE/cards/$1" && (cd "$T/$CASE/cards/$1" && eval "${2:-:}") && git -C "$T/$CASE/cards/$1" add -A \
    || fail "the worktree $1 could not be made"
}
# pmran <worktree name>: the cases the runner ran in that worktree, sorted, joined by |.
pmran() { sed -n "s/^$1 //p" "$STUB/ran" 2> /dev/null | sort | paste -sd'|' -; }

# Contract 1, the read-manifest cache of the full suite (test.cache "manifest", test.fullPerFile true). Bugs it catches:
# a pass the run kept was not used by the next run on the same tree (both files ran again), or was still used after a
# path its manifest read changed (src/a.txt, read by t/a.test.sh, so t/a.test.sh did not run again). The tracer, a gcc
# build, is the stand-in cachedeps() (testcachedeps.test.sh tests the real one); the runner writes the manifests.
t_pmcache() {
  local w=$T/$CASE/cards/full
  # Spot check 0: the default checks a random kept file, so what a run ran would change from one run to the next.
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo '{"testCacheSpotCheck": 0}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the host file"
  pmsetup; tune '.test.cache = "manifest" | .test.fullPerFile = true'; pmwt full
  # shellcheck disable=SC2016 # expanded in the engine's shell (fx_in)
  local run='cachedeps() { echo "$STUB/tracer.so"; }; fullcached "'"$w"'" "$(git -C "'"$w"'" rev-parse HEAD)"'
  fx_in "$run"; [ "$RC" = 0 ] || fail "the first full run did not pass: $(cat "$T/$CASE/run.out")"
  [ "$(pmran full)" = 't/a.test.sh: reads|t/b.test.sh: flips|t/b.test.sh: steady' ] || fail "the first full run, with no pass kept, did not run each case: $(pmran full)"
  rm -f "$STUB/ran"; fx_in "$run"; [ "$RC" = 0 ] || fail "the second full run did not pass: $(cat "$T/$CASE/run.out")"
  [ -z "$(pmran full)" ] && grep -qxF -- '-- ok t/a.test.sh (cached)' "$T/$CASE/run.out" && grep -qxF -- '-- ok t/b.test.sh (cached)' "$T/$CASE/run.out" \
    || fail "the second full run, on the same tree, did not keep both files off as cached: ran '$(pmran full)': $(cat "$T/$CASE/run.out")"
  echo two > "$w/src/a.txt"; rm -f "$STUB/ran"; fx_in "$run"; [ "$RC" = 0 ] || fail "the third full run did not pass: $(cat "$T/$CASE/run.out")"
  [ "$(pmran full)" = 't/a.test.sh: reads' ] && grep -qxF -- '-- ok t/b.test.sh (cached)' "$T/$CASE/run.out" \
    || fail "after src/a.txt, which t/a.test.sh read, changed: want t/a.test.sh run and t/b.test.sh kept, ran '$(pmran full)': $(cat "$T/$CASE/run.out")"
}
# Bug it catches: a pass stopped at its time limit (124) before a spot-checked file gave a result read that file as
# failed, so fullcached() removed its kept passes, ran the whole suite again and returned that run's exit in place of
# 124. The first run keeps the files' passes; with every kept file spot-checked, the next pass is cut with no result:
# it returns 124, test.full runs once, and each kept pass stays.
t_pmcachecut() {
  local w=$T/$CASE/cards/full n
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo '{"testCacheSpotCheck": 0}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the host file"
  pmsetup; tune '.test.cache = "manifest" | .test.fullPerFile = true'; pmwt full
  # shellcheck disable=SC2016 # expanded in the engine's shell (fx_in)
  fx_in 'cachedeps() { echo "$STUB/tracer.so"; }; fullcached "'"$w"'" "$(git -C "'"$w"'" rev-parse HEAD)"'
  [ "$RC" = 0 ] || fail "the first full run did not pass: $(cat "$T/$CASE/run.out")"
  # One kept file is enough: the cut pass must not read that spot-checked file, which gave no result, as failed.
  n=$(find "$ST/testcache/v1" -type f | wc -l); [ "$n" -ge 1 ] || fail "the first full run kept no pass: $(cat "$T/$CASE/run.out")"
  echo '{"testCacheSpotCheck": 100}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  # shellcheck disable=SC2016 # expanded in the engine's shell (fx_in)
  fx_in 'cachedeps() { echo "$STUB/tracer.so"; }; eval "realtests() $(declare -f tests | sed 1d)"
    tests() { echo "$2" >> "$STUB/fullruns"; [ "$(wc -l < "$STUB/fullruns")" = 1 ] || { realtests "$@"; return; }; rm -rf "$1.testlog"; : > "$1.test"; return 124; }
    fullcached "'"$w"'" "$(git -C "'"$w"'" rev-parse HEAD)"'
  [ "$RC" = 124 ] && [ "$(cat "$STUB/fullruns")" = test.full ] && [ "$(find "$ST/testcache/v1" -type f | wc -l)" = "$n" ] \
    || fail "a pass cut at its limit did not return 124 with one run and its kept passes left (exit $RC, runs: $(paste -sd, "$STUB/fullruns"), kept: $(find "$ST/testcache/v1" -type f | wc -l) of $n): $(cat "$T/$CASE/run.out")"
}

# Contract 2, the flaky-test record: an entry for t/b.test.sh's case flips keeps it off a card's run (flakyoff()), and
# the full run still runs it. Bugs it catches: a card's run ran the flaky case (its list had no `off` line for it), or
# the full run kept it off too, so a flaky case was never run again anywhere.
t_pmflaky() {
  local w=$T/$CASE/cards/c7
  pmsetup
  jq -cn --arg t "$(date -u +%FT%TZ)" '{entries: [{case: "t/b.test.sh: flips", source: "full test", time: $t}], filed: []}' > "$ST/flaky.json" \
    || fail "the flaky-test record"
  pmwt c7 'echo two > src/a.txt'; fx_in "tests '$w'"; [ "$RC" = 0 ] || fail "the card's run did not pass: $(cat "$T/$CASE/run.out" "$w.test" 2>&1)"
  [ "$(pmran c7)" = 't/a.test.sh: reads|t/b.test.sh: steady' ] || fail "the card's run did not keep the flaky case t/b.test.sh: flips off: ran '$(pmran c7)'"
  pmwt full; fx_in "tests '$T/$CASE/cards/full' test.full"; [ "$RC" = 0 ] || fail "the full run did not pass: $(cat "$T/$CASE/run.out")"
  [ "$(pmran full)" = 't/a.test.sh: reads|t/b.test.sh: flips|t/b.test.sh: steady' ] || fail "the full run did not run the flaky case with the others: ran '$(pmran full)'"
}

# Contract 3, the suite machine over ssh: `suite-machine check --json` reaches the box the rule names through ssh in
# batch mode (no password asked), and reads its bash, jq, git, CPUs and test slots from what the box prints. The box is
# helpers/suitehost.sh's stand-in ssh (3 CPUs, 2 test slots). Bugs it catches: the check ran here and not on the box
# (no ssh call, or this machine's figures), asked ssh in a way that can wait for a password, or read the box's facts
# wrongly (cpus or slots not 3 and 2, a need not ok).
t_pmsuitehost() {
  local out
  setup '[]'; boxsetup 3; boxrule
  out=$(loop suite-machine check --json 2>&1) || fail "suite-machine check of a box that has each need failed: $out"
  jq -e '.kind == "ssh" and .name == "box.example.com" and .ok and .cpus == 3 and .slots == 2
    and ([.needs[].need] | .[:4]) == ["ssh", "bash 5.1+", "jq", "git"] and all(.needs[]; .ok)' <<<"$out" > /dev/null \
    || fail "suite-machine check --json does not hold the box's facts (3 CPUs, 2 test slots, each need ok): $out"
  grep -qxF tester@box.example.com "$STUB/ssh-calls" && grep -qxF BatchMode=yes "$STUB/ssh-args" \
    || fail "the check did not reach tester@box.example.com over ssh in batch mode: calls $(cat "$STUB/ssh-calls" 2>&1), args $(cat "$STUB/ssh-args" 2>&1)"
}

# Contract 4, the Tests page: a card's run where t/b.test.sh's case flips fails, and passes in its run again, keeps its
# pass line as the Test step of a card that runs on its own writes it (cardlanding(), lib/cardland.sh), and the
# snapshot's tests part shows the file and case results of that line: each file's CPU seconds from the runner's
# `TESTRUN sec` lines, and under t/b.test.sh one failed step naming the case flips, which the flaky-test record now
# holds once. Bugs it catches: cardlanding()'s line lost the runner's times or the failed case (its first run's
# failure dropped there or in passrec()), or the snapshot dropped them (no row, no CPU, no failure, a failure on the
# file that passed, or no flaky count).
t_pmsnapshot() {
  local w=$T/$CASE/cards/c7 s
  pmsetup; touch "$STUB/red"; pmwt c7 'echo two > src/a.txt'
  # The real cardlanding() records the line, called as card() calls it. Stand-ins: settle() gives it its landing turn
  # (0); cardtest() runs only its own run, the real tests() and slowtests(), as cardtest() does for a card on its own
  # (its landing gates, product checks and batch are other cases' work); cardland() ends the pass after the line.
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'c=c7 n=7 wt='"$(printf %q "$w")"' br="" sprompt="Build the issue." issue=$(issue 7 2026-01-01) docpass="" mk="" mates=()
    MUTLINE="[]" MUTWHY=""
    settle() { return 0; }
    cardtest() { sec=$SECONDS; rc=0; ran=1; own=1; apart=""; queued=""; repaired=""; tskip=""; TEST_BATCH=""
      tests "$wt"; rc=$?; [ $rc != 0 ] || slowtests "$wt" || :; sec=$((SECONDS - sec)); go=""; }
    cardland() { go=end; return 0; }
    cardlanding'
  [ "$RC" = 0 ] && grep -q '"step":"test".*"result":"pass"' "$ST/cards.jsonl" \
    || fail "cardlanding(), for a run whose failed case passed in its run again, did not pass and record its line: $(cat "$T/$CASE/run.out" "$w.test" 2>&1)"
  s=$(loop snapshot --fresh) || fail "the snapshot failed: $s"
  [ "$(jq -c '[.tests.files[] | select(.file | startswith("t/")) | [.file, .cpu, .failedSteps, [.failures[].cases], .flaky]]' <<<"$s")" \
    = '[["t/a.test.sh",1.25,0,[],0],["t/b.test.sh",1.25,1,[["flips"]],1]]' ] \
    || fail "the Tests page does not show each file's CPU seconds and t/b.test.sh's flaky case flips: $(jq -c '[.tests.files[] | select(.file | startswith("t/"))]' <<<"$s"); the line $(grep '"step":"test"' "$ST/cards.jsonl")"
}

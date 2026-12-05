#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the run of the card's own changed test files before its first review (cardland.sh pretest(): tests()
# pretest, cardlist.sh listcmd() OWNONLY), the Test step's reuse of its passes (<worktree>.rerun) while it runs the rest
# of its list, and a change with no test file of its own, which goes to its review with no run.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcache.sh"
# A page of the repository says <text> (lines joined, spaces folded). Each case file that calls it defines its own,
# named after the file, as reuse.test.sh does.
pagesays_pretestreuse() { tr '\n' ' ' < "$SRC/../$1" | tr -s ' ' | grep -qF -- "$2" || fail "$1 does not say \"$2\": $3"; } # <page> <text> <what the run showed>
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# #7's build changes a.txt (linked to main's a.test.sh) and adds its own test file b.test.sh (noown: a.txt alone), and
# its review says GO (fix: a fix session after a P1 NO-GO adds a line to a.txt), with batches on (the pack's default, 8).
# Each run of a test file is a line `<reviews so far> <file>` in $STUB/tests: 0 before the first review.
# A product check copies #7's <worktree>.ready, as its landing gates read it at its turn, to $STUB/ready.seen.
# Prints `pre=<results of the test lines before the review> land=<the Test step's lines> runs=<the runs, sorted>`.
pretestrun() {
  setup "[$(issue 7 2026-01-01)]"; [ "$1" = norun ] || : > "$STUB/pretests"; echo "$GO" > "$STUB/review.1"
  tune --arg h "$STUB/seeready" '.landBatch = 8 | .checks = [$h]'
  printf '%s\n' 'for r in "$CONVEYOR_CARDS"/*-7.ready; do [ ! -e "$r" ] || cp "$r" "$STUB/ready.seen"; done' > "$STUB/seeready"; chmod +x "$STUB/seeready"
  echo 'case $(wc -l < "$STUB/sessions") in 1) echo two >> a.txt; [ -e "$STUB/noown" ] || echo "# own" > b.test.sh ;; 2) echo three >> a.txt ;; esac' > "$STUB/build"
  [ "$1" != noown ] || : > "$STUB/noown"
  [[ $1 != @(fix|told) ]] || { printf '%s\n' '[P1] a.txt:2 drops the count. Proof: line 2 reads two' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/review.1"; echo "$GO" > "$STUB/review.2"; }
  echo 'echo "$(($(cat "$STUB/reviews" 2>/dev/null | wc -l))) $CONVEYOR_TEST_FILE" >> "$STUB/tests"' > "$STUB/test-cmd"
  # told, as fix: each review's prompt is kept in $STUB/asked.<n>, and each test run prints the runner's counts and
  # writes a coverage report (the pack's test.coverage) in which a.txt:2, the build's line, is not reached.
  # stub: the shared codex keeps each review's prompt by its number, as the case reads the first review's and the second's apart
  [ "$1" != told ] || { sed -i 's|^cat > /dev/null; echo x >> "$STUB/reviews";|echo x >> "$STUB/reviews"; cat > "$STUB/asked.$(wc -l < "$STUB/reviews")";|' "$STUB/codex"
    tune --arg p "$STUB/cov.info" '.test.coverage = {format: "lcov", path: $p}'
    echo 'printf "%s\n" "test-changed: 1 test file(s) selected" "test-changed: root totals: tests 3, pass 2, fail 0, skipped 1"; printf "%s\n" SF:a.txt DA:1,1 DA:2,0 end_of_record > "$STUB/cov.info"' >> "$STUB/test-cmd"; }
  # loop: only card()'s loop runs the tests before the review, the review and the Test step that keeps that run's passes
  loop run --only 7 >/dev/null || fail "run of #7 ($1) exited non-zero"
  cp "$STUB/ready.seen" "$T/$CASE/ready.seen" 2>/dev/null || :
  echo "pre=$(st 'select(.issue == 7 and (.step == "test" or (.step == "start" and .of == "test")) and .before == "review") | "\(.step):\(.result)"' | paste -sd , -)" \
    "land=$(st 'select(.issue == 7 and .step == "test" and .before == null) | {result, reused}' | jq -sc .)" \
    "runs=$(sort "$STUB/tests" 2>/dev/null | paste -sd , -)"
}
# Issue 2169 D1, D2, D3. Bugs it catches: the run before the review ran the files the links give (a.test.sh) too; the
# Test step ran b.test.sh again, though it passed before the GO review on the same change; the Test step ran nothing,
# taking the run before the review for the whole list (a.test.sh never ran on the landing).
t_pretestreuse() {
  pretestrun go > "$T/$CASE/pretest.out"; t=$(<"$T/$CASE/pretest.out") # in this shell: the gather() check below needs its main ($R)
  [ "$t" = 'pre=start:ok,test:pass land=[{"result":"pass","reused":null}] runs=0 b.test.sh,1 a.test.sh' ] \
    || fail "the run before the review did not run only #7's own b.test.sh, or the Test step did not keep that pass and run only a.test.sh: $t"
  # Bug it catches: the pass before the review marked the card tested (and alone) at the review, before its landing
  # gates ran and with only its own files run, so settle() skipped its gates and no Test step ran the rest of its list.
  jq -e '.tested != true and .alone != true' "$T/$CASE/ready.seen" > /dev/null \
    || fail "the pass before the review marked #7 tested or alone before its Test step: $(cat "$T/$CASE/ready.seen" 2>/dev/null)"
  # gather() on a ready record that says alone: r7 waits alone, r9 with the same record less alone, each a live claim
  # on a.txt; c8, ready on a.txt, makes its batch. Bug it catches: gather() took a candidate whose ready record says
  # alone (its `.ready.alone != true`).
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$R"; for w in r7 r9 c8; do echo "{\"pid\":$$,\"paths\":[\"a.txt\"]}" > "$CARDS/$w.claim"; done; rm -f "$CARDS/land.turn"
    jq -c ".tested = true" "$T/$CASE/ready.seen" > "$CARDS/r9.ready"; jq -c ".alone = true" "$CARDS/r9.ready" > "$CARDS/r7.ready"; jq -c ".issue = 8" "$CARDS/r9.ready" > "$CARDS/c8.ready"
    gather c8 "$CARDS/c8" $$ | sed "s/^/took /"'
  [ "$(grep '^took ' "$T/$CASE/run.out" | sort | paste -sd , -)" = 'took c8,took r9' ] \
    || fail "#8's batch (gather c8, with r7 ready alone and r9 ready, all on a.txt) did not take r9 alone: $(cat "$T/$CASE/run.out")"
  pagesays_pretestreuse docs/cards.md 'its Test step does not run those test files again' "$t"
}
# Issue 2169 D3. Bugs it catches: a card whose change adds or changes no test file still began a test run (and took a
# test slot) before its review; its Test step did not run its linked a.test.sh.
t_pretestnoown() {
  t=$(pretestrun noown); [ "$t" = 'pre= land=[{"result":"pass","reused":null}] runs=1 a.test.sh' ] \
    || fail "a change with no test file of its own ran tests before its review, or its Test step did not run a.test.sh: $t"
}
# Issue 1744 D3. Bug it catches: the Test step kept the passes from before a NO-GO whose fix changed a.txt. The
# fixture's pack sets no test.changed, so no command says which kept passes still stand (testlist.sh runfiles()):
# the Test step runs each file of its list.
t_pretestfixrun() {
  t=$(pretestrun fix); [ "$t" = 'pre=start:ok,test:pass land=[{"result":"pass","reused":null}] runs=0 b.test.sh,2 a.test.sh,2 b.test.sh' ] \
    || fail "the fix after a NO-GO changed a.txt, and the Test step did not run its list again: $t"
}
# Issue 2897 D1. Bugs it catches: the review right after the run before it was not told that run's counts or the
# changed lines no test reached (a.txt:2); the review after the fix round, which no test run came before, was told
# them again, from a run of a change the fix has since replaced.
t_pretesttold() {
  local h="# The card's tests before this review"
  pretestrun told > "$T/$CASE/told.out"; t=$(<"$T/$CASE/told.out") # in this shell: the checks below read its $STUB
  [ "$t" = 'pre=start:ok,test:pass land=[{"result":"pass","reused":null}] runs=0 b.test.sh,2 a.test.sh,2 b.test.sh' ] \
    || fail "#7 (told) did not run b.test.sh before its first review and its list after the fix: $t"
  grep -qxF "$h" "$STUB/asked.1" && grep -qxF 'The engine ran the test files that the card'"'"'s change adds or changes before this review. Counts: 3 tests, 2 passed, 0 failed, 1 skipped, from 1 test file.' "$STUB/asked.1" \
    && grep -qxF -- '- a.txt: 2' "$STUB/asked.1" || fail "the first review of #7 was not told the run's counts and a.txt:2 as not reached: $(grep -A4 -F "$h" "$STUB/asked.1")"
  [ -s "$STUB/asked.2" ] && ! grep -qF "$h" "$STUB/asked.2" || fail "the review after the fix round was told the run before the first review: $(grep -A4 -F "$h" "$STUB/asked.2")"
}
# Issue 2897 D1, odd data. Bugs it catches: a run whose output gives no counts, or a coverage file of no shape
# uncovered.py writes, put a wrong or empty line in the review's section; an unknown coverage lost its reason; a
# second uncovered file was dropped. It calls pretestseen() alone on each file pair: no card runs.
t_pretestseenodd() {
  local w=$T/$CASE/w x
  told() { ( eval "$(sed -n '/^testcounts() {/,/^}/p' "$SRC/lib/records.sh")"; . "$SRC/lib/judgerun.sh"; pretestseen "$w" ); } # as pretest() calls it
  mkdir -p "$T/$CASE" || fail "the case folder could not be made"
  x=$(told); [ "$x" = $'\n\n'"# The card's tests before this review"$'\n'"The engine ran the test files that the card's change adds or changes before this review. The runner printed no counts." ] \
    || fail "with no test output and no coverage file, pretestseen gave: $x"
  printf '%s\n' 'test-changed: 2 test file(s) selected' 'test-changed: root totals: tests 4, pass 3, fail 1, skipped 0' > "$w.test"
  printf '%s\n' '{"uncovered":[{"file":"a.sh","lines":"3-5, 9"},{"file":"b.py","lines":"10"}],"count":5,"checked":8}' > "$w.uncovered"
  x=$(told); [ "$(tail -n 3 <<<"$x")" = $'The changed lines that no test reached (the coverage report):\n- a.sh: 3-5, 9\n- b.py: 10' ] \
    && grep -qF 'before this review. Counts: 4 tests, 3 passed, 1 failed, 0 skipped, from 2 test files.' <<<"$x" \
    || fail "with counts and two uncovered files, pretestseen gave: $x"
  echo '{"unknown":"the test run wrote no coverage report"}' > "$w.uncovered"
  x=$(told); [ "$(tail -n 1 <<<"$x")" = 'The changed lines that no test reached are unknown: the test run wrote no coverage report' ] || fail "with an unknown coverage, pretestseen gave: $x"
  for u in '{"uncovered":"a.sh"}' '{"uncovered":["a.sh"]}' '{"uncovered":[{"file":"a.sh","lines":3}]}' '{"uncovered":[],"count":0,"checked":2}' 'not json' ''; do
    printf '%s\n' "$u" > "$w.uncovered"
    x=$(told); [ "$(tail -n 1 <<<"$x")" = 'The engine ran the test files that the card'"'"'s change adds or changes before this review. Counts: 4 tests, 3 passed, 1 failed, 0 skipped, from 2 test files.' ] \
      || fail "with the coverage file '$u', pretestseen gave a coverage line: $x"
  done
}
# A run before the review in which a file did not run (testfails() notRun: the shared stub's default) keeps no pass of
# it. Bug it catches: the Test step took b.test.sh as passed and did not run it.
t_pretestnotrun() {
  t=$(pretestrun norun); [ "$t" = 'pre=start:ok,test:pass land=[{"result":"pass","reused":null}] runs=1 a.test.sh,1 b.test.sh' ] \
    || fail "a run before the review with a file not run was kept at the Test step: $t"
}
# Card c7 changes t_xone of t/x.test.sh; the links key t/*.test.sh gives each test file the case xtwo of t/x.test.sh
# (as this repository links each engine case file to testcountrunner.test.sh#casefnclash), and the map gives the change
# t/y.test.sh. A kept list (<worktree>.rerun, as resumeplan() copies it from a landing run) holds <kept>, its lines
# split by \n. The run before the review (tests() pretest) then the Test step (tests()), each file's command a stub
# that, as the pack's runners do (lib/filerun.sh; .conveyor/test-changed.sh --file, its `again`), runs the cases its
# CONVEYOR_TEST_RERUN list names `fail` of it in place of those CONVEYOR_TEST_CASES names (all its cases with none),
# less those the list names `ok`. Each run of a case is a line `<file> <case>`: the pretest's in $T/$CASE/pre, the Test
# step's in $T/$CASE/ran; the list the pretest left in $T/$CASE/kept.
pretestpart() { # <kept>
  setup '[]'
  local w=$T/$CASE/cards/c7
  mkdir -p "$R/t" && printf 't_xone() {\n  :\n}\nt_xtwo() {\n  :\n}\n' > "$R/t/x.test.sh" && printf 't_yone() {\n  :\n}\n' > "$R/t/y.test.sh" \
    || fail "main's files could not be written"
  linkset '{"t/*.test.sh": ["t/x.test.sh#xtwo"]}'; cachelistsetup t/x.test.sh t/y.test.sh
  # shellcheck disable=SC2016 # expanded by each file's run
  printf '%s\n' 'cs=$(printf "%s\n" "${CONVEYOR_TEST_CASES:-}" | awk -F "\t" -v f="$1" '"'"'$1 == f { print $2 }'"'"')' \
    '[ -n "$cs" ] || cs=$(sed -n "s/^t_\([a-z]*\)() {.*/\1/p" "$1")' \
    'fc=$(awk -F "\t" -v f="$1" '"'"'$1 == "fail" && $2 == f && $3 != "" { print $3 }'"'"' "${CONVEYOR_TEST_RERUN:-/dev/null}" 2>/dev/null); [ -z "$fc" ] || cs=$fc' \
    'for c in $cs; do grep -qxF "$(printf "ok\t%s\t%s" "$1" "$c")" "${CONVEYOR_TEST_RERUN:-/dev/null}" 2>/dev/null || echo "$1 $c" >> "$RAN"; done' > "$T/$CASE/each.sh"
  tune --arg c "RAN=$T/$CASE/ran bash $T/$CASE/each.sh" '.test.fileCommand = $c'
  # The list's head is that of the same staged change on the same HEAD (tests()'s p, b and t), as the landing run of
  # the kept patch left it, so the pretest keeps it as it is (testlist.sh rerunsince()).
  printf 't_xone() {\n  echo one\n}\nt_xtwo() {\n  :\n}\n' > "$w/t/x.test.sh" && git -C "$w" add -A \
    && printf 'change\t%s\nbase\t%s\ntree\t%s\n%b\n' "$(git -C "$w" diff --cached --binary --no-renames HEAD | git hash-object --stdin)" \
      "$(git -C "$w" rev-parse HEAD)" "$(git -C "$w" write-tree)" "$1" > "$w.rerun" \
    || fail "the card's change could not be staged"
  # shellcheck disable=SC2016 # expanded in cachelistrun's shell
  LASTPASS='' cachelistrun 'testsel() { printf "%s\n" "{\"by\": \"map\"}" t/x.test.sh t/y.test.sh; }
    tests "$wt" "" pretest > /dev/null || echo "pretest failed"; mv "$T/$CASE/ran" "$T/$CASE/pre"; cp "$wt.rerun" "$T/$CASE/kept"
    tests "$wt" > /dev/null || echo "the Test step failed"'
}
# A kept failure of t/y.test.sh, a file the change does not own. Bugs it catches: the run before the review ran
# t/y.test.sh again from the kept list (failsleft()); its pass of xone alone was kept as a pass of all of t/x.test.sh,
# so the Test step never ran xtwo, which the link adds (#2169).
t_pretestpartcase() {
  pretestpart 'fail\tt/y.test.sh\tyone'
  [ "$(cat "$T/$CASE/pre" 2>&1)" = 't/x.test.sh xone' ] \
    || fail "the run before the review of a change to t_xone (kept list: fail t/y.test.sh yone) did not run xone alone: $(cat "$T/$CASE/pre" "$T/$CASE/run.out" 2>&1)"
  grep -qxF $'ok\tt/x.test.sh\txone' "$T/$CASE/kept" && ! grep -q $'^pass\tt/x.test.sh$' "$T/$CASE/kept" \
    || fail "the pass of xone alone before the review was not kept as xone's pass alone: $(cat "$T/$CASE/kept" 2>&1)"
  [ "$(sort "$T/$CASE/ran" 2>&1 | paste -sd , -)" = 't/x.test.sh xtwo,t/y.test.sh yone' ] \
    || fail "the Test step after the run of xone alone did not run xtwo (the link's case) and t/y.test.sh, and only those: $(cat "$T/$CASE/ran" "$T/$CASE/run.out" 2>&1)"
}
# The landing run failed xtwo, the link's case of the card's own t/x.test.sh (as casefnclash of testcountrunner.test.sh,
# when a card edits only its t_testcountinner), and yone; the file passed whole before. Bug it catches: the run before
# the review gave the runner the kept `fail` lines, so it ran xtwo in place of xone, the changed case, and the pretest
# then kept xone as passed (partkept()) though it never ran.
t_pretestkeptlink() {
  pretestpart 'pass\tt/x.test.sh\nfail\tt/x.test.sh\txtwo\nfail\tt/y.test.sh\tyone'
  [ "$(cat "$T/$CASE/pre" 2>&1)" = 't/x.test.sh xone' ] \
    || fail "the run before the review of a change to t_xone (kept list: pass t/x.test.sh, fail t/x.test.sh xtwo, fail t/y.test.sh yone) did not run xone alone: $(cat "$T/$CASE/pre" "$T/$CASE/run.out" 2>&1)"
  grep -qxF $'ok\tt/x.test.sh\txone' "$T/$CASE/kept" && ! grep -qE $'^(pass\tt/x.test.sh|ok\tt/x.test.sh\txtwo)$' "$T/$CASE/kept" \
    || fail "the pretest's list did not keep xone's pass alone of t/x.test.sh: $(cat "$T/$CASE/kept" 2>&1)"
  [ "$(sort "$T/$CASE/ran" 2>&1 | paste -sd , -)" = 't/x.test.sh xtwo,t/y.test.sh yone' ] \
    || fail "the Test step after the run of xone alone did not run xtwo (the link's case, which failed at landing) and t/y.test.sh, and only those: $(cat "$T/$CASE/ran" "$T/$CASE/run.out" 2>&1)"
}

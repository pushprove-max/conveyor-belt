#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the Test step runs the cases that did not pass once more before any fix session, and what passed is
# not run again (tests()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/rerun.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/wait.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcache.sh"

# The owner, from 186 test runs: every failed run of a day passed on the next run, and most fix sessions it started
# made no edit. A failing case runs once more, alone, before any fix session; when it passes there is none, and the
# card's test line says it passed on re-run and which case had failed, never a plain pass.
t_rerunpass() {
  rerunsetup '1 fail flaky'; rerunfiles
  # The run again's live record, once watch() has written it (#433).
  # shellcheck disable=SC2016 # expanded where the test command sources it
  echo '[ "$n" != 2 ] || { v=${CONVEYOR_TEST_LOG%.testlog}.live; i=0; until jq -e .before "$v" > /dev/null 2>&1 || [ $i -ge 100 ]; do sleep 0.1; i=$((i + 1)); done; cp "$v" "$STUB/live.2"; }' > "$STUB/pre" # sleep: the stub test command's own poll, run where wait.sh is not loaded
  loop run 1 > /dev/null || fail "run exited non-zero"
  # Bug it catches (#433): the run again restarted the live record, so the Board and /units lost the first run's time.
  jq -e '.before | type == "number"' "$STUB/live.2" > /dev/null || fail "the run again's live record has not the first run's seconds: $(cat "$STUB/live.2")"
  [ "$(ran 1)" = "one two flaky three" ] || fail "the first run did not run the whole selection: $(ran 1)"
  [ "$(ran 2)" = flaky ] || fail "the run again did not run the failed case alone: $(ran 2)"
  [ "$(ran 3)" = "" ] || fail "a third run ran: $(ran 3)"
  [ "$(sed 1,3d "$STUB/rerun.2" | tr '\t\n' ':|')" = "pass:a.test|pass:c.test|fail:b.test:flaky|" ] || fail "the run again was not told what passed and what failed: $(cat "$STUB/rerun.2")"
  [ "$(wc -l < "$STUB/sessions")" = 1 ] || fail "a session beside the build ran: $(cat "$STUB/sessions")"
  [ "$(st 'select(.step == "fix") | .step' | wc -l)" = 0 ] || fail "a fix session started"
  [ "$(st 'select(.step == "test" and .before == null) | .result' | tr '\n' ' ')" = "pass " ] || fail "not one test line that passed: $(st 'select(.step == "test" and .before == null) | .result')"
  [ "$(tline 1 .reason)" = "passed on re-run: b.test: flaky" ] || fail "the test line does not say it passed on re-run, naming the case: $(tline 1 .reason)"
  [ "$(tline 1 '.rerun | [.exit, (.failures.files | map("\(.file):\(.cases | map(.name) | join(","))"))] | tojson')" = '[1,["b.test:flaky"]]' ] \
    || fail "the test line does not keep the first run's exit and failing case: $(tline 1 .rerun)"
  # Bug it catches (#228): the run again overwrote the first run's output, so a flaky failure had none for the judge or
  # the Board's Fix failures preview.
  [[ "$(tline 1 '.rerun.tail')" == *"FAIL [flaky]: wrong"* ]] || fail "the test line does not keep the first run's output: $(tline 1 .rerun)"
  st 'select(.step == "landed") | .step' | grep -q landed || fail "the card did not land"
  loop check || fail "the record check refuses a test line with its first run"
  # The Board draws the card's Test step and its tests bar from these: each says it passed on re-run. The run before
  # the first review (pretest(), lib/cardland.sh) has its own tests passed record first; the Test step's is the last.
  [ "$(loop snapshot --fresh | jq -c '.landed[0].track | [.steps[3].rerun, ([.records[] | select(.name == "tests passed")] | last | .rerun)]')" = '[true,true]' ] \
    || fail "the card's track does not say its tests passed on re-run: $(loop snapshot --fresh | jq -c '.landed[0].track | [.steps, .records]')"
  # Bug: a later line that reused that pass (card(): reused, as after giving way) drew the Test step as a plain pass.
  jq -c 'if .step == "test" then ., (del(.rerun, .reason) + {reason: "", reused: true}) else . end' "$ST/cards.jsonl" > "$STUB/cards.new" \
    && mv "$STUB/cards.new" "$ST/cards.jsonl"
  [ "$(st 'select(.step == "test" and .before == null) | .reused // false' | tr '\n' ' ')" = "false true " ] || fail "the reused pass line was not added: $(st 'select(.step == "test" and .before == null)')"
  [ "$(loop snapshot --fresh | jq -c '.landed[0].track.steps[3].rerun')" = true ] \
    || fail "a pass reused after a pass on re-run erased it from the card's Test step: $(loop snapshot --fresh | jq -c '.landed[0].track.steps[3]')"
}

# A case that fails again on its run again goes to its fix session, as before. The fix edits only the file under test,
# a.txt (the map's a.test): the run after it is of the case that had failed and a.test's cases, and no other; c.test,
# which passed and which no changed file selects, is kept as passed (the owner, 2026-11-13: #325 had one failing case
# of its selection, and after its fix the whole selection would have run again).
t_rerunfail() {
  rerunsetup '1 fail flaky' '2 fail flaky'; rerunfiles
  local m1; m1=$(git -C "$R" rev-parse HEAD)
  loop run 1 > /dev/null || fail "run exited non-zero"
  [ "$(ran 2)" = flaky ] || fail "the run again did not run the failed case alone: $(ran 2)"
  # Issue 582: main did not move, so the card is not moved onto it before its fix (t_mainfixed: main moved): the fix
  # and the run after it are on the commit it was built on, told of no change of main's.
  [ "$(sed -n 's/^base\t//p' "$STUB/rerun.3")" = "$m1" ] && ! grep -q $'^main\t' "$STUB/rerun.3" \
    || fail "a card on a main that had not moved was moved before its fix: $(cat "$STUB/rerun.3" 2>&1)"
  [ "$(st 'select((.step == "test" and .before == null) or .step == "fix") | "\(.step) \(.result)"' | tr '\n' ,)" = "test fail,fix ok,test pass," ] \
    || fail "the failed run again did not start a fix session before the tests ran again: $(st 'select((.step == "test" and .before == null) or .step == "fix") | "\(.step) \(.result)"' | tr '\n' ,)"
  [ "$(wc -l < "$STUB/sessions")" = 2 ] || fail "not a build and one fix session: $(cat "$STUB/sessions")"
  [ "$(tline 1 '[.rerun.exit, (.rerun.failures.files | map(.file)), (.failures.files | map("\(.file):\(.cases | map(.name) | join(","))"))] | tojson')" = '[1,["b.test"],["b.test:flaky"]]' ] \
    || fail "the failed line does not keep both runs: $(tline 1 tojson)"
  # Before the fix, the case's file ran on main (mainred.sh verdicts()), alone and whole, and passed there: the card's to fix, and
  # no P0.
  [ "$(ran main)" = flaky ] && [ "$(sed -n 's/^fail\t//p' "$STUB/rerun.main" | tr '\t\n' ':|')" = "b.test|" ] \
    || fail "the failing case was not run alone on main: $(ran main): $(cat "$STUB/rerun.main" 2>&1)"
  [ "$(tline 1 '[.verdicts, (.mainRun | keys)] | tojson')" = '[[{"case":"b.test: flaky","verdict":"card"}],["exit","sec","sha"]]' ] \
    || fail "the failed line does not say the case passed on main: $(tline 1 tojson)"
  [ ! -s "$STUB/filed" ] || fail "a case that passed on main filed an issue: $(cat "$STUB/filed")"
  [ "$(ran 3)" = "one two flaky" ] || fail "the run after a fix of a.txt was not of the failed case and a.test's cases alone: $(ran 3)"
  [ "$(grep -E $'^(pass|fail|changed)\t' "$STUB/rerun.3" | tr '\t\n' ':|')" = "pass:a.test|pass:c.test|fail:b.test:flaky|changed:a.txt|" ] \
    || fail "the run after the fix was not told what passed, what failed and the file the fix changed: $(cat "$STUB/rerun.3" 2>&1)"
  # Its test line says how many cases ran (3) and how many passes were kept from the run before (c.test's three).
  [ "$(tline 2 '.selected | [.cases, .kept] | tojson')" = '[3,1]' ] || fail "the test line after the fix does not say what ran and what was kept: $(tline 2 .selected)"
  [ "$(tline 2 '.rerun // "none"')" = none ] || fail "a run that passed first time says it was run again: $(tline 2 tojson)"
  # The run before the first review (pretest(), lib/cardland.sh) has its own tests passed record too: no pass of the card's is drawn so.
  [ "$(loop snapshot --fresh | jq -c '.landed[0].track | [.steps[3].rerun, ([.records[] | select(.name == "tests passed") | .rerun] | unique)]')" = '[null,[null]]' ] \
    || fail "a card whose last run passed first time is drawn as passed on re-run: $(loop snapshot --fresh | jq -c '.landed[0].track | [.steps, [.records[] | select(.name | startswith("tests"))]]')"
}

# A run killed part-way (its time ran out in b.test) runs again only what had not passed: the file it was in and the
# file it never began, not the file that passed. b.test's case stalls with no shortcut, so the loop's own clock
# (testclock) must cut the run at testTimeout (2 s): a clock that never fired let the case end after 30 s and pass, and
# the first run ran c.test too.
t_rerunkilled() {
  rerunwt 'echo two >> a.txt' '1 stall flaky'
  tuned '.tunables.testTimeout = 2' rerunstep || fail "the test step did not pass on its run again: $(ran 2)"
  [ "$(ran 1)" = "one two flaky" ] || fail "the first run was not cut off in b.test: $(ran 1)"
  [ "$(ran 2)" = "flaky three" ] || fail "the run again did not run just the cases that had not passed: $(ran 2)"
  [ "$(jq -c '[.reason, .rerun.exit, .rerun.failures.timeout.file]' "$T/$CASE/cards/c7.firstrun")" = '["passed on re-run: b.test",124,"b.test"]' ] \
    || fail "the test line does not say it passed on re-run after a timeout in b.test: $(cat "$T/$CASE/cards/c7.firstrun" 2>&1)"
}

# A fix session that left the staged change as it was: the run after it covers only the cases that had not passed.
t_rerunsame() {
  rerunwt 'echo two >> a.txt' '1 fail flaky' '2 fail flaky'
  ! rerunstep || fail "the first test step passed"
  rerunstep || fail "the step after a fix that made no edit did not pass: $(ran 3)"
  [ "$(ran 3)" = flaky ] || fail "the run after a fix that left the change as it was did not run only the case that had not passed: $(ran 3)"
  [ "$(sed 1,3d "$STUB/rerun.3" | tr '\t\n' ':|')" = "pass:a.test|pass:c.test|fail:b.test:flaky|" ] || fail "the run after the fix was not told what passed: $(cat "$STUB/rerun.3" 2>&1)"
}

# Bug: the change was told apart by its patch id, which is blind to whitespace, so a fix session that changed only
# spaces (`"a b"` to `"ab"`) kept what the run before passed, and the run after it skipped tests of the new change.
# The trees are compared, so a.txt is a file the fix changed and a.test's cases run again.
t_rerunspace() {
  rerunwt 'echo "a b" > a.txt' '1 fail flaky' '2 fail flaky'
  ! rerunstep || fail "the first test step passed"
  rerunedit 'echo ab > a.txt'; rerunstep || fail "the step after the fix did not pass: $(ran 3)"
  [ "$(grep $'^changed\t' "$STUB/rerun.3")" = $'changed\ta.txt' ] && [ "$(ran 3)" = "one two flaky" ] \
    || fail "the run after a fix that changed only whitespace did not run the changed file's tests: $(ran 3): $(cat "$STUB/rerun.3" 2>&1)"
}

# The next <n> `git write-tree` calls fail, as one did under a release suite's load (the index locked, or no room),
# through a git on PATH that fails them and runs the real git for everything else; $STUB/notree.hit holds a line for
# each call it failed, $STUB/notree.n holds <n>. With <n> 0 it fails none. The failing git is made once: made again,
# `command -v git` would find it in place of the real git, and it would run itself for ever.
rerunnotree() { # <n>
  local g
  if [ ! -e "$STUB/bin/git" ]; then
    g=$(command -v git) && mkdir -p "$STUB/bin" || fail "the failing git could not be made"
    printf '#!/usr/bin/env bash\nfor a; do [ "$a" != write-tree ] || [ "$(wc -l < %q)" -ge "$(cat %q)" ] || { echo >> %q; exit 128; }; done\nexec %q "$@"\n' \
      "$STUB/notree.hit" "$STUB/notree.n" "$STUB/notree.hit" "$g" > "$STUB/bin/git" && chmod +x "$STUB/bin/git" || fail "the failing git could not be made"
    PATH=$STUB/bin:$PATH
  fi
  echo "$1" > "$STUB/notree.n" && : > "$STUB/notree.hit" || fail "the failing git could not be set to fail $1 write-tree(s)"
}
rerunfailed() { wc -l < "$STUB/notree.hit" | tr -d ' '; } # how many write-trees the failing git failed
# Bug (issue 788, t_rerunspace's failure in a release run): a test step whose tree could not be read kept a list
# naming no tree; the step after a fix could not compare trees, its refused full run kept every pass, and the fix's
# changed file (a.txt) ran none of its tests. A list with no tree is not kept, so that step runs the whole selection
# (but flaky, which passed on re-run and is kept off as flaky). The tree is read again twice before it is given up,
# so these cases fail it every time.
t_rerunnotree() {
  rerunwt 'echo two >> a.txt' '1 fail flaky'
  rerunnotree 9; rerunstep; [ "$(rerunfailed)" = 3 ] || fail "the first test step did not read the tree three times: failed $(rerunfailed)"
  rerunnotree 0; rerunedit 'echo three >> a.txt'; rerunstep || fail "the step after the fix did not pass: $(ran 3)"
  [ "$(ran 3)" = "one two three" ] || fail "the step after a step with no tree did not run the whole selection: $(ran 3): $(cat "$STUB/rerun.3" 2>&1)"
}
# Bug (issue 788): the step after a fix, whose own tree could not be read, rewrote the list as a refused full run with
# no tree in it: it kept every pass, so a.txt's tests did not run after the fix, nor in the step after it.
t_rerunnotreefix() {
  rerunwt 'echo two >> a.txt' '1 fail flaky' '2 fail flaky'
  ! rerunstep || fail "the first test step passed"
  rerunedit 'echo three >> a.txt'; rerunnotree 9; rerunstep || fail "the step after the fix did not pass: $(ran 3)"
  [ "$(rerunfailed)" = 3 ] || fail "the step after the fix did not read the tree three times: failed $(rerunfailed)"
  [ "$(ran 3)" = "one two flaky three" ] && [ ! -e "$T/$CASE/cards/c7.rerun" ] \
    || fail "the step after a fix with no tree kept a list or did not run the whole selection: $(ran 3): $(cat "$T/$CASE/cards/c7.rerun" 2>&1)"
}
# Bug it catches (issue 1328): one failed read of the tree, as under a suite's load, dropped the list, so the step
# after the first one ran the whole selection (one two flaky three) in place of the cases it had to run: a flaky
# failure of rerunfixkept. A tree that fails once is read again, and the list is kept.
t_rerunnotreeonce() {
  rerunwt 'echo two >> a.txt' '1 fail flaky' '2 fail flaky'
  rerunnotree 1; ! rerunstep || fail "the first test step passed"
  [ "$(rerunfailed)" = 1 ] || fail "the first test step did not read the tree: failed $(rerunfailed)"
  rerunedit 'echo three >> a.txt'; rerunstep || fail "the step after the fix did not pass: $(ran 3)"
  [ "$(ran 3)" = "one two flaky" ] || fail "the step after a step whose tree was read at the second try did not keep its list: $(ran 3): $(cat "$STUB/rerun.3" 2>&1)"
}

# A file that had passed and runs again after the fix for the file it changed, and now fails, is not kept as passed
# without its failed case: the run again after it runs that case. Were the old pass kept alone, the run again would
# skip a.test and pass with `one` failing.
t_rerunfixkept() {
  rerunwt 'echo two >> a.txt' '1 fail flaky' '2 fail flaky' '3 fail one'
  ! rerunstep || fail "the first test step passed"
  rerunedit 'echo three >> a.txt'; rerunstep || fail "the step after the fix did not pass on its run again: $(ran 4)"
  [ "$(ran 3)" = "one two flaky" ] || fail "the run after the fix was not of the failed case and a.test's cases: $(ran 3)"
  [ "$(sed 1,3d "$STUB/rerun.4" | tr '\t\n' ':|')" = "pass:a.test|pass:b.test|pass:c.test|ok:a.test:two|fail:a.test:one|" ] \
    || fail "the run again was not told that a.test's case failed: $(cat "$STUB/rerun.4" 2>&1)"
  [ "$(ran 4)" = one ] || fail "the run again did not run the case that failed after the fix: $(ran 4)"
}

# Bug: a failed run after a fix dropped every pass the list kept of a file that ran in it, so the cases of that file
# the fix did not select ran again (the engine's runner: a fix of one engine file failed one of its cases, and the
# cases of the card's other files ran again). The fix edits x.txt, which selects a.test's case one alone; one fails
# again, and two, which passed and did not run, stays kept.
t_rerunfixcase() {
  rerunwt 'echo two >> a.txt' '1 fail one' '2 fail one' '3 fail one'
  ! rerunstep || fail "the first test step passed"
  rerunedit 'echo x >> x.txt'; rerunstep || fail "the step after the fix did not pass on its run again: $(ran 4)"
  [ "$(grep $'^changed\t' "$STUB/rerun.3")" = $'changed\tx.txt' ] && [ "$(ran 3)" = one ] \
    || fail "the run after the fix was not of the failed case alone: $(ran 3): $(cat "$STUB/rerun.3" 2>&1)"
  [ "$(sed 1,3d "$STUB/rerun.4" | tr '\t\n' ':|')" = "pass:b.test|pass:c.test|ok:a.test:two|fail:a.test:one|" ] \
    || fail "the run again after a failed run after the fix was not told a.test's two still passed: $(cat "$STUB/rerun.4" 2>&1)"
  [ "$(ran 4)" = one ] || fail "the run again ran more than the case that failed: $(ran 4)"
}

# A fix that also edits a file of the "all" area (core.txt, in the map as `all`) runs the whole selection again.
t_rerunfixall() {
  rerunwt 'echo two >> a.txt' '1 fail flaky' '2 fail flaky'
  ! rerunstep || fail "the first test step passed"
  rerunedit 'echo two >> a.txt; echo x >> core.txt'; rerunstep || fail "the step after the fix did not pass: $(ran 3)"
  [ "$(ran 3)" = "one two flaky three" ] || fail "the run after a fix of a file of the \"all\" area was not of the whole selection: $(ran 3)"
}

# A fix that edits only a test file (c.test, which had passed) runs the case that had failed and that file's cases;
# a.test, whose file the fix did not touch, is kept as passed. Bug it catches (issue 1241): the change now has a test
# file of its own, so the card's list was c.test alone (listcmd(): by own), and b.test, whose case had failed, did not
# run again: the step passed with flaky not run. The failed file runs after the list's own.
t_rerunfixtest() {
  rerunwt 'echo two >> a.txt' '1 fail flaky' '2 fail flaky'
  ! rerunstep || fail "the first test step passed"
  rerunedit 'echo x >> c.test'; rerunstep || fail "the step after the fix did not pass: $(ran 3)"
  [ "$(grep $'^changed\t' "$STUB/rerun.3")" = $'changed\tc.test' ] || fail "the run after the fix was not told the one file the fix changed: $(cat "$STUB/rerun.3" 2>&1)"
  [ "$(ran 3)" = "three flaky" ] || fail "the run after a fix of a test file alone was not of the failed case and that file's cases: $(ran 3)"
}

# Bug it catches (#1461 B-R336): a.test passed whole in the first step and its pass was kept; the fix edits x.txt,
# which selects a.test's case one, so the run after the fix ran that case, which a runner gives no time (not every
# case ran). a.test went on the test line as carried, so the test judge took that step as one that did not run it.
# c.test, kept and not run, is carried. Each file run whole is timed, as the engine's runner times it ($STUB/pre).
# The line gives a.test no time (the first step's time of it, from .oldtimes, would read as this step's) and names it
# partial, so the test judge still takes that step as one that ran it (testaction.sh testfacts()).
t_rerunfixpart() {
  rerunwt 'echo two >> a.txt' '1 fail flaky' '2 fail flaky'
  # shellcheck disable=SC2016 # expanded where the test command sources it
  echo 'grep -qxF "pass	$CONVEYOR_TEST_FILE" "$RR" || printf "TESTRUN sec\t%s\t1\t1\n" "$CONVEYOR_TEST_FILE" >> "$L"' > "$STUB/pre"
  ! rerunstep || fail "the first test step passed"
  rerunedit 'echo x >> x.txt'; rerunstep || fail "the step after the fix did not pass: $(ran 3)"
  [ "$(ran 3)" = "one flaky" ] || fail "the run after the fix did not run a.test's case one and the failed case: $(ran 3)"
  # The files the test line names carried (testlist.sh carriedrec(), which card() adds to it).
  [ "$(jq -c . "$T/$CASE/cards/c7.oldfiles" 2>&1)" = '["c.test"]' ] \
    || fail "the run after the fix, which ran a case of a.test, names it carried (or does not name c.test, which it did not run): $(cat "$T/$CASE/cards/c7.oldfiles" 2>&1)"
  [ "$(jq -c '[(.clocks, .times | objects | has("a.test")), .partial]' "$T/$CASE/cards/c7.slowrec" 2>&1)" = '[false,false,["a.test"]]' ] \
    || fail "the run after the fix, which ran only a case of a.test, gives it the first step's time as its own, or does not name it partial: $(cat "$T/$CASE/cards/c7.slowrec" 2>&1)"
  # Bug it catches: the card then joins a landing batch with no case left to run (claim.sh: norun(), which removes the
  # step's logs) before card() writes its passing line (cardland.sh: slowrec()), and the line lost a.test's partial
  # mark, read again from the logs, not from the list slowtests() saved.
  ( set -- run; export HERE=$SRC CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
    eval "$(sed -n '/^\. "\$HERE\/lib\/portable.sh"/,/^\. "\$HERE\/lib\/records.sh"/p' "$SRC/conveyor.sh"; grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")"
    names || exit 1; norun "$T/$CASE/cards/c7" "no case to run"; slowrec "$T/$CASE/cards/c7" ) > "$T/$CASE/cards/c7.batchrec" 2>/dev/null
  [ "$(jq -c .partial "$T/$CASE/cards/c7.batchrec" 2>&1)" = '["a.test"]' ] \
    || fail "after a landing batch that ran no case (norun), the passing line of the step that ran only a case of a.test does not name it partial: $(cat "$T/$CASE/cards/c7.batchrec" 2>&1)"
}

# Bug it catches: as t_rerunfixpart, but the step after the fix fails (b.test's case flaky): its failed line named
# no file partial (only a passing line did), so when a later step carried a.test's time from the first step, the
# Tests page and its judge dated that time by the failed step, past the history's start (HISTFROM, testfiles.sh).
t_rerunfailpart() {
  rerunwt 'echo two >> a.txt' '1 fail flaky' '2 fail flaky' '3 fail flaky' '4 fail flaky'
  # shellcheck disable=SC2016 # expanded where the test command sources it
  echo 'grep -qxF "pass	$CONVEYOR_TEST_FILE" "$RR" || printf "TESTRUN sec\t%s\t1\t1\n" "$CONVEYOR_TEST_FILE" >> "$L"' > "$STUB/pre"
  ! rerunstep || fail "the first test step passed"
  rerunedit 'echo x >> x.txt'; ! rerunstep || fail "the step after the fix passed, though b.test's case flaky fails"
  grep -qxF '3 one' "$STUB/ran" || fail "the run after the fix did not run a.test's case one: $(cat "$STUB/ran")"
  [ "$(jq -c .partial "$T/$CASE/cards/c7.failrec" 2>&1)" = '["a.test"]' ] \
    || fail "the failed step after the fix, which ran only a case of a.test, does not name it partial on its line: $(cat "$T/$CASE/cards/c7.failrec" 2>&1)"
}

# ffsetup: main holds x.sh, y.sh and the tests xt.test.sh (its last pass read x.sh), yt.test.sh (read y.sh) and
# zt.test.sh (read only itself). Card c7's change edits x.sh's first line, and its last run passed all three on main's
# commit then (<worktree>.rerun, also in $T/$CASE/rerun0). Main then changes x.sh's first line too, and y.sh, and the
# worktree holds the fast resolver's merge of x.sh on main as it is now, staged. Sets w (the worktree) and ft, the
# first line of <worktree>.fastfit (fastfit(), lib/claim.sh): `tree<TAB>` the tree the merge left.
ffsetup() {
  local b0 b1 f; w=$T/$CASE/cards/c7
  setup '[]'
  # Each rerunsince() of the case also runs its bash twin (rerunsh()), and fails when pylib.testsel's list differs (#2193).
  export CONVEYOR_PY_VERIFY=1
  printf '%s\n' x1 x2 > "$R/x.sh"; echo y1 > "$R/y.sh"; for f in xt yt zt; do echo "echo $f" > "$R/$f.test.sh"; done
  cachelistsetup x.sh y.sh {xt,yt,zt}.test.sh
  b0=$(git -C "$w" rev-parse HEAD) && printf '%s\n' card x2 > "$w/x.sh" && git -C "$w" add -A \
    && printf 'change\told\nbase\t%s\ntree\t%s\n' "$b0" "$(git -C "$w" write-tree)" > "$w.rerun" \
    && printf 'pass\t%s\n' {xt,yt,zt}.test.sh >> "$w.rerun" && cp "$w.rerun" "$T/$CASE/rerun0" \
    || fail "the card's change and its last run's list could not be made"
  printf '%s\n' main x2 > "$R/x.sh" && echo y2 > "$R/y.sh" && git -C "$R" commit -qam "main moves" && b1=$(git -C "$R" rev-parse HEAD) \
    && git -C "$w" reset -q --hard "$b1" && printf '%s\n' main card x2 > "$w/x.sh" && git -C "$w" add -A && ft=$(printf 'tree\t%s' "$(git -C "$w" write-tree)") \
    || fail "main's move and the fast resolver's merge could not be made"
}
# ffkeep <merge in doubt>: the list the card's run keeps (testkeep(), lib/testrun.sh, with tests()'s variables, and
# <worktree>.fastfit as the case left it), its `pass`, `changed` and `main` lines joined by `|`, in $T/$CASE/kept.
ffkeep() {
  # shellcheck disable=SC2016 # expanded in the engine's shell
  LASTPASS=$'xt.test.sh\tx.sh\nyt.test.sh\ty.sh\nzt.test.sh\tzt.test.sh' FFMW=$1 \
    cachelistrun 'p=new b=$(git -C "$wt" rev-parse HEAD) t=$(git -C "$wt" write-tree) mw=$FFMW o="" ob=""; testkeep "$wt" test.full; echo "$r" > "$T/$CASE/rc"'
  grep -E $'^(pass|changed|main)\t' "$w.rerun" | tr '\t' ' ' | paste -sd'|' > "$T/$CASE/kept"
}

# Bug it catches (#2172): after the fast resolver merged a conflict in x.sh alone, the run dropped the pass of
# yt.test.sh, whose read y.sh main changed with no conflict, and named y.sh in a `main` line, so its tests ran again.
# Only x.sh drops a pass and is a `changed` and `main` line; <worktree>.fastfit is read once.
t_rerunfastfit() {
  ffsetup; printf '%s\n' "$ft" x.sh > "$w.fastfit"
  ffkeep ''
  [ "$(cat "$T/$CASE/rc")" = 0 ] && [ "$(cat "$T/$CASE/kept")" = 'pass yt.test.sh|pass zt.test.sh|changed x.sh|main x.sh' ] \
    || fail "after the fast resolver merged x.sh alone (.fastfit: x.sh), the list did not keep the passes of yt.test.sh and zt.test.sh, with x.sh its only changed and main file (exit $(cat "$T/$CASE/rc")): $(cat "$T/$CASE/kept" "$T/$CASE/run.out")"
  [ ! -e "$w.fastfit" ] || fail "the run left <worktree>.fastfit for a later run to read again"
}

# #2193: rerunsince()'s math is pylib.testsel rerun's, and under CONVEYOR_PY_VERIFY=1 (as each case here) its bash
# twin (rerunsh()) gives the same exit and list, or rerunsince() keeps no list (exit 1, RERUN_WHY says why) and names
# both exits. Bug it catches: a twin never compared, so the cases here prove no parity; or the twin's list kept in place
# of pylib.testsel's. The twin here keeps no pass (rerunkeep() prints none).
t_rerunpyverify() {
  local run
  ffsetup; printf '%s\n' "$ft" x.sh > "$w.fastfit"
  # shellcheck disable=SC2016 # expanded in the engine's shell
  run='rerunkeep() { :; }; rerunsince "$wt" new "$(git -C "$wt" rev-parse HEAD)" "$(git -C "$wt" write-tree)" "$(cat "$wt.fastfit")"; echo "$?: $RERUN_WHY" > "$T/$CASE/rc"'
  LASTPASS=$'xt.test.sh\tx.sh\nyt.test.sh\ty.sh\nzt.test.sh\tzt.test.sh' cachelistrun "$run"
  [ "$(cat "$T/$CASE/rc")" = '1: the list for this run could not be made (exit 4): pylib.testsel rerun and its bash twin differ (CONVEYOR_PY_VERIFY)' ] \
    && grep -qF "CONVEYOR_PY_VERIFY: rerunsince() of $w: pylib.testsel rerun gives exit 0, its bash twin (rerunsh()) 0" "$T/$CASE/run.out" \
    && cmp -s "$w.rerun" "$T/$CASE/rerun0" \
    || fail "a twin that keeps no pass did not stop the list, or it was not named: $(cat "$T/$CASE/rc" "$T/$CASE/run.out" "$w.rerun")"
  LASTPASS=$'xt.test.sh\tx.sh\nyt.test.sh\ty.sh\nzt.test.sh\tzt.test.sh' CONVEYOR_PY_VERIFY=0 cachelistrun "$run"
  [ "$(cut -d: -f1 "$T/$CASE/rc")" = 0 ] && [ "$(grep -E $'^(pass|changed|main)\t' "$w.rerun" | tr '\t' ' ' | paste -sd'|')" = 'pass yt.test.sh|pass zt.test.sh|changed x.sh|main x.sh' ] \
    || fail "with no CONVEYOR_PY_VERIFY, the list is not pylib.testsel's (or the twin, which keeps no pass, ran): $(cat "$T/$CASE/rc" "$T/$CASE/run.out" "$w.rerun")"
}

# A merge in doubt (<worktree>.whole: a session edited the card outside the conflicts), a list that names a file main
# did not change (z.sh: no merge of this move made it), or a fix session's edit of y.sh after the merge (y.sh differs
# from the tree the list names, and is no file it merged) narrows nothing: y.sh drops the pass of yt.test.sh and is a
# `main` line, and the bad list's line or the edited file is named. Bug it catches: such a run kept a pass that main's
# change or the fix's edit drops; for the fix's edit, y.sh, which main changed too, was no `changed` line either.
t_rerunfastfitwhole() {
  local why want
  ffsetup
  for why in whole badline fixed; do
    cp "$T/$CASE/rerun0" "$w.rerun"; want='pass zt.test.sh|changed x.sh|main x.sh|main y.sh'
    if [ $why = whole ]; then printf '%s\n' "$ft" x.sh > "$w.fastfit"; ffkeep 'merge in doubt'
    elif [ $why = badline ]; then printf '%s\n' "$ft" x.sh z.sh > "$w.fastfit"; ffkeep ''
      grep -qF "$w.fastfit line 3: 'z.sh' is no file" "$T/$CASE/run.out" \
        || fail "the list x.sh, z.sh, whose line 3 names a file main did not change, was not refused by its line: $(cat "$T/$CASE/run.out")"
    else printf '%s\n' "$ft" x.sh > "$w.fastfit"; echo fixed >> "$w/y.sh" && git -C "$w" add y.sh || fail "the fix's edit of y.sh could not be made"
      ffkeep ''; want='pass zt.test.sh|changed x.sh|changed y.sh|main x.sh|main y.sh'
      grep -qF "$w.fastfit: 'y.sh' changed after the fast resolver's merge" "$T/$CASE/run.out" \
        || fail "the fix session's edit of y.sh after the merge of x.sh alone was not named: $(cat "$T/$CASE/run.out")"; fi
    [ "$(cat "$T/$CASE/kept")" = "$want" ] \
      || fail "with $why (.fastfit given), the list kept a pass that the change of y.sh drops, or left out its changed or main line (exit $(cat "$T/$CASE/rc")): $(cat "$T/$CASE/kept" "$T/$CASE/run.out")"
  done
}

# codesame() on two trees: a fix that changes only blanks that are data, or Python indentation, is not printed: pi.py
# (a line moved out of an `if`), hd.sh (heredoc text indented), tq.py (triple-quoted text indented), tb.py (a blank line
# added in triple-quoted text), tp.py (trailing blanks on the line that opens a triple-quoted string), tl.js (template
# text indented), to.js (trailing blanks on the line that opens a template). One that re-indents code of ok.sh and
# ok.js, or edits a comment, adds trailing blanks and blank lines at the end of ok.py, is. Bug it catches (#2891): each
# line was cut of its leading and trailing blanks and blank ones left out, so each of the seven kept a stale pass.
t_rerunsameliteral() {
  setup '[]'
  local a b f
  printf '%s\n' 'if x:' '    a()' '    b()' > "$R/pi.py"; printf '%s\n' 'cat <<EOF' 'a b' 'EOF' > "$R/hd.sh"
  printf '%s\n' 's = """' 'a' '"""' | tee "$R/tq.py" > "$R/tb.py"; printf '%s\n' 's = """a' '"""' > "$R/tp.py"
  printf '%s\n' 'const s = `a' 'b' '`;' | tee "$R/tl.js" > "$R/to.js"
  printf '%s\n' 'f() {' '  echo s' '}' > "$R/ok.sh"; printf '%s\n' 'if (x) {' '  f();' '}' > "$R/ok.js"
  printf '%s\n' '# p' 'def p():' '    return 1' > "$R/ok.py"
  git -C "$R" add -A && a=$(git -C "$R" write-tree) || fail "the first tree could not be written"
  printf '%s\n' 'if x:' '    a()' 'b()' > "$R/pi.py"; printf '%s\n' 'cat <<EOF' '  a b' 'EOF' > "$R/hd.sh"
  printf '%s\n' 's = """' '  a' '"""' > "$R/tq.py"; printf '%s\n' 's = """' 'a' '' '"""' > "$R/tb.py"
  printf '%s\n' 's = """a  ' '"""' > "$R/tp.py"; printf '%s\n' 'const s = `a' '    b' '`;' > "$R/tl.js"
  printf '%s\n' 'const s = `a  ' 'b' '`;' > "$R/to.js"
  printf '%s\n' 'f() {' '      echo s  ' '}' > "$R/ok.sh"; printf '%s\n' '  if (x) {' 'f();' '}' > "$R/ok.js"
  printf '%s\n' '# p, again' 'def p():  ' '    return 1' '' '' > "$R/ok.py"
  git -C "$R" add -A && b=$(git -C "$R" write-tree) || fail "the second tree could not be written"
  f='pi.py hd.sh tq.py tb.py tp.py tl.js to.js ok.sh ok.js ok.py'
  fx_in "printf '%s\n' $f | codesame '$R' $a $b"
  [ "$RC" = 0 ] && [ "$(paste -sd ' ' "$T/$CASE/run.out")" = 'ok.sh ok.js ok.py' ] \
    || fail "codesame '$R' <tree a> <tree b> on $f printed other than ok.sh ok.js ok.py (exit $RC): $(cat "$T/$CASE/run.out")"
}

# As t_rerunsameliteral, where a literal opens is read by the language's quotes and comments: nt.js (the text of a
# template inside a template's `${}` indented) and mq.sh (the second line of a single-quoted string indented) are not
# printed; qh.sh (a `cat <<EOF` inside quotes, then a code line indented), rx.js (a backtick in a regex, then a code
# line indented and a comment edited) and pc.py (a `"""` in a comment, then trailing blanks on a code line) are. Bug it
# catches (#2891): a count of backticks or of `"""` on a line, and a `<<` read outside quotes, opened or closed a
# literal there, so each of the five was read the wrong way.
t_rerunsamequoted() {
  setup '[]'
  local a b f
  printf '%s\n' 'const s = `a${f(`' 'b' '`)}`;' > "$R/nt.js"; printf '%s\n' "x='a" "b'" > "$R/mq.sh"
  printf '%s\n' "printf '%s' 'cat <<EOF'" 'echo x' > "$R/qh.sh"; printf '%s\n' 'const r = /`/;' '// c' 'f();' > "$R/rx.js"
  printf '%s\n' 'x = 1  # """' 'y = 2' > "$R/pc.py"
  git -C "$R" add -A && a=$(git -C "$R" write-tree) || fail "the first tree could not be written"
  printf '%s\n' 'const s = `a${f(`' '  b' '`)}`;' > "$R/nt.js"; printf '%s\n' "x='a" "  b'" > "$R/mq.sh"
  printf '%s\n' "printf '%s' 'cat <<EOF'" '  echo x' > "$R/qh.sh"; printf '%s\n' 'const r = /`/;' '// c, again' '  f();' > "$R/rx.js"
  printf '%s\n' 'x = 1  # """' 'y = 2  ' > "$R/pc.py"
  git -C "$R" add -A && b=$(git -C "$R" write-tree) || fail "the second tree could not be written"
  f='nt.js mq.sh qh.sh rx.js pc.py'
  fx_in "printf '%s\n' $f | codesame '$R' $a $b"
  [ "$RC" = 0 ] && [ "$(paste -sd ' ' "$T/$CASE/run.out")" = 'qh.sh rx.js pc.py' ] \
    || fail "codesame '$R' <tree a> <tree b> on $f printed other than qh.sh rx.js pc.py (exit $RC): $(cat "$T/$CASE/run.out")"
}

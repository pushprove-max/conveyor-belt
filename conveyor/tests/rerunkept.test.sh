#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: what a test step keeps as passed, and what it runs again, when HEAD or main moved under the card, a
# card is retried, a full run is refused, a file is kept off for its time, or a run's time runs out (tests()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/rerun.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/rerunkept.sh"
eval "$(grep '^testrepeatwhy()' "$SRC/lib/attempts.sh")" # the reason of a test failure that repeats, as the engine words it

# ran, rerunedit, rerunfiles and rerunstep are in helpers/rerun.sh; this file's cached templates, lean stub, state-daemon
# engine_once/rerunstep wrappers and narrow unit loaders are in helpers/rerunkept.sh. A change to helpers/rerun.sh runs this file
# too, through its link in .conveyor/test-links.json. So is resumed resume.test.sh's, through that file's link.

# Bug this guards against: a session that brings the change onto another HEAD and edits it where main changed
# nothing (here a.txt, the card's own file, on a HEAD whose new commit changes no file) has edited it outside any
# conflict: its passes are not kept, and the run after it is of the whole selection (tests(): rerunsince() returns 2),
# not refused. The card's failed test line is in the records, so a whole run taken as one that cannot be kept
# (rerunsince()'s 1) would be refused and run flaky alone.
t_rerunmoved() {
  rk_usefail1
  echo '{"card":"c7","issue":7,"step":"test","time":"2026-01-01T00:01:00Z","tokens":{"claude":0,"codex":0},"result":"fail","sha":"","reason":"","repo":"main"}' >> "$ST/cards.jsonl"
  # The fix session: it edits a.txt again and moves HEAD to a commit that changes no file.
  rerunedit 'echo two >> a.txt; git update-ref HEAD "$(git commit-tree "HEAD^{tree}" -p HEAD -m moved)"' || fail "the fix session's edit could not be made"
  rk_step || fail "the step after the session that moved HEAD did not pass: $(ran 3)"
  [ ! -e "$STUB/rerun.3" ] && [ "$(ran 3)" = "one two flaky three" ] || fail "the run after a session that moved HEAD was not of the whole selection: $(ran 3): $(cat "$STUB/rerun.3" 2>&1)"
  [ "$(jq -r '.refused // "none"' "$T/$CASE/cards/c7.testrec")" = none ] || fail "the whole run after a session that moved HEAD was refused: $(cat "$T/$CASE/cards/c7.testrec")"
}

# Issue 461 (#415 ran all 45 of its test files twice on 2026-11-14): a test step that would run the whole selection
# again after a fix and review round that changed nothing refuses the full run. Here the fix session leaves the change
# as it was, and the last run's list names a commit that is none (as a spoilt list would). Bug this guards against
# (#2892): the refused run copied the list's `pass` rows under new headers with no `changed` line, so a.test, the one
# file the first run passed, was kept as passed on code it could not compare. The list is dropped: the run is given none and runs the
# card's selection on the tree now; its line records the refusal and why, and the record check takes that line. The first run, before any list, ran the whole selection and refused nothing. Health
# lists a refused line from the records, so the Foreman's watcher wakes on it: snaplines.test.sh, t_snaplinessame, and
# conveyor/foreman/foreman.test.sh, t_wake.
# a.txt links to a.test and b.test only, not to rerunfiles()'s three files: so c.test's case three is outside the
# card's selection, and a refused run that ran the full suite in place of TEST_FILES would run it too.
t_rerunrefused() {
  # shellcheck disable=SC2034 # RERUNLINKS is read by rk_wt (helpers/rerunkept.sh)
  local RERUNLINKS='{"a.txt": ["a.test", "b.test"]}'; rk_wt 'echo two >> a.txt' '1 fail flaky' '2 fail flaky'
  ! rk_step || fail "the first test step passed"
  [ "$(ran 1)" = "one two flaky" ] && [ "$(jq -r '.refused // "none"' "$T/$CASE/cards/c7.testrec")" = none ] \
    || fail "the first run was not of the whole selection, or refused: $(ran 1): $(cat "$T/$CASE/cards/c7.testrec" 2>&1)"
  # The failed step's test line, as card() records it: the card was tested before (testlist.sh testedbefore()).
  echo '{"card":"c7","issue":7,"step":"test","time":"2026-01-01T00:01:00Z","tokens":{"claude":0,"codex":0},"result":"fail","sha":"","reason":"","repo":"main"}' >> "$ST/cards.jsonl"
  # The fix session leaves the change as it was; the list's commit is none.
  awk 'BEGIN { FS = OFS = "\t" } $1 == "base" { $2 = "0000000000000000000000000000000000000001" } 1' "$T/$CASE/cards/c7.rerun" > "$STUB/list" \
    && mv "$STUB/list" "$T/$CASE/cards/c7.rerun" || fail "the list's commit could not be spoilt"
  rk_step || fail "the step after the fix did not pass: $(ran 3)"
  [ ! -e "$STUB/rerun.3" ] && [ "$(ran 3)" = "one two flaky" ] \
    || fail "the refused run kept the old list's passes, or ran outside the card's selection (a.test and b.test), not the selection on the tree now: $(ran 3): $(cat "$STUB/rerun.3" 2>&1)"
  [ "$(jq -r .refused "$T/$CASE/cards/c7.testrec")" = "refused full run: the commit last tested on (0000000000000000000000000000000000000001) cannot be compared with HEAD" ] \
    || fail "the test line does not record the refusal and why: $(cat "$T/$CASE/cards/c7.testrec" 2>&1)"
  # Its test line as card() records a pass: line()'s fields, testrec()'s part and firstrun()'s. Its time is now, as
  # health lists a refusal of the last day only.
  jq -cs --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '{card: "c7", issue: 7, step: "test", time: $now, tokens: {claude: 0, codex: 0}, result: "pass", sha: "", reason: "", repo: "main"} * .[0] * .[1]' \
    "$T/$CASE/cards/c7.testrec" "$T/$CASE/cards/c7.firstrun" \
    > "$STUB/refused.jsonl" || fail "the refused run's test line could not be made"
  recok "$STUB/refused.jsonl" "a test step with a refused full run"
  cat "$STUB/refused.jsonl" >> "$ST/cards.jsonl"
  [ "$(loop health | jq -c '.refused | map([.issue, (.reason | startswith("refused full run: "))])')" = '[[7,true]]' ] \
    || fail "health does not list the refused run for the Foreman: $(loop health | jq -c .refused)"
}

# An empty selection must not cause a refusal on the first real run or hide a lost list after it.
t_rerunempty() {
  local wt=$T/$CASE/cards/c7
  rk_wt 'echo new > unlinked.txt'
  rk_step && jq -e '.list.files == 0' "$wt.testrec" >/dev/null || fail "expected no linked file"
  rk_once 'record c7 7 test fail "$(cat "$CONVEYOR_CARDS/c7.testrec")"' || fail "could not record empty step"
  rerunedit 'echo fix >> a.test' && rk_step && [ "$(ran 1)" = "one two" ] || fail "a.test did not run alone"
  rk_once 'record c7 7 test pass "$(cat "$CONVEYOR_CARDS/c7.testrec")"' || fail "could not record pass"
  jq -e '.refused == null' "$wt.testrec" >/dev/null || fail "empty step caused a refusal: $(cat "$wt.testrec")"
  [ "$(loop health | jq -c .refused)" = '[]' ] || fail "first real run woke the Foreman"
  rm "$wt.rerun" && rk_step && jq -e '.refused == "refused full run: no list of what the last run passed"' "$wt.testrec" >/dev/null \
    || fail "lost list after a real run was not refused"
}

# The landing's move of card c7's change onto main as it is now: settle() (lib/claim.sh) at its landing step, as card()
# calls it, with no card. Main has changed a.txt as the change does, so the change's three-way merge onto main
# conflicts there, and session() (a stand-in: no model) makes <edit> as the session that brings the change onto main.
# settle() itself decides from that edit whether the merge is in doubt (inconflicts()) and writes <worktree>.whole for
# tests(); donewhen.sh checked() (the Done-when check of a doubtful merge's reply) passes. run.out ends with "settle: <its exit>".
# It runs after a rk_step, through rk_once/engine_once: a fork of the engine that rk_step loaded.
# Bug: rerunfit loaded the engine a second time (fx_in, a fresh source of conveyor.sh and lib/ from $SRC, in a Zygote
# fork too), so each case paid for two loads. SRC names no engine here, so a second load cannot load and the case fails.
rerunfit() { # <the session's edit>
  # shellcheck disable=SC2034 # SRC is read by fx_in and engine_once's first load (lib.sh): a second load fails on it
  local SRC=$T/$CASE/no-engine
  # shellcheck disable=SC2016 # card()'s caught, waitsec, behind and parsecheck are read by settle(), in the engine's fork
  rk_once "fitedit=$(printf %q "$1") fitissue=$(printf %q "$(issue 7 2026-01-01)")"' caught="" waitsec=0 behind="[]" parsecheck=""
    session() { (cd "$1" && eval "$fitedit") > /dev/null 2>&1; echo "{}"; }
    checked() { :; }
    cd "$R" || exit 9
    settle c7 7 "$CONVEYOR_CARDS/c7" "Build the issue." land "$fitissue"; echo "settle: $?"' > "$T/$CASE/run.out" 2>&1
  [ $? != 9 ] || fail "the engine could not be loaded, or was loaded again after rk_step: $(cat "$T/$CASE/run.out")"
}

# A merge in doubt (the session that brought the change onto main edited it outside the conflicts: here b.txt beside
# the conflict in a.txt, as settle() finds it: inconflicts()) runs the whole selection, and refuses nothing (tests(),
# given the <worktree>.whole that settle() wrote): the merge may have broken what passed before. The card's test line is in the records, so a
# run with no list that took no notice of the doubt would be refused.
t_rerunmergedoubt() {
  rk_wt 'echo seven > a.txt'
  rk_step || fail "the first test step did not pass: $(ran 1)"
  echo '{"card":"c7","issue":7,"step":"test","time":"2026-01-01T00:01:00Z","tokens":{"claude":0,"codex":0},"result":"pass","sha":"","reason":"","repo":"main"}' >> "$ST/cards.jsonl"
  echo main1 > "$R/a.txt"; git -C "$R" commit -qam "main moves" || fail "main could not move"
  rerunfit 'echo seven > a.txt; echo b > b.txt'
  [ "$(tail -n 1 "$T/$CASE/run.out")" = "settle: 2" ] || fail "settle() did not bring the change onto main by the session: $(cat "$T/$CASE/run.out")"
  # settle()'s own finding, apart from tests(): rerunsince() also runs the whole selection for b.txt, a file main did
  # not change, so the run below would not show a settle() that took the edit as inside the conflict.
  [ -s "$T/$CASE/cards/c7.whole" ] && [ ! -e "$T/$CASE/cards/c7.rerun" ] \
    || fail "settle() did not take the session's edit of b.txt, outside the conflict in a.txt, as a merge in doubt: $(cat "$T/$CASE/run.out")"
  rk_step || fail "the step after the merge in doubt did not pass: $(ran 2)"
  [ "$(ran 2)" = "one two flaky three" ] && [ ! -e "$STUB/rerun.2" ] || fail "the run after a merge in doubt was not of the whole selection: $(ran 2): $(cat "$STUB/rerun.2" 2>&1)"
  [ "$(jq -r '.refused // "none"' "$T/$CASE/cards/c7.testrec")" = none ] || fail "a merge in doubt's whole run was refused: $(cat "$T/$CASE/cards/c7.testrec")"
}

# Bug: a clash in documentation alone (README.md) whose session also edited a second Markdown file outside the
# conflict is a merge in doubt (settle() writes <worktree>.whole), yet settle() then kept the card's test pass for the
# new tree (tested()), so cardtest()'s testedhere() was true and the Test step, and the whole run .whole asks for,
# was skipped. The pass must not stand: testedhere() fails, and .whole stays for tests().
t_rerundocsdoubt() {
  rk_wt 'echo two >> a.txt; echo card > README.md'
  rk_step || fail "the first test step did not pass: $(ran 1)"
  # The card's pass as cardtest() marks it (tested()), before main moves.
  # shellcheck disable=SC2016 # the worktree is expanded in the engine's fork
  rk_once 'echo "{}" > "$CONVEYOR_CARDS/c7.ready"; tested "$CONVEYOR_CARDS/c7" && testedhere "$CONVEYOR_CARDS/c7"' > /dev/null 2>&1 \
    || fail "the card's first pass was not marked tested"
  echo main > "$R/README.md"; git -C "$R" add README.md; git -C "$R" commit -qm "main moves" || fail "main could not move"
  # The session brings the whole change onto main: a.txt as it was, README.md resolved, and NOTES.md, outside the conflict.
  rerunfit 'echo two >> a.txt; echo resolved > README.md; echo notes > NOTES.md'
  [ "$(tail -n 1 "$T/$CASE/run.out")" = "settle: 0" ] && [ -s "$T/$CASE/cards/c7.whole" ] \
    || fail "settle() did not take the docs-only clash whose session edited NOTES.md as a merge in doubt: $(cat "$T/$CASE/run.out")"
  # shellcheck disable=SC2016 # the worktree is expanded in the engine's fork
  ! rk_once 'testedhere "$CONVEYOR_CARDS/c7"' > /dev/null 2>&1 \
    || fail "a merge in doubt kept the card's test pass, so cardtest() would skip the Test step: $(cat "$T/$CASE/cards/c7.ready")"
}

# Bug (issue 460: #415 ran its whole selection again each time main moved under it, though main's new commits touched
# almost nothing its tests use). #7 changes a.txt and passes; then main changes a.txt too, and y.txt, which selects
# c.test. The session that brings #7 onto main changes only the conflict (inconflicts()), and the run after it keeps
# the passes of the first (tests(), rerunsince()): a.test (main changed its a.txt) and c.test run, b.test, which
# nothing main changed selects, does not.
t_rerunrebuilt() {
  rk_wt 'echo seven > a.txt'; echo 'y.txt c.test' >> "$STUB/map"
  rk_step || fail "the first test step did not pass: $(ran 1)"
  echo main1 > "$R/a.txt"; echo y > "$R/y.txt"; git -C "$R" add a.txt y.txt; git -C "$R" commit -qm "main moves" || fail "main could not move"
  rerunfit 'echo seven > a.txt'
  [ "$(tail -n 1 "$T/$CASE/run.out")" = "settle: 2" ] && [ ! -e "$T/$CASE/cards/c7.whole" ] \
    || fail "settle() did not bring the change onto main by a session that changed only the conflict: $(cat "$T/$CASE/run.out")"
  rk_step || fail "the step after the rebuild onto main did not pass: $(ran 2)"
  [ "$(ran 1)" = "one two flaky three" ] && [ "$(ran 2)" = "one two three" ] \
    || fail "the run after the rebuild onto main did not keep b.test's pass: first $(ran 1), then $(ran 2): $(cat "$STUB/rerun.2" 2>&1)"
  [ "$(grep -E $'^(main|changed)\t' "$STUB/rerun.2" | tr '\t\n' ':|')" = "main:a.txt|main:y.txt|" ] || fail "the run was not told what main changed: $(cat "$STUB/rerun.2" 2>&1)"
  # Issue 512: and the main it was on before (`from`, the parent of "main moves"), to read what main changed in each.
  [ "$(sed -n 's/^from\t//p' "$STUB/rerun.2")" = "$(git -C "$R" rev-parse "$(sed -n 's/^base\t//p' "$STUB/rerun.2")~1")" ] \
    || fail "the run was not told the main it was on before: $(cat "$STUB/rerun.2" 2>&1)"
  [ "$(jq -c .why "$T/$CASE/cards/c7.testrec")" = '{"a.test":["main changed a.txt"],"c.test":["main changed y.txt"]}' ] \
    || fail "the test line does not say why each file ran: $(cat "$T/$CASE/cards/c7.testrec")"
}

# A retried card: #7 fails b.test's case flaky, and its fix round changes nothing, so its second test step fails the
# same way and it blocks on the repeat (testroute() repeat, #2936) after one fix round (runs 1 to 4: two test steps,
# each failed run run once more), a.test and c.test passed. `retry` starts
# the next card at its tests from its kept patch (no build session and no review before its first test run; a failed run
# is followed by a test fix session and a review); its first run keeps those passes (block() keeps the
# list with the patch) and runs flaky alone, on a main moved since by a commit that changes only z.txt, which none of
# its tests selects: it is told what main changed, z.txt, and of no change of its own. (Main moving by a file a test
# selects: t_rerunrebuilt; told of nothing on the main it was tested on: t_rerunsame, as tests() decides it.)
t_rerunretry() {
  rk_use '1 fail flaky' '2 fail flaky' '3 fail flaky' '4 fail flaky'
  echo 'grep -qx two a.txt || echo two >> a.txt' > "$STUB/build"
  # Each run's record of the commit that passed each kept file (testlist.sh keptadd()), as the run starts.
  echo 'cp "${RR%.rerun}.keptat" "$STUB/keptat.$n" 2>/dev/null || :' > "$STUB/pre"
  rulecard 7
  [ "$(st 'select(.step == "blocked") | .issue')" = 7 ] && [ "$(ran 4)" = flaky ] \
    && [[ $(st 'select(.step == "blocked") | .reason') == *"failed again $(testrepeatwhy 1)"* ]] \
    || fail "#7 did not block on the repeat of its failure after its one fix round that changed nothing: $(st '"\(.step) \(.result)"' | tr '\n' ,); reason=$(st 'select(.step == "blocked") | .reason')"
  blocked=$(st 'select(.step == "blocked") | .card'); h=$(git -C "$R" rev-parse HEAD)
  echo z > "$R/z.txt"; git -C "$R" add z.txt; git -C "$R" commit -qm "main moves"
  loop retry 7 > /dev/null || fail "the retry of #7 exited non-zero"
  # The next card starts at its tests from the kept patch (testkept(): its block kept the review and the issue body): no build
  # session and no review before its first test run, which runs flaky alone (run 5) and fails again; then a test fix session
  # and a review before it lands. Bug it catches: the card ran one session and a full review before its first test
  # (as it did when testkept() did not read the repeat's block reason).
  printf '%s\n' '5 fail flaky' '6 fail flaky' >> "$STUB/plan"
  rulecard 7
  [ "$(st 'select(.issue == 7 and (.card | . != "'"$blocked"'") and (.step | IN("worktree", "build", "review", "test", "fix", "landed"))) | "\(.step) \(.result)"' | paste -sd , -)" = "worktree ok,test fail,fix ok,review GO,test pass,landed ok" ] \
    || fail "the retried card did not start at its tests, then fix, review and land: $(st 'select(.issue == 7) | "\(.step) \(.result)"' | paste -sd , -)"
  [[ $(st 'select(.issue == 7 and .step == "worktree") | .reason' | tail -n 1) == "starting at the tests from the kept patch of card $blocked: no build and no review"* ]] \
    || fail "the retried card's worktree line does not say it starts at the tests: $(st 'select(.issue == 7 and .step == "worktree") | .reason')"
  [ "$(ran 5)" = flaky ] || fail "the retried card's first test run did not keep the passes of its last run, and run flaky alone: $(ran 5): $(cat "$STUB/rerun.5" 2>&1)"
  # Those kept passes keep the commit they ran on, main before it moved (block() keeps <worktree>.keptat with the list,
  # resumeplan() copies it), for the line of a later reuse of the pass (testcache.sh reusedrec()). Bug it catches:
  # only the list came back, so that line named neither a.test nor c.test.
  [ "$(jq -c . "$STUB/keptat.5" 2>&1)" = "{\"a.test\":[\"kept from the run at $h\"],\"c.test\":[\"kept from the run at $h\"]}" ] \
    || fail "the retried card's first run, keeping a.test and c.test from #7's runs at $h, does not have their commit: $(cat "$STUB/keptat.5" 2>&1)"
  [ "$(grep -E $'^(main|changed)\t' "$STUB/rerun.5" | tr '\t\n' ':|')" = "main:z.txt|" ] || fail "the retried card was not told what main changed, and that alone: $(cat "$STUB/rerun.5")"
}

# Bug it catches (O258, O270): the timing maps and the kept passes went to jq as arguments, so a run again that keeps
# 3,000 passes of 90-byte paths timed before passed Linux's 128 KiB limit of one: jq did not start, <worktree>.oldfiles
# was removed, and the test line named none of them carried (slowrec() gave {} for the same list).
t_rerunmanycarried() {
  local wt=$T/$CASE/cards/c7 n c
  rk_usefail1
  awk -v r="$wt.rerun" -v t="$wt.times" 'BEGIN { for (i = 1; i <= 3000; i++) { p = sprintf("t/%085d", i); print "pass\t" p >> r; print "TESTRUN sec\t" p "\t1\t1" >> t } }' \
    || fail "the kept passes"
  rk_step || fail "the step after a fix that made no edit did not pass: $(ran 3)"
  n=$(jq 'length' "$wt.oldfiles" 2>&1); [ "$n" -ge 3000 ] 2>/dev/null || fail "a run again that keeps 3000 timed passes of 90-byte paths wrote no <worktree>.oldfiles of them: $n"
  c=$(jq '.carried | length' "$wt.slowrec" 2>&1); [ "$c" -ge 3000 ] 2>/dev/null || fail "slowrec of the 3000 carried files gave no carried list: $(head -c 300 "$wt.slowrec" 2>&1)"
}
# Bug it catches (O257): nothing writes the slow-test record now, but one left from before #349 still kept c.test
# (its issue #9 not landed) off every card's run, with a `pass` and an `off` line in the list the command reads. A card
# that selects c.test runs it: its case three runs.
t_rerunslowoff() {
  rk_wt 'echo two >> a.txt'
  echo '{"filed": [{"file": "c.test", "issue": 9}]}' > "$ST/slow.json"
  rk_step || fail "the test step did not pass: $(ran 1)"
  [[ " $(ran 1) " == *' three '* ]] \
    || fail "with slow.json naming c.test for open issue #9, the card's run did not run c.test (case three): ran $(ran 1); told $(cat "$STUB/rerun.1" 2>&1)"
}

# Bug: a run killed part-way through a file kept none of that file's cases that had passed, so the run again ran them
# too. Here a.test passes `one` and hangs in `two`: the run again runs `two` and what never began, not `one`.
t_rerunkilledcase() {
  rk_wt 'echo two >> a.txt' '1 hang two'
  rk_step 120 || fail "the test step did not pass on its run again: $(ran 2)"
  [ "$(ran 1)" = "one two" ] || fail "the first run was not cut off in a.test's second case: $(ran 1)"
  [ "$(sed 1,3d "$STUB/rerun.2" | tr '\t\n' ':|')" = "ok:a.test:one|" ] || fail "the run again was not told which case of the killed file passed: $(cat "$STUB/rerun.2")"
  [ "$(ran 2)" = "two flaky three" ] || fail "the run again did not run just the cases that had not passed: $(ran 2)"
}

# The timeout used to race b.test's start. Hold the second slot after fileeach logs b.test, before its first
# case, so the retry must drop its old pass. Only the two live file commands can show which passes survive.
reruntimeoutpair() {
  mkfifo "$STUB/started" "$STUB/hold" || fail "cannot make the timeout barriers"
  cat > "$STUB/pre" <<'EOF'
case "$n:$CONVEYOR_TEST_FILE" in
  3:a.test) read -r _ < "$STUB/started" ;;
  3:b.test) echo ready > "$STUB/started"; read -r _ < "$STUB/hold" ;;
esac
EOF
}

# Bug: a run after a fix that timed out kept nothing of the file it was in, so its cases the fix did not select, which
# did not run, ran again (the engine's runner: a fix of one engine file ran that file's cases, the run's time ran out,
# and the passed cases of the card's other files ran again). a.test failed `one` and passed `two`; the fix edits x.txt,
# which selects `one` alone, and `one` hangs: the run again runs `one`, and `two` stays kept.
t_rerunfixtimeoutok() {
  local -x CONVEYOR_TEST_POOL=2:$T/$CASE/slots
  rk_wt 'echo two >> a.txt' '1 fail one' '2 fail one' '3 hang one'
  reruntimeoutpair
  ! rk_step || fail "the first test step passed"
  rerunedit 'echo x >> x.txt'; rk_step 120 || fail "the step after the fix did not pass on its run again: $(ran 4)"
  [ "$(grep $'^changed\t' "$STUB/rerun.3")" = $'changed\tx.txt' ] && [ "$(ran 3)" = one ] \
    || fail "the run after the fix was not of the failed case alone: $(ran 3): $(cat "$STUB/rerun.3" 2>&1)"
  [ "$(sed 1,3d "$STUB/rerun.4" | tr '\t\n' ':|')" = "pass:c.test|ok:a.test:two|" ] \
    || fail "the run again after the timeout was not told a.test's two still passed: $(cat "$STUB/rerun.4" 2>&1)"
  [ "$(ran 4)" = "one flaky" ] || fail "the retry should run one and the interrupted b.test: $(ran 4)"
}

# The same for a file that had passed: a.test passed, the fix edits x.txt, which selects its case `one`, and `one`
# hangs. The retry runs only `one` from a.test, plus b.test's failed case.
t_rerunfixtimeoutpass() {
  rk_usefail1 '3 hang one'
  local -x CONVEYOR_TEST_POOL=2:$T/$CASE/slots
  reruntimeoutpair
  rerunedit 'echo x >> x.txt'; rk_step 120 || fail "the step after the fix did not pass on its run again: $(ran 4)"
  [ "$(ran 3)" = one ] || fail "the run after the fix was not cut off in a.test's case one: $(ran 3): $(cat "$STUB/rerun.3" 2>&1)"
  [ "$(sed 1,3d "$STUB/rerun.4" | tr '\t\n' ':|')" = "pass:a.test|pass:c.test|fail:a.test:one|" ] \
    || fail "the run again after the timeout was not told a.test passed but for one: $(cat "$STUB/rerun.4" 2>&1)"
  [ "$(ran 4)" = "one flaky" ] || fail "the run again after the timeout did not run just what had not passed: $(ran 4)"
}

# Bug it catches: the changed-tests command (test.command, with test.changed set) left b.test and c.test out after a
# fix and logged their two kept cases (b.test's flaky, c.test's three); a.test then failed `one`, and the run again
# deleted that log with the first run's, so the card's test line and its passes (passlist()) counted the run again's
# one case and one kept, not the card's four cases. The stub command lists a.test alone and logs `TESTRUN kept=2`.
t_rerunkeptselect() {
  rk_wt 'echo two >> a.txt' '2 fail one'
  echo 'echo a.test > "$CONVEYOR_TEST_LIST"; [ -z "${CONVEYOR_TEST_LOG:-}" ] || echo "TESTRUN kept=2" >> "$CONVEYOR_TEST_LOG/select.log"' > "$STUB/select"
  tune --arg s "$STUB/select" '.test.changed = "select" | .test.command = "bash \($s)"'
  rk_step || fail "the first test step failed: $(ran 1)"
  rerunedit 'echo fix >> a.txt'; rk_step || fail "the step after the fix did not pass on its run again: $(ran 2) / $(ran 3)"
  [ "$(ran 2)" = "one two" ] && [ "$(ran 3)" = one ] \
    || fail "the step after the fix did not run a.test, then a.test's failed case alone: run 2 '$(ran 2)', run 3 '$(ran 3)'"
  local w=$T/$CASE/cards/c7
  [ "$(jq -c '[.selected.cases, .selected.kept]' "$w.testrec")" = '[1,3]' ] \
    || fail "with test.command logging 'TESTRUN kept=2' for b.test and c.test, the run again's test line did not count them as kept: $(jq -c .selected "$w.testrec")"
  [ "$(jq -c .cases "$w.passed")" = 4 ] \
    || fail "with test.command logging 'TESTRUN kept=2' for b.test and c.test, the run's passes do not count the card's four cases: $(cat "$w.passed" 2>&1)"
}

# Card c7's last run passed v, w, x, u and q.test.sh. The last passes of v, w and x.test.sh read s.js; $TESTLINES says
# v.test.sh ran lines 1 to 3 of it and w.test.sh ran line 5, and holds no lines for x.test.sh. The last pass of
# u.test.sh read tests/lib.sh, which the test map marks as shared. A fix changes line 5 of s.js and tests/lib.sh. The
# list for the run again (rerunsince()) drops the passes of w.test.sh (it ran line 5) and x.test.sh (no lines on
# record), and keeps those of v.test.sh, u.test.sh and q.test.sh. Bug it catches: rerunsince() gave cachereaders() no
# worktree, so it did not read $TESTLINES, and a 1-line fix to a Board script dropped the pass of each test that
# imports it (v.test.sh here); and it did not leave out the shared file, so a fix to it dropped every pass (u.test.sh).
t_rerunkeptlines() {
  rk_cacheuse
  local w=$T/$CASE/cards/c7 t1 b t
  mkdir -p "$w/tests"; for t in v w x u q; do echo "$t" > "$w/$t.test.sh"; done; printf '%s\n' one two three four five six > "$w/s.js"
  echo l > "$w/tests/lib.sh"; printf '%s\n' '{"area": "core", "tests": "all"}' '{"area": "core", "file": "tests/lib.sh"}' > "$w/areas.json"
  git -C "$w" add -A && git -C "$w" commit -qm files || fail "main's files could not be committed"
  tune '.test.map = "areas.json"'
  b=$(git -C "$w" rev-parse HEAD:s.js) && t1=$(git -C "$w" write-tree) \
    && printf 'change\told\nbase\t%s\ntree\t%s\n' "$(git -C "$w" rev-parse HEAD)" "$t1" > "$w.rerun" && printf 'pass\t%s\n' {v,w,x,u,q}.test.sh >> "$w.rerun" \
    && printf '%s\n' one two three four FIVE six > "$w/s.js" && echo two >> "$w/tests/lib.sh" && git -C "$w" add -A || fail "the fix's change could not be staged"
  LASTPASS=$'v.test.sh\ts.js\nw.test.sh\ts.js\nx.test.sh\ts.js\nu.test.sh\ttests/lib.sh\nq.test.sh\tq.test.sh' \
    rk_cacherun 'printf "v.test.sh\ts.js\t%s\t1-3\t1-3\t%s\nw.test.sh\ts.js\t%s\t5\t5\t%s\n" '"$b $t1 $b $t1"' > "$TESTLINES" || exit 1
      rerunsince "$wt" new "$(git -C "$wt" rev-parse HEAD)" "$(git -C "$wt" write-tree)"; echo $? > "$T/$CASE/rc"'
  [ "$(cat "$T/$CASE/rc")" = 0 ] && [ "$(grep $'^pass\t' "$w.rerun")" = $'pass\tv.test.sh\npass\tu.test.sh\npass\tq.test.sh' ] \
    || fail "after a fix to line 5 of s.js and to the shared tests/lib.sh (rerunsince \$wt new HEAD tree), the list did not keep the passes of v.test.sh (ran lines 1-3 alone), u.test.sh (read the shared file) and q.test.sh alone (exit $(cat "$T/$CASE/rc")): $(cat "$w.rerun" "$T/$CASE/run.out" 2>&1)"
}

# Card c7's last run passed v.test.sh and q.test.sh on a tree whose s.js changed line 2. $TESTLINES holds v.test.sh's
# lines 1 to 3 of s.js as HEAD has it: the row of another card's run, as $TESTLINES keeps one row a test file and
# source. A fix puts s.js back as HEAD has it. The list for the run again (rerunsince()) drops the pass of v.test.sh:
# its pass ran line 2 as the card had it, and the row is of another version. Bug it catches (lineshit()): the row's
# blob was compared with the fix alone, found the same, and the card's pass was kept, so a test the fix breaks did not run.
t_rerunkeptlinesother() {
  rk_cacheuse
  local w=$T/$CASE/cards/c7 t1 b
  echo v > "$w/v.test.sh"; echo q > "$w/q.test.sh"; printf '%s\n' one two three > "$w/s.js"
  git -C "$w" add -A && git -C "$w" commit -qm files || fail "main's files could not be committed"
  b=$(git -C "$w" rev-parse HEAD:s.js) && printf '%s\n' one TWO three > "$w/s.js" && git -C "$w" add -A && t1=$(git -C "$w" write-tree) \
    && printf 'change\told\nbase\t%s\ntree\t%s\n' "$(git -C "$w" rev-parse HEAD)" "$t1" > "$w.rerun" && printf 'pass\t%s\n' {v,q}.test.sh >> "$w.rerun" \
    && printf '%s\n' one two three > "$w/s.js" && git -C "$w" add -A || fail "the fix's change could not be staged"
  LASTPASS=$'v.test.sh\ts.js\nq.test.sh\tq.test.sh' \
    rk_cacherun 'printf "v.test.sh\ts.js\t%s\t1-3\t1-3\n" '"$b"' > "$TESTLINES" || exit 1
      rerunsince "$wt" new "$(git -C "$wt" rev-parse HEAD)" "$(git -C "$wt" write-tree)"; echo $? > "$T/$CASE/rc"'
  [ "$(cat "$T/$CASE/rc")" = 0 ] && [ "$(grep $'^pass\t' "$w.rerun")" = $'pass\tq.test.sh' ] \
    || fail "after a fix that put s.js back as HEAD has it, with \$TESTLINES's row of v.test.sh for HEAD's s.js and not the tree last tested (rerunsince \$wt new HEAD tree), the list kept the pass of v.test.sh or lost q.test.sh's (exit $(cat "$T/$CASE/rc")): $(cat "$w.rerun" "$T/$CASE/run.out" 2>&1)"
}

# Card c7's last run passed v.test.sh and q.test.sh, s.js as HEAD has it. $TESTLINES holds v.test.sh's lines 1 and 3
# of that same s.js blob, from another card's run on a tree whose v.test.sh is another version (one that ran no line 2).
# A fix changes line 2 of s.js. The list for the run again (rerunsince()) drops the pass of v.test.sh: the row is of
# another version of the test file, so it does not say which lines the card's own v.test.sh ran. Bug it catches
# (lineshit()): the row's blob was the source as the tree last tested has it, so the row was read, the fix touched no
# line on it, and the card's pass was kept, so a test that line 2 makes fail did not run.
t_rerunkeptlinesown() {
  rk_cacheuse
  local w=$T/$CASE/cards/c7 t1 tb b
  echo v > "$w/v.test.sh"; echo q > "$w/q.test.sh"; printf '%s\n' one two three > "$w/s.js"
  git -C "$w" add -A && git -C "$w" commit -qm files || fail "main's files could not be committed"
  b=$(git -C "$w" rev-parse HEAD:s.js) && echo 'v, its other version' > "$w/v.test.sh" && git -C "$w" add -A && tb=$(git -C "$w" write-tree) \
    && echo v > "$w/v.test.sh" && git -C "$w" add -A && t1=$(git -C "$w" write-tree) \
    && printf 'change\told\nbase\t%s\ntree\t%s\n' "$(git -C "$w" rev-parse HEAD)" "$t1" > "$w.rerun" && printf 'pass\t%s\n' {v,q}.test.sh >> "$w.rerun" \
    && printf '%s\n' one TWO three > "$w/s.js" && git -C "$w" add -A || fail "the fix's change could not be staged"
  LASTPASS=$'v.test.sh\ts.js\nq.test.sh\tq.test.sh' \
    rk_cacherun 'printf "v.test.sh\ts.js\t%s\t1,3\t1,3\t%s\n" '"$b $tb"' > "$TESTLINES" || exit 1
      rerunsince "$wt" new "$(git -C "$wt" rev-parse HEAD)" "$(git -C "$wt" write-tree)"; echo $? > "$T/$CASE/rc"'
  [ "$(cat "$T/$CASE/rc")" = 0 ] && [ "$(grep $'^pass\t' "$w.rerun")" = $'pass\tq.test.sh' ] \
    || fail "after a fix to line 2 of s.js, with \$TESTLINES's row of v.test.sh (lines 1,3 of s.js as the tree last tested has it) from a tree whose v.test.sh differs (rerunsince \$wt new HEAD tree), the list kept the pass of v.test.sh or lost q.test.sh's (exit $(cat "$T/$CASE/rc")): $(cat "$w.rerun" "$T/$CASE/run.out" 2>&1)"
}

# As t_rerunkeptlinesown, but the row's tree has v.test.sh as the card has it and another version of h.sh, a helper
# its last pass read ($TESTCACHE's inputs of v.test.sh). The list drops the pass of v.test.sh: the other h.sh can run
# other lines of s.js. Bug it catches (lineshit()): a check of the test file alone, not of each input of its last
# pass, read the row, found line 2 off it, and kept the card's pass.
t_rerunkeptlineshelper() {
  rk_cacheuse
  local w=$T/$CASE/cards/c7 t1 tb b
  echo v > "$w/v.test.sh"; echo q > "$w/q.test.sh"; echo h > "$w/h.sh"; printf '%s\n' one two three > "$w/s.js"
  git -C "$w" add -A && git -C "$w" commit -qm files || fail "main's files could not be committed"
  b=$(git -C "$w" rev-parse HEAD:s.js) && echo 'h, its other version' > "$w/h.sh" && git -C "$w" add -A && tb=$(git -C "$w" write-tree) \
    && echo h > "$w/h.sh" && git -C "$w" add -A && t1=$(git -C "$w" write-tree) \
    && printf 'change\told\nbase\t%s\ntree\t%s\n' "$(git -C "$w" rev-parse HEAD)" "$t1" > "$w.rerun" && printf 'pass\t%s\n' {v,q}.test.sh >> "$w.rerun" \
    && printf '%s\n' one TWO three > "$w/s.js" && git -C "$w" add -A || fail "the fix's change could not be staged"
  LASTPASS=$'v.test.sh\ts.js\th.sh\nq.test.sh\tq.test.sh' \
    rk_cacherun 'printf "v.test.sh\ts.js\t%s\t1,3\t1,3\t%s\n" '"$b $tb"' > "$TESTLINES" || exit 1
      rerunsince "$wt" new "$(git -C "$wt" rev-parse HEAD)" "$(git -C "$wt" write-tree)"; echo $? > "$T/$CASE/rc"'
  [ "$(cat "$T/$CASE/rc")" = 0 ] && [ "$(grep $'^pass\t' "$w.rerun")" = $'pass\tq.test.sh' ] \
    || fail "after a fix to line 2 of s.js, with \$TESTLINES's row of v.test.sh (lines 1,3 of s.js) from a tree whose h.sh, an input of v.test.sh's last pass, differs (rerunsince \$wt new HEAD tree), the list kept the pass of v.test.sh or lost q.test.sh's (exit $(cat "$T/$CASE/rc")): $(cat "$w.rerun" "$T/$CASE/run.out" 2>&1)"
}

# Card c7's last run passed one test file for each file below, whose last pass read that file. A fix then changes only
# comments or whitespace in s.sh (a comment line, a code line indented again, trailing blanks, a blank line), j.js (a
# `//` line and a `/* */` line), m.mjs (indentation), p.py (a `#` line, trailing blanks) and the test file q.test.sh (its
# comment). It also changes the code of c.sh, adds a `#` line to n.txt (no type lib/code.awk reads), changes only the
# mode of e.sh, takes the execute bit of h.sh and edits its comment, and deletes g.sh. The list for the run again
# (rerunsince()) keeps the passes of v, w, k, x and q.test.sh, and names none of their files in a `changed` line, so the
# command runs none of those tests again. It drops the passes of y, z, f, b and u.test.sh and names c.sh, e.sh, g.sh,
# h.sh and n.txt. Bugs it catches (#2140): each file that a comment-only fix touched dropped the passes of the tests that
# read it, and those tests ran again; and a mode change with a comment edit (h.sh) kept the passes of b.test.sh, though
# a hook run as a command fails once its execute bit is gone.
t_rerunkeptcomment() {
  rk_cacheuse
  local w=$T/$CASE/cards/c7 t1 t
  for t in v w k x y z f b u; do echo "$t" > "$w/$t.test.sh"; done; printf '%s\n' '# q' 'echo q' > "$w/q.test.sh"
  printf '%s\n' 'f() {' '  echo s' '}' > "$w/s.sh"; printf '%s\n' 'const a = 1;' 'export { a };' > "$w/j.js"
  printf '%s\n' 'export function m() {' '  return 1;' '}' > "$w/m.mjs"; printf '%s\n' 'def p():' '    return 1' > "$w/p.py"
  for t in c e g n; do echo "echo $t" > "$w/$t.sh"; done; mv "$w/n.sh" "$w/n.txt"
  printf '%s\n' '# h' 'echo h' > "$w/h.sh"; chmod +x "$w/h.sh"
  git -C "$w" add -A && git -C "$w" commit -qm files || fail "main's files could not be committed"
  t1=$(git -C "$w" write-tree) && printf 'change\told\nbase\t%s\ntree\t%s\n' "$(git -C "$w" rev-parse HEAD)" "$t1" > "$w.rerun" \
    && printf 'pass\t%s\n' {v,w,k,x,q,y,z,f,b,u}.test.sh >> "$w.rerun" \
    && printf '%s\n' '# s' 'f() {' '' '      echo s  ' '}' > "$w/s.sh" && printf '%s\n' '// j' 'const a = 1;' '/* a */' 'export { a };' > "$w/j.js" \
    && printf '%s\n' 'export function m() {' '    return 1;' '}' > "$w/m.mjs" && printf '%s\n' '# p' 'def p():  ' '    return 1' > "$w/p.py" \
    && printf '%s\n' '# q, again' 'echo q' > "$w/q.test.sh" && echo 'echo C' > "$w/c.sh" && echo '# n' >> "$w/n.txt" \
    && chmod +x "$w/e.sh" && printf '%s\n' '# h, again' 'echo h' > "$w/h.sh" && chmod -x "$w/h.sh" \
    && rm "$w/g.sh" && git -C "$w" add -A || fail "the fix's change could not be staged"
  LASTPASS=$'v.test.sh\ts.sh\nw.test.sh\tj.js\nk.test.sh\tm.mjs\nx.test.sh\tp.py\nq.test.sh\tq.test.sh\ny.test.sh\tc.sh\nz.test.sh\tn.txt\nf.test.sh\te.sh\nb.test.sh\th.sh\nu.test.sh\tg.sh' \
    rk_cacherun 'rerunsince "$wt" new "$(git -C "$wt" rev-parse HEAD)" "$(git -C "$wt" write-tree)"; echo $? > "$T/$CASE/rc"'
  [ "$(cat "$T/$CASE/rc")" = 0 ] && [ "$(grep $'^pass\t' "$w.rerun" | cut -f2 | paste -sd ' ' -)" = "v.test.sh w.test.sh k.test.sh x.test.sh q.test.sh" ] \
    && [ "$(grep $'^changed\t' "$w.rerun" | cut -f2 | paste -sd ' ' -)" = "c.sh e.sh g.sh h.sh n.txt" ] \
    || fail "after a fix that changed only comments or whitespace in s.sh, j.js, m.mjs, p.py and q.test.sh, and the code of c.sh, a # line of n.txt, the mode of e.sh, the mode and a comment of h.sh and deleted g.sh (rerunsince \$wt new HEAD tree), the list did not keep the passes of v, w, k, x and q.test.sh alone, or did not name c.sh, e.sh, g.sh, h.sh and n.txt alone as changed (exit $(cat "$T/$CASE/rc")): $(cat "$w.rerun" "$T/$CASE/run.out" 2>&1)"
}

# codesame() (rerunsince()'s check for a change of comments alone), called directly on two trees of four test files
# that have a `# timeout:` line. In a.test.sh only the note after the limit changes, and the standalone c.test.sh gets a
# note after `# timeout: 300`: FILELIMIT reads only the number, so it prints both. In b.test.sh the limit changes, and
# the engine case file conveyor/tests/d.test.sh gets a note after the exact form `# timeout: 300`, the only form
# conveyor.test.sh reads for its cases: it prints neither. Bug it catches: codesame() kept the whole timeout line as
# code, so a change to the note alone made a standalone file's tests run again.
t_rerunkepttimeout() {
  rk_cacheuse
  local w=$T/$CASE/cards/c7 d=conveyor/tests/d.test.sh ta tb
  mkdir -p "$w/conveyor/tests" || fail "the case folder could not be made"
  # The fixture's .gitignore names conveyor/ (its state folder), so the case file is added with -f; once tracked, add -A stages its edits.
  printf '%s\n' '#!/usr/bin/env bash' '# timeout: 300 (one note)' 'echo x' > "$w/a.test.sh" \
    && printf '%s\n' '#!/usr/bin/env bash' '# timeout: 300 (a note)' 'echo x' > "$w/b.test.sh" \
    && printf '%s\n' '#!/usr/bin/env bash' '# timeout: 300' 'echo x' | tee "$w/c.test.sh" > "$w/$d" \
    && git -C "$w" add -f -- "$d" && git -C "$w" add -A && ta=$(git -C "$w" write-tree) \
    && printf '%s\n' '#!/usr/bin/env bash' '#  timeout: 300   (another note)' 'echo x' > "$w/a.test.sh" \
    && printf '%s\n' '#!/usr/bin/env bash' '# timeout: 200 (a note)' 'echo x' > "$w/b.test.sh" \
    && printf '%s\n' '#!/usr/bin/env bash' '# timeout: 300 (a note)' 'echo x' | tee "$w/c.test.sh" > "$w/$d" \
    && git -C "$w" add -A && tb=$(git -C "$w" write-tree) || fail "the two trees could not be staged"
  ( HERE=$SRC STATE=$ST/cards.jsonl; . "$SRC/lib/testlines.sh" \
    && printf '%s\n' {a,b,c}.test.sh "$d" | codesame "$w" "$ta" "$tb" ) > "$T/$CASE/run.out" 2>&1 || :
  [ "$(paste -sd ' ' - < "$T/$CASE/run.out")" = "a.test.sh c.test.sh" ] \
    || fail "codesame of a.test.sh (only the note after '# timeout: 300' changed), b.test.sh ('# timeout: 300 (a note)' to 200), c.test.sh and $d (each '# timeout: 300' given a note) did not print a.test.sh and c.test.sh alone: $(cat "$T/$CASE/run.out")"
}

# Bugs it catches (self-heals list): codesame() kept a comment after code on a line (`f(); // note`, `x=1 # note`) as
# code, so an edit of that comment alone ran the file's tests again; and a `<<` shift in `$((...))` opened a heredoc,
# so a comment line after it counted as code. a.sh, b.js and c.py each change only such a comment, d.sh only a comment
# line after `n=$((1<<x))`: codesame() prints all four. e.sh changes a `#` inside quotes, which is data: not printed.
# Bug it catches too (self-heals list): f.js gets ` /*` after its last `}());`, a block comment that never closes, so
# the file no longer parses; codesame() cut it as a comment and printed f.js. It is not printed.
t_rerunkepttrailing() {
  rk_cacheuse
  local w=$T/$CASE/cards/c7 ta tb
  printf '%s\n' 'x=1 # one note' > "$w/a.sh" && printf '%s\n' 'f(); // one note' > "$w/b.js" && printf '%s\n' 'x = 1  # one note' > "$w/c.py" \
    && printf '%s\n' 'n=$((1<<x))' '# one note' 'y=2' > "$w/d.sh" && printf '%s\n' 'echo "a # one"' > "$w/e.sh" && printf '%s\n' '(function () {' '}());' > "$w/f.js" \
    && git -C "$w" add -A && ta=$(git -C "$w" write-tree) \
    && printf '%s\n' 'x=1   # another note' > "$w/a.sh" && printf '%s\n' 'f();  /* another note */' > "$w/b.js" && printf '%s\n' 'x = 1 # another' > "$w/c.py" \
    && printf '%s\n' 'n=$((1<<x))' '# another note' 'y=2' > "$w/d.sh" && printf '%s\n' 'echo "a # two"' > "$w/e.sh" && printf '%s\n' '(function () {' '}()); /*' > "$w/f.js" \
    && git -C "$w" add -A && tb=$(git -C "$w" write-tree) || fail "the two trees could not be staged"
  ( HERE=$SRC STATE=$ST/cards.jsonl; . "$SRC/lib/testlines.sh" \
    && printf '%s\n' a.sh b.js c.py d.sh e.sh f.js | codesame "$w" "$ta" "$tb" ) > "$T/$CASE/run.out" 2>&1 || :
  [ "$(paste -sd ' ' - < "$T/$CASE/run.out")" = "a.sh b.js c.py d.sh" ] \
    || fail "codesame of a.sh, b.js, c.py (a comment after code changed), d.sh (a comment line after a shift in \$((...))), e.sh (a # in quotes) and f.js (an unclosed /* after its last line's code) did not print the first four alone: $(cat "$T/$CASE/run.out")"
}

# Card c7's last run of a.test.sh, b.test.sh and c.test.sh (each a helper h and the cases one, two and three) passed
# one and three and failed two, and passed d.test.sh whole. The last pass of each read the file itself, and c.test.sh's
# read s.sh too. A fix edits the body of two and three in each test file, h in b.test.sh, and the code of s.sh. The
# list for the run again (rerunsince()) keeps a.test.sh's `ok` line of one and its `fail` line of two, and drops its
# `ok` line of three, so the run again runs two and three alone. It keeps no line of b.test.sh (an edit outside its
# cases), c.test.sh (its pass read s.sh) or d.test.sh (a `pass` line, which names no case to keep). Bug it catches
# (#2140): a fix to 1 failing case of a file of many cases dropped each `ok` line of the file, so its passed cases ran again.
t_rerunkeptcase() {
  rk_cacheuse
  local w=$T/$CASE/cards/c7 t1 t
  for t in a b c d; do printf '%s\n' 'h() { echo h; }' 't_one() {' '  echo 1' '}' 't_two() {' '  echo 2' '}' 't_three() {' '  echo 3' '}' > "$w/$t.test.sh"; done
  echo 'echo s' > "$w/s.sh"
  git -C "$w" add -A && git -C "$w" commit -qm files || fail "main's files could not be committed"
  t1=$(git -C "$w" write-tree) && printf 'change\told\nbase\t%s\ntree\t%s\n' "$(git -C "$w" rev-parse HEAD)" "$t1" > "$w.rerun" \
    && for t in a b c; do printf 'ok\t%s.test.sh\tone\nfail\t%s.test.sh\ttwo\nok\t%s.test.sh\tthree\n' "$t" "$t" "$t" >> "$w.rerun"; done \
    && printf 'pass\td.test.sh\n' >> "$w.rerun" \
    && for t in a b c d; do printf '%s\n' "h() { echo $([ $t = b ] && echo H || echo h); }" 't_one() {' '  echo 1' '}' 't_two() {' '  echo 22' '}' 't_three() {' '  echo 33' '}' > "$w/$t.test.sh"; done \
    && echo 'echo S' > "$w/s.sh" && git -C "$w" add -A || fail "the fix's change could not be staged"
  LASTPASS=$'a.test.sh\ta.test.sh\nb.test.sh\tb.test.sh\nc.test.sh\tc.test.sh\ts.sh\nd.test.sh\td.test.sh' \
    rk_cacherun 'rerunsince "$wt" new "$(git -C "$wt" rev-parse HEAD)" "$(git -C "$wt" write-tree)"; echo $? > "$T/$CASE/rc"'
  [ "$(cat "$T/$CASE/rc")" = 0 ] && [ "$(grep -E $'^(pass|ok|fail)\t' "$w.rerun")" = $'ok\ta.test.sh\tone\nfail\ta.test.sh\ttwo' ] \
    || fail "after a fix to the cases two and three of a, b, c and d.test.sh, h of b.test.sh and the code of s.sh read by c.test.sh's pass (rerunsince \$wt new HEAD tree), the list did not keep a.test.sh's ok line of one and fail line of two alone (exit $(cat "$T/$CASE/rc")): $(cat "$w.rerun" "$T/$CASE/run.out" 2>&1)"
  # The run again picks the cases of a.test.sh changed since this tree (test-changed.sh casesof): with none named, it
  # picked those changed since HEAD, so it ran passed cases the fix did not touch and skipped a failed one it fixed.
  [ "$(sed -n 's/^tested\t//p' "$w.rerun")" = "$t1" ] \
    || fail "after a fix to the cases two and three (rerunsince \$wt new HEAD tree), the list did not name the tree last tested ($t1) on its tested line: $(cat "$w.rerun")"
}

# rerunkeep(), the bash twin of pylib.testsel's keep() that CONVEYOR_PY_VERIFY checks it against, called directly: a
# fix to src/z.sh, which no pass read, keeps c.test.sh's lines but the `ok` line of four, the case flakyoff() kept off
# (its `off` line). Bug it catches: that `ok` line outlived its `off` line, so four stayed skipped once its flaky entry
# aged out, and the two copies of keep() gave different lists.
t_rerunkeepoff() {
  local w=$T/$CASE/cards/c7
  mkdir -p "${w%/*}" && printf 'change\told\nok\tc.test.sh\tone\nok\tc.test.sh\tfour\noff\tc.test.sh\tfour\nfail\tc.test.sh\tthree\n' > "$w.rerun" \
    || fail "the list could not be written"
  ( STATE=$T/$CASE/state/cards.jsonl; . "$SRC/lib/testlines.sh" && TESTCACHE='' rerunkeep "$w" $'M\tsrc/z.sh' a b ) > "$T/$CASE/run.out" 2>&1; RC=$?
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = $'ok\tc.test.sh\tone\nfail\tc.test.sh\tthree' ] \
    || fail "rerunkeep after a fix to src/z.sh kept the ok line of four, the case an off line names, or other lines (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Card c7's last run ended before any test file started (a worker died): its list has the change, base and tree lines
# alone. A fix edits a.test.sh. Bug it catches: a list with no pass, ok or fail line failed rerunsince() (grep found no
# line, under pipefail), so the run was a refused full run and the list named no changed file.
t_rerunkeptempty() {
  rk_cacheuse
  local w=$T/$CASE/cards/c7 t1
  printf '%s\n' 't_one() {' '  echo 1' '}' > "$w/a.test.sh"
  git -C "$w" add -A && git -C "$w" commit -qm files || fail "main's files could not be committed"
  t1=$(git -C "$w" write-tree) && printf 'change\told\nbase\t%s\ntree\t%s\n' "$(git -C "$w" rev-parse HEAD)" "$t1" > "$w.rerun" \
    && printf '%s\n' 't_one() {' '  echo 11' '}' > "$w/a.test.sh" && git -C "$w" add -A || fail "the fix's change could not be staged"
  LASTPASS=$'a.test.sh\ta.test.sh' rk_cacherun 'rerunsince "$wt" new "$(git -C "$wt" rev-parse HEAD)" "$(git -C "$wt" write-tree)"; echo $? > "$T/$CASE/rc"'
  [ "$(cat "$T/$CASE/rc")" = 0 ] && [ "$(grep -cE $'^(pass|ok|fail)\t' "$w.rerun")" = 0 ] && [ "$(sed -n 's/^changed\t//p' "$w.rerun")" = a.test.sh ] \
    || fail "after a fix to a.test.sh on a list with no pass, ok or fail line (rerunsince \$wt new HEAD tree), it failed or did not name a.test.sh alone as changed (exit $(cat "$T/$CASE/rc")): $(cat "$w.rerun" "$T/$CASE/run.out" 2>&1)"
}

# Card c7's last run passed v.test.sh and q.test.sh; $TESTLINES says v.test.sh ran lines 4 to 6 of s.js (8 lines) on
# the tree last tested. A fix of whitespace alone adds a blank line after line 1 of s.js and indents lines 3 and 4
# (adjacent uncovered and covered lines), and the list for the run again (rerunsince()) keeps the pass of v.test.sh
# (codesame()); a second fix then changes old line 3 (line 4 now). The list after it keeps that pass too: the second
# fix touched no line it ran.
# Bug it catches: the kept pass left its row on the old tree and blob while the list's tree moved on (always, or when
# a hunk of the first fix touched one of its lines), or _moved() marked both lines of the equal-count hunk (-3,2 +4,2)
# covered (self-heals entry hf7ef64563cc8), so at the second fix v.test.sh ran again for nothing.
t_rerunkeptlinestwice() {
  rk_cacheuse
  local w=$T/$CASE/cards/c7 t1 b
  echo v > "$w/v.test.sh"; echo q > "$w/q.test.sh"; printf '%s\n' 1 2 3 4 5 6 7 8 > "$w/s.js"
  git -C "$w" add -A && git -C "$w" commit -qm files || fail "main's files could not be committed"
  b=$(git -C "$w" rev-parse HEAD:s.js) && t1=$(git -C "$w" write-tree) \
    && printf 'change\told\nbase\t%s\ntree\t%s\n' "$(git -C "$w" rev-parse HEAD)" "$t1" > "$w.rerun" && printf 'pass\t%s\n' {v,q}.test.sh >> "$w.rerun" \
    && printf '%s\n' 1 '' 2 '  3' '  4' 5 6 7 8 > "$w/s.js" && git -C "$w" add -A || fail "the first fix could not be staged"
  LASTPASS=$'v.test.sh\ts.js\nq.test.sh\tq.test.sh' \
    rk_cacherun 'printf "v.test.sh\ts.js\t%s\t4-6\t4-6\t%s\n" '"$b $t1"' > "$TESTLINES" || exit 1
      rerunsince "$wt" one "$(git -C "$wt" rev-parse HEAD)" "$(git -C "$wt" write-tree)"; echo $? > "$T/$CASE/rc"'
  [ "$(cat "$T/$CASE/rc")" = 0 ] && [ "$(grep $'^pass\t' "$w.rerun")" = $'pass\tv.test.sh\npass\tq.test.sh' ] \
    || fail "after a first fix that added a blank line after line 1 of s.js and indented line 4 (rerunsince \$wt one HEAD tree), the list did not keep the passes of v.test.sh and q.test.sh (exit $(cat "$T/$CASE/rc")): $(cat "$w.rerun" "$T/$CASE/run.out" 2>&1)"
  printf '%s\n' 1 '' 2 THREE '  4' 5 6 7 8 > "$w/s.js" && git -C "$w" add -A || fail "the second fix could not be staged"
  LASTPASS=$'v.test.sh\ts.js\nq.test.sh\tq.test.sh' \
    rk_cacherun 'rerunsince "$wt" two "$(git -C "$wt" rev-parse HEAD)" "$(git -C "$wt" write-tree)"; echo $? > "$T/$CASE/rc"'
  [ "$(cat "$T/$CASE/rc")" = 0 ] && [ "$(grep $'^pass\t' "$w.rerun")" = $'pass\tv.test.sh\npass\tq.test.sh' ] \
    || fail "after a second fix to old line 3 of s.js (rerunsince \$wt two HEAD tree), the list dropped the pass of v.test.sh, which ran old lines 4 to 6 alone (exit $(cat "$T/$CASE/rc")): $(cat "$w.rerun" "$T/$CASE/run.out" 2>&1)"
}

# cachehits() of a $TESTCACHE with a pass and a reads-only row (`-` before its hash, cachekeep(): r.test.sh read an
# untracked path) hands cachesums() the pass's files alone. Bug it catches: each lookup hashed the reads-only row's
# files too, though its `-` key never matches a hash, so every lookup did that work for nothing.
t_rerunhitsreads() {
  rk_cacheuse
  local w=$T/$CASE/cards/c7
  echo v > "$w/v.test.sh"; echo r > "$w/r.test.sh"
  ( STATE=$ST/cards.jsonl; . "$SRC/lib/testcache.sh" && mkdir -p "${TESTCACHE%/*}" \
    && printf 'h1\tc0\tv.test.sh\tv.test.sh\n-h9\tc0\tr.test.sh\tr.test.sh\tnode_modules/x.js\n' > "$TESTCACHE" \
    && eval "sums0 ()$(declare -f cachesums | tail -n +2)" \
    && cachesums() { tee -a "$T/$CASE/hashed" | sums0 "$@"; } \
    && cachehits "$w" > /dev/null ) > "$T/$CASE/run.out" 2>&1 \
    || fail "cachehits could not be run: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$T/$CASE/hashed" 2>/dev/null)" = $'v.test.sh\tv.test.sh' ] \
    || fail "cachehits \$wt, with a pass of v.test.sh and a reads-only row of r.test.sh in \$TESTCACHE, gave cachesums other lines than the pass's: $(cat "$T/$CASE/hashed" "$T/$CASE/run.out" 2>&1)"
}

# testclock() with TEST_LATE: the runner's log `files` names a.test.sh begun, then b.test.sh begun and stopped by its
# own limit (`-- timeout`), and the run's output is a FIFO no one writes. At the run's limit (1 s) it sends ALRM to the
# run (here a sleep) and names a.test.sh, not b.test.sh, the file begun last, in <worktree>.late. Bugs it catches: each
# look read the whole output for a `timed out` line that the log's `-- timeout` line already gives, and the FIFO makes
# that read block, so no ALRM came; a clock that left out the `-- timeout` line named b.test.sh.
# The sleep's own 20 s bounds the wait: a direct check cannot see a read but by its effect, and the stand-in for
# timeout's pid ends by ALRM or by itself. The FIFO is opened and closed after, to free a blocked reader.
t_rerunclocklogs() {
  local w=$T/$CASE/wt
  mkdir -p "$w.testlog" && printf '%s\n' 'TESTRUN files=2' '== a.test.sh' '== b.test.sh' '-- timeout b.test.sh' > "$w.testlog/files" && mkfifo "$w.test" \
    || fail "the run's log and output could not be made"
  ( export HERE=$SRC CODE=$SRC ST=$T/$CASE/state STATE=$T/$CASE/state/cards.jsonl
    . "$SRC/lib/slots.sh" && . "$SRC/lib/session.sh" && . "$SRC/lib/testlist.sh" || exit 9
    sleep 20 & p=$! # sleep: the stand-in for timeout's pid, ended by ALRM; its 20 s bound a clock that blocks
    (TEST_LATE=1 testclock "$p" "$w.turnwait" 1) & c=$!
    wait "$p"; echo "$?" > "$T/$CASE/rc"
    kill "$c" 2>/dev/null; exec 3<> "$w.test"; exec 3>&-; wait "$c" ) > "$T/$CASE/run.out" 2>&1
  [ "$(cat "$T/$CASE/rc")" = 142 ] && [ "$(cut -f2,3 "$w.late" 2>/dev/null)" = $'a.test.sh\t1' ] \
    || fail "testclock with TEST_LATE, a log naming a.test.sh open, b.test.sh timed out and a FIFO as the output, did not send ALRM (exit $(cat "$T/$CASE/rc")) or name a.test.sh in .late: $(cat "$w.late" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches: a Python unittest file's failed output keeps its summary, `Ran 3 tests in 0.003s`, and the run's
# signature (testsig(), lib/attempts.sh) kept that time, so the same failure a run later, in 0.004s, was not read as a
# repeat (testsigseen()) and went to another paid test-fix round.
t_rerunsigunittest() {
  rk_cacheuse
  local w=$T/$CASE/cards/c7
  echo two >> "$w/a.txt"
  ( cd "$R" && export BRANCH=main STUCK=60 && . "$SRC/lib/cardgit.sh" && . "$SRC/lib/attempts.sh" || exit 9
    f() { jq -cn --arg t "$1" '{files: [{file: "t.test.py", fail: "FAIL: test_a", output: "AssertionError: 1 != 2\nRan 3 tests in \($t)s\n\nFAILED (failures=1)", cases: []}]}'; }
    testsigkeep "$w" "$(f 0.003)" || exit 3; testsigseen "$w" "$(f 0.004)" && echo "a repeat" ) > "$T/$CASE/run.out" 2>&1; RC=$?
  [ "$RC" = 0 ] && grep -qx 'a repeat' "$T/$CASE/run.out" \
    || fail "the same unittest failure, run in 0.004s in place of 0.003s, was not read as a repeat (exit $RC): $(cat "$w.testsigs" "$T/$CASE/run.out" 2>&1)"
}

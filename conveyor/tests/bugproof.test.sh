#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of the bug-card check after a build (bugproof(), lib/bugproof.sh): which change it skips and which it
# runs on main's code without the fix.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/mainredproof.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/prereview.sh"

proofsetup() {
  setup '[]'
  echo '{"rules":{"bugproof":true}}' > "$ST/control.json"
}

# Count the two proof invocations and any pretest invocation. Stop at pretest's pass record, before the model call.
proofreview() { # <change between proof and review> <expected invocations> [extra proof command] [existing]
  proofsetup
  tune '.test.fileCommand = "bash \"$CONVEYOR_TEST_FILE\"" | .test.files["b.test.sh"].noCache = true'
  local script='echo "$CONVEYOR_TEST_FILE" >> "$STUB/invocations"
grep -qx fixed a.txt || exit 1'
  script+=$'\n'"${3:-:}"
  local base=(b.txt one)
  if [ "${4:-}" = existing ]; then
    local before='t_old() { :; }' after='if declare -F t_added >/dev/null; then t_added; fi'
    base+=(a.test.sh "$before"$'\n'"$after")
    script="$before"$'\nt_added() {\n'"$script"$'\n}\n'"$after"
  fi
  fx_wt 'echo fixed >> a.txt
    printf "%s\n" "$script" > a.test.sh && cat a.test.sh > b.test.sh' "${base[@]}"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'real=$(declare -f tests owntests)
    '"$PRETEST"'
    eval "$real"
    issue="{\"number\":7,\"body\":\"body\"}"
    bugproof "$c" "$wt" "$issue" || exit 2
    '"$1"' || exit 3
    prereview() { go=""; }
    cardfailed() { exit 4; }
    recordtestpass() { exit 0; }
    cardreview
    exit 5'
  allset
  [ "$RC" = 0 ] && [ "$(grep -cxF a.test.sh "$STUB/invocations")" = "$2" ] &&
    [ "$(grep -cxF b.test.sh "$STUB/invocations")" = 3 ] ||
    fail "expected $2 runs of a.test.sh and three of noCache b.test.sh (exit $RC): $(indented "$STUB/invocations" "$FXWT.unfixed" "$T/$CASE/run.out" "$FXWT.test")"
}

# A clean whole-file proof ran twice with the fix. A noCache file must still run both times.
t_bugproofreuse() { proofreview ':' 2; }
# Pretest reran an added case despite a whole-file proof. Only that case may count toward the Test step.
t_bugproofselected() {
  proofreview ':' 2 '' existing
  grep -qxF $'ok\ta.test.sh\tadded' "$FXWT.rerun" && ! grep -qxF $'pass\ta.test.sh' "$FXWT.rerun" ||
    fail "expected only the added case of a.test.sh: $(indented "$FXWT.rerun")"
}
# A staged product edit leaves HEAD alone but invalidates the proof.
t_bugproofedit() { proofreview 'echo edit >> "$wt/a.txt" && git -C "$wt" add a.txt' 3; }
# A fit can change only the base commit, leaving the index tree identical.
t_bugprooffit() { proofreview 'git -C "$wt" commit -qm moved --only --allow-empty' 3; }
# A different command must run even on the exact tree the proof tested.
t_bugproofcommand() { proofreview 'jq ".test.fileCommand += \" # changed\"" "$PACK" > "$PACK.new" && mv "$PACK.new" "$PACK"' 3; }
# A runner that passed only a named case gave no whole-file pass.
t_bugproofpartial() {
  proofreview ':' 3 'printf "TESTRUN case\t%s\tone\n" "$CONVEYOR_TEST_FILE" >> "$CONVEYOR_TEST_LOG/selection"'
}
# Even the passing file of a failed proof run must run in pretest.
t_bugproofmixed() {
  proofreview ':' 3 '[[ $PWD != */mainrun/* || $CONVEYOR_TEST_FILE != b.test.sh ]]'
}

# With bugproof off, main-red must still run the named cases with and without the change.
# A passing file hid a renamed red case behind the same reason as a run with no file result.
t_bugproofrename() {
  local got w=$T/$CASE/cards/cfix
  redsetup ''
  got=$(redcheck $'rename:one\nc.test')
  [[ $got == "exit 2"$'\n'*"a.test: one"*"renamed or removed the case"* ]] || fail "rename: $got"
  git -C "$R" worktree remove --force "$w"
  got=$(redcheck $'one\nc.test')
  [[ $got == "exit 0"$'\n'*"passes with it"*"a.test: one"* ]] || fail "same name: $got"
  git -C "$R" worktree remove --force "$w"
  got=$(redcheck $'stop:one\nc.test')
  [[ $got == "exit 2"$'\n'*'with the change gave no result for `a.test: one`, so it proves nothing either way'* ]] || fail "no file result: $got"
}

# The files given, each line indented, for a failure message: the fixture's own run logs `== a.test.sh` and
# `-- ok a.test.sh` lines, which the Test step running this file would read as a second test file and stop the run.
indented() { cat "$@" 2>&1 | sed 's/^/  /'; } # <file>...

# Bug it catches (#3147): a bug card whose change is one test file alone was not skipped with the reason "the change has
# no product code" before its review. Its build changes a.test.sh alone; the check is skipped with that reason, and the
# card goes on to its review.
t_bugproofnoproduct() {
  setup "[$(issue 7 2026-01-01 bug P1)]"; echo "$GO" > "$STUB/review.1"; echo 'bash a.test.sh' > "$STUB/mainrun-cmd"
  loop control rules bugproof=on >/dev/null || fail "could not turn bugproof on"
  echo 'echo true > a.test.sh' > "$STUB/build"
  # loop: the step after the build and the review after it are card()'s own order, which no direct call of bugproof() shows
  loop run >/dev/null || fail "run exited non-zero: $(indented "$STUB/run.out")"
  [ "$(st 'select(.step == "bugproof") | [.result, .reason] | join(" | ")')" = 'skipped | the change has no product code' ] \
    || fail "a bug card whose change is a.test.sh alone was not skipped as having no product code: $(st 'select(.step == "bugproof" or .step == "blocked") | tojson')"
  [ "$(st 'select(.step | IN("build", "bugproof", "review")) | .step' | tr '\n' ' ')" = 'build bugproof review ' ] \
    || fail "the card did not go from its one build to the skipped check and then its review: $(st '.step' | tr '\n' ' ')"
}

# Bugs it catches (#3147): a change of a test file, the helper beside it that it sources (a.helpers.sh, no test name)
# and a noCache mark in the pack was run on main's code, as the helper and the pack were taken for product code, and
# blocked; and a change to the pack alone, whose issue names a.test.sh as its proof, must still run a.test.sh there.
t_bugproofhelper() {
  proofsetup
  jq -cn '{number: 7, body: "body\n\n## Done when\na.test.sh fails on main and passes with the fix."}' > "$T/$CASE/issue.json" || fail "the issue"
  printf '%s\n' 'while IFS=$'"'\\t'"' read -r k f; do [ "$k" = fail ] || continue; echo "$f" >> "$STUB/mainran"; bash "$f" || exit 1; done < "${CONVEYOR_TEST_RERUN:-/dev/null}"' \
    > "$STUB/mainrun-cmd" || fail "the run on main" # stub: each file of the run's list, as test.fileCommand runs it, noted
  # The pack is staged with -f, as the fixture's .gitignore leaves .conveyor/ out.
  fx_wt "mkdir -p .conveyor; jq '.test.files[\"a.test.sh\"].noCache = true' '$R/.conveyor/project.json' > .conveyor/project.json && git add -f .conveyor/project.json" \
    a.helpers.sh 'ok() { true; }' a.test.sh '. ./a.helpers.sh; ok'
  fx_in 'bugproof c7 "$FXWT" "$(cat "$T/$CASE/issue.json")"'
  local rs; rs=$(st 'select(.step == "bugproof") | .reason' 2>/dev/null)
  grep -qx a.test.sh "$STUB/mainran" 2>/dev/null && ! grep -qx 'the change has no product code' <<<"$rs" \
    || fail "a change to the pack alone, whose issue names a.test.sh, was not run on main's code (exit $RC): $(indented "$STUB/mainran" "$FXWT.unfixed" "$T/$CASE/run.out")"
  (cd "$FXWT" && echo 'ok() { :; }' > a.helpers.sh && echo '. ./a.helpers.sh; ok; true' > a.test.sh && git add -A) || fail "the helper's change"
  fx_in 'bugproof c7 "$FXWT" "$(cat "$T/$CASE/issue.json")"'
  [ "$RC" = 0 ] && [ "$(st 'select(.step == "bugproof") | [.result, .reason] | join(" | ")' | tail -n 1)" = 'skipped | the change has no product code' ] \
    || fail "a change of a.test.sh, its helper a.helpers.sh and the pack was not skipped as having no product code (exit $RC): $(st 'select(.step == "bugproof") | tojson') $(indented "$FXWT.unfixed" "$T/$CASE/run.out")"
}

# Bug it catches: a comment that names a test helper (b.sh's `# a.helpers ...`) was read as product code that uses
# it, so a change of a.test.sh and its helper a.helpers.sh was run on main's code. It is skipped as test-only.
t_bugproofhelpernote() {
  proofsetup
  fx_wt 'echo "ok() { :; }" > a.helpers.sh && echo ". ./a.helpers.sh; ok; true" > a.test.sh' \
    a.helpers.sh 'ok() { true; }' a.test.sh '. ./a.helpers.sh; ok' b.sh '# a.helpers holds the cases of a.test.sh'
  fx_in 'bugproof c7 "$FXWT" "{\"number\": 7, \"body\": \"body\"}"'
  [ "$RC" = 0 ] && [ "$(st 'select(.step == "bugproof") | [.result, .reason] | join(" | ")')" = 'skipped | the change has no product code' ] \
    || fail "a change of a.test.sh and a.helpers.sh, which b.sh names in a comment alone, was not skipped as having no product code (exit $RC): $(st 'select(.step == "bugproof") | tojson') $(indented "$T/$CASE/run.out")"
}

# Bug it catches: a test helper the change deletes (a.helpers.sh, once a.test.sh sources a.load.sh itself) was not on
# disk, so it was read as product code and the change was run on main's code. It is skipped as test-only.
t_bugproofhelpergone() {
  proofsetup
  fx_wt 'git rm -q a.helpers.sh && echo ". ./a.load.sh; ok" > a.test.sh' \
    a.load.sh 'ok() { true; }' a.helpers.sh '. ./a.load.sh' a.test.sh '. ./a.helpers.sh; ok'
  fx_in 'bugproof c7 "$FXWT" "{\"number\": 7, \"body\": \"body\"}"'
  [ "$RC" = 0 ] && [ "$(st 'select(.step == "bugproof") | [.result, .reason] | join(" | ")')" = 'skipped | the change has no product code' ] \
    || fail "a change of a.test.sh that deletes its helper a.helpers.sh was not skipped as having no product code (exit $RC): $(st 'select(.step == "bugproof") | tojson') $(indented "$T/$CASE/run.out")"
}

passingbug() {
  setup "[$(issue 7 2026-01-01 bug P1)]"
  echo "$GO" > "$STUB/review.1"
  mainnoted
  echo 'echo two >> a.txt; echo true > a.test.sh' > "$STUB/build"
}

# A later change to On must not send a card with no test back to Build or drop the review instruction.
t_bugproofnotestoff() {
  proofsetup
  issue 7 2026-01-01 bug P1 > "$T/$CASE/issue.json"
  fx_wt 'echo two >> a.txt' b.txt one
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'CARDCTL="{\"rules\":{\"bugproof\":false}}"
    issue=$(cat "$T/$CASE/issue.json")
    bugfirst "$issue" && bugproof c7 "$FXWT" "$issue" && reviewseen "$FXWT" "$BUGREVIEW"'
  [ "$RC" = 0 ] && grep -qF "write or find a failing case" "$T/$CASE/run.out" \
    && grep -qF "the check did not run. Judge whether each new test would fail without the fix" "$T/$CASE/run.out" \
    || fail "missing test with proof off at card start (exit $RC): $(indented "$T/$CASE/run.out" "$FXWT.unfixed")"
}

# A missing rule must not send a passing test back to Build or run it on main.
t_bugproofoff() {
  passingbug
  # loop: only the build-to-review transition shows a second build or a missing review.
  loop run >/dev/null || fail "run exited non-zero: $(indented "$STUB/run.out")"
  [ ! -e "$STUB/mainran" ] && [ "$(st 'select(.step | IN("build", "bugproof", "review")) | .step' | tr '\n' ' ')" = 'build bugproof review ' ] \
    && [[ $(st 'select(.step == "bugproof") | [.result, .reason] | join(" | ")') == "skipped | the rule Prove a bug card's tests is off" ]] \
    || fail "expected one build, no run on main and a skipped proof before review: $(st '[.step,.result,.reason] | tojson')"
}

# Bug it catches: the skip of a change with no product code taken for any change with a test file in it. Beside
# a.test.sh (it passes on main's code) the build changes a.txt, a product file: the check runs as before, so the second
# build's line has the reason "the new tests pass without the fix, so they do not prove it" and the card blocks.
t_bugproofproduct() {
  passingbug
  loop control rules bugproof=on >/dev/null || fail "could not turn bugproof on"
  # loop: the second build session and the block after it are card()'s own order, which no direct call of bugproof() shows
  loop run >/dev/null || fail "run exited non-zero: $(indented "$STUB/run.out")"
  [ "$(st 'select(.step == "build") | .reason' | sed -n 2p)" = 'the new tests pass without the fix, so they do not prove it' ] \
    || fail "a bug card with a product file and a test that passes on main did not get the check's second build: $(st 'select(.step == "build" or .step == "bugproof") | tojson')"
  [ "$(st 'select(.step | IN("bugproof", "review", "blocked")) | .step' | tr '\n' ' ')" = 'blocked ' ] \
    || fail "the card was not blocked by the check with no review: $(st '.step' | tr '\n' ' ')"
}

# Bug it catches (#3150): a changed test file that reads its stdin to the end waited with no end in the check of a bug
# card, as its stdin was not at its end. a.test.sh reads its stdin whole, then fails on main's code (a.txt has one line
# fewer) and passes with the fix. With stdin from /dev/null the read ends at once and the check holds the test as its
# proof (exit 0); with stdin left open the file waits until its `# timeout: 20` line stops it, which proves nothing.
t_bugproofstdin() {
  proofsetup; echo 'bash "$CONVEYOR_TEST_FILE"' > "$STUB/mainrun-cmd"
  jq -cn '{number: 7, body: "body"}' > "$T/$CASE/issue.json" || fail "the issue"
  local n=$(($(wc -l < "$R/a.txt") + 1))
  # Check EOF in each timed run. Setup and both runs together can take longer than one file's limit.
  fx_wt "echo two >> a.txt; printf '%s\n' '# timeout: 20' 'cat > /dev/null && echo eof >> \"\$STUB/reads\"' '[ \"\$(wc -l < a.txt)\" -ge $n ]' > a.test.sh" b.txt one
  fx_in 'bugproof c7 "$FXWT" "$(cat "$T/$CASE/issue.json")"'
  [ "$RC" = 0 ] && [ "$(cat "$STUB/reads")" = $'eof\neof' ] && grep -qF 'at least one fails without the fix, as it should' "$FXWT.unfixed" \
    || fail "a.test.sh did not reach EOF on both runs and prove the fix (exit $RC): $(indented "$STUB/reads" "$FXWT.unfixed" "$T/$CASE/run.out")"
}

# Bug it catches (#3150): a test file that ran past its time limit on main's code was taken as a failing test, so a file
# that waits for ever (the Board's pool worker, run as a test file) was taken as proof of the bug. a.test.sh sleeps
# past its `# timeout: 2` line: the check ends it at that limit (the result names the 2 s limit, and the check ends
# before a 10 s stop could), and the card gets the reason of a run with no failing test (UNFIXED, exit 1), not a proof
# (exit 0) and not a block for a run with no result (exit 2).
t_bugprooflate() {
  proofsetup; echo 'bash "$CONVEYOR_TEST_FILE"' > "$STUB/mainrun-cmd"
  jq -cn '{number: 7, body: "body"}' > "$T/$CASE/issue.json" || fail "the issue"
  # Start the clock in the file so proof worktree setup cannot use up the ten seconds.
  fx_wt "echo two >> a.txt; printf '%s\n' '# timeout: 2' 'echo \$EPOCHSECONDS > \"\$STUB/start\"' 'sleep 60' > a.test.sh" b.txt one # sleep: the file must outrun its limit
  fx_in 'bugproof c7 "$FXWT" "$(cat "$T/$CASE/issue.json")"; r=$?; printf "%s\n" "$BUGWHY" > "$T/$CASE/why"; exit $r'
  local t0
  read -r t0 < "$STUB/start" || fail "a.test.sh did not record its start"
  [ "$RC" = 1 ] && [ $((EPOCHSECONDS - t0)) -lt 10 ] && [ "$(cat "$T/$CASE/why" 2>/dev/null)" = 'the new tests pass without the fix, so they do not prove it' ] \
    && grep -qF 'a.test.sh timed out: it ran past its time limit, 2 s,' "$FXWT.unfixed" && grep -qF 'but no test failed in it' "$FXWT.unfixed" \
    || fail "a.test.sh, which sleeps past its 2 s limit, did not end at that limit with the reason of a run with no failing test (exit $RC, $((EPOCHSECONDS - t0)) s, reason $(cat "$T/$CASE/why" 2>&1)): $(indented "$FXWT.unfixed" "$T/$CASE/run.out")"
}

# Bug it catches (#3150 review): one file a time limit ended hid that another file gave no result. a.test.sh sleeps past
# its `# timeout: 2` line; b.test.sh logs that it was not started for want of room (`TESTRUN host`, as test-file.sh
# does). The check runs once more and blocks on b.test.sh's missing result (exit 2), not sends the card back as a run
# with no failing test (exit 1).
t_bugprooflatenoresult() {
  proofsetup; echo 'bash "$CONVEYOR_TEST_FILE"' > "$STUB/mainrun-cmd"
  jq -cn '{number: 7, body: "body"}' > "$T/$CASE/issue.json" || fail "the issue"
  fx_wt "echo two >> a.txt; printf '%s\n' '# timeout: 2' 'sleep 60' > a.test.sh; printf '%s\n' 'printf \"TESTRUN host\tb.test.sh\tno room\n\" >> \"\$CONVEYOR_TEST_LOG/test-file.log\"' 'exit 1' > b.test.sh" b.txt one # sleep: a.test.sh must outrun its limit, which only time passing does
  fx_in 'bugproof c7 "$FXWT" "$(cat "$T/$CASE/issue.json")"'
  [ "$RC" = 2 ] && grep -qF 'the proof run on main gave no result for b.test.sh' "$FXWT.unfixed" \
    || fail "b.test.sh, which gave no result beside a.test.sh that timed out, did not block the check on its missing result (exit $RC): $(indented "$FXWT.unfixed" "$T/$CASE/run.out")"
}

# Bug it catches (#3150 review): the bug-card check's run (testlist.sh bugrun()) named only the first file a time limit
# stopped in <worktree>.late, so with two such files the check took the second as a file with no result and blocked
# the card (exit 2). a.test.sh and c.test.sh each sleep past their `# timeout: 2` line: the card gets the reason of a run
# with no failing test (exit 1).
t_bugprooflatetwo() {
  proofsetup; echo 'bash "$CONVEYOR_TEST_FILE"' > "$STUB/mainrun-cmd"
  jq -cn '{number: 7, body: "body"}' > "$T/$CASE/issue.json" || fail "the issue"
  fx_wt "echo two >> a.txt; printf '%s\n' '# timeout: 2' 'sleep 60' > a.test.sh; cp a.test.sh c.test.sh" b.txt one # sleep: the files must outrun their limit, which only time passing does
  fx_in 'bugproof c7 "$FXWT" "$(cat "$T/$CASE/issue.json")"; r=$?; printf "%s\n" "$BUGWHY" > "$T/$CASE/why"; exit $r'
  [ "$RC" = 1 ] && [ "$(cat "$T/$CASE/why" 2>/dev/null)" = 'the new tests pass without the fix, so they do not prove it' ] \
    || fail "a.test.sh and c.test.sh, which both sleep past their 2 s limit, did not give the reason of a run with no failing test (exit $RC, reason $(cat "$T/$CASE/why" 2>&1)): $(indented "$FXWT.unfixed" "$T/$CASE/run.out")"
}

# An unmapped page and shell comment have no fix to take out. Missing tests must not block them.
t_bugproofnotes() {
  proofsetup
  fx_wt 'echo notes > README.md; echo "# note" >> check.sh' check.sh true
  fx_in 'bugproof c7 "$FXWT" "$(issue 7 2026-01-01)"'
  [ "$RC" = 0 ] && [ "$(st 'select(.step == "bugproof") | .result')" = skipped ] \
    || fail "page and comment blocked without a test (exit $RC): $WHY $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#3198): a bug card whose change has no test file was told to set tests.patterns, though the patterns
# were right and the session had added no test. Its change is a.txt alone: the reason says the change adds no test and
# names no tests.patterns.
t_bugproofnotestnone() {
  proofsetup
  fx_wt 'echo two >> a.txt' b.txt one
  fx_in 'bugproof c7 "$FXWT" "{\"number\": 7, \"body\": \"body\"}"; r=$?; printf "%s\n" "$BUGWHY" > "$T/$CASE/why"; exit $r'
  [ "$RC" = 1 ] && [ "$(cat "$T/$CASE/why" 2>/dev/null)" = 'no test file found in the change: the change adds or changes no test' ] \
    || fail "a change of a.txt alone, with no file in a test folder, was not refused with the reason that it adds no test (exit $RC, reason $(cat "$T/$CASE/why" 2>&1)): $(indented "$FXWT.unfixed" "$T/$CASE/run.out")"
}

# Bug it catches (#3198): a change to the suite's runner in a test folder, which the patterns match but which is no
# test file (test.wholeCommands), was named as a file the patterns miss, and the owner was told to set tests.patterns.
t_bugproofnotestrunner() {
  proofsetup; tune '.tests.patterns = ["*.test.sh", "tests/*.sh"] | .test.wholeCommands = ["tests/all.sh"]'
  mkdir -p "$R/tests" || fail "main's tests folder"
  fx_wt 'echo two >> a.txt; echo "# all" >> tests/all.sh' b.txt one tests/all.sh 'echo all'
  fx_in 'bugproof c7 "$FXWT" "{\"number\": 7, \"body\": \"body\"}"; r=$?; printf "%s\n" "$BUGWHY" > "$T/$CASE/why"; exit $r'
  [ "$RC" = 1 ] && [ "$(cat "$T/$CASE/why" 2>/dev/null)" = 'no test file found in the change: the change adds or changes no test' ] \
    || fail "a change of a.txt and the runner tests/all.sh, which the pattern tests/*.sh matches, was not refused with the reason that it adds no test (exit $RC, reason $(cat "$T/$CASE/why" 2>&1)): $(indented "$FXWT.unfixed" "$T/$CASE/run.out")"
}

# Bug it catches (#3198): a bug card whose change has a file in a test folder that tests.patterns miss got a reason
# that did not name that file. The pack's patterns are *.test.sh alone and the change adds tests/check.py: the reason
# names tests/check.py and tells the owner to set tests.patterns.
t_bugproofnotestmiss() {
  proofsetup; tune '.tests.patterns = ["*.test.sh"]'
  fx_wt 'echo two >> a.txt; mkdir -p tests; echo "assert True" > tests/check.py' b.txt one
  fx_in 'bugproof c7 "$FXWT" "{\"number\": 7, \"body\": \"body\"}"; r=$?; printf "%s\n" "$BUGWHY" > "$T/$CASE/why"; exit $r'
  [ "$RC" = 1 ] && [ "$(cat "$T/$CASE/why" 2>/dev/null)" = 'no test file found in the change (patterns: *.test.sh): the change has tests/check.py, which the patterns miss; set tests.patterns in .conveyor/project.json' ] \
    || fail "a change that adds tests/check.py, which the patterns *.test.sh miss, was not refused with the reason that names it (exit $RC, reason $(cat "$T/$CASE/why" 2>&1)): $(indented "$FXWT.unfixed" "$T/$CASE/run.out")"
}

# The run on main of each file the check gives, noted in $STUB/mainran: as test.fileCommand runs one file alone.
mainnoted() { echo 'echo "$CONVEYOR_TEST_FILE" >> "$STUB/mainran"; bash "$CONVEYOR_TEST_FILE"' > "$STUB/mainrun-cmd"; }

# Bug it catches (#3243): a fix proved by an existing test file that the issue names as failing on main, and that the
# change leaves as it is, was blocked, as the check ran only the test files the change touches. The change fixes s.sh
# and touches a.test.sh, which passes on main; the issue's `## What fails` names w.test.sh, which fails on main and
# passes with the fix: the check holds (exit 0) with w.test.sh as its proof.
t_bugprooffailsnamed() {
  proofsetup; mainnoted
  jq -cn '{number: 7, title: "s.sh is old", body: "body\n\n## What fails\n`w.test.sh` fails on main.\n\n## Done when\ns.sh is new."}' > "$T/$CASE/issue.json" || fail "the issue"
  fx_wt 'echo new > s.sh; echo "# more" >> a.test.sh' s.sh old a.test.sh true w.test.sh '! grep -q old s.sh'
  fx_in 'bugproof c7 "$FXWT" "$(cat "$T/$CASE/issue.json")"'
  [ "$RC" = 0 ] && grep -qF 'the test files its issue names as failing on main, which it leaves as they are, are its proof' "$FXWT.unfixed" \
    && grep -qx 'w.test.sh' "$STUB/mainran" \
    || fail "w.test.sh, which the issue names as failing and the fix makes pass untouched, was not the proof (exit $RC): $(indented "$STUB/mainran" "$FXWT.unfixed" "$T/$CASE/run.out")"
}

# Bug it catches (#3243 D2): the check took a test file the issue names outside `## What fails` and its title as a
# proof. The same change, its issue naming w.test.sh only under `## Cause`: w.test.sh does not run, and the card is
# blocked as before, as its own a.test.sh passes on main (exit 1, UNFIXED).
t_bugproofnofailsnamed() {
  proofsetup; mainnoted
  jq -cn '{number: 7, title: "s.sh is old", body: "body\n\n## Cause\nw.test.sh reads s.sh.\n\n## Done when\ns.sh is new."}' > "$T/$CASE/issue.json" || fail "the issue"
  fx_wt 'echo new > s.sh; echo "# more" >> a.test.sh' s.sh old a.test.sh true w.test.sh '! grep -q old s.sh'
  fx_in 'bugproof c7 "$FXWT" "$(cat "$T/$CASE/issue.json")"; r=$?; printf "%s\n" "$BUGWHY" > "$T/$CASE/why"; exit $r'
  [ "$RC" = 1 ] && [ "$(cat "$T/$CASE/why" 2>/dev/null)" = 'the new tests pass without the fix, so they do not prove it' ] \
    && ! grep -qx 'w.test.sh' "$STUB/mainran" \
    || fail "a change whose a.test.sh passes on main, its issue naming no failing test file, was not blocked as before (exit $RC, reason $(cat "$T/$CASE/why" 2>&1)): $(indented "$STUB/mainran" "$FXWT.unfixed" "$T/$CASE/run.out")"
}

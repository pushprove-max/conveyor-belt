#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the bug-card check (bugproof.sh bugproof(), bugcase.sh; #2905) proves a fix only by a case that fails
# on main's code without the fix, with the bug's own error in that case's own output, and passes with the fix; it locks
# the proved tests only then, blocks the card when its worktree on main cannot be made, and runs again before a review
# when a session changed a proved test. The runner, ../conveyor.test.sh, sources this file after the shared setup
# (lib.sh) and runs its cases; run alone, this file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/bugproof.sh"

BUGCASE_UNPASSED="the new tests that fail without the fix do not pass with it, so they do not prove it"

# The check refused the proof with reason <why> (exit 1), and locked no test.
bugrefused() { # <why>
  [ "$RC" = 1 ] && [ "$BW" = "$1" ] && [ ! -e "$FXWT/.claude/bugfix-lock" ] && [ ! -e "$FXWT.bugproved" ] \
    || fail "the check did not refuse the proof with '$1' and lock nothing (exit $RC, reason '$BW', lock '$(cat "$FXWT/.claude/bugfix-lock" 2>&1)', kept '$(cat "$FXWT.bugproved" 2>&1)'): $(head -n 20 "$FXWT.unfixed" 2>&1)"
}

# Bug it catches: the issue's `Bug error:` text was looked for in the whole run's output, so a test whose failing case
# fails for another reason (a missing module) proved the fix because a line under a passing case printed the error.
t_bugcaseerror() {
  bugerr $'Bug error: index out of range' 'echo "ok setup"; echo "index out of range"; if grep -qx two a.txt; then echo "ok readstwo"; else echo "FAIL [readstwo]: cannot find module"; exit 1; fi'
  [ "$RC" = 1 ] && [ "$BW" = "the new tests fail without the fix, but not with the bug's own error" ] && grep -qF 'does not hold "index out of range"' "$FXWT.unfixed" \
    || fail "an error printed under a passing case proved a case that failed for another reason (exit $RC, reason '$BW'): $(head -n 20 "$FXWT.unfixed" 2>&1)"
}

# Bug it catches: the error text was matched only on the case's own failure line, or the case's output was not found,
# so a case that fails with the bug's error on a line under its failure line was refused. That same case passes with
# the fix, so the check holds and locks the test.
t_bugcaseerrorhere() {
  bugerr $'Bug error: index out of range' 'echo "ok setup"; if grep -qx two a.txt; then echo "ok readstwo"; else echo "FAIL [readstwo]: it threw"; echo "  panic: index out of range"; exit 1; fi'
  [ "$RC" = 0 ] && [ "$(cat "$FXWT/.claude/bugfix-lock" 2>&1)" = $'.claude/bugfix-lock\na.test.sh' ] && grep -qF '`a.test.sh: readstwo`: passes with the fix' "$FXWT.unfixed" \
    || fail "a case that failed with the bug's own error in its own output and passed with the fix did not prove it (exit $RC, reason '$BW'): $(head -n 20 "$FXWT.unfixed" 2>&1)"
}

# Bug it catches: bugmain() never ran the test with the fix, and locked it on its failure without the fix alone, so a
# test that fails the same way with the fix (it checks for `three`, the fix adds `two`) proved the fix and was locked.
t_bugcasewithfix() {
  bugtest 'grep -qx three a.txt'
  bugrefused "$BUGCASE_UNPASSED"
  grep -qF -- '- `a.test.sh`: does not pass with the fix' "$FXWT.unfixed" || fail "the result does not name the file that failed with the fix: $(cat "$FXWT.unfixed")"
}

# Bug it catches: a proof that checked only the file's exit with the fix took a case the fix makes disappear for a
# case that passes: case `a` fails without the fix, and with it the file passes naming only case `b`.
t_bugcaserenamed() {
  bugtest 'if grep -qx two a.txt; then echo "ok b"; else echo "FAIL [a]: wrong word"; exit 1; fi'
  bugrefused "$BUGCASE_UNPASSED"
}

# Bug it catches: the plugin test run's `(fail) <case>` and `(pass) <case>` lines were not read as cases, so its file was
# one whole case: case `a` fails without the fix, and with it the file passes naming only case `b`.
t_bugcaseplugin() {
  bugtest 'if grep -qx two a.txt; then echo "(pass) b"; else echo "(fail) a"; exit 1; fi'
  bugrefused "$BUGCASE_UNPASSED"
  grep -qF -- '- `a.test.sh: a`: does not pass with the fix' "$FXWT.unfixed" || fail "the result does not name the plugin case that failed: $(cat "$FXWT.unfixed")"
}

# Bug it catches: the plugin test run's `(pass) <case>` lines were not read as passes of their cases, so a plugin case
# that failed with the bug's own error and passes with the fix (a time after its name each run) could not prove it.
t_bugcasepluginpass() {
  bugerr $'Bug error: index out of range' 'if grep -qx two a.txt; then echo "(pass) a [0.2ms]"; else echo "(fail) a [0.3ms]"; echo "  index out of range"; exit 1; fi'
  [ "$RC" = 0 ] && [ "$(cat "$FXWT/.claude/bugfix-lock" 2>&1)" = $'.claude/bugfix-lock\na.test.sh' ] && grep -qF '`a.test.sh: a`: passes with the fix' "$FXWT.unfixed" \
    || fail "a plugin case that failed with the bug's own error and passed with the fix did not prove it (exit $RC, reason '$BW'): $(head -n 20 "$FXWT.unfixed" 2>&1)"
}

# Bug it catches: a case's failure line was found by its start, so plugin case `read`, which fails for another reason,
# took the bug's error from case `read again`, which fails first, and proved the fix by passing with it while
# `read again` still fails.
t_bugcaseprefix() {
  bugerr $'Bug error: index out of range' 'echo "(fail) read again [1.1ms]"; if grep -qx two a.txt; then echo "(pass) read [0.2ms]"; else echo "  index out of range"; echo "(fail) read [0.3ms]"; echo "  cannot find module"; fi; exit 1'
  bugrefused "$BUGCASE_UNPASSED"
}

# Bug it catches: any failure line over 200 characters was matched by its start, though only a line testfails() cut is
# kept short, so plugin case `read`, which fails for another reason, took the bug's error from the longer line
# `(fail) read [0.3ms] again ...`, which fails first, and proved the fix by passing with it while that case still fails.
t_bugcaselong() {
  local long; long="(fail) read [0.3ms] again $(printf 'and again %.0s' {1..20})"
  bugerr $'Bug error: index out of range' 'echo "'"$long"'"; echo "  index out of range"; if grep -qx two a.txt; then echo "(pass) read [0.2ms]"; else echo "(fail) read [0.3ms]"; echo "  cannot find module"; fi; exit 1'
  bugrefused "$BUGCASE_UNPASSED"
}

# Bug it catches: a TAP case whose failure line is over 200 characters, which testfails() keeps cut at a word, was not
# found by its cut line, so its own output, which holds the bug's error, was not read and the case was refused. It
# passes with the fix, so the check holds and locks the test.
t_bugcaselongtap() {
  local name; name="reads $(printf 'the second word %.0s' {1..14})"
  bugerr $'Bug error: index out of range' 'if grep -qx two a.txt; then echo "ok 1 - '"$name"'"; else echo "not ok 1 - '"$name"'"; echo "  error: index out of range"; exit 1; fi'
  [ "$RC" = 0 ] && [ "$(cat "$FXWT/.claude/bugfix-lock" 2>&1)" = $'.claude/bugfix-lock\na.test.sh' ] \
    || fail "a case whose long failure line testfails() cut, failing with the bug's own error and passing with the fix, did not prove it (exit $RC, reason '$BW'): $(head -n 20 "$FXWT.unfixed" 2>&1)"
}

# Bug it catches: nested TAP case `<p>`, whose 200-character failure line `not ok 1 - <p>` is the cut of case
# `<p> again`'s longer line, took the bug's error from `<p> again`, which fails first, and proved the fix by passing
# with it while `<p> again` still fails and `<p>` fails for another reason.
t_bugcasecutshared() {
  local p; p="reads $(printf 'w%.0s' {1..183})"
  bugerr $'Bug error: index out of range' 'echo "# Subtest: one"; echo "    not ok 1 - '"$p"' again"; echo "      error: index out of range"; echo "not ok 1 - one"; echo "# Subtest: two"; if grep -qx two a.txt; then echo "    ok 1 - '"$p"'"; echo "ok 2 - two"; else echo "    not ok 1 - '"$p"'"; echo "      error: cannot find module"; echo "not ok 2 - two"; fi; exit 1'
  bugrefused "$BUGCASE_UNPASSED"
}

# Self-heals list, of the case above. Bug it catches: nested TAP cases `<p> tail (again)` and `<p> tail` both have lines
# over 200 characters that testfails() cuts to the same `not ok 1 - <p>`, so neither matched in full and `<p> tail`, which
# fails for another reason, took `<p> tail (again)`'s output with the bug's error, and proved the fix: first as the
# first cut match, then as a line whose `(again)` was read as a reporter's suffix, which is only a time such as `(1.5ms)`.
t_bugcasecuttail() {
  local p; p="reads $(printf 'w%.0s' {1..183})"
  bugerr $'Bug error: index out of range' 'echo "# Subtest: one"; echo "    not ok 1 - '"$p"' tail (again)"; echo "      error: index out of range"; echo "not ok 1 - one"; echo "# Subtest: two"; if grep -qx two a.txt; then echo "    ok 1 - '"$p"' tail"; echo "ok 2 - two"; else echo "    not ok 1 - '"$p"' tail"; echo "      error: cannot find module"; echo "not ok 2 - two"; fi; exit 1'
  bugrefused "$BUGCASE_UNPASSED"
}

# Bug it catches: a named case that the run with the fix skipped (TAP `# SKIP`) counted as passed, as its file exited 0.
t_bugcaseskipped() {
  bugtest 'if grep -qx two a.txt; then echo "ok 1 - a # SKIP"; else echo "not ok 1 - a"; exit 1; fi'
  bugrefused "$BUGCASE_UNPASSED"
}

# Bug it catches: a nested TAP case's failure line is indented, but testfails() keeps it with its indent taken off, so
# its own output, which holds the bug's error, was not found and the case was refused. It passes with the fix, so the
# check holds and locks the test.
t_bugcasenested() {
  bugerr $'Bug error: index out of range' 'echo "# Subtest: outer"; if grep -qx two a.txt; then echo "    ok 1 - inner"; echo "ok 1 - outer"; else echo "    not ok 1 - inner"; echo "      ---"; echo "      error: index out of range"; echo "      ..."; echo "not ok 1 - outer"; exit 1; fi'
  [ "$RC" = 0 ] && [ "$(cat "$FXWT/.claude/bugfix-lock" 2>&1)" = $'.claude/bugfix-lock\na.test.sh' ] && grep -qF '`a.test.sh: inner`: passes with the fix' "$FXWT.unfixed" \
    || fail "a nested case that failed with the bug's own error and passed with the fix did not prove it (exit $RC, reason '$BW'): $(head -n 20 "$FXWT.unfixed" 2>&1)"
}

# Bug it catches: bugnamed() (a change that selects no test of its own, proved by the test file its issue's Done-when
# names) took a named file that passes with the fix for the proof, though the case that failed without the fix is not
# the one that passes with it.
t_bugnamedcase() {
  commentwt 'if grep -q new s.sh; then echo "ok b"; else echo "FAIL [a]: old word"; exit 1; fi' $'body\n\n## Done when\nw.test.sh fails on main and passes with the fix.'
  bugrefused "$BUGCASE_UNPASSED"
}

# Bug it catches: when the worktree of main's code could not be made, the check passed the card (held), so a card went
# to review with no proof. A worktree that fails once is made again (its second try runs the proof); one that fails
# both tries blocks the card (exit 2), its first line saying why, and locks nothing. deps() stands for the step that
# fails: each try calls it once, and the calls are counted.
t_bugcaseprep() {
  setup '[]'
  echo 'bash a.test.sh' > "$STUB/mainrun-cmd"
  fx_wt 'echo two >> a.txt; echo "grep -qx two a.txt" > a.test.sh' a.test.sh true
  fx_in 'deps() { echo try >> "$T/$CASE/tries1"; [ "$(wc -l < "$T/$CASE/tries1")" -gt 1 ]; }
    bugproof c7 "$FXWT" "{\"number\": 7}"; echo "once $?"
    deps() { echo try >> "$T/$CASE/tries2"; return 1; }
    bugproof c7 "$FXWT" "{\"number\": 7}"; echo "always $?"'
  grep -qx 'once 0' "$T/$CASE/run.out" && [ "$(wc -l < "$T/$CASE/tries1")" = 2 ] \
    || fail "a worktree that failed once was not made again for the proof: $(cat "$T/$CASE/run.out") tries $(wc -l < "$T/$CASE/tries1" 2>&1)"
  grep -qx 'always 2' "$T/$CASE/run.out" && [ "$(wc -l < "$T/$CASE/tries2")" = 2 ] \
    && head -n 1 "$FXWT.unfixed" | grep -q "^Its test files could not be run on main's code at [0-9a-f]*: its worktree could not be made in 2 tries" \
    && [ ! -e "$FXWT/.claude/bugfix-lock" ] \
    || fail "a worktree that could not be made in two tries did not block the card (exit 2) with nothing locked: $(cat "$T/$CASE/run.out") tries $(wc -l < "$T/$CASE/tries2" 2>&1): $(head -n 3 "$FXWT.unfixed")"
}

# Bug it catches: a card with no test file of its own, proved by the test file its issue's Done-when names
# (bugnamed()), was sent back to its build (exit 1, no test file) when the worktree of main's code could not be made in
# two tries, as if it had no test, in place of being blocked (exit 2) as a card with test files is.
t_bugnamedprep() {
  setup '[]'
  local ISSUE
  # shellcheck disable=SC2034 # ISSUE is read by the commands fx_in runs
  ISSUE=$(jq -cn '{number: 7, body: "body\n\n## Done when\nw.test.sh fails on main and passes with the fix."}')
  fx_wt "printf '#!/usr/bin/env bash\n# a new word\n' > s.sh" s.sh $'#!/usr/bin/env bash\n# an old word' w.test.sh true
  fx_in 'deps() { echo try >> "$T/$CASE/tries"; return 1; }
    bugproof c7 "$FXWT" "$ISSUE"; echo "always $?"'
  grep -qx 'always 2' "$T/$CASE/run.out" && [ "$(wc -l < "$T/$CASE/tries")" = 2 ] \
    && head -n 1 "$FXWT.unfixed" | grep -q "could not be run on main's code at [0-9a-f]*: its worktree could not be made in 2 tries" \
    && [ ! -e "$FXWT/.claude/bugfix-lock" ] \
    || fail "a Done-when test card whose worktree could not be made in two tries did not block (exit 2) with nothing locked: $(cat "$T/$CASE/run.out") tries $(wc -l < "$T/$CASE/tries" 2>&1): $(head -n 3 "$FXWT.unfixed")"
}

# Bug it catches: after a finding unlocked a proved test (bugunlock()), a fix session could weaken it (here to a grep that passes without the fix)
# and cardreview() went on to the review and the landing on the old proof. cardreview() is called as card() calls it
# after a fix round, the steps before and after the check stubbed: first with the proved test as the proof ran it (no
# run on main, on to the review: pretest() is reached), then with it weakened (the check runs again, the test passes
# on main's code, and the card is blocked before the review).
t_bugcasereprove() {
  bugtest 'grep -qx two a.txt'
  [ "$RC" = 0 ] && [ -s "$FXWT.bugproved" ] || fail "the proof did not hold and keep its test (exit $RC): $(cat "$FXWT.unfixed")"
  local runs; runs=$(grep -c '/cards/mainrun/' "$STUB/mainran")
  fx_in 'c=c7 n=7 wt=$FXWT br="" sprompt="" sf="" sk="" pk="" pt="" mode="" kept="" grown=1 fin="" refix="" pass=2 issue="{\"number\": 7, \"labels\": [{\"name\": \"bug\"}]}"
    redbrief() { :; }; trialflag() { :; }; lintgate() { return 0; }; began() { :; }; reusable() { return 1; }
    pretest() { echo reviewed >> "$T/$CASE/reached"; go=end; return 0; }
    block() { printf "%s\n" "$4" > "$T/$CASE/blocked"; }
    go=""; cardreview; grep -c "/cards/mainrun/" "$STUB/mainran" > "$T/$CASE/runs1"
    bugunlock "$wt" "{\"at\": \"a.test.sh:1\"}"; echo "grep -q . a.txt" > "$wt/a.test.sh"
    go=""; cardreview'
  [ "$(cat "$T/$CASE/reached" 2>&1)" = reviewed ] && [ "$(cat "$T/$CASE/runs1" 2>&1)" = "$runs" ] && [ "$(grep -c '/cards/mainrun/' "$STUB/mainran")" -gt "$runs" ] \
    && [ "$(head -n 1 "$T/$CASE/blocked" 2>&1)" = 'review 2: the new tests pass without the fix, so they do not prove it' ] \
    || fail "the unchanged test was proved again, or the weakened one went on to review (reached: $(cat "$T/$CASE/reached" 2>&1), runs on main $runs, after the first review call $(cat "$T/$CASE/runs1" 2>&1), at the end $(grep -c '/cards/mainrun/' "$STUB/mainran")):$(cat "$T/$CASE/blocked" "$T/$CASE/run.out" 2>&1 | head -n 20)"
}

# Bug it catches: block() kept the card's patch but not its proof's record of the proved test files (.bugproved), and
# resumeplan() did not bring it to the retry's worktree, so a retry's session could weaken a proved test and its
# cardreview() went on to the review with no proof. The proved card c7 is blocked, card c9 resumes its kept patch in a
# new worktree, its session weakens the test, and cardreview() is called as card() calls it.
t_bugcaseresume() {
  bugtest 'grep -qx two a.txt'
  [ "$RC" = 0 ] && [ -s "$FXWT.bugproved" ] || fail "the proof did not hold and keep its test (exit $RC): $(cat "$FXWT.unfixed")"
  fx_in 'block c7 7 "$FXWT" "review 3: a finding" || exit 3
    n=7 c=c9 br="" wt=$CARDS/c9 issue="{\"number\": 7, \"labels\": [{\"name\": \"bug\"}]}" vrule=off heldto="" inh=""
    from="" fromk="" was="" mode="" note="" fin="" finend="{}" pro="[]" rounds=0 err=""
    git -C "$R" worktree add -q --detach "$wt" HEAD || exit 3
    prior() { jq -cn --arg k "$ST/kept/c7" "{card: \"c7\", kept: \$k, reason: \"review 3: a finding\", by: \"\", review: \"\"}"; } # as after `retry 7`, which needs a GitHub issue
    resumeplan || exit 4; echo "mode $mode"
    echo "grep -q . a.txt" > "$wt/a.test.sh"
    sprompt="" sf="" sk="" pk="" pt="" kept="" grown=1 refix="" pass=2
    redbrief() { :; }; trialflag() { :; }; lintgate() { return 0; }; began() { :; }; reusable() { return 1; }
    pretest() { echo reviewed >> "$T/$CASE/reached"; go=end; return 0; }
    block() { printf "%s\n" "$4" > "$T/$CASE/blocked"; }
    go=""; cardreview'
  grep -qx 'mode session' "$T/$CASE/run.out" && [ ! -e "$T/$CASE/reached" ] \
    && [ "$(head -n 1 "$T/$CASE/blocked" 2>&1)" = 'review 2: the new tests pass without the fix, so they do not prove it' ] \
    || fail "the retry's weakened proved test went on to review, or was not blocked by its proof run again (exit $RC, reached: $(cat "$T/$CASE/reached" 2>&1)):$(cat "$T/$CASE/blocked" "$T/$CASE/run.out" 2>&1 | head -n 20)"
}

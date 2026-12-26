#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Observe the project command separately from tests, with a passed patch on the old main.
fitpass() { # <main change> <landing steps> <expected calls> [before: checks alone passed]
  setup "[$(issue 7 2026-01-01)]"
  # shellcheck disable=SC2016 # the command runs in the card worktree
  tune --arg cc 'echo check >> "$STUB/calls" && bash check.sh' '.test.checkCommand = $cc | .test.triggers = ["trigger.txt"]'
  fx_wt 'echo card > a.txt' a.txt old check.sh 'echo checked' b.txt old trigger.txt old
  (cd "$R" && eval "$1" && git commit -qam "main moves") || fail "main did not move"
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'cd "$R" || exit 9
    c=c7 n=7 wt=$FXWT issue=$(issue 7 2026-01-01) sprompt="" br="" parsecheck="" caught="" waitsec=0 behind="[]"
    go=end tmain="" away="" docpass="" mk="" last="" ups="" left="" dec="" yesfrom="" ro="[]" mates=() tskip="" cland="" fileup="" cwaived=""
    cmsg="title 7 (#7)" me=$BASHPID
    redbrief() { :; }; began() { :; }; landextra() { :; }; caphold() { :; }; reading() { :; }; releasewait() { :; }; poststart() { :; }
    lintgate() { :; }; contractgate() { :; }; pushgate() { :; }; checks() { :; }
    ownland() { return 1; }; testskip() { return 1; }; mainredhold() { return 9; }; mutstep() { return 0; }
    parses() { echo parse >> "$STUB/calls"; }; tests() { echo tests >> "$STUB/calls"; }; slowtests() { :; }
    echo "{\"pid\":$me,\"paths\":[\"a.txt\"],\"passed\":true,\"fit\":true}" > "$wt.claim"
    echo "{}" > "$wt.ready" || exit 3
    if [ "'"${4:-}"'" = before ]; then
      ownland() { return 0; }
      cardtest && [ "$(cat "$STUB/calls")" = check ] && [ -s "$wt.checks/pass" ] || exit 3
      settle c7 7 "$wt" "" land "$issue" || exit 4
      testedhere "$wt" && exit 5
    else
      treecheck "$wt" && tested "$wt" || exit 3
    fi
    : > "$STUB/calls"
    '"$2"
  [ "$RC" = 0 ] && [ "$(cat "$STUB/calls" 2>/dev/null)" = "$3" ] ||
    fail "expected calls [$3], got [$(cat "$STUB/calls" 2>&1)] (exit $RC): $(cat "$T/$CASE/run.out")"
}

# A clean fit before the test pass used to run checks twice and lose the original output.
t_fitcheckearly() {
  # shellcheck disable=SC2016 # expanded in fx_in
  fitpass 'echo other > b.txt' 'cardtest && treecheck "$wt" || exit 6
    key=$(git -C "$wt" rev-parse HEAD)-$(treeof "$wt")
    mkdir -p "$wt.testlog" && checkskept "$wt" &&
    grep -qx checked "$wt.testlog/checks/$key.out" && grep -qx 0 "$wt.testlog/checks/$key.rc"' '' before
}

# Each of these changes must prevent a check pass crossing HEAD before tests pass.
# shellcheck disable=SC2016 # expanded in fx_in
t_fitchecktrigger() { fitpass 'echo other > trigger.txt' 'treecheck "$wt"' check before; }
# shellcheck disable=SC2016 # expanded in fx_in
t_fitcheckpack() { fitpass 'echo other > .conveyor/new && git add -f .conveyor/new' 'treecheck "$wt"' check before; }
# shellcheck disable=SC2016 # expanded in fx_in
t_fitcheckwhole() { fitpass 'echo other > b.txt' 'touch "$wt.whole" && treecheck "$wt"' check before; }
# shellcheck disable=SC2016 # expanded in fx_in
t_fitcheckpatch() { fitpass 'echo other > b.txt' 'echo fix >> "$wt/a.txt" && git -C "$wt" add a.txt && treecheck "$wt"' check before; }
# An unstaged edit escapes cardpatch but changes the tree the command checks.
# shellcheck disable=SC2016 # expanded in fx_in
t_fitcheckunstaged() { fitpass 'echo other > b.txt' 'echo fix >> "$wt/a.txt" && treecheck "$wt"' check before; }
# shellcheck disable=SC2016 # expanded in fx_in
t_fitcheckcommand() { fitpass 'echo other > b.txt' 'PACK_V[test.checkCommand]="echo check >> \"$STUB/calls\"" && treecheck "$wt"' check before; }
# shellcheck disable=SC2016 # expanded in fx_in
t_fitcheckforged() { fitpass 'echo other > b.txt' 'echo forged >> "$wt.checks/pass" && treecheck "$wt"' check before; }
# shellcheck disable=SC2016 # expanded in fx_in
t_fitcheckpost() { fitpass 'echo other > b.txt' 'treecheck "$wt" post' check before; }

# A ready card passed this one. Its clean settle must land without returning to Test.
t_fitpassland() {
  # shellcheck disable=SC2016 # expanded in fx_in
  fitpass 'echo other > b.txt' 'cardland; [ "$go" = landed ]' ''
  [ "$(git -C "$R" show main:a.txt)" = card ] && [ "$(st 'select(.step == "fit") | .fitKind')" = clean ] ||
    fail "the passed card did not land through a clean fit"
}

# The last part's empty manifest must not force a fit and a second Test before locked landing.
t_fitpasssplit() {
  # shellcheck disable=SC2016 # expanded in fx_in
  fitpass 'echo other > b.txt' 'issue=$(jq ".body = \"Follow-up of #8: slice 2 of 2. Conveyor card c0 split #8.\"" <<<"$issue")
    mkdir -p "$HIDDEN/8" && echo "{\"files\":[]}" > "$HIDDEN/8/hidden.json" || exit 3
    [ "$(sliceparent "$issue")" = 8 ] || exit 4
    HIDDENREC=""
    hiddenbegin "$c" "$n" "$issue" && [ -z "$HIDDENAT" ] || exit 6
    settle c7 7 "$wt" "" land "$issue" passed && [ ! -e "$wt.patch" ] || exit 5
    cardland; [ "$go" = landed ]' ''
  [ "$(git -C "$R" show main:a.txt)" = card ] || fail "the split part did not land"
}

# Re-entering Test after settle must keep the project check as well as the test pass.
t_fitpasschecks() {
  # shellcheck disable=SC2016 # expanded in fx_in
  fitpass 'echo other > b.txt' 'settle c7 7 "$wt" "" land "$issue" && cardtest && [ -z "$go" ]' ''
}

# A cached pass must not override a change to the check script on a clean fit.
t_fitpassscript() {
  # shellcheck disable=SC2016 # expanded in fx_in
  fitpass 'echo : > check.sh' 'settle c7 7 "$wt" "" land "$issue" && cardtest && [ -z "$go" ]' check
}

# A rename takes the configured script away. Test must check the fix before advancing.
t_fitpassrename() {
  # shellcheck disable=SC2016 # expanded in fx_in
  fitpass 'git mv check.sh moved.sh' 'session() {
      echo fix >> "$STUB/calls"
      git -C "$1" mv moved.sh check.sh || return 1
      echo "{}"
    }
    checkedgate() { :; }; mockupshots() { :; }
    settle c7 7 "$wt" "" land "$issue" && cardtest && [ "$go" = next ]' $'check\nfix\ncheck'
}

# A conflict resolved by a session must still parse and run the command and tests.
t_fitpassconflict() {
  # shellcheck disable=SC2016 # expanded in fx_in
  fitpass 'echo main > a.txt' 'fastfit() { return 2; }
    session() { echo resolved > "$1/a.txt"; echo "{}"; }
    settle c7 7 "$wt" "" land "$issue"; [ $? = 2 ] || exit 4
    cardtest && [ -z "$go" ]' $'parse\ncheck\ntests'
  [ "$(st 'select(.step == "fit") | .fitKind')" = session ] || fail "the conflict did not reach the session"
}

# Capture the scope and both prompts before spending a review or judge call.
# shellcheck disable=SC2016 # expanded in fx_in
POSTGOREVIEW='
  rv=$REVIEW fin="" refix="" fixtree="" more="" active="[]" pretold="" pass=2
  ctree=$(git -C "$wt" write-tree)
  printf "%s\n" "ROLLOUT: restart | old settings persist | a.txt:1" "USER-VISIBLE: no" "VERDICT: GO" > "$wt.review"
  warmon() { :; }; warmoff() { :; }
  reviewed() { printf "%s\n%s\n" "$3" "$2" > "$STUB/reviewer"; echo "{}"; }
  judged() { printf "%s\n%s\n" "$REVIEWWHOLE" "$4" > "$STUB/judge"; echo "{}"; }
  minor() { :; }; judgecommit() { echo "$4"; }
  freshreview
  if [ "${expectwhole:-}" ]; then
    [ -z "$rr" ] && [ "$(head -1 "$STUB/judge")" = yes ] && grep -qF "$REVIEWHEAD" "$STUB/reviewer"
  else
    [ "$rr" = fix ] && [ -z "$(head -1 "$STUB/judge")" ] &&
    grep -q "^Review the fix alone" "$STUB/reviewer" && grep -q "^ROLLOUT: restart" "$STUB/reviewer" &&
    grep -q "^+.*$delta" "$STUB/reviewer" && grep -q "^+.*$delta" "$STUB/judge"
  fi'

fitjudgereview() { # <steps between the merge and review>
  # shellcheck disable=SC2016 # expanded in fx_in
  fitpass 'echo main > a.txt' 'res=GO delta=resolved
    fastfit() { printf "resolved %s\n" {1..12} > "$1/a.txt" && git -C "$1" add a.txt; }
    settle c7 7 "$wt" "" land "$issue"; [ $? = 2 ] || exit 4
    '"$1"'
    '"$POSTGOREVIEW" ''
  [ "$(st 'select(.step == "fit") | .fitKind')" = judge ] || fail "the conflict did not reach the judge"
}

# A high-consequence judge merge used to ask for a whole review despite supplying the conflict diff.
t_fitjudgefixscope() {
  fitjudgereview :
}

# A later lint fix changes the staged tree outside the conflict diff. Both reviewers must read the whole change.
t_fitjudgestalescope() {
  fitjudgereview 'echo repaired >> "$wt/b.txt" && git -C "$wt" add b.txt || exit 5
    expectwhole=1'
}

# Run the landing loop from a GO with a failing staged test. Stop at the call to land or inspect its next review.
postgotestfix() { # <fix commands> <expected calls> [pipeline path]
  ckpt after_build
  [ -z "$3" ] || tune --arg p "$3" '.pipelineFiles = [$p]'
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'cd "$R" || exit 9
    c=c7 n=7 wt=$FXWT issue="{}" sprompt="" br="" parsecheck="" res=GO last="" fixed=0 tmain="" tfix="" tbefore=""
    docpass="" mk="" voids=0 go=end delta=correct msg=title pro="[]" waitsec=0 mainsec=0 from="" fromk="" heldto=""
    printf "%s\n" "USER-VISIBLE: no" "VERDICT: GO" > "$wt.review"
    lintrule() { return 1; }; visgate() { :; }; trailergate() { go=""; }
    printf "%s\n" "t_bad() { grep -qx two b.txt; }" "t_good() { grep -qx one b.txt; }" "t_good && t_bad" > "$wt/a.test.sh"
    git -C "$wt" add a.test.sh || exit 3
    claimflag() { return 1; }; settle() { :; }; locked() { :; }; redbrief() { :; }; began() { :; }
    lintgate() { :; }; contractgate() { :; }; pushgate() { :; }; checks() { :; }; treecheck() { :; }
    fitpassed() { return 1; }; ownland() { return 1; }; testskip() { return 1; }; mainredhold() { return 9; }
    tests() { echo test >> "$STUB/calls"; (cd "$1" && bash a.test.sh); }
    slowtests() { :; }; zerobounce() { :; }; mutstep() { :; }; hiddentest() { :; }
    passrec() { echo "{}"; }; recordtestpass() { :; }; record() { :; }; testrulespass() { :; }
    voidrun() { return 1; }; testfails() { echo "{\"files\":[{\"file\":\"a.test.sh\",\"cases\":[{\"name\":\"bad\"}]}]}"; }
    verdicts() { echo "{\"verdicts\":[]}"; }; failline() { echo "{}"; }
    testroute() { case $1 in checks) echo pass ;; verdicts) : ;; *) echo fix ;; esac; }
    testsigkeep() { :; }; testattempt() { :; }; testfixprompt() { :; }; checked() { :; }; mutsession() { echo "{}"; }
    session() {
      cd "$1" || exit 3
      { echo "t_bad() { grep -qx two a.txt; } # correct file"; tail -n +2 a.test.sh; } > fixed && mv fixed a.test.sh || exit 4
      '"$1"'
      echo "{}"
    }
    cardland() { testedhere "$wt" && echo land >> "$STUB/calls" && go=landed; }
    cardlanding
    if [ "$go" = next ]; then '"$POSTGOREVIEW"' && echo review >> "$STUB/calls"; else [ "$go" = landed ]; fi'
  [ "$RC" = 0 ] && [ "$(paste -sd , "$STUB/calls")" = "$2" ] ||
    fail "expected $2 for $1, got $(cat "$STUB/calls" 2>&1) (exit $RC): $(cat "$T/$CASE/run.out")"
}

# A one-line replacement and 98 added lines must retest before landing, without a review.
t_testfixskipgo() {
  postgotestfix '{ printf "# note %.0s\n" {1..98}; cat a.test.sh; } > fixed && mv fixed a.test.sh' test,test,land ''
}
# A product edit must reach review even when the same fix also repairs the test.
t_testfixproductscope() {
  postgotestfix 'echo correct >> a.txt' test,review ''
}
# A test path that controls the pipeline must never take the shortcut.
t_testfixpipescope() {
  postgotestfix : test,review a.test.sh
}
# Counting only additions would let a 101-line change skip review.
t_testfixlargescope() {
  postgotestfix '{ printf "# note %.0s\n" {1..99}; cat a.test.sh; } > fixed && mv fixed a.test.sh' test,review ''
}
# Replacing a passing case with a no-op must go to review even when the failed case was fixed.
t_testfixsiblingscope() {
  postgotestfix 'sed "2s/grep -qx one b.txt/true/" a.test.sh > fixed && mv fixed a.test.sh' test,review ''
}

# An edit outside all cases used to hide the replacement of a passing check with a no-op.
t_testfixunknownscope() {
  postgotestfix 'sed "2s/grep -qx one b.txt/true/" a.test.sh > fixed && echo "helper() { :; }" >> fixed && mv fixed a.test.sh' test,review ''
}

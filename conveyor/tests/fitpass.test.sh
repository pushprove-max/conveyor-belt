#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Observe the project command separately from tests, with a passed patch on the old main.
fitpass() { # <main change> <landing steps> <expected calls>
  setup "[$(issue 7 2026-01-01)]"
  # shellcheck disable=SC2016 # the command runs in the card worktree
  tune --arg cc 'echo check >> "$STUB/calls" && bash check.sh' '.test.checkCommand = $cc'
  fx_wt 'echo card > a.txt' a.txt old check.sh true b.txt old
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
    treecheck "$wt" && echo "{}" > "$wt.ready" && tested "$wt" || exit 3
    : > "$STUB/calls"
    '"$2"
  [ "$RC" = 0 ] && [ "$(cat "$STUB/calls" 2>/dev/null)" = "$3" ] ||
    fail "expected calls [$3], got [$(cat "$STUB/calls" 2>&1)] (exit $RC): $(cat "$T/$CASE/run.out")"
}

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

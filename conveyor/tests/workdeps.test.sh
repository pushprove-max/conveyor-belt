#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: cardfailed() blocks with depsreason() only when $wt.test points to a missing dependency or missing
# folder (push.sh depsblame()), and leaves ordinary test failures and void runs to normal failure routing.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Runs the real cardfailed() (and real depsblame(), depsmissing(), depdirs(), depsreason()) on $FXWT with <test output>
# written to $FXWT.test, stubbing only downstream routing/recording steps so each probe reports whether cardfailed()
# blocked, treated the run as void, or routed it through verdicts/testroute.
workdeps_run() { # <label> <test output> [void: 0 or 1]
  local label=$1 out=$2 isvoid=${3:-1}
  printf '%s' "$out" > "$FXWT.test"
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  fx_in 'cd "$R" || exit 8
    c=c7 n=7 wt=$FXWT rc=1 own="" sec=1 mainsec=0 br="" sprompt="" issue="{}" voids=0 fixed=0 tfix=0 go=end
    block() { echo "blocked: $4"; }
    voidrun() { [ "'"$isvoid"'" = 0 ] && { echo "killed by signal 15"; return 0; }; return 1; }
    testfails() { echo "{}"; }
    verdicts() { echo "{\"verdicts\":[]}"; }
    record() { :; }; failline() { echo "{}"; }; testrulespass() { :; }
    testroute() { [ "$1" = verdicts ] && return 0; echo fix; }
    giveway() { :; }; began() { :; }; tfixbefore() { :; }; testsigkeep() { :; }; redbrief() { :; }
    bugdecided() { :; }; mockupshots() { :; }; testfixprompt() { :; }; testattempt() { :; }
    session() { echo "session: $3" >&2; echo "{}"; }; mutsession() { echo "{}"; }; checked() { return 0; }; tfixseen() { :; }
    cardfailed || :
    echo "go=$go"'
  printf '%s: %s\n' "$label" "$(tr '\n' '|' < "$T/$CASE/run.out")"
}

# Bug it catches (#3657): an unrelated ignored dependency folder in $MAIN (tools/side/node_modules, and root target)
# omitted from linkFromMain caused cardfailed() to block ordinary test assertion failures and void runs instead of
# routing them normally. Also checks that an assertion under tools/side/ mentioning the plain word target does not
# trigger a false missing-dependency block.
t_workdepsnormalfail() {
  setup '[]'
  mkdir -p "$R/tools/side"
  fx_wt 'echo change >> a.txt' .gitignore $'node_modules/\ntarget/' tools/side/keep ok
  mkdir -p "$R/tools/side/node_modules" "$R/target"
  local r1 r2 r3
  r1=$(workdeps_run assertion $'== tests/math.test.mjs\nAssertionError: expected 1 to equal 2\n')
  r2=$(workdeps_run wordtarget $'== tools/side/check.test.sh\nFAIL [check]: expected target to equal prod\n')
  r3=$(workdeps_run empty '' 0)
  [[ $r1 != *"blocked:"* ]] && [[ $r1 == *"go=next|"* ]] \
    || fail "ordinary assertion failure was blocked instead of routed to fix: $r1"
  [[ $r2 != *"blocked:"* ]] && [[ $r2 == *"go=next|"* ]] \
    || fail "assertion under tools/side/ mentioning plain word target was falsely blocked: $r2"
  [[ $r3 != *"blocked:"* ]] && [[ $r3 == *"go=again|"* ]] \
    || fail "empty test output (void run) was blocked instead of routed to voidrun: $r3"
}

# Bug it catches (#3657): gating depsmissing() in cardfailed() dropped genuine missing-dependency blocks when $wt.test
# reports module/loader/binary/ENOENT errors (including ANSI-colored output) or an explicit missing path reference.
t_workdepsmissingblock() {
  setup '[]'
  fx_wt 'echo change >> a.txt' .gitignore 'node_modules/'
  mkdir -p "$R/node_modules"
  local want="blocked: tests: node_modules is missing in the card's worktree; add it to linkFromMain or set worktree.setup|go=end|"
  local r1 r2 r3 r4 r5
  r1=$(workdeps_run mod $'\033[31mError: Cannot find module '\''left-pad'\''\033[0m\n')
  r2=$(workdeps_run py $'ModuleNotFoundError: No module named '\''pytest'\''\n')
  r3=$(workdeps_run cmd $'bash: line 1: vitest: command not found\n')
  r4=$(workdeps_run enoent $'Error: ENOENT: no such file or directory, spawn vitest\n')
  r5=$(workdeps_run path $'stat /wt/node_modules: missing\n')
  [ "$r1" = "mod: $want" ] || fail "Cannot find module did not block with depsreason: $r1"
  [ "$r2" = "py: $want" ] || fail "ModuleNotFoundError did not block with depsreason: $r2"
  [ "$r3" = "cmd: $want" ] || fail "command not found did not block with depsreason: $r3"
  [ "$r4" = "enoent: $want" ] || fail "ENOENT did not block with depsreason: $r4"
  [ "$r5" = "path: $want" ] || fail "explicit missing path reference did not block with depsreason: $r5"
}

# Bug it catches (#3657): when multiple ignored dependency folders are missing (apps/web/node_modules and
# tools/side/node_modules), cardfailed() blamed all of them even when $wt.test explicitly named one folder or its
# parent directory; with generic evidence and no folder/parent match, it still blames all missing folders.
t_workdepsmatchsubset() {
  setup '[]'
  mkdir -p "$R/apps/web" "$R/tools/side"
  fx_wt 'echo change >> a.txt' .gitignore 'node_modules/' apps/web/keep ok tools/side/keep ok
  mkdir -p "$R/apps/web/node_modules" "$R/tools/side/node_modules"
  local one="blocked: tests: apps/web/node_modules is missing in the card's worktree; add it to linkFromMain or set worktree.setup|go=end|"
  local both="blocked: tests: apps/web/node_modules, tools/side/node_modules are missing in the card's worktree; add them to linkFromMain or set worktree.setup|go=end|"
  local r1 r2 r3
  r1=$(workdeps_run bypath $'Error: could not read apps/web/node_modules/pkg/index.js\n')
  r2=$(workdeps_run byparent $'Error: Cannot find module '\''react'\''\n    at /wt/apps/web/src/App.test.js:3:1\n')
  r3=$(workdeps_run generic $'Error: Cannot find module '\''left-pad'\''\n')
  [ "$r1" = "bypath: $one" ] || fail "explicit path match did not blame only apps/web/node_modules: $r1"
  [ "$r2" = "byparent: $one" ] || fail "parent directory match with generic evidence did not blame only apps/web/node_modules: $r2"
  [ "$r3" = "generic: $both" ] || fail "generic evidence with no path/parent did not blame both missing folders: $r3"
}

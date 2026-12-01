#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the git settings a test run gets (lib/testgit.sh testgit(), testonce() in lib/testrun.sh): a
# GIT_CONFIG_GLOBAL with core.fsync=none, gc.auto=0, commit.gpgsign=false and advice.detachedHead=false over the
# user's own global config, unless CONVEYOR_TEST_GIT_FSYNC=1 is set.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# testonce <worktree> as a card's Test step runs it (the engine as serve.sh loads it, in a subshell), with the user's
# global git config $T/$CASE/user.gitconfig (user.email and core.fsync=all) and CONVEYOR_TEST_GIT_FSYNC set to <fsync>:
# the command writes, to <worktree>.git, the values git reads of core.fsync, gc.auto, commit.gpgsign,
# advice.detachedHead and user.email, a line each (`-` for one not set), then its GIT_CONFIG_GLOBAL, and exits with
# <exit> (0 when not given): the run fails the case unless testonce returns that status.
gitrun() { # <fsync> [<exit>]
  local w=$T/$CASE/wt u=$T/$CASE/user.gitconfig out end=${2:-0} rc=0
  setup '[]'; git -C "$R" worktree add -q --detach "$w" && mkdir -p "$w.testlog" || fail "the worktree"
  git config -f "$u" user.email user@example.com && git config -f "$u" core.fsync all || fail "the user's config"
  # shellcheck disable=SC2034 # LIVE and STUCK are read by watch(), which testonce() runs
  out=$( ( LIVE=0.2 STUCK=1200; export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards SLOT_HOME=$T/$CASE/slot \
      GIT_CONFIG_GLOBAL=$u CONVEYOR_TEST_GIT_FSYNC=$1
    cd "$R" && . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/serve.sh")" && reportask "$w" \
    && testonce "$w" 'for k in core.fsync gc.auto commit.gpgsign advice.detachedHead user.email; do git config --get "$k" || echo -; done > "$PWD.git"
      printf "%s\n" "$GIT_CONFIG_GLOBAL" >> "$PWD.git"; exit '"$end" ) 2>&1 ) || rc=$?
  [ "$rc" = "$end" ] || fail "the run ended with $rc, not $end: $out $(cat "$w.test" 2>/dev/null)"
}

# Bug it catches: a test run used the user's own git config, so each commit a test made flushed to disk (and a test
# that made many repositories waited on it and on automatic gc), and a user who signs commits had each test commit
# ask for a key. The run gets its own config, which still keeps the user's email.
# Bug it catches too: the run's config, <worktree>.gitconfig, outlived the run, so each card that ran tests left it in
# the cards folder.
t_testgitoff() {
  gitrun ''
  [ ! -e "$T/$CASE/wt.gitconfig" ] || fail "testonce $T/$CASE/wt left its test git config $T/$CASE/wt.gitconfig after the run ended"
  [ "$(cat "$T/$CASE/wt.git")" = "none
0
false
false
user@example.com
$T/$CASE/wt.gitconfig" ] || fail "a run with CONVEYOR_TEST_GIT_FSYNC unset, the user's config $T/$CASE/user.gitconfig, did not get the test git config over it: $(cat "$T/$CASE/wt.git")"
}

# Bug it catches: <worktree>.gitconfig was removed only when the test command passed, so each card whose tests failed
# left it in the cards folder.
t_testgitfailoff() {
  gitrun '' 3
  [ "$(tail -n 1 "$T/$CASE/wt.git")" = "$T/$CASE/wt.gitconfig" ] || fail "the failing run (exit 3) did not get the test git config: $(cat "$T/$CASE/wt.git")"
  [ ! -e "$T/$CASE/wt.gitconfig" ] || fail "testonce $T/$CASE/wt, its command ended with exit 3, left its test git config $T/$CASE/wt.gitconfig after the run ended"
}

# Bug it catches: CONVEYOR_TEST_GIT_FSYNC=1 still gave the run the test config, so a user who needs a test's commits
# on disk had no way to keep the user's own settings.
t_testgitkeep() {
  gitrun 1
  [ "$(cat "$T/$CASE/wt.git")" = "all
-
-
-
user@example.com
$T/$CASE/user.gitconfig" ] || fail "a run with CONVEYOR_TEST_GIT_FSYNC=1 did not keep the user's config $T/$CASE/user.gitconfig: $(cat "$T/$CASE/wt.git")"
  [ ! -e "$T/$CASE/wt.gitconfig" ] || fail "a run with CONVEYOR_TEST_GIT_FSYNC=1 wrote the test git config"
}

# Bug it catches: the test config left out the user's own global config, or broke git, when GIT_CONFIG_GLOBAL was not
# set (the user's ~/.gitconfig, with no XDG config file), left out the XDG config or read it after ~/.gitconfig (git
# reads the XDG one first, so ~/.gitconfig wins where both set a key), or named a file relative to the folder the
# engine runs in.
t_testgitpaths() {
  local d=$T/$CASE got
  mkdir -p "$d/home" "$d/xdg" "$d/run" "$d/both/xdg/git" && git config -f "$d/home/.gitconfig" user.email home@example.com \
    && git config -f "$d/run/rel.gitconfig" user.email rel@example.com || fail "the user's configs"
  git config -f "$d/both/.gitconfig" user.email home@example.com && git config -f "$d/both/xdg/git/config" user.email xdg@example.com \
    && git config -f "$d/both/xdg/git/config" user.name xdg || fail "the user's two default configs"
  got=$( ( . "$SRC/lib/testgit.sh"; unset GIT_CONFIG_GLOBAL; export HOME=$d/both XDG_CONFIG_HOME=$d/both/xdg; cd "$d/run" \
    && testgit "$d/both.cfg" && git config --get user.email && git config --get user.name ) 2>&1 )
  [ "$got" = "home@example.com
xdg" ] || fail "testgit with GIT_CONFIG_GLOBAL unset, ~/.gitconfig $d/both/.gitconfig (user.email home@example.com) and XDG config $d/both/xdg/git/config (user.email xdg@example.com, user.name xdg) did not read the XDG one first, then ~/.gitconfig: $got"
  got=$( ( . "$SRC/lib/testgit.sh"; unset GIT_CONFIG_GLOBAL; export HOME=$d/home XDG_CONFIG_HOME=$d/xdg; cd "$d/run" \
    && testgit "$d/home.cfg" && git config --get user.email && git config --get core.fsync ) 2>&1 )
  [ "$got" = "home@example.com
none" ] || fail "testgit with GIT_CONFIG_GLOBAL unset, ~ $d/home and no XDG config, gave: $got"
  got=$( ( . "$SRC/lib/testgit.sh"; export GIT_CONFIG_GLOBAL=rel.gitconfig; cd "$d/run" && testgit "$d/rel.cfg" && cd / \
    && git config --get user.email && git config --get gc.auto ) 2>&1 )
  [ "$got" = "rel@example.com
0" ] || fail "testgit with GIT_CONFIG_GLOBAL=rel.gitconfig in $d/run gave: $got"
}

# SPDX-License-Identifier: Apache-2.0
# The git settings of a test run (docs/configuration.md, Git settings of a test run).
# testgit() writes <file>, a git config that first includes the global config git would read in its place
# (GIT_CONFIG_GLOBAL when set, else $XDG_CONFIG_HOME/git/config and ~/.gitconfig, in git's order, so a test keeps the
# user's name and email) and then sets core.fsync=none, gc.auto=0, commit.gpgsign=false and
# advice.detachedHead=false over it, and exports it as GIT_CONFIG_GLOBAL: a test that makes many repositories and
# commits waits on no disk flush and no automatic gc, and needs no signing key. testonce() (lib/testrun.sh) calls it in
# the run's subshell, with <worktree>.gitconfig as <file>. The engine removes it after storing passes.
# Only the test command gets it, unless CONVEYOR_TEST_GIT_FSYNC=1 is set: then the run keeps the
# user's own git config. A file git cannot include is left out: git reads a missing one as empty, and <file> itself
# would include itself until git stops on its include depth.
testgit() { # <file>
  local p ps=("${XDG_CONFIG_HOME:-$HOME/.config}/git/config" "$HOME/.gitconfig")
  [ -z "${GIT_CONFIG_GLOBAL:-}" ] || ps=("$GIT_CONFIG_GLOBAL")
  rm -f "$1" || return 1
  for p in "${ps[@]}"; do
    [ "$p" = "${p#/}" ] && p=$PWD/$p
    [ "$p" = "$1" ] || git config -f "$1" --add include.path "$p" || return 1
  done
  git config -f "$1" core.fsync none && git config -f "$1" gc.auto 0 && git config -f "$1" commit.gpgsign false \
    && git config -f "$1" advice.detachedHead false && export GIT_CONFIG_GLOBAL="$1"
}

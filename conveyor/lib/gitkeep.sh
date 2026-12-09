# SPDX-License-Identifier: Apache-2.0
# A run alone keeps the files of the checkout's Git directory as it found them (fullgitfiles() names which): fullalone() (lib/fulltest.sh) runs it through
# fullgitrun() here, and on a box hosttests() (lib/suitehost.sh) sends these functions there and runs it so.

# The files of a Git directory that a run alone keeps as it found them (fullgitkeep()), one a line, sorted: all but
# the objects, refs, logs, worktrees and modules folders, which a test run has no record in. Only regular files:
# a symbolic link or an empty folder is neither kept nor removed.
fullgitfiles() { # <git directory>
  (cd "$1" && find . \( -path ./objects -o -path ./refs -o -path ./logs -o -path ./worktrees -o -path ./modules \) -prune -o -type f -print | LC_ALL=C sort)
}
# Bug (#1880 review): a host's runner that records a file's pass in the checkout's Git directory skips that file on its
# next run there, and reset and clean do not touch that folder: a flaky file that timed out in the suite and passed its
# first run alone was skipped on runs two and three, so it failed 3 of 3 and blocked the release. Each run alone keeps
# that folder: `save` copies its files (fullgitfiles()) to <dir> before the run, `back` after it removes each file the
# run added there and puts back each one it changed.
fullgitkeep() { # <checkout> save|back <dir>
  local g
  g=$(git -C "$1" rev-parse --absolute-git-dir) || return 1
  case $2 in
    save) fullgitfiles "$g" > "$3/files" && tar -C "$g" -cf "$3/git.tar" -T "$3/files" ;;
    back) fullgitfiles "$g" | LC_ALL=C comm -13 "$3/files" - | while IFS= read -r f; do rm -f "$g/$f" || exit 1; done && tar -C "$g" -xf "$3/git.tar" ;;
    *) return 1 ;;
  esac
}
# The command, with <checkout>'s Git directory kept as it found it (fullgitkeep()). Its exit is the command's, or 1
# when that folder could not be saved (the command does not run) or put back. It runs in a subshell whose TERM trap
# removes the archive (exit 143): a box's run past testTimeout is ended by a TERM to its process group (HOSTKILL,
# lib/suitehost.sh), which left the archive in the box's temp folder. Its callers read it inside $(...) already.
fullgitrun() ( # <checkout> <command> [arg ...]
  k=$(mktemp -d) || exit 1
  trap 'rm -rf "$k"; exit 143' TERM
  fullgitkeep "$1" save "$k" || { rm -rf "$k"; exit 1; }
  "${@:2}"; rc=$?
  fullgitkeep "$1" back "$k" || rc=1
  rm -rf "$k"; exit "$rc"
)

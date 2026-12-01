# SPDX-License-Identifier: Apache-2.0
# The block reason of a Done-when check that could not run. Sourced by lib/donewhen.sh: dwchecked() sends donewhen()'s
# stderr to a new file beside the worktree (mktemp: made only where no file is, under a name no session knows), never
# to <worktree>.dwerr itself: a session can leave that path as a symlink to a file outside the worktree, and a write
# through it would overwrite that file. It removes the new file and any <worktree>.dwerr once the check ran, and blocks
# with dwkeep() when it did not; block() (lib/push.sh) keeps <worktree>.dwerr with the card's work. donewhen() ends
# that stderr with one line `<step>: exit <code>` at each failure, after what the step printed.
# dwwhy() prints the fixed text, then that last line (the step) and what came before it: its last 300 characters, with
# newlines as "; ". With no such file, or an empty one, it prints the fixed text alone.
dwwhy() { # <file>
  local e s r='the engine could not run the Done-when check'
  e=$(cat -- "$1" 2>/dev/null) || e=''
  [ -n "$e" ] || { printf '%s\n' "$r"; return 0; }
  s=${e##*$'\n'}; e=${e%"$s"}; e=${e%$'\n'}; e=${e//$'\n'/; }
  [ ${#e} -le 300 ] || e=${e: -300}
  printf '%s\n' "$r: $s${e:+: $e}"
}
# Prints dwwhy() of <file> (dwchecked()'s new file; empty when mktemp failed), then renames <file> to <worktree>.dwerr
# for block() to keep. A rename replaces a symlink at that path and never writes through it (mv -T, GNU mv, first on
# PATH on macOS too: p_path(), also replaces a symlink to a folder in place of moving the file into it).
dwkeep() { # <worktree> <file>
  dwwhy "$2"
  [ -z "$2" ] || mv -fT -- "$2" "$1.dwerr" 2>/dev/null || rm -f -- "$2"
}

# SPDX-License-Identifier: Apache-2.0
# The block reason of a Done-when check that could not run. Sourced by lib/donewhen.sh: dwchecked() (and dwagain()) sends donewhen()'s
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
# The fix line of a DOCSFIX or CHECKFIX session of checked() (lib/donewhen.sh), with <reason> on <the session's
# fields>. Such a session leaves its edits unstaged and replaces <worktree>.out with a reply that holds no D<n> line.
# When it changed the worktree's tree (treeof()) from <tree before>, the one the last Done-when check read (checked()
# takes it after dwchecked() and again before the CHECKFIX session, after any DOCSFIX check), donewhen() runs again on that tree, staged, with <reply>, the reply that check read
# (kept then, before any such session replaced it), and the line carries its result as dwchecked() puts it (doneWhen,
# doneWhenItems, doneLines): dwopen() (lib/dwopen.sh) and reviewseen() (<worktree>.donewhen, lib/card.sh) then read
# the tree the card goes on with. With the same tree, no check runs and the line is as before; with <tree before>
# unknown (empty), the check runs. Fails, the card blocked, when the check could not run, or when it fails an item
# (.failed: a marker the session added), as dwchecked() blocks a check that fails after its fix session.
dwagain() { # <card> <issue> <worktree> <issue json> <tree before> <reply> <the session's fields> <reason>
  local k='' e
  if [ -z "$5" ] || [ "$(treeof "$3")" != "$5" ]; then
    e=$(mktemp "$3.dwerr.XXXXXX") && k=$(donewhen "$3" "$4" "$6" 2> "$e") || { block "$1" "$2" "$3" "$(dwkeep "$3" "$e")"; return 1; }; rm -f -- "$e" "$3.dwerr"
  fi
  record "$1" "$2" fix ok "$(dwfields "$1" "$3" fix "$k" '. + {reason: $r} + (if $k == null then {} else {doneWhen: $k, doneWhenItems: $i, doneLines: $d} end)' \
    --arg r "$8" <<<"$7")"
  [ -z "$k" ] || [ "$(jq '.failed | length' <<<"$k")" = 0 ] \
    || { block "$1" "$2" "$3" "the Done-when check failed after a fix session: $(jq -r '.failed | join("; ")' <<<"$k")"; return 1; }
}

# SPDX-License-Identifier: Apache-2.0
# The block reason of a Done-when check that could not run, its check again after a fix (dwagain()), and the evidence a review fix that changed nothing keeps (dwhold(), dwheld()). Sourced by lib/donewhen.sh: dwchecked() (and dwagain()) sends donewhen()'s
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
# The Done-when evidence the last review read (<worktree>.donewhen, checked() before that review), held by a review fix
# (cardfix(), lib/card.sh) before its session: a key line of what the evidence rests on (<tree>, the fix's own tree
# before it, never <worktree>.before, which each nested session writes again; HEAD; the issue's and <worktree>.assumed's
# cksum), then the file. Prints nothing with no such file or an empty one.
dwhold() { # <worktree> <tree> <issue json>
  local h
  [ -s "$1.donewhen" ] && [ -n "$2" ] && h=$(git -C "$1" rev-parse HEAD 2>/dev/null) || return 0
  printf '%s %s %s %s\n%s\n' "$2" "$h" "$(cksum <<<"$3" | tr ' ' :)" "$(cksum 2>/dev/null < "$1.assumed" | tr ' ' :)" "$(<"$1.donewhen")"
}
# After that fix and its checks (checked()), puts <held> (dwhold()) back over <worktree>.donewhen, which donewhen()
# wrote again from the fix's reply: a reworded D<n> line on the same tree changed what reviewseen() shows, so reusable()
# missed and a second review and judge ran on the reviewed change. Only when <tree now>, HEAD, the issue and the
# Assumed: lines are those of the key, donewhen() wrote the file again, it has no `D<n> not met` item the held file did
# not have, and the reply asks the owner nothing (asks()). Else the new evidence stays. Never fails.
dwheld() { # <worktree> <held> <tree now> <issue json>
  local k=${2%%$'\n'*} h n f
  [ -n "$2" ] && [ -s "$1.donewhen" ] && h=$(git -C "$1" rev-parse HEAD 2>/dev/null) || return 0
  [ "$k" = "$3 $h $(cksum <<<"$4" | tr ' ' :) $(cksum 2>/dev/null < "$1.assumed" | tr ' ' :)" ] || return 0
  n=$(comm -23 <(dwnotmet < "$1.donewhen") <(dwnotmet <<<"${2#*$'\n'}"))
  [ -z "$n" ] && ! asks "$1" > /dev/null || return 0
  # A new file (mktemp: made only where no file is), renamed over the path: a session can leave <worktree>.donewhen or a
  # fixed name beside it as a symlink to a file outside the worktree, and a write through it would overwrite that file.
  f=$(mktemp "$1.donewhen.XXXXXX") && printf '%s\n' "${2#*$'\n'}" > "$f" && mv -fT -- "$f" "$1.donewhen" \
    || { [ -z "$f" ] || rm -f -- "$f"; echo "conveyor: the Done-when evidence of $1 could not be kept: the fix's own stays" >&2; }
  return 0
}
# The jq def of a reply's D<n> line, which DONEWHEN (lib/donewhen.sh) reads the reply's items with: {n (a number, so
# D01 is D1), k (met or not met), e (the evidence)}, or nothing for any other line.
DWLINE='def dwline: capture("^\\s*(?:[-*+]\\s+)?`?D(?<n>[0-9]+)`?\\s+(?<k>met|not met)\\s*(?:\\[[^\\]]*\\]\\s*)?:\\s*(?<e>.*?)\\s*$"; "i")
  | .n |= tonumber | .k |= ascii_downcase;'
# The item numbers of the `D<n> not met` lines on stdin (a <worktree>.donewhen: the reply's lines), sorted.
dwnotmet() { jq -Rr "$DWLINE"'dwline | select(.k == "not met") | .n' | sort -u; }

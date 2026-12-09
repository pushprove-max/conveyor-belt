# SPDX-License-Identifier: Apache-2.0
# The block reason of a Done-when check that could not run, its check again after a fix (dwagain()), and the evidence a review fix that changed nothing keeps (dwhold(), dwheld()), the checks after a fix (checkedrest(); checkedgate(), a gate fix's, on the reply dwsave() kept), and each fix round's diff that again() (lib/donewhen.sh) shows once (againdiff()). Sourced by lib/donewhen.sh: dwchecked() (and dwagain()) sends donewhen()'s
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
# The rest of checked() (lib/donewhen.sh) after its Done-when check, which read <reply> on the tree there now: the docs
# lines (docschecked()), then the project's checks (treecheck()), a failure going to one CHECKFIX session (after the card
# prompt and its shots line, mockupshots(), lib/mockup.sh, as cardtest() puts it, lib/cardland.sh) whose change has
# the Done-when check run again with <reply> (dwagain()); a second failure blocks the card. Fails when the card blocked.
# When they pass, <reply> is saved (dwsave()) with the tree there now, the one the last Done-when check passed on:
# saved before a DOCSFIX or CHECKFIX edit, a later gate fix (checkedgate()) found that edit's page changed against the
# old tree (dwcited()) and ran a DWFIX session it did not need.
checkedrest() { # <card> <issue> <worktree> <issue json> <the sessions' prompt> <reply>
  local out t r dwt
  dwt=$(treeof "$3"); docschecked "$1" "$2" "$3" "$5" "$4" "$dwt" "$6" || return 1
  out=$(treecheck "$3"); r=$?
  [ $r != 2 ] || { block "$1" "$2" "$3" "the engine could not run the project's checks: $out"; return 1; }
  [ $r != 0 ] || { dwsave "$3" "$4" "$6"; warmon "$1" "$2" "$3"; return 0; }
  began "$1" "$2" fix; dwt=$(treeof "$3") # the tree the last Done-when check read: the first one's, or a DOCSFIX's dwagain()
  t=$(mockupshots "$3"); t=${t:+$t$'\n\n'}$CHECKFIX$'\n'$out; t=$(WARMRESUME=1 session "$3" "$5"$'\n\n'"$t" fix builder "$t" "$5") || { block "$1" "$2" "$3" "fix: $t"; return 1; }
  dwagain "$1" "$2" "$3" "$4" "$dwt" "$6" "$t" "the project's checks failed (test.checkCommand)" || return 1
  ownerwait "$1" "$2" "$3" fix || return 1
  out=$(treecheck "$3"); r=$?
  [ $r != 2 ] || { block "$1" "$2" "$3" "the engine could not run the project's checks: $out"; return 1; }
  [ $r = 0 ] || { block "$1" "$2" "$3" "the project's checks failed again after their one fix session; nothing landed."$'\n'"$out"; return 1; }; dwsave "$3" "$4" "$6"; warmon "$1" "$2" "$3"
}
# <worktree>.dwreply: the reply the last Done-when check of checked() read once it passed, its first line the cksum of
# <issue json> and the tree that check read (treeof()). A new file (mktemp), renamed over the path, so a symlink a
# session left there is replaced, never written through; when that fails, or the tree cannot be read, the old file
# goes, so no gate fix reads a stale reply. Never fails.
dwsave() { # <worktree> <issue json> <reply>
  local f='' t
  { t=$(treeof "$1") && f=$(mktemp "$1.dwreply.XXXXXX") && printf '%s %s\n%s\n' "$(cksum <<<"$2" | tr ' ' :)" "$t" "$3" > "$f" && mv -fT -- "$f" "$1.dwreply"; } \
    || { [ -z "$f" ] || rm -f -- "$f"; rm -f -- "$1.dwreply"; }
  return 0
}
# Prints the tree and, from its second line, the reply dwsave() kept for <issue json>. Fails when there is none: no
# file, a symlink, a file saved for another issue text (the issue was edited since), a first line of any other shape,
# or an empty reply.
dwsaved() { # <worktree> <issue json>
  local s h
  [ -f "$1.dwreply" ] && [ ! -L "$1.dwreply" ] && s=$(<"$1.dwreply") && [[ $s == *$'\n'* ]] || return 1
  h=${s%%$'\n'*}; s=${s#*$'\n'}
  [[ $h =~ ^[0-9]+:[0-9]+\ ([0-9a-f]{40}|[0-9a-f]{64})$ ]] && [ "${h% *}" = "$(cksum <<<"$2" | tr ' ' :)" ] && [ -n "$s" ] || return 1
  printf '%s\n%s\n' "${h##* }" "$s"
}
# Whether the fix changed a file that <reply>'s D<n> lines (DWLINE) cite: a file that differs between <tree before>
# and the worktree's tree now (treeof(), so its unstaged and removed files too) whose path, or whose name as a whole
# word, is in one of those lines. Succeeds too when the trees cannot be compared.
dwcited() { # <worktree> <tree before> <reply>
  local e now ch p
  e=$(jq -Rr "$DWLINE"'dwline | .e' <<<"$3") || return 0
  now=$(treeof "$1") && ch=$(git -C "$1" diff --name-only --no-renames "$2" "$now" --) || return 0
  while IFS= read -r p; do
    [ -z "$p" ] || ! grep -qwF -- "${p##*/}" <<<"$e" || return 0
  done <<<"$ch"
  return 1
}
# checked() after a narrow gate fix (lint, contract, zero tests, a split for its size, the commit trailers, a parse or
# the project's checks at the test step, a merge fix that edited more than the conflicts): its prompt asks for the fix
# alone, so its reply has no D<n> line, and dwchecked() would fail every item and start a DWFIX session only to say the
# old evidence again. In its place the saved reply (dwsaved()) is checked again on the tree the fix left (dwagain(): a
# failed item blocks the card), its line carrying the result, then ownerwait() and checkedrest(). With no saved reply,
# or when the fix changed or removed a file that reply cites (dwcited()), so the evidence may no longer hold, it is
# checked() itself: the fix's own reply is checked, and its DWFIX session says the evidence on the tree now. Fails when
# the card blocked.
checkedgate() { # <card> <issue> <worktree> <issue json> <the sessions' prompt> <step> <the session's fields> (checked()'s)
  local r t
  r=$(dwsaved "$3" "$4") && t=${r%%$'\n'*} && r=${r#*$'\n'} && ! dwcited "$3" "$t" "$r" || { checked "$@"; return; }
  dwagain "$1" "$2" "$3" "$4" '' "$r" "$7" "$(jq -r '.reason // ""' <<<"$7")" || return 1
  ownerwait "$1" "$2" "$3" "$6" || return 1
  checkedrest "$1" "$2" "$3" "$4" "$5" "$r"
}
# The jq def of a reply's D<n> line, which DONEWHEN (lib/donewhen.sh) reads the reply's items with: {n (a number, so
# D01 is D1), k (met or not met), e (the evidence)}, or nothing for any other line.
DWLINE='def dwline: capture("^\\s*(?:[-*+]\\s+)?`?D(?<n>[0-9]+)`?\\s+(?<k>met|not met)\\s*(?:\\[[^\\]]*\\]\\s*)?:\\s*(?<e>.*?)\\s*$"; "i")
  | .n |= tonumber | .k |= ascii_downcase;'
# The item numbers of the `D<n> not met` lines on stdin (a <worktree>.donewhen: the reply's lines), sorted.
dwnotmet() { jq -Rr "$DWLINE"'dwline | select(.k == "not met") | .n' | sort -u; }
# The diff of a fix round under a finding of again() (lib/donewhen.sh): its first 20000 bytes, in a diff fence, and
# a line saying so when the file holds more. When <shown> (the diff files again() showed before, a line each, between
# newlines) names <diff file>, one line points to that diff shown above instead, so a round's diff shows once (#2937).
againdiff() { # <diff file> <shown>
  if [[ $2 == *$'\n'"$1"$'\n'* ]]; then
    printf 'The diff of the fix round after that review (the file %s) is shown above, under an earlier finding.\n' "$1"; return 0
  fi
  printf 'The diff of the fix round after that review (the file %s):\n```diff\n%s\n```\n' "$1" "$(head -c 20000 "$1" 2>/dev/null)"
  [ "$(wc -c < "$1" 2>/dev/null || echo 0)" -le 20000 ] || echo "That diff is cut short here: read all of it in its file."
}

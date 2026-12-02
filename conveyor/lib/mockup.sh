# SPDX-License-Identifier: Apache-2.0
# The approved mockup of a card's issue (issue 2036): the file `conveyor.sh mockup` stored (MOCKUPS/<issue>.html,
# commands/mockup.sh), copied to <worktree>.mockup.html, beside the worktree so no `git add` takes it (tidy(),
# lib/push.sh, removes it with the card's other files; block() keeps it, below), and the brief line that names it (cardopen(), lib/card.sh). Copied
# once, as the card starts (a retried card starts again, so it gets a fresh copy): a mockup stored again while the card
# runs reaches only the next card. A slice of a split (its body opens "Follow-up of #N: slice ", lib/slices.sh,
# lib/grow.sh), filed as an issue or as a card with no issue, with no mockup of its own gets that of its parent issue N;
# any other card of issue 0 gets none. A copy left from an earlier start is removed first. Sourced by lib/card.sh.
# A card that blocks keeps its copy with its patch (block(), lib/push.sh), so a retry that would land that patch on its
# kept review, with no review, has it reviewed again when its own copy is not the one that review read (mockupsame(),
# resumeplan() in lib/card.sh).
# Prints the line, or nothing; fails, saying why, when the copy cannot be made.
cardmockup() { # <worktree> <issue number> <issue json>
  local n=$2
  rm -f "$1.mockup.html"
  [ "$n" != 0 ] && [ -f "$MOCKUPS/$n.html" ] \
    || n=$(jq -r '.body // "" | split("\n")[0]' <<<"$3" 2>/dev/null | sed -nE 's/^Follow-up of #([1-9][0-9]{0,8}): slice [0-9]+ of [0-9]+\. Conveyor card .*/\1/p')
  [ -n "$n" ] && [ -f "$MOCKUPS/$n.html" ] || return 0
  cp "$MOCKUPS/$n.html" "$1.mockup.html" 2>/dev/null || { rm -f "$1.mockup.html"; echo "the engine could not copy the approved mockup $MOCKUPS/$n.html to $1.mockup.html"; return 1; }
  printf 'Mockup (the approved spec): %s.mockup.html. Compare the page you change with it.\n' "$1"
}
# Whether two mockup copies (each a file that may not be there) are the same: both none, or the same bytes.
mockupsame() { # <copy> <copy>
  if [ -e "$1" ]; then [ -f "$2" ] && cmp -s "$1" "$2"; else [ ! -e "$2" ]; fi
}

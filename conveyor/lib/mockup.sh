# SPDX-License-Identifier: Apache-2.0
# The approved mockup of a card's issue (issue 2036): the file `conveyor.sh mockup` stored (MOCKUPS/<issue>.html,
# commands/mockup.sh), copied to <worktree>.mockup.html, beside the worktree so no `git add` takes it (tidy(),
# lib/push.sh, removes it with the card's other files; block() keeps it, below), and the brief line that names it (cardopen(), lib/card.sh). Copied
# once, as the card starts (a retried card starts again, so it gets a fresh copy): a mockup stored again while the card
# runs reaches only the next card. A slice of a split (its body opens "Follow-up of #N: slice ", lib/slices.sh,
# lib/grow.sh), filed as an issue or as a card with no issue, with no mockup of its own gets that of its parent issue N;
# a review follow-up (its body opens "Follow-up to #N (Conveyor card ", fuparent() in lib/paths.sh), filed either way,
# gets that of issue N. Up that chain (a follow-up of a follow-up, of a slice), the first issue with a stored mockup
# gives it, at most FUDEPTHMAX (lib/paths.sh) steps back; each step past the first reads that issue (ghissue(),
# lib/ghlimit.sh), and none is read when no mockup is stored. An issue up the chain that cannot be read gives no mockup
# (said on stderr), as before the chain was read; one GitHub's limit refused fails with 3, so cardopen() (lib/card.sh)
# gives the card back. Any other card of issue 0 gets none. A copy left from an earlier start is removed first.
# Sourced by lib/card.sh.
# A card that blocks keeps its copy with its patch (block(), lib/push.sh), so a retry that would land that patch on its
# kept review, with no review, has it reviewed again when its own copy is not the one that review read (mockupsame(),
# resumeplan() in lib/card.sh).
# Prints the line, or nothing; fails, saying why, when the copy cannot be made (1) or GitHub's limit refused a read (3).
cardmockup() { # <worktree> <issue number> <issue json>
  local n=$2 j=$3 i=0 rc
  rm -f "$1.mockup.html"
  [ "$n" != 0 ] && [ -f "$MOCKUPS/$n.html" ] || n=''
  [ -n "$n" ] || compgen -G "$MOCKUPS/*.html" > /dev/null || return 0
  while [ -z "$n" ]; do
    n=$(sliceparent "$j"); [ -n "$n" ] || n=$(fuparent "$j") # lib/paths.sh
    [ -n "$n" ] || return 0
    [ ! -f "$MOCKUPS/$n.html" ] || break
    i=$((i + 1)); [ "$i" -lt "$FUDEPTHMAX" ] || return 0
    j=$(ghissue "$n"); rc=$?
    [ "$rc" != 3 ] || { echo "conveyor: GitHub's limit refused the read of issue #$n, which this card follows up, to find its approved mockup" >&2; return 3; }
    [ "$rc" = 0 ] && [ -n "$j" ] || { echo "conveyor: issue #$n, which this card follows up, could not be read, so the card has no mockup from it" >&2; return 0; }
    n=''
  done
  cp "$MOCKUPS/$n.html" "$1.mockup.html" 2>/dev/null || { rm -f "$1.mockup.html"; echo "the engine could not copy the approved mockup $MOCKUPS/$n.html to $1.mockup.html"; return 1; }
  printf 'Mockup (the approved spec): %s.mockup.html. Compare the page you change with it.\n' "$1"
}
# Whether two mockup copies (each a file that may not be there) are the same: both none, or the same bytes.
mockupsame() { # <copy> <copy>
  if [ -e "$1" ]; then [ -f "$2" ] && cmp -s "$1" "$2"; else [ ! -e "$2" ]; fi
}

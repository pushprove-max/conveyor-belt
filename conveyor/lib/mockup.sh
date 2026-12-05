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
# A mockup with a <pre> element (a terminal view drawn as fixed-width text, issue 2916) also gets its frames as text
# (mockupframes(), below) in <worktree>.mockup.frames.txt beside the copy, removed with it as the card ends; block()
# does not keep it, as a retry makes it again from its copy. Its brief lines follow the mockup line. Frames text over
# MOCKUPFRAMESMAX characters is not written, and those lines are left out.
# Prints the lines, or nothing; fails, saying why, when the copy or its frames file cannot be made (1) or GitHub's limit
# refused a read (3).
cardmockup() { # <worktree> <issue number> <issue json>
  local n=$2 j=$3 i=0 rc f
  rm -f "$1.mockup.html" "$1.mockup.frames.txt"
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
  f=$(mockupframes "$1.mockup.html" 2>&1) && { [ -z "$f" ] || printf '%s\n' "$f" > "$1.mockup.frames.txt"; } \
    || { rm -f "$1.mockup.html" "$1.mockup.frames.txt"; echo "the engine could not write the frames of the approved mockup $MOCKUPS/$n.html to $1.mockup.frames.txt: ${f:0:300}"; return 1; }
  printf 'Mockup (the approved spec): %s.mockup.html. Compare the page you change with it.\n' "$1"
  [ -z "$f" ] || printf '%s\n' "Its terminal frames as text: $1.mockup.frames.txt. A terminal view you change matches its frame line for line: the parts of each line in the frame's order, its labels and its marks. Name each line that differs and why." \
    'The review reports a line of a changed terminal view that differs from its frame, with no reason in the issue, as a P2 finding.'
}
MOCKUPFRAMESMAX=200000
# The text of each <pre> element of an HTML file (tags removed, entities decoded, the newline after <pre> and the
# newlines at its end left out), each led by `## <the text of the nearest heading before it>` and `width <the
# longest line's characters>`, a blank line between two; nothing for a file with no <pre>, or when the text is over
# MOCKUPFRAMESMAX characters. jq, not node: the engine does not run node.
mockupframes() { # <html file>
  # shellcheck disable=SC2016 # a jq program
  jq -Rrsj --argjson max "$MOCKUPFRAMESMAX" '
    def hex: ascii_downcase | explode | reduce .[] as $c (0; . * 16 + (if $c >= 97 then $c - 87 else $c - 48 end));
    def chr: if . > 0 and . < 1114112 and (. < 55296 or . > 57343) then [.] | implode else [65533] | implode end;
    def txt: gsub("<[^>]*>"; "") | gsub("&(?<e>#[0-9]+|#[xX][0-9a-fA-F]+|[a-zA-Z]+);"; .e as $e
      | if $e | test("^#[xX]") then $e[2:] | hex | chr elif $e[0:1] == "#" then $e[1:] | tonumber | chr
        else {lt: "<", gt: ">", amp: "&", quot: "\"", apos: ([39] | implode), nbsp: ([160] | implode)}[$e] // "&\($e);" end);
    reduce (match("<(h[1-6]|pre)(?:\\s[^>]*)?>([\\s\\S]*?)</\\1\\s*>"; "gi") | [.captures[0].string, .captures[1].string // ""]) as [$t, $in]
      ({h: "", f: []}; if ($t | ascii_downcase) == "pre" then
         ($in | gsub("\r"; "") | txt | sub("^\n"; "") | sub("\n+$"; "")) as $x
         | .f += ["## \(.h)\nwidth \($x | split("\n") | map(length) | max // 0)\n\($x)\n"]
       else .h = ($in | txt | gsub("\\s+"; " ") | sub("^ "; "") | sub(" $"; "")) end)
    | .f | join("\n") | if length > $max then "" else . end' "$1"
}
# The line that asks a build or fix session for pictures of the mockup and of its page (`conveyor.sh shots`,
# commands/shots.sh), printed by mockupshots() when the card has its mockup copy (cardmockup() above), and nothing for a
# card with no mockup. The line itself tells a change with no page (a terminal view, an engine change) to skip it: the
# engine has no fact that tells a page change from another (the owner's ruling of 2026-12-05). cardbuild() and
# cardfix() (lib/card.sh) put it in their own part of the prompt, after the card prompt that holds the mockup line,
# never in sprompt: the review reads no picture.
MOCKUPSHOTS='If your change touches an HTML page, run conveyor.sh shots <mockup> <page> once it is done, read the pictures, and name each difference in spacing, colour and wrapping in your reply under "Look:". Fix each one that the issue does not explain. For a change with no page (a terminal view, an engine change), skip it.'
mockupshots() { # <worktree>
  [ -f "$1.mockup.html" ] || return 0
  printf '%s\n' "$MOCKUPSHOTS"
}
# Whether two mockup copies (each a file that may not be there) are the same: both none, or the same bytes.
mockupsame() { # <copy> <copy>
  if [ -e "$1" ]; then [ -f "$2" ] && cmp -s "$1" "$2"; else [ ! -e "$2" ]; fi
}

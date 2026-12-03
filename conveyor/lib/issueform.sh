# SPDX-License-Identifier: Apache-2.0
# The form of an issue's Done-when items. Sourced by lib/slices.sh (SPLITSIZE) and lib/donewhen.sh (DONEWHEN).
# DWINLINE is the jq def dwinline, which both readers use when an issue's Done-when section gives no item: the old
# inline form. Its input is the issue's body; it gives the items as a list of strings ([] with no such line). The
# first line that starts with "Done when:" (any case) and has text after the colon is read: its text runs from the
# colon to the next empty line or heading. It is cut at each "; ", a leading "and " is dropped from each piece, and
# each piece that has text is one item.
# unfenced <inline> <quote> <text> [<mark>]: the text without its fenced code blocks, as the one fence reader,
# pylib/fences.py, reads it (its text says which shapes it reads, and what <inline>, <quote> and <mark> do): each line it
# keeps, with a \n after it, and 0. A text with a shape the reader does not read (a carriage return not in a CRLF line
# end, or a line that can open an HTML block) is refused: it prints the refusal, `line <n>: <what is there>`, and
# returns 2. With <mark> 1 (the benefit hold, BENEFIT in lib/benefit.sh) each line is kept: a line in a block gets \001
# before it and its opening fence \002, and a refusal is printed in the hold's line (HELD in pylib/fences.py). The text
# goes to the reader on stdin, never in its arguments, which any local account can read. issueform() below reads the
# body through it, as do conveyor.sh parts and the benefit hold; the Foreman's filing checks (pylib/foreman/) run the
# same reader in-process.
FENCES_PY=$(cd "${BASH_SOURCE[0]%/*}/../pylib" && pwd -P)/fences.py || return 1
# Each CRLF line end is read as LF first, the last line's too (a command substitution that read a body file took its LF
# and left its CR), as GitHub reads it; a CR anywhere else is refused.
unfenced() { local t=${3//$'\r\n'/$'\n'}; python3 -I -S "$FENCES_PY" "$1" "$2" "${4:-0}" <<<"${t%$'\r'}"; }
# UNFENCED_WHY: the refusal of a body the fence reader does not read; %s is unfenced's refusal, which names the line.
# Its Python twin, for the filing checks, is pylib/foreman/common.py UNFENCED_WHY.
UNFENCED_WHY='Not run: the fence reader cannot read this body (%s), so its sections could not be checked. Change that line and file it again.'
# shellcheck disable=SC2034 # DWINLINE is read by SPLITSIZE (lib/slices.sh) and DONEWHEN (lib/donewhen.sh)
DWINLINE='def dwinline: [splits("\r?\n")] as $l
    | ([range($l | length) | select($l[.] | test("^\\s*Done when:\\s*\\S"; "i"))] | first) as $i
    | if $i == null then [] else
        [($l[$i] | sub("^\\s*Done when:\\s*"; ""; "i")),
         ($l[($i + 1):] | (map(test("^\\s*$|^\\s*#{1,6}\\s")) | index(true)) as $e | if $e == null then . else .[:$e] end | .[])]
        | join(" ") | [splits("; ")] | map(sub("^\\s+"; "") | sub("^and\\s+"; "") | sub("\\s+$"; "")) | map(select(length > 0)) end;'
# DWSECT is the jq defs dwhead, true of a "#" or "##" Done-when heading line; dwheads($t), the line numbers (from 1) of
# each such line of the text $t; sect($t; $atend), the lines of the first (else the last) Done-when section of $t up to
# the next "#" or "##" line (null with none); and dwbullets($t), the texts of that first section's
# bullets at its least indent (a bullet indented more is part of an item), [] with none. DONEWHEN (lib/donewhen.sh)
# reads an issue's items and a reply's D<n> lines by them, and issueform() below reads by them what DONEWHEN would.
# The Foreman's filing checks read by their Python twins, with issueform's texts below (pylib/foreman/filing_donewhen.py).
# shellcheck disable=SC2034 # DWSECT is read by DWITEMS (lib/donewhen.sh)
DWSECT='def dwhead: test("^#{1,2}\\s+Done when\\s*$"; "i");
  def dwheads($t): [$t | splits("\r?\n")] as $l | [range($l | length) | select($l[.] | dwhead) | . + 1];
  def sect($t; $atend): [$t | splits("\r?\n")] as $l
    | [range($l | length) | select($l[.] | dwhead)] | (if $atend then last else first end) as $i
    | if $i == null then null else $l[($i + 1):] | (map(test("^#{1,2}\\s")) | index(true)) as $e | if $e == null then . else .[:$e] end end;
  def dwbullets($t): sect($t; false) // [] | map(capture("^(?<i>\\s*)[-*+]\\s+(?<t>\\S.*?)\\s*$")) | (map(.i | length) | min // 0) as $min
    | map(select((.i | length) == $min) | .t);'
# The text issueform() prints when an issue's body has no Done-when section with an item (gh_write(), lib/issues.sh).
ISSUEFORM_WHY='Not run: each issue you file needs one "## Done when" section: the line "## Done when" at the start of a line, then one bullet "- <a result a test can show>" for each item, with no heading or bullet in a fenced code block among them. Add the section and file it again.'
# The text issueform() prints when the body has more than one Done-when heading; <lines> becomes their line numbers.
ISSUEFORM_TWICE='Not run: this issue has more than one "Done when" heading, at lines <lines> of its body (a heading in a fenced code block counts too when it is before the section or before one of its bullets). Keep one "## Done when" section with all its bullets, take out each other "Done when" heading and file it again.'
# issueform <body>: 0 when the body has a line "## Done when" (any case, at the start of the line; an indented, bold
# or "###" one does not pass) followed, before the next heading, by a line "- <text>". Text in a fenced code block is
# not read, a list item's block too, as the Foreman's filing hook takes them out (unfenced() above, pylib/fences.py),
# so a quoted example of a section does not pass. A body with a second unfenced "# Done when" or "## Done when" line,
# or with a fenced one before the first unfenced one or before one of its bullets, does not pass: the Done-when check
# of a card's reply reads only the first such line, fenced or not, up to the next "#" or "##" line, fenced too
# (DONEWHEN, lib/donewhen.sh), and keeps only its bullets at the least indent. A fenced one after the last bullet of
# the section hides no bullet and passes, and so does a fenced bullet indented more than the section's own. A body
# with one Done-when heading whose section has a fenced "#" or "##" line before a bullet, or a fenced bullet at the
# indent of the section's own bullets, does not pass: DONEWHEN ends the section at that line, or reads that bullet as an item. A CRLF
# body is read as LF. It prints ISSUEFORM_TWICE with the line numbers of each Done-when heading, fenced too, and
# returns 1. A body the fence reader refuses prints UNFENCED_WHY (above), which names the line, and returns 1.
# Otherwise prints ISSUEFORM_WHY and returns 1.
issueform() {
  local b twice dw=$DWSECT'dwheads(.)' sect u
  b=${1//$'\r\n'/$'\n'}; b=${b%$'\r'} # unfenced() refuses a CR
  # The Done-when headings, by DONEWHEN's own rule (DWSECT's dwhead): its whitespace is jq's. Bug: an awk copy read a
  # no-break space as no space, so a second "## Done when<no-break space>" heading passed, and DONEWHEN read the first
  # section alone.
  twice=$(jq -Rsr "$dw"' | select(length > 1) | map(tostring) | join(", ")' <<<"$b") || { printf '%s\n' "$ISSUEFORM_WHY"; return 1; }
  # The bullets DONEWHEN reads, read by its own rule (DWSECT): its whitespace is jq's, a no-break space among it, which
  # an awk copy of the rule did not read as a space. Bug: a fenced "-<no-break space>text" passed here and was an item there.
  sect=$DWSECT'dwbullets(.)'
  # The body with its fenced text out, read once, its own last line breaks kept (the x). A body the fence reader
  # refuses does not pass: it prints UNFENCED_WHY, which names the line.
  # shellcheck disable=SC2059 # UNFENCED_WHY is the format, with one %s
  u=$(unfenced 0 "" "$b" && printf x) || { printf "$UNFENCED_WHY"'\n' "$u"; return 1; }
  u=${u%x}
  # DONEWHEN must read the same bullets with the fenced text taken out as with it in: a fenced heading that it reads in
  # place of the section, or a fenced "#" or "##" line (a "## Example", a shell comment) that ends the section before
  # a bullet, changes them. With a second heading that is the cause, and a second heading that is not fenced is
  # refused too; with one heading the section has no bullet DONEWHEN reads as it is.
  if [ -n "$twice" ] && [ "$(printf '%s' "$u" | jq -Rs "$dw"' | length')" -gt 1 ]; then
    printf '%s\n' "${ISSUEFORM_TWICE//<lines>/$twice}"; return 1
  fi
  if [ "$(jq -Rsc "$sect" <<<"$b")" != "$(printf '%s' "$u" | jq -Rsc "$sect")" ]; then
    if [ -n "$twice" ]; then printf '%s\n' "${ISSUEFORM_TWICE//<lines>/$twice}"; else printf '%s\n' "$ISSUEFORM_WHY"; fi
    return 1
  fi
  # The awk reads its input to the end: an exit at the first bullet closed the pipe, and with pipefail (the filing hook,
  # gh_write) the writer's SIGPIPE on a long body made a good body fail at random.
  printf '%s' "$u" | awk '
    ok { next }
    { l = $0; sub(/\r$/, "", l) }
    tolower(l) ~ /^##[ \t]+done when[ \t]*$/ { s = 1; next }
    l ~ /^[ \t]*#+([ \t]|$)/ { s = 0; next }
    s && l ~ /^[ \t]*-[ \t]+[^ \t]/ { ok = 1 }
    END { exit !ok }' && return 0
  printf '%s\n' "$ISSUEFORM_WHY"; return 1
}

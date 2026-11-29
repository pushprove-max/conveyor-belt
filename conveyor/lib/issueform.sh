# SPDX-License-Identifier: Apache-2.0
# The form of an issue's Done-when items. Sourced by lib/slices.sh (SPLITSIZE) and lib/donewhen.sh (DONEWHEN).
# DWINLINE is the jq def dwinline, which both readers use when an issue's Done-when section gives no item: the old
# inline form. Its input is the issue's body; it gives the items as a list of strings ([] with no such line). The
# first line that starts with "Done when:" (any case) and has text after the colon is read: its text runs from the
# colon to the next empty line or heading. It is cut at each "; ", a leading "and " is dropped from each piece, and
# each piece that has text is one item.
. "${BASH_SOURCE[0]%/*}/../foreman/filing-cause.sh" || return 1 # unfenced(), which issueform() reads the body through
# shellcheck disable=SC2034 # DWINLINE is read by SPLITSIZE (lib/slices.sh) and DONEWHEN (lib/donewhen.sh)
DWINLINE='def dwinline: [splits("\r?\n")] as $l
    | ([range($l | length) | select($l[.] | test("^\\s*Done when:\\s*\\S"; "i"))] | first) as $i
    | if $i == null then [] else
        [($l[$i] | sub("^\\s*Done when:\\s*"; ""; "i")),
         ($l[($i + 1):] | (map(test("^\\s*$|^\\s*#{1,6}\\s")) | index(true)) as $e | if $e == null then . else .[:$e] end | .[])]
        | join(" ") | [splits("; ")] | map(sub("^\\s+"; "") | sub("^and\\s+"; "") | sub("\\s+$"; "")) | map(select(length > 0)) end;'
# The text issueform() prints when an issue's body has no Done-when section with an item (gh_write(), lib/issues.sh).
ISSUEFORM_WHY='Not run: each issue you file needs one "## Done when" section: the line "## Done when" at the start of a line, then one bullet "- <a result a test can show>" for each item. Add the section and file it again.'
# The text issueform() prints when the body has more than one Done-when heading; <lines> becomes their line numbers.
ISSUEFORM_TWICE='Not run: this issue has more than one "Done when" heading, at lines <lines> of its body (a heading in a fenced code block counts too). Keep one "## Done when" section with all its bullets, take out each other "Done when" heading and file it again.'
# issueform <body>: 0 when the body has a line "## Done when" (any case, at the start of the line; an indented, bold
# or "###" one does not pass) followed, before the next heading, by a line "- <text>". Text in a fenced code block is
# not read, a list item's block too, as the Foreman's filing hook takes them out (unfenced(), foreman/filing-cause.sh),
# so a quoted example of a section does not pass. A body with a second "# Done when" or "## Done when" line, fenced or
# not, does not pass: the Done-when check of a card's reply reads only the first (DONEWHEN, lib/donewhen.sh); it prints
# ISSUEFORM_TWICE with the line numbers of those headings and returns 1. Otherwise prints ISSUEFORM_WHY and returns 1.
issueform() {
  local twice
  twice=$(awk '{ sub(/\r$/, "") } tolower($0) ~ /^##?[ \t]+done when[ \t]*$/ { l = l (n++ ? ", " : "") NR } END { if (n > 1) print l }' <<<"$1")
  if [ -n "$twice" ]; then printf '%s\n' "${ISSUEFORM_TWICE//<lines>/$twice}"; return 1; fi
  unfenced 0 "" "$1" | awk '
    { l = $0; sub(/\r$/, "", l) }
    tolower(l) ~ /^##[ \t]+done when[ \t]*$/ { s = 1; next }
    l ~ /^[ \t]*#+([ \t]|$)/ { s = 0; next }
    s && l ~ /^[ \t]*-[ \t]+[^ \t]/ { ok = 1; exit }
    END { exit !ok }' && return 0
  printf '%s\n' "$ISSUEFORM_WHY"; return 1
}

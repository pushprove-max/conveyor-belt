# SPDX-License-Identifier: Apache-2.0
# The form of an issue's Done-when items. Sourced by lib/slices.sh (SPLITSIZE) and lib/donewhen.sh (DONEWHEN).
# DWINLINE is the jq def dwinline, which both readers use when an issue's Done-when section gives no item: the old
# inline form. Its input is the issue's body; it gives the items as a list of strings ([] with no such line). The
# first line that starts with "Done when:" (any case) and has text after the colon is read: its text runs from the
# colon to the next empty line or heading. It is cut at each "; ", a leading "and " is dropped from each piece, and
# each piece that has text is one item.
# shellcheck disable=SC2034 # DWINLINE is read by SPLITSIZE (lib/slices.sh) and DONEWHEN (lib/donewhen.sh)
DWINLINE='def dwinline: [splits("\r?\n")] as $l
    | ([range($l | length) | select($l[.] | test("^\\s*Done when:\\s*\\S"; "i"))] | first) as $i
    | if $i == null then [] else
        [($l[$i] | sub("^\\s*Done when:\\s*"; ""; "i")),
         ($l[($i + 1):] | (map(test("^\\s*$|^\\s*#{1,6}\\s")) | index(true)) as $e | if $e == null then . else .[:$e] end | .[])]
        | join(" ") | [splits("; ")] | map(sub("^\\s+"; "") | sub("^and\\s+"; "") | sub("\\s+$"; "")) | map(select(length > 0)) end;'

# SPDX-License-Identifier: Apache-2.0
# The grouping of failed entries by the area of their test file, one bundle an issue or card: the full test's fix
# issues (fullfix(), lib/fulltest.sh) use it, one entry a failed case, and a release's fix cards (relfixcards(),
# lib/relfixcards.sh), one entry a failed test file; the flaky test issues (flakyfile(), lib/flaky.sh) use its area and
# AREA_BATCH. Sourced by lib/fulltest.sh and lib/flaky.sh.
AREA_BATCH=10
# The area of <test file> (casefile(), lib/flaky.sh) at <commit>: the area the pack's test.map gives it there, when that
# map is lines of areas that can be read (mapread(), lib/testmap.sh: its areas); else the area label of the pack's
# labels.areaPaths (filearea(), lib/areas.sh); else other.
fullarea() { # <commit> <test file>
  local m a=''
  packget test.map m 2> /dev/null || m=''
  [[ $m == '' || $m == off ]] || a=$(mapread . <(git show "$1:$m" 2> /dev/null) "$1" 2> /dev/null | jq -r --arg f "$2" '.areas[$f] // empty' 2> /dev/null) || a=''
  [ -n "$a" ] || a=$(filearea "" "$2") || a=''
  printf '%s\n' "${a:-other}"
}
# Shared jq literal-name matcher for fullfix() (lib/fullfix.sh) and relfixcards() (lib/relfixcards.sh).
# shellcheck disable=SC2034 # NAMEMATCHJQ is read by fullfix.sh and relfixcards.sh
NAMEMATCHJQ='def esc: gsub("(?<c>[\\\\.*+?^$()\\[\\]{}|])"; "\\\(.c)");
  def hasname($n): test("(^|[^A-Za-z0-9._/-])" + ($n | esc) + "($|[^A-Za-z0-9_/-])");'
# The bundles of <file> (a JSON object a line, each with its area, as fullarea() gives it): one line {area, first,
# cases} for each AREA_BATCH objects of an area, the areas in sorted order and the objects of an area in the order of
# <file>; first is true on the first bundle of each area.
areabatch() { # <file>
  jq -cs --argjson k "$AREA_BATCH" 'group_by(.area)[] | . as $g | range(0; length; $k) as $i | {area: $g[0].area, first: ($i == 0), cases: $g[$i:$i + $k]}' "$1"
}

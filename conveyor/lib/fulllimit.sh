# SPDX-License-Identifier: Apache-2.0
# The time limit of the first pass of the Board's full run (fullrun(), lib/fulltest.sh), given to its run as
# TEST_TIMEOUT in place of the card's testTimeout: a full run runs every file, which takes longer than a limit sized
# for a card's test step. Sourced by lib/fulltest.sh; release-prep's relsuite() uses its fullwall(). A release's suite run (release-prep's relsuite()) keeps its own.
# fulllimit: 2 times the wall seconds of the last whole run on record in $SUITERUNS (suiterec(), lib/testlist.sh: a line
# whose wall is a whole number; a run of some files only has wall null and is none), at least FULL_LIMIT_MIN; with no
# such line (no file, an empty one, none with a wall), FULL_LIMIT_NONE. A line that is not a JSON object is skipped.
FULL_LIMIT_MIN=3600 FULL_LIMIT_NONE=14400
fulllimit() {
  local w
  w=$(jq -Rnr '[inputs | fromjson? | objects | .wall | select(type == "number" and . >= 0 and . == floor)] | last // empty' "$SUITERUNS" 2>/dev/null) || w=''
  if [[ $w =~ ^[0-9]{1,9}$ ]]; then w=$((w * 2)); echo $((w < FULL_LIMIT_MIN ? FULL_LIMIT_MIN : w)); else echo "$FULL_LIMIT_NONE"; fi
}
# fullwall <start> <exit>: the wall seconds since <start> (an EPOCHSECONDS) of a run of every file that ended with
# <exit>, the wall suiterec() records for it (fullrun(); relsuite(), commands/release-prep.sh); nothing for a run
# stopped at its time limit (124, timeout's exit, testonce()) or by a signal (over 128). Bug (#2719): a pass stopped at
# its limit, cases unrun, was recorded as a whole run of that limit's seconds, and fulllimit() sized the next from it.
fullwall() {
  [[ $2 =~ ^[0-9]{1,3}$ ]] && [ "$2" -lt 124 ] && echo $((EPOCHSECONDS - $1))
  return 0
}

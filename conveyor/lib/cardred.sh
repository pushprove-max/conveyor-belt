# SPDX-License-Identifier: Apache-2.0
# A main-red fix card (issue 0, no branch): a case found failing on its commit while it runs (mainred.sh mainred()) joins its
# brief. card() calls this right before each session, review, judge, settle() and land, as a case can come at any time
# (during a review too, with the fix session straight after it). Sets card()'s issue and both prompts. A case that joined
# brings its links too (issue 615), staged in card()'s worktree (mainred.sh testlinks()) to land with the fix: each call stages
# the links not staged before, so one that could not be is tried again, and one a session took out is not put back. Any other card gets the decisions its issue keeps now (askedbrief(), lib/decision.sh: an answer to its build's question). A card with no GitHub issue that is no main-red fix (a review follow-up, a split part: testcardissue()) gets its entry's text as it is now, with the answer its build was given (tcanswer(), lib/testcardact.sh), in place of its issue's head (ISSUEHEAD) in sprompt and rprompt.
redbrief() { # <card> <issue> <branch>
  local red h n
  [ "$2" = 0 ] && [ -z "$3" ] || { askedbrief; return 0; }
  testlinks "$1" "${wt?}" || echo "conveyor: card $1: the test links of the main-red record could not be staged in .conveyor/test-links.json" >&2
  red=$(redissue "$1") || { red=$(testcardissue "$1") && [ "$red" != "$issue" ] && h=$(jq -j "$ISSUEHEAD"' + "."' <<<"$issue") && n=$(jq -j "$ISSUEHEAD"' + "."' <<<"$red") && sprompt=${sprompt/"${h%.}"/"${n%.}"} && rprompt=${rprompt/"${h%.}"/"${n%.}"} && issue=$red; return 0; }; [ "$red" != "$issue" ] || return 0
  h=$(issuepart "$issue"); n=$(issuepart "$red")
  sprompt=${sprompt/"$h"/"$n"}
  rprompt=${rprompt/"$h"/"$n"}
  issue=$red
}
# A main-red fix card's commit message (card(), before it lands): its cases as its entry holds them now (redfix.sh redissue();
# the issue it was built from when the entry cannot be read) and main's commit it was picked for (its mainRed).
redmsg() { # <card> <issue json>
  local t; t=$(redissue "$1") || t=$2
  jq -r --arg c "$1" --arg s "$(stdb ask card "$1" | jq -rs 'map(.mainRed // empty)[0] // ""')" '"fix(product): \(.title) (main \($s[0:12]))\n\nConveyor card \($c)"' <<<"$t"
}

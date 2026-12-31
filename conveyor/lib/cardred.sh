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
# One test fix before review. The full prompt includes cases that joined during the build.
redproofFix() {
  local prompt
  tfix=$((${tfix:-0} + 1))
  pretfix=$tfix
  began "$c" "$n" fix
  redbrief "$c" "$n" "$br"
  prompt=$sprompt$'\n\n# Fix the cases that still fail with your change\n'"$(<"$wt.unfixed")"
  t=$(session "$wt" "$prompt" fix testFix) || { block "$c" "$n" "$wt" "fix: $t"; return 1; }
  fixed=$((fixed + 1))
  checked "$c" "$n" "$wt" "$issue" "$sprompt" fix "$t" testFix "$prompt"
}

# A landed card cannot be picked again. Leave cases outside its proof for the next pick. The entry's fixed names the
# card with each case it landed and its file: a push that failed the file before then needs no new card (redcovered()),
# and a push's search for what broke such a case ends (pushmoved(), lib/pushrun.sh). A whole file keeps the cases that
# failed in it (failed), as the search ends for those alone.
redpending() (
  local rec sha
  exec 9>>"$MAINRED.lock" && flock 9 || return 1
  rec=$(jq -ce --arg c "$1" --slurpfile ran <(printf '%s' "$2") '.reds | map(
    if .card == $c then .fixed = ((.fixed // []) + [.cases[] | select(.case | IN($ran[0][].name)) | {card: $c, file, case, files} + if .failed then {failed} else {} end] | unique)
      | .cases |= map(select(.case | IN($ran[0][].name) | not)) else . end)' "$MAINRED") || return 1
  sha=$(jq -r --arg c "$1" '.[] | select(.card == $c and .cases != []) | .sha' <<<"$rec") || return 1
  [ -z "$sha" ] || redassign "$sha" "" "$rec"
)
# A main-red fix card's commit message (card(), before it lands): its cases as its entry holds them now (redfix.sh redissue();
# the issue it was built from when the entry cannot be read) and main's commit it was picked for (its mainRed).
redmsg() { # <card> <issue json>
  local t; t=$(redissue "$1") || t=$2
  jq -r --arg c "$1" --arg s "$(stdb ask card "$1" | jq -rs 'map(.mainRed // empty)[0] // ""')" '"fix(product): \(.title) (main \($s[0:12]))\n\nConveyor card \($c)"' <<<"$t"
}

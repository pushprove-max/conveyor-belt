#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the held issues that the owner's FILE answers filed (askfiled(), lib/decision.sh) are named on the
# filed line of the card that lands (askedfiled(); landfile(), lib/cardland.sh), or that a won't-fix answer closes
# (wontclose()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# #3231 D3, review E1. Bug it catches: the card's record named no issue that a FILE answer filed: the answer to a
# blocked card (decide) printed the numbers alone, and its issue's next card, after a retry, is another card. Issue 7
# has card c0, landed, then c1, blocked, then c2, landed; a FILE answer filed one held issue for each (#100101 to
# #100103). landfile() of c2, with no follow-up of a review to file, writes a filed line that names c1's and c2's
# issues, in order, and not c0's, which an earlier landing owned.
t_askedfiledretry() {
  local c0=c20261101T000000-belt-7 c1=c20261102T000000-belt-7 c2=c20261103T000000-belt-7 l
  setup "[$(issue 7 2026-01-01 'type: bug' 'area: engine')]"
  export CONVEYOR_LEDGER=$T/$CASE/decisions.jsonl
  for l in "$c0 picked" "$c0 landed" "$c1 picked" "$c1 blocked" "$c2 picked" "$c2 landed"; do
    jq -cn --arg c "${l% *}" --arg s "${l#* }" '{card: $c, issue: 7, step: $s, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0},
      result: "ok", sha: (if $s == "landed" then "abc" else "" end), reason: ""} + (if $s == "landed" then {product: true} else {} end)' >> "$ST/cards.jsonl"
  done
  fx_in 'for c in '"$c0 $c1 $c2"'; do askfiled "$c" "FILE: split it" "Split a.txt?" "[{\"title\": \"Split for $c\", \"body\": \"## Done when\\n- a.txt is split\"}]" || exit 1; done
    c='"$c2"' n=7 wt=$CARDS/'"$c2"' issue={} fileup="" dec=""; landfile'
  l=$(st "select(.card == \"$c2\" and .step == \"filed\") | [.asked, .followups]" | jq -sc .)
  [ "$RC" = 0 ] && [ "$l" = '[[[100102,100103],null]]' ] \
    || fail "landfile() of $c2 did not write one filed line naming #100102 and #100103 alone (exit $RC): $l $(cat "$T/$CASE/run.out")"
}

# #3231 D3, review E1. Bug it catches: a card at the follow-up depth cap whose findings all go on the self-heals list
# (capheals(), lib/fufile.sh) wrote no filed line, so the issue its FILE answer filed was named on none. landfile() of
# the landed card of #7, with one P3 finding, writes a filed line with no follow-up that names #100101.
t_askedfiledcap() {
  local c=c20261101T000000-belt-7 l
  setup "[$(issue 7 2026-01-01 'type: bug' 'area: engine')]"
  export CONVEYOR_LEDGER=$T/$CASE/decisions.jsonl
  jq -cn --arg c "$c" '{card: $c, issue: 7, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", reason: ""}
    | (. + {step: "picked", sha: ""}), (. + {step: "landed", sha: "abc", product: true})' >> "$ST/cards.jsonl"
  fx_in 'askfiled '"$c"' "FILE: split it" "Split a.txt?" "[{\"title\": \"Split a.txt\", \"body\": \"## Done when\\n- a.txt is split\"}]" || exit 1
    c='"$c"' n=7 wt=$CARDS/'"$c"' issue=$(jq -c ".[0]" "$STUB/issues.json") fileup="" dec="[P3] a.txt:1 wrong word"; landfile'
  l=$(st "select(.card == \"$c\" and .step == \"filed\") | [.asked, .followups]" | jq -sc .)
  [ "$RC" = 0 ] && [ "$l" = '[[[100101],[]]]' ] \
    || fail "landfile() of $c at the depth cap did not write one filed line naming #100101 (exit $RC): $l $(cat "$T/$CASE/run.out")"
}

# Review follow-up of #3231, F1. Bug it catches: a card that a WONT-FIX: FILE: answer closed with no change wrote no
# filed line, as only landfile() names the issues its FILE answer filed, so its record named none. The card of #7 has a
# build line with that answer and an untouched worktree; its answer filed #100101. wontfix() closes it, and its records
# end with a filed line that names #100101, then the closed line.
t_askedfiledwontfix() {
  local c=c20261101T000000-belt-7 l
  setup "[$(issue 7 2026-01-01 'type: bug' 'area: engine')]"
  export CONVEYOR_LEDGER=$T/$CASE/decisions.jsonl
  jq -cn --arg c "$c" '{card: $c, issue: 7, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", reason: "", sha: ""}
    | (. + {step: "picked"}), (. + {step: "build", wontfix: "option 2: WONT-FIX: FILE: split it"})' >> "$ST/cards.jsonl"
  git init -q "$T/$CASE/cards/$c" || fail "the worktree of $c could not be made"
  fx_in 'askfiled '"$c"' "WONT-FIX: FILE: split it" "Split a.txt?" "[{\"title\": \"Split a.txt\", \"body\": \"## Done when\\n- a.txt is split\"}]" || exit 1
    wontfix '"$c"' 7 "$CARDS/'"$c"'"'
  l=$(st "select(.card == \"$c\") | [.step, .asked]" | jq -sc '.[-2:]')
  [ "$RC" = 0 ] && [ "$l" = '[["filed",[100101]],["closed",null]]' ] \
    || fail "wontfix() of $c, whose WONT-FIX: FILE: answer filed #100101, did not end its records with a filed line naming it, then the closed line (exit $RC): $l $(cat "$T/$CASE/run.out")"
}

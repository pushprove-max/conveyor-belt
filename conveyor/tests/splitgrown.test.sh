#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slices.sh"

# A modest issue that reached all three old limits should build without a judge call.
t_splitmodest() {
  slices on '{"verdict":"keep"}' "[$(big 7 area:a area:b area:c | jq -c '.body = "aa.sh bb.sh cc.sh dd.sh ee.sh ff.sh\n" + .body + "\n- fourth\n- fifth"')]"
  tune 'del(.split)'
  fx_in 'splitcheck c1-7 7'
  [ "$RC" = 0 ] && [ "$(judged)" = 0 ] &&
    st 'select(.step == "split")' | jq -e '.split.verdict == "under" and (.split.size | [.doneWhen,.files,.areas] == [5,7,3])' >/dev/null ||
    fail "splitcheck did not keep a modest issue under the default limits: $(st 'select(.step == "split")')"
}

# A slice over the limit used to go straight to filing. Check which answer reached both filed parts.
splitoversize() {
  local first second
  first=$(jq -c '.slices[1].doneWhen = ["a","b","c","d"]' <<<"$SPLIT2")
  second=$(jq -c --argjson n "$1" '.slices[1].doneWhen = ["red","blue","green","gold"][:$n]' <<<"$SPLIT2")
  splitseq on "$first" "$second"
  fx_in 'splitcheck c1-7 7'
  [ "$RC" = 1 ] && [ "$(judged)" = 2 ] &&
    grep -q 'at most 3 Done-when items' "$STUB/p1" &&
    grep -q 'slice 2 (part two) has 4 Done-when items.*limit is 3' "$STUB/p2" &&
    jq -se --argjson a "$second" '. as $files | length == 2 and all(range(2); . as $i |
      ($a.slices[$i].doneWhen | map("- " + .) | join("\n")) as $items |
      $files[$i].body | contains("## Done when\n" + $items))' "$STUB/filed" ||
    fail "expected the second split after two calls, got $(judged) calls and exit $RC"
}

t_splitoversizefixed() {
  splitoversize 3
  st 'select(.step == "split")' | jq -e '.split.why == "two parts"' >/dev/null || fail "slice at limit flagged"
}

# A second overage must leave the split filed and identify the part in the final reason.
t_splitoversizetwice() {
  splitoversize 4
  st 'select(.step == "split")' | jq -e '.split.why | contains("slice 2 (part two) has 4 Done-when items")' >/dev/null ||
    fail "second overage missing from split reason"
}

# A late split used to drop three files from the patch and file a follow-up.
t_grownthree() {
  grownagain "$(jq -c '.core += [.slices[0].files[0]] | .slices[0].files |= .[1:]' <<<"$GROWN")" ""
  [ "$RC" = 0 ] && [ ! -s "$STUB/filed" ] && [ "$(git -C "$FXWT" diff --cached --name-only | wc -l)" -eq 5 ] &&
    st 'select(.step == "grown")' | jq -e '.result == "kept" and (.grown.why | contains("3 files"))' >/dev/null ||
    fail "three files should stay on the card: $(grownwhy)"
}

# Four files across two small slices must still split and keep the parent mockup.
t_splitmockupgrown() {
  grown on
  tune '.split.partFiles = 3'
  jq -c '.slices[0] as $s | .slices = [($s | .files |= .[:2]), ($s | .title = "second" | .files |= .[2:])]' <<<"$GROWN" > "$STUB/answer"
  fx_wt "$FIVE" src/s1.sh 'main s1'
  mkdir -p "$ST/mockups" && echo '<main>Cards</main>' > "$ST/mockups/7.html" || fail "store mockup"
  fx_in 'append "$(line c7 0 picked ok "{\"noIssue\":\"Split part of #7\"}")"
    session() { echo "{}"; }
    checked() { :; }
    growcheck c7 0 "$FXWT" "$(big 0)" brief'
  [ "$RC" = 2 ] && grep -q 'every UI slice.*visual parity.*doneWhen' "$STUB/prompt" &&
    jq -e '.cards | length == 2 and all(.[]; .body | contains("Mockup: stored (inherited from #7)"))' "$ST/testactions/cards.json" >/dev/null \
    || fail "grown split lost the parent mockup (exit $RC): $(cat "$T/$CASE/run.out")"
}

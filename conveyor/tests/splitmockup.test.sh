#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# A split could drop the visual checks even though the slice got the approved file.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slices.sh"

t_splitmockup() {
  local parity='Match the card layout and formatting in <worktree>.mockup.html.'
  slices on "$(jq -c --arg p "$parity" '.slices[].doneWhen += [$p]' <<<"$SPLIT2")" "[$(big 7 | jq -c '.title = "Show cards"')]"
  fx_in 'i=$(jq -c ".[0]" "$STUB/issues.json")
    s=$(jq -c --arg area "$AREA" "$SPLITSIZE" <<<"$i") &&
    splitprompt "$i" "$s" > "$STUB/plain" &&
    j=$(jq -c ".body += \"\\nMockup: stored\"" <<<"$i") &&
    splitprompt "$j" "$s" > "$STUB/ref" &&
    splitcards c1-7 "$j" "$(jq -Rsc --argjson n 3 "$SPLITREAD | .slices" "$STUB/answer")" 1'
  [ "$RC" = 0 ] && ! grep -q "Approved mockup" "$STUB/plain" && grep -qx "# Approved mockup" "$STUB/ref" \
    || fail "split with a stored reference and a plain issue (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -e '.cards | length == 2 and all(.[]; .body | contains("Mockup: stored (inherited from #7)"))' "$ST/testactions/cards.json" >/dev/null \
    || fail "local slices lost the stored reference"
  mkdir -p "$ST/mockups" && echo '<main>Cards</main>' > "$ST/mockups/7.html" || fail "store mockup"
  fx_in 'splitcheck c1-7 7'
  [ "$RC" = 1 ] && grep -qx '# Approved mockup' "$STUB/prompt" &&
    grep -q 'every UI slice.*visual parity.*doneWhen' "$STUB/prompt" &&
    grep -q '<worktree>.mockup.html' "$STUB/prompt" || fail "missing UI parity rule: $(cat "$T/$CASE/run.out")"
  jq -se --arg p "$parity" 'length == 2 and all(.[]; .body | contains("Mockup: stored (inherited from #7)") and
    (split("## Done when\n")[1] | contains("- " + $p)))' "$STUB/filed" >/dev/null || fail "split lost the mockup or its parity item"
  fx_in 'cardmockup "$STUB/wt" "$(jq -sr ".[0].number" "$STUB/filed")" "$(head -1 "$STUB/filed")"'
  [ "$RC" = 0 ] && cmp "$ST/mockups/7.html" "$STUB/wt.mockup.html" || fail "slice lost its parent mockup"
}

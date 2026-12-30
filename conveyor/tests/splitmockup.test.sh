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
    j=$(jq -c ".body += \"\\nMockup: stored\\nSee mockup.png\"" <<<"$i") &&
    splitprompt "$j" "$s" "" 3 > "$STUB/ref" &&
    splitcards c1-7 "$j" "$(jq -Rsc --argjson n 3 --argjson limit 3 --argjson retry false "$SPLITREAD | .slices" "$STUB/answer")" 1'
  [ "$RC" = 0 ] && [ -s "$STUB/ref" ] && ! grep -qx "# Approved mockup" "$STUB/ref" \
    || fail "prose alone added mockup criteria (exit $RC): $(cat "$T/$CASE/run.out")"
  # Bug it catches (#4529): SPLITASKDONE omitted the shared sandbox-blocked runner and shots capture-width rule.
  grep -qF 'host-only or sandbox-blocked runners' "$STUB/ref" &&
    grep -qF 'systemd-run --user' "$STUB/ref" &&
    grep -qF '1280px, 660px, 390px' "$STUB/ref" &&
    grep -qF 'uncaptured viewport widths' "$STUB/ref" || fail "split prompt lacks shared sandbox/viewport rule"
  jq -e '.cards | length == 2 and all(.[]; .body | contains("Mockup: stored (inherited from #7)") | not)' "$ST/testactions/cards.json" >/dev/null \
    || fail "local slices claimed a missing mockup"
  mkdir -p "$ST/mockups" && echo '<main>Cards</main>' > "$ST/mockups/7.html" || fail "store mockup"
  fx_in 'splitcheck c1-7 7'
  [ "$RC" = 1 ] && grep -qx '# Approved mockup' "$STUB/prompt" &&
    grep -q 'every UI slice.*visual parity.*doneWhen' "$STUB/prompt" &&
    grep -q '<worktree>.mockup.html' "$STUB/prompt" &&
    grep -qF 'captures only 1280px, 660px, 390px; do not require uncaptured viewport widths' "$STUB/prompt" || fail "missing UI parity or capture-width rule: $(cat "$T/$CASE/run.out")"
  jq -se --arg p "$parity" 'length == 2 and all(.[]; .body | contains("Mockup: stored (inherited from #7)") and
    (split("## Done when\n")[1] | contains("- " + $p)))' "$STUB/filed" >/dev/null || fail "split lost the mockup or its parity item"
  fx_in 'cardmockup "$STUB/wt" "$(jq -sr ".[0].number" "$STUB/filed")" "$(head -1 "$STUB/filed")"'
  [ "$RC" = 0 ] && cmp "$ST/mockups/7.html" "$STUB/wt.mockup.html" || fail "slice lost its parent mockup"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slices.sh"

# A grown local part lost the parity rule and the parent mockup on its new slices.
t_splitmockupgrown() {
  grown on
  tune '.split.partFiles = 3'
  fx_wt "$FIVE" src/s1.sh 'main s1'
  mkdir -p "$ST/mockups" && echo '<main>Cards</main>' > "$ST/mockups/7.html" || fail "store mockup"
  fx_in 'append "$(line c7 0 picked ok "{\"noIssue\":\"Split part of #7\"}")"
    session() { echo "{}"; }
    checked() { :; }
    growcheck c7 0 "$FXWT" "$(big 0)" brief'
  [ "$RC" = 2 ] && grep -q 'every UI slice.*visual parity.*doneWhen' "$STUB/prompt" &&
    jq -e '.cards[0].body | contains("Mockup: stored (inherited from #7)")' "$ST/testactions/cards.json" >/dev/null \
    || fail "grown split lost the parent mockup (exit $RC): $(cat "$T/$CASE/run.out")"
}

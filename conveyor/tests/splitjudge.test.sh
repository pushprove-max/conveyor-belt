#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Split judge answers and checks on later cards of the same issue.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slices.sh"

# A folder caused a second call even when its name was only a prefix of another folder.
t_splitfolder() {
  local CONVEYOR_SPLIT_CMD
  slices shadow "$(jq -c '.slices[0].files = ["src/"] | .slices[1].files = ["src2/test.sh"]' <<<"$SPLIT2")" "[$(big 7)]"
  fx_in 'splitcheck c1-7 7'
  [ "$RC" = 0 ] && [ "$(judged)" = 1 ] &&
    st 'select(.step == "split")' | jq -e '.split.verdict == "split"' >/dev/null ||
    fail "expected one call for separate folders: $(st 'select(.step == "split")')"
}

# A folder must not hide a shared file on either side of a dependency.
t_splitfolderoverlap() {
  local CONVEYOR_SPLIT_CMD
  splitseq shadow "$(jq -c '.slices[0].files = ["src/"]' <<<"$SPLIT2")" "$(jq -c '.slices[1].files = ["src/"]' <<<"$SPLIT2")"
  fx_in 'splitcheck c1-7 7'
  [ "$RC" = 0 ] && [ "$(judged)" = 2 ] &&
    st 'select(.step == "split")' | jq -e '.split.verdict == "invalid" and
      ([.split.first.why, .split.why] | all(contains("with slice 1")))' >/dev/null ||
    fail "missed a folder shared with a dependency: $(st 'select(.step == "split")')"
}

# A failed call counted as a completed check and suppressed the next card's call.
splitafterfailure() {
  local CONVEYOR_SPLIT_CMD
  slices shadow "$SPLIT2" "[$(big 7)]"
  if [ "$1" = forced ]; then
    tune '.split.doneWhen = 4'
    jq -cn '1,2 | {card: "cb\(.)-7", issue: 7, step: "blocked", time: "2026-01-01T00:00:0\(.)Z",
      result: "blocked", reason: "build failed", tokens: {claude: 0, codex: 0}, sha: ""}' >> "$ST/retried.jsonl" || fail "blocked cards"
  fi
  CONVEYOR_SPLIT_CMD+='; [ "$(wc -l < "$STUB/judged")" -gt 1 ]'
  fx_in 'splitcheck c1-7 7 && splitcheck c2-7 7 && splitcheck c3-7 7'
  [ "$RC" = 0 ] && [ "$(judged)" = 2 ] &&
    [ "$(st 'select(.step == "split") | [.card, .split.verdict] | join(" ")')" = $'c1-7 failed\nc2-7 split' ] ||
    fail "$1 check should retry only the failed call on the next card: $(st 'select(.step == "split")')"
}

t_splitfailedhash() { splitafterfailure ordinary; }
t_splitfailedforcedhash() { splitafterfailure forced; }

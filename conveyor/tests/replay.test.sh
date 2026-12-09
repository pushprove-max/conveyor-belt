#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the judge replay study (`conveyor.sh pick replay judge`, lib/replay.sh).
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug: the replay judge's brief put the issue under `# The issue` and gave no `# Card record`, so the card rules'
# bounds of the request (from `# Issue` to `# Card record`) named two headings the replay judge never got; and its
# card record ran up to and with the review line under replay, whose rulings the replay judge must not see. The case
# runs replay() itself, with the case list, the rebuilt worktree and the judge call stubbed, and reads the brief
# replay() passed to the judge: the live brief's # Issue part (issuepart()) and the card's lines from before its review
# alone; an issue that cannot be read (#9, not on the stub's GitHub) keeps both headings.
t_replaybrief() {
  setup "[$(issue 5 2026-01-01)]"; local o b5 b9
  printf '%s\n' '{"card":"c5","issue":5,"step":"picked","time":"2026-11-01T00:00:00Z","result":"ok"}' \
    '{"card":"c5","issue":5,"step":"review","time":"2026-11-01T12:00:00Z","result":"ok","judge":{"accepted":[1]}}' \
    '{"card":"c5","issue":5,"step":"landed","time":"2026-11-02T00:00:00Z","result":"ok"}' >> "$ST/cards.jsonl"
  fx_in '. "$SRC/lib/replay.sh" || exit 9
    replaycases() { local f="{\"findings\":[{\"n\":1,\"finding\":\"[P2] x\",\"place\":\"inside\",\"ruling\":\"accept\"}],\"judge\":{}}"
      printf "%s\n" "{\"card\":\"c5\",\"issue\":5,\"time\":\"2026-11-01T12:00:00Z\"}" "{\"card\":\"c9\",\"issue\":9,\"time\":\"2026-11-01T12:00:00Z\"}" | jq -c ". + $f"; }
    replaywt() { mkdir -p "$2/wt"; }
    judgecall() { printf "%s\n" "$3" > "$T/$CASE/brief.$(jq -r .issue "${1%/wt}/case")"; echo "{}"; }
    replay judge "$(seat judge | jq -r .model)"'
  b5=$(cat "$T/$CASE/brief.5" 2>/dev/null); b9=$(cat "$T/$CASE/brief.9" 2>/dev/null)
  o=$(sed -n '/^# Card record$/,/^$/p' <<<"$b5" | sed '1d;/^$/d' | jq -r .step 2>&1 | tr '\n' ' ')
  [ "$(sed -n 1p <<<"$b5")" = "# Issue #5: title 5" ] && grep -qx 'body of 5' <<<"$b5" && [ "$o" = "picked " ] \
    && [ "$(sed -n 1,3p <<<"$b9")" = $'# Issue #9 (its text could not be read)\n\n# Card record' ] \
    || fail "replay judge: the brief given the judge has not the live brief's # Issue and # Card record headings, or holds card lines from the review on (steps: $o; rc $RC): $(cat "$T/$CASE/run.out"); brief 5: $b5; brief 9: $b9"
}

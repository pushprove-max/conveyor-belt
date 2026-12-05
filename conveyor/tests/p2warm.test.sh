#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the fix round review 1's P2 findings get while the build session is warm (afterreview(), lib/card.sh:
# p2warm), when that session goes cold before the fix session starts (session1(), lib/session.sh: <worktree>.p2warm).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/review.sh"

# Issue 2903: afterreview() gives review 1's P2 a fix round as the build session is warm, and then the wait for the
# model API before the fix session (apihold(), stubbed here to age the session's record by 400 seconds, past
# FIXRESUMEAGE's 280, as a pause that long does) lets that session go cold, through the real cardfix(), session() and
# session1(). Bug it catches: a fresh, cold fix session ran on findings that were to be filed; the card must run no
# session, and go on to land with the findings filed (last, new-p2), its .p2warm and .p2cold marks gone.
t_p2warmcold() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo two >> a.txt' b.txt base; echo '{}' > "$FXWT.settings"
  printf '%s\n' '[P2] a.txt:2 the count is one short' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$FXWT.review"
  afterrun "$(issue 7 2026-01-01)" 's=$(seat fix) && jq -cn --argjson s "$s" --argjson e "$EPOCHSECONDS" "{id: \"b1-2\", agent: \$s.agent, model: \$s.model, account: \"\", end: \$e, ctx: 60000}" > "$wt.claudelast"' \
    'c=c7 n=7 rline="" fixed=0 sprompt="" br=""
     apihold() { jq -c ".end -= 400" "$1.claudelast" > "$1.cl" && mv "$1.cl" "$1.claudelast"; }
     cardfix; jq -cn --arg g "$go" --arg a "$after" --arg l "$last" --argjson e "$ended" "{go: \$g, after: \$a, last: \$l, ended: \$e}" > "$T/$CASE/fix"'
  [ "$(jq -c '[.after, .stop]' <<<"$AFTER")" = '["fix",""]' ] || fail "warm review 1 ([P2] a.txt:2 the count is one short) did not go to a fix round: $AFTER"
  [ "$(jq -c . "$T/$CASE/fix" 2>&1)" = '{"go":"","after":"last","last":"1","ended":{"stop":"new-p2","pass":1,"rounds":0}}' ] && [ ! -s "$STUB/sessions" ] \
    && [ ! -e "$FXWT.p2warm" ] && [ ! -e "$FXWT.p2cold" ] \
    || fail "cardfix() after a 400-second API wait ran a cold fix, or did not go on to land as new-p2, or left .p2warm or .p2cold: $(cat "$T/$CASE/fix" 2>&1); sessions: $(cat "$STUB/sessions" 2>&1); $(ls "$FXWT".p2* 2>&1) $(cat "$T/$CASE/run.out")"
}

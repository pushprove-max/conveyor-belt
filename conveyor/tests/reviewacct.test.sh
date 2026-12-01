#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the Claude account a card's review runs on, and the guard's reading of it.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/reviewacct.sh"

# Bugs: a Claude review runs on another folder than the record's reviewAccount, or with none the builder's account;
# the guard reads the builder's account alone, so a card starts while its review account is at its limit; an account
# changed between the guard's reading and the pick starts the card on the new account, whose limit was never read;
# a card started with a Codex reviewer, its reviewer changed to Claude while it builds, reviews on the record's review
# account, which the guard never read for it and which is at its limit.
# Four cases, so they run side by side, each from what reviewacctsetup makes: a Claude reviewer, the guard at 90, the
# builder's account the first. Two here (t_reviewacct, t_reviewacctbuilder) and two in reviewacctown.test.sh
# (t_reviewacctown, t_reviewacctcodex), so no file is over the CPU budget.
t_reviewacct() {
  reviewacctsetup "$(jq -cs . <(issue 5 2026-01-01) <(issue 6 2026-01-02))"
  # The record moves to the second account after the loop read the first: nothing starts on the second.
  : > "$STUB/switch"; out=$(loop run 1 2>&1)
  [ ! -e "$STUB/switch" ] && [ "$(jq -r .account "$ST/control.json")" = second ] || fail "the record was not switched during the reading: $out"
  grep -q 'paused by guard' <<<"$out" && [ -z "$(st 'select(.step == "picked") | .issue')" ] && [ ! -e "$STUB/acct" ] \
    || fail "a card started on an account switched to after the guard's reading: $out $(cat "$STUB/acct" 2>/dev/null)"
  # The builder's account at 10, the review's at 95: the card would review on an account at its limit, so none starts.
  ctl account first >/dev/null; ctl review-account second >/dev/null
  out=$(loop run 1 2>&1); grep -q 'paused by guard' <<<"$out" && [ -z "$(st 'select(.step == "picked") | .issue')" ] \
    || fail "A picked with its review account at its limit: $out"
  [ "$(loop health | jq -c '[.state, .guard.reading]')" = '["paused by guard",95]' ] || fail "health does not read the review account: $(loop health | jq -c .guard)"
}
t_reviewacctbuilder() {
  reviewacctsetup "[$(issue 6 2026-01-02)]"
  # No review account: the review runs on the builder's.
  ctl review-account >/dev/null; printf '%s\n' "$GO" > "$STUB/review.1"
  loop run --only 6 >/dev/null 2>&1
  [ "$(tr '\n' , < "$STUB/acct")" = "build $T/$CASE/acct1,review $T/$CASE/acct1," ] || fail "a review with no account of its own did not run on the builder's: $(cat "$STUB/acct")"
}

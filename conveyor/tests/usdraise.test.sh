#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the one-time raise of an issue's dollar limit (`retry <issue> --usd <dollars>`: usdraise(),
# commands/retry.sh, writes the control record's usdraise; usdstop(), lib/records.sh, reads it). The step lines, cards
# and sessions are records.test.sh's helpers (usdline, usdcard, usdsession), which the runner loads beside this file.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bugs: a card blocked at the project's dollar limit stays blocked after `retry <issue> --usd <higher>` (the raise is not
# kept, or usdstop() does not read it, so its next session is stopped again); the raise is kept for every issue, so a
# second issue's card at the project limit starts; the raise replaces only one of the two rules (the next card spends
# over both cardusd and issueusd); retry keeps the raise but does not give the blocked card back; a raised issue that
# reaches its raised limit is not stopped, or its reason does not say the limit was raised.
t_usdraise() {
  setup '[]'; echo "echo ran >> '$STUB/ran'" > "$STUB/build"
  loop control rules cardusd=5 issueusd=8 >/dev/null || fail "the rules could not be set"
  usdcard 7 c7-7; usdline c7-7 7 build 6; usdsession 7 c7-7 fix
  [ "$(st 'select(.card == "c7-7" and .step == "blocked") | .reason')" = 'fix: stopped at the dollar limit of the card: it spent $6 of $5' ] && [ ! -e "$STUB/ran" ] \
    || fail "card c7-7, which spent \$6 at cardusd 5, was not blocked at the project limit, so the case proves nothing: $(cat "$T/$CASE/run.out")"
  out=$(loop retry 7 --usd 20 2>&1) || fail "retry 7 --usd 20 failed: $out"
  [ "$(jq -c .usdraise "$ST/control.json")" = '{"7":20}' ] && grep -qF 'the dollar limit of issue #7 is $20 (raised for this issue)' <<<"$out" \
    || fail "retry 7 --usd 20 did not keep the raise for #7, or did not say so: $out $(jq -c .usdraise "$ST/control.json")"
  ! grep -qF '"card":"c7-7"' "$ST/cards.jsonl" && jq -se 'any(.card == "c7-7" and .step == "blocked" and .retriedAt != null)' "$ST/retried.jsonl" >/dev/null \
    || fail "retry 7 --usd 20 did not give the blocked card c7-7 back (its lines are not moved to the retried file): $out $(cat "$ST/retried.jsonl" 2>/dev/null)"
  # The issue's next card, as pick makes it: the card spent $6 and its issue $12, over both project rules (cardusd 5, issueusd 8), under the raise.
  usdcard 7 c8-7; usdline c8-7 7 build 6; usdsession 7 c8-7 build
  [ -e "$STUB/ran" ] && ! st 'select(.card == "c8-7" and .step == "blocked") | .reason' | grep -q 'dollar limit' \
    || fail "after retry 7 --usd 20 the next session of #7 (the card spent \$6, its cards \$12) did not start: $(cat "$T/$CASE/run.out") $(st 'select(.step == "blocked") | .reason')"
  # Another issue's card at the project limit is still stopped: the raise is of #7 alone.
  rm -f "$STUB/ran"; usdcard 9 c9-9; usdline c9-9 9 build 6; usdsession 9 c9-9 fix
  [ "$(st 'select(.card == "c9-9" and .step == "blocked") | .reason')" = 'fix: stopped at the dollar limit of the card: it spent $6 of $5' ] && [ ! -e "$STUB/ran" ] \
    || fail "card c9-9 of #9, which spent \$6 at cardusd 5, started after the raise of #7: $(cat "$T/$CASE/run.out")"
  # #7 at its raised limit: stopped, and the reason names the raise.
  usdcard 7 c6-7; usdline c6-7 7 build 9; usdsession 7 c6-7 build
  [ "$(st 'select(.card == "c6-7" and .step == "blocked") | .reason')" = 'build: stopped at the dollar limit of issue #7 (raised for this issue): its cards spent $21 of $20' ] && [ ! -e "$STUB/ran" ] \
    || fail "#7, whose cards spent \$21 at its raised limit of \$20, was not stopped with the raised reason: $(cat "$T/$CASE/run.out") $(st 'select(.step == "blocked") | .reason')"
}

# Bugs: `retry <issue> --usd` with a value at or below what the issue's cards spent keeps the raise or gives the card
# back (its next session would be stopped again at once), or does not say the spent total, at a value equal to the
# spend as below it; a raise whose retry is then refused stays in the record; a bad value (0, over 100000, not a whole
# number, of a card id, an issue number of 10 digits, which the control record cannot hold as a key and so would stop
# every read of it) is not refused with the usage, or changes the record.
t_usdraiselow() {
  setup '[]'
  loop control rules cardusd=5 issueusd=off >/dev/null || fail "the rules could not be set"
  usdcard 7 c7-7; usdline c7-7 7 build 6; usdsession 7 c7-7 fix
  st 'select(.card == "c7-7" and .step == "blocked") | .reason' | grep -q 'dollar limit of the card' || fail "card c7-7 was not blocked at its limit, so the case proves nothing: $(cat "$T/$CASE/run.out")"
  local before cards v out
  before=$(cat "$ST/control.json"); cards=$(cat "$ST/cards.jsonl")
  for v in 6 5; do
    out=$(loop retry 7 --usd "$v" 2>&1) && fail "retry 7 --usd $v, at or below the \$6 the cards of #7 spent, exited 0: $out"
    grep -qF "the cards of issue #7 spent \$6 already, so a dollar limit of \$$v lets none of them go on" <<<"$out" \
      && [ "$(cat "$ST/control.json")" = "$before" ] && [ "$(cat "$ST/cards.jsonl")" = "$cards" ] && [ ! -s "$ST/retried.jsonl" ] \
      || fail "retry 7 --usd $v did not refuse with the spent total, or changed the record or gave the card back: $out $(jq -c .usdraise "$ST/control.json")"
  done
  # A raise whose retry then fails (#99 has no card) is put back: no raise is left for an issue that was not given back.
  out=$(loop retry 99 --usd 50 2>&1) && fail "retry 99 --usd 50 of #99, which has no card, exited 0: $out"
  grep -qF 'issue #99 has no card' <<<"$out" && [ "$(jq -c '.usdraise // {}' "$ST/control.json")" = '{}' ] \
    || fail "retry 99 --usd 50, refused as #99 has no card, left a raise in the record: $out $(jq -c .usdraise "$ST/control.json")"
  before=$(cat "$ST/control.json")
  for v in '7 --usd 0' '7 --usd 100001' '7 --usd 7.5' '7 --usd' '7 --usd 9 --fresh' "c20261101T000000-x-0 --usd 9" '1000000000 --usd 20'; do
    # shellcheck disable=SC2086 # each case is the words of the command line
    out=$(loop retry $v 2>&1); [ $? = 2 ] && grep -qF 'usage: conveyor.sh retry <issue> --usd <dollars>' <<<"$out" && [ "$(cat "$ST/control.json")" = "$before" ] \
      || fail "retry $v was not refused with the --usd usage, or changed the record: $out"
  done
}

# Bug: `retry <issue> --usd` wrote the raise before retry() looked at the card and put it back after retry() refused an
# open card, so that card's session (the other reader, usdstop()) could read the raised limit in between and start
# over the project limit. What must stay true: no raise is written for an issue whose card retry() refuses. A directory
# in place of the control record's temporary file (ctlput(), lib/control.sh) makes any write of the record fail and say
# so, so a write tried before the refusal shows in the output of the real command; then the open card's session is
# still stopped at the project limit.
t_usdraiseopen() {
  setup '[]'; echo "echo ran >> '$STUB/ran'" > "$STUB/build"
  loop control rules cardusd=5 issueusd=off >/dev/null || fail "the rules could not be set"
  usdcard 7 c7-7; usdline c7-7 7 build 6
  jq -cn --argjson p $$ --arg t "$(p_started $$)" '{card: "c7-7", issue: 7, step: "worktree", time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", pid: $p, started: $t}' >> "$ST/cards.jsonl"
  mkdir "$ST/control.json.new"
  local out; out=$(loop retry 7 --usd 20 2>&1) && fail "retry 7 --usd 20 of #7, whose card c7-7 is open with its process running, exited 0: $out"
  grep -qF 'issue #7 has a card that is still open' <<<"$out" && ! grep -qF 'cannot write' <<<"$out" \
    || fail "retry 7 --usd 20 of the open card c7-7 tried to write the control record before it refused (or did not refuse as open): $out"
  rmdir "$ST/control.json.new"
  [ "$(jq -c '.usdraise // {}' "$ST/control.json")" = '{}' ] || fail "retry 7 --usd 20, refused as c7-7 is open, left a raise: $(jq -c .usdraise "$ST/control.json")"
  usdsession 7 c7-7 fix
  [ "$(st 'select(.card == "c7-7" and .step == "blocked") | .reason')" = 'fix: stopped at the dollar limit of the card: it spent $6 of $5' ] && [ ! -e "$STUB/ran" ] \
    || fail "the open card c7-7, which spent \$6 at cardusd 5, started its fix after the refused retry 7 --usd 20: $(cat "$T/$CASE/run.out")"
}

# Bug: the spend `retry <issue> --usd` checks left out the ended list, so a raise below what an archived card shut by
# the owner spent was kept and that card given back (retry() gives it back from the ended list), to be stopped again
# at its first session.
t_usdraiseended() {
  setup '[]'; mkdir -p "$ST/archive"
  loop control rules cardusd=5 issueusd=off >/dev/null || fail "the rules could not be set"
  local f=$ST/archive/ended.jsonl out
  landed 7 | jq -c '.card = "c5-7" | .step = "picked"' >> "$f"; usdline c5-7 7 build 12 "$f"
  landed 7 | jq -c --arg r 'shut by the owner' '.card = "c5-7" | (.step = "blocked"), (.step = "closed" | .reason = $r)' >> "$f"
  out=$(loop retry 7 --usd 10 2>&1) && fail "retry 7 --usd 10, below the \$12 the archived card c5-7 of #7 spent, exited 0: $out"
  grep -qF 'the cards of issue #7 spent $12 already, so a dollar limit of $10 lets none of them go on' <<<"$out" \
    && [ ! -s "$ST/retried.jsonl" ] && [ "$(jq -c '.usdraise // {}' "$ST/control.json")" = '{}' ] \
    || fail "retry 7 --usd 10 did not refuse with the archived card's \$12, or gave it back or kept the raise: $out $(cat "$ST/retried.jsonl" 2>/dev/null)"
}

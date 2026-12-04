#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the one-time raise of an issue's dollar limit (`retry <issue> --usd <dollars>`: usdraise(),
# commands/retry.sh, writes the control record's usdraise; usdstop(), lib/records.sh, reads it). The step lines, cards
# and sessions are records.test.sh's helpers (usdline, usdcard, usdsession), which the runner loads beside this file.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh"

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
  # c7-7's lines are of 2026-11-01, so health lists it as stuck with its process alive: retry refuses it naming the
  # shut of that card (09dfb988f).
  grep -qF "issue #7 has a card that health lists as stuck, card c7-7, its own process $$ alive; nothing changed" <<<"$out" && ! grep -qF 'cannot write' <<<"$out" \
    || fail "retry 7 --usd 20 of the open card c7-7 tried to write the control record before it refused (or did not refuse as open): $out"
  rmdir "$ST/control.json.new"
  [ "$(jq -c '.usdraise // {}' "$ST/control.json")" = '{}' ] || fail "retry 7 --usd 20, refused as c7-7 is open, left a raise: $(jq -c .usdraise "$ST/control.json")"
  usdsession 7 c7-7 fix
  [ "$(st 'select(.card == "c7-7" and .step == "blocked") | .reason')" = 'fix: stopped at the dollar limit of the card: it spent $6 of $5' ] && [ ! -e "$STUB/ran" ] \
    || fail "the open card c7-7, which spent \$6 at cardusd 5, started its fix after the refused retry 7 --usd 20: $(cat "$T/$CASE/run.out")"
}

# Bug: the spend `retry <issue> --usd` checks left out the ended list, so a raise below what an archived card shut by
# the owner spent was kept and that card given back (retry() gives it back from the ended list), to be stopped again
# at its first session. Then (#1905's follow-up): the check read the ended list alone, but the real archive run
# (archiverun(), lib/archive.sh) puts a shut card's build and rebase lines in cards-YYYY-MM.jsonl.gz and
# retried-YYYY-MM.jsonl.gz, not in it, so `retry 7 --usd 10` was kept after $12 of archived builds. The lines go
# through the real archive run here. Its blocked line, which keeps a failed session's $1 (spent), is in both the archive
# and the ended list: counted twice, the total is $16, not $15, and `--usd 16` is refused.
t_usdraiseended() {
  setup '[]'
  loop control rules cardusd=5 issueusd=off >/dev/null || fail "the rules could not be set"
  local out
  landed 7 | jq -c '.card = "c5-7" | .step = "picked"' >> "$ST/cards.jsonl"; usdline c5-7 7 build 11; usdline c5-7 7 review 2
  usdline c5-7 7 fix 1 "$T/$CASE/spent"
  landed 7 | jq -c --arg r 'shut by the owner' --arg repo "${R##*/}" --slurpfile s "$T/$CASE/spent" '.card = "c5-7" | .repo = $repo | (.step = "blocked" | .spent = $s[0]), (.step = "closed" | .reason = $r)' >> "$ST/cards.jsonl"
  usdline c5-7 7 rebase 1 "$ST/retried.jsonl"
  fx_in archiverun
  ! grep -qF '"card":"c5-7"' "$ST/cards.jsonl" "$ST/retried.jsonl" && ! grep -qF '"step":"build"' "$ST/archive/ended.jsonl" \
    && gzip -dc "$ST"/archive/cards-*.jsonl.gz | grep -qF '"step":"build"' && gzip -dc "$ST"/archive/retried-*.jsonl.gz | grep -qF '"step":"rebase"' \
    || fail "the archive run did not move card c5-7's build line to cards-*.jsonl.gz and its rebase line to retried-*.jsonl.gz alone, so the case proves nothing: $(cat "$T/$CASE/run.out")"
  out=$(loop retry 7 --usd 15 2>&1) && fail "retry 7 --usd 15, at the \$15 the archived card c5-7 of #7 spent, exited 0: $out"
  grep -qF 'the cards of issue #7 spent $15 already, so a dollar limit of $15 lets none of them go on' <<<"$out" \
    && [ ! -s "$ST/retried.jsonl" ] && [ "$(jq -c '.usdraise // {}' "$ST/control.json")" = '{}' ] \
    || fail "retry 7 --usd 15 did not refuse with the archived card's \$15, or gave it back or kept the raise: $out $(cat "$ST/retried.jsonl" 2>/dev/null)"
  out=$(loop retry 7 --usd 16 2>&1) && [ "$(jq -c .usdraise "$ST/control.json")" = '{"7":16}' ] \
    || fail "retry 7 --usd 16, over the \$15 the archived card c5-7 of #7 spent, was refused or kept no raise: $out"
  # An archive file that cannot be read leaves the spend not known: refused, never checked against the live lines alone.
  echo 'not gzip' > "$ST/archive/cards-2000-01.jsonl.gz"
  out=$(loop retry 7 --usd 50 2>&1) && fail "retry 7 --usd 50, with an archive file of #7's lines that cannot be read, exited 0: $out"
  grep -qF 'what the cards of issue #7 spent is not known' <<<"$out" && [ "$(jq -c .usdraise "$ST/control.json")" = '{"7":16}' ] \
    || fail "retry 7 --usd 50, with an archive file that cannot be read, did not refuse as not known, or changed the raise: $out"
}

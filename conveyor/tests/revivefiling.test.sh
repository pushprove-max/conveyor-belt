#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a landed card whose process was gone before it filed its follow-ups (revivefiling(), lib/gonewt.sh):
# each follow-up card with no GitHub issue that it filed is withdrawn before its filing ends. (Its issues: revive.test.sh.)
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/revive.sh"

# landedgone <card> <findings>...: card <card> of #7 landed, its filing open, its process gone; its review has <findings>.
landedgone() {
  local ended c=$1; shift
  setup "[$(issue 7 2026-01-01)]"
  sleep 0 & ended=$!; wait $ended # sleep: a stand-in for the card's process, ended
  gonecard "$c" 7 $ended "$(date)" land
  jq -cn --arg c "$c" '{card: $c, issue: 7, time: "2026-01-01T00:01:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "abc1234", reason: "", step: "landed", filing: true}' >> "$ST/cards.jsonl"
  mkdir -p "$T/$CASE/cards"; printf '%s\n' "$@" 'VERDICT: NO-GO' > "$T/$CASE/cards/$c.review"
}

# Review finding E2. Bug it catches: at the follow-up depth cap with rules.followupissues off, capheals() filed a P1
# finding of landed card c as a card with no GitHub issue (healscap() prints its card id) and kept the id in memory
# alone; the process stopped before its filed line (here record() ends the shell), so revivefiling() found nothing to
# withdraw, blocked c, and the follow-up card stayed queued. capheals() now notes the id in <card>.fucards as well.
t_revivefilingcapcard() {
  local c=c20260101T000000-t-7
  landedgone $c '[P1] a.txt:1 wrong word'
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'tcadd "" "wrong word" "[P1] a.txt:1 wrong word" held "Follow-up of #7" > "$STUB/cid" || exit 8
    healscap() { cat "$STUB/cid"; }; record() { exit 7; }
    echo "[P1] a.txt:1 wrong word" | capheals '"$c"' 7 "{}"'
  [ "$RC" = 7 ] && [ -s "$STUB/cid" ] || fail "the follow-up card could not be added, or capheals() did not reach its filed line (exit $RC): $(cat "$T/$CASE/run.out")"
  fx_in 'revivefiling ""'
  [ "$RC" = 0 ] && [ "$(st "select(.card == \"$c\" and .step == \"blocked\") | .filing")" = true ] \
    && jq -e --arg i "$(cat "$STUB/cid")" '.cards | all(.id != $i)' "$ST/testactions/cards.json" > /dev/null \
    || fail "revivefiling did not withdraw the card $(cat "$STUB/cid"), which capheals() filed before the process stopped (exit $RC): $(st "select(.card == \"$c\")") $(cat "$ST/testactions/cards.json" "$T/$CASE/run.out")"
}

# Review finding E3. Bug it catches: tcdrop() returned 0 when its write of the record failed (here <record>.new is a
# folder), so unfile() counted the follow-up card withdrawn, removed <card>.fucards, and revivefiling() ended the
# filing with the card still queued. Now the card stays as it was and its .fucards line is kept for the next try.
t_revivefilingdropfail() {
  local c=c20260101T000000-t-7 id
  landedgone $c '[P2] a.txt:1 wrong word'
  fx_in 'tcadd "" "wrong word" "[P2] a.txt:1 wrong word" held "Follow-up of #7"'; id=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ -n "$id" ] || fail "the follow-up card could not be added (exit $RC): $id"
  printf '%s\t[P2] a.txt:1 wrong word\n' "$id" > "$T/$CASE/cards/$c.fucards"; mkdir "$ST/testactions/cards.json.new"
  fx_in 'revivefiling ""'
  [ "$RC" = 0 ] && [ -z "$(st "select(.card == \"$c\" and .step == \"blocked\")")" ] && [ "$(cat "$T/$CASE/cards/$c.fucards" 2>&1)" = "$id"$'\t[P2] a.txt:1 wrong word' ] \
    && jq -e --arg i "$id" 'any(.cards[]; .id == $i)' "$ST/testactions/cards.json" > /dev/null \
    || fail "revivefiling ended the filing of $c though its card $id could not be taken out of the record (exit $RC): $(st "select(.card == \"$c\")") $(cat "$T/$CASE/cards/$c.fucards" 2>&1) $(cat "$T/$CASE/run.out")"
  rmdir "$ST/testactions/cards.json.new"
}

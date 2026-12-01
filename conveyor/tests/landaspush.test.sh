#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the push of Land as pr checks the remote's LANDING before the pull request step (lib/push.sh pushone,
# landingat): a git push that exits 0 but did not move LANDING where the pull request is opened from is a push
# failure that names both commits, with no pull request call, and the push stays owed. Its cases call la_prstub(),
# la_land(), la_eng() and la_prset(), from helpers/landas.sh, which this file sources.
# .conveyor/test-links.json links landas.test.sh to this file, so a change to those helpers runs these cases too.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"

# Card 1 lands and is pushed with Land as pr (LANDING at its commit, #7 opened), then #7 is merged on GitHub, so the
# next push opens a new pull request, as in the field report. With <pushurl>, origin's pushurl is a second bare
# repository: git push exits 0 and origin does not change. Card 2 then lands. Sets LP1 and LP2, the two cards' commits.
lp_two() { # [pushurl]
  setup "[$(issue 1 2026-01-01),$(issue 2 2026-01-01)]"; la_prstub
  tune '.push.landAs = "pr"'
  la_land 1; la_eng push c1 1 > /dev/null 2>&1 || fail "the push of card 1 failed"
  LP1=$(git -C "$R" rev-parse HEAD)
  [ "$(git -C "$T/$CASE/origin" rev-parse refs/heads/conveyor/landing)" = "$LP1" ] || fail "card 1's push did not reach conveyor/landing"
  la_prset 7 MERGED; rm -f "$STUB/pr-calls"
  [ -z "${1:-}" ] || { git init -q --bare "$T/$CASE/other" && git -C "$R" config remote.origin.pushurl "$T/$CASE/other"; } || fail "the pushurl could not be set"
  la_land 2; LP2=$(git -C "$R" rev-parse HEAD)
}
# The pull request calls that open or update one, since lp_two.
lp_prwrites() { grep -E '^pr (create|edit)' "$STUB/pr-calls" 2>/dev/null; }

# Issue 2009. Bug it catches: git push exited 0 while origin's conveyor/landing stayed at card 1's commit (a pushurl
# sent the push elsewhere), and the push said "the commit is on origin/conveyor/landing" and asked GitHub for a pull
# request, which failed with "No commits between"; the failure row had no log.
t_landaspushurl() {
  local row
  lp_two pushurl
  ! la_eng push c2 2 > /dev/null 2>&1 || fail "the push of card 2 passed though origin's conveyor/landing did not move"
  [ "$(git -C "$T/$CASE/origin" rev-parse refs/heads/conveyor/landing)" = "$LP1" ] || fail "origin's conveyor/landing moved"
  [ -z "$(lp_prwrites)" ] || fail "a pull request call was made after a push that did not reach conveyor/landing: $(lp_prwrites)"
  row=$(jq -c 'select(.card == "c2" and .step == "push")' "$ST/cards.jsonl" | tail -n 1)
  jq -e --arg a "${LP1:0:7}" --arg b "${LP2:0:7}" '.result == "fail" and .kind == "transport" and (.reason | contains("is at \($a), not \($b)")) and (.log | type == "string")' <<<"$row" > /dev/null \
    || fail "card 2's push failure does not name both commits or has no log: $row"
  ! jq -e 'select(.card == "c2" and .step == "pushed")' "$ST/cards.jsonl" > /dev/null || fail "card 2 has a pushed row"
  [ "$(la_eng fullowed "$LP2")" = "c2 2" ] || fail "card 2's push is not owed still: $(la_eng fullowed "$LP2")"
}
# Issue 2009. Bug it catches: a first push sent elsewhere by a pushurl, so origin has no conveyor/landing at all,
# taken as reaching it (or as at a stale local copy of it) and sent on to the pull request step.
t_landaspushnone() {
  local row
  setup "[$(issue 1 2026-01-01)]"; la_prstub; tune '.push.landAs = "pr"'
  git init -q --bare "$T/$CASE/other" && git -C "$R" config remote.origin.pushurl "$T/$CASE/other" || fail "the pushurl could not be set"
  la_land 1
  ! la_eng push c1 1 > /dev/null 2>&1 || fail "the push passed though origin has no conveyor/landing"
  [ ! -e "$STUB/pr-calls" ] || fail "the pull request step ran: $(cat "$STUB/pr-calls")"
  row=$(jq -c 'select(.card == "c1" and .step == "push")' "$ST/cards.jsonl" | tail -n 1)
  jq -e '.result == "fail" and (.reason | test("^could not read origin/conveyor/landing after the push: .*conveyor/landing")) and (.log | type == "string")' <<<"$row" > /dev/null \
    || fail "the push failure does not say origin's conveyor/landing could not be read, with git's error: $row"
}
# Issue 2009. Bug it catches: push-now reached the same false "the commit is on" line, and the last push result the
# Board and foreman status show did not say the push missed conveyor/landing.
t_landaspushnow() {
  local h
  lp_two pushurl
  loop push-now > /dev/null || fail "push-now did not start"
  # push-now's push runs in the background by design: its end is seen only in the push result it writes.
  wait_until '[ "$(jq -r .by "$ST/pushlast" 2>/dev/null)" = now ]' 'cat "$ST/pushnow.log"' || fail "push-now's push did not end"
  [ "$(git -C "$T/$CASE/origin" rev-parse refs/heads/conveyor/landing)" = "$LP1" ] || fail "origin's conveyor/landing moved"
  [ -z "$(lp_prwrites)" ] || fail "push-now made a pull request call after a push that did not reach conveyor/landing: $(lp_prwrites)"
  h=$(loop health)
  jq -e --arg s "$LP2" --arg a "${LP1:0:7}" --arg b "${LP2:0:7}" '.pushLast as $l | .pushError as $e | $l.started and ($l.ok | not) and $l.sha == $s
    and $e.sha == $s and ($e.reason | contains("is at \($a), not \($b)")) and $e.log == $l.log' <<<"$h" > /dev/null \
    || fail "the last push result is not push-now's failure naming both commits: $(jq -c '[.pushLast, .pushError]' <<<"$h")"
}
# Issue 2009. Bug it catches: the check refusing a push that did reach conveyor/landing, so no pull request is opened.
t_landaspushreach() {
  lp_two
  la_eng push c2 2 > /dev/null 2>&1 || fail "the push of card 2 failed: $(tail -n 1 "$ST/cards.jsonl")"
  [ "$(git -C "$T/$CASE/origin" rev-parse refs/heads/conveyor/landing)" = "$LP2" ] || fail "card 2's push did not reach conveyor/landing"
  [ "$(lp_prwrites | cut -d' ' -f1-2)" = "pr create" ] || fail "the pull request was not opened: $(cat "$STUB/pr-calls" 2>/dev/null)"
  jq -e 'select(.card == "c2" and .step == "pushed" and .pr == 8)' "$ST/cards.jsonl" > /dev/null || fail "card 2 has no pushed row into #8"
}
# Issue 2009. Bug it catches: the failure row of a pull request step that fails after the push reached conveyor/landing
# had no log field, unlike the other push failure rows, so a reader could not tie it to its push log.
t_landaspushprfail() {
  local row
  lp_two
  echo '{' > "$STUB/pr.9" # a pull request list gh cannot give: the pull request step fails
  ! la_eng push c2 2 > /dev/null 2>&1 || fail "the push of card 2 passed though the pull request step failed"
  [ "$(git -C "$T/$CASE/origin" rev-parse refs/heads/conveyor/landing)" = "$LP2" ] || fail "card 2's push did not reach conveyor/landing"
  row=$(jq -c 'select(.card == "c2" and .step == "push")' "$ST/cards.jsonl" | tail -n 1)
  jq -e '.result == "fail" and (.reason | startswith("the commit is on origin/conveyor/landing, but ")) and (.log | type == "string" and endswith(".log"))' <<<"$row" > /dev/null \
    || fail "the pull request step's failure row has no log, or lost its text: $row"
}

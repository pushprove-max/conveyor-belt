#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: health's longWait list (health(), lib/views.sh, and the snapshot's port of it, waitlong() in
# pylib/snapshot/stuck.py) and the Foreman's needs-you item for it (PROBLEMS, pylib/foreman/watch_jq.py).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh" # cardrecline()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/needsrows.sh" # needsrows()
lwlive() { # <card> <holder> <wait began> <seconds waited before> <cards waited on, json>: its live record in its build step
  mkdir -p "$T/$CASE/cards" && jq -cn --arg h "$2" --arg at "$3" --arg now "$LWNOW" --argjson b "$4" --argjson bh "$5" \
    '{step: "build", at: $at, last: $now, turns: 0, waits: {on: $h, paths: ["a.txt"]}, waited: {before: $b, behind: $bh}}' > "$T/$CASE/cards/$1.live" \
    || fail "the live record of $1 could not be written"
}

# Bug (issue 3152) it catches: a card that waited its turn on live cards for more than waitLimitMin minutes in all was
# put in health's stuck list, so the Foreman's watcher and `foreman status` said "<card> is stuck: it has waited on
# other cards ...", though issue 1802 says a card that waits on another card is never stuck. Card #1 has waited 31
# minutes in all (10 before, 21 now) on #2 and #3, both open, with waitLimitMin 30: `conveyor.sh health` and the
# snapshot (its Python port) list it in longWait and not in stuck, and the Foreman's needs-you item for it is a wait
# (kind waiting, key longwait:<card>) with no word "stuck", its text the card's name and ID first. Card #4 has waited as
# long on #5, whose process is gone: it stays in stuck, its item names the wait on #5, and it is not in longWait. Card
# #6 has waited 29 minutes before and 2 now on #7, whose process just died: the bug that put it in longWait, as the
# check for a gone holder asks for STUCK seconds on the current wait, is caught here; it is in stuck. CONVEYOR_NOW
# holds the clock, so the minutes are 31 exactly.
t_longwait() {
  setup '[]'
  local now c1=c20261209T000000-r-1 c2=c20261209T000000-r-2 c3=c20261209T000000-r-3 c4=c20261209T000000-r-4 c5=c20261209T000000-r-5
  local c6=c20261209T000000-r-6 c7=c20261209T000000-r-7 c h s n rows row LWNOW
  tune '.tunables.waitLimitMin = 30'
  n=$(date +%s); now=$(jq -rn --argjson n "$n" '$n | todate'); LWNOW=$now
  for c in "$c1" "$c2" "$c3" "$c4" "$c5" "$c6" "$c7"; do
    # A name for #1, so its item's text shows the name and the card ID (who), not the issue alone (ref).
    s='{}'; [ "$c" != "$c1" ] || s='{"noIssue": "Tidy the docs"}'
    cardrecline "$c" "${c##*-}" picked "$now" "$s"; cardrecline "$c" "${c##*-}" start "$now" '{"of": "build"}'
  done
  for c in "$c5" "$c7"; do
    cardrecline "$c" "${c##*-}" worktree "$now" '{"pid": 999999999, "started": "Thu Jan  1 00:00:00 1970"}'
  done
  lwlive "$c1" "$c3" "$(jq -rn --argjson n "$n" '$n - 1260 | todate')" 600 "[\"$c2\", \"$c3\"]"
  lwlive "$c4" "$c5" "$(jq -rn --argjson n "$n" '$n - 1860 | todate')" 0 "[\"$c5\"]"
  lwlive "$c6" "$c7" "$(jq -rn --argjson n "$n" '$n - 120 | todate')" 1740 "[\"$c7\"]"
  # The lists as one line: the cards of stuck, then each longWait entry's card, waitedMin and the cards of waitedOn.
  local want="[[\"$c4\",\"$c5\",\"$c6\",\"$c7\"],[[\"$c1\",31,[\"$c2\",\"$c3\"]]]]"
  local view='[([.stuck[].card] | sort), [.longWait[] | [.card, .waitedMin, [.waitedOn[].card]]]]'
  h=$(CONVEYOR_NOW=$n loop health) && s=$(jq -c "$view" <<<"$h") || fail "conveyor.sh health failed: $h"
  [ "$s" = "$want" ] || fail "conveyor.sh health's [stuck cards, longWait]: $s, not $want"
  CONVEYOR_NOW=$n loop snapshot --fresh > "$T/$CASE/snap.json" && s=$(jq -c ".health | $view" "$T/$CASE/snap.json") \
    || fail "the snapshot failed: $(cat "$T/$CASE/snap.json")"
  [ "$s" = "$want" ] || fail "the snapshot's health [stuck cards, longWait]: $s, not $want"
  # The Foreman's needs-you rows of that snapshot, as its watcher and `foreman status` make them: key TAB kind TAB
  # issues TAB text.
  rows=$(needsrows "$T/$CASE/snap.json" "$n") || fail "the Foreman's problems did not read the snapshot: $rows"
  row=$(grep -F "$c1" <<<"$rows")
  [[ $row == "longwait:$c1"$'\t'"waiting"$'\t'"Tidy the docs"$'\t'"Tidy the docs (card $c1) has waited 31 minutes on #2, #3" ]] \
    && [[ $row != *stuck* ]] \
    || fail "the Foreman's needs-you row of $c1 (longWait, 31 minutes on #2 and #3) is not the wait item: $row; all rows: $rows"
  # #4's stuck item names the card it waits on and its wait, not "no new step and no output".
  row=$(grep -F "stuck:$c4" <<<"$rows")
  [[ $row == *"#4 is stuck: it waits on #5, which is gone, since "*"; it has waited 31 minutes in all on #5" ]] \
    || fail "the Foreman's stuck row of $c4 (a wait on #5, whose process is gone) does not name the wait: $row; all rows: $rows"
}

# Bug (self-heals list) it catches: the Python snapshot port (pylib/snapshot/stuck.py, healthrun.py) never attached
# alive ({pid, shut}) to longWait or stuck entries whose card process is alive, unlike `conveyor.sh health`. Here c1
# (longWait in build: shut true), c8 (longWait in land: shut false) and c4 (stuck on gone c5, in build: shut true) all
# have a live worktree PID: `conveyor.sh health` and `snapshot --fresh` must give the same alive.pid and alive.shut.
t_longwaitalive() {
  setup '[]'
  local now c1=c20261209T000000-r-1 c2=c20261209T000000-r-2 c4=c20261209T000000-r-4 c5=c20261209T000000-r-5 c8=c20261209T000000-r-8
  local n LWNOW p st h s want view
  tune '.tunables.waitLimitMin = 30'
  n=$(date +%s); now=$(jq -rn --argjson n "$n" '$n | todate'); LWNOW=$now
  sleep 60 & p=$! # sleep: live stand-in process for the open cards' worktree PIDs
  st=$(p_started "$p") || { kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; fail "p_started failed for $p"; }
  for c in "$c1" "$c2" "$c4" "$c5" "$c8"; do
    cardrecline "$c" "${c##*-}" picked "$now" '{}'
  done
  for c in "$c1" "$c4" "$c8"; do
    cardrecline "$c" "${c##*-}" worktree "$now" "$(jq -cn --argjson p "$p" --arg s "$st" '{pid: $p, started: $s}')"
  done
  cardrecline "$c5" 5 worktree "$now" '{"pid": 999999999, "started": "Thu Jan  1 00:00:00 1970"}'
  for c in "$c1" "$c2" "$c4" "$c5"; do
    cardrecline "$c" "${c##*-}" start "$now" '{"of": "build"}'
  done
  cardrecline "$c8" 8 start "$now" '{"of": "land"}'
  lwlive "$c1" "$c2" "$(jq -rn --argjson n "$n" '$n - 1860 | todate')" 0 "[\"$c2\"]"
  lwlive "$c4" "$c5" "$(jq -rn --argjson n "$n" '$n - 1860 | todate')" 0 "[\"$c5\"]"
  jq -cn --arg h "$c2" --arg at "$(jq -rn --argjson n "$n" '$n - 1860 | todate')" --arg now "$LWNOW" \
    '{step: "land", at: $at, last: $now, turns: 0, waits: {on: $h, paths: ["a.txt"]}, waited: {before: 0, behind: [$h]}}' > "$T/$CASE/cards/$c8.live"
  view='[([.longWait[] | {card, alive}] | sort_by(.card)), ([.stuck[] | select(.card == "'"$c4"'") | {card, alive}])]'
  want=$(jq -cn --argjson p "$p" --arg c1 "$c1" --arg c4 "$c4" --arg c8 "$c8" \
    '[[{card: $c1, alive: {pid: $p, shut: true}}, {card: $c8, alive: {pid: $p, shut: false}}], [{card: $c4, alive: {pid: $p, shut: true}}]]')
  h=$(CONVEYOR_NOW=$n loop health | jq -c "$view")
  s=$(CONVEYOR_NOW=$n loop snapshot --fresh | jq -c ".health | $view")
  kill "$p" 2>/dev/null; wait "$p" 2>/dev/null || :
  [ "$h" = "$want" ] || fail "conveyor.sh health alive on longWait/stuck: $h, not $want"
  [ "$s" = "$want" ] || fail "snapshot --fresh dropped or mismatched alive on longWait/stuck: $s, not $want"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 180
# Engine cases: the daily dollar limit, the rule dayusd (`control rules dayusd=<dollars|off>`, lib/control.sh): with
# today's spend (dayspent(), lib/records.sh) at 90% or more of it, state() says "paused by daily limit" and the pick
# starts no card (daywhy()). The step lines are records.test.sh's usdline, which the runner loads beside this file.
# The clock is pinned: now is DAYNOW (CONVEYOR_NOW), 07:00 on 2026-11-30 in DAYTZ, a zone 5 hours behind UTC with no
# summer time, so a line of 04:30 UTC that day ended the day before on the machine's clock.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/records.sh"

DAYNOW=1796040000 DAYTZ=EST5 # 2026-11-30T12:00:00Z; EST5: 5 hours behind UTC, no summer time
dayline() { # <card> <issue> <dollars> <time> [<records file>]: a build line (usdline) that cost <dollars> and ended at <time>
  rm -f "$T/$CASE/day.line"; usdline "$1" "$2" build "$3" "$T/$CASE/day.line"
  jq -c --arg t "$4" '.time = $t' "$T/$CASE/day.line" >> "${5:-$ST/cards.jsonl}" || fail "the step line of $1 could not be written"
}
# The loop's state and one pick, on the pinned clock: run.out holds "state: <state>" and "pick: <what it started>".
daypick() { CONVEYOR_NOW=$DAYNOW TZ=$DAYTZ fx_in 'echo "state: $(state "$(ctl)" "")"; p=$(locked pick "" "" "$(asked)") && echo "pick: $p"'; }

# D1. Bugs: today's spend at 90% of dayusd ($9.00 of $10) still starts an issue, a review follow-up or a split part, or
# the state and health do not say why; $8.99, under 90%, pauses the pick; the limit off still holds the queue.
t_dayusdpick() {
  setup "[$(issue 5 2026-01-01)]"; mkdir -p "$ST/testactions"
  jq -cn '{cards: [
    {title: "Follow-up one", body: "Fix a.", label: "Review follow-up of #4", labels: ["conveyor-followup"], time: "2026-11-01T00:00:00Z", id: "c20261101T000000-main-0", card: null},
    {title: "Follow-up two", body: "Fix b.", label: "Review follow-up of #4", labels: ["conveyor-followup"], time: "2026-11-01T00:00:01Z", id: "c20261101T000001-main-0", card: null},
    {title: "Part one", body: "Do a.", label: "Split part of #7", parent: 7, time: "2026-11-01T00:00:02Z", id: "c20261101T000002-main-0", card: null}]}' > "$ST/testactions/cards.json"
  loop control rules dayusd=10 >/dev/null || fail "dayusd=10 was refused"
  dayline c20261130T100000-main-3 3 8.99 2026-11-30T11:00:00Z
  daypick
  [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' 'state: running' 'pick: c20261101T000000-main-0 0 false')" ] \
    || fail "with \$8.99 spent today of dayusd 10, the state is not running or the pick did not start the first follow-up: $(cat "$T/$CASE/run.out")"
  # Bug: the spend was rounded to the cent before it was held against 90%, so $8.996 paused picks at 89.96%.
  dayline c20261130T100001-main-3 3 0.006 2026-11-30T11:20:00Z
  CONVEYOR_NOW=$DAYNOW TZ=$DAYTZ fx_in 'state "$(ctl)" ""'
  [ "$(cat "$T/$CASE/run.out")" = running ] || fail "with \$8.996 spent today of dayusd 10, under 90%, the state is not running: $(cat "$T/$CASE/run.out")"
  dayline c20261130T100002-main-3 3 0.004 2026-11-30T11:30:00Z
  daypick
  [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' 'state: paused by daily limit' 'pick: ')" ] && [ "$(st 'select(.step == "picked") | .card' | wc -l)" = 1 ] \
    || fail "with \$9.00 spent today of dayusd 10 and a follow-up, a split part and issue #5 queued, the state is not paused or a card was picked: $(cat "$T/$CASE/run.out") $(st 'select(.step == "picked") | .card')"
  h=$(CONVEYOR_NOW=$DAYNOW TZ=$DAYTZ loop health | jq -c '[.state, .reason]')
  [ "$h" = "[\"paused by daily limit\",\"today's spend \$9 is 90% or more of the \$10 daily limit\"]" ] || fail "health with \$9.00 spent today of dayusd 10: $h"
  # Bug: the snapshot reads its own copy of the records (lib/snapshot.sh); a spend read as 0 there shows it running.
  h=$(CONVEYOR_NOW=$DAYNOW TZ=$DAYTZ loop snapshot --fresh | jq -c '[.health.state, .health.reason]')
  [ "$h" = "[\"paused by daily limit\",\"today's spend \$9 is 90% or more of the \$10 daily limit\"]" ] || fail "the snapshot's health with \$9.00 spent today of dayusd 10: $h"
  # The limit off: the same queue starts its next card, so the pause above held cards that were there to pick.
  loop control rules dayusd=off >/dev/null || fail "dayusd=off was refused"
  daypick
  [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' 'state: running' 'pick: c20261101T000001-main-0 0 false')" ] \
    || fail "with dayusd off, the state is not running or the next follow-up was not picked: $(cat "$T/$CASE/run.out")"
  # Bug: a dry pick of another folder read the live records' spend ($9.00 here, so paused), not its folder's ($0).
  loop control rules dayusd=10 >/dev/null || fail "dayusd=10 was refused"
  mkdir -p "$STUB/dry"; cp "$ST/control.json" "$STUB/dry/control.json"; echo "[$(issue 5 2026-01-01)]" > "$STUB/dry/issues.json"
  out=$(CONVEYOR_NOW=$DAYNOW TZ=$DAYTZ loop pick --dry --issues "$STUB/dry/issues.json" --state "$STUB/dry" 2>&1)
  [ "$out" = 5 ] || fail "a dry pick of a folder with no spend today and dayusd 10, beside live records with \$9.00, did not pick #5: $out"
  # Bug: a dry pick counts no spend of its folder's own records, its card records and its retried cards' lines alike.
  dayline c20261130T090000-main-6 6 5 2026-11-30T11:00:00Z "$STUB/dry/cards.jsonl"
  dayline c20261130T090001-main-6 6 4 2026-11-30T11:10:00Z "$STUB/dry/retried.jsonl"
  out=$(CONVEYOR_NOW=$DAYNOW TZ=$DAYTZ loop pick --dry --issues "$STUB/dry/issues.json" --state "$STUB/dry" 2>&1)
  [ -z "$out" ] || fail "a dry pick of a folder with \$5 in its card records and \$4 in its retried lines today, of dayusd 10, picked: $out"
}

# D2. Bug: the daily limit, reached while a card is in flight, stops that card: its fix session after a NO-GO review
# does not start, or the card does not land. Its build session writes a $9.50 step line of another card of today, so
# the limit of $10 is reached between its build and its fix. card() runs it (rulecard), on the pinned clock.
t_dayusdflight() {
  setup "[$(issue 5 2026-01-01)]"
  printf '%s\n' $'[P1] a.txt:1 wrong word\nUSER-VISIBLE: no\nVERDICT: NO-GO' > "$STUB/review.1"; echo "$GO" > "$STUB/review.2"
  loop control rules dayusd=10 >/dev/null || fail "dayusd=10 was refused"
  dayline c20261130T100000-main-3 3 9.5 2026-11-30T11:00:00Z "$STUB/dayline"
  echo 'echo two >> a.txt; [ ! -e "$STUB/dayline" ] || { cat "$STUB/dayline" >> "$ST/cards.jsonl" && rm "$STUB/dayline"; }' > "$STUB/build"
  CONVEYOR_NOW=$DAYNOW TZ=$DAYTZ rulecard 5
  [ "$(st 'select(.issue == 5 and (.step | IN("build", "fix", "landed"))) | .step' | tr '\n' ' ')" = "build fix landed " ] \
    || fail "the card of #5 in flight when the daily limit was reached did not run its fix session and land: $(st 'select(.issue == 5) | "\(.step) \(.reason)"' | tr '\n' ,) $(tail -n 5 "$T/$CASE/run.out")"
  CONVEYOR_NOW=$DAYNOW TZ=$DAYTZ fx_in 'state "$(ctl)" ""'
  [ "$(cat "$T/$CASE/run.out")" = 'paused by daily limit' ] || fail "the \$9.50 step line did not reach the daily limit, so the case proves nothing: $(cat "$T/$CASE/run.out")"
}

# D3. Bugs: a step that ended before the local midnight counts toward today (a line of 23:30 the day before, which is
# the same UTC day); a retried card's line is left out, another project's is counted, or a step with no price makes
# the total unknown or is passed with no word in the loop's log; no lines read as a spend that is not 0; the spend is
# read with the limit off, or before a pause, a stop or the guard.
t_dayusdday() {
  setup '[]'
  CONVEYOR_NOW=$DAYNOW TZ=$DAYTZ fx_in 'dayspent'
  [ "$(cat "$T/$CASE/run.out")" = '{"usd":0,"unpriced":0}' ] || fail "with no step lines, today's spend is not 0: $(cat "$T/$CASE/run.out")"
  dayline c20261129T230000-main-3 3 5 2026-11-30T04:30:00Z # 23:30 on 11-29, the machine's clock
  dayline c20261130T003000-main-3 3 3 2026-11-30T05:30:00Z # 00:30 today
  dayline c20261130T060000-main-4 4 1 2026-11-30T11:00:00Z "$ST/retried.jsonl"
  USDREPO=other dayline c20261130T060000-other-5 5 50 2026-11-30T11:00:00Z
  USDMODEL=no-such-model dayline c20261130T060000-main-6 6 7 2026-11-30T11:00:00Z
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  CONVEYOR_NOW=$DAYNOW TZ=$DAYTZ fx_in 'dayspent; daywhy "{\"rules\":{\"dayusd\":4}}"; echo "rc $?"; daywhy "{\"rules\":{\"dayusd\":5}}"; echo "rc $?"
    dayspent() { echo read >> "$T/$CASE/dayread"; }
    state "{\"mode\":\"run\",\"guard\":null,\"rules\":{\"dayusd\":0}}" "" ""; state "{\"mode\":\"pause\",\"guard\":null,\"rules\":{\"dayusd\":4}}" "" ""
    state "{\"mode\":\"stop\",\"guard\":null,\"rules\":{\"dayusd\":4}}" "" ""; state "{\"mode\":\"run\",\"guard\":50,\"rules\":{\"dayusd\":4}}" 60 ""'
  [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' '{"usd":4,"unpriced":1}' \
    "today's spend \$4 is 90% or more of the \$4 daily limit" 'rc 0' 'rc 1' running paused stopped 'paused by guard')" ] \
    || fail "today's spend of \$3 (00:30), \$1 retried and one unpriced step, with \$5 at 23:30 the day before and \$50 of another project: $(cat "$T/$CASE/run.out")"
  # Bug: the spend was read with the limit off, or after a pause, a stop or the guard decided (the stub above counts each read).
  [ ! -e "$T/$CASE/dayread" ] || fail "today's spend was read by a state with the limit off, paused, stopped or paused by guard: $(wc -l < "$T/$CASE/dayread") reads"
  # Bug: the loop's own turn (turnopen(), lib/run.sh) does not say once in the log that a step of today has no price.
  loop control rules dayusd=4 >/dev/null || fail "dayusd=4 was refused"
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  CONVEYOR_NOW=$DAYNOW TZ=$DAYTZ fx_in 'serve= nopack=1 IDLE=0 atried=-1000000 asker= pusher= taker= fixer= rtried=0 ttook=0 htold= mhold= told= lim=
    turnopen; wait; echo "now: $now"'
  [ "$(grep -c 'conveyor: 1 step of today has no price: the daily dollar limit counts only the priced ones' "$T/$CASE/run.out")" = 1 ] && grep -qx 'now: paused by daily limit' "$T/$CASE/run.out" \
    || fail "the loop's turn with dayusd 4, \$4 spent and one unpriced step did not note the unpriced step once and pause: $(cat "$T/$CASE/run.out")"
}

# D4. Bugs: `control rules dayusd=<n>` keeps another number, off is not kept as 0, or 0, 100001 or 1.5 is written or
# changes the record; a record with dayusd out of range is read; a record with none does not read 0 (off).
t_dayusdrule() {
  local -x CTL0; local v before out # CTL0: the defaults ctlcheck, taken from lib/control.sh below, reads
  CTL0=$(jq -c . "$SRC/lib/control-defaults.json")
  eval "$(sed -n '/^CARDIDRE=/p; /^LANEKINDS=/p; /^LANESMAX=/p; /^NOWMAX=/p; /^ctlcheck() {/,/^}/p' "$SRC/lib/control.sh")"
  [ "$(ctlcheck <<<'{}' | jq -c .rules.dayusd)" = 0 ] || fail "a record with no dayusd does not read 0: $(ctlcheck <<<'{}' | jq -c .rules)"
  for v in -1 100001 1.5 '"5"' null; do
    ! ctlcheck <<<"{\"rules\":{\"dayusd\":$v}}" >/dev/null || fail "the record {\"rules\":{\"dayusd\":$v}} was read, though $v is no whole number of dollars from 0 to 100000"
  done
  setup '[]'; C=$ST/control.json
  loop control rules dayusd=37 >/dev/null && [ "$(jq -c .rules.dayusd "$C")" = 37 ] || fail "control rules dayusd=37 did not keep 37: $(jq -c .rules "$C")"
  loop control rules dayusd=off >/dev/null && [ "$(jq -c .rules.dayusd "$C")" = 0 ] || fail "control rules dayusd=off did not keep 0: $(jq -c .rules "$C")"
  loop control rules dayusd=37 >/dev/null; before=$(cat "$C")
  for v in 0 100001 1.5; do
    out=$(loop control rules "dayusd=$v" 2>&1); [ $? = 2 ] && [ "$(cat "$C")" = "$before" ] || fail "control rules dayusd=$v was not refused with the record unchanged: $out $(jq -c .rules "$C")"
  done
}

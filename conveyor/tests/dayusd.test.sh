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
. "$(dirname "${BASH_SOURCE[0]}")/helpers/turnstarts.sh"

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

# The stub of the view day (pyview(), lib/records.sh) for fx_in: each read is a line of dayread, then the real view runs.
# shellcheck disable=SC2016 # expanded by fx_in's eval
DAYCOUNT='eval "dayview() $(declare -f pyview | tail -n +2)"; pyview() { [ "$1" != day ] || echo read >> "$T/$CASE/dayread"; dayview "$@"; }'
# The loop's turn (turnopen()) with run()'s variables of a turn that takes no job beside the cards.
DAYOPEN='serve= nopack=1 IDLE=0 atried=-1000000 asker= pusher= taker= fixer= rtried=0 ttook=0 htold= mhold= told= lim=; turnopen; wait; echo "now: $now"'
dayreads() { cat "$T/$CASE/dayread" 2>/dev/null | grep -c . || :; } # the reads the stub counted (0 for none)
# A turn with dayusd <dollars|off>, $1 spent, cap 3 and #1 in flight: turnopen() and its picks. With mid, its same-file
# check's command sets dayusd 10 as it runs.
dayturn() { # <dayusd> [mid]
  turnsetup "$(turnissues 'Change a() in a.sh' 'Change b() in b.sh' 'Change c() in c.sh')" 3
  [ -z "${2:-}" ] || export CONVEYOR_OVERLAP_CMD="cat > /dev/null; jq -c '.rules.dayusd = 10' '$ST/control.json' > '$ST/control.mid' && mv '$ST/control.mid' '$ST/control.json'; echo NONE"
  loop control rules "dayusd=$1" >/dev/null || fail "dayusd=$1 was refused"
  dayline c20261130T100000-main-9 9 1 2026-11-30T11:00:00Z
  CONVEYOR_NOW=$DAYNOW TZ=$DAYTZ turnrun "$DAYCOUNT; $DAYOPEN"
  grep -qx 'status 0' "$T/$CASE/run.out" && [ "$(started)" = "2 3 " ] \
    || fail "the turn with \$1 spent did not start #2 and #3: started $(started); $(cat "$T/$CASE/run.out")"
}

# Bug: each pick of a turn priced the day's steps again (state() in pick(), lib/pick.sh), though turnopen() (lib/run.sh)
# had just read them: the turn and its picks' plans read the spend once in all, and each of the two commits once more,
# under the records' lock (pick(), lib/pickplan.sh): 3 reads.
t_dayusdturn() {
  dayturn 10
  grep -qx 'now: running' "$T/$CASE/run.out" && [ "$(dayreads)" = 3 ] || fail "the turn with dayusd 10 and two picks read the day's spend $(dayreads) times, not once for the turn and once for each commit: $(cat "$T/$CASE/run.out")"
  # Bug: the turn read the spend before its state found the loop stopped, where no card can start.
  rm -f "$T/$CASE/dayread"; loop control stop >/dev/null || fail "control stop was refused"
  CONVEYOR_NOW=$DAYNOW TZ=$DAYTZ fx_in "$DAYCOUNT; $DAYOPEN"
  grep -qx 'now: stopped' "$T/$CASE/run.out" && [ "$(dayreads)" = 0 ] || fail "the stopped turn with dayusd 10 read the day's spend $(dayreads) times: $(cat "$T/$CASE/run.out")"
  # Bug: a reading in the turn's file was read again, or one that failed ("-") was read again or paused the pick; an
  # empty file is read once ($1 here), and the reading kept for the next call.
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  CONVEYOR_NOW=$DAYNOW TZ=$DAYTZ fx_in "$DAYCOUNT"'; f=$T/$CASE/day.turn
    echo "{\"usd\":9,\"unpriced\":0}" > "$f"; DAYSPENT=$f daywhy "{\"rules\":{\"dayusd\":10}}"; echo "rc $?"
    echo - > "$f"; DAYSPENT=$f dayspent; echo "rc $?"; DAYSPENT=$f daywhy "{\"rules\":{\"dayusd\":1}}"; echo "rc $?"
    : > "$f"; DAYSPENT=$f dayspent; DAYSPENT=$f dayspent; cat "$f"'
  [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' "today's spend \$9 is 90% or more of the \$10 daily limit" 'rc 0' 'rc 1' 'rc 1' '{"usd":1,"unpriced":0}' '{"usd":1,"unpriced":0}' '{"usd":1,"unpriced":0}')" ] && [ "$(dayreads)" = 1 ] \
    || fail "the turn's file with \$9 (dayusd 10), with - (\$1 spent, dayusd 1) and empty did not give \$9, fail, and \$1 read once and kept: $(dayreads) reads; $(cat "$T/$CASE/run.out")"
}
# Bug: with dayusd off as the turn began and set while its same-file check ran (the check's command sets it: the
# weak point between turnopen()'s read of the record and the picks'), each plan read the spend again: the plans read it
# once, and each of the two commits once more (pick(), lib/pickplan.sh): 3 reads.
t_dayusdmidturn() {
  dayturn off mid
  [ "$(jq -c .rules.dayusd "$ST/control.json")" = 10 ] && [ "$(dayreads)" = 3 ] \
    || fail "the turn whose same-file check set dayusd 10 read the day's spend $(dayreads) times, not once for the plans and once for each commit: $(jq -c .rules "$ST/control.json"); $(cat "$T/$CASE/run.out")"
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

# The all-projects daily dollar limit, the host file's dayUsd (machinedaywhy(), lib/records.sh): the sum of each
# record's day file (<STATE>.day, which its loop writes each turn), held against 90% of it.
dayfile() { printf '{"usd":%s,"unpriced":0}\n' "$2" > "$1/cards.jsonl.day" || fail "the day file in $1 could not be written"; } # <state folder> <dollars>
daytime() { python3 -c 'import os, sys; t = int(sys.argv[2]); os.utime(sys.argv[1], (t, t))' "$1/cards.jsonl.day" "$2" || fail "the day file's time could not be set"; } # <state folder> <epoch>
# D1. Bugs: two projects whose spend together is 90% of dayUsd ($9.10 of $10) still start new cards, as each is under
# its own limit, or health does not say why; $8.90 together pauses them; a record with no day file is not read fresh
# from its own records, or is priced with the reading project's pack, not its own; a record whose spend cannot be read
# stops the sum, or the loop's log does not name it; the host file's stateDir for its main, named there through a link,
# is not where that record's day file is read.
# shellcheck disable=SC2154 # P_alpha and P_beta are set by project(), with printf -v
t_dayusdmachine() {
  SH=$T/$CASE/shared; mkdir -p "$SH"; export XDG_CONFIG_HOME=$T/$CASE/config # the machine's folder is the case's own
  project alpha '[]'; project beta '[]'
  local A=$P_alpha B=$P_beta H=$XDG_CONFIG_HOME/conveyor/host.json p out
  mkdir -p "${H%/*}" && jq -n --arg a "$A" --arg b "$B" '{records: [{repo: "alpha", main: $a}, {repo: "beta", main: $b}], dayUsd: 10}' > "$H" \
    || fail "the host file could not be written"
  dayfile "$A/conveyor/state" 5; dayfile "$B/conveyor/state" 4.1
  for p in "$A" "$B"; do
    R=$p fx_in 'state "$(ctl)" ""'
    [ "$(cat "$T/$CASE/run.out")" = "paused by all-projects daily limit" ] || fail "with \$5.00 and \$4.10 spent of dayUsd 10, the state of $p is not paused: $(cat "$T/$CASE/run.out")"
  done
  out=$(R=$A loop health | jq -c '[.state, .reason]')
  [ "$out" = "[\"paused by all-projects daily limit\",\"today's spend of every project, \$9.10, is 90% or more of the \$10 all-projects daily limit\"]" ] \
    || fail "health with \$9.10 spent of dayUsd 10 does not give the state and its reason: $out"
  dayfile "$B/conveyor/state" 3.9; R=$A fx_in 'state "$(ctl)" ""'
  [ "$(cat "$T/$CASE/run.out")" = running ] || fail "with \$5.00 and \$3.90 spent of dayUsd 10, the state is not running: $(cat "$T/$CASE/run.out")"
  # beta's day file is gone: alpha reads beta's spend today ($4.10) from beta's own records, on a model only beta's pack
  # prices (alpha's pack leaves it unpriced, so $0 and running). alpha's day file is of the pinned clock's now.
  rm -f "$B/conveyor/state/cards.jsonl.day"; daytime "$A/conveyor/state" "$DAYNOW"
  R=$B tune '.prices = {"beta-model": {input: 0, output: 20, cacheRead: 0}}'
  R=$B ST=$B/conveyor/state USDREPO=beta USDMODEL=beta-model dayline c20261130T100000-beta-3 3 4.1 2026-11-30T11:00:00Z
  R=$A CONVEYOR_NOW=$DAYNOW TZ=$DAYTZ fx_in 'state "$(ctl)" ""'
  [ "$(cat "$T/$CASE/run.out")" = "paused by all-projects daily limit" ] || fail "beta's spend with no day file was not read from its records at its own pack's price: $(cat "$T/$CASE/run.out")"
  # A third record whose card records cannot be read (a folder in place of the file) counts as $0, and the loop's log names it.
  mkdir -p "$T/$CASE/gamma/conveyor/state/cards.jsonl" && jq --arg c "$T/$CASE/gamma" '.records += [{repo: "gamma", main: $c}]' "$H" > "$H.new" && mv "$H.new" "$H" \
    || fail "the host file could not be changed"
  R=$A CONVEYOR_NOW=$DAYNOW TZ=$DAYTZ fx_in 'DAYNOTE=1 state "$(ctl)" ""'
  [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' 'conveyor: the all-projects daily dollar limit counts gamma as $0: its spend today could not be read' 'paused by all-projects daily limit')" ] \
    || fail "a record whose spend cannot be read did not count as \$0 with its name in the log: $(cat "$T/$CASE/run.out")"
  # The host file names beta's main through a link, with a stateDir: beta's state folder is that stateDir, so its day
  # file there ($4.10) counts, not beta's own conveyor/state (its records emptied here, so a read there gives $0).
  ln -s "$B" "$T/$CASE/beta-link" && mkdir -p "$T/$CASE/beta-state" && : > "$B/conveyor/state/cards.jsonl" \
    && jq --arg l "$T/$CASE/beta-link" --arg s "$T/$CASE/beta-state" '.main = $l | .stateDir = $s | .records |= map(select(.repo != "gamma"))' "$H" > "$H.new" \
    && mv "$H.new" "$H" || fail "the host file could not be changed"
  dayfile "$T/$CASE/beta-state" 4.1; daytime "$T/$CASE/beta-state" "$DAYNOW"
  R=$A CONVEYOR_NOW=$DAYNOW TZ=$DAYTZ fx_in 'state "$(ctl)" ""'
  [ "$(cat "$T/$CASE/run.out")" = "paused by all-projects daily limit" ] \
    || fail "beta's day file in the stateDir of the host main named through a link was not read: $(cat "$T/$CASE/run.out")"
}
# D2. Bug: a day file its loop no longer writes (the loop stopped 20 minutes ago) holds the spend it read then, and the
# limit pauses (or runs) on that old figure. Here the old file says $9.50 and today's records $1: the state runs, and
# the same file written a minute ago pauses it. Bug: a day file written 6 minutes ago, at 23:55 the day before, holds
# yesterday's spend: at 00:01 it pauses the picks with no spend today. All times are of the pinned clock.
t_dayusdmachinestale() {
  export XDG_CONFIG_HOME=$T/$CASE/config # the machine's folder is the case's own
  setup '[]'; local H=$XDG_CONFIG_HOME/conveyor/host.json n0=$((DAYNOW - 7 * 3600 + 60)) # n0: 00:01 on 11-30 in DAYTZ
  mkdir -p "${H%/*}" && jq -n --arg m "$R" '{records: [{repo: "main", main: $m}], dayUsd: 10}' > "$H" || fail "the host file could not be written"
  dayline c20261130T100000-main-3 3 1 2026-11-30T11:00:00Z
  dayfile "$ST" 9.5; daytime "$ST" $((DAYNOW - 1200))
  CONVEYOR_NOW=$DAYNOW TZ=$DAYTZ fx_in 'state "$(ctl)" ""'
  [ "$(cat "$T/$CASE/run.out")" = running ] || fail "a day file 20 minutes old of \$9.50 was read in place of today's \$1 of the records: $(cat "$T/$CASE/run.out")"
  daytime "$ST" $((DAYNOW - 60)); CONVEYOR_NOW=$DAYNOW TZ=$DAYTZ fx_in 'state "$(ctl)" ""'
  [ "$(cat "$T/$CASE/run.out")" = "paused by all-projects daily limit" ] || fail "a day file of \$9.50 written a minute ago was not read: $(cat "$T/$CASE/run.out")"
  daytime "$ST" $((n0 - 360)); CONVEYOR_NOW=$n0 TZ=$DAYTZ fx_in 'state "$(ctl)" ""'
  [ "$(cat "$T/$CASE/run.out")" = running ] || fail "at 00:01, a day file of \$9.50 written at 23:55 the day before was read as today's spend: $(cat "$T/$CASE/run.out")"
}
# D3. Bugs: the all-projects limit can be set only by editing the host file by hand; off leaves the old limit; a value
# that is no whole number of dollars from 1 to 100000 is written; the write loses the host file's other keys.
t_dayusdmachineset() {
  export XDG_CONFIG_HOME=$T/$CASE/config # the machine's folder is the case's own
  setup '[]'; local H=$XDG_CONFIG_HOME/conveyor/host.json v out before
  mkdir -p "${H%/*}" && jq -n --arg m "$R" '{records: [{repo: "main", main: $m}]}' > "$H" || fail "the host file could not be written"
  loop machine daylimit 800 >/dev/null && [ "$(jq -c '[.dayUsd, (.records | length)]' "$H")" = '[800,1]' ] || fail "machine daylimit 800 did not keep 800 and the record: $(cat "$H")"
  loop machine daylimit off >/dev/null && [ "$(jq -c '[.dayUsd, (.records | length)]' "$H")" = '[0,1]' ] || fail "machine daylimit off did not keep 0 and the record: $(cat "$H")"
  # The machine settings health and the Board read (mhost(), lib/pick.sh). Bug it catches: the Board's machine head
  # and All projects panel told of a limit turned off, or not told of one that is on.
  fx_in 'mhost'; [ "$(cat "$T/$CASE/run.out")" = '' ] || fail "with the limit off, the machine settings name it: $(cat "$T/$CASE/run.out")"
  loop machine daylimit 800 >/dev/null; before=$(cat "$H")
  fx_in 'mhost'; [ "$(cat "$T/$CASE/run.out")" = '{"cap":null,"paused":false,"dayUsd":800}' ] || fail "with the limit at 800, the machine settings do not name it: $(cat "$T/$CASE/run.out")"
  for v in 0 100001 1.5 -5 ''; do
    out=$(loop machine daylimit "$v" 2>&1); [ $? = 2 ] && [ "$(cat "$H")" = "$before" ] || fail "machine daylimit '$v' was not refused with the host file unchanged: $out $(cat "$H")"
  done
}

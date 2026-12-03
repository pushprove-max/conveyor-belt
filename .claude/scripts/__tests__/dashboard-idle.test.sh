#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# dashboard.sh --loop's idle reader (idle) and its wait between two cycles (pause), by function: they are defined here
# from dashboard_service.sh itself (and the heartbeat, alive, from dashboard.sh), with sleep stubbed, so no case waits. Issue 2673: the Board cycle ran every 60 s on
# an empty belt; it now runs every 600 s while the live feed's idle.json says idle, at the next 60 s tick after the flag
# clears, and an idle.json older than 30 s (no feed writes it) reads as not idle.
set -euo pipefail
SOURCE=$(git rev-parse --show-toplevel)
. "$SOURCE/conveyor/lib/portable.sh"; p_tools
T=$(cd "$(mktemp -d "${TMPDIR:-/tmp}"/dashboard-idle-test.XXXXXX)" && pwd -P)
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
eval "$(sed -n '/^IDLE_FRESH=/p; /^IDLE_CYCLE=/p; /^idle() {/,/^}/p; /^pause() {/,/^}/p' "$SOURCE/.claude/scripts/dashboard_service.sh")"
declare -F idle pause >/dev/null || fail "dashboard_service.sh no longer defines idle and pause"
OUT=$T/out
mkdir -p "$OUT"
# The shapes dashboard_stream.py's idle_doc writes.
IDLE='{"idle":true,"since":"2027-01-15T08:05:00Z"}' AWAKE='{"idle":false,"since":"2027-01-15T08:06:00Z"}'

# idle: only a fresh flag of the feed's own shape that says idle. Bug caught: a feed that stopped left its last flag,
# and the cycle stayed at 600 s with nothing to wake it.
! idle || fail "idle_with_no_file_is_not_idle: with no $OUT/idle.json, idle said idle"
printf '%s\n' "$IDLE" > "$OUT/idle.json"
idle || fail "idle_reads_a_fresh_flag: given $IDLE, idle said not idle"
# The issue's 30 s, as fixed ages and not read from IDLE_FRESH, on a fixed clock (date stubbed) so the edge is exact:
# a cutoff of 29 s fails the 30 s check, and one of 31 s (or more) fails the 31 s check.
NOW=1800000000
date() { echo "$NOW"; }
touch -d "@$((NOW - 30))" "$OUT/idle.json"
idle || fail "idle_reads_a_flag_30_s_old: given $IDLE, 30 s old, idle said not idle"
touch -d "@$((NOW - 31))" "$OUT/idle.json"
! idle || fail "idle_drops_a_flag_31_s_old: given $IDLE, 31 s old, idle said idle"
unset -f date
# alive (dashboard.sh's heartbeat): idleSec is IDLE_CYCLE while idle, else null. Bug caught: the page showed Stale
# after 300 s on a healthy idle Board, as nothing told it the cycle had slowed to 600 s.
eval "$(sed -n '/^alive() {/,/^}/p' "$SOURCE/.claude/scripts/dashboard.sh")"
beat() { STREAM_FRESH=60 alive && sed -e 's/^window.DASH_ALIVE = //' -e 's/;$//' "$OUT/alive.js" | jq -c .idleSec; }
printf '%s\n' "$IDLE" > "$OUT/idle.json"
[ "$(beat)" = 600 ] || fail "alive_says_idleSec_while_idle: given $IDLE, alive.js was $(cat "$OUT/alive.js")"
printf '%s\n' "$AWAKE" > "$OUT/idle.json"
[ "$(beat)" = null ] || fail "alive_says_no_idleSec_when_awake: given $AWAKE, alive.js was $(cat "$OUT/alive.js")"
for f in "$AWAKE" '' 'not json' '[1]' '{"idle":"true","since":"x"}' '{"idle":true}' '{"idle":true,"since":null}' \
  '{"idle":true,"since":"x","more":1}' "$IDLE$IDLE"; do
  printf '%s' "$f" > "$OUT/idle.json"
  ! idle || fail "idle_refuses_any_other_flag: given '$f', idle said idle"
done

# pause: each stubbed 60 s sleep is a tick in $T/ticks; at tick CLEAR the feed clears the flag.
sleep() { echo "$1" >> "$T/ticks"; [ "$(wc -l < "$T/ticks")" -ne "$CLEAR" ] || printf '%s\n' "$AWAKE" > "$OUT/idle.json"; }
ticks() { : > "$T/ticks"; CLEAR=$1; pause; tr '\n' ' ' < "$T/ticks"; }
rm -f "$OUT/idle.json"
# Bug caught: a cycle slowed with no idle flag, so a card change on a busy belt waited 600 s.
[ "$(ticks 0)" = '60 ' ] || fail "pause_waits_60_s_when_not_idle: with no idle.json, the ticks were $(cat "$T/ticks")"
printf '%s\n' "$IDLE" > "$OUT/idle.json"
# Bug caught: the cycle kept its 60 s pace while idle (issue 2673).
[ "$(ticks 0)" = "$(printf '60 %.0s' {1..10})" ] || fail "pause_waits_600_s_while_idle: given $IDLE throughout, the ticks were $(cat "$T/ticks")"
printf '%s\n' "$IDLE" > "$OUT/idle.json"
# Bug caught: one 600 s sleep, so a card change after the flag cleared waited up to 600 s for the next cycle.
[ "$(ticks 3)" = '60 60 60 ' ] || fail "pause_ends_at_the_tick_after_the_flag_clears: given $IDLE cleared to $AWAKE at tick 3, the ticks were $(cat "$T/ticks")"
echo "PASS: dashboard-idle"

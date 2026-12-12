#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the usage guard's word while it holds back the picks (issue 1999). Bug: with the weekly reading at the
# guard (`control guard`), the loop picked no new card and said why nowhere: not in its log, not in health (so not in
# `foreman status`). guardhold() (lib/control.sh) gives the line; the loop log says it once as a hold starts and once as
# it ends (guardtell(), lib/control.sh, at each turn of the loop), and health gives it as guard.said while the hold stands.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/snapboth.sh"

. "$(dirname "${BASH_SOURCE[0]}")/helpers/reviewacct.sh"

# A busy second account pushed the first account's fresh high reading out of both guards' 400-line tail.
t_guardhistory() {
  local py
  reviewacctsetup '[]'
  jq -cn 'now | todate as $t | {time:$t, account:"first", pct:95},
    (range(450) | {time:$t, account:"second", pct:10})' > "$ST/limit.jsonl"
  fx_in 'c=$(ctl); guardread "$c" | jq -r .pct
    DRYPICK=1 guardread "$c" | jq -r .pct'
  py=$(PYTHONPATH="$SRC" python3 -S -c 'import sys, types
from pylib.snapshot import hostcli
f = types.SimpleNamespace(st=sys.argv[1], tun=lambda name: 1800)
print((hostcli.lastread(f, "first") or {}).get("pct"))' "$ST")
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = $'95\n95' ] && [ "$py" = 95 ] \
    || fail "first account after 450 other readings, expected 95 from store, dry pick and Python, got $(cat "$T/$CASE/run.out") and $py"
}

# Bugs: the loop log had no line naming the guard for a hold, or one at every turn of it, or one more each time the
# loop restarted (a restart on new code runs run() anew in a new process, turnrestart(), lib/run.sh). The log here is
# what real `run`s write, one turn each, so each turn is a loop of its own, as after a restart. One hold over five
# turns (a reading under the guard, at 62, at 70, at 70 with the guard raised to 60, then two under it) logs exactly one
# start line and one end line; a second hold that ends as the guard is turned off logs one of each too. The start line
# says picks resume once the guard is set above the reading, not once it is raised at all (a guard of 60 still holds).
t_guardlog() {
  local log='' turns='' g line
  reviewacctsetup "[$(issue 5 2026-01-01)]"
  export CONVEYOR_LIMIT_CMD='cat "$STUB/limit"'
  # The first hold crosses the trim threshold. A trim must keep that hold in the newest 1000 lines.
  jq -cn 'range(2000) | {}' > "$ST/guard-transitions.jsonl"
  loop control hold 5 >/dev/null && loop control guard 50 >/dev/null || fail "hold 5 and guard 50 were refused" # nothing to pick: each run is one turn
  for g in 40 62 upgrade 70 second guard=60 70 30 30 - 70 off; do
    case $g in
      # An empty pre-upgrade marker must not add a change or hide the next account switch.
      upgrade) : > "$ST/guardtold"; continue ;;
      -) log+=$'---\n'; continue ;;
      second) ctl account second >/dev/null || fail "could not switch accounts"; continue ;;
      guard=*) loop control guard "${g#guard=}" >/dev/null || fail "control guard ${g#guard=} was refused"; turns+=" $g"; continue ;;
      off) loop control guard off >/dev/null || fail "control guard off was refused" ;;
      *) jq -cn --argjson p "$g" '{seven_day:{utilization:$p, resets_at:
           (if $p == 62 then "2030-01-07T00:00:00Z" else "private prompt user@example.com /tmp/private" end)}}' > "$STUB/limit" ;;
    esac
    turns+=" $g"
    log+=$(loop run 2>&1 | grep 'usage guard')$'\n' # loop: the log is what run() writes at its turn; a call of guardtell() alone shows nothing of it
  done
  log=$(grep -v '^$' <<<"$log"); one=${log%%$'\n'---*} two=${log#*---$'\n'}
  line='conveyor: picks held by the usage guard: 62% of 50%; picks resume when the weekly reading falls under 50%, or the guard is set above 62% or turned off (conveyor.sh control guard, or Pause at the weekly Claude limit in Rules)'
  [ "$(sed -n 1p <<<"$one")" = "$line" ] && [ "$(wc -l <<<"$one")" = 2 ] \
    && [ "$(sed -n 2p <<<"$one")" = "conveyor: the usage guard no longer holds back the picks: the weekly reading is 30% of 60%" ] \
    || fail "runs at readings and guard changes$turns (guard 50 first) did not log one start line, at 62, and one end line, at 30: $log"
  line=${line//62%/70%}; [ "$(sed -n 1p <<<"$two")" = "${line//50%/60%}" ] \
    && [ "$(sed -n 2p <<<"$two")" = "conveyor: the usage guard no longer holds back the picks" ] && [ "$(wc -l <<<"$two")" = 2 ] \
    || fail "runs at reading 70 under guard 60, then with the guard off, did not log one start line and one end line: $log"
  # A rising reading must not duplicate a hold, hide a switch at equal usage or leak raw reset text.
  jq -Rse 'split("\n")[:-1] | length == 1004 and (.[-5:] | all(. == (fromjson | tojson)) and
    (map(fromjson) | map([.event,.account,.pct,.threshold,.state,.resetsAt]) == [
      ["hold","first",62,50,"fresh","2030-01-07T00:00:00Z"], ["change","second",70,60,"fresh",null],
      ["clear","second",30,60,"fresh",null], ["hold","second",70,60,"fresh",null],
      ["clear","second",null,null,null,null]]
    and all(length == 9 and .window == "seven_day" and (.time | fromdate) and has("ageSec")
      and (if .pct then (.ageSec | type == "number") and .ageSec >= 0 else .ageSec == null end))))' \
    "$ST/guard-transitions.jsonl" >/dev/null || fail "wrong guard history: $(tail -5 "$ST/guard-transitions.jsonl")"
}

# Both writers dropped reset times and five-hour usage. Zero is a reading, and a later weekly-only row replaces it.
t_guardwindows() {
  local h
  setup "[]"
  tune '.tunables.limitTtl = 0'; export CONVEYOR_LIMIT_CMD='cat "$STUB/limit"'
  loop control guard 50 >/dev/null || fail "guard 50 was refused"
  echo '{"seven_day":{"utilization":62,"resets_at":"2030-01-07T00:00:00Z"},"five_hour":{"utilization":0,"resets_at":"2030-01-01T05:00:00Z"}}' > "$STUB/limit"
  h=$(loop health) || fail "health failed"
  jq -e '.pct == 62 and .resetsAt == "2030-01-07T00:00:00Z" and .fiveHourPct == 0 and .fiveHourResetsAt == "2030-01-01T05:00:00Z"' "$ST/limit.jsonl" >/dev/null \
    || fail "reading lost quota fields: $(tail -1 "$ST/limit.jsonl")"
  jq -e '.guard.fiveHourAvailable == true' <<<"$h" >/dev/null || fail "health missed zero usage"
  # The snapshot command asks in Bash and sets GITHUB, which skips the Python writer.
  snapfresh | jq -e '.health.guard.fiveHourAvailable == true' >/dev/null || fail "snapshot missed zero usage"
  jq -se 'length == 2 and (.[1] | del(.time)) == (.[0] | del(.time))' "$ST/limit.jsonl" >/dev/null \
    || fail "snapshot did not save the same quota fields as health"
  echo '{"seven_day":{"utilization":30}}' > "$STUB/limit"
  loop health | jq -e '.guard | .reading == 30 and .fiveHourAvailable == false' >/dev/null || fail "health lost the weekly-only reading"
  snapfresh | jq -e '.health.guard | .reading == 30 and .fiveHourAvailable == false' >/dev/null || fail "snapshot kept old usage"
}

# Bug: health, which `foreman status` reads, did not say the guard held the picks. The reading at the guard gives
# guard.said, with the reading, the guard and when picks resume; a reading under it gives null.
t_guardhealth() {
  setup "[$(issue 5 2026-01-01)]"
  tune '.tunables.limitTtl = 0'; export CONVEYOR_LIMIT_CMD='cat "$STUB/limit"'
  loop control guard 50 >/dev/null || fail "guard 50 was refused"
  echo '{"seven_day":{"utilization":62}}' > "$STUB/limit"
  h=$(loop health) || fail "health failed: $h"
  [ "$(jq -r .state <<<"$h")" = "paused by guard" ] \
    && jq -er '.guard.said | startswith("picks held by the usage guard: 62% of 50%; picks resume when the weekly reading falls under 50%")' <<<"$h" >/dev/null \
    || fail "reading 62 at guard 50: no guard line in health: $(jq -c '[.state, .guard]' <<<"$h")"
  echo '{"seven_day":{"utilization":30}}' > "$STUB/limit"
  h=$(loop health) || fail "health failed: $h"
  [ "$(jq -c '[.state, .guard.said]' <<<"$h")" = '["running",null]' ] || fail "reading 30 under guard 50: the guard line stayed: $(jq -c '[.state, .guard]' <<<"$h")"
}

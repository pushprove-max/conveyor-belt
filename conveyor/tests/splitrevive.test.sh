#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a card that recorded its split line, slices filed, and stopped before it held its issue (splitcheck(),
# lib/slices.sh), and the loop that takes it up (revive(), lib/run.sh). What must stay true: after any stop, the issue
# is held as the umbrella of its slices, never free for a pick that builds it whole beside them, and its split line
# stays where umbrellas() reads it, so the issue closes and is released once its slices land. The other writer is the
# next revive(): it skips a card with a blocked line. The helpers (slices, big, SPLIT2) are slices.test.sh's, and
# stopfiling is splitresume.test.sh's.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  exec bash "$(dirname "$0")/../conveyor.test.sh"

# Card c6 is killed after its first slice; c7-7 takes up its plan, files #100102, writes its split line and is killed
# as it holds #7. The next loop takes it up (revive()) and is killed as it blocks c7-7; the loop after it takes c7-7 up
# again. Then both slices land. Bugs caught (review of the split retry): revive() gave #7 back unheld, and the next pick
# built it whole beside its slices; it held #7 after c7-7's blocked line, so a stop between left #7 unheld, as the
# next revive() skips a blocked card; and it gave #7 back held, `retry` moved the split line to the retried records,
# and umbrellas() never closed #7 or released it after its slices landed.
t_splitreviveheld() {
  local n
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopfiling
  fx_in 'echo "$BASHPID" > "$STUB/cardpid"; eval "c7_$(declare -f locked)"
    locked() { [ "$1 $2" != "control hold" ] || { kill -9 "$(cat "$STUB/cardpid")"; exit 1; }; c7_locked "$@"; }; splitcheck c7-7 7'
  [ "$RC" = 137 ] && [ "$(st 'select(.step == "split") | .card')" = c7-7 ] && [ "$(jq -c '.held // []' "$ST/control.json")" = '[]' ] \
    || fail "c7-7 was not killed after its split line and before it held #7 (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  fx_in 'me=$BASHPID; block() { kill -9 "$me"; }; revive ""'
  [ "$RC" = 137 ] && [ "$(jq -c .held "$ST/control.json")" = '[7]' ] && [ -z "$(st 'select(.card == "c7-7" and .step == "blocked") | .card')" ] \
    || fail "revive \"\", killed as it blocked c7-7, had not held #7 first (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  fx_in 'revive ""'
  [ "$RC" = 0 ] && grep -qF 'card c7-7 had an open record and its process was gone after it split issue #7; it is blocked, and #7 stays held' "$T/$CASE/run.out" \
    && [ "$(jq -c .held "$ST/control.json")" = '[7]' ] && [ "$(st 'select(.card == "c7-7") | .step' | tail -1)" = blocked ] \
    && [ "$(st 'select(.step == "split") | .card')" = c7-7 ] && [ -z "$(jq -c 'select(.card == "c7-7")' "$ST/retried.jsonl" 2>/dev/null)" ] \
    || fail "revive \"\" after c7-7's stop before the hold did not block c7-7 and keep #7 held with its split line (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
  for n in $(st 'select(.step == "split") | .split.filed[]'); do landed "$n" >> "$ST/cards.jsonl"; done
  fx_in "umbrellas '[{\"number\":7}]'"
  [ "$(cat "$STUB/closed" 2>/dev/null)" = 7 ] && [ "$(jq -c .held "$ST/control.json")" = '[]' ] \
    || fail "umbrellas '[{\"number\":7}]' did not close and release #7 once the slices c7-7 filed landed (exit $RC): $(cat "$STUB/closed" 2>/dev/null) $(jq -c .held "$ST/control.json") $(cat "$T/$CASE/run.out")"
}

# Card c6 is killed after its first slice; c7-7 takes up its plan and files #100102, and its split line cannot be
# synced to disk (only that line fails: the stdb stub below). A power cut cannot be made here: the case asks that the
# line is on disk before #7 is held. Bug caught (review of the split retry): the split line was appended with no sync
# before the hold, so a power cut could lose it and keep the hold, and with no split line umbrellas() never closed #7.
# c7-7 ends (1) and holds nothing.
t_splitrevivelinesync() {
  slices on "$SPLIT2" "[$(big 7)]"; : > "$STUB/list-filed"
  stopfiling
  fx_in 'eval "real_$(declare -f stdb)"; stdb() { local l; [ "$1 $2 ${3:-}" = "append cards sync" ] || { real_stdb "$@"; return; }; l=$(cat)
    case $l in *\"step\":\"split\"*) printf "%s\n" "$l" | real_stdb append cards; return 3 ;; *) printf "%s\n" "$l" | real_stdb "$@" ;; esac; }; splitcheck c7-7 7'
  [ "$RC" = 1 ] && grep -q 'conveyor: cannot record c7-7 split' "$T/$CASE/run.out" && [ "$(jq -c '.held // []' "$ST/control.json")" = '[]' ] \
    || fail "splitcheck c7-7 7, with its split line not synced, held #7 or did not end (exit $RC): $(jq -c .held "$ST/control.json") $(cat "$T/$CASE/run.out")"
}

# Card c7-7 recorded its split line, slices filed, and its process is gone; revive() cannot hold #7. Bug caught (review
# of the split retry): a hold that failed was not read, and #7 went back to the pick unheld, built whole beside its
# slices. c7-7 is blocked, #7 is not given back, and the line names the failure and the hold to make.
t_splitreviveholdfails() {
  setup "[$(big 7)]"
  { landed 7 | jq -c '.card = "c7-7" | .step = "start" | .of = "split" | .pid = 999999 | .started = "Thu Jan  1 00:00:00 2026"'
    landed 7 | jq -c '.card = "c7-7" | .step = "split" | .result = "split" | .split = {verdict: "split", why: "", filed: [100101, 100102]}'; } > "$ST/cards.jsonl"
  fx_in 'eval "real_$(declare -f locked)"; locked() { [ "$1 $2" != "control hold" ] || { echo "control.json is read-only" >&2; return 1; }; real_locked "$@"; }; revive ""'
  [ "$RC" = 0 ] && grep -qF '#7 could not be held (control.json is read-only). Hold it with `conveyor.sh control hold 7`, and do not retry it' "$T/$CASE/run.out" \
    && [ "$(st 'select(.card == "c7-7") | .step' | tail -1)" = blocked ] && [ -z "$(jq -c 'select(.card == "c7-7")' "$ST/retried.jsonl" 2>/dev/null)" ] \
    || fail "revive \"\" of c7-7, which split #7, with control hold 7 failing, gave #7 back or did not name the failure (exit $RC): $(cat "$ST/cards.jsonl") $(cat "$T/$CASE/run.out")"
}

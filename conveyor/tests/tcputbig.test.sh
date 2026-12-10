#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the record of the Tests page's cards (tcput(), lib/testaction.sh) when the list of finished cards is long,
# and the ids of cards added in one second (tcfree()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh" # tcsetup, tcask: the records of the cards with no GitHub issue

# Bug it catches: tcput() gave jq the map of the cards whose work is on main as one argument (--argjson), which Linux
# refuses over 128 KiB, so with 3,200 landed cards of no issue (a map of 147,201 bytes, about 144 KiB) `testissue` said the record
# could not be written and queued no card. The record holds 202 picked entries: the trim may drop the oldest two,
# past the newest 200. The oldest (c...-1000000) landed, so it goes; the next (c...-open) has no landed line, so it
# stays: the map still reaches the trim whole.
t_tcputbig() {
  tcsetup
  local pre=c20261101T000000-conveyor-belt-
  jq -cn --arg p "$pre" 'range(3200) | {card: "\($p)\(1000000 + .)", issue: 0, step: "landed", time: "2026-11-01T00:00:00Z",
    tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl" || fail "the landed lines could not be written"
  mkdir -p "$ST/testactions" && jq -n --arg p "$pre" '{cards: ([{id: "e0", card: "\($p)1000000"}, {id: "e1", card: "\($p)open"}]
    + [range(1; 201) | {id: "e\(. + 1)", card: "\($p)\(1000000 + .)"}] | map(. + {title: "old", body: "old"}))}' > "$(nicards)" \
    || fail "the record of the Tests page's cards could not be written"
  # BASH_ENV empty: the runner's (tools/sh-accel/load.sh) loads a jq builtin, which takes an argument of any size; the
  # engine as the Board starts it runs the jq program, which Linux starts only with each argument under 128 KiB.
  BASH_ENV='' tcask f.test.sh "Speed up f" "f.test.sh is slow"
  local got; got=$(jq -c --arg p "$pre" '[(.cards | length), any(.cards[]; .card == "\($p)1000000"), any(.cards[]; .card == "\($p)open"),
    (.cards[-1] | [.title, .card])]' "$(nicards)")
  [ "$got" = '[202,false,true,["Speed up f",null]]' ] \
    || fail "testissue f.test.sh with 3,200 landed cards of no issue and 202 picked entries gave (want 202 entries, the oldest landed one dropped, the open one kept, the new card last: [202,false,true,[\"Speed up f\",null]]): $got"
}

# Bug it catches (self-heals): the trim kept every landed entry a `Depends on:` line names, also one whose id is the
# card it landed as (a review follow-up's line names its parent card so: fufile.sh), which the pick finds landed with no
# entry; so such entries were never dropped. Past the newest 200 picked entries, entry A (id = its landed card, named by
# a queued card) goes; entry B (id B, landed as a later card) stays: it alone maps B to that card.
t_tcputownid() {
  tcsetup
  local pre=c20261101T000000-conveyor-belt-
  jq -cn --arg p "$pre" '"1", "2", "3" | {card: "\($p)\(.)", issue: 0, step: "landed", time: "2026-11-01T00:00:00Z",
    tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}' >> "$ST/cards.jsonl" || fail "the landed lines could not be written"
  mkdir -p "$ST/testactions" && jq -n --arg p "$pre" '{cards: ([{id: "\($p)1", card: "\($p)1"}, {id: "\($p)9", card: "\($p)2"},
    {id: "dep", card: null, body: "Fix it.\n\nDepends on: \($p)1\nDepends on: \($p)9"}]
    + [range(200) | {id: "e\(.)", card: "\($p)\(100 + .)"}] | map({title: "old", body: "old"} + .))}' > "$(nicards)" \
    || fail "the record of the Tests page's cards could not be written"
  tcask f.test.sh "Speed up f" "f.test.sh is slow"
  local got; got=$(jq -c --arg p "$pre" '[any(.cards[]; .id == "\($p)1"), any(.cards[]; .id == "\($p)9"), any(.cards[]; .id == "dep")]' "$(nicards)")
  [ "$got" = '[false,true,true]' ] \
    || fail "the trim past 200 newer picked entries gave [entry A kept, entry B kept, the dependent kept] $got; want A dropped (its id is its landed card), B and the dependent kept: [false,true,true]"
}

# Bug it catches (#1859): tcfree() slept until the clock's next second for each card id of a second already taken, under
# the record's lock (tcadd()), so Optimize of 20 files with Cards with no GitHub issue on took 20 s or more. Three cards
# added in one second take that second and the next two, with no sleep. The clock is held at one second and sleep
# ends the run, so a tcfree() that waits for the clock is seen at once, not after a wait.
t_tcputburst() {
  tcsetup
  fx_in 'date() { case "$*" in "-u +%s") echo 1796000000 ;; "-u +%Y%m%dT%H%M%S") echo 20261130T005320 ;; *) command date "$@" ;; esac; }
    sleep() { echo "slept $*"; exit 7; }
    for i in 1 2 3; do tcadd "" "Speed up $i" "f.test.sh is slow" held "Suite plan" || exit 8; done'
  local want; want=$(printf 'c%s-main-0\n' 20261130T005320 20261130T005321 20261130T005322)
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "$want" ] \
    || fail "three tcadd calls in one second (want the ids of that second and the next two, no sleep): rc $RC: $(cat "$T/$CASE/run.out")"
}

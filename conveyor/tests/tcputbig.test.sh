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

# Bug it catches (F4): tcput() treated a damaged cards.json as [] and rewrote it with only the new card, dropping every
# queued card, hold and parent link. Damaged file must fail via tcput() and tcadd() with no id printed and bytes kept.
t_tcputbadrecord() {
  tcsetup
  mkdir -p "$ST/testactions" || fail "could not create testactions"
  printf '{broken\n' > "$(nicards)" || fail "could not write damaged cards.json"
  fx_in 'tcput f.test.sh "Title" "Body" ""'
  [ "$RC" != 0 ] && grep -q "could not be read; no card started" "$T/$CASE/run.out" \
    && ! grep -qE '^c[0-9]{8}T[0-9]{6}-' "$T/$CASE/run.out" \
    && [ "$(cat "$(nicards)")" = '{broken' ] \
    || fail "tcput() did not refuse damaged cards.json (rc $RC): $(cat "$(nicards)"; cat "$T/$CASE/run.out")"
  printf '{"cards":"nope"}\n' > "$(nicards)" || fail "could not write non-array cards.json"
  fx_in 'tcadd f.test.sh "Title" "Body" held'
  [ "$RC" != 0 ] && grep -q "could not be read; no card started" "$T/$CASE/run.out" \
    && ! grep -qE '^c[0-9]{8}T[0-9]{6}-' "$T/$CASE/run.out" \
    && [ "$(cat "$(nicards)")" = '{"cards":"nope"}' ] \
    || fail "tcadd() did not refuse non-array cards.json (rc $RC): $(cat "$(nicards)"; cat "$T/$CASE/run.out")"
  rm -f "$(nicards)"
  fx_in 'tcadd f.test.sh "First card" "Body" held'
  [ "$RC" = 0 ] && [ "$(jq -r '.cards | length' "$(nicards)")" = 1 ] \
    && [ "$(jq -r '.cards[0].title' "$(nicards)")" = "First card" ] \
    || fail "tcadd() did not queue first card with no cards.json (rc $RC): $(cat "$(nicards)" 2>&1; cat "$T/$CASE/run.out")"
}

# Bug it catches (F5): testpick() returned 0 with no rows on a damaged non-empty cards.json, so selfupdate_project_ready()
# reported no ready card instead of returning 2 with "could not check queued cards". Missing/empty files still return 0.
t_testpickbadrecord() {
  tcsetup
  mkdir -p "$ST/testactions" || fail "could not create testactions"
  printf '{broken\n' > "$(nicards)" || fail "could not write damaged cards.json"
  fx_in 'testpick "[]"'
  [ "$RC" != 0 ] && grep -q "could not be read; its cards wait" "$T/$CASE/run.out" \
    || fail "testpick() did not fail on damaged cards.json (rc $RC): $(cat "$T/$CASE/run.out")"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in '. "$HERE/lib/selfupdateapply.sh" || exit 9
    touch "$STATE" "$RETRIED" || exit 2
    drypick() { :; }
    rellimit() { printf ""; }
    out=$(selfupdate_project_ready); rc=$?; printf "rc=%s out=%s\n" "$rc" "$out"'
  [ "$RC" = 0 ] && grep -qx 'rc=2 out=could not check queued cards' "$T/$CASE/run.out" \
    || fail "selfupdate_project_ready() did not return 2 on damaged cards.json (rc $RC): $(cat "$T/$CASE/run.out")"
  rm -f "$(nicards)"
  fx_in 'testpick "[]"'
  [ "$RC" = 0 ] && [ ! -s "$T/$CASE/run.out" ] \
    || fail "testpick() failed on missing cards.json (rc $RC): $(cat "$T/$CASE/run.out")"
  : > "$(nicards)"
  fx_in 'testpick "[]"'
  [ "$RC" = 0 ] && [ ! -s "$T/$CASE/run.out" ] \
    || fail "testpick() failed on empty cards.json (rc $RC): $(cat "$T/$CASE/run.out")"
  # Bug it catches (E2): [ -s "$TACARDS" ] returned false when testactions lost search permission, so testpick()
  # succeeded and selfupdate_project_ready() skipped the queue instead of reporting an error.
  if [ "$(id -u)" != 0 ]; then
    printf '{"cards":[{"id":"e1","title":"Queued","body":"b","card":null}]}\n' > "$(nicards)" || fail "could not write queued cards.json"
    chmod 0000 "$ST/testactions" || fail "could not drop search permission on testactions"
    fx_in 'testpick "[]"'
    local tp_rc=$RC tp_out; tp_out=$(cat "$T/$CASE/run.out")
    # shellcheck disable=SC2016 # expanded in fx_in's shell
    fx_in '. "$HERE/lib/selfupdateapply.sh" || exit 9
      touch "$STATE" "$RETRIED" || exit 2
      drypick() { :; }
      rellimit() { printf ""; }
      out=$(selfupdate_project_ready); rc=$?; printf "rc=%s out=%s\n" "$rc" "$out"'
    local su_rc=$RC su_out; su_out=$(cat "$T/$CASE/run.out")
    chmod 0700 "$ST/testactions" || fail "could not restore testactions permissions"
    [ "$tp_rc" != 0 ] && grep -q "its cards wait" <<<"$tp_out" \
      || fail "testpick() did not fail with unsearchable testactions (rc $tp_rc): $tp_out"
    [ "$su_rc" = 0 ] && [ "$su_out" = 'rc=2 out=could not check queued cards' ] \
      || fail "selfupdate_project_ready() did not return 2 with unsearchable testactions (rc $su_rc): $su_out"
  fi
  # Bug it catches (E10, E12): p_hasdata() returned true for a FIFO and sent it to blocking jq in testpick(), tcput(), and
  # tcback(), and with a failed release waiting for fixes drypick() -> rellimit() failed on cards.json before testpick()
  # ran; self-update _ready must still report "could not check queued cards" (not "could not check ready issues").
  local cards=${CONVEYOR_CARDS:-$(dirname "$R")/conveyor-cards} f_lim out1 out2 out3 r4 r5 r6
  f_lim=$(loadlimit 10)
  rm -f "$(nicards)" && mkfifo "$(nicards)" || fail "could not create FIFO cards.json"
  mkdir -p "$cards/release" \
    && printf '{"version":"v0.1.0","step":"release","state":"failed","ended":"2026-12-21T00:00:00Z","fixes":[]}\n' > "$cards/release/run.json" \
    || fail "could not write failed release run.json"
  out1=$(timeout "$f_lim" env CONVEYOR_MAIN="$R" bash "$SRC/conveyor.sh" self-update _ready 2>&1); r4=$?
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'testpick "[]" >/dev/null 2>&1; r1=$?
    tcput f.test.sh "T" "B" "" >/dev/null 2>&1; r2=$?
    tcback null >/dev/null 2>&1; r3=$?
    printf "r1=%s r2=%s r3=%s\n" "$r1" "$r2" "$r3"'
  rm -f "$(nicards)" && printf '{broken\n' > "$(nicards)" || fail "could not write malformed cards.json"
  out3=$(timeout "$f_lim" env CONVEYOR_MAIN="$R" bash "$SRC/conveyor.sh" self-update _ready 2>&1); r6=$?
  rm -f "$cards/release/run.json"
  out2=$(timeout "$f_lim" env CONVEYOR_MAIN="$R" bash "$SRC/conveyor.sh" self-update _ready 2>&1); r5=$?
  rm -f "$(nicards)"
  [ "$RC" = 0 ] && grep -qx 'r1=1 r2=1 r3=1' "$T/$CASE/run.out" \
    && [ "$r4" = 2 ] && [ "$out1" = 'could not check queued cards' ] \
    && [ "$r6" = 2 ] && [ "$out3" = 'could not check queued cards' ] \
    && [ "$r5" = 2 ] && [ "$out2" = 'could not check queued cards' ] \
    || fail "cards.json hung or reported wrong message (rc=$RC r4=$r4 out1=$out1 r6=$r6 out3=$out3 r5=$r5 out2=$out2): $(cat "$T/$CASE/run.out" 2>/dev/null)"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the idle rule of the background snapshot writer (snapsame(), commands/snapshot.sh) when the GitHub
# answers folder holds the queued cards' parents and far states (cardparents, cardfar: queuedfarkeep(),
# lib/snapshot.sh), which each ask writes again. Its own file, as snapkept.test.sh is at the size limit of a case file.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The fixture (snapkept_setup, snapkept_hook) and the idle waits (snapkeptidleold, snapkeptidlewait) are in
# helpers/snapkept.sh.
. "$(dirname "${BASH_SOURCE[0]}")/helpers/snapkept.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/snapboth.sh"

# The kept fixture with one queued review follow-up of the closed #9, whose body (asked of GitHub) says "Depends on:
# #2", built again so the GitHub folder holds cardparents and cardfar; the card record dated in 2000 with the rest, and
# the build hook counting builds into <case>/builds. A paused belt, its snapshot 40 s old: due on the clock alone.
snapidlegh_setup() {
  snapkept_setup; mkdir -p "$ST/testactions"
  printf 'Fix.\n\nDepends on: #2' > "$STUB/body.9"
  jq -cn '{cards: [{id: "c20261102T000001-sample-0", card: null, title: "F", time: "2026-11-02T00:00:01Z", body: "Fix it.",
    label: "Review follow-up of #9", parent: 9}]}' > "$ST/testactions/cards.json" || fail "the card record could not be written"
  snaploop snapshot --fresh > /dev/null || fail "the snapshot with the queued follow-up exited non-zero"
  [ "$(cat "$ST/snapgh/cardparents" 2>&1)" = '{"9":"Depends on: #2"}' ] && [ "$(cat "$ST/snapgh/cardfar" 2>&1)" = '{}' ] \
    || fail "the GitHub folder does not hold the follow-up's parent lines and far states, so the case proves nothing: $(ls "$ST/snapgh")"
  touch -t 200001010000 "$ST/testactions/cards.json" "$ST/snapgh/cardparents" "$ST/snapgh/cardfar" || fail "the fixture's times could not be set"
  snapkept_hook "echo build >> '$T/$CASE/builds'"
  snapkeptidleold '{state: "paused", cards: []}'
}
# Whether <file> of the GitHub folder was written after the fixture dated it in 2000.
snapidlegh_written() { [ -n "$(find "$ST/snapgh/$1" -newermt 2001-01-01 2> /dev/null)" ]; }

# #2975 D1 and D3. Bug it catches: the writer's ask writes cardparents and cardfar again on every look; a sum of the
# answers that changed with that write (not with their content) made an idle belt build one snapshot after the other.
# The same content must build nothing; a changed parent body (#9 now "Depends on: #3") must make the build due.
t_snapidleghsame() {
  local log=$T/$CASE/builds
  snapidlegh_setup
  snapkeptidlewait || fail "the reader's writer left the kept snapshot 40 s old"
  snapidlegh_written cardparents && snapidlegh_written cardfar \
    || fail "the writer's ask did not write cardparents and cardfar again, so the case proves nothing: $(ls -l --time-style=+%Y "$ST/snapgh")"
  [ ! -s "$log" ] || fail "an idle belt whose ask wrote cardparents and cardfar again with the same content was built $(wc -l < "$log") times"
  printf 'Fix.\n\nDepends on: #3' > "$STUB/body.9"
  snapkeptidleold '{state: "paused", cards: []}'
  snapkeptidlewait && [ -s "$log" ] || fail "with the parent #9's body changed to 'Depends on: #3', the writer did not build"
  [ "$(cat "$ST/snapgh/cardparents")" = '{"9":"Depends on: #3"}' ] || fail "cardparents does not hold #9's new lines: $(cat "$ST/snapgh/cardparents")"
}
# #2975 D2. Bug it catches: a failed read of the queued cards' parents (here the card record does not read) removed
# cardparents and cardfar, and the next good read wrote them back: the answers' sum moved with no change at GitHub, and
# an idle belt was built again. The failed read must keep both files as they were, and the look must build nothing.
t_snapidleghfail() {
  local log=$T/$CASE/builds cp cf
  snapidlegh_setup
  cp=$(cat "$ST/snapgh/cardparents") && cf=$(cat "$ST/snapgh/cardfar") || fail "the kept files could not be read"
  echo '{"cards": 5}' > "$ST/testactions/cards.json" && touch -t 200001010000 "$ST/testactions/cards.json" || fail "the card record could not be broken"
  snapkeptidlewait || fail "the reader's writer left the kept snapshot 40 s old"
  [ -e "$ST/snapgh/at" ] && [ "$ST/snapgh/at" -nt "$ST/testactions/cards.json" ] || fail "the writer did not ask GitHub, so the case proves nothing"
  [ ! -s "$log" ] || fail "after a failed read of the queued cards' parents, an idle belt was built $(wc -l < "$log") times: $(ls "$ST/snapgh")"
  [ "$(cat "$ST/snapgh/cardparents" 2>&1)" = "$cp" ] && [ "$(cat "$ST/snapgh/cardfar" 2>&1)" = "$cf" ] \
    || fail "a failed read of the queued cards' parents did not keep cardparents ($cp) and cardfar ($cf): $(ls "$ST/snapgh")"
}

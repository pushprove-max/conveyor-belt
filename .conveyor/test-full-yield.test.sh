#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# This project's full test suite (.conveyor/test-full.sh) gives way to the cards when the Board's full run asks it to
# (CONVEYOR_TEST_YIELD, fullrun() in conveyor/lib/fulltest.sh). Bug (#2529): while a card's test run waited for a test
# slot, the full run went on starting its files, so the card waited behind the whole suite. Now, before it starts a
# file, it waits while an ask of another run has no slot yet (slot_askwaits, conveyor/lib/slots.sh); the file that
# runs goes on, its own asks (its budget's tag) never hold it, and it adds the seconds it waited to that file as they
# pass. Bugs of the first fix this also catches: the engine's case files and the Board pool's files ran as one batch,
# which started its files with no check before each; with one slot in the pool the run kept it while it waited for a
# card that needed it, so neither went on; and a run stopped after a wait lost that wait, written only at its end. A
# release's run (no CONVEYOR_TEST_YIELD) never waits.
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
# shellcheck source=.conveyor/tests/loadlimit-helper.sh
. "$HERE/tests/loadlimit-helper.sh" # loadlimit: a time limit scaled by the run's load factor
# shellcheck source=conveyor/tests/wait.sh
. "$HERE/../conveyor/tests/wait.sh" # wait_until
# shellcheck source=conveyor/lib/fullyield.sh
. "$HERE/../conveyor/lib/fullyield.sh" # fullyield: the sum of a yield file's lines, as the Board's full run reads it
T=$(mktemp -d); trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$T"' EXIT
AT=@
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t${AT}example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t${AT}example.com
SLOTS=$HERE/../conveyor/lib/slots.sh
fails=0
no() { echo "not ok - $1"; fails=1; }

# A scratch repo with the real script and four files: two engine case files, which the runner of a release's run takes
# together (batch): conveyor/tests/a.test.sh marks that it began and, while $T/a.hold is there, waits on the FIFO
# $T/a.go; conveyor/tests/b.test.sh marks that it began and what CONVEYOR_TEST_YIELD it was given. A file of the
# Board's pool, which a release's run gives to the pool, and lib/r.test.sh, the release run's file.
R=$T/r; mkdir -p "$R/.conveyor" "$R/conveyor/tests" "$R/lib" "$R/.claude/scripts/__tests__" "$T/config"
cp "$HERE/test-full.sh" "$HERE/test-share.sh" "$R/.conveyor/"
printf '%s\n' ": > '$T/a.began'" "[ ! -e '$T/a.hold' ] || read -r _ < '$T/a.go'" 'echo "a ran"' > "$R/conveyor/tests/a.test.sh"
printf '%s\n' ": > '$T/b.began'" "echo \"\${CONVEYOR_TEST_YIELD-unset}\" > '$T/b.env'" > "$R/conveyor/tests/b.test.sh"
printf '%s\n' "import test from 'node:test';" "test('p', () => {});" > "$R/.claude/scripts/__tests__/p.test.mjs"
echo 'echo "r ran"' > "$R/lib/r.test.sh"
git -C "$R" init -q && git -C "$R" add -A && git -C "$R" commit -qm init
# A test run's ask in the pool <pool>, made by the real slot_ask, in a process of its own that holds it: <name>.asked
# once it asks. With <take>, it then takes a slot of that pool (slot_try, slot_wait, as a card's test step waits for
# one) and marks its ask served (slot_served), <name>.served; else a line `served` to the FIFO <name>.serve marks it
# served without a slot. A line to <name>.end then ends it; any other line to <name>.serve ends it unserved.
asker() { # <name> <tag> <pool size> <pool folder> [take]
  mkfifo "$T/$1.serve" "$T/$1.end" || return 1
  # shellcheck source=conveyor/lib/slots.sh disable=SC2034 # SLOT_TAG is read by slot_ask
  ( unset CONVEYOR_TEST_SLOT CONVEYOR_CARD CONVEYOR_TEST_BUDGET; export XDG_CONFIG_HOME=$T/config CONVEYOR_TEST_POOL=$3:$4
    . "$SLOTS" && slot_pool && SLOT_TAG=$2 && slot_ask || exit 1; : > "$T/$1.asked"
    if [ -n "${5:-}" ]; then until slot_try || slot_wait 0.2; do :; done; slot_served; : > "$T/$1.served"; head -n 1 < "$T/$1.end" > /dev/null
    elif [ "$(head -n 1 < "$T/$1.serve")" = served ]; then slot_served; head -n 1 < "$T/$1.end" > /dev/null; fi ) &
  wait_until "[ -e '$T/$1.asked' ]" || no "the ask $1 was not made"
}
# A line to a FIFO, given up when nothing reads it in time (a process the test waits on that ended or never started).
say() { timeout "$(loadlimit 10)" bash -c 'echo "$1" > "$2"' _ "$1" "$2" || no "nothing read '$1' from $2"; } # <line> <fifo>
run() { # <mode> [env...]: the suite in the background, its output in $T/out and its exit in $T/rc. With HOME_SLOT, a
  # slot file of the pool, it holds that slot, as the step that starts a full run does, and names it to the suite.
  rm -f "$T/rc" "$T/a.began" "$T/b.began"
  ( cd "$R" && unset CONVEYOR_TEST_SLOT CONVEYOR_CARD CONVEYOR_TEST_WHOLE CONVEYOR_TEST_YIELD CONVEYOR_TEST_BUDGET \
    && if [ -n "${HOME_SLOT:-}" ]; then exec 8>>"$HOME_SLOT" && flock -n 8 && export CONVEYOR_TEST_SLOT=8 || exit 1; fi \
    && env XDG_CONFIG_HOME="$T/config" CONVEYOR_TEST_POOL=2:$T/slots CONVEYOR_TEST_SLOTS="$SLOTS" CONVEYOR_SUITE_MODE="$1" "${@:2}" \
      timeout "$(loadlimit 60)" bash .conveyor/test-full.sh > "$T/out" 2>&1; echo $? > "$T/rc" ) &
}
mkdir -p "$T/slots" "$T/one"

# The Board's full run (serial, its mode): its own run's ask, never served, does not hold it; a card's ask that comes
# while the case file a.test.sh runs lets it end and holds the case file b.test.sh back until the ask is served; the
# Board pool's file runs alone. This runs the whole suite script: the code under test is its top-level loop's check
# before each file start, which no function of it does alone.
asker own full 2 "$T/slots"
: > "$T/a.hold"; mkfifo "$T/a.go"
run serial CONVEYOR_TEST_YIELD="$T/yield" CONVEYOR_TEST_BUDGET="1:full:$T/slots"
wait_until "[ -e '$T/a.began' ]" || no "the first case file did not start beside the run's own ask: $(cat "$T/out")"
asker card '' 2 "$T/slots"
say go "$T/a.go"
wait_until "grep -q 'no new file starts until it has one' '$T/out'" || no "the run did not say it waits for the card: $(cat "$T/out")"
grep -qxF 'a ran' "$T/out" || no "the file that ran when the card asked did not go on to its end: $(cat "$T/out")"
[ ! -e "$T/b.began" ] || no "the next case file started while the card's ask waited for a slot: $(cat "$T/out")"
say served "$T/card.serve"
wait_until "[ -e '$T/b.began' ]" || no "the next case file did not start once the card's ask was served: $(cat "$T/out")"
wait_until "[ -s '$T/rc' ]" || no "the suite did not end"
[ "$(cat "$T/rc")" = 0 ] && grep -qxF -- '-- ok conveyor/tests/a.test.sh' "$T/out" && grep -qxF -- '-- ok conveyor/tests/b.test.sh' "$T/out" \
  && grep -qxF -- '-- ok .claude/scripts/__tests__/p.test.mjs' "$T/out" \
  || no "the suite that gave way did not run each case file and the pool's file alone and pass them (exit $(cat "$T/rc")): $(cat "$T/out")"
[ "$(fullyield "$T/yield" 2>&1)" -ge 1 ] 2>/dev/null \
  || no "the run did not add the seconds it waited (1 or more) to its yield file: $(cat "$T/yield" 2>&1)"
[ "$(cat "$T/b.env" 2>&1)" = unset ] || no "a test file was given the run's CONVEYOR_TEST_YIELD, so a suite of its own would give way too: $(cat "$T/b.env" 2>&1)"
say end "$T/own.serve"; say end "$T/card.end"

# A pool of one slot, which the full run holds as its home slot: a card that asks while a.test.sh runs takes that slot
# once the file ends, as the run gives it up while it waits; the wait is in the yield file while the card still holds
# the slot (a run stopped then keeps it); the run takes the slot back and starts b.test.sh only once the card ends.
rm -f "$T/a.go"; mkfifo "$T/a.go"
HOME_SLOT=$T/one/1 run serial CONVEYOR_TEST_YIELD="$T/yield1" CONVEYOR_TEST_BUDGET="0:full1:$T/one" CONVEYOR_TEST_POOL="1:$T/one"
wait_until "[ -e '$T/a.began' ]" || no "the first case file did not start on the run's home slot: $(cat "$T/out")"
asker card1 '' 1 "$T/one" take
say go "$T/a.go"
wait_until "[ -e '$T/card1.served' ]" || no "the card's ask was never served: the full run kept the pool's only slot while it waited for the card: $(cat "$T/out")"
wait_until "[ \"\$(fullyield '$T/yield1' 2>&1)\" -ge 1 ] 2>/dev/null" \
  || no "the seconds the run waited were not in its yield file before it ended: $(cat "$T/yield1" 2>&1)"
[ ! -e "$T/b.began" ] && [ ! -s "$T/rc" ] || no "the next case file started while the card held the run's slot: $(cat "$T/out")"
say end "$T/card1.end"
wait_until "[ -s '$T/rc' ]" || no "the suite did not end once the card gave the slot back"
[ "$(cat "$T/rc")" = 0 ] && [ -e "$T/b.began" ] && grep -qxF -- '-- ok conveyor/tests/b.test.sh' "$T/out" \
  || no "the suite did not take its slot back and pass the next case file (exit $(cat "$T/rc")): $(cat "$T/out")"

# A release's run (parallel, no CONVEYOR_TEST_YIELD): a card's ask that waits for a slot holds no file back.
rm -f "$T/a.hold" "$T/yield"; asker card2 '' 2 "$T/slots"; echo lib/r.test.sh > "$T/rel"
run parallel CONVEYOR_SUITE_FILES="$T/rel"
wait_until "[ -s '$T/rc' ]" || no "the release's suite did not end while a card's ask waited"
[ "$(cat "$T/rc")" = 0 ] && grep -qxF -- '-- ok lib/r.test.sh' "$T/out" && ! grep -q 'no new file starts' "$T/out" && [ ! -e "$T/yield" ] \
  || no "the release's suite gave way to a card's ask, or did not pass (exit $(cat "$T/rc")): $(cat "$T/out")"
say end "$T/card2.serve"
[ "$fails" = 0 ] && echo "ok - the Board's full run starts no file while a card's ask waits for a slot, gives its slot up for it, and records the wait"
exit $fails

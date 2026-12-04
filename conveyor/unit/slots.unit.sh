# SPDX-License-Identifier: Apache-2.0
# Unit cases of the test slots' descriptor checks, run by unit.sh (its header says how).
# unit: conveyor/lib/slots.sh
# shellcheck source=conveyor/lib/portable.sh
. "$SRC/lib/portable.sh"
# shellcheck source=conveyor/lib/slots.sh
. "$SRC/lib/slots.sh"

# A pool of two slots in a folder of its own, read with no host file and no budget, and p_fdis wrapped to log each
# descriptor and file it is asked about to $D/fdis, then answer as itself. Linux's `[ /dev/fd/<n> -ef <file> ]` gives
# the same answer as p_fdis, so only the log shows the check is p_fdis's, the one that is true on macOS too.
slotfx() {
  D=$(mktemp -d) || fail "no folder"; trap 'rm -rf "$D"' EXIT
  export XDG_CONFIG_HOME=$D CONVEYOR_TEST_POOL=2:$D/pool
  unset CONVEYOR_TEST_BUDGET CONVEYOR_CARD CONVEYOR_TEST_ONESLOT CONVEYOR_TEST_SLOT CONVEYOR_TEST_WHOLE
  eval "p_fdis0() $(declare -f p_fdis | tail -n +2)"
  p_fdis() { echo "$1 ${2#"$D"/}" >> "$D/fdis"; p_fdis0 "$@"; }
  slot_pool && [ "$SLOT_N" = 2 ] || fail "the pool of two slots in $D/pool could not be read"
}

# Bug (#2864): slot_pool read the slot a run inherited (CONVEYOR_TEST_SLOT) as its home slot by
# `[ /dev/fd/<n> -ef <slot> ]`, false on macOS, so a run inside a card's test run had no home slot and waited for
# another slot of the pool. A descriptor of slot 2 is that home slot; one of another file, or of a slot removed and
# made again since, is none.
u_slotpoolfdis() {
  local h o
  slotfx
  exec {h}>>"$D/pool/2" {o}>>"$D/other" || fail "the descriptors could not be opened"
  CONVEYOR_TEST_SLOT=$h slot_pool
  [ "$SLOT_HOME" = "$h" ] && [ "$SLOT_HOME_K" = 2 ] || fail "a descriptor of slot 2 is not read as the home slot 2: home '$SLOT_HOME' slot '$SLOT_HOME_K'"
  grep -qsx "$h pool/2" "$D/fdis" || fail "slot 2 was not read through p_fdis: $(cat "$D/fdis" 2>&1)"
  exec {h}>&-
  CONVEYOR_TEST_SLOT=$o slot_pool
  [ -z "$SLOT_HOME" ] && [ -z "$SLOT_HOME_K" ] || fail "a descriptor of another file is read as home slot '$SLOT_HOME_K'"
  exec {h}>>"$D/pool/1" && rm "$D/pool/1" && CONVEYOR_TEST_SLOT=$h slot_pool && [ -e "$D/pool/1" ] || fail "slot 1 could not be made again"
  [ -z "$SLOT_HOME" ] || fail "a descriptor of the slot 1 removed is read as the slot 1 made since"
}

# Bug (#2864): slot_whole read the whole-suite turn a run inherited (CONVEYOR_TEST_WHOLE) by
# `[ /dev/fd/<n> -ef <ticket> ]`, false on macOS, so a run inside a run that holds a turn asked for a turn again and
# waited behind itself. A descriptor of a ticket is that turn, kept with no new ticket; one of another file is none, and
# the run takes a ticket of its own.
u_slotwholefdis() {
  local w o
  slotfx
  mkdir -p "$D/pool/whole" && exec {w}>>"$D/pool/whole/5" {o}>>"$D/other" || fail "the fixture could not be made"
  ( CONVEYOR_TEST_WHOLE=$w slot_whole && [ -z "${SLOT_WHOLE:-}" ] ) || fail "a descriptor of ticket 5 is not read as the run's turn"
  [ ! -e "$D/pool/whole/next" ] || fail "a run that holds ticket 5 asked for a turn of its own: $(ls "$D/pool/whole")"
  grep -qsx "$w pool/whole/5" "$D/fdis" || fail "ticket 5 was not read through p_fdis: $(cat "$D/fdis" 2>&1)"
  # Ticket 5 stays, with no lock on it once w is closed: a check that took any open descriptor for a ticket while one
  # is there would keep the run on ticket 5. A descriptor of another file is no turn: it takes ticket 6, its own.
  exec {w}>&- && [ -e "$D/pool/whole/5" ] || fail "ticket 5 is not there"
  ( CONVEYOR_TEST_WHOLE=$o slot_whole && [ -n "${SLOT_WHOLE:-}" ] && [ -e "$D/pool/whole/6" ] ) \
    || fail "a run with a descriptor of another file, beside ticket 5, did not take a turn of its own: $(ls "$D/pool/whole")"
  grep -qsx "$o pool/whole/5" "$D/fdis" || fail "the descriptor of another file was not checked against ticket 5 through p_fdis: $(cat "$D/fdis" 2>&1)"
}

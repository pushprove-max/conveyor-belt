#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the snapshot's copy of the control record and of the card records (snapcopy(), lib/snapshot.sh) agree
# on a split's hold of its umbrella.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: snapcopy() copied the control record after it read the card records. A split writes its split line
# and then holds its umbrella (splitcheck(), lib/slices.sh); when both came between the two reads, the snapshot held
# the umbrella with no split line on the belt, so the Board showed it as an issue to queue, and Queue released the
# split's hold. Here the split card writes both, with the engine's own record() and `control hold`, at that point: just
# after the state database answered snapcopy()'s read of the records. A hold the copy shows must have its split line
# in the copy of the records.
t_snapsplithold() {
  setup '[]'
  fx_in '. "$SRC/lib/snapshot.sh" && eval "$(declare -f stdb | sed "1s/^stdb /realstdb /")" || exit 9
    record c5 5 picked ok && echo "{\"held\":[]}" > "$CONTROL" || exit 9
    stdb() { realstdb "$@" || return; [ "${1:-}" = ask ] && [ ! -e "$T/$CASE/split" ] || return 0; : > "$T/$CASE/split"
      record c5 5 split split "{\"split\":{\"verdict\":\"split\",\"filed\":[8,9]}}" && CTLSYNC=1 locked control hold 5 > /dev/null; }
    d=$T/$CASE/scratch; mkdir -p "$d" && snapcopy; echo "snapcopy: $?"
    echo "held: $(jq -c "[.held[]? | select(. == 5)]" "$d/control.json")"
    echo "split: $(grep -c "\"step\":\"split\"" "$STATE.copy")"
    echo "now held: $(jq -c "[.held[]? | select(. == 5)]" "$CONTROL") split: $(grep -c "\"step\":\"split\"" "$STATE")"'
  local out; out=$(cat "$T/$CASE/run.out")
  grep -qx 'snapcopy: 0' <<<"$out" || fail "snapcopy() failed with the split written during its copy: $out"
  # The fixture: the split card did write both, after the database's answer.
  grep -qx 'now held: \[5\] split: 1' <<<"$out" || fail "the fixture is wrong: the split line and the hold were not both written: $out"
  grep -qx 'held: \[5\]' <<<"$out" && ! grep -qx 'split: 1' <<<"$out" \
    && fail "the snapshot's copy holds #5 but its copy of the card records has no split line for it, so Queue would release the split's hold: $out"
  return 0
}

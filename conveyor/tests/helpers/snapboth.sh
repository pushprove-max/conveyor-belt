# SPDX-License-Identifier: Apache-2.0
# A snapshot case run with the snapshot build, pylib.snapshot's (pylib/snapshot/assemble.py): called directly, as
# `conveyor.sh snapshot` calls it when no daemon runs (snapfresh), or behind `conveyor.sh snapshot` (loop, lib.sh). Each
# case file that uses it sources this file. The name is from when each case ran with the bash build as well.

# snapboth <body>: runs the case's <body> in a subshell, which leaves none of its variables, functions or descriptors
# to the case.
snapboth() {
  ( "$1" ) || exit 1
}
# snapfresh: a whole snapshot by pylib.snapshot, printed, its notices on stderr: `python3 -S -m pylib.snapshot` on the
# facts the engine gives it (snapfacts(), lib/snapshot.sh), in the engine as `conveyor.sh snapshot` loads it (its
# SNAPLIBS, commands/snapshot.sh).
snapfresh() {
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
    . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^SNAPLIBS=' "$SRC/commands/snapshot.sh")" && [ -n "${SNAPLIBS:-}" ] \
      || { echo "snapfresh: the engine could not be loaded" >&2; exit 9; }
    # shellcheck source=/dev/null # the engine's lib files SNAPLIBS names, in that order
    for l in $SNAPLIBS; do . "$SRC/lib/$l.sh" || exit 9; done
    names && snapfacts || { echo "snapfresh: the facts of pylib.snapshot could not be read" >&2; exit 9; }
    # Not exec: a case's python3 function (snapsum_route(), snapsum.test.sh) runs before the program on PATH.
    PYTHONPATH=$SRC python3 -S -m pylib.snapshot "$ST" "${SNAPARGS[@]}" < /dev/null )
}
# snapback: the kept snapshot dated 20 s back, so a line stamped now is one since its build. snapkept: a plain
# `snapshot` read with the kept lock held, so no build replaces the kept snapshot while it is read.
snapback() {
  local t; printf -v t '%(%Y%m%d%H%M.%S)T' $(($(date +%s) - 20))
  touch -t "$t" "$ST/snapshot.json" "$ST/snapshot.json.at" || fail "the kept snapshot's time could not be set"
}
snapkept() {
  local lk rc; exec {lk}>>"$ST/snapshot.json.lock" && flock "$lk" || fail "the kept lock could not be held"
  loop snapshot; rc=$?; exec {lk}>&-; return $rc
}
# snapsamenow: same or due, as snapsame() (commands/snapshot.sh) says of the kept snapshot. It is called as
# `conveyor.sh snapshot` loads it (its EXIT trap, after `snapshot --times` exits): the writer that calls it runs in the
# background, and its one outcome a read could see is a build that did not happen.
snapsamenow() { ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; trap 'if snapsame; then echo same >&3; else echo due >&3; fi' EXIT
  . "$SRC/conveyor.sh" snapshot --times > /dev/null 2>&1 ) 3>&1; }
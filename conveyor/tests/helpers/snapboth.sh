# SPDX-License-Identifier: Apache-2.0
# A snapshot case run with both builds: the bash build (snapshot(), lib/snapshot.sh), as `conveyor.sh snapshot` builds
# it, and pylib.snapshot's (pylib/snapshot/assemble.py), called directly, as port 8b's `conveyor.sh snapshot` calls it
# when no daemon runs. Each case file that uses it sources this file.

# snapboth <body>: runs the case's <body> twice, each from a fixture of its own (its setup in $T/$CASE/<build>, which a
# failure names): with SNAPBUILD=sh, then with SNAPBUILD=py. Both must pass. Each run is a subshell: the first leaves
# none of its variables, functions or descriptors to the second.
snapboth() {
  local c=$CASE b
  for b in sh py; do ( CASE=$c/$b SNAPBUILD=$b; "$1" ) || exit 1; done
}
# snapfresh: a whole snapshot by the case's build (SNAPBUILD), printed, its notices on stderr: sh, `conveyor.sh
# snapshot --fresh`; py, `python3 -S -m pylib.snapshot` on the facts the engine gives it (snapfacts(),
# lib/snapshot.sh), in the engine as `conveyor.sh snapshot` loads it (its SNAPLIBS, commands/snapshot.sh).
snapfresh() {
  [ "${SNAPBUILD:-sh}" = py ] || { loop snapshot --fresh; return; }
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
    . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^SNAPLIBS=' "$SRC/commands/snapshot.sh")" && [ -n "${SNAPLIBS:-}" ] \
      || { echo "snapfresh: the engine could not be loaded" >&2; exit 9; }
    # shellcheck source=/dev/null # the engine's lib files SNAPLIBS names, in that order
    for l in $SNAPLIBS; do . "$SRC/lib/$l.sh" || exit 9; done
    names && snapfacts || { echo "snapfresh: the facts of pylib.snapshot could not be read" >&2; exit 9; }
    # Not exec: a case's python3 function (snapsum_route(), snapsum.test.sh) runs before the program on PATH.
    PYTHONPATH=$SRC python3 -S -m pylib.snapshot "$ST" "${SNAPARGS[@]}" < /dev/null )
}

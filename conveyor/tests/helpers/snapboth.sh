# SPDX-License-Identifier: Apache-2.0
# A snapshot case run with both builds: the bash build (snapshot(), lib/snapshot.sh), as `conveyor.sh snapshot` builds
# it, and pylib.snapshot's (pylib/snapshot/assemble.py), called directly, as port 8b's `conveyor.sh snapshot` calls it
# when no daemon runs, or behind snapshot() (snaploop). Each case file that uses it sources this file.

# snapboth <body>: runs the case's <body> twice, each from a fixture of its own (its setup in $T/$CASE/<build>, which a
# failure names): with SNAPBUILD=sh, then with SNAPBUILD=py. Both must pass. Each run is a subshell: the first leaves
# none of its variables, functions or descriptors to the second. The py run's engine for snaploop is made before its
# body runs, so two calls the body starts at once never both make it.
snapboth() {
  local c=$CASE b
  for b in sh py; do ( CASE=$c/$b SNAPBUILD=$b; [ "$b" = sh ] || snappyeng; "$1" ) || exit 1; done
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
# snaploop <args>: `conveyor.sh <args>` as loop (lib.sh) runs it, by the case's build (SNAPBUILD): sh, loop itself; py,
# an engine whose snapshot() (lib/snapshot.sh) is pylib.snapshot's build on the facts the engine gives it (snapfacts()),
# as snapfresh calls it, so the writer a reader starts (snapwriter(), commands/snapshot.sh) and a --fresh call build
# with it. That engine is $T/$CASE/pyeng (snappyeng).
snaploop() {
  [ "${SNAPBUILD:-sh}" = py ] || { loop "$@"; return; }
  [ -e "$T/$CASE/pyeng/conveyor/lib/snapshot.sh" ] || fail "the engine with pylib.snapshot's build was not made (snappyeng)"
  CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$T/$CASE/pyeng/conveyor/conveyor.sh" "$@"
}
# snappyeng: makes the case's engine with pylib.snapshot's build ($T/$CASE/pyeng): each file of the checkout linked but
# conveyor/lib/snapshot.sh, which sources the real one and then gives snapshot() that body.
snappyeng() {
  local e=$T/$CASE/pyeng
  ( shopt -s dotglob nullglob; mkdir -p "$e/conveyor/lib" || exit 1
    for f in "$SRC"/../*; do [ "$f" -ef "$SRC" ] || ln -s "$f" "$e/" || exit 1; done
    for f in "$SRC"/*; do [ "$f" -ef "$SRC/lib" ] || ln -s "$f" "$e/conveyor/" || exit 1; done
    for f in "$SRC"/lib/*; do [ "${f##*/}" = snapshot.sh ] || ln -s "$f" "$e/conveyor/lib/" || exit 1; done
    # shellcheck disable=SC2016 # the engine's own variables
    printf '. %q || return 1\nsnapshot() { snapfacts && (PYTHONPATH=%q exec python3 -S -m pylib.snapshot "$ST" "${SNAPARGS[@]}" < /dev/null); }\n' \
      "$SRC/lib/snapshot.sh" "$SRC" > "$e/conveyor/lib/snapshot.sh" ) || fail "the engine with pylib.snapshot's build could not be made in $e"
}

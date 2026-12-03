# SPDX-License-Identifier: Apache-2.0
# A snapshot case run with both builds: the bash build (snapshot(), lib/snapshot.sh), which CONVEYOR_PY_VERIFY=1 holds
# pylib.snapshot's to, as `conveyor.sh snapshot` built it before pylib.snapshot did, and pylib.snapshot's
# (pylib/snapshot/assemble.py), called directly, as `conveyor.sh snapshot` calls it when no daemon runs, or behind
# `conveyor.sh snapshot` (snaploop). Each case file that uses it sources this file.

# snapboth <body>: runs the case's <body> twice, each from a fixture of its own (its setup in $T/$CASE/<build>, which a
# failure names): with SNAPBUILD=sh, then with SNAPBUILD=py. Both must pass. Each run is a subshell: the first leaves
# none of its variables, functions or descriptors to the second. The run's engine for snaploop is made before its
# body runs, so two calls the body starts at once never both make it.
snapboth() {
  local c=$CASE b
  for b in sh py; do ( CASE=$c/$b SNAPBUILD=$b; snapeng; "$1" ) || exit 1; done
}
# snapfresh: a whole snapshot by the case's build (SNAPBUILD), printed, its notices on stderr: sh or not set,
# `conveyor.sh snapshot --fresh` (snaploop); py, `python3 -S -m pylib.snapshot` on the facts the engine gives it
# (snapfacts(), lib/snapshot.sh), in the engine as `conveyor.sh snapshot` loads it (its SNAPLIBS, commands/snapshot.sh).
snapfresh() {
  [ "${SNAPBUILD:-}" = py ] || { snaploop snapshot --fresh; return; }
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
    . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^SNAPLIBS=' "$SRC/commands/snapshot.sh")" && [ -n "${SNAPLIBS:-}" ] \
      || { echo "snapfresh: the engine could not be loaded" >&2; exit 9; }
    # shellcheck source=/dev/null # the engine's lib files SNAPLIBS names, in that order
    for l in $SNAPLIBS; do . "$SRC/lib/$l.sh" || exit 9; done
    names && snapfacts || { echo "snapfresh: the facts of pylib.snapshot could not be read" >&2; exit 9; }
    # Not exec: a case's python3 function (snapsum_route(), snapsum.test.sh) runs before the program on PATH.
    PYTHONPATH=$SRC python3 -S -m pylib.snapshot "$ST" "${SNAPARGS[@]}" < /dev/null )
}
# snaploop <args>: `conveyor.sh <args>` as loop (lib.sh) runs it; with SNAPBUILD set, in the case's engine of its build
# (snapeng): sh, one whose `conveyor.sh snapshot` builds with the bash build; py, one whose snapshot() (lib/snapshot.sh)
# is pylib.snapshot's build on the facts the engine gives it (snapfacts()), as snapfresh calls it, so the writer a
# reader starts (snapwriter(), commands/snapshot.sh) and a --fresh call build with it. With none, loop itself.
snaploop() {
  [ -n "${SNAPBUILD:-}" ] || { loop "$@"; return; }
  [ -e "$T/$CASE/eng/conveyor/lib/snapshot.sh" ] || fail "the engine of the case's build was not made (snapeng)"
  CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$T/$CASE/eng/conveyor/conveyor.sh" "$@"
}
# snapeng: makes the case's engine of its build (SNAPBUILD) in $T/$CASE/eng: each file of the checkout linked but
# conveyor/lib/snapshot.sh, which sources the real one and then gives, for sh, snapbuild() (commands/snapshot.sh, which
# sources the lib files after it gives its own) the bash build's body; for py, snapshot() pylib.snapshot's.
snapeng() {
  local e=$T/$CASE/eng
  local body='snapbuild() { snapshot; }'
  # shellcheck disable=SC2016 # the engine's own variables
  [ "${SNAPBUILD:-sh}" = sh ] \
    || printf -v body 'snapshot() { snapfacts && (PYTHONPATH=%q exec python3 -S -m pylib.snapshot "$ST" "${SNAPARGS[@]}" < /dev/null); }' "$SRC"
  ( shopt -s dotglob nullglob; mkdir -p "$e/conveyor/lib" || exit 1
    for f in "$SRC"/../*; do [ "$f" -ef "$SRC" ] || ln -s "$f" "$e/" || exit 1; done
    for f in "$SRC"/*; do [ "$f" -ef "$SRC/lib" ] || ln -s "$f" "$e/conveyor/" || exit 1; done
    for f in "$SRC"/lib/*; do [ "${f##*/}" = snapshot.sh ] || ln -s "$f" "$e/conveyor/lib/" || exit 1; done
    printf '. %q || return 1\n%s\n' "$SRC/lib/snapshot.sh" "$body" > "$e/conveyor/lib/snapshot.sh" ) \
    || fail "the engine of the build ${SNAPBUILD:-sh} could not be made in $e"
}

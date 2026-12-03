# SPDX-License-Identifier: Apache-2.0
# Case helpers from releaserun.test.sh that other case files use too: each file that uses one sources this file.

# relcall <command...>: runs the command in main ($R) with the snapshot's engine functions loaded, as `loop snapshot --fresh`
# has them.
relcall() {
  # shellcheck source=/dev/null # the snapshot's libraries, by the list snapshot.sh names (SNAPLIBS)
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^SNAPLIBS=' "$SRC/commands/snapshot.sh")" && for l in $SNAPLIBS; do . "$HERE/lib/$l.sh" || exit 1; done && names || exit 1
    cd "$R" && "$@" )
}
# relpy <python expression of f>: the expression, printed as jq -c prints it, with f the snapshot's facts as the engine
# gives them (snapfacts(), lib/snapshot.sh) and pylib.snapshot's release module as release, so a case calls the one
# function it proves (suites(), releasemain() of pylib/snapshot/release.py) and not the whole snapshot. PATH is the
# engine's, with RELPATH before it when set.
relpy() {
  # shellcheck disable=SC2016 # expanded in the engine shell (relcall)
  RELPY=$1 relcall eval 'snapfacts && PATH=${RELPATH:+$RELPATH:}$PATH PYTHONPATH=$HERE python3 -S -c "import sys
from pylib.snapshot import facts, jqv, release
f = facts.Facts(sys.argv[1], facts.parse(sys.argv[3:]))
print(jqv.enc(eval(sys.argv[2])))" "${STATE%/*}" "$RELPY" "${SNAPARGS[@]}"'
}
# relsnap <what> <jq arguments, the test last>: the test holds of the release's entry of the snapshot's suites
# (suites(), pylib/snapshot/release.py). t_relrecord's last check reads it from a whole snapshot.
relsnap() {
  local what=$1 s; shift
  s=$(relpy 'release.suites(f)' | jq -c '.[] | select(.kind == "release")')
  jq -e "$@" <<<"$s" > /dev/null || fail "$what: $s"
}

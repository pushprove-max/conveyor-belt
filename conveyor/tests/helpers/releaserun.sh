# SPDX-License-Identifier: Apache-2.0
# Case helpers from releaserun.test.sh that other case files use too: each file that uses one sources this file.

# relcall <command...>: runs the command in main ($R) with the snapshot's engine functions loaded, as `loop snapshot --fresh`
# has them, so a case calls the one function it proves (suites(), releasemain()) and not the whole snapshot.
relcall() {
  # shellcheck source=/dev/null # the snapshot's libraries, by the list snapshot.sh names (SNAPLIBS)
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^SNAPLIBS=' "$SRC/commands/snapshot.sh")" && for l in $SNAPLIBS; do . "$HERE/lib/$l.sh" || exit 1; done && names || exit 1
    cd "$R" && "$@" )
}
# relsnap <what> <jq arguments, the test last>: the test holds of the release's entry of the snapshot's suites
# (suites(), lib/snapshot.sh). t_relrecord's last check reads it from a whole snapshot.
relsnap() {
  local what=$1 s; shift
  s=$(relcall suites | jq -c '.[] | select(.kind == "release")')
  jq -e "$@" <<<"$s" > /dev/null || fail "$what: $s"
}

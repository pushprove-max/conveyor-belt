# SPDX-License-Identifier: Apache-2.0
# The pack's release.after command (issue 1928): what a project runs once a release is out, for example to commit a
# record that its deploy gate reads. release() (commands/release-prep.sh) calls relafter() once a release, after it has
# pushed main and the tag, and before it makes the GitHub release. A refused release, and one whose push failed, call
# none. It runs only when the suite passed: a release over a failed suite (--anyway) or with none (release-run skip,
# lib/relskip.sh) runs none, and says so.
# The command runs in the main checkout, with the release's facts in its environment:
#   CONVEYOR_RELEASE_VERSION  the version released, X.Y.Z
#   CONVEYOR_RELEASE_COMMIT   the commit the tag vX.Y.Z is on
#   CONVEYOR_RELEASE_SUITE    the state of the conveyor/release-suite status: success
#   CONVEYOR_RELEASE_TESTED   the commit the suite passed on, which holds that status (the merged pull request's head
#                             with Merge PR release, else main's head that is tagged, or that any release commit is made on top of)
# The command may commit and push on top of main: the run's record then names no main (.main), so the Board does not
# show main as moved under the release already made (suites(), lib/snapshot.sh). Its output, both streams, is in
# $CARDS/release/after.out and goes to the release's output; its last line that is not blank is in RELAFTER, for the
# release's last line. A failing command is named there with its exit, and the release stays made: nothing is undone.
# The RELAFTER line also goes to stderr, so the run's record keeps it as a reason (relend()) for the Foreman's report
# (suiteline(), foreman/watch-conveyor.sh); relsaid() prints it at once, before the release's last line.
RELAFTER=''
relaftersay() { echo "conveyor: release: $RELAFTER" >&2; relsaid; }
relafter() { # <version> <tagged commit> <tested commit> <suite state: success | failure | skipped>
  local cmd o rc l
  RELAFTER=''
  packget release.after cmd 2>/dev/null || { RELAFTER='release.after is not run: the pack could not be read'; relaftersay; return 0; }
  [ -n "$cmd" ] || return 0
  [ "$4" = success ] || { RELAFTER="release.after is not run: the release went out $([ "$4" = skipped ] && echo 'without the test suite' || echo 'over a failed suite')"; relaftersay; return 0; }
  relrec '.main = null'
  o=$CARDS/release/after.out
  echo "conveyor: release: v$1 is pushed; release.after runs: $cmd"
  ( cd "$MAIN" || exit; export CONVEYOR_RELEASE_VERSION=$1 CONVEYOR_RELEASE_COMMIT=$2 CONVEYOR_RELEASE_SUITE=$4 CONVEYOR_RELEASE_TESTED=$3; bash -c "$cmd" ) > "$o" 2>&1 < /dev/null; rc=$?
  cat "$o" 2>/dev/null
  l=$(tr -d '\r' < "$o" 2>/dev/null | grep -v '^[[:space:]]*$' | tail -n 1)
  if [ $rc = 0 ]; then RELAFTER="release.after: ${l:-no output}"
  else RELAFTER="release.after failed (exit $rc; the release stays made): ${l:-no output}"; fi
  relaftersay
}

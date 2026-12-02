# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh release-run skip <version> --by <who>` (issue 2070): the owner's release of <version> with no suite run.
# It refuses, and changes nothing, when there are no release notes of <version> (relnonotes(): none in the state folder,
# and none on $REMOTE/$BRANCH) or the tag v<version> exists. release writes the notes into its release commit, as below.
# Then it stops the release run of <version> under way, or the one that waits, as `release-run stop <version>` does
# (releasestop(), lib/fulltest.sh), and runs release (commands/release-prep.sh) here, which the caller has given
# RELSKIP=1 and RELBY=<who>: no suite runs, and every other check of release, its lock, hold and pause (rellock(),
# relhold()), stays as it is. The GitHub release's body gets a "Released without the test suite" section, and the
# run's record skipped: {by, at}.
# Sourced by commands/release-prep.sh.
# Two of release's refusals, which release() reads, and relskip() too before it stops a run: each prints its reason and
# succeeds when it refuses.
reltagged() { git rev-parse -q --verify "refs/tags/v$1" > /dev/null && echo "the tag v$1 already exists"; } # <version>
# The release notes of <version> that release-prep drafts and `release` writes into its release commit as
# docs/releases/<version>.md: one file in the state folder.
relnotesfile() { printf '%s\n' "${STATE%/*}/release/$1.md"; } # <version>
# No notes to release: none saved in relnotesfile(), and none on <commit> (docs/releases/<version>.md committed by hand).
relnonotes() { # <version> <commit> <the commit's name in the reason>
  local f; f=$(relnotesfile "$1")
  [ -z "$(tr -d '[:space:]' 2>/dev/null < "$f")" ] && [ -z "$(git show "$2:docs/releases/$1.md" 2>/dev/null | tr -d '[:space:]')" ] \
    && echo "there are no release notes: $f is missing or empty, and docs/releases/$1.md is not on $3: run release-prep $1, which drafts them there"
}
relskip() { # <version>
  local out rc
  git fetch -q "$REMOTE" "+refs/heads/$BRANCH:refs/remotes/$REMOTE/$BRANCH" 'refs/tags/v*:refs/tags/v*' < /dev/null \
    || { echo "conveyor: release-run: refused, nothing stopped, tagged or released: $REMOTE/$BRANCH could not be read" >&2; return 1; }
  # release's own checks (above), its notes read on $REMOTE/$BRANCH.
  ! { out=$(reltagged "$1") || out=$(relnonotes "$1" "refs/remotes/$REMOTE/$BRANCH" "$REMOTE/$BRANCH"); } || { echo "conveyor: release-run: refused, nothing stopped, tagged or released: $out" >&2; return 1; }
  # 2: no run is under way and none waits, so there is nothing to stop.
  out=$(releasestop "$1" 2>&1); rc=$?
  if [ $rc = 0 ]; then printf '%s\n' "$out"
  elif [ $rc != 2 ]; then printf '%s\n' "$out" >&2; echo "conveyor: release-run: refused, nothing tagged or released: the release run under way is not stopped" >&2; return 1; fi
  relrun release "$1"
}

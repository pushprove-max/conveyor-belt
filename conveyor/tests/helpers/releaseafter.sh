# SPDX-License-Identifier: Apache-2.0
# Case helpers from releaseafter.test.sh that other case files use too: each file that uses one sources this file.
# shellcheck disable=SC2034 # the names set here are read by the case files that source this file

# plainsetup <path>...: after cutsetup, a commit on main that untracks <path> (git rm -r), pushed; O is that commit.
plainsetup() {
  git -C "$R" rm -rq -- "$@" && git -C "$R" commit -qm "untrack $*" && git -C "$R" push -q origin main || fail "the fixture could not be made"
  O=$(git -C "$R" rev-parse HEAD)
}

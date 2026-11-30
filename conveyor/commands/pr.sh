# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh pr merge` (the Board's Merge): the owner merges the open pull request of Land as pr now, whatever the
# rule Merge PR says (prmerge(), lib/push.sh). With a number (the Board's and the pane's Merge send the one their
# confirm showed), only that pull request is merged. With none open and the last one merged, it says so, and exits 0. Exit 2:
# no pull request is open, and none is recorded merged, or the open one is not the number given; 1: GitHub refused the merge (the
# pull request stays open, and the Board shows why); 3: merged, but main or an issue was not brought in line after it.
# --time <zone>: the Board's time zone, which a refusal by GitHub's limit gives its reset time in (mergeone()).
# Sourced by conveyor.sh.
. "$HERE/lib/slots.sh" || exit 1
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/issues.sh" || exit 1
. "$HERE/lib/pick.sh" || exit 1
. "$HERE/lib/session.sh" || exit 1
. "$HERE/lib/testrun.sh" || exit 1
. "$HERE/lib/push.sh" || exit 1
. "$HERE/lib/followups.sh" || exit 1
. "$HERE/lib/flaky.sh" && . "$HERE/lib/testfiles.sh" || exit 1 # testowners(): a flaky case's test file, for its issue's area label (casefile())
. "$HERE/lib/run.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/install.sh" || exit 1
names || exit 1
shift
zone=''
[ "${3:-}" != --time ] || { [ $# = 4 ] && p_zone "$4" && zone=$4 && set -- "$1" "$2"; }
[ "${1:-}" = merge ] && { [ $# = 1 ] || { [ $# = 2 ] && [[ $2 =~ ^[1-9][0-9]{0,8}$ ]]; }; } \
  || { echo "usage: conveyor.sh pr merge [<pull request number> [--time <time zone>]]" >&2; exit 2; }
prmerge button ${2:+"$2"} ${zone:+"$zone"}

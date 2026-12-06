# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh land-branch <branch> [heals-fix | --lint-policy yes]`: a branch landed as a card lands (landbranch(),
# lib/lane.sh), sourced by conveyor.sh. With heals-fix, only the running `heals fix`'s own branch (healsfixlandok(),
# lib/healsfix.sh), with no review and no Test step. With `--lint-policy yes`, the caller's yes to the lint policy files
# the branch changes at the call: its card does not stop for them.
. "$HERE/lib/slots.sh" || exit 1
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/views.sh" || exit 1
. "$HERE/lib/issues.sh" || exit 1
. "$HERE/lib/pick.sh" || exit 1
. "$HERE/lib/session.sh" || exit 1
. "$HERE/lib/review.sh" || exit 1
. "$HERE/lib/testrun.sh" || exit 1
. "$HERE/lib/claim.sh" || exit 1
. "$HERE/lib/push.sh" || exit 1
. "$HERE/lib/followups.sh" || exit 1
. "$HERE/lib/flaky.sh" || exit 1
. "$HERE/lib/testaction.sh" || exit 1
. "$HERE/lib/testfiles.sh" || exit 1
. "$HERE/lib/testrules.sh" || exit 1
. "$HERE/lib/survey.sh" || exit 1
. "$HERE/lib/card.sh" || exit 1
. "$HERE/lib/lane.sh" || exit 1
. "$HERE/lib/run.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/install.sh" || exit 1
. "$HERE/lib/healsfix.sh" || exit 1
names || exit 1
[ -n "${2:-}" ] && { [ $# = 2 ] || { [ $# = 3 ] && [ "$3" = heals-fix ]; } || { [ $# = 4 ] && [ "$3" = --lint-policy ] && [ "$4" = yes ]; }; } \
  || { echo "usage: conveyor.sh land-branch <branch> [--lint-policy yes]" >&2; exit 2; }
[ "${3:-}" != heals-fix ] || healsfixlandok "$2" || exit 2
if [ $# = 4 ]; then landbranch "$2" lint-yes; else landbranch "$2" "${3:-}"; fi

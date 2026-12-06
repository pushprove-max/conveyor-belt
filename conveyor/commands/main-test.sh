# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh main-test`: the whole test on main, when one is due (maintest(), lib/followups.sh): what `serve` looks
# at once a minute while the rule rules.nightly is on. This call is the owner's own, so it runs with the rule off too.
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
. "$HERE/lib/fulltest.sh" || exit 1
. "$HERE/lib/run.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/install.sh" || exit 1
names || exit 1
[ $# = 1 ] || { echo "usage: conveyor.sh main-test" >&2; exit 2; }; maintest now

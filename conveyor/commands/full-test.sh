# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh full-test [--no-cache] [push]`: the full test suite on main, from the Board: run alone, or behind a push
# of what landed (fulltest(), lib/fulltest.sh); `full-test stop` ends the run under way (fullstop(), lib/fullstop.sh).
# Also `conveyor.sh push-now`: what landed, pushed as the loop pushes it, with no full test run (pushnow()); and
# `conveyor.sh push-anyway`: what landed, pushed with no test file run (pushanyway(), lib/pushanyway.sh). Sourced by conveyor.sh.
. "$HERE/lib/slots.sh" || exit 1
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/issues.sh" || exit 1
. "$HERE/lib/pick.sh" || exit 1
. "$HERE/lib/session.sh" || exit 1
. "$HERE/lib/testrun.sh" || exit 1
. "$HERE/lib/push.sh" || exit 1
. "$HERE/lib/followups.sh" || exit 1
. "$HERE/lib/flaky.sh" || exit 1
. "$HERE/lib/testfiles.sh" || exit 1
. "$HERE/lib/fulltest.sh" || exit 1
. "$HERE/lib/testaction.sh" || exit 1 # taend(), which ends a stopped run's processes (fulltest()); taheld() for pushanyway()
. "$HERE/lib/run.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/install.sh" || exit 1
names || exit 1
case $1:${2:-}:$# in
  push-now:*) shift; pushnow "$@" ;;
  push-anyway:*) shift; pushanyway "$@" ;;
  full-test:stop:2) fullstop ;;
  *) shift; fulltest "$@" ;;
esac

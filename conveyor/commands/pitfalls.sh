# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh pitfalls`: the classes of accepted review findings that repeat across cards, each with a proposed line
# for the card rules (pitfalls(), lib/pitfalls.sh). Records the judge's usage. Sourced by conveyor.sh.
. "$HERE/lib/slots.sh" || exit 1 # slot_keepwords(), which ocrun() and agyro() call for an OpenCode or agy judge
. "$HERE/lib/prompts.sh" || exit 1
. "$HERE/lib/control.sh" || exit 1
. "$HERE/lib/issues.sh" || exit 1
. "$HERE/lib/pick.sh" || exit 1
. "$HERE/lib/session.sh" || exit 1 # loginfallback() and agy's agyready(), which askmodel() calls
. "$HERE/lib/review.sh" || exit 1 # ocrun(), which askmodel() calls for an OpenCode judge
. "$HERE/lib/followups.sh" || exit 1
. "$HERE/lib/run.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/install.sh" || exit 1
. "$HERE/lib/pitfalls.sh" || exit 1
names || exit 1
[ $# = 1 ] || { echo "usage: conveyor.sh pitfalls" >&2; exit 2; }
pitfalls

# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh tuning --json`: a read-only scan of the settings of this machine that slow down tools, hooks and tests,
# printed as JSON (tuning(), lib/tuning.sh). It changes nothing. Sourced by conveyor.sh.
. "$HERE/lib/tuning.sh" || exit 1
[ $# = 2 ] && [ "$2" = --json ] || { echo "usage: conveyor.sh tuning --json" >&2; exit 2; }
tuning

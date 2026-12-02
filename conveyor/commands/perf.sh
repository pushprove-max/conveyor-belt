# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh perf --json`: the host's load now, its readings and the processes that use it most, as one JSON object
# (perf_json, lib/perf.sh). Sourced by conveyor.sh.
. "$HERE/lib/busy.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/perf.sh" || exit 1
[ $# = 2 ] && [ "$2" = --json ] || { echo "usage: conveyor.sh perf --json" >&2; exit 2; }
perf_json

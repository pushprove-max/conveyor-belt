# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh perf --json`: the host's load now, its readings and the processes that use it most, as one JSON object
# (perf_json, lib/perf.sh). `conveyor.sh perf --sample`: one sample of the host's readings appended to the ring
# perf.jsonl in the state folder (perf_sample). Sourced by conveyor.sh.
. "$HERE/lib/busy.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/tuning.sh" || exit 1
. "$HERE/lib/perf.sh" || exit 1
[ $# = 2 ] && [[ $2 == --json || $2 == --sample ]] || { echo "usage: conveyor.sh perf --json | --sample" >&2; exit 2; }
if [ "$2" = --sample ]; then perf_sample "$ST/perf.jsonl"; else perf_json; fi

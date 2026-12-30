# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh perf --json`: the host's load now, its readings and the processes that use it most, as one JSON object
# (perf_json, lib/perf.sh). `conveyor.sh perf --sample`: one sample of the host's readings appended to the ring
# perf.jsonl in the state folder (perf_sample). `conveyor.sh perf --range <range> --json` (or `--json --range
# <range>`): the same object with the AI CLIs', the pipeline's and the ring's readings of that range (perf_rangejson).
# Sourced by conveyor.sh.
. "$HERE/lib/busy.sh" || exit 1
. "$HERE/lib/machine.sh" || exit 1
. "$HERE/lib/tuning.sh" || exit 1
. "$HERE/lib/slots.sh" || exit 1 # slot_pool and slot_used, the test slots of perf_rangejson
. "$HERE/lib/session.sh" || exit 1 # rollout(), the Codex session file of a session's output, and AGYUSE, APISTATUS, APIERROR and CPDEFS (perf_streamread)
. "$HERE/lib/testfiles.sh" || exit 1 # HISTFROM, the test lines' runs of the range (perf_pipe)
. "$HERE/lib/perf.sh" || exit 1
case $#:${2:-}:${3:-}:${4:-} in
  2:--json::) perf_json ;;
  2:--sample::) perf_sample "$ST/perf.jsonl" ;;
  4:--range:*:--json) perf_rangejson "$3" "$ST/perf.jsonl" ;;
  4:--json:--range:*) perf_rangejson "$4" "$ST/perf.jsonl" ;;
  *) echo "usage: conveyor.sh perf --json | --sample | --range 5m|1h|24h|7d --json" >&2; exit 2 ;;
esac

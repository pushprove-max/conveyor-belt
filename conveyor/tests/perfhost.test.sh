#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: `conveyor.sh perf --json` run once on this host. Its readings come from the host's CPU, memory and
# processes, which change with no tracked file changed, so the pack's test.files marks this file noCache: a kept pass
# would say nothing of this run's host. The fixture cases of the same readings are perf.test.sh's.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bugs: `perf --json` was not a command, or printed no JSON, or left out the busy processes by card and step (top) or
# the host's memory; `perf --sample` was not a command, or kept no sample in the state folder. A smoke run on this host: a fixture cannot show that the command, the real /proc or macOS tools
# and busy_work come together. Its readings vary, so it checks only what any host gives.
t_perfcli() {
  setup '[]'
  local out
  out=$(loop perf --json 2>&1) || fail "conveyor.sh perf --json failed: $out"
  jq -e '(.os | IN("Linux", "macOS")) and .lookSec == 1 and (.time | test("^[0-9-]{10}T[0-9:]{8}Z$")) and .ramGB.total > 0
    and (.cpu.user | type) == "number" and (.top.groups | type) == "array" and (.top.other | type) == "array"' <<<"$out" > /dev/null \
    || fail "conveyor.sh perf --json: want os, lookSec, time, ramGB, cpu and top, got $out"
  out=$(loop perf 2>&1) && fail "conveyor.sh perf with no --json did not fail: $out"
  grep -q 'usage: conveyor.sh perf --json | --sample' <<<"$out" || fail "conveyor.sh perf with no --json does not give its usage: $out"
  out=$(loop perf --sample 2>&1) || fail "conveyor.sh perf --sample failed: $out"
  out=$(cat "$ST/perf.jsonl" 2>&1)
  jq -se 'length == 1 and (.[0].t | type) == "number" and .[0].ramT > 0' <<<"$out" > /dev/null \
    || fail "conveyor.sh perf --sample: want one sample with t and ramT in the state folder's perf.jsonl, got $out"
}

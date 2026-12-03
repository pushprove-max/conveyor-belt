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
. "$(dirname "${BASH_SOURCE[0]}")/helpers/shaccel.sh"

# Bugs: `perf --json` was not a command, or printed no JSON, or left out the busy processes by card and step (top) or
# the host's memory; `perf --sample` was not a command, or kept no sample in the state folder; `perf --range <range>
# --json`, or `--json --range <range>`, was not a command, or left out the host's readings or the range's, or took a
# range other than the four. A smoke run on this host: a fixture cannot show that the command, the real /proc or macOS tools,
# busy_work and the state folder's readers come together. Its readings vary, so it checks only what any host gives.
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
  out=$(loop perf --range 5m --json 2>&1) || fail "conveyor.sh perf --range 5m --json failed: $out"
  jq -e '.range == "5m" and (.since | test("^[0-9-]{10}T[0-9:]{8}Z$")) and .ramGB.total > 0 and (.top.groups | type) == "array"
    and (.ai | type) == "object" and (.pipeline.wallSec | type) == "object" and .trend.stepSec == 60 and (.trend.points | length) == 1' <<<"$out" > /dev/null \
    || fail "conveyor.sh perf --range 5m --json: want range, since, the host's readings, top, ai, pipeline and the trend of the sample just kept, got $out"
  out=$(loop perf --json --range 7d 2>&1) || fail "conveyor.sh perf --json --range 7d failed: $out"
  jq -e '.range == "7d" and .trend.stepSec == 3600' <<<"$out" > /dev/null || fail "conveyor.sh perf --json --range 7d: want the 7d range, got $out"
  out=$(loop perf --range 2h --json 2>&1) && fail "conveyor.sh perf --range 2h did not fail: $out"
  grep -q "the range '2h' is not one of 5m, 1h, 24h, 7d" <<<"$out" || fail "conveyor.sh perf --range 2h does not name the ranges: $out"
}

# Issue 2671: perf_json gave busy_work --json's output to jq as one argument, and Linux refuses one over 128 KiB, so
# `conveyor.sh perf --json` exited 126 with no reading while a busy process had a long command line. Through the
# dispatcher, as the Board runs it: the command sources lib/busy.sh itself, so no function stub reaches it, and a ps on
# PATH gives the busy process a 210 KB command line (busy_work --json then prints over 200 KB). The busy process is a
# real one, a CPU loop: busy_table reads each process's CPU from /proc on Linux, which no stub replaces. The command
# runs with no jq builtin (shaccel_env): the builtin has no argument limit and the engine does not load it.
t_perfbigcli() {
  setup '[]'
  local b=$T/$CASE/bin out rc spin
  mkdir -p "$b" && head -c 210000 /dev/zero | tr '\0' x > "$T/$CASE/long" || fail "the long command line could not be written"
  ( while :; do :; done ) &
  spin=$!
  printf '#!/bin/sh\ncase "$*" in\n  "-A -o pid= -o args=") printf "%%s " %s; cat "%s"; echo ;;\n  "-A -o pid= -o ppid= -o pcpu= -o rss= -o args=") printf "%%s 1 50.0 1000 " %s; cat "%s"; echo ;;\n  *) exec "%s" "$@" ;;\nesac\n' \
    "$spin" "$T/$CASE/long" "$spin" "$T/$CASE/long" "$(command -v ps)" > "$b/ps" && chmod +x "$b/ps" || fail "the ps stub could not be written"
  out=$(shaccel_env "PATH=$b:$PATH" "CONVEYOR_MAIN=$R" "CONVEYOR_CARDS=$T/$CASE/cards" bash "$SRC/conveyor.sh" perf --json 2>&1); rc=$?
  kill "$spin"; wait "$spin" 2> /dev/null
  [ "$rc" = 0 ] || fail "conveyor.sh perf --json with a busy process of a 210 KB command line: want exit 0, got $rc: $(head -c 400 <<<"$out")"
  jq -e --argjson p "$spin" '(.top | type) == "object" and ([.top.other[] | select(.pid == $p) | .command | length] == [210000])' <<<"$out" > /dev/null \
    || fail "conveyor.sh perf --json with a busy process (pid $spin) of a 210 KB command line: want top with its whole command, got $(head -c 400 <<<"$out")"
}

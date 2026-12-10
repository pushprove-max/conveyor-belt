#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: `conveyor.sh machine-restart` (lib/machine.sh) and the restart's marker.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bug it catches (self-heals list): a second machine-restart, while the first one's restart had begun (its marker's
# go), said that `machine-restart --cancel` stops it, which restartcancel() refuses. The marker names this test's
# shell, which lives; with go it says the restart cannot be stopped, with no go it names --cancel.
t_machinerestartgoing() {
  local m out st
  setup '[]'
  m=$XDG_CONFIG_HOME/conveyor/machine
  mkdir -p "$m" && jq -n --arg m "$R" '{records: [{repo: "belt", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && st=$(. "$SRC/lib/portable.sh" && p_started "$$") && [ -n "$st" ] || fail "the host file or this shell's start could not be read"
  jq -cn --argjson p "$$" --arg t "$st" '{pid: $p, started: $t, since: "2026-11-01T00:00:00Z", go: true}' > "$m/restart.json" || fail "the marker could not be written"
  out=$(loop machine-restart 2>&1) && fail "machine-restart with a restart begun exited 0: $out"
  [[ $out == *"restarts already (pid $$): the restart cannot be stopped"* && $out != *--cancel* ]] \
    || fail "machine-restart with a restart begun (go) did not say it cannot be stopped, or named --cancel: $out"
  jq -c 'del(.go)' "$m/restart.json" > "$m/restart.new" && mv "$m/restart.new" "$m/restart.json" || fail "the marker could not be written"
  out=$(loop machine-restart 2>&1) && fail "machine-restart with a restart waiting exited 0: $out"
  [[ $out == *"already waits (pid $$); conveyor.sh machine-restart --cancel stops it"* ]] || fail "machine-restart with a restart waiting did not name --cancel: $out"
}

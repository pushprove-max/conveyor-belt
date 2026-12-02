#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The Foreman's status (watch-conveyor.sh --status) of a card whose build session asked the owner a decision (its belt
# step decision: lib/decision.sh). Apart from status.test.sh, which is at its 600 lines, with the same fixture.
# Bug caught: such a card waits for the owner with no time limit, and the status named it by the bare step, so
# nothing said that it waits on the owner's answer. It is shown as "waits for your decision"; another step as before.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_LAUNCH CONVEYOR_MAIN CLAUDE_PROJECT_DIR
fail() { echo "FAIL [status-decision]: $*" >&2; exit 1; }
M=$T/alpha
export XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data HOME=$T/home CONVEYOR_FOREMAN_DIR=$T/state/foreman
export CONVEYOR_FOREMAN_NOW; CONVEYOR_FOREMAN_NOW=$(jq -n '"2026-11-15T12:00:00Z" | fromdate')
mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$M/.conveyor" && git init -q "$M" && echo '{}' > "$M/.conveyor/project.json" \
  && jq -n --arg s "$T/state" --arg m "$M" '{stateDir: $s, records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
  || fail "the fixture was not made"
export CONVEYOR_FOREMAN_ASK="cat $T/snap"
jq -n '{belt: [{card: "c3", issue: 3, title: "Pick a file", step: "decision", stepAt: "2026-11-15T11:48:00Z"},
    {card: "c4", issue: 4, title: "Add a field", step: "build", stepAt: "2026-11-15T11:48:00Z"}],
  queue: {next: [{issue: 99}], waiting: []}, open: {held: []}, suites: [],
  health: {time: "2026-11-15T12:00:00Z", loop: true, gh: true, blocked: [], waiting: [], stuck: [], pushFailingSince: null}}' > "$T/snap" \
  || fail "the snapshot was not made"
out=$(CONVEYOR_MAIN=$M bash "$SRC/watch-conveyor.sh" --status 2>&1) || fail "the status failed: $out"
grep -qxF '  #3 waits for your decision 12m Pick a file' <<<"$out" && grep -qxF '  #4 build 12m Add a field' <<<"$out" \
  || fail "the status of a belt with #3 in step decision and #4 in build does not show #3 as waiting for your decision, or #4 in its build: $out"
echo "ok [status-decision]"

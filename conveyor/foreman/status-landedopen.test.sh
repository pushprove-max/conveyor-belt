#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The Foreman's status (watch-conveyor.sh --status) of an issue whose card landed and that stays open for unmet
# Done-when items (the snapshot's open.held landedOpen, pylib/snapshot/snapopen.py). Apart from status.test.sh, which
# is at its 600 lines, with the same fixture as status-relskip.test.sh.
# Bug caught: such an issue showed in the held line as "card landed", with the issues that wait for the owner, so the
# owner could not see which held issues truly waited for them and which were shipped.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_LAUNCH CONVEYOR_MAIN CLAUDE_PROJECT_DIR
fail() { echo "FAIL [status-landedopen]: $*" >&2; exit 1; }
M=$T/alpha
export XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data HOME=$T/home CONVEYOR_FOREMAN_DIR=$T/state/foreman
export CONVEYOR_FOREMAN_NOW; CONVEYOR_FOREMAN_NOW=$(jq -n '"2026-12-01T04:00:00Z" | fromdate')
mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$M/.conveyor" && git init -q "$M" && echo '{}' > "$M/.conveyor/project.json" \
  && jq -n --arg s "$T/state" --arg m "$M" '{stateDir: $s, records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
  || fail "the fixture was not made"
export CONVEYOR_FOREMAN_ASK="cat $T/snap"
# #31 and #32: landed, open for 2 and 1 items, nothing else holds them. #33: your hold and a landed card with an open
# item: it waits for the owner, so it stays in the held line. #34: a landedOpen that is not a whole number of 1 or more
# (a snapshot of another shape) is read as none.
jq -n '{belt: [], queue: {next: [], waiting: []}, suites: [],
  open: {held: [
    {issue: 31, landedOpen: 2, reasons: [{kind: "card", step: "landed", card: "c31", open: 2}]},
    {issue: 32, landedOpen: 1, reasons: [{kind: "card", step: "landed", card: "c32", open: 1}]},
    {issue: 33, landedOpen: null, reasons: [{kind: "you"}, {kind: "card", step: "landed", card: "c33", open: 1}]},
    {issue: 34, landedOpen: "2", reasons: [{kind: "card", step: "landed", card: "c34"}]}]},
  health: {time: "2026-12-01T04:00:00Z", loop: true, gh: true, blocked: [], waiting: [], stuck: [], pushFailingSince: null}}' > "$T/snap" \
  || fail "the snapshot was not made"
OUT=$(CONVEYOR_MAIN=$M bash "$SRC/watch-conveyor.sh" --status 2>&1) || fail "the status failed: $OUT"
grep -qxF 'landed, open: #31 (landed, open for 2 item(s)) #32 (landed, open for 1 item(s))' <<<"$OUT" \
  || fail "the status does not name #31 and #32 as landed, open for their items: $OUT"
grep -qxF 'held: #33 (your hold: control release; card landed) #34 (card landed)' <<<"$OUT" \
  || fail "the held line does not hold #33 (your hold) and #34 (landedOpen not a number) alone: $OUT"
grep -E '^(needs you|held):.*#3[12]\b' <<<"$OUT" && fail "#31 or #32 is in a list of what waits for the owner: $OUT"
echo "ok [status-landedopen]"

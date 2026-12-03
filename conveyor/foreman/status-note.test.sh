#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The Foreman's status (watch-conveyor.sh --status) of a snapshot read that works and gives a note on its stderr. Apart
# from status.test.sh, which is at its 600 lines, with the same fixture as status-relskip.test.sh.
# Bug caught: the note a snapshot gives once (a set-aside record whose card's lines moved: qsay(), lib/views.sh, which
# marks it said) went to a temporary file the status deleted unread, and no later read, `conveyor.sh check` too, said it.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_LAUNCH CONVEYOR_MAIN CLAUDE_PROJECT_DIR
fail() { echo "FAIL [status-note]: $*" >&2; exit 1; }
M=$T/alpha
export XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data HOME=$T/home CONVEYOR_FOREMAN_DIR=$T/state/foreman
export CONVEYOR_FOREMAN_NOW; CONVEYOR_FOREMAN_NOW=$(jq -n '"2026-12-01T04:00:00Z" | fromdate')
mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$M/.conveyor" && git init -q "$M" && echo '{}' > "$M/.conveyor/project.json" \
  && jq -n --arg s "$T/state" --arg m "$M" '{stateDir: $s, records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
  && jq -n '{belt: [], queue: {next: [], waiting: []}, open: {held: []}, suites: [],
    health: {time: "2026-12-01T04:00:00Z", loop: true, gh: true, blocked: [], waiting: [], stuck: [], pushFailingSince: null}}' > "$T/snap" \
  || fail "the fixture was not made"
N='conveyor: a set-aside record of card c9 passes the record check now, but it stays in q.jsonl'
# stub: not a claude, codex, opencode or gh stub: CONVEYOR_FOREMAN_ASK (foreman/lib.sh ask) is the seam for a Conveyor command.
export CONVEYOR_FOREMAN_ASK="cat $T/snap; echo '$N' >&2"
OUT=$(CONVEYOR_MAIN=$M bash "$SRC/watch-conveyor.sh" --status 2>/dev/null) || fail "the status failed: $OUT"
grep -qxF "alpha: $N" <<<"$OUT" || fail "the status of a snapshot that read with the note '$N' on its stderr does not show it on its output: $OUT"
grep -q 'a new one failed' <<<"$OUT" && fail "the status of a snapshot that read says it failed: $OUT"
echo "ok [status-note]"

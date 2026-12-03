#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The Foreman's status (watch-conveyor.sh --status) while a release waits on its notes card and the loop is paused.
# Apart from status.test.sh, which is at its 600 lines, with the same fixture.
# Bug caught (#1986 follow-up): release-prep queued its notes card on a paused belt, an older engine picked no card
# under the pause, and the status still showed the release as "waiting on no commit yet": nobody was told the notes
# card waits for the paused loop. Each case below changes one input of that line from the snapshot that shows it.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_LAUNCH CONVEYOR_MAIN CLAUDE_PROJECT_DIR
fail() { echo "FAIL [status-relnotes]: $*" >&2; exit 1; }
M=$T/alpha X=c20261130T035131-alpha-0
export XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data HOME=$T/home CONVEYOR_FOREMAN_DIR=$T/state/foreman
export CONVEYOR_FOREMAN_NOW; CONVEYOR_FOREMAN_NOW=$(jq -n '"2026-11-30T04:00:00Z" | fromdate')
mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$M/.conveyor" && git init -q "$M" && echo '{}' > "$M/.conveyor/project.json" \
  && jq -n --arg s "$T/state" --arg m "$M" '{stateDir: $s, records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
  || fail "the fixture was not made"
export CONVEYOR_FOREMAN_ASK="cat $T/snap"
LINE="release: notes card $X waits for the paused loop"
# status <jq filter>: the status of the paused snapshot with release 1.1.0 waiting on notes card X, queued at 03:51:31
# and not picked, changed by the filter; its output is in OUT.
status() {
  jq -n --arg x "$X" '{belt: [], queue: {next: [], waiting: [], cards: [
      {card: "c20261130T035000-alpha-0", title: "y", created: "2026-11-30T03:50:00Z"},
      {card: $x, title: "Release notes 1.1.0: add them", created: "2026-11-30T03:51:31Z"}]},
    open: {held: []}, control: {mode: "pause"},
    suites: [{kind: "release", version: "1.1.0", step: "release-prep", sha: null, since: "2026-11-30T03:50:00Z", ended: "2026-11-30T03:51:31Z",
      state: "waiting", notes: {card: $x, then: "prep", mode: null, machine: null}, moved: false, reasons: []}],
    health: {time: "2026-11-30T04:00:00Z", loop: true, gh: true, blocked: [], waiting: [], stuck: [], pushFailingSince: null}} | '"$1" > "$T/snap" \
    || fail "the snapshot was not made ($1)"
  OUT=$(CONVEYOR_MAIN=$M bash "$SRC/watch-conveyor.sh" --status 2>&1) || fail "the status failed ($1): $OUT"
}
status .
[ "$(grep -cxF "$LINE" <<<"$OUT")" = 1 ] \
  || fail "paused, with notes card $X queued 8 minutes ago and not picked, the status does not say once that it waits for the paused loop: $OUT"
# Bug caught: the cases far from the two-minute mark still passed with any threshold between 1 and 8 minutes.
status '.queue.cards[1].created = "2026-11-30T03:58:00Z"'
grep -qxF "$LINE" <<<"$OUT" || fail "with notes card $X queued exactly 2 minutes ago, the status does not say it waits for the paused loop: $OUT"
status '.queue.cards[1].created = "2026-11-30T03:58:01Z"'
! grep -qF "$X waits" <<<"$OUT" || fail "with notes card $X queued 1 minute 59 seconds ago, the status already says it waits for the paused loop: $OUT"
status '.queue.cards |= .[:1]'
! grep -qF "$X waits" <<<"$OUT" || fail "with notes card $X no longer queued (picked), the status says it waits for the paused loop: $OUT"
status '.control.mode = "stop"'
! grep -qF "$X waits" <<<"$OUT" || fail "with the loop stopped, not paused, the status says notes card $X waits for the paused loop: $OUT"
status '.suites[0].state = "passed"'
! grep -qF "$X waits" <<<"$OUT" || fail "with release 1.1.0 no longer waiting, the status says notes card $X waits for the paused loop: $OUT"
status '.queue.cards[1].created = "not a time"'
! grep -qF "$X waits" <<<"$OUT" || fail "with notes card $X queued at a time that does not read, the status says it waits for the paused loop: $OUT"
status 'del(.queue.cards) | .suites[0].notes = null'
! grep -qF "waits for the paused loop" <<<"$OUT" || fail "with no queued cards and no notes card, the status names a notes card: $OUT"
grep -qF "alpha: 0 on the belt" <<<"$OUT" || fail "with no queued cards and no notes card, the status lost its belt line: $OUT"
echo "ok [status-relnotes]"

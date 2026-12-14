#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The page parts that a --publish builds from parts kept by an earlier cycle (panels(), dashboard_panels.sh), called
# straight on fixture parts: no collect, no host. Each case is one figure that a kept part made wrong until the next
# cycle rebuilt it. The clock is fixed (NOW, TZ=UTC), so no case reads the host's.
set -euo pipefail
# iso's date -d is a GNU call: on macOS it runs Homebrew's, as Conveyor's do (portable.sh).
. "$(dirname "$0")/../../../conveyor/lib/portable.sh"; p_tools
SOURCE=$(git rev-parse --show-toplevel)
HERE=$SOURCE/.claude/scripts
T=$(cd "$(mktemp -d "${TMPDIR:-/tmp}"/dashboard-panels-test.XXXXXX)" && pwd -P)
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
export TZ=UTC
RUN=$T NOW=1796817600 # 2026-12-09T12:00:00Z
export OUT=$T # panels() reads its update.json
iso() { date -u -d "@$1" +%Y-%m-%dT%H:%M:%SZ; }
foreman_notes() { echo '{}'; }
# shellcheck source=.claude/scripts/dashboard_panels.sh
. "$HERE/dashboard_panels.sh"
AT=$(iso "$NOW")

# snap [<overrides>] -- one record's snapshot, empty and healthy unless overridden; its day is the build machine's.
snap() {
  jq -cn --arg now "$AT" --argjson o "${1:-"{}"}" '{time: $now, day: ($now | .[:10]), needsYou: {waiting: [], blocked: [], before: []}, belt: [], queue: {next: []},
    landed: [], landedCount: 0, health: {time: $now, loop: true, newest: $now, blocked: [], waiting: [], stuck: [], unpushed: [], builderCap: 3},
    cost: {today: 0, week: 0, perLanded: null, landedAfter: {"1": 0, "2": 0, "3": 0, more: 0}, unpricedSteps: 0, cards: []}} * $o'
}
# parts <limit part> <snapshot> [<snapshot>] -- the kept parts in $RUN, one record a snapshot.
parts() {
  local lim=$1; shift
  printf '%s\n' "$@" | jq -cs '{host: {name: "devbox"}, reachable: true, error: null, records: [to_entries[] | {repo: "p\(.key)", steered: (.key == 0), snap: .value}]}' > "$RUN/conveyor.json"
  printf '%s\n' "$lim" > "$RUN/limit.json"
  echo '{"decisions": null, "unsent": []}' > "$RUN/decisions.json"
  echo '{"error": null, "records": []}' > "$RUN/lanes.json"
  echo '{"error": null, "foremen": []}' > "$RUN/foremen.json"
}
q() { local o; o=$(panels | jq -c "$1") || fail "the parts were not built ($1)"; [ "$o" = "$2" ] || fail "$3: $1 gave $o, not $2"; }

# The generic entries lost the origin of a held card without an issue.
parts '{"limit": null}' "$(snap '{"needsYou":{"heldCards":[{"card":"a","label":"Review follow-up of #7"}]}}')"
q '.panels.needs.data.entries.heldCards | map([.repo,.card,.label])' '[["p0","a","Review follow-up of #7"]]' "missing held card origin"

# Publishing dropped triage from rebuilt rows and the steered record's autopilot.
parts '{"limit": null}' "$(snap '{"autopilot":{"on":false,"standing":["first-test-retry"]},
  "needsYou":{"blocked":[{"card":"a","triage":{"safe":false}}],
    "engine":{"triage":{"diag":"update"}},"testRules":{"triage":{"diag":"cap"}},
    "prices":{"models":["m"],"triage":{"diag":"price"}}}}')" "$(snap '{"autopilot":{"on":true}}')"
q '.panels.needs.data | [.autopilot, .cards.blocked[0].triage, .entries.blocked[0].triage,
   .engines[0].triage.diag, .testRules[0].triage.diag, .prices[0].triage.diag]' \
  '[{"on":false,"standing":["first-test-retry"]},{"safe":false},{"safe":false},"update","cap","price"]' "Needs You lost snapshot data"

# A push must not offer another repo's PR, or a shut follow-up a direct dependency's remove action.
parts '{"limit": null}' "$(snap '{"health":{"landingPr":{"number":12}}}')" \
  "$(snap '{"health":{"landingPr":{"number":416,"url":"https://example.com/pull/416"}},
    "needsYou":{"blocked":[{"card":"b","push":true}],
      "shutDeps":[{"issue":422,"dependency":409,"direct":true},{"issue":422,"dependency":410,"direct":false}]}}')"
q '.panels.needs.data | [(.cards.blocked[] | [.repo,.landingPr]), (.entries.shutDeps[] | [.issue,.dependency,.direct])]' \
  '[["p1",{"number":416,"url":"https://example.com/pull/416"}],[422,409,true],[422,410,false]]' "Wrong push or dependency target"

# Publishing must keep each Conveyor's guard windows even when another snapshot has none.
parts '{"limit": null}' "$(snap)" "$(snap '{"metrics":{"guardWindows":[{"holds":2}]}}')"
q '[.panels.metrics.data.records[].guardWindows]' '[[],[{"holds":2}]]' "guard windows lost or assigned to the wrong Conveyor"

# Bug it catches: a --publish after the weekly reset sent last week's limit readings as this week's (limitHistory),
# as the kept limit part still held them; a part whose reset is still ahead keeps its readings.
ROWS='[{"at": "2026-12-08T10:00:00Z", "pct": 80}]'
parts "{\"limit\": {\"usedPct\": 80, \"resetsAt\": \"$(iso $((NOW - 600)))\", \"history\": $ROWS}}" "$(snap)"
q '.panels.metrics.data.limitHistory' '[]' "a limit part from before the reset sends no reading of the week before"
parts "{\"limit\": {\"usedPct\": 80, \"resetsAt\": \"$(iso $((NOW + 600)))\", \"history\": $ROWS}}" "$(snap)"
q '.panels.metrics.data.limitHistory' "$(jq -c . <<<"$ROWS")" "a limit part of this week keeps its readings"

# Bug it catches: the machine head showed yesterday's all-projects pause after picking resumed: one project's snapshot
# of today runs with the $800 limit while another's, still from before midnight, holds its pause under the same limit.
# The build machine is in New York and the Board in UTC: 11:58 p.m. and 12:01 a.m. there (its day) are one UTC date.
DAYPAUSE='paused by all-projects daily limit'
parts '{"limit": null}' "$(snap '{"day": "2026-12-09", "health": {"time": "2026-12-09T05:01:00Z", "state": "running", "machine": {"dayUsd": 800}}}')" \
  "$(snap "{\"day\": \"2026-12-08\", \"health\": {\"time\": \"2026-12-09T04:58:00Z\", \"state\": \"$DAYPAUSE\", \"machine\": {\"dayUsd\": 800}}}")"
q '.panels.machine.data.state' '"running"' "a pause read before the build machine's midnight does not pause the machine head"
parts '{"limit": null}' "$(snap '{"health": {"state": "running", "machine": {"dayUsd": 800}}}')" \
  "$(snap "{\"health\": {\"state\": \"$DAYPAUSE\", \"machine\": {\"dayUsd\": 800}}}")"
q '.panels.machine.data.state' "\"$DAYPAUSE\"" "a pause read today under the limit in force pauses the machine head"

# Bug it catches: a one-project Board whose kept snapshot is from before firstReviewGo and firstReviewOf showed the
# project's 1st-GO share and a dash for the machine.
parts '{"limit": null}' "$(snap '{"metrics": {"week": {"landed": 1, "firstReviewPass": 1}}}')"
q '.panels.metrics.data.compare | [.projects[0].firstGo, .machine.firstGo]' '[1,1]' "the machine of one project takes its share when the counts are missing"

# Bug it catches: the machine part had only today's figure with the estimated steps in it, so the All projects bar
# after a Save compared a figure the engine does not count (dayspent() counts the exact steps alone).
parts '{"limit": null}' "$(snap '{"cost": {"today": 451, "todayExact": 450}}')" "$(snap '{"cost": {"today": 2, "todayExact": 2}}')"
q '.panels.machine.data | [.todayUsd, .todayExact]' '[453,452]' "every project's exact dollars summed apart from today's figure"

# Bug it catches: Health's records left out the snapshot's push in progress, so Health's Push landed and Push now
# stayed on during a live push (the page greys them from records[].pushing).
PUSHING='{"pid": 42, "since": "2026-12-09T11:59:00Z", "sha": "abc1234def01", "stage": "hook", "stale": false}'
GUARD='{"state":"stale-held","fiveHourAvailable":true}'
parts '{"limit": null}' "$(snap "{\"health\": {\"pushing\": $PUSHING, \"guard\": $GUARD}}")"
q '.panels.health.data.records[0].guard' "$GUARD" "Health lost the project's guard state or five-hour availability"
q '.panels.health.data.records[0].pushing' "$(jq -c . <<<"$PUSHING")" "Health's record carries the push in progress"

# Bug it catches: the Board's unpushed dropped each landing's sha, so Push anyway (runHolds, parts/board-push.js), which
# shows only when the red run's commit is a waiting landing, never showed beside a red run of that landing.
UN='[{"card": "c1", "issue": 7, "sha": "abc1234def01", "since": "2026-12-09T11:00:00Z"}]'
parts '{"limit": null}' "$(snap "{\"health\": {\"unpushed\": $UN}}")"
q '.panels.board.data.unpushed | map(.sha)' '["abc1234def01"]' "the Board's unpushed carries each landing's sha"

# Bug it catches (#3227): `conveyor.sh board` moved an installed Board to a new release, and the service published
# Health before its first --update, so update.json's install named the release before as the one running. A record of
# the install this Board runs from still shows.
parts '{"limit": null}' "$(snap)"
PP_MAIN=$T/project BOARD=$T/versions/$(printf 'b%.0s' {1..40})/.claude
echo '{"checkedAt": "2026-12-09T11:00:00Z", "head": null, "error": null, "ahead": null, "moved": null, "install": "aaaaaaaaaaaa"}' > "$OUT/update.json"
q '.panels.health.data.update' 'null' "a record of the install before is not this Board's"
echo '{"checkedAt": "2026-12-09T11:00:00Z", "head": null, "error": null, "ahead": null, "moved": null, "install": "bbbbbbbbbbbb"}' > "$OUT/update.json"
q '.panels.health.data.update.install' '"bbbbbbbbbbbb"' "a record of this Board's install shows"
unset PP_MAIN BOARD
echo "dashboard-panels: ok"

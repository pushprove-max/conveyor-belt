#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The page parts that a --publish or --history builds from kept parts (panels(), dashboard_panels.sh), called
# straight on fixture parts: no collect, no host (plus a stubbed-ssh check of dashboard.sh --history, and a
# remote-host foremen() check using parts.notes() and plugin-bugs.md). Each case is one
# figure that a kept part made wrong until the next cycle rebuilt it. The clock is fixed (NOW, TZ=UTC) for the direct
# panels() cases; the --history CLI check compares full-build parity at the run's updatedAt.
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
    "prices":{"models":["m","n"]}}}')" "$(snap '{"autopilot":{"on":true},"needsYou":{"prices":{"models":["a","m"]}}}')"
q '.panels.needs.data | [.autopilot, .cards.blocked[0].triage, .entries.blocked[0].triage,
   .engines[0].triage.diag, .testRules[0].triage.diag]' \
  '[{"on":false,"standing":["first-test-retry"]},{"safe":false},{"safe":false},"update","cap"]' "Needs You lost snapshot data"
# Bug it catches (#4730): each project that ran one model with no price asked for its price again, under its own name.
q '.panels.needs.data.prices' '[{"models":["a","m","n"]}]' "a model two projects ran with no price is not one item with no project"
# Bug it catches (#3790): needs.data only carried the steered record's autopilot, so viewing a non-steered project
# read the steered project's rules and rulings; byRepo must carry each record's own autopilot (null when absent).
q '.panels.needs.data.byRepo' '{"p0":{"autopilot":{"on":false,"standing":["first-test-retry"]}},"p1":{"autopilot":{"on":true}}}' "Needs You byRepo missing per-project autopilot"
parts '{"limit": null}' "$(snap '{"autopilot":{"on":false}}')" "$(snap '{}')"
q '.panels.needs.data.byRepo' '{"p0":{"autopilot":{"on":false}},"p1":{"autopilot":null}}' "Needs You byRepo must set missing autopilot to null"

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

# Bug it catches (E4): a --publish after an Antigravity bucket's reset reused the kept limit part, so On the Belt
# and /pulse's limit.json still showed "Limit reached" until the next full collect.
parts "{\"limit\": {\"usedPct\": 20, \"antigravity\": {\"readAt\": \"$AT\", \"installed\": true, \"error\": null, \"groups\": [{\"name\": \"Gemini Models\", \"usedPct\": 100, \"resetsAt\": \"$(iso $((NOW - 60)))\", \"fiveHour\": {\"usedPct\": 40, \"end\": \"$(iso $((NOW + 600)))\"}}]}}} " "$(snap)"
q '.panels.health.data.limit.antigravity.groups[0] | [.usedPct, .resetsAt, .fiveHour.usedPct]' '[null,null,40]' "expired Antigravity weekly bucket cleared on republish"
ag_lim=$(panels limit | sed -n '1p' | jq -c '.antigravity.groups[0] | [.usedPct, .resetsAt, .fiveHour.usedPct]')
[ "$ag_lim" = '[null,null,40]' ] || fail "panels limit kept expired Antigravity bucket: $ag_lim"
parts "{\"limit\": {\"usedPct\": 20, \"antigravity\": {\"readAt\": \"$AT\", \"installed\": true, \"error\": null, \"groups\": [{\"name\": \"Gemini Models\", \"usedPct\": 100, \"resetsAt\": \"$(iso $((NOW + 600)))\", \"fiveHour\": {\"usedPct\": 40, \"end\": \"$(iso $((NOW - 60)))\"}}]}}}" "$(snap)"
q '.panels.health.data.limit.antigravity.groups[0] | [.usedPct, .fiveHour]' '[100,null]' "live weekly bucket kept and expired five-hour bucket cleared on republish"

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

# Bug it catches (self-heals h846a0fc66a2a): on a one-project Board after midnight, comparing snap.day against the
# newest snapshot's own day kept yesterday's pause until the snapshot rebuilt; dayEnds (or local day when local) ends it.
SAVED_NOW=$NOW
NOW=1796774405 # 2026-12-09T00:00:05Z (5 s past UTC midnight)
parts '{"limit": null}' "$(snap "{\"day\": \"2026-12-08\", \"health\": {\"time\": \"2026-12-08T23:59:50Z\", \"dayEnds\": \"2026-12-09T00:00:00Z\", \"state\": \"$DAYPAUSE\", \"machine\": {\"dayUsd\": 800}}, \"cost\": {\"today\": 800, \"todayExact\": 750}}")"
q '.panels.machine.data | [.state, .todayExact]' '["running",0]' "a one-project pause whose dayEnds passed before publish does not pause the head or count yesterday's exact spend"
# Before the build host's midnight in UTC-5 (04:59Z < 05:00Z dayEnds), the pause still holds even on a UTC Board.
NOW=1796792340 # 2026-12-09T04:59:00Z
parts '{"limit": null}' "$(snap "{\"day\": \"2026-12-08\", \"health\": {\"time\": \"2026-12-09T04:58:00Z\", \"dayEnds\": \"2026-12-09T05:00:00Z\", \"state\": \"$DAYPAUSE\", \"machine\": {\"dayUsd\": 800}}}")"
q '.panels.machine.data.state' "\"$DAYPAUSE\"" "a pause before its host's dayEnds stays paused even across UTC midnight"
# Local Board with an older snapshot lacking dayEnds still drops yesterday's pause after local midnight.
NOW=1796774405 # 2026-12-09T00:00:05Z
parts '{"limit": null}' "$(snap "{\"day\": \"2026-12-08\", \"health\": {\"time\": \"2026-12-08T23:59:50Z\", \"state\": \"$DAYPAUSE\", \"machine\": {\"dayUsd\": 800}}}")"
jq '.local = true' "$RUN/conveyor.json" > "$RUN/conveyor.tmp" && mv "$RUN/conveyor.tmp" "$RUN/conveyor.json"
q '.panels.machine.data.state' '"running"' "a local one-project pause from yesterday without dayEnds does not pause the head after midnight"
NOW=$SAVED_NOW

# Bug it catches: a one-project Board whose kept snapshot is from before firstReviewGo and firstReviewOf showed the
# project's 1st-GO share and a dash for the machine.
parts '{"limit": null}' "$(snap '{"metrics": {"week": {"landed": 1, "firstReviewPass": 1}}}')"
q '.panels.metrics.data.compare | [.projects[0].firstGo, .machine.firstGo]' '[1,1]' "the machine of one project takes its share when the counts are missing"

# Bug it catches: the machine part had only today's figure with the estimated steps in it, so the All projects bar
# after a Save compared a figure the engine does not count (dayspent() counts the exact steps alone).
parts '{"limit": null}' "$(snap '{"cost": {"today": 451, "todayExact": 450}}')" "$(snap '{"cost": {"today": 2, "todayExact": 2}}')"
q '.panels.machine.data | [.todayUsd, .todayExact]' '[453,452]' "every project's exact dollars summed apart from today's figure"

# Bug it catches (self-heals hb39040e1610d): todayExact summed prior-day snapshots too, so yesterday's exact spend kept
# the All projects bar in warning colour after a Save raised the limit enough for picks to resume.
parts '{"limit": null}' \
  "$(snap '{"day": "2026-12-09", "health": {"time": "2026-12-09T05:01:00Z", "state": "running", "machine": {"dayUsd": 500}}, "cost": {"today": 450, "todayExact": 450}}')" \
  "$(snap '{"day": "2026-12-08", "health": {"time": "2026-12-09T04:58:00Z", "state": "running", "machine": {"dayUsd": 500}}, "cost": {"today": 2, "todayExact": 2}}')"
q '.panels.machine.data.todayExact' '450' "todayExact leaves out yesterday's snapshot so prior-day spend does not keep the pause colour"

# Bug it catches (self-heals he8f32bb6b26b): Health's records copied the whole pushing object (log tail and carried
# cards already sent in the Board part), when Health's pushBlocked only needs whether a push is live ({stale}) or null.
PUSHING='{"pid": 42, "since": "2026-12-09T11:59:00Z", "sha": "abc1234def01", "stage": "hook", "tail": "long log", "cards": ["c1"], "stale": false}'
GUARD='{"state":"stale-held","fiveHourAvailable":true}'
parts '{"limit": null}' "$(snap "{\"health\": {\"pushing\": $PUSHING, \"guard\": $GUARD}}")"
q '.panels.health.data.records[0].guard' "$GUARD" "Health lost the project's guard state or five-hour availability"
q '.panels.health.data.records[0].pushing' '{"stale":false}' "Health's record carries only the push stale flag, not tail or cards"
q '.panels.board.data.pushing' "$(jq -c . <<<"$PUSHING")" "Board's part still carries the full push in progress"
parts '{"limit": null}' "$(snap '{"health": {"pushing": {"pid": 42, "tail": "old", "stale": true}}}')" "$(snap '{"health": {"pushing": null}}')"
q '[.panels.health.data.records[].pushing]' '[{"stale":true},null]' "Health carries {stale: true} for a stale push and null for none"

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

# Bug it catches: dashboard_panels.sh omitting or mis-wiring --cli-versions-file in panels(),
# leaving panels.health.data.cliVersions null on normal installs while direct snapshot_panels.main() tests pass.
CLI_VER='{"checkedAt":"2026-12-09T11:00:00Z","host":{"clis":{"claude":{"version":"2.0.1","latest":"2.0.2","state":"update"}}}}'
printf '%s\n' "$CLI_VER" > "$OUT/cli-versions.json"
q '.panels.health.data.cliVersions' "$CLI_VER" "panels() passes cli-versions.json through to Health"
rm -f "$OUT/cli-versions.json"
q '.panels.health.data.cliVersions' 'null' "panels() returns null when cli-versions.json is absent"

# Bug it catches (#3554): --history built all 15 panels and discarded 11, or drifted from full-build parity on Landed,
# Metrics, Cost, or Declined across multiple projects, limit projections, and error states.
H_LIM=$(jq -cn --arg reset "$(iso $((NOW + 7200)))" --arg at "$(iso $((NOW - 1800)))" \
  '{limit: {usedPct: 40, resetsAt: $reset, history: [{at: $at, pct: 38}], today: {spentUsd: 12.5, complete: true}, cost: {week: 55.25}}, error: null}')
H_S0=$(snap "$(jq -cn --arg b "$(iso $((NOW - 3600)))" --arg t1 "$(iso $((NOW - 600)))" --arg t2 "$(iso $((NOW - 1200)))" '{
  testSkip: true, landedCount: 2,
  landed: [
    {card: "c20261209T114000-p0-10", issue: 10, title: "first", step: "landed", time: $t1, totalSec: 900, usd: 1.5, reviews: 1},
    {card: "c20261209T112000-p0-11", issue: 11, title: "second", step: "landed", time: $t2, usd: 2.25, reviews: 2}
  ],
  control: {rules: {healsdays: 14}, heals: {on: true}},
  modelSettings: {builder: {model: "m-b"}, reviewer: {model: "m-r"}, judge: {model: "m-j"}},
  declined: [{id: "d1", time: $t1, card: "c1", issue: 10, finding: "f1", by: "judge", why: "w1", review: $t1}],
  declinedRest: [{id: "d2", time: $t2, card: "c2", issue: 11, finding: "f2", by: "owner", why: "w2", dismissed: {time: $t1, by: "owner"}}],
  selfheals: {areas: [{area: "ui", count: 1}], entries: [{id: "h1", time: $t1, card: "c1", issue: 10, finding: "hf", why: "hw"}],
    docs: {areas: [], batched: {}, entries: [{id: "hd1", time: $t2, card: "c2", issue: 11, finding: "df", why: "dw"}]},
    dropped: [{id: "hx1", time: $t2, card: "c2", issue: 11, finding: "xf", why: "xw", dropped: {time: $t1, why: "aged"}}]},
  cost: {today: 3.75, week: 20.5, perLanded: 4.1, landedAfter: {"1": 3, "2": 2, "3": 0, more: 0},
    firstGo: 0.6, firstGoCount: 3, firstGoOf: 5, unpricedSteps: 1, todayLeftOut: 1, weekLeftOut: 2, perLandedLeftOut: 1,
    todayEstimate: 1, weekEstimate: 2, perLandedEstimate: 1,
    unpriced: [{card: "c1", issue: 10, step: "build", time: $t1, why: "no price"}],
    cards: [{card: "c1", issue: 10, title: "first", state: "landed", runs: 1, today: 1.5, week: 1.5, todayEstimate: 1, weekEstimate: 1}],
    picks: [{group: "small", builder: "m-b", n: 2}],
    replay: {at: $t1, differ: [{issue: 10, card: "c1", why: "split"}]}},
  reviewerRates: [{model: "m-r", kept: 4, total: 5}],
  metrics: {today: {landed: 2}, week: {landed: 5, blocked: 1, firstReviewGo: 3, firstReviewOf: 5, firstReviewPass: 0.6, leadSec: {p50: 1200}},
    prev: {landed: 4}, days: [{day: "2026-12-09", landed: 2}], slots: [{hour: 11, used: 1}], guardWindows: [{holds: 1}],
    rates: {h24: {buckets: [{start: $b, runningHours: 1}], cardsPerHour: 1.5, usdPerHour: 3.25}, d7: {runningHours: 10, landed: 5, usd: 20.5, cardsPerHour: 0.5, usdPerHour: 2.05}},
    limitReadings24h: [[($b | fromdate), "", 32], [($t1 | fromdate), "", 40]],
    projection: {limitPts24h: 8},
    cards: [{card: "c1", issue: 10, title: "first", state: "landed", at: $t1, metrics: {leadSec: 1000}}],
    steps: [{card: "c1", issue: 10, steps: [{step: "build", sec: 30}]}]}
}')")
H_S1=$(snap "$(jq -cn --arg b "$(iso $((NOW - 7200)))" --arg t1 "$(iso $((NOW - 900)))" '{
  testSkip: false, landedCount: 1,
  landed: [{card: "c20261209T113000-p1-20", issue: 20, title: "other", step: "landed", time: $t1, totalSec: 600, usd: 3, reviews: 1}],
  declined: [{id: "d3", time: $t1, card: "c3", issue: 20, finding: "f3", by: "code", why: "w3"}],
  declinedRest: [],
  cost: {today: 3, week: 9.5, perLanded: 3.1667, landedAfter: {"1": 2, "2": 1, "3": 0, more: 0},
    firstGo: 0.667, firstGoCount: 2, firstGoOf: 3, unpricedSteps: 0, todayLeftOut: 0, weekLeftOut: 0, perLandedLeftOut: 0,
    todayEstimate: 0, weekEstimate: 0, perLandedEstimate: 0, unpriced: [],
    cards: [{card: "c3", issue: 20, title: "other", state: "landed", runs: 1, today: 3, week: 9.5}], picks: []},
  metrics: {today: {landed: 1}, week: {landed: 3, blocked: 0, firstReviewGo: 2, firstReviewOf: 3, firstReviewPass: 0.667, leadSec: {p50: 800}},
    guardWindows: [], rates: {h24: {buckets: [{start: $b, runningHours: 1}], cardsPerHour: 0.5, usdPerHour: 1.5}, d7: {runningHours: 5, landed: 3, usd: 9.5, cardsPerHour: 0.6, usdPerHour: 1.9}},
    limitReadings24h: [[($b | fromdate), "", 28], [(($b | fromdate) + 3600), "", 32]],
    projection: {limitPts24h: 4},
    cards: [{card: "c3", issue: 20, title: "other", state: "closed", at: $t1, metrics: {leadSec: 800}}], steps: []}
}')")
parts "$H_LIM" "$H_S0" "$H_S1"
jq -c '.records[0].repoUrl = "https://example.com/org/p0" | .records[0].readAt = "'"$AT"'"' "$RUN/conveyor.json" > "$RUN/conveyor.tmp" && mv -f "$RUN/conveyor.tmp" "$RUN/conveyor.json"
full_hist=$(panels | jq -c '{updatedAt, panels: (.panels | {landed, metrics, cost, declined})}')
sub_hist=$(panels history) || fail "panels history failed on rich fixture"
jq -e '.panels.metrics.data.limitProjection == {ptsPerHour: 6, projectedPct: 52, hoursToReset: 2}' <<<"$sub_hist" >/dev/null \
  || fail "history and full panels can agree on a missing projection: $(jq -c '.panels.metrics.data.limitProjection' <<<"$sub_hist")"
[ "$(jq -c '.panels | keys' <<<"$sub_hist")" = '["cost","declined","landed","metrics"]' ] || fail "panels history did not emit only the four historical panels: $(jq -c '.panels | keys' <<<"$sub_hist")"
[ "$sub_hist" = "$full_hist" ] || fail "panels history diverged from full-build output"

# Parity when records could not be read ($R == null) and no limit part is present.
printf '%s\n' '{"host":"devbox","reachable":false,"error":"host down","records":null}' > "$RUN/conveyor.json"
printf '%s\n' '{"limit":null,"error":"no limit"}' > "$RUN/limit.json"
full_err=$(panels | jq -c '{updatedAt, panels: (.panels | {landed, metrics, cost, declined})}')
sub_err=$(panels history) || fail "panels history failed on error fixture"
[ "$sub_err" = "$full_err" ] || fail "panels history diverged from full-build on error state"

# Bug it catches (#3554): panels history must not evaluate the other 11 panels or read their inputs (decisions, lanes,
# foremen, update.json, foreman_notes). Non-history snapshot fields are deliberately malformed so full panels() fails.
parts "$H_LIM" "$H_S0"
jq -c '.records[0].snap += {belt: "not-an-array", needsYou: "bad", health: "bad", queue: "bad"}' "$RUN/conveyor.json" > "$RUN/conveyor.tmp" && mv -f "$RUN/conveyor.tmp" "$RUN/conveyor.json"
rm -f "$RUN/decisions.json" "$RUN/lanes.json" "$RUN/foremen.json" "$OUT/update.json"
foreman_notes() { return 1; }
sub_only=$(panels history) || fail "panels history failed when non-history parts were absent or malformed"
[ "$(jq -c '[(.panels | keys), (.panels.landed.data.cards | map(.card))]' <<<"$sub_only")" = '[["cost","declined","landed","metrics"],["c20261209T114000-p0-10","c20261209T112000-p0-11"]]' ] \
  || fail "panels history returned wrong panels when skipping non-history inputs: $sub_only"
! panels >/dev/null 2>&1 || fail "expected full panels() to fail on malformed non-history inputs"
foreman_notes() { echo '{}'; }

# Bug it catches (#3554): dashboard.sh --history still invoked full panels() and foreman_notes instead of building only
# the four historical panels via dashboard_panels.sh.
HDIR=$T/hcmd
mkdir -p "$HDIR/cfg/conveyor" "$HDIR/bin" "$HDIR/main" "$HDIR/out/cache"
printf '%s\n' '{"host":"devbox","main":"/tmp/p0","ssh":"devbox","records":[{"repo":"p0","main":"/tmp/p0"}]}' > "$HDIR/cfg/conveyor/host.json"
printf '#!/usr/bin/env bash\ncat "%s/ssh-out"\n' "$HDIR" > "$HDIR/bin/ssh"
chmod +x "$HDIR/bin/ssh"
NOW_LIVE=$(date +%s)
H_LIM_LIVE=$(jq -cn --arg reset "$(iso $((NOW_LIVE + 7200)))" --arg at "$(iso $((NOW_LIVE - 1800)))" \
  '{limit: {usedPct: 40, resetsAt: $reset, history: [{at: $at, pct: 38}], today: {spentUsd: 12.5, complete: true}, cost: {week: 55.25}}, error: null}')
printf '%s\n' "$H_LIM_LIVE" > "$HDIR/out/cache/part-limit.json"
H_LIVE_SNAP=$(jq -cn --argjson s "$H_S0" --arg b "$(iso $((NOW_LIVE - 3600)))" --arg t1 "$(iso $((NOW_LIVE - 600)))" \
  --argjson shift "$((NOW_LIVE - NOW))" \
  '$s | .metrics.limitReadings24h[][0] += $shift
   | .historySum = "1-1" | .landed = [{card: "c20261209T114000-p0-10", issue: 10, title: "first", step: "landed", time: $t1, totalSec: 900, usd: 1.5, reviews: 1}] | .metrics.rates.h24.buckets = [{start: $b, runningHours: 1}]')
jq -cn --argjson s "$H_LIVE_SNAP" --arg at "$(iso "$NOW_LIVE")" \
  '{host: "devbox", reachable: true, error: null, records: [{repo: "p0", steered: true, repoUrl: "https://example.com/org/p0", readAt: $at, snap: $s}], stream: {live: true, heardAt: $at, since: null, error: null}}' > "$HDIR/out/stream.json"
H_HIST_REC=$(jq -cn --arg day "$(jq -r .day <<<"$H_LIVE_SNAP")" --arg t1 "$(iso $((NOW_LIVE - 600)))" --arg t2 "$(iso $((NOW_LIVE - 1200)))" '{
  day: $day,
  landed: [
    {card: "c20261209T114000-p0-10", issue: 10, title: "first", step: "landed", time: $t1, totalSec: 900, usd: 1.5, reviews: 1},
    {card: "c20261209T112000-p0-11", issue: 11, title: "second", step: "landed", time: $t2, usd: 2.25, reviews: 2}
  ],
  metrics: {cards: [{card: "c1", issue: 10, title: "first", state: "landed", at: $t1, metrics: {leadSec: 1000}}, {card: "c2", issue: 11, title: "second", state: "landed", at: $t2, metrics: {leadSec: 600}}]},
  cost: {cards: [{card: "c1", issue: 10, title: "first", state: "landed", runs: 1, today: 1.5, week: 1.5}], unpriced: [{card: "c2", issue: 11, step: "build", time: $t2, why: "no price"}]},
  declinedRest: [{id: "d2", time: $t2, card: "c2", issue: 11, finding: "f2", by: "owner", why: "w2"}]
}')
printf '%s\n@@end\n' "$H_HIST_REC" > "$HDIR/ssh-out"
cli_out=$(env -u CONVEYOR_HOOK_FIRE_LOG XDG_CONFIG_HOME="$HDIR/cfg" CONVEYOR_MAIN="$HDIR/main" CONVEYOR_DASHBOARD_DIR="$HDIR/out" PATH="$HDIR/bin:$PATH" bash "$HERE/dashboard.sh" --history) \
  || fail "dashboard.sh --history exited non-zero"
[ "$(jq -c '.panels | keys' <<<"$cli_out")" = '["cost","declined","landed","metrics"]' ] || fail "dashboard.sh --history returned unexpected panel keys: $(jq -c '.panels | keys' <<<"$cli_out")"
[ ! -e "$HDIR/out/cache/foreman-notes.json" ] || fail "dashboard.sh --history ran foreman_notes despite history subset mode"
# Verify parity of dashboard.sh --history against full panels() on the exact merged conveyor.json and timestamp.
OLD_NOW=$NOW
NOW=$(date -u -d "$(jq -r .updatedAt <<<"$cli_out")" +%s)
jq -c --argjson o "$H_HIST_REC" '.records[0].snap |= (.landed = $o.landed | .metrics.cards = $o.metrics.cards | .cost.cards = $o.cost.cards | .cost.unpriced = $o.cost.unpriced | .declinedRest = $o.declinedRest)' \
  "$HDIR/out/stream.json" > "$RUN/conveyor.json"
printf '%s\n' "$H_LIM_LIVE" > "$RUN/limit.json"
echo '{"decisions": null, "unsent": []}' > "$RUN/decisions.json"
echo '{"error": null, "records": []}' > "$RUN/lanes.json"
echo '{"error": null, "foremen": []}' > "$RUN/foremen.json"
cli_full=$(panels | jq -c '{updatedAt, panels: (.panels | {landed, metrics, cost, declined})}')
NOW=$OLD_NOW
[ "$cli_out" = "$cli_full" ] || fail "dashboard.sh --history output diverged from full panels() build"

# Verify dashboard.sh --history skips the other 11 panels when non-history snapshot fields are broken.
rm -f "$HDIR/out/cache/history.json" "$HDIR/out/cache/history.key"
jq -c '.records[0].snap += {belt: "not-an-array", needsYou: "bad", health: "bad", queue: "bad"}' "$HDIR/out/stream.json" > "$HDIR/out/stream.tmp" && mv -f "$HDIR/out/stream.tmp" "$HDIR/out/stream.json"
cli_sub=$(env -u CONVEYOR_HOOK_FIRE_LOG XDG_CONFIG_HOME="$HDIR/cfg" CONVEYOR_MAIN="$HDIR/main" CONVEYOR_DASHBOARD_DIR="$HDIR/out" PATH="$HDIR/bin:$PATH" bash "$HERE/dashboard.sh" --history) \
  || fail "dashboard.sh --history built non-history panels and failed on malformed non-history fields"
[ "$(jq -c '[(.panels | keys), (.panels.landed.data.cards | map(.card))]' <<<"$cli_sub")" = '[["cost","declined","landed","metrics"],["c20261209T114000-p0-10","c20261209T112000-p0-11"]]' ] \
  || fail "dashboard.sh --history returned wrong cards on non-history-malformed input: $cli_sub"

# panels() publishes IDLE_CYCLE as idleCycleSec so the Board reads the collector's idle wait from the snapshot.
parts '{"limit": null}' "$(snap)"
IDLE_CYCLE=600 q '.idleCycleSec' '600' "panels() emits IDLE_CYCLE as idleCycleSec"
IDLE_CYCLE='' q '.idleCycleSec' 'null' "panels() emits null idleCycleSec when IDLE_CYCLE is unset"

# Bug it catches: a split part that blocked between full snapshots (recordsNow) had no part on its fromRecords row, so
# Needs you hid Change Done-when on ordinary split parts until the next snapshot; a grown-change part keeps grown true.
parts '{"limit": null}' "$(snap '{
  "recordsNewer": true,
  "belt": [
    {"card": "c-belt", "issue": 0, "name": "Split part of #9", "title": "Belt part", "part": {"n": 1, "of": 2}},
    {"card": "c-grown", "issue": 0, "name": "Split part of #9", "title": "Grown part", "part": {"n": 3, "of": 3, "grown": true}}
  ],
  "queue": {"next": [], "cards": [{"card": "c-q", "pins": ["c-q"], "part": {"n": 2, "of": 2}}]},
  "recordsNow": {"blocked": [
    {"card": "c-rn", "issue": 0, "name": "Split part of #9", "title": "From recordsNow", "reason": "blocked", "since": "'"$AT"'", "part": {"n": 2, "of": 2}},
    {"card": "c-belt", "issue": 0, "name": "Split part of #9", "title": "Belt part", "reason": "blocked", "since": "'"$AT"'"},
    {"card": "c-grown", "issue": 0, "name": "Split part of #9", "title": "Grown part", "reason": "blocked", "since": "'"$AT"'"},
    {"card": "c-q", "issue": 0, "name": "Split part of #9", "title": "Queued part", "reason": "blocked", "since": "'"$AT"'"}
  ], "waiting": []}
}')"
q '[.panels.needs.data.cards.blocked[] | [.card, .fromRecords, (.part // null)]]' \
  '[["c-rn",true,{"n":2,"of":2}],["c-belt",true,{"n":1,"of":2}],["c-grown",true,{"n":3,"of":3,"grown":true}],["c-q",true,{"n":2,"of":2}]]' \
  "fromRecords blocked split parts must carry part from recordsNow or kept belt/queue"

# Bug it catches: Landed today and Board landed rows lacked sliced (from def sliced) and Rules lacked suiteDefaults.
SLICED_SNAP=$(snap '{
  "suiteDefaults": {"size": "4x8", "idleStop": "15m", "dir": "~/conveyor-suite"},
  "landed": [
    {"card": "c20261209T114000-p0-10", "issue": 10, "title": "filed", "step": "closed", "time": "2026-12-09T11:45:00Z", "split": {"result": "split", "filed": [11]}},
    {"card": "c20261209T113000-p0-12", "issue": 12, "title": "cards", "step": "closed", "time": "2026-12-09T11:35:00Z", "split": {"result": "split", "cards": ["c-1"]}},
    {"card": "c20261209T112000-p0-13", "issue": 13, "title": "none", "step": "closed", "time": "2026-12-09T11:25:00Z", "split": {"result": "split", "filed": []}}
  ]
}')
parts '{"limit": null}' "$SLICED_SNAP"
SLICED_FULL=$(panels) || fail "panels failed for sliced/suiteDefaults check"
SLICED_HIST=$(panels history) || fail "panels history failed for sliced check"
[ "$(jq -c '[(.panels.landed.data.cards | map(.sliced)), (.panels.board.data.landed | map(.sliced)), .panels.rules.data.suiteDefaults]' <<<"$SLICED_FULL")" = '[[true,true,false],[true,true,false],{"size":"4x8","idleStop":"15m","dir":"~/conveyor-suite"}]' ] \
  || fail "panels missing sliced or suiteDefaults: $(jq -c '{landed: (.panels.landed.data.cards | map(.sliced)), board: (.panels.board.data.landed | map(.sliced)), sd: .panels.rules.data.suiteDefaults}' <<<"$SLICED_FULL")"
[ "$(jq -c '.panels.landed.data.cards | map(.sliced)' <<<"$SLICED_HIST")" = '[true,true,false]' ] \
  || fail "panels history missing sliced: $(jq -c '.panels.landed.data.cards' <<<"$SLICED_HIST")"

# Bug it catches (haa1244d4784e): a kept pre-update snapshot without heal on selfheals entries left heal null instead
# of applying heals.healof(), so the Board showed "kind not read" for "the next turn picks it up".
HEAL_SNAP=$(snap '{
  "selfheals": {
    "areas": [{"area": "area:engine", "count": 3}],
    "entries": [
      {"id": "legacy1", "time": "'"$AT"'", "card": "c1", "issue": 1, "area": "area:engine", "finding": "[P1] a.sh:1 missed", "effect": "self-heals", "why": "the next turn picks it up"},
      {"id": "explicit1", "time": "'"$AT"'", "card": "c2", "issue": 2, "area": "area:engine", "finding": "[P1] a.sh:2 slow", "effect": "self-heals", "heal": "wait", "why": "the next turn picks it up"},
      {"id": "unknown1", "time": "'"$AT"'", "card": "c3", "issue": 3, "area": "area:engine", "finding": "[P1] a.sh:3 odd", "effect": "self-heals", "why": "no known words"}
    ],
    "docs": {"areas": [], "batched": {}, "entries": [
      {"id": "doc1", "time": "'"$AT"'", "card": "c4", "issue": 4, "area": "area:docs", "finding": "[P2] docs/a.md:1 drift", "effect": "self-heals", "why": "readme comment drift"}
    ]},
    "dropped": []
  }
}')
parts '{"limit": null}' "$HEAL_SNAP"
HEAL_FULL=$(panels) || fail "panels failed for kept selfheals healof check"
HEAL_HIST=$(panels history) || fail "panels history failed for kept selfheals healof check"
HEAL_EXP='[["again","wait",null],["docs"]]'
# Without the current open ids the Tests drawer counted entries that had left the list.
jq -e '.panels.tests.data.healsOpen == ["legacy1","explicit1","unknown1"]' <<<"$HEAL_FULL" >/dev/null ||
  fail "Tests must get only open self-heal ids"
for mode in full history; do
  out=$([ "$mode" = full ] && printf '%s' "$HEAL_FULL" || printf '%s' "$HEAL_HIST")
  got=$(jq -c '.panels.declined.data.heals[0] | [(.entries | map(.heal)), (.docs.entries | map(.heal))]' <<<"$out")
  [ "$got" = "$HEAL_EXP" ] || fail "panels ($mode) healof on kept selfheals gave $got, not $HEAL_EXP"
done

# Self-heals entry hd8dcb105a481. Bug it catches: testsOf omitted batched self-heal ids, so the Commit patterns drawer
# could not tell after a reload that a root-cause cluster's entries were already held or fixed by batch cards.
BATCH_SNAP=$(snap '{
  "selfheals": {
    "entries": [],
    "batched": {"h111111111111": "c-batch-1"},
    "docs": {"areas": [], "entries": [], "batched": {"d222222222222": 42}},
    "dropped": [
      {"id": "h333333333333", "dropped": {"why": "fixed", "batch": "c-batch-2", "filed": "c-batch-2"}},
      {"id": "h444444444444", "dropped": {"why": "fixed", "batch": false, "filed": null}}
    ]
  }
}')
parts '{"limit": null}' "$BATCH_SNAP"
q '.panels.tests.data.healsBatched' '{"h111111111111":"c-batch-1","d222222222222":42,"h333333333333":"c-batch-2"}' \
  "tests panel must expose healsBatched from selfheals.batched, docs.batched and fixed-batch dropped entries"

# Bug it catches (#3820): panel_declined dropped selfheals.droppedTotal or leaked malformed values instead of
# normalizing them to null, breaking exact badge/header counts for bounded live snapshots.
parts '{"limit": null}' \
  "$(snap '{"selfheals": {"entries": [], "dropped": [], "droppedTotal": 5500}}')" \
  "$(snap '{"selfheals": {"entries": [], "dropped": []}}')" \
  "$(snap '{"selfheals": {"entries": [], "dropped": [], "droppedTotal": -1}}')" \
  "$(snap '{"selfheals": {"entries": [], "dropped": [], "droppedTotal": 1.5}}')" \
  "$(snap '{"selfheals": {"entries": [], "dropped": [], "droppedTotal": "5"}}')" \
  "$(snap '{"selfheals": {"entries": [], "dropped": [], "droppedTotal": true}}')"
q '[.panels.declined.data.heals[].droppedTotal]' '[5500,null,null,null,null,null]' \
  "panel_declined must pass through non-negative integer droppedTotal and normalize missing or malformed values to null"

# Bug it catches: panels() omitted the control-defaults.json suiteMachine fallback or failed to drop empty and
# non-string values from snapshot suiteDefaults, so older or malformed snapshots lost defaults or leaked bad entries.
SD0=$(jq -ce '.defaults.suiteMachine | objects | select(length > 0)' "$SOURCE/conveyor/lib/control-defaults.json") \
  || fail "control-defaults.json missing defaults.suiteMachine"
parts '{"limit": null}' \
  "$(snap)" \
  "$(snap '{"suiteDefaults": {"size": "8x16", "idleStop": "", "dir": 123, "extra": null, "flag": true}}')" \
  "$(snap '{"suiteDefaults": ["bad"]}')"
q '[.panels.rules.data.suiteDefaults, .panels.rules.data.others.p1.suiteDefaults, .panels.rules.data.others.p2.suiteDefaults]' \
  "$(jq -cn --argjson d "$SD0" '[$d, ($d + {size: "8x16"}), $d]')" \
  "suiteDefaults must fall back to control-defaults.json suiteMachine and drop empty or non-string snapshot values"

# Bug it catches (h82a61f550031): dashboard.sh lane() reported tracked: 0 when an untracked file in the lane collided
# with a path tracked on main, so Lanes offered `lane fast reset` even though checkout -B refuses to overwrite it.
LDIR=$T/lane-reset-blocked
git init -q -b main "$LDIR/main"
git -C "$LDIR/main" config user.name test && git -C "$LDIR/main" config user.email test@example.com
echo base > "$LDIR/main/base.txt" && git -C "$LDIR/main" add base.txt && git -C "$LDIR/main" commit -qm base
git -C "$LDIR/main" worktree add -q -b fast-lane "$LDIR/fast"
echo lane > "$LDIR/fast/lane.txt" && git -C "$LDIR/fast" add lane.txt && git -C "$LDIR/fast" commit -qm lane
echo main-notes > "$LDIR/main/notes.md" && git -C "$LDIR/main" add notes.md && git -C "$LDIR/main" commit -qm notes
lane_of() {
  bash -c 'set -uo pipefail; eval "$(sed "/^case \"\${1:-}\" in/,\$d" "$0")"; LANE_ACTIVE=""; LANE_RUNS="{}"; NOW=1796817600; ACTIVE=900; lane "$1"' "$HERE/dashboard.sh" "$1"
}
echo unrelated > "$LDIR/fast/other.md"
[ "$(lane_of "$LDIR/fast" | jq -c '[.tracked, .resetBlocked]')" = '[0,false]' ] \
  || fail "unrelated untracked file must not mark resetBlocked: $(lane_of "$LDIR/fast")"
echo colliding > "$LDIR/fast/notes.md"
[ "$(lane_of "$LDIR/fast" | jq -c '[.tracked, .resetBlocked]')" = '[0,true]' ] \
  || fail "untracked notes.md tracked on main must mark resetBlocked true: $(lane_of "$LDIR/fast")"

# Bug it catches (#4587): dashboard.sh lane() counted main..HEAD instead of origin/main..HEAD when origin/main exists,
# so a lane with no commits of its own reported local main's lag as commits ahead and named an upstream commit as first.
ODIR=$T/lane-origin-main
git init -q -b main "$ODIR/main"
git -C "$ODIR/main" config user.name test && git -C "$ODIR/main" config user.email test@example.com
git -C "$ODIR/main" commit -q --allow-empty -m "base"
git -C "$ODIR/main" worktree add -q -b research-lane "$ODIR/research"
for i in 1 2 3; do git -C "$ODIR/research" commit -q --allow-empty -m "upstream $i"; done
git -C "$ODIR/main" update-ref refs/remotes/origin/main "$(git -C "$ODIR/research" rev-parse HEAD)"
got=$(lane_of "$ODIR/research")
[ "$(jq -c '[.ahead, .subject, .first]' <<<"$got")" = '[0,null,null]' ] \
  || fail "lane at origin/main with local main 3 commits behind must show 0 ahead: $got"
git -C "$ODIR/research" commit -q --allow-empty -m "lane work"
got=$(lane_of "$ODIR/research")
[ "$(jq -c '[.ahead, .subject, .first]' <<<"$got")" = '[1,"lane work","lane work"]' ] \
  || fail "lane 1 commit ahead of origin/main must show 1 and name that commit: $got"
git -C "$ODIR/main" update-ref -d refs/remotes/origin/main
got=$(lane_of "$ODIR/research")
[ "$(jq -c '[.ahead, .subject, .first]' <<<"$got")" = '[4,"lane work","upstream 1"]' ] \
  || fail "lane with no origin/main must count and name first against main: $got"

# Bug it catches (#3649): sourcing the panel builder ran awk even for --work and --check.
LZ=$T/lazy
mkdir -p "$LZ/.claude/scripts" "$LZ/conveyor/lib" "$LZ/cfg/conveyor" "$LZ/main" "$LZ/out/cache" "$LZ/bin"
cp "$HERE/dashboard.sh" "$HERE/dashboard_panels.sh" "$HERE/dashboard_service.sh" "$HERE/dashboard_ssh.sh" "$HERE/dashboard_limit.sh" "$HERE/hostfile.sh" "$LZ/.claude/scripts/"
cp "$SOURCE/conveyor/lib/ghremote.sh" "$SOURCE/conveyor/lib/hostlocal.sh" "$SOURCE/conveyor/lib/portable.sh" "$LZ/conveyor/lib/"
printf '%s\n' '{"host":"devbox","main":"/srv/p0","ssh":"devbox","records":[{"repo":"p0","main":"/srv/p0"}]}' > "$LZ/cfg/conveyor/host.json"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/awk-calls"\nexit 99\n' "$LZ" > "$LZ/bin/awk"
snap > "$LZ/snap.json"
cat > "$LZ/bin/ssh" <<EOF
#!/usr/bin/env bash
case "\$*" in *" date +%s && "*) date +%s ;; esac
if [[ "\$*" == *"work --json"* ]]; then echo '{"groups":[],"other":[]}'; else cat "$LZ/snap.json"; printf '\n0\n@@end\n'; fi
EOF
chmod +x "$LZ/bin/awk" "$LZ/bin/ssh"
lazy_run() { env -u CONVEYOR_HOOK_FIRE_LOG XDG_CONFIG_HOME="$LZ/cfg" CONVEYOR_MAIN="$LZ/main" CONVEYOR_DASHBOARD_DIR="$LZ/out" PATH="$LZ/bin:$PATH" bash "$LZ/.claude/scripts/dashboard.sh" "$@"; }
lz_work=$(lazy_run --work) || fail "dashboard.sh --work failed"
[ "$(jq -c '[.host, .groups, .other]' <<<"$lz_work")" = '["devbox",[],[]]' ] || fail "Health work() broke: $lz_work"
lz_chk=$(lazy_run --check) || fail "dashboard.sh --check failed"
[[ $lz_chk == *"devbox"* ]] || fail "dashboard.sh --check output wrong: $lz_chk"
[ ! -s "$LZ/awk-calls" ] || fail "non-panel dashboard.sh invoked awk eagerly: $(cat "$LZ/awk-calls")"

# Bug it catches (#3819): publish() held .publish.lock during panel assembly, and an older build finishing
# second overwrote a newer build's data.js, limit.json and .publish.stamp; concurrent foreman_notes() also lost writes.
PUBDIR=$T/puborder
mkdir -p "$PUBDIR/out/cache" "$PUBDIR/run-old" "$PUBDIR/run-new" "$PUBDIR/run-same"
# Build helper that runs dashboard.sh's real publish/publish_lock/foreman_notes against $PUBDIR/out.
pub_call() {
  local run=$1 host=$2 pct=$3 c_ns=$4 p_ns=$5 note_at=${6:-} mode=${7:-stream} live_ns=${8:-$4}
  mkdir -p "$run"
  jq -cn --arg h "$host" --arg now "$AT" --arg na "$note_at" --argjson p "$pct" \
    '{host: $h, reachable: true, error: null, records: [{repo: $h, steered: true, snap: ({time: $now, day: ($now | .[:10]), needsYou: {waiting: [], blocked: [], before: []}, belt: [], queue: {next: []}, landed: [], landedCount: 0, health: {time: $now, loop: true, newest: $now, blocked: [], waiting: [], stuck: [], unpushed: [], builderCap: 3}, cost: {today: 0, week: 0, perLanded: null, landedAfter: {"1": 0, "2": 0, "3": 0, more: 0}, unpricedSteps: 0, cards: []}} + (if $na != "" then {foremanNoteAt: $na} else {} end))}]}' > "$run/conveyor.json"
  jq -cn --argjson p "$pct" '{limit: {usedPct: $p, resetsAt: null, history: []}, error: null}' > "$run/limit.json"
  echo '{"decisions": null, "unsent": []}' > "$run/decisions.json"
  echo '{"error": null, "records": []}' > "$run/lanes.json"
  echo '{"error": null, "foremen": []}' > "$run/foremen.json"
  CONVEYOR_MAIN="$T" CONVEYOR_DASHBOARD_DIR="$PUBDIR/out" bash -c '
    set -euo pipefail
    eval "$(sed "/^case \"\${1:-}\" in/,\$d" "$0")"
    ensure_out; NOW=1796817600; RUN=$1
    publish "$2" "$3" "$4" "$5"
  ' "$HERE/dashboard.sh" "$run" "$c_ns" "$p_ns" "$mode" "$live_ns"
}
# Commit newer build first (with note for p-new), then finish older build (with note for p-old) second.
pub_call "$PUBDIR/run-new" p-new 77 2000000000000000000 1000000000000000000 "2026-12-09T12:00:00Z" || fail "newer publish failed"
pub_call "$PUBDIR/run-old" p-old 11 1000000000000000000 1000000000000000000 "2026-12-09T11:00:00Z" || fail "stale publish exited non-zero"
grep -qF '"p-new"' "$PUBDIR/out/data.js" || fail "older publish overwrote newer data.js"
[ "$(jq -r '.limit.usedPct' "$PUBDIR/out/limit.json")" = 77 ] || fail "older publish overwrote newer limit.json"
[ "$(cat "$PUBDIR/out/cache/.publish.stamp")" = "2000000000000000000 1000000000000000000 stream" ] || fail "older publish overwrote .publish.stamp"
[ ! -e "$PUBDIR/run-old" ] && [ -z "$(find "$PUBDIR/out" -maxdepth 1 -name '.data.js.*')" ] || fail "stale publish leaked temp files"
flock -n "$PUBDIR/out/cache/.publish.lock" true || fail "stale publish left .publish.lock held"
# A fallback cycle is superseded by a quiet stream with a fresher alive file, not by a stream read before the cycle.
pub_call "$PUBDIR/run-same" p-cycle 33 2500000000000000000 1000000000000000000 "" cycle || fail "cycle publish failed"
pub_call "$PUBDIR/run-old" p-stale-stream 44 2000000000000000000 1000000000000000000 "" stream 2400000000000000000 || fail "pre-cycle stream publish exited non-zero"
grep -qF '"p-cycle"' "$PUBDIR/out/data.js" || fail "pre-cycle stream build overwrote fallback cycle"
pub_call "$PUBDIR/run-same" p-quiet-stream 55 2000000000000000000 1000000000000000000 "" stream 2600000000000000000 || fail "quiet stream publish failed"
grep -qF '"p-quiet-stream"' "$PUBDIR/out/data.js" || fail "quiet stream with fresh alive file did not supersede fallback cycle"
# Same stream mtime with older parts must be dropped; newer parts must update data.js and limit.json.
pub_call "$PUBDIR/run-old" p-old-parts 22 2000000000000000000 500000000000000000 || fail "older-parts publish exited non-zero"
[ "$(jq -r '.limit.usedPct' "$PUBDIR/out/limit.json")" = 55 ] || fail "older-parts publish overwrote newer limit.json"
pub_call "$PUBDIR/run-same" p-new-parts 88 2000000000000000000 1500000000000000000 "2026-12-09T12:05:00Z" || fail "newer-parts publish failed"
[ "$(jq -r '.limit.usedPct' "$PUBDIR/out/limit.json")" = 88 ] || fail "newer-parts publish did not update limit.json"
# Concurrent foreman_notes() snapshots merged under .publish.lock preserve both projects' timestamps.
mkdir -p "$PUBDIR/run-fn-a" "$PUBDIR/run-fn-b"
printf '{"p-a":"2026-12-09T10:00:00Z"}\n' > "$PUBDIR/run-fn-a/foreman-notes.json"
printf '{"p-b":"2026-12-09T10:05:00Z"}\n' > "$PUBDIR/run-fn-b/foreman-notes.json"
CONVEYOR_MAIN="$T" CONVEYOR_DASHBOARD_DIR="$PUBDIR/out" bash -c '
  set -euo pipefail
  eval "$(sed "/^case \"\${1:-}\" in/,\$d" "$0")"
  ensure_out; RUN=$1; foreman_notes_merge; RUN=$2; foreman_notes_merge
' "$HERE/dashboard.sh" "$PUBDIR/run-fn-a" "$PUBDIR/run-fn-b" || fail "foreman_notes_merge failed"
[ "$(jq -c '{a: ."p-a", b: ."p-b", n: ."p-new"}' "$PUBDIR/out/cache/foreman-notes.json")" = '{"a":"2026-12-09T10:00:00Z","b":"2026-12-09T10:05:00Z","n":"2026-12-09T12:00:00Z"}' ] \
  || fail "foreman_notes_merge lost a concurrent project note: $(cat "$PUBDIR/out/cache/foreman-notes.json")"
# mtime_ns_max returns 0 for missing files and strictly increases across distinct nanosecond writes.
touch -d '2026-12-09 12:00:00.123456789 UTC' "$PUBDIR/t1"
touch -d '2026-12-09 12:00:00.223456789 UTC' "$PUBDIR/t2"
ns_res=$(HERE=$HERE bash -c 'set -euo pipefail; . "$HERE/../../conveyor/lib/portable.sh"; . "$HERE/dashboard_panels.sh"; printf "%s %s %s\n" "$(mtime_ns_max "$1/missing")" "$(mtime_ns_max "$1/t1")" "$(mtime_ns_max "$1/t1" "$1/t2")"' _ "$PUBDIR")
[ "$ns_res" = "0 1796817600123456789 1796817600223456789" ] || fail "mtime_ns_max wrong: $ns_res"

# Bug it catches (#3816): panels() must run pylib.snapshot.panels without awk or jq and propagate failures.
PYBIN=$T/pybin
mkdir -p "$PYBIN"
printf '#!/usr/bin/env bash\necho "unexpected awk" >&2; exit 99\n' > "$PYBIN/awk"
printf '#!/usr/bin/env bash\necho "unexpected jq" >&2; exit 99\n' > "$PYBIN/jq"
chmod +x "$PYBIN/awk" "$PYBIN/jq"
parts '{"limit": null}' "$(snap)"
for mode in "" "limit" "history"; do
  py_out=$(PATH="$PYBIN:$PATH" panels ${mode:+"$mode"}) || fail "panels ${mode:-full} invoked awk or jq"
  [ -n "$py_out" ] || fail "panels ${mode:-full} returned empty output"
done
printf '{not json' > "$RUN/conveyor.json"
rc=0; py_err=$(panels 2>&1 >/dev/null) || rc=$?
[ "$rc" -ne 0 ] && [[ $py_err == *"dashboard: panel assembly failed:"* ]] \
  || fail "panels() did not propagate pylib.snapshot.panels failure: rc=$rc err=$py_err"

# Bug it catches (follow-up of #4012): parts.notes() and foremen() kept old filed-as patterns, so a host note filed as
# conveyor-belt #<n> left the Board's unfiled copy open, a filed repeat note was copied, and a local filed price note
# was removed on priceFiled.
FM=$T/foremen-filed
mkdir -p "$FM/host" "$FM/out/foremen/sample" "$FM/main"
printf '%s\n' '- 2026-12-23T15:00:00Z · card - · No built-in price for claude-new-9: the belt runs it, filed as conveyor-belt #449, held for your release. · evidence: -' > "$FM/host/plugin-bugs.md"
printf '%s\n' claude-new-9 > "$FM/host/noprice-noted"
host_pn=$(PYTHONPATH="$SOURCE/conveyor" python3 -S -c 'import json, sys; from pylib.snapshot import parts; print(json.dumps(parts.notes(sys.argv[1], ["claude-new-9"])[0]))' "$FM/host")
unfiled_9='- 2026-12-01T00:00:00Z · card - · No built-in price for claude-new-9: the belt runs it · evidence: -'
local_filed='- 2026-12-23T15:00:00Z · card - · No built-in price for claude-new-10: the belt runs it, filed as conveyor-belt #3988, held for your release. · evidence: -'
rep_filed='- 2026-12-23T15:00:00Z · card c1 · Repeated block: sig-filed (3 cards in 30 days): cause, filed as conveyor-belt #3988, held for your release. · evidence: -'
rep_other='- 2026-12-23T15:00:00Z · card c2 · Repeated block: sig-open (3 cards in 30 days): cause, filed as other-repo #12 · evidence: -'
printf '# Plugin problems the Foreman noted (for the conveyor-belt repo)\n\n%s\n%s\n' "$unfiled_9" "$local_filed" > "$FM/out/foremen/sample/plugin-bugs.md"
printf '%s\n%s\n' claude-new-9 claude-new-10 > "$FM/out/foremen/sample/price-notes.txt"
printf '%s\n' '{"records":[{"repo":"sample","main":"/remote/sample"}],"foreman":{"groups":[["sample"]]}}' > "$FM/host.json"
jq -cn --argjson pn "$host_pn" --arg rf "$rep_filed" --arg ro "$rep_other" \
  '{records:[{repo:"sample",snap:{priceNotes:$pn.notes,priceFiled:($pn.filed+["claude-new-10"]),repeatNotes:[$rf,$ro]}}]}' > "$FM/conveyor.json"
fm_out=$(CONVEYOR_MAIN="$FM/main" CONVEYOR_DASHBOARD_DIR="$FM/out" HOST_FILE="$FM/host.json" bash -c '
  set -euo pipefail
  eval "$(sed "/^case \"\${1:-}\" in/,\$d" "$0")"
  HOST_FILE=$1; PP_MAIN=$2
  hostof() { main=""; recs=""; return 0; }
  host_is_remote() { return 0; }
  foreman_remote_main() { return 1; }
  ensure_out; foremen "$3"
' "$HERE/dashboard.sh" "$FM/host.json" "$FM/main" "$FM/conveyor.json") || fail "foremen() failed"
fm_b=$FM/out/foremen/sample/plugin-bugs.md
! grep -qF -- ' · No built-in price for claude-new-9: ' "$fm_b" || fail "the Board kept its unfiled copy of claude-new-9 after the host filed it as conveyor-belt #449: $(cat "$fm_b")"
grep -qxF -- "$local_filed" "$fm_b" || fail "foremen() removed a locally filed conveyor-belt #3988 price note from $fm_b: $(cat "$fm_b")"
! grep -qF -- 'sig-filed' "$fm_b" || fail "foremen() copied a repeat note already filed as conveyor-belt #3988 into $fm_b: $(cat "$fm_b")"
grep -qxF -- "$rep_other" "$fm_b" || fail "foremen() skipped an unfiled other-repo repeat note from $fm_b: $(cat "$fm_b")"
jq -e --arg lf "$local_filed" --arg ro "$rep_other" '.foremen[0].pluginBugs == 2 and (.foremen[0].pluginNotes | map(.line)) == [$lf, $ro]' <<<"$fm_out" >/dev/null \
  || fail "foremen() returned wrong pluginNotes: $fm_out"

echo "dashboard-panels: ok"

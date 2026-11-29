#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# limit.json's projection: the weekly limit at its reset, at the pace of the last 24 hours. The limit is the machine
# one, so the points of every record are summed and divided by the hours in which any record ran, each hour once.
# Bugs caught: a projection that takes one record's points or counts an hour two records ran in twice, one that goes
# past 100, and one that gives a figure when no hour ran (a division by 0 hours). The Metrics part beside it gains
# each record's toReset and the limit's readings since the reset, for the panel's chart, and each record's own
# metrics.rates and metrics.projection for the panel's sections (null from a snapshot with none: a part that dropped
# them, or gave one record's to another, drew no section or the wrong project's).
set -uo pipefail
SOURCE=$(git rev-parse --show-toplevel)
# shellcheck source=.conveyor/tests/loadlimit-helper.sh
. "$SOURCE/.conveyor/tests/loadlimit-helper.sh" # loadlimit: a time limit scaled by the run's load factor
DASH=$SOURCE/.claude/scripts/dashboard.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

NOW=$(date +%s); NOWISO=$(date -u -d "@$NOW" +%Y-%m-%dT%H:%M:%SZ); H=$(( NOW / 3600 * 3600 ))
RESET=$(date -u -d "@$(( NOW + 6 * 3600 ))" +%Y-%m-%dT%H:%M:%SZ)
hr() { date -u -d "@$(( H - $1 * 3600 ))" +%Y-%m-%dT%H:%M:%SZ; }  # the start of the hour $1 hours before this one
OUT=$T/out CACHE=$T/out/cache MAIN=$T/main
mkdir -p "$CACHE" "$MAIN/conveyor" "$T/home" "$T/ws" "$T/scratch"
echo '{"host":"devbox","main":"/srv/main","records":[{"repo":"one","main":"/srv/main"},{"repo":"two","main":"/srv/two"}]}' > "$MAIN/conveyor/host.json"
echo '{"foremen":[],"error":null}' > "$CACHE/part-foremen.json"
echo '{"decisions":[],"unsent":[],"error":null}' > "$CACHE/part-decisions.json"
echo '{"records":[],"error":null}' > "$CACHE/part-lanes.json"

# snap <pts> <cards/h> <usd/h> <buckets> -- one record's snapshot with these 24-hour rates and limit points.
snap() {
  jq -cn --arg day "$(date +%F)" --arg now "$NOWISO" --argjson pts "$1" --argjson c "$2" --argjson u "$3" --argjson bk "$4" '
    {time: $now, day: $day, needsYou: {waiting: [], blocked: [], before: []}, belt: [], queue: {next: []}, landed: [], landedCount: 0,
     health: {time: $now, loop: true, newest: $now, blocked: [], waiting: [], stuck: [], unpushed: [], pushError: null, pushFailingSince: null,
              gh: true, diskFreeKb: 500000000, builderCap: 3, models: {claude: "claude-x", codex: "gpt-x"}},
     cost: {today: 0, week: 0, perLanded: null, landedAfter: {"1": 0, "2": 0, "3": 0, more: 0}, unpricedSteps: 0, cards: []},
     metrics: {rates: {h24: {cardsPerHour: $c, usdPerHour: $u, buckets: $bk}}, projection: {limitPts24h: $pts}}}'
}
b() { jq -cn --arg s "$(hr "$1")" --argjson r "$2" '{start: $s, runningHours: $r}'; }  # a bucket <hours ago> <runningHours>
# publish <used %> <snap one> <snap two> [<resetsAt json>] -- one --publish from a fresh live feed of the two records
# and a kept limit part.
publish() {
  jq -cn --argjson r "${4:-\"$RESET\"}" --argjson u "$1" --arg h0 "$(hr 30)" --arg h1 "$(hr 1)" \
    '{limit: {usedPct: $u, resetsAt: $r, history: [{at: $h0, pct: 1}, {at: $h1, pct: $u}]}, error: null}' > "$CACHE/part-limit.json"
  jq -cn --argjson a "$2" --argjson b "$3" --arg at "$NOWISO" '{host: "devbox", reachable: true, error: null,
    records: [{repo: "one", snap: $a, steered: true, repoUrl: null, lastPushAt: null}, {repo: "two", snap: $b, steered: true, repoUrl: null, lastPushAt: null}],
    stream: {live: true, heardAt: $at, since: null, error: null}}' > "$OUT/stream.json"
  env -u CONVEYOR_HOOK_FIRE_LOG HOME="$T/home" CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$MAIN" CONVEYOR_WORKSPACES="$T/ws" \
    CONVEYOR_SCRATCH="$T/scratch" CONVEYOR_DASHBOARD_DIR="$OUT" timeout "$(loadlimit 30)" bash "$DASH" --publish 2> "$T/err" \
    || fail "--publish failed: $(cat "$T/err")"
}
data() { sed -e 's/^window.DASH = //' -e '$ s/;$//' "$OUT/data.js" | jq -c "$1" 2>&1; }

# Two records: one ran the hours 1 and 2 ago, two the hours 1 and 5 ago (1 ago is shared), an hour of 0 and an hour
# 30 ago (out of the 24) are not counted: 3 hours, 6 + 4 points, so 10/3 points an hour, about 6 hours to the reset.
ONE=$(snap 6 0.5 2 "[$(b 2 1), $(b 1 1), $(b 0 0)]") TWO=$(snap 4 null 1.5 "[$(b 30 1), $(b 5 1), $(b 1 1)]")
publish 20 "$ONE" "$TWO"
jq -e '.projection | (.ptsPerHour - 3.3333 | fabs) < 0.001 and (.hoursToReset - 6 | fabs) < 0.02
  and (.projectedPct - 40 | fabs) < 0.2' "$OUT/limit.json" >/dev/null \
  || fail "two records (6 and 4 points; 3 running hours, one shared) at 20% and 6 h to the reset did not give 10/3 points/h and 40%: $(cat "$OUT/limit.json")"
v=$(data '.panels.metrics.data | [.records[].toReset | [.cards, (.usd | round)]], (.limitHistory | length), (.limitProjection == null)')
[ "$v" = "$(printf '%s\n' '[[3,12],[null,9]]' 2 false)" ] \
  || fail "the Metrics part has not each record's toReset (0.5 cards and \$2 an hour; no cards rate and \$1.5 an hour; 6 h) and the limit's 2 readings: $v"
# The panel's sections draw each record's own rates and projection: the part carries them as the snapshot has them.
v=$(data '[.panels.metrics.data.records[] | [.rates.h24.usdPerHour, (.rates.h24.buckets | length), .projection.limitPts24h]]')
[ "$v" = '[[2,3,6],[1.5,3,4]]' ] || fail "the Metrics part has not each record's metrics.rates and metrics.projection (\$2 and \$1.5 an hour, 3 buckets each, 6 and 4 points): $v"

# The same pace at 90%: 90 + 20 points is past the limit, which stops at 100.
publish 90 "$ONE" "$TWO"
jq -e '.projection.projectedPct == 100' "$OUT/limit.json" >/dev/null \
  || fail "at 90% and 20 points to the reset projectedPct is not 100: $(cat "$OUT/limit.json")"

# A limit with no reset time: the pace is known, the hours to the reset and the percent at it are not.
publish 20 "$ONE" "$TWO" null
jq -e '.projection | (.ptsPerHour - 3.3333 | fabs) < 0.001 and .hoursToReset == null and .projectedPct == null' "$OUT/limit.json" >/dev/null \
  || fail "with resetsAt null the projection is not the pace alone: $(cat "$OUT/limit.json")"

# No running hour in the 24 (only a bucket of 0 and one 30 hours ago): no pace, so each figure is null, toReset too.
publish 20 "$(snap 6 null null "[$(b 0 0)]")" "$(snap 4 null null "[$(b 30 1)]")"
jq -e '.projection == {ptsPerHour: null, projectedPct: null, hoursToReset: null}' "$OUT/limit.json" >/dev/null \
  || fail "with no running hour in the 24 the projection is not null in each figure: $(cat "$OUT/limit.json")"
v=$(data '[.panels.metrics.data.records[].toReset]')
[ "$v" = '[{"cards":null,"usd":null},{"cards":null,"usd":null}]' ] || fail "with no running hour toReset is not null: $v"

# A snapshot from an engine with no metrics.rates and no metrics.projection: both null in its record, so the panel
# keeps its older tiles for it, and the other record keeps its own.
publish 20 "$ONE" "$(snap 4 null 1.5 "[$(b 1 1)]" | jq -c 'del(.metrics.rates, .metrics.projection)')"
v=$(data '[.panels.metrics.data.records[] | [(.rates | type), (.projection | type)]]')
[ "$v" = '[["object","object"],["null","null"]]' ] || fail "a snapshot with no metrics.rates did not give rates and projection null in its record alone: $v"
echo "PASS: dashboard-limit-projection"

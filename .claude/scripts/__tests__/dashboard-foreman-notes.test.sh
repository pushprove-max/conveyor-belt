#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Projects and Foremen against Needs you, on the live feed (dashboard.sh --publish, which builds data.js again from a
# fresh stream.json and the Foremen part the last 60 s cycle kept). Bug (#2636): Needs you showed a blocked card as
# "Foreman has it" with a note of 9 min ago, while Projects and Foremen said "No Foreman", "never woken yet" and
# "nothing waiting on it" for the same project: the Foremen were read only from a Foreman folder on this machine, at
# the cycle, and the note's time was lost once the note left the snapshot. The cases run in order: each publish keeps
# the note times (cache/foreman-notes.json) the next one reads.
set -uo pipefail
SOURCE=$(git rev-parse --show-toplevel)
# shellcheck source=.conveyor/tests/loadlimit-helper.sh
. "$SOURCE/.conveyor/tests/loadlimit-helper.sh" # loadlimit: a time limit scaled by the run's load factor
DASH=$SOURCE/.claude/scripts/dashboard.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

NOWISO=$(date -u +%Y-%m-%dT%H:%M:%SZ)
OUT=$T/out CACHE=$T/out/cache MAIN=$T/main
mkdir -p "$CACHE" "$MAIN/conveyor" "$T/home" "$T/ws" "$T/scratch"
echo '{"host":"devbox","main":"/srv/main","records":[{"repo":"one","main":"/srv/main"},{"repo":"two","main":"/srv/two"}]}' > "$MAIN/conveyor/host.json"
# The kept Foremen part: neither project has a session mark in a folder here, and two has one wake not relayed yet.
echo '{"foremen":[{"projects":["one"],"group":false,"held":false,"since":null,"lastWakeAt":null,"waiting":[]},
  {"projects":["two"],"group":false,"held":false,"since":null,"lastWakeAt":null,"waiting":["Limit: 91% of the week used"]}],"error":null}' > "$CACHE/part-foremen.json"
echo '{"limit":null,"error":null}' > "$CACHE/part-limit.json"
echo '{"decisions":[],"unsent":[],"error":null}' > "$CACHE/part-decisions.json"
echo '{"records":[],"error":null}' > "$CACHE/part-lanes.json"

# snap <blocked json> -- a snapshot with these blocked cards.
snap() {
  jq -cn --arg day "$(date +%F)" --arg now "$NOWISO" --argjson b "$1" '
    {time: $now, day: $day, needsYou: {waiting: [], blocked: $b, before: []}, belt: [], queue: {next: []}, landed: [], landedCount: 0,
     health: {time: $now, loop: true, newest: $now, blocked: [], waiting: [], stuck: [], unpushed: [], pushError: null, pushFailingSince: null,
              gh: true, diskFreeKb: 500000000, builderCap: 3, models: {claude: "claude-x", codex: "gpt-x"}},
     cost: {today: 0, week: 0, perLanded: null, landedAfter: {"1": 0, "2": 0, "3": 0, more: 0}, unpricedSteps: 0, cards: []}}'
}
# publish <blocked json of two> [<retried json of two>] [<fields added to two's snapshot>] -- one --publish from a fresh
# live feed (one has no blocked card).
publish() {
  jq -cn --argjson a "$(snap '[]')" --argjson b "$(snap "$1")" --argjson r "${2:-[]}" --argjson x "${3:-{\}}" --arg at "$NOWISO" '{host: "devbox", reachable: true, error: null,
    records: [{repo: "one", snap: $a, steered: true, repoUrl: null, lastPushAt: null}, {repo: "two", snap: ($b + $x), retried: $r, steered: true, repoUrl: null, lastPushAt: null}],
    stream: {live: true, heardAt: $at, since: null, error: null}}' > "$OUT/stream.json"
  env -u CONVEYOR_HOOK_FIRE_LOG HOME="$T/home" CONVEYOR_HOST_OS=Linux CONVEYOR_MAIN="$MAIN" CONVEYOR_WORKSPACES="$T/ws" \
    CONVEYOR_SCRATCH="$T/scratch" CONVEYOR_DASHBOARD_DIR="$OUT" timeout "$(loadlimit 30)" bash "$DASH" --publish 2> "$T/err" \
    || fail "--publish failed: $(cat "$T/err")"
}
data() { sed -e 's/^window.DASH = //' -e '$ s/;$//' "$OUT/data.js" | jq -c "$1" 2>&1; }
# The Foremen as [projects, held, lastNoteAt, waiting], and the cards Needs you marks "Foreman has it" (a note that
# asks the owner nothing, on a card not given back: panels/needs.js hasNote).
FM='[.panels.machine.data.foremen[] | [.projects[0], .held, .lastNoteAt, .waiting]]'
HAS='[.panels.needs.data | .retried as $g | .cards.blocked[] | select(.foreman.note != null and .foreman.ask != true)
  | select([.card] | inside([$g[].card]) | not) | .card]'

# Three blocked cards: the Foreman has one (c-21), asks the owner on one (c-22, an older note), and has none on the
# third; a note with a since that is no time (c-24) still holds the role and is waiting on it, and gives no time.
B='[{card: "c-21", issue: 21, title: "Stuck", reason: "tests failed", since: "2026-11-12T08:00:00Z", foreman: {note: "retries after #20", ask: false, since: "2026-11-12T09:40:00Z"}},
  {card: "c-22", issue: 22, title: "Asks", reason: "tests failed", since: "2026-11-12T08:00:00Z", foreman: {note: "which export?", ask: true, since: "2026-11-12T09:20:00Z"}},
  {card: "c-23", issue: 23, title: "Plain", reason: "tests failed", since: "2026-11-12T08:00:00Z"},
  {card: "c-24", issue: 24, title: "Odd", reason: "tests failed", since: "2026-11-12T08:00:00Z", foreman: {note: "looking", since: "soon"}}]'
B=$(jq -cn "$B")
# Bug: the first note the live feed brings, with no session mark here and no new cycle: Needs you said "Foreman has
# it" and Projects and Foremen said "No Foreman", "never woken yet" and only the wake as waiting.
publish "$B"
[ "$(data "$HAS")" = '["c-21","c-24"]' ] || fail "Needs you does not mark c-21 and c-24 Foreman has it (blocked: $B): $(data "$HAS")"
v=$(data "$FM")
[ "$v" = '[["one",false,null,[]],["two",true,"2026-11-12T09:40:00Z",["Limit: 91% of the week used","Foreman has it: two: #21 Stuck","Foreman has it: two: #24 Odd"]]]' ] \
  || fail "a live note does not hold two's Foreman, give its newest note's time and add each card Needs you marks Foreman has it to its waiting (blocked: $B): $v"

# Bug: a retry ends the notes (the live feed's retried line) before the snapshot drops them: Needs you shows none,
# so the Foreman holds nothing and has none of them waiting, but the time of its last note stays (not never woken).
R='[{"card":"c-21","issue":21},{"card":"c-22","issue":22},{"card":"c-24","issue":24}]'
publish "$B" "$R"
[ "$(data "$HAS")" = '[]' ] || fail "Needs you still marks a card given back Foreman has it (retried: $R): $(data "$HAS")"
v=$(data "$FM")
[ "$v" = '[["one",false,null,[]],["two",false,"2026-11-12T09:40:00Z",["Limit: 91% of the week used"]]]' ] \
  || fail "after the retry (retried: $R) two's Foreman still holds the role or has the cards waiting, or lost its last note's time: $v"

# Bug: once the note left the snapshot (the card retried and gone), the next build had no note and said never woken yet.
publish '[]'
[ "$(data "$FM")" = '[["one",false,null,[]],["two",false,"2026-11-12T09:40:00Z",["Limit: 91% of the week used"]]]' ] \
  || fail "with no note left in the snapshot two's last note time is lost: $(data "$FM")"
# An older note does not take the kept time back; a newer one moves it on.
publish "$(jq -c '[.[1]]' <<<"$B")"
[ "$(data '.panels.machine.data.foremen[1].lastNoteAt')" = '"2026-11-12T09:40:00Z"' ] || fail "an older note (09:20) took two's last note time back: $(data "$FM")"
publish "$(jq -c '[.[0] | .foreman.since = "2026-11-12T10:05:00Z"]' <<<"$B")"
[ "$(data '.panels.machine.data.foremen[1].lastNoteAt')" = '"2026-11-12T10:05:00Z"' ] || fail "a newer note (10:05) did not move two's last note time on: $(data "$FM")"

# Odd kept files: an empty one, one not JSON, and one whose values are no times (and one of another project's) count
# as none, and the build still runs; a time of another project is not given to two.
for k in '' 'not json' '{"two":"yesterday","one":"2026-11-12T07:00:00Z"}'; do
  printf '%s' "$k" > "$CACHE/foreman-notes.json"
  publish '[]'
  v=$(data "$FM"); w='null'; [ "$k" = "${k#\{}" ] || w='"2026-11-12T07:00:00Z"'
  [ "$v" = "[[\"one\",false,$w,[]],[\"two\",false,null,[\"Limit: 91% of the week used\"]]]" ] \
    || fail "the kept file '$k' did not count as no time for two (one: $w): $v"
done
# Bug: a note and then a retry before any snapshot read the note: no snapshot had the card blocked with its note, so
# Projects and Foremen said "never woken yet". The snapshot's foremanNoteAt (the newest note's time, which the retry
# leaves) gives it; one that is no time, or null, gives none.
for x in '{"foremanNoteAt":null}' '{"foremanNoteAt":"soon"}' '{"foremanNoteAt":"2026-11-12T11:00:00Z"}'; do
  : > "$CACHE/foreman-notes.json"
  publish '[]' '[]' "$x"
  w=null; [[ $x != *T11* ]] || w='"2026-11-12T11:00:00Z"'
  [ "$(data '.panels.machine.data.foremen[1].lastNoteAt')" = "$w" ] || fail "with no blocked card and two's snapshot $x, two's last note time is not $w: $(data "$FM")"
done
# Bug (self-heals list h46cc1069948c): a main-red fix card has issue 0 and a name (conveyor/lib/snapshot.sh), which
# Needs you shows, but the Foreman's waiting line said "#0". It is named as Needs you names it: by its name, or by its
# card id when the name is missing or empty.
B0='[{card: "c-30", issue: 0, name: "Main is red (abc1234)", title: "Fix main", reason: "tests failed", since: "2026-11-12T08:00:00Z", foreman: {note: "on it", ask: false, since: "2026-11-12T09:40:00Z"}},
  {card: "c-31", issue: 0, title: "Fix main", reason: "tests failed", since: "2026-11-12T08:00:00Z", foreman: {note: "on it", ask: false, since: "2026-11-12T09:40:00Z"}},
  {card: "c-32", issue: 0, name: "", title: "Fix main", reason: "tests failed", since: "2026-11-12T08:00:00Z", foreman: {note: "on it", ask: false, since: "2026-11-12T09:40:00Z"}}]'
B0=$(jq -cn "$B0")
publish "$B0"
v=$(data '.panels.machine.data.foremen[1].waiting')
[ "$v" = '["Limit: 91% of the week used","Foreman has it: two: Main is red (abc1234) Fix main","Foreman has it: two: c-31 Fix main","Foreman has it: two: c-32 Fix main"]' ] \
  || fail "a main-red fix card of no issue is not named by its name, or else its card id, in two's Foreman waiting (blocked: $B0): $v"
echo "PASS: dashboard-foreman-notes"

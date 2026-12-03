#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Foreman mode's alert watcher (watch-alerts.sh --once): the Board's limit and cache-write alerts and the owner's
# overdue questions wake the Foreman once each, on a Foreman set up on a fresh host with two records. The other
# Foreman cases are in foreman.test.sh and the foreman-*.test.sh files.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
B=$(mktemp -d)
trap 'rm -rf "$B"' EXIT
# As in foreman.test.sh: the case runs from this temporary folder, in no checkout, so an engine call that names no
# fixture checkout runs for none.
cd "$B" || exit 1
fail() { echo "FAIL [$CASE]: $*" >&2; exit 1; }
# What the Foreman's launcher exports and Claude Code's CLAUDE_PROJECT_DIR name the real main checkout and its Foreman.
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR CONVEYOR_FOREMAN_ASK CONVEYOR_FOREMAN_LAUNCH CONVEYOR_MAIN CLAUDE_PROJECT_DIR CLAUDE_CODE_PROMPT_CACHE_TTL
export CLAUDE_PLUGIN_OPTION_boardAutoOpen=false
export CLAUDE_PLUGIN_ROOT=$SRC/../.. PLUGIN=$SRC/../..
PIN=0123456789abcdef0123456789abcdef01234567
CASE=alerts T=$B/alerts
export XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data XDG_STATE_HOME=$T/xstate HOME=$T/home
mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME"
# Two project checkouts of one group (foreman.groups), so they share one Foreman, whose folder (FD) is in alpha's
# state folder: alpha is the main checkout the Foreman runs in.
for r in alpha beta; do
  git init -q "$T/$r" && mkdir -p "$T/$r/.conveyor" && jq -n --arg p "$PIN" '{plugin: {commit: $p}}' > "$T/$r/.conveyor/project.json"
done
M=$T/alpha ST=$T/state FD=$T/state/foreman
jq -n --arg s "$ST" --arg a "$M" --arg b "$T/beta" '{stateDir: $s, records: [{repo: "alpha", main: $a}, {repo: "beta", main: $b}],
  foreman: {groups: [["alpha", "beta"]]}}' > "$XDG_CONFIG_HOME/conveyor/host.json"
mkdir -p "$XDG_DATA_HOME/conveyor/versions" && ln -s "$(cd "$SRC/../.." && pwd -P)" "$XDG_DATA_HOME/conveyor/versions/$PIN"
CONVEYOR_MAIN=$M bash "$SRC/foreman.sh" setup > "$T/setup.out" 2>&1 || fail "setup failed: $(cat "$T/setup.out")"
export CONVEYOR_FOREMAN=1 CONVEYOR_FOREMAN_DIR=$FD CONVEYOR_MAIN=$M
board() { # <usedPct>
  printf 'window.DASH = %s;\n' "$(jq -cn --argjson u "$1" '{updatedAt: "2026-11-11T12:00:00Z", panels: {health: {error: null, data: {limit: {usedPct: $u, goalPct: 50}}}}}')" > "$T/data.js"
}

# The Board's data file in the shape dashboard.sh publishes it ({updatedAt, panels}, the 7-day limit in the Health
# panel); a limit on pace to run out wakes once while it lasts, and again when it clears and comes back.
jq '.foreman.board = $b' --arg b "$T/data.js" "$XDG_CONFIG_HOME/conveyor/host.json" > "$T/h" && mv "$T/h" "$XDG_CONFIG_HOME/conveyor/host.json"
rm -f "$FD"/pending/*.wake
board 80
bash "$SRC/watch-alerts.sh" --once || fail "an alert in the Board's data file did not wake"
[[ $(cat "$FD"/pending/*.wake) == 'Alert: Claude 7-day limit is on pace to run out before the reset: 80% used'* ]] || fail "the alert wake is wrong: $(cat "$FD"/pending/*.wake)"
rm -f "$FD"/pending/*.wake
bash "$SRC/watch-alerts.sh" --once && fail "an alert still active woke again"
board 20; bash "$SRC/watch-alerts.sh" --once
board 90
bash "$SRC/watch-alerts.sh" --once || fail "an alert that cleared and came back did not wake"
rm -f "$FD"/pending/*.wake
# The cache-write alert names the card step of each session by the Board's Metrics steps. Bug caught: a watcher that
# passed the rules the limit alone, so the wake named no card step.
printf 'window.DASH = %s;\n' "$(jq -cn '((now | floor) - 60) as $t | {panels: {health: {data: {limit: {usedPct: 20, goalPct: 50, cacheWritePct24h: 8,
    cacheWrites24h: {write: 3000, write1h: 1000, cards: [{card: "c7", model: "claude-opus-5-5", first: ($t - 300), last: ($t - 10), write: 3000, write1h: 1000}]}}}},
  metrics: {data: {steps: [{repo: "alpha", card: "c7", issue: 7, steps: [{step: "build", time: ($t | todate)}]}]}}}}')" > "$T/data.js"
bash "$SRC/watch-alerts.sh" --once || fail "the cache-write alert did not wake"
grep -qF 'alpha#7 build claude-opus-5-5 3000+1000' "$FD"/pending/*.wake || fail "the cache-write wake names no card step: $(cat "$FD"/pending/*.wake)"
rm -f "$FD"/pending/*.wake
# A question the owner has left over an hour wakes too, read from the ledger of a project of this Foreman and named
# for it; one in the Board's Needs panel does not: that is the one ledger of the Board's checkout, whichever project's
# Foreman reads it.
printf 'window.DASH = %s;\n' '{"panels":{"needs":{"data":{"decisions":[{"id":"d0","askedAt":"2026-01-01T00:00:00Z","question":"Elsewhere"}]}}}}' > "$T/data.js"
bash "$SRC/watch-alerts.sh" --once && fail "a decision in the Board's Needs panel woke the Foreman: $(cat "$FD"/pending/*.wake)"
mkdir -p "$T/beta/.claude/metrics"
jq -cn '{id: "d1", question: "Approve", askedAt: "2026-01-01T00:00:00Z", answeredAt: null}' > "$T/beta/.claude/metrics/decisions.jsonl"
bash "$SRC/watch-alerts.sh" --once || fail "an overdue owner decision in a project's ledger did not wake its Foreman"
[[ $(cat "$FD"/pending/*.wake) == 'Alert: Question waiting on the owner over 1 h: beta: Approve.'* ]] || fail "the question wake is wrong: $(cat "$FD"/pending/*.wake)"
# Bug: a ledger that did not read on one poll dropped its project's questions from the seen file, so the next poll,
# with the ledger read again, woke a second time for the decision already reported.
rm -f "$FD"/pending/*.wake; cp "$T/beta/.claude/metrics/decisions.jsonl" "$T/ledger.ok"
echo '{broken' >> "$T/beta/.claude/metrics/decisions.jsonl"
bash "$SRC/watch-alerts.sh" --once && fail "a ledger that does not read woke: $(cat "$FD"/pending/*.wake)"
mv "$T/ledger.ok" "$T/beta/.claude/metrics/decisions.jsonl"
bash "$SRC/watch-alerts.sh" --once && fail "a decision already reported woke again after its ledger failed to read once: $(cat "$FD"/pending/*.wake)"
rm -f "$FD"/pending/*.wake "$T/beta/.claude/metrics/decisions.jsonl"
# The decisions are the projects' own, so they wake with no Board at all; and a limit alert the Board raised stays
# seen while the Board does not read, so it does not wake again when the Board comes back with it still active.
board 80; bash "$SRC/watch-alerts.sh" --once; rm -f "$FD"/pending/*.wake "$T/data.js"
jq -cn '{id: "d2", question: "Merge", askedAt: "2026-01-01T00:00:00Z", answeredAt: null}' > "$T/beta/.claude/metrics/decisions.jsonl"
bash "$SRC/watch-alerts.sh" --once || fail "an overdue decision did not wake with the Board's data file unreadable"
grep -qF 'beta: Merge' "$FD"/pending/*.wake || fail "the question wake with no Board is wrong: $(cat "$FD"/pending/*.wake)"
rm -f "$FD"/pending/*.wake; board 80
bash "$SRC/watch-alerts.sh" --once && fail "a limit alert still active woke again after the Board was unreadable: $(cat "$FD"/pending/*.wake)"
jq 'del(.foreman.board)' "$XDG_CONFIG_HOME/conveyor/host.json" > "$T/h" && cp "$T/h" "$T/h0" && mv "$T/h" "$XDG_CONFIG_HOME/conveyor/host.json"
rm -f "$FD/alerts-seen.txt"
bash "$SRC/watch-alerts.sh" --once || fail "an overdue decision did not wake with no Board named"
grep -qF 'beta: Merge' "$FD"/pending/*.wake || fail "the question wake with no Board named is wrong: $(cat "$FD"/pending/*.wake)"
jq '.foreman.board = $b' --arg b "$T/data.js" "$T/h0" > "$XDG_CONFIG_HOME/conveyor/host.json"
# A Board that is not JSON, or whose panels are not the shape it reads, holds up no decision either.
for js in '{broken}' '{"panels": "x"}'; do
  rm -f "$FD"/pending/*.wake "$FD/alerts-seen.txt"; printf 'window.DASH = %s;\n' "$js" > "$T/data.js"
  bash "$SRC/watch-alerts.sh" --once || fail "an overdue decision did not wake with the Board's data $js"
  grep -qF 'beta: Merge' "$FD"/pending/*.wake || fail "the question wake with the Board's data $js is wrong: $(cat "$FD"/pending/*.wake)"
done
# A limit the rules cannot read holds up no decision; and a Health panel that does not read forgets no limit alert,
# so one still active when it reads again does not wake twice.
rm -f "$FD"/pending/*.wake "$FD/alerts-seen.txt"
printf 'window.DASH = %s;\n' '{"panels":{"health":{"data":{"limit":{"codex":"x"}}}}}' > "$T/data.js"
bash "$SRC/watch-alerts.sh" --once || fail "an overdue decision did not wake with a malformed limit on the Board"
grep -qF 'beta: Merge' "$FD"/pending/*.wake || fail "the question wake with a malformed limit is wrong: $(cat "$FD"/pending/*.wake)"
rm -f "$FD"/pending/*.wake; board 80; bash "$SRC/watch-alerts.sh" --once || fail "the limit alert did not wake"
rm -f "$FD"/pending/*.wake; printf 'window.DASH = %s;\n' '{"panels": "x"}' > "$T/data.js"
bash "$SRC/watch-alerts.sh" --once && fail "an unreadable Health panel woke: $(cat "$FD"/pending/*.wake)"
board 80; bash "$SRC/watch-alerts.sh" --once && fail "a limit alert still active woke again after an unreadable Health panel: $(cat "$FD"/pending/*.wake)"
# A passing case prints `ok <case>`: the main-red proof reads a case's pass from that line.
echo "ok alerts"
echo ok

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The Foreman's reply stop hook (stop.sh reply) and a card `foreman status` names "not yet reported" that `retry` gave
# back while the record's health does not read: the watcher's kept snapshot from before the retry still lists it
# blocked. Bug caught (issue 2712): a retry was no step on the card, as only health showed it, so the hook refused
# every stop of a Foreman that had retried the card it named, with nothing left to do for it. Now the card's blocked
# line in retried.jsonl, given back at or after its block time, counts as a step on it.
# Kept apart from stop-blocked.test.sh, which is near the 600-line limit: its fixture is cut down here to the one
# record and no build host, as these cases need no host; firstwake alone puts a wake (last-wake.txt).
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
. "$SRC/../tests/wait.sh"
B=$(mktemp -d); trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN_LAUNCH CONVEYOR_MAIN CLAUDE_PROJECT_DIR CONVEYOR_RULING_LOG CONVEYOR_NOW
fail() { echo "FAIL [$CASE]: $*" >&2; exit 1; }
SINCE=2026-01-01T00:00:00Z # c7's block time in the kept snapshot
PIN=b97f8d451dbb65e6fe0e6a03e9c55bf5de820db3
# fixture <case>: a Foreman of its own in $B/<case> (T, its folder FD) watching the record alpha, a git checkout whose
# pack pins $PIN; the pinned engine prints the state folder $T/state and refuses every other command. Health does not
# read (the tests' ask seam fails every ask); the watcher's kept snapshot of alpha lists #7 (card c7) blocked since
# $SINCE, and no wake was put for it, so `foreman status` names it "not yet reported". The turn is the owner's; with a
# wake text, the waiter's wake (a meta entry, last-wake.txt) opens it after the owner's message instead.
fixture() {
  CASE=$1 T=$B/$1
  export XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data XDG_STATE_HOME=$T/xstate HOME=$T/home CONVEYOR_FOREMAN=1 \
    CONVEYOR_FOREMAN_DIR=$T/fd CONVEYOR_MAIN=$T/alpha CONVEYOR_FOREMAN_ASK='exit 3'
  FD=$CONVEYOR_FOREMAN_DIR
  local e=$XDG_DATA_HOME/conveyor/versions/$PIN/conveyor
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$FD" "$T/state" "$e" || exit 1
  printf '[ "$1" = state-dir ] || exit 2\necho %q\n' "$T/state" > "$e/conveyor.sh" || exit 1
  git init -q "$T/alpha" && mkdir -p "$T/alpha/.conveyor" \
    && jq --arg p "$PIN" '.plugin = {commit: $p}' "$SRC/../lib/test-pack.json" > "$T/alpha/.conveyor/project.json" || exit 1
  jq -n --arg t "$T" '{foreman: {groups: [["alpha"]]}, records: [{repo: "alpha", main: "\($t)/alpha"}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && jq -cn --arg s "$SINCE" '{health: {blocked: [{card: "c7", issue: 7, since: $s, reason: "tests failed"}]}}' > "$FD/conveyor-snapshot-alpha.json" \
    && : > "$FD/conveyor-reported.txt" || exit 1
  [ -z "${2:-}" ] || printf '%s\n' "$2" > "$FD/last-wake.txt" || exit 1
  { jq -cn '{type: "user", uuid: "u2", message: {content: "How is the belt?"}}'
    [ -z "${2:-}" ] || jq -cn --arg w "$2" '{type: "assistant", message: {content: [{type: "text", text: "Watching."}]}},
      {type: "user", uuid: "u3", isMeta: true, message: {content: ("Stop hook feedback: " + $w)}}'
    jq -cn '{type: "assistant", message: {content: [{type: "text", text: "Idle"}]}}'; } > "$T/t.jsonl" || exit 1
}
# stop [true]: the owner's turn replied Idle, then stop.sh reply; true for the turn's next stop (stop_hook_active).
stop() { jq -cn --arg t "$T/t.jsonl" --argjson a "${1:-false}" '{transcript_path: $t, stop_hook_active: $a}' | bash "$SRC/stop.sh" reply; }
held() { jq -e '.decision == "block"' <<<"$1" > /dev/null 2>&1 && grep -qF 'alpha: not yet reported: blocked #7 (card c7)' <<<"$1"; }
# line <card> <step> [<retriedAt>]: a line of retried.jsonl, as `retry` moves it there.
line() { jq -cn --arg c "$1" --arg s "$2" --arg t "$SINCE" --arg r "${3:-}" '{card: $c, issue: 7, step: $s, time: $t} + if $r == "" then {} else {retriedAt: $r} end'; }

# With no retry, no act and no question, the stop is still refused, at the next stop too, with retried.jsonl missing
# or empty. Bug caught: a missing or empty retried.jsonl read as a retry, and let the Foreman leave the card.
t_noretry() {
fixture noretry
local out
out=$(stop); held "$out" || fail "alpha's health not read, kept snapshot lists #7 (card c7) blocked, no retried.jsonl, reply Idle: the stop was not refused naming c7: $out"
: > "$T/state/retried.jsonl" || exit 1
out=$(stop true); held "$out" || fail "the same, retried.jsonl empty, at the next stop: the stop was not refused naming c7: $out"
}

# A retry of c7 at or after its block time lets Idle pass, though health does not read and the kept snapshot still
# lists c7 blocked. Before it, retried.jsonl holds a line that does not read, the card before c7 (c6) given back, c7's
# build line, and c7 given back before its block time: none of them is a step on c7. Bugs caught: the retry was not
# read (issue 2712); and a reader that took any line of retried.jsonl, another card's, or a stale one as c7's retry.
t_retried() {
fixture retried
local out
{ echo '{"card": "c7", "step": "blo'; line c6 blocked 2026-06-01T00:00:00Z; line c7 build; line c7 blocked 2025-12-31T00:00:00Z; } > "$T/state/retried.jsonl" || exit 1
out=$(stop); held "$out" || fail "retried.jsonl [$(cat "$T/state/retried.jsonl")], none a retry of c7 since $SINCE, reply Idle: the stop was not refused naming c7: $out"
line c7 blocked 2026-06-01T00:00:00Z >> "$T/state/retried.jsonl" || exit 1
out=$(stop true); [ -z "$out" ] || fail "retried.jsonl [$(cat "$T/state/retried.jsonl")], c7 given back 2026-06-01 after its block at $SINCE, health not read, kept snapshot still lists c7, reply Idle: the stop was refused: $out"
}

# A card's own first wake names it by its issue alone ("alpha: #7 is blocked since ...", no card id), put 2026-03-01,
# with health not read and no kept snapshot read for a line of no card id. A retry of a card of #7 before its block
# time ($SINCE, the time the wake's line gives), or of another issue's card (#8) after it, is no step on the wake's
# card; c7's retry on 2026-02-01, after the block but before the waiter put the wake, is. Bugs caught (issue 2712
# reviews): only a line with a card id was looked up in retried.jsonl, so the wake's line of #7 still held the stop
# after `retry c7`, though the status line of c7 was cleared; and the wake's line counted a retry from the wake's time,
# not from the block time it gives, so a retry made while the wake was pending still held the stop.
t_firstwake() {
fixture firstwake "Conveyor: alpha: blocked: #7"$'\n'"alpha: #7 is blocked since $SINCE: tests failed"
local out
touch -t 202603011200 "$FD/last-wake.txt" || exit 1 # -t: macOS has no -d; local time, a day off at most
{ line c7 blocked 2025-12-31T00:00:00Z; line c8 blocked 2026-06-01T00:00:00Z | jq -c '.issue = 8'; } > "$T/state/retried.jsonl" || exit 1
out=$(stop)
{ jq -e '.decision == "block"' <<<"$out" > /dev/null 2>&1 && grep -qF 'alpha: not yet reported: blocked #7' <<<"$out"; } \
  || fail "wake put 2026-03-01 naming alpha #7 blocked since $SINCE with no card id, health not read, retried.jsonl [$(cat "$T/state/retried.jsonl")], reply Idle: the stop was not refused naming #7: $out"
line c7 blocked 2026-02-01T00:00:00Z >> "$T/state/retried.jsonl" || exit 1
out=$(stop true); [ -z "$out" ] || fail "the same, then c7 given back 2026-02-01, after its block at $SINCE and before the wake was put, reply Idle: the stop was refused: $out"
}

cases=(noretry retried firstwake)
# The cases CONVEYOR_SHELL_TEST_CASE names (comma-separated), as the runner selects them; all of them with none set.
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
# side_<case>: the case, its output in $B/<case>.out, and $B/<case>.passed once it passed; cases_side runs them side by
# side, at most 8 at a time. Each name is one of the cases above, checked, so the eval runs no text from outside.
for c in "${cases[@]}"; do eval "side_$c() { (t_$c && : > \"\$B/$c.passed\") > \"\$B/$c.out\" 2>&1; }"; done
cases_side side_ "${cases[@]}"
bad=0
for c in "${cases[@]}"; do
  cat "$B/$c.out" >&2
  # A pass prints `ok <case>`, named as its FAIL line names it: the pass the main-red proof reads.
  if [ -e "$B/$c.passed" ]; then echo "ok $c"; else bad=1; [ -s "$B/$c.out" ] || echo "FAIL [$c]: ended with no word" >&2; fi
done
[ "$bad" = 0 ] || exit 1

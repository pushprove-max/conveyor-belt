#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# The Foreman's status (watch-conveyor.sh --status) while the usage guard holds back the picks (issue 1999). Apart from
# status.test.sh, which is at its 600 lines, with the same fixture.
# Bug caught: with the weekly reading at the guard, the loop picked no new card and the status gave no reason: the
# released issues and "1 on the belt" alone. Health's guard.said (guardhold(), lib/control.sh; the engine case
# conveyor/tests/guardhold.test.sh checks health gives it) is now a line of the status while the hold stands, and the
# status has no such line once picks resume.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
B=$(mktemp -d); trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_LAUNCH CONVEYOR_MAIN CLAUDE_PROJECT_DIR
fail() { echo "FAIL: $*" >&2; exit 1; }
T=$B/guard M=$B/guard/alpha
export XDG_CONFIG_HOME=$T/config XDG_DATA_HOME=$T/data HOME=$T/home CONVEYOR_FOREMAN_DIR=$T/state/foreman
export CONVEYOR_FOREMAN_NOW; CONVEYOR_FOREMAN_NOW=$(jq -n '"2026-11-15T12:00:00Z" | fromdate')
mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$M/.conveyor" && git init -q "$M" && echo '{}' > "$M/.conveyor/project.json" \
  && jq -n --arg s "$T/state" --arg m "$M" '{stateDir: $s, records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
  || fail "the fixture was not made"
export CONVEYOR_FOREMAN_ASK="cat $T/snap"
LINE='picks held by the usage guard: 62% of 50%; picks resume when the weekly reading falls under 50%, or the guard is set above 62% or turned off (conveyor.sh control guard, or Pause at the weekly Claude limit in Rules)'
snap() { # <health state> <guard.said, "" for null>
  jq -n --arg st "$1" --arg said "$2" '{belt: [], queue: {next: [{issue: 99}], waiting: []}, open: {held: []}, suites: [],
    health: {time: "2026-11-15T12:00:00Z", loop: true, gh: true, blocked: [], waiting: [], stuck: [], pushFailingSince: null, state: $st,
      guard: {at: 50, reading: (if $said == "" then 30 else 62 end), said: (if $said == "" then null else $said end)}}}' > "$T/snap"
}
snap "paused by guard" "$LINE"
out=$(cd "$M" && bash "$SRC/../conveyor.sh" foreman status 2>&1) || fail "foreman status failed: $out"
grep -qxF "$LINE" <<<"$out" || fail "health state 'paused by guard', guard.said set: no guard line in: $out"
snap running ""
out=$(cd "$M" && bash "$SRC/../conveyor.sh" foreman status 2>&1) || fail "foreman status failed: $out"
! grep -q 'usage guard' <<<"$out" || fail "health state 'running', guard.said null (picks resumed): a guard line in: $out"

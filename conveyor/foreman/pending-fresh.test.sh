#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# lib.sh pending_fresh, as waiter.sh deliver runs it before a stop relays the pending wakes: each blocked card a wake
# names that `conveyor.sh health` (a stub, CONVEYOR_FOREMAN_ASK) no longer holds blocked is taken out of the wake.
# Each case calls pending_fresh directly on a wake file in the Foreman's pending folder.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
B=$(mktemp -d) || exit 1
trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_ASK CONVEYOR_MAIN CLAUDE_PROJECT_DIR
fail() { echo "FAIL [$CASE]: $*"; exit 1; }
# fixture <case> [nohost]: a Foreman folder FD of its own in $B/<case> (T), the project alpha (M) whose health prints
# $T/health, and a host file that records alpha (none with nohost).
fixture() {
  CASE=$1 T=$B/$1 M=$B/$1/alpha
  export XDG_CONFIG_HOME=$T/config HOME=$T/home CONVEYOR_FOREMAN_DIR=$T/fd CONVEYOR_MAIN=$M
  export CONVEYOR_FOREMAN_ASK="[ \"\$CONVEYOR_CMD\" = health ] || exit 3; cat $T/health"
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$T/fd/pending" "$M/.conveyor" && echo '{}' > "$M/.conveyor/project.json" || fail "the fixture was not made"
  [ "${2:-}" = nohost ] || jq -n --arg m "$M" '{records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the host file was not made"
}
# fresh <wake lines>...: the wake put, pending_fresh run on it; prints the wake left (nothing when it was removed).
fresh() {
  printf '%s\n' "$@" > "$T/fd/pending/20261209T000000Z-1-a.wake" || fail "the wake was not put"
  (. "$SRC/lib.sh" && pending_fresh) || fail "pending_fresh failed"
  cat "$T/fd/pending/20261209T000000Z-1-a.wake" 2>/dev/null
}

# Bug caught (self-heals list): c1, a follow-up of #7, was not yet reported when its follow-up c2 newly blocked, so the
# watcher's wake names c2 alone in its first line and adds c1's "not yet reported" line. c1 was retried before the
# wake was relayed: its stale line took the shared name out of the first line, which then no longer named c2.
t_nyrsummary() {
fixture nyrsummary
local f='Review follow-up of #7' l=' is blocked since 2026-12-08T09:58:00Z: tests failed'
echo "{\"blocked\": [{\"card\": \"c2\", \"issue\": 0, \"name\": \"$f\", \"since\": \"2026-12-08T09:58:00Z\", \"reason\": \"tests failed\"}]}" > "$T/health"
local out; out=$(fresh "Conveyor: alpha: blocked: $f" "alpha: $f (card c2)$l" "alpha: not yet reported: blocked $f (card c1)")
[ "$out" = "$(printf '%s\n' "Conveyor: alpha: blocked: $f" "alpha: $f (card c2)$l")" ] \
  || fail "for a wake of c2 newly blocked and c1 not yet reported, with health holding c2 alone blocked, pending_fresh did not keep c2 in the first line and drop c1's line: $out"
}

# Bug caught (self-heals list): with no host file, lib.sh records failed, so recmain found no checkout and a wake of a
# card retried since was relayed stale, not checked against health. With none, the project is this checkout, named
# for its folder (as pylib/foreman/common.py records reads it).
t_nohostfile() {
fixture nohostfile nohost
echo '{"blocked": []}' > "$T/health"
local out; out=$(fresh "Conveyor: alpha: blocked: #7" "alpha: #7 is blocked since 2026-12-08T09:58:00Z: tests failed")
[ -z "$out" ] || fail "with no host file, a wake of #7 blocked that health no longer holds blocked was kept: $out"
}

# Bug caught (self-heals list): with no host file, a checkout whose folder name has a space ("Alpha Work") is the
# project's name, but pending_fresh read a repo name of letters, digits, ., _ and - alone, so it read no repo in the
# wake and relayed a wake of #7 retried since, stale.
t_spacename() {
fixture spacename nohost
M="$T/Alpha Work"; export CONVEYOR_MAIN=$M
mkdir -p "$M/.conveyor" && echo '{}' > "$M/.conveyor/project.json" || fail "the checkout was not made"
echo '{"blocked": []}' > "$T/health"
local out; out=$(fresh "Conveyor: Alpha Work: blocked: #7" "Alpha Work: #7 is blocked since 2026-12-08T09:58:00Z: tests failed")
[ -z "$out" ] || fail "with no host file and the checkout 'Alpha Work', a wake of #7 blocked that health no longer holds blocked was kept: $out"
}

# Bug caught (self-heals list): with no host file, a checkout named "Alpha:" puts lines "Alpha:: #7 ...", whose repo
# pending_fresh read by a pattern that took both colons, so it found no separator, read no repo and relayed the wake
# of #7, retried since, stale.
t_colonname() {
fixture colonname nohost
M="$T/Alpha:"; export CONVEYOR_MAIN=$M
mkdir -p "$M/.conveyor" && echo '{}' > "$M/.conveyor/project.json" || fail "the checkout was not made"
echo '{"blocked": []}' > "$T/health"
local out; out=$(fresh "Conveyor: Alpha:: blocked: #7" "Alpha:: #7 is blocked since 2026-12-08T09:58:00Z: tests failed")
[ -z "$out" ] || fail "with no host file and the checkout 'Alpha:', a wake of #7 blocked that health no longer holds blocked was kept: $out"
}

# Bug caught (review finding): the checkout "Alpha: Work", not yet registered, queued a wake of #7 blocked; then the
# host file got a record Work whose main is a link to that checkout. The known names were then Alpha and Work, so the
# line fell back to Alpha, read "Work: #7" as Alpha's card and dropped the wake while #7 was still blocked.
# Bug caught (self-heals list): the folder name "Alpha: Work" was then known but not linked to the record Work, so
# its line read no health and was relayed stale after #7 was retried under Work. Each record's health is its own
# file here ($T/health.<repo>), so Alpha holds no #7 while Work still does, then not.
t_registeredname() {
fixture registeredname nohost
M="$T/Alpha: Work"; export CONVEYOR_MAIN=$M
export CONVEYOR_FOREMAN_ASK="[ \"\$CONVEYOR_CMD\" = health ] || exit 3; cat \"$T/health.\$CONVEYOR_REPO\""
mkdir -p "$M/.conveyor" "$T/alpha" && echo '{}' > "$M/.conveyor/project.json" && ln -s "$M" "$T/work" || fail "the checkout was not made"
jq -n --arg a "$T/alpha" --arg w "$T/work" '{records: [{repo: "Alpha", main: $a}, {repo: "Work", main: $w}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the host file was not made"
echo '{"blocked": []}' > "$T/health.Alpha"
echo '{"blocked": [{"issue": 7, "since": "2026-12-08T09:58:00Z", "reason": "tests failed"}]}' > "$T/health.Work"
local w=("Conveyor: Alpha: Work: blocked: #7" "Alpha: Work: #7 is blocked since 2026-12-08T09:58:00Z: tests failed") out
out=$(fresh "${w[@]}")
[ "$out" = "$(printf '%s\n' "${w[@]}")" ] || fail "the wake of 'Alpha: Work' queued before it was registered as Work, #7 still blocked in Work's health, was changed: '$out'"
echo '{"blocked": []}' > "$T/health.Work"
out=$(fresh "${w[@]}")
[ -z "$out" ] || fail "the wake of 'Alpha: Work' queued before it was registered as Work was kept after Work's health no longer holds #7 blocked: '$out'"
}

cases=(nyrsummary nohostfile spacename colonname registeredname)
# The cases CONVEYOR_SHELL_TEST_CASE names (comma-separated), as the runner selects them; all of them with none set.
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
for c in "${cases[@]}"; do (t_"$c" && : > "$B/$c.passed") > "$B/$c.out" 2>&1 & done
wait
. "$SRC/tests/casesreport-helper.sh"
casesreport "$B" '' "${cases[@]}" || exit 1
echo "ok [pending-fresh]"

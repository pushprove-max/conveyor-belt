#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases for issue #3992: under a pause (`control pause`), the fix cards of a refused `release` step pass the
# pause through pauselift() and pausefixes() just as a failed run's do, while a running belt sets no limit on a refused
# release. Kept in its own file because pickplan.test.sh (600 lines) and releaselimit.test.sh (592 lines) are full.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pickplan.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/releaselimit.sh"

# rp_run <jq override>: write CARDS/release/run.json for a refused `release` step of 1.64.0.
rp_run() {
  local run=$T/$CASE/cards/release/run.json
  mkdir -p "${run%/*}" && jq -n '{kind: "release", step: "release", version: "1.64.0", since: "2026-12-23T06:00:00Z",
    ended: "2026-12-23T07:00:00Z", state: "refused", restarted: null, waitStopped: null, pid: 1, reasons: []} | '"${1:-.}" > "$run" \
    || fail "the release record could not be made"
}

# rp_setup: ordinary #5, fix #21 (1.64.0), fix #22 (1.63.0), review follow-up #30 of landed fix #20 (no Release fix line),
# plus TACARDS cP (ordinary), cO (1.63.0), cH (land-branch, 1.64.0), $RP_CX (1.64.0), cF (follow-up of $RP_CX), and a refused 1.64.0 release record.
RP_CX=c20261223T074503-p-0
rp_setup() {
  local fu
  setup "$(jq -cs . \
    <(issue 5 2026-01-01 P1) \
    <(issue 20 2026-12-23T07:45:00Z P1 | jq -c '.body = "Fix 20.\n\nRelease fix: 1.64.0" | .state = "CLOSED"') \
    <(issue 21 2026-12-23T07:46:00Z P1 | jq -c '.body = "Fix it.\n\nRelease fix: 1.64.0"') \
    <(issue 22 2026-12-23T07:46:01Z P1 | jq -c '.body = "Fix it.\n\nRelease fix: 1.63.0"') \
    <(issue 30 2026-12-23T07:46:02Z P1 | jq -c '.body = "Follow-up to #20 (Conveyor card c0-20). The last review of that card said NO-GO."'))"
  fx_in 'printf "%s\n" "$FOLLOWUP"'; fu=$(cat "$T/$CASE/run.out")
  jq -c --arg fu "$fu" 'map(if .number == 30 then .labels += [{name: $fu}] else . end)' "$STUB/issues.json" > "$STUB/issues.new" \
    && mv "$STUB/issues.new" "$STUB/issues.json" || fail "could not label follow-up #30"
  mkdir -p "$ST/archive" && landed 20 '[30]' >> "$ST/archive/ended.jsonl"
  printf '%s\n' \
    'c20261223T074500-p-0 2026-12-23T07:45:00Z Release fix: 1.63.0' \
    'c20261223T074501-p-0 2026-12-23T07:45:01Z Do it.' \
    'c20261223T074502-p-0 2026-12-23T07:45:02Z Release fix: 1.64.0' \
    "$RP_CX 2026-12-23T07:45:03Z Release fix: 1.64.0" \
    'c20261223T074504-p-0 2026-12-23T07:45:04Z Follow-up to fix.' | ppcards
  jq -c --arg fu "$fu" '(.cards[] | select(.id == "c20261223T074502-p-0")).label = "Branch: fix-it"
    | (.cards[] | select(.id == "c20261223T074504-p-0")).labels = [$fu]' "$ST/testactions/cards.json" > "$T/$CASE/cards.new" \
    && mv "$T/$CASE/cards.new" "$ST/testactions/cards.json" || fail "could not mark cH/cF"
  rp_run
}

# Bug it catches (#3992): with the belt paused and a refused `release` step of 1.64.0, pauselift() left the belt paused
# and rellimit() returned no fixes, so fix card cX and fix issue #21 waited until `control resume`. Only released
# kind-release fixes of 1.64.0 pass (ordinary #5/cP, follow-up #30, wrong-version #22/cO, land-branch cH wait); a
# sign-in pause, a refused release-prep, an ended-null run, a released run, and an active RELHOLD all hold everything;
# and relfixes starts no run after the record is refused.
t_refusedpausepick() {
  rp_setup
  loop control pause > /dev/null || fail "control pause failed"
  local dry got lk
  dry=$(loop pick --dry --issues "$STUB/issues.json" --state "$ST" 2>&1) \
    && [ "$dry" = 21 ] || fail "paused with refused release 1.64.0, pick --dry printed '$dry', not 21"
  got=$(rlpick); [ "$got" = "0 $RP_CX" ] || fail "paused with refused release 1.64.0, first pick was '$got', not '0 $RP_CX': $(cat "$T/$CASE/run.out")"
  got=$(rlpick); [ "${got%% *}" = 21 ] || fail "paused with refused release 1.64.0, second pick was '$got', not issue 21: $(cat "$T/$CASE/run.out")"
  got=$(rlpick); [ -z "$got" ] || fail "paused with refused release 1.64.0, third pick let through '$got': $(cat "$T/$CASE/run.out")"
  # Follow-up, wrong-version, ordinary, and land-branch cards all remain unpicked.
  [ "$(jq -sc '[.[] | select(.step == "picked") | if .issue == 0 then .entry else .issue end]' "$ST/cards.jsonl")" = "[\"$RP_CX\",21]" ] \
    || fail "unexpected picked set: $(jq -sc '[.[] | select(.step == "picked")]' "$ST/cards.jsonl")"
  # A refused release never triggers relfixes auto-restart.
  fx_in 'bash() { [ "${2:-}" = release-run ] && echo "$*" >> "$STUB/rr" || command bash "$@"; }; cd "$R" && relfixes'
  [ "$RC" = 0 ] && [ ! -e "$STUB/rr" ] || fail "relfixes acted on a refused release: $(cat "$STUB/rr" "$T/$CASE/run.out" 2>/dev/null)"
  # Reset cards so #21 and cX are ready again, then verify holds that must keep everything paused.
  : > "$ST/cards.jsonl"
  fx_in 'signinpause "the sign-in failed"'; got=$(rlpick)
  [ -z "$got" ] || fail "sign-in pause let refused-release fix through: '$got'"
  # Bug it catches (#3992 E3): sign-in pause must not turn on the refused release's limit in rellimit() either.
  fx_in 'rellimit "$(cat "$STUB/issues.json")" 2>/dev/null'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '{"issues": [], "cards": []}' ] \
    || fail "sign-in pause with refused release turned on the limit: '$(cat "$T/$CASE/run.out")' (exit $RC)"
  [ "$(cat "$ST/release-limit.txt")" = 'the release limit is off: release 1.64.0 refused; the belt is paused, so pick takes nothing' ] \
    || fail "sign-in pause with refused release, release-limit.txt said '$(cat "$ST/release-limit.txt")'"
  fx_in 'c=$(ctl) && ctlput "$c" "$(jq -c ".signin = null" <<<"$c")"'
  # An active release hold blocks refused-release fixes even while run.json still says refused.
  { exec {lk}>>"$ST/release.hold"; } && flock -n "$lk" || fail "could not lock release.hold"
  got=$(rlpick); exec {lk}>&-
  [ -z "$got" ] || fail "active release hold let refused-release fix through: '$got'"
  rp_run '.step = "release-prep"'; got=$(rlpick)
  [ -z "$got" ] || fail "refused release-prep let fix through under pause: '$got'"
  rp_run '.state = "released"'; got=$(rlpick)
  [ -z "$got" ] || fail "released run let fix through under pause: '$got'"
  rp_run '.ended = null | .state = "running"'; got=$(rlpick)
  [ -z "$got" ] || fail "running release let fix through under pause: '$got'"
}

# Bug it catches (#3992): with the belt paused and a refused `release` step of 1.64.0, held fix cards or fix cards of
# another version must pick nothing, and rellimit() must return the empty limit set.
t_refusedpauseheld() {
  setup "$(jq -cs . \
    <(issue 5 2026-01-01 P1) \
    <(issue 21 2026-12-23T07:46:00Z P1 | jq -c '.body = "Fix it.\n\nRelease fix: 1.64.0"') \
    <(issue 22 2026-12-23T07:46:01Z P1 | jq -c '.body = "Fix it.\n\nRelease fix: 1.63.0"'))"
  printf '%s\n' \
    'cH 2026-12-23T07:45:00Z Release fix: 1.64.0' \
    'cO 2026-12-23T07:45:01Z Release fix: 1.63.0' | ppcards
  jq -c '(.cards[] | select(.id == "cH")).held = true' "$ST/testactions/cards.json" > "$T/$CASE/cards.new" \
    && mv "$T/$CASE/cards.new" "$ST/testactions/cards.json" || fail "could not hold cH"
  loop control hold 21 > /dev/null || fail "control hold 21 failed"
  loop control pause > /dev/null || fail "control pause failed"
  rp_run
  local got dry
  got=$(rlpick); [ -z "$got" ] || fail "paused with only held/other-version fixes, picked '$got'"
  dry=$(loop pick --dry --issues "$STUB/issues.json" --state "$ST" 2>&1)
  [ -z "$dry" ] || fail "paused with only held/other-version fixes, pick --dry printed '$dry'"
  fx_in 'rellimit "$(cat "$STUB/issues.json")"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '{"issues": [], "cards": []}' ] \
    || fail "paused with no eligible refused-release fix, rellimit printed '$(cat "$T/$CASE/run.out")' (exit $RC)"
  # Bug it catches (#3992 E2): when no fix card passes the pause, the log must not say pick takes the queue in its order.
  [ "$(cat "$ST/release-limit.txt")" = 'the release limit is off: release 1.64.0 refused; the belt is paused, so pick takes nothing' ] \
    || fail "paused with no eligible refused-release fix, release-limit.txt said '$(cat "$ST/release-limit.txt")'"
}

# Bug it catches (#3992): with the belt running and a refused `release` step of 1.64.0, the refused-release pause lift
# must not turn on the release limit or block ordinary ready card #5.
t_refusedrunning() {
  setup "$(jq -cs . \
    <(issue 5 2026-01-01 P1) \
    <(issue 21 2026-12-23T07:46:00Z P1 | jq -c '.body = "Fix it.\n\nRelease fix: 1.64.0"'))"
  rp_run
  local got
  fx_in 'rellimit "$(cat "$STUB/issues.json")" 2>/dev/null'
  [ "$RC" = 0 ] && [ ! -s "$T/$CASE/run.out" ] \
    || fail "running belt with refused release set a release limit: '$(cat "$T/$CASE/run.out")' (exit $RC)"
  got=$(rlpick); [ "${got%% *}" = 5 ] || fail "running belt with refused release did not pick ordinary #5 first: '$got'"
}

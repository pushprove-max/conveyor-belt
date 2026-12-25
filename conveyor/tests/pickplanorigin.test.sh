#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine case: the origin on the picked line of a card with no GitHub issue (the pick of a Tests page entry,
# lib/testaction.sh, its origin from cardorigin(), lib/cardlanes.sh), which Metrics counts the cards and dollars of
# (jq/metrics.jq) with the lanes on or off.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pickplan.sh" # ppcards()

# Bug it catches: the picked line of an entry lost its origin (cardorigin() dropped from the pick, lib/testaction.sh),
# and no case failed: Metrics then counted a release fix and a split part as `other`. Here, with the lanes off (the
# default record), the pick takes entry cR, a release fix, then entry cS, a split part of #3, and each picked line
# names its origin. pick() is called as the turn calls it, as only its picked line is under test.
t_pickplanorigin() {
  setup '[]'
  printf '%s\n' 'cR 2026-11-01T00:00:01Z Release fix: v1.2.0 notes' 'cS 2026-11-01T00:00:02Z' | ppcards
  jq -c '.cards |= map(if .id == "cS" then .label = "Split part of #3" else . end)' "$ST/testactions/cards.json" > "$T/$CASE/cards.json" \
    && cp "$T/$CASE/cards.json" "$ST/testactions/cards.json" || fail "entry cS was not made a split part"
  fx_in 'c=$(ctl); echo "first: $(pick "" "" "[]" "$c")"; echo "second: $(pick "" "" "[]" "$c")"'
  local got; got=$(st 'select(.step == "picked") | "\(.entry) \(.origin)"' | sort)
  [ "$got" = "$(printf '%s\n' 'cR release-fix' 'cS split-slice')" ] \
    || fail "the picked lines of release fix cR and split part cS named the origins '$got': $(cat "$T/$CASE/run.out")"
}

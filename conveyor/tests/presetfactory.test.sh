#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine case: the built-in preset Factory default (conveyor/lib/presets.json), applied through `conveyor.sh preset`,
# and the engine's own values for a rule that a record does not hold, which the preset does not change.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bugs it catches: Factory default version 2 does not set the rules Conveyor recommends for a new project (cards at
# once 8, the 8 lanes in order, new issues held, push on, Land as pr, Merge PR release, the usage guard off), or its
# apply changes a seat or an account; a record with no cap and no start reads other than 6 and queue (the engine's
# own values stay); or a record that applied version 1 loses its values, or the list does not name version 2 as newer.
t_presetfactory() {
  local out seats lanes
  setup "[$(issue 7 2026-01-01)]"
  # A record that holds other rules but no cap and no start: ctlcheck() fills those two with the engine's own values
  # (no record at all would skip ctlcheck(), as ctlread() returns the defaults whole).
  echo '{"rules":{"P1":false}}' > "$ST/control.json"
  # P1 false shows the record itself was read, not the defaults in its place.
  fx_in 'ctl | jq -c "[.cap, .start, .rules.P1]"'
  [ "$(cat "$T/$CASE/run.out")" = '[6,"queue",false]' ] || fail "a record {\"rules\":{\"P1\":false}} with no cap and no start did not read cap 6 and start queue: $(cat "$T/$CASE/run.out")"
  # A record that applied version 1 keeps its values, and the list names version 2 as the one now.
  echo '{"cap":6,"start":"queue","preset":{"id":"factory-default","version":1,"at":"2026-11-01T00:00:00Z","set":{"cap":6,"start":"queue"},"was":{}}}' > "$ST/control.json"
  out=$(loop preset list 2>&1) && [ "$(jq -c '[.here.version, .here.now]' <<<"$out")" = '[1,2]' ] \
    && [ "$(jq -c '[.cap, .start, .preset.version]' "$ST/control.json")" = '[6,"queue",1]' ] \
    || fail "preset list of a record that applied Factory default version 1 did not keep its values or name version 2: $out / $(cat "$ST/control.json")"
  rm -f "$ST/control.json"
  fx_in 'ctl | jq -c "[.model, .reviewer, .judge, .tests, .fix, .testFix, .account, .reviewAccount]"'
  seats=$(cat "$T/$CASE/run.out")
  out=$(loop preset apply factory-default 2>&1) || fail "preset apply factory-default on a new record failed: $out"
  lanes='[["release","issue","followup","test"],["release","issue","followup","test"],["release","issue","followup","heal","test"],["release","issue","followup","heal","test"],["release","followup","heal","test","issue"],["release","followup","heal","test","issue"],["red","hand","followup","issue"],["followup","issue","heal"]]'
  fx_in 'ctl | jq -c "[.cap, .lanes, .start, .rules.push, .landAs, .prMerge, .guard, .preset.id, .preset.version]"'
  [ "$(cat "$T/$CASE/run.out")" = "[8,$lanes,\"held\",true,\"pr\",\"release\",null,\"factory-default\",2]" ] \
    || fail "preset apply factory-default did not set the recommended rules: $(cat "$T/$CASE/run.out") / $out"
  fx_in 'ctl | jq -c "[.model, .reviewer, .judge, .tests, .fix, .testFix, .account, .reviewAccount]"'
  [ "$(cat "$T/$CASE/run.out")" = "$seats" ] || fail "preset apply factory-default changed a seat or an account: $seats -> $(cat "$T/$CASE/run.out")"
}

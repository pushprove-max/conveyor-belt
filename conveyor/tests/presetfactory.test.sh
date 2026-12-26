#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine case: the built-in preset Factory default (conveyor/lib/presets.json), applied through `conveyor.sh preset`,
# and the engine's own values for a rule that a record does not hold, which the preset does not change; the built-in
# presets that a release deleted (the file's gone list).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# A saved Shadow choice must read as Off and leave no Shadow value on the next save.
t_presetpick() {
  setup '[]'
  local out f
  f=$(loop preset list | jq -er .file) || fail "preset list gave no file"
  mkdir -p "${f%/*}" || fail "could not create the presets folder"
  echo '{"conveyorPreset":1,"presets":[{"id":"old","name":"Old","version":1,"set":{"rules":{"pick":"shadow"}}}]}' > "$f"
  out=$(CONVEYOR_PY_VERIFY=1 loop preset list) && jq -e '.presets[] | select(.id == "old") | .set.rules.pick == "off"' <<<"$out" >/dev/null \
    || fail "preset list did not read the old pick as off: $out"
  out=$(loop preset save New --set '{"rules":{"pick":"shadow"}}' 2>&1) && fail "preset save accepted a new Shadow pick: $out"
  out=$(loop preset save New --set '{"rules":{"pick":"on"}}' 2>&1) && [[ $out == *"Pick settings was Shadow"* ]] \
    && jq -e '[.presets[].set.rules.pick] == ["off","on"]' "$f" >/dev/null || fail "preset save did not migrate the old pick: $out"
}

# Bugs it catches: Factory default version 4 does not set the rules Conveyor recommends for a new project (cards at
# once 8, the 8 lanes in order, new issues held, push on, Land as pr, Merge PR release, the usage guard off), or its
# apply changes a seat or an account; a record with no cap and no start reads other than 6 and queue (the engine's
# own values stay); or a record that applied version 1 loses its values, or the list does not name version 4 as newer.
t_presetfactory() {
  local out seats lanes
  setup "[$(issue 7 2026-01-01)]"
  # A record that holds other rules but no cap and no start: ctlcheck() fills those two with the engine's own values
  # (no record at all would skip ctlcheck(), as ctlread() returns the defaults whole).
  echo '{"rules":{"P1":false}}' > "$ST/control.json"
  # P1 false shows the record itself was read, not the defaults in its place.
  fx_in 'ctl | jq -c "[.cap, .start, .rules.P1]"'
  [ "$(cat "$T/$CASE/run.out")" = '[6,"queue",false]' ] || fail "a record {\"rules\":{\"P1\":false}} with no cap and no start did not read cap 6 and start queue: $(cat "$T/$CASE/run.out")"
  # A record that applied version 1 keeps its values, and the list names version 4 as the one now.
  echo '{"cap":6,"start":"queue","preset":{"id":"factory-default","version":1,"at":"2026-11-01T00:00:00Z","set":{"cap":6,"start":"queue"},"was":{}}}' > "$ST/control.json"
  out=$(loop preset list 2>&1) && [ "$(jq -c '[.here.version, .here.now]' <<<"$out")" = '[1,4]' ] \
    && [ "$(jq -c '[.cap, .start, .preset.version]' "$ST/control.json")" = '[6,"queue",1]' ] \
    || fail "preset list of a record that applied Factory default version 1 did not keep its values or name version 4: $out / $(cat "$ST/control.json")"
  rm -f "$ST/control.json"
  fx_in 'ctl | jq -c "[.model, .reviewer, .judge, .tests, .fix, .testFix, .account, .reviewAccount]"'
  seats=$(cat "$T/$CASE/run.out")
  out=$(loop preset apply factory-default 2>&1) || fail "preset apply factory-default on a new record failed: $out"
  jq -e '.fixSession == "resume"' "$ST/control.json" >/dev/null || fail "Factory default forced cold fixes"
  lanes='[["release","issue","followup","test"],["release","issue","followup","test"],["release","issue","followup","heal","test"],["release","issue","followup","heal","test"],["release","followup","heal","test","issue"],["release","followup","heal","test","issue"],["red","hand","followup","issue"],["followup","issue","heal"]]'
  fx_in 'ctl | jq -c "[.cap, .lanes, .start, .rules.push, .landAs, .prMerge, .guard, .preset.id, .preset.version, .preset.set.rules.bugproof, .rules.bugproof]"'
  [ "$(cat "$T/$CASE/run.out")" = "[8,$lanes,\"held\",true,\"pr\",\"release\",null,\"factory-default\",4,false,false]" ] \
    || fail "preset apply factory-default did not set the recommended rules: $(cat "$T/$CASE/run.out") / $out"
  fx_in 'ctl | jq -c "[.model, .reviewer, .judge, .tests, .fix, .testFix, .account, .reviewAccount]"'
  [ "$(cat "$T/$CASE/run.out")" = "$seats" ] || fail "preset apply factory-default changed a seat or an account: $seats -> $(cat "$T/$CASE/run.out")"
}

# Bugs it catches: a built-in preset that a release deleted (solo) is still listed, or listed beside Factory default;
# a record that names it shows no "no longer a built-in preset", can apply it again, or loses Put back or Undo of its
# apply; a preset of yours whose from names it is dropped or rewritten by the list; or a new preset of yours named Solo
# takes the id solo, so the record that names solo would show your preset in force.
t_presetgone() {
  local out f rec='{"cap":3,"preset":{"id":"solo","version":1,"at":"2026-11-01T00:00:00Z","set":{"cap":1},"was":{"preset":null,"cap":4}}}'
  setup "[$(issue 7 2026-01-01)]"
  out=$(loop preset list 2>&1) && f=$(jq -r .file <<<"$out") && [ ! -e "$f" ] \
    && [ "$(jq -c '[.presets[] | [.id, .name, .version, .builtin]]' <<<"$out")" = '[["factory-default","Factory default",4,true]]' ] \
    || fail "preset list with no presets file of this machine did not list Factory default version 4 alone: $out"
  # A record that applied solo over cap 4, then set cap 3. CONVEYOR_PY_VERIFY: the shell's list must print the same.
  echo "$rec" > "$ST/control.json"
  out=$(CONVEYOR_PY_VERIFY=1 loop preset list 2>&1) && [ "$(jq -c '.here | [.id, .name, .note]' <<<"$out")" = '["solo",null,"no longer a built-in preset"]' ] \
    || fail "preset list of a record $rec did not say solo is no longer a built-in preset: $out"
  out=$(loop preset apply solo 2>&1) && fail "preset apply solo, a deleted built-in preset, was not refused: $out"
  out=$(loop preset putback 2>&1) && [ "$(jq -c '[.cap, .preset.id]' "$ST/control.json")" = '[1,"solo"]' ] \
    || fail "preset putback on a record $rec did not put back cap 1 of solo: $out / $(cat "$ST/control.json")"
  echo "$rec" > "$ST/control.json"
  out=$(loop preset undo 2>&1) && [ "$(jq -c '[.cap, .preset]' "$ST/control.json")" = '[4,null]' ] \
    || fail "preset undo on a record $rec did not give back cap 4 from before the apply of solo: $out / $(cat "$ST/control.json")"
  # Your presets: one copied from solo stays as it is, and a new one named Solo takes another id than solo.
  out=$(loop preset save "Mine" --from solo --set '{"cap":2}' 2>&1) && cp "$f" "$T/$CASE/mine" \
    && out=$(loop preset list 2>&1) && cmp -s "$f" "$T/$CASE/mine" \
    && [ "$(jq -c '[.presets[] | select(.builtin | not) | [.id, .from, .set]]' <<<"$out")" = '[["mine","solo",{"cap":2}]]' ] \
    || fail "preset list after preset save Mine --from solo did not list it as saved, or changed its file: $out"
  out=$(loop preset save "Solo" --set '{"cap":2}' 2>&1) && [ "$(jq -r .id <<<"$out")" = solo-2 ] \
    || fail "preset save Solo did not take another id than solo, the deleted built-in preset: $out"
}

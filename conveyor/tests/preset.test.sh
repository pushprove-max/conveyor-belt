#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: Rules presets (`conveyor.sh preset`, lib/preset.sh). The eight built-ins; your presets in presets.json
# beside the host file, shared by every project; apply in one write with one Undo; save, versions, delete; export and
# import with each value checked as `control` checks it.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
# shellcheck disable=SC2034 # the closure tool reads this line; the cases here do not use SRC
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
mine() { printf '%s\n' "$XDG_CONFIG_HOME/conveyor/presets.json"; }

# Bug it catches: a built-in preset was missing, renamed, held a model seat or a project's own setting, held a value
# that `control` refuses, or set Solo other than the owner's table; or a machine with no presets.json listed nothing,
# or listed it with no line that says the file cannot be read.
t_presetbuiltins() {
  local out
  setup '[]'
  out=$(loop preset list) || fail "preset list failed: $out"
  [ "$(jq -c '[.presets[] | select(.builtin) | .name]' <<<"$out")" = '["Solo","Factory default","Full belt","Careful","Low spend","Overnight","Pull request flow","Hotfix"]' ] \
    || fail "preset list does not give the eight built-ins in order: $(jq -c '[.presets[].name]' <<<"$out")"
  [[ $(jq -r .unread <<<"$out") == *"$(mine) cannot be read"* ]] || fail "with no presets.json, preset list has no line that says it cannot be read: $(jq -c .unread <<<"$out")"
  [ "$(jq -c '[.presets[].set | (keys - ["rules"])[] | select(IN("model", "reviewer", "judge", "tests"))]' <<<"$out")" = '[]' ] || fail "a built-in preset sets a model seat: $(jq -c '[.presets[].set]' <<<"$out")"
  [ "$(jq -c '.presets[] | select(.id == "solo") | .set' <<<"$out")" = '{"cap":1,"pushCheck":true,"rules":{"teststep":"solo","teststeponly":false,"pushbatch":false}}' ] \
    || fail "Solo is not cap 1, teststep solo, teststeponly off, push-check on and pushbatch off: $(jq -c '.presets[] | select(.id == "solo")' <<<"$out")"
  out=$(engine_once ". \"\$HERE/lib/preset.sh\"; "'jq -c ".presets[].set" "$PRESETS0" | while IFS= read -r s; do presetcheck "$s" | jq -c .skipped; done | sort -u') && [ "$out" = '[]' ] \
    || fail "a built-in preset holds a rule the checks refuse: $out"
  # The review's case: Factory default left New issues start in, May decline and Always accept as a project set them.
  local keys
  keys=$(engine_once '. "$HERE/lib/preset.sh"; printf "[%s, %s]\n" "$PRESETTOP" "$PRESETRULES"') || fail "the preset keys did not read: $keys"
  out=$(jq -c --slurpfile d "$SRC/lib/control-defaults.json" --argjson k "$keys" '(.presets[] | select(.id == "factory-default") | .set) as $s | $d[0] as $d
    | [($k[0][] | select(IN("model", "reviewer", "judge", "tests") | not) | . as $x | select($s[$x] != $d[$x] or ($s | has($x) | not))),
       ($k[1][] | . as $x | select($s.rules[$x] != $d.rules[$x] or ($s.rules | has($x) | not)))]' "$SRC/lib/presets.json") \
    && [ "$out" = '[]' ] || fail "Factory default does not set each rule a preset can hold but the seats at its default (control-defaults.json): $out"
}

# Bug it catches: apply wrote rules a --skip named or left some out, kept no was for Undo, or Undo did not put every
# rule and the preset before back; or apply of a preset whose teststep=solo met teststeponly on in the record (or
# left on by a --skip) wrote teststep solo, or refused the preset's other rules with it.
t_presetapply() {
  local before out
  setup '[]'
  loop control cap 2 > /dev/null
  before=$(loop control)
  out=$(loop preset apply solo --skip pushbatch) || fail "preset apply solo failed: $out"
  [ "$(jq -c '[.cap, .pushCheck, .rules.teststep, .rules.teststeponly, .rules.pushbatch, .preset.id, .preset.version, .preset.was]' <<<"$out")" \
    = '[1,true,"solo",false,false,"solo",1,{"preset":null,"cap":2,"pushCheck":null,"rules":{"teststep":"on"}}]' ] \
    || fail "preset apply solo did not write Solo's rules with the was of each: $(jq -c '{cap, pushCheck, rules, preset}' <<<"$out")"
  [ "$(loop control | jq -c .)" = "$(jq -c . <<<"$out")" ] || fail "the record does not hold what apply printed"
  out=$(loop preset undo) || fail "preset undo failed: $out"
  [ "$(jq -c 'del(.preset)' <<<"$out")" = "$(jq -c 'del(.preset)' <<<"$before")" ] && [ "$(jq -c .preset <<<"$out")" = null ] \
    || fail "preset undo did not put the record back: $(jq -c '{cap, pushCheck, rules, preset}' <<<"$out")"
  out=$(loop preset undo 2>&1); [ $? != 0 ] || fail "a second preset undo was taken with no apply to undo: $out"
  loop preset save 'Solo only' --set '{"rules": {"teststep": "solo"}}' > /dev/null || fail "preset save of teststep solo alone failed"
  loop control rules teststeponly=on > /dev/null
  out=$(loop preset diff solo-only) && [[ $(jq -r '.changes[] | select(.key == "teststep") | .kept' <<<"$out") == "kept: refused, teststep=solo with teststeponly=on is refused"* ]] \
    || fail "preset diff of teststep=solo onto teststeponly on does not mark the row refused: $out"
  out=$(loop preset apply solo-only) && [ "$(jq -c '[.rules.teststep, .rules.teststeponly, .preset.id]' <<<"$out")" = '["on",true,"solo-only"]' ] \
    || fail "apply of teststep=solo onto teststeponly on wrote teststep solo: $out"
  out=$(loop preset apply solo --skip teststeponly) && [ "$(jq -c '[.cap, .pushCheck, .rules.teststep, .rules.teststeponly]' <<<"$out")" = '[1,true,"on",true]' ] \
    || fail "apply of Solo with its teststeponly off skipped did not keep teststep on and apply the rest: $out"
}

# Bug it catches: a preset apply turned on teststeponly while the record had testskip on (Full belt), or testskip
# while it had teststeponly on, so no test ran before a card landed; or its diff showed that change as one Apply
# makes (the preview and the apply did not agree); or the refused change took the preset's other rules with it.
t_presettestskip() {
  local out
  setup '[]'
  loop control rules testskip=on > /dev/null || fail "control rules testskip=on was refused"
  out=$(loop preset diff full-belt) && [[ $(jq -r '.changes[] | select(.key == "teststeponly") | .kept' <<<"$out") == "kept: refused, testskip=on with teststeponly=on is refused"* ]] \
    || fail "preset diff of Full belt (teststeponly on) onto testskip on does not mark the row refused: $out"
  out=$(loop preset apply full-belt) && [ "$(jq -c '[.rules.testskip, .rules.teststeponly, .rules.pushbatch, .preset.id]' <<<"$out")" = '[true,false,true,"full-belt"]' ] \
    || fail "apply of Full belt onto testskip on wrote teststeponly on, or not its other rules: $(jq -c '{rules, preset}' <<<"$out")"
  loop control rules testskip=off > /dev/null && loop control rules teststeponly=on > /dev/null || fail "control rules testskip=off teststeponly=on was refused"
  loop preset save 'Skip tests' --set '{"rules": {"testskip": true}}' > /dev/null || fail "preset save of testskip on alone failed"
  out=$(loop preset diff skip-tests) && [[ $(jq -r '.changes[] | select(.key == "testskip") | .kept' <<<"$out") == "kept: refused, testskip=on with teststeponly=on is refused"* ]] \
    || fail "preset diff of testskip=on onto teststeponly on does not mark the row refused: $out"
  out=$(loop preset apply skip-tests) && [ "$(jq -c '[.rules.testskip, .rules.teststeponly, .preset.id]' <<<"$out")" = '[false,true,"skip-tests"]' ] \
    || fail "apply of testskip=on onto teststeponly on wrote testskip on: $(jq -c '{rules, preset}' <<<"$out")"
  # Bug it catches too (review E12): with testskip on, a preset's testskip off skipped (--skip testskip) left its
  # teststeponly on to be applied, so the whole apply was refused (testskipkept() after --skip, presetapply_()); the
  # teststeponly change is kept and the preset's other rules apply.
  loop control rules teststeponly=off pushbatch=off > /dev/null && loop control rules testskip=on > /dev/null || fail "control rules teststeponly=off pushbatch=off testskip=on was refused"
  loop preset save 'Only step' --set '{"rules": {"testskip": false, "teststeponly": true, "pushbatch": true}}' > /dev/null || fail "preset save of testskip off, teststeponly on and pushbatch on failed"
  out=$(loop preset apply only-step --skip testskip) && [ "$(jq -c '[.rules.testskip, .rules.teststeponly, .rules.pushbatch, .preset.id]' <<<"$out")" = '[true,false,true,"only-step"]' ] \
    || fail "apply of only-step --skip testskip onto testskip on did not keep teststeponly off and apply pushbatch: $out"
}

# Bug it catches (the review's case): apply recorded a rule the owner skipped as one the project took, so at once the
# Board said a rule changed since Apply, and Put back wrote the value whose row was cleared.
t_presetskipset() {
  local out
  setup '[]'
  loop control cap 6 > /dev/null || fail "control cap 6 was refused"
  out=$(loop preset apply solo --skip cap) && [ "$(jq -c '[.cap, (.preset.set | has("cap")), .preset.set.rules.teststep]' <<<"$out")" = '[6,false,"solo"]' ] \
    || fail "preset apply solo --skip cap at cap 6 recorded cap in the preset's set: $(jq -c '{cap, preset}' <<<"$out")"
  [ "$(loop preset list | jq -c .here.changed)" = '[]' ] || fail "after preset apply solo --skip cap, the cap skipped shows as changed since: $(loop preset list | jq -c .here)"
  out=$(loop preset putback) && [ "$(jq -c .cap <<<"$out")" = 6 ] || fail "preset putback after apply solo --skip cap set the skipped cap: $(jq -c .cap <<<"$out")"
}

# Bug it catches (the review's case): the Board's Undo of its apply, sent after another apply from a shell, undid that
# other apply and left the Board's in force; or an Undo with the right time was refused.
t_presetundoat() {
  local out at before
  setup '[]'
  at=$(loop preset apply solo | jq -r .preset.at) && [ -n "$at" ] || fail "preset apply solo gave no preset.at"
  CONVEYOR_NOW=$(( $(date +%s) + 60 )) loop preset apply hotfix > /dev/null || fail "preset apply hotfix failed"
  before=$(loop control)
  out=$(loop preset undo --at "$at" 2>&1); [ $? = 2 ] && [[ $out == *"is not the one made at $at"* ]] \
    || fail "preset undo --at $at (Solo's apply) was taken after Hotfix was applied since: $out"
  [ "$(loop control)" = "$before" ] || fail "the refused preset undo --at $at changed the record"
  at=$(jq -r .preset.at <<<"$before")
  out=$(loop preset undo --at "$at") && [ "$(jq -r .preset.id <<<"$out")" = solo ] || fail "preset undo --at $at (Hotfix's apply) did not put Solo back in force: $out"
}

# Bug it catches (the review's case): after Solo, Low spend's teststeponly on is refused with the record's teststep
# solo, and the refusal stopped the whole apply, so the weekly pause and dollar limits stayed as they were too.
t_presetrefused() {
  local out
  setup '[]'
  loop preset apply solo > /dev/null || fail "preset apply solo failed"
  out=$(loop preset diff low-spend) && [[ $(jq -r '.changes[] | select(.key == "teststeponly") | .kept' <<<"$out") == "kept: refused,"* ]] \
    || fail "preset diff low-spend after Solo does not mark teststeponly refused: $out"
  out=$(loop preset apply low-spend) || fail "preset apply low-spend after Solo failed: $out"
  [ "$(jq -c '[.cap, .guard, .rules.cardusd, .rules.issueusd, .rules.teststeponly, .rules.teststep]' <<<"$out")" = '[2,80,5,10,false,"solo"]' ] \
    || fail "apply of Low spend after Solo did not apply its rules but teststeponly: $(jq -c '{cap, guard, rules}' <<<"$out")"
}

# Bug it catches: a new version of a preset showed as a rule the project changed, Put back wrote the new version's
# value, an apply previewed at one version wrote a newer one, or a save after a delete took the deleted preset's id,
# so a project that used it showed the new preset in force with no apply.
t_presetversion() {
  local out before
  setup '[]'
  loop preset save Mine --set '{"cap": 2}' > /dev/null && loop preset apply mine > /dev/null || fail "preset save and apply of Mine failed"
  loop preset save Mine --id mine --set '{"cap": 4}' > /dev/null || fail "preset save of Mine version 2 failed"
  out=$(loop preset list) && [ "$(jq -c '.here | [.version, .now, .changed]' <<<"$out")" = '[1,2,[]]' ] \
    || fail "after Mine version 2 was saved, the project applied at version 1 shows rules changed: $(jq -c .here <<<"$out")"
  loop control cap 3 > /dev/null
  [ "$(loop preset list | jq -c .here.changed)" = '["cap"]' ] || fail "a cap changed since the apply is not listed: $(loop preset list | jq -c .here)"
  out=$(loop preset putback) && [ "$(jq -c '[.cap, .preset.version]' <<<"$out")" = '[2,1]' ] || fail "putback did not put cap back to version 1's 2: $out"
  before=$(loop control)
  out=$(loop preset apply mine --version 1 2>&1); [ $? = 2 ] && [[ $out == *"at version 2 now"* ]] || fail "an apply previewed at version 1 was taken at version 2: $out"
  [ "$(loop control)" = "$before" ] || fail "the refused apply of an old version changed the record"
  loop preset delete mine > /dev/null && out=$(loop preset save Mine) && [ "$(jq -r .id <<<"$out")" != mine ] \
    || fail "a save after the delete of mine took its id: $out"
  [ "$(loop preset list | jq -c .here.name)" = null ] || fail "the project shows a new preset in force with no apply: $(loop preset list | jq -c .here)"
}

# Bug it catches: a preset took an OpenCode builder with an effort, which `control model opencode <model> <effort>`
# refuses (an OpenCode builder takes none), while its reviewer seat takes one. Also (the review's case): a seat saved
# with no effort was written with none, so the next read of the record filled in the seed's medium, where `control
# judge codex m1` writes effort null.
t_presetopencode() {
  local out
  setup '[]'
  out=$(engine_once '. "$HERE/lib/preset.sh"; presetcheck "{\"model\": {\"cli\": \"opencode\", \"model\": \"m1\", \"effort\": \"low\"}, \"reviewer\": {\"cli\": \"opencode\", \"model\": \"m1\", \"effort\": \"low\"}, \"judge\": {\"cli\": \"codex\", \"model\": \"m1\"}}"') \
    || fail "presetcheck failed: $out"
  [ "$(jq -c '[(.set | keys), .skipped, .set.judge]' <<<"$out")" = '[["judge","reviewer"],[{"key":"model","why":"an OpenCode builder takes no effort: name the model alone"}],{"cli":"codex","model":"m1","effort":null}]' ] \
    || fail "presetcheck of an OpenCode builder and reviewer, each at effort low, and a Codex judge with no effort, did not skip the builder alone and give the judge effort null: $out"
}

# Bug it catches: a preset skipped an antigravity reviewer, judge or Tests seat as "antigravity runs only the builder
# seat", though `control reviewer|judge|tests antigravity <model>` takes each.
t_presetantigravity() {
  local out
  setup '[]'
  out=$(engine_once '. "$HERE/lib/preset.sh"; presetcheck "{\"reviewer\": {\"cli\": \"antigravity\", \"model\": \"g1\", \"effort\": \"high\"}, \"judge\": {\"cli\": \"antigravity\", \"model\": \"g1\"}, \"tests\": {\"cli\": \"antigravity\", \"model\": \"g1\", \"effort\": \"low\"}}"') \
    || fail "presetcheck failed: $out"
  [ "$(jq -c '[(.set | keys), .skipped, .set.judge.effort]' <<<"$out")" = '[["judge","reviewer","tests"],[],null]' ] \
    || fail "presetcheck of an antigravity reviewer (effort high), judge (no effort) and Tests seat (effort low) did not keep all three: $out"
}

# Bug it catches (the review's case): a preset took values that `control` refuses: a finding kind of Always accept
# that `control judge always` refuses, a weekly pause that is not a whole number, more than 999 test files at once, or
# a level of May decline twice; or it refused the values that control takes.
t_presetcheckvals() {
  local out
  setup '[]'
  out=$(engine_once '. "$HERE/lib/preset.sh"; presetcheck "{\"judgeAlways\": [\"review/follow-up\"], \"guard\": 90.5, \"suiteAtOnce\": 1000, \"judgeRare\": [\"P1\", \"P1\"]}"
    presetcheck "{\"judgeAlways\": [\"security\", \"follow_up-2\"], \"guard\": null, \"suiteAtOnce\": 999, \"judgeRare\": [\"P1\", \"P3\"]}"') || fail "presetcheck failed: $out"
  [ "$(jq -sc '[.[0].set, (.[0].skipped | map(.key) | sort), (.[1].set | keys), .[1].skipped]' <<<"$out")" = '[{},["guard","judgeAlways","judgeRare","suiteAtOnce"],["guard","judgeAlways","judgeRare","suiteAtOnce"],[]]' ] \
    || fail "presetcheck of review/follow-up, guard 90.5, suiteAtOnce 1000 and P1 twice did not skip all four, or of values control takes skipped one: $out"
}

# Bug it catches: a save of a new version wrote over the one before, so presets.json kept no earlier version; more
# than 20 versions of one preset were kept, or the 21st save dropped another than the oldest; a versions field that is
# not a list made the save fail; or the list gave the versions to every snapshot.
t_presetversions() {
  local out
  setup '[]'
  # The saves in one engine shell: 21 processes of `loop preset save` would add their start-up to every run.
  out=$(engine_once '. "$HERE/lib/preset.sh"; presetsave Mine --set "{\"cap\": 1}" > /dev/null || exit 1
    for i in $(seq 2 21); do presetsave Mine --id mine --set "{\"cap\": $i}" > /dev/null || exit 1; done') || fail "21 saves of Mine failed: $out"
  [ "$(jq -c '.presets[0] | [.version, .set.cap, (.versions | length), (.versions | map(.version) | first, last), .versions[-1].set.cap]' "$(mine)")" = '[21,21,19,2,20,20]' ] \
    || fail "after 21 saves, presets.json does not hold version 21 with versions 2 to 20, the oldest dropped: $(jq -c '.presets[0] | {version, set, versions: (.versions | map(.version))}' "$(mine)")"
  [ "$(loop preset list | jq -c '[.presets[] | select(.id == "mine") | has("versions")]')" = '[false]' ] || fail "the list gives the versions of mine"
  jq '.presets[0].versions = "not a list"' "$(mine)" > "$STUB/p" && mv "$STUB/p" "$(mine)"
  out=$(loop preset save Mine --id mine --set '{"cap": 3}') || fail "a save with versions not a list failed: $out"
  [ "$(jq -c '.presets[0] | [.version, (.versions | map(.version))]' "$(mine)")" = '[22,[21]]' ] \
    || fail "a save with versions not a list did not start the list again from version 21: $(jq -c '.presets[0]' "$(mine)")"
}

# Bug it catches: a seat whose CLI this machine lacks was written by apply, or the diff did not mark it kept; or the
# diff's counts of the rules already the same and of those not in the preset were wrong.
t_presetdiff() {
  local out was
  setup '[]'
  loop control cap 6 > /dev/null && loop control guard 98 > /dev/null || fail "control cap 6 and guard 98 were refused"
  was=$(loop control | jq -c .reviewer)
  loop preset save Seats --set '{"cap": 6, "guard": 90, "reviewer": {"cli": "opencode", "model": "m1", "effort": "low"}}' > /dev/null || fail "preset save with a seat failed"
  # The CLI's command is renamed in the engine's shell: a machine that lacks it, whatever this one has installed.
  out=$(engine_once '. "$HERE/lib/preset.sh"; CLIBIN[opencode]=no-opencode-here; presetdiff "$(ctl)" "$(presetget seats)"') || fail "preset diff failed: $out"
  [ "$(jq -c '[.changes[] | [.key, .now, .after, .kept]], .same, .notin' <<<"$out" | tr '\n' ' ')" = '[["guard",98,90,null],["reviewer",'"$was"',{"cli":"opencode","model":"m1","effort":"low"},"kept: the CLI is not installed"]] ["cap"] 38 ' ] \
    || fail "preset diff of Seats is not guard 98 to 90, the reviewer kept for its CLI, cap the same, 38 rules not in it: $out"
  out=$(engine_once '. "$HERE/lib/preset.sh"; CLIBIN[opencode]=no-opencode-here; locked presetapply seats') || fail "preset apply seats failed: $out"
  [ "$(jq -c '[.guard, .reviewer, (.preset.set | has("reviewer"))]' <<<"$out")" = "[90,$was,false]" ] \
    || fail "apply wrote a seat whose CLI is not installed, or recorded it as taken in the preset's set: $(jq -c '{guard, reviewer, preset}' <<<"$out")"
}

# Bug it catches: save did not make an id from the name, a second save of yours was no new version, a save could edit
# or delete a built-in, delete left the preset listed, or a broken presets.json was written over or listed as empty
# with no word; or a rule a newer Conveyor wrote in the file was dropped with no word; or a save --version <n> of a
# preset saved since at a newer version was stored as the next version from the stale draft.
t_presetsave() {
  local out
  setup '[]'
  loop control cap 6 > /dev/null || fail "control cap 6 was refused"
  out=$(loop preset save 'Night shift' --what 'At night.' --from overnight) || fail "preset save failed: $out"
  [ "$(jq -c '[.id, .version, .from, .set.cap, .set.rules.teststep, (.set | has("held") or has("account"))]' <<<"$out")" = '["night-shift",1,"overnight",6,"on",false]' ] \
    || fail "preset save of the project's rules is not night-shift version 1 with its rules: $out"
  out=$(loop preset save 'Night shift' --id night-shift --set '{"cap": 4}') && [ "$(jq -c '[.id, .version, .what, .from, .set]' <<<"$out")" = '["night-shift",2,"At night.","overnight",{"cap":4}]' ] \
    || fail "a save of night-shift was not version 2 that keeps its what and from: $out"
  # A second Board tab still on version 1 saves after the first tab's version 2: its save names the version it opened,
  # and is refused, not stored as version 3 from the stale draft. A save that names version 2 is version 3.
  out=$(loop preset save 'Night shift' --id night-shift --version 1 --set '{"cap": 9}' 2>&1); [ $? = 2 ] && [[ $out == *"at version 2 now"* ]] \
    && [ "$(jq -c '.presets[] | select(.id == "night-shift") | [.version, .set]' "$(mine)")" = '[2,{"cap":4}]' ] \
    || fail "a save of night-shift --version 1 while it is at version 2 was not refused, or changed the preset: $out"
  out=$(loop preset save 'Night shift' --version 1 2>&1); [ $? = 2 ] || fail "a save with --version and no --id was taken: $out"
  out=$(loop preset save 'Night shift' --id night-shift --version 2 --set '{"cap": 4}') && [ "$(jq -c .version <<<"$out")" = 3 ] \
    || fail "a save of night-shift --version 2 at version 2 was not version 3: $out"
  [ "$(loop preset save 'Night shift' | jq -r .id)" = night-shift-2 ] || fail "a new preset of a name taken did not get its own id"
  out=$(loop preset save Solo --id solo 2>&1); [ $? = 2 ] || fail "a save over the built-in Solo was taken: $out"
  out=$(loop preset delete solo 2>&1); [ $? = 2 ] || fail "a delete of the built-in Solo was taken: $out"
  loop preset delete night-shift-2 > /dev/null && [ "$(loop preset list | jq -c '[.presets[] | select(.builtin | not) | .id]')" = '["night-shift"]' ] \
    || fail "delete left night-shift-2 listed: $(loop preset list | jq -c '[.presets[].id]')"
  jq '.presets[0].set.rules.newrule = true' "$(mine)" > "$STUB/p" && mv "$STUB/p" "$(mine)"
  out=$(loop preset list) && [ "$(jq -c '[.skipped, (.presets[] | select(.id == "night-shift") | .set)]' <<<"$out")" \
    = '[[{"id":"night-shift","key":"newrule","why":"this version of Conveyor has no such rule"}],{"cap":4}]' ] || fail "a rule this version does not know was not listed as skipped: $out"
  echo 'not json' > "$(mine)"
  out=$(loop preset list) && [ "$(jq '[.presets[] | select(.builtin | not)] | length' <<<"$out")" = 0 ] && [[ $(jq -r .unread <<<"$out") == *"cannot be read"* ]] \
    || fail "a broken presets.json did not list the built-ins only with a line that says so: $out"
  out=$(loop preset save Other 2>&1); [ $? = 1 ] && [ "$(cat "$(mine)")" = 'not json' ] || fail "a save wrote over a broken presets.json: $out"
}

# Bug it catches: an export held a project's own setting, an import dropped a rule with no word or kept a value that
# control refuses, or an import changed the project's rules.
t_presetimport() {
  local out before
  setup '[]'
  loop control cap 6 > /dev/null || fail "control cap 6 was refused"
  before=$(loop control)
  loop preset export careful > "$STUB/careful.json" || fail "preset export careful failed"
  [ "$(jq -c 'keys' "$STUB/careful.json")" = '["conveyorPreset","from","id","name","set","version","what"]' ] || fail "the export is not of the issue's shape: $(cat "$STUB/careful.json")"
  [ "$(loop preset export | jq -c '[.id, (.set | has("held") or has("order") or has("account") or has("suiteMachine")), .set.cap]')" = '["these-rules",false,6]' ] \
    || fail "export of this project's rules holds a project's own setting: $(loop preset export)"
  jq '.set.cap = 0 | .set.rules.foo = true | .set.held = [3]' "$STUB/careful.json" > "$STUB/in.json"
  out=$(loop preset import "$STUB/in.json") || fail "preset import failed: $out"
  [ "$(jq -c '[.skipped[].key] | sort' <<<"$out")" = '["cap","foo","held"]' ] && [ "$(jq -c '.preset.set | [has("cap"), .start, .rules.visible]' <<<"$out")" = '[false,"held",true]' ] \
    || fail "import did not skip cap 0, foo and held and keep the rest: $out"
  [ "$(jq -r '.skipped[] | select(.key == "cap") | .why' <<<"$out")" = 'not a value this rule takes: 0' ] || fail "the skip of cap 0 does not say why: $out"
  loop preset import "$STUB/in.json" --save > /dev/null && [ "$(loop preset list | jq -c '[.presets[] | select(.builtin | not) | [.id, .from]]')" = '[["careful-2","careful"]]' ] \
    || fail "import --save did not save the preset as a new one of yours: $(loop preset list | jq -c '[.presets[].id]')"
  [ "$(loop control)" = "$before" ] || fail "an import changed the project's rules"
}

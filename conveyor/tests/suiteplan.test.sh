#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the suite plan (lib/suiteplan.sh): `testaction suite-plan [--target <min>]` runs one session of the
# Tests seat on the suite's facts (tools/suiteaudit.py), keeps the plan its TOGGLE lines and CARD blocks give in its
# record, and the snapshot gives the newest plan in tests.suitePlan.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/wait.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bugs caught: a plan whose cards lost their wave, dependencies or savings, or whose text ran into the next block; a
# TOGGLE of a setting that is no accelerator, or a second one of a setting, kept as a toggle; a card kept that depends
# on a card left out or of the same wave, so filing it in wave order would link a card not yet filed; a block with no
# END CARD, a bad field or no text kept; a line left out with no word of which line and why. Read as tarun() reads a
# session's text at its end (spparse()).
t_spparse() {
  local d=$T/$CASE out rec='{"accelerators": {"testTmpfs": {"on": false}, "test.cache": {"on": false}}}'
  mkdir -p "$d" || fail "no case folder"
  printf '%s\n' 'Plan below.' '- TOGGLE: `testTmpfs` | on | the suite writes to disk' 'TOGGLE: test.cache | on |' 'TOGGLE: nope | on | no such' \
    'TOGGLE: testTmpfs | off | a second' 'WAVE: 1' \
    'CARD: Share one fixture' 'WAVE: 1' 'DEPENDS: none' 'SAVES: 120 s' '' 'Make the fixture once.' '' '## Done when' '- x' '' 'END CARD' \
    '**CARD: Pool the runner**' 'WAVE: 2' 'DEPENDS: 1' 'SAVES: 60.5' 'Pool it.' 'END CARD' \
    'CARD: Bad wave' 'WAVE: 0' 'DEPENDS: none' 'SAVES: 1' 'x' 'END CARD' \
    'CARD: Needs the bad one' 'WAVE: 2' 'DEPENDS: 3' 'SAVES: 5' 'y' 'END CARD' \
    'CARD: Same wave' 'WAVE: 1' 'DEPENDS: 1' 'SAVES: 5' 'z' 'END CARD' \
    'CARD: No text' 'WAVE: 1' 'DEPENDS: none' 'SAVES: 5' 'END CARD' \
    'CARD: Open' 'WAVE: 3' 'DEPENDS: 2' 'SAVES: 5' 'w' > "$d/plan.txt"
  out=$(. "$SRC/lib/suiteplan.sh" && spparse "$d/plan.txt" "$rec")
  [ "$out" = '{"toggles":[{"setting":"testTmpfs","value":"on","reason":"the suite writes to disk"}],"cards":[{"n":1,"title":"Share one fixture","wave":1,"depends":[],"saves":120,"body":"Make the fixture once.\n\n## Done when\n- x"},{"n":2,"title":"Pool the runner","wave":2,"depends":[1],"saves":60.5,"body":"Pool it."}],"skipped":[{"line":3,"why":"TOGGLE does not read as TOGGLE: <setting> | <value> | <reason>"},{"line":4,"why":"TOGGLE names nope, no accelerator of the facts"},{"line":5,"why":"a second TOGGLE of testTmpfs"},{"line":6,"why":"WAVE is outside a CARD block"},{"line":25,"why":"CARD 3: WAVE is not a whole number from 1"},{"line":30,"why":"CARD 4 depends on 3: no card of an earlier wave"},{"line":36,"why":"CARD 5 depends on 1: no card of an earlier wave"},{"line":42,"why":"CARD 6 has no text"},{"line":47,"why":"CARD 7 has no END CARD line"}]}' ] \
    || fail "the plan of $d/plan.txt is not its two cards in waves and its one toggle, with each other line named in skipped: $out"
  # Odd data: an empty text is an empty plan; a record with no accelerators keeps no toggle.
  : > "$d/empty.txt"
  out=$(. "$SRC/lib/suiteplan.sh" && spparse "$d/empty.txt" "$rec") && [ "$out" = '{"toggles":[],"cards":[],"skipped":[]}' ] || fail "the plan of an empty text is not empty: $out"
  out=$(. "$SRC/lib/suiteplan.sh" && spparse "$d/plan.txt" '{}' | jq -c '[.toggles, (.skipped[0:2] | map(.why))]')
  [ "$out" = '[[],["TOGGLE names testTmpfs, no accelerator of the facts","TOGGLE does not read as TOGGLE: <setting> | <value> | <reason>"]]' ] \
    || fail "a record with no accelerators kept a toggle of $d/plan.txt: $out"
}

# Bugs caught: a suite plan started with no Tests seat, or on a target that is no number of minutes; a session not
# given the facts, the 5 slowest files and the smallest 1-case file; a plan lost in the session's text instead of kept
# in its record; a snapshot with no tests.suitePlan. It runs the real session in the background, as a judge's, and
# waits for its record to end (wait_until): what is checked is the record and prompt the queued runner writes.
t_spsession() {
  tasetup; local id out f
  jq -cn '{time: "2026-11-03T00:00:00Z", how: "full", sha: "", files: {"tests/x.test.sh": {result: "ok", sec: 50, cpu: 45.5}}}' > "$ST/suiteruns.jsonl"
  out=$(loop testaction suite-plan 2>&1); [ $? = 2 ] && grep -q 'no Tests seat is set' <<<"$out" || fail "testaction suite-plan with no Tests seat was not refused, saying why: $out"
  [ ! -d "$ST/testactions" ] || fail "testaction suite-plan with no Tests seat made a record: $(ls "$ST/testactions")"
  loop control tests claude m-tests high > /dev/null || fail "control tests was refused"
  out=$(loop testaction suite-plan --target 0 2>&1); [ $? = 2 ] && grep -q 'not "0"' <<<"$out" || fail "testaction suite-plan --target 0 was not refused: $out"
  out=$(loop testaction suite-plan --target 2>&1); [ $? = 2 ] && grep -q 'usage: conveyor.sh testaction suite-plan' <<<"$out" || fail "testaction suite-plan --target with no minutes was not refused: $out"
  [ ! -d "$ST/testactions" ] || fail "a refused suite plan made a record: $(ls "$ST/testactions")"
  printf '%s\n' 'TOGGLE: testTmpfs | on | the files write to disk' 'CARD: Share one fixture' 'WAVE: 1' 'DEPENDS: none' 'SAVES: 30' 'Make it once.' 'END CARD' \
    'CARD: Pool the runner' 'WAVE: 2' 'DEPENDS: 1' 'SAVES: 10' 'Pool it.' 'END CARD' > "$STUB/ta-last"
  : > "$STUB/ta-go"
  id=$(loop testaction suite-plan --target 7 2>&1) && [[ $id =~ ^[0-9a-f]{12}$ ]] || fail "testaction suite-plan --target 7 did not start: $id"
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ST/testactions/$id.json' '$ST/testactions/$id.err'" || fail "the suite plan $id did not end done"
  [ "$(tarec "$id" '[.action, .file, .target, .model, (.accelerators | has("testTmpfs")), .toggles, ([.cards[] | [.n, .wave, .depends]]), .skipped] | tojson')" \
    = '["suite-plan",null,7,"m-tests",true,[{"setting":"testTmpfs","value":"on","reason":"the files write to disk"}],[[1,1,[]],[2,2,[1]]],[]]' ] \
    || fail "the record of the suite plan does not hold its target, accelerators, toggle and cards in waves: $(cat "$ST/testactions/$id.json")"
  f=$ST/testactions/$id.facts
  out=$(cat "$STUB"/ta-prompt.*)
  grep -qF 'Target: 7 minutes.' <<<"$out" && grep -qF "$(jq -c '.slowest[0]' "$f")" <<<"$out" && grep -qF '"file":"tests/x.test.sh"' <<<"$out" \
    && grep -qF "The smallest file of one case: $(jq -r 'if .floor == null then "none" else .floor | tojson end' "$f")" <<<"$out" \
    && [[ $out == *"The facts of the suite:"$'\n'"$(jq -c . "$f")"* ]] && grep -qF 'TOGGLE: <setting> | <value> | <one-line reason>' <<<"$out" && grep -qF 'END CARD' <<<"$out" \
    || fail "the prompt does not give the target, the slowest files, the smallest 1-case file, the facts of $f and the plan's form: $out"
  # The newest plan that ended done: not an older done one, nor a newer one that failed with no plan.
  jq -cn '{id: "0000000000a1", action: "suite-plan", file: null, start: "2020-01-01T00:00:00Z", state: "done", target: 3, toggles: [], cards: []}' > "$ST/testactions/0000000000a1.json"
  jq -cn '{id: "0000000000a2", action: "suite-plan", file: null, start: "2099-01-01T00:00:00Z", state: "failed", target: 4}' > "$ST/testactions/0000000000a2.json"
  out=$(loop snapshot --fresh | jq -c --arg id "$id" '.tests.suitePlan | [.id == $id, .target, (.accelerators | has("testTmpfs")), (.toggles | length), [.cards[].title]]')
  [ "$out" = '[true,7,true,1,["Share one fixture","Pool the runner"]]' ] || fail "the snapshot's tests.suitePlan is not the plan $id: $out"
}

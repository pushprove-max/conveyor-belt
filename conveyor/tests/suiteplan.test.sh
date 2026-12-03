#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the suite plan (lib/suiteplan.sh): `testaction suite-plan [--target <min>]` runs one session of the
# Tests seat on the suite's facts (tools/suiteaudit.py), keeps the plan its TOGGLE lines and CARD blocks give in its
# record, and the snapshot gives the newest plan in tests.suitePlan; `suite-plan file <id>` files its cards in wave order.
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
# END CARD, a bad field or no text kept; a card kept whose text has no `## Done when` item, which `suite-plan file`
# cannot file as an issue, or a card that depends on it; a line left out with no word of which line and why. Read as tarun() reads a
# session's text at its end (spparse()).
t_spparse() {
  local d=$T/$CASE out rec='{"accelerators": {"testTmpfs": {"on": false}, "test.cache": {"on": false}}}'
  mkdir -p "$d" || fail "no case folder"
  printf '%s\n' 'Plan below.' '- TOGGLE: `testTmpfs` | auto | the suite writes to disk' 'TOGGLE: test.cache | on |' 'TOGGLE: nope | on | no such' \
    'TOGGLE: testTmpfs | off | a second' 'WAVE: 1' \
    'CARD: Share one fixture' 'WAVE: 1' 'DEPENDS: none' 'SAVES: 120 s' '' 'Make the fixture once.' '' '## Done when' '- x' '' 'END CARD' \
    '**CARD: Pool the runner**' 'WAVE: 2' 'DEPENDS: 1' 'SAVES: 60.5' 'Pool it.' '## Done when' '- pooled' 'END CARD' \
    'CARD: Bad wave' 'WAVE: 0' 'DEPENDS: none' 'SAVES: 1' 'x' 'END CARD' \
    'CARD: Needs the bad one' 'WAVE: 2' 'DEPENDS: 3' 'SAVES: 5' 'y' 'END CARD' \
    'CARD: Same wave' 'WAVE: 1' 'DEPENDS: 1' 'SAVES: 5' 'z' 'END CARD' \
    'CARD: No text' 'WAVE: 1' 'DEPENDS: none' 'SAVES: 5' 'END CARD' \
    'CARD: Open' 'WAVE: 3' 'DEPENDS: 2' 'SAVES: 5' 'w' \
    'CARD: No Done when' 'WAVE: 1' 'DEPENDS: none' 'SAVES: 5' 'v' '```' '## Done when' '- fenced' '```' 'END CARD' \
    'CARD: Needs no Done when' 'WAVE: 2' 'DEPENDS: 8' 'SAVES: 5' 'u' '## Done when' '- u' 'END CARD' > "$d/plan.txt"
  out=$(. "$SRC/lib/suiteplan.sh" && spparse "$d/plan.txt" "$rec")
  [ "$out" = '{"toggles":[{"setting":"testTmpfs","value":"auto","reason":"the suite writes to disk"}],"cards":[{"n":1,"title":"Share one fixture","wave":1,"depends":[],"saves":120,"body":"Make the fixture once.\n\n## Done when\n- x"},{"n":2,"title":"Pool the runner","wave":2,"depends":[1],"saves":60.5,"body":"Pool it.\n## Done when\n- pooled"}],"skipped":[{"line":3,"why":"TOGGLE does not read as TOGGLE: <setting> | <value> | <reason>"},{"line":4,"why":"TOGGLE names nope, no accelerator of the facts"},{"line":5,"why":"a second TOGGLE of testTmpfs"},{"line":6,"why":"WAVE is outside a CARD block"},{"line":27,"why":"CARD 3: WAVE is not a whole number from 1"},{"line":32,"why":"CARD 4 depends on 3: no card of an earlier wave"},{"line":38,"why":"CARD 5 depends on 1: no card of an earlier wave"},{"line":44,"why":"CARD 6 has no text"},{"line":49,"why":"CARD 7 has no END CARD line"},{"line":54,"why":"CARD 8 has no ## Done when section with an item"},{"line":64,"why":"CARD 9 depends on 8: no card of an earlier wave"}]}' ] \
    || fail "the plan of $d/plan.txt is not its two cards in waves and its one toggle, with each other line named in skipped (card 8's Done when is only in a fenced block, which gh_write() refuses to file): $out"
  # Odd data: an empty text is an empty plan; a record with no accelerators keeps no toggle.
  : > "$d/empty.txt"
  out=$(. "$SRC/lib/suiteplan.sh" && spparse "$d/empty.txt" "$rec") && [ "$out" = '{"toggles":[],"cards":[],"skipped":[]}' ] || fail "the plan of an empty text is not empty: $out"
  out=$(. "$SRC/lib/suiteplan.sh" && spparse "$d/plan.txt" '{}' | jq -c '[.toggles, (.skipped[0:2] | map(.why))]')
  [ "$out" = '[[],["TOGGLE names testTmpfs, no accelerator of the facts","TOGGLE does not read as TOGGLE: <setting> | <value> | <reason>"]]' ] \
    || fail "a record with no accelerators kept a toggle of $d/plan.txt: $out"
  # Bug caught: a TOGGLE kept with a value its setting does not take (testTmpfs on, which testtmpfs() refuses, so a
  # plan that follows it runs no tests); a refused one blocks the next TOGGLE of its setting, which is kept.
  rec='{"accelerators": {"testTmpfs": {}, "test.cache": {}, "test.shellAccel": {}, "test.poolCommand": {}, "suiteAtOnce": {}, "other": {}}}'
  printf '%s\n' 'TOGGLE: testTmpfs | on | the files write to disk' 'TOGGLE: testTmpfs | false | the disk is fast' 'TOGGLE: test.cache | on | x' \
    'TOGGLE: test.cache | manifest | x' 'TOGGLE: test.shellAccel | yes | x' 'TOGGLE: suiteAtOnce | 0 | x' 'TOGGLE: suiteAtOnce | 1000 | x' \
    'TOGGLE: suiteAtOnce | 6 | x' 'TOGGLE: other | on | x' 'TOGGLE: test.poolCommand | node pool.js | x' 'TOGGLE: testTmpfs | /tmp/t | x' > "$d/values.txt"
  out=$(. "$SRC/lib/suiteplan.sh" && spparse "$d/values.txt" "$rec" | jq -c '[(.toggles | map("\(.setting)=\(.value)")), (.skipped | map("\(.line) \(.why)"))]')
  [ "$out" = '[["testTmpfs=false","test.cache=manifest","suiteAtOnce=6","test.poolCommand=node pool.js"],["1 TOGGLE sets testTmpfs to \"on\": it must be auto, false or the path of a folder from /","3 TOGGLE sets test.cache to \"on\": it must be manifest or off","5 TOGGLE sets test.shellAccel to \"yes\": it must be true or false","6 TOGGLE sets suiteAtOnce to \"0\": it must be a whole number from 1 to 999","7 TOGGLE sets suiteAtOnce to \"1000\": it must be a whole number from 1 to 999","9 TOGGLE sets other to \"on\": the engine sets no such setting","11 a second TOGGLE of testTmpfs"]]' ] \
    || fail "the plan of $d/values.txt with record $rec kept a toggle whose value its setting does not take, or refused one it takes: $out"
  # Bug caught: a card with two Done-when headings, each with a bullet, was skipped as having no Done-when section,
  # which drops issueform()'s reason and tells the owner to add a section that is there.
  printf '%s\n' 'CARD: Two' 'WAVE: 1' 'DEPENDS: none' 'SAVES: 5' 't' '## Done when' '- a' '## Done when' '- b' 'END CARD' > "$d/two.txt"
  out=$(. "$SRC/lib/suiteplan.sh" && spparse "$d/two.txt" "$rec" | jq -c '[.cards, .skipped]')
  [ "$out" = '[[],[{"line":1,"why":"CARD 1: this issue has more than one \"Done when\" heading, at lines 2, 4 of its body (a heading in a fenced code block counts too when it is before the section or before one of its bullets). Keep one \"## Done when\" section with all its bullets, take out each other \"Done when\" heading and file it again."}]]' ] \
    || fail "a card of $d/two.txt with two Done-when headings was not skipped with issueform()'s reason, naming both lines: $out"
}

# Bugs caught: the built-in worker pool toggle of the facts (the record's poolAdvice.toggle, tools/suiteaudit.py) lost
# when the session's text leaves it out, so the plan has no toggle to switch it on; a second test.poolCommand toggle
# kept beside the session's own; a toggle of another shape (a field with a |, no reason), of a setting that is no
# accelerator of the record or of a value its setting does not take (sptakes()) kept. Read as tarun() reads a session's text at its end (spparse()).
t_spadvice() {
  local d=$T/$CASE out rec bad
  mkdir -p "$d" || fail "no case folder"
  rec='{"accelerators": {"test.poolCommand": {"on": false}}, "poolAdvice": {"runner": "python", "files": 20, "card": null,
    "toggle": {"setting": "test.poolCommand", "value": "python3 /x/conveyor_pytest_worker.py", "reason": "20 pytest files"}}}'
  printf '%s\n' 'No toggle here.' > "$d/none.txt"
  printf '%s\n' 'TOGGLE: test.poolCommand | python3 /x/conveyor_pytest_worker.py -q | its own' > "$d/own.txt"
  out=$(. "$SRC/lib/suiteplan.sh" && spparse "$d/none.txt" "$rec" | jq -c .toggles)
  [ "$out" = '[{"setting":"test.poolCommand","value":"python3 /x/conveyor_pytest_worker.py","reason":"20 pytest files"}]' ] \
    || fail "the plan of $d/none.txt with record $rec does not keep the facts' pool toggle: $out"
  out=$(. "$SRC/lib/suiteplan.sh" && spparse "$d/own.txt" "$rec" | jq -c '[.toggles[].value]')
  [ "$out" = '["python3 /x/conveyor_pytest_worker.py -q"]' ] || fail "the plan of $d/own.txt with record $rec is not the session's one pool toggle: $out"
  for bad in '.poolAdvice.toggle.value = "a | b"' 'del(.poolAdvice.toggle.reason)' '.poolAdvice.toggle = "x"' '.accelerators = {}' 'del(.poolAdvice)' \
    '.accelerators["test.cache"] = {} | .poolAdvice.toggle.setting = "test.cache"'; do
    out=$(. "$SRC/lib/suiteplan.sh" && spparse "$d/none.txt" "$(jq -c "$bad" <<<"$rec")" | jq -c .toggles)
    [ "$out" = '[]' ] || fail "the plan of $d/none.txt with the record changed by $bad kept a toggle: $out"
  done
  # Bug caught: a card of the facts (tools/suiteaudit.py poolcard()), given as a CARD block as the prompt asks, left
  # out of the plan for no `## Done when` item, so a Vitest, Jest, Go or Rust suite gets no card.
  python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); import suiteaudit as A
for k in A.POOLCARDS:
    c = A.poolcard(k, 20); print("CARD: " + c["title"] + "\nWAVE: 1\nDEPENDS: none\nSAVES: 10\n" + c["text"] + "\nEND CARD")' \
    "$SRC/tools" > "$d/cards.txt" || fail "the cards of tools/suiteaudit.py POOLCARDS could not be written"
  out=$(. "$SRC/lib/suiteplan.sh" && spparse "$d/cards.txt" "$rec" | jq -c '[(.cards | length), .skipped]')
  [ "$out" = '[4,[]]' ] || fail "the plan of $d/cards.txt (the 4 cards of POOLCARDS) does not keep each card: $out"
}

# Bugs caught: a suite plan started with no Tests seat, or on a target that is no number of minutes; a session not
# given the facts, the 5 slowest files and the smallest 1-case file; a plan lost in the session's text instead of kept
# in its record; a snapshot with no tests.suitePlan. It runs the real session in the background, as a judge's, and
# waits for its record to end (wait_until): what is checked is the record and prompt the queued runner writes.
t_spsession() {
  tasetup; local id out f i
  # A suite of 20 node:test files that a card runs with node --test (test.fileCommand), as main's whole suite, so that
  # the real facts give the built-in worker's toggle (tools/suiteaudit.py pooladvice()) and the finished plan must keep it.
  mkdir -p "$R/web" && echo '{}' > "$R/web/package.json" || fail "no web package"
  # Each case on a line of its own, where the engine's case scan counts it: f0, the one timed file, is the floor.
  for i in $(seq 0 19); do printf '%s\n' "import test from 'node:test'" "test('a', () => {})" > "$R/web/f$i.test.mjs"; done
  git -C "$R" rm -q tests/x.test.sh a.test.sh && git -C "$R" add web && git -C "$R" commit -qm 'node:test files' || fail "the node:test files could not be committed"
  tune '.test.fileCommand = "node --test"' || fail "the pack's test.fileCommand could not be set"
  jq -cn '{time: "2026-11-03T00:00:00Z", how: "full", sha: "", files: {"web/f0.test.mjs": {result: "ok", sec: 50, cpu: 45.5}}}' > "$ST/suiteruns.jsonl"
  out=$(loop testaction suite-plan 2>&1); [ $? = 2 ] && grep -q 'no Tests seat is set' <<<"$out" || fail "testaction suite-plan with no Tests seat was not refused, saying why: $out"
  [ ! -d "$ST/testactions" ] || fail "testaction suite-plan with no Tests seat made a record: $(ls "$ST/testactions")"
  loop control tests claude m-tests high > /dev/null || fail "control tests was refused"
  out=$(loop testaction suite-plan --target 0 2>&1); [ $? = 2 ] && grep -q 'not "0"' <<<"$out" || fail "testaction suite-plan --target 0 was not refused: $out"
  out=$(loop testaction suite-plan --target 2>&1); [ $? = 2 ] && grep -q 'usage: conveyor.sh testaction suite-plan' <<<"$out" || fail "testaction suite-plan --target with no minutes was not refused: $out"
  [ ! -d "$ST/testactions" ] || fail "a refused suite plan made a record: $(ls "$ST/testactions")"
  printf '%s\n' 'TOGGLE: testTmpfs | auto | the files write to disk' 'CARD: Share one fixture' 'WAVE: 1' 'DEPENDS: none' 'SAVES: 30' 'Make it once.' '## Done when' '- once' 'END CARD' \
    'CARD: Pool the runner' 'WAVE: 2' 'DEPENDS: 1' 'SAVES: 10' 'Pool it.' '## Done when' '- pooled' 'END CARD' > "$STUB/ta-last"
  : > "$STUB/ta-go"
  id=$(loop testaction suite-plan --target 7 2>&1) && [[ $id =~ ^[0-9a-f]{12}$ ]] || fail "testaction suite-plan --target 7 did not start: $id"
  wait_until "[ \"\$(tarec $id .state)\" = done ]" "cat '$ST/testactions/$id.json' '$ST/testactions/$id.err'" || fail "the suite plan $id did not end done"
  [ "$(tarec "$id" '[.action, .file, .target, .model, (.accelerators | has("testTmpfs")), .toggles[0], ([.cards[] | [.n, .wave, .depends]]), .skipped] | tojson')" \
    = '["suite-plan",null,7,"m-tests",true,{"setting":"testTmpfs","value":"auto","reason":"the files write to disk"},[[1,1,[]],[2,2,[1]]],[]]' ] \
    || fail "the record of the suite plan does not hold its target, accelerators, toggle and cards in waves: $(cat "$ST/testactions/$id.json")"
  f=$ST/testactions/$id.facts
  # Bug caught: the facts' built-in worker toggle (poolAdvice.toggle) not in the finished plan when the session's text
  # gives no test.poolCommand toggle: the facts' advice dropped or nulled on its way to the record spparse() reads.
  [ "$(jq -r '.poolAdvice.runner' "$f")" = node ] || fail "the facts $f of 20 node:test files give no node pool advice: $(jq -c .poolAdvice "$f")"
  [ "$(tarec "$id" '.toggles[1:] | tojson')" = "$(jq -c '[.poolAdvice.toggle]' "$f")" ] \
    || fail "the plan of the suite plan does not keep the poolAdvice toggle of $f: $(cat "$ST/testactions/$id.json")"
  out=$(cat "$STUB"/ta-prompt.*)
  # Bug caught: the slowest-files section left out (the facts below still name the file), or the smallest one-case file
  # given as a fixed "none": the facts here have a slowest file and a floor, and each section is read whole in its place.
  [ "$(jq -c '[(.slowest | length > 0), .floor != null]' "$f")" = '[true,true]' ] || fail "the fixture is wrong: the facts $f have no slowest file or no floor: $(jq -c '{slowest, floor}' "$f")"
  grep -qF 'Target: 7 minutes.' <<<"$out" && grep -qF '"file":"web/f0.test.mjs"' <<<"$out" \
    && [[ $out == *$'\n'"The 5 slowest files:"$'\n'"$(jq -r '.slowest[:5] | map(tojson) | join("\n")' "$f")"$'\n\n'"The smallest file of one case: $(jq -c .floor "$f")"$'\n'* ]] \
    && grep -qF "The worker pool to recommend: $(jq -r 'if .poolAdvice == null then "none" else .poolAdvice | tojson end' "$f")" <<<"$out" \
    && [[ $out == *"The facts of the suite:"$'\n'"$(jq -c . "$f")"* ]] && grep -qF 'TOGGLE: <setting> | <value> | <one-line reason>' <<<"$out" && grep -qF 'END CARD' <<<"$out" \
    || fail "the prompt does not give the target, the slowest files, the smallest 1-case file, the worker pool to recommend, the facts of $f and the plan's form: $out"
  # The newest plan that ended done: not an older done one, nor a newer one that failed with no plan.
  jq -cn '{id: "0000000000a1", action: "suite-plan", file: null, start: "2020-01-01T00:00:00Z", state: "done", target: 3, toggles: [], cards: []}' > "$ST/testactions/0000000000a1.json"
  jq -cn '{id: "0000000000a2", action: "suite-plan", file: null, start: "2099-01-01T00:00:00Z", state: "failed", target: 4}' > "$ST/testactions/0000000000a2.json"
  out=$(loop snapshot --fresh | jq -c --arg id "$id" '.tests.suitePlan | [.id == $id, .target, (.accelerators | has("testTmpfs")), (.toggles | length), [.cards[].title]]')
  [ "$out" = '[true,7,true,2,["Share one fixture","Pool the runner"]]' ] || fail "the snapshot's tests.suitePlan is not the plan $id: $out"
}

# A suite plan that ended done, as tarun() keeps it: card 1 (wave 2) needs card 2, card 3 (wave 3) needs cards 1 and 2,
# cards 2 and 4 (wave 1) need none; [<filed json>] its record of the cards filed before.
spplan() {
  mkdir -p "$ST/testactions" && jq -cn --argjson f "${1:-null}" '{id: "0000000000c1", action: "suite-plan", file: null, state: "done", start: "2026-11-03T00:00:00Z", target: 5,
    cards: [{n: 1, title: "Pool the runner", wave: 2, depends: [2], saves: 10, body: "Pool it.\n\n## Done when\n- pooled"},
      {n: 2, title: "Share one fixture", wave: 1, depends: [], saves: 30, body: "Make it once.\n\n## Done when\n- once"},
      {n: 3, title: "Cache the build", wave: 3, depends: [1, 2], saves: 5, body: "Cache it.\n\n## Done when\n- cached"},
      {n: 4, title: "Drop a sleep", wave: 1, depends: [], saves: 2, body: "Drop it.\n\n## Done when\n- dropped"}]}
    + if $f == null then {} else {filed: $f} end' > "$ST/testactions/0000000000c1.json" || fail "the plan could not be written"
}

# Bugs caught: `suite-plan file` filed the chosen cards in the order they were written or chosen, not in wave order, so
# a card's `Depends on:` named an issue not filed yet, or no real issue; it filed a card whose dependency was neither
# chosen nor filed, or a card the plan lacks; a run that filed cards before it reached one gh_write() refuses for no
# Done-when item; an issue that names a card with no GitHub issue, which it never waits on; a run that stopped at a
# card that could not be filed lost the ones filed before it, so a run again filed them twice; an issue filed while new
# issues start held was queued.
t_spfile() {
  tasetup; local id=0000000000c1 out
  spplan
  out=$(loop suite-plan file $id --cards 1,9 2>&1); [ $? = 2 ] && grep -qF 'the plan has no card 9; nothing filed' <<<"$out" || fail "suite-plan file $id --cards 1,9 was not refused: $out"
  out=$(loop suite-plan file $id --cards 3 2>&1); [ $? = 2 ] \
    && grep -qF 'card 3 depends on card 1, which is neither chosen nor filed; card 3 depends on card 2, which is neither chosen nor filed; nothing filed' <<<"$out" \
    || fail "suite-plan file $id --cards 3, whose cards 1 and 2 are neither chosen nor filed, was not refused: $out"
  out=$(loop suite-plan file $id --cards 2>&1); [ $? = 2 ] && grep -qF 'usage: conveyor.sh suite-plan file <id>' <<<"$out" || fail "suite-plan file $id --cards with no numbers was not refused: $out"
  out=$(loop suite-plan file 0000000000ff 2>&1); [ $? = 2 ] && grep -qF 'no suite plan 0000000000ff' <<<"$out" || fail "suite-plan file of no plan was not refused: $out"
  # A record kept before the plan's reader left out a card with no Done-when item: refused before card 2 is filed.
  jq -c '.cards[3].body = "Drop it."' "$ST/testactions/$id.json" > "$T/$CASE.plan" && mv -f "$T/$CASE.plan" "$ST/testactions/$id.json" || fail "the plan could not be written"
  out=$(loop suite-plan file $id --cards 2,4 2>&1); [ $? = 2 ] && grep -qF 'the text of card 4 of the suite plan 0000000000c1 has no ## Done when section with an item, which an issue needs; nothing filed' <<<"$out" \
    || fail "suite-plan file $id --cards 2,4, whose card 4 has no Done when section, was not refused: $out"
  # Bug caught: a kept card with two Done-when headings was refused as having no Done-when section.
  jq -c '.cards[3].body = "Drop it.\n\n## Done when\n- a\n\n## Done when\n- b"' "$ST/testactions/$id.json" > "$T/$CASE.plan" && mv -f "$T/$CASE.plan" "$ST/testactions/$id.json" || fail "the plan could not be written"
  out=$(loop suite-plan file $id --cards 2,4 2>&1); [ $? = 2 ] && grep -qF 'the text of card 4 of the suite plan 0000000000c1: this issue has more than one "Done when" heading, at lines 3, 6 of its body' <<<"$out" \
    && ! grep -qF 'has no ## Done when section' <<<"$out" \
    || fail "suite-plan file $id --cards 2,4, whose card 4 has two Done when headings, was not refused with issueform()'s reason: $out"
  # Bug caught: the reasons went on lines of their own before a last line "nothing filed", and the Board, which shows
  # only a refusal's last line (dashboard_server_handler.py), lost them. Two headings with no blank line, a second
  # card refused with two headings and a third with no item: every reason is on the last line, with "nothing filed".
  jq -c '.cards[1].body = "Drop it.\n## Done when\n- a\n## Done when\n- b" | .cards[3].body = "Twice.\n## Done when\n- a\n## Done when\n- b" | .cards[2].body = "None."' \
    "$ST/testactions/$id.json" > "$T/$CASE.plan" && mv -f "$T/$CASE.plan" "$ST/testactions/$id.json" || fail "the plan could not be written"
  out=$(loop suite-plan file $id 2>&1); [ $? = 2 ] && [ "$(grep -c . <<<"$out")" = 1 ] \
    && grep -qF 'the text of card 3 of the suite plan 0000000000c1 has no ## Done when section with an item, which an issue needs; the text of card 2 of the suite plan 0000000000c1: this issue has more than one "Done when" heading, at lines 2, 4 of its body' <<<"$out" \
    && grep -qF 'the text of card 4 of the suite plan 0000000000c1: this issue has more than one "Done when" heading, at lines 2, 4 of its body' <<<"$out" \
    && grep -qE '[^.]; nothing filed$' <<<"$out" \
    || fail "suite-plan file $id, whose cards 2 and 4 have two Done when headings and card 3 none, did not give every reason on one last line with nothing filed: $out"
  # An issue cannot wait on a card filed with no GitHub issue.
  spplan '{"2": "c20261103T000000-alpha-1"}'
  out=$(loop suite-plan file $id --cards 1 2>&1); [ $? = 2 ] && grep -qF 'card 1 depends on card 2, filed as c20261103T000000-alpha-1 with no GitHub issue: an issue waits only on issues' <<<"$out" \
    || fail "suite-plan file $id --cards 1, whose card 2 was filed with no GitHub issue, was not refused: $out"
  [ ! -s "$STUB/filed" ] || fail "a refused suite-plan file filed an issue: $(cat "$STUB/filed")"
  spplan
  # The second issue cannot be filed: the first stays filed and kept, and the run stops there.
  # stub: gh's create fails for its second issue, which the shared stub never does
  echo '[ "$n" != 100102 ] || { echo "gh: down" >&2; exit 1; }' > "$STUB/create-cmd"
  out=$(loop suite-plan file $id --cards 3,1,2 2>&1); [ $? = 1 ] && grep -qF 'card 1 of the suite plan 0000000000c1 could not be filed: gh: down' <<<"$out" \
    || fail "suite-plan file $id went on, or did not say why, when card 1 could not be filed: $out"
  [ "$(tarec $id '.filed | tojson')" = '{"2":"#100101"}' ] || fail "the record does not keep card 2, filed before the run stopped: $(cat "$ST/testactions/$id.json")"
  rm -f "$STUB/create-cmd"
  out=$(loop suite-plan file $id --cards 3,1,2) || fail "suite-plan file $id --cards 3,1,2 failed: $out"
  [ "$out" = $'Card 2: filed before as #100101\nCard 1, wave 2: https://github.com/o/r/issues/100102\nCard 3, wave 3: https://github.com/o/r/issues/100103' ] \
    || fail "suite-plan file $id --cards 3,1,2 did not file 1 then 3 after 2, filed before: $out"
  [ "$(jq -sc 'map([.number, .title, .body, (.labels | map(.name))])' "$STUB/filed")" \
    = '[[100101,"Share one fixture","Make it once.\n\n## Done when\n- once",["bug","P2"]],[100102,"Pool the runner","Pool it.\n\nDepends on: #100101\n\n## Done when\n- pooled",["bug","P2"]],[100103,"Cache the build","Cache it.\n\nDepends on: #100102\nDepends on: #100101\n\n## Done when\n- cached",["bug","P2"]]]' ] \
    || fail "the issues of suite-plan file $id --cards 3,1,2 are not in wave order, each with a Depends on: #<n> line before its Done when for each card it needs: $(cat "$STUB/filed")"
  [ "$(tarec $id '.filed | tojson')" = '{"2":"#100101","1":"#100102","3":"#100103"}' ] || fail "the record does not keep the cards filed: $(cat "$ST/testactions/$id.json")"
  [ "$(loop control | jq -c .held)" = '[]' ] || fail "an issue filed with new issues in the queue was held: $(loop control)"
  # Every card, while new issues start held: the ones filed before are not filed again, and card 4 is held.
  loop control start held > /dev/null 2>&1 || fail "start held was refused"
  out=$(loop suite-plan file $id 2> "$STUB/sp.err") || fail "suite-plan file $id failed: $out $(cat "$STUB/sp.err")"
  [ "$(jq -sc 'map([.number, .title, .body, (.labels | map(.name))]) | .[3:]' "$STUB/filed")" = '[[100104,"Drop a sleep","Drop it.\n\n## Done when\n- dropped",["bug","P2"]]]' ] \
    || fail "suite-plan file $id filed again a card filed before, or not card 4 alone, with its built label taken off: $(cat "$STUB/filed")"
  [ "$(loop control | jq -c .held)" = '[100104]' ] && grep -qF '#100104 is held, as new issues start held' "$STUB/sp.err" \
    || fail "card 4, filed while new issues start held, is not held, saying so: $(loop control | jq -c .held) $(cat "$STUB/sp.err")"
}

# Bugs caught: with rules.testissues off, `suite-plan file` filed GitHub issues all the same, or cards with no GitHub
# issue out of wave order, or whose `Depends on:` lines named no card id; a card refused whose dependency was filed as
# an issue, which the picker waits on; a card filed for a Foreman session was not held.
t_spfilecards() {
  tasetup; local id=0000000000c1 out
  loop control rules testissues=off > /dev/null || fail "control rules testissues=off was refused"
  # A card with no GitHub issue waits on an issue (testpick()): card 2, filed as an issue before the rule was turned off.
  spplan '{"2": "#100200"}'
  out=$(loop suite-plan file $id --cards 1 2>&1) && [ "$(jq -c '.cards[0] | [.title, .body]' "$ST/testactions/cards.json")" = '["Pool the runner","Pool it.\n\nDepends on: #100200\n\n## Done when\n- pooled"]' ] \
    || fail "suite-plan file $id --cards 1, whose card 2 was filed as issue #100200, did not file a card that depends on #100200 with the rule off: $out $(cat "$ST/testactions/cards.json" 2>&1)"
  # Card 3 has no Done when section: its lines go at its end.
  spplan && jq -c '.cards[2].body = "Cache it."' "$ST/testactions/$id.json" > "$T/$CASE.plan" && mv -f "$T/$CASE.plan" "$ST/testactions/$id.json" || fail "the plan could not be written"
  out=$(loop suite-plan file $id --cards 1,2,3) || fail "suite-plan file $id --cards 1,2,3 failed: $out"
  [ ! -s "$STUB/filed" ] || fail "suite-plan file $id filed an issue with rules.testissues off: $(cat "$STUB/filed")"
  out=$(jq -c '.cards[1:] | (map({key: .title, value: .id}) | from_entries) as $id
    | map([.title, .label, .held, .body == {"Share one fixture": "Make it once.\n\n## Done when\n- once", "Pool the runner": "Pool it.\n\nDepends on: \($id["Share one fixture"])\n\n## Done when\n- pooled",
        "Cache the build": "Cache it.\n\nDepends on: \($id["Pool the runner"])\nDepends on: \($id["Share one fixture"])"}[.title]])' "$ST/testactions/cards.json")
  [ "$out" = '[["Share one fixture","Suite plan",null,true],["Pool the runner","Suite plan",null,true],["Cache the build","Suite plan",null,true]]' ] \
    || fail "the cards of suite-plan file $id are not in wave order, each with a Depends on: <card id> line for each card it needs: $(cat "$ST/testactions/cards.json")"
  [ "$(tarec $id '[.filed["2"], .filed["1"], .filed["3"]] | tojson')" = "$(jq -c '.cards[1:] | map(.id)' "$ST/testactions/cards.json")" ] \
    || fail "the record does not keep the card ids filed: $(cat "$ST/testactions/$id.json")"
  out=$(CONVEYOR_FOREMAN=1 loop suite-plan file $id --cards 4 2>&1) && [ "$(jq -c '.cards[4] | [.title, .held]' "$ST/testactions/cards.json")" = '["Drop a sleep",true]' ] \
    || fail "card 4, filed for a Foreman session, is not held: $out $(cat "$ST/testactions/cards.json")"
}

# Bug caught: two `suite-plan file` runs of one plan at once each read the record before either kept a card in filed,
# so both filed every card. What must stay true: a plan card is filed once. The other writer, a second run, is started
# inside gh's create of the first run's first issue, after that run read the record and before it kept the card.
t_spfilelock() {
  tasetup; local id=0000000000c1 out
  spplan
  # shellcheck disable=SC2016 # expanded when gh sources it
  printf '%s\n' 'rm -f "$STUB/create-cmd"' \
    "timeout $(loadlimit 20) env CONVEYOR_MAIN='$R' CONVEYOR_CARDS='$T/$CASE/cards' bash '$SRC/conveyor.sh' suite-plan file $id --cards 2,4 > '$STUB/second-out' 2>&1; echo \$? > '$STUB/second-rc'" > "$STUB/create-cmd"
  out=$(loop suite-plan file $id --cards 2,4 2>&1) || fail "suite-plan file $id --cards 2,4 failed: $out"
  [ "$(cat "$STUB/second-rc" 2>&1)" = 1 ] && grep -qF 'the suite plan 0000000000c1 is being filed already' "$STUB/second-out" \
    || fail "a second suite-plan file $id --cards 2,4, started while the first filed card 2, was not refused (exit $(cat "$STUB/second-rc" 2>&1)): $(cat "$STUB/second-out" 2>&1)"
  [ "$(jq -sc 'map(.title)' "$STUB/filed")" = '["Share one fixture","Drop a sleep"]' ] && [ "$(tarec $id '.filed | tojson')" = '{"2":"#100101","4":"#100102"}' ] \
    || fail "two suite-plan file runs of $id at once filed a card twice, or lost one: $(cat "$STUB/filed") $(cat "$ST/testactions/$id.json")"
}

# Bugs caught: `suite-plan file --edit` filed the record's title and text and not the ones the owner edited, or wrote
# the edit into the record; an edit of a card not chosen, or a text with no `## Done when` item, was taken.
t_spfileedit() {
  tasetup; local id=0000000000c1 out
  spplan
  out=$(loop suite-plan file $id --cards 2 --edit 2 'One line' 2>&1); [ $? = 2 ] && grep -qF 'usage: conveyor.sh suite-plan file <id>' <<<"$out" \
    || fail "suite-plan file $id --cards 2 --edit 2 with no text was not refused: $out"
  out=$(loop suite-plan file $id --cards 4 --edit 2 'Share it' $'Once.\n\n## Done when\n- once' 2>&1); [ $? = 2 ] \
    && grep -qF 'card 2 is edited but is not one to file: not in the plan, not chosen or filed before; nothing filed' <<<"$out" \
    || fail "suite-plan file $id --cards 4 --edit 2, card 2 not chosen, was not refused: $out"
  out=$(loop suite-plan file $id --cards 2 --edit 2 'Share it' 'Once.' 2>&1); [ $? = 2 ] \
    && grep -qF 'the text of card 2 of the suite plan 0000000000c1 has no ## Done when section with an item, which an issue needs; nothing filed' <<<"$out" \
    || fail "suite-plan file $id --cards 2 --edit 2 with a text with no Done when item was not refused: $out"
  # Bug caught: the Board's edit of a text with two Done-when headings and no blank lines was refused with the line
  # numbers on lines of their own and a last line "nothing filed", and the Board, which shows only a refusal's last
  # line (dashboard_server_handler.py), lost them. Two edited cards: both reasons are on the one line it shows.
  out=$(loop suite-plan file $id --cards 2,4 --edit 2 'Share it' $'Once.\n## Done when\n- a\n## Done when\n- b' --edit 4 'Drop it' $'Drop.\n- x\n## Done when\n- a\n## Done when\n- b' 2>&1); [ $? = 2 ] \
    && [ "$(grep -c . <<<"$out")" = 1 ] \
    && grep -qF 'the text of card 2 of the suite plan 0000000000c1: this issue has more than one "Done when" heading, at lines 2, 4 of its body' <<<"$out" \
    && grep -qF 'the text of card 4 of the suite plan 0000000000c1: this issue has more than one "Done when" heading, at lines 3, 5 of its body' <<<"$out" \
    && grep -qE '[^.]; nothing filed$' <<<"$out" \
    || fail "suite-plan file $id --cards 2,4 with edits of cards 2 and 4 that have two Done when headings did not give both reasons on one last line with nothing filed: $out"
  [ ! -s "$STUB/filed" ] || fail "a refused suite-plan file --edit filed an issue: $(cat "$STUB/filed")"
  out=$(loop suite-plan file $id --cards 2,1 --edit 2 'Share it once' $'Make it once, edited.\n\n## Done when\n- once') || fail "suite-plan file $id --cards 2,1 --edit 2 failed: $out"
  [ "$(jq -sc 'map([.title, .body])' "$STUB/filed")" = '[["Share it once","Make it once, edited.\n\n## Done when\n- once"],["Pool the runner","Pool it.\n\nDepends on: #100101\n\n## Done when\n- pooled"]]' ] \
    || fail "suite-plan file $id --edit 2 did not file card 2 with its edited title and text, and card 1 as the record has it: $(cat "$STUB/filed")"
  [ "$(tarec $id '.cards[1].title')" = 'Share one fixture' ] || fail "suite-plan file --edit changed the record's card: $(tarec $id '.cards[1] | tojson')"
}

# Bugs caught: `suite-plan apply` set a value the browser sent, or one its setting does not take; it set some settings
# and then refused another, so a refused apply changed the pack; a setting went to the wrong file (testTmpfs is the
# host file's, suiteAtOnce the control record's, the others the pack's test settings).
t_spapply() {
  tasetup; local id=0000000000c1 out pack
  spplan && jq -c '.toggles = [{setting: "test.cache", value: "manifest", reason: "r"}, {setting: "test.shellAccel", value: "true", reason: "r"},
    {setting: "test.poolCommand", value: "bash tools/pool.sh", reason: "r"}, {setting: "testTmpfs", value: "false", reason: "r"}, {setting: "suiteAtOnce", value: "6", reason: "r"}]' \
    "$ST/testactions/$id.json" > "$T/$CASE.plan" && mv -f "$T/$CASE.plan" "$ST/testactions/$id.json" || fail "the plan could not be written"
  pack=$(cat "$R/.conveyor/project.json")
  out=$(loop suite-plan apply $id test.cache test.cache 2>&1); [ $? = 2 ] && grep -qF 'usage: conveyor.sh suite-plan apply' <<<"$out" || fail "suite-plan apply with a setting named twice was not refused: $out"
  out=$(loop suite-plan apply $id test.command 2>&1); [ $? = 2 ] && grep -qF 'usage: conveyor.sh suite-plan apply' <<<"$out" || fail "suite-plan apply of test.command, no setting a plan sets, was not refused: $out"
  jq -c '.toggles[0].value = "fast" | .toggles[3].value = "/nonexistent-folder"' "$ST/testactions/$id.json" > "$ST/testactions/0000000000c2.json" || fail "the plan could not be written"
  out=$(loop suite-plan apply 0000000000c2 test.shellAccel test.cache 2>&1); [ $? = 2 ] && grep -qF 'sets test.cache to "fast": it must be manifest or off; nothing set' <<<"$out" \
    || fail "suite-plan apply of test.shellAccel true, then test.cache fast, was not refused: $out"
  out=$(loop suite-plan apply 0000000000c2 testTmpfs 2>&1); [ $? = 2 ] \
    && grep -qF "sets testTmpfs to \"/nonexistent-folder\": the host file's testTmpfs ($XDG_CONFIG_HOME/conveyor/host.json) is '/nonexistent-folder', a folder this user cannot write; nothing set" <<<"$out" \
    || fail "suite-plan apply of testTmpfs /nonexistent-folder was not refused with testtmpfs()'s reason, naming the real host file: $out"
  [ "$(cat "$R/.conveyor/project.json")" = "$pack" ] || fail "a refused suite-plan apply changed the pack: $(cat "$R/.conveyor/project.json")"
  jq -c 'del(.toggles[4])' "$ST/testactions/$id.json" > "$ST/testactions/0000000000c3.json" || fail "the plan could not be written"
  out=$(loop suite-plan apply 0000000000c3 suiteAtOnce 2>&1); [ $? = 2 ] && grep -qF 'the suite plan 0000000000c3 has no TOGGLE of suiteAtOnce; nothing set' <<<"$out" \
    || fail "suite-plan apply of a setting the plan has no TOGGLE of was not refused: $out"
  out=$(loop suite-plan apply $id suiteAtOnce testTmpfs test.poolCommand test.shellAccel test.cache) || fail "suite-plan apply $id failed: $out"
  [ "$(jq -c '.test | [.cache, .shellAccel, .poolCommand]' "$R/.conveyor/project.json")" = '["manifest",true,"bash tools/pool.sh"]' ] \
    || fail "suite-plan apply did not set the pack's test settings to the plan's values: $(jq -c .test "$R/.conveyor/project.json")"
  [ "$(jq -c .testTmpfs "$XDG_CONFIG_HOME/conveyor/host.json")" = false ] || fail "suite-plan apply did not set the host file's testTmpfs to false: $(cat "$XDG_CONFIG_HOME/conveyor/host.json")"
  [ "$(loop control | jq -c .suiteAtOnce)" = 6 ] || fail "suite-plan apply did not set the control record's suiteAtOnce to 6: $(loop control | jq -c .suiteAtOnce)"
  grep -qxF 'Set suiteAtOnce to 6 in the control record' <<<"$out" || fail "suite-plan apply did not say what it set: $out"
}

# The snapshot's tests.suitePlan as the snapshot reads it (spsnap()): [filed, before, landed], else [<jq>]'s fields.
spsnapped() {
  fx_in '. "$HERE/lib/testaction.sh" && . "$HERE/lib/suiteplan.sh" && spsnap | jq -c "'"${1:-[.filed, .before, .landed]}"'"'
  cat "$T/$CASE/run.out"
}
# Bugs caught: the Suite speed box could not show a plan's times before and after its cards: tests.suitePlan had no
# cards filed; its before times were the plan's estimates from mixed runs (card test steps too), not a full-suite run
# timed start to end at or before its start (a rerun of some files has no wall, a run after the start is not before);
# it said the cards landed while one filed card had no landed line, or by the landed line of a card it did not file (an
# issue number taken for another card's); a card filed with no GitHub issue and retried never counted as landed, as the
# card that landed has another id (only its picked line names the entry); a card whose lines went to the archive (only
# in the landed list) never counted as landed.
t_spsnap() {
  setup '[]'; local out
  spplan '{"2": "#100", "4": "c-sp-4"}'
  { jq -cn '{time: "2026-11-01T00:00:00Z", how: "full", sha: "a", wall: 300, files: {"a.test.sh": {result: "ok", sec: 250, cpu: 400}, "b.test.sh": {result: "ok", sec: 50, cpu: null}}}'
    jq -cn '{time: "2026-11-02T00:00:00Z", how: "full", sha: "b", wall: null, files: {"a.test.sh": {result: "ok", sec: 9, cpu: 9}}}'
    jq -cn '{time: "2026-11-04T00:00:00Z", how: "release", sha: "c", wall: 100, files: {"a.test.sh": {result: "ok", sec: 90, cpu: 90}}}'; } > "$ST/suiteruns.jsonl"
  { jq -cn '{card: "c-sp-2", issue: 100, step: "landed", time: "2026-11-05T00:00:00Z"}'
    jq -cn '{card: "c-other", issue: 4, step: "landed", time: "2026-11-09T00:00:00Z"}'; } >> "$ST/cards.jsonl"
  cp "$ST/cards.jsonl" "$T/$CASE.cards" || fail "the records could not be kept"
  out=$(spsnapped)
  [ "$out" = '[{"2":"#100","4":"c-sp-4"},{"time":"2026-11-01T00:00:00Z","wall":300,"cpu":400},null]' ] \
    || fail "with filed card 4 (c-sp-4) not landed, the plan's filed cards, the timed full-suite run before its start or landed time are wrong: $out"
  { jq -cn '{card: "c-sp-4b", issue: 0, step: "picked", entry: "c-sp-4", time: "2026-11-06T00:00:00Z"}'
    jq -cn '{card: "c-sp-4b", issue: 0, step: "landed", time: "2026-11-08T00:00:00Z"}'; } >> "$ST/cards.jsonl"
  out=$(spsnapped)
  [ "${out##*,}" = '"2026-11-08T00:00:00Z"]' ] || fail "card 4 retried as c-sp-4b (its picked line's entry c-sp-4) and landed, the plan's landed time is not its: $out"
  cp "$T/$CASE.cards" "$ST/cards.jsonl" || fail "the records could not be put back"
  printf 'c-sp-4\tnull\t%s\t2026-11-07T00:00:00Z\n' "$(printf 'ab%.0s' {1..20})" >> "$ST/landed.tsv"
  out=$(spsnapped)
  [ "${out##*,}" = '"2026-11-07T00:00:00Z"]' ] || fail "with card 4 in the landed list, the plan's landed time is not the later of its two filed cards': $out"
  # Bug (F1 of #2067's review): card 4 retried as c-sp-4b, which landed and went to the archive: its picked line, the
  # only one that names the entry c-sp-4, is in the ended list alone, and the landed list names c-sp-4b. It never landed.
  # Bug (E1 of its fix's review): the picked and landed lines went to jq as one argument; an ended list of 12000 other
  # cards' picked lines (over 1 MiB, past one argument's limit) stopped jq, and the snapshot had no plan at all.
  mkdir -p "$ST/archive" && { jq -cn 'range(12000) | {card: "c-old-\(.)", issue: 0, step: "picked", entry: "c-old-\(.)", time: "2026-10-01T00:00:00Z", sha: "0123456789abcdef0123456789abcdef01234567"}'
    jq -cn '{card: "c-sp-4b", issue: 0, step: "picked", entry: "c-sp-4", time: "2026-11-06T00:00:00Z"}'
    jq -cn '{card: "c-sp-4b", issue: 0, step: "landed", time: "2026-11-08T00:00:00Z"}'; } > "$ST/archive/ended.jsonl" \
    && printf 'c-sp-4b\t0\t%s\t2026-11-08T00:00:00Z\n' "$(printf 'ab%.0s' {1..20})" > "$ST/landed.tsv" || fail "the archived retry"
  out=$(spsnapped)
  [ "${out##*,}" = '"2026-11-08T00:00:00Z"]' ] || fail "card 4 retried as c-sp-4b, landed and archived (its picked line in the ended list only), the plan's landed time is not its: $out"
  # Bug (F3 of #2067's review): the before run was read from before the test history's start (a run of another machine).
  loop test-settings history-start 2026-11-02T00:00:00Z > /dev/null || fail "the test history's start could not be set"
  out=$(spsnapped)
  [ "$out" = '[{"2":"#100","4":"c-sp-4"},null,"2026-11-08T00:00:00Z"]' ] || fail "with the test history from 2026-11-02, the full-suite run of 2026-11-01 is still the plan's before: $out"
  rm -f "$ST/suiteruns.jsonl"; spplan
  out=$(spsnapped)
  [ "$out" = '[{},null,null]' ] || fail "a plan with no card filed and no full-suite run does not have none of each: $out"
}

# The snapshot's tests.suiteNow as spnow() gives it, with 8 cores and a taskset on the PATH (slot_reserved() keeps
# cores only with one): [run, cores, each accelerator's [value, on]], else the engine's output; [<host file>]: the one
# spnow() reads, set after the engine's load (which stops on a host file that does not read).
spnowed() {
  rm -f "$T/$CASE/now"
  fx_in '. "$HERE/lib/testaction.sh" && . "$HERE/lib/suiteplan.sh" && p_ncpu() { echo 8; } && PATH=$T/$CASE/bin:$PATH '"${1:+&& HOST=$1}"' && spnow | jq -c "[.run, .cores, (.accelerators | [.testTmpfs, .\"test.poolCommand\", .\"test.cache\"] | map([.value, .on]))]" > "$T/$CASE/now"'
  cat "$T/$CASE/now" 2>/dev/null || cat "$T/$CASE/run.out"
}
# Bugs caught: with no suite plan yet (a fresh install) the Suite speed box had no CPU budget and no accelerator state,
# and after Apply its chips kept the state from before it: both were read only from the newest plan's facts. The
# cores the host file keeps for the user are not the suite's; a host file that does not read gives no made-up state.
# The box's full-suite wall time was its files' seconds summed (files run at once overlap), or a newer rerun of some
# files (no wall) was taken for a full run.
t_spnow() {
  setup '[]'; local out h=$XDG_CONFIG_HOME/conveyor/host.json
  mkdir -p "$T/$CASE/bin" "$T/$CASE/tmpfs" "${h%/*}" && printf '#!/bin/sh\n' > "$T/$CASE/bin/taskset" && chmod +x "$T/$CASE/bin/taskset" \
    && jq -cn --arg d "$T/$CASE/tmpfs" '{reserveCores: [0, 1], testTmpfs: $d}' > "$h" || fail "the fixture"
  out=$(spnowed)
  [ "$out" = "[null,6,[[\"$T/$CASE/tmpfs\",true],[null,false],[\"off\",false]]]" ] \
    || fail "8 cores, 2 kept, testTmpfs a writable folder, no pool or cache in the pack, no suite run: the run, cores or accelerators now are wrong: $out"
  tune '.test.cache = "manifest" | .test.poolCommand = "node pool.js"'; echo '{"testTmpfs": false}' > "$h"
  { jq -cn '{time: "2026-11-10T00:00:00Z", how: "full", sha: "a", wall: 50, files: {"a.test.sh": {result: "ok", sec: 9, cpu: 99}}}'
    jq -cn '{time: "2026-11-11T00:00:00Z", how: "release", sha: "b", wall: 7, files: {"a.test.sh": {result: "ok", sec: 9, cpu: 6}, "b.test.sh": {result: "ok", sec: 3, cpu: null}}}'
    jq -cn '{time: "2026-11-12T00:00:00Z", how: "full", sha: "c", wall: null, files: {"a.test.sh": {result: "ok", sec: 9, cpu: 6.25}}}'; } > "$ST/suiteruns.jsonl"
  out=$(spnowed)
  [ "$out" = '[{"time":"2026-11-11T00:00:00Z","wall":7,"yieldSec":null,"cpu":6,"files":2},8,[[false,false],["node pool.js",true],["manifest",true]]]' ] \
    || fail "after test.cache manifest, a pool command and testTmpfs false were set, the accelerators now do not say so, or the run is not the newest timed whole (2026-11-11, wall 7 s, its 2 files' 12 s overlapping): $out"
  echo '{' > "$T/$CASE/bad.json"
  out=$(spnowed "$T/$CASE/bad.json")
  [ "$out" = '[{"time":"2026-11-11T00:00:00Z","wall":7,"yieldSec":null,"cpu":6,"files":2},8,[[null,null],["node pool.js",true],["manifest",true]]]' ] || fail "a host file that does not read ({) gave a testTmpfs state: $out"
  # Bug (#2529): the Tests page did not say how long the Board's full run waited for the cards' test runs: its record
  # line's yieldSec (suiterec()) did not reach the run the box shows.
  jq -cn '{time: "2026-11-13T00:00:00Z", how: "full", sha: "d", wall: 9, yieldSec: 4, files: {"a.test.sh": {result: "ok", sec: 9, cpu: 2}}}' >> "$ST/suiteruns.jsonl"
  out=$(spnowed)
  [ "$(jq -c '.[0]' <<<"$out")" = '{"time":"2026-11-13T00:00:00Z","wall":9,"yieldSec":4,"cpu":2,"files":1}' ] || fail "the newest full run's yieldSec 4 is not on the run the box shows: $out"
  # Bug (F3 of #2067's review): after Test history starts at was set past the last run (a new test machine), the box
  # still showed that run, which the Tests table leaves out.
  loop test-settings history-start 2026-11-14T00:00:00Z > /dev/null || fail "the test history's start could not be set"
  out=$(spnowed)
  [ "$(jq -c '.[0]' <<<"$out")" = null ] || fail "with the test history from 2026-11-14, the box still shows a run before it: $out"
}

# Bug (F2 of #2067's review): a release run started on commit A before the last filed card landed (commit B) ends
# after the landing, and its end time (suiterec()'s) was taken for a run after the cards. The plan's after is the newest
# timed run whose commit holds each card's landed commit; a newer run of the older commit A again does not replace it.
t_spafter() {
  setup '[]'; local out a b
  a=$(git -C "$R" rev-parse HEAD) && git -C "$R" commit -q --allow-empty -m 'card 2 lands' && b=$(git -C "$R" rev-parse HEAD) || fail "main's commits"
  spplan '{"2": "#100"}'
  jq -cn --arg b "$b" '{card: "c-sp-2", issue: 100, step: "landed", sha: $b, time: "2026-11-05T00:00:00Z"}' >> "$ST/cards.jsonl"
  jq -cn --arg a "$a" '{time: "2026-11-06T00:00:00Z", how: "release", sha: $a, wall: 100, files: {"a.test.sh": {result: "ok", sec: 90, cpu: 90}}}' > "$ST/suiteruns.jsonl"
  out=$(spsnapped '[.landed, .after]')
  [ "$out" = '["2026-11-05T00:00:00Z",null]' ] || fail "a release run of $a (before card 2's commit $b) that ended after card 2 landed is the plan's after: $out"
  { jq -cn --arg b "$b" '{time: "2026-11-07T00:00:00Z", how: "full", sha: $b, wall: 50, files: {"a.test.sh": {result: "ok", sec: 40, cpu: 40}}}'
    jq -cn --arg a "$a" '{time: "2026-11-08T00:00:00Z", how: "release", sha: $a, wall: 60, files: {"a.test.sh": {result: "ok", sec: 50, cpu: 50}}}'; } >> "$ST/suiteruns.jsonl"
  out=$(spsnapped '[.landed, .after]')
  [ "$out" = '["2026-11-05T00:00:00Z",{"time":"2026-11-07T00:00:00Z","wall":50,"cpu":40}]' ] \
    || fail "with a full run of card 2's commit $b and a newer one of the older $a, the plan's after is not the run of $b: $out"
}

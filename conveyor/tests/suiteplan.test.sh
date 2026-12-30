#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: a suite plan's start (tastart(), lib/testaction.sh; spcommit() and spfacts(), lib/suiteplan.sh), the
# facts of the suite and the copy of main its session reads.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh"

# Bug: suiteaudit.py scanned main's checkout as it is at the start, while tastart() gave the session a copy of the
# commit kept at the queue's time: a test file landed while the plan waited, or an edit in main's checkout not
# committed, was in the facts but not in the session's copy. tastart() now moves the commit to main's at the start
# (spcommit()) and has the audit scan the session's own copy (spfacts()).
# Bug it catches too: the audit took the test files and their cases from the snapshot, which reads main's checkout, so
# the facts the session got still did not match its copy. The plan was queued before b.test.sh (two cases) and
# c.test.sh landed; main's checkout then holds an edit of b.test.sh with one case and c.test.sh removed, neither
# committed. The real audit runs: its facts must give b.test.sh two cases and list c.test.sh, as the copy at main's new
# commit has them (a copy of the commit of the queue's time has neither file). main's checkout also holds d.test.sh,
# added and not committed: the copy has no d.test.sh, so the snapshot's d.test.sh must not be in the facts, as a row
# or as a file gone (sources.gone 0). tarun() is a stand-in that only marks the record running, so no session starts.
t_spfactscommit() {
  local old id=0000000000f1
  setup '[]'
  old=$(git -C "$R" rev-parse HEAD) || fail "main's commit"
  printf '%s\n' 't_one() {' ':' '}' 't_two() {' ':' '}' > "$R/b.test.sh" && printf '%s\n' 't_c() {' ':' '}' > "$R/c.test.sh" \
    && git -C "$R" add b.test.sh c.test.sh && git -C "$R" commit -qm 'test: two new test files' \
    && printf '%s\n' 't_one() {' ':' '}' > "$R/b.test.sh" && git -C "$R" rm -q c.test.sh \
    && printf '%s\n' 't_d() {' ':' '}' > "$R/d.test.sh" && git -C "$R" add d.test.sh \
    || fail "the commit that lands after the queue, or the changes after it"
  mkdir -p "$ST/testactions" && echo '{"time": "2026-11-01T00:00:00Z", "files": {"b.test.sh": {"sec": 2, "cpu": 1}}}' > "$ST/suiteruns.jsonl" \
    || fail "the suite run of b.test.sh"
  # lib/suiteplan.sh is sourced by commands/testaction.sh alone, so the case sources it as that command does.
  fx_in ". \"\$CODE/lib/suiteplan.sh\" || exit 1
    tarun() { taput \"\$TESTACTS/$id.json\" \"\$1\"; }
    jq -cn --arg h '$old' '{id: \"$id\", action: \"suite-plan\", commit: \$h, target: null, state: \"queued\", cli: \"claude\"}' > \"\$TESTACTS/$id.json\" \
      && exec {TALOCK}>>\"\$TESTACTS/queue.lock\" && tastart $id; wait; tadrop \"\$CARDS/testactions/$id\"
    jq -c '[(.slowest[] | select(.file == \"b.test.sh\") | .cases), any(.target.untimed[]; . == \"c.test.sh\"),
      any(.target.untimed[]; . == \"d.test.sh\"), .sources.gone]' \"\$TESTACTS/$id.facts\" || jq -r .reason \"\$TESTACTS/$id.json\""
  [ "$(cat "$T/$CASE/run.out")" = '[2,true,false,0]' ] \
    || fail "the facts of the plan queued at $old did not give b.test.sh two cases, list c.test.sh and leave main's d.test.sh out, as main's new commit has them (want [2,true,false,0]: its cases, c.test.sh listed, d.test.sh not listed, no file gone; got, or the record's reason): $(cat "$T/$CASE/run.out")"
}

spseed() { # <id> <card body>
  mkdir -p "$ST/testactions"
  jq -cn --arg id "$1" --arg b "$2" \
    '{id: $id, action: "suite-plan", state: "done", cards: [{n: 1, wave: 1, depends: [], title: "Plan card", body: $b}]}' \
    > "$ST/testactions/$1.json" || fail "seed suite-plan record $1"
}

SP_CPU='The four files pass, and the card reports their CPU seconds before and after.'
SP_KEEP='The helper skips duplicate work.'
SP_FALLBACK='The change does what the text above says.'
SP_NOTE='The build session does not answer these items, because the engine compares the next whole suite run with the plan.'
SP_ITEM='record the CPU seconds before and after in this issue'
SP_TONLY='measure wall time before and after the change'
SP_BOUND='The whole suite finishes within 5 minutes.'
SP_NUMISSUE='Post the result on issue #4518.'

spfiledbody() { # <id>
  jq -r --arg ref "$(jq -r '.filed["1"]' "$ST/testactions/$1.json")" '.cards[] | select(.id == $ref) | .body' "$(nicards)"
}

# Bug it catches (#4522, replacing #4518's refusal): suite-plan file refused a card with a CPU item (rules.testissues=false).
t_spdwmovemix() {
  local out rc body
  tasetup
  spseed 0000000000a1 $'## Cause\nSlow\n\n## Done when\n- '"$SP_CPU"$'\n- '"$SP_KEEP"
  loop control rules testissues=off > /dev/null || fail "control rules testissues=off"
  out=$(loop suite-plan file 0000000000a1 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *"Moved 1 item to ## Measured by Conveyor"* ]] \
    || fail "D1 card was not filed with moved count (rc=$rc): $out"
  body=$(spfiledbody 0000000000a1)
  [[ $body == *"## Done when"$'\n'"- $SP_KEEP"* && $body == *"## Measured by Conveyor"$'\n\n'"$SP_NOTE"$'\n\n'"- $SP_CPU" ]] \
    || fail "D1 body did not move item cleanly: $body"
  [[ ${body%%## Measured by Conveyor*} != *"$SP_CPU"* ]] \
    || fail "D1 item remained in ## Done when: $body"
}

# Bug it catches (#4522): moving the only Done-when item left ## Done when empty instead of keeping the placeholder item.
t_spdwmovesingle() {
  local out rc body
  tasetup
  spseed 0000000000a2 $'## Cause\nSlow\n\n## Done when\n- '"$SP_ITEM"
  loop control rules testissues=off > /dev/null || fail "control rules testissues=off"
  out=$(loop suite-plan file 0000000000a2 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *"Moved 1 item to ## Measured by Conveyor"* ]] \
    || fail "D2 single-item card failed (rc=$rc): $out"
  body=$(spfiledbody 0000000000a2)
  [[ $body == *"## Done when"$'\n'"- $SP_FALLBACK"* && $body == *"## Measured by Conveyor"$'\n\n'"$SP_NOTE"$'\n\n'"- $SP_ITEM" ]] \
    || fail "D2 single-item body wrong: $body"
}

# Bug it catches (#4522): moving every item of a multi-item card left ## Done when empty instead of keeping the placeholder item.
t_spdwmoveall() {
  local out rc body
  tasetup
  spseed 0000000000a3 $'## Cause\nSlow\n\n## Done when\n- '"$SP_TONLY"$'\n- '"$SP_BOUND"
  loop control rules testissues=off > /dev/null || fail "control rules testissues=off"
  out=$(loop suite-plan file 0000000000a3 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *"Moved 2 items to ## Measured by Conveyor"* ]] \
    || fail "D2 two-item card failed (rc=$rc): $out"
  body=$(spfiledbody 0000000000a3)
  [[ $body == *"## Done when"$'\n'"- $SP_FALLBACK"* && $body == *"## Measured by Conveyor"$'\n\n'"$SP_NOTE"$'\n\n'"- $SP_TONLY"$'\n'"- $SP_BOUND" ]] \
    || fail "D2 two-item body wrong: $body"
}

# Bug it catches (#4522): ## Measured by Conveyor must be appended at the end of the body, after trailing sections like ## Files.
t_spdwmoveend() {
  local out rc body
  tasetup
  spseed 0000000000a5 $'## Cause\nSlow\n\n## Done when\n- '"$SP_NUMISSUE"$'\n- '"$SP_KEEP"$'\n\n## Files\n- a.test.sh'
  loop control rules testissues=off > /dev/null || fail "control rules testissues=off"
  out=$(loop suite-plan file 0000000000a5 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *"Moved 1 item to ## Measured by Conveyor"* ]] \
    || fail "card with trailing section failed (rc=$rc): $out"
  body=$(spfiledbody 0000000000a5)
  [[ $body == *"## Files"$'\n'"- a.test.sh"$'\n\n'"## Measured by Conveyor"$'\n\n'"$SP_NOTE"$'\n\n'"- $SP_NUMISSUE" ]] \
    || fail "## Measured by Conveyor was not placed at the end: $body"
}

# Bug it catches (#4522): moving a parent bullet left its indented sub-bullets behind in ## Done when.
t_spdwmovesub() {
  local out rc body
  tasetup
  spseed 0000000000a6 $'## Cause\nSlow\n\n## Done when\n- '"$SP_TONLY"$':\n  - before run\n  - after run\n- '"$SP_KEEP"
  loop control rules testissues=off > /dev/null || fail "control rules testissues=off"
  out=$(loop suite-plan file 0000000000a6 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *"Moved 1 item to ## Measured by Conveyor"* ]] \
    || fail "multi-line bullet card failed (rc=$rc): $out"
  body=$(spfiledbody 0000000000a6)
  [[ $body == *"## Done when"$'\n'"- $SP_KEEP"* && ${body%%## Measured by Conveyor*} != *"before run"* && $body == *"- $SP_TONLY:"$'\n'"  - before run"$'\n'"  - after run" ]] \
    || fail "indented sub-bullets did not move with parent: $body"
}

# Bug it catches (#4522): --edit did not apply the move or altered the saved suite-plan record.
t_spdwmoveedit() {
  local out rc body
  tasetup
  spseed 0000000000a4 $'## Cause\nSlow\n\n## Done when\n- '"$SP_KEEP"
  loop control rules testissues=off > /dev/null || fail "control rules testissues=off"
  out=$(loop suite-plan file 0000000000a4 --edit 1 "Plan card" $'## Cause\nSlow\n\n## Done when\n- '"$SP_ITEM" 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *"Moved 1 item to ## Measured by Conveyor"* ]] \
    || fail "--edit card failed (rc=$rc): $out"
  body=$(spfiledbody 0000000000a4)
  [[ $body == *"## Done when"$'\n'"- $SP_FALLBACK"* && $body == *"## Measured by Conveyor"$'\n\n'"$SP_NOTE"$'\n\n'"- $SP_ITEM" ]] \
    || fail "--edit body wrong: $body"
  [ "$(jq -r '.cards[0].body' "$ST/testactions/0000000000a4.json")" = $'## Cause\nSlow\n\n## Done when\n- '"$SP_KEEP" ] \
    || fail "--edit modified the saved record"
}

# Bug it catches (#4522): multi-card plans must print one line with the total moved count.
t_spdwmovemulti() {
  local out rc
  tasetup
  mkdir -p "$ST/testactions"
  jq -cn --arg cpu "$SP_CPU" --arg keep "$SP_KEEP" --arg tonly "$SP_TONLY" --arg bound "$SP_BOUND" \
    '{id: "0000000000a7", action: "suite-plan", state: "done", cards: [
      {n: 1, wave: 1, depends: [], title: "Card 1", body: ("## Cause\nSlow\n\n## Done when\n- " + $cpu + "\n- " + $keep)},
      {n: 2, wave: 1, depends: [], title: "Card 2", body: ("## Cause\nSlow\n\n## Done when\n- " + $tonly + "\n- " + $bound)}
    ]}' > "$ST/testactions/0000000000a7.json" || fail "seed multi-card plan"
  loop control rules testissues=off > /dev/null || fail "control rules testissues=off"
  out=$(loop suite-plan file 0000000000a7 2>&1); rc=$?
  [ "$rc" = 0 ] && [ "$(grep -c '^Moved ' <<<"$out")" = 1 ] && [[ $out == *"Moved 3 items to ## Measured by Conveyor"* ]] \
    || fail "multi-card plan did not print one total moved line (rc=$rc): $out"
}

# Bug it catches (#4522): GitHub issue filing (rules.testissues=true) refused instead of moving the CPU item.
t_spdwmoveissue() {
  local out rc body
  tasetup
  spseed 0000000000a1 $'## Cause\nSlow\n\n## Done when\n- '"$SP_CPU"$'\n- '"$SP_KEEP"
  out=$(loop suite-plan file 0000000000a1 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *"Moved 1 item to ## Measured by Conveyor"* ]] \
    || fail "rules.testissues=true card failed (rc=$rc): $out"
  body=$(jq -sr 'last | .body' "$STUB/filed")
  [[ $body == *"## Done when"$'\n'"- $SP_KEEP"* && $body == *"## Measured by Conveyor"$'\n\n'"$SP_NOTE"$'\n\n'"- $SP_CPU" ]] \
    || fail "rules.testissues=true body did not move item cleanly: $body"
}

# Bug it catches (#4522 E1): a top-level fenced block after a moved item lost its opener and content, leaving the
# closing ~~~ behind to hide the remaining Done-when item and fail GitHub's form check.
t_spdwmovefence() {
  local out rc body
  tasetup
  spseed 0000000000a8 $'## Cause\nSlow\n\n## Done when\n- '"$SP_KEEP"
  out=$(loop suite-plan file 0000000000a8 --edit 1 "Plan card" \
    $'## Cause\nSlow\n\n## Done when\n- '"$SP_CPU"$'\n\n~~~text\nexample\n~~~\n- '"$SP_KEEP" 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *"Moved 1 item to ## Measured by Conveyor"* ]] \
    || fail "card with top-level fence after moved item failed (rc=$rc): $out"
  body=$(jq -sr 'last | .body' "$STUB/filed")
  [[ ${body%%## Measured by Conveyor*} == *$'~~~text\nexample\n~~~\n- '"$SP_KEEP"* \
    && $body == *"## Measured by Conveyor"$'\n\n'"$SP_NOTE"$'\n\n'"- $SP_CPU" ]] \
    || fail "top-level fence was broken during move: $body"
}

# Bug it catches (#4522 E1): an indented fenced block inside a moved item must move whole, including its closing fence.
t_spdwmoveindfence() {
  local out rc body
  tasetup
  spseed 0000000000a9 $'## Cause\nSlow\n\n## Done when\n- '"$SP_CPU"$'\n  ~~~text\n  example\n  ~~~\n- '"$SP_KEEP"
  out=$(loop suite-plan file 0000000000a9 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *"Moved 1 item to ## Measured by Conveyor"* ]] \
    || fail "card with indented fence inside moved item failed (rc=$rc): $out"
  body=$(jq -sr 'last | .body' "$STUB/filed")
  [[ ${body%%## Measured by Conveyor*} != *"~~~"* \
    && $body == *"## Done when"$'\n'"- $SP_KEEP"* \
    && $body == *"- $SP_CPU"$'\n'"  ~~~text"$'\n'"  example"$'\n'"  ~~~" ]] \
    || fail "indented fence did not move whole with its item: $body"
}

# Bug it catches (follow-up to #4522 F1): spdwmove() compared raw indent length to $top[0].i instead of the item text
# column, so a separate fenced block indented one space after `- ` was moved with the CPU item even though
# Reader.fence() ends the list item at column 1 < 2.
t_spdwmovefenceindent() {
  local out rc body
  tasetup
  spseed 0000000000ac $'## Cause\nSlow\n\n## Done when\n- '"$SP_KEEP"
  out=$(loop suite-plan file 0000000000ac --edit 1 "Plan card" \
    $'## Cause\nSlow\n\n## Done when\n- '"$SP_CPU"$'\n\n ~~~text\n example\n ~~~\n- '"$SP_KEEP" 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *"Moved 1 item to ## Measured by Conveyor"* ]] \
    || fail "card with 1-space top-level fence after moved item failed (rc=$rc): $out"
  body=$(jq -sr 'last | .body' "$STUB/filed")
  [[ ${body%%## Measured by Conveyor*} == *$' ~~~text\n example\n ~~~\n- '"$SP_KEEP"* \
    && ${body#*## Measured by Conveyor} != *"~~~"* \
    && $body == *"## Measured by Conveyor"$'\n\n'"$SP_NOTE"$'\n\n'"- $SP_CPU" ]] \
    || fail "1-space separate code block was moved with the CPU item: $body"
}

# Bug it catches (follow-up to #4522 E1): Reader.lazy() did not reject `>`, so a top-level blockquote immediately
# after a moved Done-when item stayed in the item (Reader.kept=1) and spdwmove() moved it to ## Measured by Conveyor.
t_spdwmoveblockquote() {
  local out rc body
  tasetup
  spseed 0000000000ad $'## Cause\nSlow\n\n## Done when\n- '"$SP_KEEP"
  out=$(loop suite-plan file 0000000000ad --edit 1 "Plan card" \
    $'## Cause\nSlow\n\n## Done when\n- '"$SP_CPU"$'\n> Note: keep\n- '"$SP_KEEP" 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *"Moved 1 item to ## Measured by Conveyor"* ]] \
    || fail "card with blockquote after moved item failed (rc=$rc): $out"
  body=$(jq -sr 'last | .body' "$STUB/filed")
  [[ ${body%%## Measured by Conveyor*} == *"## Done when"$'\n'"> Note: keep"$'\n'"- $SP_KEEP"* \
    && ${body#*## Measured by Conveyor} != *"> Note: keep"* \
    && $body == *"## Measured by Conveyor"$'\n\n'"$SP_NOTE"$'\n\n'"- $SP_CPU" ]] \
    || fail "top-level blockquote was moved with the CPU item: $body"
}

# Bug it catches (#4522 E2): moving the only `-` bullet when a `*` bullet remained skipped the placeholder and
# caused GitHub filing to fail issueform().
t_spdwmovedash() {
  local out rc body
  tasetup
  spseed 0000000000aa $'## Cause\nSlow\n\n## Done when\n- '"$SP_KEEP"
  out=$(loop suite-plan file 0000000000aa --edit 1 "Plan card" \
    $'## Cause\nSlow\n\n## Done when\n- '"$SP_CPU"$'\n* '"$SP_KEEP" 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *"Moved 1 item to ## Measured by Conveyor"* ]] \
    || fail "card leaving only * bullet failed (rc=$rc): $out"
  body=$(jq -sr 'last | .body' "$STUB/filed")
  [[ ${body%%## Measured by Conveyor*} == *"## Done when"$'\n'"- $SP_FALLBACK"$'\n'"* $SP_KEEP"* \
    && $body == *"## Measured by Conveyor"$'\n\n'"$SP_NOTE"$'\n\n'"- $SP_CPU" ]] \
    || fail "missing - placeholder when only * bullet remained: $body"
}

# Bug it catches (#4522 E2): moving the only `-` bullet before a ### heading when another `-` bullet sat after ###
# skipped the placeholder and caused GitHub filing to fail issueform().
t_spdwmoveheading() {
  local out rc body
  tasetup
  spseed 0000000000ab $'## Cause\nSlow\n\n## Done when\n- '"$SP_KEEP"
  out=$(loop suite-plan file 0000000000ab --edit 1 "Plan card" \
    $'## Cause\nSlow\n\n## Done when\n- '"$SP_CPU"$'\n\n### Notes\n- '"$SP_KEEP" 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *"Moved 1 item to ## Measured by Conveyor"* ]] \
    || fail "card leaving only post-### bullet failed (rc=$rc): $out"
  body=$(jq -sr 'last | .body' "$STUB/filed")
  [[ ${body%%### Notes*} == *"## Done when"$'\n'"- $SP_FALLBACK"* \
    && $body == *"### Notes"$'\n'"- $SP_KEEP"* \
    && $body == *"## Measured by Conveyor"$'\n\n'"$SP_NOTE"$'\n\n'"- $SP_CPU" ]] \
    || fail "missing - placeholder before ### heading: $body"
}

# Bug it catches (follow-up F1 / #4522 E2): hasdash() counted a blank `- <NBSP>` line as a remaining bullet,
# skipping the placeholder before ### Notes so GitHub filing rejected the rewritten body.
t_spdwmovenbsp() {
  local out rc body nbsp=$'\xc2\xa0'
  tasetup
  spseed 0000000000ac $'## Cause\nSlow\n\n## Done when\n- '"$SP_KEEP"
  out=$(loop suite-plan file 0000000000ac --edit 1 "Plan card" \
    $'## Cause\nSlow\n\n## Done when\n- '"$SP_CPU"$'\n- '"$nbsp"$'\n\n### Notes\n* '"$SP_KEEP" 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *"Moved 1 item to ## Measured by Conveyor"* ]] \
    || fail "card with blank NBSP dash before ### Notes failed (rc=$rc): $out"
  body=$(jq -sr 'last | .body' "$STUB/filed")
  [[ ${body%%### Notes*} == *"## Done when"$'\n'"- $SP_FALLBACK"* \
    && $body == *"### Notes"$'\n'"* $SP_KEEP"* \
    && $body == *"## Measured by Conveyor"$'\n\n'"$SP_NOTE"$'\n\n'"- $SP_CPU" ]] \
    || fail "missing - placeholder when only blank NBSP dash remained before ### Notes: $body"
}

# Bug it catches (follow-up F2 / #4522): appending ## Measured by Conveyor after an unclosed top-level fence
# trapped the heading and moved items inside the code block.
t_spdwmoveunclosed() {
  local out rc body uf
  tasetup
  spseed 0000000000ad $'## Cause\nSlow\n\n## Done when\n- '"$SP_KEEP"
  out=$(loop suite-plan file 0000000000ad --edit 1 "Plan card" \
    $'## Cause\nSlow\n\n## Done when\n- '"$SP_CPU"$'\n- '"$SP_KEEP"$'\n\n## Notes\n~~~text\nexample' 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *"Moved 1 item to ## Measured by Conveyor"* ]] \
    || fail "card ending with unclosed fence failed (rc=$rc): $out"
  body=$(jq -sr 'last | .body' "$STUB/filed")
  uf=$(printf '%s' "$body" | python3 -I -S "$SRC/pylib/fences.py" 0 "") \
    || fail "fence reader refused rewritten body: $uf"
  [[ $body == *$'~~~text\nexample\n~~~\n\n## Measured by Conveyor\n\n'"$SP_NOTE"$'\n\n'"- $SP_CPU" \
    && $uf == *"## Measured by Conveyor"$'\n\n'"$SP_NOTE"$'\n\n'"- $SP_CPU"* ]] \
    || fail "moved section fell inside the unclosed fence: $body"
}

# Bug it catches (#4518, #4522): overly broad proof checks in suite-plan file would move valid items that are about
# the change and its tests, changing a plan body that has no bad items.
t_spdwallow() {
  local out want body
  want=$'## Cause\nSlow\n\n## Done when\n- A test runs 3 files and starts the worker one time.\n- The test timeout is 30 seconds.\n- The suite timeout is 5 minutes.\n- A retry records the issue number in the log file.\n- The test reports an error when timeout exceeds 5 seconds.\n- A test checks that the report displays CPU seconds from a fixture.\n- A test checks that the drawer renders recorded CPU figures saved from a fixture.\n- Faster'
  tasetup
  spseed 0000000000b1 "$want"
  out=$(loop suite-plan file 0000000000b1 2>&1) \
    || fail "valid suite-plan card was refused: $out"
  [ -s "$STUB/filed" ] && jq -e '.filed["1"]' "$ST/testactions/0000000000b1.json" > /dev/null \
    || fail "valid suite-plan card was not filed and recorded: $out"
  [[ $out != *"Moved "* ]] || fail "plan with no bad items printed a moved line: $out"
  body=$(jq -r '.body' "$STUB/filed")
  [ "$body" = "$want" ] || fail "plan with no bad items had its text changed: $body"
}

# Bug it catches (#4526): suite-plan file kept an item saying only that whole test files pass in ## Done when,
# causing the build session to run whole test files instead of only the cases it changed.
t_spdwmovefiles() {
  local out rc body
  local files='The four files pass.'
  local behavior='A test shows that two cases with different packs each get their own values.'
  tasetup
  spseed 0000000000d1 $'## Cause\nSlow\n\n## Done when\n- '"$files"$'\n- '"$behavior"
  out=$(loop suite-plan file 0000000000d1 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *"Moved 1 item to ## Measured by Conveyor"* ]] \
    || fail "file-pass item was not moved (rc=$rc): $out"
  body=$(jq -sr 'last | .body' "$STUB/filed")
  [[ $body == *"## Done when"$'\n'"- $behavior"* && $body == *"## Measured by Conveyor"$'\n\n'"$SP_NOTE"$'\n\n'"- $files" ]] \
    || fail "file-pass item body wrong: $body"
  [[ ${body%%## Measured by Conveyor*} != *"$files"* ]] \
    || fail "file-pass item remained in ## Done when: $body"
}

# Bug it catches (#4526, E1, E3): spdwfiles must move explicit whole-test-file-pass forms (including filename before
# "test file") while keeping bare backticked names (which collide with t_<case> names like spdwallow/sppromptproof),
# behavior clauses, and SPDW_KEEP.
t_spdwmovefileforms() {
  local out rc body
  local m1='The `conveyor/tests/planfile.test.sh` test file passes.'
  local m2='`conveyor/tests/suiteplan.test.sh` passes.'
  local m3='Every file passes.'
  local m4='The files pass.'
  local m5='All test files are green.'
  local m6='suiteplan.test.sh and card.test.sh pass cleanly.'
  local m7='The test files `planfile` and `planchain` pass.'
  local k1='`spdwallow` and `sppromptproof` pass.'
  local k2='`t_spdwallow` passes.'
  local k3='`a.test.sh` and `spdwallow` pass.'
  local k4='The four files pass when the pack is missing.'
  local k5="$SP_FALLBACK"
  local k6='`planfile`, `planfiledone`, `planchain` and `plandraft` pass.'
  tasetup
  spseed 0000000000d2 $'## Cause\nSlow\n\n## Done when\n- '"$m1"$'\n- '"$m2"$'\n- '"$m3"$'\n- '"$m4"$'\n- '"$m5"$'\n- '"$m6"$'\n- '"$m7"$'\n- '"$k1"$'\n- '"$k2"$'\n- '"$k3"$'\n- '"$k4"$'\n- '"$k5"$'\n- '"$k6"
  loop control rules testissues=off > /dev/null || fail "control rules testissues=off"
  out=$(loop suite-plan file 0000000000d2 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *"Moved 7 items to ## Measured by Conveyor"* ]] \
    || fail "expected 7 file-pass items moved (rc=$rc): $out"
  body=$(spfiledbody 0000000000d2)
  local before=${body%%## Measured by Conveyor*} after=${body#*## Measured by Conveyor} item
  for item in "$m1" "$m2" "$m3" "$m4" "$m5" "$m6" "$m7"; do
    [[ $before != *"- $item"* && $after == *"- $item"* ]] || fail "expected moved item: $item\nbody: $body"
  done
  for item in "$k1" "$k2" "$k3" "$k4" "$k5" "$k6"; do
    [[ $before == *"- $item"* && $after != *"- $item"* ]] || fail "expected kept item: $item\nbody: $body"
  done
}

# Bug it catches (#4526 E2): a file-pass bullet with an indented behavior sub-item must stay whole in ## Done when
# instead of moving the sub-item along with the first line.
t_spdwmovefilesub() {
  local out rc body
  local files='The four files pass.'
  local behavior='A test shows that two cases with different packs each get their own values.'
  tasetup
  spseed 0000000000d3 $'## Cause\nSlow\n\n## Done when\n- '"$files"$'\n  - '"$behavior"
  loop control rules testissues=off > /dev/null || fail "control rules testissues=off"
  out=$(loop suite-plan file 0000000000d3 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out != *"Moved "* ]] \
    || fail "multi-line file-pass item with behavior sub-item should stay (rc=$rc): $out"
  body=$(spfiledbody 0000000000d3)
  [[ $body == *"- $files"$'\n'"  - $behavior"* && $body != *"## Measured by Conveyor"* ]] \
    || fail "multi-line file-pass item was changed: $body"
}

# Bug it catches (#4526 E4): moving the only file-pass item reinserted a placeholder that still asked for test files
# to pass.
t_spdwmovefileonly() {
  local out rc body
  local files='The four files pass.'
  tasetup
  spseed 0000000000d4 $'## Cause\nSlow\n\n## Done when\n- '"$files"
  loop control rules testissues=off > /dev/null || fail "control rules testissues=off"
  out=$(loop suite-plan file 0000000000d4 2>&1); rc=$?
  [ "$rc" = 0 ] && [[ $out == *"Moved 1 item to ## Measured by Conveyor"* ]] \
    || fail "single file-pass item failed (rc=$rc): $out"
  body=$(spfiledbody 0000000000d4)
  [[ $body == *"## Done when"$'\n'"- $SP_FALLBACK"* && $body == *"## Measured by Conveyor"$'\n\n'"$SP_NOTE"$'\n\n'"- $files" ]] \
    || fail "single file-pass item body wrong: $body"
  [[ ${body%%## Measured by Conveyor*} != *"test files pass"* ]] \
    || fail "placeholder kept a test-files-pass requirement in ## Done when: $body"
}

# Bug it catches (#4518, #4526, #4529): SPASK omitted what a sandboxed build session can prove, did not forbid
# Done-when items that ask for whole test files to pass, or sandbox-blocked runners and uncaptured screenshot widths.
t_sppromptproof() {
  local id=0000000000c1 out
  setup '[]'
  mkdir -p "$ST/testactions"
  fx_in ". \"\$CODE/lib/suiteplan.sh\" || exit 1
    r='{\"id\": \"$id\", \"action\": \"suite-plan\", \"target\": null}'
    exec {TALOCK}>>\"\$TESTACTS/queue.lock\"
    spfacts $id \"\$MAIN\" || { jq -r .reason \"\$TESTACTS/$id.json\" 2>/dev/null; exit 1; }
    printf '%s\n' \"\$p\""
  [ "$RC" = 0 ] || fail "spfacts failed ($RC): $(cat "$T/$CASE/run.out")"
  out=$(cat "$T/$CASE/run.out")
  [[ $out == *"provable from the change itself"* && $out == *"tests that the engine runs after the build"* \
    && $out == *"run the whole suite"* && $out == *"measure time or CPU"* && $out == *"write to an issue"* \
    && $out == *"SAVES"* \
    && $out == *'named test file, "the files" or "every file" passes'* \
    && $out == *"Test step proves that"* \
    && $out == *"name the behavior and the case that checks it"* \
    && $out == *"host-only or sandbox-blocked runners"* \
    && $out == *"systemd-run --user"* \
    && $out == *"1280px, 660px, 390px"* \
    && $out == *"uncaptured viewport widths"* ]] \
    || fail "suite-plan prompt lacks the build-session proof or sandbox/viewport rule: $out"
}

# Bug it catches (#4518): spsnap() sorted qualifying suite runs after landed newest-first, so a later run replaced the
# first qualifying run's SAVES comparison.
t_spsnapafterfirst() {
  local sha
  setup '[]'
  sha=$(git -C "$R" rev-parse HEAD)
  mkdir -p "$ST/testactions"
  jq -cn --arg s "$sha" '{id:"p1",action:"suite-plan",state:"done",start:"2026-11-06T00:00:00Z",end:"2026-11-06T01:00:00Z",commit:$s,target:10,toggles:[],cards:[],skipped:[],accelerators:{},filed:{"1":"#21"}}' > "$ST/testactions/p1.json"
  jq -cn --arg s "$sha" '{card:"c20261108T000000-ex-21",issue:21,step:"landed",time:"2026-11-08T00:00:00Z",sha:$s,product:false}' >> "$ST/cards.jsonl"
  jq -cn --arg s "$sha" '({time:"2026-11-05T00:00:00Z",wall:40,files:{a:{cpu:100}}}),
    ({time:"2026-11-09T00:00:00Z",wall:30,sha:$s,files:{a:{cpu:95}}}),
    ({time:"2026-11-09T05:00:00Z",wall:20,sha:$s,files:{a:{cpu:85}}})' > "$ST/suiteruns.jsonl"
  fx_in '. "$CODE/lib/suiteplan.sh" && spsnap'
  [ "$RC" = 0 ] && jq -e '.after == {time:"2026-11-09T00:00:00Z",wall:30,cpu:95}' "$T/$CASE/run.out" >/dev/null \
    || fail "spsnap() did not pick the first qualifying run after landed (rc=$RC): $(cat "$T/$CASE/run.out")"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the wakes of the running loop (wakeloop(), lib/control.sh) after a change that frees a place under the
# card cap or lets an issue be picked: a card's mark of its land step (capmark(), lib/runwake.sh), a control action
# (control(), lib/control.sh) and a retry (retryagain(), commands/retry.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/branch.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/branchretry.sh" # brsetup()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testaction.sh" # tasetup()

# Bug it catches: a card that began its land step (capmark c9 land) left the cap count with no wake, so the loop slept
# on to its turn's timer with a place free. The wake comes once the mark is written (wakeloop logs the mark it reads),
# once each time the mark becomes land: a review or test mark, and a second land mark, send none. The first land mark
# finds no .nocap (cardland() takes it away after a landing attempt). Bug it catches too: its read of the missing mark
# printed "No such file or directory".
t_wakecapland() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'wakeloop() { cat "$CARDS/c9.nocap" >> "$STUB/wakes"; }; mkdir -p "$CARDS" && capmark c9 land && capmark c9 review && capmark c9 test && capmark c9 land && capmark c9 land'
  [ "$RC" = 0 ] || fail "capmark failed (exit $RC): $(cat "$T/$CASE/run.out")"
  [ ! -s "$T/$CASE/run.out" ] || fail "capmark land with no .nocap printed: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/wakes" 2>/dev/null)" = $'land\nland' ] || fail "capmark land, review, test, land, land woke the loop with these marks written, not twice with land: $(cat "$STUB/wakes" 2>/dev/null)"
}

# Bug it catches: a control cap, guard, dep-guard, force, rules or unpin, which can give the cards more room or let an
# issue be picked, sent the loop no wake. Each logs its action and the record as saved when it wakes; a refused one
# (cap 0, a bad number; force with the dependency guard on) logs nothing. rules area:billing=on takes billing out of
# the never-built areas that rules area:billing=off put in before: its line shows the never list empty only when the
# wake comes after that change is saved.
t_wakecontrol() {
  setup "[$(issue 4 2026-01-01)]"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'wakeloop() { printf "%s %s\n" "$a" "$(jq -c "[.cap, .guard, .depGuard, .forced, .order, .rules.never]" "$CONTROL")" >> "$STUB/wakes"; }
    control order 4 > /dev/null && control cap 3 > /dev/null && control rules area:billing=off > /dev/null && : > "$STUB/wakes" || exit 1
    control cap 0; control dep-guard on > /dev/null; control force 4
    control cap 2 > /dev/null; control guard 50 > /dev/null; control dep-guard off > /dev/null; control force 4 > /dev/null
    control unpin 4 > /dev/null; control rules area:billing=on > /dev/null; exit 0'
  [ "$RC" = 0 ] || fail "the control order 4, cap 3 and rules area:billing=off before the actions failed: $(cat "$T/$CASE/run.out")"
  local want='dep-guard [3,null,true,[],[4],["area:billing"]]
cap [2,null,true,[],[4],["area:billing"]]
guard [2,50,true,[],[4],["area:billing"]]
dep-guard [2,50,false,[],[4],["area:billing"]]
force [2,50,false,[4],[4],["area:billing"]]
unpin [2,50,false,[4],[],["area:billing"]]
rules [2,50,false,[4],[],[]]'
  [ "$(cat "$STUB/wakes")" = "$want" ] || fail "the control actions woke the loop with these records saved, not as want: $(cat "$STUB/wakes"); output: $(cat "$T/$CASE/run.out")"
}

# The case's stand-in for the running loop: a process loop.json names, by pid and start time, as wakeloop() reads it.
# A sleep, as URG does not end it. wakeloop() opens the wake stamp (loop.wake, beside loop.json) only to send a wake,
# and writes its time there before it returns: the stamp is the wake, read once the retry has ended, with no wait.
wakestand() {
  sleep 60 & WAKEPID=$! # sleep: the stand-in loop process that the wake is sent to
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'jq -cn --argjson p '"$WAKEPID"' --arg s "$(p_started '"$WAKEPID"')" "{pid: \$p, started: \$s}" > "$SAYS"'
  [ "$RC" = 0 ] || fail "loop.json could not name the stand-in loop: $(cat "$T/$CASE/run.out")"
  rm -f "$ST/loop.wake"
}

# Bug it catches: the owner's retry of blocked card c7 of #7, not held, gave the card back with no wake, so the loop
# slept on to its turn's timer before it picked #7 again.
t_wakeretry() {
  local out
  ckpt blocked_kept; wakestand
  out=$(loop retry 7 2>&1) || { kill "$WAKEPID"; fail "retry 7 failed: $out"; }
  kill "$WAKEPID"; wait "$WAKEPID" 2> /dev/null
  [ -s "$ST/loop.wake" ] || fail "retry 7 of a not held issue sent the loop no wake: $out"
}

# The other side: a Foreman's retry of held #7 gives c7 back and leaves #7 held, so nothing new can be picked: no wake.
# Bug it catches: a wake on every retry, with nothing for the loop to pick.
t_wakeretryheld() {
  local out
  ckpt blocked_kept
  loop control hold 7 > /dev/null || fail "hold 7 was refused"
  wakestand
  out=$(CONVEYOR_RETRYBY=foreman loop retry 7 2>&1) || { kill "$WAKEPID"; fail "the Foreman's retry 7 failed: $out"; }
  kill "$WAKEPID"; wait "$WAKEPID" 2> /dev/null
  [[ $out == *'is held, and stays held'* ]] || fail "the Foreman's retry 7 did not leave #7 held: $out"
  [ ! -e "$ST/loop.wake" ] || fail "the Foreman's retry 7, which left #7 held, woke the loop: $out"
}

# A card with no GitHub issue held by its card id: the blocked land-branch card BRC given back, then held with
# `control hold <card id>`, and retried again with --fresh. Its entry stays held, so nothing new can be picked.
# Bug it catches: retryagain() read holds only of issue numbers, so this retry woke the loop.
t_wakeretrycardheld() {
  local out
  brsetup
  out=$(loop retry "$BRC" 2>&1) || fail "retry $BRC of the blocked land-branch card failed: $out"
  out=$(loop control hold "$BRC" 2>&1) || fail "control hold $BRC was refused: $out"
  wakestand
  out=$(loop retry "$BRC" --fresh 2>&1) || { kill "$WAKEPID"; fail "retry $BRC --fresh failed: $out"; }
  kill "$WAKEPID"; wait "$WAKEPID" 2> /dev/null
  jq -e --arg c "$BRC" 'any(.cards[]; .card == $c and .held == true)' "$ST/testactions/cards.json" > /dev/null \
    || fail "retry $BRC --fresh did not leave its entry held: $out $(cat "$ST/testactions/cards.json")"
  [ ! -e "$ST/loop.wake" ] || fail "retry $BRC --fresh, which left the card held, woke the loop: $out"
}

# Bug it catches (#3928, E2): testissue() (default start=queue, rules.testissues=true) and spfileone() (suite-plan file
# with neither --held nor --queue), and both when held with no loop running, filed GitHub issues without touching
# loop.wake, so watch.py waited up to GITHUB_EVERY instead of reading the issue list at once.
t_wakefileissue() {
  local spid=1234567890ab out
  tasetup
  # Default control record: start=queue, rules.testissues=true, no loop running.
  rm -f "$ST/loop.wake"
  out=$(CONVEYOR_FOREMAN='' CLAUDE_CODE_SESSION_ID='' loop testissue tests/x.test.sh "Speed up x" $'Body text\n\n## Done when\n- Faster.' 2>&1) \
    || fail "testissue (start=queue) failed: $out"
  [ -e "$ST/loop.wake" ] || fail "testissue (start=queue) did not touch loop.wake with no loop running: $out"

  # start=held with no loop running: tahold runs control hold, whose wakeloop returns without touching loop.wake.
  loop control start held > /dev/null 2>&1 || fail "start held failed"
  rm -f "$ST/loop.wake"
  out=$(CONVEYOR_FOREMAN='' CLAUDE_CODE_SESSION_ID='' loop testissue tests/x.test.sh "Speed up x held" $'Body text\n\n## Done when\n- Faster.' 2>&1) \
    || fail "testissue (start=held) failed: $out"
  [ -e "$ST/loop.wake" ] || fail "testissue (start=held) did not touch loop.wake with no loop running: $out"

  # spfileone() via suite-plan file (start=queue, neither held nor queued, no loop running).
  loop control start queue > /dev/null 2>&1 || fail "start queue failed"
  mkdir -p "$ST/testactions"
  jq -cn --arg id "$spid" \
    '{id: $id, action: "suite-plan", state: "done",
      cards: [{n: 1, wave: 1, depends: [], title: "Plan card", body: "## Cause\nSlow\n\n## Done when\n- Faster"}]}' \
    > "$ST/testactions/$spid.json" || fail "seed suite-plan record"
  rm -f "$ST/loop.wake"
  out=$(CONVEYOR_FOREMAN='' CLAUDE_CODE_SESSION_ID='' loop suite-plan file "$spid" 2>&1) \
    || fail "suite-plan file (start=queue) failed: $out"
  [ -e "$ST/loop.wake" ] || fail "suite-plan file (start=queue) did not touch loop.wake with no loop running: $out"
}

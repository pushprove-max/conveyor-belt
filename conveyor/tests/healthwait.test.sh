#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: `health` and a card that waits in its test step for main to change (mainred.sh mainwait(),
# redholdwait()), or for the owner's answer to a decision its build session asked (lib/decision.sh): such a card is
# waiting, not stuck, however long it goes without an update.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Issue 1802: three cards waited for main to change, and health called each "stuck: no new step and no output". The
# wait brings its live record up to date between its runs on main, not while one runs (its own, or another card's run
# of the same file that it waits for), so its record was past tunables.stuck. Cards c7-7 (no process named) and c8-8
# (its worktree line names a process start no process has: gone) began their test step 1300 s ago, past the limit
# (1200 s), and their live records, as mainwait() writes them, were last brought up to date then too. The records are
# written as the loop writes them, with no card run, and health is asked on the tests' clock (CONVEYOR_NOW).
t_mainwaitstuck() {
  local now at d=$T/$CASE/cards c; setup '[]'; tune '.tunables.stuck = 1200'; now=$(date +%s); at=$(jq -rn --argjson t "$((now - 1300))" '$t | todate')
  mkdir -p "$ST" "$d"
  for c in 7 8; do
    jq -cn --arg c "c$c-$c" --argjson n "$c" --arg at "$at" --argjson p $$ \
      '{card:$c,issue:$n,time:$at,tokens:{claude:0,codex:0},result:"ok",sha:"",reason:""} as $l
       | ($l + {step:"picked",title:"t",created:"2026-01-01T00:00:00Z"}),
         ($l + {step:"worktree"} + (if $n == 8 then {pid:$p,started:"Thu Jan  1 00:00:00 1970"} else {} end)),
         ($l + {step:"start",of:"build"}), ($l + {step:"build"}), ($l + {step:"start",of:"test"})' >> "$ST/cards.jsonl"
  done
  # <card> <its live record's other fields, json; mainWait null: none>: a live record of step test, as mainwait() writes it, 1300 s old.
  waitlive() { jq -cn --arg at "$at" --argjson x "$2" '{step: "test", at: $at, last: $at, turns: 0, files: {run: 0, of: null}, tests: null,
      action: "waiting for main to change: a.test.sh: one fail on main at 0123456789ab too", mainWait: {cases: ["a.test.sh: one"]}} + $x
      | if .mainWait == null then del(.mainWait) else . end' > "$d/$1.live"; }
  stuck() { CONVEYOR_NOW=$now loop health | jq -c '.stuck | map([.card, .step, .since, .late])'; }
  waitlive c7-7 '{}'; waitlive c8-8 '{}'
  # The wait for main is not stuck; a card waiting so whose process is gone is, at once, as nothing ends its wait.
  [ "$(stuck)" = "[[\"c8-8\",\"test\",\"$at\",true]]" ] || fail "a card waiting for main to change (live action: waiting for main to change) is stuck, or one whose process is gone is not: $(stuck)"
  # redholdwait()'s record names no mainWait: its action alone says the card waits.
  waitlive c7-7 '{"mainWait": null}'
  [ "$(stuck)" = "[[\"c8-8\",\"test\",\"$at\",true]]" ] || fail "a card held at its test step's start while main is red (live record with no mainWait) is stuck: $(stuck)"
  # No wait: a test run that has said nothing for the limit, a live record of another step that says it waits, and no
  # live record at all are each stuck, since the start of the test step.
  for c in '{"action": "Bash: npm test", "mainWait": null}' '{"step": "fix"}' ''; do
    if [ -n "$c" ]; then waitlive c7-7 "$c"; else rm -f "$d/c7-7.live"; fi
    [ "$(stuck)" = "[[\"c7-7\",\"test\",\"$at\",true],[\"c8-8\",\"test\",\"$at\",true]]" ] || fail "a card past the stuck time with no wait for main (live record extra: ${c:-none}) is not stuck: $(stuck)"
  done
}

# Bug it catches: a card whose build session asked the owner a decision (its last line a decision step, askowner(),
# lib/decision.sh) waits with no time limit, and health called it stuck once tunables.stuck had passed. Cards c7-7
# (no process named) and c8-8 (its process gone) asked 1300 s ago, past the limit (1200 s): c7-7 waits, not stuck;
# c8-8 is stuck at once, as nothing is left to take the answer. The records are written as the loop writes them.
t_decisionstuck() {
  local now at c; setup '[]'; tune '.tunables.stuck = 1200'; now=$(date +%s); at=$(jq -rn --argjson t "$((now - 1300))" '$t | todate')
  mkdir -p "$ST" "$T/$CASE/cards"
  for c in 7 8; do
    jq -cn --arg c "c$c-$c" --argjson n "$c" --arg at "$at" \
      '{card:$c,issue:$n,time:$at,tokens:{claude:0,codex:0},result:"ok",sha:"",reason:""} as $l
       | ($l + {step:"picked",title:"t",created:"2026-01-01T00:00:00Z"}),
         ($l + {step:"worktree"} + (if $n == 8 then {pid:1,started:"Thu Jan  1 00:00:00 1970"} else {} end)),
         ($l + {step:"start",of:"build"}), ($l + {step:"decision",decision:{question:"q",options:["a","b"]}})' >> "$ST/cards.jsonl"
  done
  local got; got=$(CONVEYOR_NOW=$now loop health | jq -c '.stuck | map([.card, .step, .since])')
  [ "$got" = "[[\"c8-8\",\"decision\",\"$at\"]]" ] || fail "a card waiting 1300 s for the owner's decision is stuck, or one whose process is gone is not: $got"
}

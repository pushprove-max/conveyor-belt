#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: `health` and the CPU use of the processes under a card's own process (the live record's treeCpuAt,
# watch()): a card whose step runs a program that works with no session and no new line (a test file) is not stuck.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Issue 2585: health listed a card as stuck with process "none" while a node test file ran under the card's process:
# it read the CPU use of a session's pid alone. Card c1-1 began its build session 700 s ago (past
# tunables.sessionStuck, 600 s by default) and its live record names no session pid; card c2-2 began its test step
# 1300 s ago (past tunables.stuck, 1200 s). Both processes run. The records are written as the loop writes them, with
# no card run, and health is asked on the tests' clock (CONVEYOR_NOW). With a process under each card that used CPU
# 30 s ago (treeCpuAt), neither is late (the bug listed both). With that use older than the limit, both are, and the
# session card says it runs no session ("none"), as does one whose treeCpuAt is not a time.
t_treecpu() {
  local p now d=$T/$CASE/cards s; setup '[]'; now=$(date +%s); mkdir -p "$ST" "$d"
  sleep 600 & p=$! # sleep: the cards' own process, alive until the case ends it
  jq -cn --argjson p "$p" --arg s "$(p_started "$p")" --argjson now "$now" \
    '{tokens:{claude:0,codex:0},result:"ok",sha:"",reason:""} as $b
     | ($b + {card:"c1-1",issue:1,time:($now - 700 | todate)}) as $a | ($b + {card:"c2-2",issue:2,time:($now - 1300 | todate)}) as $c
     | ($a, $c) | (. + {step:"picked",title:"t",created:"2026-01-01T00:00:00Z"}), (. + {step:"worktree",pid:$p,started:$s}),
       (. + {step:"start",of:(if .card == "c1-1" then "build" else "test" end)})' >> "$ST/cards.jsonl"
  # <treeCpuAt of both live records: seconds before now, or a text that is not a time>
  tree() {
    jq -cn --argjson now "$now" --arg c "$1" '($c | tonumber? | $now - . | todate) // $c' > "$T/$CASE/at"
    jq -cn --argjson now "$now" --slurpfile c "$T/$CASE/at" '{step: "build", at: ($now - 700 | todate), last: null, turns: 0, treeCpuAt: $c[0]}' > "$d/c1-1.live"
    jq -cn --argjson now "$now" --slurpfile c "$T/$CASE/at" '{step: "test", at: ($now - 1300 | todate), last: ($now - 1300 | todate), turns: 0, files: {run: 0, of: null}, tests: null, treeCpuAt: $c[0]}' > "$d/c2-2.live"
  }
  stuck() { CONVEYOR_NOW=$now loop health | jq -c '.stuck | map([.card, .late, .process, .cpuAt])'; }
  tree 30; s=$(stuck)
  [ "$s" = '[]' ] || { kill "$p"; fail "a card with a process under it that used CPU 30 s ago (treeCpuAt) is stuck past its limit: $s"; }
  # Listed for a stopped process (state T), not late: the session card names no session pid, so it says a program under
  # it used CPU ("busy") at its treeCpuAt (a bug said nothing, or "none", for it); the test card names no process.
  kill -STOP "$p"; s=$(CONVEYOR_NOW=$now loop health | jq -c '.stuck | map([.card, .late, .process, .cpuAt, .stopped.of])'); kill -CONT "$p"
  [ "$s" = "$(jq -cn --argjson now "$now" '[["c1-1",null,"busy",($now - 30 | todate),"card"],["c2-2",null,null,null,"card"]]')" ] \
    || { kill "$p"; fail "a stopped session card whose program under it used CPU 30 s ago is not busy at that time: $s"; }
  tree 1300; s=$(stuck)
  [ "$s" = '[["c1-1",true,"none",null],["c2-2",true,null,null]]' ] || { kill "$p"; fail "a card whose processes used no CPU for longer than its limit is not stuck, or its session says other than none: $s"; }
  tree yesterday; s=$(stuck); kill "$p"; wait "$p" 2>/dev/null
  [ "$s" = '[["c1-1",true,"none",null],["c2-2",true,null,null]]' ] || fail "a treeCpuAt that is not a time kept a card off the stuck list, or failed health: $s"
}

# watch() dates the CPU use of a program under the card's own process that is not the step's own command as treeCpuAt,
# and not as the session's cpuAt: the step's command sleeps. The step is the test step (testrun.sh watches it as `test`),
# whose test file prints nothing: its branch ends each such look early, and a bug read the tree after that branch, so a
# card whose tests ran had no treeCpuAt. The card's process is the shell that runs the step and watch(), its worktree
# line written as card() writes it (a bug read the session's pid alone).
t_treecpuwatch() {
  local p d=$T/$CASE/cards l; setup '[]'; mkdir -p "$ST" "$d"
  cat > "$T/$CASE/card.sh" <<'EOF'
d=$1 me=$BASHPID
jq -cn --argjson p "$me" --arg s "$(p_started "$me")" '{card:"c1-1",issue:1,time:(now | todate),tokens:{claude:0,codex:0},result:"ok",sha:"",reason:"",step:"worktree",pid:$p,started:$s}' >> "$2"
bash -c 'while [ ! -e "$0/stop" ]; do :; done' "$d" & # the program under the card that uses CPU, until the case ends it
bash -c 'echo $$ > "$0/session"; exec sleep 600' "$d" & # sleep: the step's own command, alive with no CPU use and no output, until the case ends it
LIVE=0.2; watch $! "$d/c1-1.test" "$d/c1-1.live" test
EOF
  ( fx_in ". '$T/$CASE/card.sh' '$d' '$ST/cards.jsonl'" ) & p=$!
  # Poll: watch reads the CPU from the real process table (ps, whole seconds on Linux), which no stand-in can move.
  wait_until '[ -n "$(jq -r ".treeCpuAt | strings" "'"$d"'/c1-1.live" 2>/dev/null)" ] && [ -s "'"$d"'/session" ]' "cat '$d/c1-1.live' '$T/$CASE/run.out'"
  l=$(jq -c '[(.treeCpuAt | strings | fromdate | . > 0), .cpuAt]' "$d/c1-1.live" 2>/dev/null)
  : > "$d/stop"; kill "$(cat "$d/session" 2>/dev/null)" 2>/dev/null; wait "$p" 2>/dev/null
  [ "$l" = '[true,null]' ] || fail "watch of a test step that prints nothing did not date the CPU use of a program under the card as treeCpuAt (not the sleeping command's cpuAt): $l"
}

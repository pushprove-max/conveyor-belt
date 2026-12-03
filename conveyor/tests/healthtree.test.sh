#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: `health` and the CPU use of the processes under a card's own process (the live record's treeCpuAt,
# watch()): a card whose step runs a program that works with no session and no new line (a test file) is not stuck;
# and a stuck card whose own process is alive (alive.pid), which retry refuses naming `conveyor.sh shut <card>`.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/revive.sh"

# Issue 2585: health listed a card as stuck while its own process was alive (its session idle, no CPU), and nothing
# named the step that ends it: retry refused it as any card whose process runs, naming `shut <issue>`. Here #7's card
# began its build long ago and its live record names its session, a process apart from the card's own, with no CPU use
# read; the card's own process (a stand-in) is alive. Its stuck entry has alive.pid, the card's own process and never
# the session's. retry 7 refuses it naming `conveyor.sh shut <card>`, and after that shut the same retry takes it. That
# retry reads health with no GitHub: no `gh auth status` is asked (a refusal waited on GitHub). With a CPU use read just
# now, health does not list it, and retry refuses it as before (the bug's text). In its filing step shut leaves it open
# (shutends()): its alive.shut is false and retry names no shut, of the card or of the issue, but the step it waits for. Each retry asks health of the real records:
# what the case checks is that they agree.
t_stuckalive() {
  local p s out rc c=c20260101T000000-t-7 v=$T/$CASE/cards/c20260101T000000-t-7.live
  setup "[$(issue 7 2026-01-01)]"
  sleep 600 & p=$! # sleep: the card's own process, alive and idle until shut ends it
  sleep 600 & s=$! # sleep: the card's session, a process apart from the card's own
  gonecard $c 7 $p "$(p_started $p)"; wtchange $c
  jq -cn --argjson s "$s" '{step: "build", at: "2026-01-01T00:00:00Z", last: null, turns: 0, pid: $s, cpuAt: (now | todate)}' > "$v"
  out=$(loop retry 7 2>&1); rc=$?
  [ $rc != 0 ] && tail -n 1 <<<"$out" | grep -qF 'issue #7 has a card that is still open, its process running; nothing changed. To stop it, run `conveyor.sh shut 7` first' \
    || { kill $p $s; fail "retry of #7, which health does not list (CPU used just now), was not refused as before: $out"; }
  jq -c '.cpuAt = null' "$v" > "$v.new" && mv "$v.new" "$v"
  jq -cn --arg c $c '{card: $c, issue: 7, time: "2026-01-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", step: "start", of: "file"}' >> "$ST/cards.jsonl"
  out=$(loop health | jq -c '.stuck | map([.card, .alive])')
  [ "$out" = "[[\"$c\",{\"pid\":$p,\"shut\":false}]]" ] || { kill $p $s; fail "a stuck card in its filing step, which shut leaves open, has no alive.shut false: $out"; }
  out=$(loop retry 7 2>&1); rc=$?
  # Bug: retry fell back to "run `conveyor.sh shut 7`", a shut that leaves the filing card open as `shut <card>` does.
  [ $rc != 0 ] && ! grep -qF 'conveyor.sh shut' <<<"$out" \
    && tail -n 1 <<<"$out" | grep -qF "issue #7 has a card that is still open, card $c, its process running in its file step, which shut leaves to finish; nothing changed: retry once it has ended" \
    || { kill $p $s; fail "retry 7 of #7, its card $c in its filing step, named a shut (which leaves it open) or not the step that keeps it: $out"; }
  jq -cn --arg c $c '{card: $c, issue: 7, time: "2026-01-01T00:00:00Z", tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", step: "start", of: "build"}' >> "$ST/cards.jsonl"
  out=$(loop health | jq -c '.stuck | map([.card, .process, .alive])')
  [ "$out" = "[[\"$c\",\"idle\",{\"pid\":$p,\"shut\":true}]]" ] || { kill $p $s; fail "a stuck card whose own process $p (session $s) is alive has no alive.pid $p in its entry: $out"; }
  echo ': > "$STUB/auth-asked"' > "$STUB/status-cmd"
  out=$(loop retry 7 2>&1); rc=$?
  [ $rc != 0 ] && tail -n 1 <<<"$out" | grep -qF "issue #7 has a card that health lists as stuck, card $c, its own process $p alive; nothing changed. To end it, run \`conveyor.sh shut $c\`, then retry" \
    && kill -0 $p && [ "$(st "select(.card == \"$c\") | .step" | tr '\n' ' ')" = "picked worktree start start start " ] \
    || { kill $p $s; fail "retry of the stuck #7 did not refuse it naming conveyor.sh shut $c, or changed it: $out"; }
  [ ! -e "$STUB/auth-asked" ] || { kill $p $s; fail "retry's refusal of the stuck #7 asked gh auth status: $out"; }
  rm -f "$STUB/status-cmd"
  out=$(loop shut $c 2>&1) || { kill $p $s; fail "shut $c failed: $out"; }
  ! kill -0 $p 2>/dev/null || { kill $p $s; fail "shut $c left its process $p alive: $out"; }
  kill $s; wait $p $s 2>/dev/null
  out=$(loop retry 7 2>&1) && grep -qF 'issue #7 can be picked again' <<<"$out" || fail "retry 7 after shut $c did not take the card: $out"
}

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

# Review of issue 2585: health's "busy" (a session card whose live record names no session pid, with treeCpuAt) ran on
# no record the engine writes. Only watch() writes treeCpuAt, always with the session's pid, and it removes that record
# when the try ends; the record of the wait after the model API refused the build (apitries()) had no treeCpuAt, so a
# stopped card in that wait was "none", not "busy". A real build session the API refuses once: the record of its wait
# keeps the treeCpuAt the try's watch read, and health on that record says "busy" at that time.
t_treecpuapi() {
  local p s w; setup '[]'; tune '.tunables.apiPause = 0.02'; fx_wt : b.txt one
  echo 1 > "$STUB/refuse"; mkfifo "$STUB/looked"
  # The refused try waits (the FIFO) until watch() has read the card's tree once, then ends as Claude Code ends one the
  # API refused; the next try builds.
  cat > "$STUB/build" <<'EOT'
# fixed limit: no check reads the time, it only ends a try that watch() never looked at, so the case fails, not hangs
[ "$(cat "$STUB/refuse")" -le 0 ] || { echo 0 > "$STUB/refuse"; timeout 30 cat "$STUB/looked" > /dev/null
  jq -cn '{type: "result", is_error: true, result: "Failed to authenticate. API Error: 403 Attention Required! | Cloudflare", usage: {input_tokens: 3, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 1}}'; exit 1; }
echo two >> a.txt
EOT
  # p_cpurose: the tree's CPU always rose (t_treecpuwatch reads it from the real process table), and its first call
  # lets the refused try end. The engine's sleep in apitries() keeps the live record of each wait first.
  # The build, as the card's own process runs it: its worktree line names this shell, whose tree watch() reads.
  local run='me=$BASHPID; jq -cn --argjson p "$me" --arg s "$(p_started "$me")" '"'"'{card: "c7", issue: 7, time: (now | todate), tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", step: "worktree", pid: $p, started: $s}'"'"' >> "$ST/cards.jsonl"
    LIVE=0.1; session "$FXWT" "Build the issue."; echo "rc=$?"'
  fx_in 'p_cpurose() { [ -e "$STUB/fed" ] || { : > "$STUB/fed"; : > "$STUB/looked"; }; echo 9; }
    sleep() { [ "${FUNCNAME[1]}" != apitries ] || cat "$FXWT.live" >> "$STUB/waits"; command sleep "$@"; }; '"$run" # sleep: the wait of the engine, passed on unchanged
  w=$(jq -c 'select(.action | strings | startswith("waiting: the model API refused"))' "$STUB/waits" 2>/dev/null)
  jq -e '(.pid | not) and (.treeCpuAt | strings | fromdate > 0)' <<<"$w" >/dev/null \
    || fail "the live record of the wait after a refused build has no treeCpuAt of the try (or names a pid): $w; $(cat "$T/$CASE/run.out")"
  # That record, as health reads it, of card c7 in its build, its own process stopped.
  printf '%s\n' "$w" > "$FXWT.live"; sleep 600 & p=$! # sleep: the card's own process, alive until the case ends it
  jq -cn --argjson p "$p" --arg s "$(p_started "$p")" '{card: "c7", issue: 7, time: (now | todate), tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""}
    | (. + {step: "picked", title: "t", created: "2026-01-01T00:00:00Z"}), (. + {step: "worktree", pid: $p, started: $s}), (. + {step: "start", of: "build"})' >> "$ST/cards.jsonl"
  kill -STOP "$p"; s=$(loop health | jq -c '.stuck | map([.card, .process, .cpuAt])'); kill -CONT "$p"; kill "$p"; wait "$p" 2>/dev/null
  [ "$s" = "$(jq -c '[["c7", "busy", .treeCpuAt]]' <<<"$w")" ] || fail "health on the engine's record of a refused build's wait does not say busy at its treeCpuAt: $s; record: $w"
}

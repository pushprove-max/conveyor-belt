#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: a loop takes up the cards whose process is gone (the machine or the loop stopped under them). (A serve
# loop that restarts on new code adopts the cards in flight: adopt.test.sh.)
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/revive.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/wait.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# The cards whose process was gone (run(): revive()). gonestop <pid>: it and every process under it, each stopped
# before the processes under it are looked for, so none starts another unseen; KILL then ends them all at once, as a
# power cut does.
gonestop() { local k; kill -STOP "$1" 2>/dev/null; echo "$1"; for k in $(pgrep -P "$1"); do gonestop "$k"; done; }

# The owner, 2026-11-14: a power cut left five cards open for good, each listed stuck, the restarted loop not picking
# them and `retry` refusing them ("has a card that is still open"); each was saved and given back by hand. Here #7's
# build is killed mid-session with the loop over it, as the machine stopping kills them, its change made and not
# staged: a tracked edit and a new file. Bugs: the next loop leaves the card open, blocks it without its change (or
# without the new file), or waits for someone to `retry` it. It blocks it with its change kept and picks #7 again from
# that work, with no one asked: the new card's session adds nothing, and the card lands with both files.
t_gonebuild() {
  local lp c1 c2 out
  setup "[$(issue 7 2026-01-01)]"; echo "$GO" > "$STUB/review.1"
  echo '[ -e "$STUB/built" ] || { echo two >> a.txt; echo new > u.txt; : > "$STUB/built"; exec sleep 600; }' > "$STUB/build" # sleep: a build the machine stops
  # No Zygote (ZYG_LOOP empty): the loop must be in this subshell's process tree for gonestop to stop it, where a
  # Zygote fork lives on and holds the loop's lock.
  # loop: only a real card killed mid-build leaves what revive() keeps: open record, kept patch
  ( ZYG_LOOP='' loop run > "$STUB/run1.out" 2>&1 ) & lp=$!
  wait_until '[ -e "$STUB/built" ]' || fail "#7's build did not start: $(cat "$STUB/run1.out")"
  # shellcheck disable=SC2046 # gonestop prints one pid a line
  kill -KILL $(gonestop $lp) 2>/dev/null; wait $lp 2>/dev/null
  c1=$(st 'select(.issue == 7 and .step == "picked") | .card')
  [ "$(st 'select(.issue == 7) | .step' | tail -n 1)" = start ] || fail "the killed card is not left open mid-build: $(st 'select(.issue == 7)')"
  out=$(loop run 2>&1) || fail "the next run exited non-zero: $out"
  grep -qF "card $c1 had an open record and its process was gone; it is blocked, its work kept, and issue #7 is given back" <<<"$out" \
    || fail "the run did not say it took up the card: $out"
  [ "$(jq -r --arg c "$c1" 'select(.card == $c and .step == "blocked") | [.reason, .kept, .retriedAt != null] | @tsv' "$ST/retried.jsonl")" \
    = "its process was gone: the machine or the loop stopped"$'\t'"kept/$c1"$'\t'true ] \
    || fail "the card was not blocked with its kept work and given back: $(jq -c --arg c "$c1" 'select(.card == $c)' "$ST/retried.jsonl" 2>&1) $(st 'select(.issue == 7)')"
  [ "$(git apply --numstat "$ST/kept/$c1/$c1.patch" | cut -f3 | sort | tr '\n' ' ')" = "a.txt u.txt " ] \
    || fail "the kept patch is not the worktree's change, its new file included: $(cat "$ST/kept/$c1/$c1.patch" 2>&1)"
  c2=$(st 'select(.issue == 7 and .step == "picked") | .card')
  [ -n "$c2" ] && [ "$c2" != "$c1" ] || fail "#7 was not picked again: $(st 'select(.issue == 7)')"
  [ "$(st 'select(.step == "worktree") | .reason')" = "resumed from the kept patch of card $c1: one session, then review" ] \
    || fail "the new card did not start from the kept work: $(st 'select(.step == "worktree")')"
  [ "$(st 'select(.step == "landed") | .card')" = "$c2" ] && [ "$(git -C "$R" show main:a.txt | tr '\n' ' ')$(git -C "$R" show main:u.txt)" = "one two new" ] \
    || fail "the new card did not land the kept work: $(st 'select(.issue == 7) | .step' | tr '\n' ' ') $(git -C "$R" show --stat main)"
}

# The same mid-test. The card has two test files, setup's a.test.sh and b.test.sh, each run alone through
# test.fileCommand: a.test.sh passes, and b.test.sh, on the first run only, hangs until the machine stops it. Bugs: the
# card picked again from the kept work runs a.test.sh again (what the cut run had passed is lost with its worktree), or
# is not told it passed. Its run is given `pass a.test.sh` and runs b.test.sh alone, as any run again after a run cut
# short does. The build is the same edit each time, so the change tested is the same. The stub reports only the file
# it is given: a run that reports a file it was not given is a wide run, and its card is blocked for that.
t_gonetest() {
  local lp c1 out h
  setup "[$(issue 7 2026-01-01)]"; echo "$GO" > "$STUB/review.1"; echo "$GO" > "$STUB/review.2"
  echo 'grep -qx two a.txt || echo two >> a.txt' > "$STUB/build"
  echo b > "$R/b.test.sh"; git -C "$R" add b.test.sh || fail "main's test file b.test.sh could not be staged"
  linkset '{"a.txt": ["a.test.sh", "b.test.sh"]}'
  # The card's files run side by side on free slots (lib/fileeach.sh): b.test.sh's first run waits, before anything
  # else, until the run has logged a.test.sh's pass, so the stop below finds a.test.sh passed, and the count n is not
  # raced, however many slots the run gets.
  wait_fn > "$STUB/test-cmd"; cat >> "$STUB/test-cmd" <<'EOF'
[ "$CONVEYOR_TEST_FILE" = a.test.sh ] || [ -e "$STUB/tested" ] || wait_poll grep -qsxF -- '-- ok a.test.sh' "$CONVEYOR_TEST_LOG/files"
n=$(( $(cat "$STUB/n" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$STUB/n"; cp "${CONVEYOR_TEST_RERUN:-/dev/null}" "$STUB/rerun.$n"
cp "${CONVEYOR_TEST_RERUN%.rerun}.keptat" "$STUB/keptat.$n" 2>/dev/null || :
echo "$n $CONVEYOR_TEST_FILE" >> "$STUB/ran"
[ "$CONVEYOR_TEST_FILE" = a.test.sh ] || [ -e "$STUB/tested" ] || { : > "$STUB/tested"; exec sleep 600; } # sleep: a test the machine stops
echo "ok $CONVEYOR_TEST_FILE"
EOF
  # No Zygote (ZYG_LOOP empty), as in t_gonebuild: gonestop stops only this subshell's process tree.
  # loop: only a real card killed mid-test leaves what revive() keeps: open record, kept patch, files its run passed
  ( ZYG_LOOP='' loop run > "$STUB/run1.out" 2>&1 ) & lp=$!
  # Stop it only once b.test.sh runs: then a.test.sh has passed and b.test.sh has not, the state the bugs lose.
  wait_until '[ -e "$STUB/tested" ]' || fail "#7's test run did not reach b.test.sh:$(cat "$STUB/run1.out")"
  # shellcheck disable=SC2046 # gonestop prints one pid a line
  kill -KILL $(gonestop $lp) 2>/dev/null; wait $lp 2>/dev/null
  [ "$(tr '\n' ' ' < "$STUB/ran")" = "1 a.test.sh 2 b.test.sh " ] || fail "the cut run did not run a.test.sh, then b.test.sh, each alone: $(cat "$STUB/ran")"
  c1=$(st 'select(.issue == 7 and .step == "picked") | .card')
  [ "$(st 'select(.issue == 7) | .of // .step' | tail -n 1)" = test ] || fail "the killed card is not left open mid-test: $(st 'select(.issue == 7)')"
  h=$(git -C "$R" rev-parse HEAD)
  # loop: only a whole run takes the revived card from its kept work through its test run, given the passes, to landing
  out=$(loop run 2>&1) || fail "the next run exited non-zero: $out"
  grep -qF "card $c1 had an open record and its process was gone; it is blocked, its work kept, and issue #7 is given back" <<<"$out" \
    || fail "the run did not say it took up the card: $out"
  [ "$(st 'select(.step == "worktree") | .reason')" = "resumed from the kept patch of card $c1: one session, then review" ] \
    || fail "the new card did not start from the kept work: $(st 'select(.step == "worktree")')"
  [ "$(grep $'^pass\t' "$STUB/rerun.3" | tr '\t\n' ':|')" = "pass:a.test.sh|" ] \
    || fail "the new card's run was not told what the cut run had passed: $(cat "$STUB/rerun.3" 2>&1)"
  # With the commit the cut run passed it on (gonewt(): testlist.sh keptadd()), for the line of a later reuse of the
  # pass (testcache.sh reusedrec()). Bug it catches: the cut run never reached keptadd(), so that line left a.test.sh out.
  [ "$(jq -c . "$STUB/keptat.3" 2>&1)" = "{\"a.test.sh\":[\"kept from the run at $h\"]}" ] \
    || fail "the new card's run, keeping a.test.sh from the cut run at $h, does not have its commit: $(cat "$STUB/keptat.3" 2>&1)"
  [ "$(sed '1,2d' "$STUB/ran" | tr '\n' ' ')" = "3 b.test.sh " ] || fail "the new card's run did not run b.test.sh alone: $(cat "$STUB/ran")"
  [ "$(st 'select(.step == "landed") | .issue')" = 7 ] \
    || fail "the new card did not land: $(st 'select(.issue == 7) | .step' | tr '\n' ' ') $(st 'select(.issue == 7 and .step == "blocked") | .reason')"
}

# A card of the loop's own whose process a signal ends mid-test, the loop still running. Bugs (#390: two cards ended
# with nothing anywhere saying why): its blocked line says only that it ended, or the machine or the loop stopped,
# with no step or signal, and its kept error output says nothing; its test run outlives it in a worktree that is gone.
# The run is a batch's, its own change set aside (<worktree>.bpatch) and another card's alone in its worktree, as a
# split does. Bug: the other card's change is kept as its work and its own is lost with its .bpatch.
t_killedtest() {
  local lp c tp r
  setup "[$(issue 7 2026-01-01)]"; echo "$GO" > "$STUB/review.1"; echo 'echo two >> a.txt' > "$STUB/build"
  # A turn a second, not the pack's 30 s: `turns 2` below waits out two of the loop's waits with the card running.
  tune '.tunables.poll = 1'
  echo 'git add -A && git diff --cached --binary --no-renames > "$PWD.bpatch" && git rev-parse HEAD > "$PWD.lent" && git reset -q --hard && echo eight > m.txt && git add -A
    echo $$ > "$STUB/testpid"; exec sleep 600' > "$STUB/test-cmd" # sleep: a test run under way when the card is killed
  watchturns; ( loop run > "$STUB/run.out" 2>&1 ) & lp=$!
  wait_until '[ -s "$STUB/testpid" ]' || fail "#7's test run did not start: $(cat "$STUB/run.out")"
  tp=$(cat "$STUB/testpid"); turns 2 # the loop has looked under the card since its test run began
  kill -TERM "$(st 'select(.issue == 7 and .step == "worktree") | .pid')"
  wait_until '[ "$(st "select(.issue == 7) | .step" | tail -n 1)" = blocked ]' || { kill -KILL "$tp"; fail "the killed card was not blocked: $(st 'select(.issue == 7)') $(cat "$STUB/run.out")"; }
  kill $lp 2>/dev/null; wait $lp 2>/dev/null
  ! kill -0 "$tp" 2>/dev/null || { kill -KILL "$tp"; fail "the killed card's test run ran on after it was blocked"; }
  c=$(st 'select(.issue == 7 and .step == "picked") | .card'); r=$(st 'select(.issue == 7 and .step == "blocked") | .reason')
  [[ $r =~ ^"its process ended without a result in its test step".*"; signal TERM killed it (exit status 143)"$ ]] || fail "the blocked line does not name the step and the signal: $r"
  grep -qxF "conveyor: card $c: $r" "$ST/kept/$c/$c.err" || fail "the kept error output does not say why: $(cat "$ST/kept/$c/$c.err" 2>&1)"
  [ "$(git apply --numstat "$ST/kept/$c/$c.patch" | cut -f3 | tr '\n' ' ')" = "a.txt " ] \
    || fail "the kept patch is not the card's own change: $(cat "$ST/kept/$c/$c.patch" 2>&1)"
}

# The same for a card whose shell stopped on an error (#390: `own: unbound variable`, exit 1, no signal), from
# cardgone() alone. Bugs: its line names no step, action or exit status; it names the action of an earlier step that
# the live file still holds; a card with no exit status written (an older loop's) is said to have one.
t_cardgone() {
  local CARDS=$T/$CASE/cards out
  mkdir -p "$CARDS"
  out=$( eval "$(sed -n '/^cardstep() {/,/^}/p;/^cardgone() {/,/^}/p' "$SRC/lib/run.sh")"; cg() { cardgone "$1" "$(cardstep "$1")"; }
    stdb() { printf '%s\n' '{"card":"c-7","step":"review"}' '{"card":"c-7","step":"start","of":"fix"}' '{"card":"c-8","step":"land"}'; }
    echo '{"step":"fix","action":"reading a.txt"}' > "$CARDS/c-7.live"; echo 1 > "$CARDS/c-7.exit"; cg c-7
    echo '{"step":"build","action":"reading b.txt"}' > "$CARDS/c-7.live"; rm "$CARDS/c-7.exit"; cg c-7 )
  [ "$out" = "its process ended without a result in its fix step (last action: reading a.txt); it exited with status 1
its process ended without a result in its fix step; its exit status is not known" ] || fail "cardgone said: $out"
}

# Bugs: the loop takes up a card whose process still runs (a card of another process: a land-branch, or a loop's that
# outlived it), or misses a card whose worktree is gone too. #7's process runs: its lines, its worktree and a new
# file there are left as they are, and its issue is not picked. #8's process is gone and so is its worktree: it is
# blocked with nothing kept, and its issue is picked again and built from the start.
t_gonealive() {
  local alive ended s out c w=c20260101T000000-t-7
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"; echo "$GO" > "$STUB/review.1"
  sleep 600 & alive=$!; sleep 0 & ended=$!; wait $ended # sleep: stand-ins for two cards' processes, one alive and one ended
  s=$(p_started $alive)
  gonecard $w 7 $alive "$s"; gonecard c20260101T000000-t-8 8 $ended "$s"
  git -C "$R" worktree add -q --detach "$T/$CASE/cards/$w" && echo mine > "$T/$CASE/cards/$w/u.txt" || fail "no worktree for #7"
  out=$(loop run 2>&1) || { kill $alive; fail "run exited non-zero: $out"; }
  kill $alive; wait $alive 2>/dev/null
  [ "$(st "select(.card == \"$w\") | .step" | tr '\n' ' ')" = "picked worktree start " ] && [ "$(cat "$T/$CASE/cards/$w/u.txt")" = mine ] \
    && [ -z "$(st "select(.issue == 7 and .card != \"$w\")")" ] && ! grep -qF "$w" <<<"$out" \
    || fail "the card whose process runs was touched or its issue picked: $(st 'select(.issue == 7)') $out"
  [ "$(jq -r 'select(.card == "c20260101T000000-t-8" and .step == "blocked") | [.reason, .kept] | @tsv' "$ST/retried.jsonl")" \
    = "its process was gone: the machine or the loop stopped"$'\t' ] || fail "#8 was not blocked with nothing kept and given back: $(st 'select(.issue == 8)')"
  c=$(st 'select(.issue == 8 and .step == "landed") | .card')
  [ -n "$c" ] && [ "$(st "select(.card == \"$c\" and .step == \"worktree\") | .reason")" = "" ] || fail "#8 was not built again from the start: $(st 'select(.issue == 8)') $out"
}

# Bug (#466): a card whose process is gone, with no loop running to block it, was open for good: `retry` refused it
# ("still open") and nothing on the owner's side freed it. retry ends it as a block does, its change kept, then gives
# the issue back, and the next card of #7 is built from that kept work.
t_retrygone() {
  local ended out c=c20260101T000000-t-7 c2
  setup "[$(issue 7 2026-01-01)]"; echo "$GO" > "$STUB/review.1"; echo : > "$STUB/build"
  sleep 0 & ended=$!; wait $ended # sleep: a stand-in for the card's process, ended
  gonecard $c 7 $ended "$(date)" review; wtchange $c
  out=$(loop retry 7 2>&1) || fail "retry of #7, its card's process gone, exited non-zero: $out"
  grep -qF "card $c was open with its process gone; it is blocked, its work kept" <<<"$out" && grep -qF 'issue #7 can be picked again' <<<"$out" \
    || fail "retry did not say it ended the card and gave #7 back: $out"
  [ "$(jq -r --arg c "$c" 'select(.card == $c and .step == "blocked") | [.reason, .kept] | @tsv' "$ST/retried.jsonl")" = "its process was gone: the machine or the loop stopped"$'\t'"kept/$c" ] \
    && [ "$(git apply --numstat "$ST/kept/$c/$c.patch" | cut -f3)" = a.txt ] || fail "the card was not blocked with its work kept: $(cat "$ST/retried.jsonl" 2>&1)"
  out=$(loop run 1 2>&1) || fail "the run after the retry exited non-zero: $out"
  c2=$(st 'select(.issue == 7 and .step == "picked") | .card')
  [ -n "$c2" ] && [ "$(st 'select(.step == "worktree") | .reason')" = "resumed from the kept patch of card $c: one session, then review" ] \
    && [ "$(st 'select(.step == "landed") | .card')" = "$c2" ] || fail "#7 was not picked again from the kept work: $(st 'select(.issue == 7) | .step' | tr '\n' ' ') $out"
}

# Bug (#466): retry and shut refused a card alive with no process of its step, as one with a session running. Here
# three cards' processes run (stand-ins): #7 is in its build with a live record (its session runs), #8 is past its
# build line with no live record and nothing written for longer than stuck and reviewPause, and #9 too, its issue
# closed. retry 7 still refuses #7 and leaves it as it is; retry 8 ends #8 and everything under it, blocks it naming
# its review step, with its work kept, and gives #8 back; shut 9 ends #9 too, its work kept, and closes the card as
# shut by the owner. retry 7 names shut, which stops a card whose process runs (#1030): `conveyor.sh shut <card>`, as
# health lists #7 as stuck, its own process alive (issue 2585).
t_retrystuck() {
  local p7 p8 p9 out c7=c20260101T000000-t-7 c8=c20260101T000000-t-8 c9=c20260101T000000-t-9 why
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"; tune '.tunables.stuck = 1 | .tunables.reviewPause = 0'
  sleep 600 & p7=$!; sleep 600 & p8=$!; sleep 600 & p9=$! # sleep: stand-ins for three cards' processes that run
  gonecard $c7 7 $p7 "$(p_started $p7)"; gonecard $c8 8 $p8 "$(p_started $p8)"; gonecard $c9 9 $p9 "$(p_started $p9)"
  jq -c 'if .step == "start" and (.card | endswith("-7") | not) then .step = "build" | del(.of) else . end' "$ST/cards.jsonl" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/cards.jsonl"
  wtchange $c7; wtchange $c8; wtchange $c9; echo '{"step":"build","at":"2026-01-01T00:00:00Z","last":null,"turns":0}' > "$T/$CASE/cards/$c7.live"
  touch -t 202601010000 "$T/$CASE/cards/$c8" "$T/$CASE/cards/$c9"
  out=$(loop retry 7 2>&1) && fail "retry took #7, whose session runs: $out"
  grep -qF "issue #7 has a card that health lists as stuck, card $c7, its own process $p7 alive; nothing changed. To end it, run \`conveyor.sh shut $c7\`, then retry" <<<"$out" && kill -0 $p7 && [ "$(st "select(.card == \"$c7\") | .step" | tr '\n' ' ')" = "picked worktree start " ] \
    && [ -d "$T/$CASE/cards/$c7" ] || fail "retry touched #7, whose session runs: $out $(st "select(.card == \"$c7\")")"
  out=$(loop retry 8 2>&1) || fail "retry of #8 exited non-zero: $out"
  why="review: no process of this step ran for 1s (the pack's stuck and reviewPause), so the engine stopped the card"
  ! kill -0 $p8 2>/dev/null && [ "$(jq -r --arg c "$c8" 'select(.card == $c and .step == "blocked") | [.reason, .kept] | @tsv' "$ST/retried.jsonl")" = "$why"$'\t'"kept/$c8" ] \
    && grep -qF 'issue #8 can be picked again' <<<"$out" || fail "retry did not end #8, block it naming its step with its work kept, and give it back: $out $(cat "$ST/retried.jsonl" 2>&1)"
  out=$(loop shut 9 2>&1) || fail "shut of #9 exited non-zero: $out"
  ! kill -0 $p9 2>/dev/null && [ "$(st "select(.card == \"$c9\") | [.step, .reason] | @tsv" | tail -n 2)" = $'blocked\tshut by the owner\nclosed\tshut by the owner' ] \
    && [ -s "$ST/kept/$c9/$c9.patch" ] || fail "shut did not end #9, block it with its work kept, and close it: $out $(st "select(.card == \"$c9\")")"
  kill $p7; wait $p7 $p8 $p9 2>/dev/null; return 0
}

# Bug: retry's refusal of an open card named no process, so the owner could not tell which pid to look at or what ran
# under it. Here #7's card process runs a child `sleep 600`: `retry 7 --fresh` refuses it naming the card's pid (its
# worktree line) and each process under it, a line each: the child, its command line (over 120 characters) cut to 120,
# and the grandchild `sleep 600`. Bugs: a process under the child left out; a command line not cut. The reason is the
# last line, the one the Board shows (dashboard_server_handler.py): bug, the Board showed a process line in its place.
# #8's card runs its split judge, before any worktree line (splitpid(), lib/slices.sh): bug, its pid was not named.
t_retryopenprocs() {
  local p k g p8 a out out8 rc rc8 c=c20260101T000000-t-7 c8=c20260101T000000-t-8 pad
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"; mkfifo "$T/$CASE/kid" "$T/$CASE/grand" || fail "the case's fifos were not made"
  pad=$(printf 'x%.0s' {1..150})
  # A stand-in card process, a child with a long command line under it, and a grandchild under that; the fifos say their pids.
  bash -c 'bash -c "sleep 600 & echo \$! > \"\$1\"; wait" _ "$2" "$3" & echo $! > "$1"; wait' _ "$T/$CASE/kid" "$T/$CASE/grand" "$pad" & p=$! # sleep: the grandchild that runs
  read -r k < "$T/$CASE/kid"; read -r g < "$T/$CASE/grand"; a=$(ps -ww -o args= -p "$k")
  sleep 600 & p8=$! # sleep: a stand-in for #8's split judge that runs
  gonecard $c 7 $p "$(p_started $p)"; wtchange $c; echo '{"step":"build","at":"2026-01-01T00:00:00Z","last":null,"turns":0}' > "$T/$CASE/cards/$c.live"
  jq -cn --arg c "$c8" --argjson p "$p8" --arg s "$(p_started $p8)" '{card:$c,issue:8,time:"2026-01-01T00:00:00Z",tokens:{claude:0,codex:0},result:"ok",sha:"",reason:""}
    | (. + {step:"picked"}), (. + {step:"start",of:"split",pid:$p,started:$s})' >> "$ST/cards.jsonl"
  out=$(loop retry 7 --fresh 2>&1); rc=$?; out8=$(loop retry 8 --fresh 2>&1); rc8=$?
  kill $g $k $p $p8 2>/dev/null; wait $p $p8 2>/dev/null
  [ $rc != 0 ] && tail -n 1 <<<"$out" | grep -qF 'issue #7 has a card that health lists as stuck' || fail "retry --fresh of the open #7 was not refused with its reason last: $out"
  [ ${#a} -gt 120 ] || fail "the child's command line is not over 120 characters, so the cut is not tested: $a"
  local want="  pid $g: sleep 600" # sleep: the grandchild's command line the refusal must name, no wait
  grep -qxF "card $c: pid $p" <<<"$out" && grep -qxF "  pid $k: ${a:0:120}" <<<"$out" && grep -qxF "$want" <<<"$out" \
    || fail "the refusal did not name the card's pid $p, its child $k cut to 120 characters and its grandchild '$want': $out"
  [ "$(st "select(.card == \"$c\") | .step" | tail -n 1)" = start ] || fail "the refused retry changed the card: $(st "select(.card == \"$c\")")"
  [ $rc8 != 0 ] && grep -qxF "card $c8: pid $p8" <<<"$out8" || fail "the refusal of #8 did not name its split judge's pid $p8: $out8"
}

# The same mid-batch: a card testing a batch holds the batch's changes in its worktree (batch(), rebatch()), its own
# only in <worktree>.bpatch. #7 is stopped running #8's change alone (its own change taken out, as a split does).
# Bug: its worktree is kept as it stands, #8's change saved as #7's work and #7's own lost with its .bpatch. Its own
# change, the new file too, is put back and kept, none of #8's, and #7 lands it.
t_gonebatch() {
  local ended out c=c20260101T000000-t-7 wt
  setup "[$(issue 7 2026-01-01)]"; echo "$GO" > "$STUB/review.1"; echo : > "$STUB/build"
  sleep 0 & ended=$!; wait $ended # sleep: a stand-in for the card's process, ended
  gonecard $c 7 $ended "$(date)" test
  wt=$T/$CASE/cards/$c
  git -C "$R" worktree add -q --detach "$wt" && echo two >> "$wt/a.txt" && echo new > "$wt/u.txt" && git -C "$wt" add -A \
    && git -C "$wt" diff --cached --binary --no-renames > "$wt.bpatch" && git -C "$wt" rev-parse HEAD > "$wt.lent" \
    && git -C "$wt" reset -q --hard && echo eight > "$wt/m.txt" && git -C "$wt" add -A || fail "no mid-batch worktree for #7"
  out=$(loop run 2>&1) || fail "the run exited non-zero: $out"
  grep -qF "card $c had an open record and its process was gone; it is blocked, its work kept, and issue #7 is given back" <<<"$out" \
    || fail "the run did not take up the card: $out"
  [ "$(git apply --numstat "$ST/kept/$c/$c.patch" | cut -f3 | sort | tr '\n' ' ')" = "a.txt u.txt " ] \
    || fail "the kept patch is not the card's own change: $(cat "$ST/kept/$c/$c.patch" 2>&1)"
  [ "$(st 'select(.step == "landed") | .issue')" = 7 ] && [ "$(git -C "$R" show main:a.txt | tr '\n' ' ')$(git -C "$R" show main:u.txt)" = "one two new" ] \
    && ! git -C "$R" cat-file -e main:m.txt 2>/dev/null || fail "#7 did not land its own change alone: $(st 'select(.issue == 7) | .step' | tr '\n' ' ') $(git -C "$R" show --stat main)"
}

# Bug (#1030): `shut <issue>` on a card in its build, its session running (a live record), printed nothing, exited 0
# and left it running; `shut <card id>` took only an issue-0 card's id. Here #7 and #8 are building (stand-ins for
# their processes). shut 7 and shut <#8's card id> each end the card's process, block it with its work kept, close it
# as shut by the owner and say so; no turn gives it back, as its issue is open, but `retry 7` does.
t_shutopen() {
  local p7 p8 out c7=c20260101T000000-t-7 c8=c20260101T000000-t-8 c9=c20260101T000000-t-9 c
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02), $(issue 9 2026-01-03)]"
  sleep 600 & p7=$!; sleep 600 & p8=$! # sleep: stand-ins for two cards' processes that run
  gonecard $c7 7 $p7 "$(p_started $p7)"; gonecard $c8 8 $p8 "$(p_started $p8)"; wtchange $c7; wtchange $c8
  for c in $c7 $c8; do echo '{"step":"build","at":"2026-01-01T00:00:00Z","last":null,"turns":0}' > "$T/$CASE/cards/$c.live"; done
  # #5 blocked before: the count the shuts must leave as it is, as a card shut by the owner is not counted. #9 blocked
  # before too, in the count: its shut writes only a closed line, so only that line can take it out (the blocked line
  # shutopen() writes for #7 and #8 takes each out first, so their closed lines change nothing in the count).
  jq -cn --arg c $c9 '{card:$c,issue:9,time:"2026-01-01T00:00:00Z",tokens:{claude:0,codex:0},result:"ok",sha:"",reason:""}
    | (. + {step:"picked"}), (. + {step:"blocked",result:"blocked",reason:"build: it failed"})' >> "$ST/cards.jsonl"
  jq -cn --arg c $c9 '[{card:"c20260101T000000-t-5",show:5},{card:$c,show:9}]' > "$ST/blockrun.json"
  out=$(loop shut 7 2>&1) || fail "shut 7 exited non-zero: $out"
  grep -qF "card $c7 was open in its build step (its process running, now ended); it is blocked, its work kept" <<<"$out" \
    && grep -qF "card $c7 was shut by the owner; the card is closed" <<<"$out" || fail "shut 7 did not say it stopped and closed the card: $out"
  # Bug (#2567): shut's own closed line, written where YES was not set, failed in blockstep(), so each shut of an open
  # card said the count could not be written, and that line was missed by the count.
  ! grep -qF 'could not be written' <<<"$out" || fail "shut 7 of an open card said the count was not written: $out"
  out=$(loop shut $c8 2>&1) || fail "shut $c8 exited non-zero: $out"
  grep -qF "card $c8 was shut by the owner" <<<"$out" || fail "shut $c8 did not say it closed the card: $out"
  ! grep -qF 'could not be written' <<<"$out" || fail "shut $c8 of an open card said the count was not written: $out"
  # Bug (#2567 review): a closed line of shut, where YES is not set, skipped in blockstep() with no warning, left the
  # count as it was; the blocked #9, shut, stayed in it and still counted toward the rule blockrun.
  out=$(loop shut 9 2>&1) || fail "shut 9 exited non-zero: $out"
  grep -qF "card $c9 was shut by the owner" <<<"$out" || fail "shut 9 did not say it closed the blocked card: $out"
  [ "$(jq -c 'map(.show)' "$ST/blockrun.json")" = '[5]' ] || fail "after shut of #7, #8 and the blocked #9, the count is not #5 alone: $(cat "$ST/blockrun.json" 2>&1)"
  for c in $c7 $c8; do
    [ "$(st "select(.card == \"$c\") | [.step, .reason] | @tsv" | tail -n 2)" = $'blocked\tshut by the owner\nclosed\tshut by the owner' ] \
      && [ "$(git apply --numstat "$ST/kept/$c/$c.patch" | cut -f3)" = a.txt ] || fail "$c was not blocked with its work kept and closed as shut: $(st "select(.card == \"$c\")")"
  done
  ! kill -0 $p7 2>/dev/null && ! kill -0 $p8 2>/dev/null || fail "shut left a card's process running"
  out=$(loop retry 7 2>&1) || fail "retry of #7, shut by the owner, exited non-zero: $out"
  grep -qF 'issue #7 can be picked again' <<<"$out" && [ -z "$(st "select(.card == \"$c7\")")" ] || fail "retry did not give the shut #7 back: $out"
  wait $p7 $p8 2>/dev/null; return 0
}

# Bug (R182): `shut 7` exited 0 when it could not end #7's card: gonewt() left it open (its batch change, the patch
# .bpatch, cannot be put back: apply --index refuses it), saying so on stdout, and shut took those words for a card it
# ended. It exits 1, and the card stays open.
t_shutleft() {
  local gone out rc c7=c20260101T000000-t-7
  setup "[$(issue 7 2026-01-01)]"
  sleep 0 & gone=$!; wait $gone # sleep: a stand-in for #7's process, ended
  gonecard $c7 7 $gone "$(date)"; wtchange $c7
  git -C "$T/$CASE/cards/$c7" rev-parse HEAD > "$T/$CASE/cards/$c7.lent" && echo 'not a patch' > "$T/$CASE/cards/$c7.bpatch"
  out=$(loop shut 7 2>&1); rc=$?
  [ "$rc" = 1 ] && grep -qF "card $c7 had an open record and its process was gone mid-batch, and its change could not be put back in its worktree; it is left open" <<<"$out" \
    || fail "shut 7, its card left open as its batch change could not be put back, exited $rc (not 1) or did not say so: $out"
  [ -z "$(st "select(.card == \"$c7\" and (.step == \"blocked\" or .step == \"closed\"))")" ] || fail "shut 7 ended the card it said was left open: $(st "select(.card == \"$c7\")")"
}

# Bug (#2557): `shut` of a card in its test step waited for good when git write-tree in its worktree never ended
# (gonewt()). Here a stub git on PATH sleeps on write-tree, for the card's own process and for shut. shut ends within
# 120 s, the card blocked with the reason that names git write-tree, its worktree and change still on disk, no patch kept.
# It waits gonewt()'s real 60 s limit: the bound the owner sees is what is checked, so no shorter limit stands in.
t_shuthungwt() {
  local p out rc g gs=$T/$CASE/gitstub c7=c20260101T000000-t-7 w
  setup "[$(issue 7 2026-01-01)]"; w=$T/$CASE/cards/$c7
  g=$(command -v git) && mkdir -p "$gs" || fail "no git to wrap"
  # Every git call is the real git but write-tree, which never ends.
  printf '#!/usr/bin/env bash\nfor a; do [ "$a" != write-tree ] || exec sleep 600; done\nexec %q "$@"\n' "$g" > "$gs/git" && chmod +x "$gs/git" # sleep: a git write-tree that hangs
  wtchange $c7; mkdir -p "$w.testlog" && : > "$w.test" || fail "no test output for $c7"
  PATH=$gs:$PATH git -C "$w" write-tree & p=$! # the card's process: its test step, hung in the stub's write-tree
  gonecard $c7 7 $p "$(p_started $p)" test
  # fixed limit: the issue's bound on shut, 120 s, is what this case checks
  out=$(PATH=$gs:$PATH CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards timeout 120 bash "$SRC/conveyor.sh" shut 7 2>&1); rc=$?
  [ "$rc" != 124 ] || fail "shut 7 did not end within 120 s, a git write-tree in the card's worktree hung: $out"
  grep -qF "git -C $w write-tree did not end in 60 s; it was stopped" <<<"$out" || fail "shut 7 (exit $rc) did not name the git command that hung: $out"
  [ "$(st "select(.card == \"$c7\" and .step == \"blocked\") | .reason")" = 'shut by the owner; git write-tree in its worktree did not end in 60 s, so its work stays in the worktree' ] \
    || fail "shut 7 (exit $rc) did not block $c7 with the reason that names the hung write-tree: $(st "select(.card == \"$c7\")") $out"
  grep -qx two "$w/a.txt" && [ ! -e "$ST/kept/$c7/$c7.patch" ] || fail "shut 7 took the worktree of $c7 away, or kept a patch from it: $(ls "$ST/kept/$c7" 2>&1) $out"
  ! kill -0 $p 2>/dev/null || fail "shut 7 left the card's process running"
  wait $p 2>/dev/null; return 0
}

# Bug (#2557 follow-up): t_shuthungwt hangs write-tree alone, so a gonewt() that put a mid-batch card's change back
# with a git reset or apply that never ended, or no longer set GONEHUNG to it (endcard() then reads a plain failure
# and leaves the card open), passed every test. gonewthung <reset|apply>: gonewt() of a card stopped mid-batch, a stub
# git on PATH hanging on that subcommand alone and WTGITWAIT 1 s, returns 3 with GONEHUNG set to it, names it on
# stderr, runs no git command after it and keeps the .lent and the .bpatch.
gonewthung() {
  local g gs=$T/$CASE/gitstub c=c20260101T000000-t-7 wt
  setup "[$(issue 7 2026-01-01)]"; wt=$T/$CASE/cards/$c
  g=$(command -v git) && mkdir -p "$gs" || fail "no git to wrap"
  # Every git call is the real git but the named subcommand, which never ends; each call's words go to calls, a line each.
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> %q\nfor a; do [ "$a" != %q ] || exec sleep 600; done\nexec %q "$@"\n' "$gs/calls" "$1" "$g" > "$gs/git" && chmod +x "$gs/git" # sleep: a git subcommand that hangs
  git -C "$R" worktree add -q --detach "$wt" && echo two >> "$wt/a.txt" && git -C "$wt" add -A \
    && git -C "$wt" diff --cached --binary --no-renames > "$wt.bpatch" && git -C "$wt" rev-parse HEAD > "$wt.lent" \
    && git -C "$wt" reset -q --hard && echo eight > "$wt/m.txt" && git -C "$wt" add -A || fail "no mid-batch worktree for #7"
  fx_in "PATH=$gs:\$PATH; WTGITWAIT=1; gonewt $c $wt test; echo \"rc=\$? hung=\$GONEHUNG\""
  grep -qx "rc=3 hung=$1" "$T/$CASE/run.out" \
    || fail "gonewt $c $wt test, git $1 hung: it did not return 3 with GONEHUNG=$1: $(cat "$T/$CASE/run.out")"
  grep -qF "git -C $wt $1 " "$T/$CASE/run.out" && grep -qF 'did not end in 1 s; it was stopped' "$T/$CASE/run.out" \
    || fail "gonewt $c $wt test, git $1 hung: it did not name the git command it stopped: $(cat "$T/$CASE/run.out")"
  [ -s "$wt.lent" ] && [ -s "$wt.bpatch" ] || fail "gonewt $c $wt test, git $1 hung: it removed the .lent or the .bpatch"
  # A hung reset runs no apply: the batch's m.txt stays and a.txt has not its change back.
  [ "$1" != reset ] || { [ -e "$wt/m.txt" ] && ! grep -qx two "$wt/a.txt"; } \
    || fail "gonewt $c $wt test, git reset hung: a git command ran after it: $(git -C "$wt" status --short)"
  # Bug: a git command that leaves the files as they were (write-tree) ran after the stopped one and was not seen above.
  [[ $(tail -n 1 "$gs/calls" 2>/dev/null) == "-C $wt $1 "* ]] \
    || fail "gonewt $c $wt test, git $1 hung: the last git call was not the hung $1, so a git command ran after it: $(cat "$gs/calls" 2>&1)"
  # Bug: gonewt() ran the hung reset or apply again after its timeout; the retry timed out too, so it still returned 3
  # and the last call still named $1, and the checks above passed.
  [ "$(grep -c "^-C $wt $1 " "$gs/calls" 2>/dev/null)" = 1 ] \
    || fail "gonewt $c $wt test, git $1 hung: it ran git $1 again after the timeout, not once: $(cat "$gs/calls" 2>&1)"
}
t_gonewtreset() { gonewthung reset; }
t_gonewtapply() { gonewthung apply; }

# Bug (#2557): endcard() waited for good on a killed process that did not leave. Here ps always shows #7's killed
# process still there (until 90 s, so a wait with no limit fails here, not in the file's time limit). endcard() names it
# on stderr after 30 s and still blocks the card.
t_endcardwait() {
  local p c7=c20260101T000000-t-7
  setup "[$(issue 7 2026-01-01)]"
  sleep 600 & p=$! # sleep: a stand-in for #7's process, which runs
  gonecard $c7 7 $p "$(p_started $p)"; wtchange $c7
  fx_in "t0=\$EPOCHSECONDS; ps() { if [ \"\$*\" = '-o stat= -p $p' ]; then [ \$((EPOCHSECONDS - t0)) -lt 90 ] && echo S; else command ps \"\$@\"; fi; }; endcard $c7 7 $p build \"\$OWNSHUT\"; echo \"rc \$? after \$((EPOCHSECONDS - t0)) s\""
  grep -qF "card $c7: process $p was still there 30 s after it was killed; the card is ended all the same" "$T/$CASE/run.out" \
    && grep -qE '^rc 0 after (29|3[0-9]) s$' "$T/$CASE/run.out" || fail "endcard on $c7, its killed process $p always shown by ps, did not end after 30 s naming it: $(cat "$T/$CASE/run.out")"
  [ "$(st "select(.card == \"$c7\") | .step" | tail -n 1)" = blocked ] || fail "endcard did not block $c7 once its wait ended: $(st "select(.card == \"$c7\")")"
  wait $p 2>/dev/null; return 0
}

# Bug (#1030): the command `shut 7` knew its own stop only by the reason of the card's blocked line. When the loop
# blocked #7 first, with its own reason, as shut stopped its process, the card closed as "closed by hand while it was
# blocked", not as shut by the owner, and a turn gave the open #7 back. Here the loop's blocked line is written as shut
# stops the process, before shut looks whether the card is ended: shut must close it as its own stop, by its card id.
t_shutfirst() {
  local p7 out c7=c20260101T000000-t-7 real
  setup "[$(issue 7 2026-01-01)]"; real=$(command -v pgrep) || fail "no pgrep"
  sleep 600 & p7=$! # sleep: a stand-in for #7's process, running
  gonecard $c7 7 $p7 "$(p_started $p7)"; wtchange $c7
  # A pgrep on PATH: freeze() asks it for the stopped process's children, the one point between shut's stop of the
  # process and its look at the card's lines, so the loop's blocked line lands there every time.
  jq -cn --arg c "$c7" '{card:$c,issue:7,step:"blocked",time:"2026-01-01T00:00:01Z",tokens:{claude:0,codex:0},result:"blocked",sha:"",reason:"build: the card process ended"}' > "$T/$CASE/loopblock.json"
  printf '#!/usr/bin/env bash\n[ "$*" != "-P %s" ] || [ -e %q ] || { touch %q; cat %q >> %q; }\nexec %q "$@"\n' \
    "$p7" "$T/$CASE/loopblock.done" "$T/$CASE/loopblock.done" "$T/$CASE/loopblock.json" "$ST/cards.jsonl" "$real" > "$STUB/pgrep" && chmod +x "$STUB/pgrep"
  out=$(loop shut 7 2>&1) || fail "shut 7 exited non-zero: $out"
  [ -e "$T/$CASE/loopblock.done" ] || fail "the loop's blocked line was not written while shut stopped the card: $out"
  [ "$(st "select(.card == \"$c7\") | [.step, .reason] | @tsv" | tail -n 2)" = $'blocked\tbuild: the card process ended\nclosed\tshut by the owner' ] \
    && grep -qF "card $c7 was shut by the owner" <<<"$out" || fail "#7, blocked by the loop as shut stopped it, did not close as shut by the owner: $out $(st "select(.card == \"$c7\")")"
  wait $p7 2>/dev/null; return 0
}

# Bug (#1030): `retry --fresh` refused a card whose process a signal stopped (ps state T), as one still running, and
# no command freed it. #7's process is stopped mid-build, its session's live record still there; #8's is gone. retry
# 7 --fresh ends #7's stopped process, blocks it with its work kept, then gives #7 back with its work dropped, and
# retry 8 --fresh does the same for #8, held, and releases its hold.
t_retrystopped() {
  local p7 gone out c7=c20260101T000000-t-7 c8=c20260101T000000-t-8
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"
  sleep 600 & p7=$!; kill -STOP $p7 # sleep: a stand-in for #7's process, stopped by a signal
  sleep 0 & gone=$!; wait $gone # sleep: a stand-in for #8's process, ended
  gonecard $c7 7 $p7 "$(p_started $p7)"; gonecard $c8 8 $gone "$(date)"; wtchange $c7; wtchange $c8
  echo '{"step":"build","at":"2026-01-01T00:00:00Z","last":null,"turns":0}' > "$T/$CASE/cards/$c7.live"
  out=$(loop retry 7 --fresh 2>&1) || fail "retry 7 --fresh, its card's process stopped, exited non-zero: $out"
  grep -qF "card $c7 was open with its process stopped; it is blocked, its work kept" <<<"$out" && grep -qF 'issue #7 can be picked again' <<<"$out" \
    && ! kill -0 $p7 2>/dev/null && [ "$(jq -r --arg c "$c7" 'select(.card == $c and .step == "blocked") | .reason' "$ST/retried.jsonl")" = "build: its process was stopped by a signal, so the engine ended the card" ] \
    || fail "retry did not end the stopped #7 and give it back: $out $(cat "$ST/retried.jsonl" 2>&1)"
  # #8 is held too: --fresh ends retry() early, and a hold it left would keep #8 off the belt while retry said it
  # can be picked (#1032). The owner's retry is the release.
  loop control hold 8 > /dev/null || fail "the hold of #8"
  out=$(loop retry 8 --fresh 2>&1) || fail "retry 8 --fresh, its card's process gone, exited non-zero: $out"
  grep -qF "card $c8 was open with its process gone" <<<"$out" && grep -qF 'issue #8 can be picked again' <<<"$out" || fail "retry did not give the gone #8 back: $out"
  [ "$(jq -c .held "$ST/control.json")" = '[]' ] && grep -qF 'issue #8 was held; it is released, so the loop picks it again' <<<"$out" \
    || fail "retry --fresh left the held #8 held, or did not say it released it: $(jq -c .held "$ST/control.json"); $out"
  [ ! -e "$ST/kept/$c7" ] && [ ! -e "$ST/kept/$c8" ] && ls "$ST"/kept-dropped/*-7/"$c7"/"$c7".patch "$ST"/kept-dropped/*-8/"$c8"/"$c8".patch >/dev/null 2>&1 \
    || fail "--fresh did not move the kept work aside: $(ls -R "$ST/kept-dropped" 2>&1)"
  wait $p7 2>/dev/null; return 0
}

# Bug (#1457, R25): the loop gave back the issue of a card the owner shut. shut killed the card's process (here a
# land-branch card's, which no loop runs as its own) and only then blocked it; in that gap the loop's revive() found
# the process gone, blocked the card itself and gave #7 back (retry), so shut's close no longer held the issue. Here
# revive() runs in that gap, at shut's first look whether the card ended, after the kill (stdb is wrapped for it).
# It leaves the card to shut: no line of #7 is given back, and the card closes as shut by the owner, its work kept.
t_shutrevive() {
  local p7 c7=c20260101T000000-t-7
  setup "[$(issue 7 2026-01-01)]"
  sleep 600 & p7=$! # sleep: a stand-in for the land-branch card's process, running
  gonecard $c7 7 $p7 "$(p_started $p7)" review; wtchange $c7
  jq -c 'if .step == "picked" then . + {branch: "hand/seven"} else . end' "$ST/cards.jsonl" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/cards.jsonl"
  fx_in 'eval "$(declare -f stdb | sed "1s/^stdb /stdb0 /")"
    stdb() { [ "$1 $2" != "ask ended" ] || [ -n "${revived:-}" ] || { revived=1; revive "" > "$STUB/revive.out" 2>&1; }; stdb0 "$@"; }
    set -- shut 7; . "$HERE/commands/shut.sh"'
  [ "$RC" = 0 ] && [ -e "$STUB/revive.out" ] || fail "shut 7 exited $RC, or revive() did not run between its kill and its block: $(cat "$T/$CASE/run.out")"
  [ -z "$(jq -c 'select(.issue == 7)' "$ST/retried.jsonl" 2>/dev/null)" ] \
    || fail "shut 7, revive() run after its kill: #7 was given back, to be picked again: $(cat "$STUB/revive.out") $(cat "$ST/retried.jsonl")"
  [ "$(st "select(.card == \"$c7\") | [.step, .reason] | @tsv" | paste -sd,)" = $'picked\t,worktree\t,start\t,blocked\tshut by the owner,closed\tshut by the owner' ] \
    && [ -s "$ST/kept/$c7/$c7.patch" ] || fail "shut 7, revive() run after its kill: $c7 did not close as shut by the owner, its work kept: $(st "select(.card == \"$c7\")")"
  wait $p7 2>/dev/null; return 0
}

# Bug (#1457, R112): retry or shut and the loop could block the same card at once. Each block() staged the worktree;
# the first removed it while the second still ran, so the second wrote a second blocked line, or found no worktree to
# write its patch from and removed the patch the first had kept. Two block() calls of #7's card run side by side, each
# held at its comment on the issue: one blocked line is written, and kept/<card>.patch is there and applies to main.
t_blocktwice() {
  local c=c20260101T000000-t-7
  setup "[$(issue 7 2026-01-01)]"
  gonecard $c 7 1 "$(date)"; wtchange $c
  echo 'sleep 1' > "$STUB/comment-cmd" # sleep: holds the first block() at its comment, so the second runs beside it
  fx_in "( block $c 7 \"\$CARDS/$c\" first ) & ( block $c 7 \"\$CARDS/$c\" second ) & wait"
  [ "$(st "select(.card == \"$c\" and .step == \"blocked\") | .reason" | wc -l)" = 1 ] \
    || fail "two block() calls of $c side by side did not write one blocked line: $(st "select(.card == \"$c\") | [.step, .reason, .kept] | @tsv") $(cat "$T/$CASE/run.out")"
  git -C "$R" apply --check "$ST/kept/$c/$c.patch" && [ ! -e "$T/$CASE/cards/$c.block" ] \
    || fail "two block() calls of $c side by side: its kept patch is gone or does not apply, or its lock file was left: $(ls -a "$ST/kept/$c" "$T/$CASE/cards" 2>&1)"
}

# Bug (#1473): `retry` takes no card lock, so it could move a card's lines out (moveout()) after one block() wrote its
# blocked line and before a second block(), waiting on the lock, read them. That block() found no line of the card and
# wrote a new blocked line of the old card into the records retry had just cleared. Here the three run in that order:
# the second block() leaves the card (exit 2), no line of it is back in the records, and the kept patch stays.
t_blockretried() {
  local c=c20260101T000000-t-7
  setup "[$(issue 7 2026-01-01)]"
  gonecard $c 7 1 "$(date)"; wtchange $c
  fx_in "block $c 7 \"\$CARDS/$c\" first && moveout '.card == \$n' --arg n $c && { block $c 7 \"\$CARDS/$c\" second; echo \"second: \$?\"; }"
  [ "$RC" = 0 ] && grep -qx 'second: 2' "$T/$CASE/run.out" \
    || fail "block, moveout, block of $c: the second block() did not leave the card (exit 2): $RC $(cat "$T/$CASE/run.out")"
  [ -z "$(st "select(.card == \"$c\")")" ] && git -C "$R" apply --check "$ST/kept/$c/$c.patch" \
    || fail "block, moveout, block of $c: a line of the retried card is back in the records, or its kept patch is gone: $(st "select(.card == \"$c\") | [.step, .reason] | @tsv") $(ls -a "$ST/kept/$c" 2>&1)"
}

# Bug (#1475): the loop and `retry` each ran gonewt() and then block() on the same card stopped mid-batch, gonewt()
# outside any lock. One block() read the worktree between the other's reset and its apply, saw no change, and
# removed the worktree and the .bpatch: the card was blocked with its own change lost. gonetwice <first> <second>
# [<commands run first>]: #7 is stopped running #8's change (as in t_gonebatch), and two real callers of gonewt() and
# block() (the loop's turnended() or revive(), `retry`'s unstick() and endcard()) end it side by side. The first is held
# before its reset until the second's block() is about to read the worktree; that one is held there until the reset,
# so it reads between the reset and the apply; the apply is held until the second's block() has returned. Each wait is
# 2 s at most. One blocked line is written, and its kept patch is #7's own change. A first caller that stops putting
# the change back (gonewt()) before block() is not held, so its block() keeps the batch's change and the case fails;
# each caller is the first of one case.
gonetwice() {
  local c=c20260101T000000-t-7 wt
  setup "[$(issue 7 2026-01-01)]"
  gonecard $c 7 1 "$(date)" test
  wt=$T/$CASE/cards/$c
  git -C "$R" worktree add -q --detach "$wt" && echo two >> "$wt/a.txt" && echo new > "$wt/u.txt" && git -C "$wt" add -A \
    && git -C "$wt" diff --cached --binary --no-renames > "$wt.bpatch" && git -C "$wt" rev-parse HEAD > "$wt.lent" \
    && git -C "$wt" reset -q --hard && echo eight > "$wt/m.txt" && git -C "$wt" add -A || fail "no mid-batch worktree for #7"
  # The batch's run, cut short, passed a.test.sh on the batch's change (batch(), tests()): its output and its log.
  mkdir -p "$wt.testlog" && printf '== a.test.sh\n-- ok a.test.sh\n' | tee "$wt.test" > "$wt.testlog/1.log" || fail "no batch test log for #7"
  # waitfor <mark> [<tries>]: polls for the other caller's mark, 2 s at most (or <tries> tenths); with the lock the first
  # caller never sees a-reads or a-done, so it waits those 2 s out and goes on. Its block() waits for the second's
  # gonewt() to return (a-gone, 30 s at most): that gonewt() then runs between its gonewt() and block(), with the
  # worktree and the batch's .testlog still there, where it found no .lent and kept the batch's passes. A first caller
  # that did not reset (no b-in: it skipped gonewt()) is not held, so its block() reads the batch's change first.
  # loopturn <card> <issue>: the loop's turn (turnended()) finds the card's process (a stand-in, ended) gone with
  # no closing line.
  fx_in "${3:-}"'
    waitfor() { local i=0; while [ ! -e "$1" ] && [ $((i += 1)) -le "${2:-20}" ]; do sleep 0.1; done; }
    loopturn() { local d now=""; : & d=$!; wait $d; local -A mine=([$d]="$1 $2") took=() ranon=() kids=(); turnended; }
    eval "realblock() $(declare -f block | tail -n +2)"; eval "realgonewt() $(declare -f gonewt | tail -n +2)"; eval "realgonegit() $(declare -f gonegit | tail -n +2)"
    # Each caller marks its gonewt() of the card (<who>-gonewt), then its block() after it (<who>-block).
    gonewt() { realgonewt "$@"; local r=$?; : > "$STUB/$who-gonewt"; return $r; }
    # gonewt() runs its git in the worktree through gonegit() (under timeout, which a git() function cannot wrap).
    ( who=one; gonegit() { case "$1 ${2-}" in
        "$wt reset") local r; : > "$STUB/b-in"; waitfor "$STUB/a-reads"; realgonegit "$@"; r=$?; : > "$STUB/b-reset"; return $r ;;
        "$wt apply") waitfor "$STUB/a-done"; realgonegit "$@" ;;
        *) realgonegit "$@" ;; esac; }
      block() { [ ! -e "$STUB/one-gonewt" ] || : > "$STUB/one-block"; [ ! -e "$STUB/b-in" ] || waitfor "$STUB/a-gone" 300; realblock "$@"; }
      '"$1"' ) &
    ( who=two; git() { [ "$1 ${2-} ${3-} ${4-}" != "-C $wt add -A" ] || { : > "$STUB/a-reads"; waitfor "$STUB/b-reset"; }; command git "$@"; }
      block() { [ ! -e "$STUB/two-gonewt" ] || : > "$STUB/two-block"; : > "$STUB/a-gone"; realblock "$@"; local r=$?; : > "$STUB/a-done"; return $r; }
      waitfor "$STUB/b-in"; '"$2"'; : > "$STUB/a-gone"; : > "$STUB/a-done" ) &
    wait'
  # Bug caught: a caller that skips recovery (no gonewt() or block() of the card, or block() before gonewt()) leaves
  # the other to end the card alone, and every check below still passes: each caller must run both, in that order.
  [ -e "$STUB/one-block" ] && [ -e "$STUB/two-block" ] \
    || fail "$1 and $2 side by side, $c stopped mid-batch: a caller did not run gonewt() and then block() of it: $(ls "$STUB") $(cat "$T/$CASE/run.out")"
  [ "$(st "select(.card == \"$c\" and .step == \"blocked\") | .reason" | wc -l)" = 1 ] \
    || fail "$1 and $2 side by side, $c stopped mid-batch: not one blocked line: $(st "select(.card == \"$c\") | [.step, .reason, .kept] | @tsv") $(cat "$T/$CASE/run.out")"
  [ "$(git apply --numstat "$ST/kept/$c/$c.patch" 2>/dev/null | cut -f3 | sort | tr '\n' ' ')" = "a.txt u.txt " ] \
    || fail "$1 and $2 side by side, $c stopped mid-batch with its own change in $c.bpatch: the kept patch is not its own change: $(cat "$ST/kept/$c/$c.patch" 2>&1) $(cat "$T/$CASE/run.out")"
  # Bug: the caller that waited found no .lent, read the batch's log as the card's own test run and kept its passes
  # under the card's own change, so the card picked again from its kept work skipped a.test.sh (resumeplan()).
  ! grep -q $'^pass\t' "$ST/kept/$c/$c.rerun" "$wt.rerun" 2>/dev/null \
    || fail "$1 and $2 side by side, $c stopped mid-batch with the batch's passing log in $c.testlog: the batch's passes were kept as the card's own: $(cat "$ST/kept/$c/$c.rerun" "$wt.rerun" 2>&1)"
  # Bug: gonewt() deleted the batch's .testlog, so block() had no test log to keep as the card's evidence.
  [ -s "$ST/kept/$c/$c.testlog/1.log" ] \
    || fail "$1 and $2 side by side, $c stopped mid-batch with the batch's log in $c.testlog: the log is not kept: $(ls -R "$ST/kept/$c" 2>&1)"
}
# The loop's turn is the first caller, retry the second.
t_gonetwice() {
  gonetwice 'loopturn $c 7' 'unstick 7'
}
# retry is the first caller, the loop's turn the second.
t_goneretry() {
  gonetwice 'unstick 7' 'loopturn $c 7'
}

# Bug: gonewt() could not make the folder batch in the batch's .testlog (the card volume full), so it deleted the
# .testlog, and block() had no test log to keep. Here mkdir of that folder fails, so the loop's start (revive()), the
# first caller, leaves .lent, and retry's gonewt() runs again before block() (gonetwice): the log is kept, and the
# batch's passes are not kept as the card's own (a second gonewt() that found no .lent read the log as its run).
t_gonenomark() {
  gonetwice 'revive ""' 'unstick 7' 'mkdir() { [ "${!#}" != "$CARDS/$c.testlog/batch" ] || return 1; command mkdir "$@"; }'
}

# Bug (#1457, R113): `retry` of a card whose process was gone killed nothing, so a session it had started, no longer
# under it, still worked in its worktree while block() staged it and took it away. Bugs too: retry ended a shell an
# operator had open in the worktree, which matched by its folder alone, and missed a test run on main's code in
# mainrun/<card>.unfixed (bugproof.sh), whose clean environment (cleanrun()) dropped the card's mark. #7's process
# (cardrun(), card() a stand-in) starts its session in its worktree and a test run in mainrun/<card>.unfixed through
# cleanrun(), as bugproof.sh does, then ends; both run on. The gh stub's comment hook, run by block() before it writes
# the blocked line, notes each still running then. retry 7 ends both first, and leaves the operator's shell.
t_retryleft() {
  local ended op k out c=c20260101T000000-t-7
  setup "[$(issue 7 2026-01-01)]"
  sleep 0 & ended=$!; wait $ended # sleep: a stand-in for the card's process record, ended
  gonecard $c 7 $ended "$(date)"; wtchange $c; mkdir -p "$T/$CASE/cards/mainrun/$c.unfixed"
  # The card's session and its test run on main's code, left running in its folders. cleanrun() starts its run in the
  # background and watches it, so the run's pid is known only once the run writes it: card() waits for that.
  fx_in 'card() { ( cd "$CARDS/$1" && exec sleep 600 ) & echo $! >> "$STUB/kids"; ( cleanrun "$CARDS/mainrun/$1.unfixed" "echo \$\$ > \"$STUB/run.pid\"; exec sleep 600" ) & wait_until "[ -s \"\$STUB/run.pid\" ]" && cat "$STUB/run.pid" >> "$STUB/kids"; }; cardrun '"$c"' 7' # sleep: the stand-ins run until the case kills them
  ( cd "$T/$CASE/cards/$c" && exec sleep 600 ) & op=$! # sleep: a stand-in for an operator's shell open in the worktree
  [ "$(wc -l < "$STUB/kids" 2>/dev/null)" = 2 ] || fail "the stand-in card did not start its two processes: $(cat "$T/$CASE/run.out")"
  printf '%s\n' 'for k in $(cat "$STUB/kids"); do ! ps -o stat= -p $k | grep -qv Z || echo $k >> "$STUB/kid-at-block"; done' > "$STUB/comment-cmd"
  out=$(loop retry 7 2>&1)
  ps -o stat= -p $op | grep -qv Z || fail "retry 7 ended the operator's shell open in $c's worktree: $out"
  for k in $(cat "$STUB/kids") $op; do kill $k 2>/dev/null; done
  [ ! -e "$STUB/kid-at-block" ] || fail "retry 7: a process $c started still ran when block() took its worktree (session $(sed -n 1p "$STUB/kids"), main run $(sed -n 2p "$STUB/kids")): $(cat "$STUB/kid-at-block") $out"
  [ "$(jq -r 'select(.step == "blocked") | .card' "$ST/retried.jsonl" 2>/dev/null)" = "$c" ] || fail "retry 7 did not block $c and give #7 back: $out"
  wait $op 2>/dev/null; return 0
}

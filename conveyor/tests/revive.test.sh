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
. "$(dirname "${BASH_SOURCE[0]}")/helpers/revivecase.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/loopstdb.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/wait.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# The owner, 2026-11-14: a power cut left five cards open for good, each listed stuck, the restarted loop not picking
# them and `retry` refusing them ("has a card that is still open"); each was saved and given back by hand. Here #7's
# card stopped mid-build, its process gone, its change made and not staged: a tracked edit and a new file. revive(),
# what the next loop runs first, is called on it with no loop: the loop's own run from a real kill, through the kept
# work, to the landing is t_gonetest's. Bugs: revive() leaves the card open, blocks it without its change (or without
# the new file), or waits for someone to `retry` it. It blocks it with its change kept, and the pick takes #7 again.
t_gonebuild() {
  local ended p c=c20260101T000000-t-7
  setup "[$(issue 7 2026-01-01)]"
  sleep 0 & ended=$!; wait $ended # sleep: a stand-in for the card's process, ended
  gonecard $c 7 $ended "$(date)"; wtchange $c; echo new > "$T/$CASE/cards/$c/u.txt"
  fx_in 'revive ""; rc=$?; drypick "$STUB/issues.json" "$ST" > "$T/$CASE/pick.out"; echo $? > "$T/$CASE/pick.rc"; exit "$rc"'
  grep -qF "card $c had an open record and its process was gone; it is blocked, its work kept, and issue #7 is given back" "$T/$CASE/run.out" \
    || fail "revive() did not say it took up the card (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(jq -r --arg c "$c" 'select(.card == $c and .step == "blocked") | [.reason, .kept, .retriedAt != null] | @tsv' "$ST/retried.jsonl")" \
    = "its process was gone: the machine or the loop stopped"$'\t'"kept/$c"$'\t'true ] \
    || fail "the card was not blocked with its kept work and given back: $(cat "$ST/retried.jsonl" 2>&1) $(st 'select(.issue == 7)')"
  [ "$(git apply --numstat "$ST/kept/$c/$c.patch" | cut -f3 | sort | tr '\n' ' ')" = "a.txt u.txt " ] \
    || fail "the kept patch is not the worktree's change, its new file included: $(cat "$ST/kept/$c/$c.patch" 2>&1)"
  [ "$(cat "$T/$CASE/pick.rc" 2>/dev/null)" = 0 ] && p=$(cat "$T/$CASE/pick.out") && [ "$p" = 7 ] || fail "#7 was not given back to the pick (pick: '$p')"
}
# Bug it catches: block() removed the worktree (tidy()) with its blocked line appended unsynced and its kept patch and
# base written with no sync, so a power cut could keep the removal and lose the line or the kept work. Each state
# database call and tidy() are noted in order: the patch, the base and the kept folder kept/<card> itself (its entry in
# kept/, keptsync()) are synced, then the blocked line is appended with sync, all before tidy().
t_gonesync() {
  local ended c=c20260101T000000-t-7
  setup "[$(issue 7 2026-01-01)]"
  sleep 0 & ended=$!; wait $ended # sleep: a stand-in for the card's process, ended
  gonecard $c 7 $ended "$(date)"; wtchange $c
  # shellcheck disable=SC2016 # expanded in the engine's shell (fx_in)
  fx_in 'eval "realstdb() $(declare -f stdb | sed 1d)"; eval "realtidy() $(declare -f tidy | sed 1d)"
    stdb() { local l; if [ "${1:-}" = append ]; then l=$(cat); echo "$*: $(jq -r .step <<<"$l" | paste -sd,)" >> "$STUB/calls"; printf "%s\n" "$l" | realstdb "$@"
      else { [ "${1:-}" != sync ] || echo "$*" >> "$STUB/calls"; }; realstdb "$@"; fi; }
    tidy() { echo tidy >> "$STUB/calls"; realtidy "$@"; }
    revive ""'
  [ "$(grep -E "^(sync |append cards( sync)?: blocked$|tidy$)" "$STUB/calls" | sed "s|$ST/||")" = "$(printf '%s\n' "sync kept/$c/$c.patch" "sync kept/$c/$c.base" "sync kept/$c" 'append cards sync: blocked' tidy)" ] \
    || fail "the kept patch, base and folder, then the blocked line, were not synced before the worktree went (exit $RC): $(cat "$STUB/calls" 2>&1) $(cat "$T/$CASE/run.out")"
}

# The same mid-test, the loop killed over the card as the machine stopping kills it. The card has two test files,
# setup's a.test.sh and b.test.sh, each run alone through test.fileCommand: a.test.sh passes, and b.test.sh, on the
# first run only, hangs until the machine stops it. Bugs: the next loop leaves the card open, or does not pick #7 again
# from its kept work (a tracked edit and a new file) and land both files, with no one asked; the card picked again runs
# a.test.sh again (what the cut run had passed is lost with its worktree), or is not told it passed. Its run is given
# `pass a.test.sh` and runs b.test.sh alone, as any run again after a run cut short does. Only the first build edits:
# the card picked again adds nothing, so both files land only from the kept work. The stub reports only the file it is
# given: a run that reports a file it was not given is a wide run, and its card is blocked for that.
t_gonetest() {
  local lp c1 out h
  setup "[$(issue 7 2026-01-01)]"; rv_nopush; echo "$GO" > "$STUB/review.1"; echo "$GO" > "$STUB/review.2"
  echo '[ -e "$STUB/built" ] || { echo two >> a.txt; echo new > u.txt; : > "$STUB/built"; }' > "$STUB/build"
  echo b > "$R/b.test.sh"; git -C "$R" add b.test.sh || fail "main's test file b.test.sh could not be staged"
  linkset '{"a.txt": ["a.test.sh", "b.test.sh"]}'
  # The card's files run side by side on free slots (lib/fileeach.sh): b.test.sh's first run waits, before anything
  # else, until the run has logged a.test.sh's pass, so the stop below finds a.test.sh passed, and the count n is not
  # raced, however many slots the run gets. That one poll stays: the engine writes the pass line after a.test.sh's stub
  # has ended, so no stub can signal it. b.test.sh's run wakes the case with ev_signal (lib.sh), its helpers copied in.
  { wait_fn; printf 'T=%q CASE=%q\n' "$T" "$CASE"; declare -f ev_pipe ev_signal; } > "$STUB/test-cmd"; cat >> "$STUB/test-cmd" <<'EOF'
[ "$CONVEYOR_TEST_FILE" = a.test.sh ] || [ -e "$STUB/tested" ] || wait_poll grep -qsxF -- '-- ok a.test.sh' "$CONVEYOR_TEST_LOG/files"
n=$(( $(cat "$STUB/n" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$STUB/n"; cp "${CONVEYOR_TEST_RERUN:-/dev/null}" "$STUB/rerun.$n"
cp "${CONVEYOR_TEST_RERUN%.rerun}.keptat" "$STUB/keptat.$n" 2>/dev/null || :
echo "$n $CONVEYOR_TEST_FILE" >> "$STUB/ran"
[ "$CONVEYOR_TEST_FILE" = a.test.sh ] || [ -e "$STUB/tested" ] || { : > "$STUB/tested"; ev_signal tested; exec sleep 600; } # sleep: a test the machine stops
echo "ok $CONVEYOR_TEST_FILE"
EOF
  # No Zygote (ZYG_LOOP empty): gonestop stops only this subshell's process tree, where a Zygote fork lives on and
  # holds the loop's lock.
  # loop: only a real card killed mid-test leaves what revive() keeps: open record, kept patch, files its run passed
  ( ZYG_LOOP='' loop run > "$STUB/run1.out" 2>&1 ) & lp=$!
  # Stop it only once b.test.sh runs: then a.test.sh has passed and b.test.sh has not, the state the bugs lose.
  ev_wait tested || fail "#7's test run did not reach b.test.sh:$(cat "$STUB/run1.out")"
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
    && [ "$(git apply --numstat "$ST/kept/$c1/$c1.patch" | cut -f3 | sort | tr '\n' ' ')" = "a.txt u.txt " ] \
    || fail "the new card did not start from the kept work, its new file included: $(st 'select(.step == "worktree")') $(cat "$ST/kept/$c1/$c1.patch" 2>&1)"
  [ "$(grep $'^pass\t' "$STUB/rerun.3" | tr '\t\n' ':|')" = "pass:a.test.sh|" ] \
    || fail "the new card's run was not told what the cut run had passed: $(cat "$STUB/rerun.3" 2>&1)"
  # With the commit the cut run passed it on (gonewt(): testlist.sh keptadd()), for the line of a later reuse of the
  # pass (testcache.sh reusedrec()). Bug it catches: the cut run never reached keptadd(), so that line left a.test.sh out.
  [ "$(jq -c . "$STUB/keptat.3" 2>&1)" = "{\"a.test.sh\":[\"kept from the run at $h\"]}" ] \
    || fail "the new card's run, keeping a.test.sh from the cut run at $h, does not have its commit: $(cat "$STUB/keptat.3" 2>&1)"
  [ "$(sed '1,2d' "$STUB/ran" | tr '\n' ' ')" = "3 b.test.sh " ] || fail "the new card's run did not run b.test.sh alone: $(cat "$STUB/ran")"
  [ "$(st 'select(.step == "landed") | .issue')" = 7 ] && [ "$(git -C "$R" show main:a.txt | tr '\n' ' ')$(git -C "$R" show main:u.txt)" = "one two new" ] \
    || fail "the new card did not land the kept work: $(st 'select(.issue == 7) | .step' | tr '\n' ' ') $(st 'select(.issue == 7 and .step == "blocked") | .reason')"
}

# A card of the loop's own whose process a signal ends mid-test, the loop still running. Bugs (#390: two cards ended
# with nothing anywhere saying why): its blocked line says only that it ended, or the machine or the loop stopped,
# with no step or signal, and its kept error output says nothing; its test run outlives it in a worktree that is gone.
# Bug it catches too: the kept patch is not the card's own change.
# Seeds a genuine kept-test-eligible prior card so #7 resumes at its Test step (skipping build and review, checked below).
t_killedtest() {
  local lp c tp r i ev c0=c20260101T000000-t-7
  setup "[$(issue 7 2026-01-01)]"; rv_nopush; echo ': > "$STUB/built"; exit 99' > "$STUB/build"
  rv_kepttest "$c0"
  # A turn a second, not the pack's 30 s. The test run, then each of two of the loop's waits (atturn, watchturns), wake
  # the case with ev_signal (lib.sh), its helpers copied in: the loop has looked under the card since its test run
  # began. The turn hook exits 1, so the loop keeps it for each turn: one set again after a run races the loop's rm.
  tune '.tunables.poll = 1'; ev=$(printf 'T=%q CASE=%q\n' "$T" "$CASE"; declare -f ev_pipe ev_signal)
  printf '%s\n' "$ev" 'echo $$ > "$STUB/testpid"; ev_signal testpid; exec sleep 600' > "$STUB/test-cmd" # sleep: a test run under way when the card is killed
  watchturns; ( loop run > "$STUB/run.out" 2>&1 ) & lp=$! # loop: the live loop must watch #7 across two turns and block it when killed mid-test
  ev_wait testpid || fail "#7's test run did not start: $(cat "$STUB/run.out")"
  tp=$(cat "$STUB/testpid"); atturn "$ev; ev_signal turn; exit 1"
  for i in 1 2; do ev_wait turn || { kill -KILL "$tp"; fail "the loop took no turn $i with #7's test running: $(cat "$STUB/run.out")"; }; done
  rm -f "$TURNS.at"; kill -TERM "$(st 'select(.issue == 7 and .step == "worktree") | .pid')"
  # The loop blocks the card it finds gone, then ends with nothing left to pick: its end is the event waited for.
  wait $lp 2>/dev/null
  [ "$(st 'select(.issue == 7) | .step' | tail -n 1)" = blocked ] || { kill -KILL "$tp"; fail "the killed card was not blocked: $(st 'select(.issue == 7)') $(cat "$STUB/run.out")"; }
  ! kill -0 "$tp" 2>/dev/null || { kill -KILL "$tp"; fail "the killed card's test run ran on after it was blocked"; }
  c=$(st 'select(.issue == 7 and .step == "picked") | .card'); r=$(st 'select(.issue == 7 and .step == "blocked") | .reason')
  [ ! -e "$STUB/built" ] && [ -z "$(st "select(.card == \"$c\" and (.step == \"build\" or .step == \"review\"))")" ] \
    && [ "$(st "select(.card == \"$c\" and .step == \"worktree\") | .reason")" = "starting at the tests from the kept patch of card $c0: no build and no review" ] \
    || fail "kept-test resume did not skip build and review for $c: $(st "select(.card == \"$c\")")"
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
# blocked with nothing kept, and its issue is picked again, built from the start and landed.
t_gonealive() {
  local alive ended s out c w=c20260101T000000-t-7
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02)]"; rv_nopush; echo "$GO" > "$STUB/review.1"
  sleep 600 & alive=$!; sleep 0 & ended=$!; wait $ended # sleep: stand-ins for two cards' processes, one alive and one ended
  s=$(p_started $alive)
  gonecard $w 7 $alive "$s"; gonecard c20260101T000000-t-8 8 $ended "$s"
  git -C "$R" worktree add -q --detach "$T/$CASE/cards/$w" && echo mine > "$T/$CASE/cards/$w/u.txt" || fail "no worktree for #7"
  # loop: only a whole run takes #8 from revive() through a build from the start to landing; its card ends the run's wait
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

# Bug (#3039): a restart stopped three cards; revive() blocked each with GONE, blockstep() counted the three, and the
# rule blockrun at 3 paused the picks until `control resume`. With the fix the count stays empty and the pick goes on.
t_gonenocount() {
  local ended p n
  setup "[$(issue 7 2026-01-01), $(issue 8 2026-01-02), $(issue 9 2026-01-03)]"
  sleep 0 & ended=$!; wait $ended # sleep: a stand-in for the cards' processes, ended
  for n in 7 8 9; do gonecard c20260101T000000-t-$n $n $ended "$(date)"; done
  # blocknow(), with the control record, is the pause pick() reads before it picks (lib/pick.sh).
  fx_in 'locked control rules blockrun=3 > /dev/null || exit 11
    revive ""
    blocknow "$(ctl)" > "$T/$CASE/blocknow.out" 2>&1; echo $? > "$T/$CASE/blocknow.rc"
    drypick "$STUB/issues.json" "$ST" > "$T/$CASE/pick.out"; echo $? > "$T/$CASE/pick.rc"'
  [ "$RC" != 11 ] || fail "rules blockrun=3 was refused: $(cat "$T/$CASE/run.out")"
  [ "$(jq -r 'select(.step == "blocked") | [.issue, .reason] | @tsv' "$ST/retried.jsonl" | sort)" \
    = "$(for n in 7 8 9; do printf '%s\t%s\n' $n "its process was gone: the machine or the loop stopped"; done)" ] \
    || fail "revive() did not block and give back the three cards: $(cat "$T/$CASE/run.out")"
  [ "$(jq -c . "$ST/blockrun.json" 2>&1)" = '[]' ] || fail "the three blocks of a restart were counted: $(cat "$ST/blockrun.json" 2>&1)"
  [ "$(cat "$T/$CASE/blocknow.rc" 2>/dev/null)" = 0 ] && [ ! -s "$T/$CASE/blocknow.out" ] || fail "the picks were paused after a restart: $(cat "$T/$CASE/blocknow.out" 2>&1)"
  [ "$(cat "$T/$CASE/pick.rc" 2>/dev/null)" = 0 ] && p=$(cat "$T/$CASE/pick.out") && [ "$p" = 7 ] || fail "#7 was not given back to the pick (pick: '$p')"
}

# Bug (#3039) bounds: a GONE block neither counts nor starts the count again, and a blocked line written where GONE is
# not set (a shell that never sourced lib/run.sh) still counts: an empty GONE that matched every reason would count no
# block, and one read bare would fail the line. Two blocks, one GONE block, then one block in a shell with GONE unset
# reach the rule blockrun at 3 and pause the picks.
t_gonerun() {
  setup "[$(issue 7 2026-01-01)]"
  fx_in 'locked control rules blockrun=3 > /dev/null || exit 11
    b() { append "$(line "c20260101T000000-t-$1" "$1" picked ok)" && append "$(line "c20260101T000000-t-$1" "$1" blocked blocked "$(jq -cn --arg r "$2" "{reason: \$r}")")"; }
    b 4 "build: it failed" && b 5 "build: it failed" && b 6 "$GONE" && ( unset GONE; b 8 "build: it failed" )
    brc=$?; blocknow "$(ctl)" > "$T/$CASE/blocknow.out" 2>&1; exit "$brc"'
  [ "$RC" != 11 ] || fail "rules blockrun=3 was refused: $(cat "$T/$CASE/run.out")"
  [ "$RC" = 0 ] && ! grep -qF 'could not be written' "$T/$CASE/run.out" || fail "a blocked line was not written or not counted (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(jq -c 'map(.show)' "$ST/blockrun.json" 2>&1)" = '[4,5,8]' ] || fail "the count is not #4, #5 and #8: $(cat "$ST/blockrun.json" 2>&1)"
  [ "$(cat "$T/$CASE/blocknow.out" 2>/dev/null)" = "3 cards in a row blocked: #4, #5, #8" ] || fail "three blocks in a row did not pause the picks: $(cat "$T/$CASE/blocknow.out" 2>&1)"
}

# Bug (#466): a card whose process is gone, with no loop running to block it, was open for good: `retry` refused it
# ("still open") and nothing on the owner's side freed it. retry ends it as a block does, its change kept, then gives
# the issue back, and the next card of #7, stopped in its review, is built from that kept work.
t_retrygone() {
  local ended out c=c20260101T000000-t-7 c2
  setup "[$(issue 7 2026-01-01)]"; rv_nopush; echo "$GO" > "$STUB/review.1"; echo : > "$STUB/build"
  sleep 0 & ended=$!; wait $ended # sleep: a stand-in for the card's process, ended
  gonecard $c 7 $ended "$(date)" review; wtchange $c
  out=$(loopstdb retry 7 2>&1) || fail "retry of #7, its card's process gone, exited non-zero: $out"
  grep -qF "card $c was open with its process gone; it is blocked, its work kept" <<<"$out" && grep -qF 'issue #7 can be picked again' <<<"$out" \
    || fail "retry did not say it ended the card and gave #7 back: $out"
  [ "$(jq -r --arg c "$c" 'select(.card == $c and .step == "blocked") | [.reason, .kept] | @tsv' "$ST/retried.jsonl")" = "its process was gone: the machine or the loop stopped"$'\t'"kept/$c" ] \
    && [ "$(git apply --numstat "$ST/kept/$c/$c.patch" | cut -f3)" = a.txt ] || fail "the card was not blocked with its work kept: $(cat "$ST/retried.jsonl" 2>&1)"
  # loop: only a whole run takes the card retry gave back from its kept patch through a session to landing
  out=$(loop run 1 2>&1) || fail "the run after the retry exited non-zero: $out"
  c2=$(st 'select(.issue == 7 and .step == "picked") | .card')
  [ -n "$c2" ] && [ "$(st 'select(.step == "worktree") | .reason')" = "resumed from the kept patch of card $c: one session, then review" ] \
    && [ "$(st 'select(.step == "landed") | .card')" = "$c2" ] && [ "$(git -C "$R" show main:a.txt | tr '\n' ' ')" = "one two " ] \
    || fail "#7 was not picked again from the kept work and landed with it: $(st 'select(.issue == 7) | .step' | tr '\n' ' ') $out"
}

# A sleeping host used to make a quiet build look abandoned on the first check after wake.
t_stuckcardsuspend() {
  local c=c20260101T000000-t-7
  setup "[$(issue 7 2026-01-01)]"
  gonecard "$c" 7 $$ "$(p_started $$)"
  mkdir -p "$T/$CASE/cards"
  fx_in 'c='"$c"'
    unset EPOCHSECONDS
    EPOCHSECONDS=$(stdb ask card "$c" | jq -rs "last.time | fromdate")
    STUCK=10 REVIEW_PAUSE=2
    export awake_clock=100 CONVEYOR_AWAKE_CMD="printenv awake_clock"
    stuckcard "$c" && exit 1
    ((EPOCHSECONDS += 3600))
    stuckcard "$c" && exit 2
    awake_clock=112
    stuckcard "$c" && exit 3
    awake_clock=113
    touch -d "@$((EPOCHSECONDS - 60))" "$CARDS/$c.out"
    stuckcard "$c" && exit 4
    awake_clock=126
    stuckcard "$c"'
  [ "$RC" = 0 ] && grep -qx "$$ build stuck" "$T/$CASE/run.out" \
    || fail "expected stuck only after 13 awake seconds (exit $RC): $(cat "$T/$CASE/run.out")"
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
  out=$(CONVEYOR_AWAKE_CMD='echo 102' loop retry 8 2>&1) || fail "retry of #8 exited non-zero: $out"
  [ ! -e "$T/$CASE/cards/$c8.awake" ] || fail "retry left the awake clock of $c8"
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
  [ $rc != 0 ] && grep -qF 'issue #7 has a card that health lists as stuck' <<<"$(tail -n 1 <<<"$out")" || fail "retry --fresh of the open #7 was not refused with its reason last: $out"
  [ ${#a} -gt 120 ] || fail "the child's command line is not over 120 characters, so the cut is not tested: $a"
  local want="  pid $g: sleep 600" # sleep: the grandchild's command line the refusal must name, no wait
  grep -qxF "card $c: pid $p" <<<"$out" && grep -qxF "  pid $k: ${a:0:120}" <<<"$out" && grep -qxF "$want" <<<"$out" \
    || fail "the refusal did not name the card's pid $p, its child $k cut to 120 characters and its grandchild '$want': $out"
  [ "$(st "select(.card == \"$c\") | .step" | tail -n 1)" = start ] || fail "the refused retry changed the card: $(st "select(.card == \"$c\")")"
  [ $rc8 != 0 ] && grep -qxF "card $c8: pid $p8" <<<"$out8" || fail "the refusal of #8 did not name its split judge's pid $p8: $out8"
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
  jq -cn --arg c "$c9" '{card:$c,issue:9,time:"2026-01-01T00:00:00Z",tokens:{claude:0,codex:0},sha:"",reason:""}
    | (. + {step:"picked",result:"ok"}), (. + {step:"blocked",result:"blocked",reason:"build: it failed"})' >> "$ST/cards.jsonl"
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
  out=$(loopstdb shut 9 2>&1) || fail "shut 9 exited non-zero: $out"
  grep -qF "card $c9 was shut by the owner" <<<"$out" || fail "shut 9 did not say it closed the blocked card: $out"
  [ "$(jq -c 'map(.show)' "$ST/blockrun.json")" = '[5]' ] || fail "after shut of #7, #8 and the blocked #9, the count is not #5 alone: $(cat "$ST/blockrun.json" 2>&1)"
  for c in $c7 $c8; do
    [ "$(st "select(.card == \"$c\") | [.step, .reason] | @tsv" | tail -n 2)" = $'blocked\tshut by the owner\nclosed\tshut by the owner' ] \
      && [ "$(git apply --numstat "$ST/kept/$c/$c.patch" | cut -f3)" = a.txt ] || fail "$c was not blocked with its work kept and closed as shut: $(st "select(.card == \"$c\")")"
  done
  ! kill -0 $p7 2>/dev/null && ! kill -0 $p8 2>/dev/null || fail "shut left a card's process running"
  out=$(loopstdb retry 7 2>&1) || fail "retry of #7, shut by the owner, exited non-zero: $out"
  grep -qF 'issue #7 can be picked again' <<<"$out" && [ -z "$(st "select(.card == \"$c7\")")" ] || fail "retry did not give the shut #7 back: $out"
  wait $p7 $p8 2>/dev/null; return 0
}

# Bug (#2557): `shut` of a card in its test step waited for good when git write-tree in its worktree never ended
# (gonewt()). Here a stub git on PATH sleeps on write-tree, for the card's own process and for shut. shut ends within
# 60 s, the card blocked with the reason that names git write-tree, its worktree and change still on disk, no patch kept.
# The git limit is GITWAIT, 1 s here (gonegit(), which cardgit() sets the same way), not gonewt()'s 60 s.
t_shuthungwt() {
  local p out rc g gs=$T/$CASE/gitstub c7=c20260101T000000-t-7 w
  setup "[$(issue 7 2026-01-01)]"; w=$T/$CASE/cards/$c7
  g=$(command -v git) && mkdir -p "$gs" || fail "no git to wrap"
  # Every git call is the real git but write-tree, which never ends.
  printf '#!/usr/bin/env bash\nfor a; do [ "$a" != write-tree ] || exec sleep 600; done\nexec %q "$@"\n' "$g" > "$gs/git" && chmod +x "$gs/git" # sleep: a git write-tree that hangs
  wtchange $c7; mkdir -p "$w.testlog" && : > "$w.test" || fail "no test output for $c7"
  PATH=$gs:$PATH git -C "$w" write-tree & p=$! # the card's process: its test step, hung in the stub's write-tree
  gonecard $c7 7 $p "$(p_started $p)" test
  # fixed limit: a shut that waits on the hung git for good is ended here, well past its 1 s limit
  out=$(GITWAIT=1 PATH=$gs:$PATH CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards timeout 60 bash "$SRC/conveyor.sh" shut 7 2>&1); rc=$?
  [ "$rc" != 124 ] || fail "shut 7 did not end within 60 s, a git write-tree in the card's worktree hung: $out"
  grep -qF "git -C $w write-tree did not end in 1 s; it was stopped" <<<"$out" || fail "shut 7 (exit $rc) did not name the git command that hung: $out"
  [ "$(st "select(.card == \"$c7\" and .step == \"blocked\") | .reason")" = 'shut by the owner; git write-tree in its worktree did not end in 60 s, so its work stays in the worktree' ] \
    || fail "shut 7 (exit $rc) did not block $c7 with the reason that names the hung write-tree: $(st "select(.card == \"$c7\")") $out"
  grep -qx two "$w/a.txt" && [ ! -e "$ST/kept/$c7/$c7.patch" ] || fail "shut 7 took the worktree of $c7 away, or kept a patch from it: $(ls "$ST/kept/$c7" 2>&1) $out"
  ! kill -0 $p 2>/dev/null || fail "shut 7 left the card's process running"
  wait $p 2>/dev/null; return 0
}

# Bug (#2557): endcard() waited for good on a killed process that did not leave. Here ps always shows #7's killed
# process still there (until 20 s, so a wait with no limit fails here, not in the file's time limit). With its limit
# ENDWAIT set to 1 s (30 s in the engine), endcard() names it on stderr after 1 s and still blocks the card.
t_endcardwait() {
  local p c7=c20260101T000000-t-7
  setup "[$(issue 7 2026-01-01)]"
  sleep 600 & p=$! # sleep: a stand-in for #7's process, which runs
  gonecard $c7 7 $p "$(p_started $p)"; wtchange $c7
  fx_in "ENDWAIT=1; t0=\$EPOCHSECONDS; ps() { if [ \"\$*\" = '-o stat= -p $p' ]; then [ \$((EPOCHSECONDS - t0)) -lt 20 ] && echo S; else command ps \"\$@\"; fi; }; endcard $c7 7 $p build \"\$OWNSHUT\"; echo \"rc \$? after \$((EPOCHSECONDS - t0)) s\""
  grep -qF "card $c7: process $p was still there 1 s after it was killed; the card is ended all the same" "$T/$CASE/run.out" \
    && grep -qE '^rc 0 after ([1-9]|1[0-2]) s$' "$T/$CASE/run.out" || fail "endcard on $c7, its killed process $p always shown by ps, did not end after 1 s naming it: $(cat "$T/$CASE/run.out")"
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
  out=$(loopstdb retry 8 --fresh 2>&1) || fail "retry 8 --fresh, its card's process gone, exited non-zero: $out"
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
# write its patch from and removed the patch the first had kept. Two block() calls of #7's card run side by side, the
# first held at its comment on the issue while the second waits at the card lock (rv_lockwaits) without waiting for a
# second comment: one blocked line is written, and kept/<card>.patch is there and applies to main.
t_blocktwice() {
  local c=c20260101T000000-t-7 ev
  setup "[$(issue 7 2026-01-01)]"
  gonecard $c 7 1 "$(date)"; wtchange $c
  ev=$(printf 'T=%q CASE=%q\ndeclare -gA EV_FD=()\n' "$T" "$CASE"; declare -f p_devino p_fdis ev_pipe ev_open ev_signal ev_wait)
  printf '%s\n' "$ev" 'if mkdir "$STUB/comment.hold" 2>/dev/null; then : > "$STUB/incomment"; ev_signal at; ev_wait go 30 && : > "$STUB/heldok"; fi' > "$STUB/comment-cmd"
  fx_in 'p1="" p2="" released="" gofd=""
    ev_pipe go && exec {gofd}<> "$evp" || exit 1
    rel() { [ -n "$released" ] || { released=1; printf "go\n" >&"$gofd"; }; }
    trap '\''rel; [ -z "$p1" ] || wait "$p1" 2>/dev/null; [ -z "$p2" ] || wait "$p2" 2>/dev/null; [ -z "$gofd" ] || exec {gofd}>&-'\'' EXIT
    { exec {gofd}>&-; ( block '"$c"' 7 "$CARDS/'"$c"'" first ); rc=$?; ev_signal at; exit "$rc"; } & p1=$!
    ev_wait at 30 && [ -e "$STUB/incomment" ] || { echo "first block() did not reach its comment"; exit 1; }
    ( exec {gofd}>&-; block '"$c"' 7 "$CARDS/'"$c"'" second ) & p2=$!
    wait_until "rv_lockwaits $p2 || ! kill -0 $p2 2>/dev/null" || { echo "second block() neither waited at the lock nor ended"; exit 1; }
    rv_lockwaits "$p2" && kill -0 "$p1" 2>/dev/null && [ ! -e "$STUB/heldok" ] || { echo "second block() did not wait at the card lock while first block() was held"; exit 1; }
    rel; wait "$p1" || exit 1; wait "$p2"; rc2=$?; [ "$rc2" = 2 ] || { echo "second block() exited $rc2, expected 2"; exit 1; }
    [ -e "$STUB/heldok" ] || { echo "first block() did not wait on the go barrier"; exit 1; }'
  [ "$RC" = 0 ] && [ "$(st "select(.card == \"$c\" and .step == \"blocked\") | .reason" | wc -l)" = 1 ] \
    || fail "two block() calls of $c side by side did not write one blocked line (exit $RC): $(st "select(.card == \"$c\") | [.step, .reason, .kept] | @tsv") $(cat "$T/$CASE/run.out")"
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
  printf '%s\n' 'for k in $(cat "$STUB/kids"); do case $(ps -o stat= -p $k) in ""|*Z*) ;; *) echo $k >> "$STUB/kid-at-block" ;; esac; done' > "$STUB/comment-cmd"
  out=$(loop retry 7 2>&1)
  case $(ps -o stat= -p $op) in ""|*Z*) fail "retry 7 ended the operator's shell open in $c's worktree: $out" ;; esac
  for k in $(cat "$STUB/kids") $op; do kill $k 2>/dev/null; done
  [ ! -e "$STUB/kid-at-block" ] || fail "retry 7: a process $c started still ran when block() took its worktree (session $(sed -n 1p "$STUB/kids"), main run $(sed -n 2p "$STUB/kids")): $(cat "$STUB/kid-at-block") $out"
  [ "$(jq -r 'select(.step == "blocked") | .card' "$ST/retried.jsonl" 2>/dev/null)" = "$c" ] || fail "retry 7 did not block $c and give #7 back: $out"
  wait $op 2>/dev/null; return 0
}

# Self-heals entry h6c51f0708c23. Bug it catches: card c of #7 landed and filed follow-up #9 (its line in <card>.fucards),
# then the machine stopped before its filed line. revivefiling() blocked the card but left #9 open and named on no
# card line, so an issue that depends on #7 could start before #9. It withdraws #9 first, as a failed filing does
# (unfile(), lib/followups.sh): #9 is closed, and the kept folder's withdrawn list names it for #7's next card.
t_revivefilingunfile() {
  local c=c20260101T000000-t-7
  landedgone $c '[P2] a.txt:1 wrong word'
  printf '#9\t[P2] a.txt:1 wrong word\n' > "$T/$CASE/cards/$c.fucards"
  fx_in 'revivefiling ""'
  [ "$RC" = 0 ] && grep -qxF 9 "$STUB/closed" 2>/dev/null || fail "revivefiling did not withdraw follow-up #9 of the card it blocked (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(st "select(.card == \"$c\" and .step == \"blocked\") | .filing")" = true ] && grep -qF '#9 [P2] a.txt:1 wrong word' "$ST/kept/$c/$c.withdrawn" 2>/dev/null \
    || fail "the card was not blocked as a failed filing, or its kept folder does not name #9 as withdrawn: $(st "select(.card == \"$c\")") $(ls "$ST/kept/$c" 2>&1)"
}

# Self-heals entries h27e0468d3e1c and h8bf09aa8745c. Bug it catches: GitHub refused to close follow-up #9, but
# unfile() took no notice and removed <card>.fucards, and revivefiling() blocked the card, which ended its filing: an
# issue that depends on #7 could start while #9 was still open, and nothing named #9 to close it again. Now the card
# stays as it was, its .fucards line kept; once GitHub closes #9, the next revivefiling() blocks it.
t_revivefilingclosefail() {
  local c=c20260101T000000-t-7
  landedgone $c '[P2] a.txt:1 wrong word'
  printf '#9\t[P2] a.txt:1 wrong word\n' > "$T/$CASE/cards/$c.fucards"
  # stub: the gh stand-in sources this before a close, so GitHub refuses to close #9
  echo 'exit 1' > "$STUB/close-cmd"
  fx_in 'revivefiling ""; echo $? > "$T/$CASE/rc1"
    cp "$ST/cards.jsonl" "$T/$CASE/mid.jsonl" 2>/dev/null || :
    cp "$CARDS/'"$c"'.fucards" "$T/$CASE/mid.fucards" 2>/dev/null || :
    rm -f "$STUB/close-cmd"; revivefiling ""'
  [ "$(cat "$T/$CASE/rc1" 2>/dev/null)" = 0 ] && [ -z "$(jq -r "select(.card == \"$c\" and .step == \"blocked\")" "$T/$CASE/mid.jsonl")" ] && [ "$(cat "$T/$CASE/mid.fucards" 2>&1)" = $'#9\t[P2] a.txt:1 wrong word' ] \
    || fail "revivefiling ended the filing of $c though #9 could not be closed (exit $(cat "$T/$CASE/rc1" 2>/dev/null)): $(jq -r "select(.card == \"$c\")" "$T/$CASE/mid.jsonl") $(cat "$T/$CASE/mid.fucards" 2>&1) $(cat "$T/$CASE/run.out")"
  [ "$RC" = 0 ] && grep -qxF 9 "$STUB/closed" 2>/dev/null && [ "$(st "select(.card == \"$c\" and .step == \"blocked\") | .filing")" = true ] && [ ! -e "$T/$CASE/cards/$c.fucards" ] \
    || fail "once GitHub closed #9, revivefiling did not block $c (exit $RC): $(st "select(.card == \"$c\")") $(cat "$T/$CASE/run.out")"
}

# Self-heals entry hd9ea4518fdef. Bug it catches: at the follow-up depth cap, capheals() filed a P1 finding of landed
# card c as its own issue #9 and kept the number in memory alone; the process stopped before its filed line (here
# record() ends the shell), so revivefiling() found nothing to withdraw, blocked c, and an issue that depends on #7
# could start while #9 was open. capheals() now notes #9 in <card>.fucards as it is filed.
t_revivefilingcapheals() {
  local c=c20260101T000000-t-7
  landedgone $c '[P1] a.txt:1 wrong word'
  fx_in "( healscap() { echo '#9'; }; record() { exit 7; }; printf '%s\n' '[P1] a.txt:1 wrong word' | capheals $c 7 '{}' ); revivefiling \"\""
  [ "$RC" = 0 ] && grep -qxF 9 "$STUB/closed" 2>/dev/null && [ "$(st "select(.card == \"$c\" and .step == \"blocked\") | .filing")" = true ] \
    || fail "revivefiling did not withdraw #9, which capheals() filed before the process stopped (exit $RC): $(st "select(.card == \"$c\")") $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h86ddbc568fbc. Bug it catches: revive() said issue #7 was given back before `retry` ran, so a retry
# that failed (here it cannot write the records) left the card blocked under a line that said #7 was back in the queue.
t_gonebackfail() {
  local ended c=c20260101T000000-t-7
  setup "[$(issue 7 2026-01-01)]"
  sleep 0 & ended=$!; wait $ended # sleep: a stand-in for the card's process, ended
  gonecard $c 7 $ended "$(date)"; wtchange $c
  fx_in 'retry() { echo "conveyor: retried.jsonl could not be synced" >&2; return 1; }; revive ""'
  ! grep -qF 'is given back' "$T/$CASE/run.out" && grep -qF "card $c had an open record and its process was gone; it is blocked, its work kept; issue #7 was not given back" "$T/$CASE/run.out" \
    || fail "revive() with a retry that failed did not say #7 was not given back (exit $RC): $(cat "$T/$CASE/run.out")"
}

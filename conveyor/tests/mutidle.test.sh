#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the mutation checks and the loop (lib/mutate.sh mutnext(), lib/run.sh): the `serve` loop's idle job,
# no card step that runs a check with the rule Mutation checks off, and the Test step's check with it at test
# (mutgate()). The setup (musetup) is in helpers/mutate.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/mutate.sh"

# The loop's idle job (`serve`, nothing to build): it checks the files of its queue, then, with the queue empty, keeps
# main's commit as the one it found nothing on. Bug this guards: an idle loop that never ran a check, or one that went
# on looking at an empty queue.
t_mutserve() {
  musetup
  tune '.tunables.idle = 1 | .tunables.poll = 1'
  loop serve > "$STUB/serve.out" 2>&1 & mupid=$!; trap 'kill $mupid 2>/dev/null' EXIT
  wait_until "[ \"\$(cat '$ST/testactions/mutations/idle' 2>/dev/null)\" = '$(git -C "$R" rev-parse HEAD)' ]" "cat '$STUB/serve.out'; cat '$ST'/testactions/mutations/*.json" \
    || fail "the idle loop did not check its queue to the end"
  # a.test.sh, the per-file fixture's stub test file, sources nothing: its check is done with no mutant to try.
  [ "$(jq -cs 'map([.file, .state, .tried]) | sort' "$ST"/testactions/mutations/*.json)" = '[["a.test.sh","done",0],["k.test.sh","done",3],["s.test.sh","done",3]]' ] \
    || fail "the idle loop did not check each test file once: $(cat "$ST"/testactions/mutations/*.json)"
  kill $mupid; wait $mupid 2>/dev/null; return 0
}

# D4. A card that runs every step (build, review, test, landing) on a main whose test files no check has seen, with the
# rule Mutation checks off (the default). Bug this guards: a card step that runs a mutation check, which would make its
# record and run the test file on a mutant; a
# card's test run that holds no ask in the shared test slots (slot_ask()), so a mutation check of another project,
# which does not see this project's cards, would run beside it.
t_mutcard() {
  musetup "[$(issue 7 2026-01-01)]"
  echo "$GO" > "$STUB/review.1"
  loop run > /dev/null 2>&1 || fail "run exited non-zero"
  [ -n "$(st 'select(.step == "landed")')" ] || fail "the card did not land"
  [ -z "$(ls "$ST/testactions/mutations" 2>/dev/null)" ] && [ ! -e "$STUB/mut-runs" ] || fail "a card step ran a mutation check: $(ls "$ST/testactions/mutations")"
  [ -s "$STUB/tests" ] && [ "$(sort -u "$STUB/asks" 2>/dev/null)" = asked ] || fail "the card's test run held no ask in the shared test slots: $(cat "$STUB/asks" 2>&1)"
}

# The Test step's mutation check alone (mutgate(), lib/mutate.sh), called on card c7's staged change, which adds
# f.test.sh (it sources src.sh, then fails: its run with no mutant does not pass) and n.test.sh with its source n.txt
# (no source of a kind the rules read). Bugs it catches: a check that ran with the rule off; a file of either kind given
# a score, counted as failed, or with no why; a mutant run for a file with no score; a check that left its worktree.
t_mutnoscore() {
  musetup; local wt=$T/$CASE/cards/c7
  git -C "$R" worktree add -q --detach "$wt" && printf '%s\n' '. "$(dirname "$0")/src.sh"' 'false' > "$wt/f.test.sh" \
    && echo 'grep -q one n.txt' > "$wt/n.test.sh" && echo one > "$wt/n.txt" && git -C "$wt" add -A || fail "c7's change could not be staged"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'mutgate "$T/$CASE/cards/c7"; echo "rc=$? $MUTLINE"'
  [ "$(cat "$T/$CASE/run.out")" = 'rc=0 []' ] && [ ! -e "$STUB/mut-runs" ] || fail "with the rule off, a check ran: $(cat "$T/$CASE/run.out" "$STUB/mut-runs" 2>&1)"
  loop control rules mutwhen=test > /dev/null || fail "control rules mutwhen=test was refused"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'mutgate "$T/$CASE/cards/c7"; echo "rc=$? $MUTLINE"'
  [ "$(sed -n 's/^rc=\([0-9]*\) .*/\1/p' "$T/$CASE/run.out")" = 0 ] && [ "$(sed -n 's/^rc=[0-9]* //p' "$T/$CASE/run.out" | jq -c 'map([.file, .score, .tried, .why]) | sort')" \
    = '[["f.test.sh",null,0,"its run with no mutant did not pass, so its mutants would say nothing"],["n.test.sh",null,0,"it covers no source of a kind the rules read (shell, JavaScript or TypeScript)"]]' ] \
    || fail "the files with no score: $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/mut-runs")" = base ] || fail "a mutant ran, or f.test.sh's run with no mutant did not: $(cat "$STUB/mut-runs")"
  [ -z "$(ls -d "$wt".mut* 2>/dev/null)" ] && [ "$(git -C "$R" worktree list | wc -l)" = 2 ] \
    || fail "the check left its worktree: $(ls -d "$wt".mut* 2>&1; git -C "$R" worktree list)"
}

# D4. With the rule Mutation checks at test (mutmin 70 at first), card #7's build adds w.test.sh, which checks that 2 is
# small and not that 3 is big: of src.sh's 3 mutants it catches 2 (66%), and the one that makes 3 small survives. The
# test-fix session given that mutant adds the check of 3 (100%), and the card lands. Bugs it catches: a Test step that
# passed a file under the minimum; a reason that did not name the file, its score or the mutant it missed; a test line
# with no mutation field; a test-fix session not told the mutant; a check that left its worktree.
t_mutgate() {
  musetup "[$(issue 7 2026-01-01)]"; local f p
  loop control rules mutwhen=test > /dev/null || fail "control rules mutwhen=test was refused"
  printf '%s\n' '. "$(dirname "$0")/src.sh"' '[ "$(small 2)" = small ]' > "$STUB/weak"
  printf '%s\n' '. "$(dirname "$0")/src.sh"' '[ "$(small 2)" = small ] && [ "$(small 3)" = big ]' > "$STUB/strong"
  echo 'if [ -e w.test.sh ]; then cp "$STUB/brief" "$STUB/fixbrief"; cp "$STUB/strong" w.test.sh; else cp "$STUB/weak" w.test.sh; fi' > "$STUB/build"
  echo "$GO" > "$STUB/review.1"; echo "$GO" > "$STUB/review.2"
  # loop: the step's failure goes to a test-fix round, a review and the Test step again before the card lands.
  loop run > "$STUB/run.out" 2>&1 || fail "run exited non-zero: $(tail -n 20 "$STUB/run.out")"
  # The pass line of the Test step; the run before the review (before "review") has no check.
  f=$(st 'select(.step == "test" and .result == "fail") | tojson'); p=$(st 'select(.step == "test" and .result == "pass" and .before == null) | tojson')
  [ "$(jq -c '.mutation | map([.file, .score, .tried, .killed, (.survived | map([.source, .line, .after]))])' <<<"$f")" = '[["w.test.sh",66,3,2,[["src.sh",3,"  if [ \"$a\" -lt 4 ]; then echo small; else echo big; fi"]]]]' ] \
    || fail "the failed test line's mutation field: $f"
  [ "$(jq -r .reason <<<"$f")" = 'the mutation check (rule Mutation checks, minimum score 70%) failed: w.test.sh scored 66% (2 of 3 mutants caught); the mutants it did not catch: src.sh:3: `if [ "$a" -lt 3 ]; then echo small; else echo big; fi` -> `if [ "$a" -lt 4 ]; then echo small; else echo big; fi`. Make its tests fail on each of them.' ] \
    || fail "the failed test line's reason: $(jq -r .reason <<<"$f")"
  grep -qF 'src.sh:3: `if [ "$a" -lt 3 ]' "$STUB/fixbrief" || fail "the test-fix session was not told the mutant it missed: $(tail -n 5 "$STUB/fixbrief" 2>&1)"
  [ "$(jq -c '.mutation | map([.file, .score, .killed, (.survived | length)])' <<<"$p")" = '[["w.test.sh",100,3,0]]' ] && [ -n "$(st 'select(.step == "landed")')" ] \
    || fail "after the fix, the pass line's mutation field, or the card did not land: $p"
  [ -z "$(ls -d "$T/$CASE/cards/"*.mut* 2>/dev/null)" ] && [ "$(git -C "$R" worktree list | wc -l)" = 1 ] || fail "the check left its worktree: $(git -C "$R" worktree list)"
}

# D5. With the rules Skip the Test step on and Mutation checks at test, card #7's build adds w.test.sh. Bugs it catches:
# a mutation check that ran with the Test step skipped, or a skipped test line that did not say it skipped the check.
t_mutgateskip() {
  musetup "[$(issue 7 2026-01-01)]"
  loop control rules mutwhen=test testskip=on > /dev/null || fail "control rules mutwhen=test testskip=on was refused"
  printf '%s\n' '. "$(dirname "$0")/src.sh"' '[ "$(small 2)" = small ]' > "$STUB/weak"; echo 'cp "$STUB/weak" w.test.sh' > "$STUB/build"
  echo "$GO" > "$STUB/review.1"
  # loop: the skip is read at the Test step of a card that goes from its build to its landing.
  loop run > "$STUB/run.out" 2>&1 || fail "run exited non-zero: $(tail -n 20 "$STUB/run.out")"
  [ "$(st 'select(.step == "test") | [.result, .reason, has("mutation")] | @json')" = '["skipped","the rule Skip the Test step is on: no test ran; the rule Mutation checks is at Test step, and its mutation check did not run either",false]' ] \
    && [ ! -e "$STUB/mut-runs" ] && [ -n "$(st 'select(.step == "landed")')" ] \
    || fail "the skipped Test step's line, or a mutant ran: $(st 'select(.step == "test")'), $(cat "$STUB/mut-runs" 2>&1)"
}

# D4, in a batch. With batches on and the rule Mutation checks at test, card #8 adds w.test.sh, which catches 2 of
# src.sh's 3 mutants (66%), and waits on #7, which changes x.txt too, in settle() as card() calls it. Its selected
# tests pass as it waits. Bug it catches: settle() marked it tested with no mutation check, so a batch led by another
# card landed it with no Test step of its own. Each look of the wait sleeps: sleep() counts the looks and the third
# ends the call (exit 8), as a card marked tested waits on. cardlanding() calls settle() as card() does, and
# cardfailed() is a stand-in that prints the failed test line's mutation field and reason (mutmark()). Bug it catches:
# cardlanding() cleared MUTLINE and MUTWHY after settle()'s failed check (tmut), so the line lost both. mutgate() first
# moves the start of the card's wait lap ($wt.waitlap) 100 seconds back, as a check of that length would (no real
# wait). Bug it catches: settle() opened its wait lap before the check, so the lap it closed on the failed check
# noted the check's seconds (already in the Test step's sec) as a wait on another card ($wt.waits).
t_mutsettle() {
  musetup; local f n
  loop control rules mutwhen=test > /dev/null || fail "control rules mutwhen=test was refused"
  tune '.landBatch = 2'
  CARDS=$T/$CASE/cards
  for n in 7 8; do
    git -C "$R" worktree add -q --detach "$CARDS/c$n-$n" main && echo "$n" >> "$CARDS/c$n-$n/x.txt" || fail "the worktree of card $n"
    landed "$n" | jq -c --arg c "c$n-$n" '.card = $c | .step = "picked"' >> "$ST/cards.jsonl"
  done
  printf '%s\n' '. "$(dirname "$0")/src.sh"' '[ "$(small 2)" = small ]' > "$CARDS/c8-8/w.test.sh"
  git -C "$CARDS/c7-7" add -A && git -C "$CARDS/c8-8" add -A || fail "the cards' changes"
  echo '{"issue":8,"msg":"title 8 (#8)","extra":{"waitSec":0}}' > "$CARDS/c8-8.ready"
  local looks='sleep() { [ "${FUNCNAME[1]}" = settle ] || { command sleep "$@"; return; }; LOOKS=$((LOOKS + 1)); [ $LOOKS -lt 3 ] || exit 8; }' # sleep: a stand-in that counts the looks of settle() and runs no wait
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'cd "$R" || exit 9; caught="" waitsec=0 behind="[]" parsecheck="" LOOKS=0 tmut=""
    [ -z "$(locked claim c7-7 "$CARDS/c7-7" $$)" ] || { echo "#7 did not hold the file"; exit 9; }
    '"$looks"'
    eval "mutgate0() $(declare -f mutgate | tail -n +2)"
    mutgate() { local l t; read -r l t < "$1.waitlap" && echo "$l $((t - 100))" > "$1.waitlap" && echo "lap moved"; mutgate0 "$@"; }
    cardfailed() { echo "failed: rc=$rc $(echo "{}" | mutmark)"; go=out; }
    c=c8-8 n=8 wt=$CARDS/c8-8 sprompt="Build the issue." issue=$(issue 8 2026-01-01) br=x docpass=""; cardlanding'
  f=$(sed -n 's/^failed: rc=1 //p' "$T/$CASE/run.out")
  [ "$(jq -c '.mutation | map([.file, .score])' <<<"$f" 2>/dev/null)" = '[["w.test.sh",66]]' ] && jq -r .reason <<<"$f" | grep -qF 'w.test.sh scored 66% (2 of 3 mutants caught)' \
    && tail -n 1 "$CARDS/c8-8.test" | grep -qF 'conveyor: the mutation check' \
    || fail "#8's failed test line, after its check failed in its wait, lost its mutation field or reason, or its test output did not name the file: $(tail -n 3 "$T/$CASE/run.out"; tail -n 1 "$CARDS/c8-8.test" 2>&1)"
  grep -qx 'lap moved' "$T/$CASE/run.out" && [ "$(cat "$CARDS/c8-8.waits" 2>/dev/null | jq -s 'map(select(.sec >= 100)) | length')" = 0 ] \
    || fail "#8's wait notes counted its 100-second mutation check as a wait: $(cat "$CARDS/c8-8.waits" 2>&1; grep -c 'lap moved' "$T/$CASE/run.out")"
  f=$(jq -c '.tested // false' "$CARDS/c8-8.ready" 2>/dev/null)
  [ "$f" != true ] && [ -z "$(ls -d "$CARDS"/c8-8.mut* 2>/dev/null)" ] || fail "#8 was marked tested ($f), or its check left its worktree: $(ls "$CARDS")"
}

# The Test step's time (sec, on its test line) counts its mutation check's. mutgate() is a stand-in that moves bash's
# clock 30 seconds (no real wait) and fails a file. Bug it catches: cardtest() and settle() set sec before the check,
# so the step's line left out the time of the check and of its waits for a slot.
t_mutstepsec() {
  setup '[]'; mkdir -p "$T/$CASE/cards" || fail "the cards folder could not be made"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'mutgate() { SECONDS=$((SECONDS + 30)); MUTWHY="w.test.sh scored 50%"; return 1; }; sec=5
    mutstep "$T/$CASE/cards/c7"; echo "rc=$? sec=$sec"'
  [ "$(sed -n 's/^rc=\([0-9]*\) sec=.*/\1/p' "$T/$CASE/run.out")" = 1 ] && [ "$(sed -n 's/^rc=[0-9]* sec=//p' "$T/$CASE/run.out")" -ge 35 ] \
    && [ "$(cat "$T/$CASE/cards/c7.test")" = 'conveyor: w.test.sh scored 50%' ] \
    || fail "mutstep after a 5-second run and a 30-second failed check: $(cat "$T/$CASE/run.out" "$T/$CASE/cards/c7.test" 2>&1)"
}

# The Test step's runs and its mutation check each keep the seconds they ran in. A one-second run ended 3 seconds ago
# (stepwait end, TEST_STEPEND), then settle() waited for the records lock. With the rule Mutation checks off (the real
# mutgate()) the lock wait is in sec, in TEST_STEPWAITAT and noted as the card's wait records, and the end moves to
# the check's start alone, so the slot wait stays 0, even when bash's clock ticks during its rule lookup (mutin() moves
# SECONDS one second; bug it catches: mutstep() took that tick for a check that ran, and moved the end one second past
# the check's start). Bug it catches too: with the rule off the wait was in neither sec nor the waits, so the Health
# panel's Slot/lock wait (perf_pipe(), lib/perf.sh) lost it. With mutwhen=test and no changed test file the
# same tick is the check's search for files, and stays in sec (bug it catches: mutstep() dropped a check's seconds when
# it checked no file). A check that then moves bash's
# clock one second (no real wait) ends the runs one second after its start, and the lock wait, from the run's end to
# the check's start, is in sec and in TEST_STEPWAITAT; the running hours' reader (runs(),
# pylib/snapshot/timerates.py) then gives the run's second before the wait and the check's after it. Bug it catches:
# mutstep() moved the end by the check's seconds only, so the reader placed the check right after the run, before the
# lock wait, and a check that ran in the next hour was counted in the hour before. The slot wait (TEST_STEPWAIT, the
# test line's slotWait) stays 0: no test slot was waited for. Bug it catches: mutstep() added the records-lock wait to
# the slot wait, so the Health summary (slotwait, lib/perf.sh) reported it as a test-slot wait.
t_mutstepend() {
  setup '[]'; mkdir -p "$T/$CASE/cards" || fail "the cards folder could not be made"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'e=$((EPOCHSECONDS - 3)); sec=1 TEST_STEPWAIT=0 TEST_STEPEND=$e
    eval "mutin0() $(declare -f mutin | tail -n +2)"; mutin() { SECONDS=$((SECONDS + 1)); mutin0 "$@"; }
    mutstep "$T/$CASE/cards/c7"; rc=$?
    echo "off: $(mutwhen) rc=$rc e=$e moved=$((TEST_STEPEND - e)) sec=$sec wait=$TEST_STEPWAIT at=$TEST_STEPWAITAT waits=$(jq -sc . "$CARDS/c7.waits" 2>&1)"
    CARDCTL="{\"rules\":{\"mutwhen\":\"test\",\"mutmin\":50}}"; mutstep "$R"; echo "on: rc=$? line=$MUTLINE off=$MUTOFF sec=$sec"
    unset CARDCTL; sec=1 TEST_STEPWAIT=0 TEST_STEPEND=$e TEST_STEPWAITAT=""
    mutgate() { SECONDS=$((SECONDS + 1)); MUTOFF=""; return 0; }; mutstep "$T/$CASE/cards/c7"
    echo "check: rc=$? e=$e end=$TEST_STEPEND sec=$sec wait=$TEST_STEPWAIT at=$TEST_STEPWAITAT"'
  local oe o
  read -r oe o <<< "$(sed -n 's/^off: off rc=0 e=\([0-9]*\) moved=\([0-9]*\) .*/\1 \2/p' "$T/$CASE/run.out")"
  [ -n "$o" ] && [ "$o" -ge 3 ] && grep -qxF "off: off rc=0 e=$oe moved=$o sec=$((1 + o)) wait=0 at=$oe:$((oe + o))  waits=[{\"name\":\"records\",\"sec\":$o}]" "$T/$CASE/run.out" \
    || fail "mutstep with the rule off after a one-second run that ended 3 seconds before it (TEST_STEPEND=now-3, sec=1): $(cat "$T/$CASE/run.out")"
  local e end s w f t r
  s=$(sed -n 's/^on: rc=0 line=\[\] off= sec=\([0-9]*\)$/\1/p' "$T/$CASE/run.out")
  [ -n "$s" ] && [ "$s" -ge 5 ] \
    || fail "mutstep with mutwhen=test, no changed test file and a clock tick in its search, after a one-second run that ended 3 seconds before it (sec=1), did not keep the search's second and the lock wait in sec (>= 5): $(cat "$T/$CASE/run.out")"
  read -r e end s w f t <<< "$(sed -n 's/^check: rc=0 e=\([0-9]*\) end=\([0-9]*\) sec=\([0-9]*\) wait=\([0-9]*\) at=\([0-9]*\):\([0-9]*\) $/\1 \2 \3 \4 \5 \6/p' "$T/$CASE/run.out")"
  [ -n "$t" ] && [ "$f" = "$e" ] && [ $((t - e)) -ge 3 ] && [ "$end" = $((t + 1)) ] && [ "$s" = $((t - e + 2)) ] && [ "$w" = 0 ] \
    || fail "mutstep with a one-second check after a one-second run that ended 3 seconds before it (TEST_STEPEND=now-3, sec=1): $(cat "$T/$CASE/run.out")"
  r=$(PYTHONPATH="$SRC" python3 -S -c 'import json, sys; from pylib.snapshot.timerates import runs; b, e, f, t = map(int, sys.argv[1:]); print(json.dumps(runs(b, e, [[f, t]])))' \
    $((end - s)) "$end" "$f" "$t")
  [ "$r" = "[[$((e - 1)), $e], [$t, $((t + 1))]]" ] \
    || fail "the running hours' reader, given runEnd=$end sec=$s slotWaitAt=[[$f, $t]], placed the step's seconds at $r, not the run's second before the lock wait and the check's after it"
}

# The Test step's slot wait (TEST_STEPWAIT, its test line's slotWait) counts its mutation check's waits for a slot.
# stepwait() ended the step's wait at 3 seconds; the check runs two mutants (mutone(), MUT_CARD as mutgate() sets it),
# and tests() is a stand-in whose run waits 12 seconds for a slot (TEST_SLOTS, in mutone()'s subshell). Bug it
# catches: mutone() lost the subshell's wait and mutstep() did not add it, so perf.sh counted the waits as running time.
t_mutstepwait() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'tests() { TEST_SLOTS=$((${TEST_SLOTS:-0} + 12)); TEST_RUN=1; return 0; }
    mutgate() { MUT_CARD=1; mutone "$R" k.test.sh; mutone "$R" k.test.sh; echo "res=$MUT_RES"; return 0; }
    sec=5 TEST_SLOTS=10 TEST_STEPWAIT=3; mutstep "$R"; echo "rc=$? stepwait=$TEST_STEPWAIT slots=$TEST_SLOTS"'
  grep -qx 'res=survived' "$T/$CASE/run.out" && grep -qx 'rc=0 stepwait=27 slots=34' "$T/$CASE/run.out" \
    || fail "mutstep after a step that waited 3 seconds and a check of two runs that each waited 12: $(cat "$T/$CASE/run.out")"
}

# D2. `conveyor.sh shut` kills a card during its Test step's mutation check, before the check removes its copy
# (<worktree>.mut) and the files beside it; then block() ends the card. Bug it catches: block() removed the card's
# worktree (tidy()) but left the check's copy, its git worktree entry and its files.
t_mutshut() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo two >> a.txt' k.txt kept
  git -C "$R" worktree add -q --detach "$FXWT.mut" && : > "$FXWT.mut.test" && : > "$FXWT.mut.rerun" || fail "the check's copy could not be made"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'block c7 7 "$FXWT" "test: the card was shut"'
  [ "$RC" = 0 ] && [ -z "$(ls -d "$FXWT".mut* 2>/dev/null)" ] && [ "$(git -C "$R" worktree list | wc -l)" = 1 ] \
    || fail "block c7 (exit $RC) left the mutation check's copy: $(ls -d "$FXWT".mut* 2>&1; git -C "$R" worktree list)"
}

# The same bug in block()'s stay branch: the kept folder's place is taken, so the card's worktree stays and block()
# removes the files beside it itself, not through tidy().
t_mutshutstay() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo two >> a.txt' k.txt kept
  git -C "$R" worktree add -q --detach "$FXWT.mut" && : > "$FXWT.mut.test" || fail "the check's copy could not be made"
  mkdir -p "$ST/kept" && : > "$ST/kept/c7" || fail "the kept folder's place could not be taken"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'block c7 7 "$FXWT" "test: the card was shut"'
  st 'select(.step == "blocked") | .reason' | grep -qF "its worktree is left at $FXWT]" || fail "block c7 did not take the stay branch: $(st 'select(.step == "blocked") | .reason')"
  [ -z "$(ls -d "$FXWT".mut* 2>/dev/null)" ] && [ "$(git -C "$R" worktree list | wc -l)" = 2 ] \
    || fail "block c7 in the stay branch left the mutation check's copy: $(ls -d "$FXWT".mut* 2>&1; git -C "$R" worktree list)"
}

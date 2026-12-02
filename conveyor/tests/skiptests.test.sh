#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the owner's `conveyor.sh skip-tests <card id> land|fix` (lib/skiptests.sh): it ends a card's Test step
# while its test run runs. land: the card lands, its test line skipped by the owner, its landed line and its pull
# request line saying so. fix: the card goes to a fix round with the failures its run found so far. Refused with exit 4,
# nothing changed, for a card not in its Test step's run, and for fix while no test file of the run failed.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/wait.sh"

# The Test step's run of a.test.sh (the fixture's test.fileCommand stub, $STUB/test-cmd, for a file other than the
# one named in $STUB/failfile, which fails at once) writes its card's id to $STUB/card, signals intest and then holds
# in a read of $STUB/hold until the owner's TERM ends it (or its ceiling, so a run the TERM never reached ends).
holdrun() {
  local evp
  ev_pipe intest || fail "the pipe of the event intest could not be made"
  mkfifo "$STUB/hold" || fail "the pipe $STUB/hold could not be made"
  printf '%s\n' 'echo x >> "$STUB/tests"' \
    '[ "$CONVEYOR_TEST_FILE" != "$(cat "$STUB/failfile" 2>/dev/null)" ] || exit 1' \
    "$(printf 'echo "${PWD##*/}" > "$STUB/card"; echo go > %q; read -r -t %s _ <> "$STUB/hold"; exit 0' "$evp" "$(loadlimit 100)")" > "$STUB/test-cmd"
}
# skip-tests as the owner runs it; its exit in SKRC, its output in $T/$CASE/skip.out.
skip() { SKRC=0; loop skip-tests "$@" > "$T/$CASE/skip.out" 2>&1 || SKRC=$?; }
# The Test step's run of a.test.sh ends as skip-tests <land|fix> ends it: the file skiptests() writes beside the
# worktree, and the run's exit not 0, as the TERM leaves it. Each run notes a line in $STUB/tests. The command itself,
# its file and its TERM, is t_skiptestsland's; these cases test what each caller of the run does with its end.
skipend() { printf '%s\n' 'echo x >> "$STUB/tests"' "echo $1 > \"\$PWD.skiptests\"; exit 1" > "$STUB/test-cmd" || fail "the test command stub could not be written"; } # <land|fix>
# Cards c7-7 and c8-8, each a worktree of main with <change> made there and staged, and a picked line.
twocards() { # <c7-7's change> <c8-8's change>
  CARDS=$T/$CASE/cards; mkdir -p "$CARDS"
  git -C "$R" worktree add -q --detach "$CARDS/c7-7" main && (cd "$CARDS/c7-7" && eval "$1") && git -C "$CARDS/c7-7" add -A \
    && git -C "$R" worktree add -q --detach "$CARDS/c8-8" main && (cd "$CARDS/c8-8" && eval "$2") && git -C "$CARDS/c8-8" add -A \
    || fail "the cards' changes could not be staged"
  printf '%s\n' '{"card":"c7-7","issue":7,"step":"picked"}' '{"card":"c8-8","issue":8,"step":"picked"}' >> "$ST/cards.jsonl"
}
# Card c8-8, ready after its GO with batches on (landBatch 2), waits on c7-7, which holds a.txt, in settle() as
# cardlanding() calls it (<call>: settle or cardlanding). Its run as it waits ends on the owner's skip-tests <land|fix>
# (skipend). Each look of the wait sleeps: sleep() counts the looks, and the third ends the shell (exit 8).
waitskip() { # <land|fix> <call>
  local looks='sleep() { [ "${FUNCNAME[1]}" = settle ] || { command sleep "$@"; return; }; LOOKS=$((LOOKS + 1)); [ $LOOKS -lt 3 ] || exit 8; }' # sleep: a stand-in that counts the looks of settle() and runs no wait
  setup '[]'; tune '.landBatch = 2'; skipend "$1"
  twocards 'echo seven >> a.txt' 'echo eight >> a.txt'
  echo '{"issue":8,"msg":"title 8 (#8)","extra":{"waitSec":0}}' > "$CARDS/c8-8.ready"
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  fx_in 'cd "$R" || exit 9; c=c8-8 n=8 wt=$CARDS/c8-8 issue="$(issue 8 2026-01-01)" sprompt="Build the issue." br="" caught="" waitsec=0 mainsec=0 behind="[]" parsecheck="" docpass="" LOOKS=0
    [ -z "$(locked claim c7-7 "$CARDS/c7-7" $$)" ] || { echo "#7 did not hold a.txt"; exit 9; }
    '"$looks"'
    redbrief() { :; }; cardfailed() { echo "cardfailed: rc $rc, the owner $TEST_OWNSKIP"; go=out; }
    if [ '"$2"' = settle ]; then settle c8-8 8 "$wt" "$sprompt" land "$issue"; echo "settle: $?"; else cardlanding; fi'
}

# Bug it catches: with no way to end a card's Test step, the owner waited for a long run to end, or shut the card. The
# card's run holds in a.test.sh; skip-tests fix is refused first (no test file failed: exit 4, no file written, the run
# goes on), then skip-tests land ends the run: the test line is skipped, skipped "owner", the run is not run again, the
# card lands, and its landed line and its pull request line say "Tests: skipped by the owner".
t_skiptestsland() {
  local out lp card body
  setup "[$(issue 7 2026-01-01)]"; echo "$GO" > "$STUB/review.1"; holdrun
  # loop: only a whole card in its Test step has a test run that runs, for skip-tests to end, and then lands
  loop run 1 > "$T/$CASE/loop.out" 2>&1 & lp=$!
  ev_wait intest 100 || { kill "$lp"; fail "the card's Test step did not start its run of a.test.sh: $(cat "$T/$CASE/loop.out")"; }
  card=$(cat "$STUB/card")
  skip "$card" fix
  [ "$SKRC" = 4 ] && [ ! -e "$T/$CASE/cards/$card.skiptests" ] \
    || { kill "$lp"; fail "skip-tests $card fix, with no failed test file, was not refused with exit 4 and nothing written (exit $SKRC): $(cat "$T/$CASE/skip.out")"; }
  skip "$card" land
  [ "$SKRC" = 0 ] || { kill "$lp"; fail "skip-tests $card land on a card in its Test step's run failed (exit $SKRC): $(cat "$T/$CASE/skip.out")"; }
  wait "$lp" || fail "the loop failed after skip-tests land: $(cat "$T/$CASE/loop.out")"
  [ "$(grep -c . "$STUB/tests")" = 1 ] || fail "the run skip-tests land ended ran again: $(grep -c . "$STUB/tests") runs of a.test.sh"
  out=$(jq -r --arg c "$card" 'select(.card == $c and .step == "test") | [.result, .skipped, .reason] | @tsv' "$ST/cards.jsonl")
  [ "$out" = $'skipped\towner\tthe owner ended the Test step with skip-tests land: no more test ran' ] \
    || fail "the card's test line is not one line, skipped by the owner: $out"
  [ "$(jq -r --arg c "$card" 'select(.card == $c and .step == "landed") | .reason' "$ST/cards.jsonl")" = 'Tests: skipped by the owner' ] \
    || fail "the card did not land, or its landed line does not say the tests were skipped by the owner: $(jq -c --arg c "$card" 'select(.card == $c and .step == "landed")' "$ST/cards.jsonl")"
  [ ! -e "$T/$CASE/cards/$card.skiptests" ] || fail "the Test step did not remove $card.skiptests"
  recok "$ST/cards.jsonl" "a card landed after skip-tests land"
  # The pull request line of the card, as a push with Land as pr writes the body of a push that carries it (landpr()).
  la_prstub; tune '.push.landAs = "pr"'
  out=$(la_eng landpr "$card 7 $(jq -r --arg c "$card" 'select(.card == $c and .step == "landed") | .sha' "$ST/cards.jsonl")" 2>&1) \
    || fail "the pull request of the card landed after skip-tests land could not be written: $out"
  body=$(jq -r .body "$STUB"/pr.* 2>/dev/null)
  grep -qxF -- '- Tests: skipped by the owner' <<<"$body" || fail "the pull request line of the card does not say its tests were skipped by the owner: $body"
}

# Bug it catches: skip-tests fix that lost the failures the run found so far (the fix round got none, or the run was
# read as one with no result and the Test step ran again). a.test.sh fails at once; b.test.sh holds once it sees that
# failure in the run's log. skip-tests fix ends the run: the card's test line is a fail, skipped "owner", naming
# a.test.sh, and the next step is a fix round given that failure.
t_skiptestsfix() {
  local lp card
  setup "[$(issue 7 2026-01-01)]"; echo "$GO" > "$STUB/review.1"; holdrun; echo a.test.sh > "$STUB/failfile"
  echo '# b.test.sh: a second stub test file of a.txt' > "$R/b.test.sh" && git -C "$R" add b.test.sh && git -C "$R" commit -qm 'b.test.sh' \
    || fail "main's second stub test file could not be committed"
  linkset '{"a.txt": ["a.test.sh", "b.test.sh"]}'
  loop control rules failfast=off > /dev/null || fail "the rule Stop a card's tests at the first failure could not be turned off"
  # b.test.sh holds only once the run logged a.test.sh's failure: files run side by side, and a's end line is written
  # by its own process after its command ends, which no event marks (a ceiling ends the wait: wait_poll).
  { wait_fn; printf '%s\n' '[ "$CONVEYOR_TEST_FILE" != b.test.sh ] || wait_poll grep -q "^-- FAIL a.test.sh" "$CONVEYOR_TEST_LOG/files"'; cat "$STUB/test-cmd"; } > "$STUB/test-cmd.new" \
    && mv "$STUB/test-cmd.new" "$STUB/test-cmd" || fail "the test command stub could not be written"
  # The fix session keeps its brief, to read the failure it was given, and makes the next Test step pass at once.
  # stub: the shared build stub keeps no brief of a fix session
  echo 'if grep -q "^# The changed tests fail" "$STUB/brief"; then cp "$STUB/brief" "$STUB/fixbrief"; echo "echo x >> \"\$STUB/tests\"" > "$STUB/test-cmd"; fi; echo two >> a.txt' > "$STUB/build"
  echo "$GO" > "$STUB/review.2"
  # loop: only a whole card in its Test step has a test run that runs, for skip-tests to end, and then goes to a fix round
  loop run 1 > "$T/$CASE/loop.out" 2>&1 & lp=$!
  ev_wait intest 100 || { kill "$lp"; fail "the card's Test step did not start its run of b.test.sh: $(cat "$T/$CASE/loop.out")"; }
  card=$(cat "$STUB/card")
  skip "$card" fix
  [ "$SKRC" = 0 ] || { kill "$lp"; fail "skip-tests $card fix, after a.test.sh failed, failed (exit $SKRC): $(cat "$T/$CASE/skip.out")"; }
  wait "$lp"
  [ "$(jq -c --arg c "$card" 'select(.card == $c and .step == "test") | [.result, .skipped, [(.failures.files // [])[].file]]' "$ST/cards.jsonl" | head -n 1)" = '["fail","owner",["a.test.sh"]]' ] \
    || fail "the first test line of the card is not a fail, skipped by the owner, that names a.test.sh: $(jq -c --arg c "$card" 'select(.card == $c and .step == "test")' "$ST/cards.jsonl")"
  jq -se --arg c "$card" '[.[] | select(.card == $c)] | (map(.step == "test" and .result == "fail") | index(true)) as $f | .[$f + 1:] | map(select(.step == "start")) | first | .of == "fix"' "$ST/cards.jsonl" > /dev/null \
    || fail "the step after the failed test line is not a fix round: $(jq -c --arg c "$card" 'select(.card == $c) | [.step, .result, .of]' "$ST/cards.jsonl")"
  grep -qx -- '- a.test.sh' "$STUB/fixbrief" 2>/dev/null || fail "the fix round's brief does not give the failure of a.test.sh: $(cat "$STUB/fixbrief" 2>/dev/null)"
  recok "$ST/cards.jsonl" "a card sent to a fix round by skip-tests fix"
}

# Bug it catches: skip-tests that wrote its file or sent TERM to a card not in its Test step's run, so the next run of
# that card ended at once. Card c7 (after its build) with a live record that names a running test: refused with exit 4
# while its last start line is of another step, or of the run before its review (marked before), and both land and
# fix are refused; nothing is written and the process lives on.
t_skiptestsnotstep() {
  local p
  ckpt after_build
  sleep 100 & p=$! # sleep: a stand-in for the test run the live record names, alive so only the step can refuse it; killed below
  jq -cn --argjson p "$p" '{step: "test", at: (now | todate), pid: $p}' > "$FXWT.live"
  fx_in 'record c7 7 start ok "{\"of\":\"review\"}"'
  skip c7 land; [ "$SKRC" = 4 ] || { kill "$p"; fail "skip-tests land on a card in its review was not refused with exit 4 (exit $SKRC): $(cat "$T/$CASE/skip.out")"; }
  fx_in 'record c7 7 start ok "{\"of\":\"test\",\"before\":\"review\"}"'
  skip c7 fix; [ "$SKRC" = 4 ] || { kill "$p"; fail "skip-tests fix on a card in its run before review was not refused with exit 4 (exit $SKRC): $(cat "$T/$CASE/skip.out")"; }
  skip c7 land; [ "$SKRC" = 4 ] || { kill "$p"; fail "skip-tests land on a card in its run before review was not refused with exit 4 (exit $SKRC): $(cat "$T/$CASE/skip.out")"; }
  kill -0 "$p" 2>/dev/null && [ ! -e "$FXWT.skiptests" ] || { kill "$p"; fail "a refused skip-tests wrote $FXWT.skiptests or ended the process its live record names"; }
  kill "$p"; wait "$p" 2>/dev/null
  skip c7 stop; [ "$SKRC" = 2 ] || fail "skip-tests with neither land nor fix did not exit 2 (exit $SKRC): $(cat "$T/$CASE/skip.out")"
}

# Bug it catches: skip-tests fix refused a run whose failures the engine had. These were the first try's failures,
# which the run again moved to <worktree>.first and cleared from the logs, or a file stopped by its own time limit,
# logged `-- timeout`, not `-- FAIL`. Card c7 is in its Test step's run (its start line, and a live record that names
# a running process). fix is taken with each.
t_skiptestsfixfirst() {
  local p what
  ckpt after_build
  fx_in 'record c7 7 start ok "{\"of\":\"test\"}"'
  mkdir -p "$FXWT.testlog" && : > "$FXWT.test" || fail "the output and log folder of c7's run could not be made" # as tests() makes them as the run starts
  echo '{"exit":1,"failures":{"of":1,"files":[{"file":"a.test.sh","cases":[]}],"timeout":null}}' > "$FXWT.first"
  for what in 'a failure of its first try' 'a file past its own time limit'; do
    sleep 100 & p=$! # sleep: a stand-in for the test run the live record names, ended by the TERM of skip-tests
    jq -cn --argjson p "$p" '{step: "test", at: (now | todate), pid: $p}' > "$FXWT.live"
    skip c7 fix
    [ "$SKRC" = 0 ] && [ "$(cat "$FXWT.skiptests" 2>/dev/null)" = fix ] \
      || { kill "$p"; fail "skip-tests fix on a run with $what was refused (exit $SKRC): $(cat "$T/$CASE/skip.out")"; }
    wait "$p" 2>/dev/null
    rm -f "$FXWT.first" "$FXWT.skiptests"; printf '%s\n' '== a.test.sh' '-- timeout a.test.sh' > "$FXWT.testlog/files"
  done
}

# Bug it catches: skip-tests fix after a first try in which a.test.sh and b.test.sh went past their own time limit
# (ownLimit) gave a fix round whose brief named neither when the run again did not: the brief listed only the failed
# files, and its output tail is the run again's. The run again fails a case of b.test.sh and names no a.test.sh. The
# brief lists b.test.sh's case once and a.test.sh as past its own time limit.
t_skiptestsfixlimit() {
  ckpt after_build
  echo '{"exit":124,"failures":{"of":2,"files":[],"timeout":null,"ownLimit":["a.test.sh","b.test.sh"]}}' > "$FXWT.first" \
    && printf '%s\n' '== b.test.sh' 'FAIL [two]: it broke' > "$FXWT.test" || fail "c7's first try and run again could not be written"
  fx_in 'o=$(ownfails "$FXWT" "{\"of\":1,\"files\":[{\"file\":\"b.test.sh\",\"cases\":[{\"name\":\"two\",\"line\":\"FAIL [two]: it broke\"}]}],\"timeout\":null}") \
    && testfixprompt CARD "$FXWT" 1 "$o" > "$T/$CASE/prompt"'
  [ "$RC" = 0 ] || fail "the fix round's brief could not be made (exit $RC): $(cat "$T/$CASE/run.out")"
  local got want=$'- b.test.sh: FAIL [two]: it broke\n- a.test.sh: went past its own time limit'
  got=$(sed -n '/^# The failing cases/,/^$/p' "$T/$CASE/prompt" | sed '1d;$d')
  [ "$got" = "$want" ] || fail "for a first try with ownLimit a.test.sh and b.test.sh and a run again failing b.test.sh's case two, the fix brief lists $got, not: $want"
}

# Bug it catches (a self-heals finding): the owner stopped the run again before any case failed, so the first try's
# time-out of a.test.sh (ownLimit) is the only reason skip-tests fix is offered, and no failed file comes with it.
# t_skiptestsfixlimit always gives a failed case, so a brief that listed the timed-out files only beside a failed file
# passed it. The brief lists a.test.sh as past its own time limit.
t_skiptestsfixlimitonly() {
  ckpt after_build
  echo '{"exit":124,"failures":{"of":1,"files":[],"timeout":null,"ownLimit":["a.test.sh"]}}' > "$FXWT.first" \
    && printf '%s\n' '== a.test.sh' > "$FXWT.test" || fail "c7's first try and run again could not be written"
  fx_in 'o=$(ownfails "$FXWT" "{\"of\":1,\"files\":[],\"timeout\":null}") && testfixprompt CARD "$FXWT" 1 "$o" > "$T/$CASE/prompt"'
  [ "$RC" = 0 ] || fail "the fix round's brief could not be made (exit $RC): $(cat "$T/$CASE/run.out")"
  local got
  got=$(sed -n '/^# The failing cases/,/^$/p' "$T/$CASE/prompt" | sed '1d;$d')
  [ "$got" = '- a.test.sh: went past its own time limit' ] \
    || fail "for a first try with ownLimit a.test.sh, files [], and a run again stopped before any case failed, the fix brief lists '$got', not: - a.test.sh: went past its own time limit"
}

# Bug it catches: the Board's Skip tests buttons (On the belt) followed the card's step and its run's live count of
# failed cases, not what skip-tests takes. Land showed on a card that waits for a test slot or runs its tests before
# its first review, and fix showed there too. Fix went away in the run again after a failed first try, and never came
# for a file past its own time limit. skipmodes() gives the modes from skiptests()'s own checks, and the snapshot's
# belt card carries them (acts). Card c7, in its Test step, in each of those states.
t_skiptestsmodes() {
  local p
  ckpt after_build
  fx_in 'record c7 7 start ok "{\"of\":\"test\"}"'
  # The run's output and log as tests() makes them, a.test.sh begun and not ended.
  mkdir -p "$FXWT.testlog" && : > "$FXWT.test" && echo '== a.test.sh' > "$FXWT.testlog/files" || fail "the output and log folder of c7's run could not be made"
  modes() { fx_in 'skipmodes c7 | paste -sd, -'; [ "$(cat "$T/$CASE/run.out")" = "$1" ] || { kill "$p" 2>/dev/null; fail "skipmodes of c7 $2: '$(cat "$T/$CASE/run.out")', not '$1'"; }; }
  jq -cn '{step: "test", at: (now | todate)}' > "$FXWT.live"
  p=''; modes '' 'waiting for a test slot (a live record with no pid)'
  sleep 100 & p=$! # sleep: a stand-in for the test run the live record names, killed below
  jq -cn --argjson p "$p" '{step: "test", at: (now | todate), pid: $p}' > "$FXWT.live"
  modes land 'in its run with no failure yet'
  echo '{"exit":1,"failures":{"of":1,"files":[{"file":"a.test.sh","cases":[]}],"timeout":null}}' > "$FXWT.first"
  modes land,fix 'in the run again after a failed first try'
  # No shut: the checkpoint's worktree line names no process of c7's, and shut leaves such a card as it is.
  [ "$(loop snapshot --fresh | jq -c '.belt[] | select(.card == "c7") | .acts')" = '["land","fix"]' ] \
    || { kill "$p"; fail "the snapshot's belt card c7 has not acts [\"land\",\"fix\"]: $(loop snapshot --fresh | jq -c '.belt[] | select(.card == "c7")')"; }
  rm -f "$FXWT.first"; printf '%s\n' '== a.test.sh' '-- timeout a.test.sh' > "$FXWT.testlog/files"
  modes land,fix 'with a file past its own time limit'
  fx_in 'record c7 7 start ok "{\"of\":\"test\",\"before\":\"review\"}"'
  modes '' 'in its run before its first review'
  kill "$p"; wait "$p" 2>/dev/null || : # its exit is the TERM's
}

# Bug it catches: skip-tests land on the run of a card that waits at its claim, with batches on, was taken as a failed
# run. The card went to a fix round, or ran its tests again at the next look. Its run ends on land: its test line is
# skipped by the owner, the land holds for its change (<worktree>.ownland), and the next looks of its wait run no test.
t_skiptestswaitland() {
  waitskip land settle
  [ "$RC" = 8 ] || fail "#8 did not wait on through three looks after skip-tests land: exit $RC: $(cat "$T/$CASE/run.out")"
  [ "$(grep -c . "$STUB/tests")" = 1 ] || fail "#8 ran its tests again as it waited after skip-tests land: $(grep -c . "$STUB/tests") runs"
  [ "$(jq -r 'select(.card == "c8-8" and .step == "test") | [.result, .skipped] | @tsv' "$ST/cards.jsonl")" = $'skipped\towner' ] \
    || fail "#8's test line is not one line skipped by the owner: $(jq -c 'select(.card == "c8-8" and .step == "test")' "$ST/cards.jsonl")"
  [ -s "$CARDS/c8-8.ownland" ] || fail "the owner's land does not hold for #8's change after its wait: no $CARDS/c8-8.ownland"
}

# Bug it catches: skip-tests fix on the run of a card that waits at its claim reached cardfailed() as an ordinary failed
# run. cardlanding() cleared the owner's fix, so the run was read as one with no result, or run on main or on a moved
# main again. cardlanding() gives cardfailed() the run's exit with the owner's fix kept.
t_skiptestswaitfix() {
  waitskip fix cardlanding
  grep -Eqx 'cardfailed: rc [1-9][0-9]*, the owner fix' "$T/$CASE/run.out" \
    || fail "cardfailed() did not get #8's run with the owner's fix after its wait: exit $RC: $(cat "$T/$CASE/run.out")"
  [ "$(grep -c . "$STUB/tests")" = 1 ] || fail "#8's run that skip-tests fix ended ran again: $(grep -c . "$STUB/tests") runs"
}

# Bug it catches: skip-tests on a batch's run was lost. batch() split the batch and ran its halves again, and the card
# went on as one that broke the batch. #7 makes a batch with #8 (batch(), as cardtest() calls it, #8 marked taken), and
# the owner's land ends its first run. No half runs, #8 is out of the batch, #7's worktree holds its own change, and the
# owner's land goes back to cardtest() with no mate.
t_skiptestsbatch() {
  setup '[]'; tune '.landBatch = 8'; skipend land
  twocards 'echo seven >> a.txt' 'echo eight > c.txt'
  echo '{}' > "$CARDS/c8-8.batch"
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  fx_in 'cd "$R" || exit 9; W=$CARDS/c7-7; p=$(cardpatch "$W")
    batch c7-7 "$W" c7-7 c8-8; b=$?; [ "$(cardpatch "$W")" = "$p" ] && s=yes || s=no
    echo "batch: $([ $b = 0 ] && echo passed || echo failed), mates ${mates[*]:-none}, the owner $TEST_OWNSKIP, its own change $s"'
  grep -qx 'batch: failed, mates none, the owner land, its own change yes' "$T/$CASE/run.out" \
    || fail "batch() did not end on the owner's land with no mate and the card's own change: $(cat "$T/$CASE/run.out")"
  [ "$(grep -c . "$STUB/tests")" = 1 ] || fail "the batch's run that skip-tests land ended ran again: $(grep -c . "$STUB/tests") runs"
  [ ! -e "$CARDS/c8-8.batch" ] || fail "#8 stayed in the batch whose run skip-tests ended: $(cat "$CARDS/c8-8.batch")"
}

# Bug it catches: the owner's land did not hold once another card landed during the run. The Test step's next pass on
# the moved main (cardlanding() after the fit onto main) ran the tests again, and the card could land with no owner-skip
# reason. c7's run ends on land; main moves and c7's change goes onto it; the next pass runs no test and ends as skipped
# by the owner.
t_skiptestslandmoved() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo seven >> a.txt' b.txt base; skipend land
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  fx_in 'cd "$R" || exit 9; c=c7 n=7 wt=$FXWT issue="{}" sprompt="" br="" parsecheck="" tmain="" away="" apart="" me=$$ cmsg=x mates=() mainsec=0 waitsec=0
    lintgate() { return 0; }; contractgate() { return 0; }; pushgate() { return 0; }; checks() { :; }; treecheck() { :; }; orderfix() { :; }; gather() { return 1; }
    onepass() { go=end; cardtest; echo "pass $1: go=$go rc=$rc $([ "$tskip" = "$TESTSKIPOWNER" ] && echo "skipped by the owner" || echo "tskip $tskip")"; }
    onepass 1; echo nine > c.txt && git add c.txt && git commit -qm "main moves" && git -C "$wt" checkout -q --detach "$BRANCH" || exit 9; onepass 2'
  [ "$(grep '^pass' "$T/$CASE/run.out" | paste -sd '|')" = 'pass 1: go= rc=0 skipped by the owner|pass 2: go= rc=0 skipped by the owner' ] \
    || fail "the Test step did not end as skipped by the owner before and after main moved: $(cat "$T/$CASE/run.out")"
  [ "$(grep -c . "$STUB/tests")" = 1 ] || fail "the Test step ran the tests again on the moved main after skip-tests land: $(grep -c . "$STUB/tests") runs"
}

# Bug it catches: skip-tests land on the batch's run again on a moved main (rebatch() 3: a product check failed on the
# batch's change there) was lost. cardtest() checked the owner's decision before that run only, so the card went to
# cardfailed() with a failed exit. c7's batch with c8 has run (mates set); rebatch() asks for the run again, and the
# owner's land ends it: the Test step ends as skipped by the owner, rc 0, and the land holds for c7's change.
t_skiptestslandrebatch() {
  setup '[]'; tune '.landBatch = 8'; skipend land
  twocards 'echo seven >> a.txt' 'echo eight > c.txt'
  echo '{}' > "$CARDS/c8-8.batch"
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  fx_in 'cd "$R" || exit 9; c=c7-7 n=7 wt=$CARDS/c7-7 issue="{}" sprompt="" br="" parsecheck="" tmain="" away="" apart="" me=$$ cmsg=x mates=(c7-7 c8-8) mainsec=0 waitsec=0
    lintgate() { return 0; }; contractgate() { return 0; }; pushgate() { return 0; }; checks() { :; }; treecheck() { :; }; orderfix() { :; }; gather() { return 1; }
    testedhere() { return 0; }; rebatch() { mates=(c7-7 c8-8); return 3; }
    go=end; cardtest; echo "pass: go=$go rc=$rc $([ "$tskip" = "$TESTSKIPOWNER" ] && echo "skipped by the owner" || echo "tskip $tskip")"'
  grep -qx 'pass: go= rc=0 skipped by the owner' "$T/$CASE/run.out" \
    || fail "the Test step did not end as skipped by the owner after skip-tests land on the batch's run again: $(cat "$T/$CASE/run.out")"
  [ "$(grep -c . "$STUB/tests")" = 1 ] || fail "the batch's run again that skip-tests land ended ran again: $(grep -c . "$STUB/tests") runs"
  [ -s "$CARDS/c7-7.ownland" ] || fail "the owner's land does not hold for c7's change: no $CARDS/c7-7.ownland"
}

# Bug it catches: skip-tests fix on a run whose main moved meanwhile went onto main and ran again, not to a fix round,
# and the failures of its first try (<worktree>.first: the run again took its logs) did not reach the fix round. c7's
# run again ends on fix, with a.test.sh failed in its first try, and main has moved. cardfailed() records the fail line,
# skipped by the owner, naming a.test.sh; it fits nothing onto main, runs nothing on main, and gives the fix session
# that failure.
t_skiptestsfixmoved() {
  setup "[$(issue 7 2026-01-01)]"; fx_wt 'echo seven >> a.txt' b.txt base
  git -C "$R" commit -q --allow-empty -m "main moves" || fail "main could not move"
  echo '{"exit":1,"failures":{"of":1,"files":[{"file":"a.test.sh","cases":[]}],"timeout":null}}' > "$FXWT.first"
  # The run again had begun a.test.sh when the owner's TERM ended it: its log names it, with no end.
  mkdir -p "$FXWT.testlog" && : > "$FXWT.test" && echo '== a.test.sh' > "$FXWT.testlog/files" || fail "the run's output and log could not be made"
  # shellcheck disable=SC2016 # expanded by fx_in's eval
  fx_in 'cd "$R" || exit 9; c=c7 n=7 wt=$FXWT rc=1 own="" sec=1 tfix="" tmain="" repaired="" issue="{}" sprompt="" br="" mates=() TEST_OWNSKIP=fix
    depsmissing() { :; }; verdicts() { echo "verdicts ran"; return 1; }; settle() { echo "settle ran"; return 1; }; redbrief() { :; }; began() { :; }
    testrulespass() { :; }; giveway() { :; }; testattempt() { :; }; block() { echo "block: $4"; }
    session() { printf "%s" "$2" > "$T/$CASE/fixbrief"; echo "a fix session"; return 1; }
    cardfailed'
  ! grep -q -e 'settle ran' -e 'verdicts ran' "$T/$CASE/run.out" || fail "the run skip-tests fix ended went onto main or ran on main: $(cat "$T/$CASE/run.out")"
  grep -qx -- '- a.test.sh' "$T/$CASE/fixbrief" 2>/dev/null || fail "the fix round's brief does not give the failure of the first try: $(cat "$T/$CASE/fixbrief" 2>&1)"
  [ "$(jq -c 'select(.card == "c7" and .step == "test") | [.result, .skipped, [.failures.files[].file]]' "$ST/cards.jsonl")" = '["fail","owner",["a.test.sh"]]' ] \
    || fail "c7's test line is not a fail skipped by the owner naming a.test.sh: $(jq -c 'select(.card == "c7" and .step == "test")' "$ST/cards.jsonl")"
}

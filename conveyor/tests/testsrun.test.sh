#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#2967): `conveyor.sh tests run <test file>...` (commands/tests.sh, suiterun() of lib/suiterecord.sh)
# runs chosen test files of main one at a time on a test slot and records their results in the record of suite runs.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Main commits three test files, t/a.test.sh, t/b.test.sh and t/w.test.sh, and the pack marks t/w.test.sh wholeOnly;
# the record of suite runs holds one earlier line. The host has a pool of the case's own of one test slot
# ($T/$CASE/slots, as trsetup of helpers/testactrun.sh makes one), so the slot a run takes can be seen. The pack's
# test.fileCommand runs $STUB/test-cmd (the fixture's filemode()), which here keeps each file it is given ($STUB/ran),
# the list it is told to run ($STUB/ran-list), whether slot 1 is held while it runs ($STUB/held) and the run's time
# limit (<worktree>.limit, testonce(): $STUB/limit); times
# t/a.test.sh at 3.5 s and 2.25 CPU s and passes it. Any other file, by $STUB/b-mode: with none, it fails, timed at
# 1 s with no CPU time; `notrun`, it logs the file as kept from starting by a host problem, as the pack's runner does
# when the test temp space has no room; `hold`, it writes to the FIFO $STUB/started and waits on the FIFO $STUB/never.
trunsetup() {
  export XDG_CONFIG_HOME=$T/$CASE/config
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo "{\"testSlots\": 1, \"testSlotsDir\": \"$T/$CASE/slots\"}" > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the host file was not written"
  setup '[]'
  mkdir -p "$R/t" && for f in a b w; do echo : > "$R/t/$f.test.sh"; done && git -C "$R" add -A && git -C "$R" commit -qm tests \
    || fail "main's test files could not be committed"
  tune '.test.files["t/w.test.sh"].wholeOnly = true'
  cat > "$STUB/test-cmd" <<'EOF'
echo "$CONVEYOR_TEST_FILE" >> "$STUB/ran"; cat "$CONVEYOR_TEST_RERUN" >> "$STUB/ran-list"
if flock -n "$STUB/../slots/1" true; then echo free; else echo held; fi >> "$STUB/held"
cat "${CONVEYOR_TEST_RERUN%.rerun}.limit" >> "$STUB/limit"
if [ "$CONVEYOR_TEST_FILE" = t/a.test.sh ]; then printf 'TESTRUN sec\t%s\t3.5\t2.25\n' "$CONVEYOR_TEST_FILE" > "$CONVEYOR_TEST_LOG/a.log"; exit 0; fi
case $(cat "$STUB/b-mode" 2>/dev/null) in
  notrun) printf 'TESTRUN host\t%s\tno room in the test temp space\n-- notrun %s\n' "$CONVEYOR_TEST_FILE" "$CONVEYOR_TEST_FILE" > "$CONVEYOR_TEST_LOG/other.log"; exit 1 ;;
  hold) echo started > "$STUB/started"; read -r _ < "$STUB/never"; exit 0 ;;
esac
printf 'TESTRUN sec\t%s\t1\n' "$CONVEYOR_TEST_FILE" > "$CONVEYOR_TEST_LOG/other.log"; exit 1
EOF
  echo '{"time":"2026-12-01T00:00:00Z","how":"full","sha":"abc","wall":10,"files":{"t/a.test.sh":{"result":"ok","sec":1,"cpu":1}}}' > "$ST/suiteruns.jsonl"
  cp "$ST/suiteruns.jsonl" "$T/$CASE/was"
}

# Bug it catches: a run of chosen files left no record, ran a file more than one time or with other files, ran a file
# with no test slot (beside the cards' runs), ran a file the pack marks wholeOnly, or ran without the pack's tunables
# (no names(): LIVE and TEST_TIMEOUT unset, so watch() lost a long file's result). Each of the two files runs one
# time, alone, on the held slot, with the pack's testTimeout (4321 s, at load factor 1) as its limit; the wholeOnly
# one does not run; one line of how hand on main's head records each
# result (ok and fail) with the runner's times; the run's copy of main is gone. Then a file that a host problem kept
# from starting (no room in the test temp space) was recorded as fail: it is left out, and the file before it is kept.
t_testsrunstub() {
  local head out rc
  trunsetup; head=$(git -C "$R" rev-parse HEAD); tune '.tunables.testTimeout = 4321'
  out=$(CONVEYOR_LOAD_FACTOR=1 CONVEYOR_NOW=1764979200 loop tests run t/a.test.sh t/w.test.sh t/b.test.sh 2>&1); rc=$?
  [ "$(cat "$STUB/limit" 2>/dev/null)" = $'4321\n4321' ] \
    || fail "tests run t/a.test.sh t/w.test.sh t/b.test.sh did not run each file with the pack's testTimeout 4321 as its limit (its tunables not loaded): $(cat "$STUB/limit" 2>&1)"
  [ $rc = 1 ] && [[ $out == *'t/w.test.sh not run: the pack marks it wholeOnly'* ]] \
    || fail "tests run t/a.test.sh t/w.test.sh t/b.test.sh, b failing, did not exit 1 naming the wholeOnly file it skipped: rc $rc, $out"
  [ "$(cat "$STUB/ran" 2>/dev/null)" = $'t/a.test.sh\nt/b.test.sh' ] && [ "$(cat "$STUB/ran-list" 2>/dev/null)" = $'fail\tt/a.test.sh\nfail\tt/b.test.sh' ] \
    || fail "tests run did not run t/a.test.sh then t/b.test.sh, each one time and alone: ran $(cat "$STUB/ran" 2>&1), lists $(cat "$STUB/ran-list" 2>&1); output $out"
  [ "$(cat "$STUB/held" 2>/dev/null)" = $'held\nheld' ] && flock -n "$T/$CASE/slots/1" true \
    || fail "tests run t/a.test.sh t/w.test.sh t/b.test.sh did not hold the test slot while each file ran, or kept it after: $(cat "$STUB/held" 2>&1)"
  [ "$(sed -n 1p "$ST/suiteruns.jsonl")" = "$(cat "$T/$CASE/was")" ] && [ "$(wc -l < "$ST/suiteruns.jsonl")" = 2 ] \
    && [ "$(tail -n 1 "$ST/suiteruns.jsonl")" = "$(jq -cn --arg s "$head" '{time: "2025-12-06T00:00:00Z", how: "hand", sha: $s, wall: null,
      files: {"t/a.test.sh": {result: "ok", sec: 3.5, cpu: 2.25}, "t/b.test.sh": {result: "fail", sec: 1, cpu: null}}}')" ] \
    || fail "tests run did not append one line of how hand on main's head with each file's result and times: $(cat "$ST/suiteruns.jsonl"); output $out"
  [ -z "$(ls -A "$T/$CASE/cards/testsrun" 2>/dev/null)" ] && ! git -C "$R" worktree list | grep -qF "$T/$CASE/cards/testsrun/" \
    || fail "tests run left its copy of main: $(ls -A "$T/$CASE/cards/testsrun"; git -C "$R" worktree list)"
  echo notrun > "$STUB/b-mode"; tail -n 1 "$ST/suiteruns.jsonl" > "$T/$CASE/last"
  out=$(CONVEYOR_NOW=1764979200 loop tests run t/a.test.sh t/b.test.sh 2>&1); rc=$?
  [ $rc = 1 ] && [[ $out == *'t/b.test.sh did not run'*'no room in the test temp space'* ]] && [ "$(wc -l < "$ST/suiteruns.jsonl")" = 3 ] \
    && [ "$(tail -n 1 "$ST/suiteruns.jsonl")" = "$(jq -c '.files = {"t/a.test.sh": .files["t/a.test.sh"]}' "$T/$CASE/last")" ] \
    || fail "tests run t/a.test.sh t/b.test.sh, b kept from starting by the host, did not exit 1 saying so and record t/a.test.sh alone: rc $rc, $out; $(tail -n 1 "$ST/suiteruns.jsonl")"
}

# Bug it catches: a `tests run` stopped while a file ran left its copy of main and the slot behind, and lost the
# results of the files that had ended. Once t/b.test.sh runs (the FIFO $STUB/started), the command gets TERM: it exits
# 1, records t/a.test.sh alone, ends the file that ran, frees the slot and removes its copy of main.
t_testsrunstopped() {
  local p rc
  trunsetup; echo hold > "$STUB/b-mode"; mkfifo "$STUB/started" "$STUB/never" || fail "the FIFOs could not be made"
  # A real process of the command, not a call of suiterun(): only a process can get the signal from outside.
  CONVEYOR_NOW=1764979200 CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" tests run t/a.test.sh t/b.test.sh > "$T/$CASE/out" 2>&1 & p=$!
  timeout "$(loadlimit 60)" head -n 1 "$STUB/started" > /dev/null || { kill "$p" 2>/dev/null; fail "t/b.test.sh did not start: $(cat "$T/$CASE/out")"; }
  kill -TERM "$p"; wait "$p"; rc=$?
  [ $rc = 1 ] && grep -q 'stopped while t/b.test.sh ran' "$T/$CASE/out" && [ "$(wc -l < "$ST/suiteruns.jsonl")" = 2 ] \
    && [ "$(tail -n 1 "$ST/suiteruns.jsonl" | jq -c '[.how, .wall, (.files | keys)]')" = '["hand",null,["t/a.test.sh"]]' ] \
    || fail "tests run t/a.test.sh t/b.test.sh, stopped by TERM in t/b.test.sh, did not exit 1 and record t/a.test.sh alone: rc $rc, $(cat "$T/$CASE/out"); $(cat "$ST/suiteruns.jsonl")"
  flock -n "$T/$CASE/slots/1" true && [ -z "$(ls -A "$T/$CASE/cards/testsrun" 2>/dev/null)" ] && ! git -C "$R" worktree list | grep -qF "$T/$CASE/cards/testsrun/" \
    || fail "tests run, stopped by TERM, kept the slot or its copy of main: $(ls -A "$T/$CASE/cards/testsrun" 2>&1; git -C "$R" worktree list)"
}

# Bug it catches: a call over the limit, a path that is not a test file of main, a file named twice, or a call of only
# wholeOnly files ran files (or recorded an empty run) before it was refused. Each is refused (2), naming why, with no
# file run and nothing recorded. A call of exactly 400 files passes the limit (an off-by-one limit refused it): it is
# refused only for its file named a second time.
t_testsrunrefused() {
  local out rc a many
  trunsetup; mapfile -t many < <(for _ in $(seq 401); do echo t/a.test.sh; done)
  for a in 'more than 400:'"${many[*]}" 'is not a test file of main:t/a.test.sh t/x.test.sh' 'named a second time:t/a.test.sh t/b.test.sh t/a.test.sh' \
    'no test file to run:t/w.test.sh' 'named a second time:'"${many[*]:1}"; do
    # shellcheck disable=SC2086 # the words after the colon are the files named
    out=$(loop tests run ${a#*:} 2>&1); rc=$?
    [ $rc = 2 ] && [[ $out == *"${a%%:*}"*'nothing run'* ]] && [ ! -e "$STUB/ran" ] && cmp -s "$ST/suiteruns.jsonl" "$T/$CASE/was" \
      || fail "tests run of '${a#*:}' (${#a} chars) was not refused (2) naming '${a%%:*}' with nothing run or recorded: rc $rc, $out; ran $(cat "$STUB/ran" 2>&1)"
  done
}

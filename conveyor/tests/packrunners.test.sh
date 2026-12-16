#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#3001): this repository's pack runners, each run by the engine function that calls it: the checks,
# .conveyor/checks.sh (test.checkCommand: donewhen.sh treecheck()); the one-file runner, .conveyor/test-file.sh
# (test.fileCommand: testrun.sh tests()); and the suite runner's list mode, .conveyor/test-full.sh (test.command:
# fulltest.sh suitereuse()), its runs of the engine's case files, its stop and its parallel mode's reap(), and the engine's case keeper's end
# (tests/lib.sh case_keep); and the browser guard the checks run,
# .conveyor/no-browser-tests.sh. Each case copies the runner from this checkout into the case's main. A pool worker
# (test.poolCommand: fileeach.sh fe_pool) is a stand-in that prints what docs/configuration.md tells a worker to print.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fulltest.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Main ($R) with this checkout's <path>... copied in and staged, from the checkout's root.
packcopy() { # <path>...
  local p
  for p in "$@"; do mkdir -p "$R/${p%/*}" && cp "$SRC/../$p" "$R/$p" && git -C "$R" add -f "$p" || fail "$p could not be copied into main"; done
}
# Stub df and python3 in $T/$CASE/bin: python3 fails (no host quota, share_quota), df shows room when <room test> holds.
roomstubs() { # <room test>
  local b=$T/$CASE/bin
  mkdir -p "$b" && printf '%s\n' '#!/usr/bin/env bash' "a=0; { $1; } && a=99999999" \
    "printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\\nstub 99999999 0 %s 0%% /stub\\n' \"\$a\"" > "$b/df" \
    && printf '#!/usr/bin/env bash\nexit 1\n' > "$b/python3" && chmod +x "$b/df" "$b/python3"
}

# Bug it catches: the function-name check read the case files from git's index, so a case file the change deletes but
# has not yet staged as deleted made fnclash.sh fail with "cannot read", and the checks failed with no name defined
# twice. Here the session deletes a.test.sh after the change is staged; the checks pass.
t_packcheckunstaged() {
  setup '[]'
  packcopy .conveyor/checks.sh conveyor/tools/fnclash.sh
  tune --arg c 'bash .conveyor/checks.sh' '.test.checkCommand = $c'
  # The fixture's main ignores conveyor/ (its state folder): these are added with -f, as the engine's files are tracked.
  mkdir -p "$R/conveyor/lib" "$R/conveyor/tests" && echo 'x_one() { :; }' > "$R/conveyor/lib/x.sh" && echo 'lib_one() { :; }' > "$R/conveyor/tests/lib.sh" \
    && echo 't_a() { :; }' > "$R/conveyor/tests/a.test.sh" && git -C "$R" add -f conveyor/lib/x.sh conveyor/tests || fail "main's engine files could not be made"
  fx_wt 'echo two >> a.txt'
  rm "$FXWT/conveyor/tests/a.test.sh" || fail "a.test.sh could not be deleted"
  fx_in "treecheck \"$FXWT\""
  [ "$RC" = 0 ] || fail "the checks failed on a case file deleted and not staged: $(cat "$T/$CASE/run.out")"
}
# Bug it catches: a run of one case of a Python test file (a test action's debug, the run again of a failed case) ran
# every case of the file: the one-file runner passed it no case. The `fail` line names case one alone; two must not run.
t_packfilepycase() {
  setup '[]'
  packcopy .conveyor/test-file.sh .conveyor/test-share.sh
  tune --arg c 'bash .conveyor/test-file.sh' '.test.fileCommand = $c'
  pyfx
  fx_in "tests \"$FXWT\" test.fileCommand alone"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/ran" 2>&1)" = one ] || fail "the run of case test_one alone ran other cases, or failed: $(cat "$T/$CASE/ran" "$T/$CASE/run.out" 2>&1)"
}
# Bug it catches (#3103): the one-file runner logged no `TESTRUN sec` line, so no card test line had times and Health
# warned "Test times: Not recorded" though the test command had no fault. A silent retry of one case must not
# count as a whole file or clear that warning. One
# run of the Python file through .conveyor/test-file.sh, its line written as the Test step writes it (tests(),
# slowtests(), slowrec(): cardtest() and passrec(), lib/cardland.sh), has the file's times, and untimed is 0.
t_packfiletimes() {
  local run
  setup '[]'
  packcopy .conveyor/test-file.sh .conveyor/test-share.sh conveyor/tools/testtime.sh
  pyfx
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  run='printf "fail\tt/x.test.py\ttest_one\n" > "'"$FXWT"'.rerun" && tests "'"$FXWT"'" test.fileCommand alone && slowtests "'"$FXWT"'" \
    && record c7 7 test pass "$(slowrec "'"$FXWT"'")"'
  fx_in "for i in 1 2 3 4; do record c7 7 test pass || exit 1; done; $run && jq -s \"\$UNTIMED untimed\" \"\$ST/cards.jsonl\""
  [ "$RC" = 0 ] && jq -se '. == [{}, {}]' "$FXWT.cpus" "$FXWT.clocks" >/dev/null && [ "$(tail -n 1 "$T/$CASE/run.out")" = 5 ] \
    || fail "5 test lines of runs that timed no file did not give untimed 5: exit $RC, $(tail -n 3 "$T/$CASE/run.out")"
  tune --arg c 'bash .conveyor/test-file.sh' '.test.fileCommand = $c'
  fx_in "$run && jq -s \"\$UNTIMED untimed\" \"\$ST/cards.jsonl\""
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = 0 ] \
    || fail "a run of the one-file runner gave a test line with no times (untimed not 0): exit $RC, $(tail -n 3 "$T/$CASE/run.out"), line $(tail -n 1 "$ST/cards.jsonl")"
  jq -e 'select(.step == "test") | .clocks | has("t/x.test.py")' <<<"$(tail -n 1 "$ST/cards.jsonl")" > /dev/null \
    || fail "the test line has no time of t/x.test.py: $(tail -n 1 "$ST/cards.jsonl")"
}
# Self-heals entry h343a1bc4bcde. Bug it catches: the one-file runner logged no `TESTRUN sec` line for an engine case
# file (.conveyor/test-file.sh, its share_casefile() branch), the files whose test lines Health warned had no times;
# t_packfiletimes runs a Python file alone. The runner is called directly in a copy of its checkout. The case file is a
# stand-in that writes its time to CONVEYOR_TEST_TIMES as the case runner's case_times() (conveyor/tests/lib.sh) does:
# the real runner, run from inside a case, would time this case's own runner, not the file.
# Follow-up of #3187, bug it catches: the case read the host's real temp space, so on a host with less free space than
# the default share needs the runner waited, logged `TESTRUN wait` and `TESTRUN start` before the time line, and the
# case failed at random. A df stub sets the room (python3 fails, so no host quota is read: share_quota): first ample,
# where the time line must be the only line (no start line with no wait before it); then none until the log has the
# wait line, with the default share and wait settings, where the three lines must come in that order.
t_packfilecasetime() {
  local k=$T/$CASE/pk b=$T/$CASE/bin out w=$'TESTRUN wait\tconveyor/tests/zz.test.sh' s=$'TESTRUN sec\tconveyor/tests/zz.test.sh\t2.5\t1.5'
  mkdir -p "$k/.conveyor" "$k/conveyor/tests" "$k/log" && cp "$SRC/../.conveyor/test-file.sh" "$SRC/../.conveyor/test-share.sh" "$k/.conveyor/" \
    && printf '%s\n' 'printf "zz.test.sh\t2.5\t1.5\n" > "$CONVEYOR_TEST_TIMES"; echo "ok zcase"' > "$k/conveyor/tests/zz.test.sh" \
    && roomstubs "[ -e '$T/$CASE/room' ] || grep -qs \$'^$w\$' '$k/log/test-file.log'" && touch "$T/$CASE/room" \
    || fail "the runner's checkout or its stubs could not be made"
  out=$(cd "$k" && PATH="$b:$PATH" CONVEYOR_TEST_LOG=$k/log bash .conveyor/test-file.sh conveyor/tests/zz.test.sh 2>&1) || fail "the one-file runner failed on the case file: $out"
  [ "$(cat "$k/log/test-file.log" 2>&1)" = "$s" ] \
    || fail "the one-file runner, with room, did not log the case file's time from its runner as its one line: $(cat "$k/log/test-file.log" 2>&1); output: $out"
  rm -f "$T/$CASE/room" "$k/log/test-file.log"
  out=$(cd "$k" && PATH="$b:$PATH" CONVEYOR_TEST_LOG=$k/log bash .conveyor/test-file.sh conveyor/tests/zz.test.sh 2>&1) || fail "the one-file runner failed on the case file after a wait for room: $out"
  [ "$(cat "$k/log/test-file.log" 2>&1)" = "$w"$'\nTESTRUN start\tconveyor/tests/zz.test.sh\n'"$s" ] \
    || fail "the one-file runner, after a wait for room, did not log its wait, its start and the case file's time in order: $(cat "$k/log/test-file.log" 2>&1); output: $out"
}
# Bug it catches: a Python test file run alone had no path to the engine code, so its `from pylib import ...` failed
# (as conveyor/pylib/tests/test_watchloop.py did); the suite's unit runner gives that path, the one-file runner did not.
t_packfilepypath() {
  setup '[]'
  packcopy .conveyor/test-file.sh .conveyor/test-share.sh
  tune --arg c 'bash .conveyor/test-file.sh' '.test.fileCommand = $c'
  # The fixture's main ignores conveyor/ (its state folder): the module is added with -f, as the engine's are tracked.
  mkdir -p "$R/conveyor/pylib" "$R/t" && : > "$R/conveyor/pylib/__init__.py" && printf 'NAME = "mark"\n' > "$R/conveyor/pylib/mark.py" \
    && git -C "$R" add -f conveyor/pylib || fail "main's pylib could not be made"
  fx_wt : t/p.test.py "import unittest
from pylib import mark
class P(unittest.TestCase):
    def test_imp(self): open('$T/$CASE/ran', 'a').write(mark.NAME + '\n')
if __name__ == '__main__':
    unittest.main()"
  printf 'fail\tt/p.test.py\ttest_imp\n' > "$FXWT.rerun"
  fx_in "tests \"$FXWT\" test.fileCommand alone"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/ran" 2>&1)" = mark ] || fail "the Python file run alone could not import pylib: exit $RC, $(cat "$T/$CASE/ran" "$T/$CASE/run.out" 2>&1)"
}
# Bug it catches: the one-file runner ran a Python helper of a tests folder (data that the test files import, as
# conveyor/pylib/tests/golden_snapshot_tests.py is) with python3, and it failed on its relative import. Its run now
# passes with nothing run.
t_packfilepyhelper() {
  setup '[]'
  packcopy .conveyor/test-file.sh .conveyor/test-share.sh
  tune --arg c 'bash .conveyor/test-file.sh' '.test.fileCommand = $c'
  mkdir -p "$R/t" || fail "main's t folder could not be made"
  fx_wt : t/golden_tests.py "from . import golden_data
CASES = golden_data.CASES"
  printf 'fail\tt/golden_tests.py\ttest_x\n' > "$FXWT.rerun"
  fx_in "tests \"$FXWT\" test.fileCommand alone"
  [ "$RC" = 0 ] && grep -q 'nothing to run' "$FXWT.test" || fail "the one-file runner ran a Python helper file: exit $RC, $(cat "$FXWT.test" 2>&1)"
}
# Bug it catches: the one-file runner failed (exit 2, no kind it knows) on the engine's CLI stub
# conveyor/tests/stubs/claude, which the default tests.patterns (tests/) take for a test file: a card that changed the
# stub failed its test step, and on main too (main red). Its run now passes with nothing run; any other file of a kind
# the runner does not know (a stub-like file elsewhere, another file in that folder, a *.test.* file) is still refused.
t_packfilestub() {
  setup '[]'
  packcopy .conveyor/test-file.sh .conveyor/test-share.sh
  tune --arg c 'bash .conveyor/test-file.sh' '.test.fileCommand = $c'
  # The tracked stub, for the runner to classify by its path, never run as a CLI.
  packcopy conveyor/tests/stubs/claude
  fx_wt :
  printf 'fail\tconveyor/tests/stubs/claude\n' > "$FXWT.rerun"
  fx_in "tests \"$FXWT\" test.fileCommand alone"
  [ "$RC" = 0 ] && grep -q 'nothing to run' "$FXWT.test" || fail "the one-file runner failed on a stub of a tests folder: exit $RC, $(cat "$FXWT.test" 2>&1)"
  local x
  mkdir -p "$FXWT/t/stubs"
  for x in t/a.test.rb t/stubs/claude conveyor/tests/stubs/other; do
    printf 'x\n' > "$FXWT/$x"
    (cd "$FXWT" && bash .conveyor/test-file.sh "$x") > /dev/null 2>&1
    [ $? = 2 ] || fail "the one-file runner passed $x, a file of a kind it cannot run"
  done
}
# Self-heals entry hc9963d7c8827. Bug it catches: the one-file runner refused (exit 2) a JSON fixture of a tests
# folder (conveyor/pylib/tests/steppills-card.fixture.json), which the default tests.patterns (tests/) take for a test
# file, so the card that changed it failed its test step. It now passes with nothing run; a .json named as a test file
# (*.test.json) is still refused. The runner is called directly: only its choice of kind is under test.
t_packfilejson() {
  setup '[]'
  packcopy .conveyor/test-file.sh .conveyor/test-share.sh
  fx_wt :
  mkdir -p "$FXWT/t/tests" && printf '{}\n' > "$FXWT/t/tests/card.fixture.json" && printf '{}\n' > "$FXWT/t/tests/a.test.json" \
    || fail "the JSON files could not be written"
  local out
  out=$(cd "$FXWT" && bash .conveyor/test-file.sh t/tests/card.fixture.json 2>&1) && [[ $out == *'nothing to run'* ]] \
    || fail "the one-file runner failed on a JSON fixture of a tests folder: $out"
  (cd "$FXWT" && bash .conveyor/test-file.sh t/tests/a.test.json) > /dev/null 2>&1
  [ $? = 2 ] || fail "the one-file runner passed t/tests/a.test.json, a JSON file named as a test file"
}
# Bug it catches: the one-file runner started a card's test file with no share of the temp space, so a file started
# when the space could not hold its share (the host file's testTmpMB), and wrote into what the belt needs. Here the
# share is larger than any space and the host file's testTmpWaitSec is 0: the file does not start.
# Bug it catches too (#3187): the runner logged no host line for a file it refused for want of room, so voidrun() took
# it for a failed test, and a card's test step that ran it again and saw it pass recorded it as flaky.
t_packfileshare() {
  setup '[]'
  packcopy .conveyor/test-file.sh .conveyor/test-share.sh
  tune --arg c 'bash .conveyor/test-file.sh' '.test.fileCommand = $c'
  pyfx
  # A share held by the outer suite makes the runner wait even with testTmpWaitSec 0.
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && jq -cn --arg d "$T/$CASE/slots" \
    '{testSlotsDir: $d, testTmpMB: 9999999, testTmpWaitSec: 0}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the host file could not be written"
  fx_in "tests \"$FXWT\" test.fileCommand alone; r=\$?; echo \"\$r\" > \"$T/$CASE/rc\"; voidrun \"$FXWT\" \"\$r\" > \"$T/$CASE/void\""
  RC=$(cat "$T/$CASE/rc" 2>/dev/null)
  [ "${RC:-0}" != 0 ] && [ ! -e "$T/$CASE/ran" ] || fail "the file started with no room for its temp-space share: exit $RC, $(cat "$T/$CASE/ran" "$T/$CASE/run.out" 2>&1)"
  grep -q "^exit [0-9]*: a problem of the host, not of a test: .*MB is free to this user under" "$T/$CASE/void" \
    || fail "a file not started for want of room in the temp space was read as a test result: $(cat "$T/$CASE/void" "$FXWT.test" "$T/$CASE/run.out" 2>&1)"
}
# Main ($R) with the one-file runner and a stand-in file t/s.sh, its `# timeout: 5` line, then <body>; the host file's
# testTmpMB 1 and testTmpWaitSec <wait>; and stubs on $T/$CASE/bin: df shows no free room until <room> seconds from
# the run's start (0: never), and python3 fails, so no quota is read (share_quota). The run, sharerun, is the engine's
# fileeach() of that file through the runner, as a card's test step runs it, with no shares folder and load factor 1.
sharefx() { # <wait> <room> <body>
  setup '[]'
  packcopy .conveyor/test-file.sh .conveyor/test-share.sh
  mkdir -p "$R/t" "$XDG_CONFIG_HOME/conveyor" \
    && printf '{"testTmpMB": 1, "testTmpWaitSec": %s}\n' "$1" > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && printf '# timeout: 5\n%s\n' "$3" > "$R/t/s.sh" \
    && roomstubs "! [ \"\$EPOCHSECONDS\" -lt \"\$(cat '$T/$CASE/room')\" ]" \
    || fail "the stand-in file or the stubs could not be made"
  SHAREROOM=$2; [ "$2" != 0 ] || SHAREROOM=999999999
}
# fileeach() of t/s.sh as sharefx made it; SEC: the seconds it took.
sharerun() {
  SEC=$SECONDS; echo $((EPOCHSECONDS + SHAREROOM)) > "$T/$CASE/room"
  fx_in "cd \"$R\" && export PATH=\"$T/$CASE/bin:\$PATH\" CONVEYOR_LOAD_FACTOR=1 CONVEYOR_TEST_SLOTS=/nonexistent && fileeach one 'bash .conveyor/test-file.sh' \"\$FILELIMIT\" \"\$LOADSCALE\" \"$T/$CASE/files.log\" t/s.sh"
  SEC=$((SECONDS - SEC))
}
# Bug it catches (#3085): the runner's wait for room in the temp space was written nowhere, so the file's time limit
# counted it: a file with a 5 s limit that waited 8 s for room, then ran 2 s of cases, timed out with no case failed.
# Its wait now goes to the wait file (share_take) and the limit leaves it out. Run by hand (no wait file named), the
# same file waits and passes, nothing written.
t_packsharewaitclock() {
  sharefx 30 8 'sleep 2' # sleep: the stand-in's cases must take run time under the limit
  sharerun
  [ "$RC" = 0 ] && grep -qx -- '-- ok t/s.sh' "$T/$CASE/run.out" && [ "$SEC" -ge 8 ] \
    || fail "the file that waited 8 s for room and ran 2 s did not pass under its 5 s limit (exit $RC, $SEC s): $(cat "$T/$CASE/run.out")"
  echo $((EPOCHSECONDS + 2)) > "$T/$CASE/room"
  (cd "$R" && unset CONVEYOR_TEST_SLOTWAIT && PATH="$T/$CASE/bin:$PATH" CONVEYOR_TEST_SLOTS=/nonexistent bash .conveyor/test-file.sh t/s.sh) > "$T/$CASE/hand.out" 2>&1 \
    || fail "the file run by hand after a wait for room failed: $(cat "$T/$CASE/hand.out")"
}
# Self-heals entry h8789b63cb58c. Bug it catches (#3085): the engine's runner began its slot wait at 0, so its first
# write to the wait file erased the wait for temp-space room that the file's runner had written there. The cases above
# run t/s.sh through plain bash, so no case ran the engine's runner with a wait file: here it runs one short case of
# this file (packnobrowser) as a file's run of its own, nested, since that runner is what is under test. The wait file
# is a FIFO this case holds open, so each write the runner makes stays in it, in order: it holds 7 s before, and
# each write, the first (as the slot wait begins) too, must hold 7 s or more. The 7 s come from the real writer,
# share_take, with its wait (share_room) stubbed to one that began 7 s ago: a share_take that wrote its wait to another
# file (self-heals entry h7c846a8624c7: a `.room` file was tried) leaves the runner 0 s to keep, and fails here too.
t_packslotwaitkeep() {
  local d=$T/$CASE w fd ws=()
  mkdir -p "$d" && mkfifo "$d/wait" && exec {fd}<>"$d/wait" && echo 0 >&"$fd" \
    && (. "$SRC/../.conveyor/test-share.sh" && share_room() { : "${SHARE_WAITAT:=$((EPOCHSECONDS - 7))}"; } \
      && CONVEYOR_TEST_SLOTWAIT=$d/wait share_take "$d/tmp") || fail "the wait file could not be made"
  # Put back for the runner; a timed read, since a share_take that wrote nothing leaves the FIFO empty, and an untimed
  # read in the runner would block until the case limit ends it.
  { read -r -t 2 w _ <&"$fd" && [[ $w =~ ^[0-9]+$ ]] && [ "$w" -ge 7 ] && echo "$w" >&"$fd"; } \
    || { exec {fd}>&-; fail "share_take did not write its 7 s wait for room to the wait file: ${w:-nothing}"; }
  CONVEYOR_SHELL_TEST_FILE=$SRC/tests/packrunners.test.sh CONVEYOR_SHELL_TEST_CASE=packnobrowser CONVEYOR_TEST_SLOTWAIT=$d/wait \
    bash "$SRC/conveyor.test.sh" > "$d/out" 2>&1 || { exec {fd}>&-; fail "the engine's runner of packnobrowser failed: $(cat "$d/out")"; }
  echo end >&"$fd"
  while read -r w _ <&"$fd" && [ "$w" != end ]; do ws+=("$w"); done
  exec {fd}>&-
  [ ${#ws[@]} -ge 2 ] || fail "the runner wrote the wait file ${#ws[@]} times, not at the slot wait's start and end: ${ws[*]}"
  for w in "${ws[@]}"; do [[ $w =~ ^[0-9]+$ ]] && [ "$w" -ge 7 ] || fail "the wait file held 7 s before the engine's runner, and its writes held ${ws[*]} s"; done
}
# Bug it catches: a case's keeper (case_keep, tests/lib.sh) ended its timer and its watch with TERM and then waited for
# them. Each is a subshell of the keeper, which traps TERM itself: a TERM that came before the subshell had set its own
# trap was lost, and that subshell then ran on, the timer to the case's limit and the watch until the worker ended, which
# waits for the keeper. A case that had passed never printed, and its file was stopped at its own limit (the same
# number) with one case short (snapshot.test.sh: snapstop, snapcliwait, snapbeltfollowup). The keeper now ends both with
# KILL, which no trap can lose. The lost TERM is a race; here the inner case stands in for it deterministically: it
# stops its keeper's timer and watch (STOP), so a TERM to them does nothing. Its run must still end, and pass.
t_packkeepkill() {
  local d=$T/$CASE rc=0 lim
  mkdir -p "$d"; lim=$(loadlimit 40) # under this file's limit; the unfixed keeper hangs past any
  PACK_KEEPSTOP=1 CONVEYOR_SHELL_TEST_FILE=$SRC/tests/packrunners.test.sh CONVEYOR_SHELL_TEST_CASE=packkeepstop \
    timeout "$lim" bash "$SRC/conveyor.test.sh" > "$d/out" 2>&1 || rc=$?
  [ "$rc" = 0 ] && grep -q 'ok.*packkeepstop\|packkeepstop.*ok' "$d/out" \
    || fail "the runner of a case whose keeper's timer and watch do not end on TERM did not end in $lim s with the case passed (exit $rc): $(cat "$d/out")"
}
# The inner case of t_packkeepkill: with PACK_KEEPSTOP set, it stops every other child of its keeper (its timer and its
# watch) and passes. Without it, as in a run of this file's cases and in t_packguardwake, it does nothing.
t_packkeepstop() {
  [ -n "${PACK_KEEPSTOP:-}" ] || return 0
  local me=$BASHPID c n=0 kids=()
  # This case is a subshell of its keeper, so $$ is the keeper, and case_kids lists the keeper's other children, by ps
  # (macOS has no /proc). The keeper starts its timer just after this case: then they are the watch and the timer.
  until mapfile -t kids < <(case_kids "$me"); [ ${#kids[@]} -ge 2 ] || [ $((n += 1)) -gt 100 ]; do sleep 0.05; done # sleep: the keeper tells no one when its timer starts
  [ "$n" -le 100 ] || fail "the keeper $$ had not 2 other children (its watch and its timer) in 5 s: ${kids[*]}"
  for c in "${kids[@]}"; do kill -STOP "$c"; done
}
# Bug it catches (#3229): once a case ended, its keeper (case_keep, tests/lib.sh) ended its guard with USR1 and waited
# for it. A USR1 that came after the guard's last look for traps and before its `read -t` began was not acted on until
# that read timed out: the keeper, the case's slot and its file waited the case's time limit and 3 s more after the
# case passed, and landas.test.sh and branch.test.sh, whose cases pass in about 100 s, were stopped at their own 300 s
# limit. The keeper now wakes the guard with a line on its clock FIFO, which waits there for a read that begins later.
# The lost USR1 is a race; here it is lost deterministically: the runner starts with USR1 ignored, which its keepers
# and guards inherit and cannot trap. Its one case (packkeepstop, PACK_KEEPSTOP unset) passes at once, so its run must
# end well before its guard's limit: this file's 120 s and 3 s, as tests/lib.sh sets the load factor to 1 for the
# runner it starts.
t_packguardwake() {
  local d=$T/$CASE rc=0 lim
  mkdir -p "$d"; lim=$(loadlimit 40) # under this file's limit, and under the time the unfixed guard reads for
  ( trap '' USR1; CONVEYOR_SHELL_TEST_FILE=$SRC/tests/packrunners.test.sh CONVEYOR_SHELL_TEST_CASE=packkeepstop \
    exec timeout "$lim" bash "$SRC/conveyor.test.sh" ) > "$d/out" 2>&1 || rc=$?
  [ "$rc" = 0 ] && grep -q 'ok.*packkeepstop\|packkeepstop.*ok' "$d/out" \
    || fail "the runner (started with USR1 ignored) of a case that passed at once did not end in $lim s with the case passed: its keeper waited for its guard (exit $rc): $(cat "$d/out")"
}
# Bug it would catch: a wait for room that moved the limit's end on for the cases' own time too, so a file whose cases
# run past the limit after the wait never timed out. Here they sleep 30 s after an 8 s wait: exit 124, timed out.
# The cases leave a mark as they begin: a timeout before it (the wait counted in the limit) does not pass.
t_packsharewaitlate() {
  sharefx 30 8 "touch '$T/$CASE/began'; sleep 30" # sleep: the stand-in's cases must run past the limit
  sharerun
  [ "$RC" = 124 ] && grep -q 'conveyor: t/s.sh timed out' "$T/$CASE/run.out" && [ -e "$T/$CASE/began" ] \
    && [ "$SEC" -ge 8 ] && [ "$SEC" -lt 30 ] \
    || fail "the file whose cases ran past their limit after a wait for room did not time out (exit $RC, $SEC s): $(cat "$T/$CASE/run.out")"
}
# Bug it catches: a wait for room was cut at half the file's limit, as the limit counted it, not at testTmpWaitSec.
# Now it runs to testTmpWaitSec (7 s, past the 5 s limit) and the file does not start, for want of room: its output
# names the wait, and the file did not time out.
t_packsharewaitcap() {
  sharefx 7 0 'sleep 1' # sleep: a body the refused file never runs
  sharerun
  [ "$RC" != 0 ] && [ "$RC" != 124 ] && [ "$SEC" -ge 7 ] && ! grep -q 'timed out' "$T/$CASE/run.out" \
    && grep -Eq 'test-file: t/s.sh did not start: .*; it waited [0-9]+ s for room' "$T/$CASE/run.out" \
    || fail "the wait for room did not end at testTmpWaitSec with the file refused and the wait named (exit $RC, $SEC s): $(cat "$T/$CASE/run.out")"
}
# Bug it catches: the one-file runner refused the host file's settings (testTmpWaitSec -1) and ran nothing, but logged
# no host line, so voidrun() (as `tests run`, suiterecord.sh suiterun(), reads it) took fileeach's `-- FAIL` for a
# failed test and the file was recorded as failed.
t_packfilehostbad() {
  setup '[]'
  packcopy .conveyor/test-file.sh .conveyor/test-share.sh
  tune --arg c 'bash .conveyor/test-file.sh' '.test.fileCommand = $c'
  pyfx
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && printf '{"testTmpWaitSec": -1}\n' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the host file could not be written"
  fx_in "tests \"$FXWT\" test.fileCommand alone; voidrun \"$FXWT\" \$? > \"$T/$CASE/void\""
  [ ! -e "$T/$CASE/ran" ] && grep -q "^exit [0-9]*: a problem of the host, not of a test: the host file's testTmpWaitSec" "$T/$CASE/void" \
    || fail "a file the host file kept from starting was read as a test result: $(cat "$T/$CASE/void" "$FXWT.test" "$T/$CASE/run.out" 2>&1)"
}
# Bug it catches: the split check (speedproof.sh) times an engine case file's start-up by a `fail` line naming the case
# conveyor-no-case, which no file has; the one-file runner passed that name on, the engine's runner refused it as an
# unknown case (exit 2), and the check fell back to test.splitAllowance. The file must get a case list of one space,
# with which the engine's runner runs no case (conveyor.test.sh SEL).
t_packfilenocase() {
  setup '[]'
  packcopy .conveyor/test-file.sh .conveyor/test-share.sh
  tune --arg c 'bash .conveyor/test-file.sh' '.test.fileCommand = $c'
  # The fixture's main ignores conveyor/ (its state folder): the case file is added with -f, as the engine's are tracked.
  mkdir -p "$R/conveyor/tests" && printf '%s\n' 't_real() { :; }' "printf '[%s]\\n' \"\$CONVEYOR_SHELL_TEST_CASE\" > '$T/$CASE/ran'" > "$R/conveyor/tests/b.test.sh" \
    && git -C "$R" add -f conveyor/tests/b.test.sh || fail "main's case file could not be made"
  fx_wt :
  printf 'fail\tconveyor/tests/b.test.sh\tconveyor-no-case\n' > "$FXWT.rerun"
  fx_in "tests \"$FXWT\" test.fileCommand alone"
  [ "$(cat "$T/$CASE/ran" 2>&1)" = '[ ]' ] || fail "the start-up run did not get an empty case list: $(cat "$T/$CASE/ran" "$T/$CASE/run.out" 2>&1)"
}
# Card c7's worktree, whose main holds t/x.test.py, a Python file of two cases that each add their name to
# $T/$CASE/ran, and whose run list names its case test_one as failed.
pyfx() {
  mkdir -p "$R/t" || fail "main's folder t could not be made"
  fx_wt : t/x.test.py "import unittest
class X(unittest.TestCase):
    def ran(self, c):
        open('$T/$CASE/ran', 'a').write(c + '\n')
    def test_one(self): self.ran('one')
    def test_two(self): self.ran('two')
if __name__ == '__main__':
    unittest.main()"
  printf 'fail\tt/x.test.py\ttest_one\n' > "$FXWT.rerun"
}
# Bug it catches: the change deleted .conveyor/test-changed.sh while main's pack, which the loop reads, still named it
# as test.checkCommand and test.fileCommand, so the card's checks and its one-file runs failed with "No such file".
# With main's old commands, the checks and a one-case run go through the hand-over to the new runners.
t_packoldpack() {
  setup '[]'
  packcopy .conveyor/test-changed.sh .conveyor/checks.sh .conveyor/test-file.sh .conveyor/test-share.sh
  tune '.test.checkCommand = "bash .conveyor/test-changed.sh --checks" | .test.fileCommand = "bash .conveyor/test-changed.sh --file"'
  pyfx
  fx_in "treecheck \"$FXWT\" && tests \"$FXWT\" test.fileCommand alone"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/ran" 2>&1)" = one ] || fail "main's old pack commands did not reach the new runners: $(cat "$T/$CASE/ran" "$T/$CASE/run.out" 2>&1)"
}
# Bug it catches: release-prep's rerun of some files (suitereuse()) reran too little. Since the reused run, a change of a
# test file alone reruns that file and the one that failed; a change of any other file makes the suite runner write no
# list, so the whole suite runs (exit 1). Each run of the list mode is on its own commit.
t_packfulllist() {
  local b c1 c2 r
  setup '[]'
  packcopy .conveyor/test-full.sh
  tune --arg c 'bash .conveyor/test-full.sh' '.test.command = $c | .test.full = $c'
  printf 'one\n' > "$R/src.sh" && printf ':\n' > "$R/t1.test.sh" && printf ':\n' > "$R/t2.test.sh" && git -C "$R" add -A \
    && git -C "$R" commit -qm base && b=$(git -C "$R" rev-parse HEAD) \
    && printf ':;\n' > "$R/t1.test.sh" && git -C "$R" commit -qam 'a test file' && c1=$(git -C "$R" rev-parse HEAD) \
    && printf 'two\n' > "$R/src.sh" && git -C "$R" commit -qam 'a source file' && c2=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" worktree add -q --detach "$T/$CASE/w1" "$c1" && git -C "$R" worktree add -q --detach "$T/$CASE/w2" "$c2" \
    || fail "the commits could not be made"
  r=$(jq -cn --arg s "$b" '{sha: $s, time: "2026-12-01T00:00:00Z", files: {"t1.test.sh": "ok", "t2.test.sh": "fail"}}')
  fx_in "printf '%s\n' '$r' > \"\$SUITES\"; suitereuse \"$T/$CASE/w1\" $c1 > /dev/null; echo \"one \$?\"; suitereuse \"$T/$CASE/w2\" $c2 > /dev/null; echo \"two \$?\""
  grep -qx 'one 0' "$T/$CASE/run.out" && [ "$(cat "$T/$CASE/w1.files" 2>&1)" = $'t1.test.sh\nt2.test.sh' ] \
    || fail "a change of a test file alone did not rerun it and the failed file: $(cat "$T/$CASE/w1.files" "$T/$CASE/run.out" 2>&1)"
  grep -qx 'two 1' "$T/$CASE/run.out" || fail "a change of a source file did not run the whole suite: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the suite runner's filter of the engine's case files (runpfr's ownlines) died on the stop's TERM to
# the run's process group, so what the engine's runner prints on that TERM (the stopped case's saved output,
# conveyor/tests/lib.sh) was lost. Here a stub engine runner says it is up through a FIFO, the test stops the suite's
# process group, and the line the stub prints on its TERM must be in the suite's output. The suite runs as a process
# of its own: only a real TERM to its group shows which of its pipe's ends live through it.
t_packfullterm() {
  local d=$T/$CASE out
  setup '[]'
  packcopy .conveyor/test-full.sh .conveyor/test-share.sh
  mkdir -p "$d" "$R/conveyor/tests" && mkfifo "$d/up" "$d/hold" || fail "the FIFOs could not be made"
  printf '%s\n' "trap 'echo \"stub: the output of the stopped case\"; exit 143' TERM" "echo up > '$d/up'" "cat '$d/hold' > /dev/null & wait" \
    > "$R/conveyor/conveyor.test.sh" && printf 't_one() { :; }\n' > "$R/conveyor/tests/fxa.test.sh" && printf 'conveyor/tests/fxa.test.sh\n' > "$d/files" \
    && git -C "$R" add -f conveyor || fail "the stub runner could not be made"
  # Read until every writer of the output ends, the filter too: a filter that outlives the stop has written its line.
  out=$(set -m; (cd "$R" && CONVEYOR_SUITE_FILES=$d/files exec bash .conveyor/test-full.sh) 2>&1 & p=$!; set +m
    read -t 60 -r _ <> "$d/up"; kill -TERM -- "-$p"; wait "$p")
  grep -qxF 'stub: the output of the stopped case' <<<"$out" || fail "the engine runner's output on the stop's TERM is not in the suite's output: $out"
}

# Bug it catches: in a --per-file-report run (the suite runner's run of the engine's case files) each case's record
# (results/<case>) named the engine's runner, not the case file whose `== <file>` block reports it, so the loop's
# record reader (RECJQ, lib/testrun.sh) dropped it. The engine is the scratch one of ftengine() with one case file, as
# the runner takes only a case file of its own tests/ folder. This runs the engine's runner itself: the record is
# written by run_case in the runner's own pool, which a direct call from inside a case cannot start.
t_packpfrrecord() {
  local e=$T/$CASE/eng/conveyor got
  ftengine "$T/$CASE/eng" && mkdir -p "$T/$CASE/log" || fail "the scratch engine could not be made"
  printf 't_pfrone() { :; }\n' > "$e/tests/pfrfx.test.sh" || fail "the case file could not be made"
  (cd "$e" && env -u CONVEYOR_SHELL_TEST_FILE -u CONVEYOR_SHELL_TEST_CASE -u CONVEYOR_TEST_FILE -u CONVEYOR_TEST_RED \
    -u CONVEYOR_TEST_SLOTWAIT -u CONVEYOR_TEST_FAILFAST -u CONVEYOR_TEST_TIMES CONVEYOR_TEST_LOG="$T/$CASE/log" \
    bash "$e/conveyor.test.sh" --per-file-report tests/pfrfx.test.sh) > "$T/$CASE/out" 2>&1 < /dev/null
  grep -qxF -- '-- ok tests/pfrfx.test.sh' "$T/$CASE/out" || fail "the runner did not report tests/pfrfx.test.sh as passed: $(cat "$T/$CASE/out")"
  got=$(jq -r .file "$T/$CASE/log/results/pfrone" 2>&1)
  [ "$got" = tests/pfrfx.test.sh ] || fail "the record of case pfrone names the file '$got', not tests/pfrfx.test.sh, its block's header: $(cat "$T/$CASE/out")"
}

# Bug it catches: a run that gives way (giveway) took its slot back and started its next file without asking again,
# so card B, which asked while the run waited in flock for card A to let the slot go, lost the slot to that file. The
# slots library is a stub (an ask is a file ask.<card>, open until that card holds slot 1). Cards A and B are real
# processes that wait in flock for slot 1, end their ask and write their name in order as they get it. A flock wrapper
# starts A when the run gives its slot up, and B, the weak point, once the run has its slot back but before giveway
# reads the asks again. B's turn must come before the file's: A B file. Without the fix the file runs first.
t_packfullgiveback() {
  local d=$T/$CASE
  setup '[]'
  packcopy .conveyor/test-full.sh .conveyor/test-share.sh
  mkdir -p "$d/bin" "$d/slots" && : > "$d/ask.A" && printf 'a.test.sh\n' > "$d/files" \
    && printf '%s\n' "slot_pool() { SLOT_DIR='$d/slots' SLOT_HOME_K=1 SLOT_TAG=''; exec {SLOT_HOME}>>\"\$SLOT_DIR/1\" && flock -w 5 \"\$SLOT_HOME\"; }" \
      "slot_askwaits() { compgen -G '$d/ask.*' > /dev/null; }" > "$d/slots.sh" \
    && printf 'echo file >> %q\n' "$d/order" > "$R/a.test.sh" && git -C "$R" add -f a.test.sh || fail "the stub slots could not be made"
  # The run's flock: the real one, then a card's start. A card closes the run's slot descriptor (the last word), so the
  # run's lock ends with the run, and holds the life lock shared, taken here before it starts, so the case can wait.
  cat > "$d/bin/flock" <<'EOF' || fail "the flock wrapper could not be made"
#!/usr/bin/env bash
fd=${*: -1}; "$GW_FL" "$@"; rc=$?
card() {
  : > "$GW_D/$1.go"; : > "$GW_D/ask.$1"
  exec 9>> "$GW_D/life" && "$GW_FL" -s 9 || exit 1
  ( eval "exec $fd>&-"; "$GW_FL" -w 30 "$GW_D/slots/1" bash -c 'rm -f "$1" && echo "$2" >> "$3"' _ "$GW_D/ask.$1" "$1" "$GW_D/order" ) \
    < /dev/null > /dev/null 2>&1 &
}
if [ "$1" = -u ]; then [ -e "$GW_D/A.go" ] || card A
elif [ $# = 1 ] && [ -e "$GW_D/A.go" ] && [ ! -e "$GW_D/B.go" ]; then card B; fi
exit "$rc"
EOF
  chmod +x "$d/bin/flock" || fail "the flock wrapper could not be made runnable"
  (cd "$R" && GW_FL=$(type -P flock) GW_D=$d PATH="$d/bin:$PATH" CONVEYOR_TEST_SLOTS=$d/slots.sh CONVEYOR_TEST_YIELD=$d/yield \
    CONVEYOR_SUITE_FILES=$d/files bash .conveyor/test-full.sh) > "$d/out" 2>&1
  flock -w 40 "$d/life" true || fail "cards A and B did not end"
  [ "$(cat "$d/order" 2>&1)" = $'A\nB\nfile' ] || fail "card B did not take the slot before the file started (order: $(cat "$d/order" 2>&1)): $(cat "$d/out")"
}

# Bug it catches: reap() in parallel mode, with no look of its own for a worker that ended before its wait began,
# left that worker to `wait -n`, which in a bash before 5.3 does not return a job that ended before it was called: it
# waited for the next file that runs instead. Two files at once: a.test.sh ends at once; the stub slot_take for
# b.test.sh returns only once the suite's shell has collected a's worker (kill -0 of its pid fails only then: a worker
# that has ended but is not collected still answers it), so when reap() waits, a is a job that `wait -n` of a bash
# before 5.3 no longer returns. The stub waits in a loop with no pause, as no event marks that collection, up to the case's limit;
# the host file sets testTmpMB to 1, so the space's free room (share_noroom) never makes the suite run one file at a
# time, which would leave b waiting for a c that has not started. b.test.sh waits for c.test.sh's word, and c starts only when reap() takes the ended a: without it b
# runs out its limit (20 seconds times the load factor) and fails. In bash 5.3 `wait -n` returns the ended job too, so there only a bash before 5.3
# shows the fault. The suite runs as a process: reap() is a part of its main loop, which no function call reaches.
t_packfullreapended() {
  local d=$T/$CASE rc lim
  setup '[]'; lim=$(loadlimit 20)
  packcopy .conveyor/test-full.sh .conveyor/test-share.sh
  mkdir -p "$d/slots" "$XDG_CONFIG_HOME/conveyor" && printf '{"testTmpMB": 1}\n' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && mkfifo "$d/go" && printf '%s\n' a.test.sh b.test.sh c.test.sh > "$d/files" \
    && printf '%s\n' "slot_pool() { SLOT_DIR='$d/slots' SLOT_N=4 SLOT_HOME='' SLOT_TAG=''; }" 'slot_held() { return 1; }' 'slot_free() { :; }' \
      'slot_mine() { :; }' \
      "slot_take() { TAKES=\$((\${TAKES:-0} + 1)); [ \"\$TAKES\" != 2 ] || { local s=\$SECONDS; while kill -0 \"\$!\" 2>/dev/null && [ \$((SECONDS - s)) -lt $lim ]; do :; done; }; }" \
      > "$d/slots.sh" \
    && echo : > "$R/a.test.sh" && printf 'read -r -t %s w <> %q && [ "$w" = go ]\n' "$lim" "$d/go" > "$R/b.test.sh" \
    && printf 'timeout %s sh -c %q _ %q\n' "$lim" 'echo go > "$1"' "$d/go" > "$R/c.test.sh" && git -C "$R" add -f a.test.sh b.test.sh c.test.sh \
    || fail "the stub slots and test files could not be made"
  (cd "$R" && CONVEYOR_SUITE_MODE=parallel CONVEYOR_SUITE_AT_ONCE=2 CONVEYOR_TEST_SLOTS=$d/slots.sh CONVEYOR_SUITE_FILES=$d/files \
    bash .conveyor/test-full.sh) > "$d/out" 2>&1; rc=$?
  [ "$rc" = 0 ] && grep -qxF -- '-- ok a.test.sh' "$d/out" && grep -qxF -- '-- ok b.test.sh' "$d/out" && grep -qxF -- '-- ok c.test.sh' "$d/out" \
    || fail "the run did not take the worker that ended before its wait, so b.test.sh waited for c.test.sh in vain (rc $rc): $(cat "$d/out")"
}

# Bug it catches: the browser guard's second pass split a line into words once, so a `$'shots'` inside a command
# substitution in double quotes stayed one word with its quotes, and a test that runs the shots command that way was
# not refused; and a second pass that split the words of the first split again read a quoted apostrophe ("'") before
# the command as a quote mark of its own, so `$'shots'` read `$shots`. The command's word is put together from $s, so
# this file's own line is not one the guard refuses.
t_packnobrowser() {
  local out s=shots
  setup '[]'
  packcopy .conveyor/no-browser-tests.sh conveyor/guards/lib/shell-words.sh
  # Staged: the fixture's .gitignore leaves conveyor/ out, and the guard reads the files git lists.
  mkdir -p "$R/conveyor/tests" && printf '%s\n' "out=\"\$(printf %s \"'\"; bash conveyor/conveyor.sh \$'$s' a b)\"" > "$R/conveyor/tests/x.test.sh" \
    && git -C "$R" add -f conveyor/tests/x.test.sh || fail "the test file could not be made"
  out=$(cd "$R" && bash .conveyor/no-browser-tests.sh 2>&1) && fail "the guard passed a test that runs \$'$s' in \"\$(...)\": $out"
  grep -qF "conveyor/tests/x.test.sh:1:out=" <<<"$out" || fail "the guard's refusal did not name the line: $out"
}

# Bug it catches (#3145): a file's own time limit was its `# timeout:` line times the load factor read once, as the
# run began, so a Spine file that a machine that got busier as it ran slowed was stopped, and passed when run again.
# The command filecmd() makes, run by the Test step's own testonce() with no factor given (CONVEYOR_LOAD_FACTOR unset,
# so loadlive() is 1), with loadfactor() reading $d/factor (1 at the start): each file raises it as it begins. A stub of
# loadfactor(), not of p_load: the run's lib/slots.sh loads lib/portable.sh again, over a p_load of the case's.
# a.test.sh (2 s line, factor 3: 6 s) runs 3 s and passes; b.test.sh (1 s line, factor 3: 3 s) runs on and is
# stopped at 3 s, its line naming that limit and factor. Both write the same factor atomically so parallel runs cannot
# overwrite each other's value (self-heals entry h67d82180aec5). Real seconds: the files must run past their line's limit.
t_packfilegrowlimit() {
  local d=$T/$CASE
  setup '[]'
  mkdir -p "$d/wt" "$d/wt.testlog" && echo 1 > "$d/factor" || fail "the run's folders could not be made"
  printf '# timeout: 2\nprintf "3\\n" > %q.$$ && mv -f %q.$$ %q; sleep 3\n' "$d/f" "$d/f" "$d/factor" > "$d/wt/a.test.sh" || fail "a.test.sh could not be made" # sleep: it must run past its line's limit, as a slowed file does
  printf '# timeout: 1\nprintf "3\\n" > %q.$$ && mv -f %q.$$ %q; sleep 30\n' "$d/f" "$d/f" "$d/factor" > "$d/wt/b.test.sh" || fail "b.test.sh could not be made" # sleep: it runs on until its grown limit stops it
  fx_in "unset CONVEYOR_LOAD_FACTOR; loadfactor() { cat '$d/factor'; }; cmd=\$(filecmd bash files) && TEST_FILES=\$'a.test.sh\nb.test.sh' && testonce '$d/wt' \"\$cmd\""
  grep -qxF -- '-- ok a.test.sh' "$d/wt.testlog/files" \
    && grep -qxF 'conveyor: b.test.sh timed out: it ran past its time limit, 3 s, and it was stopped there; the limit is its # timeout: line'"'"'s 1 s times the load factor 3, read as the file ran' "$d/wt.test" \
    || fail "with the load raised as each file ran, a.test.sh (3 s, line 2 s) was stopped, or b.test.sh was not stopped at 3 s: $(cat "$d/wt.test" "$d/wt.testlog/files" 2>&1)"
}
# Bug it catches (#3145), on a pool worker's file (CONVEYOR_TEST_POOLCMD, fp_one): its deadline, the line's 2 s times
# the factor 1 of the run's start, ended its worker though the load rose to a factor of 3 as the file ran 3 s. Run by
# testonce() as in t_packfilegrowlimit; real seconds, as there.
t_packpoolgrowlimit() {
  local d=$T/$CASE
  setup '[]'
  mkdir -p "$d/wt" "$d/wt.testlog" && echo 1 > "$d/factor" && printf '# timeout: 2\n' > "$d/wt/a.test.sh" || fail "a.test.sh could not be made"
  printf '%s\n' 'while IFS= read -r f; do' "  echo \"== \$f\"; echo 3 > '$d/factor'; sleep 3" '  echo "-- ok $f"' 'done' > "$d/pool.sh" || fail "the stand-in pool worker could not be made" # sleep: the file must run past its line's limit
  fx_in "unset CONVEYOR_LOAD_FACTOR; loadfactor() { cat '$d/factor'; }; cmd=\$(filecmd bash files '' 'bash $d/pool.sh') && TEST_FILES=a.test.sh && testonce '$d/wt' \"\$cmd\""
  grep -qxF -- '-- ok a.test.sh' "$d/wt.testlog/files" || fail "a pool worker's file (2 s line, 3 s run, load factor 3 as it ran) was stopped: $(cat "$d/wt.test" "$d/wt.testlog/files" 2>&1)"
}
# Bug it catches (#3145): the repair lane's run (cleanrun()) kept a file's limit fixed as the load rose, as the Test
# step did; and a run inside a test case (a factor given) or the push check (pushside(), whose limit is testTimeout and
# whose held-push reason names it) must not grow it. Each prints the CONVEYOR_LOAD_LIVE its run gets.
t_packloadlive() {
  local d=$T/$CASE
  setup '[]'; mkdir -p "$d/wt" "$d/c1" "$d/c2" || fail "the run's folders could not be made"
  # shellcheck disable=SC2016 # expanded by the run's own shell
  fx_in "(unset CONVEYOR_LOAD_FACTOR; cleanrun '$d/c1' 'echo \"live=\$CONVEYOR_LOAD_LIVE\"') && CONVEYOR_LOAD_FACTOR=1 cleanrun '$d/c2' 'echo \"live=\$CONVEYOR_LOAD_LIVE\"' && {
    fileeach() { echo \"live=\${CONVEYOR_LOAD_LIVE-unset}\" > '$d/push'; }; pushprog() { :; }; bad=(); declare -A hit=() fat=(); (unset CONVEYOR_LOAD_FACTOR; pushside '$d/wt' bash a.test.sh); }"
  [ "$RC" = 0 ] && [ ! -s "$d/run.out" ] && [ "$(cat "$d/c1.test")" = live=1 ] && [ "$(cat "$d/c2.test")" = live= ] && [ "$(cat "$d/push")" = live= ] \
    || fail "the clean run with no factor did not get CONVEYOR_LOAD_LIVE=1, or one with a factor or the push check got it (exit $RC): $(cat "$d/c1.test" "$d/c2.test" "$d/push" "$d/run.out" 2>&1)"
}
# The run of a.test.sh and b.test.sh through a stand-in pool worker (CONVEYOR_TEST_POOLCMD), by the engine's fileeach()
# as a card's Test step runs it (side, no slots: one worker), its output in $T/$CASE/out; then timed() on the run, as
# the step reads the run's times, its output in $T/$CASE/timed. The worker prints, for each file, `== <file>`, a line
# of output, <time> (a shell line, $f the file it runs) and `-- ok <file>`. RC: the exit of the two.
poolrun() { # <time>
  local wt=$T/$CASE/wt
  setup '[]'
  mkdir -p "$wt" "$wt.testlog" && printf ':\n' > "$wt/a.test.sh" && printf ':\n' > "$wt/b.test.sh" \
    && printf '%s\n' 'while IFS= read -r f; do' '  echo "== $f"; echo "ran $f"' "  $1" '  echo "-- ok $f"' 'done' > "$T/$CASE/pool.sh" \
    || fail "the stand-in pool worker or its files could not be made"
  # The subshell: fileeach() ends its shell with its exit, as the command filecmd() makes runs it.
  fx_in "(cd \"$wt\" && unset CONVEYOR_TEST_SLOTS && CONVEYOR_TEST_POOLCMD=\"bash $T/$CASE/pool.sh\" fileeach side bash '' '' \"$wt.testlog/files\" a.test.sh b.test.sh) > \"$T/$CASE/out\" 2>&1 && timed \"$wt\" > \"$T/$CASE/timed\""
}
# Bug it catches (#3105): fileeach() logged a pool worker's file with its end line alone, and its `TESTRUN sec` line
# went only to the step's output, which timed() does not read: a project that set test.poolCommand and followed the
# manual got no test times from its card runs, and Health said "Test times: Not recorded". Both files are timed now,
# and the line still shows in the file's output.
t_packpooltimes() {
  poolrun 'case $f in a.test.sh) printf "TESTRUN sec\t%s\t1.5\t0.75\n" "$f" ;; *) printf "TESTRUN sec\t%s\t2.25\t1.5\n" "$f" ;; esac'
  [ "$RC" = 0 ] && [ "$(jq -c . "$T/$CASE/timed" 2>&1)" = '{"a.test.sh":{"sec":1.5,"cpu":0.75},"b.test.sh":{"sec":2.25,"cpu":1.5}}' ] \
    || fail "timed() did not give the pool worker's times of both files (exit $RC): $(cat "$T/$CASE/timed" "$T/$CASE/wt.testlog/files")"
  grep -qxF "TESTRUN sec"$'\t'"a.test.sh"$'\t1.5\t0.75' "$T/$CASE/out" || fail "a.test.sh's time line left the run's output: $(cat "$T/$CASE/out")"
}
# Bug it would catch: a worker that prints no time line made the copy fail the file or the run. It gives no time, and
# no error, as before the copy.
t_packpoolnotime() {
  poolrun ':'
  # The run's whole output, so an error it printed (a stderr line of fileeach() or the worker) fails the case too.
  [ "$RC" = 0 ] && [ "$(jq -c . "$T/$CASE/timed" 2>&1)" = '{}' ] && grep -qxF -- '-- ok b.test.sh' "$T/$CASE/wt.testlog/files" \
    && [ "$(cat "$T/$CASE/out")" = "$(printf '%s\n' '== a.test.sh' 'ran a.test.sh' '-- ok a.test.sh' '== b.test.sh' 'ran b.test.sh' '-- ok b.test.sh')" ] \
    || fail "a pool worker with no time line did not pass with no time and no error (exit $RC): $(cat "$T/$CASE/timed" "$T/$CASE/out")"
}
# Bug it would catch: a time line that names another file than the one the worker runs was copied, so a worker's stray
# line timed a file it did not run then.
t_packpoolother() {
  poolrun 'printf "TESTRUN sec\tz.test.sh\t3\t1\n"'
  [ "$RC" = 0 ] && [ "$(jq -c . "$T/$CASE/timed" 2>&1)" = '{}' ] && ! grep -q 'z.test.sh' "$T/$CASE/wt.testlog/files" \
    || fail "a time line of another file was copied to the run's log (exit $RC): $(cat "$T/$CASE/timed" "$T/$CASE/wt.testlog/files")"
}
# Bug it catches (self-heals entry ha606ad006499): in a backquote substitution bash takes out the backslash before a
# `$`, so `\$'shots'` there runs the shots command; the guard's second pass read the text as written, `$shots`, and
# passed the line.
t_packnobrowserbq() {
  local out s=shots
  setup '[]'
  packcopy .conveyor/no-browser-tests.sh conveyor/guards/lib/shell-words.sh
  mkdir -p "$R/conveyor/tests" && printf '%s\n' "out=\"\`bash conveyor/conveyor.sh \\\$'$s' a b\`\"" > "$R/conveyor/tests/x.test.sh" \
    && git -C "$R" add -f conveyor/tests/x.test.sh || fail "the test file could not be made"
  out=$(cd "$R" && bash .conveyor/no-browser-tests.sh 2>&1) && fail "the guard passed the line $(cat "$R/conveyor/tests/x.test.sh"): $out"
  grep -qF "conveyor/tests/x.test.sh:1:out=" <<<"$out" || fail "the guard's refusal did not name the line $(cat "$R/conveyor/tests/x.test.sh"): $out"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases (#3187): the one-file runner, .conveyor/test-file.sh (test.fileCommand: testrun.sh tests()), when the
# host's temp space keeps a file from starting, or makes it wait: the lines it logs for the engine's voidrun() and
# hostwaited(), which keep such a run from being read as a failed test or counted toward the card's block.
# The standalone command used to fork pgrep after each file. It must carry and call the slot helper.
t_filegroupcheck() {
  local d=$T/$CASE
  setup '[]'
  fx_in "slot_grouplive() { echo \"\$1\" >> '$d/groups'; return 1; }
    export CONVEYOR_TEST_LOG='$d' CONVEYOR_TEST_RERUN='$d/red'
    printf 'fail\ta.test.sh\n' > '$d/red'
    cmd=\$(filecmd true) && bash -c \"\$cmd\""
  [ "$RC" = 0 ] && grep -Eq '^[1-9][0-9]+$' "$d/groups" ||
    fail "standalone file command missed the group probe: $(cat "$d/run.out")"
}

# A private runtime hid systemd-run's socket and a runner refusal counted as a failure on main too.
# Requiring a case name also lost real shell failures and stack traces on main.
t_filescoperefusal() {
  local d=$T/$CASE
  setup '[]'
  ( . "$SRC/tests/helpers/setup.sh" &&
    CONVEYOR_TERM_SOCKET=$d/run/systemd/private termsock &&
    CONVEYOR_TERM_SOCKET=$d/run/t.sock termsock ) || fail "fixture sockets"
  tune '.test.fileCommand = "bash"'
  fx_wt : scope.test.sh '
    if [[ $XDG_RUNTIME_DIR == "$HOME/run" && $XDG_RUNTIME_DIR/systemd/private -ef $STUB/../run/systemd/private &&
          ! -e $XDG_RUNTIME_DIR/t.sock ]]; then touch "$STUB/scope"; fi
    echo "cannot start the test process" >&2
    exit 1' check.test.sh 'echo "FAIL: wrong value"; exit 1' trace.test.js '
    echo "    at $PWD/trace.test.js:1:2"
    exit 1'
  printf 'fail\t%s\n' scope.test.sh check.test.sh trace.test.js > "$FXWT.rerun"
  fx_in "export XDG_RUNTIME_DIR='$d/run'
    tests '$FXWT' test.fileCommand alone
    failures=\$(testfails '$FXWT.test' \$?) || exit 1
    mainprobe() { sha=\$(git rev-parse HEAD); mf=\$failures; hits='[\"trace.test.js\"]'; }
    verdicts c7 '$FXWT' \"\$failures\" > '$d/verdict'"
  [ -f "$STUB/scope" ] || fail "private runtime lost systemd or exposed the terminal socket: $(cat "$d/run.out")"
  [ "$RC" = 0 ] && jq -e '(.verdicts | sort_by(.case)) == [
    {case:"check.test.sh",verdict:"main"}, {case:"scope.test.sh",verdict:"card"},
    {case:"trace.test.js",verdict:"machine"}]' "$d/verdict" >/dev/null ||
    fail "runner refusal or unnamed test failures misclassified: $(cat "$d/verdict" "$d/run.out")"
}

# A missing file command logged cannotrun but the card still compared its exit with main.
t_filecannotrun() {
  local d=$T/$CASE
  setup '[]'
  tune '.test.fileCommand = "./missing-runner"'
  fx_wt : missing.test.sh :
  printf 'fail\tmissing.test.sh\n' > "$FXWT.rerun"
  fx_in "tests '$FXWT' test.fileCommand alone
    rc=\$?
    voidrun '$FXWT' \"\$rc\" > '$d/void' && ! testfailed '$FXWT' \"\$rc\" '{}' &&
      [[ \$NOTBUGWHY == *'exit 127'* ]]"
  [ "$RC" = 0 ] && grep -q 'exit 127.*missing.test.sh' "$d/void" ||
    fail "missing command counted as a test failure: $(cat "$d/void" "$d/run.out")"
}

# A missing function inside a running test voided the whole run as a missing runner.
t_filemissingfunction() {
  local d=$T/$CASE
  setup '[]'
  tune '.test.fileCommand = "bash"'
  fx_wt : broken.test.sh 'set -e; missing_test_function'
  printf 'fail\tbroken.test.sh\n' > "$FXWT.rerun"
  fx_in "tests '$FXWT' test.fileCommand alone
    rc=\$?
    ! voidrun '$FXWT' \"\$rc\" && testfails '$FXWT.test' \"\$rc\" > '$d/results'"
  [ "$RC" = 0 ] && jq -e '[.files[].file] == ["broken.test.sh"]' "$d/results" >/dev/null ||
    fail "missing function did not reach a fix: $(cat "$d/run.out")"
}

# Whole files log no case selection. A syntax error must still reach a fix round.
t_filewholefailure() {
  local d=$T/$CASE
  setup '[]'
  tune '.test.fileCommand = "bash"'
  fx_wt : syntax.test.sh 'if then'
  printf 'fail\tsyntax.test.sh\n' > "$FXWT.rerun"
  fx_in "tests '$FXWT' test.fileCommand alone
    rc=\$?
    ! voidrun '$FXWT' \"\$rc\" && testfails '$FXWT.test' \"\$rc\" > '$d/results'"
  [ "$RC" = 0 ] && jq -e '[.files[].file] == ["syntax.test.sh"]' "$d/results" >/dev/null ||
    fail "whole-file failures treated as runner refusals: $(cat "$d/run.out" "$d/results" 2>&1)"
}

# df alone overstates free space. A partial block uses a whole KB of the live user quota.
t_packsharequota() {
  (
    . "$SRC/../.conveyor/test-share.sh"
    df() { printf 'header\nstub 9000 0 9000 0%% /stub\n'; }
    # Supply Linux if_dqblk without consulting the host, including on macOS.
    perl() {
      # syscall passes a pointer for a nonnumeric UID. Check its flags before comparison coerces it.
      command perl -MB -e 'BEGIN { *CORE::GLOBAL::syscall = sub {
        return -1 unless (B::svref_2object(\$_[3])->FLAGS & B::SVf_IOK) && $_[3] == $<;
        $_[4] = pack "Q8L", 4096, 0, 1025, 0, 0, 0, 0, 0, 1;
        return 0;
      } }' "$@"
    }
    [ "$(OSTYPE=linux share_free "$T/$CASE")" = 4094 ]
  ) || fail "4096 KB less 1025 bytes must leave 4094 KB, despite df reporting 9000 KB"
}

# Two checkout walks or two probes of the same live share hold up the next runner.
t_packsharescan() {
  local d=$T/$CASE
  (
    cd "$d" && mkdir checkout tmp shares && cd checkout || exit 1
    . "$SRC/../.conveyor/test-share.sh"
    . "$SRC/lib/slots.sh"
    exec 9>"$d/shares/r.live" && flock 9 && printf '1024\t/stub\t/other/f\n' >&9 || exit 1
    touch "$d/shares/r.stale"
    flock() { if [ "$1" = -n ]; then echo probe >> "$SHARE_DIR/probes"; fi; command flock "$@"; }
    share_free() { echo 3072; }
    find() { echo "${CONVEYOR_DEPS_OUT-unset}" >> "$d/scans"; command find "$@"; }
    writefiles() {
      touch -t 200001010000 "$TMPDIR.pid" &&
        dd if=/dev/zero of=large bs=1024 count=1024 2>/dev/null &&
        mkdir -p node_modules conveyor/state &&
        ln large node_modules/dependency && ln large conveyor/state/record
    }
    # A command-local assignment would expose the outer runner's trace when share_run unsets it.
    export CONVEYOR_DEPS_OUT=$d/trace
    SHARE_DIR=$d/shares SPACE=/stub SHARE=1 RESERVEKB=1024 LIMKB=1024 SHARE_TIMES='' \
      share_run check "$d/tmp/f" writefiles > "$d/out"
    [ "$?" = 1 ] && [ "$(cat "$d/scans")" = unset ] && [ "$(cat "$d/shares/probes")" = $'probe\nprobe' ] &&
      [ -f "$d/shares/r.live" ] && [ ! -e "$d/shares/r.stale" ] &&
      grep -qF "$PWD/large:" "$d/out" && grep -qF "KB in $PWD, outside its temp folder" "$d/out" &&
      ! grep -Eq '/node_modules/dependency:|/conveyor/state/record:' "$d/out"
  ) || fail "wrong scan count, reservations or quota failures: $(cat "$d/scans" "$d/shares/probes" "$d/out")"
}

# The guard scanned small folders ten times a second. Keep fast checks as the folder fills.
t_packsharepoll() {
  local d=$T/$CASE
  (
    cd "$d" && mkdir checkout tmp && mkfifo sampled && cd checkout || exit 1
    . "$SRC/../.conveyor/test-share.sh"
    share_take() { SHARE_WAITED=''; }
    du() {
      if [ -s "$d/tmp/f.over" ]; then echo 960; else echo 16; fi
    }
    sleep() {
      [ -s "$d/tmp/f.over" ] || return 0
      echo "$1" >> "$d/delays"
      if [ "$(tail -1 "$d/tmp/f.over")" = 960 ]; then
        echo ready > "$d/sampled"
        return 1
      fi
    }
    wait_samples() { read -r -t 10 _ <> "$d/sampled"; }
    SHARE=1 LIMKB=1024 SHARE_TIMES='' SPACE=/stub CONVEYOR_PFR_WORKERS='' share_run check "$d/tmp/f" wait_samples &&
      [ "$(cat "$d/delays")" = $'0.5\n0.1' ]
  ) || fail "wrong guard delays at 16 and 960 KB of 1024 KB: $(cat "$d/delays")"
}

# Doubling TSV escapes in the Node pattern matches the printed escapes and skips the failed case.
t_packnodeescape() {
  setup '[]'
  packcopy .conveyor/test-file.sh .conveyor/test-share.sh
  fx_wt : x.test.mjs 'import test from "node:test";
    import { writeFileSync } from "node:fs";
    test("a\tb\nc\rd\\t", () => writeFileSync("ran", "yes"));
    test("other", () => { throw Error("wrong filter"); });'
  printf 'fail\tx.test.mjs\t%s\n' 'a\tb\nc\rd\\t' > "$FXWT.rerun"
  # Only Node can confirm which case its pattern selects from the runner's arguments.
  (cd "$FXWT" && CONVEYOR_TEST_RERUN=$FXWT.rerun bash .conveyor/test-file.sh x.test.mjs) &&
    [ -s "$FXWT/ran" ] || fail "the Node rerun filter missed the escaped name or ran another case"
}

# Only the one-file runner turns pretest passes into exclusions. Stale passes must never hide retries.
t_packfileok() {
  local f=conveyor/tests/b.test.sh marker expected got
  setup '[]'
  packcopy .conveyor/test-file.sh .conveyor/test-share.sh
  mkdir -p "$R/conveyor/tests" && printf '%s\n' 't_passed() { :; }' 't_new() { :; }' 't_flaky() { :; }' \
    'echo "${CONVEYOR_SHELL_TEST_CASE:-all}"' > "$R/$f" || fail "cannot make case file"
  for marker in clean changed main fail; do
    printf 'ok\t%s\tpassed\noff\t%s\tflaky\nok\tother\tnew\n' "$f" "$f" > "$R/rerun"
    case $marker in
      clean) expected=new ;;
      changed|main) printf '%s\tsrc.sh\n' "$marker" >> "$R/rerun"; expected='passed new' ;;
      fail) printf 'fail\t%s\tpassed\n' "$f" >> "$R/rerun"; expected=passed ;;
    esac
    got=$(CONVEYOR_TEST_RERUN=$R/rerun bash "$R/.conveyor/test-file.sh" "$f") && [ "$got" = "$expected" ] \
      || fail "$marker selected '$got', expected '$expected'"
  done
}

# Only fileeach supplies the false whole-file time when pretest passes leave some or no cases.
t_packfileoktime() {
  local wt=$T/$CASE/w f=conveyor/tests/a.test.sh g=conveyor/tests/b.test.sh
  setup '[]'
  packcopy .conveyor/test-file.sh .conveyor/test-share.sh
  mkdir -p "$R/conveyor/tests" "$wt.testlog" &&
    printf '%s\n' 't_saved() { :; }' 't_left() { :; }' > "$R/$f" &&
    printf '%s\n' 't_saved() { :; }' > "$R/$g" &&
    printf 'ok\t%s\tsaved\n' "$f" "$g" > "$wt.rerun" || fail "cannot make pretest fixture"
  fx_in "export CONVEYOR_TEST_LOG='$wt.testlog' CONVEYOR_TEST_RERUN='$wt.rerun' CONVEYOR_TEST_CASES=''
    (fileeach one 'bash $R/.conveyor/test-file.sh' '' '' '$wt.testlog/files' '$f' '$g') &&
    timed '$wt' > '$wt.timesout' && partran '$wt' > '$wt.partial'"
  [ "$RC" = 0 ] && jq -e '. == {}' "$wt.timesout" >/dev/null &&
    jq -e --arg f "$f" --arg g "$g" '. == [$f, $g]' "$wt.partial" >/dev/null &&
    grep -Fxq $'TESTRUN case\t'"$f"$'\tleft' "$wt.testlog/test-file.log" ||
    fail "wrong timing after pretest skips: $(cat "$T/$CASE/run.out" "$wt.testlog"/*)"
}
# Bug it catches: Optimize got no CPU seconds when the host's file command logged no times.
t_filecpuabsent() {
  setup '[]'
  tune '.test.fileCommand = "true"'
  fx_wt : a.test.sh true
  fx_in "mergecpu \"$FXWT\" a.test.sh"
  [ "$RC" = 0 ] && grep -Eq '^[0-9]+([.][0-9]+)?$' "$T/$CASE/run.out" &&
    awk -F '\t' '$1 == "TESTRUN sec" && $2 == "a.test.sh" && NF == 4 && $3 >= 0 && $4 >= 0 { ok++ } END { exit ok != 1 }' "$FXWT.testlog/files" ||
    fail "no file timing for mergecpu: $(cat "$T/$CASE/run.out" "$FXWT.testlog/files")"
}
# Bug it catches: side runs lost stdout times, replaced logged CPU seconds or timed a partial file.
t_filecpuside() {
  local wt=$T/$CASE/w cmd
  setup '[]'
  mkdir "$wt.testlog"
  # shellcheck disable=SC2016 # evaluated by the file command
  cmd='case $CONVEYOR_TEST_FILE in
    a.test.sh) printf "TESTRUN sec\ta.test.sh\t4\t3.5\n" >> "$CONVEYOR_TEST_LOG/r" ;;
    c.test.sh) printf "TESTRUN case\tc.test.sh\tone\n" >> "$CONVEYOR_TEST_LOG/r"; exit 0 ;;
  esac; printf "TESTRUN sec\t%s\t2\t1.25\n"'
  fx_in "export CONVEYOR_TEST_LOG=\"$wt.testlog\" CONVEYOR_TEST_SLOTS=\"\$CODE/lib/slots.sh\"; (fileeach side $(printf %q "$cmd") '' '' \"$wt.testlog/files\" a.test.sh b.test.sh c.test.sh) && timed \"$wt\" > \"$wt.timesout\" && partran \"$wt\" > \"$wt.partial\""
  [ "$RC" = 0 ] && jq -e '. == ["c.test.sh"]' "$wt.partial" >/dev/null &&
    jq -e '."a.test.sh".cpu == 3.5 and ."b.test.sh" == {sec:2,cpu:1.25}' "$wt.timesout" >/dev/null &&
    [ "$(grep '^TESTRUN sec' "$wt.testlog/files")" = $'TESTRUN sec\tb.test.sh\t2\t1.25' ] ||
    fail "wrong timing source: $(cat "$T/$CASE/run.out" "$wt.testlog/files" "$wt.timesout")"
}
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/packrunners.sh" # packcopy()

# A small file used to hold a full share. Its peak can also be gone by the final du.
t_packsharehistory() {
  local d=$T/$CASE
  (
    cd "$d" || exit 1
    . "$SRC/../.conveyor/test-share.sh"
    export XDG_CONFIG_HOME=$d/config CONVEYOR_TEST_SLOTS=$SRC/lib/slots.sh CONVEYOR_TEST_POOL=1:$d/slots
    unset CONVEYOR_TEST_SHARES
    share_init "$d" && mkdir -p "$SHARE_DIR" && mkfifo ready || exit 1
    share_free() { echo "$((LIMKB + 128 * 1024))"; }
    share_plan small.test.sh && [ "$RESERVEKB" = "$LIMKB" ] || exit 1
    # The oldest run must fall out before the ten 40 MB runs can lower the reservation.
    share_record 524288 || exit 1
    for ((i=0; i<10; i++)); do share_record 40960 || exit 1; done
    share_plan small.test.sh || exit 1
    du() {
      if [ -f finished ]; then echo 4
      elif [ -s "$2.over" ]; then echo ready > ready; echo 4
      else echo 102400; fi
    }
    checkshare() {
      # Wait for the guard's second measurement so the first peak is on disk.
      read -r -t 5 _ <> ready && touch finished &&
        [ "$(cut -f1 "$SHARE_RES")" = 131072 ] && [ "$(ulimit -f)" = "$LIMKB" ]
    }
    share_run small "$d/f" checkshare &&
      share_plan small.test.sh && [ "$RESERVEKB" = 204800 ] &&
      share_plan new.test.sh && [ "$RESERVEKB" = "$LIMKB" ]
  ) || fail "ten 40 MB runs must reserve 128 MB, a 100 MB peak 200 MB, and a new file the full write limit"
}

# Only the runners know which case filters they applied. A short rerun must not evict a whole-file peak.
t_packpartialhistory() {
  local d=$T/$CASE
  setup '[]'
  packcopy .conveyor/test-file.sh .conveyor/test-full.sh .conveyor/test-share.sh conveyor/lib/slots.sh conveyor/lib/portable.sh
  (
    cd "$R" || exit 1
    export CONVEYOR_TEST_SHARES=$d/shares CONVEYOR_SUITE_MODE=serial
    printf '%s\n' 'import sys' 'with open("runs", "a") as log: print(*sys.argv[1:], file=log)' > small.test.py &&
      git add -f small.test.py &&
      bash .conveyor/test-file.sh small.test.py &&
      CONVEYOR_TEST_CASES=$'small.test.py\tone' bash .conveyor/test-file.sh small.test.py &&
      printf 'fail\tsmall.test.py\ttwo\n' > "$d/rerun" &&
      # A nested -- ok line made the outer cache look for a manifest for the fixture.
      CONVEYOR_TEST_RERUN=$d/rerun bash .conveyor/test-full.sh > "$d/inner.log" &&
      grep -qxF -- '-- ok small.test.py' "$d/inner.log" &&
      [ "$(<runs)" = $'\n-k *.one\n-k *.two' ] &&
      [ "$(wc -l < "$d"/shares/times.*)" -eq 1 ]
  ) || fail "selected cases in the card or suite runner changed whole-file temp history or did not run"
}

# Main ($R) with this checkout's one-file runner as test.fileCommand, the host file <host json>, and card c7's worktree
# with conveyor/tests/s.test.sh, an engine case file (share_casefile(): the runner's way of running the file that
# failed for #3187), which writes $T/$CASE/ran and which its run list names as failed. Then the engine's tests() of
# that list, as a card's test step runs it, with <path> leading PATH: its exit in RC, voidrun() of it in
# $T/$CASE/void, and the run's logs (testlogs()) in $T/$CASE/log.
hostrun() { # <host json> <path> [shares folder]
  setup '[]'
  # The fixture's main ignores conveyor/ (its state folder): these are added with -f, as the engine's files are tracked.
  packcopy .conveyor/test-file.sh .conveyor/test-share.sh
  [ -z "${3:-}" ] || packcopy conveyor/lib/slots.sh conveyor/lib/portable.sh
  tune --arg c 'bash .conveyor/test-file.sh' '.test.fileCommand = $c'
  mkdir -p "$R/conveyor/tests" "$XDG_CONFIG_HOME/conveyor" && printf '%s\n' "$1" > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && printf "# timeout: 4\ntouch '%s'\n" "$T/$CASE/ran" > "$R/conveyor/tests/s.test.sh" && git -C "$R" add -f conveyor/tests/s.test.sh \
    || fail "the host file or the case file could not be written"
  fx_wt :
  printf 'fail\tconveyor/tests/s.test.sh\n' > "$FXWT.rerun"
  mkdir -p "$T/$CASE/tmp"
  fx_in "LIVE=0.2 TEST_TIMEOUT=4; export TMPDIR='$T/$CASE/tmp' CONVEYOR_TEST_SHARES='${3:-}' PATH=\"$2:\$PATH\"; tests \"$FXWT\" test.fileCommand alone; r=\$?; echo \"\$r\" > \"$T/$CASE/rc\"; voidrun \"$FXWT\" \"\$r\" > \"$T/$CASE/void\"; cat \$(testlogs \"$FXWT\") > \"$T/$CASE/log\""
  RC=$(cat "$T/$CASE/rc" 2>/dev/null)
}

# Bug it catches: the runner set no SHARE_LOG, so share_run logged no `TESTRUN wait` line for a file that waited for
# room in the temp space; hostwaited() never saw the wait, and cardfailed() counted a run whose file waited and then
# did not start toward the card's block, which a wait for room must not. Here df shows no room until the run's log
# (CONVEYOR_TEST_LOG) has that wait line, so the file starts only once it is logged; testTmpWaitSec 10 is far past the
# wait's first check, which logs it, and without it the file waits the 10 s and does not start. Perl fails, so no
# quota of the host is read (share_quota).
t_hostwaitlog() {
  local b=$T/$CASE/bin
  roomstubs "grep -qs \$'^TESTRUN wait\\tconveyor/tests/s.test.sh\$' \"\$CONVEYOR_TEST_LOG/test-file.log\"" || fail "the stubs could not be made"
  hostrun '{"testTmpMB": 1, "testTmpWaitSec": 10}' "$b"
  [ -e "$T/$CASE/ran" ] || fail "a file that waited for room logged no wait line for hostwaited(), so it never had room: exit $RC, $(cat "$T/$CASE/void" "$T/$CASE/log" 2>&1)"
}

# Bug it catches: when share_run could not make the file's temp folder (a space out of room or inodes), it exited
# SHARE_NOSTART with no .noroom note, and the runner passed that on with no host line, so voidrun() took the file's
# `-- FAIL` for a failed test. Here a mkdir stand-in refuses that folder alone.
t_hostnostart() {
  local b=$T/$CASE/bin
  mkdir -p "$b" && printf '%s\n' '#!/usr/bin/env bash' 'case "$*" in */test-file.*/f) exit 1 ;; esac' \
    "PATH=\${PATH#\"$b:\"} exec mkdir \"\$@\"" > "$b/mkdir" && chmod +x "$b/mkdir" || fail "the mkdir stand-in could not be made"
  hostrun '{"testTmpMB": 1, "testTmpWaitSec": 0}' "$b"
  [ "${RC:-0}" != 0 ] && [ ! -e "$T/$CASE/ran" ] || fail "the file started with no temp folder: exit $RC, $(cat "$T/$CASE/run.out" 2>&1)"
  grep -q "^exit [0-9]*: a problem of the host, not of a test: its temp folder .* could not be made" "$T/$CASE/void" \
    || fail "a file share_run did not start (no temp folder, no .noroom note) was read as a test result: $(cat "$T/$CASE/void" "$T/$CASE/log" 2>&1)"
  # Bug it catches too: the runner's exit trap printed again the reason share_run had printed, so the run's output
  # ($FXWT.test) said it twice.
  [ "$(grep -c 'could not be made' "$FXWT.test")" = 1 ] \
    || fail "the reason the file did not start is not printed once in the run's output: $(cat "$FXWT.test" 2>&1)"
}

# A file's cleanup can free more than its reservation. The runner used to fail before either clock expired.
t_hostsharewait() {
  local d=$T/$CASE sd=$T/$CASE/shares hold
  mkdir -p "$sd" && mkfifo "$sd/ready" "$sd/done" || fail "the share folder or pipes could not be made"
  # Only the runner knows its deadline. Release the share after both limits, once the card shows the wait.
  roomstubs "[ -e '$sd/sent' ] || { [ \"\$EPOCHSECONDS\" -gt \"\$CONVEYOR_TEST_END\" ] &&
    grep -qF 'waits for room in the temp folder: 0 MB free, 3 MB needed' '$d/cards/c7.live' &&
    touch '$sd/sent' && echo go > '$sd/done'; }" || fail "the free space stub could not be made"
  ( exec 9>"$sd/r.other" && flock 9 && printf '1024\t/stub\t/other/f\n' >&9 && echo ok > "$sd/ready" && read -r _ < "$sd/done" ) & hold=$!
  read -r _ < "$sd/ready"
  hostrun '{"testTmpMB": 1, "testTmpWaitSec": 0}' "$d/bin" "$sd"
  [ -e "$sd/sent" ] || echo go > "$sd/done"
  wait "$hold" || fail "the other file could not release its share"
  [ "$RC" = 0 ] && [ -e "$sd/sent" ] && [ -e "$d/ran" ] && grep -q '^TESTRUN start' "$d/log" ||
    fail "the wait was hidden, timed out or failed (exit $RC): $(cat "$d/void" "$d/log" "$FXWT.test" "$d/run.out" 2>&1)"
}

# Counting one second per slow poll charged part of the room wait to the run.
t_hostroomclock() {
  setup '[]'
  # shellcheck disable=SC2016 # evaluated by fx_in
  fx_in '(
    unset SECONDS
    SECONDS=0
    mark=$R.testlog/room/$BASHPID
    mkdir -p "$R.testlog/room" || exit 1
    sleep() {
      case $SECONDS in
        0) SECONDS=2 ;;
        2) SECONDS=12; echo waiting > "$mark" ;;
        12) SECONDS=13; rm "$mark" ;;
        13) SECONDS=14 ;;
        *) return 1 ;;
      esac
    }
    kill() {
      if [ "$1" = -ALRM ]; then echo "$SECONDS" > "$R.alarm"; else builtin kill "$@"; fi
    }
    testclock "$BASHPID" "$R.turnwait" 4
  )'
  grep -qx 14 "$R.alarm" || fail "the 4 s limit must exclude exactly the 10 s room wait: $(cat "$R.alarm" "$T/$CASE/run.out" 2>&1)"
}

# A file starting just after an empty read lost a second when the clock saved the time after the read.
t_hostlateclock() {
  setup '[]'
  # shellcheck disable=SC2016 # evaluated by fx_in
  fx_in '(
    unset SECONDS
    SECONDS=0
    : > "$R.test"
    sleep() {
      case $SECONDS in
        0) SECONDS=10 ;;
        11) SECONDS=20 ;;
        *) return 1 ;;
      esac
    }
    read() {
      builtin read "$@" && return 0
      if [ "$SECONDS" = 10 ]; then
        echo "== a.test.sh" >> "$R.test"
        SECONDS=11
      fi
      return 1
    }
    kill() { [ "$1" = -ALRM ]; }
    TEST_LATE=1 testclock "$BASHPID" "$R.turnwait" 20
  )'
  [ "$(cat "$R.late")" = $'10\ta.test.sh\t20' ] || fail "a.test.sh ran for 10 s: $(cat "$R.late" "$T/$CASE/run.out" 2>&1)"
}

# A waiting file froze testTimeout for the file holding its share. Only the parallel runner exercises both clocks.
t_hostroomhung() {
  local d=$T/$CASE f
  setup '[]'
  packcopy .conveyor/test-file.sh .conveyor/test-share.sh conveyor/lib/slots.sh conveyor/lib/portable.sh
  # The next df after the runner publishes its room wait signals that the waiter is ready.
  mkdir -p "$R.testlog" "$d/tmp" && mkfifo "$d/hang" "$d/start" "$d/running" "$d/waiting" &&
    roomstubs "if compgen -G '$R.testlog/room/*' >/dev/null && [ ! -e '$d/sent' ]; then
        touch '$d/sent' && echo ready > '$d/waiting'
      fi
      ! compgen -G '$d/shares/r.*' >/dev/null" || fail "could not set up room for just one file"
  for f in a.test.sh b.test.sh; do
    printf 'touch %q && echo ready > %q && read -r _ <> %q\n' "$d/ran" "$d/running" "$d/hang" > "$R/$f" || fail "could not write $f"
  done
  fx_in "export CONVEYOR_TEST_POOL='2:$d/pool' CONVEYOR_TEST_SHARES='$d/shares' TMPDIR='$d/tmp' PATH='$d/bin':\$PATH
    unset CONVEYOR_TEST_SLOT
    # Force startup past the deadline as on a busy host. Finish the first tick only once both
    # files are in place. Only the watchdog's alarm counts, never the hard timeout on a broken pipe.
    sleep() {
      if [ \"\${FUNCNAME[1]}\" != testclock ]; then command sleep \"\$@\"; return; fi
      SECONDS=\$((SECONDS + lim))
      echo go > '$d/start' && read -r _ < '$d/running' && read -r _ < '$d/waiting'
    }
    kill() {
      if [ \"\$1\" = -ALRM ]; then touch '$d/alarm'; fi
      builtin kill \"\$@\"
    }
    cmd=\$(filecmd 'bash .conveyor/test-file.sh' files) && TEST_FILES=\$'a.test.sh\nb.test.sh' &&
      TEST_HARD=20 TEST_TIMEOUT=3 testonce '$R' \"read -r _ < '$d/start' || exit 1; \$cmd\""
  [ "$RC" = 124 ] && [ -e "$d/alarm" ] && [ -e "$d/ran" ] && grep -q '^TESTRUN wait' "$R.testlog/test-file.log" &&
    ! grep -q '^TESTRUN start' "$R.testlog/test-file.log" ||
    fail "the run did not time out with one file running and one waiting (exit $RC): $(cat "$R.test" "$R.testlog/files" "$R.testlog/test-file.log" "$d/run.out" 2>&1)"
}

# With no live share the card retried instead of showing the machine fault and the five largest entries.
t_hostroomblocked() {
  local d=$T/$CASE i
  mkdir -p "$d/tmp/.six" && roomstubs false || fail "the full temp folder could not be made"
  for i in 1 2 3 4 5 .six/6; do
    dd if=/dev/zero of="$d/tmp/$i" bs=65536 count="${i##*/}" 2>/dev/null || fail "temp entry $i"
  done
  hostrun '{"testTmpMB": 1}' "$d/bin" "$d/shares"
  [ "${RC:-0}" != 0 ] && [ ! -e "$d/ran" ] && ! grep -q '^TESTRUN wait' "$d/log" || fail "an idle machine ran or waited: $(cat "$d/log")"
  # shellcheck disable=SC2016 # evaluated by fx_in
  fx_in 'block() { echo "$4" > "$T/$CASE/blocked"; }
    c=c7 n=7 wt=$FXWT rc=$(cat "$T/$CASE/rc") sec=1 tfix=0 own="" voids=0 repaired="" tmain="" issue="{}" cardfailed'
  grep -q 'a problem of the host, not of a test: 0 MB is free.*needs 2 MB' "$d/blocked" &&
    grep -Fq "largest entries in the temp folder: $d/tmp/.six, $d/tmp/5, $d/tmp/4, $d/tmp/3, $d/tmp/2" "$d/blocked" &&
    ! grep -Fq "$d/tmp/1" "$d/blocked" || fail "wrong Needs you reason: $(cat "$d/blocked" "$d/void" "$d/run.out" 2>&1)"
}

# Bug it catches (#3592): .conveyor/test-file.sh fell through to *.sh for sourced helpers under
# conveyor/tests/helpers/*.sh and executed them directly with bash, failing with exit 1; non-*.test.sh helpers there
# must exit 0 with the helper notice, while conveyor/tests/helpers/*.test.sh and *.sh elsewhere must still run.
t_packfilehelper() {
  local out
  setup '[]'
  packcopy .conveyor/test-file.sh .conveyor/test-share.sh
  tune --arg c 'bash .conveyor/test-file.sh' '.test.fileCommand = $c'
  mkdir -p "$R/conveyor/tests/helpers" "$R/t/helpers" \
    && printf '#!/usr/bin/env bash\nexit 1\n' > "$R/conveyor/tests/helpers/repeats.sh" \
    && printf '#!/usr/bin/env bash\ntouch %q\n' "$T/$CASE/ran_test" > "$R/conveyor/tests/helpers/real.test.sh" \
    && printf '#!/usr/bin/env bash\ntouch %q\n' "$T/$CASE/ran_other" > "$R/t/helpers/other.sh" \
    && git -C "$R" add -f conveyor/tests/helpers t/helpers || fail "helper fixtures could not be created"
  fx_wt :
  printf 'fail\tconveyor/tests/helpers/repeats.sh\n' > "$FXWT.rerun"
  fx_in "tests \"$FXWT\" test.fileCommand alone"
  [ "$RC" = 0 ] && grep -qF 'test-file: conveyor/tests/helpers/repeats.sh has no test case of its own (a helper of the test files beside it); nothing to run' "$FXWT.test" \
    || fail "test-file.sh did not exempt conveyor/tests/helpers/repeats.sh (exit $RC): $(cat "$FXWT.test" "$T/$CASE/run.out" 2>&1)"
  out=$(cd "$FXWT" && bash .conveyor/test-file.sh conveyor/tests/helpers/real.test.sh 2>&1) \
    && [ -e "$T/$CASE/ran_test" ] && [[ $out != *'nothing to run'* ]] \
    || fail "test-file.sh exempted conveyor/tests/helpers/real.test.sh instead of running it: $out"
  out=$(cd "$FXWT" && bash .conveyor/test-file.sh t/helpers/other.sh 2>&1) \
    && [ -e "$T/$CASE/ran_other" ] && [[ $out != *'nothing to run'* ]] \
    || fail "test-file.sh exempted t/helpers/other.sh outside conveyor/tests/helpers/: $out"
}

# Bug (#4538): test-file.sh piped testtime.sh through plain awk (mawk on Ubuntu), which buffered 4096 bytes of input so
# completed `-- ok` lines stayed hidden while a file ran on. Runs the real test-file.sh over a FIFO because only the
# real pipe through awk exposes input block buffering. A second line follows `-- ok` because the filter intentionally
# holds one line behind to strip testtime.sh's trailing `TESTRUN sec` line.
t_packfilelive() {
  local d=$T/$CASE out=$T/$CASE/out hold=$T/$CASE/hold line seen=0 log='' p rc
  setup '[]'
  packcopy .conveyor/test-file.sh .conveyor/test-share.sh conveyor/tools/testtime.sh
  mkdir -p "$d/log" "$R/t" "$XDG_CONFIG_HOME/conveyor" && printf '{"testTmpMB": 1}\n' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && mkfifo "$out" "$hold" && exec 4<>"$hold" || fail "could not prepare live file fixture"
  printf '%s\n' 'echo "== t/live.test.sh"' 'echo "-- ok t/live.test.sh"' 'echo "waiting"' "read -r _ < '$hold'" > "$R/t/live.test.sh"
  (cd "$R" && CONVEYOR_TEST_LOG=$d/log bash .conveyor/test-file.sh t/live.test.sh) > "$out" 2>&1 &
  p=$!
  exec 3<"$out"
  while IFS= read -r -t 5 line <&3; do
    log+=$line$'\n'
    [ "$line" != '-- ok t/live.test.sh' ] || { seen=1; break; }
  done
  echo go >&4
  while IFS= read -r line <&3; do log+=$line$'\n'; done
  exec 3<&- 4>&-
  wait "$p"; rc=$?
  [ "$seen" = 1 ] && [ "$rc" = 0 ] || fail "test-file.sh output did not hold '-- ok t/live.test.sh' before the file went on (seen=$seen rc=$rc): $log"
}

# Bug it catches (F1): fileeach() exited directly when <log>.out could not be created (side, traced, or pool runs)
# without an EXIT trap, leaving /tmp/conveyor-path.* (and traced PATH symlinks) behind.
t_fileeachpathcleanup() {
  local d=$T/$CASE made=$T/$CASE/made real_mktemp evp ready hold p rc
  setup '[]'
  real_mktemp=$(command -v mktemp)
  mkdir -p "$d/bin" "$d/log" "$d/deps" "$d/traced_ok" || fail "fixture dirs"
  printf '#!/usr/bin/env bash\nout=$(%q "$@") || exit $?\ncase $out in /tmp/conveyor-path.*) printf "%%s\\n" "$out" >> %q ;; esac\nprintf "%%s\\n" "$out"\n' \
    "$real_mktemp" "$made" > "$d/bin/mktemp" && chmod +x "$d/bin/mktemp" || fail "mktemp wrapper"
  check_gone() {
    local label=$1 path left=0
    [ -s "$made" ] || fail "$label: fileeach never created /tmp/conveyor-path.*"
    while IFS= read -r path; do
      [ ! -e "$path" ] || { rm -rf "$path"; left=1; }
    done < "$made"
    : > "$made"
    [ "$left" = 0 ] || fail "$label: leaked /tmp/conveyor-path.* folder"
  }
  # Setup failure: side run, traced run, and pool run with a regular file blocking <log>.out.
  : > "$d/log/files.out"
  fx_in "export PATH=\"$d/bin:\$PATH\" CONVEYOR_TEST_LOG=\"$d/log\" CONVEYOR_TEST_SLOTS=\"\$CODE/lib/slots.sh\"; (fileeach side true '' '' \"$d/log/files\" a.test.sh)"
  [ "$RC" = 1 ] || fail "blocked side run exited $RC, expected 1"
  check_gone "blocked side run"
  fx_in "export PATH=\"$d/bin:\$PATH\" CONVEYOR_TEST_LOG=\"$d/log\" CONVEYOR_TEST_SLOTS=\"\$CODE/lib/slots.sh\" CONVEYOR_DEPS_DIR=\"$d/deps\" CONVEYOR_DEPS_LIB=/nonexistent; (fileeach side true '' '' \"$d/log/files\" a.test.sh)"
  [ "$RC" = 1 ] || fail "blocked traced run exited $RC, expected 1"
  check_gone "blocked traced run"
  fx_in "export PATH=\"$d/bin:\$PATH\" CONVEYOR_TEST_LOG=\"$d/log\" CONVEYOR_TEST_POOLCMD=cat; (fileeach side true '' '' \"$d/log/files\" a.test.sh)"
  [ "$RC" = 1 ] || fail "blocked pool run exited $RC, expected 1"
  check_gone "blocked pool run"
  # Run the command printed by filecmd() itself against the blocked output folder and check exit 1 and cleanup.
  printf 'a.test.sh\n' > "$d/filelist" || fail "filelist"
  fx_in 'filecmd "true" files'
  [ "$RC" = 0 ] || fail "filecmd() failed: $(cat "$T/$CASE/run.out")"
  ( PATH="$d/bin:$PATH" CONVEYOR_TEST_LOG="$d/log" CONVEYOR_TEST_SLOTS="$SRC/lib/slots.sh" \
      CONVEYOR_TEST_FILELIST="$d/filelist" bash -c "$(<"$T/$CASE/run.out")" ) > "$d/filecmd.out" 2>&1; rc=$?
  [ "$rc" = 1 ] || fail "filecmd() command on blocked output folder exited $rc, expected 1: $(cat "$d/filecmd.out")"
  check_gone "filecmd() blocked side run"
  # Normal pass, fail, and TERM-stopped runs preserve exit codes and leave no folder.
  rm -f "$d/log/files.out"
  fx_in "export PATH=\"$d/bin:\$PATH\" CONVEYOR_TEST_LOG=\"$d/log\" CONVEYOR_TEST_SLOTS=\"\$CODE/lib/slots.sh\"; (fileeach side 'exit 0 #' '' '' \"$d/log/files\" a.test.sh)"
  [ "$RC" = 0 ] || fail "passing run exited $RC, expected 0: $(cat "$T/$CASE/run.out")"
  check_gone "passing run"
  fx_in "export PATH=\"$d/bin:\$PATH\" CONVEYOR_TEST_LOG=\"$d/log\" CONVEYOR_TEST_SLOTS=\"\$CODE/lib/slots.sh\"; (fileeach side 'exit 1 #' '' '' \"$d/log/files\" a.test.sh)"
  [ "$RC" = 1 ] || fail "failing run exited $RC, expected 1: $(cat "$T/$CASE/run.out")"
  check_gone "failing run"
  ev_open ready && ready=$evp && ev_pipe hold && hold=$evp || fail "event pipe"
  ( PATH=$d/bin:$PATH CONVEYOR_TEST_LOG=$d/log CONVEYOR_TEST_SLOTS=$SRC/lib/slots.sh bash -c \
      ". '$SRC/lib/fileeach.sh'; fileeach side 'echo ready > \"$ready\"; exec 3<> \"$hold\"; read -r _ <&3' '' '' '$d/log/files' a.test.sh" ) > "$d/term.out" 2>&1 &
  p=$!
  ev_wait ready || { kill -TERM "$p" 2>/dev/null; wait "$p" 2>/dev/null; fail "TERM run never started"; }
  kill -TERM "$p"; wait "$p"; rc=$?
  [ "$rc" = 143 ] || fail "TERM run exited $rc, expected 143: $(cat "$d/term.out")"
  check_gone "TERM run"
  # Traced passing run: per-file subshell must not remove pd before the run ends.
  fx_in "export PATH=\"$d/bin:\$PATH\" CONVEYOR_TEST_LOG=\"$d/traced_ok\" CONVEYOR_TEST_SLOTS=\"\$CODE/lib/slots.sh\" CONVEYOR_DEPS_DIR=\"$d/deps\" CONVEYOR_DEPS_LIB=/nonexistent; (fileeach side 'case \$PATH in /tmp/conveyor-path.*) [ -d \"\${PATH%%:*}\" ] ;; *) exit 2 ;; esac; #' '' '' \"$d/traced_ok/files\" a.test.sh b.test.sh)"
  [ "$RC" = 0 ] || fail "traced passing run exited $RC: $(cat "$T/$CASE/run.out")"
  check_gone "traced passing run"
}

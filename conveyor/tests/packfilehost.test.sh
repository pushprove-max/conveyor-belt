#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases (#3187): the one-file runner, .conveyor/test-file.sh (test.fileCommand: testrun.sh tests()), when the
# host's temp space keeps a file from starting, or makes it wait: the lines it logs for the engine's voidrun() and
# hostwaited(), which keep such a run from being read as a failed test or counted toward the card's block.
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
      CONVEYOR_TEST_RERUN=$d/rerun bash .conveyor/test-full.sh &&
      [ "$(<runs)" = $'\n-k *.one\n-k *.two' ] &&
      [ "$(wc -l < "$d"/shares/times.*)" -eq 1 ]
  ) || fail "selected cases in the card or suite runner changed whole-file temp history or did not run"
}

# Main ($R) with this checkout's one-file runner as test.fileCommand, the host file <host json>, and card c7's worktree
# with conveyor/tests/s.test.sh, an engine case file (share_casefile(): the runner's way of running the file that
# failed for #3187), which writes $T/$CASE/ran and which its run list names as failed. Then the engine's tests() of
# that list, as a card's test step runs it, with <path> leading PATH: its exit in RC, voidrun() of it in
# $T/$CASE/void, and the run's logs (testlogs()) in $T/$CASE/log.
hostrun() { # <host json> <path>
  setup '[]'
  # The fixture's main ignores conveyor/ (its state folder): these are added with -f, as the engine's files are tracked.
  packcopy .conveyor/test-file.sh .conveyor/test-share.sh
  tune --arg c 'bash .conveyor/test-file.sh' '.test.fileCommand = $c'
  mkdir -p "$R/conveyor/tests" "$XDG_CONFIG_HOME/conveyor" && printf '%s\n' "$1" > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && printf "touch '%s'\n" "$T/$CASE/ran" > "$R/conveyor/tests/s.test.sh" && git -C "$R" add -f conveyor/tests/s.test.sh \
    || fail "the host file or the case file could not be written"
  fx_wt :
  printf 'fail\tconveyor/tests/s.test.sh\n' > "$FXWT.rerun"
  fx_in "export PATH=\"$2:\$PATH\"; tests \"$FXWT\" test.fileCommand alone; r=\$?; echo \"\$r\" > \"$T/$CASE/rc\"; voidrun \"$FXWT\" \"\$r\" > \"$T/$CASE/void\"; cat \$(testlogs \"$FXWT\") > \"$T/$CASE/log\""
  RC=$(cat "$T/$CASE/rc" 2>/dev/null)
}

# Bug it catches: the runner set no SHARE_LOG, so share_run logged no `TESTRUN wait` line for a file that waited for
# room in the temp space; hostwaited() never saw the wait, and cardfailed() counted a run whose file waited and then
# did not start toward the card's block, which a wait for room must not. Here df shows no room until the run's log
# (CONVEYOR_TEST_LOG) has that wait line, so the file starts only once it is logged; testTmpWaitSec 10 is far past the
# wait's first check, which logs it, and without it the file waits the 10 s and does not start. python3 fails, so no
# quota of the host is read (share_quota).
t_hostwaitlog() {
  local b=$T/$CASE/bin
  mkdir -p "$b" && printf '%s\n' '#!/usr/bin/env bash' \
      "a=0; grep -qs \$'^TESTRUN wait\\tconveyor/tests/s.test.sh\$' \"\$CONVEYOR_TEST_LOG/test-file.log\" && a=99999999" \
      "printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\\nstub 99999999 0 %s 0%% /stub\\n' \"\$a\"" > "$b/df" \
    && printf '#!/usr/bin/env bash\nexit 1\n' > "$b/python3" && chmod +x "$b/df" "$b/python3" || fail "the stubs could not be made"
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

# Bug it catches (hfa26d924ec6a): share_room() checked testTmpWaitSec only when o == 0, so with another file holding a
# share and 7,800 MB free (< 8,192 MB needed before other shares), it ignored testTmpWaitSec 0 and kept sleeping even
# though releasing that share could not make enough room. Also verifies it still waits when releasing the share WOULD
# leave enough room (9,000 MB free).
t_hostsharewait() {
  local b=$T/$CASE/bin sd=$T/$CASE/shares hold=''
  setup '[]'
  packcopy .conveyor/test-file.sh .conveyor/test-share.sh conveyor/lib/slots.sh conveyor/lib/portable.sh
  tune --arg c 'bash .conveyor/test-file.sh' '.test.fileCommand = $c'
  mkdir -p "$b" "$sd" "$R/conveyor/tests" "$XDG_CONFIG_HOME/conveyor" \
    && printf '%s\n' '{"testTmpMB": 4096, "testTmpWaitSec": 0}' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    && printf '#!/usr/bin/env bash\n# timeout: 4\ntouch %q\n' "$T/$CASE/ran" > "$R/conveyor/tests/s.test.sh" \
    && git -C "$R" add -f conveyor/tests/s.test.sh \
    && printf '%s\n' '#!/usr/bin/env bash' 'printf "Filesystem 1024-blocks Used Available Capacity Mounted on\nstub 99999999 0 7987200 0%% /stub\n"' > "$b/df" \
    && printf '#!/usr/bin/env bash\nexit 1\n' > "$b/python3" && chmod +x "$b/df" "$b/python3" \
    && mkfifo "$sd/ready" "$sd/done" || fail "fixture or fifos could not be made"
  fx_wt :
  ( exec 9>"$sd/r.other" && flock 9 && printf '4194304\t/stub\t/other/f\n' >&9 && echo ok > "$sd/ready" && read -r _ < "$sd/done" ) & hold=$!
  read -r _ < "$sd/ready"
  # 7,800 MB free < 8,192 MB needed before other shares; testTmpWaitSec 0 must fail at once with no wait logged.
  printf 'fail\tconveyor/tests/s.test.sh\n' > "$FXWT.rerun"
  fx_in "export PATH=\"$b:\$PATH\" CONVEYOR_TEST_SHARES=\"$sd\"; tests \"$FXWT\" test.fileCommand alone; r=\$?; echo \"\$r\" > \"$T/$CASE/rc\"; voidrun \"$FXWT\" \"\$r\" > \"$T/$CASE/void\"; cat \$(testlogs \"$FXWT\") > \"$T/$CASE/log\""
  echo go > "$sd/done"; wait "$hold" 2>/dev/null || true
  RC=$(cat "$T/$CASE/rc" 2>/dev/null)
  [ "${RC:-0}" != 0 ] && [ ! -e "$T/$CASE/ran" ] && ! grep -q '^TESTRUN wait' "$T/$CASE/log" \
    && grep -q 'a problem of the host, not of a test' "$T/$CASE/void" && ! grep -q 'it waited' "$T/$CASE/void" \
    || fail "with 7,800 MB free (< 8,192 MB before other shares) and testTmpWaitSec 0, share_room waited on the other share: exit $RC, void=$(cat "$T/$CASE/void" 2>&1), log=$(cat "$T/$CASE/log" 2>&1)"
  # Positive check: with 9,000 MB free (>= 8,192 MB once the other 4,096 MB share releases) and testTmpWaitSec 0,
  # share_room still waits for the other share to release rather than failing at once.
  rm -f "$sd/r.other" "$sd/ready" "$sd/done" && mkfifo "$sd/ready" "$sd/done" || fail "fifos 2 could not be made"
  ( exec 9>"$sd/r.other" && flock 9 && printf '4194304\t/stub\t/other/f\n' >&9 && echo ok > "$sd/ready" && read -r _ < "$sd/done" ) & hold=$!
  read -r _ < "$sd/ready"
  printf '%s\n' '#!/usr/bin/env bash' \
      "! grep -qs \$'^TESTRUN wait\\tconveyor/tests/s.test.sh\$' \"\$CONVEYOR_TEST_LOG/test-file.log\" || { [ -e '$sd/sent' ] || { : > '$sd/sent'; echo go > '$sd/done'; }; }" \
      'printf "Filesystem 1024-blocks Used Available Capacity Mounted on\nstub 99999999 0 9216000 0%% /stub\n"' > "$b/df" && chmod +x "$b/df"
  printf 'fail\tconveyor/tests/s.test.sh\n' > "$FXWT.rerun"
  fx_in "export PATH=\"$b:\$PATH\" CONVEYOR_TEST_SHARES=\"$sd\"; tests \"$FXWT\" test.fileCommand alone; r=\$?; echo \"\$r\" > \"$T/$CASE/rc\"; voidrun \"$FXWT\" \"\$r\" > \"$T/$CASE/void\""
  [ -e "$sd/sent" ] || echo go > "$sd/done"
  wait "$hold" 2>/dev/null || true
  [ -e "$T/$CASE/ran" ] || fail "with 9,000 MB free (enough once the other share ends), testTmpWaitSec 0 did not wait for the other share: exit $(cat "$T/$CASE/rc" 2>/dev/null), void=$(cat "$T/$CASE/void" 2>&1)"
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

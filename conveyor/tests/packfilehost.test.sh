#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases (#3187): the one-file runner, .conveyor/test-file.sh (test.fileCommand: testrun.sh tests()), when the
# host's temp space keeps a file from starting, or makes it wait: the lines it logs for the engine's voidrun() and
# hostwaited(), which keep such a run from being read as a failed test or counted toward the card's block.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Main ($R) with this checkout's one-file runner as test.fileCommand, the host file <host json>, and card c7's worktree
# with conveyor/tests/s.test.sh, an engine case file (share_casefile(): the runner's way of running the file that
# failed for #3187), which writes $T/$CASE/ran and which its run list names as failed. Then the engine's tests() of
# that list, as a card's test step runs it, with <path> leading PATH: its exit in RC, voidrun() of it in
# $T/$CASE/void, and the run's logs (testlogs()) in $T/$CASE/log.
hostrun() { # <host json> <path>
  local p
  setup '[]'
  # The fixture's main ignores conveyor/ (its state folder): these are added with -f, as the engine's files are tracked.
  for p in .conveyor/test-file.sh .conveyor/test-share.sh; do
    mkdir -p "$R/${p%/*}" && cp "$SRC/../$p" "$R/$p" && git -C "$R" add -f "$p" || fail "$p could not be copied into main"
  done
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

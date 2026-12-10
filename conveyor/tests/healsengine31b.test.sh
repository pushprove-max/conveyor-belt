#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases of one self-heals batch of area:engine, after its review, each by a direct call of the function that had
# the fault: the build brief of a stabilise card (speedbrief()) and the temp folder of a test run (testtmpenv()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: the brief of a stabilise card held the file to 1.10 times main's cost whenever main's run gave CPU
# seconds, but speedproof() drops that figure for the CPU seconds above when main's run fails, even with CPU seconds
# (mergecpu() fail). The brief must say a failing run counts as one that gives none.
t_h31bstabfail() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'cd "$CONVEYOR_MAIN" && speedbrief c7 "$CONVEYOR_MAIN" f.test.sh "{\"number\":7,\"body\":\"VERDICT: stabilise\"}"'
  [ "$RC" = 0 ] && grep -qF "A run on main's code that fails counts as one that gives none, even when it gives CPU seconds." "$T/$CASE/run.out" \
    || fail "the stabilise brief does not say that a failing run on main's code is held to the CPU seconds above (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it would catch: testtmpfs() reads the free room of the temp folder through p_dfk; a parse that reads the wrong
# field picks the wrong folder. Through testtmpenv(), its caller in testonce(), with TMPDIR unset (the test-file runner
# sets one, so a run of a file never reaches this read), testTmpMB 1 and one slot: a df that shows 4096 KiB free (at
# least 2 * 1 * 1024 KiB) gives the shm folder, one that shows 1024 KiB gives /tmp.
t_h31btmpauto() {
  local c=$T/$CASE
  setup '[]'
  # The shm folder is taken only on Linux: elsewhere testtmpfs() gives /tmp whatever df says.
  [[ $OSTYPE == linux* ]] || return 0
  mkdir -p "$c/bin" "$c/shm" "$c/config/conveyor" && printf '{"testTmpMB": 1}\n' > "$c/config/conveyor/host.json" \
    && printf '%s\n' '#!/usr/bin/env bash' "printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\\nstub 99999999 0 %s 0%% /stub\\n' \"\$(cat '$c/room')\"" > "$c/bin/df" \
    && chmod +x "$c/bin/df" || fail "the df stub or the host file could not be made"
  echo 4096 > "$c/room"
  fx_in "export PATH=\"$c/bin:\$PATH\" XDG_CONFIG_HOME=\"$c/config\" CONVEYOR_TEST_SHM=\"$c/shm\" SLOT_N=1 && unset TMPDIR && testtmpenv \"$c/out\" && echo \"tmp=\$TMPDIR\""
  [ "$RC" = 0 ] && grep -qx "tmp=$c/shm" "$c/run.out" || fail "with 4096 KiB free, testtmpenv did not take the shm folder (exit $RC): $(cat "$c/run.out")"
  echo 1024 > "$c/room"
  fx_in "export PATH=\"$c/bin:\$PATH\" XDG_CONFIG_HOME=\"$c/config\" CONVEYOR_TEST_SHM=\"$c/shm\" SLOT_N=1 && unset TMPDIR && testtmpenv \"$c/out\" && echo \"tmp=\$TMPDIR\""
  [ "$RC" = 0 ] && grep -qx "tmp=/tmp" "$c/run.out" || fail "with 1024 KiB free, testtmpenv did not fall back to /tmp (exit $RC): $(cat "$c/run.out")"
}

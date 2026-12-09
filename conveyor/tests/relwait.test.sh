#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of the bounded wait of a detached release run (relwaitfifo(), relwaitend(), lib/relskip.sh), through
# `release-run skip` (relskipgo()); `release-run anyway` (releasego()) has its case in healscommands.test.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: release-run skip, once its run ended within the wait, did not give its caller the run's result (here a
# refusal: no notes) and exit, or left its FIFO folder behind.
t_relwaitskip() {
  setup '[]'
  local out rc
  out=$(loop release-run skip 9.9.9 --by owner 2>&1); rc=$?
  [ "$rc" != 0 ] && [[ $out == *"refused, nothing"* ]] && [[ $out != *"is running without the test suite"* ]] \
    || fail "release-run skip gave no result of its refused run (exit $rc): $out"
  ! compgen -G "$T/$CASE/cards/release/skip.*" > /dev/null || fail "the ended run left its FIFO folder: $(ls "$T/$CASE/cards/release")"
}

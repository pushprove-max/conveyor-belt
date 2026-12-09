#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 30
# Engine cases: the cases' virtual clock, clock_advance (lib.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: with CONVEYOR_NOW unset, clock_advance started a `date` process for the time, where bash's own
# EPOCHSECONDS gives it with none. Here `date` is a function and, first on PATH, a program that each print 5: a
# clock_advance that runs either (`date` or `command date`) moves the clock to 65, not to now and 60 s.
t_clockadvancenow() {
  local t0 got
  mkdir -p "$T/$CASE/bin" && printf '#!/bin/sh\necho 5\n' > "$T/$CASE/bin/date" && chmod +x "$T/$CASE/bin/date" || fail "the date stand-in could not be made"
  t0=$EPOCHSECONDS
  got=$(unset CONVEYOR_NOW; PATH=$T/$CASE/bin:$PATH; date() { echo 5; }; clock_advance 60 && echo "$CONVEYOR_NOW") || fail "clock_advance 60 with CONVEYOR_NOW unset failed"
  [ "$got" -ge $((t0 + 60)) ] && [ "$got" -le $((EPOCHSECONDS + 60)) ] \
    || fail "clock_advance 60 with CONVEYOR_NOW unset gave $got, not the time now and 60 s ($((t0 + 60)) or later): it ran date"
}

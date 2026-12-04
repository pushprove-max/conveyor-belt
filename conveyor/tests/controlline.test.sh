#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: what `conveyor.sh control <action>` prints (control(), lib/control.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug caught: every action printed the whole control record after its change, 37.5K characters on a record with
# hundreds of held issues, into the context of the Foreman that ran it. An action prints one line and exits 0, and
# `control` with no action then prints the record with the change. A refused action still prints nothing on stdout
# and exits 2.
t_controlline() {
  setup "$(jq -cs . <(issue 7 2026-01-01))"
  local out rc
  # Compared byte for byte from a file: $(...) drops trailing newlines, so a blank line after the one line would pass.
  loop control hold 7 > "$T/$CASE/hold.out"; rc=$?
  [ "$rc" = 0 ] && cmp -s "$T/$CASE/hold.out" <(printf '%s\n' 'conveyor: control hold 7: saved') \
    || fail "control hold 7: exit $rc, not 0 with only its one line; printed: $(cat -A "$T/$CASE/hold.out")"
  out=$(loop control) && jq -e '.held | index(7) != null' <<<"$out" >/dev/null \
    || fail "control, after control hold 7, did not print a record with 7 in held: $out"
  out=$(loop control hold x 2>/dev/null); rc=$?
  [ "$rc" = 2 ] && [ -z "$out" ] || fail "control hold x: exit $rc, not 2 with nothing on stdout; printed: $out"
}

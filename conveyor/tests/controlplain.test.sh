#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: `control release --plain`, the Board's Order first release, and `control hold --released`, its Undo's
# hold (control(), lib/control.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: another tab queued #5 after the Board chose the batch `release --plain 5 6` and before the host read
# the record under its lock. The host skipped #5, but its line named 5 and 6, so the Board could not tell that this
# release did not release #5, and Undo of Order first held #5 again. The line names only the issues it released.
# It also names the time it dated them with: the Board read that time from a record read after the release, and when
# another tab had held and queued each issue of the batch again before that read, the Undo took that tab's time and
# held the issue again.
t_controlreleaseplainsaid() {
  local out c
  setup "$(jq -cs . <(issue 5 2026-01-01) <(issue 6 2026-02-01))"
  c=$ST/control.json
  loop control hold 6 >/dev/null || fail "hold 6 was refused"
  out=$(CONVEYOR_NOW=1767225600 loop control release --plain 5 6 2>&1) || fail "control release --plain 5 6 failed: $out"
  [ "$out" = 'conveyor: control release --plain --at 2026-01-01T00:00:00Z 6: saved' ] \
    || fail "control release --plain 5 6, #5 not held and #6 held, printed '$out', not the line that names #6 alone and its time"
  [ "$(jq -c '[.held, .released["6"]]' "$c")" = '[[],"2026-01-01T00:00:00Z"]' ] \
    || fail "control release --plain 5 6 did not release #6 at the time its line names: $(cat "$c")"
  out=$(loop control release --plain 5 6 2>&1) || fail "control release --plain 5 6, none held, failed: $out"
  [ "$out" = 'conveyor: control release --plain: saved' ] \
    || fail "control release --plain 5 6, none held, printed '$out', not the line that names no issue"
}

# Bug it catches: Undo of Order first held again each issue Order first released, by its number alone. Another tab
# held #5 and queued it again after that release, and the Undo held #5 again, undoing that Queue. `control hold
# --released <time>` holds again only the issues its record, read under the lock, does not hold and shows released at
# that time, and its line names those.
t_controlholdreleasedsaid() {
  local out c
  setup "$(jq -cs . <(issue 5 2026-01-01) <(issue 6 2026-02-01))"
  c=$ST/control.json
  loop control hold 5 6 >/dev/null || fail "hold 5 6 was refused"
  CONVEYOR_NOW=1767225600 loop control release --plain 5 6 >/dev/null || fail "release --plain 5 6 was refused"
  # The other tab: a hold of #5, then a Queue of #5, a few seconds later.
  loop control hold 5 >/dev/null || fail "hold 5 was refused"
  CONVEYOR_NOW=1767225609 loop control release 5 >/dev/null || fail "release 5 was refused"
  out=$(loop control hold --released 2026-01-01T00:00:00Z 5 6 2>&1) || fail "control hold --released 5 6 failed: $out"
  [ "$out" = 'conveyor: control hold --released 2026-01-01T00:00:00Z 6: saved' ] \
    || fail "control hold --released 2026-01-01T00:00:00Z 5 6, #5 queued again since, printed '$out', not the line that names #6 alone"
  [ "$(jq -c '[.held, .released["5"]]' "$c")" = '[[6],"2026-01-01T00:00:09Z"]' ] \
    || fail "control hold --released 2026-01-01T00:00:00Z 5 6 did not hold #6 alone: $(cat "$c")"
  out=$(loop control hold --released soon 5 2>&1) && fail "control hold --released soon 5 was taken: $out"
  [ "$(jq -c .held "$c")" = '[6]' ] || fail "control hold --released soon 5 changed the record: $(cat "$c")"
}

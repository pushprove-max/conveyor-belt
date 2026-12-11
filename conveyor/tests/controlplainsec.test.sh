#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine case: `control release --plain`, the Board's Order first release, keeps the control lock until the second it
# dates its issues with ends (control(), lib/control.sh), so the Undo's `control hold --released` never takes a later
# release of one of them for its own.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: Order first released #5 in second T, and another tab held #5 and queued it again in that same
# second: the record showed #5 released at T again, so the Undo's hold --released T held #5 again and undid that Queue.
# The other tab's hold waits on the control lock, so it acts as soon as release --plain returns: the case checks that
# T has ended by then, and that the Undo then leaves #5 queued. On the real clock, as that wait on it is the fix.
t_controlplainsecond() {
  local out c t
  setup "$(jq -cs . <(issue 5 2026-01-01) <(issue 6 2026-02-01))"
  c=$ST/control.json
  loop control hold 5 6 >/dev/null || fail "hold 5 6 was refused"
  out=$(loop control release --plain 5 6 2>&1) || fail "control release --plain 5 6 failed: $out"
  t=$(jq -r '.released["5"]' "$c")
  [ "$out" = "conveyor: control release --plain --at $t 5 6: saved" ] || fail "control release --plain 5 6, #5 dated $t, printed '$out'"
  [ "$(jq -r '$t | fromdate' --arg t "$t" <<<null)" -lt "$(date +%s)" ] \
    || fail "control release --plain 5 6 dated #5 $t and returned before that second ended: a hold and Queue in it date #5 $t again"
  # The other tab: a hold of #5, then a Queue of #5.
  loop control hold 5 >/dev/null || fail "hold 5 was refused"
  loop control release 5 >/dev/null || fail "release 5 was refused"
  out=$(loop control hold --released "$t" 5 6 2>&1) || fail "control hold --released $t 5 6 failed: $out"
  [ "$out" = "conveyor: control hold --released $t 6: saved" ] && [ "$(jq -c .held "$c")" = '[6]' ] \
    || fail "control hold --released $t 5 6, #5 held and queued again in another tab, printed '$out' and left held $(jq -c .held "$c")"
}

# Bug it catches: the case above reads the real clock, but the pack's test.files had no noCache entry for this file,
# so a card's run (cacheoff(), lib/testcache.sh) could keep off this file on a kept pass and skip the clock check. The
# real cacheoff() runs with this repository's pack (in $SRC/..) and a kept pass of this file at commit abc (cachehits(),
# as the cache gives one): it runs the file, saying why, and writes no line to keep it off.
t_controlplainsecnocache() {
  local f=conveyor/tests/controlplainsec.test.sh w=$T/$CASE/wt
  setup '[]'
  fx_in 'PACK='"$(printf %q "$SRC/../.conveyor/project.json")"'; cachehits() { printf "%s\tabc\n" '"$f"'; }; TEST_FILES='"$f"' cacheoff '"$(printf %q "$w")"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = "TESTRUN why"$'\t'"$f"$'\t'"its test.files entry sets noCache, so no kept pass of it is used and the test runs" ] \
    && ! grep -q "$f" "$w.rerun" 2>/dev/null \
    || fail "cacheoff with this repository's pack and a kept pass of $f did not run it as noCache (exit $RC): $(cat "$T/$CASE/run.out") $(cat "$w.rerun" 2>/dev/null)"
}

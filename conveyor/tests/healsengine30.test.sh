#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases of one self-heals batch of area:engine (30 of 69), each by a direct call of the code that had the
# fault: a card session's brief of a command's output (tools/outbrief.sh) and an added flaky sighting under the
# flaky-test record's lock (flaky(), lib/flaky.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: outbrief.sh counted bytes (wc -c), not characters, so output of exactly 3,500 characters (its
# OB_WHOLE) with one two-byte character (3,501 bytes) was cut to a head and a tail, and its file kept, not printed whole.
t_h30briefchars() {
  local d=$T/$CASE f got
  mkdir -p "$d" && f=$d/out && { printf 'é'; printf 'a%.0s' {1..3498}; echo; } > "$f" || fail "the output file could not be written"
  [ "$(wc -c < "$f")" = 3501 ] || fail "the fixture is not 3,501 bytes: $(wc -c < "$f")"
  got=$(CONVEYOR_BRIEFS='' bash "$SRC/tools/outbrief.sh" "$f" 0) || fail "outbrief.sh failed: $got"
  [ "$got" = "$(printf 'é'; printf 'a%.0s' {1..3498})" ] && [ ! -e "$f" ] \
    || fail "3,500 characters in 3,501 bytes were not printed whole (file kept: $([ -e "$f" ] && echo yes || echo no)): ${got:0:200}"
}

# Bug it catches: an added sighting of a case whose last filed issue (#9) is closed read #9's state and closing time
# twice under the flaky-test record's lock: once in flakyclosed() and again in flakyfile(), each a GitHub call of up to
# 20 seconds. Two earlier sources and this third one, all after #9 closed, file one issue, as before; #9 is read once.
t_h30flakyoneread() {
  setup '[]'
  local c='tests/a.test.sh: one' e a
  printf -v a '%(%Y-%m-%dT%H:%M:%SZ)T' "$((EPOCHSECONDS - 3600))"
  printf -v e '%(%Y-%m-%dT%H:%M:%SZ)T' "$((EPOCHSECONDS - 60))"
  # The gh stub logs each state read of an issue as a line of $STUB/state-viewed.
  jq -cn --arg c "$c" --arg t "$e" '{entries: [{case: $c, source: "s1", time: $t}, {case: $c, source: "s2", time: $t}],
    filed: [{case: $c, issue: 9}]}' > "$ST/flaky.json" && echo CLOSED > "$STUB/state.9" && echo "$a" > "$STUB/closedAt.9" \
    || fail "the fixture could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'flaky s3 "$(jq -cn --arg c "'"$c"'" "[{case: \$c, note: \"failed, then passed\"}]")"'
  [ "$RC" = 0 ] || fail "flaky() failed (rc $RC): $(cat "$T/$CASE/run.out")"
  [ "$(wc -l < "$STUB/filed" 2>/dev/null)" = 1 ] || fail "the third source after #9 closed did not file one issue: $(cat "$STUB/filed" "$T/$CASE/run.out" 2>&1)"
  [ "$(cat "$STUB/state-viewed")" = 9 ] || fail "#9's state was not read from GitHub once: $(tr '\n' ' ' < "$STUB/state-viewed")"
}

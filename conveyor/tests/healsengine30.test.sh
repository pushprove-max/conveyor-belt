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

# Long output moved out of the private step folder and survived the step in the card's briefs.
t_h30briefstep() {
  setup '[]'
  fx_in 'w=$CARDS/c7
    mkdir -p "$CARDS" || exit 1
    briefstep() {
      # Linux exposes the same folder under a second name inside the sandbox.
      ln -s "$TMPDIR" "$1.alias" || return 1
      local f=$1.alias/outbrief.sample rc=0
      printf "%04000d" 0 > "$f"
      CONVEYOR_BRIEFS=$1.briefs bash "$HERE/tools/outbrief.sh" "$f" 9 > "$STUB/brief" || rc=$?
      [ "$rc" = 9 ] && [ -s "$f" ] && grep -qF "$f" "$STUB/brief" && echo "{}"
    }
    apitries "$w" build "$w.out" briefstep "$w" && [ ! -e "$w.tmp" ] && [ ! -e "$w.briefs/outbrief.sample" ]'
  [ "$RC" = 0 ] || fail "long output was lost during the step or survived cleanup: $(cat "$T/$CASE/run.out" "$STUB/brief")"
}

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

# Self-heals entry hd77b214d4b71. Bug it catches: outbrief.sh cut each long line with substr($0, 1, 300) under
# LC_ALL=C, which counts bytes, not UTF-8 characters, so a 300-character line holding a multibyte character lost its
# final `;` and a 301-character line could be cut inside a multibyte character.
t_h30brieflinechars() {
  local d=$T/$CASE f got l1 l2 a298 a299
  mkdir -p "$d" && f=$d/out || fail "the fixture folder could not be made"
  a298=$(printf 'a%.0s' {1..298}) a299=$(printf 'a%.0s' {1..299})
  l1="é${a298};" l2="${a299}—Z"
  { printf '%s\n%s\n' "$l1" "$l2"; for _ in {1..70}; do printf 'b%.0s' {1..50}; echo; done; } > "$f" || fail "the output file could not be written"
  got=$(CONVEYOR_BRIEFS='' bash "$SRC/tools/outbrief.sh" "$f" 0) || fail "outbrief.sh failed: $got"
  [ "$(sed -n '1p' <<<"$got")" = "$l1" ] \
    || fail "a 300-character line with a two-byte character lost its end: $(sed -n '1p' <<<"$got")"
  [ "$(sed -n '2p' <<<"$got")" = "${a299}—" ] \
    || fail "a 301-character line ending in a three-byte character plus Z was not cut cleanly at 300 characters: $(sed -n '2p' <<<"$got")"
}

# Bug it catches: an added sighting of a case whose last filed issue (#9) is closed read #9's state and closing time
# twice under the flaky-test record's lock: once in flakyclosed() and again in flakyfile(), each a GitHub call of up to
# 20 seconds. Two earlier sources and this third one, all after #9 closed, file one issue, as before; #9 is read once.
t_h30flakyoneread() {
  setup '[]'
  local c='tests/a.test.sh: one' e a
  printf -v a '%(%Y-%m-%dT%H:%M:%SZ)T' "$((EPOCHSECONDS - 3600))"
  printf -v e '%(%Y-%m-%dT%H:%M:%SZ)T' "$((EPOCHSECONDS - 60))"
  # The gh stub logs each individual `gh issue view --json state` read as a line of $STUB/state-viewed (batched reads go to $STUB/state-batch).
  jq -cn --arg c "$c" --arg t "$e" '{entries: [{case: $c, source: "s1", time: $t}, {case: $c, source: "s2", time: $t}],
    filed: [{case: $c, issue: 9}]}' > "$ST/flaky.json" && echo CLOSED > "$STUB/state.9" && echo "$a" > "$STUB/closedAt.9" \
    || fail "the fixture could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'flaky s3 "$(jq -cn --arg c "'"$c"'" "[{case: \$c, note: \"failed, then passed\"}]")"'
  [ "$RC" = 0 ] || fail "flaky() failed (rc $RC): $(cat "$T/$CASE/run.out")"
  [ "$(wc -l < "$STUB/filed" 2>/dev/null)" = 1 ] || fail "the third source after #9 closed did not file one issue: $(cat "$STUB/filed" "$T/$CASE/run.out" 2>&1)"
  [ "$(cat "$STUB/state-viewed")" = 9 ] || fail "#9's state was not read from GitHub once: $(tr '\n' ' ' < "$STUB/state-viewed")"
}

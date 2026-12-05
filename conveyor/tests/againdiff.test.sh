#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: again() (lib/donewhen.sh) tells a fix session each repeated finding and shows the diff of each fix
# round it names once (againdiff(), lib/dwwhy.sh), however many findings name that round (#2937).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Writes <rounds>/1.diff and 2.diff in the case's folder, and prints three repeats() lines, the rounds of each given:
# finding n names <rounds>/<its round>.diff and the proof "proof n".
againrep() { # <round of finding 1> <of 2> <of 3>
  local d=$T/$CASE/wt.rounds i=0 r; mkdir -p "$d" || return 1
  printf '+round one body\n' > "$d/1.diff" && printf '+round two body\n' > "$d/2.diff" || return 1
  for r in "$@"; do i=$((i + 1))
    jq -cn --arg i "$i" --arg f "$d/$r.diff" '{id: "E\($i)", line: "[P2] a.txt:\($i) finding \($i)", level: "P2", rounds: 1, before: "[P2] a.txt:\($i) proof \($i)", diff: $f}'
  done
}
againrun() { bash -c '. "$1/lib/donewhen.sh" && again "$2"' _ "$SRC" "$1"; } # <repeats() lines>; donewhen.sh sources dwwhy.sh
# Fails unless finding <n> of <out> is there with its proof, and the line under its proof is <want>: the diff of the
# round it names (`block`) or the pointer to that round's diff shown above (`above`), naming round <round>'s file.
againunder() { # <out> <n> <round> <block | above>
  local f=$T/$CASE/wt.rounds/$3.diff want got
  if [ "$4" = block ]; then want="The diff of the fix round after that review (the file $f):"
  else want="The diff of the fix round after that review (the file $f) is shown above, under an earlier finding."; fi
  grep -qx "## \[P2\] a.txt:$2 finding $2" <<<"$1" || fail "again() lost finding $2: $1"
  got=$(grep -x -A1 "\[P2\] a.txt:$2 proof $2" <<<"$1" | sed -n 2p)
  [ "$got" = "$want" ] || fail "again(): under the proof of finding $2 (round $3) want '$want', got '$got': $1"
}

# Bug it catches: again() pasted the same fix round's diff (up to 20000 bytes) once per finding, so 3 findings of one
# round carried 3 copies of it. Each finding and its proof stays; the diff shows under the first, the 2 others point
# to it by its file.
t_againonce() {
  local rep out; rep=$(againrep 1 1 1) || fail "the repeats lines"
  out=$(againrun "$rep") || fail "again() failed: $out"
  againunder "$out" 1 1 block; againunder "$out" 2 1 above; againunder "$out" 3 1 above
  [ "$(grep -cx '+round one body' <<<"$out")" = 1 ] || fail "again() of 3 findings of one round did not show its diff once: $out"
}

# Bug it catches: a fix that shows only the first round's diff (or one diff for the whole list), or that points a
# finding at the wrong round's diff, drops or mislabels a round: findings of rounds 1, 2, 1 show both diffs, each once,
# and the third points to round 1's.
t_againtwo() {
  local rep out; rep=$(againrep 1 2 1) || fail "the repeats lines"
  out=$(againrun "$rep") || fail "again() failed: $out"
  againunder "$out" 1 1 block; againunder "$out" 2 2 block; againunder "$out" 3 1 above
  [ "$(grep -cx '+round one body' <<<"$out")" = 1 ] && [ "$(grep -cx '+round two body' <<<"$out")" = 1 ] \
    || fail "again() of findings of two rounds did not show each round's diff once: $out"
}

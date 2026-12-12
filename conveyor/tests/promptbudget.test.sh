#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# The runner supplies the shared fixture when this file runs alone.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

promptbytes() { # <file> <reviewed byte ceiling>
  local bytes
  bytes=$(wc -c < "$1") && [ "$bytes" -gt 0 ] && [ "$bytes" -le "$2" ] || fail "${1##*/}: expected 1 to $2 bytes, got $bytes"
}

# Catch rule growth that makes every card pay for a larger prompt, including in the shorter test mode.
t_promptbudget() {
  setup '[]'
  local dir=$T/$CASE core=$SRC/rules/card-core.md words
  words=$(wc -w < "$core") && [ "$words" -le 2100 ] || fail "card-core.md exceeds 2100 words: $words"
  issue 7 2026-01-01 > "$dir/issue" || fail "could not write the fixture issue"
  jq -r '"# Issue #\(.number): \(.title)\n\n\(.body)"' "$dir/issue" > "$dir/brief" || fail "could not make the brief"
  fx_in '
    dir=$T/$CASE
    issue=$(<"$dir/issue") && brief=$(<"$dir/brief") || exit 1
    for step in false true; do
      CARDCTL="{\"rules\":{\"teststeponly\":$step}}"
      rules=$(cardrules "$issue") && hdr=$(header) || exit 1
      cardprompt c7 "$hdr" "$rules" "$brief" > "$dir/build-$step" || exit 1
    done
    printf "%s" "$REVIEWT" > "$dir/review" &&
    printf "%s" "$FIXREVIEW${REVIEWT#"$REVIEWHEAD"}" > "$dir/fix-review" &&
    judgeprompt > "$dir/judge"'
  [ "$RC" = 0 ] || fail "prompt assembly failed: $(cat "$dir/run.out")"

  # Reviewed UTF-8 byte limits: measured sizes plus 10%, rounded up to a multiple of 512.
  promptbytes "$core" 12800
  promptbytes "$dir/build-false" 14848
  promptbytes "$dir/build-true" 14848
  promptbytes "$dir/review" 6656
  promptbytes "$dir/fix-review" 6656
  promptbytes "$dir/judge" 9216
}

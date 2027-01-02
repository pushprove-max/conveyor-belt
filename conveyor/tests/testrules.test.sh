#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the test rules' read of the flaky-test record (testrulesmatches() and testrulespass(),
# lib/testrules.sh), through `testrules preview` and `testrulespass`.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: testrulesmatches() replaced an unreadable, unsearchable-dir, damaged, non-object, or multi-value
# flaky.json with `{}`, or leaked raw jq diagnostics before Conveyor's message. `testrules preview` and testrulespass()
# must return nonzero, print only the existing message, and file nothing. Missing and readable empty (0-byte)
# flaky.json must still use `{}` and match nothing.
t_testrulesflaky() {
  setup '[]'
  tune '.test.rules.on = true | .test.rules.list = [{name: "flaky", on: true, measure: "flaky", limit: 1, runs: 1, minRuns: 0, days: 7}]'
  local bad out want='conveyor: test rules: the records could not be read; nothing filed'
  # Damaged JSON, non-object JSON, and multiple JSON values all fail preview with only Conveyor's message.
  for bad in '{bad' '[]' 'null' '{}{}'; do
    printf '%s' "$bad" > "$ST/flaky.json" || fail "the damaged flaky.json fixture could not be written"
    fx_in 'testrules preview'
    out=$(cat "$T/$CASE/run.out")
    [ "$RC" != 0 ] && [ "$out" = "$want" ] \
      && [ ! -e "$STUB/filed" ] && [ ! -e "$ST/testrules.json" ] && [ ! -e "$ST/testrules.jsonl" ] \
      || fail "testrules preview accepted bad flaky.json '$bad' or changed its message (rc $RC): $out"
  done
  # Unsearchable state folder with flaky.json present must not be treated as a missing record.
  printf '{}' > "$ST/flaky.json" || fail "the flaky.json fixture could not be written"
  chmod u-x "$ST" || fail "the state folder search permission could not be removed"
  fx_in 'testrules preview'
  chmod u+x "$ST" || fail "the state folder search permission could not be restored"
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" != 0 ] && [ "$out" = "$want" ] \
    && [ ! -e "$STUB/filed" ] && [ ! -e "$ST/testrules.json" ] && [ ! -e "$ST/testrules.jsonl" ] \
    || fail "testrules preview treated an unsearchable state folder as missing flaky.json (rc $RC): $out"
  # Unreadable empty (0-byte) flaky.json must not be treated as an empty record.
  : > "$ST/flaky.json" && chmod 000 "$ST/flaky.json" || fail "the unreadable empty flaky.json fixture could not be written"
  fx_in 'testrules preview'
  chmod 600 "$ST/flaky.json" || fail "flaky.json permissions could not be restored"
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" != 0 ] && [ "$out" = "$want" ] \
    && [ ! -e "$STUB/filed" ] && [ ! -e "$ST/testrules.json" ] && [ ! -e "$ST/testrules.jsonl" ] \
    || fail "testrules preview treated an unreadable empty flaky.json as empty (rc $RC): $out"
  # A normal pass with the switch on also fails cleanly and writes no record or issue.
  printf '%s' '{bad' > "$ST/flaky.json" || fail "the damaged flaky.json fixture could not be written"
  fx_in 'testrulespass'
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" != 0 ] && [ "$out" = "$want" ] \
    && [ ! -e "$STUB/filed" ] && [ ! -e "$ST/testrules.json" ] && [ ! -e "$ST/testrules.jsonl" ] \
    || fail "testrulespass accepted damaged flaky.json or changed its message (rc $RC): $out"
  # Missing flaky.json uses {} and matches nothing.
  rm -f "$ST/flaky.json"
  fx_in 'testrules preview'
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ "$out" = 'The test rules match no file now.' ] \
    || fail "testrules preview with missing flaky.json did not match nothing (rc $RC): $out"
  # Empty (0-byte) readable flaky.json also uses {} and matches nothing.
  : > "$ST/flaky.json"
  fx_in 'testrules preview'
  out=$(cat "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ "$out" = 'The test rules match no file now.' ] \
    || fail "testrules preview with empty flaky.json did not match nothing (rc $RC): $out"
}

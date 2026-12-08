#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: record() (lib/records.sh) writes a Test step's line with the fields the engine puts on it, and when a
# line cannot be written, the card's block reason names the part that failed (building the line, the append, the
# sync) and why.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches (#3109): four cards passed review and blocked at the Test step with "could not write the test line".
# Their test line had a verdict with why (a fixture file its runner found no tests in: a selection error, verdicts(),
# lib/mainred.sh), which the record check (pylib/schema.py Verdict) refused. The line here has that verdict and a
# hidden run record with says and seen; it must be written through the real record() and state.py append, no block.
t_recordwhytestline() {
  setup '[]'; fx_wt : b.txt one
  fx_in 'block() { printf "%s\n" "$4" >> "$STUB/why"; }
    record c7 7 test pass "{\"sec\":40,\"verdicts\":[{\"case\":\"web/src/__tests__/fixtures/cal.json\",\"verdict\":\"card\",\"why\":\"the runner found no tests in it: a selection error\"}],\"hidden\":{\"commit\":\"abc\",\"patchId\":\"def\",\"files\":[{\"path\":\"t/h.test.sh\",\"says\":\"It holds.\",\"rc\":0,\"seconds\":2}],\"pass\":true,\"seen\":false}}"'
  [ "$RC" = 0 ] && [ ! -e "$STUB/why" ] \
    && [ "$(st 'select(.card == "c7" and .step == "test") | [.verdicts[0].why, .hidden.seen] | @json')" = '["the runner found no tests in it: a selection error",false]' ] \
    || fail "a test line with a selection error's verdict and a hidden record was not written (exit $RC): block: $(cat "$STUB/why" 2>/dev/null) $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#3109): a line that could not be written blocked its card with "could not write the <step> line"
# alone, so the Foreman could not tell a line that did not build from a refused append or a failed sync. Each part
# fails here in turn through the real record() (the append's refusal is the record check's own); the reason block()
# is given must name that part and its error.
t_recordwhyparts() {
  setup '[]'; fx_wt : b.txt one
  fx_in 'block() { printf "%s\n" "$4" > "$STUB/why"; }; line() { echo "jq: error: the build broke" >&2; return 5; }; record c7 7 test pass "{}"'
  [ "$RC" = 1 ] && [ "$(cat "$STUB/why")" = 'conveyor: the engine could not write the test line of this card to the card records: building the line failed: jq: error: the build broke' ] \
    || fail "a line that could not be built: its block reason does not name the build and its error (exit $RC): $(cat "$STUB/why" 2>/dev/null) $(cat "$T/$CASE/run.out")"
  rm -f "$STUB/why"
  # The real locked append is counted, not stubbed: a reason that says "twice" with one try is the bug it would hide.
  fx_in 'block() { printf "%s\n" "$4" > "$STUB/why"; }; eval "real_$(declare -f locked)"
    locked() { [ "$1" != append ] || echo x >> "$STUB/tries"; real_locked "$@"; }; record c7 7 test pass "{\"sec\":\"9\"}"'
  [ "$RC" = 1 ] && grep -q '^conveyor: the engine could not write the test line of this card to the card records: the append failed twice, a second apart (exit 2): state.py: .*field sec' "$STUB/why" \
    && [ "$(wc -l < "$STUB/tries")" = 2 ] \
    && [ -z "$(st 'select(.card == "c7" and .step == "test") | .card')" ] \
    || fail "a line the record check refused: its block reason does not name the append and the refused field, or the append was not tried twice (exit $RC, tries $(wc -l < "$STUB/tries" 2>/dev/null)): $(cat "$STUB/why" 2>/dev/null) $(cat "$T/$CASE/run.out")"
  rm -f "$STUB/why"
  fx_in 'block() { printf "%s\n" "$4" > "$STUB/why"; }; stdb() { [ "$1" = append ] || return 1; cat > /dev/null; echo x >> "$STUB/appends"; echo "state.py: cards.jsonl or its folder could not be synced to disk: EIO" >&2
      echo "state.py: the database did not take the lines (locked); it takes them from the file next" >&2; return 3; }
    RECSYNC=1 record c7 7 test pass "{}"' # state.py prints the sync error first and a cache warning after it: the reason must keep the sync's line
  [ "$RC" = 1 ] && [ "$(cat "$STUB/why")" = 'conveyor: the engine could not write the test line of this card to the card records: the line was written, but the sync to disk failed: state.py: cards.jsonl or its folder could not be synced to disk: EIO' ] \
    && [ "$(wc -l < "$STUB/appends")" = 1 ] \
    || fail "a line written and not synced: its block reason does not name the sync, or the append was tried again (exit $RC): $(cat "$STUB/why" 2>/dev/null) $(cat "$T/$CASE/run.out")"
}

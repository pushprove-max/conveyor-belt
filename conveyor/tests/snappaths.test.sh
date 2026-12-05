#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the paths of a card in the snapshot's needsYou (paths(), pylib/snapshot/snapneeds.py), where /units
# links a card that needs the owner to its evidence: a card blocked at Test, and a card waiting for a yes.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: a card blocked at Test named its failed file only in its reason text, so the reader had to find the
# file, the failing line and the step's log on the build machine by hand. Card c7, after its build, fails a.test.mjs at
# its line 4 (the stack in its test log names it) and is blocked: its paths are that file at line 4, then its test log
# where the block moved it, the kept folder of the state folder, as a path from the checkout the state folder is in.
t_snappathstest() {
  ckpt after_build
  snapblocked conveyor/state/kept/c7/c7.test
}

# Bug it catches: with the state folder outside the checkout (the host file's stateDir, beside the checkout and the
# cards folder as conveyor/e2e.test.sh sets it), the block moved c7's test log to that state folder's kept folder and
# its paths had no log at all. The log is named as a path from the cards folder.
t_snappathsaway() {
  ckpt after_build
  mv "$ST" "$T/$CASE/state" && ST=$T/$CASE/state && mkdir -p "$XDG_CONFIG_HOME/conveyor" \
    && jq -n --arg s "$ST" '{stateDir: $s}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the state folder could not be moved beside the checkout"
  [ "$(loop state-dir)" = "$ST" ] || fail "the state folder is $(loop state-dir), not the host file's stateDir $ST"
  snapblocked ../state/kept/c7/c7.test
}

# snapblocked <log path>: c7, after its build, fails a.test.mjs at its line 4 and is blocked; its paths must be that
# file at line 4, then its test log at <log path>.
snapblocked() {
  local got want
  want=$(jq -cn --arg l "$1" '[{label: "test", path: "a.test.mjs", line: 4}, {label: "log", path: $l, line: null}]')
  printf '%s\n' 'import assert from "node:assert";' '' '' 'assert.ok(1 + 1 === 3);' > "$FXWT/a.test.mjs" && mkdir -p "$FXWT.testlog" \
    && printf '%s\n' '== a.test.mjs' '-- FAIL a.test.mjs' > "$FXWT.testlog/a.log" \
    && printf '%s\n' '== a.test.mjs' 'not ok 1 - sums' "    at f ($FXWT/a.test.mjs:4:1)" '-- FAIL a.test.mjs' > "$FXWT.test" || fail "the test run's files could not be made"
  # The engine's own writers: the failed Test step's line (failline() of testfails()), then the block.
  fx_in "record c7 7 test fail \"\$(failline $(printf %q "$FXWT") 1 3 \"\$(testfails $(printf %q "$FXWT.test") 1)\" null '{}')\" \
    && block c7 7 $(printf %q "$FXWT") 'the changed tests failed again after their 2 fix rounds (exit 1); nothing landed.'"
  [ "$RC" = 0 ] || fail "the failed Test step or the block of c7 exited $RC: $(cat "$T/$CASE/run.out")"
  got=$(loop snapshot --fresh < /dev/null | jq -c '[.needsYou.blocked[] | select(.card == "c7") | .paths]') || fail "the snapshot exited non-zero"
  [ "$got" = "[$want]" ] || fail "the paths of c7, blocked at Test on a.test.mjs:4, were $got, not $want (its test line: $(st 'select(.step == "test") | .failures' | head -c 600))"
}

# Bug it catches: a card waiting for a yes to a visible change did not name the files it changed, or named every one
# of them. c7 changes 5 files and is blocked for the owner's yes: its paths name the first 3 of its kept patch's files.
t_snappathsyes() {
  local got want='[{"label":"changed","path":"a.txt","line":null},{"label":"changed","path":"b.txt","line":null},{"label":"changed","path":"e.txt","line":null}]'
  ckpt after_build
  mkdir -p "$FXWT/web" && for f in b.txt e.txt web/c.ts web/d.ts; do echo x > "$FXWT/$f" || exit 1; done && git -C "$FXWT" add -A \
    || fail "c7's change of 5 files could not be made"
  fx_in "block c7 7 $(printf %q "$FXWT") \"\${YES}guests see a Pay button\""
  [ "$RC" = 0 ] || fail "the block of c7 for the owner's yes exited $RC: $(cat "$T/$CASE/run.out")"
  got=$(loop snapshot --fresh < /dev/null | jq -c '[.needsYou.waiting[] | select(.card == "c7") | [.paths[] | select(.label == "changed")]]') \
    || fail "the snapshot exited non-zero"
  [ "$got" = "[$want]" ] || fail "the changed paths of c7, waiting for a yes with 5 files changed, were $got, not $want: $(loop snapshot | jq -c '.needsYou')"
}

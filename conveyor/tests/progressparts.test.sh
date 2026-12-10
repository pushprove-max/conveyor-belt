#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases: how setup's case progress (progresswire(), lib/setup.sh) reads the pack's test.fileCommand:
# progressparts() cuts the text into parts, progresslead() takes off what comes before the command a part runs. Each
# case calls progresswire(), as setup does, in the engine's shell (fx_in): no whole setup run is needed to wire one
# command. Its pin is this checkout's code (pinreads() reads the pack with it), in a versions folder of the case.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# progresswire() on the pack's test.fileCommand <command>, with the pin p (a link to this checkout's code). -fn: a second
# call in one case replaces the link, not adds one inside the checkout through it.
progressrun() { # <command>
  tune --arg c "$1" '.test.fileCommand = $c'
  # shellcheck disable=SC2016 # expanded in the engine's shell (fx_in)
  fx_in '. "$HERE/lib/setup.sh" || exit 9; VERSIONS='"$T/$CASE"'/versions; mkdir -p "$VERSIONS/p" && ln -sfn "$HERE" "$VERSIONS/p/conveyor" || exit 9
    progresswire p yes'
}
# Bug it catches: progresslead() read env's NAME=value words itself, cut at the first space, so a quoted value with a
# space left `y" node --test`, and setup did not see that the command runs node:test: it gave it no reporter.
t_progressenvquote() {
  setup '[]'
  progressrun 'env -u X A="x y" node --test'
  [ "$RC" = 0 ] && [ -f "$R/.conveyor/reporters/node-test.mjs" ] \
    && jq -e '.test.fileCommand | startswith("NODE_OPTIONS=") and endswith(" env -u X A=\"x y\" node --test")' "$R/.conveyor/project.json" >/dev/null \
    || fail "setup did not wire node's reporter into env -u X A=\"x y\" node --test (exit $RC): $(cat "$T/$CASE/run.out")"
}
# Bug it catches: progressparts() had its own splitter, which cut `2>&1` at its `&` and a `$'...'` quote at the `;` in
# it, so `jest'` was read as a part that runs jest, and setup copied the jest reporter and told the owner to wire it.
# It now cuts as split_search_segments() does: the command runs no runner. Then a command whose cut after `2>&1 |`
# gives the part `jest` must be read as running jest: a reading of the command as one part (which starts with echo)
# finds no runner there.
t_progresspartsquote() {
  setup '[]'
  # shellcheck disable=SC2016 # the shell text progresswire reads, not run
  progressrun 'echo $'\''a\'\'';jest'\'' 2>&1 | cat'
  [ "$RC" = 0 ] && [ ! -e "$R/.conveyor/reporters/jest.cjs" ] && grep -q 'runs no runner Conveyor has a reporter for' "$T/$CASE/run.out" \
    || fail "setup read a runner in a quoted jest (exit $RC): $(cat "$T/$CASE/run.out")"
  # shellcheck disable=SC2016 # the shell text progresswire reads, not run
  progressrun 'echo $'\''a;b'\'' 2>&1 | jest'
  [ "$RC" = 0 ] && [ -f "$R/.conveyor/reporters/jest.cjs" ] \
    || fail "setup did not read jest in the part after 2>&1 | of echo \$'a;b' 2>&1 | jest (exit $RC): $(cat "$T/$CASE/run.out")"
}

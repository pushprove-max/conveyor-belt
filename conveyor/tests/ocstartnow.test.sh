#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the check session a card blocked before its OpenCode session began its work gets before it is put back
# (startnow(), startagain()), on the seat its issue runs on.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh" # ocsetup()

# Bug it catches: issue 7's builder is set to the project's OpenCode model at medium, which OpenCode refused; the
# check before the card is put back (startagain()) read the project's builder seat, with no effort, so the check passed
# and the card was put back to fail again at #medium. The check is of issue 7's own seat: its effort, medium.
t_ocstartnowissue() {
  ocsetup
  loop control card 7 builder opencode:prov/mod-1 medium > "$T/$CASE/set" 2>&1 || fail "control card 7 builder opencode:prov/mod-1 medium was refused: $(cat "$T/$CASE/set")"
  # turncards: issue 7's card, blocked an hour ago by a session that did not start (its spent's start, as nostart()
  # writes it); startcheck: records the check it is asked for and fails, as OpenCode refuses medium, so no retry runs.
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'turncards() { jq -cn "{card: \"c1-7\", issue: 7, step: \"blocked\", time: (now - 3600 | todate), spent: {start: {seat: \"builder\", cli: \"opencode\", model: \"opencode:prov/mod-1\"}}}"; }
    startcheck() { printf "%s\n" "$1" >> "$T/$CASE/checks"; return 1; }
    startagain "[{\"number\": 7}]"'
  [ "$RC" = 0 ] && [ "$(jq -sc 'map([.model, .effort])' "$T/$CASE/checks" 2>/dev/null)" = '[["opencode:prov/mod-1","medium"]]' ] \
    || fail "startagain() of issue 7, whose builder is opencode:prov/mod-1 at medium, did not check that effort: $RC $(cat "$T/$CASE/checks" "$T/$CASE/run.out" 2>&1)"
}

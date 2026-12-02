#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: a Codex build that `control stop` ends in the wait between tries the model API refused (stopped() in
# lib/session.sh, unpricedleft() and outkeep() in lib/records.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/codex.sh" # cxsetup()

# Bug it catches: two Codex build tries refused with a 429 on stderr alone; try 1 left an empty output and its stderr
# (outfirst(), after the first wait). Stopped in the wait after try 2, unpricedleft() saw only an empty output, so
# stopped() wrote no line and never called outkeep(), and clean() removed try 1's stderr. The stop is the loop's own two
# calls (stopped(), then clean(), lib/run.sh), made here in that wait: no other order of them is in question.
t_stopcodexerr() {
  cxsetup; tune '.tunables.apiPause = 0.02'; fx_wt : b.txt one
  # shellcheck disable=SC2016 # expanded in the codex stub
  printf '%s\n' 'echo x >> "$STUB/calls"; printf "API Error: 429 Too Many Requests, try %s\n" "$(wc -l < "$STUB/calls")" >&2; exit 1' > "$STUB/cx-cmd"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  local stop='sleep() { [ "${FUNCNAME[1]}" != apitries ] || { echo x >> "$STUB/sleeps"; [ "$(wc -l < "$STUB/sleeps")" -lt 2 ] || { stopped c7 7; clean "$FXWT"; echo stopped; exit 0; }; }; command sleep "$@"; }' # sleep: the engine's own wait, passed on unchanged until the second, where the stop comes
  fx_in "$stop"'; echo "{}" > "$FXWT.settings"; began c7 7 build && session "$FXWT" "Build the issue."'
  grep -qx stopped "$T/$CASE/run.out" && [ "$(wc -l < "$STUB/calls")" = 2 ] || fail "the Codex build was not stopped in the wait after try 2: $(cat "$T/$CASE/run.out")"
  [ -e "$ST/kept/c7/c7.build.out" ] && grep -qF 'try 1' "$ST/kept/c7/c7.build.outerr" 2>/dev/null \
    || fail "the Codex build stopped in the wait after try 2, both tries refused on stderr alone, did not keep try 1's empty output and its stderr in $ST/kept/c7: $(ls "$ST/kept/c7" 2>&1)"
  st 'select(.card == "c7" and .step == "build")' | jq -se 'length == 1 and .[0].result == "stopped"' >/dev/null \
    || fail "the Codex build stopped after two stderr-only refusals did not write one stopped line: $(st 'select(.card == "c7")' | jq -c . 2>&1)"
}

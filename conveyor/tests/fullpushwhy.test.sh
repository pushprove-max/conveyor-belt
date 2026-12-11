#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the reason full-test push (fullpush(), lib/fulltest.sh) gives when its push stops before it starts,
# called alone in the engine's shell.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fulltest.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/landas.sh"

# Bug it catches: the card had a failed push line already, and its next push stopped before it started as the missing
# pushed lines could not be written (pushfirst(), lib/push.sh: the merged pull requests could not be read), so no new
# push line was written; full-test push then gave the card's old failure as the reason the new push stopped.
t_fullpushstopwhy() {
  local out
  ftnow
  la_rec record c0-7 7 push fail '{"reason": "an old push failure of card 7"}' || fail "card 7's old failed push line could not be written"
  # shellcheck disable=SC2016 # run in the engine's shell: the lookup of merged pull requests fails in pushfill()
  out=$(la_eng eval 'pushfill() { echo "the merged pull requests could not be read: HTTP 502" >&2; return 1; }; fullpush '"$(ftmain)"' c0-7 7' 2>&1)
  jq -e '.ok == false and (.reason | test("could not be read: HTTP 502"))' <<<"$out" > /dev/null \
    || fail "full-test push did not give the failed lookup of merged pull requests as the reason the push stopped: $out"
}

# Self-heals entry hbe927912d7ec. Bug it catches: a Push now refused (nowrefused(), its own last push record) after the
# full test run's push wrote its record and before fullpush() read it replaced that record, so full-test push gave
# card 7's old push failure. The real push runs, then the real Push now refusal is written at that point (a wrapper of
# push() that the case puts round it), and only then does fullpush() read.
t_fullpushnowwhy() {
  local out
  ftnow
  la_rec record c0-7 7 push fail '{"reason": "an old push failure of card 7"}' || fail "card 7's old failed push line could not be written"
  # shellcheck disable=SC2016 # run in the engine's shell
  out=$(la_eng eval 'pushfill() { echo "the merged pull requests could not be read: HTTP 502" >&2; return 1; }
    eval "fp_$(declare -f push)"; push() { local r; fp_push "$@"; r=$?; nowrefused "a full test run holds its lock" quiet; return $r; }
    fullpush '"$(ftmain)"' c0-7 7; echo "last by $(jq -r .by "$PUSHLAST")"' 2>&1)
  grep -qx 'last by now' <<<"$out" && jq -e '.ok == false and (.reason | test("could not be read: HTTP 502"))' <<<"$(grep -m 1 '^{' <<<"$out")" > /dev/null \
    || fail "full-test push did not give its own push's why after a Push now refusal was written over the last push record: $out"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases of one self-heals batch of area:engine, after its review, by a direct call of the function that had the
# fault: the keeper of the parents' lines of the GitHub folder (queuedfarkeep(), lib/snapshot.sh; parentbodies(),
# lib/partwait.sh) given a partial answer of GitHub.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bug it catches: GitHub's answer to the question of the parents' bodies came back partial (#9 null beside a
# RESOURCE_LIMITS_EXCEEDED error), parentbodies() took it as whole, and queuedfarkeep() wrote {"9":null} over the last
# good cardparents, whose changed sum built an idle belt again. The last good file is kept. A NOT_FOUND answer of #9
# (the parent deleted) is a whole answer, and writes {"9":null}: the guard must not keep a stale file for ever.
t_h43bparentspartial() {
  local g=$T/$CASE/gh
  setup '[]'
  mkdir -p "$ST/testactions" "$g" && echo '[]' > "$g/issues" && echo '{"9":"Depends on: #3"}' > "$g/cardparents" \
    && jq -cn '{cards: [{id: "F", title: "f", body: "Fix f.", label: "Review follow-up of #9", parent: 9}]}' > "$ST/testactions/cards.json" \
    || fail "the GitHub folder or the record of the cards with no GitHub issue could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in '. "$HERE/lib/snapshot.sh" || exit 9
    issuesask() { echo "{\"data\":{\"repository\":{\"i9\":null}},\"errors\":[{\"type\":\"$GHERR\",\"path\":[\"repository\",\"i9\"]}]}"; }
    GHERR=RESOURCE_LIMITS_EXCEEDED queuedfarkeep "'"$g"'"; echo "rc=$? $(cat "'"$g"'/cardparents")"
    GHERR=NOT_FOUND queuedfarkeep "'"$g"'"; echo "rc=$? $(cat "'"$g"'/cardparents")"'
  [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' 'rc=0 {"9":"Depends on: #3"}' 'rc=0 {"9":null}')" ] \
    || fail "a partial answer (RESOURCE_LIMITS_EXCEEDED) changed the kept cardparents, or a NOT_FOUND parent did not: $(cat "$T/$CASE/run.out")"
}

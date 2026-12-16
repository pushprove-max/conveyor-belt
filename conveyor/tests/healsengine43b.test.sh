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

# Self-heals entry h1926e6c01931. Bug it catches (parentbodies(), lib/partwait.sh): on a partial GraphQL response where
# #9 is null (RESOURCE_LIMITS_EXCEEDED) and #10 has a valid body in the same batch, parentbodies() dropped #10's body,
# so tcparents() marked #10 unread and testpick() skipped #10's ready follow-up. parentlines() still exits 3 (so
# queuedfarkeep() keeps its file), while keeping #10's body so testpick() picks #10's follow-up.
t_h43bparentspartialgood() {
  setup '[]'
  mkdir -p "$ST/testactions" && jq -cn '{cards: [
    {id: "F9", title: "f9", body: "Fix f9.", label: "Review follow-up of #9", parent: 9, card: null, held: false},
    {id: "F10", title: "f10", body: "Fix f10.", label: "Review follow-up of #10", parent: 10, card: null, held: false}]}' > "$ST/testactions/cards.json" \
    || fail "the record of the cards with no GitHub issue could not be written"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'issuesask() { echo "{\"data\":{\"repository\":{\"i9\":null,\"i10\":{\"body\":\"Plain parent.\"}}},\"errors\":[{\"type\":\"RESOURCE_LIMITS_EXCEEDED\",\"path\":[\"repository\",\"i9\"]}]}"; }
    rec=$(jq -c .cards "$TACARDS") || exit 8
    out=$(parentlines "$rec" "[]" "" 2>/dev/null); echo "pl=$? $out"
    cd "$R" && LOCKHELD=1 testpick "[]" >/dev/null 2>&1
    jq -c "[.cards[] | [.id, (.card != null)]]" "$TACARDS"'
  [ "$(cat "$T/$CASE/run.out")" = "$(printf '%s\n' 'pl=3 {"9":null,"10":""}' '[["F9",false],["F10",true]]')" ] \
    || fail "a partial batch with #9 RESOURCE_LIMITS_EXCEEDED and #10 valid body dropped #10 or failed to exit 3 / pick F10: $(cat "$T/$CASE/run.out")"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the start line the lint gate writes before each of its runs (lintgate(), lib/lint.sh; betweenstart(),
# lib/records.sh), which the Board reads to name the step a card is in (pylib/snapshot/track.py).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bugs it catches: the review gate's runs in the review loop's first pass (lrelint, card()'s local, not yet set) got no
# start line before the run that follows a fix round, so the Board read "between steps"; and the start line of the run
# after the lint fix had no mark, so the Board placed a card with no review at Land, its Review skipped. Each run of
# the first pass now has a start line marked before "review"; with lrelint set (a later pass, after a review), each
# has one with no mark. The stub lintrun finds one finding, then none, in each pass: two runs and a fix round each.
t_lintstartprereview() {
  ckpt after_build
  tune '.lint = {commands: [{files: ["*"], run: "true"}]}'
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'LR=0
    lintrun() { LR=$((LR + 1)); LINT_WHY=""; : > "$4"; [ $((LR % 2)) = 1 ] || return 0
      echo "{\"n\": 1, \"run\": \"true\", \"result\": \"findings\", \"sec\": 0, \"triggered\": false, \"reported\": [{\"file\": \"a\", \"line\": 1, \"text\": \"W1\"}]}" > "$4"; return 1; }
    session() { echo fixed; }; checkedgate() { return 0; }
    lintgate c7 7 "$FXWT" "{}" prompt br; echo "pass1 rc=$?"
    echo fix > "$FXWT/later"; git -C "$FXWT" add later || exit 1
    lfix="" lrelint=1; lintgate c7 7 "$FXWT" "{}" prompt br; echo "pass2 rc=$? runs=$LR"
    echo "refused=[$(jq -c "select(.step == \"start\")" "$ST/cards.jsonl" | reccheck)]"'
  local got
  got=$(jq -sc '[.[] | select(.card == "c7" and .step == "start" and .of == "lint") | .before // "none"]' "$ST/cards.jsonl" 2>&1)
  # The record check (pylib/schema.py) refused a before mark on any start line but a test's, so it set the marked line aside.
  grep -qx 'pass1 rc=2' "$T/$CASE/run.out" && grep -qx 'pass2 rc=2 runs=4' "$T/$CASE/run.out" && grep -qx 'refused=\[\]' "$T/$CASE/run.out" \
    && [ "$got" = '["review","review","none","none"]' ] \
    || fail "lint start lines of a first pass and a later one, each with a fix round (want [review,review,none,none]): $got (exit $RC): $(cat "$T/$CASE/run.out")"
}

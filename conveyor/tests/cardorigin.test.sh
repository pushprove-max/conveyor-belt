#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the origin each picker writes on a card's picked line (cardorigin(), lib/cardlanes.sh), which the
# snapshot's byOrigin counts (jq/metrics.jq: rates.test.sh t_ratesorigin). Every case runs with the lanes off.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The picked lines' {issue, origin}, in the order picked.
origins() { st 'select(.step == "picked")' | jq -sc 'map({issue, origin})'; }
# Each "@fu" in the JSON file <file> becomes the pack's follow-up label, which only the engine's shell knows.
FUSET='jq -c --arg fu "$FOLLOWUP" "walk(if . == \"@fu\" then \$fu else . end)" "$F" > "$F.new" && mv "$F.new" "$F" || exit 1'

# Bugs: a split slice or a review follow-up filed on GitHub (splitfile(), followups()) counted as github-issue, and a
# release fix lost its origin with the lanes off (the kind was written only with lanes). pick() of four GitHub issues:
# #5 a slice (its body as splitfile() writes it, the follow-up label too), #6 a review follow-up (the label), #7 a
# release fix (a `Release fix:` line), #8 a plain issue.
t_originpick() {
  setup "$(jq -cs '.[0] |= (.body = "Follow-up of #2: slice 1 of 2. Conveyor card c1 split #2 under the rule Split large issues.\n\nDo it.")
    | .[2].body = "Fix it.\n\nRelease fix: 1.2.0"' <(issue 5 2026-01-01 @fu) <(issue 6 2026-02-01 @fu) <(issue 7 2026-03-01) <(issue 8 2026-04-01))"
  : > "$ST/cards.jsonl"; F=$STUB/issues.json
  fx_in "$FUSET"'; for k in 1 2 3 4; do pick "" "" "$(cat "$F")" || exit 1; done'
  [ "$RC" = 0 ] || fail "the picks failed: $(cat "$T/$CASE/run.out")"
  [ "$(origins | jq -c 'sort_by(.issue)')" = '[{"issue":5,"origin":"split-slice"},{"issue":6,"origin":"review-followup"},{"issue":7,"origin":"release-fix"},{"issue":8,"origin":"github-issue"}]' ] \
    || fail "the origins pick() wrote with the lanes off: $(origins) $(cat "$T/$CASE/run.out")"
}

# Bugs: a release fix card with no GitHub issue lost its origin with the lanes off; a split part or a review follow-up
# with no GitHub issue read as other. testpick() of four entries of the cards with no GitHub issue: a release fix (a
# `Release fix:` line), a split part ("Split part of #5", as splitcards() labels it), a review follow-up (the follow-up
# label) and a Tests page card (other).
t_origincards() {
  setup '[]'; : > "$ST/cards.jsonl"; mkdir -p "$ST/testactions"; F=$ST/testactions/cards.json
  jq -cn '{cards: [
      {id: "cA", title: "Release fix", body: "Fix it.\n\nRelease fix: 1.2.0", time: "2026-11-01T00:00:00Z", card: null},
      {id: "cB", title: "Part one", body: "Do part one.", label: "Split part of #5", parent: 5, labels: ["@fu"], time: "2026-11-01T00:00:01Z", card: null},
      {id: "cC", title: "A finding", body: "Fix the finding.", labels: ["@fu"], time: "2026-11-01T00:00:02Z", card: null},
      {id: "cD", file: "f.test.sh", title: "Split the test file f.test.sh", body: "Split it.", time: "2026-11-01T00:00:03Z", card: null}]}' > "$F"
  fx_in "$FUSET"'; for k in 1 2 3 4; do pick "" "" "[]" || exit 1; done'
  [ "$RC" = 0 ] || fail "the picks failed: $(cat "$T/$CASE/run.out")"
  [ "$(st 'select(.step == "picked")' | jq -sc 'map({entry, origin}) | sort_by(.entry)')" \
    = '[{"entry":"cA","origin":"release-fix"},{"entry":"cB","origin":"split-slice"},{"entry":"cC","origin":"review-followup"},{"entry":"cD","origin":"other"}]' ] \
    || fail "the origins testpick() wrote with the lanes off: $(st 'select(.step == "picked")' | jq -sc 'map({entry, origin})') $(cat "$T/$CASE/run.out")"
}

# Bug: a main-red fix card's origin was written only with the lanes on (as its kind was). redpick() through pick().
t_originred() {
  setup '[]'; : > "$ST/cards.jsonl"
  jq -cn '{reds: [{sha: "1111111111111111111111111111111111111111", cases: [{case: "x.test.sh: t_x", file: "x.test.sh"}]}]}' > "$ST/mainred.json"
  fx_in 'pick "" "" "[]"'
  [ "$(origins)" = '[{"issue":0,"origin":"main-red"}]' ] || fail "the main-red fix card's origin: $(origins) $(cat "$T/$CASE/run.out")"
}

# Bug: a land-branch card tied to an issue (its branch c<time>-<project>-5) counted as github-issue, though the Metrics
# page counts a land-branch card as other. pickbranch(), as landbranch() calls it.
t_originbranch() {
  setup '[]'; : > "$ST/cards.jsonl"
  fx_in 'pickbranch "c20260101T000000-x-5" 5 "Land a branch" "1111111111111111111111111111111111111111"'
  [ "$(origins)" = '[{"issue":5,"origin":"other"}]' ] || fail "the land-branch card's origin: $(origins) $(cat "$T/$CASE/run.out")"
}

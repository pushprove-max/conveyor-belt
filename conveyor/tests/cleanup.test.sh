#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a cleanup follow-up (#872): a last review's finding marked [cleanup] (its fix changes no behaviour) is
# filed without the bug label (followups(), lib/followups.sh), so its card skips the bug-card check (card(), lib/card.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bugs: a finding marked [cleanup] is filed as a bug, so its card, which changes one line and holds no test file, is
# sent back to build and blocked by the bug-card check, as no test can fail on main for it; or a finding with no mark
# is filed as a cleanup, so its card skips the check (a card that holds both is a bug: fufiling.test.sh
# t_fugroupmixed). The cleanup finding of a last NO-GO of #7 is filed as the card files it; then the cleanup
# follow-up's card runs. That part is a whole card run (the loop): the check is skipped in cardbuild() by the issue's
# labels, which no engine function returns alone.
t_cleanup() {
  setup "[$(issue 7 2026-01-01)]"
  printf '%s\n' '[P3][cleanup] a.txt:1 the second check is redundant. Proof: line 1 already checks it' 'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$STUB/r.review"
  fx_in 'followups c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" "$STUB/r.review"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '[100101]' ] || fail "the cleanup follow-up was not filed: $(cat "$T/$CASE/run.out")"
  [ "$(jq -rs 'map(.labels | map(.name) | join(" ")) | join("|")' "$STUB/filed")" = 'conveyor-followup' ] \
    || fail "the cleanup finding was filed with the bug label: $(cat "$STUB/filed")"
  [ "$(jq -rs 'map(.body | test("\nCleanup: the finding changes no behaviour")) | tojson' "$STUB/filed")" = '[true]' ] \
    || fail "the cleanup follow-up's body does not say it changes no behaviour: $(cat "$STUB/filed")"
  # Bug: the cleanup follow-up's Done-when item asked for a test of a finding whose proof is only a source line.
  [ "$(jq -rs 'map(.body | [splits("\n")] | .[(index("## Done when") + 1):] | first) | join("|")' "$STUB/filed")" \
    = "- The finding no longer holds, and the code does what it did before." ] \
    || fail "the cleanup follow-up's Done-when item asks for a test: $(cat "$STUB/filed")"
  # The cleanup follow-up's card, its parent landed: it changes one line of a.txt and holds no test file (as a bug, the
  # check would find no test file and block it). The reviewer's prompt is kept in $STUB/asked.
  jq -cs '[.[0] + {authorAssociation: "OWNER"}]' "$STUB/filed" > "$STUB/issues.json" && landed 7 '[100101]' >> "$ST/cards.jsonl" \
    || fail "the follow-up's issue"
  sed -i 's|^cat > /dev/null; echo x|cat > "$STUB/asked"; echo x|' "$STUB/codex"
  echo "$GO" > "$STUB/review.1"; echo 'echo two >> a.txt' > "$STUB/build"
  echo 'pwd >> "$STUB/mainran"' > "$STUB/mainrun-cmd"
  # The follow-up's issue has a Done-when section (its one item): the build's reply answers it, as a builder's must.
  jq -cn '{type: "result", is_error: false, result: "Done.\n\n## Done when\nD1 met: a.txt:1 holds the one check", usage: {input_tokens: 10, cache_creation_input_tokens: 20, cache_read_input_tokens: 999, output_tokens: 5}}' > "$STUB/claude-usage"
  loop run --only 100101 >/dev/null || fail "run of #100101 exited non-zero"
  [ "$(st 'select(.issue == 100101 and .step == "build") | .result' | wc -l)" = 1 ] && [ ! -e "$STUB/mainran" ] \
    && [ -z "$(st 'select(.issue == 100101 and .step == "blocked")')" ] && [ -n "$(st 'select(.issue == 100101 and .step == "landed") | .sha')" ] \
    || fail "the cleanup card was checked as a bug, sent back to build or blocked: $(st 'select(.issue == 100101 and (.step | IN("build", "bugproof", "blocked", "landed")))')"
  grep -q '^Cleanup: the finding changes no behaviour' "$STUB/asked" || fail "the review was not given the issue's Cleanup line: $(head -c 2000 "$STUB/asked")"
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: release-prep's notes draft against the tests a change of docs/releases/<version>.md selects (#2147,
# reltests() and reltested(), lib/reltests.sh, in relnotes()). The fixture is helpers/release.sh's relsetup and
# relmodels, as these cases run release-prep as the owner does.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/release.sh"

# The fixture project's docs test, docs/words.test.sh, refuses the words "Actions tab" on any Markdown page under docs/, after
# 45 lines of its own; the test links give it and a.test.sh (which passes) to docs/releases/1.1.0.md, and the pack runs
# each test file with bash. Only the file that fails is named in the output the model and the run's record are given.
# Bug (1.17.0's notes card blocked three times on one such word): release-prep checked its draft against the style and
# its sources alone, so a draft the project's tests fail on started a notes card that could only wait for the owner.
# First, a model that keeps the word in each rewrite: after the 2nd rewrite the run stops as refused, the test's output
# (its last 40 lines, not the 45 before them) in its stderr and in the record's reasons, which the Foreman's wake
# message reads, and no notes card starts. Then a model that rewrites the line: the draft saved in the state folder is
# one the test passes, and the run goes on to the suite (#2148: no card, no wait), with no question for the owner.
# drafts_ran <log> <n>: the log ("<draft> <file>" a line) holds a.test.sh and docs/words.test.sh once for each of drafts 1 to n.
drafts_ran() {
  local i want=()
  for ((i = 1; i <= $2; i++)); do want+=("$i a.test.sh" "$i docs/words.test.sh"); done
  [ "$(sort "$1" 2>&1)" = "$(printf '%s\n' "${want[@]}")" ]
}
t_relnotestests() {
  local out cards run s nc='[.cards[] | select(.title | contains("docs/releases/1.1.0.md"))]' bad='- You can hold a card on the Actions tab. [#5]'
  relsetup true nonotes; cards=$ST/testactions/cards.json run=$T/$CASE/cards/release/run.json
  mkdir -p "$R/docs" && printf '%s\n' '#!/usr/bin/env bash' 'for i in $(seq 1 45); do echo "ok page $i"; done' \
    "! grep -rn --include='*.md' 'Actions tab' docs/ || { echo 'docs: a page names the Actions tab'; exit 1; }" > "$R/docs/words.test.sh" \
    && echo 'echo "$(cat "$STUB/notes-calls" 2>/dev/null || echo 0) $CONVEYOR_TEST_FILE" >> "$STUB/tests-ran"; bash "$CONVEYOR_TEST_FILE"' > "$STUB/test-cmd" && git -C "$R" add docs/words.test.sh \
    && linkset '{"a.txt": ["a.test.sh"], "docs/releases/1.1.0.md": ["a.test.sh", "docs/words.test.sh"]}' || fail "the fixture could not be made"

  s=$(jq -c "$nc" "$cards" 2>/dev/null)
  relmodels $'# 1.1.0\n\nCards can wait. [#5]\n\n## Cards\n\n'"$bad" $'# 1.1.0\n\nCards can wait. [#5]\n\n## Cards\n\n'"$bad"
  out=$(loop release-prep 1.1.0 2>&1); [ $? = 1 ] || fail "release-prep did not stop on a draft its test fails on: $out"
  # Bug caught too: release-prep ran only some of the files the draft selects (a.test.sh, which passes, left out),
  # and the output alone, which names only the file that fails, did not show it: each of the 3 drafts ran both.
  # Each run is logged with its draft (the notes call that wrote it), so a file left out of one draft and run twice on
  # another fails too (review F1); that log, as the second run below could make it, is refused here first.
  printf '%s\n' '1 docs/words.test.sh' '2 a.test.sh' '2 a.test.sh' '2 docs/words.test.sh' > "$T/$CASE/ran-bad"
  ! drafts_ran "$T/$CASE/ran-bad" 2 || fail "a.test.sh left out of draft 1 and run twice on draft 2 passed as each draft running both"
  drafts_ran "$STUB/tests-ran" 3 || fail "release-prep did not run each test file the draft selects, once for each draft: $(cat "$STUB/tests-ran" 2>&1)"
  rm -f "$STUB/tests-ran"
  [ "$(cat "$STUB/notes-calls" 2>&1)" = 3 ] || fail "the draft was not rewritten 2 times, and no more, from the test's output: $(cat "$STUB/notes-calls" 2>&1); $out"
  grep -qF 'the draft still fails the tests of docs/releases/1.1.0.md after 2 rewrites:' <<<"$out" \
    && grep -qF 'docs/releases/1.1.0.md:7:- You can hold a card on the Actions tab.' <<<"$out" && grep -qx 'ok page 45' <<<"$out" \
    && grep -qx '## docs/words.test.sh' <<<"$out" && ! grep -qF '## a.test.sh' <<<"$out" \
    && ! grep -qx 'ok page 1' <<<"$out" || fail "release-prep does not stop with the last 40 lines of the test's output on the draft: $out"
  jq -e '.state == "refused" and .notes == null and (.reasons | any(contains("docs/releases/1.1.0.md:7:- You can hold a card on the Actions tab.")))' "$run" > /dev/null \
    && [ "$(jq -c "$nc" "$cards" 2>/dev/null)" = "$s" ] \
    || fail "a draft its test still fails on started a notes card, or the run is not refused with the test's output: $(cat "$run" "$cards" 2>&1)"
  [ ! -e "$T/$CASE/cards/release/wt" ] && ! git -C "$R" worktree list | grep -q release/wt || fail "the worktree the tests ran in was left: $(git -C "$R" worktree list)"

  relmodels $'# 1.1.0\n\nCards can wait. [#5]\n\n## Cards\n\n'"$bad" $'# 1.1.0\n\nCards can wait. [#5]\n\n## Cards\n\n- You can hold a card from the Board. [#5]'
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep with a rewritten draft its tests pass on did not run the suite and pass: $out"
  drafts_ran "$STUB/tests-ran" 2 || fail "release-prep did not run each test file the two drafts select, once for each draft: $(cat "$STUB/tests-ran" 2>&1)"
  [ "$(cat "$STUB/notes-calls" 2>&1)" = 2 ] && grep -qF "The project's tests fail on these release notes" "$STUB/notes-prompt.2" \
    && grep -qF 'docs/releases/1.1.0.md:7:- You can hold a card on the Actions tab.' "$STUB/notes-prompt.2" && grep -qxF -- "$bad" "$STUB/notes-prompt.2" \
    || fail "the rewrite was not given the test's output on the draft and the lines with their sources: $(cat "$STUB"/notes-prompt.* 2>&1)"
  s=$(cat "$ST/release/1.1.0.md" 2>&1)
  [ "$s" = $'# 1.1.0\n\nCards can wait.\n\n## Cards\n\n- You can hold a card from the Board.' ] \
    || fail "the draft saved in the state folder is not the rewrite: $s; $out"
  mkdir -p "$T/$CASE/body/docs/releases" && printf '%s\n' "$s" > "$T/$CASE/body/docs/releases/1.1.0.md" \
    && (cd "$T/$CASE/body" && bash "$R/docs/words.test.sh" > /dev/null) || fail "the docs test fails on the draft saved: $s"
  jq -e '.state == "passed" and .notes == null' "$run" > /dev/null && ! grep -q NEEDS-OWNER <<<"$out" && ! grep -qs 'Release notes' "$cards" \
    || fail "the run started a notes card, did not go on to the suite, or asks the owner: $out; $(cat "$run" "$cards" 2>&1)"
}

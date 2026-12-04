#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: `conveyor.sh release-prep <version>` and `conveyor.sh release <version>`, a release made on the build
# machine (docs/releases.md, Making a release).
# Each case makes one fixture and runs the commands on it one after another, as an owner would: a case costs its
# fixture and the runner's start and end of it, which were most of this file's CPU when each run had a case of its own.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/release.sh"

# release-prep on a head with no notes: the project's first release, then, v1.0.0 tagged, its next.
# Bugs: a project's first release (no tag) is drafted from every commit ever made, an engineering log, rather than as an
# overview of what the project does, in sections from its README (the model there copies its whole prompt into the
# draft, so a commit subject or an issue given to it would show in the draft). Then: the notes draft is not the model's, or the model is not given
# the issues landed since the last release (named by "(#N)" or by a Closes line), their numbers and bodies, the commit
# subjects with their hashes and the style, or is given an issue from before it; a draft line that no issue or commit
# since the last release supports (1.8.0's draft named a doctor check no commit made, beside an issue in the range) is
# kept, or left out without release-prep naming it; a line that traces to one loses its sources, or keeps them in the
# notes; the style rewrite adds a line no source supports, or leaves the side file naming the lines it replaced; a draft that breaks the style (one naming conveyor.sh, as
# 1.7.0's did) is left for the owner to edit, not rewritten once by the model from the check's findings; one that
# still breaks it is shown as if it were ready to commit, or lacks the findings at its top; a model that gives no notes leaves an empty draft to be taken for this run's.
# A draft saved in the state folder is kept by the next release-prep (t_relnocard): notesgone removes it between runs.
t_reldraft() {
  local O out s
  relsetup true nonotes notag; relmodel $'# 1.0.0\n\nCards hold your work.\n\n## Cards\n\n- You can hold a card.'
  out=$(loop release-prep 1.0.0 2>&1); [ $? = 0 ] && grep -qF "the notes draft, an overview from the README and docs, as no release is tagged yet, is $ST/release/1.0.0.md. " <<<"$out" \
    || fail "release-prep did not draft an overview for a project with no release: $out"
  [ "$(grep '^## ' "$STUB/notes-prompt")" = $'## Cards\n## The Board' ] && grep -q README-INTRO "$STUB/notes-prompt" \
    && grep -q '^- Begin with the line "# 1.0.0"' "$STUB/notes-prompt" || fail "the first release's prompt does not hold the README's sections: $(cat "$STUB/notes-prompt" 2>&1)"
  while IFS= read -r s; do
    ! grep -qF "${s% (#*}" "$STUB/notes-prompt" || fail "the first release's prompt holds a line from the commit subject '$s': $(cat "$STUB/notes-prompt")"
  done < <(git -C "$R" log --format=%s "$O")
  ! grep -qE 'BODY|^issue ' "$STUB/notes-prompt" "$STUB/gh-calls" 2>/dev/null || fail "issues were read for a first release: $(cat "$STUB/gh-calls" 2>&1)"

  # Bug (R49, first release): the no-tag draft went to main with a heading of the model's own, as the refusal ran only
  # for a draft traced since a tag.
  notesgone
  relmodel $'# 1.0.0\n\nCards can wait.\n\n## Doctor checks your Git version\n\n- You can hold a card.'
  out=$(loop release-prep 1.0.0 2>&1); [ $? = 1 ] && grep -qF 'the draft has headings that name no section of the README: Doctor checks your Git version' <<<"$out" \
    && [ ! -e "$ST/release/1.0.0.md" ] || fail "a first release's draft with a heading that names no README section was not refused: $out"

  # v1.0.0 on origin, on the commit relsetup tags without notag.
  git -C "$R" push -q origin HEAD~3:refs/tags/v1.0.0 || fail "the fixture could not be made"
  # The model's lines: two traced to issues in the range, one to a commit in it (origin's head, O); one names an issue
  # in the range that does not support it (the check, the stub's RELCHECK, says so, as 1.8.0's doctor check of git's
  # version named #1022, which made none); one names an issue from before the tag, one an issue no commit names, one a
  # commit not in the range (main's unpushed head), one nothing.
  echo 'whether git is too old' > "$STUB/unsupported" || fail "the fixture could not be made"
  relmodel "# 1.1.0"$'\n\nCards can wait. [#5]\n\n## Cards\n\n- You can hold a card. [#5, #7]\n- '"Faster. [${O:0:9}]"$'\n- The doctor check reports whether git is too old. [#7]\n- An old fix. [#1]\n- A board fix. [#99]\n'"- Not pushed. [$(git -C "$R" rev-parse --short=9 HEAD)]"$'\n- Cards are blue.'
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep with a draft did not run the suite and pass: $out"
  grep -qF 'The draft leaves out the lines no issue or commit since v1.0.0 supports: - The doctor check reports whether git is too old.; - An old fix.; - A board fix.; - Not pushed.; - Cards are blue.' <<<"$out" \
    || fail "release-prep does not name the draft lines no issue or commit in the range supports: $out"
  grep -qxF '## Line 9: - The doctor check reports whether git is too old.' "$STUB/trace-prompt" && grep -q FAST-BODY "$STUB/trace-prompt" \
    && grep -qx 'Closes #7' "$STUB/trace-prompt" && ! grep -qE 'An old fix|Cards are blue|BEFORE-BODY' "$STUB/trace-prompt" \
    || fail "the check is not given each line in the range with its sources' text, the issue's body and the commit's message: $(cat "$STUB/trace-prompt" 2>&1)"
  [ "$(jq -c . "$ST/release/1.1.0.sources.json" 2>&1)" = '[{"line":"Cards can wait.","issues":[5],"commits":[]},{"line":"- You can hold a card.","issues":[5,7],"commits":[]},{"line":"- Faster.","issues":[],"commits":["'"$O"'"]}]' ] \
    && grep -qF "are in $ST/release/1.1.0.sources.json." <<<"$out" \
    || fail "the sources of the draft's lines are not recorded beside it: $(cat "$ST/release/1.1.0.sources.json" 2>&1)"
  [ "$(cat "$ST/release/1.1.0.md")" = $'# 1.1.0\n\nCards can wait.\n\n## Cards\n\n- You can hold a card.\n- Faster.' ] \
    || fail "the notes draft is not the model's: $(cat "$ST/release/1.1.0.md" 2>&1)"
  grep -q HOLD-BODY "$STUB/notes-prompt" && grep -q FAST-BODY "$STUB/notes-prompt" && grep -qx "${O:0:7}[0-9a-f]* fix: A fix" "$STUB/notes-prompt" \
    && grep -qE '^[0-9a-f]{7,} feat\(engine\): A new thing$' "$STUB/notes-prompt" && grep -qx '## #5: Hold a card' "$STUB/notes-prompt" \
    && grep -q '^- Begin with the line "# 1.1.0"' "$STUB/notes-prompt" && ! grep -q BEFORE-BODY "$STUB/notes-prompt" \
    || fail "the model was not given the issues and subjects since v1.0.0 alone, and the style: $(cat "$STUB/notes-prompt" 2>&1)"
  notesgone

  # Bug (R49): a heading is no line the trace checks, so '## Doctor checks your Git version' put a claim no source makes
  # into the notes. A draft with a heading that names no README section is refused: no draft is kept, and release-prep
  # names the heading. The fixture README's sections are Cards and The Board.
  relmodel $'# 1.1.0\n\nCards can wait. [#5]\n\n## Doctor checks your Git version\n\n- You can hold a card. [#5]'
  out=$(loop release-prep 1.1.0 2>&1); [ $? = 1 ] && grep -qF 'the notes draft could not be written: the draft has headings that name no section of the README: Doctor checks your Git version' <<<"$out" \
    && [ ! -e "$ST/release/1.1.0.md" ] || fail "a draft with a heading that names no README section was not refused: $out"

  # Bug (R49, level): only "##" headings were read, so a second "#" heading carried the same claim into the notes.
  relmodel $'# 1.1.0\n\nCards can wait. [#5]\n\n## Cards\n\n- You can hold a card. [#5]\n\n# Doctor checks your Git version\n\n- You can hold a card. [#5]'
  out=$(loop release-prep 1.1.0 2>&1); [ $? = 1 ] && grep -qF 'name no section of the README: Doctor checks your Git version' <<<"$out" \
    && [ ! -e "$ST/release/1.1.0.md" ] || fail "a draft with a second '#' heading that names no README section was not refused: $out"

  # A first answer that names the command file conveyor.sh (release 1.7.0's own draft did): the model is asked once
  # more, given the check's finding and the lines with their sources, and its rewrite is the draft, which passes the
  # check. The rewrite is traced as the draft was: the line it adds that its source does not support is left out, and
  # the side file names the rewrite's lines, not the first answer's.
  relmodels $'# 1.1.0\n\nCards can wait. [#5]\n\n## Cards\n\n- `conveyor.sh doctor` warns when the model lists differ. [#7]' \
    $'# 1.1.0\n\nCards can wait. [#5]\n\n## Cards\n\n- Conveyor\'s doctor check warns when the model lists differ. [#7]\n- Conveyor\'s doctor check reports whether git is too old. [#7]'
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep with a rewritten draft did not run the suite and pass: $out"
  [ "$(cat "$STUB/notes-calls" 2>&1)" = 2 ] || fail "the model was not asked once more to rewrite the draft: $(cat "$STUB/notes-calls" 2>&1)"
  grep -qF '1.1.0.md:7: a path or file name: - `conveyor.sh doctor`' "$STUB/notes-prompt.2" && grep -qF 'No command file' "$STUB/notes-prompt.1" \
    && grep -qxF -- '- `conveyor.sh doctor` warns when the model lists differ. [#7]' "$STUB/notes-prompt.2" \
    || fail "the rewrite was not given the check's finding and the lines' sources, or the drafter is not told to name no command file: $(cat "$STUB"/notes-prompt.* 2>&1)"
  "$SRC/tools/notes-check.sh" "$ST/release/1.1.0.md" > /dev/null && grep -qF "Conveyor's doctor check warns" "$ST/release/1.1.0.md" \
    || fail "the draft written is not the rewrite that passes the style check: $(cat "$ST/release/1.1.0.md" 2>&1)"
  ! grep -qF 'whether git is too old' "$ST/release/1.1.0.md" && grep -qF "leaves out the lines no issue or commit since v1.0.0 supports: - Conveyor's doctor check reports whether git is too old." <<<"$out" \
    && [ "$(jq -c . "$ST/release/1.1.0.sources.json" 2>&1)" = '[{"line":"Cards can wait.","issues":[5],"commits":[]},{"line":"- Conveyor'"'"'s doctor check warns when the model lists differ.","issues":[7],"commits":[]}]' ] \
    || fail "the rewrite is not traced to its sources: $out; $(cat "$ST/release/1.1.0.md" "$ST/release/1.1.0.sources.json" 2>&1)"
  ! grep -qF 'The draft breaks' <<<"$out" || fail "release-prep says a draft that passes the check breaks the style: $out"
  notesgone

  # Both answers break the style: the draft is kept, its top lists the check's findings, and release-prep names them.
  # The note (its two findings, an issue number and a Closes line, and three more lines) moves the Closes line from 3
  # to 8: the findings name line 8, its line in the draft as saved, not line 3, which holds the note's own text.
  relmodels $'# 1.1.0\n\n- Cards can wait. Closes #5 [#5]' $'# 1.1.0\n\n- Cards can wait. Closes #5 [#5]'
  local cards=$ST/testactions/cards.json run=$T/$CASE/cards/release/run.json
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep with a draft that breaks the style did not run the suite and pass: $out"
  grep -qF 'The draft breaks the release notes style: ' <<<"$out" && grep -qF '1.1.0.md:8: a Closes line' <<<"$out" \
    || fail "release-prep does not say the draft breaks the style, naming the rule and its line in the saved draft: $out"
  [ "$(cat "$STUB/notes-calls" 2>&1)" = 2 ] && head -n 1 "$ST/release/1.1.0.md" | grep -qF '<!--' && sed '/^-->$/q' "$ST/release/1.1.0.md" | grep -qF '1.1.0.md:8: a Closes line: - Cards can wait. Closes #5' \
    && [ "$(sed -n 8p "$ST/release/1.1.0.md")" = '- Cards can wait. Closes #5' ] \
    || fail "a draft that still breaks the style is not kept with the check's findings at its top, naming their lines in it: $(cat "$ST/release/1.1.0.md" 2>&1)"
  # #2148: such a draft starts no card and stops nothing: it stays in the state folder for the owner to edit (release
  # refuses it until it keeps to the style), and the suite runs.
  ! grep -qs 'Release notes' "$cards" && jq -e '.state == "passed" and .notes == null' "$run" > /dev/null \
    || fail "a draft that still breaks the style started a card, or its run did not go on to the suite: $(cat "$cards" "$run" 2>&1)"

  # stub: the shared claude stub put back (relmodels replaced it), its call exiting 1 (claude-rc). A file in the state
  # folder with no text is no notes saved: the run drafts, and the draft the model did not give leaves no file.
  cp "$SRC/tests/stubs/claude" "$STUB/claude" && echo 1 > "$STUB/claude-rc" || fail "the fixture could not be made"
  printf ' \n' > "$ST/release/1.1.0.md" || fail "the fixture could not be made"
  out=$(loop release-prep 1.1.0 2>&1); [ $? = 1 ] && grep -q 'the notes draft could not be written: the model gave no notes (exit 1' <<<"$out" \
    || fail "release-prep does not say the model gave no notes: $out"
  [ ! -e "$ST/release/1.1.0.md" ] || fail "a draft was written when the model gave none"
}
# Bug (#1704): a model that refuses ("I cannot write ...") gave lines with no source, the trace left every one out, and
# the empty draft started a notes card. The run now ends non-zero with the model's first line, no draft, no card.
t_relrefused() {
  local out cards
  relsetup true nonotes; cards=$ST/testactions/cards.json
  relmodel $'I cannot write the 1.1.0 release notes from this input.\nThe commits give too little to go on.'
  out=$(loop release-prep 1.1.0 2>&1); [ $? = 1 ] \
    && grep -qF 'the notes draft could not be written: the model gave no notes: I cannot write the 1.1.0 release notes from this input.; nothing run' <<<"$out" \
    && [ ! -e "$ST/release/1.1.0.md" ] && [ ! -e "$ST/release/1.1.0.sources.json" ] && ! grep -qs 'docs/releases/1.1.0.md' "$cards" \
    || fail "a refusal from the model started a notes card, left a draft, or its first line is not in the reason: $out"
}
# Bug (a #1704 follow-up): a draft that breaks the style goes to the model for a rewrite (relfix()); a model that
# refused there gave lines with no source, the trace of the rewrite left every one out, and the style check passed what
# was left (the title alone), which started a notes card. The run now ends non-zero with the refusal's first line (not
# its heading), no
# draft, no card.
t_relfixrefused() {
  local out cards
  relsetup true nonotes; cards=$ST/testactions/cards.json
  relmodels $'# 1.1.0\n\n- Cards can wait. Closes #5 [#5]' $'# 1.1.0\n\nI cannot rewrite these release notes.'
  out=$(loop release-prep 1.1.0 2>&1); [ $? = 1 ] && [ "$(cat "$STUB/notes-calls" 2>&1)" = 2 ] \
    && grep -qF 'the notes draft could not be written: the model gave no notes in its style rewrite: I cannot rewrite these release notes.; nothing run' <<<"$out" \
    && [ ! -e "$ST/release/1.1.0.md" ] && [ ! -e "$ST/release/1.1.0.sources.json" ] && ! grep -qs 'docs/releases/1.1.0.md' "$cards" \
    || fail "release-prep 1.1.0, the style rewrite refused, started a notes card, left a draft, or does not say the rewrite gave no notes: $out"
}
# notesgone: the drafts saved in the state folder are removed, so the next release-prep drafts again.
notesgone() { rm -f "$ST"/release/*.md || fail "the fixture could not be made"; }

# #2148 (D1). Bug: a draft that passed the style check went to main as a card (#1365), built, tested and reviewed like
# code, and the run waited on it before it ran the suite: one release's notes took two hours and four cards. release-prep
# now keeps the draft in the state folder, starts no card, does not wait (its run ends passed), and runs the suite on
# origin's head, its pass posted there. A second press keeps the notes saved there (the owner's edit): no new draft,
# no model asked.
t_relnocard() {
  local O out cards run
  relsetup true nonotes; cards=$ST/testactions/cards.json run=$T/$CASE/cards/release/run.json
  relmodel $'# 1.1.0\n\nCards can wait. [#5]\n\n## Cards\n\n- You can hold a card. [#5]'
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep 1.1.0 with a draft did not run the suite and pass: $out"
  [ "$(cat "$ST/release/1.1.0.md" 2>&1)" = $'# 1.1.0\n\nCards can wait.\n\n## Cards\n\n- You can hold a card.' ] \
    && grep -qF "the notes draft, from the issues and commits since v1.0.0, is $ST/release/1.1.0.md. " <<<"$out" \
    || fail "release-prep 1.1.0 did not write its draft to the state folder and name it: $out; $(cat "$ST/release/1.1.0.md" 2>&1)"
  ! grep -qs 'Release notes' "$cards" || fail "release-prep 1.1.0 started a notes card: $(cat "$cards")"
  [ "$(cat "$STUB/full-at" 2>&1)" = "$O" ] && grep -q "statuses/$O -f state=success -f context=conveyor/release-suite " "$STUB/gh-calls" \
    || fail "release-prep 1.1.0 with a draft did not run the suite on origin's head $O and post its pass there: $(cat "$STUB/full-at" "$STUB/gh-calls" 2>&1)"
  jq -e --arg o "$O" '.state == "passed" and .sha == $o and .notes == null and (.ended | type) == "string"' "$run" > /dev/null \
    || fail "release-prep 1.1.0's record does not end passed on $O with no notes card to wait on: $(cat "$run")"
  printf '# 1.1.0\n\nEdited by the owner.\n' > "$ST/release/1.1.0.md" && rm -f "$STUB/notes-prompt" || fail "the fixture could not be made"
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep 1.1.0 with notes saved did not run the suite and pass: $out"
  [ ! -e "$STUB/notes-prompt" ] && [ "$(cat "$ST/release/1.1.0.md")" = $'# 1.1.0\n\nEdited by the owner.' ] \
    && grep -qF "the release notes saved in $ST/release/1.1.0.md are kept: no draft is written" <<<"$out" \
    || fail "release-prep 1.1.0 drafted over the notes saved in the state folder: $out; $(cat "$ST/release/1.1.0.md")"
}

# A release-prep an older engine left waiting on its notes card (state waiting, notes.card, written here as it left
# it) ends only by `release-run stop`, as nothing starts it again. Bugs it catches (follow-up of #1461): release-prep
# 1.13.0, or release-run or release of it, replaced that record, so the wait could no longer be stopped. Another
# version is refused, the record left waiting: before the release lock and its hold (with the lock held elsewhere, the
# refusal still names the waiting run, not a run under way), and also once an older relfixes() had marked the run
# restarted. A waiting run whose fixes entry says its notes card is closed still holds other versions (that entry is
# as old as the last pass that read it, and a card retried since may land). `release-run stop` ends the wait: 1.13.0
# then drafts its notes and runs.
t_relnotesother() {
  local out n run lk
  relsetup true nonotes; run=$T/$CASE/cards/release/run.json
  mkdir -p "${run%/*}" && jq -n '{kind: "release", step: "release-prep", version: "1.12.0", since: "2026-01-01T00:00:00Z", ended: "2026-01-01T00:10:00Z",
    state: "waiting", sha: null, reasons: [], restarted: null, notes: {card: "c-1", then: "prep", mode: null, machine: null}}' > "$run" \
    || fail "the fixture could not be made"
  exec {lk}>>"$T/$CASE/cards/release/lock" && flock -x "$lk" || fail "the release lock could not be held"
  for n in "release-prep 1.13.0" "release-run prep 1.13.0" "release 1.13.0"; do
    out=$(loop $n 2>&1); [ $? = 1 ] && grep -q 'release-prep 1.12.0 waits on notes card .*release-run stop' <<<"$out" \
      && jq -e '.version == "1.12.0" and .state == "waiting" and .restarted == null' "$run" > /dev/null \
      || fail "$n, while release-prep 1.12.0 waits on its notes card and the lock is held, was not refused for it or replaced its record: $out; $(cat "$run")"
  done
  jq -c '.restarted = "2026-01-01T00:00:00Z"' "$run" > "$run.new" && mv -f "$run.new" "$run"
  out=$(loop release-run prep 1.13.0 2>&1); [ $? = 1 ] && grep -q 'release-prep 1.12.0 starts again' <<<"$out" \
    || fail "release-run prep 1.13.0, after relfixes() marked 1.12.0 restarted, was not refused for it before the lock: $out"
  exec {lk}>&-; jq -c '.restarted = null' "$run" > "$run.new" && mv -f "$run.new" "$run"
  relmodel $'# 1.13.0\n\nCards can wait. [#5]\n\n## Cards\n\n- You can hold a card. [#5]'
  jq -c '.fixes = [{issue: null, card: .notes.card, state: "closed"}]' "$run" > "$run.new" && mv -f "$run.new" "$run"
  out=$(loop release-prep 1.13.0 2>&1); [ $? = 1 ] && grep -q 'release-prep 1.12.0 waits on notes card c-1' <<<"$out" && jq -e '.version == "1.12.0" and .state == "waiting"' "$run" > /dev/null \
    || fail "release-prep 1.13.0, while 1.12.0 waits on a notes card its fixes entry says is closed, was not refused for it or replaced its record: $out; $(cat "$run")"
  out=$(loop release-run stop 2>&1) || fail "release-run stop of the waiting 1.12.0 failed: $out"
  relmodel $'# 1.13.0\n\nCards can wait. [#5]\n\n## Cards\n\n- You can hold a card. [#5]'
  out=$(loop release-prep 1.13.0 2>&1) && ! grep -q 'release-prep 1.12.0' <<<"$out" && jq -e '.version == "1.13.0" and .state == "passed"' "$run" > /dev/null \
    || fail "release-prep 1.13.0, after release-run stop of 1.12.0, did not draft its notes and run: $out; $(cat "$run")"
}
# The release notes style check, then release-prep on a head with notes.
# Bugs: the style check passes notes that name a file, an issue or a commit, so users read an engineering log; or it
# refuses the shipped 1.0.0 notes. Each finding names its rule, so the owner knows what to change. The suite runs, and
# its pass is posted, on a head whose notes `release` refuses, so the run is wasted. With the notes fixed: a passing
# status is posted on a commit whose suite was not run or did not pass, or on main's local head rather than the
# remote's (the commit `release` releases); a model is paid to draft notes the head already holds. Then a failing suite
# still posts a passing status, so `release` would release a red commit without running the suite.
t_relpass() {
  local O out f=$T/$CASE.md rule line
  # The 1.0.0 notes are checked where the release notes are: an install of the release set ships no docs/releases/
  # folder, though it has the docs/ pages a test of the set reads (issue 769). The fixtures below run in both. A
  # checkout with docs/releases/ but no 1.0.0 notes still fails.
  if [ -d "$SRC/../docs/releases" ]; then
    out=$("$SRC/tools/notes-check.sh" "$SRC/../docs/releases/1.0.0.md") || fail "the 1.0.0 notes break the style: $out"
  else
    echo "skip [$CASE]: the 1.0.0 notes are not checked here: this install has no docs/releases/ folder" >&2
  fi
  while IFS='|' read -r rule line; do
    printf '# 9.9.9\n\nThe release.\n\n%s\n' "$line" > "$f"
    out=$("$SRC/tools/notes-check.sh" "$f" n.md); [ $? = 1 ] && grep -qF "n.md:5: $rule: $line" <<<"$out" \
      || fail "the check did not refuse \"$line\" as $rule: $out"
  done <<'EOF'
a ### heading|### Cards
an issue or pull request number|- Cards can wait (#12).
a commit hash|- Landed at 3f9a2c1d.
a path or file name|- The fix is in conveyor/lib/x.sh.
a path or file name|- The belt is drawn by belt3d.js.
a path or file name|- A new logo.svg and icon.png.
a Closes line|Closes #3
EOF

  relsetup true $'# 1.1.0\n\n### Fixes'
  out=$(loop release-prep 1.1.0 2>&1); [ $? = 1 ] && grep -qF 'docs/releases/1.1.0.md:3: a ### heading' <<<"$out" \
    || fail "release-prep did not refuse notes that break the style, naming the rule: $out"
  [ ! -e "$STUB/full-at" ] && ! grep -q statuses "$STUB/gh-calls" 2>/dev/null || fail "the suite ran or a status was posted on notes that break the style"

  # The notes fixed and pushed, and main one commit ahead of origin again.
  echo '- A fix' > "$R/docs/releases/1.1.0.md" && git -C "$R" commit -qam 'fix: The notes' && git -C "$R" push -q origin main \
    && O=$(git -C "$R" rev-parse HEAD) && git -C "$R" commit -q --allow-empty -m 'feat: Not pushed yet' || fail "the fixture could not be made"
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep failed on a passing suite: $out"
  [ "$(cat "$STUB/full-at" 2>/dev/null)" = "$O" ] || fail "the suite did not run on origin's head $O: $(cat "$STUB/full-at" 2>&1)"
  [ "$(grep -c statuses "$STUB/gh-calls")" = 1 ] && grep -q "statuses/$O -f state=success -f context=conveyor/release-suite " "$STUB/gh-calls" \
    || fail "no passing conveyor/release-suite status was posted on $O: $(cat "$STUB/gh-calls" 2>&1)"
  [ ! -e "$STUB/sessions" ] && [ ! -e "$ST/release/1.1.0.md" ] || fail "a notes draft was written for a head that holds the notes"

  printf 'git rev-parse HEAD > "$STUB/full-at"\nfalse\n' > "$STUB/full-cmd" && rm -f "$STUB/full-at" "$STUB/gh-calls" || fail "the fixture could not be made"
  out=$(loop release-prep 1.1.0 2>&1); [ $? = 1 ] || fail "release-prep did not fail on a failing suite: $out"
  [ "$(cat "$STUB/full-at" 2>/dev/null)" = "$O" ] || fail "the suite did not run on origin's head $O"
  ! grep -q 'state=success' "$STUB/gh-calls" && grep -q "statuses/$O -f state=failure -f context=conveyor/release-suite " "$STUB/gh-calls" \
    || fail "a failing suite did not post a failing status, or posted a passing one: $(cat "$STUB/gh-calls" 2>&1)"
  grep -q 'suite failed' <<<"$out" || fail "release-prep does not say the suite failed: $out"
}

# release refused by the cheap checks, which come before the suite (not run when one of them refuses), then released.
# Refused: a version not higher than the newest release; no notes for it; an uncommitted change (which stays as it
# was); a commit the remote does not have, which would be released without being on GitHub's main. Bug: notes that read
# as an engineering log (an issue number here) are released as the GitHub release's text.
# Then all checks pass, with no status from release-prep: the suite runs; the tag is on a commit whose plugin.json says
# 1.1.0 and whose marketplace names v1.1.0; main's marketplace pins v1.1.0 at that commit, the other entry untouched;
# origin has both; the GitHub release is v1.1.0 with the notes as its body. The help says only the owner decides.
t_cutpass() {
  local O t out; cutsetup true
  echo changed >> "$R/a.txt" && git -C "$R" commit -q --allow-empty -m 'not pushed' || fail "the fixture could not be made"
  cutrefused 0.9.0 'the version 0.9.0 is not higher than the newest release, v1.0.0' 'no release notes: .*/release/0.9.0.md is missing or empty, and docs/releases/0.9.0.md is not on' \
    'the checkout has uncommitted changes' 'the checkout is not on main at the head of origin/main'
  [ "$(tail -n 1 "$R/a.txt")" = changed ] || fail "the refusal changed the uncommitted file"
  [ ! -e "$STUB/full-at" ] || fail "the suite ran for a release refused before it"

  git -C "$R" reset -q --hard "$O" && printf '# 1.1.0\n\n- A fix (#12)\n' > "$R/docs/releases/1.1.0.md" && git -C "$R" commit -qam 'the notes' \
    && git -C "$R" push -q origin main && O=$(git -C "$R" rev-parse HEAD) || fail "the fixture could not be made"
  cutrefused 1.1.0 'the release notes break the release notes style: docs/releases/1.1.0.md:3: an issue or pull request number'
  [ ! -e "$STUB/full-at" ] || fail "the suite ran for a release refused before it"

  printf '# 1.1.0\n\n## Fixes\n\n- A fix\n' > "$R/docs/releases/1.1.0.md" && git -C "$R" commit -qam 'the notes, fixed' \
    && git -C "$R" push -q origin main && O=$(git -C "$R" rev-parse HEAD) || fail "the fixture could not be made"
  out=$(loop release 1.1.0 2>&1) || fail "the release was refused: $out"
  [ "$(cat "$STUB/full-at" 2>/dev/null)" = "$O" ] || fail "the suite did not run on the commit to release"
  t=$(git -C "$T/$CASE/origin" rev-parse 'v1.1.0^{commit}' 2>/dev/null) && [ "$(git -C "$T/$CASE/origin" cat-file -t v1.1.0)" = tag ] \
    || fail "origin has no annotated tag v1.1.0"
  # A pack with no release.after (lib/relafter.sh) releases as before: nothing runs after the push, and the last line is as it was.
  [ "$(tail -n 1 <<<"$out")" = "conveyor: release: v1.1.0 is released at ${t:0:12}" ] && ! grep -q 'release\.after' <<<"$out" \
    || fail "a release with no release.after in the pack ran or named one (release 1.1.0): $out"
  [ "$(git -C "$R" show "$t:.claude-plugin/plugin.json" | jq -r .version)" = 1.1.0 ] || fail "plugin.json's version at the tag is not 1.1.0"
  [ "$(git -C "$R" show "$t:.claude-plugin/marketplace.json" | jq -c '.plugins[0].source | [.ref, .sha]')" = '["v1.1.0",null]' ] \
    || fail "the marketplace at the tag does not name v1.1.0, or still pins the old sha"
  # The pin is written into the url source as it is: still a url source with its https:// URL, so it installs with no
  # GitHub SSH key.
  [ "$(git -C "$T/$CASE/origin" show main:.claude-plugin/marketplace.json | jq -c '[.plugins[].source | [.ref, .sha]]')" = "[[\"v1.1.0\",\"$t\"],[\"v9.0.0\",null]]" ] \
    && [ "$(git -C "$T/$CASE/origin" show main:.claude-plugin/marketplace.json | jq -c '.plugins[0].source | [.source, .url]')" = '["url","https://github.com/o/p.git"]' ] \
    && [ "$(git -C "$T/$CASE/origin" rev-parse main^)" = "$t" ] || fail "origin's main does not pin v1.1.0 at the tagged commit $t, right after it, in the same url source"
  grep -q '^release create v1.1.0 --verify-tag ' "$STUB/gh-calls" && cmp -s "$STUB/body" "$R/docs/releases/1.1.0.md" \
    || fail "the GitHub release is not v1.1.0 with the notes file as its body: $(cat "$STUB/gh-calls" 2>&1)"
  loop release --help | grep -q 'Only the owner decides a release: the Foreman runs conveyor.sh release only after the owner says yes in chat' \
    || fail "the help does not say only the owner decides a release"
}
# The privacy check, in one run, in a public repository (#1956: private skips the tracked files and
# commits, releaseprivate.test.sh): a private text in a tracked file from before the last release, which no commit since
# it touches; one added and removed again since the last release, still found by the commit that added it (h).
# Bug: a GitHub web edit's Signed-off-by trailer, which holds the commit's own author email, refused the release. A
# sign-off (A) or co-author (D) trailer with the commit's own author or committer email is not a hit; a sign-off with
# another email (B), or a body line with another email beside an own sign-off (C), still is. Bug (R173): a sign-off
# line with the author's own email that is not in the trailer block, as a prose line follows it (E), was taken out too;
# it is a hit. The hits are listed newest first, so the list is E C B h exactly: A, D and the commit that removes the
# text are no hits.
t_cutprivacy() {
  local O h b c e AT=@; local m=dev${AT}mail.io o=other${AT}mail.io; cutsetup true "someone${AT}gmail.com"
  echo PUBLIC > "$STUB/visibility" || fail "the fixture could not be made"
  echo "someone${AT}gmail.com" > "$R/new.txt" && git -C "$R" add new.txt && git -C "$R" commit -qm add && h=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" rm -q new.txt && git -C "$R" commit -qm remove || fail "the fixture could not be made"
  com() { GIT_COMMITTER_EMAIL=$1 git -C "$R" commit -q --allow-empty --author="dev <$m>" -m x -m "$2" && git -C "$R" rev-parse HEAD; } # <committer> <body>
  com "$m" "Signed-off-by: dev <DEV${AT}mail.io>" > /dev/null && b=$(com "$m" "Signed-off-by: other <$o>") \
    && c=$(com "$m" "$(printf 'Ask %s\n\nSigned-off-by: dev <%s>' "$o" "$m")") && com "$o" "Co-authored-by: other <$o>" > /dev/null \
    && e=$(com "$m" "$(printf 'Signed-off-by: dev <%s>\nand a line of prose after it' "$m")") \
    && git -C "$R" push -q origin main && O=$(git -C "$R" rev-parse HEAD) || fail "the fixture could not be made"
  cutrefused 1.1.0 'privacy check finds something in the tracked files.*old.txt:1: email' \
    "privacy check finds something in commits since v1.0.0: ${e:0:12} ${c:0:12} ${b:0:12} ${h:0:12} \(run"
}
# Bug (R180): release took the pass of main's head from release-prep's commit status, its record naming another
# commit's run (here a serial run on another machine): it set the commit and cleared the counts, but kept that run's
# mode, files at once and machine, so the record said main's suite ran as that run did. Those are not known of the
# pass taken, so they are cleared.
t_cutstatusother() {
  local O out; cutsetup true
  mkdir -p "$T/$CASE/cards/release" && jq -n '{kind: "release", step: "release-prep", version: "1.1.0", since: "2026-01-01T00:00:00Z", ended: "2026-01-01T00:10:00Z", state: "passed",
    sha: "0123456789abcdef0123456789abcdef01234567", mode: "serial", atOnce: 1, machine: {kind: "ssh", name: "box.example.com"}, done: 9, failed: 0,
    cases: [], alone: [{case: "flips", verdict: "flaky"}], moved: false, reused: null}' > "$T/$CASE/cards/release/run.json" \
    && echo '[{"context":"conveyor/release-suite","state":"success"}]' > "$STUB/statuses" || fail "the fixture could not be made"
  out=$(loop release 1.1.0 2>&1) || fail "the release with the pass of main's head from its status was refused: $out"
  [ ! -e "$STUB/full-at" ] && jq -e --arg o "$O" '.sha == $o and .mode == null and .atOnce == null and .machine == null and .alone == [] and .done == 0' \
    "$T/$CASE/cards/release/run.json" > /dev/null || fail "the record of the release keeps the other commit's run: $(cat "$T/$CASE/cards/release/run.json")"
}
# --allow-commit: hits in pushed commits (a, b) the owner keeps, as only a history rewrite could remove them.
# Bugs: no way to release over them; a named commit passes over a hit in one not named (b), or one not on origin/main
# (x, a commit main does not hold) is passed over too; the release does not keep which commits it passed over, and who
# said so; --allow-commit is taken with no --by. The repository is public (the pack has no privacy.mode), so the commits are checked (#1956).
t_cutallow() {
  local O a b x out AT=@; cutsetup true
  tune 'del(.privacy)' && echo PUBLIC > "$STUB/visibility" || fail "the fixture could not be made"
  a=$(git -C "$R" commit -q --allow-empty -m "fix: ask someone${AT}gmail.com" && git -C "$R" rev-parse HEAD) \
    && b=$(git -C "$R" commit -q --allow-empty -m "fix: ask other${AT}gmail.com" && git -C "$R" rev-parse HEAD) \
    && x=$(git -C "$R" commit-tree -p "$b" -m "side: someone${AT}gmail.com" "$b^{tree}") \
    && git -C "$R" push -q origin main && O=$(git -C "$R" rev-parse HEAD) || fail "the fixture could not be made"
  out=$(loop release 1.1.0 --allow-commit "${a:0:12}" 2>&1); [ $? = 2 ] && grep -q 'usage: conveyor.sh release' <<<"$out" || fail "--allow-commit with no --by was taken: $out"
  out=$(loop release 1.1.0 --allow-commit "${a:0:12}" --by 'the owner' 2>&1); [ $? = 1 ] \
    && grep -q "privacy check finds something in commits since v1.0.0: ${b:0:12} (run" <<<"$out" || fail "a hit in a commit not named was passed over, or the named one still refused: $out"
  out=$(loop release 1.1.0 --allow-commit "${a:0:12}" --allow-commit "${b:0:12}" --allow-commit "${x:0:12}" --by 'the owner' 2>&1); [ $? = 1 ] \
    && grep -q "refused, nothing tagged or released: --allow-commit ${x:0:12}: ${x:0:12} is not on origin/main" <<<"$out" || fail "a named commit not on origin/main was not refused: $out"
  [ -z "$(git -C "$T/$CASE/origin" tag -l v1.1.0)" ] && ! grep -q '^release' "$STUB/gh-calls" 2>/dev/null || fail "a refused --allow-commit was tagged or released"
  out=$(loop release 1.1.0 --allow-commit "${a:0:12}" --allow-commit "${b:0:12}" --by 'the owner' 2>&1) || fail "the release with only named, pushed hits was refused: $out"
  grep -qF "passes over its hits in $b $a, on origin/main, by the owner" <<<"$out" && [ -n "$(git -C "$T/$CASE/origin" tag -l v1.1.0)" ] || fail "the release did not say what it passed over, or was not tagged: $out"
  jq -e --arg a "$a" --arg b "$b" '.state == "released" and .allowed == {by: "the owner", commits: [$b, $a]}' "$T/$CASE/cards/release/run.json" > /dev/null \
    || fail "the release's record does not keep the commits passed over and who said so: $(cat "$T/$CASE/cards/release/run.json")"
}
# #1084, E6 of its review. Bug it catches: a failing suite in `release` (which judges no case alone) said only that
# the suite did not pass, so a failure that printed no message of its own could not be read without a run again. The
# suite prints a failed TAP case and a stack frame of docs/releases/1.1.0.md, line 1: the refusal names the case with
# that place and its text.
t_cutsuiteat() {
  local O out
  cutsetup "printf '%s\n' 'not ok 1 - stub' \"    at Object.<anonymous> (\$PWD/docs/releases/1.1.0.md:1:1)\"; false"
  out=$(loop release 1.1.0 2>&1); [ $? = 1 ] || fail "release was not refused: $out"
  grep -qxF 'conveyor: release: failed: not ok 1 - stub (at docs/releases/1.1.0.md:1: # 1.1.0)' <<<"$out" \
    || fail "the refused release does not name the failed case with where it failed: $out"
}
# Bug it catches (O140): a red suite of 2,000 failed cases with names of 100 bytes made a progress object over Linux's
# 128 KiB limit of one argument, given to jq as one: jq did not start, and the record kept none of the failed cases.
t_cutmanyfailed() {
  local O; cutsetup 'd=$CONVEYOR_TEST_LOG/cases/failed; mkdir -p "$d" && for i in $(seq 2000); do : > "$d/$(printf "case%04d-%096d" "$i" 0)"; done; false'
  cutrefused 1.1.0 'the whole suite did not pass'
  local RUN=$T/$CASE/cards/release/run.json
  jq -e '.state == "failed" and (.cases | length) == 2000 and .failed == 2000 and (.cases[0] | length) == 105' "$RUN" > /dev/null \
    || fail "the record of a suite of 2000 failed cases does not end failed with them: $(jq -c '{state, failed, n: (.cases | length)}' "$RUN" 2>&1)"
  # Bug it catches (E6): release's start (relstart()) passed release-prep's failed pass of its version as one jq
  # argument, so its record was not written and the failed run --anyway goes over was lost. relstart() is called alone.
  jq '.step = "release-prep"' "$RUN" > "$RUN.prep" && mv "$RUN.prep" "$RUN" || fail "the fixture could not be made"
  CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash -c '. "$1/conveyor.sh" state-dir > /dev/null && eval "$(sed "/^shift\$/,\$d" "$1/commands/release-prep.sh")" && relstart release 1.1.0' _ "$SRC" \
    || fail "relstart failed"
  jq -e '.step == "release" and .state == "running" and (.cases | length) == 2000 and (.red.cases | length) == 2000' "$RUN" > /dev/null \
    || fail "release's start did not keep release-prep's failed pass of 2000 cases: $(jq -c '{step, state, n: (.cases | length), red: (.red.cases | length)}' "$RUN" 2>&1)"
}
# Bug it catches (O223): with git status failing (core.bare=true on the checkout), its empty output read as a clean
# checkout, and the release went on. It is refused, naming the status that could not be read, with nothing tagged:
# by the check before the suite, then (the suite making the status fail as it ends) by the check after the suite.
# The check after the merge of a landing pull request is t_prreleasebare in landmerge.test.sh.
t_cutbare() {
  local O; cutsetup true
  git -C "$R" config core.bare true || fail "the fixture could not be made"
  cutrefused 1.1.0 "the checkout's status could not be read"
  [ ! -e "$STUB/full-at" ] || fail "the suite ran for a release refused before it"
  git -C "$R" config core.bare false && printf 'git rev-parse HEAD > "$STUB/full-at"\n%s\n' 'git -C "$R" config core.bare true' > "$STUB/full-cmd" \
    || fail "the fixture could not be made"
  cutrefused 1.1.0 'the checkout moved or changed while the suite ran .*, or its status could not be read'
  [ "$(cat "$STUB/full-at" 2>/dev/null)" = "$O" ] || fail "the suite did not run on the commit to release, so the check after it was not reached"
}
# The suite, the last check. Bugs: a release cut on a failing suite, or with the suite run on another commit than the one
# to release; a commit made in the checkout while the suite ran (a card landed there) tagged and pushed unchecked, or
# the run's record not saying main moved, so the Board's Release panel offers no run on the new main and shows no
# reason; a release-prep pass on the same commit not taken, and the whole suite run again.
t_cutsuite() {
  local O out; cutsetup false
  cutrefused 1.1.0 'the whole suite did not pass'
  [ "$(cat "$STUB/full-at" 2>/dev/null)" = "$O" ] || fail "the suite did not run on the commit to release"

  printf 'git rev-parse HEAD > "$STUB/full-at"\n%s\n' 'git -C "$R" commit -q --allow-empty -m "landed meanwhile"' > "$STUB/full-cmd" \
    || fail "the fixture could not be made"
  out=$(loop release 1.1.0 2>&1); [ $? = 1 ] && grep -q 'refused, nothing tagged or released: the checkout moved or changed while the suite ran' <<<"$out" \
    || fail "a checkout that moved during the suite was not refused: $out"
  [ -z "$(git -C "$R" tag -l v1.1.0)" ] && [ "$(git -C "$T/$CASE/origin" tag -l)" = v1.0.0 ] && [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$O" ] \
    && [ "$(git -C "$R" log -1 --format=%s)" = 'landed meanwhile' ] || fail "the refused release tagged, pushed or committed"
  jq -e --arg o "$O" '.moved == true and .state == "refused" and .sha == $o and .ended != null and any(.reasons[]; test("the checkout moved"))' "$T/$CASE/cards/release/run.json" > /dev/null \
    || fail "the run's record does not say main moved, with the moved reason: $(cat "$T/$CASE/cards/release/run.json" 2>&1)"

  git -C "$R" reset -q --hard "$O" && rm -f "$STUB/full-at" || fail "the fixture could not be made"
  echo '[{"context":"conveyor/release-suite","state":"success"},{"context":"conveyor/release-suite","state":"failure"}]' > "$STUB/statuses"
  out=$(loop release 1.1.0 2>&1) || fail "the release with release-prep's pass was refused: $out"
  [ ! -e "$STUB/full-at" ] && [ -n "$(git -C "$T/$CASE/origin" tag -l v1.1.0)" ] || fail "the suite ran again, or no tag was pushed: $out"
}

# #1852. Bug: relnotes() gave jq every commit subject since the last tag as one argument (--arg), and each issue's JSON
# as another (--argjson). Linux refuses one argument over 128 KiB ("Argument list too long"), so release-prep of a range
# with more than that wrote no notes draft and stopped with "nothing run". Here origin's range holds 40 subjects of
# 3.5 KB, and issue #5's JSON is over 140 KB: release-prep drafts the notes from every subject (the oldest too: git log
# lists the newest first, so a cut at 128 KiB would drop it) and the issue, then runs the suite on origin's head.
t_relbignotes() {
  relsetup true nonotes
  local i out og=$T/$CASE/origin
  jq -c 'map(if .number == 5 then .body = ("\"" * 70000) else . end)' "$STUB/issues.json" > "$STUB/issues.x" && mv "$STUB/issues.x" "$STUB/issues.json" \
    || fail "the fixture could not be made"
  for i in $(seq 40); do git -C "$R" commit -q --allow-empty -m "$(printf 'feat: subject %02d %03500d' "$i" 0)" || fail "the fixture could not be made"; done
  git -C "$R" push -q origin main || fail "the fixture could not be made"
  [ "$(git -C "$og" log --format=%s v1.0.0..main | wc -c)" -gt 131072 ] && [ "$(jq -c '.[] | select(.number == 5)' "$STUB/issues.json" | wc -c)" -gt 131072 ] \
    || fail "the fixture's subjects or issue #5 are not over 128 KiB"
  relmodel $'# 1.1.0\n\nCards can wait. [#5]\n\n## Cards\n\n- You can hold a card. [#5]'
  out=$(loop release-prep 1.1.0 2>&1) && [ "$(cat "$ST/release/1.1.0.md" 2>&1)" = $'# 1.1.0\n\nCards can wait.\n\n## Cards\n\n- You can hold a card.' ] \
    || fail "release-prep of a range whose subjects and issue are over 128 KiB wrote no notes draft, or did not pass: $out"
  grep -q '^[0-9a-f]* feat: subject 01 0' "$STUB/notes-prompt" && grep -q '^[0-9a-f]* feat: subject 40 0' "$STUB/notes-prompt" && grep -qx '## #5: Hold a card' "$STUB/notes-prompt" \
    || fail "the model was not given the oldest and newest subjects and issue #5 of a range over 128 KiB: $(head -c 2000 "$STUB/notes-prompt" 2>&1)"
  [ "$(cat "$STUB/full-at" 2>&1)" = "$(git -C "$og" rev-parse main)" ] || fail "the suite did not run on origin's head after the draft: $(cat "$STUB/full-at" 2>&1) $out"
}

# #2148 (D2). Bugs: `release` read the notes only from docs/releases/<version>.md on main, which a card had to put
# there. It now writes the notes saved in the state folder into its release commit as docs/releases/<version>.md,
# beside plugin.json's version and the marketplace's ref, and the GitHub release's body is that text. With none saved
# and none on main it stops and names the file. Saved notes are no tracked file, so the privacy check (the repository
# public here) missed a private text in them. A release whose push fails left the notes file in the checkout: the
# suite command moves origin's main (as a card that lands meanwhile does), so the first push fails.
t_cutsaved() {
  local O out t AT=@ n=$'# 1.2.0\n\n## Fixes\n\n- A saved fix'
  cutsetup 'git commit -q --allow-empty -m landed && git push -q origin HEAD:refs/heads/main'
  echo PUBLIC > "$STUB/visibility" || fail "the fixture could not be made"
  cutrefused 1.2.0 "there are no release notes: $ST/release/1.2.0.md is missing or empty, and docs/releases/1.2.0.md is not on ${O:0:12}"
  mkdir -p "$ST/release" && printf '%s\nAsk someone%sgmail.com.\n' "$n" "$AT" > "$ST/release/1.2.0.md" || fail "the fixture could not be made"
  cutrefused 1.2.0 "the privacy check finds something in the release notes, $ST/release/1.2.0.md, which the GitHub release publishes"
  printf '%s\n' "$n" > "$ST/release/1.2.0.md" || fail "the fixture could not be made"
  out=$(loop release 1.2.0 2>&1); [ $? = 1 ] && grep -qF 'could not be pushed' <<<"$out" || fail "the release's push did not fail: $out"
  [ ! -e "$R/docs/releases/1.2.0.md" ] && [ "$(git -C "$R" rev-parse HEAD)" = "$O" ] && [ -z "$(git -C "$R" status --porcelain --untracked-files=no)" ] \
    || fail "the undone release 1.2.0 left the notes or a change in the checkout: $(git -C "$R" status --porcelain 2>&1) $(git -C "$R" log --oneline -2)"
  git -C "$R" fetch -q origin && git -C "$R" merge -q --ff-only origin/main && O=$(git -C "$R" rev-parse HEAD) && printf 'git rev-parse HEAD > "$STUB/full-at"\ntrue\n' > "$STUB/full-cmd" \
    || fail "the fixture could not be made"
  out=$(loop release 1.2.0 2>&1) || fail "release 1.2.0 with notes saved in the state folder was refused: $out"
  t=$(git -C "$T/$CASE/origin" rev-parse 'v1.2.0^{commit}') && [ "$(git -C "$T/$CASE/origin" show "$t:docs/releases/1.2.0.md")" = "$n" ] \
    && [ "$(git -C "$T/$CASE/origin" diff --name-only "$O" "$t" | tr '\n' ' ')" = '.claude-plugin/marketplace.json .claude-plugin/plugin.json docs/releases/1.2.0.md ' ] \
    || fail "the tagged release commit of 1.2.0 does not add the saved notes as docs/releases/1.2.0.md beside plugin.json and marketplace.json: $(git -C "$T/$CASE/origin" show --stat "$t" 2>&1)"
  cmp -s "$STUB/body" "$ST/release/1.2.0.md" || fail "the GitHub release's body is not the saved notes: $(cat "$STUB/body" 2>&1)"
}
# #2148 (D2), the saved notes and the checkout. Bug it catches (E1): release copied the saved file into its commit
# after the suite, so an edit saved there while the suite ran (here a private address) was pushed with no privacy or
# style check; the commit must hold the text checked before the suite. Bug it catches (E2): an untracked
# docs/releases/<version>.md in the checkout (one written by hand), there before the suite or put there while it ran,
# was written over by the saved notes; release must refuse and leave it as it is.
t_cutsavedchk() {
  local O out t AT=@ n=$'# 1.2.0\n\n## Fixes\n\n- A saved fix' d hand=$'# 1.2.0\n\nWritten by hand.'
  cutsetup 'true'
  echo PUBLIC > "$STUB/visibility" && mkdir -p "$ST/release" && printf '%s\n' "$n" > "$ST/release/1.2.0.md" && d=$ST/release/1.2.0.md \
    && printf '%s\n' "$hand" > "$R/docs/releases/1.2.0.md" || fail "the fixture could not be made"
  cutrefused 1.2.0 "docs/releases/1.2.0.md is in the checkout but not in ${O:0:12}, and release would write the notes saved in $d over it"
  [ "$(cat "$R/docs/releases/1.2.0.md")" = "$hand" ] || fail "a refused release changed the untracked docs/releases/1.2.0.md: $(cat "$R/docs/releases/1.2.0.md" 2>&1)"
  # The suite (the stub's full-cmd) puts the hand-written file in the checkout, as the owner can while it runs.
  rm -f "$R/docs/releases/1.2.0.md" && printf 'printf "%%s\\n" %q > %q\ntrue\n' "$hand" "$R/docs/releases/1.2.0.md" > "$STUB/full-cmd" || fail "the fixture could not be made"
  out=$(loop release 1.2.0 2>&1); [ $? = 1 ] && grep -qF "the checkout moved or changed while the suite ran (with notes saved, a docs/releases/1.2.0.md not in the commit is a change" <<<"$out" \
    && [ "$(cat "$R/docs/releases/1.2.0.md")" = "$hand" ] && [ "$(git -C "$T/$CASE/origin" rev-parse main)" = "$O" ] && [ -z "$(git -C "$R" tag -l v1.2.0)" ] \
    || fail "release wrote the saved notes over a docs/releases/1.2.0.md put in the checkout while the suite ran, or released: $out; $(cat "$R/docs/releases/1.2.0.md" 2>&1)"
  # The suite saves a private address in the draft, as an edit saved while it runs.
  rm -f "$R/docs/releases/1.2.0.md" && printf 'printf "%%s\\nAsk someone%%sgmail.com.\\n" %q %q > %q\ntrue\n' "$n" "$AT" "$d" > "$STUB/full-cmd" || fail "the fixture could not be made"
  out=$(loop release 1.2.0 2>&1) || fail "release 1.2.0 with clean notes saved was refused: $out"
  grep -qF "someone${AT}gmail.com" "$d" || fail "the suite stub did not change the saved notes: $(cat "$d")"
  t=$(git -C "$T/$CASE/origin" rev-parse 'v1.2.0^{commit}') && [ "$(git -C "$T/$CASE/origin" show "$t:docs/releases/1.2.0.md")" = "$n" ] && [ "$(cat "$STUB/body")" = "$n" ] \
    || fail "the release commit or the GitHub release's body is not the notes checked before the suite: $(git -C "$T/$CASE/origin" show "$t:docs/releases/1.2.0.md" 2>&1); $(cat "$STUB/body" 2>&1)"
}

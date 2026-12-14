#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the pack's release.notesStyle (relstyle(), lib/relstyle.sh), a file with a project's own layout of its
# release notes, which the notes draft (relnotes(), commands/release-prep.sh) and the style checks of release-prep and
# release follow (#3170). Its fixtures are release.sh's relsetup and cutsetup.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/release.sh"

# The style file of the cases: ### area headings, a last group that is no README section, and bullets that begin with
# a bold name.
RSTEXT='Use "### " area headings, each named as a README section, and last "### Behind the scenes". Begin each bullet with a bold name. STYLE-MARK'
# rsstyle <notes text, or empty>: main gets docs/notes-style.md (RSTEXT), and docs/releases/1.1.0.md when given,
# pushed, and the pack names the style file. O is origin's new head.
rsstyle() {
  mkdir -p "$R/docs/releases" && printf '%s\n' "$RSTEXT" > "$R/docs/notes-style.md" && { [ -z "$1" ] || printf '%s\n' "$1" > "$R/docs/releases/1.1.0.md"; } \
    && git -C "$R" add docs && git -C "$R" commit -qm 'docs: the notes style' && git -C "$R" push -q origin HEAD:main \
    && tune '.release.notesStyle = "docs/notes-style.md"' || fail "the fixture could not be made"
  O=$(git -C "$T/$CASE/origin" rev-parse refs/heads/main)
}

# Bug (#3476): without section names the draft refused every heading before the suite could run.
rsnosections() {
  local out
  git -C "$R" commit -qam 'docs: remove section names' && git -C "$R" push -q "$T/$CASE/origin" HEAD:main || fail "could not push the fixture"
  relmodel $'# 1.1.0\n\nCards can wait. [#5]\n\n## Scheduling\n\n- Hold a card. [#5]'
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep refused Scheduling: $out"
  [ "$(cat "$STUB/full-at")" = "$(git -C "$R" rev-parse HEAD)" ] || fail "the suite missed the new commit: $out"
  grep -qF 'clear, user-facing "## " headings' "$STUB/notes-prompt" && ! grep -qF 'README section' "$STUB/notes-prompt" \
    || fail "the prompt needs headings a user understands without a README section list"
}
t_relstylenoreadme() {
  relsetup true nonotes
  git -C "$R" rm -q README.md || fail "could not remove the README"
  rsnosections
  rsstyle ''
  rsunmatched
}
t_relstylenosections() {
  relsetup true nonotes
  rsunmatched
  printf '# Fixture\n' > "$R/README.md"
  rsnosections
}
# Either source alone must still reject a heading it does not name.
rsunmatched() {
  printf '## Scheduling\n' > "$T/$CASE/bad.md"
  fx_in '. "$SRC/lib/relstyle.sh"; relheadsrefuse HEAD "$T/$CASE/bad.md" 1.1.0'
  [ "$RC" = 1 ] && grep -qF 'Scheduling' "$T/$CASE/run.out" || fail "unmatched heading accepted: $(cat "$T/$CASE/run.out")"
}

# Bug (#3170): the notes check refused every ### heading, so a project whose layout has ### area headings could not
# release its notes. With --own-layout a ### heading passes, and the rules on issue numbers and paths stay on; with no
# switch a ### heading is still refused.
t_relstylecheck() {
  local out n=$'# 1.1.0\n\n### Cards\n\n- **Hold**: a card can wait.'
  out=$(printf '%s\n' "$n" | "$SRC/tools/notes-check.sh" --own-layout - notes 2>&1) || fail "--own-layout refused a ### heading: $out"
  out=$(printf '%s\n' "$n" | "$SRC/tools/notes-check.sh" - notes 2>&1); [ $? = 1 ] && grep -qF 'notes:3: a ### heading' <<<"$out" \
    || fail "with no switch, a ### heading was not refused: $out"
  out=$(printf '%s\n- **Fix**: see #12 in lib/run.sh\n' "$n" | "$SRC/tools/notes-check.sh" --own-layout - notes 2>&1); [ $? = 1 ] \
    && grep -qF 'notes:6: an issue or pull request number' <<<"$out" && grep -qF 'notes:6: a path or file name' <<<"$out" \
    && ! grep -qF 'a ### heading' <<<"$out" || fail "--own-layout did not keep the other rules on: $out"
}

# Bug (#3170): the draft's prompt held the engine's fixed layout ("# VERSION", "## " sections, no ###), so a project
# with its own layout got drafts in the wrong layout. With release.notesStyle, release-prep's draft (relnotes(), the
# stub model) is asked in the file's layout, not the engine's, and its ### draft passes the style check. Its
# "### Behind the scenes" is no README section but the style file's: the heading check refused it (relheadsrefuse()).
t_relstyledraft() {
  local out p d; relsetup true nonotes; rsstyle ''
  relmodel $'# 1.1.0\n\nCards can be held. [#5]\n\n### Cards\n\n- **Hold**: a card can wait for you. [#5]\n\n### Behind the scenes\n\n- **Board**: the board is faster. [#7]'
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep 1.1.0 failed: $out"
  p=$(cat "$STUB/notes-prompt") || fail "the model was not asked for a draft: $out"
  grep -qF "# The layout of this project's release notes" <<<"$p" && grep -qF STYLE-MARK <<<"$p" || fail "the prompt does not give the style file: $p"
  ! grep -qF -e 'Begin with the line' -e 'No "###" headings' -e 'Plain-English bullets' -e 'Leave out changes that only touch tests' <<<"$p" \
    || fail "the prompt still gives the engine's layout lines: $p"
  grep -qF 'No file, script or function names' <<<"$p" && grep -qF '# The README sections' <<<"$p" || fail "the prompt lost the rules or the README sections: $p"
  d=$(loop state-dir)/release/1.1.0.md
  grep -qxF '### Cards' "$d" && grep -qxF '### Behind the scenes' "$d" && ! grep -qF 'style check refuses' "$d" \
    && ! grep -qF 'breaks the release notes style' <<<"$out" \
    || fail "the ### draft did not pass the style check: $(cat "$d" 2>&1) $out"
}

# Bug (#3170): with an empty release.notesStyle the prompt must stay as before: the engine's layout lines, and no
# layout of the project's own.
t_relstyleunset() {
  local out p; relsetup true nonotes; tune '.release.notesStyle = ""'
  relmodel $'# 1.1.0\n\nCards can be held. [#5]\n\n## Cards\n\n- A card can wait for you. [#5]'
  out=$(loop release-prep 1.1.0 2>&1) || fail "release-prep 1.1.0 failed: $out"
  p=$(cat "$STUB/notes-prompt") || fail "the model was not asked for a draft: $out"
  grep -qF 'Begin with the line "# 1.1.0"' <<<"$p" && grep -qF 'No "###" headings' <<<"$p" && grep -qF 'Leave out changes that only touch tests' <<<"$p" \
    && ! grep -qF "# The layout of this project's release notes" <<<"$p" || fail "with no style the prompt is not the engine's: $p"
}

# Bug (#3170): a release.notesStyle that names a file the commit does not hold would draft and test with no layout.
# release-prep refuses before the draft and the suite, naming the setting and the file.
t_relstylemissing() {
  local out; relsetup true nonotes; tune '.release.notesStyle = "docs/notes-style.md"'; relmodel 'NOT-ASKED'
  out=$(loop release-prep 1.1.0 2>&1); [ $? = 1 ] || fail "release-prep was not refused: $out"
  grep -qF "the pack's release.notesStyle names docs/notes-style.md, which ${O:0:12} does not hold" <<<"$out" || fail "the reason does not name the setting and the file: $out"
  [ ! -e "$STUB/full-at" ] && [ ! -e "$STUB/notes-prompt" ] || fail "the suite ran or the model was asked: $out"
}

# Bug (#3170): release refused committed notes with ### area headings though the pack names the project's own layout.
# With release.notesStyle they pass its style check, and the release is made.
t_relstylerelease() {
  local out; cutsetup true; rsstyle $'# 1.1.0\n\n### Fixes\n\n- **Fix**: a fix.'
  out=$(loop release 1.1.0 2>&1) || fail "release 1.1.0 failed: $out"
  [ -n "$(git -C "$T/$CASE/origin" tag -l v1.1.0)" ] || fail "v1.1.0 was not tagged: $out"
}

# Bug (#3170): doctor said nothing of a release.notesStyle that names a file the released commit does not hold, which
# refuses each release-prep. The file is on main here but not pushed, so only a doctor that reads the commit a
# release reads (relhead()), not main, names it. Run as `conveyor.sh doctor`: the case is that doctor() calls the check.
t_relstyledoctor() {
  local out; relsetup true nonotes; tune '.release.notesStyle = "docs/notes-style.md"'
  mkdir -p "$R/docs" && printf 'x\n' > "$R/docs/notes-style.md"; git -C "$R" add docs && git -C "$R" commit -qm 'docs: the notes style' || fail "the fixture could not be made"
  out=$(cd "$R" && loop doctor 2>&1)
  grep -qF "missing: a release.notesStyle that release-prep and release can read: the pack's release.notesStyle names docs/notes-style.md" <<<"$out" \
    || fail "doctor did not name the style file the released commit lacks: $out"
}

# Bug (#3170): the size check counted the file after the shell took off its last newlines, so a file of 4,001
# characters (4,000 and a newline) passed the limit of 4,000.
t_relstylelimit() {
  relsetup true nonotes; mkdir -p "$R/docs"; printf '%4000s\n' '' | tr ' ' a > "$R/docs/notes-style.md"
  git -C "$R" add docs && git -C "$R" commit -qm 'docs: the notes style' && tune '.release.notesStyle = "docs/notes-style.md"' || fail "the fixture could not be made"
  fx_in '. "$SRC/lib/relstyle.sh"; relstyle HEAD'
  [ "$RC" = 1 ] && grep -qF 'which has 4001 characters, over the limit of 4000' "$T/$CASE/run.out" \
    || fail "a style file of 4,001 characters was not refused (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug: the heading check (relheadsrefuse()) let a heading pass only when its exact text was in the style file, so a
# file that asks for "# Release VERSION" refused release-prep's draft "# Release 1.1.0". Run through release-prep, so
# the case fails too when relnotes() does not give the check the version. A placeholder is a word in capitals: a heading
# whose version stands where the file has another version ("1.0.0") or a word in small letters ("notes"), or with
# words the file lacks, stays refused.
t_relstyleversion() {
  local out d RSTEXT='Start with # Release VERSION and replace VERSION with the release number. Old notes had # Compatible with 1.0.0 and # Shipped notes.'
  relsetup true nonotes; rsstyle ''
  relmodel $'# Release 1.1.0\n\nCards can be held. [#5]\n\n### Cards\n\n- **Hold**: a card can wait for you. [#5]'
  out=$(loop release-prep 1.1.0 2>&1) || fail "the style file's # Release VERSION did not let the draft's # Release 1.1.0 pass: $out"
  d=$(loop state-dir)/release/1.1.0.md
  grep -qxF '# Release 1.1.0' "$d" || fail "the draft is not the model's: $(cat "$d" 2>&1) $out"
  printf '# Release 1.1.0 is huge\n\n# Compatible with 1.1.0\n\n# Shipped 1.1.0\n\n- **Hold**: a card can wait. [#5]\n' > "$T/$CASE/bad.md"
  fx_in '. "$SRC/lib/relstyle.sh"; relheadsrefuse HEAD "$T/$CASE/bad.md" 1.1.0'
  [ "$RC" = 1 ] && grep -qF 'Release 1.1.0 is huge;Compatible with 1.1.0;Shipped 1.1.0' "$T/$CASE/run.out" \
    || fail "a heading that is not the file's with a placeholder in place of the version was not refused (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Self-heals entries h99c0a415987d and h189082914409. Bugs: the heading check (relheadsrefuse()) took the first letter
# of a fixed word for a placeholder, so "# Compatible with 1.1.0" passed on the file's "Compatible with Ubuntu", and
# "# Built for 1.1.0" on "Built for WIN_11" (its WIN, as "_" was taken for the word's end); and it replaced the release
# number inside another, fixed version, so "# Release 1.1.0 for 11.1.0" was refused, though the file holds
# "# Release VERSION for 11.1.0". The check is called alone on a draft of each heading.
t_relstyleversionword() {
  local RSTEXT='Start with # Release VERSION for 11.1.0 and replace VERSION with the release number. Old notes had # Compatible with Ubuntu and # Built for WIN_11.'
  relsetup true nonotes; rsstyle ''
  printf '# Release 1.1.0 for 11.1.0\n\n- **Hold**: a card can wait. [#5]\n' > "$T/$CASE/good.md" \
    && printf '# Compatible with 1.1.0\n\n## Built for 1.1.0\n\n- **Hold**: a card can wait. [#5]\n' > "$T/$CASE/bad.md" \
    || fail "the drafts could not be written"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in '. "$SRC/lib/relstyle.sh"; relheadsrefuse HEAD "$T/$CASE/good.md" 1.1.0 && echo good; relheadsrefuse HEAD "$T/$CASE/bad.md" 1.1.0 || echo bad'
  grep -qx good "$T/$CASE/run.out" || fail "# Release 1.1.0 for 11.1.0 was refused on the file's # Release VERSION for 11.1.0: $(cat "$T/$CASE/run.out")"
  grep -qx bad "$T/$CASE/run.out" && grep -qF 'Compatible with 1.1.0' "$T/$CASE/run.out" && grep -qF 'Built for 1.1.0' "$T/$CASE/run.out" \
    || fail "# Compatible with 1.1.0 or # Built for 1.1.0 passed on the file's # Compatible with Ubuntu or # Built for WIN_11: $(cat "$T/$CASE/run.out")"
}

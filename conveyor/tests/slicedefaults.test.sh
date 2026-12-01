#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the plugin's default limits of the rule Split large issues (the defaults of split.doneWhen, split.files
# and split.chars in schema/pack.schema.json, read by splitcheck(), lib/slices.sh). The fixture pack sets no `split`
# object, unless a case says so. Each case calls splitcheck() with a stub judge (CONVEYOR_SPLIT_CMD, a line in
# $STUB/judged per call); no card runs.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slices.sh"
# fx_in reads its worktree's .unfixed (FXWT): these cases have no worktree.
# shellcheck disable=SC2034 # read by fx_in (lib.sh)
FXWT=$T/none

# Issue 7 with <items> Done-when items, naming <files> files, padded so that its title and body hold <chars> characters
# (the split check counts the title, a newline and the body). The rule is shadow, the stub judge keeps the issue.
sdissue() { # <items> <files> <chars> [<heading line of the checklist, default "Done when:">]
  local body="Change" i
  for ((i = 1; i <= $2; i++)); do body+=" src/f$i.sh"; done
  body+=$'.\n\n'"${4:-Done when:}"
  for ((i = 1; i <= $1; i++)); do body+=$'\n'"- item $i"; done
  body+=$'\n\n'
  local pad=$(($3 - 2 - ${#body}))
  body+=$(head -c "$pad" /dev/zero | tr '\0' x)
  setup "$(jq -cn --arg b "$body" '[{number: 7, title: "t", body: $b, milestone: null, createdAt: "2026-11-01", labels: [], authorAssociation: "OWNER"}]')"
  jq -c '.rules.split = "shadow"' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  printf '%s\n' '{"verdict":"keep","why":"small"}' > "$STUB/answer"
  export CONVEYOR_SPLIT_CMD='cat > "$STUB/prompt"; echo x >> "$STUB/judged"; cat "$STUB/answer"'
}

# Bug caught: the default split.doneWhen stayed 6, so an issue of 4 Done-when items (the cost data's lower bound) was
# kept with no judge call.
t_slicedefaultdw() {
  sdissue 4 1 500
  fx_in 'splitcheck c1-7 7'
  [ "$(judged)" = 1 ] || fail "splitcheck c1-7 7, an issue of 4 Done-when items under a pack with no split object, asked the judge $(judged) times, not 1: $(st 'select(.step == "split")')"
}

# Bug caught: a default of doneWhen above 4, files above 6 or chars above 3000 let too much through unjudged; this issue
# is just under the new ones (3 items, 5 files, 2999 characters) and must be kept whole with the verdict under and no
# call. The size on the line proves that the issue was measured as built.
t_slicedefaultunder() {
  sdissue 3 5 2999
  fx_in 'splitcheck c1-7 7'
  [ "$RC" = 0 ] && [ "$(judged)" = 0 ] || fail "splitcheck c1-7 7, 3 items, 5 files, 2999 characters under a pack with no split object, asked the judge ($(judged) calls) or stopped (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(st 'select(.step == "split") | [.result, .split.verdict, .split.size.doneWhen, .split.size.files, .split.size.chars] | @json')" = '["kept","under",3,5,2999]' ] \
    || fail "the split line of 3 items, 5 files and 2999 characters is not kept, under, 3, 5, 2999: $(st 'select(.step == "split")')"
}

# Bug caught: the default split.files stayed 8, so an issue naming 6 files (1 item, 500 characters) was kept with no
# judge call.
t_slicedefaultfiles() {
  sdissue 1 6 500
  fx_in 'splitcheck c1-7 7'
  [ "$(judged)" = 1 ] || fail "splitcheck c1-7 7, an issue naming 6 files under a pack with no split object, asked the judge $(judged) times, not 1: $(st 'select(.step == "split")')"
}

# Bug caught: the default split.chars stayed 6000, so an issue of 3000 characters (1 item, 1 file) was kept with no
# judge call.
t_slicedefaultchars() {
  sdissue 1 1 3000
  fx_in 'splitcheck c1-7 7'
  [ "$(judged)" = 1 ] || fail "splitcheck c1-7 7, an issue of 3000 characters under a pack with no split object, asked the judge $(judged) times, not 1: $(st 'select(.step == "split")')"
}

# Bug caught: the schema default beat the pack's own value. A pack that sets split.doneWhen to 6 keeps an issue of 5
# Done-when items whole, with no call, though the default of 4 would send it to the judge.
t_slicedefaultpack() {
  sdissue 5 1 500
  tune '.split.doneWhen = 6'
  fx_in 'splitcheck c1-7 7'
  [ "$RC" = 0 ] && [ "$(judged)" = 0 ] || fail "splitcheck c1-7 7, 5 items under a pack with split.doneWhen 6, asked the judge ($(judged) calls) or stopped (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(st 'select(.step == "split") | [.result, .split.verdict] | @json')" = '["kept","under"]' ] \
    || fail "the split line of 5 items under split.doneWhen 6 is not kept and under: $(st 'select(.step == "split")')"
}

# Bug caught (#1753): an issue whose checklist sits under "## Acceptance criteria" had no Done-when items, so it was
# kept as under with no judge call, or every slice the judge proposed was thrown out. The 4 items are read: counted on
# the split line, numbered D1 to D4 in the judge's prompt, and the judge is asked.
t_slicedefaultaccept() {
  sdissue 4 1 500 '## Acceptance criteria'
  fx_in 'splitcheck c1-7 7'
  [ "$(judged)" = 1 ] && grep -qF 'D4: item 4' "$STUB/prompt" || fail "splitcheck c1-7 7, an issue with 4 items under '## Acceptance criteria', asked the judge $(judged) times, not 1, or its prompt lacks 'D4: item 4': $(st 'select(.step == "split")')"
  [ "$(st 'select(.step == "split") | .split.size.doneWhen')" = 4 ] \
    || fail "the split line of 4 items under '## Acceptance criteria' does not count 4 Done-when items: $(st 'select(.step == "split")')"
}

# Bug caught (#1753): the split step read "Acceptance criteria" but not "Definition of done", the third heading it
# accepts, so an issue with its 4 items under "## Definition of done" was kept as under with no judge call.
t_slicedefaultdod() {
  sdissue 4 1 500 '## Definition of done'
  fx_in 'splitcheck c1-7 7'
  [ "$(judged)" = 1 ] && [ "$(st 'select(.step == "split") | .split.size.doneWhen')" = 4 ] \
    || fail "splitcheck c1-7 7, an issue with 4 items under '## Definition of done', asked the judge $(judged) times, not 1, or did not count 4 items: $(st 'select(.step == "split")')"
}

# Bug caught (#1903): an issue in the old inline form ("Done when: <text>", its items cut at "; ") gave 0 Done-when
# items, so the split check counted none against split.doneWhen. The body is #1868's as filed, with its host names and
# paths left out; it gives 2 items, read by dwinline (lib/issueform.sh).
t_slicedefaultinline() {
  local b out
  b=$'A plugin update in the middle of a release suite kills the suite.\n\n- 16:21:46 ET: the loop took plugin commit e39b38fb1fb8.\n- 16:23:03 ET: the loop is back under a new pid.\n\n## Cause\nNot checked: the release run\'s processes run under the loop\'s service.\n\nBenefit: every run during a busy day on the plugin\'s main can be lost the same way.\n\nDone when: a plugin update taken while a release run is under way does not end the run (the update waits for the run\'s end, or the restart keeps it alive), proven by a test; and a release run whose process is gone is recorded as ended, with its reason.\n\nEvidence: the journal from 16:21 to 16:24 ET.'
  out=$( (. "$SRC/lib/slices.sh" && jq -c --arg area '' "$SPLITSIZE | .doneWhen" <<<"$(jq -cn --arg b "$b" '{title: "t", body: $b}')") ) \
    || fail "SPLITSIZE failed to run on the inline-form body of #1868"
  [ "$out" = '["a plugin update taken while a release run is under way does not end the run (the update waits for the run'"'"'s end, or the restart keeps it alive), proven by a test","a release run whose process is gone is recorded as ended, with its reason."]' ] \
    || fail "SPLITSIZE on the inline-form body of #1868 (\"Done when: <a>; and <b>\") did not give its 2 items: $out"
}

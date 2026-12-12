#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: the filing of a plan (`conveyor.sh plan preflight | plan file`, commands/plan-file.sh): each check of
# planissues and the review gate made with no write to GitHub, then the batch filed held, its children attached to the
# umbrella, the mockup stored for each UI child, and each step kept in a filing journal that a stopped filing is never
# replayed from.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The case helpers: pf_setup, pf_batch, pf_plain, pf_round, pf_nowrite and pf_journal.
. "$(dirname "${BASH_SOURCE[0]}")/helpers/planfile.sh"

# Bug it catches: plan issues were checked only as each was filed, so a batch was refused part way, with its first
# issues on GitHub already: an open P0, a body with no "## Cause", a "Mockup lines:" range that is no M<a>-<b>, or a
# control of the mockup no body builds must each refuse the preflight before any write to GitHub.
t_planpreflight() {
  pf_setup
  pf_round '[{"id": "F1", "seat": 1, "severity": "P0", "title": "no CSP", "disposition": null}]'
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q 'the P0 finding F1 of review round 1 is open' "$T/$CASE/out" \
    || fail "an open P0 did not refuse the preflight: $(cat "$T/$CASE/out")"
  pf_nowrite "the preflight with an open P0"
  pf_round '[]'
  loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q "plan $PFID passes each check of its filing; nothing filed" "$T/$CASE/out" \
    || fail "a good batch did not pass the preflight: $(cat "$T/$CASE/out")"
  pf_nowrite "the preflight of a good batch"
  # Bug it catches: issue 3 reads the plan batch issue 2 writes, and no part tested the two together: each passed its
  # own tests and the whole showed an empty stage. With no Chain bullet in the last issue, the filing is refused.
  pf_batch "$PFB2" "${PFB3%%$'\n\n## Chain'*}"
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -qF "no test joins the plan batch from part 2 to part 3: add it to the last part's \`## Chain\`" "$T/$CASE/out" \
    || fail "a part-written data name with no Chain bullet in the last issue did not refuse the preflight: $(cat "$T/$CASE/out")"
  pf_nowrite "the preflight of a batch with no Chain bullet"
  pf_batch "${PFB2/'## Cause'/'## Why'}" "$PFB3"
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q 'issue 2 has no "## Cause" section' "$T/$CASE/out" \
    || fail "an issue with no Cause did not refuse the preflight: $(cat "$T/$CASE/out")"
  pf_nowrite "the preflight of an issue with no Cause"
  pf_batch "$PFB2" "${PFB3/M1-5/M1-x5}"
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q '"M1-x5" is not M<a>-<b> or M<a>' "$T/$CASE/out" \
    || fail "a Mockup lines range that is not M<a>-<b> did not refuse the preflight: $(cat "$T/$CASE/out")"
  pf_nowrite "the preflight of a bad range"
  pf_batch "$PFB2" "${PFB3/M1-5/M1-2}"
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q 'mockup line 3: <button>Start</button>' "$T/$CASE/out" \
    || fail "the button no body builds did not refuse the preflight: $(cat "$T/$CASE/out")"
  pf_nowrite "the preflight of a mockup control no body builds"
  # The umbrella is not built, so a range on @1 alone gave no child the mockup: the Start button's child got none.
  pf_batch "$PFB2" "$PFB3N" '.issues[0].body += "\n\nMockup lines: M1-5"'
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q '@1, the umbrella, has a "Mockup lines:" line' "$T/$CASE/out" \
    || fail "a Mockup lines line on the umbrella alone did not refuse the preflight: $(cat "$T/$CASE/out")"
  pf_nowrite "the preflight of a mockup range on the umbrella"
}

# Bug it catches: planissues --mockup checked only that a control drawn by the mockup was in some issue's "Mockup lines:"
# range, so an issue that builds the Start button with no "## Controls" bullet for it was filed, and its builder never
# learnt what the button must do. The label is matched exactly, so a bullet "start" does not cover the button "Start".
# The good batch (pf_setup's, a "Start" bullet) passing the preflight and being filed is t_planpreflight and t_planfile.
t_planmockuplabels() {
  pf_setup
  pf_batch "$PFB2" "${PFB3/$'## Controls\n- "Start": starts the plan, and the stepper shows its first step.\n\n'/}"
  ! loop plan file "$PFID" > "$T/$CASE/out" 2>&1 \
    && grep -q 'mockup line 3: "Start" is the label of no "## Controls" bullet of issue 3' "$T/$CASE/out" \
    && grep -q '1 control(s) that the mockup .* are the label of no "## Controls" bullet of that issue; nothing filed' "$T/$CASE/out" \
    || fail "a mockup issue with no Controls bullet for its Start button did not stop the filing: $(cat "$T/$CASE/out")"
  pf_nowrite "the filing of a mockup control with no Controls bullet"
  pf_batch "$PFB2" "${PFB3/'- "Start": starts'/'- "start": starts'}"
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q 'mockup line 3: "Start" is the label of no' "$T/$CASE/out" \
    || fail "a Controls bullet \"start\" covered the button \"Start\": $(cat "$T/$CASE/out")"
  pf_nowrite "the preflight of a mockup control with no Controls bullet"
}

# Bug it catches: plan preflight and plan file run planissues directly, and its heldcheck made no mockup Controls check
# (filing_actions.issue_no_actions, made only on the Foreman's ask path), so an issue with "Mockup lines:" and no
# "## Controls" section (its range M4-5 draws no control, so the label check has none to ask for), or a Controls
# bullet that no Done-when bullet clicks, passed.
t_planmockupactions() {
  pf_setup
  pf_batch "${PFB2/'## Done when'/$'Mockup lines: M4-5\n\n## Done when'}" "$PFB3"
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q 'issue 2: Not run: this issue builds mockup lines, and has no "## Controls" section' "$T/$CASE/out" \
    || fail "an issue with Mockup lines and no Controls section did not refuse the preflight: $(cat "$T/$CASE/out")"
  pf_nowrite "the preflight of an issue with Mockup lines and no Controls section"
  pf_batch "$PFB2" "${PFB3/'- A test clicks "Start" and sees the first step.'/'- A test sees the first step.'}"
  ! loop plan file "$PFID" > "$T/$CASE/out" 2>&1 && grep -q 'issue 3: Not run: the "## Controls" section names "Start", and no "## Done when" bullet operates it' "$T/$CASE/out" \
    || fail "a Controls bullet that no Done-when bullet clicks did not stop the filing: $(cat "$T/$CASE/out")"
  pf_nowrite "the filing of a Controls bullet that no Done-when bullet clicks"
}

# Bug it catches: the label check of planissues --mockup read a control's text on its tag's line alone and skipped a
# select, so a button whose text is on the next line, or a select, passed with no Controls bullet; it read a tag's
# text by hand, so a ">", a "</button>" or a "selected" in a quoted attribute value, or a character reference such as
# "&#83;", gave a label the browser does not show; it read a fenced "Mockup lines:" example as a range, so the
# issue that quotes one was asked for a bullet of each control in it; it took a selected option's text over its label
# attribute, which the select shows; and it checked the source text of a control that a script draws, so a "Start"
# bullet passed a script that shows "Restart" (`"<button>Start</button>".replace("Start", "Restart")`).
t_planmockupread() {
  local ok
  pf_setup
  printf '%s\n' '<html>' '<body>' '<button title="Start > first step"><span title="Example: </button>">Start</span></button>' \
    '<button>' '  &#83;top</button>' '<select><option title="Not selected here">All</option><option selected label="My issues">Mine</option></select>' \
    '<p>The plan has not started.</p>' '</body></html>' > "$T/$CASE/ui.html"
  loop plan artifact "$PFID" mockup ui "$T/$CASE/ui.html" > /dev/null || fail "the mockup could not be stored"
  ok=$'## Cause\nNo start: Draw the start button.\n\nBenefit: a plan can start.\n\nMockup lines: M1-8\n\n## Controls\n- "Start": starts the plan, and the stepper shows its first step.\n- "Stop": stops the plan, and the stepper shows no step.\n- "My issues": no action\n\n## Data\n- the plan\'s steps (M1-M8): written by #12; read again: page load only\n\n## Done when\n- A test clicks "Start" and sees the first step.\n- A test clicks "Stop" and sees no step.'
  pf_batch "${PFB2/'## Done when'/$'```\nMockup lines: M3\n```\n\n## Done when'}" "$ok"
  loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 \
    || fail "a batch with a bullet for each control, and a fenced Mockup lines example, did not pass: $(cat "$T/$CASE/out")"
  # A script can change a control's label when it runs, so its source text is not the label it shows ("Restart" here,
  # from the text "Start"): the same bodies, with a "Start" bullet, must be refused.
  { head -n 6 "$T/$CASE/ui.html" && printf '%s\n' '<script>const label = "Restart"; document.body.innerHTML = "<button>Start</button>".replace("Start", "Restart") + `<a>${label}</a>`;</script>' \
    '</body></html>'; } > "$T/$CASE/ui2.html" && mv "$T/$CASE/ui2.html" "$T/$CASE/ui.html" || fail "the mockup could not be written again"
  loop plan artifact "$PFID" mockup ui "$T/$CASE/ui.html" > /dev/null || fail "the mockup could not be stored again"
  pf_batch "$PFB2" "$ok"
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 \
    && grep -qF 'mockup line 7: "Start" is drawn by a script, which can change its label when it runs, so no "## Controls" bullet of issue 3' "$T/$CASE/out" \
    && grep -qF 'mockup line 7: "${label}" is drawn by a script, which can change its label when it runs' "$T/$CASE/out" \
    || fail "a script control that shows Restart passed on the Start bullet of its source text: $(cat "$T/$CASE/out")"
  # A script button with no source text was dropped as an icon, yet the script gives it the text "Restart" when it runs.
  { head -n 6 "$T/$CASE/ui.html" && printf '%s\n' '<script>document.body.innerHTML = "<button></button>".replace("><", ">Restart<");</script>' \
    '</body></html>'; } > "$T/$CASE/ui2.html" && mv "$T/$CASE/ui2.html" "$T/$CASE/ui.html" || fail "the mockup could not be written a third time"
  loop plan artifact "$PFID" mockup ui "$T/$CASE/ui.html" > /dev/null || fail "the mockup could not be stored a third time"
  pf_batch "$PFB2" "$ok"
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 \
    && grep -qF 'mockup line 7: "" is drawn by a script, which can change its label when it runs, so no "## Controls" bullet of issue 3' "$T/$CASE/out" \
    || fail "a script button with no source text, that shows Restart when the script runs, passed the preflight: $(cat "$T/$CASE/out")"
  pf_batch "$PFB2" "${ok/$'- "Start": starts the plan, and the stepper shows its first step.\n- "Stop": stops the plan, and the stepper shows no step.\n- "My issues": no action\n'/$'- "Mine": no action\n'}"
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q 'mockup line 3: "Start" is the label of no "## Controls" bullet of issue 3' "$T/$CASE/out" \
    && grep -q 'mockup line 4: "Stop" is the label of no "## Controls" bullet of issue 3' "$T/$CASE/out" \
    && grep -q 'mockup line 6: "My issues" is the label of no "## Controls" bullet of issue 3' "$T/$CASE/out" \
    || fail "a button whose text is in a span with a tooltip, or on the next line as an entity, or a select whose shown option has a label attribute, with no Controls bullet did not refuse the preflight: $(cat "$T/$CASE/out")"
  pf_nowrite "the preflight of a mockup control with no Controls bullet"
}

# Bug it catches: planissues refused a `Depends on:` line with an @<k> and issues of another repository that the pick
# reads (DEPS depref: `other/repo#600`, and `other #601` of this repository's owner), and refused two `Labels:` lines
# with their count alone, so the Foreman had to search the body for them. Run with --check, as the preflight runs it.
t_plandepslabels() {
  setup '[]'
  printf '%s\n' '# Plan' '' '- Store the batch.' '- Draw the button.' > "$T/$CASE/plan.md"
  local b1=$'## Cause\nStore the batch.\n\nBenefit: no batch is lost.\n\n## Done when\n- The batch is kept.'
  local b2=$'## Cause\nDraw the button.\n\nBenefit: a plan can start.\n\n## Done when\n- The button shows.'
  loop planissues "$T/$CASE/plan.md" --check A "$b1" B "$b2"$'\n\nDepends on: @1, other/repo#600 other #601' > "$T/$CASE/out" 2>&1 \
    && grep -q 'issues pass each check' "$T/$CASE/out" \
    || fail "a Depends on line with @1, other/repo#600 and other #601 did not pass: $(cat "$T/$CASE/out")"
  # Bug it catches: `other/repo #600` passed, and the pick read its #600 as an issue of this repository.
  ! loop planissues "$T/$CASE/plan.md" --check A "$b1" B "$b2"$'\n\nDepends on: @1, other/repo #600' > "$T/$CASE/out" 2>&1 \
    && grep -qF 'issue 2: the line "Depends on: @1, other/repo #600" is not a list of @<k> and issues' "$T/$CASE/out" \
    || fail "a Depends on line with other/repo #600 was not refused naming the line: $(cat "$T/$CASE/out")"
  ! loop planissues "$T/$CASE/plan.md" --check A "$b1"$'\n\nLabels: one\n  Labels: two' B "$b2" > "$T/$CASE/out" 2>&1 \
    && grep -qF 'issue 1 has 2 lines that start with "Labels:", not one: "Labels: one", "  Labels: two"' "$T/$CASE/out" \
    || fail "two Labels lines were not refused naming each line: $(cat "$T/$CASE/out")"
}

# Bug it catches: planissues refused a body whose one Done-when section has a fenced "## Example" before its bullet
# with ISSUEFORM_WHY, which names no line and says to add the section the body has; it names line 8. Bug it catches
# too: heldform() replaced `@1` inside `@10` when only @1 had a number, so the Board's preview of a batch whose filing
# stopped after @1 (planbatch(), read by plan list) named #<n>0 as @11's dependency.
t_planfencedline() {
  setup '[]'
  printf '%s\n' '# Plan' '' '- Store the batch.' > "$T/$CASE/plan.md"
  local b=$'## Cause\nStore the batch.\n\nBenefit: no batch is lost.\n\n## Done when\n~~~\n## Example\n~~~\n- The batch is kept.' h d=$ST/plans/0123456789ab
  ! loop planissues "$T/$CASE/plan.md" --check A "$b" > "$T/$CASE/out" 2>&1 \
    && grep -qF "conveyor: issue 1: Not run: line 8 of this issue's body is in a fenced code block" "$T/$CASE/out" \
    || fail "a fenced ## Example before the bullet was not refused naming line 8: $(cat "$T/$CASE/out")"
  # A batch of 11 frozen by a filing that stopped once @1 was filed as #100101: its journal and batch written here, as
  # the preview reads only them.
  mkdir -p "$d/filing" && jq -cn '{id: "0123456789ab", state: "done", created: "2026-12-01T00:00:00Z"}' > "$d/plan.json" \
    && jq -cn '{plan: {name: "plan.md", sha256: "0123456789abcdef"},
      issues: [range(1; 12) as $k | {at: $k, title: "Part \($k)", body: (if $k == 11 then "Depends on: @10, @1\nSee @1." else "Part." end)}]}' > "$d/filing/batch.json" \
    && jq -cn '{state: "stopped", reason: null, pid: null, pstart: null, issues: [{at: 1, title: "Part 1", state: "filed", number: 100101}]}' > "$d/filing/journal.json" \
    || fail "the frozen batch could not be written"
  h=$(loop plan list | jq -r '.[0].batch[10].body')
  [ "$h" = $'Depends on: @10, #100101\nSee @1.\n\nPlan: plan.md 0123456789ab' ] || fail "the preview of @11 changed @10, or not @1: $h"
}

# Bug it catches: the preflight passed a batch that a check made only later, or by the Foreman, refuses: a body with no
# Benefit line (the Foreman's filing check), a home path in a public repository (gh_write's privacy check, which refused
# @2 after @1 was on GitHub), a child at the pack's split threshold (default split.doneWhen 4: its card is split again),
# a "Mockup lines:" range in a batch with no mockup (never checked, and the UI child got no mockup), or a second JSON
# value after the batch (read as the first alone).
t_planpreflightmore() {
  local H=/home x # put together here, as privacy.test.sh does, so this file holds no home path itself
  pf_setup
  # A public repository for the whole case: the first visibility read is kept for an hour (privmode()).
  echo PUBLIC > "$STUB/visibility"
  pf_batch "$PFB2"$'\n\nSeen in '"$H/user/notes.txt." "$PFB3"
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q 'privacy: issue 2: the check flags home path' "$T/$CASE/out" \
    || fail "a home path in a public repository did not refuse the preflight: $(cat "$T/$CASE/out")"
  # A title of 201 characters is filed cut to 200: the cut drops the last "m" of its example.com address, so the
  # domain left is no longer an example domain and gh_write flags it after @1 is on GitHub, so the preflight checks
  # the title as it is filed.
  pf_batch "$PFB2" "$PFB3" ".issues[1].title = \"$(printf 'x%.0s' {1..184}) user@example.com\""
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q 'privacy: issue 2: the check flags email' "$T/$CASE/out" \
    || fail "a title whose cut to 200 characters leaves an address did not refuse the preflight: $(cat "$T/$CASE/out")"
  pf_batch "${PFB2/'Benefit: no batch is lost.'/}" "$PFB3"
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q 'issue 2 has no line "Benefit: ' "$T/$CASE/out" \
    || fail "an issue with no Benefit line did not refuse the preflight: $(cat "$T/$CASE/out")"
  pf_batch "$PFB2"$'\n- One.\n- Two.\n- Three.\n- Four.' "$PFB3"
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q 'issue @2 has 5 Done-when items' "$T/$CASE/out" \
    || fail "a child at the split threshold did not refuse the preflight: $(cat "$T/$CASE/out")"
  pf_plain
  pf_batch "$PFB2" "${PFB3/M1-5/M1-x5}" 'del(.mockup) | .plan = "plain"'
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q 'issue 3 has a "Mockup lines:" line, so the plan has a mockup' "$T/$CASE/out" \
    || fail "a Mockup lines line in a batch with no mockup did not refuse the preflight: $(cat "$T/$CASE/out")"
  pf_batch "$PFB2" "$PFB3" '., {}'
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q 'is not one JSON object' "$T/$CASE/out" \
    || fail "a batch with a second JSON value did not refuse the preflight: $(cat "$T/$CASE/out")"
  # Bug it catches: a fenced "Mockup lines:" example in a batch with no mockup was read as a range, and refused.
  pf_batch "$PFB2"$'\n\n```\nMockup lines: M3\n```' "$PFB3N" 'del(.mockup) | .plan = "plain"'
  loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 || fail "a fenced Mockup lines example in a batch with no mockup refused the preflight: $(cat "$T/$CASE/out")"
  # Bug it catches: the preflight measured @3 before the filing adds its plan line, so a child under split.chars by
  # less than that line passed, and its card was split again at the pick.
  pf_batch "$PFB2" "$PFB3"
  loop split-limits chars=$((${#PFB3} + 23)) > /dev/null || fail "split.chars could not be set"
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q 'issue @3 has .* and [0-9]* characters' "$T/$CASE/out" \
    || fail "a child under split.chars only before its plan line was added passed the preflight: $(cat "$T/$CASE/out")"
  # Bug it catches: the preflight counted `Depends on: @1` as #2147483647 (11 characters), or with no probe past the
  # newest listed (#99998; #99999 deleted, HTTP 410) as #99999, so a child under split.chars once filed with @1 as
  # #100000 was refused, or one at it passed. The size of @3 (the longest child) as filed: the title (12), a newline,
  # the body with its 20-character line "\nDepends on: #100000", a blank line and the plan line (23 characters).
  echo 99998 > "$STUB/newest-base"
  echo 99999 > "$STUB/deleted"
  pf_batch "$PFB2" "$PFB3"$'\nDepends on: @1'
  x=$((12 + 1 + ${#PFB3} + 20 + 2 + 23))
  loop split-limits chars=$((x + 1)) > /dev/null || fail "split.chars could not be set"
  loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 || fail "a child of $x characters once filed was refused under split.chars $((x + 1)): $(cat "$T/$CASE/out")"
  loop split-limits chars=$x > /dev/null || fail "split.chars could not be set"
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q "issue @3 has .* and $x characters" "$T/$CASE/out" \
    || fail "a child of $x characters once filed was not refused at split.chars $x: $(cat "$T/$CASE/out")"
  loop split-limits chars=default > /dev/null || fail "split.chars could not be reset"
  rm -f "$STUB/newest-base" "$STUB/deleted"
  # Bug it catches: a repository gh cannot read refused the preflight with a line that named plan file.
  echo 'x y' > "$STUB/default-repo"
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q '^conveyor: plan preflight: the repository gh files issues in could not be read' "$T/$CASE/out" \
    || fail "a repository gh cannot read did not refuse the preflight with its own command named: $(cat "$T/$CASE/out")"
  rm -f "$STUB/default-repo"
  pf_nowrite "the preflight of these batches"
}

# Bug it catches: a plan's batch was filed flat, with no child attached to the umbrella, no UI child given its approved
# mockup, or no record of what was filed; or a second `plan file` filed the batch again.
t_planfile() {
  local x l
  pf_setup
  # The built label cannot be taken off #100103 (gh_write ended at its time limit): the filing was reported done, and
  # the belt skipped that issue once released. It must stop, then go on when plan file is run again.
  echo '[ "$n" != 100103 ] || [ ! -e "$STUB/edit-fail" ] || { echo "gh: timed out" >&2; exit 124; }' > "$STUB/edit-cmd" # stub: an edit of #100103 that ends at its time limit
  touch "$STUB/edit-fail"
  ! loop plan file "$PFID" > "$T/$CASE/out" 2>&1 && grep -q '@3 (#100103) could not be held with its .* label taken off' "$T/$CASE/out" \
    && [ "$(pf_journal '[.state, [.issues[] | .ready]]')" = '["stopped",[true,true,false]]' ] && [ ! -e "$STUB/subs" ] \
    || fail "a filing with the built label still on #100103 did not stop before it attached a child: $(cat "$T/$CASE/out"; pf_journal .)"
  rm -f "$STUB/edit-fail"
  # Continue filing sends --rev. A second parent would add another entry to GitHub's list of creates below.
  jq -se '.[0].number == 100101 and .[0].title == "Plan stepper"' "$STUB/filed" > /dev/null || fail "missing parent before continuation"
  loop plan file "$PFID" --rev "$(jq .planRev "$ST/plans/$PFID/plan.json")" > "$T/$CASE/out" 2>&1 || fail "the batch was not filed: $(cat "$T/$CASE/out")"
  # Each issue was filed with the built label (awaiting-deploy): it is off each one, and the priority label still on.
  [ "$(jq -sc 'map(.labels | map(.name) | [index("awaiting-deploy"), (index("P2") != null)])' "$STUB/filed")" = '[[null,true],[null,true],[null,true]]' ] \
    || fail "the built label is still on an issue, or another label was taken off, after the filing went on: $(cat "$STUB/filed")"
  [ "$(wc -l < "$STUB/filed")" = 3 ] && [ "$(jq -r .title "$STUB/filed" | paste -sd,)" = 'Plan stepper,Plan batch store,Start button' ] \
    || fail "the three issues were not filed in order: $(cat "$STUB/filed")"
  # Held: each is in the control record's held list, so the pick skips it until the owner releases it.
  jq -e '[100101, 100102, 100103] - .held == []' "$ST/control.json" > /dev/null || fail "the filed issues are not held: $(jq -c .held "$ST/control.json" 2>&1)"
  [ "$(sort "$STUB/subs" | paste -sd,)" = '100101 100102,100101 100103' ] || fail "the children were not attached to the umbrella: $(cat "$STUB/subs" 2>/dev/null)"
  cmp -s "$ST/mockups/100103.html" "$T/$CASE/ui.html" && [ ! -e "$ST/mockups/100102.html" ] && [ ! -e "$ST/mockups/100101.html" ] \
    || fail "the UI child alone did not get the mockup: $(ls "$ST/mockups" 2>&1)"
  [ "$(pf_journal '[.state, [.issues[] | .state, .url, .attached, (.mockup | if . then .file else . end)]]')" \
    = "[\"done\",[\"filed\",\"https://github.com/o/r/issues/100101\",null,null,\"filed\",\"https://github.com/o/r/issues/100102\",true,null,\"filed\",\"https://github.com/o/r/issues/100103\",true,\"$ST/mockups/100103.html\"]]" ] \
    || fail "the journal does not hold what was filed: $(pf_journal .)"
  # Each issue's digest is the sha256 of its {title, body} as one JSON line, made here from the batch as stored, so a
  # digest the filing got wrong (the same wrong value in batch.json and the journal) fails; the batch's digest is the
  # sha256 of the frozen file, and the mockup's of the approved ui.html, in the frozen batch and the stored mockup.
  x=$(jq -c '.issues[] | {title, body}' "$T/$CASE/batch.json" | while IFS= read -r l; do p_sha256 <<<"$l"; done | jq -Rsc 'split("\n")[:-1]')
  [ "$(pf_journal '[.issues[].digest]')" = "$x" ] && [ "$(jq -c '[.issues[].digest]' "$ST/plans/$PFID/filing/batch.json")" = "$x" ] \
    && [ "$(pf_journal .batchDigest)" = "\"$(p_sha256 < "$ST/plans/$PFID/filing/batch.json")\"" ] \
    || fail "the digests are not the sha256 of each issue's {title, body} ($x): $(pf_journal .)"
  x=\"$(p_sha256 < "$T/$CASE/ui.html")\"
  [ "$(jq -c .mockup.sha256 "$ST/plans/$PFID/filing/batch.json")" = "$x" ] && [ "$(pf_journal '.issues[2].mockup.sha256')" = "$x" ] \
    || fail "the mockup's digest is not the sha256 of ui.html ($x): $(pf_journal .)"
  loop plan file "$PFID" > "$T/$CASE/out2" 2>&1 && grep -q 'is filed already; nothing filed again' "$T/$CASE/out2" && [ "$(wc -l < "$STUB/filed")" = 3 ] \
    || fail "a second plan file did not stop at the journal: $(cat "$T/$CASE/out2")"
  # Bug it catches: a journal made done before it recorded ready has none, and plan file reported each issue not held.
  pf_journal 'del(.issues[].ready)' > "$T/$CASE/j" && mv -f "$T/$CASE/j" "$ST/plans/$PFID/filing/journal.json" || fail "the journal could not be written"
  loop plan file "$PFID" > "$T/$CASE/out2" 2>&1 && grep -q 'is filed already' "$T/$CASE/out2" && ! grep -q 'not yet held' "$T/$CASE/out2" \
    || fail "a done journal with no ready field was reported as not held: $(cat "$T/$CASE/out2")"
}

# Bug it catches: a "Mockup lines:" line in a fenced block is an example (planissues' range check skips it), but the
# umbrella check refused it in @1, and the journal and plan list took a child with one for a UI child, so the filing
# stored the approved mockup for an issue that builds none of it. And (mockupLines) stage 5's Mockup control map read
# the ranges with a fence reader of its own, which missed a fence in a list item, so it showed No issue for M1-5.
t_planfencedmockup() {
  local f=$'```\nMockup lines: M3\n```\n\n## Done when' x
  pf_setup
  PFB1=${PFB1/'## Done when'/$f}
  pf_batch "${PFB2/'## Done when'/$f}" "${PFB3/'Mockup lines:'/$'- An example:\n  ```\n  Mockup lines: M9\n  ```\n\nMockup lines:'}"
  x=$(loop plan list | jq -c '[.[0].batch[] | .ui, .mockupLines]')
  [ "$x" = '[false,null,false,null,true,"Mockup lines: M1-5"]' ] \
    || fail "plan list gave a child whose only Mockup lines line is fenced as a UI child, or not the line outside the list item's fence: $x"
  # The filing stops at the label edit of #100103, before any mockup is stored.
  echo '[ "$n" != 100103 ] || { echo "gh: timed out" >&2; exit 124; }' > "$STUB/edit-cmd" # stub: an edit of #100103 that ends at its time limit
  ! loop plan file "$PFID" > "$T/$CASE/out" 2>&1 && [ "$(pf_journal '[.state, [.issues[].ui]]')" = '["stopped",[false,false,true]]' ] \
    || fail "the filing did not stop at the label edit of #100103 with a journal of UI children [false,false,true]: $(cat "$T/$CASE/out"; pf_journal .)"
  rm -f "$STUB/edit-cmd"
  # Bug it catches: a journal that older code stopped holds ui true for @2; plan file resumed from it and stored the
  # mockup for #100102, though plan list showed @2 as no UI child.
  pf_journal '.issues[1].ui = true' > "$T/$CASE/j" && mv -f "$T/$CASE/j" "$ST/plans/$PFID/filing/journal.json" || fail "the journal could not be written"
  loop plan file "$PFID" > "$T/$CASE/out" 2>&1 || fail "a batch with a fenced Mockup lines example in @1 and @2 was not filed: $(cat "$T/$CASE/out")"
  [ "$(pf_journal '[.issues[].ui]')" = '[false,false,true]' ] && [ ! -e "$ST/mockups/100102.html" ] && [ -e "$ST/mockups/100103.html" ] \
    || fail "the filing stored the mockup for a child whose only Mockup lines line is fenced: $(pf_journal .; ls "$ST/mockups")"
}

# Bug it catches: a create that timed out part way left no record of what was on GitHub, so the batch was filed
# again from @1, or its issues were reported as filed or not filed when no one knew; and the way on it named
# (planissues with the bodies left) was refused, as the plan's umbrella item is in @1's body alone. The batch has no
# mockup: its filing printed an error for the mockup file it does not have.
t_planfiletimeout() {
  pf_setup
  pf_plain
  pf_batch "$PFB2" "$PFB3N" 'del(.mockup) | .plan = "plain"'
  # stub: the second create reaches GitHub, then ends as a gh stopped at its time limit (exit 124), with no link
  echo '[ "$n" != 100102 ] || { jq -cn --argjson n "$n" '"'"'{number: $n, title: "Plan batch store", body: "", labels: []}'"'"' >> "$STUB/filed"; echo "gh: timed out" >&2; exit 124; }' > "$STUB/create-cmd"
  ! loop plan file "$PFID" > "$T/$CASE/out" 2>&1 || fail "a filing whose second create timed out did not fail: $(cat "$T/$CASE/out")"
  grep -q "@1 reconciled: https://github.com/o/r/issues/100101" "$T/$CASE/out" && grep -q '@2 ambiguous: .*"Plan batch store"' "$T/$CASE/out" \
    && grep -q '@3 not filed' "$T/$CASE/out" || fail "the stop did not report @1 reconciled, @2 ambiguous and @3 not filed: $(cat "$T/$CASE/out")"
  [ "$(pf_journal '[.state, [.issues[] | .state, .url]]')" = '["stopped",["filed","https://github.com/o/r/issues/100101","ambiguous",null,"unfiled",null]]' ] \
    || fail "the journal does not hold the stop: $(pf_journal .)"
  rm -f "$STUB/create-cmd"
  ! loop plan file "$PFID" > "$T/$CASE/out2" 2>&1 && grep -q 'nothing is filed again' "$T/$CASE/out2" \
    && [ "$(wc -l < "$STUB/filed")" = 2 ] && [ ! -e "$STUB/subs" ] || fail "a second plan file replayed the batch: $(cat "$T/$CASE/out2" "$STUB/filed")"
  # GitHub holds @2 as plan file filed it (its body with the plan's line), and #100150, an issue of o/r that is not of
  # this batch. --found took #100150 as @2 with no look at it, then held it and took its built label off.
  local pl
  pl=$(jq -r '.plan | "Plan: \(.name) \(.sha256[0:12])"' "$ST/plans/$PFID/filing/batch.json") || fail "the frozen batch names no plan"
  jq -cn --arg b "$PFB2"$'\n\n'"$pl" --arg c "$(jq -r .created "$ST/plans/$PFID/filing/journal.json")" '[{number: 100102, title: "Plan batch store", body: $b, labels: [{name: "awaiting-deploy"}], createdAt: $c},
    {number: 100150, title: "Another issue", body: "Not of this plan.", labels: [{name: "awaiting-deploy"}]}]' > "$STUB/issues.json"
  ! loop plan file "$PFID" --found https://github.com/o/r/issues/100150 > "$T/$CASE/out3" 2>&1 && grep -q '#100150 is not @2' "$T/$CASE/out3" \
    && [ "$(pf_journal '[.issues[] | .state]')" = '["filed","ambiguous","unfiled"]' ] && ! jq -e '.held | index(100150)' "$ST/control.json" > /dev/null \
    || fail "a --found link of an issue that is not @2 was taken: $(cat "$T/$CASE/out3"; pf_journal .)"
  # A link of another repository named this repository's issue of that number: it was held, its label taken off and
  # recorded as @2. Only a link of the repository gh filed @1 in (o/r, its link) is taken, though the pack remote
  # (../origin) is not o/r: the check of the pack remote refused the link GitHub gave for @2.
  ! loop plan file "$PFID" --found https://github.com/another/repo/issues/100102 > "$T/$CASE/out3" 2>&1 \
    && grep -q 'takes the link of an issue of https://github.com/o/r' "$T/$CASE/out3" \
    && [ "$(pf_journal '[.issues[] | .state]')" = '["filed","ambiguous","unfiled"]' ] && ! jq -e '.held | index(100102)' "$ST/control.json" > /dev/null \
    || fail "a --found link of another repository was taken: $(cat "$T/$CASE/out3"; pf_journal .)"
  # Bug it catches: a batch frozen before the Chain check, whose @3 reads the batch @2 writes and has no `## Chain`,
  # could not go on: the resume's planissues --filed refused the frozen bodies, which no edit of the plan reaches.
  jq '.issues[2].body |= sub("\n\n## Chain\n.*"; ""; "s")' "$ST/plans/$PFID/filing/batch.json" > "$T/$CASE/batch.json" \
    && ! grep -q '## Chain' "$T/$CASE/batch.json" && chmod u+w "$ST/plans/$PFID/filing/batch.json" \
    && cat "$T/$CASE/batch.json" > "$ST/plans/$PFID/filing/batch.json" && chmod a-w "$ST/plans/$PFID/filing/batch.json" \
    || fail "the frozen batch could not be given an @3 with no Chain section"
  # The owner found @2 on GitHub: the filing goes on with @3 alone, and files neither @1 nor @2 again.
  loop plan file "$PFID" --found https://github.com/o/r/issues/100102 > "$T/$CASE/out3" 2>&1 || fail "the filing did not go on after --found: $(cat "$T/$CASE/out3")"
  [ "$(jq -r .title "$STUB/filed" | paste -sd,)" = 'Plan stepper,Plan batch store,Start button' ] && [ "$(sort "$STUB/subs" | paste -sd,)" = '100101 100102,100101 100103' ] \
    || fail "the filing after --found filed an issue again, or did not attach each child: $(cat "$STUB/filed" "$STUB/subs" 2>&1)"
  [ "$(pf_journal '[.state, [.issues[] | .state, .url]]')" = '["done",["filed","https://github.com/o/r/issues/100101","filed","https://github.com/o/r/issues/100102","filed","https://github.com/o/r/issues/100103"]]' ] \
    || fail "the journal does not hold the filing that went on: $(pf_journal .)"
  jq -e '[100101, 100102, 100103] - .held == []' "$ST/control.json" > /dev/null || fail "the issue found by --found, or one filed after it, is not held: $(jq -c .held "$ST/control.json" 2>&1)"
  ! grep -q 'mockup.html' "$T/$CASE/out3" || fail "a batch with no mockup printed an error for its mockup file: $(cat "$T/$CASE/out3")"
}

# Bug it catches: with GH_REPO on a repository other than the pack remote, a first create with no link left --found
# checking the pack remote, so it refused the link of the repository gh filed in; and a filing resumed with GH_REPO
# unset (gh's pick now o/r) created, edited and attached in o/r, not in the journal's repository. Each command before
# the resume is given GH_REPO=x/y alone, so the case leaves the environment as it found it.
t_planfilerepo() {
  pf_setup
  pf_plain
  pf_batch "$PFB2" "$PFB3N" 'del(.mockup) | .plan = "plain"'
  : > "$STUB/repo-used"
  # stub: the first and second creates reach GitHub, then end as a gh stopped at its time limit (exit 124), with no link
  echo '[ "$n" = 100103 ] || { jq -cn --argjson n "$n" '"'"'{number: $n, title: "", body: "", labels: []}'"'"' >> "$STUB/filed"; echo "gh: timed out" >&2; exit 124; }' > "$STUB/create-cmd"
  ! GH_REPO=x/y loop plan file "$PFID" > "$T/$CASE/out" 2>&1 && [ "$(pf_journal '[.issues[] | .state]')" = '["ambiguous","unfiled","unfiled"]' ] \
    || fail "a filing whose first create timed out did not stop with @1 ambiguous: $(cat "$T/$CASE/out"; pf_journal .)"
  # GitHub holds @1 and @2 as plan file filed them, opened after its journal was made, as --found checks each link
  # against its issue; and #100090, the umbrella of an earlier filing of this plan in x/y (its journal since removed):
  # the same title and body, opened an hour before this filing began.
  local pl
  pl=$(jq -r '.plan | "Plan: \(.name) \(.sha256[0:12])"' "$ST/plans/$PFID/filing/batch.json") || fail "the frozen batch names no plan"
  jq -cn --arg b1 "$PFB1"$'\n\n'"$pl" --arg b2 "$PFB2"$'\n\n'"$pl" --arg c "$(jq -r .created "$ST/plans/$PFID/filing/journal.json")" '[{number: 100101, title: "Plan stepper", body: $b1, labels: [], createdAt: $c},
    {number: 100102, title: "Plan batch store", body: $b2, labels: [], createdAt: $c},
    {number: 100090, title: "Plan stepper", body: $b1, labels: [], createdAt: ($c | fromdateiso8601 - 3600 | todate)}]' > "$STUB/issues.json"
  # Bug it catches: --found took the earlier filing's umbrella as @1, as its title and body are the same, then held it.
  ! GH_REPO=x/y loop plan file "$PFID" --found https://github.com/x/y/issues/100090 > "$T/$CASE/out2" 2>&1 && grep -q '#100090 is not @1: it was opened at .*, before this filing began' "$T/$CASE/out2" \
    && [ "$(pf_journal '[.issues[] | .state]')" = '["ambiguous","unfiled","unfiled"]' ] && ! jq -e '.held | index(100090)' "$ST/control.json" > /dev/null 2>&1 \
    || fail "--found took an issue of an earlier filing, opened before this one began, as @1: $(cat "$T/$CASE/out2"; pf_journal .)"
  # Plan 0123456789ac has the same plan artifact and umbrella but other children. Its filing in x/y began 30 seconds
  # after this journal was made, and its create of the umbrella timed out with no link (ambiguous). Plan 0123456789ad
  # froze another umbrella title, filed in x/y and recorded its umbrella as #100096, since renamed on GitHub to ours.
  # Each journal holds the batchDigest of its own frozen batch, as a real one does: with ours copied, a check that
  # tells the plans' issues apart by equal batchDigest alone refused #100095 here, and took it with real journals.
  local o=$ST/plans/0123456789ac/filing p=$ST/plans/0123456789ad/filing
  mkdir -p "$o" "$p" \
    && jq -c '.issues |= map(if .at > 1 then .title += " (other)" | .body += "\nOther child." else . end)' "$ST/plans/$PFID/filing/batch.json" > "$o/batch.json" \
    && pf_journal '.state = "stopped" | .created = (.created | fromdateiso8601 + 30 | todate) | .issues |= map(.state = (if .at == 1 then "ambiguous" else "unfiled" end))
      | .batchDigest = "'"$(p_sha256 < "$o/batch.json")"'"' > "$o/journal.json" \
    && jq -c '.issues[0].title = "Plan stepper draft"' "$ST/plans/$PFID/filing/batch.json" > "$p/batch.json" \
    && pf_journal '.state = "done" | .issues |= map(. + {state: "filed", number: (.at + 100095), url: "https://github.com/x/y/issues/\(.at + 100095)"})
      | .batchDigest = "'"$(p_sha256 < "$p/batch.json")"'"' > "$p/journal.json" \
    && jq -c '(.[0].createdAt | fromdateiso8601) as $c | . + [.[0] + {number: 100095, createdAt: ($c + 60 | todate)}, .[0] + {number: 100096, createdAt: ($c + 10 | todate)}]' "$STUB/issues.json" > "$T/$CASE/i" \
    && mv -f "$T/$CASE/i" "$STUB/issues.json" || fail "the other plans' filings could not be written"
  # Bug it catches (the issue's proof): #100095, the same umbrella text opened after plan 0123456789ac's filing began,
  # may be that filing's umbrella: --found took it as @1, then held it and took its built label off.
  ! GH_REPO=x/y loop plan file "$PFID" --found https://github.com/x/y/issues/100095 > "$T/$CASE/out2" 2>&1 && grep -q '#100095 may be an issue of plan 0123456789ac' "$T/$CASE/out2" \
    && [ "$(pf_journal '[.issues[] | .state]')" = '["ambiguous","unfiled","unfiled"]' ] && ! jq -e '.held | index(100095)' "$ST/control.json" > /dev/null 2>&1 \
    || fail "--found took as @1 an umbrella that another plan's ambiguous filing may own: $(cat "$T/$CASE/out2"; pf_journal .)"
  # Bug it catches: plan 0123456789ad records #100096 (opened before plan 0123456789ac's filing began) as its own, but
  # its frozen title is not ours. Moving it to Trash must not free its number for --found.
  printf '{"id":"0123456789ad","state":"done","planRev":1}\n' > "${p%/filing}/plan.json"
  loop plan delete 0123456789ad --rev 1 || fail "could not trash the filed plan"
  ! GH_REPO=x/y loop plan file "$PFID" --found https://github.com/x/y/issues/100096 > "$T/$CASE/out2" 2>&1 && grep -q '#100096 may be an issue of plan 0123456789ad' "$T/$CASE/out2" \
    && [ "$(pf_journal '[.issues[] | .state]')" = '["ambiguous","unfiled","unfiled"]' ] && ! jq -e '.held | index(100096)' "$ST/control.json" > /dev/null 2>&1 \
    || fail "--found took as @1 an issue another plan's filing records as its own: $(cat "$T/$CASE/out2"; pf_journal .)"
  # Bug it catches (the issue's proof): plan 0123456789ae froze another umbrella title and the same body. Its filing in
  # x/y began 5 seconds after this journal was made, and its create of the umbrella timed out with no link. #100089,
  # opened 20 seconds after this journal (before plan 0123456789ac's filing began), may be that umbrella, renamed on
  # GitHub to ours (its renamed event says so): it has no recorded number and its frozen title is not ours, so --found
  # took it as @1. Its first title, read from that event, is not ours, so it is refused.
  local e=$ST/plans/0123456789ae/filing
  mkdir -p "$e" && jq -c '.issues[0].title = "Plan stepper draft"' "$ST/plans/$PFID/filing/batch.json" > "$e/batch.json" \
    && pf_journal '.state = "stopped" | .created = (.created | fromdateiso8601 + 5 | todate) | .issues |= map(.state = (if .at == 1 then "ambiguous" else "unfiled" end))
      | .batchDigest = "'"$(p_sha256 < "$e/batch.json")"'"' > "$e/journal.json" \
    && jq -c '(.[0].createdAt | fromdateiso8601) as $c | . + [.[0] + {number: 100089, createdAt: ($c + 20 | todate), renames: [{from: "Plan stepper draft", to: .[0].title}]}]' "$STUB/issues.json" > "$T/$CASE/i" \
    && mv -f "$T/$CASE/i" "$STUB/issues.json" || fail "plan 0123456789ae's filing could not be written"
  ! GH_REPO=x/y loop plan file "$PFID" --found https://github.com/x/y/issues/100089 > "$T/$CASE/out2" 2>&1 && grep -q '#100089 is not @1: it was opened as "Plan stepper draft"' "$T/$CASE/out2" \
    && [ "$(pf_journal '[.issues[] | .state]')" = '["ambiguous","unfiled","unfiled"]' ] && ! jq -e '.held | index(100089)' "$ST/control.json" > /dev/null 2>&1 \
    || fail "--found took as @1 a renamed umbrella that another plan's ambiguous filing may own: $(cat "$T/$CASE/out2"; pf_journal .)"
  # Bug it catches: #100101 was opened before plan 0123456789ac's filing began, so it is none of its issues, but its
  # ambiguous umbrella of the same text refused #100101 too, and neither plan could be settled first.
  ! GH_REPO=x/y loop plan file "$PFID" --found https://github.com/x/y/issues/100101 > "$T/$CASE/out2" 2>&1 \
    && [ "$(pf_journal '[.issues[] | .state, .url]')" = '["filed","https://github.com/x/y/issues/100101","ambiguous",null,"unfiled",null]' ] \
    || fail "--found refused the link of the repository gh filed @1 in (x/y, its GH_REPO), or did not stop at @2: $(cat "$T/$CASE/out2"; pf_journal .)"
  # GH_REPO is unset now, so gh's own pick is o/r: the filing goes on in x/y, the repository of its journal.
  rm -f "$STUB/create-cmd"
  loop plan file "$PFID" --found https://github.com/x/y/issues/100102 > "$T/$CASE/out3" 2>&1 || fail "the filing did not go on after --found: $(cat "$T/$CASE/out3")"
  [ "$(pf_journal '[.state, [.issues[] | .url]]')" = '["done",["https://github.com/x/y/issues/100101","https://github.com/x/y/issues/100102","https://github.com/x/y/issues/100103"]]' ] \
    && [ "$(grep -c '^x/y issue create' "$STUB/repo-used")" = 3 ] && [ "$(grep -c '^x/y issue edit' "$STUB/repo-used")" -ge 3 ] \
    && grep -q '^x/y api' "$STUB/repo-used" && ! grep -qv '^x/y ' "$STUB/repo-used" \
    || fail "the resumed filing wrote to a repository other than its journal's (x/y): $(cat "$STUB/repo-used"; pf_journal .)"
}

# Bug it catches: two plans of the same plan artifact both stopped with their umbrella ambiguous, and GitHub holds two
# umbrellas of that text, each opened after both journals were made (one in the same second as the other plan's).
# --found refused each plan's link, as the other plan's ambiguous umbrella might be it, though one is left for it:
# neither plan could be settled first.
t_planfoundtwins() {
  pf_setup
  pf_plain
  pf_batch "$PFB2" "$PFB3N" 'del(.mockup) | .plan = "plain"'
  echo x/y > "$STUB/default-repo"
  # stub: each create reaches GitHub, then ends as a gh stopped at its time limit (exit 124), with no link
  echo 'jq -cn --argjson n "$n" '"'"'{number: $n, title: "", body: "", labels: []}'"'"' >> "$STUB/filed"; echo "gh: timed out" >&2; exit 124' > "$STUB/create-cmd"
  ! loop plan file "$PFID" > "$T/$CASE/out" 2>&1 && [ "$(pf_journal '[.issues[] | .state]')" = '["ambiguous","unfiled","unfiled"]' ] \
    || fail "a filing whose first create timed out did not stop with @1 ambiguous: $(cat "$T/$CASE/out"; pf_journal .)"
  # Plan 0123456789ac: the same batch, its filing begun 30 seconds after ours, its umbrella ambiguous too. #100080, an
  # older umbrella of the same text, opened before both filings began, counts for neither; its renames are no list,
  # so the stub's read of its title history fails, as one over GitHub's rate limit does. Bug it catches: that read was
  # made anyway, and its failure refused #100095.
  local o=$ST/plans/0123456789ac/filing pl c
  mkdir -p "$o" && cp "$ST/plans/$PFID/filing/batch.json" "$o/batch.json" \
    && pf_journal '.state = "stopped" | .created = (.created | fromdateiso8601 + 30 | todate)' > "$o/journal.json" \
    && pl=$(jq -r '.plan | "Plan: \(.name) \(.sha256[0:12])"' "$o/batch.json") && c=$(jq -r .created "$ST/plans/$PFID/filing/journal.json") \
    && jq -cn --arg b "$PFB1"$'\n\n'"$pl" --arg c "$c" '[{number: 100095, title: "Plan stepper", body: $b, labels: [], createdAt: ($c | fromdateiso8601 + 30 | todate)},
      {number: 100097, title: "Plan stepper", body: $b, labels: [], createdAt: ($c | fromdateiso8601 + 70 | todate), renames: [{from: "Plan stepper draft", to: "Plan stepper"}]},
      {number: 100080, title: "Plan stepper", body: $b, labels: [], createdAt: ($c | fromdateiso8601 - 3600 | todate), renames: 1}]' > "$STUB/issues.json" \
    || fail "the other plan's filing could not be written"
  # Bug it catches: #100097, opened as "Plan stepper draft" and renamed to ours, is another filing's issue, not one left
  # for plan 0123456789ac, but --found counted it as that spare and took #100095.
  ! loop plan file "$PFID" --found https://github.com/x/y/issues/100095 > "$T/$CASE/out2" 2>&1 && grep -q '#100095 may be an issue of plan 0123456789ac' "$T/$CASE/out2" \
    && [ "$(pf_journal '[.issues[] | .state]')" = '["ambiguous","unfiled","unfiled"]' ] || fail "--found counted a spare renamed to our title: $(cat "$T/$CASE/out2"; pf_journal .)"
  # #100097 opened with our title: it is the spare, so #100095 is taken.
  jq -c 'map(if .number == 100097 then del(.renames) else . end)' "$STUB/issues.json" > "$T/$CASE/i" && mv -f "$T/$CASE/i" "$STUB/issues.json" || fail "the spare could not be written"
  ! loop plan file "$PFID" --found https://github.com/x/y/issues/100095 > "$T/$CASE/out2" 2>&1 \
    && [ "$(pf_journal '[.issues[] | .state, .number]')" = '["filed",100095,"ambiguous",null,"unfiled",null]' ] \
    || fail "--found refused an umbrella though GitHub holds another for the other plan's ambiguous one, or did not stop at @2: $(cat "$T/$CASE/out2"; pf_journal .)"
}

# Bug it catches: a journal made before its repo was recorded, stopped in x/y with @1 ambiguous (no link filed),
# records no repository. Another batch of the plan filed in o/r has the same umbrella, and kept its built label when
# heldissues() failed to take it off (it warns and goes on). --found took that umbrella's link as @1, recorded o/r and
# filed the rest of the x/y filing there. GitHub cannot tell the two umbrellas apart, so --found must refuse.
t_planfileoldrepo() {
  pf_setup
  pf_plain
  pf_batch "$PFB2" "$PFB3N" 'del(.mockup) | .plan = "plain"'
  echo x/y > "$STUB/default-repo"
  # stub: the first create reaches GitHub, then ends as a gh stopped at its time limit (exit 124), with no link
  echo '[ "$n" != 100101 ] || { jq -cn --argjson n "$n" '"'"'{number: $n, title: "", body: "", labels: []}'"'"' >> "$STUB/filed"; echo "gh: timed out" >&2; exit 124; }' > "$STUB/create-cmd"
  ! loop plan file "$PFID" > "$T/$CASE/out" 2>&1 && [ "$(pf_journal '[.issues[] | .state]')" = '["ambiguous","unfiled","unfiled"]' ] \
    || fail "a filing whose first create timed out did not stop with @1 ambiguous: $(cat "$T/$CASE/out"; pf_journal .)"
  # The journal as one made before the upgrade (no repo); gh's default is now o/r.
  jq -c 'del(.repo)' "$ST/plans/$PFID/filing/journal.json" > "$T/$CASE/j" && mv -f "$T/$CASE/j" "$ST/plans/$PFID/filing/journal.json"
  rm -f "$STUB/create-cmd" "$STUB/default-repo"
  cp "$ST/plans/$PFID/filing/journal.json" "$T/$CASE/j0"
  : > "$STUB/repo-used"
  # #100101 of o/r: the other batch's umbrella, @1's title, its body with the plan line, and the built label still on.
  local pl
  pl=$(jq -r '.plan | "Plan: \(.name) \(.sha256[0:12])"' "$ST/plans/$PFID/filing/batch.json") || fail "the frozen batch names no plan"
  jq -cn --arg b "$PFB1"$'\n\n'"$pl" '[{number: 100101, title: "Plan stepper", body: $b, labels: [{name: "awaiting-deploy"}]}]' > "$STUB/issues.json"
  # The refusal tells the owner to remove the journal and file again only when @1 is in no repository: told so for a
  # wrong link, the owner files a second umbrella beside the one GitHub has. Bug: the case read only two strings that
  # such advice holds too.
  ! loop plan file "$PFID" --found https://github.com/o/r/issues/100101 > "$T/$CASE/out2" 2>&1 \
    && grep -q 'records no repository' "$T/$CASE/out2" && grep -q 'planissues .*--filed' "$T/$CASE/out2" \
    && [ "$(grep -o 'remove ' "$T/$CASE/out2" | wc -l)" = 1 ] && grep -q 'Only if @1 is in no repository, remove [^ ]*/journal\.json and run plan file' "$T/$CASE/out2" \
    || fail "--found took a link for a journal that records no repository, or its refusal says to remove the journal for another case: $(cat "$T/$CASE/out2"; pf_journal .)"
  cmp -s "$T/$CASE/j0" "$ST/plans/$PFID/filing/journal.json" && [ ! -s "$STUB/repo-used" ] \
    || fail "the refused --found changed the journal or wrote to GitHub: $(cat "$STUB/repo-used"; pf_journal .)"
  # Bug it catches: plan file with no flag told the owner to run --found, which refuses each link of this journal.
  ! loop plan file "$PFID" > "$T/$CASE/out3" 2>&1 && grep -q 'records no repository' "$T/$CASE/out3" && ! grep -q -- '--found <its link>' "$T/$CASE/out3" \
    || fail "the stopped filing of a journal with no repository advised --found: $(cat "$T/$CASE/out3")"
}

# Bug it catches: the same refusal for a batch with a mockup advised `planissues ... --filed <its number>` with no
# `--mockup`, so the owner who followed it was refused (exit 2: a body has `Mockup lines:` and no --mockup was given)
# and the rest of the plan was not filed. The case runs the advised command, as the owner would.
t_planfileoldrepomockup() {
  local a w
  pf_setup
  # stub: the first create reaches GitHub, then ends as a gh stopped at its time limit (exit 124), with no link
  echo '[ "$n" != 100101 ] || { jq -cn --argjson n "$n" '"'"'{number: $n, title: "", body: "", labels: []}'"'"' >> "$STUB/filed"; echo "gh: timed out" >&2; exit 124; }' > "$STUB/create-cmd"
  ! loop plan file "$PFID" > "$T/$CASE/out" 2>&1 && [ "$(pf_journal '[.issues[] | .state]')" = '["ambiguous","unfiled","unfiled"]' ] \
    || fail "a filing whose first create timed out did not stop with @1 ambiguous: $(cat "$T/$CASE/out"; pf_journal .)"
  jq -c 'del(.repo)' "$ST/plans/$PFID/filing/journal.json" > "$T/$CASE/j" && mv -f "$T/$CASE/j" "$ST/plans/$PFID/filing/journal.json"
  rm -f "$STUB/create-cmd"
  ! loop plan file "$PFID" --found https://github.com/o/r/issues/100101 > "$T/$CASE/out2" 2>&1 \
    && a=$(sed -n 's/.* with GH_REPO=<its repository> conveyor\.sh \(planissues .*\) and each title and body of .*/\1/p' "$T/$CASE/out2") && [ -n "$a" ] \
    || fail "--found gave no planissues advice for a journal that records no repository: $(cat "$T/$CASE/out2")"
  read -ra w <<<"${a/<its number>/100101}"
  mapfile -d '' -O "${#w[@]}" w < <(jq -j '.issues[] | .title, "\u0000", .body, "\u0000"' "$ST/plans/$PFID/filing/batch.json")
  : > "$STUB/filed"
  loop "${w[@]}" > "$T/$CASE/out3" 2>&1 && [ "$(jq -r .title "$STUB/filed" | paste -sd,)" = 'Plan batch store,Start button' ] \
    || fail "the advised command ($a) did not file the rest of a batch with a mockup: $(cat "$T/$CASE/out3" "$STUB/filed")"
}
# Bug it catches: plan list gave the Board's stage 5 (parts/plan-file.js) no batch or no filing journal, so it showed no
# issue body and no record of a filing that stopped part way; a batch the filing refuses (a second JSON value) given as
# the first value alone, or as no batch, so the Board turned its preflight off; once a filing froze its batch, the
# decision batch stored after it, not the one filed; a body without what `plan file` adds (the plan's line, `@1` of a
# `Depends on:` line as the number @1 was filed as); a visible change the Board read with a parser of its own, which
# missed a heading with a colon and an approval line; a long batch that made the whole list fail; a Benefit approval
# line in a code fence read as a yes; or a filing whose command ended given as one that runs.
t_planlistfiling() {
  local x b2 b3 pl j
  pf_setup
  pf_plain
  j=$ST/plans/$PFID/filing/journal.json
  pl="Plan: plain $(p_sha256 < "$T/$CASE/plain.md" | cut -c1-12)"
  b2=$PFB2$'\n\n## What customers or staff will see:\nThe list shows the batch.\nVisible change approved: as shown'
  b3=$PFB3N$'\n\nDepends on: @1'
  pf_batch "$PFB2" "$b3" 'del(.mockup) | .plan = "plain" | ., {}'
  x=$(loop plan list | jq -c '.[0].batch')
  [ "$x" = '"refused"' ] || fail "plan list did not give a batch with a second JSON value as refused: $x"
  # A body of 140,000 characters, over Linux's limit for one argument (128 KiB), so a list that passes the batch to jq as
  # an argument fails; and a `Benefit: Not measured.` whose only approval line is an example in a code fence, which the
  # pick does not read as a yes (lib/benefit.sh), so the issue is held.
  printf -v x '%*s' 140000 ''
  pf_batch "$PFB2"$'\n\n'"${x// /x}" $'## Cause\nNo start.\n\nBenefit: Not measured.\n\n```\nBenefit approved: Example\n```\n\n## Done when\n- The button shows.' 'del(.mockup) | .plan = "plain"'
  x=$(loop plan list | jq -c '.[0].batch | [(.[1].body | length > 140000), .[2].benefit]')
  [ "$x" = '[true,"hold"]' ] || fail "plan list did not give a batch with a long body, and a fenced approval line as no yes: $x"
  pf_batch "$b2" "$b3" 'del(.mockup) | .plan = "plain"'
  x=$(loop plan list | jq -c --arg b "$b2" --arg b3 "$b3" --arg pl "$pl" '.[0] | [[.batch[] | .at, .title], .batch[1].body == $b + "\n\n" + $pl,
    .batch[2].body == $b3 + "\n\n" + $pl, [.batch[1] | .seen, .section, .approved, .ui, .benefit], .filing]')
  [ "$x" = '[[1,"Plan stepper",2,"Plan batch store",3,"Start button"],true,true,["change","The list shows the batch.",true,false,"ok"],null]' ] \
    || fail "plan list did not give the batch in order with its bodies as filed, the engine's reading of each, and no filing: $x"
  pf_batch "$PFB2" "$b3" 'del(.mockup) | .plan = "plain"'
  # stub: the second create ends as a gh stopped at its time limit (exit 124), with no link
  echo '[ "$n" != 100102 ] || { echo "gh: timed out" >&2; exit 124; }' > "$STUB/create-cmd"
  ! loop plan file "$PFID" > "$T/$CASE/out" 2>&1 || fail "a filing whose second create timed out did not fail: $(cat "$T/$CASE/out")"
  pf_batch "$PFB2" "$PFB3"
  x=$(loop plan list | jq -c --arg b "${b3/@1/#100101}"$'\n\n'"$pl" '.[0] | [.batch[2].body == $b, .filing.state, .filing.running, [.filing.issues[] | .state, .number, .ready, .mockup]]')
  [ "$x" = '[true,"stopped",false,["filed",100101,false,false,"ambiguous",null,false,false,"unfiled",null,false,false]]' ] \
    || fail "plan list did not give the frozen batch as filed and the stopped filing's journal: $x"
  # The journal of a filing whose command is this shell, then of one whose command ended (its start time not this one's).
  jq -c --argjson p "$$" --arg ps "$(LC_ALL=C ps -o lstart= -p $$ | sed 's/^ *//; s/ *$//')" '. + {state: "filing", pid: $p, pstart: $ps}' "$j" > "$j.new" && mv -f "$j.new" "$j"
  x=$(loop plan list | jq -c '.[0].filing.running')
  [ "$x" = true ] || fail "plan list did not give a filing whose command runs as running: $x"
  jq -c '.pstart = "Thu Jan  1 00:00:00 1970"' "$j" > "$j.new" && mv -f "$j.new" "$j"
  x=$(loop plan list | jq -c '.[0].filing | [.state, .running]')
  [ "$x" = '["filing",false]' ] || fail "plan list gave a filing whose command ended as running: $x"
}

# Bug it catches: a reviewed plan whose batch needs no mockup (no "mockup", no "Mockup lines:" line), which the
# preflight takes, was saved with no mockup, so the Board's stage 5 never opened; and a body whose last section is
# `## What customers or staff will see` with `Nothing visible changes.` was read as a visible change to approve, as the
# plan's line that plan file adds after it was read as its wording.
t_planbatchnomockup() {
  local x
  pf_setup
  pf_plain
  rm -rf "$ST/plans/$PFID/artifacts/mockup"
  pf_batch "$PFB2"$'\n\n## What customers or staff will see\nNothing visible changes.' "$PFB3N" 'del(.mockup) | .plan = "plain"'
  x=$(loop plan list | jq -c '.[0] | [.saved.mockup, .saved.review, .batch[1].seen, .batch[1].section]')
  [ "$x" = '[true,true,"nothing","Nothing visible changes."]' ] \
    || fail "plan list did not save a batch with no mockup as needing none, or read the plan's line as visible wording: $x"
  # A batch with a "Mockup lines:" line needs a mockup: the plan has none, so its Mockup lab is not done.
  pf_batch "$PFB2" "$PFB3" 'del(.mockup) | .plan = "plain"'
  x=$(loop plan list | jq -c '.[0].saved.mockup')
  [ "$x" = false ] || fail "plan list saved a mockup for a batch with a Mockup lines line and no mockup: $x"
  # Bug it catches: a fenced "Mockup lines:" example was read as a range, so such a batch was not saved as needing none.
  pf_batch "$PFB2"$'\n\n```\nMockup lines: M3\n```' "$PFB3N" 'del(.mockup) | .plan = "plain"'
  x=$(loop plan list | jq -c '.[0].saved.mockup')
  [ "$x" = true ] || fail "plan list did not save a batch whose only Mockup lines line is fenced as needing no mockup: $x"
}

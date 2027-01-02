#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: what the card reviewer is told.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/agy.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judge.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/judgeminor.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/prereview.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/review.sh"

# Declining the only finding used to block immediately without asking again for the missing hold.
t_dwpromoted() {
  ckpt after_build
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in "$PREREVIEW"'issue="{\"body\":\"Done when: Link the page\"}"
    REVIEW_PAUSE=0 vmode="" rv=$REVIEW pretold="" fixtree="" rounds=0
    pretest() { :; }; prereview() { go=""; }; began() { :; }; warmon() { :; }; warmoff() { :; }
    review() {
      echo try >> "$o"; : > "$1.events"
      printf "[P2] a.sh:1 D1 does not hold: link missing\nUSER-VISIBLE: no\nVERDICT: NO-GO\n" > "$1.review"
      echo "{}"
    }
    judgeon() { echo "[]"; }
    judgecall() { echo "F1 DECLINE: other: the page is linked" > "$1.judge"; echo "{}"; }
    reviewlines() { jq -r .firstTry.reason <<<"$4" >> "$o"; }
    cardreview'
  allset
  [ "$RC" = 0 ] && [ "$(grep -cx try "$T/$CASE/order")" = 2 ] \
    && [ "$(grep -cF "missing DONE-WHEN: D1 holds" "$T/$CASE/order")" = 2 ] && grep -q "^block:" "$T/$CASE/order" \
    || fail "expected one retry and a block naming D1 after two declines (exit $RC): $(cat "$T/$CASE/order" "$T/$CASE/run.out")"
}
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Status prose used to invent a P1 and overturn GO. A severity tag must still hold the review.
t_reviewstatus() {
  setup '[]'
  fx_in '
    file=$ST/review
    for line in "" "[P2] f:1 wrong value" "STATUS: [P2] f:1 wrong value"; do
      printf "%s\n" "Status: I read the diff." "${line:-STATUS: Review complete.}" "VERDICT: GO" > "$file"
      verdict "$file"
      counts "$file"
      findings "$file" | jq -r ".line"
    done'
  [ "$(cat "$T/$CASE/run.out")" = 'GO
{"P0":0,"P1":0,"P2":0,"P3":0}
NO-GO
{"P0":0,"P1":0,"P2":1,"P3":0}
[P2] f:1 wrong value
NO-GO
{"P0":0,"P1":0,"P2":1,"P3":0}
STATUS: [P2] f:1 wrong value' ] || fail "wrong verdict, counts or findings after Status: $(cat "$T/$CASE/run.out")"
}

# Bugs: the reviewer is not told what P0, P1, P2 and P3 mean (with no P3, it never reports a minor finding), so the same finding changes level between rounds; one
# mistake in several places becomes several findings; a review says only that tests were not run; the card rules'
# reply lines read as instructions to the reviewer; the lines about user-visible changes and the approved scope
# changed while the rest was rewritten; the reviewer is not told that a test that only finds text in a source file,
# where the function it is for could be run, is a finding (the change below adds one, and its review must be told);
# the reviewer is not told that a builder's `Assumed:` line the issue does not support is a finding, so a silent
# guess named on that line passes the review; the reviewer is not told that a file packed to fit its size limit
# (joined lines, cut comments) breaks the card rule on file size, so such a change passes the review.
t_reviewprompt() {
  setup "[$(issue 7 2026-01-01)]"
  G=$STUB sandboxstubs
  sed -i 's|^cat > /dev/null; echo x|cat > "$STUB/asked"; echo x|' "$STUB/codex"
  # The build adds a runnable function and a test that only greps its source.
  printf '%s\n' 'printf "%s\n" "double() { echo \$((\$1 * 2)); }" > f.sh; printf "%s\n" "grep -q \"1 \\* 2\" f.sh" > f.test.sh' > "$STUB/build"
  # loop: the review brief is built inside the run from the card's staged change and the pack's rules; only a real run shows the brief a card's review gets.
  echo "$GO" > "$STUB/review.1"; loop run >/dev/null || fail "run exited non-zero"
  [ "$(git -C "$R" show HEAD:f.test.sh 2>/dev/null)" = 'grep -q "1 \* 2" f.sh' ] || fail "the reviewed change does not hold the source-text-only test"
  local a=$STUB/asked l sq rs
  [ -s "$a" ] || fail "the reviewer was asked nothing"
  for l in '- P0: the change breaks main, loses data or opens a security hole.' \
    '- P1: the change does not do what the issue asks, breaks behavior the project uses today, or copies an existing helper, parser, formatter or fact in place of using it.' \
    '- P2: a real defect with a limited effect.' \
    '- P3: a real but minor defect with no wrong result that users or the next card meet (for example a misleading'; do
    grep -qxF -- "$l" "$a" || fail "the review prompt does not define the level: $l"
  done
  # The sentences wrap across lines; read the prompt as one line.
  tr '\n' ' ' < "$a" > "$a.flat"
  for l in 'One mistake is one finding: name the other places in the same finding.' \
    'Do not write that tests or builds were not run.' \
    "The card rules, under \`# Rules\` above when a card has them, are the builder's standard: hold the change to them. Their lines about how to write a reply are for the builder only." \
    'Each proof ends with `At <file:line>: ` and the text of that line in backticks: the one line of the worktree that makes the proof true.' \
    '- Fallbacks: a change that adds a fallback which hides a failure is a P1 finding' \
    'Name the failure that it hides and the input that causes it.' \
    'Fifteen checks hold on every review:' '- An `Assumed:` line the issue does not support is a finding.' \
    '- A change that makes a file fit its size limit by joined lines or cut comments breaks the card rule on file size.'; do
    grep -qF -- "$l" "$a.flat" || fail "the review prompt lacks: $l"
  done
  # Bug (#2092): the review read the issue's claims before the diff and had no check for five silent defects: an
  # unchanged value of a fixed set that now gets a wrong result, a handle used after a call that can make it invalid,
  # a rule that deleted code kept and nothing keeps now, a sibling place that does not use the new helper, and a test
  # that passes on the fallback value, a mock or a fresh schema only.
  # Bug: `tr ... | grep -q` failed by chance under pipefail: grep ends at its first match and the writer gets a broken
  # pipe. The text goes to a variable first, so no writer is left to fail.
  sq=$(tr -s ' ' < "$a.flat")
  for l in '- behavior: wrong results, edge cases, failure paths and callers the change breaks. Trace each changed branch in the diff before you read what the issue says the change does.' \
    '- a change to some values of a fixed set (a status, an enum, a flag) where an unchanged value now gets a wrong result is a finding.' \
    '- an id or handle the code held, used again after a call that can make it invalid, is a finding.' \
    '- code the change deletes or replaces that kept a rule (an invariant), with no new code that keeps it and no issue line that drops it, is a finding.' \
    '- a sibling place that does the same job and does not use the new helper or rule the change adds, when you can show the gap, is a finding.' \
    '- a test whose assertion passes on the fallback value, checks only a mock, or tests a migration only on a fresh schema, is a finding in core and risk.'; do
    grep -qF -- "$l" <<<"$sq" || fail "the review prompt lacks: $l"
  done
  # A bullet can wrap onto indented lines: read it with runs of spaces made one.
  l='- a test that only finds text in a source file (a regex match on a file it reads, a `grep -q` on a script), where the behavior could be run, is a finding in core and risk: it passes when nothing uses that text. One whose one-line comment says no behavior can be run (a stylesheet rule in a test with no layout) is not.'
  grep -qF -- "$l" <<<"$sq" || fail "the review prompt lacks: $l"
  # Bug (#1953): the review was not told to look for an existing test a card deleted, skipped or weakened to pass.
  # A Delete it or Fix hollow cases issue asks for a test to go or to be fixed in place, and a change that removes or
  # redesigns a behavior deletes or updates its obsolete tests: neither is a finding.
  l='- An existing test that the change deletes, skips or weakens so that a bug passes is a finding. A test the change deletes or updates because the change removes or redesigns the behavior it protected, or because the issue asks for that test to change or go, is not.'
  grep -qF -- "$l" <<<"$sq" || fail "the review prompt lacks: $l"
  # Bug (#1964, #3659): the review was not told to look for a copy of a helper the project already has, and later rated
  # all copies P2 (letting cold or listable paths land duplicates without fixing them) while [cleanup] conflicted.
  l='- Search the repo for existing equivalents before approving new helpers. A change that writes its own copy of a helper, parser, formatter or fact the project already has, in place of using it, is a P1 harm finding (a style-only copy is a P2 harm finding) that names the canonical file and line and proves it serves the same contract (a thin wrapper that delegates to the canonical implementation is valid).'
  grep -qF -- "$l" <<<"$sq" || fail "the review prompt lacks: $l"
  l='A finding whose fix changes no behavior (a comment, dead code, or a redundant check, never a copy of an existing helper, parser, formatter, style or fact) has the mark `[cleanup]`'
  grep -qF -- "$l" <<<"$sq" || fail "the review prompt lacks reconciled [cleanup] rule: $l"
  ! grep -qF 'as its own finding' "$a.flat" || fail "the review prompt still asks for each place of one mistake as its own finding"
  # The card rules the reviewer is handed come after that introduction.
  grep -qx '# Rules' "$a" || fail "the reviewer was not handed the card rules"
  # Bug (#779): the reviewer is not told that a test checks its behavior directly, and that a proxy check with no
  # comment saying why is a P3 finding, or (#2069) a P2 one when it breaks a Keep tests fast rule, such as a `sleep` poll
  # where a barrier exists. This reads the prompt of the case's one `loop run`, not the rules file: only the
  # prompt the loop hands the reviewer shows the rule reaches the review (the file alone could be left out of it).
  # The section goes to a variable first: a `sed | grep -q` pipe failed by chance under pipefail (a broken pipe).
  rs=$(sed -n '/^# Rules$/,/^# Issue #7:/p' "$a")
  grep -qF 'checks the behavior it protects directly. A test that runs other test files or the suite runner, runs the real loop, or polls a real process until a condition holds says why in a comment beside it: what a direct check cannot show. A reviewer flags one with no such comment as P3, or as P2 when it breaks a Keep tests fast rule below.' <<<"$rs" \
    || fail "the reviewer's card rules lack the direct-check rule"
  # The user-visible and approved-scope lines, word for word as they were (owner and product paths filled in), with
  # the ROLLOUT line between NEW CARD and them.
  cat > "$a.want" <<'EOF'
A problem outside the issue is one line `NEW CARD: what` and never holds the verdict. A step an operator must take,
in order, for the change to work once deployed (a migration before the deploy, a new environment value, a flag) is
no defect: write it as one line `ROLLOUT: <the action> | <what fails without it> | <file:line>`. It never holds the
verdict, and a defect is always a finding, never a ROLLOUT line. Start the review without a `Status:` line or
any other preamble. Write only the specified lines. Second to last line, exactly: `USER-VISIBLE: no`, or
`USER-VISIBLE: yes: <one sentence: what a customer or staff member would see or do differently>`. Answer it from
the change itself, whatever the issue says. A line in the issue starting `Visible change approved:` is the
owner's yes to such a change: the answer is still yes, and a condition in that line that the change does not meet
is a finding. A missing approval line is not a finding: report a visible change on the USER-VISIBLE line only.
Answer the same whatever the change touches: only a change to product code (src/, shared/, lambdas/, infra/, web/, ml/, tests aside)
waits for that yes, but every review gives the line.
Approve before build. A product issue may hold a section headed `## What customers or staff
will see`: the screen, message or document, what it shows today and what it will show; or the one line `Nothing
visible changes.` An issue whose section names a change and has no `Visible change approved:` line is not picked: it
waits in "Needs you" to be approved before the build. Once approved, the build is held to that section, no more and
no less: for a card that touches product code, the reviewer answers on the USER-VISIBLE line whether what the change
shows matches it. A match lands with no second ask; any difference (more, less or other, wording included) stops the
card with its patch kept, and the ask names the difference only. An issue with no section, or whose section says
nothing visible changes, stops after review for Dana's yes when its change is visible, as before.
Last line, exactly: `VERDICT: GO` or `VERDICT: NO-GO`.
EOF
  grep -qF -- "$(tr '\n' ' ' < "$a.want")" "$a.flat" || fail "the review prompt's user-visible and approved-scope lines changed: $(diff <(sed -n '/^A problem outside the issue/,/^Last line, exactly/p' "$a") "$a.want")"
  # Its pack sets no review.proof: the realistic-proof bar is off (t_reviewproof, below).
  jq -e '.review.proof == null' "$R/.conveyor/project.json" >/dev/null || fail "the test pack sets review.proof"
  proofcheck unset
  shortrule "$a"
}

# The reviewer's writing rule is a short block (STE, lib/prompts.sh), not the whole STE80 Humanizer. Bug: the prompt
# named rules/ste80.md, so each review read its 220 lines (about 3,800 tokens) again on every turn; or the block lost
# the finding form, so the findings no longer parse.
shortrule() { # <prompt file>
  local f
  f=$(tr '\n' ' ' < "$1" | tr -s ' ')
  ! grep -qi 'ste80' <<<"$f" || fail "the review prompt in $1 still names ste80.md: $(grep -oi '[^ ]*ste80[^ ]*' <<<"$f" | sed -n 1p)"
  grep -qF 'Write in plain English: short sentences, one idea in each, active voice, the same word for the same thing each time, no filler and no hedging.' <<<"$f" \
    && grep -qF 'Keep the form these instructions give each line: `[P1] file:line what. Proof: ...` for a finding' <<<"$f" \
    || fail "the review prompt in $1 lacks the short writing rule with the finding form [P1] file:line what. Proof:"
}

# Bug: a review with no shell was handed a copy of ste80.md in its .rv folder, and its prompt named it. It calls
# noshell() alone, on a worktree with one staged file: no card runs. Bug too: lib/review.sh read HEALWAYS, set only in
# lib/paths.sh, as it was sourced, so sourcing it alone under set -u failed before noshell() ran.
t_reviewnoshell() {
  local w=$T/$CASE/wt p
  git init -q "$w" && echo one > "$w/a.txt" && git -C "$w" add a.txt || fail "the worktree could not be made"
  # shellcheck disable=SC2034 # TRYFOLD (lib/session.sh's) is read by the sourced lib/review.sh
  p=$(TRYFOLD=''; . "$SRC/lib/review.sh"; noshell "$w" "the brief" "the instructions") || fail "noshell failed: $p"
  [ "$(ls -A "$w.rv")" = staged.diff ] && grep -qx '+one' "$w.rv/staged.diff" \
    || fail "the .rv folder of a review with no shell holds other than the staged diff: $(ls -A "$w.rv")"
  ! grep -qi 'ste80' <<<"$p" && grep -qF "is the file $w.rv/staged.diff." <<<"$p" \
    || fail "the prompt of a review with no shell names ste80.md, or not the staged diff: $p"
}

# Bug: noshell() followed an AGENTS.md that is a symbolic link out of the worktree and put the host file's text in the
# review's prompt, before any read guard ran. A link that stays in the worktree is still read; with no AGENTS.md, none.
t_reviewagentslink() {
  local w=$T/$CASE/wt p
  git init -q "$w" && echo one > "$w/a.txt" && git -C "$w" add a.txt && echo 'host secret' > "$T/$CASE/outside" \
    && echo 'the rules here' > "$w/RULES.md" || fail "the worktree could not be made"
  # shellcheck disable=SC2034 # TRYFOLD (lib/session.sh's) is read by the sourced lib/review.sh
  p=$(TRYFOLD=''; . "$SRC/lib/portable.sh"; . "$SRC/lib/review.sh"; noshell "$w" "the brief" "the instructions") || fail "noshell failed with no AGENTS.md: $p"
  ! grep -qF '# AGENTS.md' <<<"$p" || fail "noshell with no AGENTS.md put an AGENTS.md part in the prompt: $p"
  # Bug: on macOS, stat of /dev/fd/N reports another device than the file's own (the inode is the same), so noshell()
  # refused a regular AGENTS.md in the worktree on every card. This stat answers as macOS's does for a /dev/fd/N path.
  echo 'the regular rules' > "$w/AGENTS.md"
  p=$(TRYFOLD=''; . "$SRC/lib/portable.sh"; . "$SRC/lib/review.sh"
    stat() { case " $* " in *' /dev/fd/'*) echo "3931797560 $(command stat -L -c %i "${@: -1}")" ;; *) command stat "$@" ;; esac; }
    noshell "$w" "the brief" "the instructions") && grep -qx 'the regular rules' <<<"$p" \
    || fail "noshell refused or left out a regular AGENTS.md, with stat of /dev/fd/N giving another device as on macOS: $p"
  rm "$w/AGENTS.md" && ln -s RULES.md "$w/AGENTS.md" || fail "AGENTS.md -> RULES.md could not be made"
  p=$(TRYFOLD=''; . "$SRC/lib/portable.sh"; . "$SRC/lib/review.sh"; noshell "$w" "the brief" "the instructions") || fail "noshell failed on AGENTS.md -> RULES.md in the worktree: $p"
  grep -qx 'the rules here' <<<"$p" || fail "noshell left out AGENTS.md -> RULES.md, a link in the worktree: $p"
  ln -sfn "$T/$CASE/outside" "$w/AGENTS.md"
  ! p=$(TRYFOLD=''; . "$SRC/lib/portable.sh"; . "$SRC/lib/review.sh"; noshell "$w" "the brief" "the instructions") \
    || fail "noshell did not fail on AGENTS.md -> $T/$CASE/outside, a link out of the worktree: $p"
  # Bug: a changed refusal (one that only names AGENTS.md) passed here: the whole message, with the link's target, is held.
  [ "$p" = "the worktree's AGENTS.md could not be read, is a link to $(. "$SRC/lib/portable.sh"; p_realpath "$T/$CASE/outside") out of the worktree, or changed while it was read: it is not given to the review" ] \
    || fail "noshell on AGENTS.md -> $T/$CASE/outside gave the host file's text, or another refusal than the one that names the link out: $p"
}

# Bug: noshell() checked where AGENTS.md pointed, then opened the path again to read it, so a link changed to point out
# of the worktree between the check and the read gave the review the host file. What must stay true: the text read is
# that of the file checked. The other writer is whatever changes the link; it acts here inside noshell()'s own check
# (p_realpath on AGENTS.md), the weak point, once just after the path resolves (in -> out) and once just before (out -> in).
t_reviewagentsswap() {
  local w=$T/$CASE/wt p
  git init -q "$w" && echo one > "$w/a.txt" && git -C "$w" add a.txt && echo 'host secret' > "$T/$CASE/outside" \
    && echo 'the rules here' > "$w/RULES.md" && ln -s RULES.md "$w/AGENTS.md" || fail "the worktree could not be made"
  # shellcheck disable=SC2034 # TRYFOLD (lib/session.sh's) is read by the sourced lib/review.sh
  p=$(TRYFOLD=''; . "$SRC/lib/portable.sh"; . "$SRC/lib/review.sh"; eval "real_$(declare -f p_realpath)"
    p_realpath() { local r; r=$(real_p_realpath "$1"); [[ $1 != */AGENTS.md ]] || ln -sfn "$T/$CASE/outside" "$1"; printf '%s\n' "$r"; }
    noshell "$w" "the brief" "the instructions") || true
  ! grep -qF 'host secret' <<<"$p" \
    || fail "noshell on AGENTS.md -> RULES.md, changed to -> $T/$CASE/outside after its check, gave the host file's text: $p"
  ln -sfn "$T/$CASE/outside" "$w/AGENTS.md"
  ! p=$(TRYFOLD=''; . "$SRC/lib/portable.sh"; . "$SRC/lib/review.sh"; eval "real_$(declare -f p_realpath)"
    p_realpath() { [[ $1 != */AGENTS.md ]] || ln -sfn RULES.md "$1"; real_p_realpath "$1"; }
    noshell "$w" "the brief" "the instructions") \
    || fail "noshell on AGENTS.md -> $T/$CASE/outside, changed to -> RULES.md before its check, did not fail: $p"
  ! grep -qF 'host secret' <<<"$p" \
    || fail "noshell on AGENTS.md -> $T/$CASE/outside, changed to -> RULES.md before its check, gave the host file's text: $p"
}

# Bug: noshell() compared the open AGENTS.md with the path it resolved to by that path ([ -ef ]), which follows links
# again, so a file AGENTS.md points to (RULES.md) that is a link out of the worktree when it is opened, a regular file
# while the path resolves and a link out again at the compare passed every check, and the review got the host file.
# What must stay true: the text read is that of a regular file in the worktree. The other writer changes RULES.md, not
# AGENTS.md; it acts inside noshell()'s own check (p_realpath on AGENTS.md), the weak point, before and after it.
t_reviewagentshop() {
  local w=$T/$CASE/wt p
  git init -q "$w" && echo one > "$w/a.txt" && git -C "$w" add a.txt && echo 'host secret' > "$T/$CASE/outside" \
    && ln -s "$T/$CASE/outside" "$w/RULES.md" && ln -s RULES.md "$w/AGENTS.md" || fail "the worktree could not be made"
  # shellcheck disable=SC2034 # TRYFOLD (lib/session.sh's) is read by the sourced lib/review.sh
  ! p=$(TRYFOLD=''; . "$SRC/lib/portable.sh"; . "$SRC/lib/review.sh"; eval "real_$(declare -f p_realpath)"
    p_realpath() { local r; [[ $1 != */AGENTS.md ]] || { rm "$w/RULES.md" && echo 'the rules here' > "$w/RULES.md"; }
      r=$(real_p_realpath "$1"); [[ $1 != */AGENTS.md ]] || ln -sfn "$T/$CASE/outside" "$w/RULES.md"; printf '%s\n' "$r"; }
    noshell "$w" "the brief" "the instructions") \
    || fail "noshell on AGENTS.md -> RULES.md -> $T/$CASE/outside, RULES.md a regular file only while AGENTS.md resolved, did not fail: $p"
  ! grep -qF 'host secret' <<<"$p" \
    || fail "noshell on AGENTS.md -> RULES.md -> $T/$CASE/outside, RULES.md a regular file only while AGENTS.md resolved, gave the host file's text: $p"
}

# Runs c7's cardreview() (with optional setup before and command after, e.g. cardfix) on ckpt after_build using the
# real review(), codexreview() and stub $STUB/codex; pre-review gates and session hooks around the review are stubbed.
promptreview() { # <before commands in fx_in> [<after commands in fx_in>]
  G=$STUB sandboxstubs
  sed -i 's|^cat > /dev/null; echo x|cat > "$STUB/asked"; echo x|' "$STUB/codex"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'c=c7 n=7 wt=$FXWT br="" sprompt="" sf="" sk="" pk="" pt="" mode="" kept="" grown=1 fin="" pretold="" vmode="" rounds=0 rv=$REVIEW prv="" refix="" fixtree="" fixed=0 finend="{}" from="" vrule=on
    eval "$FIRSTPASS" || exit 1
    issue=$(jq -c ".[0]" "$STUB/issues.json")
    redbrief() { :; }; lintgate() { return 0; }; began() { :; }; warmon() { :; }; warmoff() { :; }
    reusable() { return 1; }; growbeside() { :; }; bugreproof() { :; }; prereview() { go=""; }; pretest() { go=""; }
    '"$1"'
    pass=1 go=end; cardreview && [ -z "$go" ] || exit 1
    '"${2:-:}"
  allset
  [ "$RC" = 0 ] || fail "cardreview on ckpt after_build failed (exit $RC): $(cat "$T/$CASE/run.out")"
}

# The review of a fix alone (FIXREVIEW, card()) has the same short writing rule as a first review. Bug: the rule was
# left with REVIEWHEAD's review only, so the review after a fix had none, or still named ste80.md.
t_fixreviewrule() {
  ckpt after_build
  # The fix adds one line to the build's one: no more than review.rereviewWhole (default 50%) of the change, so freshreview() picks FIXREVIEW.
  printf '%s\n' 'EARLIER: E1 holds' 'USER-VISIBLE: no' 'VERDICT: GO' > "$STUB/review.1"
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  promptreview 'printf "%s\n" "[P1] a.txt:1 wrong word" "USER-VISIBLE: no" "VERDICT: NO-GO" > "$FXWT.review"
    fixtree=$(git -C "$FXWT" write-tree) && told 1 "echo fix1 >> a.txt" && refix=1 || exit 1
    reviewlines() { :; }'
  [ -s "$STUB/asked" ] || fail "the reviewer was asked nothing"
  grep -q '^Review the fix of the last review.s findings, not the whole staged change' "$STUB/asked" \
    && grep -qF 'Leaving a duplicate helper, parser, formatter, style or fact behind still fails the reuse check below.' <<<"$(tr '\n' ' ' < "$STUB/asked" | tr -s ' ')" \
    || fail "the review after the fix was not of the fix alone or lacked the duplicate reuse note: $(head -n 6 "$STUB/asked" 2>&1)"
  shortrule "$STUB/asked"
}

# The realistic-proof bar is the pack's review.proof, off unless the project sets it. Bugs: a project that never
# chose the bar (unset, or any) has findings with a contrived proof sent to UNPROVEN; a project that set real is
# not told the bar, so a finding whose proof needs a hand-paused command, a stub built to fail or an input nobody
# produces holds the verdict, or a security finding loses its exemption; a pack with another value passes the check
# and the bar is silently off.
proofcheck() { # <unset|any|real> [<prompt file>]: the review prompt holds the bar for that review.proof, in its place
  local v=$1 a=${2:-$STUB/asked} l
  local bar="A finding's proof must happen with what the project really runs (its real config, commands and inputs)." \
    stub='A proof that needs a command paused by hand, a stub built to fail, or an input nobody in the project produces goes on an `UNPROVEN:` line instead.' \
    sec='A security finding (a way past a check, or to read or change data without the right to) is exempt: it stays a finding with any proof that can be reproduced.'
  tr '\n' ' ' < "$a" > "$a.flat"
  if [ "$v" = real ]; then
    for l in "$bar" "$stub" "$sec"; do grep -qF -- "$l" "$a.flat" || fail "review.proof real: the review prompt lacks: $l"; done
    grep -qF 'holds the verdict. A finding' "$a.flat" || fail "review.proof real: the bar is not in its place after the UNPROVEN line"
  else
    ! grep -qiE 'really runs|paused by hand|security finding' "$a.flat" || fail "review.proof $v: the review prompt holds the realistic-proof bar"
    grep -qF 'holds the verdict. After each finding' "$a.flat" || fail "review.proof $v: the prompt's text around the bar's place is broken"
  fi
}
t_reviewproof() {
  local out v
  ckpt after_build
  jq -e '.review.proof == null' "$R/.conveyor/project.json" >/dev/null || fail "the test pack sets review.proof"
  G=$STUB sandboxstubs
  sed -i 's|^cat > /dev/null; echo x|cat > "$STUB/asked"; echo x|' "$STUB/codex"
  echo "$GO" > "$STUB/review.1"
  # One loaded engine reads the pack again (names()) for each value of review.proof: unset, any and real.
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'for v in unset any real; do
      if [ "$v" != unset ]; then
        tune --arg v "$v" ".review.proof = \$v" || exit 1
      fi
      names || exit 1
      rm -f "$STUB/asked" "$STUB/reviews" "$FXWT.review"
      out=$(review "$FXWT" brief "$REVIEW") || { echo "review.proof $v: $out"; exit 1; }
      mv "$STUB/asked" "$STUB/asked.$v" || exit 1
    done'
  [ "$RC" = 0 ] || fail "review.proof rows failed (exit $RC): $(cat "$T/$CASE/run.out")"
  for v in unset any real; do
    [ -s "$STUB/asked.$v" ] || fail "review.proof $v: the reviewer was asked nothing"
    proofcheck "$v" "$STUB/asked.$v"
  done
  # Any other value is refused by check, saying which field and what it takes.
  out=$(tuned '.review.proof = "strict"' loop check 2>&1) && fail "check passed a pack whose review.proof is strict"
  grep -qF '.review.proof: "strict" is not one of ["any","real"]' <<<"$out" || fail "check did not say why it refused review.proof: $out"
  tuned '.review.proof = "real"' loop check >/dev/null 2>&1 || fail "check refused review.proof real"
}

# Bugs (#1749): a finding whose proof quotes code the reviewer did not read reaches the judge looking like any other: the
# quote of a line the staged tree does not have (other text, a line past the end, a file it lacks), or a finding with no
# quote at all, is marked as true. It calls proofline(), judgemarks() and judgefindings() alone: no card runs.
t_proofline() {
  local w=$T/$CASE/w m x
  mkdir -p "$w" && git -C "$w" init -q && printf '%s\n' 'one' '  two   words  ' 'three' > "$w/a.txt" && git -C "$w" add -A \
    && git -C "$w" -c user.name=t -c user.email=t@example.com commit -qm base && printf '%s\n' 'one' '  two   words  ' 'changed' > "$w/a.txt" \
    && git -C "$w" add -A && printf '%s\n' 'unstaged' > "$w/a.txt" || fail "the worktree could not be made"
  printf '%s\n' \
    '[P1] a.txt:3 f1 match. Proof: p. At a.txt:3: `changed`' \
    '[P1] a.txt:3 f2 differs, the text of the file on disk is not the staged tree. Proof: p. At a.txt:3: `unstaged`' \
    '[P1] a.txt:3 f3 differs, the line is the one before the change. Proof: p. At a.txt:3: `three`' \
    '[P1] a.txt:9 f4 differs, past the end. Proof: p. At a.txt:9: `changed`' \
    '[P1] gone.txt:1 f5 differs, no such file. Proof: p. At gone.txt:1: `one`' \
    '[P1] a.txt:2 f6 match, runs of spaces made one. Proof: p. At a.txt:2: `two words`' \
    "[P1] $w/a.txt:1 f7 match, the whole path of the worktree. Proof: p. At $w/a.txt:1: \`one\`" \
    '[P1] a.txt:1 f8 match, the last At part is the one read. Proof: At a.txt:3: `three`. At a.txt:1: `one`' \
    '[P1] a.txt:1 f9 none, no At part. Proof: p' \
    '[P1] a.txt:1 f10 none, no quote. Proof: p. At a.txt:1: one' \
    'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$w.review"
  # shellcheck disable=SC2034 # STE and TRYFOLD (lib/session.sh's) are read by the sourced lib/review.sh
  m=$(eval "$(grep -E '^(ROLLOUT|HOLDTAIL|DWHOLD|EARLIERHOLD|NOTFINDING|RX)=' "$SRC/lib/prompts.sh")"; STE='' TRYFOLD=''; . "$SRC/lib/review.sh"; . "$SRC/lib/donewhen.sh"; judgemarks "$w" '[]')
  [ "$(jq -r 'map(.proof) | join(" ")' <<<"$m")" = 'match differs differs differs differs match match match none none' ] \
    || fail "the findings' proof lines are not match, differs x4, match x3, none x2 in order: $(jq -c 'map(.proof)' <<<"$m")"
  # The mark reaches the judge's message, beside the place.
  printf '%s\n' "$m" > "$w.judge.marks"
  # shellcheck disable=SC2034 # STE and TRYFOLD (lib/session.sh's) are read by the sourced lib/review.sh
  x=$(eval "$(grep -E '^(ROLLOUT|HOLDTAIL|DWHOLD|EARLIERHOLD|NOTFINDING)=' "$SRC/lib/prompts.sh")"; STE='' TRYFOLD=''; . "$SRC/lib/review.sh"; judgefindings "$w")
  grep -qF 'F1 [inside the diff; proof line: match] [P1] a.txt:3 f1' <<<"$x" \
    && grep -qF 'F4 [outside the diff; proof line: differs] ' <<<"$x" && grep -qF 'F9 [outside the diff; proof line: none] ' <<<"$x" \
    || fail "the judge's message lacks the proof line marks: $(grep '^F' <<<"$x")"
  # Bug caught: a replay reads the findings in a worktree of its own, so a quote by the whole path of the card's own
  # worktree (gone by then), or by that path with its folder's links resolved, kept its prefix and was marked differs.
  mkdir -p "$T/$CASE/real" && ln -s real "$T/$CASE/link" || fail "the folder link could not be made"
  printf '%s\n' "[P1] f1. Proof: p. At $T/$CASE/link/c1/a.txt:1: \`one\`" "[P1] f2. Proof: p. At $T/$CASE/real/c1/a.txt:2: \`two words\`" > "$w.review"
  m=$(eval "$(grep -E '^(ROLLOUT|HOLDTAIL|DWHOLD|EARLIERHOLD|NOTFINDING)=' "$SRC/lib/prompts.sh")"; . "$SRC/lib/donewhen.sh"; proofline "$w" "$T/$CASE/link/c1" | tr '\n' ' ')
  [ "$m" = 'match match ' ] || fail "proofline $w $T/$CASE/link/c1 on quotes by that path and by $T/$CASE/real/c1 gives: $m"
}

# Bug (#1749): the review's record line counted only the findings the review still held as findings: one the judge
# declined, ruled outside or sent to the self-heals list (a DECLINED, OUTSIDE or SELFHEALS line), or listed as minor (MINOR),
# was left out, so the counts fell short and the judge's reason, which can hold backticks, was read as part of the quote.
# It calls proofline() alone, on a review as the judge leaves it.
t_proofdeclined() {
  local w=$T/$CASE/w m
  mkdir -p "$w" && git -C "$w" init -q && printf '%s\n' 'one' 'two' > "$w/a.txt" && git -C "$w" add -A || fail "the worktree could not be made"
  printf '%s\n' \
    '[P1] a.txt:1 kept. Proof: p. At a.txt:1: `one`' \
    'DECLINED: [P1] a.txt:1 declined, match. Proof: p. At a.txt:1: `one` (judge: claim wrong: `one` is there)' \
    'DECLINED: [P1] a.txt:2 declined, differs. Proof: p. At a.txt:2: `three` (judge: claim wrong)' \
    'OUTSIDE: [P2] a.txt:2 outside, none. Proof: p (judge: old code)' \
    'SELFHEALS: [P2] a.txt:2 heals, match. Proof: p. At a.txt:2: `two` (judge: harm: it fixes itself)' \
    'MINOR: [P3] a.txt:1 minor, differs. Proof: p. At a.txt:1: `two`' \
    'USER-VISIBLE: no' 'VERDICT: GO' > "$w.review"
  # NOTFINDING is read by the sourced lib/donewhen.sh, and its line of prompts.sh expands ROLLOUT, HOLDTAIL, DWHOLD and EARLIERHOLD, so all are loaded.
  m=$(eval "$(grep -E '^(ROLLOUT|HOLDTAIL|DWHOLD|EARLIERHOLD|NOTFINDING)=' "$SRC/lib/prompts.sh")"; . "$SRC/lib/donewhen.sh"; proofline "$w" | tr '\n' ' ')
  [ "$m" = 'match match differs none match differs ' ] \
    || fail "the proof lines of a kept, a declined (x2), an outside, a self-heals and a minor finding are not match match differs none match differs: $m"
}

# Bug (#1749): the review's record line leaves out how many findings quoted a true line, so the share of proofs the
# reviewer did not read cannot be measured. One review pass as card() runs it (jpasses(), judgeminor.test.sh: cardreview()
# and cardfix(), which writes the line), with no card run; the judge declines the three findings, so the review is a GO
# and no fix session runs, and a declined finding's proof line still counts (t_proofdeclined).
t_prooflines() {
  judgeall "[$(issue 7 2026-01-01)]"
  printf '%s\n' '[P1] a.txt:1 wrong word. Proof: p. At a.txt:1: `one`' '[P1] a.txt:1 other. Proof: p. At a.txt:1: `two`' '[P1] a.txt:1 third. Proof: p' \
    'USER-VISIBLE: no' 'VERDICT: NO-GO' > "$T/$CASE/said"
  printf 'F%s DECLINE: claim wrong: the word is correct\n' 1 2 3 > "$STUB/judge.1"
  jpasses 1
  [ "$(st 'select(.step == "review") | .proofLines | tojson' | sed -n 1p)" = '{"match":1,"differs":1,"none":1}' ] \
    || fail "the first review's line does not count one finding of each proof line: $(st 'select(.step == "review") | .proofLines | tojson' | sed -n 1p)"
  # Bug: a GO the judge made by declining every finding kept no tail, so the Board's Review step drew neither the
  # declined findings nor Show output.
  [ "$(st 'select(.step == "review") | .tail // "" | [scan("(?m)^DECLINED: ")] | length' | sed -n 1p)" = 3 ] \
    || fail "the GO review's line, all three findings declined, does not keep its DECLINED lines as its tail: $(st 'select(.step == "review") | tojson' | sed -n 1p | head -c 600)"
  # Bug (#2039): the review line's proofLines is checked by the record check as cardfix() writes it.
  recok "$ST/cards.jsonl" "cardreview() and cardfix() with proofLines"
}

# Bug (E1 and E2 of #1952): the review brief asked the reviewer to check the builder's `Assumed:` lines, but reviewseen()
# (lib/card.sh) handed the review only the trailers, the D<n> lines and the proof; then it read only the last reply,
# so a Done-when fix session whose reply did not repeat the build's `Assumed:` line hid it from the review.
# The real session() (lib/session.sh) runs, its model call, price check, tree record and draft-reply step stubbed (the
# reply is the one already in <worktree>.out), then reviewseen() as cardreview() calls it, with the commit trailers
# stubbed. Bug (F2 of its follow-up): the case called assumedkeep() itself, so it still passed with the call gone from
# session(), and a Done-when fix hid the build's `Assumed:` line again. No reply and a reply with no `Assumed:` line add nothing; of a stream of
# two replies only the last one counts (the older one's line is stale); a bullet or indented line is not an `Assumed:`
# line; a later reply with none keeps the earlier lines; a later reply with some replaces them; a line given twice is
# kept once; 10 are kept, each cut to 300 characters.
t_reviewassumed() {
  local w=$T/$CASE/w long out want i
  mkdir -p "$T/$CASE"
  defs() { sed -n "/^ASSUMEDREVIEW='/,/'\$/p; /^DONEWHENREVIEW='/,/'\$/p" "$SRC/lib/prompts.sh"; sed -n '/^reviewseen() {/,/^}/p' "$SRC/lib/card.sh"
    sed -n '/^lastreply() {/,/^}/p' "$SRC/lib/followups.sh"; sed -n '/^assumedkeep() {/,/^}/p' "$SRC/lib/donewhen.sh"
    sed -n '/^session() {/,/^}/p' "$SRC/lib/session.sh"; sed -n '/^ASKFILE=/p' "$SRC/lib/paths.sh"; } # ASKFILE: the decision file session() removes
  seen() { ( eval "$(defs)"; trailerview() { :; }; newtexts() { :; }; usdstop() { :; }; treeof() { :; }; apitries() { :; }; replyout() { :; }; claudedyn() { :; }; hiddenseen() { :; }
    dwstopactive() { echo '[]'; }; assumedshown() { :; }
    # A Done-when fix keeps assumptions even when the enclosing review fix exports ASSUMEDALL.
    ASSUMEDALL='' session "$w" prompt fix >/dev/null && reviewseen "$w" proof ); } # one session (its reply already in $w.out), then the review
  reply() { jq -cn --arg r "$1" '{type: "result", is_error: false, result: $r}'; }
  out=$(seen) && [ -z "$out" ] || fail "with no reply ($w.out missing), the review was shown: $out"
  reply $'Done.\nNo reading was assumed.' > "$w.out"
  out=$(seen) && [ -z "$out" ] || fail "a reply with no Assumed: line (Done.) showed the review: $out"
  long="Assumed: long: $(printf 'x%.0s' {1..400})"
  { reply 'Assumed: stale: an older reply'; reply $'Built it.\n- Assumed: bullet: not a line\n  Assumed: indented: not a line\nAssumed: r1: why 1\n'"$long"$'\n## Done when'; } > "$w.out"
  want=$(eval "$(defs)"; printf '\n\n%s\nAssumed: r1: why 1\n%s\n' "$ASSUMEDREVIEW" "${long:0:300}")
  out=$(seen) && [ "$out" = "$want" ] || fail "the build reply's two Assumed: lines (one cut to 300) were not shown under their heading, given a stale older reply, a bullet and an indented line: $out"
  reply $'Added the missing line.\n## Done when\nD1 met: t_x' > "$w.out"
  out=$(seen) && [ "$out" = "$want" ] || fail "a Done-when fix reply with no Assumed: line lost the build's Assumed: lines from the review: $out"
  # Bug (review of #1952): the kept lines only grew, so a fix that withdrew the long reading the review rejected and
  # gave a corrected one left both, and each later review was told to check the withdrawn one again.
  reply $'Followed the issue.\nAssumed: r1: why 1\nAssumed: r2: the corrected reading' > "$w.out"
  want=$(eval "$(defs)"; printf '\n\n%s\nAssumed: r1: why 1\nAssumed: r2: the corrected reading\n' "$ASSUMEDREVIEW")
  out=$(seen) && [ "$out" = "$want" ] || fail "a fix reply with r1 and a corrected r2 in place of the long reading still showed the withdrawn line, or lost r1 or r2: $out"
  reply "$(printf 'Assumed: r1: why 1\n'; for i in 1 2 3 4 5 6 7 8 9 10 11; do printf 'Assumed: r%s: why %s\n' $i $i; done)" > "$w.out"
  want=$(eval "$(defs)"; printf '\n\n%s' "$ASSUMEDREVIEW"; for i in 1 2 3 4 5 6 7 8 9 10; do printf '\nAssumed: r%s: why %s' $i $i; done)
  out=$(seen) && [ "$out" = "$want" ] || fail "a fix reply that gave r1 twice and r2 to r11 did not leave the first 10 unique Assumed: lines: $out"
}

# Bug (#2093): the review of a change that adds a shell call (subprocess) got no security checklist, so an injection,
# a missing permission check or a check that fails open could land on main unseen; and its review line did not say
# that the checklist ran (trust), so no count could see how often it runs.
t_trustprompt() {
  local a want got t p
  ckpt after_build
  printf '%s\n' 'import subprocess' 'subprocess.run(["ls"])' > "$FXWT/run.py" && git -C "$FXWT" add run.py || fail "run.py could not be staged"
  a=$STUB/asked
  echo "$GO" > "$STUB/review.1"
  promptreview '' 'go=end; cardfix'
  [ -s "$a" ] || fail "the reviewer was asked nothing"
  want=$(eval "$(sed -n "/^SECURITYCHECK='/,/'\$/p" "$SRC/lib/trust.sh")"; printf '%s' "$SECURITYCHECK")
  # The checklist sits whole between the last review check and the NEW CARD line.
  t=$(grep -n '^- a test whose assertion passes on the fallback value' "$a" | cut -d: -f1)
  p=$(grep -n '^A problem outside the issue is one line `NEW CARD: what`' "$a" | cut -d: -f1)
  [ -n "$t" ] && [ -n "$p" ] && got=$(sed -n "$((t + 1)),$((p - 1))p" "$a") && [ "$got" = "$want" ] \
    || fail "the review prompt of a change adding subprocess.run to run.py does not hold the security checklist between the checks and the NEW CARD line: $(sed -n "${t:-1},${p:-1}p" "$a")"
  recok "$ST/cards.jsonl" "the review with the security checklist"
  [ "$(st 'select(.step == "review") | .trust')" = true ] || fail "the review line of a change adding subprocess.run to run.py lacks trust: true: $(st 'select(.step == "review")')"
}

# Bugs (#2093): a change to a file the pack names as a trust boundary (review.trustPaths) got no checklist when its
# lines hold none of the fixed strings; a change to a docs page alone got the checklist all the same; a pack with
# more than 50 globs passed the check.
t_trustpaths() {
  local w out
  setup '[]'
  w=$T/$CASE/wt
  git -C "$R" worktree add -q --detach "$w" && mkdir -p "$w/docs" && echo 'A page of the docs.' > "$w/docs/page.md" \
    && git -C "$w" add docs/page.md || fail "the worktree could not be made"
  # The review instructions as the engine builds them from main's pack (names()), through trustreview(): exit 0 when it
  # added the checklist, 1 when the prompt is REVIEW as it was, 9 when the engine could not be loaded.
  trustask() {
    ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
      . "$SRC/conveyor.sh" state-dir > /dev/null && . "$SRC/lib/slots.sh" && . "$SRC/lib/prompts.sh" && names || exit 9
      ins=$REVIEW; trustreview ins "$w"; [ "$ins" != "$REVIEW" ] || exit 1
      [ "$ins" = "${REVIEW/"$TRUSTAT"/$'\n'"$SECURITYCHECK$TRUSTAT"}" ] || exit 8 ) > "$T/$CASE/out" 2>&1
  }
  trustask; out=$?
  [ "$out" = 1 ] || fail "the review prompt of a change to docs/page.md alone (review.trustPaths unset) is not REVIEW as it was: exit $out: $(cat "$T/$CASE/out")"
  tune '.review.trustPaths = ["src/", "docs/*.md"]'
  trustask; out=$?
  [ "$out" = 0 ] || fail "the review prompt of a change to docs/page.md, with review.trustPaths [\"src/\", \"docs/*.md\"], lacks the checklist in its place: exit $out: $(cat "$T/$CASE/out")"
  out=$(tuned '.review.trustPaths = [range(51) | "g\(.)/"]' loop check 2>&1) && fail "check passed a pack whose review.trustPaths holds 51 globs"
  grep -qF '.review.trustPaths: more than 50 items' <<<"$out" || fail "check did not say why it refused 51 review.trustPaths globs: $out"
  tuned '.review.trustPaths = [range(50) | "g\(.)/"]' loop check >/dev/null 2>&1 || fail "check refused a pack whose review.trustPaths holds 50 globs"
}

# Bugs (#2093): what trusted() reads of a staged change. A file whose name holds a pattern (token.txt), or removed lines
# that hold one, read as a trust boundary; a pattern in another case did not; a glob of review.trustPaths matched a
# file outside it; a change git could not read was taken as safe; instructions with no checks list got the checklist.
# E2: a path git quotes (a tab in its name) missed a glob tied to the root. E3: a file moved with no edit read all its
# old lines as added ones. E1: a file .gitattributes marks -diff showed git's binary note, not the lines it adds.
# A glob's ** (globrx(), lib/prompts.sh) did not match a newline in a path, so /hooks/**.txt missed hooks/a(newline)b.txt.
t_trusted() {
  local w=$T/$CASE/w rc ins TRUSTPATHS
  mkdir -p "$w/docs" && git -C "$w" init -q && printf '%s\n' 'import subprocess' 'subprocess.run(x)' > "$w/old.py" \
    && echo 'Thanks for the secret recipe.' > "$w/docs/credits.md" && git -C "$w" add -A \
    && git -C "$w" -c user.name=t -c user.email=t@example.com commit -qm base || fail "the worktree could not be made"
  # shellcheck disable=SC2034 # RX and GLOBRX (lib/prompts.sh's) are read by the sourced lib/trust.sh
  eval "$(sed -n '/^RX=/p; /^GLOBRX=/,/def globsrx/p' "$SRC/lib/prompts.sh")"; . "$SRC/lib/trust.sh"
  trustis() { # <the exit trusted() must give> <what the staged change is>
    trusted "$w"; rc=$?
    [ "$rc" = "$1" ] || fail "trusted() gave $rc, not $1, on a staged change that $2 (TRUSTPATHS ${TRUSTPATHS:-unset}): $(git -C "$w" diff --cached | head -c 600)"
  }
  trustis 1 'is empty'
  echo plain > "$w/token.txt"; echo 'import os' > "$w/old.py"; git -C "$w" add -A
  trustis 1 'adds token.txt with the line plain and takes the subprocess lines out of old.py'
  mkdir -p "$w/c" "$w/b" && echo plain > "$w/c/x.txt" && git -C "$w" add c/x.txt || fail "c/x.txt could not be staged"
  TRUSTPATHS='["a/", "b/*.txt"]'; trustis 1 'changes c/x.txt, outside the globs a/ and b/*.txt'
  mkdir -p "$w/hooks" && echo plain > "$w/hooks/a"$'\t'"b.txt" && git -C "$w" add hooks || fail "hooks/a(tab)b.txt could not be staged"
  TRUSTPATHS='["/hooks/"]'; trustis 0 'adds hooks/a(tab)b.txt, a path git quotes, under the root-tied glob /hooks/'
  git -C "$w" rm -rq --cached hooks || fail "hooks/a(tab)b.txt could not be unstaged"
  echo plain > "$w/hooks/a"$'\n'"b.txt" && git -C "$w" add "hooks/a"$'\n'"b.txt" || fail "hooks/a(newline)b.txt could not be staged"
  TRUSTPATHS='["/hooks/**.txt"]'; trustis 0 'adds hooks/a(newline)b.txt, which the glob /hooks/**.txt matches across the newline'
  TRUSTPATHS='["/hooks/**.md"]'; trustis 1 'adds hooks/a(newline)b.txt, outside the glob /hooks/**.md, beside the token.txt, old.py and c/x.txt changes that need no checklist'
  git -C "$w" rm -rq --cached hooks || fail "hooks/a(newline)b.txt could not be unstaged"
  TRUSTPATHS='["a/", "b/*.txt"]'
  echo plain > "$w/b/x.txt" && git -C "$w" add b/x.txt || fail "b/x.txt could not be staged"
  trustis 0 'changes b/x.txt, which the glob b/*.txt matches'
  TRUSTPATHS='[]'; trustis 1 'changes b/x.txt with review.trustPaths empty'
  git -C "$w" mv docs/credits.md docs/thanks.md || fail "docs/credits.md could not be moved"
  trustis 1 'moves docs/credits.md, which holds the word secret, to docs/thanks.md with no edit'
  echo 'run.py -diff' > "$w/.gitattributes" && echo 'import subprocess' > "$w/run.py" && git -C "$w" add .gitattributes run.py \
    || fail ".gitattributes and run.py could not be staged"
  trustis 0 'adds import subprocess to run.py, which .gitattributes marks -diff'
  git -C "$w" rm -q --cached .gitattributes run.py && rm -f "$w/.gitattributes" "$w/run.py" || fail ".gitattributes and run.py could not be unstaged"
  echo 'r = SubProcess.Run(cmd)' >> "$w/c/x.txt" && git -C "$w" add c/x.txt || fail "c/x.txt could not be staged"
  trustis 0 'adds the line r = SubProcess.Run(cmd)'
  ins="- the last check.${TRUSTAT} and never holds the verdict."; trustreview ins "$w"
  [ "$ins" = "- the last check."$'\n'"$SECURITYCHECK$TRUSTAT and never holds the verdict." ] || fail "trustreview() did not put the checklist after the checks list: $ins"
  ins='List what the issue still lacks.'; trustreview ins "$w"
  [ "$ins" = 'List what the issue still lacks.' ] || fail "trustreview() changed instructions with no checks list: $ins"
  trusted "$T/$CASE/none"; rc=$?; [ "$rc" = 2 ] || fail "trusted() gave $rc, not 2, on a folder that is no git worktree"
  ins="- the last check.${TRUSTAT}"; trustreview ins "$T/$CASE/none"
  [[ $ins == *"$SECURITYCHECK"* ]] || fail "trustreview() left the checklist out when git could not read the staged change: $ins"
  [ -e "$T/$CASE/none.trust" ] || fail "trustreview() added the checklist but left no none.trust for the review's line to read"
}

# Bug (E4 of #2093): a review that got the security checklist and was ended by `control stop` wrote its review line
# through stopped(), which never put "trust": true on it, so a count of how often the checklist runs missed it.
# stopped() is called as the loop calls it (run.sh) on a card whose last line starts its review.
t_truststop() {
  setup '[]'
  for l in '{"step":"worktree","result":"ok"}' '{"step":"start","result":"","of":"review"}'; do
    jq -c '{card: "c7-7", issue: 7, time: "2026-11-01T00:00:00Z", tokens: {claude: 0, codex: 0}, sha: "", reason: ""} + .' <<<"$l" >> "$ST/cards.jsonl"
  done
  fx_in 'w=$CARDS/c7-7 && mkdir -p "$CARDS" && echo "{\"model\":\"claude-m\"}" > "$w.live" && : > "$w.trust" \
    && echo "{\"type\":\"system\",\"subtype\":\"init\",\"session_id\":\"s\"}" > "$w.events" && stopped c7-7 7'
  [ "$(st 'select(.step == "review") | .trust')" = true ] \
    || fail "stopped c7-7 7 on a review whose c7-7.trust says it got the checklist: its line lacks trust: true: $(st 'select(.step == "review")') $(cat "$T/$CASE/run.out")"
}

# Diff paths must stay after the shared rules, instructions and AGENTS.md.
t_reviewrulesfirst() {
  agysetup '[]'; fx_wt : b.txt one
  git -C "$R" worktree add -q --detach "$T/$CASE/cards/c8" || fail "c8's worktree could not be made"
  echo "$GO" > "$STUB/opencode-answer"
  echo "$GO" > "$STUB/review.1"
  echo "$GO" > "$STUB/review.2"
  # stub: keep the review prompt that the shared Codex stub discards
  sed -i 's|^cat > /dev/null; echo x|cat > "$STUB/brief"; echo x|' "$STUB/codex"
  cat > "$STUB/agy-cmd" <<'EOF'
jq -r .message.content "$STUB/agy-in" > "$STUB/brief"
jq -cn '{event: "result", result: {status: "SUCCESS", response: "GO", usage: {input_tokens: 10, output_tokens: 2}}}'
EOF
  # shellcheck disable=SC2016 # expanded in the engine shell (fx_in)
  fx_in 'rules=$(printf "first rule\n\nsecond rule")
    printf -v prefix "# Rules\n\n%s\n\n" "$rules"
    rule="project rule"
    printf -v agents "# AGENTS.md\n%s" "$rule"
    JUDGEDIFFLINES=1 # Keep the diff on disk so Claude also gets a path to check.
    for c in c7 c8; do
      echo "$rule" > "$CARDS/$c/AGENTS.md" && git -C "$CARDS/$c" add AGENTS.md || exit 1
    done
    for cli in claude codex opencode antigravity; do for c in c7 c8; do
      ins=$REVIEW; [ $c = c7 ] || printf -v ins "%s\n\n%s\n\n%s" "$REVIEW" "$INHERIT" "$HELD"
      m=m; [ $cli != opencode ] || m=opencode:p/m; [ $cli != antigravity ] || m=gem-1
      rm -f "$STUB/brief"
      REVIEW_TIMEOUT=60 "${cli}review" "$CARDS/$c" "$(cardprompt "$c" "header $c" "$rules" "brief $c")" "$ins" "$m" low
      p=$(<"$STUB/brief")
      printf -v suffix "Conveyor card %s. header %s\n\nbrief %s" "$c" "$c" "$c"
      [[ $p == "$prefix"*"$ins"*"$suffix" ]] || {
        echo "$cli review of $c lost the shared rules prefix, instructions or brief: ${p:0:300}"
        exit 1
      }
      [ "$cli" != codex ] || continue
      before=${p%%"$CARDS/$c.rv/"*}
      [[ $before != "$p" && $before == "$prefix$ins"* ]] &&
        [[ $cli == antigravity || $before == *"$agents"* ]] || {
          echo "$cli review of $c lost the worktree path or put it before the static sections"
          exit 1
        }
    done; done'
  [ "$RC" = 0 ] || fail "$(tail -n 5 "$T/$CASE/run.out")"
}

# Bug (#3683): a staged weakening edit to an existing test reaches reviewseen() while an unstaged edit does not.
t_reviewpromptedits() {
  setup '[]'; fx_wt ':' a.test.sh 't_a() { ok || fail "a"; }'
  printf '%s\n' 't_a() { :; }' > "$FXWT/a.test.sh"
  fx_in 'reviewseen "$FXWT" proof'; [ "$RC" = 0 ] && ! grep -qF 'Test edits (clues only).' "$T/$CASE/run.out" || fail "unstaged edit emitted summary: $(cat "$T/$CASE/run.out")"
  git -C "$FXWT" add a.test.sh; fx_in 'reviewseen "$FXWT" proof'
  [ "$RC" = 0 ] && grep -qF 'Test edits (clues only). Check for lost coverage in scope. Assertions removed 1, expected values changed 0, skips added 0, timeouts raised 0, cases deleted 0.' "$T/$CASE/run.out" || fail "staged edit omitted summary: $(cat "$T/$CASE/run.out")"
}

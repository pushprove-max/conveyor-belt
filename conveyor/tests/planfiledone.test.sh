#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: a plan's filing that goes on after a stop (`conveyor.sh planissues --filed`, commands/parts.sh): the
# frozen issues, filed or not, are not checked again by a newer Data rule.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The case helpers: pf_setup, pf_batch, pf_plain, pf_round, pf_nowrite and pf_journal.
. "$(dirname "${BASH_SOURCE[0]}")/helpers/planfile.sh"

# Bug it catches: a resumed filing (planissues --filed, as pfplanissues() runs it) made the Data check of its frozen
# bodies, so a mockup issue frozen before the `read again:` rule (no range, no trigger) and not yet filed, as after a
# create that timed out and `plan file <id> --not-filed`, refused it and the rest of the plan was never filed.
t_planfiledolddata() {
  local old
  pf_setup
  old=${PFB3/' (M1-M5)'/} old=${old/'part 2; read again: page load only'/'#12'}
  loop planissues "$T/$CASE/plan.md" --mockup "$T/$CASE/ui.html" --filed 100101 Umbrella "$PFB1" Start "$old" Store "$PFB2" > "$T/$CASE/out" 2>&1 \
    && [ "$(jq -r .title "$STUB/filed" 2>/dev/null | paste -sd,)" = Start,Store ] \
    || fail "a resumed filing refused a frozen issue made before the Data rule, or did not file the rest: $(cat "$T/$CASE/out" "$STUB/filed" 2>/dev/null)"
}

# Bug it catches: the Board's File sent only the plan's id, so a batch that another session drafted again and had
# reviewed after the owner preflighted and confirmed rev r was frozen and filed in its place. `plan file --rev r` must
# refuse once the plan is past r, file nothing and keep no filing; on the rev it is at, it files.
t_planfilerev() {
  local r
  pf_setup
  r=$(jq .planRev "$ST/plans/$PFID/plan.json")
  pf_batch "${PFB2/'The batch is kept.'/'The batch is kept, drafted again.'}" "$PFB3"  # the redraft, then its review
  ! loop plan file "$PFID" --rev "$r" > "$T/$CASE/out" 2>&1 && grep -q "is at planRev $((r + 1)), not $r" "$T/$CASE/out" \
    || fail "plan file --rev $r did not refuse the batch drafted again at rev $((r + 1)): $(cat "$T/$CASE/out")"
  pf_nowrite "plan file --rev of a plan that changed since"
  loop plan file "$PFID" --rev "$((r + 1))" > "$T/$CASE/out" 2>&1 && [ "$(wc -l < "$STUB/filed")" = 3 ] \
    || fail "plan file --rev $((r + 1)), the rev the plan is at, did not file its 3 issues: $(cat "$T/$CASE/out")"
}

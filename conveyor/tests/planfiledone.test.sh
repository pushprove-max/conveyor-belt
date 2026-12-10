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

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: `conveyor.sh planissues <plan-file> <title> <body>...` (planissues() and heldissues(),
# commands/parts.sh), the Foreman's filing of the issues of an approved plan, on the stub gh of the parts tests ($STUB/filed,
# a line per issue filed, numbered from 100101). The bug they catch: the Foreman filed a plan's issues one at a time,
# and no step compared the bodies with the plan, so issues that dropped items of the approved plan were filed.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# The plan: items on lines 4 to 8 (numbered, `- ` and `* `, indented, one with runs of spaces), a table row, an item
# in a fenced block (line 14, not an item) and a `## Not filed` section that names the item of line 8. That heading
# has two spaces before it, which Markdown reads as the same heading (bug caught: the reader took only an unindented
# one, so the item it names was needed in a body). Its sha256 starts 4f5ce0fd3a66.
planfile() { # <path>
  printf '%s\n' '# Plan: tidy the list' '' '## Cards' '1. Card one: the list command' '   - Sort the list by date' \
    '   - Keep   the  order    stable' '2. Card two: the export' '   * Export the list as CSV' '' '| Step | What |' \
    '| --- | --- |' '' '```' '- Not an item: fenced' '```' '' '  ## Not filed' '- Export the list as CSV' > "$1"
}
# Three bodies that, together, have each item of the plan but the one `## Not filed` names; the item of line 6 is
# split over two lines with other runs of white space. The second and third name the issues before them as @<k>.
PI_B1=$'Benefit: the list is tidy.\n## Cause\nCard one: the list command.\nSort the list by date, and Keep the\norder   stable.\n## Done when\n- The list is sorted.'
PI_B2=$'Benefit: the export works.\n## Cause\nCard two: the export\n## Done when\n- It lands.\n\nDepends on: @1'
PI_B3=$'Benefit: the rest lands.\n## Cause\nThe rest of the plan.\n## Done when\n- It lands.\n\nDepends on: @1, @2'

# D1: the plan's item of line 5 is in no body (the body has "Date", and case counts). Bug caught: the filing went on
# with a plan item that no issue carries. The command files nothing, exits 1 and names the item with its plan line;
# the fenced item and the `## Not filed` item are not named.
t_planmissing() {
  setup "[$(issue 10 2026-11-01)]"
  planfile "$T/$CASE/plan.md"
  loop planissues "$T/$CASE/plan.md" 'One' "${PI_B1/by date/by Date}" 'Two' "$PI_B2" 'Three' "$PI_B3" > "$T/$CASE/out" 2>&1; RC=$?
  [ "$RC" = 1 ] && [ ! -s "$STUB/filed" ] && grep -qxF 'conveyor: plan line 5: Sort the list by date' "$T/$CASE/out" \
    && grep -qF '1 item(s) of the plan' "$T/$CASE/out" && ! grep -qE 'fenced|CSV|plan line [0-46-9]' "$T/$CASE/out" \
    || fail "planissues plan.md with the item of line 5 in no body did not exit 1 with nothing filed and only that item named (exit $RC): $(cat "$T/$CASE/out") $(cat "$STUB/filed" 2>&1)"
}

# D2: each item is in a body or in `## Not filed`. Bug caught: the issues were filed out of order, an `@<k>` went to
# GitHub as it was written (or as the wrong issue), a body had no `Plan:` line (or a hash not of the plan), an issue was
# not held or kept the built label, or the `## Not filed` item was not given back for the owner.
t_planfiles() {
  setup "[$(issue 10 2026-11-01)]"
  planfile "$T/$CASE/plan.md"
  loop planissues "$T/$CASE/plan.md" 'One' "$PI_B1" 'Two' "$PI_B2" 'Three' "$PI_B3" > "$T/$CASE/out" 2>&1; RC=$?
  [ "$RC" = 0 ] || fail "planissues plan.md with each item in a body failed (exit $RC): $(cat "$T/$CASE/out")"
  [ "$(jq -sc 'map([.number, .title, ([.body | scan("Depends on: [^\n]*")] | join(",")), (.body | split("\n") | last), (.labels | map(.name) | index("built") == null)])' "$STUB/filed")" \
    = '[[100101,"One","","Plan: plan.md 4f5ce0fd3a66",true],[100102,"Two","Depends on: #100101","Plan: plan.md 4f5ce0fd3a66",true],[100103,"Three","Depends on: #100101, #100102","Plan: plan.md 4f5ce0fd3a66",true]]' ] \
    || fail "planissues plan.md did not file the three issues in order, each @<k> as its number, each body ending with the Plan: line, with the built label off: $(cat "$STUB/filed")"
  [ "$(loop control | jq -c '.held | map(select(. > 100000))')" = '[100101,100102,100103]' ] && [ ! -s "$STUB/subs" ] \
    || fail "planissues plan.md did not hold each issue, or attached one to a parent: $(loop control | jq -c .held) $(cat "$STUB/subs" 2>&1)"
  grep -qF 'not filed, as the plan'\''s "## Not filed" section says (tell the owner): Export the list as CSV' "$T/$CASE/out" \
    || fail "planissues plan.md did not print the plan's Not filed item: $(cat "$T/$CASE/out")"
  # The Foreman's filing hook takes a plan as filed only from this line in the run's output, by the plan's absolute
  # path as this run read it (filing_plan.py): a path as the caller wrote it may be relative to another folder.
  grep -qxF "Plan filed: $(cd "$T/$CASE" && pwd -P)/plan.md 4f5ce0fd3a66" "$T/$CASE/out" || fail "planissues plan.md did not print its Plan filed: line with the plan's absolute path once filed: $(cat "$T/$CASE/out")"
}

# Each refusal files nothing. Bugs caught: an @<k> of an issue not before the body (k its own index) went to GitHub
# as it was written; `Depends on: @1oops` was filed as `#100101oops`, a line the engine's Depends-on reader refuses;
# a `## Not filed` bullet with a reworded item hid that item; a plan with no item, over 1 MiB, or
# missing passed every check; more than 40 issues were filed; a plan with 51 missing items printed every one, or no
# count.
t_planrefuse() {
  local p=$T/$CASE/plan.md i a=()
  setup "[$(issue 10 2026-11-01)]"
  planfile "$p"
  pi_refused() { # <exit> <text in the output> <what> <planissues arguments...>
    local rc want=$1 txt=$2 what=$3
    shift 3
    loop planissues "$@" > "$T/$CASE/out" 2>&1; rc=$?
    [ "$rc" = "$want" ] && [ ! -s "$STUB/filed" ] && grep -qF -- "$txt" "$T/$CASE/out" \
      || fail "planissues with $what did not exit $want with nothing filed and \"$txt\" (exit $rc): $(head -c 600 "$T/$CASE/out") $(cat "$STUB/filed" 2>&1)"
  }
  pi_refused 2 'issue 2: the line "Depends on: @2" names @2' 'body 2 naming @2' "$p" 'One' "$PI_B1" 'Two' "${PI_B2/@1/@2}" 'Three' "$PI_B3"
  pi_refused 2 'issue 2: the line "Depends on: @1oops" is not a list of @<k> and #N' 'body 2 naming @1oops' "$p" 'One' "$PI_B1" 'Two' "${PI_B2/@1/@1oops}" 'Three' "$PI_B3"
  printf '%s\n' '- Sort the list by date, reworded' >> "$p"
  pi_refused 2 'plan line 19: the "## Not filed" bullet "Sort the list by date, reworded" names no item' 'a Not filed bullet of no item' "$p" 'One' "$PI_B1"
  printf '%s\n' '# A plan' 'Prose only.' '```' '- fenced' '```' > "$p"
  pi_refused 2 'has no item' 'a plan with no item' "$p" 'One' "$PI_B1"
  head -c 1048577 /dev/zero | tr '\0' 'x' > "$p"
  pi_refused 2 'is over 1 MiB' 'a plan of 1 MiB and one byte' "$p" 'One' "$PI_B1"
  pi_refused 2 'is not a plan file that can be read' 'a plan file that is not there' "$T/$CASE/none.md" 'One' "$PI_B1"
  planfile "$p"
  for i in $(seq 41); do a+=("Issue $i" "$PI_B1"); done
  pi_refused 2 'at most 40 issues' '41 issues' "$p" "${a[@]}"
  for i in $(seq 51); do echo "- Missing item $i"; done > "$p"
  pi_refused 1 'conveyor: planissues: 51 item(s) of the plan' 'a plan of 51 missing items' "$p" 'One' "$PI_B1"
  [ "$(grep -c '^conveyor: plan line ' "$T/$CASE/out")" = 50 ] && grep -qxF 'conveyor: plan line 50: Missing item 50' "$T/$CASE/out" \
    || fail "planissues with 51 missing items did not print the first 50 with their plan lines: $(head -c 600 "$T/$CASE/out")"
  # Bug caught: only the plan's base name was checked for control characters, so a plan in a folder whose name holds a
  # line break and a copied receipt of another plan was filed, and its Plan filed: line printed that receipt as a line
  # of its own, which the filing hook took as proof that the other plan was filed.
  i=$T/$CASE/$'x\nPlan filed: '$T/$CASE/open.md' 0123456789ab\ny'
  mkdir -p "$i" && planfile "$i/plan.md"
  pi_refused 2 'is not a plan file that can be read' 'a plan in a folder whose name holds a line break' "$i/plan.md" 'One' "$PI_B1" 'Two' "$PI_B2" 'Three' "$PI_B3"
  ! grep -q '^Plan filed:' "$T/$CASE/out" || fail "planissues of a plan in a folder whose name holds a line break printed a Plan filed: line: $(head -c 600 "$T/$CASE/out")"
  unset -f pi_refused
}

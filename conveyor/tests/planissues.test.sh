#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: `conveyor.sh planissues <plan-file> <title> <body>...` (planissues() and heldissues(),
# commands/parts.sh), the Foreman's filing of the issues of an approved plan, on the stub gh of the parts tests ($STUB/filed,
# a line per issue filed, numbered from 100101). The bug they catch: the Foreman filed a plan's issues one at a time,
# and no step compared the bodies with the plan, so issues that dropped items of the approved plan were filed. With
# `--mockup <file>` it also checks that the bodies' `Mockup lines:` ranges build each control the mockup draws.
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
  # #2801: a body with no `Labels:` line is a feature. Bug caught: each issue of a plan got the pack's type label (bug),
  # and so the bug check on main's code that a feature card does not need.
  [ "$(jq -sc 'map(.labels | map(.name) | index("bug"))' "$STUB/filed")" = '[null,null,null]' ] \
    || fail "planissues plan.md filed a body with no Labels: line with the bug label: $(cat "$STUB/filed")"
  grep -qF 'not filed, as the plan'\''s "## Not filed" section says (tell the owner): Export the list as CSV' "$T/$CASE/out" \
    || fail "planissues plan.md did not print the plan's Not filed item: $(cat "$T/$CASE/out")"
  # The Foreman's filing hook takes a plan as filed only from this line in the run's output, by the plan's absolute
  # path as this run read it (filing_plan.py): a path as the caller wrote it may be relative to another folder.
  grep -qxF "Plan filed: $(cd "$T/$CASE" && pwd -P)/plan.md 4f5ce0fd3a66" "$T/$CASE/out" || fail "planissues plan.md did not print its Plan filed: line with the plan's absolute path once filed: $(cat "$T/$CASE/out")"
}

# #2801: a body's `Labels:` line gives its labels. Issue one asks for the type label; issue two names area:engine,
# though the first file it names is in area:docs. Bugs caught: the area label came only from the first file a body
# names, so a plan's engine card that named a Board file first was filed as a Board card; and a body could not ask
# for the type label. A `Labels:` line in a fenced block is an example, not read.
t_planlabels() {
  setup "[$(issue 10 2026-11-01)]"
  tune --argjson m '{"paths": {"lib/": "area:engine", "docs/": "area:docs"}, "other": "area:plugin"}' '.labels.areaPaths = $m'
  planfile "$T/$CASE/plan.md"
  loop planissues "$T/$CASE/plan.md" 'One' "$PI_B1"$'\n\nLabels: bug' \
    'Two' $'See `docs/a.md` and `lib/b.sh`.\n'"$PI_B2"$'\n```\nLabels: area:docs\n```\n  Labels: area:engine' 'Three' "$PI_B3" > "$T/$CASE/out" 2>&1; RC=$?
  [ "$RC" = 0 ] && [ "$(jq -sc 'map(.labels | map(.name) | map(select(. == "bug" or startswith("area:"))))' "$STUB/filed")" \
    = '[["bug","area:plugin"],["area:engine"],["area:plugin"]]' ] \
    || fail "planissues with Labels: bug on body one and Labels: area:engine on body two did not file those labels (exit $RC): $(cat "$T/$CASE/out") $(cat "$STUB/filed" 2>&1)"
}

# Each refusal files nothing. Bugs caught: an @<k> of an issue not before the body (k its own index) went to GitHub
# as it was written; `Depends on: @1oops` was filed as `#100101oops`, a line the engine's Depends-on reader refuses;
# a `## Not filed` bullet with a reworded item hid that item; a plan with no item, over 1 MiB, or
# missing passed every check; more than 40 issues were filed; a plan with 51 missing items printed every one, or no
# count.
pi_refused() { # <exit> <text in the output> <what> <planissues arguments...>
  local rc want=$1 txt=$2 what=$3
  shift 3
  loop planissues "$@" > "$T/$CASE/out" 2>&1; rc=$?
  [ "$rc" = "$want" ] && [ ! -s "$STUB/filed" ] && grep -qF -- "$txt" "$T/$CASE/out" \
    || fail "planissues with $what did not exit $want with nothing filed and \"$txt\" (exit $rc): $(head -c 600 "$T/$CASE/out") $(cat "$STUB/filed" 2>&1)"
}
t_planrefuse() {
  local p=$T/$CASE/plan.md i a=()
  setup "[$(issue 10 2026-11-01)]"
  planfile "$p"
  pi_refused 2 'issue 2: the line "Depends on: @2" names @2' 'body 2 naming @2' "$p" 'One' "$PI_B1" 'Two' "${PI_B2/@1/@2}" 'Three' "$PI_B3"
  pi_refused 2 'issue 2: the line "Depends on: @1oops" is not a list of @<k> and #N' 'body 2 naming @1oops' "$p" 'One' "$PI_B1" 'Two' "${PI_B2/@1/@1oops}" 'Three' "$PI_B3"
  # #2801: a `Labels:` line is read only in the shape it knows. Bug caught: a label it does not know, or a second area
  # label, went to GitHub, or a second `Labels:` line was ignored.
  pi_refused 2 'issue 2: the line "Labels: wontfix" is not a comma-separated list' 'Labels: wontfix' "$p" 'One' "$PI_B1" 'Two' "$PI_B2"$'\nLabels: wontfix' 'Three' "$PI_B3"
  pi_refused 2 'issue 1: the line "Labels: area:a, area:b" is not' 'two area labels' "$p" 'One' "$PI_B1"$'\nLabels: area:a, area:b' 'Two' "$PI_B2" 'Three' "$PI_B3"
  pi_refused 2 'issue 1: the line "Labels: bug," is not' 'a trailing comma' "$p" 'One' "$PI_B1"$'\nLabels: bug,' 'Two' "$PI_B2" 'Three' "$PI_B3"
  pi_refused 2 'issue 3 has 2 lines that start with "Labels:"' 'two Labels: lines' "$p" 'One' "$PI_B1" 'Two' "$PI_B2" 'Three' "$PI_B3"$'\nLabels: bug\nLabels: area:x'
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
}

# The mockup: 9 lines, those that draw a control 3 (nav), 4 (a button with runs of spaces), 6 (an <a> in a script's
# template string) and 7 (role="tab"); not 2 (<html>, <body>) nor 8 (<abbr>, which only starts with <a). The plan names
# it, and its "Mockup not built:" line gives line 7.
mockfile() { # <path>
  printf '%s\n' '<!doctype html>' '<html><body>' '<NAV class="top">' '  <button   id="save">Save</button>' '<p>Text</p>' \
    '<script>const v = `<a href="#x">Go</a>`;</script>' '<div role="tab">Tab</div>' '<abbr>Not a control</abbr>' '</body></html>' > "$1"
}
mockplan() { # <path>
  planfile "$1"
  printf '%s\n' 'The mockup: mock.html' 'Mockup not built: M7' >> "$1"
}

# D1: the mockup's line 4 is in no body's range (body one has M3, body two M6). Bug caught: a mockup part that no issue
# builds was found only after its cards landed. The command files nothing, exits 1 and names line 4 with its text, its
# runs of white space made one space; the covered lines 3 and 6 and the not-built line 7 are not named.
t_planmockupmiss() {
  setup "[$(issue 10 2026-11-01)]"
  mockplan "$T/$CASE/plan.md" && mockfile "$T/$CASE/mock.html"
  loop planissues "$T/$CASE/plan.md" --mockup "$T/$CASE/mock.html" 'One' "$PI_B1"$'\nMockup lines: M3' 'Two' "$PI_B2"$'\nMockup lines: M6' 'Three' "$PI_B3" > "$T/$CASE/out" 2>&1; RC=$?
  [ "$RC" = 1 ] && [ ! -s "$STUB/filed" ] && grep -qxF 'conveyor: mockup line 4: <button id="save">Save</button>' "$T/$CASE/out" \
    && grep -qF 'planissues: 1 line(s) of the mockup' "$T/$CASE/out" && [ "$(grep -c '^conveyor: mockup line ' "$T/$CASE/out")" = 1 ] \
    || fail "planissues --mockup with mockup line 4 in no range did not exit 1 with nothing filed and only line 4 named (exit $RC): $(cat "$T/$CASE/out") $(cat "$STUB/filed" 2>&1)"
}

# `--mockup -`: the mockup comes on stdin, as the Foreman's ask sends a file of its own machine to a project run over
# ssh. Bug caught: planissues took `-` for a file name and refused the mockup the Foreman saved on its own machine, so
# the documented filing failed. The mockup on stdin is checked as a file is: line 4 is named, nothing filed.
t_planmockupstdin() {
  setup "[$(issue 10 2026-11-01)]"
  mockplan "$T/$CASE/plan.md" && mockfile "$T/$CASE/mock.html"
  loop planissues "$T/$CASE/plan.md" --mockup - 'One' "$PI_B1"$'\nMockup lines: M3' 'Two' "$PI_B2"$'\nMockup lines: M6' 'Three' "$PI_B3" < "$T/$CASE/mock.html" > "$T/$CASE/out" 2>&1; RC=$?
  [ "$RC" = 1 ] && [ ! -s "$STUB/filed" ] && grep -qxF 'conveyor: mockup line 4: <button id="save">Save</button>' "$T/$CASE/out" \
    && grep -qF 'planissues: 1 line(s) of the mockup on stdin draw a control' "$T/$CASE/out" \
    || fail "planissues --mockup - with the mockup on stdin and line 4 in no range did not exit 1 with nothing filed and line 4 named (exit $RC): $(cat "$T/$CASE/out") $(cat "$STUB/filed" 2>&1)"
}

# D2: each control line is in a body's range (M3-4, and M5–6 with an en dash) or on "Mockup not built:". Bug caught:
# the option kept a valid plan from being filed, filed it in another way, or did not give the owner the parts the plan
# leaves out. The issues are filed as without the option, each body keeping its "Mockup lines:" line for the card.
t_planmockupfiles() {
  setup "[$(issue 10 2026-11-01)]"
  mockplan "$T/$CASE/plan.md" && mockfile "$T/$CASE/mock.html"
  loop planissues "$T/$CASE/plan.md" --mockup "$T/$CASE/mock.html" 'One' "$PI_B1"$'\nMockup lines: M3-4' 'Two' "$PI_B2"$'\nMockup lines: M5–6' 'Three' "$PI_B3" > "$T/$CASE/out" 2>&1; RC=$?
  [ "$RC" = 0 ] || fail "planissues --mockup with each control line covered failed (exit $RC): $(cat "$T/$CASE/out")"
  [ "$(jq -sc 'map([.number, .title, ([.body | scan("Mockup lines: [^\n]*")] | join(","))])' "$STUB/filed")" \
    = '[[100101,"One","Mockup lines: M3-4"],[100102,"Two","Mockup lines: M5–6"],[100103,"Three",""]]' ] \
    || fail "planissues --mockup did not file the three issues in order, each with its Mockup lines: line: $(cat "$STUB/filed")"
  grep -q '^Plan filed: ' "$T/$CASE/out" && grep -qxF 'conveyor: mockup not built, as the plan says (tell the owner): Mockup not built: M7' "$T/$CASE/out" \
    || fail "planissues --mockup did not print its Plan filed: line and the plan's Mockup not built: line: $(cat "$T/$CASE/out")"
}

# An awk stub in $STUB (first on the case's PATH, setup) that runs the real awk unless <test> holds on the value of one
# of its `-v` options; then it prints <error> on stderr and exits 2.
pi_awk() { # <bash test on "$a", the value of one -v option> <error>
  local real
  real=$(command -v awk) || fail "no awk on PATH"
  # stub: awk is not a program the shared stubs replace; this one stands for another awk, the real one runs otherwise.
  printf '#!/usr/bin/env bash\np=\nfor a; do if [ "$p" = -v ] && %s; then printf %%s\\\\n %q >&2; exit 2; fi; p=$a; done\nexec %q "$@"\n' "$1" "$2" "$real" > "$STUB/awk" \
    && chmod +x "$STUB/awk" || fail "the awk stub could not be written"
}

# D1, D3: the awk of macOS refuses a newline in a -v value ("awk: newline in string"), and the check passed its ranges
# (a line each) so. Bug caught: on macOS the check never ran its program, and a plan whose bodies have "Mockup lines:"
# lines was refused with an empty list of missing lines. With an awk that refuses so, three ranges (M3-4, M5–6, and
# the plan's M7) cover each control line, and the three issues are filed.
t_planmockupmacawk() {
  setup "[$(issue 10 2026-11-01)]"
  mockplan "$T/$CASE/plan.md" && mockfile "$T/$CASE/mock.html"
  pi_awk '[[ $a == *$'\''\n'\''* ]]' 'awk: newline in string 3 4'
  loop planissues "$T/$CASE/plan.md" --mockup "$T/$CASE/mock.html" 'One' "$PI_B1"$'\nMockup lines: M3-4' 'Two' "$PI_B2"$'\nMockup lines: M5–6' 'Three' "$PI_B3" > "$T/$CASE/out" 2>&1; RC=$?
  [ "$RC" = 0 ] && [ "$(jq -s length "$STUB/filed")" = 3 ] && grep -q '^Plan filed: ' "$T/$CASE/out" \
    || fail "planissues --mockup, with an awk that refuses a newline in a -v value, did not file the three issues (exit $RC): $(cat "$T/$CASE/out") $(cat "$STUB/filed" 2>&1)"
}

# D2: an awk that fails in the mockup check. Bug caught: its exit was not read, and its empty output was taken as a
# list of missing mockup lines with an empty count. The command now names the check and awk's error, exits 2 and
# files nothing.
t_planmockupawkfail() {
  setup "[$(issue 10 2026-11-01)]"
  mockplan "$T/$CASE/plan.md" && mockfile "$T/$CASE/mock.html"
  pi_awk '[[ $a == ctl=* ]]' 'awk: out of memory'
  loop planissues "$T/$CASE/plan.md" --mockup "$T/$CASE/mock.html" 'One' "$PI_B1"$'\nMockup lines: M3-4' 'Two' "$PI_B2"$'\nMockup lines: M5–6' 'Three' "$PI_B3" > "$T/$CASE/out" 2>&1; RC=$?
  [ "$RC" = 2 ] && [ ! -s "$STUB/filed" ] && grep -qF 'conveyor: planissues: the mockup check failed: awk: out of memory; nothing filed' "$T/$CASE/out" \
    && ! grep -q 'mockup line\|line(s) of the mockup' "$T/$CASE/out" \
    || fail "planissues --mockup, with an awk that exits 2 in the mockup check, did not exit 2 with nothing filed and awk's error named (exit $RC): $(cat "$T/$CASE/out") $(cat "$STUB/filed" 2>&1)"
}

# Each refusal of the mockup check files nothing. Bugs caught: a plan that names its mockup was filed with no
# --mockup, so no check ran; a range past the mockup's last line, below line 1 or backwards, a body with two "Mockup
# lines:" lines or a range in another form passed, so a body named lines it cannot build; a mockup that is not an
# HTML document, or is not there, passed; a plan's "Mockup not built:" line was not checked as a body's is; a mockup of
# 51 uncovered lines printed every one, a whole long line, or no count.
t_planmockuprefuse() {
  local p=$T/$CASE/plan.md k=$T/$CASE/mock.html i
  setup "[$(issue 10 2026-11-01)]"
  mockplan "$p" && mockfile "$k"
  pi_refused 2 'plan line 19 names an HTML file, so the plan has a mockup: give it with --mockup <file>' 'a plan that names mock.html and no --mockup' "$p" 'One' "$PI_B1" 'Two' "$PI_B2" 'Three' "$PI_B3"
  pi_refused 2 'issue 2: "Mockup lines: M6-10": the range M6-10 is not within lines 1 to 9 of the mockup' 'a range past the last line' "$p" --mockup "$k" 'One' "$PI_B1" 'Two' "$PI_B2"$'\nMockup lines: M6-10' 'Three' "$PI_B3"
  pi_refused 2 'the range M0-3 is not within lines 1 to 9' 'a range from line 0' "$p" --mockup "$k" 'One' "$PI_B1"$'\nMockup lines: M0-3' 'Two' "$PI_B2" 'Three' "$PI_B3"
  pi_refused 2 'the range M4-3 is not within lines 1 to 9' 'a backwards range' "$p" --mockup "$k" 'One' "$PI_B1"$'\nMockup lines: M4-3' 'Two' "$PI_B2" 'Three' "$PI_B3"
  pi_refused 2 '"3 to 4" is not M<a>-<b> or M<a>' 'a range with no M' "$p" --mockup "$k" 'One' "$PI_B1"$'\nMockup lines: M1, 3 to 4' 'Two' "$PI_B2" 'Three' "$PI_B3"
  pi_refused 2 '"Mockup lines: M3," is not a comma-separated list' 'a list that ends in a comma' "$p" --mockup "$k" 'One' "$PI_B1"$'\nMockup lines: M3,' 'Two' "$PI_B2" 'Three' "$PI_B3"
  pi_refused 2 'issue 1 has 2 lines that start with "Mockup lines:", not one' 'two Mockup lines: lines in a body' "$p" --mockup "$k" 'One' "$PI_B1"$'\nMockup lines: M3\nMockup lines: M4' 'Two' "$PI_B2" 'Three' "$PI_B3"
  printf '%s\n' 'Mockup not built: M7-12' >> "$p"
  pi_refused 2 'plan line 21: "Mockup not built: M7-12": the range M7-12 is not within lines 1 to 9' "a plan's Mockup not built: range past the last line" "$p" --mockup "$k" 'One' "$PI_B1"$'\nMockup lines: M3-6' 'Two' "$PI_B2" 'Three' "$PI_B3"
  mockplan "$p"
  pi_refused 2 'is not a file that can be read' 'a mockup that is not there' "$p" --mockup "$T/$CASE/none.html" 'One' "$PI_B1" 'Two' "$PI_B2" 'Three' "$PI_B3"
  printf 'Not HTML\n<button>\n' > "$T/$CASE/text.html"
  pi_refused 2 'so it is not an HTML document' 'a mockup that is no HTML document' "$p" --mockup "$T/$CASE/text.html" 'One' "$PI_B1" 'Two' "$PI_B2" 'Three' "$PI_B3"
  planfile "$p" # no "Mockup not built:" line: each control line of the mockups below is uncovered
  { echo '<html>'; for i in $(seq 50); do echo "<button>$i</button>"; done; printf '<h2>%s</h2>\n' "$(printf 'x%.0s' $(seq 150))"; } > "$k"
  pi_refused 1 'planissues: 51 line(s) of the mockup' 'a mockup of 51 uncovered control lines' "$p" --mockup "$k" 'One' "$PI_B1" 'Two' "$PI_B2" 'Three' "$PI_B3"
  [ "$(grep -c '^conveyor: mockup line ' "$T/$CASE/out")" = 50 ] && grep -qxF 'conveyor: mockup line 51: <button>50</button>' "$T/$CASE/out" \
    && ! grep -q 'mockup line 52' "$T/$CASE/out" \
    || fail "planissues --mockup with 51 uncovered lines did not print the first 50 with their line numbers: $(head -c 600 "$T/$CASE/out")"
  printf '<html>\n<h2>%s</h2>\n' "$(printf 'x%.0s' $(seq 150))" > "$k"
  pi_refused 1 'planissues: 1 line(s) of the mockup' 'a mockup of one long uncovered line' "$p" --mockup "$k" 'One' "$PI_B1" 'Two' "$PI_B2" 'Three' "$PI_B3"
  grep -qxF "conveyor: mockup line 2: <h2>$(printf 'x%.0s' $(seq 96))" "$T/$CASE/out" \
    || fail "planissues --mockup did not cut a long uncovered line to its first 100 characters: $(head -c 600 "$T/$CASE/out")"
}

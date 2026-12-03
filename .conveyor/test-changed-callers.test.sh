#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Issue 1775. With no coverage map (or a function it does not hold), a change to functions alone of an engine shell
# file ran every case file of the file's area, though most of them never reach the function (#1696 ran 63 test files).
# test-changed.sh's callersof runs, in its place, the case files that name a changed function or a function that
# calls it, and of a command script that calls it (in its functions or outside them), the case files that run its
# commands, however many callers it has (issue 1830); a change outside any function still runs by the area. A
# function the map holds, though changed since the trace, runs the map's cases and not callersof's. The shared setup
# is in test-changed.lib.sh.
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
# shellcheck disable=SC2034 # ROOT is read by test-changed.lib.sh
ROOT=$(dirname "$HERE")
. "$HERE/test-changed.lib.sh"

# cfix [callers]: the scratch repository (R) with an area w of four engine files and six case files, and no
# coverage map. lib/w.sh's target() is called by helper() there, by the code of commands/go.sh outside its
# functions, the script of `conveyor.sh go`, and by upmain(), the entry function of commands/up.sh, the script of
# `conveyor.sh up`; wone names target, wtwo names helper, wcmd runs `conveyor.sh go`, wup runs `conveyor.sh up`, wthree
# names other() and wfour names none. With <callers>, lib/v.sh has that many more functions that call target.
cfix() {
  local i
  mkdir -p "$R/conveyor/lib" "$R/conveyor/commands"
  printf '%s\n' '{"area": "boot", "file": "conveyor/conveyor.sh"}' '{"area": "boot", "file": "conveyor/lib/portable.sh"}' \
    '{"area": "boot", "test": "b.test.sh"}' '{"area": "w", "file": "conveyor/lib/w.sh"}' '{"area": "w", "file": "conveyor/lib/v.sh"}' \
    '{"area": "w", "file": "conveyor/commands/go.sh"}' '{"area": "w", "file": "conveyor/commands/up.sh"}' \
    >> "$R/.conveyor/engine-areas.json"
  for i in wone wtwo wthree wfour wcmd wup; do
    echo "{\"area\": \"w\", \"test\": \"$i.test.sh\"}" >> "$R/.conveyor/engine-areas.json"
  done
  printf '%s\n' '#!/usr/bin/env bash' 'cmd go go.sh '"'go'" 'cmd up up.sh '"'up'" > "$R/conveyor/conveyor.sh"
  printf 'pfx() {\n  :\n}\n' > "$R/conveyor/lib/portable.sh"
  printf '%s\n' 'export W=1' 'target() {' '  echo one' '}' 'helper() {' '  target' '}' 'other() {' '  echo other' '}' > "$R/conveyor/lib/w.sh"
  : > "$R/conveyor/lib/v.sh"
  for ((i = 0; i < ${1:-0}; i++)); do printf 'v%s() {\n  target\n}\n' "$i" >> "$R/conveyor/lib/v.sh"; done
  printf '%s\n' '. "$HERE/lib/w.sh"' 'target' > "$R/conveyor/commands/go.sh"
  printf '%s\n' '. "$HERE/lib/w.sh"' 'upmain() {' '  target' '}' 'upmain "$@"' > "$R/conveyor/commands/up.sh"
  printf 't_wone() {\n  target\n}\n' > "$R/conveyor/tests/wone.test.sh"
  printf 't_wtwo() {\n  helper\n}\n' > "$R/conveyor/tests/wtwo.test.sh"
  printf 't_wthree() {\n  other\n}\n' > "$R/conveyor/tests/wthree.test.sh"
  printf 't_wfour() {\n  :\n}\n' > "$R/conveyor/tests/wfour.test.sh"
  printf 't_wcmd() {\n  bash "$HERE/conveyor.sh" go\n}\n' > "$R/conveyor/tests/wcmd.test.sh"
  printf 't_wup() {\n  bash "$HERE/conveyor.sh" up\n}\n' > "$R/conveyor/tests/wup.test.sh"
  git -C "$R" add -A && git -C "$R" commit -qm callers
}
# edit <sed program>: lib/w.sh changed so, in the worktree. A change of code, not of a text alone (textonly).
edit() { sed "$1" "$R/conveyor/lib/w.sh" > "$T/e" && cat "$T/e" > "$R/conveyor/lib/w.sh"; }

# Bug: target() changed ran all five case files of area w. It runs those that name it (wone) or helper(), its caller
# (wtwo), wcmd, which runs the command whose script calls it outside its functions, and wup, which runs the command
# whose entry function upmain() calls it (bug: no test names upmain, so wup did not run); not wthree or wfour; and the
# run says callersof picked them.
p_callers() {
  cfix; edit 's/echo one/: one/'; got=$(ran)
  [ "$got" = "wcmd wone wtwo wup" ] && [ "$(cat "$T/rc")" = 0 ] \
    && ok "a changed function runs the case files that name it, its caller or its command, not the rest of its area" \
    || no "lib/w.sh target() changed: ran '$got', want 'wcmd wone wtwo wup', exit $(cat "$T/rc"): $(cat "$T/out")"
  grep -qxF 'coverage map rule: conveyor/lib/w.sh target(): callersof' "$T/out" \
    && ok "the run says callersof picked the changed function's tests" || no "lib/w.sh target() changed: no callersof rule line: $(cat "$T/out")"
  # The list mode hands the loop the same case files (CONVEYOR_TEST_ALSO). Bug it catches: the loop takes a file of
  # the list into a card's list only when the area or a link gives it already, so a caller's test outside them never
  # ran (a change to slot_take() of lib/slots.sh, and machinehold.test.sh).
  (cd "$R" && CONVEYOR_TEST_LIST=$T/list CONVEYOR_TEST_ALSO=$T/also bash .conveyor/test-changed.sh) > "$T/out" 2>&1
  got=$(sed 's|^conveyor/tests/||; s|[.]test[.]sh$||' "$T/also" 2>&1 | paste -sd ' ' -)
  [ "$got" = "wcmd wone wtwo wup" ] && ok "the list mode hands the loop the case files callersof picked" \
    || no "lib/w.sh target() changed, CONVEYOR_TEST_LIST and CONVEYOR_TEST_ALSO set: the file of CONVEYOR_TEST_ALSO holds '$got', want 'wcmd wone wtwo wup': $(cat "$T/out")"
}
# Bug it catches: a case file that runs a caller's command went to the loop (CONVEYOR_TEST_ALSO) only when no earlier
# pick had put it in area: a change outside the functions of commands/go.sh (its area w, wcmd and wup with it) and to
# target() of lib/w.sh handed the loop wone and wtwo alone, so the loop's cap could drop the command cases.
p_callersalso() {
  cfix; echo 'export G=1' >> "$R/conveyor/commands/go.sh"; edit 's/echo one/: one/'
  (cd "$R" && CONVEYOR_TEST_LIST=$T/list CONVEYOR_TEST_ALSO=$T/also bash .conveyor/test-changed.sh) > "$T/out" 2>&1
  got=$(sed 's|^conveyor/tests/||; s|[.]test[.]sh$||' "$T/also" 2>&1 | paste -sd ' ' -)
  [ "$got" = "wcmd wone wtwo wup" ] && ok "the list mode hands the loop the command cases callersof picked, though the area held them" \
    || no "commands/go.sh 'export G=1' added and lib/w.sh target() changed, CONVEYOR_TEST_LIST and CONVEYOR_TEST_ALSO set: the file of CONVEYOR_TEST_ALSO holds '$got', want 'wcmd wone wtwo wup': $(cat "$T/out")"
}
# Issue 1830 (the owner's order, in place of issue 1775's cap of 25 callers): a function with 26 callers (cfix 24 is
# helper(), v0 to v23 and upmain() of commands/up.sh) runs its callers' case files as one with two does, not its area.
# Bug it catches: the cap ran the whole area, so a change to a helper many functions call (cardland.sh: 86 files) ran
# every case file of it; here wthree and wfour, which reach no caller.
p_callersmany() {
  cfix 24; edit 's/echo one/: one/'; got=$(ran)
  [ "$got" = "wcmd wone wtwo wup" ] && [ "$(cat "$T/rc")" = 0 ] \
    && ok "a changed function with 26 callers runs its callers' case files, not its area" \
    || no "lib/w.sh target() with 26 callers changed: ran '$got', want 'wcmd wone wtwo wup', exit $(cat "$T/rc"): $(cat "$T/out")"
  grep -qxF 'coverage map rule: conveyor/lib/w.sh target(): callersof' "$T/out" \
    && ok "the run says callersof picked the tests of a function with 26 callers" || no "26 callers: no callersof rule line: $(cat "$T/out")"
}
# A line outside every function runs when a command sources the file, so no caller can be named: the area runs.
p_callerstop() {
  cfix; edit 's/^export W=1$/export W=2/'; got=$(ran)
  [ "$got" = "wcmd wfour wone wthree wtwo wup" ] && [ "$(cat "$T/rc")" = 0 ] \
    && ok "a change outside any function runs its area's case files" \
    || no "lib/w.sh 'export W=1' changed to 'export W=2': ran '$got', want its area, exit $(cat "$T/rc"): $(cat "$T/out")"
  grep -qxF 'coverage map rule: conveyor/lib/w.sh, a change outside its functions: area' "$T/out" \
    && ok "the run says the area picked the tests of a change outside any function" || no "export W=2: no area rule line: $(cat "$T/out")"
  # Bug it catches: with no coverage map, covof fails before it reads the changed functions, and callersof reads
  # target() before it refuses the changed line outside it; test-changed.sh then put back the name covof never set,
  # so the area's line said `a change outside its functions` in place of target().
  edit 's/echo one/: one/'; got=$(ran)
  grep -qxF 'coverage map rule: conveyor/lib/w.sh target(): area' "$T/out" \
    && ok "the area's line names the changed function callersof read before it refused the change" \
    || no "lib/w.sh 'export W=2' and target() changed, no coverage map: no 'target(): area' rule line: $(cat "$T/out")"
}

# Issue 1830 (the owner's order): conveyor.sh and portable.sh run in every case, so a call of a changed function
# there named no caller and ran the file's whole area. Bug it catches: target(), also called at start-up by a line of
# conveyor.sh and one of portable.sh, ran every case file of area w (wthree and wfour reach no caller); it runs its
# callers' case files, as p_callers.
p_callersstartup() {
  cfix; printf '%s\n' 'target' >> "$R/conveyor/conveyor.sh"; printf '%s\n' 'target' >> "$R/conveyor/lib/portable.sh"
  git -C "$R" add -A && git -C "$R" commit -qm startup
  edit 's/echo one/: one/'; got=$(ran)
  [ "$got" = "wcmd wone wtwo wup" ] && [ "$(cat "$T/rc")" = 0 ] \
    && ok "a changed function conveyor.sh and portable.sh call at start-up runs its callers' case files, not its area" \
    || no "lib/w.sh target(), called at start-up, changed: ran '$got', want 'wcmd wone wtwo wup', exit $(cat "$T/rc"): $(cat "$T/out")"
}
# Bug it catches: a function conveyor.sh's command table names (go(), as `cmd go go.sh`) ran the file's whole area.
# It runs the case file that runs that command (wcmd), and no other.
p_callerstable() {
  cfix; printf '%s\n' 'go() {' '  echo go' '}' >> "$R/conveyor/lib/w.sh"; git -C "$R" add -A && git -C "$R" commit -qm go
  edit 's/echo go/: go/'; got=$(ran)
  [ "$got" = "wcmd" ] && [ "$(cat "$T/rc")" = 0 ] \
    && ok "a changed function conveyor.sh's command table names runs the case files of that command" \
    || no "lib/w.sh go(), a command of the table, changed: ran '$got', want 'wcmd', exit $(cat "$T/rc"): $(cat "$T/out")"
}

# Bug it catches: a Board test file whose `//` comment holds the name of a changed function ran (two of them on card
# 1829, for the word `verdicts`). One that calls nothing of target() but names it in a comment is not listed; one
# that names it in code is.
p_callerscomment() {
  cfix; mkdir -p "$R/.claude/scripts/__tests__"
  printf '%s\n' '// target is drawn by the page' "test('x', () => {});" > "$R/.claude/scripts/__tests__/wnote.test.mjs"
  printf '%s\n' "test('y', () => run('target'));" > "$R/.claude/scripts/__tests__/wcode.test.mjs"
  git -C "$R" add -A && git -C "$R" commit -qm board; edit 's/echo one/: one/'
  (cd "$R" && CONVEYOR_TEST_LIST=$T/list bash .conveyor/test-changed.sh) > "$T/out" 2>&1
  grep -qxF .claude/scripts/__tests__/wcode.test.mjs "$T/list" && ! grep -qF wnote.test.mjs "$T/list" \
    && ok "a Board test that names a changed function in a // comment alone is not selected" \
    || no "lib/w.sh target() changed: the list is '$(paste -sd ' ' "$T/list" 2>&1)', want wcode.test.mjs and not wnote.test.mjs: $(cat "$T/out")"
}

# Issue 1829. Bug it catches: a change to a page ran none of the cases that read it (on the engine, a change to
# docs/cards.md ran no case of healskinds, lintgate, recshut or review, each of which reads a sentence of it). A
# change to docs/page.md runs wdoc, the case of wdoc.test.sh that names its path, not the file's other cases, and
# lists wall.test.mjs, which reads each page of the folder, not wnone.test.mjs, which names it in a comment, nor
# wother.test.mjs, which names another page whose path ends with its path. A change to note.md, a page in the root,
# runs wroot, which reads it from the checkout, not wscratch, which writes a note.md of its own scratch checkout, and
# lists tool/wtool.test.sh, which reads it under the SRC it sets to the folder above its own. wscrpage writes a
# docs/page.md of a scratch checkout: no mention. With passes on record, wpass.test.mjs, whose last pass read
# docs/page.md, is listed, and wnopass.test.mjs, whose last pass did not, is not, though both name it in code. Bug
# these catch: on card 1819, 4 test files that write a conveyor/README.md of their own scratch checkout were selected
# for a change to the engine's, though the last pass of each names what it read, and not that page.
p_doctests() {
  local g='*.md'
  cfix; mkdir -p "$R/docs" "$R/more/docs" "$R/.claude/scripts/__tests__"; echo page > "$R/docs/page.md"; echo other > "$R/more/docs/page.md"; echo note > "$R/note.md"
  printf '%s\n' 't_wdoc() {' '  grep -q page "$SRC/../docs/page.md"' '}' 't_wplain() {' '  :' '}' \
    't_wroot() {' '  grep -q note "$SRC/../note.md"' '}' 't_wscratch() {' '  echo x > "$R/note.md"' '}' \
    't_wscrpage() {' '  echo x > "$R/docs/page.md"' '}' > "$R/conveyor/tests/wdoc.test.sh"
  mkdir -p "$R/tool" "$T/state"; printf '%s\n' 'SRC=$(cd "$(dirname "$0")/.." && pwd -P)' 'grep -q note "$SRC/note.md"' > "$R/tool/wtool.test.sh"
  for g in wpass wnopass; do printf '%s\n' "test('p', () => read('docs/page.md'));" > "$R/.claude/scripts/__tests__/$g.test.mjs"; done; g='*.md'
  printf '#!/usr/bin/env bash\n[ "${1:-}" != state-dir ] || echo "%s"\n' "$T/state" > "$R/conveyor/conveyor.sh"
  printf 'h1\tc0\t.claude/scripts/__tests__/%s\n' $'wpass.test.mjs\tdocs/page.md\tlib/a.js' $'wnopass.test.mjs\tlib/a.js' > "$T/state/testpasses.tsv"
  echo '{"area": "w", "test": "wdoc.test.sh"}' >> "$R/.conveyor/engine-areas.json"
  printf '%s\n' "for (const p of glob('docs/$g')) test(p, () => {});" > "$R/.claude/scripts/__tests__/wall.test.mjs"
  printf '%s\n' '// docs/page.md is the guide' "test('z', () => {});" > "$R/.claude/scripts/__tests__/wnone.test.mjs"
  printf '%s\n' "test('o', () => read('more/docs/page.md'));" > "$R/.claude/scripts/__tests__/wother.test.mjs"
  git -C "$R" add -A && git -C "$R" commit -qm page; echo more >> "$R/docs/page.md"
  (cd "$R" && CONVEYOR_TEST_LIST=$T/list bash .conveyor/test-changed.sh) > "$T/out" 2>&1
  grep -qxF conveyor/tests/wdoc.test.sh "$T/list" && grep -qxF .claude/scripts/__tests__/wall.test.mjs "$T/list" && ! grep -qF -e wnone.test.mjs -e wother.test.mjs "$T/list" \
    && ok "a changed page lists the test files that name its path or its folder's pages" \
    || no "docs/page.md changed: the list is '$(paste -sd ' ' "$T/list" 2>&1)', want wdoc.test.sh and wall.test.mjs, not wnone.test.mjs or wother.test.mjs: $(cat "$T/out")"
  # The loop is handed the same tests with their cases (CONVEYOR_TEST_ALSO), and a one-file run that gets a case back
  # from the loop (CONVEYOR_TEST_CASES) runs it alone, though the loop's list names the file. Bug it catches: a card
  # that changed only a page ran none of the cases that read it, as the loop takes a file this script adds only into
  # a list of more than 5 files that this script narrowed.
  (cd "$R" && CONVEYOR_TEST_LIST=$T/list2 CONVEYOR_TEST_ALSO=$T/also bash .conveyor/test-changed.sh) > "$T/out" 2>&1
  grep -qxF $'conveyor/tests/wdoc.test.sh\twdoc' "$T/also" && grep -qxF .claude/scripts/__tests__/wall.test.mjs "$T/also" \
    && [ "$(grep -c wdoc.test.sh "$T/also")" = 1 ] && ! grep -qF -e wnone.test.mjs -e wnopass.test.mjs "$T/also" \
    && ok "the list mode hands the loop the tests of a changed page, a case file with the cases that name it" \
    || no "docs/page.md changed: the file of CONVEYOR_TEST_ALSO holds '$(paste -sd ' ' "$T/also" 2>&1)': $(cat "$T/out")"
  rm -rf "$T/log"; mkdir "$T/log"; echo conveyor/tests/wdoc.test.sh > "$T/fl"
  (cd "$R" && CONVEYOR_TEST_LOG=$T/log CONVEYOR_TEST_FILELIST=$T/fl CONVEYOR_TEST_CASES=$'conveyor/tests/wdoc.test.sh\twdoc' \
    bash .conveyor/test-changed.sh --file conveyor/tests/wdoc.test.sh) > "$T/out" 2>&1
  got=$(sed -n 's/^TESTRUN case\tconveyor\/tests\/wdoc.test.sh\t//p' "$T/log/test-changed.log" | paste -sd ' ' -)
  [ "$got" = wdoc ] && ok "a one-file run that the loop gives the case back runs that case alone" \
    || no "docs/page.md changed, wdoc.test.sh on the loop's list with the case wdoc: it ran '$got': $(cat "$T/out")"
  grep -qxF .claude/scripts/__tests__/wpass.test.mjs "$T/list" && ! grep -qF wnopass.test.mjs "$T/list" \
    && ok "a test file whose last pass did not read the changed page is not selected for naming it" \
    || no "docs/page.md changed, passes on record: the list is '$(paste -sd ' ' "$T/list" 2>&1)', want wpass.test.mjs and not wnopass.test.mjs: $(cat "$T/out")"
  # <page>: the cases a one-file run of wdoc.test.sh runs for the change to it.
  onepage() {
    rm -rf "$T/log"; mkdir "$T/log"
    (cd "$R" && CONVEYOR_TEST_LOG=$T/log bash .conveyor/test-changed.sh --file conveyor/tests/wdoc.test.sh) > "$T/out" 2>&1
    sed -n 's/^TESTRUN case\tconveyor\/tests\/wdoc.test.sh\t//p' "$T/log/test-changed.log" | paste -sd ' ' -
  }
  got=$(onepage)
  [ "$got" = wdoc ] && ok "a run of the case file runs the case that names the changed page, not the file's other cases" \
    || no "docs/page.md changed, wdoc.test.sh run alone: it ran '$got', want wdoc alone: $(cat "$T/out")"
  git -C "$R" checkout -q -- docs/page.md; echo more >> "$R/note.md"; got=$(onepage)
  [ "$got" = wroot ] && ok "a changed page in the root runs the case that reads it from the checkout, not one that writes its own" \
    || no "note.md changed, wdoc.test.sh run alone: it ran '$got', want wroot alone: $(cat "$T/out")"
  (cd "$R" && CONVEYOR_TEST_LIST=$T/list bash .conveyor/test-changed.sh) > "$T/out" 2>&1
  grep -qxF tool/wtool.test.sh "$T/list" && ok "a test file that reads the page under the variable it sets to a folder of the checkout is selected" \
    || no "note.md changed: the list is '$(paste -sd ' ' "$T/list" 2>&1)', want tool/wtool.test.sh: $(cat "$T/out")"
}

# With a coverage map: it holds target() (case wone) and helper() (case wtwo), not other(); wfour.test.sh names fresh().
# Main changes target() after the trace, so its row's sum differs (a stale row). Bug it catches: a stale row also ran
# the tests callersof gives (wcmd, wtwo, wup) and handed them to the loop (CONVEYOR_TEST_ALSO), though the map's row
# still names the cases that reach target(); it runs the map's case alone. A function the map does not hold (other())
# and one the change adds that no mapped function calls (fresh()) still run the tests callersof gives.
p_callersstale() {
  cfix; printf 't_wfour() {\n  fresh\n}\n' > "$R/conveyor/tests/wfour.test.sh"
  (cd "$R" && { echo '{"traced": "2026-11-01T00:00:00Z"}'
    bash .conveyor/test-changed.sh --funcs conveyor/lib/w.sh | jq -cR 'split("\t") | select(.[0] != "other")
      | {file: "conveyor/lib/w.sh", fn: .[0], sum: .[1], units: {target: [1], helper: [2]}[.[0]]}'
    jq -cn '{testfile: 1, path: "conveyor/conveyor.test.sh"}, {unit: 1, testfile: 1, case: "wone"}, {unit: 2, testfile: 1, case: "wtwo"}'
  } > .conveyor/coverage.jsonl) || no "the coverage map could not be written"
  git -C "$R" add -A && git -C "$R" commit -qm cover; edit 's/echo one/echo uno/'; git -C "$R" commit -qam main
  edit 's/echo uno/: uno/'; got=$(ran)
  [ "$got" = wone ] && [ "$(cat "$T/rc")" = 0 ] && grep -qxF 'coverage map rule: conveyor/lib/w.sh target(): covof' "$T/out" \
    && ok "a function changed since the trace runs the cases its stale coverage row lists, not the tests callersof gives" \
    || no "lib/w.sh target() changed on main after the trace, then 'echo uno' to ': uno': ran '$got', want 'wone' by covof, exit $(cat "$T/rc"): $(cat "$T/out")"
  (cd "$R" && CONVEYOR_TEST_LIST=$T/list CONVEYOR_TEST_ALSO=$T/also bash .conveyor/test-changed.sh) > "$T/out" 2>&1
  # The file is there and empty: no test of callersof's, wone.test.sh included. Bug it catches: a check of wcmd, wtwo and
  # wup alone passed a file that held wone.test.sh, and a missing file (grep's exit 2) passed too.
  [ -f "$T/also" ] && ! grep -q . "$T/also" \
    && ok "the list mode hands the loop none of the tests callersof gives for a stale coverage row" \
    || no "lib/w.sh target() changed on main after the trace, then 'echo uno' to ': uno', CONVEYOR_TEST_LIST and CONVEYOR_TEST_ALSO set: the file of CONVEYOR_TEST_ALSO holds '$(paste -sd ' ' "$T/also" 2>&1)', want it there and empty: $(cat "$T/out")"
  git -C "$R" checkout -q -- conveyor/lib/w.sh; edit 's/echo other/: other/'; got=$(ran)
  [ "$got" = wthree ] && grep -qxF 'coverage map rule: conveyor/lib/w.sh other(): callersof' "$T/out" \
    && ok "a changed function the coverage map does not hold runs the tests callersof gives" \
    || no "lib/w.sh other(), not in the map, 'echo other' to ': other': ran '$got', want 'wthree' by callersof: $(cat "$T/out")"
  # Bug it catches: a change to a stale mapped function and to one the map does not hold, in the same file, failed the
  # map as a whole, so callersof picked for both (wcmd, wtwo, wup for target()) and the map's case wone ran by chance.
  # The mapped function keeps the map's cases; the other alone gets callersof's tests.
  edit 's/echo uno/: uno/'; got=$(ran)
  [ "$got" = "wone wthree" ] && grep -qxF 'coverage map rule: conveyor/lib/w.sh target(): covof' "$T/out" \
    && grep -qxF 'coverage map rule: conveyor/lib/w.sh other(): callersof' "$T/out" \
    && ok "a stale mapped function changed with one the map does not hold runs the map's cases, the other callersof's" \
    || no "lib/w.sh target() (stale row) 'echo uno' to ': uno' and other() (no row) 'echo other' to ': other': ran '$got', want 'wone wthree', target() by covof, other() by callersof: $(cat "$T/out")"
  # The same with a function the change adds that no mapped function calls (fresh()): it gets callersof's tests alone.
  git -C "$R" checkout -q -- conveyor/lib/w.sh; edit 's/echo uno/: uno/'; printf 'fresh() {\n  echo fresh\n}\n' >> "$R/conveyor/lib/w.sh"; got=$(ran)
  [ "$got" = "wfour wone" ] && grep -qxF 'coverage map rule: conveyor/lib/w.sh target(): covof' "$T/out" \
    && grep -qxF 'coverage map rule: conveyor/lib/w.sh fresh(): callersof' "$T/out" \
    && ok "a stale mapped function changed with an added uncalled function runs the map's cases, the added one callersof's" \
    || no "lib/w.sh target() (stale row) 'echo uno' to ': uno' and fresh() added: ran '$got', want 'wfour wone', target() by covof, fresh() by callersof: $(cat "$T/out")"
  git -C "$R" checkout -q -- conveyor/lib/w.sh; printf 'fresh() {\n  echo fresh\n}\n' >> "$R/conveyor/lib/w.sh"; got=$(ran)
  [ "$got" = wfour ] && grep -qxF 'coverage map rule: conveyor/lib/w.sh fresh(): callersof' "$T/out" \
    && ok "a function the change adds that no mapped function calls runs the tests callersof gives" \
    || no "lib/w.sh fresh() added, called by no mapped function: ran '$got', want 'wfour' by callersof: $(cat "$T/out")"
  # As in the proof, the stale mapped function calls the one the map does not hold: target() calls other(), and
  # wfive.test.sh names target() but its stale row does not list it. Bug it catches: callersof for other() skipped its
  # caller target() as mapped, so wfive, a test that reaches other() through target(), did not run.
  git -C "$R" checkout -q -- conveyor/lib/w.sh; printf 't_wfive() {\n  target\n}\n' > "$R/conveyor/tests/wfive.test.sh"
  echo '{"area": "w", "test": "wfive.test.sh"}' >> "$R/.conveyor/engine-areas.json"; git -C "$R" add -A; git -C "$R" commit -qm wfive
  edit 's/echo uno/other/; s/echo other/: other/'; got=$(ran)
  [ "$got" = "wfive wone wthree" ] && grep -qxF 'coverage map rule: conveyor/lib/w.sh target(): covof' "$T/out" \
    && grep -qxF 'coverage map rule: conveyor/lib/w.sh other(): callersof' "$T/out" \
    && ok "a function the map does not hold, called by a stale mapped one, runs the tests that name its mapped caller" \
    || no "lib/w.sh target() (stale row) 'echo uno' to 'other' and other() (no row) 'echo other' to ': other': ran '$got', want 'wfive wone wthree', target() by covof, other() by callersof with its caller target(): $(cat "$T/out")"
  # Bug it catches: when callersof cannot pick for the function covof left (a line outside the functions of lib/v.sh
  # calls other()), only the map's case for target() ran, and nothing ran for other(). Its area (with wfive) runs.
  git -C "$R" checkout -q -- conveyor/lib/w.sh; echo other > "$R/conveyor/lib/v.sh"; git -C "$R" commit -qam vother
  edit 's/echo uno/: uno/; s/echo other/: other/'; got=$(ran)
  [ "$got" = "wcmd wfive wfour wone wthree wtwo wup" ] && grep -qxF 'coverage map rule: conveyor/lib/w.sh target(): covof' "$T/out" \
    && grep -qxF 'coverage map rule: conveyor/lib/w.sh other(): area' "$T/out" \
    && ok "a function covof leaves that callersof cannot pick for runs its area, the mapped one the map's cases" \
    || no "lib/w.sh target() (stale row) and other() (no row, called outside the functions of lib/v.sh) changed: ran '$got', want area w, target() by covof, other() by area: $(cat "$T/out")"
}

for p in callers callersalso callersmany callerstop callersstartup callerstable callerscomment doctests callersstale; do part "$p"; done
results

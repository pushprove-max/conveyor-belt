#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the bug-card check (bugproof.sh bugproof(), pagesonly()) on a change whose fix lives in a test file it
# changes, with a page beside it that no test reads, and on changes whose other files can be the fix (#1819), and
# on a change that adds a test file and its line in the project's own test map (only that line goes on main's code).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/bugproof.sh"

# #1819 D1. Bug it catches: a bug card that fixes a bug in its own test file and changes a page beside it (a skill's
# notes) was blocked twice with "the new tests pass without the fix": its fixed test passes on main's code, and no
# build could make it fail there. No test reads notes.md (no map, no link, no changed test names it), so the change is test-only: it is not run
# on main, the check holds, and the result and the card's `bugproof` line (result skipped) say why, naming the page.
t_bugtestmd() {
  FIX='echo "The test reads one." > notes.md' bugtest 'grep -qx one a.txt'
  [ "$RC" = 0 ] && [ ! -e "$STUB/mainran" ] \
    || fail "a change of a.test.sh and notes.md (a page no test reads) was run on main or failed the check (exit $RC): $BW $(cat "$STUB/mainran" 2>&1)"
  local why='the change is test-only but for pages that no test reads (no test the change changes names them, and the test map and its links give them no test: notes.md), so it has no fix to take out'
  grep -qxF -- "${why^}, and its tests were not run on main's code." "$FXWT.unfixed" \
    || fail "the result of a change of a.test.sh and notes.md does not say it is test-only but for notes.md: $(cat "$FXWT.unfixed" 2>&1)"
  [ "$(st 'select(.step == "bugproof") | [.result, .reason] | join(": ")')" = "skipped: $why" ] \
    || fail "the record of a change of a.test.sh and notes.md has no bugproof line, result skipped, naming notes.md: $(st 'select(.step == "bugproof")')"
}

# Bug it catches: a file the change leaves as it is that names the page made the change count as a fix, so its changed
# a.test.sh, which passes on main's code, blocked the card at Build again. Here main's unchanged report.test.sh reads
# notes.md for text the change keeps, a program (gen.sh) loads it and a lane list (lanes.json) names it. The check runs
# only the changed tests, and none of them names notes.md: the change is test-only, it is not run on main, and its
# `bugproof` line (result skipped) names notes.md.
t_bugmdoldtest() {
  FIX='echo "The test reads one." > notes.md' bugtest 'grep -qx one a.txt' report.test.sh 'grep -q test notes.md' notes.md 'The test.' \
    gen.sh 'cat notes.md' lanes.json '{"inputs": ["notes.md"]}'
  [ "$RC" = 0 ] && [ ! -e "$STUB/mainran" ] && [[ $(st 'select(.step == "bugproof") | [.result, .reason] | join(": ")') == 'skipped: '*': notes.md), so it has no fix to take out' ]] \
    || fail "a change of a.test.sh and notes.md, with main's unchanged report.test.sh, gen.sh and lanes.json naming notes.md, was run on main or not skipped (exit $RC): $BW $(cat "$STUB/mainran" 2>&1) $(st 'select(.step == "bugproof")')"
}

# Bug it catches: the skip taken when a test the change changes names the page, so a page that test reads (the fix)
# went unproved. a.test.sh names notes.md and checks its text: the change is run on main, where its test fails.
t_bugmdnewtest() {
  FIX='echo "The steps." > notes.md' bugtest 'grep -qx "The steps." notes.md' notes.md 'Old steps.'
  # Two runs on main: without the fix, then the same file with it (bugcase.sh bugwith()).
  [ "$RC" = 0 ] && [ "$(grep -c '/cards/mainrun/' "$STUB/mainran" 2>/dev/null)" = 2 ] && [ -z "$(st 'select(.step == "bugproof")' 2>/dev/null)" ] \
    || fail "a change of notes.md and a.test.sh (which names notes.md) skipped the run on main (exit $RC): $BW $(cat "$STUB/mainran" 2>&1) $(st 'select(.step == "bugproof")')"
}

# #1819. Bug it catches: a page that tests read taken as no fix, so a change of a page a program loads (the fix) and a
# test that passes on main's code skipped the check. .conveyor/test-links.json links notes.md to a.test.sh: the test
# runs on main's code, passes there, and the card is refused as before, with no `bugproof` line saying it was skipped.
t_bugmdtest() {
  FIX='echo "The steps." > notes.md' bugtest 'grep -qx one a.txt' .conveyor/test-links.json '{"notes.md": ["a.test.sh"]}'
  [ "$RC" = 1 ] && [ "$BW" = "the new tests pass without the fix, so they do not prove it" ] && [ "$(grep -c '/cards/mainrun/' "$STUB/mainran")" = 1 ] \
    || fail "a change of notes.md (linked to a.test.sh) and a.test.sh (passes on main) was not refused after a run on main (exit $RC): $BW $(cat "$STUB/mainran" 2>&1)"
  [ -z "$(st 'select(.step == "bugproof")' 2>/dev/null)" ] || fail "a change of notes.md (linked to a.test.sh) and a.test.sh was recorded as skipping the check: $(st 'select(.step == "bugproof")')"
}

# #1819. Bug it catches: a change of pages alone (no test file) taken as test-only, so it skipped the proof by the
# tests its issue names (bugnamed()) and its result said it was test-only. Its issue names none, so it is skipped as
# before, with that reason.
t_bugmdonly() {
  FIX='echo "The steps." > notes.md' bugtest ''
  [ "$RC" = 0 ] && ! grep -q 'test-only' "$FXWT.unfixed" && [ "$(st 'select(.step == "bugproof") | .reason')" != "" ] \
    && ! st 'select(.step == "bugproof") | .reason' | grep -q 'test-only' \
    || fail "a change of notes.md alone was taken as test-only, or not proved by its issue's tests (exit $RC): $(cat "$FXWT.unfixed" 2>&1) $(st 'select(.step == "bugproof")')"
}

# #1819 D2. Bug it catches: the check of a change with product code and a test it adds gets weaker, or a page beside
# them makes it count as test-only. A change of a.txt (the fix), notes.md (a page no test reads) and a new b.test.sh
# that passes on main's code is run there and refused as before, with no `bugproof` line saying it was skipped.
t_bugcodeadd() {
  FIX='echo two >> a.txt; echo "The steps." > notes.md' TF=b.test.sh bugtest 'grep -qx one a.txt'
  [ "$RC" = 1 ] && [ "$BW" = "the new tests pass without the fix, so they do not prove it" ] && [ "$(grep -c '/cards/mainrun/' "$STUB/mainran")" = 1 ] \
    || fail "a change of a.txt, notes.md and a new b.test.sh (passes on main) was not refused after a run on main (exit $RC): $BW $(cat "$STUB/mainran" 2>&1)"
  [ -z "$(st 'select(.step == "bugproof")' 2>/dev/null)" ] || fail "a change of a.txt, notes.md and b.test.sh was recorded as skipping the check: $(st 'select(.step == "bugproof")')"
}

# Bug it catches: the check put a change's new test file on main's code without its line in the project's own test
# map (the pack's test.map), so a runner that refuses a test file its map does not list failed it there on the map,
# and that was read as the test failing without the fix: a test that passes there proved the fix. Here
# test.fileCommand fails a file areas.json does not name; the change fixes a.txt, adds b.test.sh (it passes on main's
# code) and its line in areas.json. Both go on main's code, b.test.sh passes there, and the card is refused.
t_bugmapline() {
  TUNE='.test.map = "areas.json" | .test.fileCommand = "case $PWD in */mainrun/*) git diff --cached --name-only >> \"$STUB/filestaged\"; grep -qwF -- \"$CONVEYOR_TEST_FILE\" areas.json || { echo \"map error: $CONVEYOR_TEST_FILE is in no area\"; exit 1; } ;; esac; bash"' \
    FIX='echo two >> a.txt; echo "{\"area\": \"a\", \"test\": \"b.test.sh\"}" >> areas.json' TF=b.test.sh \
    bugtest 'grep -qx one a.txt' areas.json $'{"area": "a", "file": "a.txt"}\n{"area": "a", "test": "a.test.sh"}'
  [ "$(sort "$STUB/filestaged" 2>&1 | tr '\n' ' ')" = "areas.json b.test.sh " ] \
    || fail "the run on main's code of a change of a.txt, areas.json (the test map) and a new b.test.sh did not stage b.test.sh and areas.json alone: $(cat "$STUB/filestaged" 2>&1)"
  [ "$RC" = 1 ] && [ "$BW" = "the new tests pass without the fix, so they do not prove it" ] \
    || fail "a new b.test.sh that passes on main's code, with its line in the test map areas.json, proved the fix of a.txt (exit $RC): $BW $(cat "$FXWT.unfixed" 2>&1)"
}

# Bug it catches: the check put the change's whole test map on main's code, so a map line that is the fix went there
# too, and the new test of that line passed there: the fix was taken as not proved. The change adds b.test.sh, its
# line, and a link of c.txt (the fix, which b.test.sh checks) to areas.json. Main's code gets b.test.sh's line alone,
# so b.test.sh fails there and the check holds.
t_bugmapfix() {
  TUNE='.test.map = "areas.json" | .test.fileCommand = "case $PWD in */mainrun/*) grep -qwF -- \"$CONVEYOR_TEST_FILE\" areas.json || { echo \"map error: $CONVEYOR_TEST_FILE is in no area\"; exit 1; } ;; esac; bash"' \
    FIX='printf "%s\n" "{\"area\": \"a\", \"test\": \"b.test.sh\"}" "{\"area\": \"a\", \"file\": \"c.txt\"}" >> areas.json' TF=b.test.sh \
    bugtest 'grep -qF "\"file\": \"c.txt\"" areas.json' areas.json $'{"area": "a", "file": "a.txt"}\n{"area": "a", "test": "a.test.sh"}'
  [ "$RC" = 0 ] && grep -q '^The run failed there (exit 1)' "$FXWT.unfixed" && ! grep -q 'map error' "$FXWT.unfixed" \
    || fail "a new b.test.sh that checks the c.txt line the change adds to the test map areas.json did not fail on main's code, or failed on the map (exit $RC): $BW $(cat "$FXWT.unfixed" 2>&1)"
}

# Bug it catches: the check put the change's whole test map on main's code, where a test file the change deletes is
# kept, so the map there did not list it, and a runner that refuses such a file failed the new test on the map: a test
# that passes without the fix was taken as proof. The map here is a JSON object; the change deletes d.test.sh and its
# entry, and adds b.test.sh (it passes on main's code) and its entry. Main's map keeps d.test.sh and gets b.test.sh,
# so b.test.sh passes there and the card is refused.
t_bugmapdrop() {
  TUNE='.test.map = "areas.json" | .test.fileCommand = "case $PWD in */mainrun/*) for t in $(git ls-files \"*.test.sh\"); do grep -qwF -- \"$t\" areas.json || { echo \"map error: $t is in no area\"; exit 1; }; done ;; esac; bash"' \
    FIX='echo two >> a.txt; rm d.test.sh; echo "{\"a.txt\": [\"a.test.sh\", \"b.test.sh\"]}" > areas.json' TF=b.test.sh \
    bugtest 'grep -qx one a.txt' d.test.sh true areas.json '{"a.txt": ["a.test.sh", "d.test.sh"]}'
  [ "$RC" = 1 ] && [ "$BW" = "the new tests pass without the fix, so they do not prove it" ] \
    || fail "a new b.test.sh that passes on main's code, with the change's areas.json dropping d.test.sh that main keeps, proved the fix of a.txt (exit $RC): $BW $(cat "$FXWT.unfixed" 2>&1)"
}

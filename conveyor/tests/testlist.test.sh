#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#147, #351): the list of tests a card's run gives test.fileCommand, one file at a time (tests():
# listcmd(), testsel()): the test files the links and the names give the change's files.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcache.sh"

# Main holds lib/cartsum.js and its test lib/cartsum.test.js, lib/tax.test.js, a test of the same name in a far folder
# (far/cartsum.test.js) and a shared test helper (test/helpers.js); with an argument, that map as
# .conveyor/test-links.json. The pack's test.fileCommand ($STUB/one) adds `one:<the file it was given>` to $STUB/got,
# a line a run.
listsetup() { # [test-links.json]
  local f
  setup '[]'
  for f in lib/cartsum.js lib/cartsum.test.js lib/tax.test.js far/cartsum.test.js test/helpers.js; do mkdir -p "$R/${f%/*}" && echo x > "$R/$f"; done
  # The fixture's .gitignore leaves .conveyor/ out: a project commits its map (mainred.sh testlinks()), so it is added here.
  [ -z "${1:-}" ] || { printf '%s\n' "$1" > "$R/.conveyor/test-links.json" && git -C "$R" add -f .conveyor/test-links.json; } || fail "the map"
  git -C "$R" add -A && git -C "$R" commit -qm files || fail "main's files could not be committed"
  printf '%s\n' 'echo "one:$1" >> "$STUB/got"' > "$STUB/one"
  tune '.test.fileCommand = "bash \"$STUB/one\""'
}
# Card c7's test step, its own tests() as card() runs it, on a change (a shell edit staged in its worktree on main).
listrun() { # <change>
  local wt=$T/$CASE/cards/c7
  git -C "$R" worktree add -q --detach "$wt" && (cd "$wt" && eval "$1") && git -C "$wt" add -A || fail "the card's change could not be staged"
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
    . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" || exit 1
    names || exit 1; tests "$wt" ) > "$T/$CASE/run.out" 2>&1 || fail "the test step failed: $(cat "$T/$CASE/run.out")"
}
listgot() { # <want> <what the list is>
  [ "$(cat "$STUB/got" 2>&1)" = "$1" ] || fail "test.fileCommand was not given $2: $(cat "$STUB/got" 2>&1)"
}

# #367. Bug it catches: a page in a test folder (lib/tests/speed/cartsum-notes.md, a test file by the default tests/
# pattern, as conveyor/tests/speed/<page>.md is) was taken by name for a test of lib/cartsum.js, run as a script and
# failed, and main was marked red for it. The change edits the page beside the source: only lib/cartsum.test.js runs.
t_testlistdoc() {
  listsetup
  mkdir -p "$R/lib/tests/speed" && echo '# Notes' > "$R/lib/tests/speed/cartsum-notes.md" && git -C "$R" add -A && git -C "$R" commit -qm notes \
    || fail "the page could not be committed"
  listrun 'echo y >> lib/cartsum.js; echo more >> lib/tests/speed/cartsum-notes.md'
  listgot 'one:lib/cartsum.test.js' 'the test of the changed file alone, not the page'
}

# #2170. Bug it catches: a red engine case was linked (mainred.sh landingof()) to each file its breaking landing
# changed, a page it read and files in other folders too, so conveyor/README.md, hooks/units.tsx and
# .claude/dashboard/app.js each ran the port tests. Landing one changes those, README.md, lib/z.sh and
# conveyor/lib/card.sh: the engine case gets conveyor/lib/card.sh, the one file in its own folder, alone, though its last
# pass read conveyor/README.md, hooks/units.tsx and .claude/dashboard/app.js;
# a doc test whose pass read README.md still gets it. Landing two changes only files outside the case's folder, one a
# Board test file: all stay but the Board test, which the fallback to every file put on the port test.
t_testlistlinkguard() {
  local r=$T/$CASE/r got f e=conveyor/tests/port.test.sh b=.claude/scripts/__tests__/dashboard-view.lint-rows.test.mjs
  for f in conveyor/README.md README.md hooks/units.tsx .claude/dashboard/app.js conveyor/lib/card.sh lib/z.sh lib/x.sh lib/y.sh "$b"; do mkdir -p "$(dirname "$r/$f")" && echo x > "$r/$f"; done
  git -C "$r" init -q && git -C "$r" add -- conveyor README.md hooks .claude/dashboard lib/z.sh && git -C "$r" commit -qm one && git -C "$r" add -A && git -C "$r" commit -qm two \
    || fail "the fixture could not be made"
  printf '%s\n' "h1"$'\t'"c"$'\t'"$e"$'\tconveyor/README.md\thooks/units.tsx\t.claude/dashboard/app.js' $'h2\tc\tREADME-pages.test.sh\tREADME.md' > "$T/$CASE/passes.tsv"
  got=$( cd "$r" && eval "$(sed -n '/^landingof() {/,/^}/p' "$SRC/lib/mainred.sh")" && maplinked() { :; } && export TESTCACHE=$T/$CASE/passes.tsv
    landingof "$(git rev-parse HEAD~1)" ca 2 "$e" | jq -c '.links | keys'
    landingof "$(git rev-parse HEAD~1)" ca 2 README-pages.test.sh | jq -c '.links | keys | map(select(. == "README.md"))'
    landingof "$(git rev-parse HEAD)" cb 3 "$e" | jq -c '.links | keys' )
  [ "$got" = $'["conveyor/lib/card.sh"]\n["README.md"]\n["lib/x.sh","lib/y.sh"]' ] \
    || fail "landingof() given landing one (README.md, conveyor/README.md, hooks/units.tsx, .claude/dashboard/app.js, conveyor/lib/card.sh, lib/z.sh) for $e and README-pages.test.sh, then landing two (lib/x.sh, lib/y.sh, $b) for $e, its last pass reading conveyor/README.md, hooks/units.tsx and .claude/dashboard/app.js, linked: $got"
}
# #2170. Bug it catches: the project's own links ran the slow port tests on each doc, hook and Board edit, and the
# engine and Board tests on each conveyor/README.md edit. A data check: the links file is the behaviour, with no code to run.
t_testlistlinkhygiene() {
  local got
  got=$(jq -r 'to_entries[] | .key as $k | .value[] | select((test("^conveyor/tests/port[a-z]*\\.test\\.sh$") and ($k | IN("conveyor/lib/card.sh", "conveyor/lib/claim.sh") or test("^conveyor/tests/port[a-z]*\\.test\\.sh$") | not))
      or (test("^conveyor/tests/metrics\\.test\\.sh$") and ($k | test("\\.[Mm][Dd]$"))) or ($k == "conveyor/README.md" and test("^conveyor/tests/|^\\.claude/scripts/__tests__/dashboard")))
      | "\($k) -> \(.)"' "$SRC/../.conveyor/test-links.json" 2>&1)
  [ -z "$got" ] || fail ".conveyor/test-links.json holds bystander links: $got"
  got=$(jq -c '[(.["conveyor/lib/card.sh"] | map(select(startswith("conveyor/tests/port")))), .["docs/units.md"]]' "$SRC/../.conveyor/test-links.json" 2>&1)
  [ "$got" = '[["conveyor/tests/port.test.sh","conveyor/tests/portagain.test.sh","conveyor/tests/portauto.test.sh","conveyor/tests/portfix.test.sh"],[".claude/scripts/__tests__/dashboard.test.sh"]]' ] \
    || fail ".conveyor/test-links.json lost a genuine link of conveyor/lib/card.sh to the port tests or of docs/units.md to its Board test: $got"
}

# The project's own map wins over the name: .conveyor/test-links.json links lib/cartsum.js to far/cartsum.test.js.
t_testlistmap() {
  listsetup '{"lib/cartsum.js": ["far/cartsum.test.js"]}'
  listrun 'echo y >> lib/cartsum.js'
  listgot 'one:far/cartsum.test.js' 'the test the map links alone'
}
# #712. Bug it catches: docs/configuration.md said a source file the test map does not cover gets its tests by name
# alone, and runs none with no name match, though the links in .conveyor/test-links.json give it tests (t_testlistmap).
# A text check: the claim is in the docs, with no behaviour of its own to run (t_testlistmap runs the links).
t_testlistlinkdocs() {
  local s
  s=$(awk '/^- A source file that the map does not cover/ {on = 1} on && (/^$/ || /^- [^A]/) {exit} on' "$SRC/../docs/configuration.md" | tr '\n' ' ')
  [ -n "$s" ] || fail "docs/configuration.md: the text on a source file the map does not cover is not found"
  [[ $s == *'`.conveyor/test-links.json` links to it'* ]] || fail "docs/configuration.md: the text on a source file the map does not cover does not name its test links: $s"
}

# Main holds doc.md, sel.sh (the changed-tests command: it lists sel.list, writes also.list to CONVEYOR_TEST_ALSO and
# says it narrowed its list), the test files <file>... and a test record for each file <failed> names, the oldest
# failure first, and the pack's test.cardFiles is 4 (not CARDLINKED's 5, so a cap that reads CARDLINKED fails); card c7
# changes doc.md, to which the test map gives the files <linked> names (testsel()). Its list is made as at the Test
# step (FAILSLEFT): the list's files in $T/$CASE/got, [files, left] of .testlist in $T/$CASE/rec and .testlist in
# $T/$CASE/list. With CAPOWN, a test file of <file>..., the card also changes its case t_one; with CAPLINK,
# .conveyor/test-links.json links doc.md to the case x0.test.sh#t_one; CAPREAD, the last passes (cachelistrun()'s
# LASTPASS), else one of z.test.sh that read z.txt; CAPRERUN, a file whose case t_one failed in the card's last run;
# CAPTUNE, a jq filter of more pack settings.
capsetup() { # <failed> <sel.list> <also.list> <linked> <file>...
  setup '[]'
  local f
  for f in "${@:5}"; do echo x > "$R/$f"; done; echo d > "$R/doc.md"; printf '%s\n' "$2" > "$R/sel.list"; printf '%s\n' "$3" > "$R/also.list"
  [ -z "${CAPOWN:-}" ] || printf 't_one() {\n  :\n}\n' > "$R/$CAPOWN"
  printf '%s\n' 'cat sel.list > "$CONVEYOR_TEST_LIST"; [ -z "${CONVEYOR_TEST_NARROWED:-}" ] || : > "$CONVEYOR_TEST_NARROWED"' \
    '[ -z "${CONVEYOR_TEST_ALSO:-}" ] || grep . also.list > "$CONVEYOR_TEST_ALSO"; exit 0' > "$R/sel.sh"
  tune '.test.changed = "sel.sh" | .test.command = "bash sel.sh" | .test.cardFiles = 4'"${CAPTUNE:+ | $CAPTUNE}"
  local i=0
  for f in $1; do
    i=$((i + 1)); echo '{"card":"c'"$i"'","issue":'"$i"',"step":"test","time":"2026-11-10T12:00:0'"$i"'Z","result":"fail","failures":{"of":1,"files":[{"file":"'"$f"'","cases":[]}],"timeout":null}}' >> "$ST/cards.jsonl"
  done
  cachelistsetup "${@:5}" ${CAPOWN:+"$CAPOWN"} doc.md sel.sh sel.list also.list
  [ -z "${CAPLINK:-}" ] || { mkdir -p "$T/$CASE/cards/c7/.conveyor" && echo '{"doc.md": ["x0.test.sh#t_one"]}' > "$T/$CASE/cards/c7/.conveyor/test-links.json"; } \
    || fail "the links file could not be written"
  echo two >> "$T/$CASE/cards/c7/doc.md" && { [ -z "${CAPOWN:-}" ] || printf 't_one() {\n  echo one\n}\n' > "$T/$CASE/cards/c7/$CAPOWN"; } \
    && git -C "$T/$CASE/cards/c7" add -A || fail "the card's change could not be staged"
  [ -z "${CAPRERUN:-}" ] || printf 'fail\t%s\tt_one\n' "$CAPRERUN" > "$T/$CASE/cards/c7.rerun" || fail "the last run's list could not be written"
  LASTPASS=${CAPREAD:-$'z.test.sh\tz.txt'} cachelistrun 'testsel() { printf "%s\n" "{\"by\": \"map\"}" '"$4"'; }
    FAILSLEFT=1 listcmd "$wt" && echo $TEST_FILES > "$T/$CASE/got"; jq -c "[.files, .left]" "$wt.testlist" > "$T/$CASE/rec"; cp "$wt.testlist" "$T/$CASE/list"'
}
# #2171. Bug it catches: the changed-tests command named each case file of the callers of a function most cases call
# (session1()) in CONVEYOR_TEST_ALSO, some 220 files, and alsoin() ran all of them; and a cap of CARDLINKED (5) in
# place of test.cardFiles; and a cap that put an older failure before a newer one. It names a0 to a6.test.sh, a5 failed
# and then a6: the card runs 4 (test.cardFiles), a6 and a5 first, .testlist's left says 3 did not run, and the note says
# the cap of 4 chose them from 7 (bug: it said how many did not run, a count a later step could make false).
t_testlistalsocap() {
  local fs=(a0.test.sh a1.test.sh a2.test.sh a3.test.sh a4.test.sh a5.test.sh a6.test.sh)
  capsetup 'a5.test.sh a6.test.sh' '' "$(printf '%s\n' "${fs[@]}")" '' "${fs[@]}"
  [ "$(cat "$T/$CASE/got" 2>&1)" = "a6.test.sh a5.test.sh a0.test.sh a1.test.sh" ] && [ "$(cat "$T/$CASE/rec" 2>&1)" = '[4,3]' ] \
    && jq -e '.why == "the card ran 4 test files that the test command names for the change (the cap of 4 (test.cardFiles) chose them from 7, those that failed most recently first)"' "$T/$CASE/list" > /dev/null \
    || fail "doc.md changed, test.cardFiles is 4, the command names a0 to a6.test.sh in CONVEYOR_TEST_ALSO, a5 failed and then a6: the list is '$(cat "$T/$CASE/got" 2>&1)', want a6, a5, a0 and a1, and .testlist is $(cat "$T/$CASE/list" 2>&1), want files 4, left 3 and a note that the cap of 4 chose them from 7: $(head -c 600 "$T/$CASE/run.out")"
}
# #2171. Bug it catches: a narrowed list (CONVEYOR_TEST_NARROWED) ran every file it selects, so a change to a line most
# cases run (builder()) ran some 200 files; a cap that kept the command's order and not the linked (direct-area) files
# first; a cap that put an older failure before a newer one; and a left or note that counted as not run a file the cap
# left out that a later step brought back: a link's case, its last pass (it read the changed page), CONVEYOR_TEST_ALSO
# or its case that failed in the card's last run (failsleft(), which ran after the count). The map gives l00 to
# l19.test.sh; the command selects x0 to x4.test.sh, which are not linked, first, then all 20, x3 and then x4 failed:
# 25 is over 12 (3 times test.cardFiles), so the card runs x4, x3, then l00 to l09, x1 for its last pass, x0 for the
# case t_one its link names, x2 that the command names in CONVEYOR_TEST_ALSO and l19 for its failed case.
# .testlist's left says 9 did not run; the note says 10 linked files ran and the cap of 12 did not choose 13 more files
# (bug: the note said they did not run, though 4 of them ran).
t_testlistselcap() {
  local i ls=() xs=(x0.test.sh x1.test.sh x2.test.sh x3.test.sh x4.test.sh)
  for i in $(seq -w 0 19); do ls+=("l$i.test.sh"); done
  CAPLINK=1 CAPREAD=$'x1.test.sh\tdoc.md' CAPRERUN=l19.test.sh capsetup 'x3.test.sh x4.test.sh' "$(printf '%s\n' "${xs[@]}" "${ls[@]}")" x2.test.sh "${ls[*]}" "${ls[@]}" "${xs[@]}"
  [ "$(cat "$T/$CASE/got" 2>&1)" = "x4.test.sh x3.test.sh ${ls[*]:0:10} x1.test.sh x0.test.sh x2.test.sh l19.test.sh" ] && [ "$(cat "$T/$CASE/rec" 2>&1)" = '[16,9]' ] \
    && jq -e '(.reasons["l19.test.sh"] == "rerun:t_one")
      and (.why | startswith("the change adds or changes no test file, so the cap chose 10 of the 20 test files linked to it"))
      and (.why | contains(" The test command selects 12 of the files that ran for the change, and they ran first. It selects 13 more files that the cap of 12 (3 times test.cardFiles) did not choose: the cap chose first those that failed most recently, then the linked files."))' "$T/$CASE/list" > /dev/null \
    || fail "doc.md changed, test.cardFiles is 4, a link names x0.test.sh#t_one, x1's last pass read doc.md, the command names x2 in CONVEYOR_TEST_ALSO, l19's t_one failed in the last run, the map gives l00 to l19 and the narrowed command selects x0 to x4 and then them, x3 and then x4 failed: the list is '$(cat "$T/$CASE/got" 2>&1)', want x4, x3, l00 to l09, x1, x0, x2 and l19, and .testlist is $(cat "$T/$CASE/list" 2>&1), want files 16, left 9, l19's reason rerun:t_one and a note of 10 of 20 run and 13 more the cap did not choose: $(head -c 600 "$T/$CASE/run.out")"
}
# #2171. Bug it catches: as above, for a card with a test file of its own (listown()), and a cap that would leave out
# the card's own file. It changes o.test.sh's t_one and doc.md; the map gives o.test.sh and l00 to l19.test.sh, and the
# narrowed command selects x0 to x4.test.sh first and then all of them, x3 and then x4 failed: o.test.sh runs, then x4,
# x3 and l00 to l09, and x0 for the case t_one its link names; .testlist's left and note say 12 of the 25 map files did
# not run.
t_testlistselcapown() {
  local i ls=() xs=(x0.test.sh x1.test.sh x2.test.sh x3.test.sh x4.test.sh)
  for i in $(seq -w 0 19); do ls+=("l$i.test.sh"); done
  CAPLINK=1 CAPOWN=o.test.sh capsetup 'x3.test.sh x4.test.sh' "$(printf '%s\n' "${xs[@]}" o.test.sh "${ls[@]}")" '' "o.test.sh ${ls[*]}" "${ls[@]}" "${xs[@]}"
  [ "$(cat "$T/$CASE/got" 2>&1)" = "o.test.sh x4.test.sh x3.test.sh ${ls[*]:0:10} x0.test.sh" ] && [ "$(cat "$T/$CASE/rec" 2>&1)" = '[14,12]' ] \
    && jq -e '.why == "the card ran 1 changed case of 1 test file, and 12 more test files for the other files that the change touches (12 of the 25 did not run, as the cap chose 12 of them, those that failed most recently first)"' "$T/$CASE/list" > /dev/null \
    || fail "o.test.sh's t_one and doc.md changed, test.cardFiles is 4, a link names x0.test.sh#t_one, the map gives o.test.sh and l00 to l19, and the narrowed command selects them and x0 to x4, x3 and then x4 failed: the list is '$(cat "$T/$CASE/got" 2>&1)', want o.test.sh, x4, x3, l00 to l09 and x0, and .testlist is $(cat "$T/$CASE/list" 2>&1), want files 14, left 12 and a note of 12 of the 25 not run: $(head -c 600 "$T/$CASE/run.out")"
}
# #2171. Bug it catches: a cap that cut a narrowed list at its size (12, 3 times test.cardFiles) and not only past it.
# The map gives l00 to l19.test.sh and the narrowed command selects l00 to l11: all 12 run, and only the 8 it did not
# select are left out.
t_testlistselcapunder() {
  local i ls=()
  for i in $(seq -w 0 19); do ls+=("l$i.test.sh"); done
  capsetup l19.test.sh "$(printf '%s\n' "${ls[@]:0:12}")" '' "${ls[*]}" "${ls[@]}"
  [ "$(cat "$T/$CASE/got" 2>&1)" = "${ls[*]:0:12}" ] && [ "$(cat "$T/$CASE/rec" 2>&1)" = '[12,8]' ] \
    && jq -e '.why | contains("It selects") | not' "$T/$CASE/list" > /dev/null \
    || fail "doc.md changed, test.cardFiles is 4, the map gives l00 to l19 and the narrowed command selects l00 to l11: the list is '$(cat "$T/$CASE/got" 2>&1)', want l00 to l11, and .testlist is $(cat "$T/$CASE/list" 2>&1), want files 12, left 8 and no note of a selection left out: $(head -c 600 "$T/$CASE/run.out")"
}
# #2202. Bug it catches: readersin() added each test file whose last pass read a changed file, with no cap, so a change
# to a page most mock-card cases read (conveyor/rules/card-core.md) ran 36 more files; a cap that put an older failure
# before a newer one; a left or note that did not count the files the cap left out; a suite runner that took a place
# of the cap and was then taken off the list; and a cap that stopped the card's own file, run for its changed case
# alone, from running whole when its last pass read the changed file too. The card changes o.test.sh's t_one and
# doc.md; the last passes of o.test.sh and r0 to r6.test.sh read doc.md, r0 is a suite runner (test.wholeCommands), r5
# failed and then r6: o.test.sh runs whole (no case of it on the list), then r6, r5, r1 and r2 (test.cardFiles is 4);
# .testlist's left says 2 did not run, and the note says the cap chose 4 of 6, with no count of the files that ran (bug:
# the note counted the readers that ran twice, as listown()'s whole files and as the cap's).
t_testlistreadcap() {
  local f rs=(r0.test.sh r1.test.sh r2.test.sh r3.test.sh r4.test.sh r5.test.sh r6.test.sh) rd=$'o.test.sh\tdoc.md'
  for f in "${rs[@]}"; do rd+=$'\n'$f$'\t'doc.md; done
  CAPTUNE='.test.wholeCommands = ["r0.test.sh"]' CAPOWN=o.test.sh CAPREAD=$rd capsetup 'r5.test.sh r6.test.sh' '' '' '' "${rs[@]}"
  [ "$(cat "$T/$CASE/got" 2>&1)" = "o.test.sh r6.test.sh r5.test.sh r1.test.sh r2.test.sh" ] && [ "$(cat "$T/$CASE/rec" 2>&1)" = '[5,2]' ] \
    && jq -e '.cases == null and .reasons["r6.test.sh"] == "reader:doc.md"
      and .why == "Of the 6 test files not on the list yet whose last pass read a file that the change touches, the cap of test.cardFiles chose 4, those that failed most recently first."' "$T/$CASE/list" > /dev/null \
    || fail "o.test.sh's t_one and doc.md changed, test.cardFiles is 4, the last passes of o.test.sh and r0 to r6.test.sh read doc.md, r0 is a suite runner, r5 failed and then r6: the list is '$(cat "$T/$CASE/got" 2>&1)', want o.test.sh, r6, r5, r1 and r2, and .testlist is $(cat "$T/$CASE/list" 2>&1), want files 5, left 2, no cases and a note that the cap of 4 chose 4 of 6: $(head -c 600 "$T/$CASE/run.out")"
}
# #2202. Bug it catches: when the changed-tests command named each reader file the cap left out (alsoin() added it
# back), .testlist had no left, as it should, but no why either, so the list did not say the cap chose 4 of 6. The last
# passes of r1 to r6.test.sh read doc.md, r5 failed and then r6, and CONVEYOR_TEST_ALSO names r3 and r4.
t_testlistreadcapalso() {
  local f rs=(r1.test.sh r2.test.sh r3.test.sh r4.test.sh r5.test.sh r6.test.sh) rd=''
  for f in "${rs[@]}"; do rd+=${rd:+$'\n'}$f$'\t'doc.md; done
  CAPREAD=$rd capsetup 'r5.test.sh r6.test.sh' '' $'r3.test.sh\nr4.test.sh' '' "${rs[@]}"
  [ "$(cat "$T/$CASE/got" 2>&1)" = "r6.test.sh r5.test.sh r1.test.sh r2.test.sh r3.test.sh r4.test.sh" ] && [ "$(cat "$T/$CASE/rec" 2>&1)" = '[6,null]' ] \
    && jq -e '.why == "the card ran 2 test files that the test command names for the change. Of the 6 test files not on the list yet whose last pass read a file that the change touches, the cap of test.cardFiles chose 4, those that failed most recently first."' "$T/$CASE/list" > /dev/null \
    || fail "doc.md changed, test.cardFiles is 4, the last passes of r1 to r6.test.sh read doc.md, r5 failed and then r6, and the command names r3 and r4 in CONVEYOR_TEST_ALSO: the list is '$(cat "$T/$CASE/got" 2>&1)', want r6, r5, r1, r2, r3 and r4, and .testlist is $(cat "$T/$CASE/list" 2>&1), want files 6, no left and a note that the cap chose 4 of 6: $(head -c 600 "$T/$CASE/run.out")"
}

# Bug it catches: slowrec() of a worktree with no timing files (its tests not timed, as a landing turn's stand-in
# tests) printed "echo: write error: Broken pipe" on the step's output where SIGPIPE is ignored, as under the
# machine's Conveyor: its jq stopped at the missing <worktree>.timed before it read carriedrec()'s pipe. Want {} alone.
t_testlistslowrecpipe() {
  setup '[]'
  # The subshell keeps the ignored SIGPIPE from fx_in's shell; cat ends at EOF, once the pipe's writer, which can
  # outlive slowrec(), has ended too, so its late error line is read.
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in '( trap "" PIPE; slowrec "$T/$CASE/none" ) 2>&1 | cat'
  [ "$(cat "$T/$CASE/run.out")" = '{}' ] \
    || fail "slowrec of a worktree with no .timed, .cpus or .clocks, SIGPIPE ignored, did not print {} alone: $(head -c 600 "$T/$CASE/run.out")"
}

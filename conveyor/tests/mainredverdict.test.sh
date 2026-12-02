#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: which failures mainred.sh verdicts() gives to main, which landing brokeby() blames for a red case, and
# the links testlinks() stages for a fix card.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner. redrunner() is mainredproof.test.sh's; eng(), linkfix() and linkfns()
# are mainred.test.sh's.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/mainred.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/mainredproof.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/rerun.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# verdicts() alone on card c7, whose last run ran out of time in c.test (a unit naming no case), for each way main's
# run of c.test ends:
# - fail (bug O266): it fails its case `two` (a named failure). A unit naming no case was main's only when main's run
#   failed the file naming no case, so the card was blamed and main got no main-red entry. The verdict is main, and
#   the main-red record holds c.test. Issue 1688: the output of that failed run on main was removed with its
#   worktree, so why it failed could not be read: it is kept in the state folder (mainprobe-out).
# - timeout (issue 1688): it runs out of time in c.test too. A slow file was judged main red, its entry made every
#   other card wait for main, and the whole belt stood: the verdict is the card's, and the record holds no entry.
mrtimeout() { # <fail | timeout>
  redrunner ''
  local w=$T/$CASE/cards/c7 out s v=main reds='["c.test"]'
  [ "$1" = fail ] || { v=card; reds='[]'; }
  echo 't_two() { false; }' > "$R/c.test" && git -C "$R" add c.test && git -C "$R" commit -qm c.test \
    && git -C "$R" worktree add -q --detach "$w" || fail "the card's worktree could not be made"
  # Main's run opens c.test and outlasts the card's time limit, set to 1 second (TEST_TIMEOUT): that limit ends the
  # run (exit 124), so main's result names c.test only as its timeout, with no failed file. A file's own exit 124 is
  # not this: it is read as the file failing with no case.
  [ "$1" = fail ] || printf '%s\n' 'cp "$CONVEYOR_TEST_RERUN" "$STUB/redlist"; echo "== c.test" | tee -a "$CONVEYOR_TEST_LOG/r"; sleep 10' > "$STUB/mainrun-cmd" # sleep: main's run must outlast its 1-second limit, which ends it
  out=$(eng 'TEST_TIMEOUT=1; TEST_WAIT=; TEST_RUN=; TEST_FREE=; verdicts c7 "$CONVEYOR_CARDS/c7" '"'"'{"files":[],"timeout":{"sec":1,"file":"c.test"}}'"'"' | jq -c .verdicts') \
    || fail "verdicts failed: $out"
  [ "$out" = "[{\"case\":\"c.test\",\"verdict\":\"$v\"}]" ] && grep -qx $'fail\tc.test\t*' "$STUB/redlist" \
    || fail "a time-out in a file that main's run ends with $1 did not run there or its verdict was not $v: $out: $(cat "$STUB/redlist" 2>&1)"
  [ "$(jq -c '[.reds[]?.cases[].case]' "$ST/mainred.json" 2>/dev/null || echo '[]')" = "$reds" ] \
    || fail "with main's run of c.test ending with $1, the main-red record does not hold $reds: $(cat "$ST/mainred.json" 2>&1)"
  s=$(git -C "$R" rev-parse HEAD)
  if [ "$1" = timeout ]; then
    grep -qxF '== c.test' "$ST/mainprobe-out/$s/c7.testlog/r" \
      || fail "the output of main's run of c.test at $s that ran out of time was not kept in the state folder: $(ls -R "$ST/mainprobe-out" 2>&1 | head -n 20)"
    return 0
  fi
  grep -qF 'FAIL [two]: broken' "$ST/mainprobe-out/$s/c7.test" && [ -d "$ST/mainprobe-out/$s/c7.testlog" ] \
    || fail "the output of main's failed run of c.test at $s was not kept in the state folder: $(ls -R "$ST/mainprobe-out" 2>&1 | head -n 20)"
  # Review E2: card c7 asked again at the same commit takes main's kept result (mainprobe.json), and runs nothing: the
  # only output of that failure was removed. Asked once more with no kept result, it runs again: that run's output is
  # kept beside the first (c7.1), never in its place.
  out=$(eng 'TEST_TIMEOUT=1; TEST_WAIT=; TEST_RUN=; TEST_FREE=; l='"'"'{"files":[],"timeout":{"sec":1,"file":"c.test"}}'"'"'
    verdicts c7 "$CONVEYOR_CARDS/c7" "$l" >/dev/null && ls "$MAINPROBEOUT/'"$s"'" | tr "\n" " " && rm -f "$MAINPROBE" && verdicts c7 "$CONVEYOR_CARDS/c7" "$l" >/dev/null && ls "$MAINPROBEOUT/'"$s"'" | tr "\n" " "') \
    || fail "verdicts asked again failed: $out"
  [ "$out" = "c7.test c7.testlog c7.1.test c7.1.testlog c7.test c7.testlog " ] && grep -qF 'FAIL [two]: broken' "$ST/mainprobe-out/$s/c7.test" \
    || fail "verdicts c7 at $s asked again, from main's kept result, then with none kept: the first run's output was not left whole, or the second run's not kept beside it: $out"
}
t_mainredtimeout() { mrtimeout fail; }
t_mainredtimeoutmain() { mrtimeout timeout; }

# Review E6 (issue 1688). Bug it catches: card c7's run on main at s fails c.test: two and its output is kept, but
# before verdicts() makes s's entry (mainred()), main moves on and another card's failed run there (probeout() of c9)
# removed s's output, as s had no entry and none was open: the entry then opened with no output to read. Here mainred()
# first lands a commit on main and runs c9's probeout() in another process, then makes the entry as it would.
t_mainredprobehold() {
  redrunner ''
  local w=$T/$CASE/cards/c7 out s
  echo 't_two() { false; }' > "$R/c.test" && git -C "$R" add c.test && git -C "$R" commit -qm c.test \
    && git -C "$R" worktree add -q --detach "$w" && s=$(git -C "$R" rev-parse HEAD) || fail "the card's worktree could not be made"
  out=$(eng 'eval "made$(declare -f mainred)"
    mainred() {
      git commit -q --allow-empty -m later && echo x > "$CONVEYOR_CARDS/c9.test" && (probeout "$(git rev-parse HEAD)" "$CONVEYOR_CARDS/c9") \
        && ls "$MAINPROBEOUT/'"$s"'" > "$STUB/held" 2>&1; mademainred "$@"; }
    TEST_WAIT=; TEST_RUN=; TEST_FREE=; verdicts c7 "$CONVEYOR_CARDS/c7" '"'"'{"files":[{"file":"c.test","cases":[{"name":"two","line":1}]}]}'"'"' | jq -c .verdicts') \
    || fail "verdicts failed: $out"
  [ "$out" = '[{"case":"c.test: two","verdict":"main"}]' ] && [ "$(jq -c '[.reds[] | .sha]' "$ST/mainred.json" 2>/dev/null)" = "[\"$s\"]" ] \
    || fail "card c7 failing c.test: two, which fails on main at $s: no verdict main or no entry of $s: $out: $(cat "$ST/mainred.json" 2>&1)"
  [ "$(tr '\n' ' ' < "$STUB/held")" = 'c7.test c7.testlog ' ] && grep -qF 'FAIL [two]: broken' "$ST/mainprobe-out/$s/c7.test" \
    || fail "probeout c9 at a later commit, run as verdicts c7 at $s was about to make its entry: c7's kept output at $s was removed: $(cat "$STUB/held" 2>&1); now: $(ls -R "$ST/mainprobe-out" 2>&1 | head -n 20)"
}

# Review E6, follow-up of issue 1688. Bug it catches: a first run on main at s fails c.test: two and makes no entry
# (here mainred() does nothing), so it lets go of its output. A later card that fails c.test takes that failure from
# the kept results (mainprobe.json) and held nothing: before it made s's entry, main moved on and another card's failed
# run (probeout() of c9) removed s's output, so the entry opened with none. The later card must hold that output, and
# run again when it is gone already. Review E1: probeout() given no worktree read $2 under set -u, so the cached
# failure stopped verdicts() (eng() runs the engine with conveyor.sh's set -u) before it made any verdict.
t_mainredprobeholdkept() {
  redrunner ''
  local w=$T/$CASE/cards/c7 out s
  echo 't_two() { false; }' > "$R/c.test" && git -C "$R" add c.test && git -C "$R" commit -qm c.test \
    && git -C "$R" worktree add -q --detach "$w" && s=$(git -C "$R" rev-parse HEAD) || fail "the card's worktree could not be made"
  out=$(eng 'eval "made$(declare -f mainred)"; mainred() { :; }
    TEST_WAIT=; TEST_RUN=; TEST_FREE=; l='"'"'{"files":[{"file":"c.test","cases":[{"name":"two","line":1}]}]}'"'"'
    verdicts c7 "$CONVEYOR_CARDS/c7" "$l" >/dev/null && [ -s "$MAINPROBE" ] && rm -rf "$MAINPROBEOUT/'"$s"'" \
      && verdicts c7 "$CONVEYOR_CARDS/c7" "$l" >/dev/null && ls "$MAINPROBEOUT/'"$s"'" > "$STUB/again" 2>&1
    mainred() {
      git commit -q --allow-empty -m later && echo x > "$CONVEYOR_CARDS/c9.test" && (probeout "$(git rev-parse HEAD)" "$CONVEYOR_CARDS/c9") \
        && ls "$MAINPROBEOUT/'"$s"'" > "$STUB/held" 2>&1; mademainred "$@"; }
    verdicts c7 "$CONVEYOR_CARDS/c7" "$l" | jq -c .verdicts') || fail "verdicts failed: $out"
  [ "$(tr '\n' ' ' < "$STUB/again")" = 'c7.test c7.testlog ' ] \
    || fail "verdicts c7 at $s took c.test: two from the kept results after their output at $s was removed: it did not run again to keep output: $(cat "$STUB/again" 2>&1)"
  [ "$out" = '[{"case":"c.test: two","verdict":"main"}]' ] && [ "$(tr '\n' ' ' < "$STUB/held")" = 'c7.test c7.testlog ' ] \
    || fail "probeout c9 at a later commit, run as verdicts c7 (its failure taken from the kept results at $s) was about to make its entry: the kept output at $s was removed: $out: $(cat "$STUB/held" 2>&1)"
}

# Review E4 (issue 1688). Bug it catches: main's run at commit b2 failed a case that the open entry of commit a1 holds,
# so mainred() made no entry for b2; once main moved on, the next failed run (at c3) removed b2's output while the
# fix of a1 was still open. probeout() at c3 keeps a1's and b2's output while fixa is open, and removes both once it
# has landed.
t_probeoutopen() {
  setup "[$(issue 7 2026-01-01)]"
  local out
  out=$(eng 'w=$CONVEYOR_CARDS/c9; mkdir -p "$CONVEYOR_CARDS" "$MAINPROBEOUT/a1" "$MAINPROBEOUT/b2" && echo x > "$w.test" \
    && echo "{\"reds\":[{\"sha\":\"a1\",\"card\":\"fixa\",\"cases\":[{\"case\":\"c.test\",\"file\":\"c.test\"}]}]}" > "$MAINRED" \
    && append "$(line fixa 0 picked ok)" && probeout c3 "$w" && ls "$MAINPROBEOUT" | tr "\n" " " && echo "|" \
    && append "$(line fixa 0 landed ok)" && echo x > "$w.test" && probeout c3 "$w" && ls "$MAINPROBEOUT" | tr "\n" " "' 2>&1)
  [ "$out" = $'a1 b2 c3 |\nc3 ' ] \
    || fail "probeout c3 with a1's entry open (fixa picked), b2 with no entry, then with fixa landed: the kept output was not a1 b2 c3, then c3 alone: $out"
}

# Issue 1613. Bug it catches: with every control failing on main, verdicts() gave each failing case to the machine, so
# a landing that broke a case put the loop on a machine hold that named no landing, and the hold stood until main
# passed. Card c8 fails a.test: one and b.test: two on main while the control c.test fails there. Landing l1 ran both
# files; then landing bad changed lib/x.sh, which the pack's test map (areas.json, as main has it) links to a.test.
# a.test: one is main's, and its main-red entry names bad; b.test: two, whose file and mapped file lib/y.sh did not
# change since l1, is still the machine's, and the hold holds it alone.
# Follow-up (review): each case is judged from the landing that last ran that case (mainchanged() gives brokeby() the
# case). Landing l2, after bad, ran a.test's case three alone (ranCases), so a.test: three last passed after bad and is
# the machine's, while a.test: one, in the same file, last passed on l1 and is main's. Bug it catches: with the case
# dropped, both cases of a.test get one landing to judge from, so one of the two gets the wrong verdict.
t_mainredcontrolchanged() {
  local s v='{"files":[{"file":"a.test","cases":[{"name":"one","line":1},{"name":"three","line":2}]},{"file":"b.test","cases":[{"name":"two","line":1}]}]}'
  mrshared one; tune '.test.control = ["c.test"] | .test.map = "areas.json"'; : > "$STUB/broken"
  mkdir -p "$R/lib" && echo 't_three() { false; }' >> "$R/a.test" && echo 't_two() { false; }' > "$R/b.test" && echo y > "$R/lib/y.sh" \
    && echo '{"lib/x.sh": ["a.test"], "lib/y.sh": ["b.test"]}' > "$R/areas.json" \
    && git -C "$R" add a.test b.test lib/y.sh areas.json && git -C "$R" commit -qm 'b.test and the map' || fail "main's b.test and map could not be committed"
  mrland l1 1 '{"a.test": 1, "b.test": 1}' || fail "landing l1 could not be made"
  # bad empties ok.txt, so a.test: one passes on its parent and fails from bad on: the run that proves bad (issue 2174).
  echo x > "$R/lib/x.sh" && : > "$R/ok.txt" && git -C "$R" add lib/x.sh ok.txt && git -C "$R" commit -qm bad && s=$(git -C "$R" rev-parse HEAD) \
    && eng "append \"\$(line bad 2 landed ok '{\"sha\": \"$s\"}')\"" || fail "landing bad could not be made"
  echo l2 > "$R/l2.txt" && git -C "$R" add l2.txt && git -C "$R" commit -qm l2 && s=$(git -C "$R" rev-parse HEAD) \
    && eng "append \"\$(line l2 3 test pass '{\"times\": {\"a.test\": 1}, \"ranCases\": {\"a.test\": [\"three\"]}}')\" && append \"\$(line l2 3 landed ok '{\"sha\": \"$s\"}')\"" \
    || fail "landing l2 could not be made"
  mrv c8 "$v"
  [ "$(jq -c .verdicts "$STUB/v.c8")" = '[{"case":"a.test: one","verdict":"main"},{"case":"a.test: three","verdict":"machine"},{"case":"b.test: two","verdict":"machine"}]' ] \
    || fail "card c8 failing $v with the control c.test failing on main, after bad changed lib/x.sh (mapped to a.test) and l2 ran a.test: three alone: not main for a.test: one and machine for a.test: three and b.test: two: $(cat "$STUB/v.c8" "$STUB/v.c8.err")"
  [ "$(jq -c '[.reds[].cases[] | [.case, .landing.card]]' "$ST/mainred.json" 2>/dev/null)" = '[["a.test: one","bad"]]' ] \
    || fail "the main-red record does not hold a.test: one alone with the landing bad: $(cat "$ST/mainred.json" 2>&1)"
  [ "$(jq -c .cases "$ST/machinehold.json" 2>/dev/null)" = '["a.test: three","b.test: two"]' ] \
    || fail "the machine hold does not hold a.test: three and b.test: two alone: $(cat "$ST/machinehold.json" 2>&1)"
}
# Bug it catches: mainchanged() read main's area map against the card worktree's index, so a card whose staged change
# deletes b.test, which main's map names by file name alone, made the whole map unreadable: the link of lib/x.sh to
# a.test was lost, and a.test broken by landing bad through lib/x.sh was not main's. Card c8 is based on main before
# b.test came, so b.test is in neither its index nor its HEAD: a map read against either fails, one read against main's
# commit does not. mainchanged() itself is called.
t_mainchangeddeleted() {
  local s b w=$T/$CASE/cards/c8 out
  mrshared; b=$(git -C "$R" rev-parse HEAD); tune '.test.map = "areas.json" | .tests.patterns = ["*.test"]'
  mkdir -p "$R/lib" && echo 't_two() { :; }' > "$R/b.test" \
    && printf '%s\n' '{"area": "x", "file": "lib/x.sh"}' '{"area": "x", "test": "a.test"}' '{"area": "y", "test": "b.test"}' > "$R/areas.json" \
    && git -C "$R" add b.test areas.json && git -C "$R" commit -qm 'b.test and the map' || fail "main's b.test and map could not be committed"
  mrland l1 1 '{"a.test": 1}' || fail "landing l1 could not be made"
  echo x > "$R/lib/x.sh" && git -C "$R" add lib/x.sh && git -C "$R" commit -qm bad && s=$(git -C "$R" rev-parse HEAD) \
    && eng "append \"\$(line bad 2 landed ok '{\"sha\": \"$s\"}')\"" || fail "landing bad could not be made"
  git -C "$R" worktree add -q --detach "$w" "$b" || fail "card c8's worktree could not be made on main before b.test"
  # Main moves on past $s and deletes b.test: a map read with main's HEAD tests in place of $s's cannot name b.test,
  # so the case fails unless the given commit is read.
  git -C "$R" rm -q b.test && git -C "$R" commit -qm later || fail "main's later commit could not be made"
  out=$(eng "mainchanged a.test $s \"\$CONVEYOR_CARDS/c8\" one && echo changed" 2>&1)
  [ "$out" = changed ] || fail "mainchanged a.test $s <c8, on main before b.test> one, main's areas.json linking lib/x.sh (changed by bad) to a.test: not changed: $out"
}

# Issue 1720. Bug it catches: of several changes since the last pass, brokeby() named the first landing as the cause.
# Follow-up (review of 1720). Bug it catches: of several, brokeby() named none, though only one changed a file a.test
# reads, so the known cause and its links were lost. Landing l1 ran a.test; landing side then changed lib/y.sh, which
# a.test does not read, and landing bad lib/x.sh, which main's map links to it: bad is named, mainred() records it and
# its links, and mainchanged() still reads since. After landing l4 ran a.test, landing other changed lib/y.sh and
# landing rows added lib/v.rows.js, which a.test's text names by the glob v.*.js: rows is named (the text's *.sh names
# every file of a kind, so it makes no input of lib/y.sh). Review E1: both real cases had two landings that change
# inputs, the cause changing every input the other one does and more (a.test's lib/x.sh and docs/t.md, then docs/t.md
# alone): after landing l5 ran a.test, wide is named, with its links, though narrow is newer. After landing l6 ran
# a.test, tie1 and tie2 each change lib/x.sh alone: since alone, as either may be the cause. After landing l2 ran
# a.test, a commit pushed by hand changed lib/x.sh and landing after lib/y.sh: since alone, as that commit may be the
# cause. After landing l3 ran a.test, landing one, brought to main by a merge commit: one is named, as the merge is no
# second change. After landing l7 ran a.test, own changes a.test itself and lib/x.sh and late docs/t.md alone: since
# alone, as a change to the test's own text is no cause over a change to a file it reads. brokeby() itself is called.
# Review E3: of several changes, a document a.test does not read is no cause (t_mainredcontrolchanged). Bug it catches
# here: a document a.test reads dropped with those, so the landing before it is named though the document may be the
# cause: docs/m.md (the map links it to a.test), docs/l.md (main's test links do) and docs/t.md (a.test names it).
t_brokebyonlychange() {
  local s l1 l2 l3 l4 l5 l6 l7 m got want d p
  mrshared; tune '.test.map = "areas.json"'
  mkdir -p "$R/lib" "$R/docs" "$R/.conveyor" && echo '{"lib/x.sh": ["a.test"], "docs/m.md": ["a.test"]}' > "$R/areas.json" \
    && echo '{"docs/l.md": ["a.test"]}' > "$R/.conveyor/test-links.json" && echo '# reads t.md and lib/v.*.js, not each *.sh' >> "$R/a.test" \
    && git -C "$R" add -f areas.json .conveyor/test-links.json a.test && git -C "$R" commit -qm 'the map' || fail "main's map could not be committed"
  put() { echo "$1" > "$R/$2" && git -C "$R" add "$2" && git -C "$R" commit -qm "$1" && s=$(git -C "$R" rev-parse HEAD); } # <subject> <file>
  land() { put "$1" "$3" && eng "append \"\$(line $1 $2 landed ok '{\"sha\": \"$s\"}')\""; } # <card> <issue> <the file it changes>
  mrland l1 1 '{"a.test": 1}' && l1=$(git -C "$R" rev-parse HEAD) && land side 2 lib/y.sh && land bad 3 lib/x.sh \
    || fail "landings l1, side and bad could not be made"
  # blamed(): a.test: one passes on bad's parent; that check (issue 2174) is mainredproof.test.sh's t_mainredblamed*.
  got=$(eng "blamed() { :; }; brokeby a.test $s a.test one; mainred c9 'a.test: one' a.test $s && jq -c '.reds[0].cases[0] | [.case, .landing, .links]' \"\$MAINRED\"; mainchanged a.test $s . one && echo changed" 2>&1)
  want=$(printf '%s\n' "{\"sha\":\"$s\",\"card\":\"bad\",\"issue\":3,\"links\":{\"lib/x.sh\":[\"a.test\"]},\"since\":\"$l1\"}" \
    "[\"a.test: one\",{\"sha\":\"$s\",\"card\":\"bad\",\"issue\":3},{\"lib/x.sh\":[\"a.test\"]}]" changed)
  [ "$got" = "$want" ] \
    || fail "brokeby a.test $s a.test one, mainred c9 'a.test: one' a.test $s and mainchanged a.test $s . one, after l1 ran a.test, side changed lib/y.sh and bad lib/x.sh (mapped to a.test): not bad with since $l1, a case with bad and its links, and changed: $got"
  mrland l4 10 '{"a.test": 1}' && l4=$(git -C "$R" rev-parse HEAD) && land other 11 lib/y.sh && land rows 12 lib/v.rows.js \
    || fail "landings l4, other and rows could not be made"
  got=$(eng "brokeby a.test $s a.test one | jq -c '[.card, .since]'" 2>&1)
  [ "$got" = "[\"rows\",\"$l4\"]" ] \
    || fail "brokeby a.test $s a.test one, after l4 ran a.test, other changed lib/y.sh and rows added lib/v.rows.js (a.test names lib/v.*.js): did not name rows with since $l4: $got"
  mrland l5 13 '{"a.test": 1}' && l5=$(git -C "$R" rev-parse HEAD) && echo wide > "$R/docs/t.md" && git -C "$R" add docs/t.md \
    && land wide 14 lib/x.sh && land narrow 15 docs/t.md || fail "landings l5, wide and narrow could not be made"
  # Its links hold no docs/t.md: no pass of a.test in the test results cache read it (landingof(), issue 2141).
  got=$(eng "brokeby a.test $s a.test one | jq -c '[.card, .links, .since]'" 2>&1)
  [ "$got" = "[\"wide\",{\"lib/x.sh\":[\"a.test\"]},\"$l5\"]" ] \
    || fail "brokeby a.test $s a.test one, after l5 ran a.test, wide changed lib/x.sh and docs/t.md and then narrow docs/t.md (both read by a.test): did not name wide with its link of lib/x.sh alone and since $l5: $got"
  mrland l6 16 '{"a.test": 1}' && l6=$(git -C "$R" rev-parse HEAD) && land tie1 17 lib/x.sh && land tie2 18 lib/x.sh \
    || fail "landings l6, tie1 and tie2 could not be made"
  got=$(eng "brokeby a.test $s a.test one" 2>&1)
  [ "$got" = "{\"since\":\"$l6\"}" ] \
    || fail "brokeby a.test $s a.test one, after l6 ran a.test, tie1 and then tie2 each changed lib/x.sh alone: not since $l6 alone: $got"
  mrland l2 4 '{"a.test": 1}' && l2=$(git -C "$R" rev-parse HEAD) && put hand lib/x.sh && land after 5 lib/y.sh \
    || fail "landing l2, the commit pushed by hand and landing after could not be made"
  got=$(eng "brokeby a.test $s a.test one" 2>&1)
  [ "$got" = "{\"since\":\"$l2\"}" ] \
    || fail "brokeby a.test $s a.test one, after l2 ran a.test, a commit pushed by hand changed lib/x.sh (mapped to a.test) and landing after lib/y.sh: not since $l2 alone: $got"
  mrland l3 6 '{"a.test": 1}' && l3=$(git -C "$R" rev-parse HEAD) && land one 7 lib/x.sh \
    && m=$(git -C "$R" commit-tree 'HEAD^{tree}' -p HEAD -p 'HEAD^' -m merge) && git -C "$R" update-ref HEAD "$m" \
    || fail "landing l3, landing one and its merge commit could not be made"
  got=$(eng "brokeby a.test $m a.test one | jq -c '[.card, .since]'" 2>&1)
  [ "$got" = "[\"one\",\"$l3\"]" ] \
    || fail "brokeby a.test $m a.test one, after l3 ran a.test and a merge commit brought landing one to main: did not name one with since $l3: $got"
  # Bug it catches (fail.test.sh on main): naming the landing that changed the test file itself, when a later landing
  # changed another input the test reads (there, the code that wrote the leftover file the failing case refused).
  mrland l7 19 '{"a.test": 1}' && l7=$(git -C "$R" rev-parse HEAD) && echo '# own' >> "$R/a.test" && git -C "$R" add a.test \
    && land own 20 lib/x.sh && land late 21 docs/t.md || fail "landings l7, own and late could not be made"
  got=$(eng "brokeby a.test $s a.test one" 2>&1)
  [ "$got" = "{\"since\":\"$l7\"}" ] \
    || fail "brokeby a.test $s a.test one, after l7 ran a.test, own changed a.test and lib/x.sh and then late docs/t.md (read by a.test): not since $l7 alone: $got"
  for d in m l t; do
    mrland "p$d" 8 '{"a.test": 1}' && p=$(git -C "$R" rev-parse HEAD) && land "q$d" 9 lib/x.sh && put "$d" "docs/$d.md" \
      || fail "landings p$d and q$d and the change of docs/$d.md could not be made"
    got=$(eng "brokeby a.test $s a.test one" 2>&1)
    [ "$got" = "{\"since\":\"$p\"}" ] \
      || fail "brokeby a.test $s a.test one, after p$d ran a.test, landing q$d changed lib/x.sh and a later commit docs/$d.md, which a.test reads: not since $p alone: $got"
  done
}

# Bug (#1594, E6): a card's files run side by side, so the time limit stops several at once. testfails() lists them
# all in stopped, but timeout names only the last: verdicts() read timeout alone, so c.test, stopped beside d.test,
# never ran on main and got no verdict, and main's red went unrecorded for it.
t_mainredstopped() {
  redrunner ''
  local w=$T/$CASE/cards/c7 out
  printf 't_two() { false; }\n' > "$R/c.test" && printf 't_three() { false; }\n' > "$R/d.test" && git -C "$R" add c.test d.test \
    && git -C "$R" commit -qm tests && git -C "$R" worktree add -q --detach "$w" || fail "the card's worktree could not be made"
  out=$(eng 'TEST_TIMEOUT=1; TEST_WAIT=; TEST_RUN=; TEST_FREE=; verdicts c7 "$CONVEYOR_CARDS/c7" '"'"'{"files":[],"timeout":{"sec":1,"file":"d.test"},"stopped":["c.test","d.test"]}'"'"' | jq -c .verdicts') \
    || fail "verdicts failed: $out"
  [ "$out" = '[{"case":"c.test","verdict":"main"},{"case":"d.test","verdict":"main"}]' ] \
    || fail "with c.test and d.test both stopped by the time limit, each did not get main's verdict: $out: $(cat "$STUB/redlist" 2>&1)"
}

# Bug (E6, follow-up of #1594): main's run stopped c.test and d.test at their time limits (testfails() stopped; timeout
# names only d.test). mainkeep() left out only timeout's file, so it kept c.test as passed on main (res null), and the
# next card's probe took that result and did not run c.test there. Only a.test, which ended, is kept. Bug it catches
# too (E3, #1594 follow-up): b.test, which still waited for its temp space (testfails() waiting, not stopped), was kept
# as passed on main though none of its tests ran.
t_mainkeepstopped() {
  local mf='{"files":[],"timeout":{"sec":1,"file":"d.test"},"stopped":["c.test","d.test"],"waiting":["b.test"]}' u='[{"file":"a.test","case":null},{"file":"b.test","case":null},{"file":"c.test","case":null},{"file":"d.test","case":null}]' out
  mrshared
  out=$(eng 'rm -f "$MAINPROBE"; sha='"$s"' dk="" hits="[]" ctl="[]" mf='"'$mf'"'; mainkeep c7 '"'$u'"'; jq -c ".files | keys" "$MAINPROBE"' 2>&1)
  [ "$out" = '["a.test"]' ] || fail "mainkeep of units $u after main's run $mf kept files other than a.test: $out"
}

# Issue 1662 (E6, review). Bug it catches: card c7's run of a.test on main did not start for want of room in the temp
# space (its runner logged `TESTRUN host<TAB>a.test<TAB><why>`), and mainkeep() kept a.test as passed on main (res
# null), so card c8's probe at the same commit, once room came back, took that pass and did not run a.test there: a
# red main went unseen. c8 runs a.test on main and gets main's verdict.
t_mainkeephost() {
  local s fl='{"files":[{"file":"a.test","cases":[{"name":"one","line":1}]}]}'
  mrshared; : > "$STUB/noroom"
  { echo '[ ! -e "$STUB/noroom" ] || { printf "== a.test\nTESTRUN host\ta.test\tno room\n-- notrun a.test\n" >> "$CONVEYOR_TEST_LOG/r"; exit 1; }'
    cat "$STUB/mainrun-cmd"; } > "$STUB/cmd.new" && mv "$STUB/cmd.new" "$STUB/mainrun-cmd" || fail "main's run could not be refused room"
  mrv c7 "$fl"; rm -f "$STUB/noroom"; mrv c8 "$fl"
  [ "$(tr '\n' ' ' < "$STUB/mainruns" 2>/dev/null)" = 'a.test ' ] && [ "$(jq -c .verdicts "$STUB/v.c8")" = '[{"case":"a.test: one","verdict":"main"}]' ] \
    || fail "card c8, failing $fl after c7's run of a.test on main did not start for want of room (TESTRUN host), did not run a.test there and get main: runs $(cat "$STUB/mainruns" 2>&1); $(cat "$STUB/v.c8" "$STUB/v.c8.err")"
}

# Issue 1639 (E2, review). Bug it catches: the results of a run on main were kept by main's commit and dependency
# folders alone, so after an engine update a card at the same commit read a result that the older engine's testfails()
# had read (a node load failure kept with its file's path as its case), and as its own run now names no case for that
# failure, the verdict was the card's. Card c7 runs a.test on main under engine e1; c8, at the same commit and folders
# under engine e2, runs a.test on main again.
t_mainprobeengine() {
  local s c fl='{"files":[{"file":"a.test","cases":[{"name":"one","line":1}]}]}'
  mrshared
  for c in c7 c8; do
    git -C "$R" worktree add -q --detach "$T/$CASE/cards/$c" || fail "card $c's worktree could not be made"
    eng 'RAN=e'"${c#c}"'; TEST_WAIT=; TEST_RUN=; TEST_FREE=; verdicts '"$c"' "$CONVEYOR_CARDS/'"$c"'" '"'$fl'"'' > "$STUB/v.$c" 2>&1
  done
  [ "$(tr '\n' ' ' < "$STUB/mainruns")" = 'a.test a.test ' ] \
    || fail "card c8, failing $fl under engine e8 at the commit c7 ran a.test on under engine e7, read c7's run and did not run a.test on main again: $(cat "$STUB/mainruns" "$STUB/v.c8")"
}

# Bug (E6, follow-up of #1594): redrun() read timeout alone, so of two files the time limit stopped (testfails()
# stopped), the one timeout did not name got the verdict none, not fail. The stand-in tests() ends as a time-out does
# (124) and testfails() names both files stopped: each file's verdict is fail.
t_redrunstopped() {
  local got c='[{"name":"c.test","file":"c.test","files":[],"case":""},{"name":"d.test","file":"d.test","files":[],"case":""}]'
  mkdir -p "$T/$CASE"
  got=$( cd "$T/$CASE" && eval "$(sed -n '/^redrun() {/,/^}/p' "$SRC/lib/mainred.sh")"; eval "$(sed -n '/^scoped() {/,/^}/p' "$SRC/lib/testrun.sh")"
    names() { :; }; tests() { mkdir -p "$1.testlog" && : > "$1.testlog/a.log"; return 124; }; testlogs() { echo "$1.testlog/a.log"; }
    testfails() { echo '{"files":[],"timeout":{"sec":1,"file":"d.test"},"stopped":["c.test","d.test"]}'; }
    redrun "$T/$CASE/wt" "$c" | jq -c 'map(.verdict)' ) || fail "redrun() did not run: $got"
  [ "$got" = '["fail","fail"]' ] || fail "redrun of $c, with testfails() naming c.test and d.test stopped, did not fail both: $got"
}

# Bug it catches: a run on main that never started (tests() returned before its command ran; in the loop, 2026-11-27,
# a TEST_STILL a test inherited made its engine's check refuse) left no log and no output and exited 1, and redrun()
# gave each case fail, so the proof read main as red for cases that never ran. Each gets none. A command that writes
# output but no log still says only its exit: fail.
t_redrunnostart() {
  local got c='[{"name":"c.test","file":"c.test","files":[],"case":""},{"name":"d.test","file":"d.test","files":[],"case":""}]'
  mkdir -p "$T/$CASE"
  got=$( cd "$T/$CASE" && eval "$(sed -n '/^redrun() {/,/^}/p' "$SRC/lib/mainred.sh")"; eval "$(sed -n '/^scoped() {/,/^}/p' "$SRC/lib/testrun.sh")"
    names() { :; }; tests() { return 1; }; testlogs() { :; }
    redrun "$T/$CASE/wt" "$c" | jq -c 'map(.verdict)' ) || fail "redrun() did not run: $got"
  [ "$got" = '["none","none"]' ] || fail "redrun of $c, whose run never started (no log, no output, exit 1), did not give each none: $got"
  got=$( cd "$T/$CASE" && eval "$(sed -n '/^redrun() {/,/^}/p' "$SRC/lib/mainred.sh")"; eval "$(sed -n '/^scoped() {/,/^}/p' "$SRC/lib/testrun.sh")"
    names() { :; }; tests() { echo broken > "$1.test"; return 1; }; testlogs() { :; }
    redrun "$T/$CASE/wt" "$c" | jq -c 'map(.verdict)' ) || fail "redrun() did not run: $got"
  [ "$got" = '["fail","fail"]' ] || fail "redrun of $c, whose command printed output and exited 1 with no log, did not fail each: $got"
}

# R273. Bug it catches: when the main-red entry of main's commit names no landing, verdicts() took brokeMain from the
# newest entry holding the case, so a case fixed and broken again blamed the landing that broke it the first time.
# E8 (review). Bug it catches: verdicts() read brokeMain only from the entry of main's commit, but while the fix card of
# an older entry holding the case is open, mainred() adds the case to no entry of main's commit (a landing since then
# did not break it), so brokeMain lost the known cause.
# The entry of commit 1111... holds b.test: flaky, broken by landing old, its fix card cold <its last step>; b.test:
# flaky now fails on main (another commit) and no landing ran b.test. Closed: the case is broken again, a new entry of
# main's commit names no landing, and brokeMain is none, not old. Picked (open): the case stays in the old entry alone
# and brokeMain is old.
# E8 (review, again). Bug it catches: when another failure already made the entry of main's commit, mainred() adds the
# case to it with no landing (brokeby() searches a limited depth), and verdicts() stopped there. Picked, with that
# entry (head): the old entry's landing is still named, and the record holds both entries.
# Bug it catches (newer): verdicts() read the older entries oldest first, so when the case was fixed on main and broken
# again by landing new, which a newer entry (its fix card cnew open too) names, while cold stays blocked, brokeMain
# named old, the landing of the first break.
# E10 (review). Bug it catches: with no entry for the new break (mainred() adds none while cold is open), verdicts()
# named old, though the case passed on main after old's landing and broke again: landings on main after old's are
# fixed (its test line ran b.test, so passed it) and new (which did not run it). Proved (b.test: flaky run alone
# passes on fixed, new's parent, and fails on new: $STUB/pre): brokeMain is new, as brokeby() finds it, and the record
# still holds the old entry alone. Again (follow-up of issue 2174). Bug it catches: verdicts() named brokeby()'s guess
# new with no run, though the case fails on fixed, new's parent, too: brokeMain is none.
# Issue 1611. Bug it catches (deep): brokeby() searched only the last TESTLINK_DEPTH commits of main, so with that
# many landings after new (each changing nothing and running no test) it did not reach fixed, and verdicts() named
# old, the first break's landing. brokeMain is new (b.test: flaky passes on fixed, as in proved). Bug it catches (unknown): after fixed (which ran b.test, so passed
# it) no landing is on main, only a commit pushed by hand, and verdicts() named old. brokeMain is none: no landing
# broke the case, and old's landing did not.
# E1 (review). Bug it catches (two): old broke b.test: flaky and c.test: three (one entry, cold open), fixed ran
# b.test alone, then a commit pushed by hand broke flaky again; both fail. verdicts() stopped at flaky, whose cause is
# not known, and named none, though no landing after old's ran c.test, so old still broke three. brokeMain is old.
mrland() { # <card> <issue> [<its test line's times, as JSON>]: a landing of <card> on main, with its test and landed lines
  local s t=${3:-'{}'}
  echo "$1" > "$R/$1.txt" && git -C "$R" add "$1.txt" && git -C "$R" commit -qm "$1" && s=$(git -C "$R" rev-parse HEAD) \
    && eng "append \"\$(line $1 $2 test pass '{\"times\": $t}')\" && append \"\$(line $1 $2 landed ok '{\"sha\": \"$s\"}')\""
}
# TESTLINK_DEPTH landings on main (mainred.sh's own value), each changing nothing, running no test and with its landed line.
mrdeep() {
  local n s i
  n=$(sed -n 's/^TESTLINK_DEPTH=\([0-9][0-9]*\)$/\1/p' "$SRC/lib/mainred.sh") && [ -n "$n" ] && s=$(git -C "$R" rev-parse HEAD) || return 1
  for ((i = 1; i <= n; i++)); do
    printf 'commit refs/heads/main\ncommitter u <u@example.com> 1700000000 +0000\ndata 1\nu\n'
    [ "$i" -gt 1 ] || printf 'from %s\n' "$s"
    printf '\n'
  done | git -C "$R" fast-import --quiet || return 1
  ( export MRDEEP=$n; eng 'git rev-list -n "$MRDEEP" HEAD | jq -cRn --arg repo "$REPO" "[inputs] | to_entries[] | {card: \"u\(.key)\", issue: (1000 + .key),
    step: \"landed\", time: (now | todate), tokens: {claude: 0, codex: 0}, result: \"ok\", sha: .value, reason: \"\", repo: \$repo}" | stdb append cards' )
}
mrblame() { # <cold's last step> <brokeMain, as JSON> <entries the record then holds> [head | newer | again | deep | unknown | two]
  local v fl='{"of":null,"files":[{"file":"b.test","cases":[{"name":"flaky","line":"1"}]}],"timeout":null}' vs='"main"' c3=()
  [ "${4:-}" != two ] || { c3=('1 fail three' '2 fail three' 'main fail three'); vs='"main","main"'
    fl='{"of":null,"files":[{"file":"b.test","cases":[{"name":"flaky","line":"1"}]},{"file":"c.test","cases":[{"name":"three","line":"1"}]}],"timeout":null}'; }
  rerunsetup '1 fail flaky' '2 fail flaky' 'main fail flaky' "${c3[@]}"; rerunfiles
  jq -cn --arg two "${4:-}" '{reds: [{sha: "1111111111111111111111111111111111111111", card: "cold", cases: ([{case: "b.test: flaky", file: "b.test", by: "c1", files: ["b.test"], last: ""}]
    + if $two == "two" then [{case: "c.test: three", file: "c.test", by: "c1", files: ["c.test"], last: ""}] else [] end
    | map(. + {landing: {sha: "2222222222222222222222222222222222222222", card: "old", issue: 1}}))}]}' > "$ST/mainred.json" || fail "the old entry could not be written"
  [ "${4:-}" != head ] || { jq -c --arg s "$(git -C "$R" rev-parse refs/heads/main)" '.reds += [{sha: $s, card: null, cases: [{case: "c.test: other", file: "c.test", by: "c2", files: ["c.test"], last: ""}]}]' \
    "$ST/mainred.json" > "$ST/mainred.new" && mv "$ST/mainred.new" "$ST/mainred.json"; } || fail "the entry of main's commit could not be written"
  [ "${4:-}" != newer ] || { jq -c '.reds += [{sha: "3333333333333333333333333333333333333333", card: "cnew", cases: [{case: "c.test: other", file: "c.test", by: "c2", files: ["c.test"], last: ""},
    {case: "b.test: flaky", file: "b.test", by: "c3", files: ["b.test"], last: "", landing: {sha: "4444444444444444444444444444444444444444", card: "new", issue: 2}}]}]' \
    "$ST/mainred.json" > "$ST/mainred.new" && mv "$ST/mainred.new" "$ST/mainred.json" && eng 'append "$(line cnew 0 picked ok)"'; } || fail "the newer entry could not be written"
  case ${4:-} in again | proved | deep | unknown | two)
    { mrland old 1 && jq -c --arg s "$(git -C "$R" rev-parse HEAD)" '.reds[0].cases[].landing.sha = $s' "$ST/mainred.json" > "$ST/mainred.new" \
      && mv "$ST/mainred.new" "$ST/mainred.json" && mrland fixed 2 '{"b.test": 1}'; } || fail "the landings on main could not be made"
    case $4 in
      again) mrland new 3 ;;
      proved | deep) printf '[ "$(git rev-parse HEAD 2>/dev/null)" != %s ] || n=fixed\n' "$(git -C "$R" rev-parse HEAD)" > "$STUB/pre" \
        && mrland new 3 && { [ "$4" != deep ] || mrdeep; } ;;
      unknown | two) echo hand > "$R/hand.txt" && git -C "$R" add hand.txt && git -C "$R" commit -qm hand ;;
    esac || fail "the commits on main after fixed could not be made" ;;
  esac
  eng 'append "$(line cold 0 '"$1"' ok)"' || fail "card cold's line could not be written"
  git -C "$R" worktree add -q --detach "$T/$CASE/cards/c7" && rerunedit 'echo two >> a.txt' || fail "the card's worktree could not be made"
  v=$(mrverdicts "$fl") || fail "verdicts failed: $v"
  [ "$(jq -c '[.verdicts[].verdict, .brokeMain]' <<<"$v")" = "[$vs,$2]" ] && [ "$(jq '.reds | length' "$ST/mainred.json")" = "$3" ] \
    || fail "given b.test: flaky failing on main with fix card cold $1, verdicts() did not name $2 in brokeMain, or the record does not hold $3 entries: $v: $(cat "$ST/mainred.json" 2>&1)"
}
t_mainredblameold() { mrblame closed null 2; }
t_mainredblameopen() { mrblame picked '"old"' 1; }
t_mainredblamehead() { mrblame picked '"old"' 2 head; }
t_mainredblamenewer() { mrblame picked '"new"' 2 newer; }
t_mainredblameagain() { mrblame picked null 1 again; }
t_mainredblameproved() { mrblame picked '"new"' 1 proved; }
t_mainredblamedeep() { mrblame picked '"new"' 1 deep; }
t_mainredblameunknown() { mrblame picked null 1 unknown; }
t_mainredblametwo() { mrblame picked '"old"' 1 two; }

# bkinit <text of tests/x.test.sh>: the case's repository, with that test file. bkland <card> <issue> <the rest of its
# test line, as JSON>: a landing of that card that changes lib/a.sh, with its test line and landed line in the case's
# card records. bkblame <case>: the card brokeby() blames for <case> of tests/x.test.sh at HEAD, as brokeby() reads them.
bkinit() { BR=$T/$CASE/r; mkdir -p "$BR/tests" "$BR/lib" && git -C "$BR" init -q && printf '%s\n' "$1" > "$BR/tests/x.test.sh" || fail "the repository"; }
bkland() {
  echo "$1" > "$BR/lib/a.sh"; git -C "$BR" add -A; git -C "$BR" commit -qm "$1"
  jq -cn --arg c "$1" --argjson n "$2" --arg s "$(git -C "$BR" rev-parse HEAD)" --argjson t "$3" \
    '({card: $c, issue: $n, step: "test", result: "pass"} + $t), {card: $c, issue: $n, step: "landed", result: "ok", sha: $s}' >> "$T/$CASE/cards.jsonl"
}
bkblame() {
  ( cd "$BR" && eval "$(sed -n '/^brokeby() {/,/^}/p; /^landingof() {/,/^}/p; /^TESTLINK_DEPTH=/p' "$SRC/lib/mainred.sh")"
    stdb() { cat "$T/$CASE/cards.jsonl"; }
    brokeby tests/x.test.sh HEAD tests/x.test.sh "$1" | jq -r .card )
}

# Bug (O255): brokeby() took a card's test line that names the file in why or times as a run of the red case, before it
# looked at ranCases; a card that ran only some cases of the file (its ranCases for the file lack the case) stopped the
# walk, and p2 was not named. Landings, oldest first: l1 ran the whole file (why alone), p2 ran only `other` of it
# (why and ranCases). For the case `partial`, the landing after l1 broke it: p2.
t_brokebypartial() {
  local got
  bkinit $'t_partial() { :; }\nt_other() { :; }'
  bkland l1 1 '{"why": {"tests/x.test.sh": "linked"}}'
  bkland p2 2 '{"why": {"tests/x.test.sh": "linked"}, "ranCases": {"tests/x.test.sh": ["other"]}}'
  got=$(bkblame partial) || fail "brokeby found no landing: $got"
  [ "$got" = p2 ] || fail "brokeby for the case partial blamed $got, not p2, the landing after the last one that ran it (l1)"
}

# Bug (O255, review): a test line's ranCases for another file that the test file names (here tests/y.test.sh, in a
# comment) were read as a partial run of this file, so its full run (times) did not count and the walk went past it.
# Landings, oldest first: l1 ran the whole file, f2 ran the whole file and only `zz` of y.test.sh, b3 ran nothing of it.
# For the case `partial`, the landing after f2 broke it: b3.
t_brokebyother() {
  local got
  bkinit $'# its cases join those of tests/y.test.sh\nt_partial() { :; }'
  bkland l1 1 '{"why": {"tests/x.test.sh": "linked"}}'
  bkland f2 2 '{"times": {"tests/x.test.sh": 3}, "ranCases": {"tests/y.test.sh": ["zz"]}}'
  bkland b3 3 '{}'
  got=$(bkblame partial) || fail "brokeby found no landing: $got"
  [ "$got" = b3 ] || fail "brokeby for the case partial blamed $got, not b3, the landing after f2, whose test line ran the whole file and some cases of y.test.sh"
}

# Bug (O252): mainred() gave jq the links of the landing that broke a case as one argument (--argjson), testlinks()
# main's whole .conveyor/test-links.json and the new links, and linksonly() main's copy too; over 128 KiB Linux refuses
# to start jq, so the case's landing was not recorded, the fix card's links were not staged, and its change was not
# taken as the links alone. Each map here is over 128 KiB: main's links are 2,000 entries, and the landing that broke
# tests/b.test.sh changes 2,000 files of long names, so its links in the main-red record, and the new links testlinks()
# stages, are 2,000 entries too. The record names the landing with all its links, they are staged beside main's, and
# the change is still the links alone.
t_mainredbiglinks() {
  local w=$T/$CASE got s
  linkfix "$(jq -cn '[range(2000) | {key: "lib/\(.)-\("x" * 60).sh", value: ["tests/t.test.sh"]}] | from_entries')"
  rm -f "$w/mainred.json"; mkdir -p "$w/fix/src" "$w/fix/tests" && echo 't_b() { :; }' > "$w/fix/tests/b.test.sh" \
    && seq 2000 | sed "s/\$/-$(printf 'y%.0s' {1..60}).sh/" | (cd "$w/fix/src" && xargs touch) \
    && git -C "$w/fix" add -A && git -C "$w/fix" commit -qm landing && s=$(git -C "$w/fix" rev-parse HEAD) || fail "the landing of 2,000 files"
  [ "$(wc -c < "$w/fix/.conveyor/test-links.json")" -gt 131072 ] || fail "main's links over 128 KiB were not made"
  got=$( cd "$w/fix" && eval "$(linkfns)" && eval "$(sed -n '/^mainred() {/,/^}/p; /^landingof() {/,/^}/p' "$SRC/lib/mainred.sh")"
    export MAINRED=$w/mainred.json
    mainred c9 "tests/b.test.sh: b" tests/b.test.sh "$s" "$s cbreak 5" && jq -c '.reds[0].card = "cfix"' "$MAINRED" > "$MAINRED.new" && mv "$MAINRED.new" "$MAINRED" \
      && testlinks cfix "$w/fix" && linksonly cfix "$w/fix" && echo only ) || fail "mainred(), testlinks() or linksonly() failed with link maps over 128 KiB: $got"
  [ "$(jq -c '.reds[0].cases[0] | [.landing.card, (.links | length), (.links | [.[]] | unique)]' "$w/mainred.json" 2>/dev/null)" = '["cbreak",2000,[["tests/b.test.sh"]]]' ] \
    || fail "with the landing's links over 128 KiB, the main-red record does not name the landing cbreak with its 2,000 links: $(head -c 300 "$w/mainred.json" 2>&1)"
  [ "$got" = only ] && jq -e 'length == 4000 and .["src/1-\("y" * 60).sh"] == ["tests/b.test.sh"]' "$w/fix/.conveyor/test-links.json" >/dev/null \
    && [ "$(git -C "$w/fix" diff --cached --name-only)" = .conveyor/test-links.json ] \
    || fail "with main's links and the new links each over 128 KiB, the new links were not staged beside main's, or the change was not the links alone: $got"
}
# Issue 1487. Bug it catches: depkey() read only the stat of node_modules itself, so restoring one file deep in it
# (node_modules/jsdom/lib/api.js, as a hand repair does) left the key as it was, and mainprobe() reused a failure kept
# at the same commit from before the repair. The broken and the restored file have the same size and mtime, so only
# the change time, which no program sets back, tells them apart: a key of size or mtime alone fails here.
t_mainreddepsdeep() {
  local f k1 k2 c0 i=0
  setup "[]"; tune '.linkFromMain = ["node_modules"]'
  f=$R/node_modules/jsdom/lib/api.js
  mkdir -p "${f%/*}" && echo good > "$f" && cp -p "$f" "$STUB/api.js.was" && echo evil > "$f" && touch -r "$STUB/api.js.was" "$f" \
    || fail "main's node_modules could not be made"
  k1=$(eng depkey) && [ -n "$k1" ] || fail "depkey gave no key: $k1"
  c0=$(. "$SRC/lib/portable.sh"; p_ctimens "$f")
  # The restore must land on a later ctime tick than the break for any key to see it: copy again until it does.
  until cp -p "$STUB/api.js.was" "$f" && [ "$(. "$SRC/lib/portable.sh"; p_ctimens "$f")" != "$c0" ] || [ $((i += 1)) -gt 1000 ]; do :; done
  k2=$(eng depkey)
  [ "$k2" != "$k1" ] || fail "depkey kept its key after node_modules/jsdom/lib/api.js was restored (same size and mtime), so a failed probe would be reused: $k1"
}

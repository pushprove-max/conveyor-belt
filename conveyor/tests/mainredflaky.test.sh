#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: a case that fails in a card, passes on main and is in a file the card does not change is one sighting
# on the flaky-test record (mainred.sh verdicts(), flaky.sh flakycard(): issue 1829).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner. mrshared() and mrv() are mainredproof.test.sh's; eng() is mainred.test.sh's.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/mainred.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/mainredproof.sh"

MRFL='{"files":[{"file":"a.test","cases":[{"name":"one","line":1}]}]}' # the card's last run: a.test: one failed
mrflc() { printf 'c20260101T000000-repo-%s' "$1"; } # the id of the card of issue <n>
# Card <n>'s worktree on main's commit, with <file> staged as its change (<file> gets one line more).
mrflcard() { # <n> <file>
  local w; w=$T/$CASE/cards/$(mrflc "$1")
  git -C "$R" worktree add -q --detach "$w" && echo '# changed' >> "$w/$2" && git -C "$w" add "$2" || fail "card $1's worktree could not be made"
}
mrflentries() { jq -c '[.entries[]? | [.case, .source, .card, .issue]]' "$ST/flaky.json" 2>/dev/null || echo '[]'; }

# Bug it catches (issue 1829): a.test: one failed in every run of a card and passed on main, so its verdict was card,
# and nothing counted it: it failed in three cards that did not change a.test and was never kept off. Card 7, whose
# change is to another file, adds one entry with the card as its source, its issue and a note that names main's
# commit. Its second fix round fails the case again and adds no entry: one card is one source.
t_mainredflakycard() {
  local c s; c=$(mrflc 7) # s: main's commit, set by mrshared()
  mrshared one; mrflcard 7 b.txt
  mrv "$c" "$MRFL"
  [ "$(jq -c .verdicts "$STUB/v.$c")" = '[{"case":"a.test: one","verdict":"card"}]' ] || fail "card $c given $MRFL, a.test: one passing on main: not the card's: $(cat "$STUB/v.$c" "$STUB/v.$c.err")"
  [ "$(mrflentries)" = "[[\"a.test: one\",\"$c\",\"$c\",7]]" ] \
    || fail "card $c given $MRFL, a.test: one passing on main and the change in b.txt alone: not one entry from the card: $(cat "$ST/flaky.json" 2>&1) $(cat "$STUB/v.$c.err")"
  [ "$(jq -r '.entries[0].note' "$ST/flaky.json")" = "failed in the card, passed on main at ${s:0:12}; the card does not change its file" ] \
    || fail "card $c given $MRFL: the entry's note does not name main's commit ${s:0:12}: $(cat "$ST/flaky.json")"
  mrv "$c" "$MRFL"
  [ "$(mrflentries)" = "[[\"a.test: one\",\"$c\",\"$c\",7]]" ] || fail "card $c given $MRFL a second time: a second entry was added: $(cat "$ST/flaky.json")"
}

# Bug it catches: the card's own test counted as flaky. Card 7's change edits a.test: its failure there is the card's
# to fix, and adds no entry, though main's a.test passes.
t_mainredflakyown() {
  local c; c=$(mrflc 7)
  mrshared one; mrflcard 7 a.test
  mrv "$c" "$MRFL"
  [ "$(jq -c .verdicts "$STUB/v.$c")" = '[{"case":"a.test: one","verdict":"card"}]' ] || fail "card $c given $MRFL, its change editing a.test: not the card's: $(cat "$STUB/v.$c" "$STUB/v.$c.err")"
  [ "$(mrflentries)" = '[]' ] || fail "card $c given $MRFL, its change editing a.test: an entry was added: $(cat "$ST/flaky.json")"
}

# Bug it catches (review E2): a case main's run did not run counted as passing there. Main's a.test still passes,
# but no longer holds case one (the runner prints no `ok one`): card 7's failure of a.test: one is the card's, and adds
# no entry.
t_mainredflakygone() {
  local c; c=$(mrflc 7)
  mrshared gone:one; mrflcard 7 b.txt
  mrv "$c" "$MRFL"
  [ "$(jq -c .verdicts "$STUB/v.$c")" = '[{"case":"a.test: one","verdict":"card"}]' ] || fail "card $c given $MRFL, main's a.test passing without case one: not the card's: $(cat "$STUB/v.$c" "$STUB/v.$c.err")"
  [ "$(mrflentries)" = '[]' ] || fail "card $c given $MRFL, main's a.test passing without running case one: an entry was added: $(cat "$ST/flaky.json")"
}

# Bug it catches (review E2): a file main's run could not start (no temp file: the runner logs `TESTRUN host`, as
# .conveyor/test-changed.sh nostart() does) counted as passing there. Card 7's failure of a.test: one adds no entry.
t_mainredflakyhost() {
  local c; c=$(mrflc 7)
  mrshared one; mrflcard 7 b.txt
  printf '%s\n' '{ echo "== a.test"; printf "TESTRUN host\ta.test\tno temp file\n"; echo "-- notrun a.test"; } >> "$CONVEYOR_TEST_LOG/r"; exit 1' > "$STUB/mainrun-cmd"
  mrv "$c" "$MRFL"
  [ "$(jq -c .verdicts "$STUB/v.$c")" = '[{"case":"a.test: one","verdict":"card"}]' ] || fail "card $c given $MRFL, main's a.test not started: not the card's: $(cat "$STUB/v.$c" "$STUB/v.$c.err")"
  [ "$(mrflentries)" = '[]' ] || fail "card $c given $MRFL, main's run not starting a.test: an entry was added: $(cat "$ST/flaky.json")"
}

# Card <n>'s output of its last run (<worktree>.test): a.test's case one failed with <its failure line> under it.
mrflout() { printf '== a.test\nnot ok 1 - one\n  %s\n-- FAIL a.test\n' "$2" > "$T/$CASE/cards/$(mrflc "$1").test"; } # <n> <line>
MRFLL='{"files":[{"file":"a.test","cases":[{"name":"one","line":"not ok 1 - one"}]}]}' # MRFL, its line as the output has it

# Bug it catches (#2968): a guard test that reads other files (a census) failed in a card because the card's change
# added a value to b.txt, a file it reads; main passed it, so the record counted a flake, filed an issue and kept the
# guard off card tests. Card 7's failure names b.txt, which its change edits: no entry. Card 8's change edits b.txt
# too, but its failure names ab.txt, another file: one entry, as before. Main has no .conveyor/test-links.json
# (review E2: a links file that is not there stopped the record, so card 8 added no entry either).
t_mainredflakynamed() {
  local c d; c=$(mrflc 7); d=$(mrflc 8)
  mrshared one
  git -C "$R" rm -q .conveyor/test-links.json && git -C "$R" commit -qm 'no test links' || fail "main's test links could not be removed"
  mrflcard 7 b.txt; mrflcard 8 b.txt
  mrflout 7 'b.txt: value 7 is not in the inventory'; mrflout 8 'ab.txt: value 7 is not in the inventory'
  mrv "$c" "$MRFLL"
  [ "$(jq -c .verdicts "$STUB/v.$c")" = '[{"case":"a.test: one","verdict":"card"}]' ] || fail "card $c given $MRFLL, its failure naming b.txt: not the card's: $(cat "$STUB/v.$c" "$STUB/v.$c.err")"
  [ "$(mrflentries)" = '[]' ] || fail "card $c given $MRFLL, its failure naming b.txt, which its change edits: an entry was added: $(cat "$ST/flaky.json")"
  mrv "$d" "$MRFLL"
  [ "$(mrflentries)" = "[[\"a.test: one\",\"$d\",\"$d\",8]]" ] \
    || fail "card $d given $MRFLL, its failure naming ab.txt and its change editing b.txt: not one entry from the card: $(cat "$ST/flaky.json" 2>&1) $(cat "$STUB/v.$d.err")"
}

# Bug it catches (#2968, review E4): a change to a file the project's test links give a.test counted as a flake of
# a.test, as a link with a * key or to one case was not read as the Test step reads it. The links give *.txt the case
# a.test#one; card 7's change edits b.txt, its failure names no file: no entry.
t_mainredflakylinked() {
  local c; c=$(mrflc 7)
  mrshared one; linkset '{"*.txt": ["a.test#one"]}'
  mrflcard 7 b.txt; mrflout 7 'expected 1, got 2'
  mrv "$c" "$MRFLL"
  [ "$(jq -c .verdicts "$STUB/v.$c")" = '[{"case":"a.test: one","verdict":"card"}]' ] || fail "card $c given $MRFLL, b.txt linked to a.test: not the card's: $(cat "$STUB/v.$c" "$STUB/v.$c.err")"
  [ "$(mrflentries)" = '[]' ] || fail "card $c given $MRFLL, its change editing b.txt, which the links {\"*.txt\": [\"a.test#one\"]} give a.test: an entry was added: $(cat "$ST/flaky.json")"
}

# Bug it catches (#2968, review E5): a change to a file the pack's test map (test.map, as main's commit has it) links
# to a.test counted as a flake of a.test. The map links b.txt to a.test, and no test link does; card 7's change edits
# b.txt, its failure names no file: no entry.
t_mainredflakymapped() {
  local c; c=$(mrflc 7)
  mrshared one; tune '.test.map = "map.json"'
  echo '{"b.txt": ["a.test"]}' > "$R/map.json" && git -C "$R" add map.json && git -C "$R" commit -qm map || fail "main's test map could not be committed"
  mrflcard 7 b.txt; mrflout 7 'expected 1, got 2'
  mrv "$c" "$MRFLL"
  [ "$(mrflentries)" = '[]' ] || fail "card $c given $MRFLL, its change editing b.txt, which the test map links to a.test: an entry was added: $(cat "$ST/flaky.json") $(cat "$STUB/v.$c.err")"
}

# Bug it catches (#2968, review E3): node's spec reporter prints a failed case's line twice, its failure details under
# the second copy; only the text under the first was read, so a changed file named in the details added an entry.
# Card 7's change edits b.txt, and only the details name it: no entry.
t_mainredflakyspec() {
  local c; c=$(mrflc 7)
  mrshared one; mrflcard 7 b.txt
  printf '%s\n' '== a.test' '✖ one (1.2ms)' '✔ two (0.3ms)' '✖ failing tests:' '' 'test at a.test:2:1' '✖ one (1.2ms)' \
    '  b.txt: value 7 is not in the inventory' '-- FAIL a.test' > "$T/$CASE/cards/$c.test"
  mrv "$c" '{"files":[{"file":"a.test","cases":[{"name":"one","line":"✖ one (1.2ms)"}]}]}'
  [ "$(mrflentries)" = '[]' ] || fail "card $c, its spec output naming b.txt only under the second ✖ one: an entry was added: $(cat "$ST/flaky.json") $(cat "$STUB/v.$c.err")"
}

# Card 7's last run failed a.test naming no case. Main's run of a.test is a runner that prints <its output>, logs
# <its log> and exits 0, as fileeach() one prints and logs a file it runs alone: verdicts() of card 7.
mrflrun() { # <its output> <its log>
  local c; c=$(mrflc 7)
  mrshared one; mrflcard 7 b.txt
  printf '%s\n' "printf '%s\n' $(printf %q "$2") >> \"\$CONVEYOR_TEST_LOG/r\"; printf '%s\n' $(printf %q "$1"); exit 0" > "$STUB/mainrun-cmd"
  mrv "$c" '{"files":[{"file":"a.test","cases":[]}]}'
  [ "$(jq -c .verdicts "$STUB/v.$c")" = '[{"case":"a.test","verdict":"card"}]' ] || fail "card $c, a.test failing naming no case, main's run printing [$1] and logging [$2]: not the card's: $(cat "$STUB/v.$c" "$STUB/v.$c.err")"
}

# Bug it catches (#2139): main's run reported a.test ok without running it (its own run selected no test:
# `TESTRUN files=0` and `no test touches this change`), and flakycard() counted that as a pass on main: an entry, in
# time a flaky-test issue for a file nothing showed was flaky. It adds no entry.
t_mainredflakynotest() {
  mrflrun $'== a.test\nTESTRUN files=0 of=3\nno test touches this change\n-- ok a.test' $'== a.test\n-- ok a.test'
  [ "$(mrflentries)" = '[]' ] || fail "card $(mrflc 7), main's run of a.test selecting no test (TESTRUN files=0) and logging it ok: an entry was added: $(cat "$ST/flaky.json")"
}

# Bug it catches (#2139): main's run reported a.test ok from the test cache, not by running it (`-- ok a.test
# (cached)`, as fullkept() logs a kept pass). It adds no entry.
t_mainredflakycached() {
  mrflrun '-- ok a.test (cached)' $'TESTRUN files=1\n-- ok a.test (cached)'
  [ "$(mrflentries)" = '[]' ] || fail "card $(mrflc 7), main's run logging '-- ok a.test (cached)': an entry was added: $(cat "$ST/flaky.json")"
}

# The same run that really runs a.test (`TESTRUN files=1`) and passes it still adds card 7's entry for a.test, as it
# did before #2139: the check above drops only a file that ran nothing.
t_mainredflakyran() {
  mrflrun $'== a.test\nTESTRUN files=1 of=3\nok\n-- ok a.test' $'== a.test\n-- ok a.test'
  [ "$(mrflentries)" = "[[\"a.test\",\"$(mrflc 7)\",\"$(mrflc 7)\",7]]" ] \
    || fail "card $(mrflc 7), main's run of a.test running one file (TESTRUN files=1) and passing it: not one entry from the card: $(cat "$ST/flaky.json" 2>&1) $(cat "$STUB/v.$(mrflc 7).err")"
}

# Bug it catches (follow-up of #1927): a file the step's time limit stopped counted as a flaky sighting. Card 7's last
# run names a.test stopped by the step's limit (stopped and timeout), and main's a.test passes when run alone: its
# verdict stays card, but a time-limit stop is no failure of the file, so no entry is added.
t_mainredflakystopped() {
  local c st='{"files":[],"stopped":["a.test"],"timeout":{"file":"a.test"}}'; c=$(mrflc 7)
  mrshared one; mrflcard 7 b.txt
  mrv "$c" "$st"
  [ "$(jq -c .verdicts "$STUB/v.$c")" = '[{"case":"a.test","verdict":"card"}]' ] || fail "card $c given $st, a.test passing on main: not the card's: $(cat "$STUB/v.$c" "$STUB/v.$c.err")"
  [ "$(mrflentries)" = '[]' ] || fail "card $c given $st, a.test stopped by the step's limit and passing on main: an entry was added: $(cat "$ST/flaky.json")"
}

# Bug it catches: the time-limit check of flakycard() dropped too much or too little (review E1: a file its own limit
# stopped lost its entry). Given a last run that the step's limit stopped in a.test, b.test and d.test (stopped, timeout
# b.test) that also names b.test failed with no case and d.test stopped by its own limit (ownLimit, no files entry, as
# testfails() writes it), and main's run naming all three passed: b.test and d.test (failures, as NOTPASSED names them)
# add an entry, a.test (a stop by the step's limit alone) none. With no last run on record (null), nothing says a file
# was stopped: all three add one.
t_mainredflakystoppedmixed() {
  local c d s v='[{"case":"a.test","file":"a.test","verdict":"card"},{"case":"b.test","file":"b.test","verdict":"card"},{"case":"d.test","file":"d.test","verdict":"card"}]' \
    mp='[{"file":"a.test","case":null},{"file":"b.test","case":null},{"file":"d.test","case":null}]' \
    l='{"files":[{"file":"b.test","cases":[]}],"stopped":["a.test","b.test","d.test"],"timeout":{"file":"b.test"},"ownLimit":["d.test"]}'
  c=$(mrflc 7); d=$(mrflc 8)
  mrshared one; mrflcard 7 c.txt; mrflcard 8 c.txt
  eng "flakycard $c \"\$CONVEYOR_CARDS/$c\" '$v' '$mp' $s '$l'" || fail "flakycard of card $c given $l failed"
  [ "$(mrflentries)" = "[[\"b.test\",\"$c\",\"$c\",7],[\"d.test\",\"$c\",\"$c\",7]]" ] \
    || fail "flakycard of card $c given verdicts $v and last run $l: not one entry each for b.test and d.test alone: $(cat "$ST/flaky.json" 2>&1)"
  eng "flakycard $d \"\$CONVEYOR_CARDS/$d\" '$v' '$mp' $s null" || fail "flakycard of card $d given no last run failed"
  [ "$(jq -c '[.entries[] | select(.source == "'"$d"'") | .case]' "$ST/flaky.json")" = '["a.test","b.test","d.test"]' ] \
    || fail "flakycard of card $d given verdicts $v and last run null: not one entry each for a.test, b.test and d.test: $(cat "$ST/flaky.json")"
}

# Bug it catches: a record that cannot be written changed the verdicts, said nothing, or said it twice (review E3:
# flaky()'s own line and the card's). With flaky.json.new a folder (so flakyput() cannot write), card 7's verdict stays
# card and its log has one line on the record: that it could not be written.
t_mainredflakyunwritten() {
  local c; c=$(mrflc 7)
  mrshared one; mrflcard 7 b.txt; mkdir -p "$ST/flaky.json.new"
  mrv "$c" "$MRFL"
  [ "$(jq -c .verdicts "$STUB/v.$c")" = '[{"case":"a.test: one","verdict":"card"}]' ] || fail "card $c given $MRFL, the record not writable: the verdicts changed: $(cat "$STUB/v.$c" "$STUB/v.$c.err")"
  [ "$(grep -F 'flaky-test record' "$STUB/v.$c.err")" = "conveyor: card $c: the flaky-test record could not be written" ] \
    || fail "card $c given $MRFL, the record not writable: its log does not say so in one line: $(cat "$STUB/v.$c.err")"
}

# The owner, 2026-11-27: a case that failed in three cards and passed on main each time was kept off by hand. Cards 7,
# 8 and 9 fail a.test: one, each in a change to b.txt alone, in that order, each test step first given flakyoff()'s
# list, as tests() gives it: a sighting alone keeps the case off no card (review E1: card 7's would have kept it off
# cards 8 and 9, so the third source never came), the third files the flaky issue, and while it is open flakyoff()
# keeps the case off card 10's test step (an `ok` and an `off` line in its list). Cards 8 and 9 read main's run of
# card 7 at the same commit (mainprobe.json): its proof that a.test: one passed is kept with it.
t_mainredflakythree() {
  local c n w
  mrshared one
  for c in 7 8 9; do
    mrflcard "$c" b.txt; w=$T/$CASE/cards/$(mrflc "$c"); : > "$w.rerun"
    eng 'flakyoff "$CONVEYOR_CARDS/'"$(mrflc "$c")"'"' || fail "flakyoff on card $c failed"
    [ ! -s "$w.rerun" ] || fail "flakyoff on card $c with $(jq -c '[.entries[].source]' "$ST/flaky.json" 2>&1) and no issue filed: a.test: one kept off: $(cat "$w.rerun")"
    mrv "$(mrflc "$c")" "$MRFL"
  done
  [ "$(wc -l < "$STUB/mainruns")" = 1 ] || fail "cards 7, 8 and 9 at one commit of main ran a.test there $(wc -l < "$STUB/mainruns") times, not once"
  [ "$(jq -c '[.entries[].source] | unique' "$ST/flaky.json" 2>/dev/null)" = "[\"$(mrflc 7)\",\"$(mrflc 8)\",\"$(mrflc 9)\"]" ] \
    || fail "cards 7, 8 and 9 given $MRFL, a.test: one passing on main: not one source each: $(cat "$ST/flaky.json" 2>&1)"
  [ "$(jq -s '[.[] | select(.title == "Flaky test: a.test: one fails at random")] | length' "$STUB/filed" 2>/dev/null)" = 1 ] \
    || fail "cards 7, 8 and 9 given $MRFL: the third source did not file one flaky issue for a.test: one: $(cat "$STUB/filed" 2>&1)"
  n=$(jq -r '.filed[] | select(.case == "a.test: one") | .issue' "$ST/flaky.json") && [ -n "$n" ] || fail "the record holds no filed issue: $(cat "$ST/flaky.json")"
  echo OPEN > "$STUB/state.$n"
  w=$T/$CASE/cards/$(mrflc 10); mkdir -p "$w"; : > "$w.rerun"
  eng 'flakyoff "$CONVEYOR_CARDS/'"$(mrflc 10)"'"' || fail "flakyoff failed"
  [ "$(tr '\t\n' ':|' < "$w.rerun")" = 'ok:a.test:one|off:a.test:one|' ] || fail "flakyoff on card 10 with #$n open: a.test: one not kept off: $(cat "$w.rerun")"
}

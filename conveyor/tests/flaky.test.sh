#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the flaky-test record (lib/flaky.sh): each case that failed and then passed when run again is kept, and
# a case that does so from three sources within seven days gets one issue.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/flaky.sh"

flakyfiled() { [ -s "$STUB/filed" ] && jq -c "select(.labels | map(.name) | index(\"flaky-test\"))" "$STUB/filed" | wc -l || echo 0; }
# An entry of the record added at <seconds ago> by `flaky add`.
flakyat() { CONVEYOR_NOW=$(($(date +%s) - $1)) loop flaky add "${@:2}"; } # <seconds ago> <case> <source> <note>
# The test files the cases below name, on main: `flaky` drops an entry whose case is not in its file (t_flakyprune).
flakymain() { printf 'flaky\n' > "$R/b.test"; printf 'other\n' > "$R/c.test"; printf 'one\n' > "$R/x.test"; git -C "$R" add b.test c.test x.test && git -C "$R" commit -qm tests || fail "main's test files"; }
# flakyoff() called alone, with the two functions it writes the record by and the one it reads the card's change by.
offrun() { ( eval "$(sed -n -e '/^flakyput() {/p' -e '/^flakysetat() {/,/^}/p' -e '/^cardstaged() {/,/^}/p' -e '/^flakyoff() {/,/^}/p' "$SRC/lib/flaky.sh")"; FLAKY=$1 flakyoff "$2" ); } # <record> <worktree>

# The owner, 2026-11-13: all 20 failed test runs of a day passed on their next run, and nothing said which cases did
# that. A card whose run passed on re-run (its first run in <worktree>.first) adds one entry for each case that had not
# passed, by flakyrun(): the card, its issue and the time; one card alone files nothing. A card's run that does so is
# flakybatch.test.sh's.
t_flakyrerun() {
  setup '[]'
  local w=$T/$CASE/cards/c20260101T000000-repo-7 c=c20260101T000000-repo-7
  mkdir -p "${w%/*}"
  jq -cn '{exit: 1, failures: {files: [{file: "b.test", cases: [{name: "flaky"}]}, {file: "c.test", cases: [{name: "three"}]}]}}' > "$w.first"
  ( STATE=$ST/cards.jsonl; . "$SRC/lib/flaky.sh"; eval "$(sed -n '/^clock() {/p' "$SRC/lib/control.sh"; sed -n "/^NOTPASSED=/,/unique;'\$/p" "$SRC/lib/testrun.sh")"
    flakyrun "$w" ) || fail "flakyrun failed"
  [ "$(fl '[.entries[] | [.case, .source, .card, .issue] | join(" ")] | join("|")')" = "b.test: flaky $c $c 7|c.test: three $c $c 7" ] \
    || fail "not one entry for each case that passed on re-run, from the card: $(cat "$ST/flaky.json" 2>&1)"
  fl '.entries[] | .time | fromdate' > /dev/null || fail "an entry has no time: $(cat "$ST/flaky.json")"
  [ "$(flakyfiled)" = 0 ] || fail "one card's entries filed an issue: $(cat "$STUB/filed")"
}

# A card's files run side by side, so the time limit stops several at once: testfails() lists them all in stopped,
# and timeout names the one that ran out of time. Bug: b.test, only stopped beside c.test, got an entry as a case that
# failed and then passed, though run one at a time (#1594) it would not have begun. Only a.test, stopped by its own
# limit (ownLimit) though timeout names only the last, gets one, both from the first run alone (notpassed) and from a
# run again that passed them (passedagain); c.test, stopped by the step's limit, is t_flakyruntimeout's.
t_flakyrunstopped() {
  setup '[]'
  local w=$T/$CASE/cards/c20260101T000000-repo-7 v=$T/$CASE/cards/c20260101T000000-repo-8
  mkdir -p "${w%/*}"
  jq -cn '{exit: 124, failures: {files: [], timeout: {sec: 1, file: "c.test"}, stopped: ["a.test", "b.test", "c.test"], ownLimit: ["a.test"]}}' | tee "$v.first" > "$w.first"
  ( STATE=$ST/cards.jsonl; . "$SRC/lib/flaky.sh"; eval "$(sed -n '/^clock() {/p' "$SRC/lib/control.sh"; sed -n "/^NOTPASSED=/,/unique;'\$/p" "$SRC/lib/testrun.sh")"
    flakyrun "$w" && flakyrun "$v" '{"passed":["a.test","b.test","c.test"],"okcases":[],"passcases":[]}' ) || fail "flakyrun failed"
  [ "$(fl '[.entries[] | [.case, .issue] | join(" ")] | join("|")')" = 'a.test 7|a.test 8' ] \
    || fail "with b.test only stopped beside c.test, which the step's limit stopped, and a.test stopped by its own limit, the entries were not a.test's alone, from the first run and the run again: $(cat "$ST/flaky.json" 2>&1)"
}

# Bug (#1927): a file the step's time limit stopped while it ran (timeout.file) and that passed on the re-run got a
# flaky entry, and in time a flaky-test issue and a card that found nothing wrong with it. A stop by the step's limit
# is no failure of the file: x.test gets no entry from the first run alone (card 7) or from a run again that passed it
# (card 8). A case that failed in it before the stop still counts (card 9): only that case gets an entry.
t_flakyruntimeout() {
  setup '[]'
  local w=$T/$CASE/cards/c20260101T000000-repo-7 v=$T/$CASE/cards/c20260101T000000-repo-8 u=$T/$CASE/cards/c20260101T000000-repo-9
  mkdir -p "${w%/*}"
  jq -cn '{exit: 124, failures: {files: [], timeout: {sec: 1, file: "x.test"}, stopped: ["x.test"]}}' | tee "$v.first" > "$w.first"
  jq -cn '{exit: 124, failures: {files: [{file: "x.test", cases: [{name: "one"}]}], timeout: {sec: 1, file: "x.test"}, stopped: ["x.test"]}}' > "$u.first"
  ( STATE=$ST/cards.jsonl; . "$SRC/lib/flaky.sh"; eval "$(sed -n '/^clock() {/p' "$SRC/lib/control.sh"; sed -n "/^NOTPASSED=/,/unique;'\$/p" "$SRC/lib/testrun.sh")"
    flakyrun "$w" && flakyrun "$v" '{"passed":["x.test"],"okcases":[],"passcases":[]}' && flakyrun "$u" '{"passed":["x.test"],"okcases":[],"passcases":[]}' ) || fail "flakyrun failed"
  [ "$(fl '[.entries[]? | [.case, .issue] | join(" ")] | join("|")' 2>/dev/null)" = 'x.test: one 9' ] \
    || fail "of x.test stopped by the step's limit and passing on re-run (cards 7 and 8), and x.test failing case one before that stop (card 9), the entries were not card 9's x.test: one alone: $(cat "$ST/flaky.json" 2>&1)"
  [ "$(flakyfiled)" = 0 ] || fail "a file stopped by the step's limit filed a flaky-test issue: $(cat "$STUB/filed")"
  # The pass line (firstrun()) still names x.test as stopped, with no flaky verdict for it; card 9's case keeps its own.
  local r
  r=$(eval "$(sed -n '/^NOTPASSED=/,/unique;.$/p; /^firstrun() {/,/^}/p' "$SRC/lib/testrun.sh")"; firstrun "$w" pass; firstrun "$u" pass)
  [ "$(jq -sc 'map([.reason, .verdicts])' <<<"$r")" = '[["passed on re-run: x.test",[]],["passed on re-run: x.test, x.test: one",[{"case":"x.test: one","verdict":"flaky"}]]]' ] \
    || fail "the pass lines of x.test stopped by the step's limit (card 7) and of its case one failed before (card 9) do not name x.test with a flaky verdict for case one alone: $r"
}

# Bug (#2139): a run again that reported a file ok without running it (its own run selected no test: `TESTRUN
# files=0`; or a kept pass of the test cache: `-- ok <file> (cached)`) counted as a pass on re-run, so the file got a
# flaky entry. Cards 7 and 8 failed a.test and c.test naming no case and b.test: flaky; their run again printed a.test
# with no test selected, c.test as cached and b.test run (`TESTRUN files=1`). Card 7's run again passed (flakyrun() with
# no record), card 8's failed elsewhere (z.test) with a record naming all three passed: each adds b.test: flaky alone.
t_flakyrunnotest() {
  setup '[]'
  local w=$T/$CASE/cards/c20260101T000000-repo-7 v=$T/$CASE/cards/c20260101T000000-repo-8
  mkdir -p "${w%/*}"
  jq -cn '{exit: 1, failures: {files: [{file: "a.test", cases: []}, {file: "b.test", cases: [{name: "flaky"}]}, {file: "c.test", cases: []}]}}' | tee "$v.first" > "$w.first"
  printf '%s\n' '== a.test' 'TESTRUN files=0 of=3' 'no test touches this change' '-- ok a.test' '-- ok c.test (cached)' \
    '== b.test' 'TESTRUN files=1 of=3' 'ok flaky' '-- ok b.test' | tee "$v.test" > "$w.test"
  ( STATE=$ST/cards.jsonl; . "$SRC/lib/flaky.sh"; eval "$(sed -n '/^clock() {/p' "$SRC/lib/control.sh"; sed -n "/^NOTPASSED=/,/unique;'\$/p" "$SRC/lib/testrun.sh"; sed -n '/^testlogs() {/,/^}/p' "$SRC/lib/session.sh")"
    flakyrun "$w" && flakyrun "$v" '{"passed":["a.test","b.test","c.test"],"okcases":[],"passcases":[{"file":"b.test","cases":["flaky"]}],"files":[{"file":"z.test","cases":[]}]}' ) || fail "flakyrun failed"
  [ "$(fl '[.entries[]? | [.case, .issue] | join(" ")] | join("|")' 2>/dev/null)" = 'b.test: flaky 7|b.test: flaky 8' ] \
    || fail "run again output $(tr '\n' '|' < "$w.test"): a.test (no test selected) or c.test (cached) got an entry, or b.test: flaky none, from the passing run again (card 7) or the failing one (card 8): $(cat "$ST/flaky.json" 2>&1)"
}

# Bug (O196): flakyrun() gave jq the run again's testfails() as one argument (--argjson); over 128 KiB (here 900 cases
# still failing, of 200-byte names) Linux refuses to start jq, and `|| return 0` recorded nothing. b.test's flaky
# passed in the run again: its entry is recorded; c.test's three did not pass, and has none.
t_flakyrunbig() {
  setup '[]'
  local w=$T/$CASE/cards/c20260101T000000-repo-7 l
  mkdir -p "${w%/*}"
  jq -cn '{exit: 1, failures: {files: [{file: "b.test", cases: [{name: "flaky"}]}, {file: "c.test", cases: [{name: "three"}]}]}}' > "$w.first"
  l=$(jq -cn '{passed: [], okcases: [], passcases: [{file: "b.test", cases: ["flaky"]}],
    files: [{file: "z.test", cases: [range(900) | {name: "case-\(.)-\("x" * 190)", line: "FAIL"}]}, {file: "c.test", cases: [{name: "three"}]}]}')
  [ ${#l} -gt 131072 ] || fail "the run again's result over 128 KiB was not made"
  ( STATE=$ST/cards.jsonl; . "$SRC/lib/flaky.sh"; eval "$(sed -n '/^clock() {/p' "$SRC/lib/control.sh"; sed -n "/^NOTPASSED=/,/unique;'\$/p" "$SRC/lib/testrun.sh")"
    flakyrun "$w" "$l" ) || fail "flakyrun failed"
  [ "$(fl '[.entries[] | .case] | join("|")')" = 'b.test: flaky' ] \
    || fail "with the run again's result over 128 KiB, the case that passed again was not the one entry: $(cat "$ST/flaky.json" 2>&1)"
}

# A main-red fix card and a land-branch card have no issue, and their ids end in -0. Bug: flakyrun() read the 0 as
# the card's issue, so the entry held issue 0 and the filed issue listed it as "issue #0".
t_flakyrunzero() {
  setup '[]'; flakymain
  local c=c20260101T000000-repo-0 b
  local w=$T/$CASE/cards/$c
  mkdir -p "${w%/*}"
  jq -cn '{exit: 1, failures: {files: [{file: "b.test", cases: [{name: "flaky"}]}]}}' > "$w.first"
  # shellcheck disable=SC2034 # STATE is read by the sourced lib/flaky.sh (FLAKY=${STATE%/*}/flaky.json)
  ( STATE=$ST/cards.jsonl; . "$SRC/lib/flaky.sh"; eval "$(sed -n '/^clock() {/p' "$SRC/lib/control.sh"; sed -n "/^NOTPASSED=/,/unique;'\$/p" "$SRC/lib/testrun.sh")"
    flakyrun "$w" ) || fail "flakyrun failed"
  [ "$(fl '.entries[] | [.card, .issue] | tojson')" = "[\"$c\",null]" ] || fail "the entry of a -0 card does not hold issue null: $(cat "$ST/flaky.json")"
  loop flaky add "b.test: flaky" two "second" > /dev/null && loop flaky add "b.test: flaky" three "third" > /dev/null || fail "flaky add failed"
  b=$(jq -r .body "$STUB/filed") && grep -q "^- .* $c$" <<<"$b" || fail "the filed body does not list the -0 card's entry: $b"
  ! grep -q 'issue #' <<<"$b" || fail "the filed body names an issue for a card that has none: $b"
}

# The cases kept off card runs (flakyoff(), called alone): a case whose last flaky issue is open, or that has none yet;
# never a case whose issue closed with no entry since, nor a case the card's list already names. A whole file is kept
# off only while an issue filed for it is open (g.test): never with no issue (d.test), nor a closed one (h.test), even
# with an entry newer than its closing (a full-suite rerun records one after the issue closes), nor a file the card's
# list names as failed (i.test, its issue open: the card's own failure must run it).
# Bug it catches: #1690 filed foreman-size.test.sh (a shell file, no cases) and said card steps keep it off, but they
# ran it whole, and its time-outs blocked #1734.
# A case whose entries aged out of the record (older than FLAKY_KEEP, dropped at the next write) stays off while its
# filed issue is open (#470): e.test: five has no entries left, only its open issue.
t_flakyoffissue() {
  setup '[]'
  local w=$T/$CASE/wt
  jq -cn '{entries: (["b.test: one", "b.test: two", "c.test: three", "d.test", "b.test: four", "g.test", "h.test", "i.test"]
      | map({case: ., source: "s", time: "2026-11-10T00:00:00Z"})), filed: [{case: "b.test: one", issue: 100101}, {case: "b.test: two", issue: 100102},
      {case: "e.test: five", issue: 100103}, {case: "g.test", issue: 100104}, {case: "h.test", issue: 100105}, {case: "i.test", issue: 100106}]}' > "$T/$CASE/flaky.json"
  echo OPEN > "$STUB/state.100101"; echo CLOSED > "$STUB/state.100102"; echo OPEN > "$STUB/state.100103"
  echo OPEN > "$STUB/state.100104"; echo CLOSED > "$STUB/state.100105"
  echo 2026-11-01T00:00:00Z > "$STUB/closedAt.100105"; echo OPEN > "$STUB/state.100106"
  printf 'fail\tb.test\tfour\npass\tc.test\nfail\ti.test\n' > "$w.rerun"
  offrun "$T/$CASE/flaky.json" "$w" || fail "flakyoff failed"
  # Bug it catches (issue 469): the `ok` line alone could not be told from a case that passed in a run killed part-way,
  # so a change that selected a kept-off case ran it again. Each kept-off case has an `off` line too, its file listed
  # as passed or not (a change that selects c.test runs it again).
  [ "$(tr '\t\n' ':|' < "$w.rerun")" = "fail:b.test:four|pass:c.test|fail:i.test|ok:b.test:one|off:b.test:one|off:c.test:three|ok:e.test:five|off:e.test:five|pass:g.test|off:g.test|" ] || fail "the cases kept off: $(cat "$w.rerun")"
}

# `flaky add` (the nightly whole test: a case that failed in the full run and passed alone) adds one entry with its
# source and note; a call with no case name adds none.
t_flakyadd() {
  setup '[]'; flakymain
  loop flaky add "x.test: one" nightly "failed in the full run, passed alone" > /dev/null || fail "flaky add failed"
  [ "$(fl '.entries | map([.case, .source, .note] | join("|")) | join(",")')" = "x.test: one|nightly|failed in the full run, passed alone" ] \
    || fail "the entry is not the one added: $(cat "$ST/flaky.json")"
  loop flaky add "" nightly "no case" 2> "$STUB/err"; [ $? = 2 ] || fail "flaky add with an empty case name did not refuse"
  loop flaky add 2> /dev/null; [ $? = 2 ] || fail "flaky add with no case did not refuse"
  grep -q 'usage: conveyor.sh flaky add <case> <source> <note>' "$STUB/err" || fail "the refusal does not give the usage: $(cat "$STUB/err")"
  [ "$(fl '.entries | length')" = 1 ] || fail "a refused call added an entry: $(cat "$ST/flaky.json")"
}

# The third entry of a case from a third source within seven days files exactly one issue, with its title, labels and
# body; while it is open a fourth files nothing, and once it is closed the next files again. An entry older than seven
# days does not count, and one older than 30 days is dropped. The Board's line has each case's count and its issue.
t_flakyfile() {
  setup '[]'; flakymain
  tune '.labels.nonProductAreas += ["area:engine"]'
  local k="b.test: flaky" day=86400 b
  flakyat $((40 * day)) "$k" old "forty days ago" > /dev/null && flakyat $((9 * day)) "$k" week "nine days ago" > /dev/null \
    && flakyat $((2 * day)) "$k" one "first" > /dev/null && flakyat $day "$k" two "second" > /dev/null || fail "flaky add failed"
  [ "$(fl '[.entries[].source] | join(" ")')" = "week one two" ] || fail "an entry older than 30 days was kept: $(cat "$ST/flaky.json")"
  [ "$(flakyfiled)" = 0 ] || fail "two sources in seven days and one older filed an issue: $(cat "$STUB/filed")"
  loop flaky add "$k" three "third" > /dev/null || fail "flaky add failed"
  [ "$(flakyfiled)" = 1 ] || fail "the third source in seven days did not file exactly one issue: $(cat "$STUB/filed" 2>&1)"
  [ "$(jq -r .title "$STUB/filed")" = "Flaky test: b.test: flaky fails at random" ] || fail "the title: $(jq -r .title "$STUB/filed")"
  [ "$(jq -c '[.labels[].name]' "$STUB/filed")" = '["bug","P2","area:engine","flaky-test"]' ] || fail "the labels: $(jq -c .labels "$STUB/filed")"
  grep -qx 'label create -- flaky-test' "$STUB/labels" || fail "the flaky-test label was not made: $(cat "$STUB/labels" 2>&1)"
  b=$(jq -r .body "$STUB/filed")
  for s in one:first two:second three:third; do grep -q "^- .* ${s%%:*}: ${s#*:}$" <<<"$b" || fail "the body does not list the entry of $s: $b"; done
  ! grep -q '^- .* \(week\|old\):' <<<"$b" || fail "the body lists an entry older than seven days: $b"
  grep -q 'Make the test reliable, or remove it\.' <<<"$b" || fail "the body does not ask for the test to be made reliable or removed: $b"
  ! grep -q 'Follow-up to' <<<"$b" || fail "the issue reads as a review follow-up: $b"
  # The body says what the record now does to card runs (flakyoff()), not that the case must still pass on them.
  grep -q 'card test steps are told to keep the case off' <<<"$b" && ! grep -q 'still has to pass' <<<"$b" \
    || fail "the body does not say the case is kept off card test steps: $b"
  [ "$(fl '.filed | tojson')" = '[{"case":"b.test: flaky","issue":100101}]' ] || fail "the issue filed is not kept: $(cat "$ST/flaky.json")"
  echo OPEN > "$STUB/state.100101"
  loop flaky add "$k" four "fourth" > /dev/null || fail "flaky add failed"
  [ "$(flakyfiled)" = 1 ] || fail "a fourth entry filed again while the issue was open: $(cat "$STUB/filed")"
  loop flaky add "c.test: other" one "x" > /dev/null || fail "flaky add failed"
  echo "[$(issue 100101 2026-01-01)]" > "$STUB/issues.json" # the open issues the snapshot lists: #100101, open, is one
  b=$(loop snapshot --fresh | jq -c '.flaky')
  [ "$b" = '[{"case":"b.test: flaky","count":4,"cards":0,"issue":100101,"files":["b.test"],"closed":false,"off":true},{"case":"c.test: other","count":1,"cards":0,"issue":null,"files":["c.test"],"closed":false,"off":true}]' ] || fail "the snapshot's flaky cases: $b"
  echo CLOSED > "$STUB/state.100101"
  loop flaky add "$k" five "fifth" > /dev/null || fail "flaky add failed"
  [ "$(flakyfiled)" = 2 ] || fail "an entry after the issue was closed filed none: $(cat "$STUB/filed")"
}

# Once the case's filed issue is closed (its fix landed), only the entries made after it closed count toward a new
# issue, and only they are listed. Bug it catches (#440): one entry after the close filed a new issue that counted
# and listed the three entries from before the fix.
t_flakyclosed() {
  setup '[]'; flakymain
  local k="b.test: flaky" hour=3600 b
  flakyat $((72 * hour)) "$k" one "first" > /dev/null && flakyat $((48 * hour)) "$k" two "second" > /dev/null \
    && flakyat $((24 * hour)) "$k" three "third" > /dev/null || fail "flaky add failed"
  [ "$(flakyfiled)" = 1 ] || fail "three sources did not file the first issue: $(cat "$STUB/filed" 2>&1)"
  echo CLOSED > "$STUB/state.100101"; jq -rn "now - 12 * $hour | todate" > "$STUB/closedAt.100101"
  flakyat $((6 * hour)) "$k" four "fourth" > /dev/null || fail "flaky add failed"
  [ "$(flakyfiled)" = 1 ] || fail "one entry after the close filed an issue, counting the entries from before it: $(cat "$STUB/filed")"
  flakyat $((3 * hour)) "$k" five "fifth" > /dev/null && loop flaky add "$k" six "sixth" > /dev/null || fail "flaky add failed"
  [ "$(flakyfiled)" = 2 ] || fail "three sources after the close did not file one issue: $(cat "$STUB/filed")"
  b=$(jq -rs '.[-1].body' "$STUB/filed")
  [ "$(grep -c '^- [0-9]' <<<"$b")" = 3 ] && for s in four:fourth five:fifth six:sixth; do grep -q "^- .* ${s%%:*}: ${s#*:}$" <<<"$b" || fail "the new issue does not list the entry of $s: $b"; done \
    || fail "the new issue does not list exactly the three entries after the close: $b"
}

# `flaky off` (the Board's Keep a case off, an action that files no issue) adds its entry and files none, though it is
# the case's third source within seven days. Bug it catches: the Board ran `flaky add`, which filed an issue then.
t_flakyoffadd() {
  setup '[]'; flakymain
  local k="b.test: flaky" day=86400
  flakyat $((2 * day)) "$k" one "first" > /dev/null && flakyat $day "$k" two "second" > /dev/null || fail "flaky add failed"
  loop flaky off "$k" "Board user" "kept off" > /dev/null || fail "flaky off failed"
  [ "$(fl '[.entries[] | .source] | join(",")')" = "one,two,Board user" ] || fail "flaky off did not add its entry: $(cat "$ST/flaky.json")"
  [ "$(flakyfiled)" = 0 ] || fail "flaky off filed an issue: $(cat "$STUB/filed")"
}

# Keep a case off (`flaky off`) after Put back closed the case's flaky issue keeps it off again (flakyoff(): an entry
# newer than the closing), and the snapshot marks it off and closed, as flaky() keeps the closing time (closedAt) on its
# filed item. A case whose only such entry is older than its closing (early) stays not off; a reopened issue's
# closedAt is taken off. A case kept off after its closing by an entry older than FLAKY_DAYS (aged, 8 days) is still
# listed, with count 0, and off. Bugs it catches: the snapshot set off false for every closed issue, so the Tests page
# dropped "Kept off as flaky" while card test steps still kept the case off; and it dropped a case whose entries were
# all older than FLAKY_DAYS, which flakyoff() still keeps off until they are FLAKY_KEEP days old.
t_flakysnapback() {
  setup "[$(issue 100303 2026-01-01)]"
  printf 'back early reopened aged\n' > "$R/n.test"; git -C "$R" add n.test && git -C "$R" commit -qm tests || fail "main's test file"
  local old closed aged agedat rec w=$T/$CASE/wt b; old=$(jq -rn 'now - 10800 | todate') closed=$(jq -rn 'now - 7200 | todate')
  aged=$(jq -rn 'now - 8 * 86400 | todate') agedat=$(jq -rn 'now - 9 * 86400 | todate')
  jq -n --arg old "$old" --arg at "$closed" --arg aged "$aged" --arg agedat "$agedat" '{entries: [{case: "n.test: back", source: "nightly", time: $old, note: "flaky"},
      {case: "n.test: early", source: "nightly", time: $old, note: "flaky"}, {case: "n.test: aged", source: "Board user", time: $aged, note: "kept off"}],
    filed: [{case: "n.test: back", issue: 100301}, {case: "n.test: early", issue: 100302, closedAt: $at}, {case: "n.test: reopened", issue: 100303, closedAt: $at},
      {case: "n.test: aged", issue: 100304, closedAt: $agedat}]}' > "$ST/flaky.json"
  echo CLOSED > "$STUB/state.100301"; echo CLOSED > "$STUB/state.100302"; echo OPEN > "$STUB/state.100303"; echo CLOSED > "$STUB/state.100304"
  printf '%s\n' "$closed" > "$STUB/closedAt.100301"; printf '%s\n' "$closed" > "$STUB/closedAt.100302"; printf '%s\n' "$agedat" > "$STUB/closedAt.100304"
  loop flaky off "n.test: back" "Board user" "kept off" > /dev/null && loop flaky off "n.test: reopened" "Board user" "kept off" > /dev/null || fail "flaky off failed"
  rec=$(cat "$ST/flaky.json")
  [ "$(jq -c '[.filed[] | [.case, .closedAt]]' "$ST/flaky.json")" = "[[\"n.test: back\",\"$closed\"],[\"n.test: early\",\"$closed\"],[\"n.test: reopened\",null],[\"n.test: aged\",\"$agedat\"]]" ] \
    || fail "flaky off on n.test: back (#100301 closed at $closed) and n.test: reopened (#100303 open) did not keep the closing time as read: $rec"
  offrun "$ST/flaky.json" "$w" || fail "flakyoff failed"
  [ "$(grep '^off' "$w.rerun" | sort | tr '\t\n' ':|')" = "off:n.test:aged|off:n.test:back|off:n.test:reopened|" ] \
    || fail "with flaky record $rec, flakyoff() did not keep off just aged, back and reopened: $(cat "$w.rerun" 2>&1)"
  b=$(loop snapshot --fresh | jq -c '[.flaky[] | [.case, .count, .closed, .off]] | sort_by(.[0])')
  [ "$b" = '[["n.test: aged",0,true,true],["n.test: back",2,true,true],["n.test: early",1,true,false],["n.test: reopened",1,false,true]]' ] \
    || fail "with flaky record $rec and #100303 alone open, the snapshot does not list and mark closed and off as flakyoff() keeps them: $b"
}

# Put back, Keep a case off, the issue reopened and Put back again: the Board's Put back runs `flaky closed <issue>`
# after the close, which keeps the new closing time for the cases that issue was last filed for, and no other's. Bug it
# catches: the record kept the first closing time, so the snapshot marked the case off and its Put back turned off,
# while flakyoff() ran it, as its entry is older than the second closing.
t_flakyreclosed() {
  setup '[]'
  printf 'back other\n' > "$R/n.test"; git -C "$R" add n.test && git -C "$R" commit -qm tests || fail "main's test file"
  local first kept second rec w=$T/$CASE/wt b
  first=$(jq -rn 'now - 10800 | todate') kept=$(jq -rn 'now - 7200 | todate') second=$(jq -rn 'now - 3600 | todate')
  jq -n --arg f "$first" --arg k "$kept" '{entries: [{case: "n.test: back", source: "Board user", time: $k, note: "kept off"},
      {case: "n.test: other", source: "Board user", time: $k, note: "kept off"}],
    filed: [{case: "n.test: back", issue: 100301, closedAt: $f}, {case: "n.test: other", issue: 100302, closedAt: $f}]}' > "$ST/flaky.json"
  echo CLOSED > "$STUB/state.100301"; echo CLOSED > "$STUB/state.100302"
  printf '%s\n' "$second" > "$STUB/closedAt.100301"; printf '%s\n' "$first" > "$STUB/closedAt.100302"
  loop flaky closed 100301 > /dev/null || fail "flaky closed 100301 failed"
  rec=$(cat "$ST/flaky.json")
  [ "$(jq -c '[.filed[] | [.case, .closedAt]]' <<<"$rec")" = "[[\"n.test: back\",\"$second\"],[\"n.test: other\",\"$first\"]]" ] \
    || fail "flaky closed 100301 (closed again at $second) did not keep that time for n.test: back alone: $rec"
  offrun "$ST/flaky.json" "$w" || fail "flakyoff failed"
  [ "$(grep '^off' "$w.rerun" | sort | tr '\t\n' ':|')" = "off:n.test:other|" ] \
    || fail "with flaky record $rec, flakyoff() did not keep off just other: $(cat "$w.rerun" 2>&1)"
  b=$(loop snapshot --fresh | jq -c '[.flaky[] | [.case, .closed, .off]] | sort_by(.[0])')
  [ "$b" = '[["n.test: back",true,false],["n.test: other",true,true]]' ] \
    || fail "with flaky record $rec and no open issue, the snapshot does not mark off as flakyoff() keeps them: $b"
}

# `flaky closed` and `flaky off` on one case at once. What must stay true: each keeps what the other wrote, as
# flakyreclosed() reads and writes the record under flaky()'s lock. The case pauses `flaky closed 100301` in its read of
# the issue (after it read the record), runs `flaky off` there and then lets the read go on: with the lock held, off
# waits for it; with none, off writes now and flaky closed then writes the record it read over off's. Bug it catches:
# Keep a case off given during a Put back was lost, and card test steps ran the case that staff kept off.
t_flakyrecloselock() {
  setup '[]'
  printf 'back\n' > "$R/n.test"; git -C "$R" add n.test && git -C "$R" commit -qm tests || fail "main's test file"
  local first second h held=0 p o rc
  first=$(jq -rn 'now - 10800 | todate') second=$(jq -rn 'now - 3600 | todate')
  jq -n --arg f "$first" '{entries: [], filed: [{case: "n.test: back", issue: 100301, closedAt: $f}]}' > "$ST/flaky.json"
  echo CLOSED > "$STUB/state.100301"; printf '%s\n' "$second" > "$STUB/closedAt.100301"
  # at: the first read of #100301 has begun; go: the case lets it on.
  mkfifo "$STUB/at" "$STUB/go" && exec {h}<>"$STUB/at" || fail "the case could not make its pipes"
  # stub: the gh stub's read of the issue, paused at the weak point the case tests
  printf '%s\n' '[ "$3" != 100301 ] || [ -e "$STUB/paused" ] || { : > "$STUB/paused"; echo > "$STUB/at"; read -r _ < "$STUB/go"; }' > "$STUB/view-cmd"
  loop flaky closed 100301 > "$STUB/closed.out" 2>&1 & p=$!
  read -r -t 120 -u "$h" _ || fail "flaky closed 100301 did not reach its read of the issue: $(cat "$STUB/closed.out")"
  flock -n "$ST/flaky.json.lock" true || held=1 # off has not begun: flaky closed alone can hold the lock
  ( flock() { [ ! /dev/fd/"$1" -ef "$ST/flaky.json.lock" ] || : > "$STUB/atlock"; command flock "$@"; }
    export -f flock; loop flaky off "n.test: back" "Board user" "kept off again" > "$STUB/off.out" 2>&1 ) & o=$!
  # No lock held: off ends now, while flaky closed holds the record it read. Held: off is a real process that blocks on
  # the lock, so no wait can end with it; the case waits until it is at the lock (or ended), then lets flaky closed on.
  if [ $held = 0 ]; then wait "$o"; rc=$?
  else wait_until "[ -e \"$STUB/atlock\" ] || ! kill -0 $o 2>/dev/null" || fail "flaky off neither reached the flaky lock nor ended: $(cat "$STUB/off.out")"; fi
  echo > "$STUB/go"; exec {h}>&-
  wait "$p" || fail "flaky closed 100301 failed: $(cat "$STUB/closed.out")"
  [ $held = 0 ] || { wait "$o"; rc=$?; }
  [ "$rc" = 0 ] || fail "flaky off failed: $(cat "$STUB/off.out")"
  [ "$(jq -c '[[.entries[] | [.case, .note]], [.filed[] | [.case, .closedAt]]]' "$ST/flaky.json")" = "[[[\"n.test: back\",\"kept off again\"]],[[\"n.test: back\",\"$second\"]]]" ] \
    || fail "flaky off on n.test: back, run while flaky closed 100301 (closed again at $second) read the issue, did not leave its entry and that closing time: $(cat "$ST/flaky.json")"
}

# Put back, Keep a case off, then the issue reopened and closed again on GitHub, not from the Tests page: a card test
# step (flakyoff()) reads the second closing, runs the case and keeps that closing time, so the snapshot's off follows
# it. What must stay true: an entry another writer adds while flakyoff() reads the issue stays, as flakyoff() reads the
# record again and writes it under flaky()'s lock. The case pauses flakyoff() in its read of #100301 (after it read the
# record), runs `flaky off` on another case there, then lets the read go on. Bugs it catches: the snapshot compared the
# entry with the first closing and said "Kept off as flaky" while card test steps ran the case; and flakyoff() wrote
# the record it read over the entry flaky off added, so card test steps ran the case staff kept off.
t_flakyoffsaw() {
  setup '[]'
  printf 'back other\n' > "$R/n.test"; git -C "$R" add n.test && git -C "$R" commit -qm tests || fail "main's test file"
  local first kept second h h2 free p w=$T/$CASE/wt b
  first=$(jq -rn 'now - 10800 | todate') kept=$(jq -rn 'now - 7200 | todate') second=$(jq -rn 'now - 3600 | todate')
  jq -n --arg f "$first" --arg k "$kept" '{entries: [{case: "n.test: back", source: "Board user", time: $k, note: "kept off"}],
    filed: [{case: "n.test: back", issue: 100301, closedAt: $f}]}' > "$ST/flaky.json"
  echo CLOSED > "$STUB/state.100301"; printf '%s\n' "$second" > "$STUB/closedAt.100301"
  # at: flakyoff()'s read of #100301 has begun; go: the case lets it on.
  mkfifo "$STUB/at" "$STUB/go" && exec {h}<>"$STUB/at" || fail "the case could not make its pipes"
  # stub: the gh stub's read of the issue, paused at the weak point the case tests
  printf '%s\n' '[ "$3" != 100301 ] || [ -e "$STUB/paused" ] || { : > "$STUB/paused"; echo > "$STUB/at"; read -r _ < "$STUB/go"; }' > "$STUB/view-cmd"
  # at2: flakyoff is at its write of the record (flakyput()'s mv); go2 lets it on. Bug it catches: with no lock taken
  # for that write, another writer could write between flakyoff's second read and its write, and that entry was lost.
  # A real flaky() there blocks on the lock with no event to wait on, so the case tries the same lock without waiting.
  mkfifo "$STUB/at2" "$STUB/go2" && exec {h2}<>"$STUB/at2" || fail "the case could not make its write pipes"
  ( mv() { [ "${3:-}" != "$ST/flaky.json" ] || { echo > "$STUB/at2"; read -r _ < "$STUB/go2"; }; command mv "$@"; }
    offrun "$ST/flaky.json" "$w" ) > "$STUB/off.out" 2>&1 & p=$!
  read -r -t 120 -u "$h" _ || fail "flakyoff did not reach its read of #100301: $(cat "$STUB/off.out")"
  loop flaky off "n.test: other" "Board user" "kept off" > "$STUB/flakyoff.out" 2>&1 || fail "flaky off failed: $(cat "$STUB/flakyoff.out")"
  echo > "$STUB/go"; exec {h}>&-
  read -r -t 120 -u "$h2" _ || fail "flakyoff did not reach its write of the record: $(cat "$STUB/off.out")"
  free=0; flock -n "$ST/flaky.json.lock" true && free=1
  echo > "$STUB/go2"; exec {h2}>&-
  wait "$p" || fail "flakyoff failed: $(cat "$STUB/off.out")"
  [ $free = 0 ] || fail "flakyoff wrote the record ($ST/flaky.json) while another writer could take its lock ($ST/flaky.json.lock)"
  [ "$(jq -c '[[.entries[] | .case], [.filed[] | [.case, .closedAt]]]' "$ST/flaky.json")" = "[[\"n.test: back\",\"n.test: other\"],[[\"n.test: back\",\"$second\"]]]" ] \
    || fail "flakyoff, with #100301 closed again at $second and flaky off on n.test: other run during its read, did not leave both entries and that closing time: $(cat "$ST/flaky.json")"
  ! grep -qxF "off"$'\t'"n.test"$'\t'"back" "$w.rerun" 2>/dev/null || fail "flakyoff kept n.test: back off, though its entry ($kept) is older than the second closing ($second): $(cat "$w.rerun")"
  b=$(loop snapshot --fresh | jq -c '[.flaky[] | [.case, .closed, .off]] | sort_by(.[0])')
  [ "$b" = '[["n.test: back",true,false],["n.test: other",false,true]]' ] \
    || fail "with flaky record $(cat "$ST/flaky.json") and no open issue, the snapshot does not mark off as flakyoff() keeps them: $b"
}

# flaky() reads the closing time of a case's issue (`<file>: <case>`), never a whole file's: a whole file is kept off
# only while its issue is open. Bug it catches: a push's whole-file entry read its issue in flaky(), under the record
# lock, and flakypush() read it again.
t_flakyfilenoread() {
  setup '[]'
  printf 'one\n' > "$R/w.test"; git -C "$R" add w.test && git -C "$R" commit -qm tests || fail "main's test file"
  jq -n '{entries: [], filed: [{case: "w.test", issue: 100401}, {case: "w.test: one", issue: 100402}]}' > "$ST/flaky.json"
  echo CLOSED > "$STUB/state.100401"; echo CLOSED > "$STUB/state.100402"
  # stub: the gh stub's read of an issue's state, logged
  printf '%s\n' 'echo "$3" >> "$STUB/state-viewed"' > "$STUB/view-cmd"
  loop flaky off "w.test" "Board user" "kept off" > /dev/null && loop flaky off "w.test: one" "Board user" "kept off" > /dev/null || fail "flaky off failed"
  [ "$(cat "$STUB/state-viewed" 2>&1)" = 100402 ] || fail "flaky off on w.test (#100401) and on w.test: one (#100402) did not read just #100402: $(cat "$STUB/state-viewed" 2>&1)"
}

# The engine's runner names a flaky case as its own (run.test.sh: rone), so the snapshot's flaky case names the case
# file that defines it and runs through that runner (cases/r.test.sh) too: the Board's Tests page shows Put back on
# that file's row. Bug it catches: Put back matched a case by the row's file name alone and never showed a runner's case.
t_flakysnapfiles() {
  setup '[]'; mkdir -p "$R/cases"
  printf '# run.test.sh\nt_rone() {\n  :\n}\n' > "$R/cases/r.test.sh"
  git -C "$R" add cases && git -C "$R" commit -qm cases || fail "main's case file"
  loop flaky off "run.test.sh: rone" "Board user" "kept off" > /dev/null || fail "flaky off failed"
  b=$(loop snapshot --fresh | jq -c '[.flaky[] | {case, files}]')
  [ "$b" = '[{"case":"run.test.sh: rone","files":["run.test.sh","cases/r.test.sh"]}]' ] || fail "the snapshot's flaky case does not name its case file: $b"
}

# The snapshot lists every flaky case with entries (the Health panel's "Flaky tests" reads them all) and marks off the
# ones flakyoff() keeps off card test steps, which the Tests page alone says "Kept off as flaky" for. A case whose only
# entry is a card's that passed on main (flakycard(): a card's, with a note) runs on card test steps while it has no
# open issue: with none filed (seen). A case whose issue was closed (by Put back) runs too, when its entries that are
# not such sightings are older than the closing (closed: a nightly run's, then a sighting). The same sighting with an
# open issue (filed), and a card's entry with no note (rerun), keep the case off. Bugs it catches: the snapshot marked
# a sighting kept off (the Tests page said so, though cards ran it); it marked a closed issue's case off by an entry
# from before the closing; and, when it dropped such cases, Health lost them.
t_flakysnapkept() {
  setup "[$(issue 100201 2026-01-01)]"; flakymain
  local at old; at=$(jq -rn 'now - 3600 | todate') old=$(jq -rn 'now - 10800 | todate')
  jq -n --arg at "$at" --arg old "$old" '{entries: [
      {case: "b.test: seen", source: "card c1", time: $at, card: "c1", issue: null, note: "failed in the card, passed on main"},
      {case: "b.test: filed", source: "card c2", time: $at, card: "c2", issue: null, note: "failed in the card, passed on main"},
      {case: "b.test: closed", source: "nightly", time: $old, note: "flaky in the nightly run"},
      {case: "b.test: closed", source: "card c4", time: $at, card: "c4", issue: null, note: "failed in the card, passed on main"},
      {case: "b.test: rerun", source: "card c3", time: $at, card: "c3", issue: null}],
    filed: [{case: "b.test: filed", issue: 100201}, {case: "b.test: closed", issue: 100202}]}' > "$ST/flaky.json"
  echo OPEN > "$STUB/state.100201"; echo CLOSED > "$STUB/state.100202"; jq -rn 'now - 7200 | todate' > "$STUB/closedAt.100202"
  local rec w=$T/$CASE/wt b; rec=$(cat "$ST/flaky.json")
  offrun "$ST/flaky.json" "$w" || fail "flakyoff failed"
  [ "$(grep '^off' "$w.rerun" | sort | tr '\t\n' ':|')" = "off:b.test:filed|off:b.test:rerun|" ] \
    || fail "with flaky record $rec, flakyoff() did not keep off just the filed and rerun cases: $(cat "$w.rerun" 2>&1)"
  b=$(loop snapshot --fresh | jq -c '[.flaky[] | [.case, .off]] | sort_by(.[0])')
  [ "$b" = '[["b.test: closed",false],["b.test: filed",true],["b.test: rerun",true],["b.test: seen",false]]' ] \
    || fail "with flaky record $rec and #100201 open, the snapshot does not list all four cases with off as flakyoff() keeps them: $b"
}

# The snapshot counts a case's entries that a card's test step added (cards), apart from a push's, a nightly run's and
# a Board user's: Health shows Fix failures on a file only then, as only a card's failed step is one the Tests page
# can preview a fix for. Bug it catches: Health drew Fix failures for a file flaky only in the pre-push hook, and the
# Tests page then opened no preview.
t_flakysnapcards() {
  setup '[]'; flakymain
  local at; at=$(jq -rn 'now - 3600 | todate')
  jq -n --arg at "$at" '{entries: [
      {case: "b.test: card", source: "card c1", time: $at, card: "c1", issue: null},
      {case: "b.test: card", source: "nightly", time: $at, note: "flaky in the nightly run"},
      {case: "c.test", source: "push abc123", time: $at, note: "failed in the pre-push hook, passed alone"},
      {case: "x.test: one", source: "Board user", time: $at, note: "kept off"}], filed: []}' > "$ST/flaky.json"
  local b; b=$(loop snapshot --fresh | jq -c '[.flaky[] | [.case, .count, .cards]] | sort_by(.[0])')
  [ "$b" = '[["b.test: card",2,1],["c.test",1,0],["x.test: one",1,0]]' ] \
    || fail "with flaky record $(cat "$ST/flaky.json"), the snapshot does not count only the card's entries as cards: $b"
}

# Three entries from one source are one source: nothing is filed.
t_flakysame() {
  setup '[]'; flakymain
  local i; for i in 1 2 3; do loop flaky add "b.test: flaky" nightly "run $i" > /dev/null || fail "flaky add failed"; done
  [ "$(fl '.entries | length')" = 3 ] || fail "not three entries: $(cat "$ST/flaky.json")"
  [ "$(flakyfiled)" = 0 ] || fail "three entries from one source filed an issue: $(cat "$STUB/filed")"
}

# Bug it catches: again() counted the entries (or their times) of a file, so one full test run that found two cases
# of it flaky made the file "flaky again" and reopened the issue of its fix, though it failed once: fulljudge() (lib/fulltest.sh) writes each case with its own `flaky` call, so the run's entries have one source
# and times seconds apart. The entries go in through the real writer, `flaky add`, an hour apart: one source is one
# failure; a second source (a card) is the second, and issue 5 is the one to reopen.
t_flakyagainsources() {
  setup '[]'
  printf 'x\ny\n' > "$R/b.test"; git -C "$R" add b.test && git -C "$R" commit -qm tests || fail "main's test file"
  printf '{"entries": [], "filed": [{"case": "b.test: x", "issue": 5, "time": "2020-01-01T00:00:00Z"}]}\n' > "$ST/flaky.json"
  flakyat 7200 "b.test: x" "full test c0ffee" "first" > /dev/null && flakyat 3600 "b.test: y" "full test c0ffee" "second" > /dev/null \
    || fail "flaky add failed: $(cat "$ST/flaky.json")"
  cp "$ST/flaky.json" "$T/$CASE/one.json"
  flakyat 60 "b.test: x" "card c1" "third" > /dev/null || fail "flaky add failed: $(cat "$ST/flaky.json")"
  cp "$ST/flaky.json" "$T/$CASE/two.json"
  fx_in 'for r in one two; do echo "$r: $(jq -c --slurpfile defs <(echo "{}") --slurpfile refs <(echo "{}") "$OWNERS$FLAKYAGAIN"'"'"'again("b.test"; now; 7)'"'"' "$T/$CASE/$r.json")"; done'
  grep -qxF 'one: null' "$T/$CASE/run.out" && grep -qxF 'two: 5' "$T/$CASE/run.out" \
    || fail "again(): two cases of one full test run were not one failure, or a second source did not reopen issue 5: $(cat "$T/$CASE/run.out") from $(cat "$T/$CASE/one.json")"
}

# Bug it catches (#1048): a runner's case files were looked for in the *.test.* files alone, so the case run.mjs names
# as its own, defined in src/test-a.mjs (the pack's tests.patterns), which names run.mjs, was dropped as gone.
t_flakypatterns() {
  setup '[]'; tune '.tests.patterns = ["test-*.mjs"]'; mkdir -p "$R/src" "$ST"
  printf "// through run.mjs\ntest('one', () => {});\n" > "$R/src/test-a.mjs"; echo "// runs src/" > "$R/run.mjs"
  git -C "$R" add src run.mjs && git -C "$R" commit -qm tests || fail "main's test files"
  jq -cn '{entries: [{case: "run.mjs: one", source: "s", time: (now - 86400 | todate)}], filed: []}' > "$ST/flaky.json"
  loop flaky off "run.mjs: one" "Board user" "kept off" > /dev/null 2> "$STUB/err" || fail "flaky off failed: $(cat "$STUB/err")"
  [ "$(fl '[.entries[].case] | join("|")')" = "run.mjs: one|run.mjs: one" ] || fail "the case was dropped: $(cat "$STUB/err" "$ST/flaky.json")"
}

# `conveyor.sh flaky` drops, as it reads the record, each case gone from main: renamed in its file, no longer in a
# runner's case files, or its file gone; its open issue is closed with the reason. A case still in its file (its name
# quoted there as 'it\'s kept' too), one in a file named from a subfolder (pkg/s.test as s.test) and a runner's case
# still in its case file stay. Bug it catches:
# the record kept a renamed case's entries under each old name, and a removed file's, so they named cases that no
# longer ran.
t_flakyprune() {
  setup '[]'; mkdir -p "$R/cases" "$R/pkg" "$ST"
  printf "test('new name', () => {})\ntest('kept', () => {})\ntest('it\\\\'s kept', () => {})\n" > "$R/b.test.mjs"; printf '# runs cases/\n' > "$R/r.test.sh"
  printf '# r.test.sh\nt_rcase() {\n  :\n}\n' > "$R/cases/c.test.sh"; printf "test('sub', () => {})\n" > "$R/pkg/s.test"
  git -C "$R" add -A && git -C "$R" commit -qm tests || fail "main's test files"
  jq -cn --arg q "b.test.mjs: it's kept" '{entries: (["b.test.mjs: old name", "b.test.mjs: kept", $q, "gone.test.mjs: x", "r.test.sh: rcase", "r.test.sh: rgone", "s.test: sub"]
    | map({case: ., source: "s", time: (now - 86400 | todate)})), filed: [{case: "b.test.mjs: old name", issue: 100101}, {case: "gone.test.mjs: x", issue: 100102}]}' > "$ST/flaky.json"
  echo OPEN > "$STUB/state.100101"; echo CLOSED > "$STUB/state.100102"
  loop flaky off "b.test.mjs: kept" "Board user" "kept off" > /dev/null 2> "$STUB/err" || fail "flaky off failed: $(cat "$STUB/err")"
  [ "$(fl '[.entries[].case] | join("|")')" = "b.test.mjs: kept|b.test.mjs: it's kept|r.test.sh: rcase|s.test: sub|b.test.mjs: kept" ] || fail "the entries kept: $(cat "$ST/flaky.json")"
  [ "$(fl '.filed | length')" = 0 ] || fail "a dropped case's filed issue was kept: $(cat "$ST/flaky.json")"
  [ "$(cat "$STUB/closed" 2>&1)" = 100101 ] || fail "not exactly the open issue of the renamed case was closed: $(cat "$STUB/closed" 2>&1)"
  grep -q 'b.test.mjs: old name.*no longer in b.test.mjs' "$STUB/close-comments" || fail "the closing comment does not give the reason: $(cat "$STUB/close-comments" 2>&1)"
  grep -q 'b.test.mjs: old name: dropped .* 1 entries and #100101: the case "old name" is no longer in b.test.mjs' "$STUB/err" \
    && grep -q "gone.test.mjs: x: dropped .*: its file gone.test.mjs is not in main's checkout$" "$STUB/err" \
    && grep -q 'r.test.sh: rgone: dropped .*: the case "rgone" is no longer in r.test.sh' "$STUB/err" || fail "a dropped case was not said with its reason: $(cat "$STUB/err")"
}

# Card c7's test step (the real tests()) where its change links b.test.sh (setup's file-cmd runs each file), which fails
# its first run and passes the next; <change> is staged in the card's worktree. Each file run is a line of $STUB/runs.
flakyonce() { # <change>
  setup '[]'; echo '# b' > "$R/b.test.sh"; git -C "$R" add b.test.sh; linkset '{"a.txt": ["b.test.sh"]}'
  echo 'echo "$CONVEYOR_TEST_FILE" >> "$STUB/runs"; [ "$CONVEYOR_TEST_FILE" != b.test.sh ] || [ -e "$STUB/b-failed" ] || { : > "$STUB/b-failed"; echo "b.test.sh: one failed"; exit 1; }' > "$STUB/test-cmd"
  fx_wt "$1" d.txt base
  fx_in "tests \"\$FXWT\"; echo \"rc=\$?\"" # expanded in fx_in's shell
}
# Bug (#2906): a test file the card's change edits that failed its first run passed the step on one lucky run again,
# and went on the flaky-test record. Its failure stands now: no run again, the step fails with b.test.sh's failure in
# its output (what the fix round reads), and no flaky entry.
t_flakyownrerun() {
  flakyonce 'echo "# edited" >> b.test.sh; echo seven >> a.txt'
  [ "$(tr '\n' ' ' < "$STUB/runs")" = 'b.test.sh ' ] && grep -qx 'rc=1' "$T/$CASE/run.out" \
    || fail "the card's edited b.test.sh, failing its first run, was run again or passed: runs $(tr '\n' ' ' < "$STUB/runs"): $(cat "$T/$CASE/run.out")"
  grep -qF 'b.test.sh: one failed' "$FXWT.test" || fail "the step's output does not hold b.test.sh's failure for the fix round: $(cat "$FXWT.test")"
  [ ! -e "$FXWT.first" ] && [ "$(jq -c '.entries // []' "$ST/flaky.json" 2>/dev/null || echo '[]')" = '[]' ] \
    || fail "the card's own b.test.sh went on the flaky-test record: $(cat "$ST/flaky.json" 2>&1)"
}
# The fix of #2906 keeps a pre-existing test as before: b.test.sh, which the card's change (a.txt) links but does not
# touch, fails its first run and passes on the run again, so the step passes and b.test.sh gets a flaky entry from c7.
# Bug it catches: a check that held every failure of a card's run, not only one in a file of its change.
t_flakyoldrerun() {
  flakyonce 'echo seven >> a.txt'
  [ "$(tr '\n' ' ' < "$STUB/runs")" = 'b.test.sh b.test.sh ' ] && grep -qx 'rc=0' "$T/$CASE/run.out" \
    || fail "b.test.sh, untouched by the card and failing once, did not pass on the run again: runs $(tr '\n' ' ' < "$STUB/runs"): $(cat "$T/$CASE/run.out")"
  [ "$(fl '[.entries[] | select(.case | startswith("b.test.sh")) | .card] | unique | join(" ")')" = c7 ] \
    || fail "b.test.sh's pass on re-run is not a flaky entry from c7: $(cat "$ST/flaky.json" 2>&1)"
}
# Bug (#2906): flakyrun() and flakyoff() read no card's change: a card's own test file that failed and then passed was
# recorded flaky, and a case of it on the record was kept off the very card that edits it. Card c7's change edits
# b.test; c.test it does not touch: only c.test gets an entry, and only c.test: other is kept off.
t_flakyownoff() {
  setup '[]'; flakymain; fx_wt 'echo edited >> b.test' d.txt base
  local at; at=$(jq -rn 'now - 3600 | todate')
  jq -n --arg at "$at" '{entries: [{case: "b.test: flaky", source: "nightly", time: $at}, {case: "c.test: other", source: "nightly", time: $at}], filed: []}' > "$ST/flaky.json"
  offrun "$ST/flaky.json" "$FXWT" || fail "flakyoff failed"
  [ "$(sort "$FXWT.rerun" | tr '\t\n' ':|')" = 'off:c.test:other|ok:c.test:other|' ] \
    || fail "flakyoff on c7, whose change edits b.test, did not keep off c.test: other alone: $(cat "$FXWT.rerun" 2>&1)"
  echo '{"entries": [], "filed": []}' > "$ST/flaky.json"
  jq -cn '{exit: 1, failures: {files: [{file: "b.test", cases: [{name: "flaky"}]}, {file: "c.test", cases: [{name: "other"}]}]}}' > "$FXWT.first"
  ( export STATE=$ST/cards.jsonl; . "$SRC/lib/flaky.sh"; eval "$(sed -n '/^clock() {/p' "$SRC/lib/control.sh"; sed -n "/^NOTPASSED=/,/unique;'\$/p" "$SRC/lib/testrun.sh")"
    flakyrun "$FXWT" ) || fail "flakyrun failed"
  [ "$(fl '[.entries[] | .case] | join("|")')" = 'c.test: other' ] \
    || fail "flakyrun on c7, whose change edits b.test, did not record c.test: other alone: $(cat "$ST/flaky.json" 2>&1)"
}
# Bug (#2906): a case on the record that an earlier round kept off (an `ok` line, as a case kept off shows as passed),
# in a file the card's change edits only since, stayed off: the list the fix round's run reads kept that line. Card
# c7's list, from a round before its change edited b.test and added d.test, keeps b.test: flaky off and d.test off
# whole; flakyoff() takes those lines off, and keeps b.test's failed case and its case that passed (not on the record).
t_flakyownstale() {
  setup '[]'; flakymain; fx_wt 'echo edited >> b.test; echo d > d.test' d.txt base
  jq -n --arg at "$(jq -rn 'now - 3600 | todate')" '{entries: [{case: "b.test: flaky", source: "nightly", time: $at}], filed: [{case: "d.test", issue: 100401}]}' > "$ST/flaky.json"
  printf 'fail\tb.test\tbroken\nok\tb.test\tflaky\noff\tb.test\tflaky\nok\tb.test\tfine\npass\td.test\noff\td.test\n' > "$FXWT.rerun"
  offrun "$ST/flaky.json" "$FXWT" || fail "flakyoff failed"
  [ "$(sort "$FXWT.rerun" | tr '\t\n' ':|')" = 'fail:b.test:broken|ok:b.test:fine|' ] \
    || fail "flakyoff on c7, whose change edits b.test and adds d.test, left an earlier round's line keeping a case of them off: $(cat "$FXWT.rerun" 2>&1)"
}
# Self-heals list, of #2906's D2. Bug it catches: flakyoff() took off an earlier round's lines only for a case the record
# still names, so a case whose entry has since aged out (and a whole file kept off with it) kept its `ok` and `off`
# lines, kept as testagain() keeps them, and stayed skipped in a file the card's change now edits. The record is empty
# here; b.test's case that passed (`ok`, no `off`) and its failed case stay.
t_flakyownexpired() {
  setup '[]'; flakymain; fx_wt 'echo edited >> b.test; echo d > d.test' d.txt base
  echo '{"entries": [], "filed": []}' > "$ST/flaky.json"
  printf 'fail\tb.test\tbroken\nok\tb.test\tflaky\noff\tb.test\tflaky\nok\tb.test\tfine\npass\td.test\noff\td.test\n' > "$FXWT.rerun"
  offrun "$ST/flaky.json" "$FXWT" || fail "flakyoff failed"
  [ "$(sort "$FXWT.rerun" | tr '\t\n' ':|')" = 'fail:b.test:broken|ok:b.test:fine|' ] \
    || fail "flakyoff on c7, whose change edits b.test and adds d.test, left the lines of an aged-out entry keeping a case of them off: $(cat "$FXWT.rerun" 2>&1)"
}

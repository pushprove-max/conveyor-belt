#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: what a card's test record holds of its run (conveyor.sh testrec()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcache.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# A test line that holds the slot wait and the run apart, what was selected, how the run ended and the slots free:
# slots.test.sh t_slotclock, whose card's test step already waits 4 s at least for the pool's one slot (t_testrecwait
# was a card of its own for it here).

# The fields a card's test line takes of its run (lib/testrun.sh testrec()): the test command $T/$CASE/cmd run as a
# card's test step runs it, its output and its runners' logs where a card's worktree <w> has them (<w>.test,
# <w>.testlog), then read with the exit it ended with, and put on a test line the record check (pylib/schema.py) is given.
# A whole loop run to read them cost each case 3 to 7 s more, a fix round and a second run for the killed one. A card's
# test line is testrec()'s fields with its own (card.sh): batch.test.sh t_batchmask reads a card's .ended, and
# rerun.test.sh and batchreuse.test.sh its .selected.
# slotwaitatdef: lib/testcache.sh's SLOTWAITAT=... from its first line to the line that closes its quote. Bug: the cases
# took its first line only, and once its defs took two lines (runend) the eval met an open quote: no test line was made.
slotwaitatdef() { awk "/^SLOTWAITAT='/ { p = 1 } p { print } p && /'\$/ { exit }" "$SRC/lib/testcache.sh"; }
recline() { # <result>
  local w=$T/$CASE/wt rc; mkdir -p "$w.testlog"
  (cd "$T/$CASE" && CONVEYOR_TEST_LOG=$w.testlog exec bash cmd > "$w.test" 2>&1 < /dev/null); rc=$?
  ( eval "$(sed -n '/^testrec() {/,/^}/p' "$SRC/lib/testrun.sh"; sed -n '/^testcounts() {/,/^}/p' "$SRC/lib/records.sh"
      sed -n '/^testlogs() {/,/^}/p' "$SRC/lib/session.sh"; slotwaitatdef)"
    testrec "$w" "$rc" 1 ) | jq -c --arg r "$1" '{card: "c1", issue: 7, step: "test", result: $r, reason: "", sha: "", time: "2026-01-01T00:00:00Z",
      tokens: {claude: 0, codex: 0}} + .'
}
# The line refused by the record check, or nothing.
refused() { [ -z "$(checkrecs <<<"$1")" ] || echo "the record check refuses the test line: $1"; }

# How a run ended, from its exit and its log: the test command is killed by a signal (KILL), so its line says
# "killed", not that a case failed.
t_testrecended() {
  local l e; mkdir -p "$T/$CASE"; echo 'kill -KILL $$' > "$T/$CASE/cmd"
  l=$(recline fail) || fail "the test line could not be made"
  [ "$(jq -r .ended <<<"$l")" = killed ] || fail "a run killed by a signal is not recorded as killed: $l"
  e=$(refused "$l"); [ -z "$e" ] || fail "$e"
}
# Bug (#1537): the record check did not know partial, so each test line the step wrote with it was set aside in quarantined.jsonl.
# A list of file names passes; a string or a list holding a number is refused, and the check names partial.
t_testrecpartial() {
  local l v f; mkdir -p "$T/$CASE"; echo 'true' > "$T/$CASE/cmd"
  l=$(recline pass) || fail "the test line could not be made"
  v=$(jq -c '. + {partial: ["conveyor/tests/x.test.sh"]}' <<<"$l"); [ -z "$(refused "$v")" ] || fail "a test line with partial as a list of file names is refused: $(refused "$v")"
  for p in '"x"' '[1]'; do
    v=$(jq -c --argjson p "$p" '. + {partial: $p}' <<<"$l"); f=$(checkrecs <<<"$v" | cut -f2)
    [ "$f" = partial ] || fail "a test line with partial $p is not refused naming partial (the check named '$f'): $v"
  done
}
# Bug (#1713): the record check did not know rerun.failures.ownLimit, so each test line whose first run had a file
# stopped by its own limit was set aside in quarantined.jsonl. The first run's failures are testfails()'s, kept in
# <w>.first as tests() keeps them; the pass line is testrec() with firstrun(), as the loop writes it. Its line passes,
# and an ownLimit that is not a list of strings is refused, the check naming rerun.
t_testrecownlimit() {
  local w=$T/$CASE/wt l v f e; mkdir -p "$T/$CASE"
  printf '%s\n' 'printf "== a.test.sh\n-- timeout a.test.sh\n" > "$CONVEYOR_TEST_LOG/r.log"; exit 1' > "$T/$CASE/cmd"
  mkdir -p "$w.testlog"; (cd "$T/$CASE" && CONVEYOR_TEST_LOG=$w.testlog exec bash cmd > "$w.test" 2>&1 < /dev/null)
  ( eval "$(sed -n '/^testfails() {/,/^}/p; /^RECJQ=/p' "$SRC/lib/testrun.sh"; sed -n '/^CUTJQ=/p' "$SRC/lib/failat.sh"; sed -n '/^testlogs() {/,/^}/p' "$SRC/lib/session.sh")"
    packget() { return 1; }; testfails "$w.test" 1 ) | jq -c '{exit: 1, failures: del(.passed, .okcases, .passcases, .host)}' > "$w.first"
  jq -e '.failures.ownLimit == ["a.test.sh"]' "$w.first" >/dev/null || fail "a first run whose a.test.sh hit its own limit has no ownLimit: $(cat "$w.first")"
  rm -rf "$w.testlog"; echo 'true' > "$T/$CASE/cmd"; l=$(recline pass) || fail "the test line could not be made"
  l=$(jq -c --slurpfile r <(eval "$(sed -n '/^NOTPASSED=/,/unique;.$/p; /^firstrun() {/,/^}/p' "$SRC/lib/testrun.sh")"; firstrun "$w" pass) '. + $r[0]' <<<"$l")
  jq -e '.rerun.failures.ownLimit == ["a.test.sh"]' <<<"$l" >/dev/null || fail "the pass line has no rerun.failures.ownLimit: $l"
  e=$(refused "$l"); [ -z "$e" ] || fail "$e"
  for p in '"a.test.sh"' '[1]' null false; do
    v=$(jq -c --argjson p "$p" '.rerun.failures.ownLimit = $p' <<<"$l"); f=$(checkrecs <<<"$v" | cut -f2)
    [ "$f" = rerun ] || fail "a test line with rerun.failures.ownLimit $p is not refused naming rerun (the check named '$f'): $v"
  done
}
# Bug (#1884 review, F1): the record check took a failing case only as its name and line, so each failed test line
# whose TAP case had the expected and actual values (testfails(), one line or several, or empty) was set aside in
# quarantined.jsonl and the Board showed neither. They pass as strings; one that is no string, a case with a key the
# check does not know and a case that is no object are refused, the check naming failures.
t_testrecfailvalues() {
  local l v f c; mkdir -p "$T/$CASE"; echo 'exit 1' > "$T/$CASE/cmd"
  l=$(recline fail | jq -c '. + {failures: {of: 1, timeout: null, files: [{file: "a.test.mjs", cases: [
    {name: "arr", line: "not ok 1 - arr", expected: "0: '"'a'"'\n1: '"'c'"'", actual: ""}, {name: "one", line: "not ok 2 - one", actual: "2"}]}]}}') \
    || fail "the test line could not be made"
  v=$(refused "$l"); [ -z "$v" ] || fail "$v"
  for c in '{"name": "n", "line": "l", "expected": ["a"]}' '{"name": "n", "line": "l", "actual": null}' '{"name": "n", "line": "l", "diff": "x"}' '"n"'; do
    v=$(jq -c --argjson c "$c" '.failures.files[0].cases = [$c]' <<<"$l"); f=$(checkrecs <<<"$v" | cut -f2)
    [ "$f" = failures ] || fail "a test line whose failing case is $c is not refused naming failures (the check named '$f'): $v"
  done
}
# A runner that selects no file of 4 and no case of 9 passes, and its line says "nothing selected", not "passed".
t_testrecnothing() {
  local l e; mkdir -p "$T/$CASE"; echo 'printf "TESTRUN files=0 of=4\nTESTRUN cases=0 of=9\n" > "$CONVEYOR_TEST_LOG/r.log"' > "$T/$CASE/cmd"
  l=$(recline pass) || fail "the test line could not be made"
  jq -e '.ended == "nothing selected" and .selected == {files: 0, filesOf: 4, cases: 0, casesOf: 9, kept: null}' <<<"$l" >/dev/null \
    || fail "a run that selected nothing is not recorded so: $l"
  e=$(refused "$l"); [ -z "$e" ] || fail "$e"
}

# Bug it catches (#1595, review): a run again that started no file (the selection named none of the files its list kept as
# passed) logs only `TESTRUN kept=<n>`, no `TESTRUN cases=` line; passlist() then wrote cases: null, so a batch that takes the card
# (batchkeep()) counted none of the n cases it kept. The list keeps lib/a.test.sh as passed, and the run kept 3 cases: the card's
# .passed says 3 cases, and still lib/a.test.sh as its unit. With no log line of either, the runner says no count: null.
t_passlistkept() {
  local w=$T/$CASE/wt; mkdir -p "$w.testlog"; : > "$w.test"; printf 'pass\tlib/a.test.sh\n' > "$w.rerun"
  # passlisted <the run's log text>: passlist() of the worktree, as the loop calls it, over a run whose log holds that text.
  passlisted() {
    printf '%s\n' "$1" > "$w.testlog/test-changed.log"
    ( eval "$(sed -n '/^passlist() {/,/^}/p' "$SRC/lib/testlist.sh"; sed -n '/^testrec() {/,/^}/p;/^testfails() {/,/^}/p' "$SRC/lib/testrun.sh"; sed -n '/^CUTJQ=/p' "$SRC/lib/failat.sh"
        sed -n '/^testcounts() {/,/^}/p' "$SRC/lib/records.sh"; sed -n '/^testlogs() {/,/^}/p' "$SRC/lib/session.sh"; slotwaitatdef)"
      passlist "$w" ) || fail "passlist() failed for the run with the log: $1"
  }
  passlisted $'TESTRUN files=0\nTESTRUN kept=3'
  jq -e '.cases == 3 and .units == ["lib/a.test.sh"]' "$w.passed" >/dev/null || fail "a run that kept 3 cases and ran none was not recorded as 3 cases passed, lib/a.test.sh its unit: $(cat "$w.passed")"
  passlisted 'TESTRUN files=0'
  jq -e '.cases == null' "$w.passed" >/dev/null || fail "a run whose runner says no case count was given one: $(cat "$w.passed")"
}

# Issue 517: a test line said why a file ran only on a run again, and a reader counted files to tell whether a step ran
# every engine case file. A first run's log gives the reasons of each file it ran and says it ran the whole engine
# test (`TESTRUN whole-suite`): its line has them in why and wholeSuite. A run of chosen cases has why, no wholeSuite.
t_testrecwhy() {
  local l e; mkdir -p "$T/$CASE"
  printf '%s\n' 'printf "TESTRUN why\tr.test.sh\tthe card changed lib/core.sh\nTESTRUN why\tr.test.sh\tthe area core runs all engine tests\nTESTRUN whole-suite\nTESTRUN why\tb.test.mjs\tthe card changed b.js\n" > "$CONVEYOR_TEST_LOG/r.log"' > "$T/$CASE/cmd"
  l=$(recline pass) || fail "the test line could not be made"
  jq -e '.why == {"r.test.sh": ["the area core runs all engine tests", "the card changed lib/core.sh"], "b.test.mjs": ["the card changed b.js"]} and .wholeSuite == true' <<<"$l" >/dev/null \
    || fail "a first run's line does not have why for each file and wholeSuite: $l"
  e=$(refused "$l"); [ -z "$e" ] || fail "$e"
  printf '%s\n' 'printf "TESTRUN why\tr.test.sh\tthe card changed lib/x.sh\nTESTRUN case\tr.test.sh\ttwo\nTESTRUN case\tr.test.sh\tone\n" > "$CONVEYOR_TEST_LOG/r.log"' > "$T/$CASE/cmd"
  l=$(recline pass) || fail "the test line could not be made"
  jq -e '.why == {"r.test.sh": ["the card changed lib/x.sh"]} and has("wholeSuite") == false' <<<"$l" >/dev/null || fail "a run of chosen cases has wholeSuite, or no why: $l"
  # Issue 604: its line names the cases it ran (ranCases), so the search for the landing that broke a case (mainred.sh brokeby()) counts it.
  jq -e '.ranCases == {"r.test.sh": ["one", "two"]}' <<<"$l" >/dev/null || fail "a run of chosen cases does not name them in ranCases: $l"
  e=$(refused "$l"); [ -z "$e" ] || fail "$e"
}

# Bug: a runner logs `TESTRUN case` for each case of a file it runs whole, so the track could not tell that run from a
# run of some cases, and a case a review fix renamed (one, in no case line now) kept the re-run badge (track.jq).
# ranWhole names a file whose case lines name every `t_<case>() {` case it holds in the worktree; a run of fewer, a
# file with no such cases and a file the worktree no longer has are not in it.
t_testrecwhole() {
  local l e w=$T/$CASE/wt; mkdir -p "$w"
  printf 't_two() {\n  :\n}\nt_three() {\n  :\n}\n' > "$w/r.test.sh"; printf 't_x() {\n  :\n}\nt_y() {\n  :\n}\n' > "$w/s.test.sh"; echo 'test(1)' > "$w/u.test.mjs"
  printf '%s\n' 'printf "TESTRUN case\tr.test.sh\ttwo\nTESTRUN case\tr.test.sh\tthree\nTESTRUN case\ts.test.sh\tx\nTESTRUN case\tu.test.mjs\tone\nTESTRUN case\tgone.test.sh\tone\n" > "$CONVEYOR_TEST_LOG/r.log"' > "$T/$CASE/cmd"
  l=$(recline pass) || fail "the test line could not be made"
  jq -e '.ranWhole == ["r.test.sh"]' <<<"$l" >/dev/null \
    || fail "a run whose case lines name both cases of r.test.sh, x alone of s.test.sh's x and y, a case of a file with no t_ cases and one of a file not in the worktree does not have ranWhole [r.test.sh]: $l"
  e=$(refused "$l"); [ -z "$e" ] || fail "$e"
  printf '%s\n' 'printf "TESTRUN case\ts.test.sh\tx\n" > "$CONVEYOR_TEST_LOG/r.log"' > "$T/$CASE/cmd"
  l=$(recline pass) || fail "the test line could not be made"
  jq -e 'has("ranWhole") == false' <<<"$l" >/dev/null || fail "a run of x alone of s.test.sh's x and y has ranWhole: $l"
}

# The case total of a finished run (testrec() caseTotal). Jest and node:test print `TESTRUN cases=` to the output only
# as a file ends, so a one-file run could end before its live record showed the total, and the Board never showed it
# (E1); and a run's log count of the cases it selected (`TESTRUN cases=8 of=8`, a count of its source's test lines) is
# not the cases it ran, so the Tests bar must never show it as the total (E3). The log of each run below selects
# a.test.js and says it ran; the output varies, one fixture a case.
# cased <the output's lines> [<the log's case count>] [<a shell line the command runs first>]: [selected.cases,
# caseTotal ("none" when left out), the cases of the Tests bar's record in the track (jq/track.jq)], of the run's test
# line, which the record check must take.
cased() {
  local l e
  printf '%s\n' "${3:+$3; }printf 'TESTRUN files=1\n${2:+TESTRUN cases=$2 of=$2\n}== a.test.js\n-- ok a.test.js\n' > \"\$CONVEYOR_TEST_LOG/files\"; printf '$1'" > "$T/$CASE/cmd"
  l=$(recline pass) || fail "the test line could not be made for the output: $1"
  e=$(refused "$l"); [ -z "$e" ] || fail "$e"
  printf '%s\n' "$l" > "$T/$CASE/line"
  jq -c --argjson l "$l" -n "$(<"$SRC/jq/track.jq") {x: {log: [\$l]}}
    | [\$l.selected.cases, (\$l | if has(\"caseTotal\") then .caseTotal else \"none\" end), (track(null; null) | .records[] | select(.name == \"tests passed\") | .cases)]"
}
# Bug it catches (E1, E3): the reporters' lines (3 and 2) add up to the total on the line and on the Tests bar, beside
# a log that says it selected 8 (the bar showed 8 when it read selected.cases); the record check refuses a caseTotal
# that is no whole number above 0.
t_testreccasessum() {
  local got l bad; mkdir -p "$T/$CASE"
  got=$(cased '== a.test.js\nTESTRUN cases=3\nTESTRUN cases=2\n' 8)
  [ "$got" = '[8,5,5]' ] || fail "an output that says cases=3 and cases=2 beside a log that selected 8: [selected, total, bar] is $got, not [8,5,5]"
  l=$(<"$T/$CASE/line")
  for bad in 0 2.5 '"5"' null; do
    [ -n "$(refused "$(jq -c --argjson b "$bad" '.caseTotal = $b' <<<"$l")")" ] || fail "the record check takes a test line with caseTotal $bad"
  done
}
# Two files' reporters (pytest's, Vitest's) print `TESTRUN cases=3` each as they collect, and mark the cases that
# ended: 2 passed, 1 failed and 1 timed out (marked in failed and in timedout, as the engine's runner marks it); the
# other 2 were skipped at setup and have no mark. Bugs it catches: the total was the collected 6, so the Tests bar said
# 6 tests ran; the timed-out case was counted twice, so it said 5.
t_testreccasesran() {
  local got; mkdir -p "$T/$CASE"
  # shellcheck disable=SC2016 # expanded in the command's shell
  got=$(cased '== a.test.js\nTESTRUN cases=3\nTESTRUN cases=3\n' '' 'c=$CONVEYOR_TEST_LOG/cases; mkdir -p "$c/ok" "$c/failed" "$c/timedout" && : > "$c/ok/a" && : > "$c/ok/b" && : > "$c/failed/c" && : > "$c/failed/d" && : > "$c/timedout/d"')
  [ "$got" = '[null,4,4]' ] || fail "two collected counts of 3 beside 4 cases marked as ended, one of them timed out: [selected, total, bar] is $got, not [null,4,4]"
}
# A reporter counted 1 case as it collected and made cases/ (it marks the cases that end), but that case skipped at
# setup, so none ended. Bug it catches: with no mark the collected 1 was kept, so the Tests bar said 1 test ran.
t_testreccasesnoneran() {
  local got; mkdir -p "$T/$CASE"
  # shellcheck disable=SC2016 # expanded in the command's shell
  got=$(cased '== a.test.js\nTESTRUN cases=1\n' '' 'mkdir -p "$CONVEYOR_TEST_LOG/cases"')
  [ "$got" = '[null,"none",null]' ] || fail "a collected count of 1 beside an empty cases folder: [selected, total, bar] is $got, not [null,\"none\",null]"
}
# Bug it catches (a self-heals finding): a one-file run's reporter total (3) with no count in the log was dropped, as
# when testrec() keeps caseTotal only beside a source count; t_testreccasessum gives both, so it could not tell.
t_testreccasesown() {
  local got; mkdir -p "$T/$CASE"
  got=$(cased '== a.test.js\nTESTRUN cases=3\n'); [ "$got" = '[null,3,3]' ] || fail "an output that says cases=3 beside a log with no case count: [selected, total, bar] is $got, not [null,3,3]"
}
# Bug it catches (a self-heals finding): a log's source count (8) with no reporter total in the output was given as the
# total, as when testrec() falls back to the source count; t_testreccasessum gives both, so it could not tell.
t_testreccasessrc() {
  local got; mkdir -p "$T/$CASE"
  got=$(cased '== a.test.js\n' 8); [ "$got" = '[8,"none",null]' ] || fail "an output with no cases= line beside a log that selected 8: [selected, total, bar] is $got, not [8,\"none\",null]"
}
# Bug it catches: an output whose counts sum to 0 (a runner that ran whole files, #385) gave a "0 tests" total.
t_testreccaseszero() {
  local got; mkdir -p "$T/$CASE"
  got=$(cased '== a.test.js\nTESTRUN cases=0\n'); [ "$got" = '[null,"none",null]' ] || fail "an output that says cases=0: [selected, total, bar] is $got, not [null,\"none\",null]"
}
# Bug it catches: an empty output (a runner that printed nothing) gave a total.
t_testreccasesempty() {
  local got; mkdir -p "$T/$CASE"
  got=$(cased ''); [ "$got" = '[null,"none",null]' ] || fail "an empty output: [selected, total, bar] is $got, not [null,\"none\",null]"
}
# Bug it catches: a run with no output file (a step that ended before its command wrote one) failed its record or gave a total.
t_testreccasesgone() {
  local got; mkdir -p "$T/$CASE/wt.testlog"; printf 'TESTRUN files=1\n' > "$T/$CASE/wt.testlog/files"
  got=$( ( eval "$(sed -n '/^testrec() {/,/^}/p' "$SRC/lib/testrun.sh"; sed -n '/^testcounts() {/,/^}/p' "$SRC/lib/records.sh"; sed -n '/^testlogs() {/,/^}/p' "$SRC/lib/session.sh"; slotwaitatdef)"
    set -o pipefail; testrec "$T/$CASE/wt" 0 1 ) | jq -c '[.selected.cases, has("caseTotal")]')
  [ "$got" = '[null,false]' ] || fail "a run with no output file and a files log with no count: [selected, has caseTotal] is $got, not [null,false]"
}

# A pass reused, not run again, has a test line that says so and passes the record check: batch.test.sh t_batchmask
# (#7's tests pass after its fix and are reused on main as #8 left it), where t_testrecreused ran two cards here for it.

# A ready card whose change still applies to a main that moved reuses its whole pass (cardlanding(): testedhere()),
# which ran no cacheoff(): its line comes from reusedrec() of what the passing run kept (keptadd() and passlist(), as
# tests() calls them, copied into <worktree>.ready by tested()). The run ran a.test.sh at commit h1 and kept c.test.sh off from the cache (its pass at
# 0123abc); its list (<worktree>.rerun) also holds a cached pass of z.test.sh, which the card never selected. Then a
# rebuild of only a README moves HEAD to h2 and marks the pass again with no run (docstested() -> tested()).
# Bugs it catches: the line said only reused: true; then it named every unit of the ready pass (z.test.sh too) and the
# ready head (h2, on which no test ran) for each file, c.test.sh's cached pass among them.
t_testrecreusedwhy() {
  local w=$T/$CASE/wt l e h1 h2
  setup '[]'; git -C "$R" worktree add -q --detach "$w" && mkdir -p "$w.testlog" || fail "the worktree"
  h1=$(git -C "$w" rev-parse HEAD)
  printf '== a.test.sh\nok one\n-- ok a.test.sh\nTESTRUN why\tc.test.sh\tkept from the run at 0123abc\n' > "$w.testlog/r.log"
  : > "$w.test"; printf 'pass\tc.test.sh\noff\tc.test.sh\npass\tz.test.sh\noff\tz.test.sh\n' > "$w.rerun"; echo '{"issue": 7}' > "$w.ready"
  l=$( (cd "$R" && . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/serve.sh")" \
    && keptadd "$w" 0 "$h1" && passlist "$w" && tested "$w" && echo doc >> "$w/README.md" && git -C "$w" add README.md && git -C "$w" -c user.name=t -c user.email=t@example.com commit -qm doc \
    && tested "$w" && reusedrec "$w" 4) | jq -c '{card: "c1", issue: 7, step: "test", result: "pass",
    reason: "", sha: "", time: "2026-01-01T00:00:00Z", tokens: {claude: 0, codex: 0}} + .')
  h2=$(git -C "$w" rev-parse HEAD); [ "$h2" != "$h1" ] || fail "the README commit did not move HEAD"
  jq -e --arg h "$h1" '.reused == true and .sec == 4 and .why == {"a.test.sh": ["kept from the run at \($h)"], "c.test.sh": ["kept from the run at 0123abc"]}' <<<"$l" >/dev/null \
    || fail "after a run at $h1 that ran a.test.sh and kept c.test.sh from 0123abc, with z.test.sh in its list unselected, then a README-only commit $h2: the reused pass's line does not name exactly those two with their own runs: $l (ready: $(cat "$w.ready"))"
  e=$(refused "$l"); [ -z "$e" ] || fail "$e"
}

# The test line of a card that reuses its pass and then runs its mutation check (cardtest(), lib/cardland.sh: the
# step's wait ended at 3 seconds by stepwait() before the check; mutstep() then adds the check's 12 seconds of slot
# waits to sec and TEST_STEPWAIT; cardlanding() writes reusedrec() | mutmark). mutgate() is a stand-in that grows
# TEST_SLOTS and bash's clock by 12 seconds. Bug it catches: reusedrec() wrote no slotWait, so the Pipeline chart
# (jq/rows.jq) counted the check's waits for a slot as running time.
t_testrecreusedwait() {
  local w=$T/$CASE/wt l e
  setup '[]'; git -C "$R" worktree add -q --detach "$w" && echo '{"issue": 7}' > "$w.ready" || fail "the worktree"
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'mutgate() { TEST_SLOTS=$((${TEST_SLOTS:-0} + 12)); SECONDS=$((SECONDS + 12)); return 0; }
    sec=5 TEST_SLOTS=10 TEST_STEPWAIT=3; mutstep '"'$w'"' && reusedrec '"'$w'"' "$sec" | mutmark'
  l=$(sed -n '$p' "$T/$CASE/run.out" | jq -c '{card: "c1", issue: 7, step: "test", result: "pass", reason: "", sha: "", time: "2026-01-01T00:00:00Z", tokens: {claude: 0, codex: 0}} + .')
  jq -e '.reused == true and .slotWait == 15 and .sec >= 17' <<<"$l" > /dev/null \
    || fail "a reused pass whose step waited 3 seconds and whose mutation check waited 12 more for a slot: its line does not say slotWait 15 within its sec: $l ($(cat "$T/$CASE/run.out"))"
  e=$(refused "$l"); [ -z "$e" ] || fail "$e"
}

# The test line of a batch's lead that ran no case, through its real Test step (cardtest(), lib/cardland.sh: stepwait
# start, its own run, whose wait for a slot grows TEST_SLOTS by 7 as tests() does, then its batch, whose norun() clears
# TEST_WAIT, then stepwait end); its gates and runs are stubbed, and gather() gives it a mate.
# Bug it catches (self-heals findings): t_batchreusenone checks only that slotWait is a number, so a stepwait() whose
# end always gave 0, or a cardtest() that started the step's wait count after its own run, dropped the 7 seconds the lead waited unseen.
t_testrecbatchwait() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it, with the engine loaded
  fx_in 'w=$CONVEYOR_CARDS/c7; git -C "$R" worktree add -q --detach "$w" || exit 3
    mergeparse() { :; }; lintgate() { :; }; contractgate() { :; }; pushgate() { :; }; checks() { :; }; began() { :; }; treecheck() { :; }
    ownland() { return 1; }; testskip() { return 1; }; mainredhold() { return 9; }; testedhere() { return 1; }; slowtests() { :; }; tested() { :; }; mutstep() { :; }
    locked() { [ "$1" != gather ] || echo c8; }
    tests() { TEST_SLOTS=$((${TEST_SLOTS:-0} + 7)) TEST_WAIT=7; } # its own run: 7 s waited for a slot
    batch() { norun "$2" "its batch runs no case"; }
    TEST_SLOTS=3; c=c7 n=7 wt=$w issue="" sprompt="" br="" parsecheck="" tmain="" away="" me="" mates=() back="" go=end; cardtest; echo "test $rc"
    testrec "$w" 0 9'
  [ "$RC" = 0 ] && grep -qx 'test 0' "$T/$CASE/run.out" && [ "$(sed -n '$p' "$T/$CASE/run.out" | jq -c '[.slotWait, .wait]')" = '[7,null]' ] \
    || fail "cardtest() of a batch lead whose own run waited 7 s for a slot (TEST_SLOTS 3 to 10), then its batch's norun(): its test line's [slotWait, wait] is not [7,null] (exit $RC): $(cat "$T/$CASE/run.out")"
}

# What a reused pass names of a file passed before the run that passed last (keptadd(), through the real tests()):
# a.txt's change runs a.test.sh and b.test.sh (per file, setup's file-cmd); b.test.sh fails once, so tests()'s run
# again runs it alone. Then tests() runs again on the same change and HEAD, as the Test step after the run before the
# review (pretest()), and its list keeps both passes, so it runs neither; the card is marked tested and its reused
# line made (tested(), reusedrec()). Bug it catches: the kept field named only the files the last run ran, so
# b.test.sh alone after the run again, and no file after the run that kept both.
t_testrecreusedkept() {
  local h w l e
  setup '[]'; echo '# b' > "$R/b.test.sh"; git -C "$R" add b.test.sh; linkset '{"a.txt": ["a.test.sh", "b.test.sh"]}'
  echo 'echo "$CONVEYOR_TEST_FILE" >> "$STUB/runs"; [ "$CONVEYOR_TEST_FILE" != b.test.sh ] || [ -e "$STUB/b-failed" ] || { : > "$STUB/b-failed"; echo "b.test.sh: one failed"; exit 1; }' > "$STUB/test-cmd"
  fx_wt 'echo seven >> a.txt' b.txt base
  h=$(git -C "$FXWT" rev-parse HEAD); w=$(jq -cn --arg h "$h" '{"a.test.sh": ["kept from the run at \($h)"], "b.test.sh": ["kept from the run at \($h)"]}')
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'wt=$FXWT; tests "$wt" && jq -c .kept "$wt.passed" && tests "$wt" && echo "{\"issue\": 7}" > "$wt.ready" && tested "$wt" && reusedrec "$wt" 4'
  [ "$RC" = 0 ] && [ "$(tr '\n' ' ' < "$STUB/runs")" = 'a.test.sh b.test.sh b.test.sh ' ] \
    || fail "the two runs of a.txt's change did not pass, running a.test.sh and b.test.sh, then b.test.sh again alone, then neither: rc $RC, runs $(tr '\n' ' ' < "$STUB/runs"): $(cat "$T/$CASE/run.out")"
  [ "$(sed -n '$p' "$T/$CASE/run.out" | jq -c '{why, reused}')" = "{\"why\":$w,\"reused\":true}" ] \
    && [ "$(grep -x '{.*}' "$T/$CASE/run.out" | sed -n '1p')" = "$w" ] \
    || fail "after a run at $h where a.test.sh passed and b.test.sh passed on its run again, then a run that kept both: the kept passes are not $w, both at $h: $(cat "$T/$CASE/run.out")"
  l=$(sed -n '$p' "$T/$CASE/run.out" | jq -c '{card: "c1", issue: 7, step: "test", result: "pass", reason: "", sha: "", time: "2026-01-01T00:00:00Z", tokens: {claude: 0, codex: 0}} + .')
  e=$(refused "$l"); [ -z "$e" ] || fail "$e"
}

# A file run in part keeps the commit of the runs that passed the cases it did not run (keptadd()). Both files passed
# at 0123abc before; this run, at h, logs `TESTRUN case` for each case it ran, as the engine's runner does of a file it
# runs whole too. a.test.sh's list kept no case of it, so it ran whole; b.test.sh's list kept case two (an `ok` line),
# and it ran one alone. Bug it catches: any file with `TESTRUN case` lines kept the old commit too, so a reuse of the
# pass named 0123abc for a.test.sh, though no case of it was kept from that run.
# c.test.sh and d.test.sh passed whole before (a `pass` line, no `ok` line): this run ran c.test.sh's case one alone,
# and each case d.test.sh holds. Bug it catches: a file whose whole pass the list kept, run in part, kept only the new
# commit, so a reuse of the pass named only h for c.test.sh, though its case two passed at 0123abc alone.
t_testreckeptpart() {
  local w=$T/$CASE/wt h l
  setup '[]'; git -C "$R" worktree add -q --detach "$w" && mkdir -p "$w.testlog" || fail "the worktree"
  printf 't_one() {\n}\nt_two() {\n}\n' > "$w/c.test.sh"; cp "$w/c.test.sh" "$w/d.test.sh"
  h=$(git -C "$w" rev-parse HEAD); : > "$w.test"; printf 'ok\tb.test.sh\ttwo\npass\tc.test.sh\npass\td.test.sh\n' > "$w.rerun"
  echo '{"a.test.sh": ["kept from the run at 0123abc"], "b.test.sh": ["kept from the run at 0123abc"], "c.test.sh": ["kept from the run at 0123abc"], "d.test.sh": ["kept from the run at 0123abc"]}' > "$w.keptat"
  printf '%s\n' '== a.test.sh' $'TESTRUN case\ta.test.sh\tone' $'TESTRUN case\ta.test.sh\ttwo' 'ok one' 'ok two' '-- ok a.test.sh' \
    '== b.test.sh' $'TESTRUN case\tb.test.sh\tone' 'ok one' '-- ok b.test.sh' \
    '== c.test.sh' $'TESTRUN case\tc.test.sh\tone' 'ok one' '-- ok c.test.sh' \
    '== d.test.sh' $'TESTRUN case\td.test.sh\tone' $'TESTRUN case\td.test.sh\ttwo' 'ok one' 'ok two' '-- ok d.test.sh' > "$w.testlog/r.log"
  l=$( (cd "$R" && . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/serve.sh")" \
    && keptadd "$w" 0 "$h") && jq -c . "$w.keptat")
  jq -e --arg h "$h" '(["kept from the run at 0123abc", "kept from the run at \($h)"] | sort) as $both
    | . == {"a.test.sh": ["kept from the run at \($h)"], "b.test.sh": $both, "c.test.sh": $both, "d.test.sh": ["kept from the run at \($h)"]}' <<<"$l" >/dev/null \
    || fail "after a run at $h of a.test.sh whole, b.test.sh's case one (its case two kept), c.test.sh's case one (its whole pass kept) and each case of d.test.sh (its whole pass kept), all passed at 0123abc before: the commits kept are not $h for a.test.sh and d.test.sh, 0123abc and $h for b.test.sh and c.test.sh: $l"
}

# #1698 D4: a run again's step line names each file it did not run that an earlier run of the card passed
# (<w>.keptat, keptadd()), with that run's commit. The run ran a.test.sh and its log kept c.test.sh off from the cache.
# Of .keptat: a.test.sh (it ran) and c.test.sh (the log names it) keep the run's own why; b.test.sh and f.test.sh are
# named; d.test.sh's reason, e.test.sh's string and f.test.sh's number are of no kept shape and left out. Bug it
# catches: the line named only the files the run ran or the cache kept, so a pass its list carried showed nowhere.
# With no .keptat, an empty one or one that is no object, the line is the run's own.
t_testreckeptline() {
  local w=$T/$CASE/wt l k e want; mkdir -p "$T/$CASE"
  printf '%s\n' 'printf "== a.test.sh\nok one\n-- ok a.test.sh\nTESTRUN why\tc.test.sh\tkept from the run at 0123abc\n" > "$CONVEYOR_TEST_LOG/r.log"' > "$T/$CASE/cmd"
  echo '{"a.test.sh": ["kept from the run at 9999999"], "b.test.sh": ["kept from the run at 1111111"], "c.test.sh": ["kept from the run at 2222222"],
    "d.test.sh": ["main changed d.txt"], "e.test.sh": "kept from the run at 3333333", "f.test.sh": ["kept from the run at 4444444", 5]}' > "$w.keptat"
  l=$(recline pass) || fail "the test line could not be made"
  want='{"b.test.sh":["kept from the run at 1111111"],"c.test.sh":["kept from the run at 0123abc"],"f.test.sh":["kept from the run at 4444444"]}'
  [ "$(jq -cS '.why' <<<"$l")" = "$want" ] && [ "$(jq -c .ran <<<"$l")" = '["a.test.sh"]' ] \
    || fail "given .keptat $(jq -c . "$w.keptat"), the line's why is not $want with ran [a.test.sh]: $l"
  e=$(refused "$l"); [ -z "$e" ] || fail "$e"
  for k in none '' '[]'; do
    if [ "$k" = none ]; then rm -f "$w.keptat"; else printf '%s' "$k" > "$w.keptat"; fi
    l=$(recline pass) || fail "the test line could not be made with .keptat '$k'"
    [ "$(jq -c '.why' <<<"$l")" = '{"c.test.sh":["kept from the run at 0123abc"]}' ] \
      || fail "with .keptat '$k', the line's why is not the run's own: $l"
  done
}

# A fix changes e.txt, which r.test.sh's last pass read: the list for the run again (rerunsince()) drops r.test.sh's
# pass, and the run stops at a.test.sh's failure before it starts r.test.sh (`-- notrun`). .keptat named r.test.sh,
# q.test.sh (a `pass` line), o.test.sh (an `ok` line) and z.test.sh (no line) at 0123abc. Bug it catches: rerunsince()
# left r.test.sh in .keptat, so the failed step's line said "kept from the run at 0123abc" for a file whose inputs had
# changed. Its line keeps q.test.sh's and o.test.sh's kept commit, and a missing .keptat stays missing. Fixture of
# testcache.test.sh (cachelistsetup, cachelistrun): rerunsince() reads the card's worktree and the pass cache.
t_testreckeptstale() {
  setup '[]'
  local w=$T/$CASE/cards/c7 k want
  printf 'echo %s > "$CONVEYOR_TEST_LOG/r.log"\n' "'== a.test.sh'; echo '-- fail a.test.sh'; echo '-- notrun r.test.sh'; printf 'TESTRUN why\tr.test.sh\tits inputs changed since its last pass, so the test runs again\n'" > "$T/$CASE/cmd"
  for k in r q o; do echo "$k" > "$R/$k.test.sh"; done; echo e > "$R/e.txt"; cachelistsetup r.test.sh q.test.sh o.test.sh e.txt
  for k in kept none; do
    printf 'change\told\nbase\t%s\ntree\t%s\npass\tr.test.sh\npass\tq.test.sh\nok\to.test.sh\tone\n' "$(git -C "$w" rev-parse HEAD)" "$(git -C "$w" write-tree)" > "$w.rerun" \
      || fail "the last run's list could not be written"
    if [ "$k" = none ]; then rm -f "$w.keptat"; else jq -cn '["r", "q", "o", "z"] | map({key: "\(.).test.sh", value: ["kept from the run at 0123abc"]}) | from_entries' > "$w.keptat"; fi
    git -C "$w" checkout -q e.txt && echo "two $k" >> "$w/e.txt" && git -C "$w" add -A || fail "the fix's change could not be staged"
    LASTPASS=$'r.test.sh\te.txt' cachelistrun 'rerunsince "$wt" new "$(git -C "$wt" rev-parse HEAD)" "$(git -C "$wt" write-tree)" || exit 1
      rm -rf "$wt.testlog" && mkdir "$wt.testlog" && (cd "$T/$CASE" && CONVEYOR_TEST_LOG=$wt.testlog bash cmd > "$wt.test" 2>&1); testrec "$wt" 1 1 > "$T/$CASE/line"'
    want='{"q.test.sh":["kept from the run at 0123abc"],"o.test.sh":["kept from the run at 0123abc"],"r.test.sh":["its inputs changed since its last pass, so the test runs again"]}'
    [ "$k" = kept ] || { want='{"r.test.sh":["its inputs changed since its last pass, so the test runs again"]}'; [ ! -e "$w.keptat" ] || fail "rerunsince() wrote a .keptat where none was: $(cat "$w.keptat")"; }
    [ "$(jq -cS .why "$T/$CASE/line")" = "$(jq -cS . <<<"$want")" ] \
      || fail "with .keptat $k, after a fix changed e.txt that r.test.sh's kept pass read and the run stopped before r.test.sh, the line's why is not $want: $(cat "$T/$CASE/line" "$w.keptat" "$T/$CASE/run.out" 2>&1)"
  done
}

# A retried card: its blocked run's list (.rerun, change `new` on this HEAD) no longer keeps r.test.sh's pass, but the
# .keptat saved with it (resumeplan(), lib/card.sh) still names r.test.sh and z.test.sh at 0123abc. The retry has the
# same staged change on the same HEAD, so rerunsince() keeps the list as it is, and the run stops again at a.test.sh's
# failure before r.test.sh starts. Bug it catches: rerunsince() returned before it dropped from .keptat the files the
# list keeps no pass of, so the line said "kept from the run at 0123abc" for r.test.sh again. A missing .keptat stays
# missing. Fixture as t_testreckeptstale's.
t_testreckeptretry() {
  setup '[]'
  local w=$T/$CASE/cards/c7 k want
  printf 'echo %s > "$CONVEYOR_TEST_LOG/r.log"\n' "'== a.test.sh'; echo '-- fail a.test.sh'; echo '-- notrun r.test.sh'; printf 'TESTRUN why\tr.test.sh\tits inputs changed since its last pass, so the test runs again\n'" > "$T/$CASE/cmd"
  for k in r q o; do echo "$k" > "$R/$k.test.sh"; done; cachelistsetup r.test.sh q.test.sh o.test.sh
  for k in kept none; do
    printf 'change\tnew\nbase\t%s\ntree\t%s\ntested\t%s\npass\tq.test.sh\nok\to.test.sh\tone\n' "$(git -C "$w" rev-parse HEAD)" "$(git -C "$w" write-tree)" "$(git -C "$w" write-tree)" > "$w.rerun" \
      || fail "the blocked run's list could not be written"
    if [ "$k" = none ]; then rm -f "$w.keptat"; else jq -cn '["r", "q", "o", "z"] | map({key: "\(.).test.sh", value: ["kept from the run at 0123abc"]}) | from_entries' > "$w.keptat"; fi
    LASTPASS='' cachelistrun 'rerunsince "$wt" new "$(git -C "$wt" rev-parse HEAD)" "$(git -C "$wt" write-tree)" || exit 1
      rm -rf "$wt.testlog" && mkdir "$wt.testlog" && (cd "$T/$CASE" && CONVEYOR_TEST_LOG=$wt.testlog bash cmd > "$wt.test" 2>&1); testrec "$wt" 1 1 > "$T/$CASE/line"'
    want='{"q.test.sh":["kept from the run at 0123abc"],"o.test.sh":["kept from the run at 0123abc"],"r.test.sh":["its inputs changed since its last pass, so the test runs again"]}'
    [ "$k" = kept ] || { want='{"r.test.sh":["its inputs changed since its last pass, so the test runs again"]}'; [ ! -e "$w.keptat" ] || fail "rerunsince() wrote a .keptat where none was: $(cat "$w.keptat")"; }
    [ "$(jq -cS .why "$T/$CASE/line")" = "$(jq -cS . <<<"$want")" ] \
      || fail "with .keptat $k, on a retry of the same change on the same HEAD whose list keeps no pass of r.test.sh, the run stopped before r.test.sh and the line's why is not $want: $(cat "$T/$CASE/line" "$w.keptat" "$T/$CASE/run.out" 2>&1)"
  done
}

# A card's Test step whose run waits 60 seconds for a slot (SLOT_HOME empty, so the real tests() calls testslot(), a
# stand-in that moves bash's clock on 60 seconds; slot_pool, slot_free, slot_mine and slot_left stand in for the pool), then a
# reused pass whose mutation check waits 12 seconds more at [500, 512] (mutgate(), a stand-in, as mutone() relays a
# wait). Bug it catches: a test line said how long the step waited for a slot (slotWait) but not when, so the running
# hours (rates(), jq/metrics.jq) took the wait from its start and counted an hour it only waited. Its slotWaitAt says
# when: one stretch for the run, and the check's stretch after it on the reused pass's line.
# Bug it catches: the line did not say when the step's runs ended (runEnd), so the running hours placed them back from
# the line's time, written later; both lines here carry it, from the step's end or the mutation check's.
# Bug it catches: the record check took any slotWaitAt on a test line ([9] among them), which the rates reader then reads as pairs.
t_testrecslotat() {
  local l e r
  setup '[]'; echo 'echo "ran $CONVEYOR_TEST_FILE"' > "$STUB/test-cmd"
  fx_wt 'echo seven >> a.txt' b.txt base
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'SLOT_HOME=""; slot_pool() { :; }; testslot() { SECONDS=$((SECONDS + 60)); }; slot_free() { :; }; slot_mine() { :; }; slot_left() { :; }
    stepwait start; t0=$EPOCHSECONDS; tests "$FXWT"; rc=$?; stepwait end; testrec "$FXWT" "$rc" 61 | jq -c --argjson t0 "$t0" ". + {t0: \$t0}"
    mutgate() { TEST_SLOTS=$((${TEST_SLOTS:-0} + 12)); TEST_SLOTSAT+="500:512 "; return 0; }; echo "{\"issue\": 7}" > "$FXWT.ready"
    sec=5; mutstep "$FXWT" && reusedrec "$FXWT" "$sec"'
  l=$(grep '"t0"' "$T/$CASE/run.out")
  jq -e '.t0 as $t | .slotWait == 60 and (.slotWaitAt | length == 1 and .[0][0] >= $t and .[0][1] >= .[0][0] and .[0][1] - .[0][0] < 60) and .runEnd >= .slotWaitAt[0][1]' <<<"$l" > /dev/null \
    || fail "a run that waited 60 seconds for a slot: its line has no slotWait 60 with one stretch from when it began, and a runEnd after it: $l ($(cat "$T/$CASE/run.out"))"
  r=$(jq -c 'del(.t0) | {card: "c1", issue: 7, step: "test", result: "pass", reason: "", sha: "", time: "2026-01-01T00:00:00Z", tokens: {claude: 0, codex: 0}} + .' <<<"$l")
  e=$(refused "$r"); [ -z "$e" ] || fail "$e"
  # Each: the change to the good line, then the field the check must name as bad.
  for x in '.slotWaitAt = [9]|slotWaitAt' '.slotWaitAt = [[2, 1]]|slotWaitAt' '.slotWaitAt = []|slotWaitAt' '.runEnd = "9"|runEnd'; do
    e=$(jq -c "${x%|*}" <<<"$r" | checkrecs)
    [ "$e" = $'1\t'"${x#*|}"$'\tbad' ] || fail "the record check did not name ${x#*|} as bad on the test line $(jq -c "${x%|*}" <<<"$r"): it gave: $e"
  done
  l=$(sed -n '$p' "$T/$CASE/run.out")
  jq -e '.reused == true and .slotWait == 72 and (.slotWaitAt | length == 2 and .[1] == [500, 512]) and (.runEnd | type == "number")' <<<"$l" > /dev/null \
    || fail "a reused pass whose mutation check waited 12 seconds more at [500, 512]: its line does not add that stretch to its slotWaitAt, or has no runEnd: $l"
}

# A card's run whose test list takes 3 seconds (the real listcmd(), with bash's clock moved on 3 seconds) on the slot
# the case's run holds already (SLOT_HOME), so it waits for none. Bugs it catches: tests() added to TEST_SLOTS the
# seconds from its own start, so the list's 3 seconds showed as slotWait on the Board though no slot was waited for;
# and TEST_WAIT (the test line's wait, drawn as slot wait) counted them too.
t_testrecslotlist() {
  setup '[]'; echo 'echo "ran $CONVEYOR_TEST_FILE"' > "$STUB/test-cmd"
  fx_wt 'echo seven >> a.txt' b.txt base
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'eval "real_$(declare -f listcmd)"; listcmd() { SECONDS=$((SECONDS + 3)); real_listcmd "$@"; }
    TEST_SLOTS=10; tests "$FXWT"; echo "rc=$? slots=$TEST_SLOTS wait=$TEST_WAIT"'
  grep -q '^rc=0 slots=1[01] wait=[01]$' "$T/$CASE/run.out" \
    || fail "a card's run whose list took 3 seconds on a slot it held already counted the list as slot wait (TEST_SLOTS 10 before, TEST_WAIT not 0 or 1), or did not run: $(cat "$T/$CASE/run.out")"
}

# The same list of 3 seconds, on a card that holds no slot and takes the free one of a pool of one (testslot()).
# Bug it catches: the testslot() branch of tests() counted the list's seconds in TEST_SLOTS (slotWait) and TEST_WAIT,
# which the case above, on a slot held already, never reaches.
t_testrecslotfree() {
  setup '[]'; echo 'echo "ran $CONVEYOR_TEST_FILE"' > "$STUB/test-cmd"
  fx_wt 'echo seven >> a.txt' b.txt base
  # shellcheck disable=SC2016 # expanded in fx_in's shell
  fx_in 'eval "real_$(declare -f listcmd)"; listcmd() { SECONDS=$((SECONDS + 3)); real_listcmd "$@"; }
    unset CONVEYOR_TEST_SLOT; export CONVEYOR_TEST_POOL=1:$T/$CASE/slots
    TEST_SLOTS=10; tests "$FXWT"; echo "rc=$? home=$SLOT_HOME slots=$TEST_SLOTS wait=$TEST_WAIT"'
  grep -q '^rc=0 home= slots=1[01] wait=[01]$' "$T/$CASE/run.out" \
    || fail "a card's run whose list took 3 seconds and that took a free slot counted the list as slot wait (TEST_SLOTS 10 before, TEST_WAIT not 0 or 1), held a slot before it, or did not run: $(cat "$T/$CASE/run.out")"
}

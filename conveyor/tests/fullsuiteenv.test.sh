#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the mode and the most files at once that the Board's full test run (fullrun(), lib/fulltest.sh) tells
# its test command, from the control record's suiteMode and suiteAtOnce, as release-prep tells its suite; and the
# time limit of its first pass, sized from the last whole run on record (fulllimit(), lib/fulllimit.sh); a pass cut at
# that limit (fullcut()); and the judge of a pass with no file list, each failed case under its own file (fullown()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/fulltest.sh"

# The helpers are named fse*: every case file is sourced into one shell, so a name another file uses would replace its.
# fserun <out> <control record> [<VAR=value> ...]: one fullrun() of main's commit with the control record given, the
# caller's environment the assignments given (with no CONVEYOR_SUITE_* of the runner's own); the stand-in full test
# command (the pack's test.full), run by the real tests(), writes the two variables it sees to <out>, "none" for one unset,
# and the run's limit (testonce()'s <worktree>.limit, in the folder above the worktree it runs in) to <out>.limit; it
# exits CONVEYOR_FSE_EXIT, 0 when unset (124: as timeout ends a run stopped at its limit). A caller's fsecmd, when set,
# is the stand-in command in its place; a caller's fselimit, when set, is the first pass's limit (fulllimit()'s) in seconds.
fserun() {
  local out=$1 rec=$2 a c
  shift 2
  c="echo \"\${CONVEYOR_SUITE_MODE-none} \${CONVEYOR_SUITE_AT_ONCE-none}\" > '$out'; cat \"../\${PWD##*/}.limit\" > '$out.limit'; echo '-- ok a.test.sh'; exit \${CONVEYOR_FSE_EXIT:-0}"
  tune --arg c "${fsecmd:-$c}" '.test.full = $c' || fail "the pack's test.full could not be set"
  ( unset CONVEYOR_SUITE_MODE CONVEYOR_SUITE_AT_ONCE; for a in "$@"; do export "${a?}"; done
    export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; cd "$R" && . "$SRC/conveyor.sh" state-dir > /dev/null \
      && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names || exit 1
    mkdir -p "$CARDS/fulltest" && printf '%s\n' "$rec" > "$CONTROL" || exit 1 # the folder fulltest() makes before it calls fullrun()
    deps() { :; }; slot_pool() { :; }; suitereuse() { return 1; }; suitekeep() { return 1; }
    [ -z "${fselimit:-}" ] || fulllimit() { echo "$fselimit"; }
    fullrun run "$(git rev-parse HEAD)" "${fsecmd:-$c}" '' ) > "$out.run" 2>&1 # the command, as fulltest() gives it
}

# Bug caught (#2708): fullrun() read suiteAtOnce only for its slot budget and told the test command neither the mode
# nor the count, so .conveyor/test-full.sh ran its files one at a time with the record at parallel, 8 at once.
t_fullsuiteenv() {
  setup '[]'; mkdir -p "$T/$CASE"
  fserun "$T/$CASE/env" '{"suiteMode": "parallel", "suiteAtOnce": 3}'
  [ "$(cat "$T/$CASE/env" 2>&1)" = 'parallel 3' ] \
    || fail "with the record at parallel, 3 at once, the full test command saw '$(cat "$T/$CASE/env" 2>&1)', not 'parallel 3': $(ftl .) $(tail -c 300 "$T/$CASE/env.run")"
}

# Bug caught (#2708): a record that names no suiteMode must still give the command serial (its default), never an
# empty or a stale mode; and a caller's own CONVEYOR_SUITE_MODE and CONVEYOR_SUITE_AT_ONCE (a run started by hand with
# them) are kept over the record's, so the run runs as asked.
t_fullsuiteenvkept() {
  setup '[]'; mkdir -p "$T/$CASE"
  fserun "$T/$CASE/none" '{}'
  [ "$(cat "$T/$CASE/none" 2>&1)" = 'serial 2' ] \
    || fail "with no suiteMode in the record (the record {}), the full test command saw '$(cat "$T/$CASE/none" 2>&1)', not 'serial 2': $(ftl .) $(tail -c 300 "$T/$CASE/none.run")"
  fserun "$T/$CASE/own" '{"suiteMode": "parallel", "suiteAtOnce": 3}' CONVEYOR_SUITE_MODE=serial CONVEYOR_SUITE_AT_ONCE=5
  [ "$(cat "$T/$CASE/own" 2>&1)" = 'serial 5' ] \
    || fail "with the caller's CONVEYOR_SUITE_MODE=serial CONVEYOR_SUITE_AT_ONCE=5 and the record at parallel, 3, the full test command saw '$(cat "$T/$CASE/own" 2>&1)', not 'serial 5': $(ftl .) $(tail -c 300 "$T/$CASE/own.run")"
}

# Bug caught (#2719): the full test's first pass ran under the card's testTimeout (3,600 s), so a suite of more than an
# hour was stopped with about 2,250 cases unrun. With a whole run of 5,000 s on record, the real fullrun() must give
# its test command 10,000 s, whatever the card's TEST_TIMEOUT. (The load factor is held at 1: testonce() scales it.)
t_fulllimitrun() {
  setup '[]'; mkdir -p "$T/$CASE" "$ST"
  printf '%s\n' '{"how": "full", "sha": "abc", "wall": 5000, "files": {}}' > "$ST/suiteruns.jsonl"
  fserun "$T/$CASE/env" '{}' TEST_TIMEOUT=3600 CONVEYOR_LOAD_FACTOR=1
  [ "$(cat "$T/$CASE/env.limit" 2>&1)" = 10000 ] \
    || fail "with a whole run of 5000 s on record and TEST_TIMEOUT=3600, the full test's first pass had the limit '$(cat "$T/$CASE/env.limit" 2>&1)', not 10000: $(tail -c 300 "$T/$CASE/env.run")"
  # The pass that ended normally is recorded as a whole run, with its wall: the next pass's limit is sized from it.
  [ "$(jq -sc 'map([.how, (.wall | type)])' "$ST/suiteruns.jsonl" 2>&1)" = '[["full","number"],["full","number"]]' ] \
    || fail "a full test pass that ended normally was not recorded with its wall: $(cat "$ST/suiteruns.jsonl" 2>&1)"
}

# Bug caught (#2719 review): a pass stopped at its time limit (exit 124, cases unrun) was recorded with its wall, the
# limit's seconds, as a whole run, so the next pass's limit was 2 times that cut time, not the 14,400 s with no whole
# run on record. The real fullrun() runs a stand-in suite that exits as timeout does: its record has wall null, and
# the next limit is still 14,400 s.
t_fulllimitcut() {
  setup '[]'; mkdir -p "$T/$CASE" "$ST" && . "$SRC/lib/fulllimit.sh" || fail "the fixture could not be made"
  fserun "$T/$CASE/env" '{}' CONVEYOR_FSE_EXIT=124 CONVEYOR_LOAD_FACTOR=1
  [ "$(jq -sc 'map([.how, .wall])' "$ST/suiteruns.jsonl" 2>&1)" = '[["full",null]]' ] \
    || fail "a full test pass whose suite command exited 124 was recorded with a wall: $(cat "$ST/suiteruns.jsonl" 2>&1) $(tail -c 300 "$T/$CASE/env.run")"
  [ "$(SUITERUNS=$ST/suiteruns.jsonl fulllimit)" = 14400 ] || fail "after a pass stopped at its limit, the next limit is $(SUITERUNS=$ST/suiteruns.jsonl fulllimit), not 14400"
}

# Bug caught (#2719): a first pass stopped at its limit with cases unrun was judged as a red run: nothing said it was
# cut off or how many cases had not run, and its judge ran the suite command again (the whole suite, for one case).
# The real fullrun() runs a stand-in suite that ends 2 of its 5 cases (one ok, one failed) and is then held past a
# stand-in limit of 1 s, so the run's own clock (testclock()) stops it: its line is cut with 3 not run, its failed case
# is listed, the suite command started once only, and the snapshot and the Foreman's status line show the reason.
t_fullcut() {
  setup '[]'; mkdir -p "$T/$CASE"
  local d=$T/$CASE fselimit=1 snap line want
  local fsecmd="echo run >> '$d/runs'; mkdir -p \"\$CONVEYOR_TEST_LOG/cases/ok\" \"\$CONVEYOR_TEST_LOG/cases/failed\" && : > \"\$CONVEYOR_TEST_LOG/cases/ok/one\" && : > \"\$CONVEYOR_TEST_LOG/cases/failed/two\"; printf '%s\n' 'TESTRUN cases=5' '== a.test.sh' '-- ok a.test.sh' '== b.test.sh' '-- FAIL b.test.sh' > \"\$CONVEYOR_TEST_LOG/files\"; exec sleep 60" # sleep: the stand-in suite must still run when the run's 1 s clock stops it
  fserun "$d/env" '{}' CONVEYOR_LOAD_FACTOR=1
  want='stopped at its time limit, 1 s, after 2 of 5 cases; 3 not run'
  [ "$(ftl '[.state, .notRun, .reason]')" = "[\"cut\",3,\"$want\"]" ] \
    || fail "a pass held past its limit after 2 of 5 cases was not recorded cut with 3 not run: $(ftl .) $(tail -c 400 "$d/env.run")"
  [ "$(ftl '[.cases[] | [.case, .verdict]]')" = '[["b.test.sh","cut"]]' ] || fail "the cut pass does not list its failed case b.test.sh: $(ftl .cases)"
  [ "$(wc -l < "$d/runs")" = 1 ] || fail "the cut pass ran the suite command again ($(wc -l < "$d/runs") runs): $(tail -c 400 "$d/env.run")"
  snap=$(loop snapshot --fresh)
  [ "$(jq -r '.fullTest.last.reason' <<<"$snap")" = "$want" ] || fail "the snapshot's fullTest does not show the cut reason: $(jq -c .fullTest <<<"$snap")"
  # The status line is the one `foreman status` prints of the snapshot's suites (foreman/watch_jq.py SUITE).
  line=$(jq -c '.suites[] | select(.kind == "full test")' <<<"$snap" \
    | jq -r "$(python3 -c 'import sys; sys.path.insert(0, sys.argv[1]); from foreman.watch_jq import SUITE; print(SUITE)' "$SRC/pylib") suiteline(0)")
  [[ $line == "full test cut on "*": $want; failed cases: b.test.sh" ]] || fail "the Foreman's status line of the cut pass is '$line', not one with its reason"
}

# Bug caught (#2719 odd data): fullcut() must not claim a count of cases not run that it cannot know: with no total of
# the cases selected, or one under the cases done (a stale count), notRun is null and the reason says so; with no
# <worktree>.limit it names the limit given; and it lists each failed file of two, none of them run again.
t_fullcutcount() {
  local wt=$T/$CASE/wt got e
  mkdir -p "$wt.testlog/cases/ok" || fail "the fixture could not be made"
  : > "$wt.testlog/cases/ok/one"; : > "$wt.testlog/cases/ok/two"
  local f='{"files": [{"file": "a.test.sh", "cases": []}, {"file": "b.test.sh", "cases": [{"name": "bb", "line": "x"}]}]}'
  for e in 'none:' 'stale:TESTRUN cases=1'; do
    printf '%s\n' "${e#*:}" > "$wt.testlog/files"
    # In a subshell: lib/fulltest.sh sets the full test's globals, which the next case in this shell must not see.
    got=$(export STATE=$T/$CASE/state.jsonl; . "$SRC/lib/fulltest.sh" && fullcut "$wt" test.full "$f" 7 | jq -c '[.reason, .notRun, [.cases[] | [.case, .verdict]]]')
    [ "$got" = '["stopped at its time limit, 7 s, after 2 cases; the cases not run are not known",null,[["a.test.sh","cut"],["b.test.sh: bb","cut"]]]' ] \
      || fail "fullcut() with the count '${e%%:*}' (${e#*:}) and no limit file gave $got"
  done
}

# Bug caught (#2719): a pass that ended by itself with no file list (the suite writes test-full.log only once every
# file has ended) had its failed case under the suite's command, and its judge ran that case alone as the command: the
# whole suite again. The real fullrun() runs a stand-in suite that fails one case and writes its record naming its
# file b.test.sh, and no file list: each run alone is told to run that case of b.test.sh, and the suite runs once.
t_fullownfile() {
  setup '[]'; mkdir -p "$T/$CASE"
  local d=$T/$CASE
  : > "$R/b.test.sh" && git -C "$R" add b.test.sh && git -C "$R" commit -qm 'b.test.sh' || fail "the fixture could not be made"
  # A run alone is the one given a `fail` line (fullalone()): it keeps the list it was given and passes.
  local fsecmd="r=\"../\${PWD##*/}.rerun\"; if grep -q '^fail' \"\$r\" 2>/dev/null; then grep '^fail' \"\$r\" >> '$d/alone'; exit 0; fi; echo run >> '$d/runs'
    mkdir -p \"\$CONVEYOR_TEST_LOG/cases/failed\" \"\$CONVEYOR_TEST_LOG/results\" && : > \"\$CONVEYOR_TEST_LOG/cases/failed/two\" \
      && echo '{\"file\": \"b.test.sh\", \"case\": \"two\", \"result\": \"fail\"}' > \"\$CONVEYOR_TEST_LOG/results/two\"; echo 'FAIL [two]: it broke'; exit 1"
  fserun "$d/env" '{}' CONVEYOR_LOAD_FACTOR=1
  [ "$(wc -l < "$d/runs" 2>&1)" = 1 ] || fail "the suite command ran $(wc -l < "$d/runs" 2>&1) times, not once: $(cat "$d/alone" 2>&1) $(tail -c 400 "$d/env.run")"
  [ "$(sort -u "$d/alone" 2>&1)" = $'fail\tb.test.sh\ttwo' ] || fail "the runs alone were not told to run case two of b.test.sh only: $(cat "$d/alone" 2>&1) $(tail -c 400 "$d/env.run")"
  [ "$(ftl '[.cases[] | [.case, .verdict]]')" = '[["b.test.sh: two","flaky"]]' ] || fail "the failed case was not judged under b.test.sh: $(ftl .cases)"
}

# Bug caught (#2719 odd data): fullown() must judge only the failed cases a record puts in a file git lists, and list
# each other one as "file not known" with no run: a case with no record, one whose record names a file not in git,
# one whose record says it passed (stale), and the command's failure that names no case with no records at all (no
# results folder, or an empty one). Two cases of two files are both judged under their files.
t_fullownodd() {
  local wt=$T/$CASE/wt got want m
  git init -q "$wt" && : > "$wt/b.test.sh" && : > "$wt/c.test.sh" && git -C "$wt" add . && mkdir -p "$wt.testlog/results" || fail "the fixture could not be made"
  printf '%s\n' '{"file": "b.test.sh", "case": "two", "result": "fail"}' '{"file": "c.test.sh", "case": "three", "result": "fail"}' 'not json' \
    '{"file": "gone.test.sh", "case": "four", "result": "fail"}' '{"file": "b.test.sh", "case": "five", "result": "ok"}' > "$wt.testlog/results/all"
  local f='{"files": [{"file": "cmd", "cases": [{"name": "two", "line": "FAIL [two]: x"}, {"name": "three", "line": null}, {"name": "four", "line": "y"}, {"name": "five", "line": "z"}, {"name": "six", "line": "w"}]}]}'
  # In a subshell: the libraries set globals the next case in this shell must not see. The judge is a stand-in that
  # keeps what it was given, so the case sees which cases would run alone and under which file.
  got=$(export STATE=$T/$CASE/state.jsonl; . "$SRC/lib/testrun.sh" && . "$SRC/lib/fulltest.sh" || exit 1
    fulljudge() { jq -c '[.files[] | [.file, [.cases[] | [.name, .line]]]]' <<<"$4" > "$T/$CASE/judged"; echo '[{"case": "judged"}]'; }
    fullown "$wt" abc cmd "$f" | jq -c '[.[] | [.case, .verdict, .why]]')
  want='[["judged",null,null],["five","unconfirmed","file not known: not run again"],["four","unconfirmed","file not known: not run again"],["six","unconfirmed","file not known: not run again"]]'
  [ "$got" = "$want" ] || fail "fullown() of 5 cases (2 with a record of a file in git, 1 of a file not in git, 1 passed, 1 with no record) gave $got"
  [ "$(cat "$T/$CASE/judged" 2>&1)" = '[["b.test.sh",[["two","FAIL [two]: x"]]],["c.test.sh",[["three","FAIL [three]: its record says it failed"]]]]' ] \
    || fail "fullown() did not judge two and three under their own files: $(cat "$T/$CASE/judged" 2>&1)"
  for m in missing empty; do
    rm -rf "$wt.testlog" "$T/$CASE/judged"; [ "$m" = missing ] || mkdir -p "$wt.testlog/results"
    got=$(export STATE=$T/$CASE/state.jsonl; . "$SRC/lib/testrun.sh" && . "$SRC/lib/fulltest.sh" || exit 1
      fulljudge() { touch "$T/$CASE/judged"; echo '[]'; }
      fullown "$wt" abc cmd '{"files": [{"file": "cmd", "cases": [], "fail": "boom"}]}' | jq -c '[.[] | [.case, .verdict, .why]]')
    [ "$got" = '[["cmd","unconfirmed","file not known: not run again"]]' ] && [ ! -e "$T/$CASE/judged" ] \
      || fail "fullown() with the results folder $m and the command failed naming no case gave $got, judged: $([ -e "$T/$CASE/judged" ] && echo yes || echo no)"
  done
}

# Bug caught (#2719): fulllimit() must read only the last whole run's wall (a run of some files has wall null), keep
# at least 3,600 s, and give 14,400 s with no whole run on record: no file, an empty one, or no line it can read.
t_fulllimit() {
  local d=$T/$CASE
  mkdir -p "$d" && . "$SRC/lib/fulllimit.sh" || fail "the fixture could not be made"
  local SUITERUNS=$d/runs
  fslim() { # <name> <expected> [<line>...]: fulllimit() with the runs file of those lines (none: no file)
    local n=$1 want=$2 got; shift 2
    rm -f "$SUITERUNS"; [ "$n" = none ] || printf '%s\n' "$@" > "$SUITERUNS"
    [ "$n" != empty ] || : > "$SUITERUNS"
    got=$(fulllimit)
    [ "$got" = "$want" ] || fail "fulllimit() with the runs file '$n' ($(tr '\n' ' ' < "$SUITERUNS" 2>&1)) gave '$got', not $want"
  }
  fslim none 14400
  fslim empty 14400
  fslim one 10000 '{"wall": 5000}'
  fslim many 10000 '{"wall": 900}' '{"wall": 5000}' '{"wall": null}' 'not json' '{"wall": 12.5}' '{"wall": "7000"}' '[1]'
  fslim short 3600 '{"wall": 1000}'
  fslim nowall 14400 '{"wall": null}' '{"how": "full"}'
  unset -f fslim
  # Bug caught (#2719 review): a run stopped at its limit (124) or by a signal (143) must record no wall; one that ended
  # by itself, passed (0) or failed (1), records its seconds. The clock is fixed in the subshell (EPOCHSECONDS, unset
  # and set again, is a plain number): read twice, a second that ended between the reads gave 11 now and then.
  local e got
  for e in 0:10 1:10 124: 143:; do
    got=$(unset EPOCHSECONDS; EPOCHSECONDS=1000; fullwall 990 "${e%%:*}")
    [ "$got" = "${e#*:}" ] || fail "fullwall() of a run 10 s long that exited ${e%%:*} gave '$got', not '${e#*:}'"
  done
}

#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# The limit is the whole file's in a card's test step (lib/fileeach.sh), and each of its 14 cases waits there for a test
# slot of its own. They run in some 13 s alone, but on a busy step the waits for slots took the file past 120 s (times
# the load factor: 204 s, with 242 s on the clock) with no case failed: all 3 flaky sightings were a time-out (#1778).
# Engine cases: the check of an Optimize card's split (speedproof.sh speedproof()): its files' CPU seconds summed against the old
# file's on record and a start-up allowance for each file a split adds. No file is held to a CPU budget (#349). And
# whose failure the check's reason names when its run fails (#602). And the split line of the rule Split large issues
# (splitcheck(), lib/slices.sh) with the usage of its judge's call (splitcall()). The helpers slices, big and SPLIT2
# (slices.test.sh) are shared: helpers/slices.sh, which this file sources.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/slices.sh"

# Bug it catches: splitcall() read only the judge's answer, so the split line of issue 7 (three Done-when items: the
# judge is asked) held no tokens, no usage and no sec, and the Board priced the judge's call at $0. The judge is the
# real askmodel() call of the judge's seat on the claude stub below, whose JSON output counts 100 input, 20 cache
# write, 300 cache read and 40 output tokens.
t_splitjudgeuse() {
  slices shadow "$SPLIT2" "[$(big 7)]"
  # This judge answers SPLIT2 with a usage, as Claude Code's JSON output has it.
  # stub: the shared stub's call with no tools prints no token usage
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null; sleep 1 # sleep: SECONDS counts whole seconds, so a call under one second has sec 0
jq -cn --rawfile r "$STUB/answer" '{type: "result", is_error: false, result: $r, num_turns: 1,
  usage: {input_tokens: 100, cache_creation_input_tokens: 20, cache_read_input_tokens: 300, output_tokens: 40}}'
EOF
  # CONVEYOR_SPLIT_CMD: the cases' stand-in for the judge (lib.sh, slices()), unset so the split check asks the judge's seat.
  fx_in 'unset CONVEYOR_SPLIT_CMD; splitcheck c1-7 7'
  local l; l=$(st 'select(.step == "split")')
  [ "$(jq -c '[.result, .split.verdict, .tokens, .usage, (.sec >= 1), (.model | type == "string" and . != "")]' <<<"$l")" \
    = '["split","split",{"claude":160,"codex":0},{"input":100,"write":20,"write1h":0,"read":300,"output":40},true,true]' ] \
    || fail "splitcheck c1-7 7 (rule Shadow, the judge asked) wrote no tokens, usage, sec or model on its split line: $l $(cat "$T/$CASE/run.out")"
}
# A page of the repository says <text> (lines joined, spaces folded). Each case file that calls it defines its own, named after the file: the bug check puts only the card's test files on main's code, where a helper in lib.sh is missing, and the runner sources the case files into one shell, where one name cannot be defined twice.
pagesays_splitcheck() { tr '\n' ' ' < "$SRC/../$1" | tr -s ' ' | grep -qF -- "$2" || fail "$1 does not say \"$2\": $3"; } # <page> <text> <what the run showed>

# speedproof.sh speedproof() called as card() calls it, on card c7 of #7, whose change runs <change> in its worktree on main, where
# f.test.sh (`echo slow`) has a median of 10 CPU s on record (whole-suite runs of 9, 10 and 11) and the pack still
# holds the old test.fileBudget of 8, which no file is held to. Each run under cards/mainrun/ times each file its list names `fail` at the CPU seconds
# $STUB/cpu-<file> holds (f.test.sh on main's code, with no change staged: 10, as its median), and names the case one of it as passed; a line that names a case as well (a run with no case
# selected) is timed at $STUB/cpu-probe, with no line when that is empty, and names no case unless $STUB/probe-whole
# exists (PROBEWHOLE set: a runner with no case filter, which runs the file whole). With $STUB/fail-<file> (OWNFAIL
# set: f.test.sh), that file fails its case two; with $STUB/other-fail (OTHERFAIL set), a run that names no one file
# (CONVEYOR_TEST_FILE unset: the suite command) or names g.test.sh first runs g.test.sh, a file the change selects (as
# a Board test file's link selects one), which fails its case snapcase with the change (and passes on main's
# f.test.sh), and with OTHERFAIL=main the main-red record holds that case, its fix card not picked yet, and a run of
# one file runs g.test.sh too (a test.fileCommand that also runs the files a file links); with OTHERFAIL=base it fails
# on main's f.test.sh too. With OTHERFAIL=only (the main-red record holds the case, as for main), the run is made by a
# stand-in for tests() that exits 1 with a log of the files it was given passing and g.test.sh failing alone: the file
# wrapper (filecmd(), lib/testrun.sh) logs `-- FAIL` for the file whenever its command exits 1, so a run of a stub command
# never reads as a failure of only another file. Else a run of one other file (test.fileCommand, as `test-changed.sh --file` selects that
# file alone) does not run g.test.sh. Either failure makes the run exit 1, its
# files named in its log. Each run adds a line to $STUB/runs (the file it names and the checkout it runs in), and each
# run of g.test.sh its checkout to $STUB/ran-g, and each time line it writes of a file that file's name to $STUB/timed. A
# run of one file (CONVEYOR_TEST_FILE) runs that file of the list alone. The check's exit is in $RC and the first line of what the review is shown in
# $WHY.
# The files given after <change> are those the split adds.
splitrun() { # <change> <cpu f.test.sh> <cpu f1.test.sh> <cpu f2.test.sh> <cpu probe> [<added file>...]
  local wt=$T/$CASE/cards/c7 c
  setup '[]'; tune '.test.fileBudget = 8'
  echo slow > "$R/f.test.sh" && git -C "$R" add f.test.sh && git -C "$R" commit -qm 'a slow test' || fail "main's file"
  for c in 9 10 11; do
    jq -cn --argjson c "$c" '{time: "2026-11-01T00:00:00Z", how: "full", sha: "abc", files: {"f.test.sh": {result: "ok", sec: $c, cpu: $c}}}' >> "$ST/suiteruns.jsonl"
  done
  echo "$2" > "$STUB/cpu-f.test.sh"; echo "$3" > "$STUB/cpu-f1.test.sh"; echo "$4" > "$STUB/cpu-f2.test.sh"; echo "$5" > "$STUB/cpu-probe"; echo 10 > "$STUB/maincpu-f.test.sh"
  [ -z "${PROBEWHOLE:-}" ] || : > "$STUB/probe-whole"
  [ -z "${OWNFAIL:-}" ] || : > "$STUB/fail-f.test.sh"
  [ -z "${OTHERFAIL:-}" ] || : > "$STUB/other-fail"
  [ "${OTHERFAIL:-}" != base ] || : > "$STUB/other-base"
  [ "${OTHERFAIL:-}" != main ] || : > "$STUB/other-alone"
  case ${OTHERFAIL:-} in main | only)
    jq -cn '{reds: [{sha: "abc", cases: [{case: "g.test.sh: snapcase", file: "g.test.sh", by: "c1", files: ["g.test.sh"], last: ""}], card: null}]}' > "$ST/mainred.json" ;;
  esac
  cat > "$STUB/mainrun-cmd" <<'EOF'
rc=0; printf '%s %s\n' "${CONVEYOR_TEST_FILE:-}" "$PWD" >> "$STUB/runs"
if [ "${CONVEYOR_TEST_FILE:-g.test.sh}" != g.test.sh ] && [ ! -e "$STUB/other-alone" ]; then :
elif [ -e "$STUB/other-fail" ] && ! grep -q fast f.test.sh && [ ! -e "$STUB/other-base" ]; then
  echo "$PWD" >> "$STUB/ran-g"; printf '== g.test.sh\nok snapcase\n-- ok g.test.sh\n'; printf '== g.test.sh\n-- ok g.test.sh\n' >> "$CONVEYOR_TEST_LOG/r"
elif [ -e "$STUB/other-fail" ]; then
  echo "$PWD" >> "$STUB/ran-g"; printf '== g.test.sh\nFAIL [snapcase]: the snapshot differs\n-- FAIL g.test.sh\n'; printf '== g.test.sh\n-- FAIL g.test.sh\n' >> "$CONVEYOR_TEST_LOG/r"; rc=1
fi
while IFS=$'\t' read -r k f c; do
  [ "$k" = fail ] && [ "$f" != g.test.sh ] || continue
  # A run of one file (test.fileCommand) runs that file alone, as `test-changed.sh --file` does.
  [ -z "${CONVEYOR_TEST_FILE:-}" ] || [ "$f" = "$CONVEYOR_TEST_FILE" ] || continue
  if [ -n "$c" ]; then
    [ ! -e "$STUB/probe-whole" ] || printf '== %s\nok one\n-- ok %s\n' "$f" "$f"
    x=$(cat "$STUB/cpu-probe"); [ -z "$x" ] || printf 'TESTRUN sec\t%s\t1\t%s\n' "$f" "$x" >> "$CONVEYOR_TEST_LOG/r"; continue
  fi
  if [ -e "$STUB/fail-$f" ]; then
    printf '== %s\nFAIL [two]: it broke\n-- FAIL %s\n' "$f" "$f"; printf '== %s\n-- FAIL %s\n' "$f" "$f" >> "$CONVEYOR_TEST_LOG/r"; rc=1
  else
    printf '== %s\nok one\n-- ok %s\n' "$f" "$f"; [ ! -e "$STUB/other-fail" ] || printf '== %s\n-- ok %s\n' "$f" "$f" >> "$CONVEYOR_TEST_LOG/r"
  fi
  x=$(cat "$STUB/cpu-$f"); ! git diff --cached --quiet HEAD || [ ! -e "$STUB/maincpu-$f" ] || x=$(cat "$STUB/maincpu-$f")
  printf 'TESTRUN sec\t%s\t1\t%s\n' "$f" "$x" >> "$CONVEYOR_TEST_LOG/r"; echo "$f" >> "$STUB/timed"
done < "$CONVEYOR_TEST_RERUN"
exit $rc
EOF
  git -C "$R" worktree add -q --detach "$wt" && (cd "$wt" && eval "$1") && git -C "$wt" add -A || fail "the card's change could not be staged"
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
    . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" || exit 9
    names || exit 9
    if [ "${OTHERFAIL:-}" = only ]; then tests() { # <worktree> ...: its list's files pass, and g.test.sh, which the run also ran, fails
      local k f; rm -rf "$1.testlog"; mkdir "$1.testlog"
      while IFS=$'\t' read -r k f _; do [ "$k" = fail ] && printf '== %s\n-- ok %s\n' "$f" "$f"; done < "$1.rerun" > "$1.testlog/files"
      printf '== g.test.sh\nFAIL [snapcase]: the snapshot differs\n-- FAIL g.test.sh\n' > "$1.testlog/r"
      cat "$1.testlog/files" "$1.testlog/r" > "$1.test"; return 1
    }; fi
    speedproof c7 "$wt" '{"number":7}' f.test.sh "${@:6}" ) > "$T/$CASE/run.out" 2>&1; RC=$?
  [ "$RC" != 9 ] || fail "the engine could not be loaded: $(cat "$T/$CASE/run.out")"
  WHY=$(head -n 1 "$wt.unfixed" 2>/dev/null)
}
SPLIT='rm f.test.sh; echo one > f1.test.sh; echo two > f2.test.sh'

# Bug it catches (#158): an honest split is refused because its files, each with its own start-up, take more CPU
# seconds summed than the old file (11 against 10). The sum is within 10 plus the allowance for its two files: the run
# with no case gives no CPU seconds, so the pack's test.splitAllowance (1) counts. The review is shown each file's CPU
# seconds, against no budget.
t_splitfits() {
  splitrun "$SPLIT" '' 4 7 '' f1.test.sh f2.test.sh
  [ "$RC" = 0 ] || fail "a split within the allowance was refused: $WHY"
  grep -qxF 'This change splits the test file f.test.sh, so no test must fail on main'"'"'s code. Run alone with the change, on a test slot, f1.test.sh, f2.test.sh passed in 11 CPU s summed (the median on record of f.test.sh is 10 CPU s): f1.test.sh 4 CPU s, f2.test.sh 7 CPU s.' "$T/$CASE/cards/c7.unfixed" \
    || fail "the review is not shown each file's CPU seconds: $(cat "$T/$CASE/cards/c7.unfixed")"
  [ "$(st 'select(.step == "bugproof") | "\(.result) \(.speed.after)"')" = 'ok 11' ] || fail "the bugproof line: $(st 'select(.step == "bugproof")')"
  # Bug (#1435): the stub's run of one file ran every file of the list, so each file's time line was logged twice (in
  # the run's times, gone with its worktree: the stub notes each one it writes in $STUB/timed).
  [ "$(sort "$STUB/timed" 2>&1 | tr '\n' ' ')" = 'f1.test.sh f2.test.sh ' ] || fail "each file's run alone did not log its time line once: $(cat "$STUB/timed" 2>&1)"
}

# #349: no test file has a CPU budget. Bug it catches: a split whose sum is fine (10, no more than the old file) is
# refused for one file over the pack's old test.fileBudget of 8 (f1.test.sh at 9 CPU s).
t_splitover() {
  splitrun "$SPLIT" '' 9 1 '' f1.test.sh f2.test.sh
  [ "$RC" = 0 ] || fail "a split was refused for a file over the old budget: exit $RC, $WHY"
}

# Bug it catches: the allowance is guessed, not measured: with the pack's 1 CPU s the sum of 12 would pass (10 + 2 x 1),
# but a run of f1.test.sh with no case took 0.5, so a split may take 11. The reason names the sum, the limit and the
# allowance with where it came from.
t_splitsum() {
  splitrun "$SPLIT" '' 6 6 0.5 f1.test.sh f2.test.sh
  [ "$RC" != 0 ] && [ "$WHY" = 'the split does not fit: the files take 12 CPU s summed, 1 over the 11 CPU s a split of f.test.sh may take: 10 CPU s on record plus a start-up allowance of 0.5 CPU s (measured: a run of f1.test.sh with no case) for each of the 2 files it adds' ] \
    || fail "a split over its measured allowance was not refused, naming the sum and the allowance: exit $RC, $WHY"
}

# Bug it catches: a runner with no case filter runs the whole file for the run with no case selected, and its 6 CPU s
# are taken as start-up, so a split of 13 passes against 10 + 2 x 6. That run named the case one, so the pack's
# test.splitAllowance (1) counts, and the split is refused. The reason says why it was not measured.
t_splitprobewhole() {
  PROBEWHOLE=1 splitrun "$SPLIT" '' 6 7 6 f1.test.sh f2.test.sh
  [ "$RC" != 0 ] && [ "$WHY" = "the split does not fit: the files take 13 CPU s summed, 1 over the 12 CPU s a split of f.test.sh may take: 10 CPU s on record plus a start-up allowance of 1 CPU s (the pack's test.splitAllowance: the run of f1.test.sh with no case ran its case one: test.fileCommand runs the file whole) for each of the 2 files it adds" ] \
    || fail "a run with no case selected that ran the file's cases was taken as its start-up: exit $RC, $WHY"
}

SPEEDUP='echo fast > f.test.sh'
# What the review is shown when f.test.sh, run alone with the change, passes faster than on main's code.
SPEEDOK='This issue speeds up the test file f.test.sh (its verdict: speed up), so no test must fail on main'"'"'s code. Run alone with the change, on a test slot, it passed in 4 CPU s, lower than its cost on main'"'"'s code in the same step, 10 CPU s.'
# #602, #740. Bug it catches: the speed check runs the change's selection (the suite command) and not f.test.sh alone
# (test.fileCommand, one file a run), so g.test.sh, another file the change selects, runs, fails, and blocks the
# faster f.test.sh. Run alone, f.test.sh passes and is faster: the check passes.
t_speedother() {
  OTHERFAIL=1 splitrun "$SPEEDUP" 4 '' '' ''
  [ "$RC" = 0 ] && [ "$WHY" = "$SPEEDOK" ] || fail "the speed check ran another file's failing test beside f.test.sh: exit $RC, $WHY"
}

# #602, #748. Bug it catches: when test.fileCommand runs g.test.sh beside f.test.sh and g.test.sh fails (so the run of
# f.test.sh fails too), a failure the main-red record holds (its case snapcase, its fix card not picked yet) is said
# to be the change's, or is run again on the commit the card was built on: the reason says it is main's, from the
# record, and the check makes no run again: one on main's code for the cost to compare with (#1864), one with the change.
t_speedothermain() {
  OTHERFAIL=main splitrun "$SPEEDUP" 4 '' '' ''
  local n; n=$(wc -l < "$STUB/runs")
  [ "$RC" != 0 ] && [ "$n" = 2 ] && [ "$WHY" = 'the file f.test.sh fails with the change (exit 1); another test file the change selects fails too: g.test.sh fails (main'"'"'s failure, not the change'"'"'s: the main-red record holds it), case `snapcase`: FAIL [snapcase]: the snapshot differs' ] \
    || fail "a failure the main-red record holds was not said to be main's from the record: exit $RC, $n runs: $(cat "$STUB/runs"), $WHY"
  # Bug (#1436): the guide said the file of a speed-up runs alone, and never said that a test command which also runs other
  # files has their failure named "another test file the change selects" (g.test.sh above), apart from f.test.sh's own.
  # The guide says it only when the command does so: the project's own `--file` command runs the named file alone. The
  # check starts at "When that command": a guide that drops the condition (says the command always runs other files) fails.
  pagesays_splitcheck conveyor/README.md 'When that command also runs other test files, a failure of one of them is named as another test file the change selects, apart from the file' "the reason names g.test.sh as another test file the change selects: $WHY"
}

# Bug (#1436): the guide for a split said its files run alone, and never said that a test command which also runs other
# files has their failure named. Bug it catches: a split's run that also runs g.test.sh, another file, which fails, blocks the
# split, and the reason names g.test.sh as that other file beside the split's own failure. The guide's split paragraph
# says so in its own words, as the guide's speed-up paragraph (t_speedothermain) does in its own.
t_splitotherfail() {
  OTHERFAIL=main splitrun 'echo fast > f.test.sh; echo one > f1.test.sh; echo two > f2.test.sh' '' 4 7 '' f1.test.sh f2.test.sh
  [ "$RC" != 0 ] && [[ $WHY == 'the files of the split, f.test.sh, f1.test.sh, f2.test.sh, fail with the change (exit 1); another test file the change selects fails too: g.test.sh fails'* ]] \
    || fail "a split's run that also ran a failing g.test.sh was not blocked with g.test.sh named as another test file: exit $RC, $WHY"
  pagesays_splitcheck conveyor/README.md 'When the command also runs other test files, a failure of one of them is named as another test file the change selects. They must pass.' "the split's reason names g.test.sh as another test file the change selects: $WHY"
}

# #602, #1436. Bug it catches: a speed-up whose own file passes but whose run fails only in g.test.sh, another file the change
# selects, is said to fail in f.test.sh, or passes: the reason says f.test.sh does not fail and names g.test.sh. Without the
# branch of speedproof() for a failure of only another file, the reason would be that of t_speedownfail (the file fails).
t_speedotheronly() {
  OTHERFAIL=only splitrun "$SPEEDUP" 4 '' '' ''
  [ "$RC" != 0 ] && [[ $WHY == 'the file f.test.sh does not fail with the change, but another test file the change selects does (exit 1): g.test.sh fails (main'"'"'s failure'* ]] \
    || fail "a run that failed only in g.test.sh was not blocked naming g.test.sh alone: exit $RC, $WHY"
}

# #1436. The same for a split: its files pass and only g.test.sh fails.
t_splitotheronly() {
  OTHERFAIL=only splitrun 'echo fast > f.test.sh; echo one > f1.test.sh; echo two > f2.test.sh' '' 4 7 '' f1.test.sh f2.test.sh
  [ "$RC" != 0 ] && [[ $WHY == 'the files of the split, f.test.sh, f1.test.sh, f2.test.sh, do not fail with the change, but another test file the change selects does (exit 1): g.test.sh fails'* ]] \
    || fail "a split's run that failed only in g.test.sh was not blocked naming g.test.sh alone: exit $RC, $WHY"
}

# #602. Bug it catches: naming another file's failure loses the optimized file's own: when f.test.sh fails (its case
# two, named in the run's log), the reason names it as before.
t_speedownfail() {
  OWNFAIL=1 splitrun "$SPEEDUP" 4 '' '' ''
  [ "$RC" != 0 ] && [ "$WHY" = 'the file f.test.sh fails with the change (exit 1)' ] || fail "the optimized file's own failure was not named: exit $RC, $WHY"
}

# R329. Bug it catches: g.test.sh fails two cases, one the main-red record holds (snapcase) and a new one (newcase):
# speedothers() named the whole file main's, as one listed case was enough, and the new failure was not the change's.
# Called as speedproof() calls it, on a run's output and log; the worktree is no checkout, so nothing runs again.
t_speedotherone() {
  local w=$T/$CASE/w
  setup '[]'; mkdir -p "$w" "$w.testlog"
  jq -cn '{reds: [{sha: "abc", cases: [{case: "g.test.sh: snapcase", file: "g.test.sh", by: "c1", files: ["g.test.sh"], last: ""}], card: null}]}' > "$ST/mainred.json"
  printf '== g.test.sh\nFAIL [snapcase]: the snapshot differs\nFAIL [newcase]: it broke\n-- FAIL g.test.sh\n' > "$w.test"
  printf '== g.test.sh\n-- FAIL g.test.sh\n' > "$w.testlog/r"
  fx_in "speedothers '$w' 1 f.test.sh 2>/dev/null" # stderr: git's words on the worktree that is no checkout
  [ "$(cat "$T/$CASE/run.out")" = 'g.test.sh fails, case `snapcase` (main'"'"'s failure, not the change'"'"'s: the main-red record holds it): FAIL [snapcase]: the snapshot differs, case `newcase`: FAIL [newcase]: it broke' ] \
    || fail "speedothers on g.test.sh failing snapcase (held by the main-red record) and newcase (not held) did not name snapcase alone main's: $(cat "$T/$CASE/run.out")"
}

# R329 (E8). Bug it catches: as in t_speedotherone, and newcase fails on the commit the card was built on too: a
# verdict for the whole file (every case held, or every case failing there) named neither case main's, as snapcase
# passed there. Each case is main's for its own reason. The worktree is a checkout with a staged change, so the change
# is taken out; tests() stands in for the run there, which fails newcase alone.
t_speedotherboth() {
  local w=$T/$CASE/w
  setup '[]'; git -C "$R" worktree add -q --detach "$w" && echo x > "$w/a" && git -C "$w" add a || fail "the card's worktree"
  mkdir -p "$w.testlog"
  jq -cn '{reds: [{sha: "abc", cases: [{case: "g.test.sh: snapcase", file: "g.test.sh", by: "c1", files: ["g.test.sh"], last: ""}], card: null}]}' > "$ST/mainred.json"
  printf '== g.test.sh\nFAIL [snapcase]: the snapshot differs\nFAIL [newcase]: it broke\n-- FAIL g.test.sh\n' > "$w.test"
  printf '== g.test.sh\n-- FAIL g.test.sh\n' > "$w.testlog/r"
  fx_in "tests() { [ ! -e \"\$1/a\" ] || return 9; printf '== g.test.sh\nFAIL [newcase]: it broke\n-- FAIL g.test.sh\n' > \"\$1.test\"; return 1; }; speedothers '$w' 1 f.test.sh"
  [ "$(cat "$T/$CASE/run.out")" = 'g.test.sh fails, case `snapcase` (main'"'"'s failure, not the change'"'"'s: the main-red record holds it): FAIL [snapcase]: the snapshot differs, case `newcase` (main'"'"'s failure, not the change'"'"'s: it fails on the commit the card was built on too): FAIL [newcase]: it broke' ] \
    || fail "speedothers on g.test.sh failing snapcase (held by the main-red record) and newcase (failing on the base commit too) did not name each main's: $(cat "$T/$CASE/run.out")"
}

# R329. Bug it catches: the main-red record holds g.test.sh itself, naming no case (a run on main that timed out in
# it), and the run fails a new case there: speedothers() named the file main's, as the file was listed, so a file-level
# entry hid the change's new failure. Called as t_speedotherone calls it.
t_speedotherfile() {
  local w=$T/$CASE/w
  setup '[]'; mkdir -p "$w" "$w.testlog"
  jq -cn '{reds: [{sha: "abc", cases: [{case: "g.test.sh", file: "g.test.sh", by: "c1", files: ["g.test.sh"], last: ""}], card: null}]}' > "$ST/mainred.json"
  printf '== g.test.sh\nFAIL [newcase]: it broke\n-- FAIL g.test.sh\n' > "$w.test"
  printf '== g.test.sh\n-- FAIL g.test.sh\n' > "$w.testlog/r"
  fx_in "speedothers '$w' 1 f.test.sh 2>/dev/null" # stderr: git's words on the worktree that is no checkout
  [ "$(cat "$T/$CASE/run.out")" = 'g.test.sh fails, case `newcase`: FAIL [newcase]: it broke' ] \
    || fail "speedothers on g.test.sh failing newcase, with the main-red record holding the file alone, named it main's: $(cat "$T/$CASE/run.out")"
}

# #602, #740. Bug it catches: with g.test.sh failing on the commit the card was built on too and no entry in the
# main-red record (as snapexec.test.sh failed on #585's base), a check that lets g.test.sh fail runs it again on that
# commit (speedproof.sh speedothers()). With f.test.sh run alone, nothing fails: the check makes two runs, on main's code
# for the cost to compare with (#1864) and with the change, and no run again.
t_speedotherbase() {
  OTHERFAIL=base splitrun "$SPEEDUP" 4 '' '' ''
  local n; n=$(wc -l < "$STUB/runs")
  [ "$RC" = 0 ] && [ "$n" = 2 ] || fail "the speed check ran the tests again on the base commit: exit $RC, $n runs: $(cat "$STUB/runs"), $WHY"
}

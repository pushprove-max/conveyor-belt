#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#3001): this repository's pack runners, each run by the engine function that calls it: the checks,
# .conveyor/checks.sh (test.checkCommand: donewhen.sh treecheck()); the one-file runner, .conveyor/test-file.sh
# (test.fileCommand: testrun.sh tests()); and the suite runner's list mode, .conveyor/test-full.sh (test.command:
# fulltest.sh suitereuse()), its runs of the engine's case files and its stop; and the browser guard the checks run,
# .conveyor/no-browser-tests.sh. Each case copies the runner from this checkout into the case's main.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Main ($R) with this checkout's <path>... copied in and staged, from the checkout's root.
packcopy() { # <path>...
  local p
  for p in "$@"; do mkdir -p "$R/${p%/*}" && cp "$SRC/../$p" "$R/$p" && git -C "$R" add -f "$p" || fail "$p could not be copied into main"; done
}

# Bug it catches: the function-name check read the case files from git's index, so a case file the change deletes but
# has not yet staged as deleted made fnclash.sh fail with "cannot read", and the checks failed with no name defined
# twice. Here the session deletes a.test.sh after the change is staged; the checks pass.
t_packcheckunstaged() {
  setup '[]'
  packcopy .conveyor/checks.sh conveyor/tools/fnclash.sh
  tune --arg c 'bash .conveyor/checks.sh' '.test.checkCommand = $c'
  # The fixture's main ignores conveyor/ (its state folder): these are added with -f, as the engine's files are tracked.
  mkdir -p "$R/conveyor/lib" "$R/conveyor/tests" && echo 'x_one() { :; }' > "$R/conveyor/lib/x.sh" && echo 'lib_one() { :; }' > "$R/conveyor/tests/lib.sh" \
    && echo 't_a() { :; }' > "$R/conveyor/tests/a.test.sh" && git -C "$R" add -f conveyor/lib/x.sh conveyor/tests || fail "main's engine files could not be made"
  fx_wt 'echo two >> a.txt'
  rm "$FXWT/conveyor/tests/a.test.sh" || fail "a.test.sh could not be deleted"
  fx_in "treecheck \"$FXWT\""
  [ "$RC" = 0 ] || fail "the checks failed on a case file deleted and not staged: $(cat "$T/$CASE/run.out")"
}
# Bug it catches: a run of one case of a Python test file (a test action's debug, the run again of a failed case) ran
# every case of the file: the one-file runner passed it no case. The `fail` line names case one alone; two must not run.
t_packfilepycase() {
  setup '[]'
  packcopy .conveyor/test-file.sh .conveyor/test-share.sh
  tune --arg c 'bash .conveyor/test-file.sh' '.test.fileCommand = $c'
  pyfx
  fx_in "tests \"$FXWT\" test.fileCommand alone"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/ran" 2>&1)" = one ] || fail "the run of case test_one alone ran other cases, or failed: $(cat "$T/$CASE/ran" "$T/$CASE/run.out" 2>&1)"
}
# Bug it catches: a Python test file run alone had no path to the engine code, so its `from pylib import ...` failed
# (as conveyor/pylib/tests/test_watchloop.py did); the suite's unit runner gives that path, the one-file runner did not.
t_packfilepypath() {
  setup '[]'
  packcopy .conveyor/test-file.sh .conveyor/test-share.sh
  tune --arg c 'bash .conveyor/test-file.sh' '.test.fileCommand = $c'
  # The fixture's main ignores conveyor/ (its state folder): the module is added with -f, as the engine's are tracked.
  mkdir -p "$R/conveyor/pylib" "$R/t" && : > "$R/conveyor/pylib/__init__.py" && printf 'NAME = "mark"\n' > "$R/conveyor/pylib/mark.py" \
    && git -C "$R" add -f conveyor/pylib || fail "main's pylib could not be made"
  fx_wt : t/p.test.py "import unittest
from pylib import mark
class P(unittest.TestCase):
    def test_imp(self): open('$T/$CASE/ran', 'a').write(mark.NAME + '\n')
if __name__ == '__main__':
    unittest.main()"
  printf 'fail\tt/p.test.py\ttest_imp\n' > "$FXWT.rerun"
  fx_in "tests \"$FXWT\" test.fileCommand alone"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/ran" 2>&1)" = mark ] || fail "the Python file run alone could not import pylib: exit $RC, $(cat "$T/$CASE/ran" "$T/$CASE/run.out" 2>&1)"
}
# Bug it catches: the one-file runner ran a Python helper of a tests folder (data that the test files import, as
# conveyor/pylib/tests/golden_snapshot_tests.py is) with python3, and it failed on its relative import. Its run now
# passes with nothing run.
t_packfilepyhelper() {
  setup '[]'
  packcopy .conveyor/test-file.sh .conveyor/test-share.sh
  tune --arg c 'bash .conveyor/test-file.sh' '.test.fileCommand = $c'
  mkdir -p "$R/t" || fail "main's t folder could not be made"
  fx_wt : t/golden_tests.py "from . import golden_data
CASES = golden_data.CASES"
  printf 'fail\tt/golden_tests.py\ttest_x\n' > "$FXWT.rerun"
  fx_in "tests \"$FXWT\" test.fileCommand alone"
  [ "$RC" = 0 ] && grep -q 'nothing to run' "$FXWT.test" || fail "the one-file runner ran a Python helper file: exit $RC, $(cat "$FXWT.test" 2>&1)"
}
# Bug it catches: the one-file runner failed (exit 2, no kind it knows) on the engine's CLI stub
# conveyor/tests/stubs/claude, which the default tests.patterns (tests/) take for a test file: a card that changed the
# stub failed its test step, and on main too (main red). Its run now passes with nothing run; any other file of a kind
# the runner does not know (a stub-like file elsewhere, another file in that folder, a *.test.* file) is still refused.
t_packfilestub() {
  setup '[]'
  packcopy .conveyor/test-file.sh .conveyor/test-share.sh
  tune --arg c 'bash .conveyor/test-file.sh' '.test.fileCommand = $c'
  # Staged with -f: the fixture's .gitignore leaves conveyor/ out.
  # stub: a file at the stub's path for the runner to classify, never run as a CLI.
  mkdir -p "$R/conveyor/tests/stubs" && printf '#!/usr/bin/env bash\nexit 1\n' > "$R/conveyor/tests/stubs/claude" \
    && git -C "$R" add -f conveyor/tests/stubs/claude || fail "main's stub could not be made"
  fx_wt :
  printf 'fail\tconveyor/tests/stubs/claude\n' > "$FXWT.rerun"
  fx_in "tests \"$FXWT\" test.fileCommand alone"
  [ "$RC" = 0 ] && grep -q 'nothing to run' "$FXWT.test" || fail "the one-file runner failed on a stub of a tests folder: exit $RC, $(cat "$FXWT.test" 2>&1)"
  local x
  mkdir -p "$FXWT/t/stubs"
  for x in t/a.test.rb t/stubs/claude conveyor/tests/stubs/other; do
    printf 'x\n' > "$FXWT/$x"
    (cd "$FXWT" && bash .conveyor/test-file.sh "$x") > /dev/null 2>&1
    [ $? = 2 ] || fail "the one-file runner passed $x, a file of a kind it cannot run"
  done
}
# Bug it catches: the one-file runner started a card's test file with no share of the temp space, so a file started
# when the space could not hold its share (the host file's testTmpMB), and wrote into what the belt needs. Here the
# share is larger than any space and the host file's testTmpWaitSec is 0: the file does not start.
t_packfileshare() {
  setup '[]'
  packcopy .conveyor/test-file.sh .conveyor/test-share.sh
  tune --arg c 'bash .conveyor/test-file.sh' '.test.fileCommand = $c'
  pyfx
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && printf '{"testTmpMB": 9999999, "testTmpWaitSec": 0}\n' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the host file could not be written"
  fx_in "tests \"$FXWT\" test.fileCommand alone"
  [ "$RC" != 0 ] && [ ! -e "$T/$CASE/ran" ] || fail "the file started with no room for its temp-space share: exit $RC, $(cat "$T/$CASE/ran" "$T/$CASE/run.out" 2>&1)"
}
# Bug it catches: the one-file runner refused the host file's settings (testTmpWaitSec -1) and ran nothing, but logged
# no host line, so voidrun() (as `tests run`, suiterecord.sh suiterun(), reads it) took fileeach's `-- FAIL` for a
# failed test and the file was recorded as failed.
t_packfilehostbad() {
  setup '[]'
  packcopy .conveyor/test-file.sh .conveyor/test-share.sh
  tune --arg c 'bash .conveyor/test-file.sh' '.test.fileCommand = $c'
  pyfx
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && printf '{"testTmpWaitSec": -1}\n' > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the host file could not be written"
  fx_in "tests \"$FXWT\" test.fileCommand alone; voidrun \"$FXWT\" \$? > \"$T/$CASE/void\""
  [ ! -e "$T/$CASE/ran" ] && grep -q "^exit [0-9]*: a problem of the host, not of a test: the host file's testTmpWaitSec" "$T/$CASE/void" \
    || fail "a file the host file kept from starting was read as a test result: $(cat "$T/$CASE/void" "$FXWT.test" "$T/$CASE/run.out" 2>&1)"
}
# Bug it catches: the split check (speedproof.sh) times an engine case file's start-up by a `fail` line naming the case
# conveyor-no-case, which no file has; the one-file runner passed that name on, the engine's runner refused it as an
# unknown case (exit 2), and the check fell back to test.splitAllowance. The file must get a case list of one space,
# with which the engine's runner runs no case (conveyor.test.sh SEL).
t_packfilenocase() {
  setup '[]'
  packcopy .conveyor/test-file.sh .conveyor/test-share.sh
  tune --arg c 'bash .conveyor/test-file.sh' '.test.fileCommand = $c'
  # The fixture's main ignores conveyor/ (its state folder): the case file is added with -f, as the engine's are tracked.
  mkdir -p "$R/conveyor/tests" && printf '%s\n' 't_real() { :; }' "printf '[%s]\\n' \"\$CONVEYOR_SHELL_TEST_CASE\" > '$T/$CASE/ran'" > "$R/conveyor/tests/b.test.sh" \
    && git -C "$R" add -f conveyor/tests/b.test.sh || fail "main's case file could not be made"
  fx_wt :
  printf 'fail\tconveyor/tests/b.test.sh\tconveyor-no-case\n' > "$FXWT.rerun"
  fx_in "tests \"$FXWT\" test.fileCommand alone"
  [ "$(cat "$T/$CASE/ran" 2>&1)" = '[ ]' ] || fail "the start-up run did not get an empty case list: $(cat "$T/$CASE/ran" "$T/$CASE/run.out" 2>&1)"
}
# Card c7's worktree, whose main holds t/x.test.py, a Python file of two cases that each add their name to
# $T/$CASE/ran, and whose run list names its case test_one as failed.
pyfx() {
  mkdir -p "$R/t" || fail "main's folder t could not be made"
  fx_wt : t/x.test.py "import unittest
class X(unittest.TestCase):
    def ran(self, c):
        open('$T/$CASE/ran', 'a').write(c + '\n')
    def test_one(self): self.ran('one')
    def test_two(self): self.ran('two')
if __name__ == '__main__':
    unittest.main()"
  printf 'fail\tt/x.test.py\ttest_one\n' > "$FXWT.rerun"
}
# Bug it catches: the change deleted .conveyor/test-changed.sh while main's pack, which the loop reads, still named it
# as test.checkCommand and test.fileCommand, so the card's checks and its one-file runs failed with "No such file".
# With main's old commands, the checks and a one-case run go through the hand-over to the new runners.
t_packoldpack() {
  setup '[]'
  packcopy .conveyor/test-changed.sh .conveyor/checks.sh .conveyor/test-file.sh .conveyor/test-share.sh
  tune '.test.checkCommand = "bash .conveyor/test-changed.sh --checks" | .test.fileCommand = "bash .conveyor/test-changed.sh --file"'
  pyfx
  fx_in "treecheck \"$FXWT\" && tests \"$FXWT\" test.fileCommand alone"
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/ran" 2>&1)" = one ] || fail "main's old pack commands did not reach the new runners: $(cat "$T/$CASE/ran" "$T/$CASE/run.out" 2>&1)"
}
# Bug it catches: release-prep's rerun of some files (suitereuse()) reran too little. Since the reused run, a change of a
# test file alone reruns that file and the one that failed; a change of any other file makes the suite runner write no
# list, so the whole suite runs (exit 1). Each run of the list mode is on its own commit.
t_packfulllist() {
  local b c1 c2 r
  setup '[]'
  packcopy .conveyor/test-full.sh
  tune --arg c 'bash .conveyor/test-full.sh' '.test.command = $c | .test.full = $c'
  printf 'one\n' > "$R/src.sh" && printf ':\n' > "$R/t1.test.sh" && printf ':\n' > "$R/t2.test.sh" && git -C "$R" add -A \
    && git -C "$R" commit -qm base && b=$(git -C "$R" rev-parse HEAD) \
    && printf ':;\n' > "$R/t1.test.sh" && git -C "$R" commit -qam 'a test file' && c1=$(git -C "$R" rev-parse HEAD) \
    && printf 'two\n' > "$R/src.sh" && git -C "$R" commit -qam 'a source file' && c2=$(git -C "$R" rev-parse HEAD) \
    && git -C "$R" worktree add -q --detach "$T/$CASE/w1" "$c1" && git -C "$R" worktree add -q --detach "$T/$CASE/w2" "$c2" \
    || fail "the commits could not be made"
  r=$(jq -cn --arg s "$b" '{sha: $s, time: "2026-12-01T00:00:00Z", files: {"t1.test.sh": "ok", "t2.test.sh": "fail"}}')
  fx_in "printf '%s\n' '$r' > \"\$SUITES\"; suitereuse \"$T/$CASE/w1\" $c1 > /dev/null; echo \"one \$?\"; suitereuse \"$T/$CASE/w2\" $c2 > /dev/null; echo \"two \$?\""
  grep -qx 'one 0' "$T/$CASE/run.out" && [ "$(cat "$T/$CASE/w1.files" 2>&1)" = $'t1.test.sh\nt2.test.sh' ] \
    || fail "a change of a test file alone did not rerun it and the failed file: $(cat "$T/$CASE/w1.files" "$T/$CASE/run.out" 2>&1)"
  grep -qx 'two 1' "$T/$CASE/run.out" || fail "a change of a source file did not run the whole suite: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: the suite runner's filter of the engine's case files (runpfr's ownlines) died on the stop's TERM to
# the run's process group, so what the engine's runner prints on that TERM (the stopped case's saved output,
# conveyor/tests/lib.sh) was lost. Here a stub engine runner says it is up through a FIFO, the test stops the suite's
# process group, and the line the stub prints on its TERM must be in the suite's output. The suite runs as a process
# of its own: only a real TERM to its group shows which of its pipe's ends live through it.
t_packfullterm() {
  local d=$T/$CASE out
  setup '[]'
  packcopy .conveyor/test-full.sh .conveyor/test-share.sh
  mkdir -p "$d" "$R/conveyor/tests" && mkfifo "$d/up" "$d/hold" || fail "the FIFOs could not be made"
  printf '%s\n' "trap 'echo \"stub: the output of the stopped case\"; exit 143' TERM" "echo up > '$d/up'" "cat '$d/hold' > /dev/null & wait" \
    > "$R/conveyor/conveyor.test.sh" && printf 't_one() { :; }\n' > "$R/conveyor/tests/fxa.test.sh" && printf 'conveyor/tests/fxa.test.sh\n' > "$d/files" \
    && git -C "$R" add -f conveyor || fail "the stub runner could not be made"
  # Read until every writer of the output ends, the filter too: a filter that outlives the stop has written its line.
  out=$(set -m; (cd "$R" && CONVEYOR_SUITE_FILES=$d/files exec bash .conveyor/test-full.sh) 2>&1 & p=$!; set +m
    read -t 60 -r _ <> "$d/up"; kill -TERM -- "-$p"; wait "$p")
  grep -qxF 'stub: the output of the stopped case' <<<"$out" || fail "the engine runner's output on the stop's TERM is not in the suite's output: $out"
}

# Bug it catches: the browser guard's second pass split a line into words once, so a `$'shots'` inside a command
# substitution in double quotes stayed one word with its quotes, and a test that runs the shots command that way was
# not refused; and a second pass that split the words of the first split again read a quoted apostrophe ("'") before
# the command as a quote mark of its own, so `$'shots'` read `$shots`. The command's word is put together from $s, so
# this file's own line is not one the guard refuses.
t_packnobrowser() {
  local out s=shots
  setup '[]'
  packcopy .conveyor/no-browser-tests.sh .claude/hooks/lib/shell-words.sh
  # Staged: the fixture's .gitignore leaves conveyor/ out, and the guard reads the files git lists.
  mkdir -p "$R/conveyor/tests" && printf '%s\n' "out=\"\$(printf %s \"'\"; bash conveyor/conveyor.sh \$'$s' a b)\"" > "$R/conveyor/tests/x.test.sh" \
    && git -C "$R" add -f conveyor/tests/x.test.sh || fail "the test file could not be made"
  out=$(cd "$R" && bash .conveyor/no-browser-tests.sh 2>&1) && fail "the guard passed a test that runs \$'$s' in \"\$(...)\": $out"
  grep -qF "conveyor/tests/x.test.sh:1:out=" <<<"$out" || fail "the guard's refusal did not name the line: $out"
}

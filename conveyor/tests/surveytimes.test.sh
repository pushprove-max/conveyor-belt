#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the test-speed survey card's measurements (surveytimes(), lib/survey.sh), taken by the engine before
# the card's build session (cardbuild(), lib/card.sh), outside the session's time limit (#2810).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Bugs it catches (#2810): the survey card timed every test file in its build session, under buildTimeout, so a
# project whose files take longer than that in total was cut off and recorded no time; and the engine's run of them
# kept the test run's one limit, testTimeout, for all the files together, so it was cut off there too. Here the
# project's 6 test files take 0.5 s each (3 s, over a buildTimeout of 2 s and a testTimeout of 1 s, the load factor
# held at 1). The case picks the survey issue in its hour and runs its card: the build session (stubbed) starts with a
# time for every file in .conveyor/test-times.json, the failed g.test.sh's too, none of gone.test.sh (a file of the
# last survey no longer there), the file's other key kept, and its brief says the files are timed. The session fails
# at once, so the card ends at its build.
t_surveytimes() {
  export TZ=UTC CONVEYOR_LOAD_FACTOR=1
  setup "$(issue 7 2026-01-01 P1 | jq -cs '.[0].title = "Test-speed survey, December 2026"')"
  tune '.tunables.buildTimeout = 2 | .tunables.testTimeout = 1'
  # Each test file's run (test.fileCommand runs $STUB/test-cmd for it) takes 0.5 s; Conveyor times it.
  echo 'sleep 0.5; [ "$CONVEYOR_TEST_FILE" != g.test.sh ]' > "$STUB/test-cmd" # sleep: the files must take real time, more in all than buildTimeout and testTimeout
  # stub: the build session keeps the times it starts with, then fails, so the card ends at its build.
  echo 'cp .conveyor/test-times.json "$STUB/seen"; exit 1' > "$STUB/build"
  local f; for f in f g h i j; do printf '%s\n' "# $f" > "$R/$f.test.sh"; done; mkdir -p "$R/.conveyor"
  echo '{"note": "kept", "files": {"gone.test.sh": {"sec": 9, "cpu": 9}, "f.test.sh": {"sec": 99, "cpu": 99}}}' > "$R/.conveyor/test-times.json"
  git -C "$R" add -f f.test.sh g.test.sh h.test.sh i.test.sh j.test.sh .conveyor/test-times.json && git -C "$R" commit -qm 'tests' && git -C "$R" push -q origin main \
    || fail "main's test files could not be committed"
  # The pick takes a survey issue only in test.surveyHour (3 by default): its clock is set to then, the card's is not.
  fx_in 'read -r c n _ < <(CONVEYOR_NOW=$(jq -n "\"2026-12-01T03:10:00Z\" | fromdate") locked pick "" "" "$(cat "$STUB/issues.json")") && [ "$n" = 7 ] && card "$c" "$n"'
  jq -e '(.files | keys) == ("a f g h i j" | split(" ") | map(. + ".test.sh")) and all(.files[]; .sec >= 0.5 and .sec < 9 and (.cpu | type) == "number")
    and .note == "kept"' "$STUB/seen" > /dev/null \
    || fail "the survey card's build session did not start with a time for each of its 6 test files (3 s in all, buildTimeout 2 s, testTimeout 1 s) and the file's other key: $(cat "$STUB/seen" 2>&1); $(tail -n 20 "$T/$CASE/run.out")"
  grep -qF "Conveyor ran each of the project's 6 test files alone, one after another on one test slot, before this session, and wrote the clock and CPU seconds it measured for 6 of them" "$STUB/brief" \
    || fail "the survey card's build brief does not say the engine timed its 6 test files: $(grep -A2 "survey's measurements" "$STUB/brief" 2>&1)"
}

# Bugs it catches: a file with no time went missing from the brief with no word, so the report left it out unseen; a
# project with no test file, or with no file timed, started a survey session with nothing measured; a card of any
# other issue ran the project's test files; the run left CONVEYOR_TEST_ONESLOT unset, so a runner of the command
# (conveyor.test.sh) took a second test slot; and the times were the runner's own lines and its report's, so a report
# at a fixed path (pytest --junitxml=report.xml) that each file's run writes over gave the last file's time alone, and
# a JUnit report gave no CPU seconds (#2810). surveytimes() called as cardbuild() calls it, on c7's worktree, the load
# factor held at 1: the runner's own time line (99 s) and its report (50 s) are not read, and a.test.sh has Conveyor's
# clock and CPU seconds, the CPU seconds at least 0.1 from its busy loop of 300000 steps (about 0.3 s of CPU), so a
# timewrap() that saved 0 for each file fails here (a review finding of #2810); its 0.5 s sleep after the loop keeps
# its CPU seconds at least 0.3 under its clock seconds, so a timewrap() that saved the clock seconds as CPU fails too;
# f.test.sh, stopped by its `# timeout: 1` line, has none and is named; each file's run is told
# to keep to one slot; with no file timed, or no test file, it fails saying so; an issue of another title runs nothing.
t_surveytimesodd() {
  export CONVEYOR_LOAD_FACTOR=1
  setup '[]'
  tune '.test.report = {"runner": "pytest", "format": "junit", "path": "report.xml"}'
  echo 'echo "ran ${CONVEYOR_TEST_ONESLOT:-}" >> "$STUB/ran"; printf "TESTRUN sec\t%s\t99\t99\n" "$CONVEYOR_TEST_FILE" >> "$CONVEYOR_TEST_LOG/runner"
    printf "<testsuites><testsuite name=\"s\"><testcase name=\"c\" time=\"50\" classname=\"t\" file=\"%s\"/></testsuite></testsuites>\n" "$PWD/$CONVEYOR_TEST_FILE" > report.xml' > "$STUB/test-cmd"
  echo '[ "$CONVEYOR_TEST_FILE" != a.test.sh ] || { i=0; while ((i < 300000)); do ((i++)); done; sleep 0.5; }' >> "$STUB/test-cmd" # sleep: a.test.sh's clock seconds must pass its CPU seconds
  echo '[ "$CONVEYOR_TEST_FILE" != f.test.sh ] || sleep 5' >> "$STUB/test-cmd" # sleep: f.test.sh runs past its own 1 s limit, which stops it
  fx_wt : f.test.sh '# timeout: 1'
  fx_in 'echo "other: [$(surveytimes "{\"title\": \"title 7\"}" "$FXWT")]"'
  [ "$RC" = 0 ] && grep -qxF 'other: []' "$T/$CASE/run.out" && [ ! -e "$STUB/ran" ] && [ ! -e "$FXWT/.conveyor/test-times.json" ] \
    || fail "surveytimes ran or printed something for an issue that is no survey (exit $RC): $(cat "$T/$CASE/run.out")"
  fx_in 'surveytimes "{\"title\": \"Test-speed survey, December 2026\"}" "$FXWT"'
  [ "$RC" = 0 ] && grep -qF 'it measured for 1 of them to .conveyor/test-times.json' "$T/$CASE/run.out" \
    && grep -qF 'so they have no time and the report lists them with none: f.test.sh.' "$T/$CASE/run.out" \
    && jq -e '.files | keys == ["a.test.sh"] and .["a.test.sh"].sec < 50 and .["a.test.sh"].cpu >= 0.1 and .["a.test.sh"].cpu < 50 and .["a.test.sh"].sec - .["a.test.sh"].cpu >= 0.3' "$FXWT/.conveyor/test-times.json" > /dev/null \
    && [ ! -e "$FXWT.rerun" ] && [ ! -e "$FXWT.survey.testlog" ] \
    || fail "surveytimes did not keep Conveyor's own clock and CPU seconds of a.test.sh (CPU at least 0.1 s from its busy loop, not 0, at least 0.3 s under its clock seconds from its 0.5 s sleep, not the clock seconds, and not the runner's 99 s or its report's 50 s), name f.test.sh, which its limit stopped, or take its run's files away (exit $RC): $(cat "$FXWT/.conveyor/test-times.json" 2>&1); $(cat "$T/$CASE/run.out")"
  [ "$(cat "$STUB/ran")" = $'ran 1\nran 1' ] || fail "the survey's file runs were not told to keep to one test slot (CONVEYOR_TEST_ONESLOT): $(cat "$STUB/ran")"
  git -C "$FXWT" rm -q a.test.sh || fail "c7's a.test.sh could not be removed"
  fx_in 'surveytimes "{\"title\": \"Test-speed survey, December 2026\"}" "$FXWT"'
  [ "$RC" = 1 ] && grep -qF "the test-speed survey's run of the project's 1 test files gave a time for none of them" "$T/$CASE/run.out" \
    || fail "surveytimes that timed no file did not fail saying so (exit $RC): $(cat "$T/$CASE/run.out")"
  git -C "$FXWT" rm -q f.test.sh || fail "c7's f.test.sh could not be removed"
  fx_in 'surveytimes "{\"title\": \"Test-speed survey, December 2026\"}" "$FXWT"'
  [ "$RC" = 1 ] && grep -qxF 'the test-speed survey found no test file in the project to measure' "$T/$CASE/run.out" \
    || fail "surveytimes of a project with no test file did not fail saying so (exit $RC): $(cat "$T/$CASE/run.out")"
}

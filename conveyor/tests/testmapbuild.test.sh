#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases (#178): the test map built by hand (lib/testmaphand.sh mapask(), maprunbuild(), mapquit()): `conveyor.sh
# testmap build` makes it now, on a test slot, and records how it went; `testmap stop` stops it; `testmap update` runs
# again only the test files whose coverage can have changed (mapbuild() update, mapredo(), mapwhole()). Their fixtures
# are testmap.test.sh's nodemain and mapeng.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testmap.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/wait.sh"

# nodemain's project on a pool of one test slot of the case's own, each test file run by $STUB/file.sh with <its
# first lines> before node --test.
tmbsetup() { # <the file command's first lines>
  export XDG_CONFIG_HOME=$T/$CASE/config
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && echo "{\"testSlots\": 1, \"testSlotsDir\": \"$T/$CASE/slots\"}" > "$XDG_CONFIG_HOME/conveyor/host.json" \
    || fail "the host file was not written"
  nodemain
  printf '%s\n' "$1" 'exec node --test "$@"' > "$STUB/file.sh" && tune '.test.fileCommand = "bash \"$STUB/file.sh\""' || fail "the file command"
}
tmbrec() { jq -r "$1" "$R/.conveyor/test-map.build.json" 2>/dev/null; } # <jq filter>: of the build's record
tmbfree() { flock -n "$T/$CASE/slots/1" true; } # the pool's one slot is free

# Bug it catches: a user who said no at setup, or whose map was old or failed, could not make the map but by setup.
# The build runs mapbuild() on the main checkout, holding the machine's test slot, and /units (`conveyor.sh testmap`)
# shows it running; its record says when it started and ended and that it made the map, and the slot is free after.
t_testmapbuild() {
  local out
  tmbsetup "[ -e \"\$STUB/units\" ] || { if flock -n \"\$STUB/../slots/1\" true; then echo free; else echo held; fi > \"\$STUB/held\"
  CONVEYOR_MAIN=\"\$R\" bash '$SRC/conveyor.sh' testmap > \"\$STUB/units\"; }"
  out=$(loop testmap build 2>&1) && [ "$out" = 'conveyor: the test map is being built with V8 coverage' ] || fail "the build did not start: $out"
  wait_until '[ "$(tmbrec .state)" = made ]' "cat '$R/.conveyor/test-map.build.json'" || fail "the build did not end made"
  [ "$(cat "$STUB/held")" = held ] || fail "the build did not hold the test slot while it ran"
  jq -e '.state == "running" and .of == 3' "$STUB/units" > /dev/null || fail "/units did not show the build running: $(cat "$STUB/units")"
  tmbrec '[(.start | type), (.end | type), .end >= .start, .reason, .tool, has("pid")] | tojson' | grep -qx '\["number","number",true,null,"V8 coverage",false\]' \
    || fail "the record does not say when it ran and that it made the map: $(cat "$R/.conveyor/test-map.build.json")"
  mapis '.sources["src/a.js"] == ["test/a.test.js"]' "the build did not write the map"
  tmbfree || fail "the build kept the test slot after it ended"
  # The Tests page's part: the made map with when and how long, the tool, and the build's record.
  mapeng 'mapboard "$R"' && jq -e '.state == "made" and .sources == 3 and .tests == 3 and .age == 0 and (.made | type) == "string"
    and (.seconds | type) == "number" and .tool == "V8 coverage" and .toolWhy == null and .own == false and .build.state == "made"' "$T/$CASE/eng.out" > /dev/null \
    || fail "the Test map part does not say the map is made, with the tool and the build: $(cat "$T/$CASE/eng.out")"
  out=$(loop snapshot | jq -c '[.testMap.state, .testMap.build.state]') && [ "$out" = '["made","made"]' ] || fail "the snapshot does not carry the Test map part: $out"
  # A record that says running whose runner is gone (the machine restarted), or whose pid now names another process
  # that holds no lock, would show a build running for ever: it is failed, saying so.
  mapeng 'echo "{\"pid\": $$, \"start\": 1, \"end\": null, \"state\": \"running\"}" > "$(mapbuildpath)"; mapboard "$R"' \
    && jq -e '.build.state == "failed" and .build.reason == "its run stopped before it ended" and (.build | has("pid") | not)' "$T/$CASE/eng.out" > /dev/null \
    || fail "a build whose runner holds no lock is shown as running: $(cat "$T/$CASE/eng.out")"
}

# Bug it catches: a second build beside the first wrote the map twice, each holding a test slot; and a build that
# could not be stopped held the slot until the whole suite had run. A second start is refused while one runs; a stop
# ends the build's processes, frees the slot, leaves the map there as it was and records stopped.
t_testmapbuildstop() {
  local out
  tmbsetup "$(wait_fn)"'; echo $$ > "$STUB/pid"; wait_poll [ -e "$STUB/go" ]'
  out=$(loop testmap build 2>&1) || fail "the build did not start: $out"
  wait_until '[ -s "$STUB/pid" ]' || fail "the build's first test file did not start"
  out=$(loop testmap build 2>&1); [ $? = 2 ] && [ "$out" = 'conveyor: a build of the test map is running; nothing started' ] \
    || fail "a second start was not refused: $out"
  # A whole run on main with the map due (made under another test command) collects no coverage beside the build,
  # which would write the map too.
  nodemap; tune '.test.command = "npm test"'
  mapeng 'mapcovon "$R"' && grep -q 'but a build of it by hand runs' "$T/$CASE/eng.out" && [ ! -e "$R.mapcov" ] \
    || fail "a whole run on main collected coverage while the build ran: $(cat "$T/$CASE/eng.out")"
  out=$(loop testmap stop 2>&1) && [ "$out" = 'conveyor: the build of the test map is stopped' ] || fail "the stop failed: $out"
  [ "$(tmbrec '[.state, .reason, (.end | type)] | tojson')" = '["stopped","stopped by hand","number"]' ] \
    || fail "the record does not say stopped: $(cat "$R/.conveyor/test-map.build.json")"
  ! kill -0 "$(cat "$STUB/pid")" 2>/dev/null || fail "the test file still runs after the stop"
  tmbfree || fail "the stopped build kept the test slot"
  loop testmap | jq -e '.state == "made" and .sources == 3' > /dev/null || fail "the stopped build did not leave the map there as it was: $(loop testmap 2>&1)"
  out=$(loop testmap stop 2>&1); [ $? = 2 ] || fail "a stop with no build running was not refused: $out"
}

# Bug it catches: with test.map off the build asked a question, or ran anyway. It says the map is off and how to turn
# it on, and starts nothing.
t_testmapbuildoff() {
  local out
  nodemain; tune '.test.map = "off"'
  out=$(loop testmap build 2>&1); [ $? = 2 ] || fail "a build with the map off was not refused: $out"
  [[ $out == 'conveyor: the test map is off (the pack'"'"'s test.map is "off")'*'remove test.map from '*'setup with --test-map yes'* ]] \
    || fail "the refusal does not say the map is off and how to turn it on: $out"
  [ ! -e "$R/.conveyor/test-map.build.json" ] || fail "a refused build left a record"
}

# Bug it catches: with test.map naming a map the project keeps itself, the Tests page offered Build (its language has
# a coverage tool), and the command refused every click. The part gives no tool, saying why, and the command refuses.
t_testmapbuildkept() {
  local out
  nodemain; tune '.test.map = "test/map.json"'
  # own: the Board names the map as the project's (issue 2641: it said Made, then "No test map can be made").
  mapeng 'mapboard "$R"' && jq -e '.tool == null and .own == true and (.toolWhy | test("keeps itself \\(test/map.json\\)"))' "$T/$CASE/eng.out" > /dev/null \
    || fail "the Test map part offers a build of a map the project keeps: $(cat "$T/$CASE/eng.out")"
  out=$(loop testmap build 2>&1); [ $? = 2 ] && [[ $out == *'keeps itself (test/map.json)'* ]] || fail "a build of a map the project keeps was not refused: $out"
}

# Bug it catches: a project whose language has no coverage tool the map knows got a build that could only fail. It
# is told so, and why, and nothing starts.
t_testmapbuildnotool() {
  local out
  setup '[]'
  out=$(loop testmap build 2>&1); [ $? = 2 ] || fail "a build with no coverage tool was not refused: $out"
  [ "$out" = "conveyor: no test map can be made: its language has no coverage tool the test map knows (Node, Python, Go, Rust or Ruby); a card's tests are found by name; nothing started" ] \
    || fail "the refusal does not say why: $out"
  [ ! -e "$R/.conveyor/test-map.build.json" ] || fail "a refused build left a record"
}

# mapbuild of a Python project of three test files under <test command>, whose stub coverage runs the suite, prints
# <the run's output> (one line a file) with tests/test_bad.py failing, exits 1 as the runner does, and reports
# contexts of all three: the map holds the two that passed, and test_bad.py is not mapped, with why.
pyfailmap() { # <test command> <the run's output>
  setup '[]'
  mkdir -p "$R/src" "$R/tests" && echo x > "$R/pyproject.toml" && for f in src/a.py src/b.py tests/test_a.py tests/test_b.py tests/test_bad.py; do echo x > "$R/$f"; done
  git -C "$R" add -A && git -C "$R" commit -qm python && printf '%s\n' "$2" > "$STUB/py-says" || fail "main's files could not be committed"
  # stub: coverage.py, which runs the suite (one failed test) and reports the contexts each test touched
  cat > "$STUB/coverage" <<'EOF'
#!/usr/bin/env bash
case $1 in
  run) cat "$STUB/py-says"; exit 1 ;;
  json) cat "$STUB/py-json" > "${!#}" ;;
  *) exit 2 ;;
esac
EOF
  echo '{"files": {"src/a.py": {"contexts": {"1": ["tests.test_a.test_a", "tests.test_bad.test_x"]}}, "src/b.py": {"contexts": {"1": ["tests.test_b.test_b"]}}}}' > "$STUB/py-json" \
    && chmod +x "$STUB/coverage" && tune --arg c "$1" '.test.list = "args" | .test.command = $c' || fail "the stub"
  mapeng 'mapbuild "$R"' || fail "mapbuild under '$1' with one failing Python test file failed (its output: $2): $(cat "$T/$CASE/eng.out")"
  mapis '.sources == {"src/a.py": ["tests/test_a.py"], "src/b.py": ["tests/test_b.py"]} and .tests == ["tests/test_a.py", "tests/test_b.py"]
    and ([.notMapped[] | [.file, .why]] == [["tests/test_bad.py", "a test of it failed under coverage"]])' \
    "the map of a suite under '$1' whose tests/test_bad.py fails (its output: $2) does not map the other two and name it not mapped"
}
# Bug it catches (O244): one failing Python test file failed the whole map build, as the suite runs once under
# coverage and pytest exits 1 when any test fails. pytest names the file in its FAILED line. Bug it catches too (E7):
# the whole FAILED line was searched for test files, so a message that names a passing file left that file out too.
t_testmappyfail() {
  pyfailmap 'pytest -q' $'tests/test_a.py .\ntests/test_b.py .\ntests/test_bad.py F\nFAILED tests/test_bad.py::test_x - Failed: tests/test_a.py'
}
# Bug it catches: unittest discover -s tests names a failed test's module from that folder, test_bad, not the file's
# path, so its failure was not matched to tests/test_bad.py and the whole build failed.
t_testmapunitfail() {
  pyfailmap 'python -m unittest discover -s tests' $'..F\nFAIL: test_x (test_bad.BadTests.test_x)\nFAILED (failures=1)'
}
# Bug it catches: a failed subtest's line ends with its message and parameters in brackets of their own,
# `(test_bad.BadTests.test_x) [m] (x=1)`; the last brackets were read as the module, x=1 named no file, and the whole
# build failed.
t_testmapsubfail() {
  pyfailmap 'python -m unittest discover -s tests' $'..F\nFAIL: test_x (test_bad.BadTests.test_x) [m (1)] (x=1)\nFAILED (failures=1)'
}

# A commit on main after the map: <shell> run in $R, then every change committed (the pack folder is ignored).
tmucommit() { # <shell>
  (cd "$R" && eval "$1") && git -C "$R" add -A && git -C "$R" commit -qm change || fail "the change could not be committed: $1"
}
# nodemain's map (nodemap) on its commit, kept in $STUB/map.was; each test file runs through $STUB/file.sh, which
# writes its path to $STUB/ran.
tmumap() {
  nodemain; nodemap; cp "$R/.conveyor/test-map.json" "$STUB/map.was" || fail "the map could not be kept"
  printf '%s\n' 'echo "$*" >> "$STUB/ran"' 'exec node --test "$@"' > "$STUB/file.sh" && tune '.test.fileCommand = "bash \"$STUB/file.sh\""' || fail "the file command"
}

# Bug it catches: a map behind main could only be built whole again, every test file run under coverage. After a
# commit that changes src/a.js, `testmap update` runs only test/a.test.js, the one test file the map lists for it; the
# other pairs stay as they were, commit is HEAD, built the old commit, seconds the build's, updated.ran 1. It runs as
# a build by hand does: in the background, holding the test slot and test-map.lock while its test file runs (a second
# build beside it would write the map twice), its record's kind update.
t_testmapupdate() {
  local out was
  tmbsetup 'echo "$*" >> "$STUB/ran"; for l in "$STUB/../slots/1" "$R/.conveyor/test-map.lock"; do if flock -n "$l" true; then echo free; else echo held; fi; done > "$STUB/held"'
  nodemap; was=$(git -C "$R" rev-parse HEAD)
  tmucommit "echo \"module.exports = () => 'a2';\" > src/a.js"
  out=$(loop testmap update 2>&1) && [ "$out" = 'conveyor: the test map is being updated with V8 coverage' ] || fail "the update did not start: $out"
  # The update runs in the background on the test slot, as the command starts it: only its record says it ended.
  wait_until '[ "$(tmbrec .state)" = made ]' "cat '$R/.conveyor/test-map.build.json'" || fail "the update did not end made"
  [ "$(cat "$STUB/ran")" = test/a.test.js ] || fail "the update did not run test/a.test.js alone: $(cat "$STUB/ran")"
  [ "$(tr '\n' ' ' < "$STUB/held")" = 'held held ' ] || fail "the update did not hold the test slot and test-map.lock (slot, lock) while it ran: $(cat "$STUB/held")"
  [ "$(tmbrec .kind)" = update ] || fail "the record does not say update: $(cat "$R/.conveyor/test-map.build.json")"
  jq -e --arg h "$(git -C "$R" rev-parse HEAD)" --arg w "$was" '.commit == $h and .built == $w and .seconds == 1 and .updated.ran == 1
    and .made != "2026-11-16T00:00:00Z" and .tests == ["test/a.test.js", "test/b.test.js", "test/c.test.js"]
    and .sources == {"src/a.js": ["test/a.test.js"], "src/b.js": ["test/b.test.js"], "src/util.js": ["test/a.test.js", "test/b.test.js", "test/c.test.js"]}' \
    "$R/.conveyor/test-map.json" > /dev/null || fail "the update did not bring the map to HEAD with only test/a.test.js run again: $(cat "$R/.conveyor/test-map.json")"
  tmbfree || fail "the update kept the test slot after it ended"
}

# Bug it catches: a test file the commit adds was never mapped, and one it deletes or renames stayed in the map, so a
# card ran a file that is gone. The update runs the added and the renamed-to files, and the deleted and renamed-from
# files leave tests and every sources list. Bug it catches too: updated.ran counted an added Claude Code mod test
# (test/mod.test.tsx), which is left out before its run starts, as run.
t_testmapupdatefiles() {
  tmumap
  printf '%s\n' "import { test } from 'claude-code/testing';" "test('mod', () => {});" > "$STUB/mod.tsx" || fail "the mod test"
  tmucommit "git mv test/a.test.js test/aa.test.js && git rm -q test/c.test.js && cp \"\$STUB/mod.tsx\" test/mod.test.tsx \
    && printf \"const t = require('node:test'); const f = require('../src/b.js');\nt('d', () => f());\n\" > test/d.test.js"
  mapeng 'mapbuild "$R" update' || fail "the update failed: $(cat "$T/$CASE/eng.out")"
  [ "$(sort "$STUB/ran" | tr '\n' ' ')" = 'test/aa.test.js test/d.test.js ' ] || fail "the update did not run the added and renamed-to files alone: $(cat "$STUB/ran")"
  mapis '.updated.ran == 2 and .tests == ["test/aa.test.js", "test/b.test.js", "test/d.test.js"] and ([.notMapped[].file] == ["test/mod.test.tsx"])
    and .sources == {"src/a.js": ["test/aa.test.js"], "src/b.js": ["test/b.test.js", "test/d.test.js"], "src/util.js": ["test/aa.test.js", "test/b.test.js"]}' \
    "the update did not map the added test file, drop the deleted and renamed-from ones, and count only the files it ran"
}

# Bug it catches: the update wrote the head of main as it ended, so a change that landed while its coverage ran was
# marked covered unseen, and the next update never ran the test file it changed. The map takes the commit the run
# started on. The other writer is the landing on main: here test/a.test.js's run commits on main a change that makes
# test/b.test.js read src/a.js, at the weak point (after the diff is read, before the map is written).
# Bug it catches too: the update then wrote its run's coverage under the commit it started on, though its test files
# ran in the live checkout, after the landing: a landing that changed a test file's imports, and was reverted after,
# left that coverage in the map with an empty diff, so the test file never ran again. Now the update fails, saying
# main moved, and keeps the map; the next one runs both test files from the map's commit.
t_testmapupdatemoved() {
  local h
  tmumap
  printf "const t = require('node:test'); const f = require('../src/a.js');\nt('b', () => f());\n" > "$STUB/b.new" \
    && printf '%s\n' 'echo "$*" >> "$STUB/ran"' \
      '[ "$1" != test/a.test.js ] || [ -e "$STUB/landed" ] || { touch "$STUB/landed" && cp "$STUB/b.new" test/b.test.js && git add -A && git commit -qm landed; } > /dev/null 2>&1' \
      'exec node --test "$@"' > "$STUB/file.sh" || fail "the file command"
  tmucommit "echo \"module.exports = () => 'a2';\" > src/a.js"; h=$(git -C "$R" rev-parse HEAD)
  mapeng 'mapbuild "$R" update; echo "rc=$?"'
  [ "$(git -C "$R" rev-parse HEAD)" != "$h" ] || fail "the change did not land on main while the update ran"
  grep -qx 'rc=1' "$T/$CASE/eng.out" && grep -qF "main moved on from $h while its test files ran" "$T/$CASE/eng.out" \
    || fail "an update (mapbuild \$R update) during whose run a commit landed on main did not fail, saying main moved: $(cat "$T/$CASE/eng.out")"
  cmp -s "$STUB/map.was" "$R/.conveyor/test-map.json" || fail "an update during whose run a commit landed changed the map: $(cat "$R/.conveyor/test-map.json")"
  : > "$STUB/ran"; mapeng 'mapbuild "$R" update' || fail "the second update failed: $(cat "$T/$CASE/eng.out")"
  [ "$(sort "$STUB/ran" | tr '\n' ' ')" = 'test/a.test.js test/b.test.js ' ] || fail "the second update did not run the test file src/a.js changed and the one the landed change made: $(cat "$STUB/ran")"
  mapis "$(printf '.commit == "%s" and .sources["src/a.js"] == ["test/a.test.js", "test/b.test.js"]' "$(git -C "$R" rev-parse HEAD)")" \
    "the second update did not write the head of main with the landed change's pair (test/b.test.js reads src/a.js)"
}

# Bug it catches: an update whose run failed wrote a map without the failed file's pairs, or removed the map. The map
# stays as it was, and the run's files are kept in test-map.failed as a failed build's are.
t_testmapupdatefail() {
  tmumap
  tmucommit "echo \"module.exports = () => { throw new Error('a broke'); };\" > src/a.js"
  mapeng 'mapbuild "$R" update; echo "rc=$?"; mapkeptpath'
  grep -qx 'rc=1' "$T/$CASE/eng.out" && grep -q '^conveyor: the test map is not updated, and the map there is kept: ' "$T/$CASE/eng.out" \
    || fail "a failed update did not fail, saying the map is kept: $(cat "$T/$CASE/eng.out")"
  cmp -s "$STUB/map.was" "$R/.conveyor/test-map.json" || fail "a failed update changed the map: $(cat "$R/.conveyor/test-map.json")"
  [ -s "$(tail -n 1 "$T/$CASE/eng.out")/err" ] || fail "a failed update did not keep its files in test-map.failed: $(cat "$T/$CASE/eng.out")"
}

# Bug it catches: an update of a map the project keeps itself, or of a map that is off, ran anyway. It is refused,
# saying so, and starts nothing.
t_testmapupdateoff() {
  nodemain; tune '.test.map = "test/map.json"'
  mapeng 'mapask update'; [ $? = 2 ] && grep -q 'keeps itself (test/map.json): Conveyor does not make or update it; nothing started' "$T/$CASE/eng.out" \
    || fail "an update of a map the project keeps was not refused: $(cat "$T/$CASE/eng.out")"
  tune '.test.map = "off"'
  mapeng 'mapask update'; [ $? = 2 ] && grep -q '^conveyor: the test map is off' "$T/$CASE/eng.out" || fail "an update with the map off was not refused: $(cat "$T/$CASE/eng.out")"
  [ ! -e "$R/.conveyor/test-map.build.json" ] || fail "a refused update left a record"
}

# Bug it catches: a change to package.json alone (no source file coverage tracks) ran the suite again or built the
# map whole. It runs no test file, writes ran 0 on HEAD in this process and starts no runner. A change of the pack's
# test.command does build the map whole, and the output says why.
t_testmapupdatepkg() {
  tmumap
  tmucommit 'echo "{\"name\": \"fixture\", \"version\": \"2.0.0\"}" > package.json'
  mapeng 'mapask update' && grep -q 'ran 0 test files again' "$T/$CASE/eng.out" || fail "the update did not end with ran 0: $(cat "$T/$CASE/eng.out")"
  [ ! -e "$STUB/ran" ] || fail "a change to package.json alone ran test files again: $(cat "$STUB/ran")"
  [ ! -e "$R/.conveyor/test-map.build.json" ] || fail "an update with nothing to run started a runner on a test slot"
  jq -e --arg h "$(git -C "$R" rev-parse HEAD)" --slurpfile w "$STUB/map.was" '.commit == $h and .updated.ran == 0 and .sources == $w[0].sources and .tests == $w[0].tests' \
    "$R/.conveyor/test-map.json" > /dev/null || fail "the update did not write ran 0 on HEAD with the rows kept: $(cat "$R/.conveyor/test-map.json")"
  tune '.test.command = "npm test"'
  # stub: the runner, which would build the whole map on a test slot: it says which kind it was given and ends made
  mapeng 'maprunbuild() { echo "$2" > "$STUB/kind"; maprec -n "{state: \"made\"}"; }; mapask update' \
    || fail "the update under another test command failed: $(cat "$T/$CASE/eng.out")"
  grep -q '^conveyor: the test map is built whole, not updated, as it was made under another test command (bash "\$STUB/list-cmd")$' "$T/$CASE/eng.out" \
    && [ "$(cat "$STUB/kind")" = build ] || fail "a change of test.command did not build the map whole, saying why: $(cat "$T/$CASE/eng.out")"
}

# Bug it catches: an update with HEAD on the map's commit (no file changed) took a test slot and ran test files. It
# runs none and writes ran 0.
t_testmapupdatenone() {
  tmumap
  mapeng 'mapask update' || fail "the update failed: $(cat "$T/$CASE/eng.out")"
  [ ! -e "$STUB/ran" ] && [ ! -e "$R/.conveyor/test-map.build.json" ] || fail "an update with no file changed ran test files or started a runner"
  mapis '.updated.ran == 0' "an update with no file changed did not write ran 0"
  # Bug it catches: the Tests page's part (mapboard()) left out updated, so the Board could not say Last update ran 0
  # for an update that writes no build record.
  mapeng 'mapboard "$R"' && jq -e '.updated.ran == 0 and (.updated.at | type) == "string" and .build == null' "$T/$CASE/eng.out" > /dev/null \
    || fail "the Test map part does not carry the map's updated: $(cat "$T/$CASE/eng.out")"
}

# Bug it catches: a failed run that kept the made map showed only Build, as the Test map part (mapboard()) gave no age
# for the kept map behind main, though testmap update can bring it to HEAD. With no map kept, it gives no age.
t_testmapfailedkept() {
  tmumap
  tmucommit 'echo "// changed" >> src/a.js'
  mapeng 'mapend "a test failed under coverage"; mapboard "$R"' && jq -e '.state == "failed" and .age == 1' "$T/$CASE/eng.out" > /dev/null \
    || fail "the failed part does not give the kept map's age: $(cat "$T/$CASE/eng.out")"
  rm -f "$R/.conveyor/test-map.json"
  mapeng 'mapboard "$R"' && jq -e '.state == "failed" and (has("age") | not)' "$T/$CASE/eng.out" > /dev/null \
    || fail "the failed part with no map kept gives an age: $(cat "$T/$CASE/eng.out")"
}

# Bug it catches: a line of git diff of a kind the update does not read (a copy, C75) was taken as no change, and the
# rows of its files stayed old. The update fails, naming the line, and the map stays as it was.
t_testmapupdateodd() {
  tmumap
  # stub: git diff, which gives a copy line that diff -M never gives
  mapeng 'git() { if [ "${5:-}" = diff ]; then printf "C75\0src/a.js\0src/z.js\0"; else command git "$@"; fi; }; mapbuild "$R" update' \
    && fail "an update over a diff line it does not know did not fail"
  grep -q 'the line "C75 src/a.js" of git diff --name-status [0-9a-f]*\.\.[0-9a-f]\{40\} is of a kind the update does not know' "$T/$CASE/eng.out" \
    || fail "the failure does not name the line: $(cat "$T/$CASE/eng.out")"
  cmp -s "$STUB/map.was" "$R/.conveyor/test-map.json" || fail "a failed update changed the map"
}

# Bug it catches: an update of a map its diff cannot bring forward (none, a commit not in the history, another
# language) wrote rows a card then trusted. Each must be built whole, and mapwhole() says why; a map on HEAD need not.
t_testmapwhole() {
  nodemain
  mapeng 'mapwhole "$R"' && grep -qx 'there is no map' "$T/$CASE/eng.out" || fail "no map was not a whole build: $(cat "$T/$CASE/eng.out")"
  nodemap; mapeng 'mapwhole "$R"' && fail "a map on HEAD was taken for one to build whole: $(cat "$T/$CASE/eng.out")"
  jq '.commit = "0000000000000000000000000000000000000000"' "$R/.conveyor/test-map.json" > "$STUB/m" && mv "$STUB/m" "$R/.conveyor/test-map.json" || fail "the map"
  mapeng 'mapwhole "$R"' && grep -qx 'its commit (0\{40\}) is not in the history' "$T/$CASE/eng.out" || fail "a commit not in the history was not a whole build: $(cat "$T/$CASE/eng.out")"
  nodemap; jq '.language = "python"' "$R/.conveyor/test-map.json" > "$STUB/m" && mv "$STUB/m" "$R/.conveyor/test-map.json" || fail "the map"
  mapeng 'mapwhole "$R"' && grep -qx "it was made for python, and the project's language is now node" "$T/$CASE/eng.out" \
    || fail "another language was not a whole build: $(cat "$T/$CASE/eng.out")"
}

# Bug it catches: a Python update mapped every test file in the suite's coverage, not only those it runs again, and
# failed when a failure line named only a test file it does not run again. After a commit that changes src/b.py, it
# maps tests/test_b.py alone (whose coverage now names test_a too), and test_bad.py stays not mapped, once.
t_testmappyupdate() {
  pyfailmap 'pytest -q' $'tests/test_a.py .\ntests/test_b.py .\ntests/test_bad.py F\nFAILED tests/test_bad.py::test_x - Failed'
  echo '{"files": {"src/a.py": {"contexts": {"1": ["tests.test_a.test_a"]}}, "src/b.py": {"contexts": {"1": ["tests.test_b.test_b", "tests.test_a.test_a"]}}}}' > "$STUB/py-json" \
    || fail "the coverage report"
  tmucommit 'echo y > src/b.py'
  mapeng 'mapbuild "$R" update' || fail "the Python update failed: $(cat "$T/$CASE/eng.out")"
  mapis '.updated.ran == 1 and .sources == {"src/a.py": ["tests/test_a.py"], "src/b.py": ["tests/test_b.py"]}
    and ([.notMapped[].file] == ["tests/test_bad.py"])' "the Python update did not map tests/test_b.py alone"
}

# Bug it catches: Go measures a package's coverage of its test files together, but the update ran and mapped a test
# file alone. A test file added to calc, which calls other/other.go, gave that pair to it alone, not to calc_test.go
# beside it, as a whole build does; and its delete left calc_test.go's pair to other.go stale. The update runs again
# each test file of a package that holds one to run again, or one deleted, and no other package.
t_testmapupdatego() {
  setup '[]'; tune 'del(.test.fileCommand)'; git -C "$R" rm -q a.test.sh || fail "the fixture's a.test.sh"
  mkdir -p "$R/calc" "$R/util" "$R/other" && for f in go.mod calc/calc.go calc/calc_test.go util/util.go util/util_test.go other/other.go; do echo x > "$R/$f"; done
  git -C "$R" add -A && git -C "$R" commit -qm go || fail "main's files could not be committed"
  # stub: go, whose calc package covers other/other.go while calc/more_test.go is there, as that file calls it
  printf '%s\n' '#!/usr/bin/env bash' 'case "$1 $2" in' '  "list -m") echo example.com/m ;;' \
    '  "test -count=1") echo "$5" >> "$STUB/gopk"; f=${4#-coverprofile=}' \
    '    case $5 in ./calc) { echo "mode: set"; echo "example.com/m/calc/calc.go:1.1,2.2 1 1"; [ ! -e calc/more_test.go ] || echo "example.com/m/other/other.go:1.1,2.2 1 1"; } > "$f" ;;' \
    '      ./util) printf "mode: set\nexample.com/m/util/util.go:1.1,2.2 1 1\n" > "$f" ;; *) exit 4 ;; esac ;;' \
    '  *) exit 2 ;;' 'esac' > "$STUB/go" && chmod +x "$STUB/go" || fail "the stub go"
  jq -n --arg c "$(git -C "$R" rev-parse HEAD)" --arg cmd "$(jq -r .test.command "$R/.conveyor/project.json")" '{commit: $c, command: $cmd,
    language: "go", made: "2026-11-16T00:00:00Z", seconds: 1, tests: ["calc/calc_test.go", "util/util_test.go"],
    sources: {"calc/calc.go": ["calc/calc_test.go"], "util/util.go": ["util/util_test.go"]}}' > "$R/.conveyor/test-map.json" || fail "the map"
  tmucommit 'echo x > calc/more_test.go'
  mapeng 'mapbuild "$R" update' || fail "the Go update that adds a test file failed: $(cat "$T/$CASE/eng.out")"
  [ "$(cat "$STUB/gopk")" = ./calc ] || fail "the update did not run the calc package alone: $(cat "$STUB/gopk")"
  mapis '.updated.ran == 2 and .sources == {"calc/calc.go": ["calc/calc_test.go", "calc/more_test.go"], "other/other.go": ["calc/calc_test.go", "calc/more_test.go"],
    "util/util.go": ["util/util_test.go"]}' "the update did not map the calc package's test files together"
  : > "$STUB/gopk"; tmucommit 'git rm -q calc/more_test.go'
  mapeng 'mapbuild "$R" update' || fail "the Go update that deletes a test file failed: $(cat "$T/$CASE/eng.out")"
  [ "$(cat "$STUB/gopk")" = ./calc ] || fail "the update after the delete did not run the calc package alone: $(cat "$STUB/gopk")"
  mapis '.updated.ran == 1 and .tests == ["calc/calc_test.go", "util/util_test.go"]
    and .sources == {"calc/calc.go": ["calc/calc_test.go"], "util/util.go": ["util/util_test.go"]}' "the delete left calc_test.go's pair to other/other.go stale"
}

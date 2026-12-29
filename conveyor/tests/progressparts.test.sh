#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Engine cases: how setup's case progress (progresswire(), lib/setup.sh) reads the pack's test.fileCommand:
# progressparts() cuts the text into parts, progresslead() takes off what comes before the command a part runs. Each
# case calls progresswire(), as setup does, in the engine's shell (fx_in): no whole setup run is needed to wire one
# command. Its pin is this checkout's code (pinreads() reads the pack with it), in a versions folder of the case.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Reporter timings used to replace a file's traceback and a nested TAP case's assertion with synthetic failures.
t_reporterfaildetails() {
  setup '[]'
  fx_wt ':' a.test.js 'throw Error()' b.test.js 'assert.equal(1, 2)'
  (cd "$SRC/tools/reporters" && CONVEYOR_TEST_LOG="$FXWT.testlog" node --input-type=module -e '
    import Jest from "./jest.cjs";
    import report from "./node-test.mjs";
    new Jest().onTestCaseResult({path: "a.test.js"}, {title: "broken", status: "failed", duration: 3});
    const file = "b.test.js";
    const events = [
      {type: "test:start", data: {file, name: "outer", nesting: 0}},
      {type: "test:fail", data: {file, name: "inner", nesting: 1, details: {duration_ms: 2}}},
    ];
    for await (const line of report(events)) process.stdout.write(line);
  ') || fail "reporters could not write the failed cases"
  [ "$(jq -sr 'map(.case) | sort | join(",")' "$FXWT.testlog"/results/*)" = 'broken,outer > inner' ] ||
    fail "missing failed reporter records"
  printf '%s\n' '== a.test.js' '-- FAIL a.test.js' '== b.test.js' '-- FAIL b.test.js' > "$FXWT.testlog/files"
  printf '%s\n' '== a.test.js' 'Error: broken' "    at $FXWT/a.test.js:1:2" '== b.test.js' \
    'not ok 1 - inner' '  ---' '  expected: 2' '  actual: 1' "    at $FXWT/b.test.js:1:3" '  ...' > "$FXWT.test"
  fx_in 'testfails "$FXWT.test" 1'
  [ "$RC" = 0 ] && jq -e '
    any(.files[]; .file == "a.test.js" and .cases == [] and (.at | startswith("a.test.js:1")) and (.output | contains("Error: broken"))) and
    any(.files[]; .file == "b.test.js" and (.cases | length) == 1 and
      (.cases[0] | .name == "inner" and .expected == "2" and .actual == "1" and (.line | contains("at b.test.js:1"))))
  ' "$T/$CASE/run.out" >/dev/null || fail "reporter timings displaced failure details: $(cat "$T/$CASE/run.out")"
}

# progresswire() on the pack's test.fileCommand <command>, with the pin p (a link to this checkout's code). -fn: a second
# call in one case replaces the link, not adds one inside the checkout through it.
progressrun() { # <command>
  tune --arg c "$1" '.test.fileCommand = $c'
  # shellcheck disable=SC2016 # expanded in the engine's shell (fx_in)
  fx_in '. "$HERE/lib/setup.sh" || exit 9; VERSIONS='"$T/$CASE"'/versions; mkdir -p "$VERSIONS/p" && ln -sfn "$HERE" "$VERSIONS/p/conveyor" || exit 9
    progresswire p yes'
}
# Bug it catches: progresslead() read env's NAME=value words itself, cut at the first space, so a quoted value with a
# space left `y" node --test`, and setup did not see that the command runs node:test: it gave it no reporter.
t_progressenvquote() {
  setup '[]'
  progressrun 'env -u X A="x y" node --test'
  [ "$RC" = 0 ] && [ -f "$R/.conveyor/reporters/node-test.mjs" ] \
    && jq -e '.test.fileCommand | startswith("NODE_OPTIONS=") and endswith(" env -u X A=\"x y\" node --test")' "$R/.conveyor/project.json" >/dev/null \
    || fail "setup did not wire node's reporter into env -u X A=\"x y\" node --test (exit $RC): $(cat "$T/$CASE/run.out")"
}
# Bug it catches: progressparts() had its own splitter, which cut `2>&1` at its `&` and a `$'...'` quote at the `;` in
# it, so `jest'` was read as a part that runs jest, and setup copied the jest reporter and told the owner to wire it.
# It now cuts as split_search_segments() does: the command runs no runner. Then a command whose cut after `2>&1 |`
# gives the part `jest` must be read as running jest: a reading of the command as one part (which starts with echo)
# finds no runner there.
t_progresspartsquote() {
  setup '[]'
  # shellcheck disable=SC2016 # the shell text progresswire reads, not run
  progressrun 'echo $'\''a\'\'';jest'\'' 2>&1 | cat'
  [ "$RC" = 0 ] && [ ! -e "$R/.conveyor/reporters/jest.cjs" ] && grep -q 'runs no runner Conveyor has a reporter for' "$T/$CASE/run.out" \
    || fail "setup read a runner in a quoted jest (exit $RC): $(cat "$T/$CASE/run.out")"
  # shellcheck disable=SC2016 # the shell text progresswire reads, not run
  progressrun 'echo $'\''a;b'\'' 2>&1 | jest'
  [ "$RC" = 0 ] && [ -f "$R/.conveyor/reporters/jest.cjs" ] \
    || fail "setup did not read jest in the part after 2>&1 | of echo \$'a;b' 2>&1 | jest (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (#4508): testfails() dropped the indented error message printed after a failed Node spec case,
# leaving only `✖ <name> (0.9ms) (at <file>:51: <code>)` with no error text for Release rows to display.
t_nodemsgfail() {
  setup '[]'
  fx_wt ':' n.test.mjs $'const board = {};\nboard.querySelectorAll();\n'
  mkdir -p "$FXWT.testlog"
  printf '%s\n' '== n.test.mjs' '-- FAIL n.test.mjs' > "$FXWT.testlog/files"
  printf '%s\n' '== n.test.mjs' \
    '✖ type error (0.7ms)' \
    '✖ no message (0.2ms)' \
    'ℹ tests 2' \
    'ℹ fail 2' \
    '✖ failing tests:' \
    '' \
    "test at n.test.mjs:1:1" \
    '✖ type error (0.7ms)' \
    '  TypeError [Error]: board.querySelectorAll is not a function' \
    "      at TestContext.<anonymous> (file://$FXWT/n.test.mjs:2:7)" \
    "test at n.test.mjs:3:1" \
    '✖ no message (0.2ms)' \
    "      at TestContext.<anonymous> (file://$FXWT/n.test.mjs:2:7)" \
    '-- FAIL n.test.mjs' > "$FXWT.test"
  fx_in 'testfails "$FXWT.test" 1'
  [ "$RC" = 0 ] && jq -e '
    (.files[] | select(.file == "n.test.mjs") | .cases) as $cs
    | ($cs[] | select(.name == "type error") | .line | contains("TypeError [Error]: board.querySelectorAll is not a function") and contains("at n.test.mjs:2"))
    and ($cs[] | select(.name == "no message") | .line | (contains("ℹ") | not) and (contains("at n.test.mjs:2")))
  ' "$T/$CASE/run.out" >/dev/null || fail "testfails dropped Node error message or leaked non-message line: $(cat "$T/$CASE/run.out")"
  # Bug it catches (F1): failcase() repeated the timed Node failure pattern instead of calling nodefail.
  fx_in '(NODEMSGJQ='\''def nodefail: empty; def nodemsgs($fs): {};'\''; testfails "$FXWT.test" 1)'
  [ "$RC" = 0 ] && jq -e '(.files[] | select(.file == "n.test.mjs") | .cases) == []' "$T/$CASE/run.out" >/dev/null \
    || fail "testfails parsed timed Node failure without nodefail (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Bug it catches (F2 follow-up of #4508): testfails() joins a Node spec failure's indented error line onto .line,
# so caselines() in bugcase.sh failed to match the separated summary/detail lines and bugcases() rejected the proof.
t_nodemsgbugcase() {
  setup '[]'
  local long="long $(printf 'x%.0s' $(seq 1 205))"
  fx_wt ':' n.test.mjs $'const board = {};\nboard.querySelectorAll();\n'
  mkdir -p "$FXWT.testlog"
  printf '%s\n' '== n.test.mjs' '-- FAIL n.test.mjs' > "$FXWT.testlog/files"
  printf '%s\n' '== n.test.mjs' \
    '✖ type error (0.7ms)' \
    '✖ other error (0.2ms)' \
    "✖ $long (0.5ms)" \
    'ℹ tests 3' \
    'ℹ fail 3' \
    '✖ failing tests:' \
    '' \
    'test at n.test.mjs:1:1' \
    '✖ type error (0.7ms)' \
    '  TypeError [Error]: board.querySelectorAll is not a function' \
    "      at TestContext.<anonymous> (file://$FXWT/n.test.mjs:2:7)" \
    'test at n.test.mjs:3:1' \
    '✖ other error (0.2ms)' \
    '  AssertionError: wrong value' \
    "      at TestContext.<anonymous> (file://$FXWT/n.test.mjs:2:7)" \
    'test at n.test.mjs:4:1' \
    "✖ $long (0.5ms)" \
    '  TypeError [Error]: cut line error matches' \
    "      at TestContext.<anonymous> (file://$FXWT/n.test.mjs:2:7)" \
    'test at n.test.mjs:5:1' \
    '✖ frame only (0.1ms)' \
    "      at frameOnlyFn (file://$FXWT/n.test.mjs:2:7)" \
    '-- FAIL n.test.mjs' > "$FXWT.test"
  fx_in 'bugcases "$FXWT" 1 "{\"body\":\"Bug error: board.querySelectorAll is not a function\"}" n.test.mjs'
  [ "$RC" = 0 ] && jq -e '[.[].case] == ["type error"]' "$T/$CASE/run.out" >/dev/null \
    || fail "bugcases missed the Node spec failure matching Bug error (exit $RC): $(cat "$T/$CASE/run.out")"
  fx_in 'bugcases "$FXWT" 1 "{\"body\":\"Bug error: cut line error matches\"}" n.test.mjs'
  [ "$RC" = 0 ] && jq -e --arg l "$long" '[.[].case] == [$l]' "$T/$CASE/run.out" >/dev/null \
    || fail "bugcases missed the cut Node spec failure matching Bug error (exit $RC): $(cat "$T/$CASE/run.out")"
  # Bug it catches: if nodemsgline() accepts a stack frame as a message, both testfails() and caselines() append
  # frameOnlyFn and bugcases() still returns "frame only"; check testfails() keeps the frame out of .line.
  fx_in 'testfails "$FXWT.test" 1'
  [ "$RC" = 0 ] && jq -e '(.files[] | select(.file == "n.test.mjs") | .cases[] | select(.name == "frame only") | .line) | (contains("frameOnlyFn") | not) and contains("at n.test.mjs:2")' "$T/$CASE/run.out" >/dev/null \
    || fail "testfails saved the stack frame as the error message for frame only (exit $RC): $(cat "$T/$CASE/run.out")"
  fx_in 'bugcases "$FXWT" 1 "{\"body\":\"Bug error: frameOnlyFn\"}" n.test.mjs'
  [ "$RC" = 0 ] && jq -e '[.[].case] == ["frame only"]' "$T/$CASE/run.out" >/dev/null \
    || fail "bugcases misparsed the stack frame under frame only (exit $RC): $(cat "$T/$CASE/run.out")"
  # Bug it catches (F1): caselines() duplicated nodemsgs() message selection and trimming instead of calling nodemsgs().
  fx_in '(NODEMSGJQ="${NODEMSGJQ/def nodemsgs/def _nodemsgs}"'\'' def nodemsgs($fs): _nodemsgs($fs) | map_values("from-nodemsgs");'\''; bugcases "$FXWT" 1 "{\"body\":\"Bug error: board.querySelectorAll is not a function\"}" n.test.mjs)'
  [ "$RC" = 0 ] && jq -e '[.[].case] == ["type error"]' "$T/$CASE/run.out" >/dev/null \
    || fail "bugcases bypassed nodemsgs() on the Node spec fixture (exit $RC): $(cat "$T/$CASE/run.out")"
}

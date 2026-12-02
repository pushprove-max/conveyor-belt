#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the test reporters setup wires into a project's test command (tools/reporters/, progresswire() in
# lib/setup.sh), each called with a fixture event stream, no runner installed. A card's case bar reads what they leave
# through testprogress() (the `TESTRUN cases=` sum) and testdone() (the marks in cases/ok and cases/failed), so the
# cases read both through those functions.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# rpcheck <what ran> <cases> <done> <failed> <file> <case name>: the run's output ($T/$CASE/w.test) and marks
# ($T/$CASE/w.testlog) read as a card's test step reads them, alone and beside a `files` log of <file> as fileeach()
# writes it: testprogress()'s cases is <cases> both times, testdone() is
# {done, failed}, and an ok mark is named by the sha1 of "<file>\t<case name>". The same run with CONVEYOR_TEST_LOG
# unset (its output $T/$CASE/hand.test) printed no TESTRUN line and wrote no mark.
rpcheck() {
  local w=$T/$CASE/w p d id
  eval "$(for f in testdone testprogress; do sed -n "/^$f() {/,/^}/p" "$SRC/lib/session.sh"; done)"
  p=$(testprogress "$w.test") && d=$(testdone "$w") || fail "$1: testprogress or testdone failed"
  [ "$(jq -r .cases <<<"$p")" = "$2" ] || fail "$1: the TESTRUN cases= sum is not $2: $p; output: $(cat "$w.test")"
  # Bug it catches: a card's run through test.fileCommand has the `files` log that fileeach() writes, and beside a log
  # testprogress() read nothing of the output, so the reporter's count was lost and the Board had no case total.
  printf 'TESTRUN files=1\n== %s\n-- ok %s\n' "$5" "$5" > "$T/$CASE/files"
  p=$(testprogress "$w.test" "$T/$CASE/files") || fail "$1: testprogress with a files log failed"
  [ "$(jq -r .cases <<<"$p")" = "$2" ] || fail "$1: beside a files log, the TESTRUN cases= sum is not $2: $p; output: $(cat "$w.test")"
  [ "$d" = "{\"done\":$3,\"failed\":$4}" ] || fail "$1: the marks are not $3 done, $4 failed: $d; $(find "$w.testlog" -type f | sort)"
  id=$(python3 -c 'import hashlib, sys; print(hashlib.sha1(("%s\t%s" % (sys.argv[1], sys.argv[2])).encode()).hexdigest())' "$5" "$6")
  [ -f "$w.testlog/cases/ok/$id" ] && [ ! -s "$w.testlog/cases/ok/$id" ] || fail "$1: no empty ok mark named by the sha1 of \"$5<tab>$6\": $(find "$w.testlog" -type f | sort)"
  # With no folder, a mark would land in the run's own folder, $T/$CASE/cases.
  ! grep -q TESTRUN "$T/$CASE/hand.test" && [ ! -e "$T/$CASE/cases" ] || fail "$1 with CONVEYOR_TEST_LOG unset printed or wrote something: $(cat "$T/$CASE/hand.test"; find "$T/$CASE/cases" 2>&1)"
}
# rprun <command>...: <command> run in $T/$CASE twice, as a card's run (CONVEYOR_TEST_LOG=$T/$CASE/w.testlog, its
# output in w.test) and as a run by hand (no CONVEYOR_TEST_LOG, its output in hand.test).
rprun() {
  mkdir -p "$T/$CASE/w.testlog" && cd "$T/$CASE" || fail "the case's folder"
  CONVEYOR_TEST_LOG=$T/$CASE/w.testlog "$@" > w.test 2>&1 || fail "the reporter failed on its events: $(cat w.test)"
  env -u CONVEYOR_TEST_LOG "$@" > hand.test 2>&1 || fail "the reporter failed on its events with CONVEYOR_TEST_LOG unset: $(cat hand.test)"
}

# Bugs: node:test cases were counted in batches of queued cases, one line mixing two files' cases and a file counted
# again later, not once for each file; a file's wrapper test, a suite, or a skipped or todo case got a mark or was
# counted; two cases of one name in two suites got one mark between them. The events are those node 24 sends, in its
# order, for a.test.mjs (one; suite x: works, a todo; suite y: works, which fails) and b.test.mjs (four, five), run by
# node --test: a file's cases end (test:complete) before its summary, and their pass and fail events may come after it.
t_reporternode() {
  local A=$T/$CASE/a.test.mjs B=$T/$CASE/b.test.mjs
  mkdir -p "$T/$CASE" && jq -n --arg a "$A" --arg b "$B" '
    def ev($t; $n; $k; $f): {type: "test:\($t)", data: {name: $n, nesting: $k, file: $f}};
    def suite: .data.details.type = "suite";
    [ev("enqueue"; "a.test.mjs"; 0; $a), ev("enqueue"; "b.test.mjs"; 0; $b), ev("enqueue"; "one"; 0; $a), ev("enqueue"; "four"; 0; $b),
     ev("complete"; "one"; 0; $a), ev("start"; "one"; 0; $a), ev("pass"; "one"; 0; $a), ev("enqueue"; "works"; 1; $a),
     ev("complete"; "works"; 1; $a), ev("start"; "x"; 0; $a), ev("start"; "works"; 1; $a), ev("pass"; "works"; 1; $a),
     (ev("complete"; "later"; 1; $a) | .data.todo = true), ev("start"; "later"; 1; $a), (ev("pass"; "later"; 1; $a) | .data.todo = true),
     (ev("complete"; "x"; 0; $a) | suite), {type: "test:plan", data: {nesting: 1, count: 2, file: $a}}, (ev("pass"; "x"; 0; $a) | suite),
     ev("complete"; "four"; 0; $b), ev("complete"; "works"; 1; $a), ev("start"; "y"; 0; $a), ev("start"; "works"; 1; $a),
     ev("fail"; "works"; 1; $a), (ev("complete"; "y"; 0; $a) | suite), (ev("fail"; "y"; 0; $a) | suite), ev("complete"; "five"; 0; $b),
     {type: "test:summary", data: {file: $a}}, ev("complete"; "a.test.mjs"; 0; $a), {type: "test:summary", data: {file: $b}},
     ev("complete"; "b.test.mjs"; 0; $b), ev("start"; "four"; 0; $b), ev("pass"; "four"; 0; $b), ev("start"; "five"; 0; $b),
     ev("pass"; "five"; 0; $b), {type: "test:plan", data: {nesting: 0, count: 5}}, {type: "test:summary", data: {}}]
    | map(if IN(.type; "test:pass", "test:fail", "test:complete") then .data.details.type //= "test" else . end)' > "$T/$CASE/events.json" || fail "the events"
  rprun node --input-type=module -e '
    import { readFileSync } from "node:fs";
    const { default: reporter } = await import(process.argv[1]);
    async function* events() { for (const e of JSON.parse(readFileSync(process.argv[2], "utf8"))) yield e; }
    for await (const s of reporter(events())) process.stdout.write(s);' "$SRC/tools/reporters/node-test.mjs" "$T/$CASE/events.json"
  [ "$(grep '^TESTRUN' "$T/$CASE/w.test" | paste -sd' ' -)" = 'TESTRUN cases=3 TESTRUN cases=2' ] \
    || fail "node:test: the count was not one TESTRUN line for each file, a.test.mjs's 3 then b.test.mjs's 2: $(cat "$T/$CASE/w.test")"
  rpcheck node:test 5 5 1 b.test.mjs five
}

# Bugs: a skipped or todo vitest case was counted or marked; a case a hook failed after it passed was counted as both;
# Vitest 1-2's calls (onCollected, onTaskUpdate) or Vitest 4's (onTestModuleCollected, onTestCaseResult) gave nothing;
# Vitest 3, which makes both, counted a file twice. a.test.ts comes by the old calls (one; grp: two, a skipped one,
# three that fails, hook that passes and then fails), b.test.ts by the new (five; a todo), c.test.ts by both (six).
t_reportervitest() {
  rprun node --input-type=module -e '
    import { resolve } from "node:path";
    const { default: R } = await import(process.argv[1]);
    const r = new R();
    const t = (id, name, mode = "run") => ({ id, name, mode });
    r.onCollected([{ filepath: resolve("a.test.ts"), tasks: [t("1", "one"), { id: "g", name: "grp", tasks: [t("2", "two"), t("3", "off", "skip"), t("4", "three"), t("5", "hook")] }] }]);
    r.onTaskUpdate([["1", { state: "pass" }], ["2", { state: "run" }], ["2", { state: "pass" }], ["3", { state: "skip" }], ["4", { state: "fail" }], ["5", { state: "pass" }]]);
    r.onTaskUpdate([["5", { state: "fail" }]]);
    const mod = (file, cases) => ({ moduleId: resolve(file), children: { allTests: () => cases.map(([fullName, mode, state]) =>
      ({ fullName, options: { mode }, module: { moduleId: resolve(file) }, result: () => ({ state }) })) } });
    const b = mod("b.test.ts", [["five", "run", "passed"], ["later", "todo", "pending"]]);
    r.onTestModuleCollected(b); for (const c of b.children.allTests()) r.onTestCaseResult(c);
    r.onCollected([{ filepath: resolve("c.test.ts"), tasks: [{ id: "h", name: "grp", tasks: [t("9", "six")] }] }]);
    const c = mod("c.test.ts", [["grp > six", "run", "passed"]]);
    r.onTestModuleCollected(c); r.onTaskUpdate([["9", { state: "pass" }]]); for (const x of c.children.allTests()) r.onTestCaseResult(x);' \
    "$SRC/tools/reporters/vitest.mjs"
  rpcheck vitest 6 6 2 c.test.ts 'grp > six'
}

# Bugs: a pending or todo jest case was counted or marked; a file's count was not printed, or its marks not written;
# a case got its mark only when its whole file ended, not as it ended (onTestCaseResult, which Jest calls before
# onTestFileResult). a.test.js comes as Jest 29.6 and later send it: suite a (one, two that fails, a skipped one, a
# todo); b.test.js as an older Jest sends it, at its end only: three.
t_reporterjest() {
  rprun node -e '
    const path = require("node:path"), fs = require("node:fs");
    const R = require(process.argv[1]); const r = new R();
    const c = (ancestorTitles, title, status) => ({ ancestorTitles, title, status });
    const a = { path: path.resolve("a.test.js") }, cs = [c(["a"], "one", "passed"), c(["a"], "two", "failed"), c(["a"], "off", "pending"), c(["a"], "later", "todo")];
    r.onTestCaseResult(a, cs[0]);
    const log = process.env.CONVEYOR_TEST_LOG;
    if (log && !(fs.readdirSync(path.join(log, "cases", "ok")).length === 1)) { console.log("jest: no ok mark for a > one once it ended, before its file ended"); process.exit(3); }
    for (const x of cs.slice(1)) r.onTestCaseResult(a, x);
    r.onTestFileResult(a, { testFilePath: a.path, testResults: cs });
    r.onTestFileResult({ path: path.resolve("b.test.js") }, { testFilePath: path.resolve("b.test.js"), testResults: [c([], "three", "passed")] });' \
    "$SRC/tools/reporters/jest.cjs"
  rpcheck jest 3 3 1 a.test.js 'a > one'
}

# Bugs: a case marked skip was counted; a case skipped at setup, or an expected failure, got a mark; a case whose
# teardown failed after its call passed was marked ok. t/test_a.py: one, two (fails), a skip-marked one, a case whose
# teardown fails; t/test_b.py: three, one skipped at setup, an expected failure.
t_reporterpytest() {
  rprun python3 -c '
import sys, types
sys.path.insert(0, sys.argv[1])
import conveyor_pytest as c
N = types.SimpleNamespace
class Item:
    def __init__(s, nodeid, skip=False):
        s.nodeid, s.skip = nodeid, skip
    def get_closest_marker(s, name):
        return object() if name == "skip" and s.skip else None
class TR:
    def write_line(s, line):
        print(line)
runs = {"t/test_a.py::test_one": "pp", "t/test_a.py::test_two": "pf", "t/test_a.py::test_off": "s", "t/test_a.py::TestX::test_down": "ppf",
        "t/test_b.py::test_three": "pp", "t/test_b.py::test_setupskip": "s", "t/test_b.py::test_xfail": "ps"}
items = [Item(n, n.endswith("test_off")) for n in runs]
c.pytest_collection_finish(N(items=items, config=N(pluginmanager=N(get_plugin=lambda n: TR() if n == "terminalreporter" else None))))
for n, phases in runs.items():
    for when, o in zip(("setup", "call", "teardown"), phases):
        c.pytest_runtest_logreport(N(nodeid=n, when=when, passed=o == "p", failed=o == "f", skipped=o == "s"))
    c.pytest_runtest_logfinish(n, None)' "$SRC/tools/reporters"
  [ "$(grep -c '^TESTRUN cases=3$' "$T/$CASE/w.test")" = 2 ] || fail "pytest: the count was not one TESTRUN cases=3 line for each of the two files: $(cat "$T/$CASE/w.test")"
  rpcheck pytest 6 4 2 t/test_a.py test_one
}

# rpnone <reporter>: the run counted 1 case as it collected and that case ended with no mark, so cases/ is there and
# empty: testrec() (lib/testrun.sh) reads an empty cases/ as no case ran and shows no total.
rpnone() {
  grep -q '^TESTRUN cases=1$' "$T/$CASE/w.test" && [ -d "$T/$CASE/w.testlog/cases" ] && [ -z "$(find "$T/$CASE/w.testlog/cases" -type f)" ] \
    || fail "$1: a run whose 1 counted case skipped at setup did not count it, make cases/, or left a mark: $(cat "$T/$CASE/w.test"; find "$T/$CASE/w.testlog" 2>&1)"
  [ ! -e "$T/$CASE/cases" ] || fail "$1 with CONVEYOR_TEST_LOG unset made a cases folder in the run's own folder"
}
# Bug it catches: pytest counts at collection, and with no case marked it made no cases/, so the Tests bar kept the
# collected count of a run whose only selected case was skipped at setup.
t_reporterpytestnone() {
  rprun python3 -c '
import sys, types
sys.path.insert(0, sys.argv[1])
import conveyor_pytest as c
N = types.SimpleNamespace
n = "t/test_b.py::test_setupskip"
item = N(nodeid=n, get_closest_marker=lambda name: None)
c.pytest_collection_finish(N(items=[item], config=N(pluginmanager=N(get_plugin=lambda x: None))))
c.pytest_runtest_logreport(N(nodeid=n, when="setup", passed=False, failed=False, skipped=True))
c.pytest_runtest_logfinish(n, None)' "$SRC/tools/reporters"
  rpnone pytest
}
# Bug it catches: Vitest counts at collection, and with no case marked it made no cases/, so the Tests bar kept the
# collected count of a run whose only selected case was skipped as it ran.
t_reportervitestnone() {
  rprun node --input-type=module -e '
    import { resolve } from "node:path";
    const { default: R } = await import(process.argv[1]);
    const r = new R();
    r.onCollected([{ filepath: resolve("a.test.ts"), tasks: [{ id: "1", name: "one", mode: "run" }] }]);
    r.onTaskUpdate([["1", { state: "skip" }]]);' "$SRC/tools/reporters/vitest.mjs"
  rpnone vitest
}

# SPDX-License-Identifier: Apache-2.0
"""The snapshot's tests, testMap and testActions made in Python (pylib/snapshot/tests.py, testhist.py, testscan.py,
testproxy.py, testmap.py), against the values the bash snapshot gave on the same state folder and main checkout
(golden_snapshot_tests.py): each field the same JSON text, number for number and key for key (the keys of tests that
suite.py makes too: test_snapshot_suite.py tests them on records of their own; tests.spine, which the bash snapshot never
gave, is held to the golden record's value for no Card Spine, and the Spine class tests it). Run by conveyor/unit/unit.sh when a module named
below changes, or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_tests.py."""
# unit: conveyor/pylib/snapshot/tests.py
# unit: conveyor/pylib/snapshot/testhist.py
# unit: conveyor/pylib/snapshot/testscan.py
# unit: conveyor/pylib/snapshot/testproxy.py
# unit: conveyor/pylib/snapshot/testmap.py
# unit: conveyor/pylib/snapshot/testkeys.py
# unit: conveyor/pylib/snapshot/testsreset.py
# unit: conveyor/pylib/snapshot/teststrim.py
import calendar
import contextlib
import importlib
import io
import json
import os
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
assemble = importlib.import_module("pylib.snapshot.assemble")
procs = importlib.import_module("pylib.snapshot.procs")
tests = importlib.import_module("pylib.snapshot.tests")
testkeys = importlib.import_module("pylib.snapshot.testkeys")
jqv = importlib.import_module("pylib.snapshot.jqv")
snapfix = importlib.import_module("pylib.tests.snapfix")
golden = importlib.import_module("pylib.tests.golden_snapshot_tests")
enc = jqv.enc

NOW = calendar.timegm((2026, 11, 10, 12, 0, 0))
DEAD = 2 ** 22 + 7
# The project's test action limit, set as tunables.testActionTimeout in the full fixture's pack only: not the schema's
# default, so a port that always gives the default is seen; the other cases leave it unset, so a port that gives null
# in place of the default is seen.
TALIMIT = 1234
PACK = {"owner": {"name": "Dana"}, "remote": "origin", "defaultBranch": "main", "productPaths": ["src/"], "linkFromMain": [],
        "labels": {"built": "built", "followup": "follow-up", "type": "bug", "priorities": ["P0", "P1", "P2"], "areaPrefix": "area:",
                   "nonProductAreas": []},
        "test": {"command": "bash run-tests.sh", "files": {"t/a.test.sh": {"slowOnPurpose": "it builds"}, "t/whole.test.sh": {"wholeOnly": True}},
                 "slower": {"share": 0.25, "runs": 1, "minRuns": 2}},
        "push": {"env": {}}, "models": {}}
# Main's test files: shell cases (one in a heredoc, which is no case), a proxy line that runs another test file with
# its comment, a poll, JavaScript hollow cases and a skip, a shell file that does not load, a skipped Python file, a
# doc that the patterns leave out, and a file only a runner's whole run names.
FILES = {
    "t/a.test.sh": "# the cases\nt_one() {\n  bash t/b.test.mjs   # runs it on purpose\n  wait_until ready\n}\nt_two() { true; }\n"
                   "cat <<EOF\nt_fake() {\nEOF\n",
    "t/b.test.mjs": "import test from 'node:test';\ntest('hollow one', () => {\n  const x = 1;\n});\ntest('defined', () => {\n"
                    "  expect(x).toBeDefined();\n});\nit.skip('later', () => {});\ntest(\"good\", () => { assert.equal(1, 1); });\n",
    "t/bad.test.sh": "t_x() {\n  if then\n}\n",
    "t/skip.test.py":"import unittest\n\n\nclass T(unittest.TestCase):\n    @unittest.skip('no')\n    def test_a(self):\n        pass\n",
    "t/notes.test.md": "# notes\n",
    "t/whole.test.sh": "t_w() { true; }\n",
    "run-tests.sh": "bash t/a.test.sh\n",
    "src/a.py": "x = 1\n",
}


KEPT = "maps/map.json"


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)


def jl(*xs):
    return "".join(json.dumps(x, separators=(",", ":")) + "\n" for x in xs)


def line(card, issue, step, t, **kw):
    return {"card": card, "issue": issue, "step": step, "time": f"2026-11-{t}Z", "result": kw.pop("result", "ok"), "sha": kw.pop("sha", ""),
            "reason": kw.pop("reason", ""), "repo": "ex", "tokens": {"claude": 0, "codex": 0}, **kw}


def commit(main, msg, files):
    """The commit of files on main, at a fixed time, so its id and the times read from it are the same on each run."""
    for p, t in files.items():
        write(os.path.join(main, p), t)
    git = ["git", "-C", main, "-c", "user.name=t", "-c", "user.email=t@example.com"]
    at = {"GIT_AUTHOR_DATE": "2026-12-01T00:00:00Z", "GIT_COMMITTER_DATE": "2026-12-01T00:00:00Z"}
    for a in (["add", "-A"], ["commit", "-qm", msg]):
        subprocess.run(git + a, check=True, capture_output=True, env={**os.environ, **at})
    return subprocess.run(git + ["rev-parse", "HEAD"], check=True, capture_output=True, text=True).stdout.strip()


def records(st, s2, s3):
    """The card records, retried lines, ended list and the files the parts read, with each branch's input: a failed
    step and its fix landed changing the file (changedToPass), a failed run again landed with the code only (caught), a
    pass on re-run, a filing deleted and one blocked, a line before the history's start, a carried file, a flaky file
    again, the Board's filings, a judge with waits, a dead running action, a mutation check and the test map."""
    fail = {"files": [{"file": "t/a.test.sh", "cases": [{"line": "not ok 1 - one", "name": "one"}], "output": "boom"}], "of": 3, "timeout": None}
    write(os.path.join(st, "cards.jsonl"), jl(
        line("cO-1", 1, "test", "04T00:00:00", times={"t/a.test.sh": 9}),
        line("cA-4", 4, "picked", "06T00:00:00", title="four"),
        line("cA-4", 4, "test", "06T01:00:00", result="fail", times={"t/a.test.sh": 3.2}, clocks={"t/a.test.sh": 4}, failures=fail,
             verdicts=[{"case": "t/a.test.sh: one", "verdict": "card"}], tail="the tail", wait=5, run=30),
        line("cA-4", 4, "test", "06T02:00:00", result="pass", times={"t/a.test.sh": 3.0, "t/b.test.mjs": 0.5}, wait=2.5, run=10),
        line("cA-4", 4, "test", "06T03:00:00", result="pass", times={"t/b.test.mjs": 0.25}, carried=["t/a.test.sh"]),
        line("cA-4", 4, "landed", "06T04:00:00", sha=s2, product=False, testedits=[{"file": "t/a.test.sh", "read": True, "casesDeleted": 0,
                                                                            "changedExpected": 0, "removedAsserts": 1, "skipsAdded": 0, "timeoutsRaised": 0}]),
        line("cB-5", 5, "test", "07T01:00:00", result="fail", failures={"files": [{"file": "t/b.test.mjs", "cases": []}], "of": 2, "timeout": None},
             rerun={"exit": 1, "failures": {"files": [{"file": "t/b.test.mjs", "cases": [], "output": "first"}], "of": 2,
                                            "timeout": {"file": "t/whole.test.sh", "sec": 60}}, "tail": "rerun tail"}),
        line("cB-5", 5, "landed", "07T02:00:00", sha=s3, product=True),
        line("cC-6", 6, "test", "08T01:00:00", result="pass", rerun={"exit": 1, "failures": {"files": [{"file": "t/a.test.sh", "cases": [{"line": "x", "name": "two"}]}],
                                                                                       "of": 1, "timeout": None}, "tail": "x" * 1600}),
        line("cC-6", 6, "bugproof", "08T02:00:00", speed={"file": "t/old.test.sh", "before": 4, "after": 1, "fix": "deleted", "into": []}),
        line("cC-6", 6, "review", "08T03:00:00", reason="ok\nCOVERED-BY: t/a.test.sh: the same\nmore"),
        line("cC-6", 6, "landed", "08T04:00:00", sha="c" * 40, product=False),
        line("cD-7", 7, "picked", "09T00:00:00", title="seven"),
        line("cD-7", 7, "blocked", "09T01:00:00", result="blocked", reason="build: stuck"),
        # Three failed steps of t/b.test.mjs, each landed with the code only (self-heals list h49888ac090a4). cF-10's
        # one case failed on main too: no catch. cG-11's card case y failed again beside x, which failed in the first
        # run and passed the run again (flaky, in rerun as verdicts() and failline() keep it); cH-12's card case y
        # failed beside x, which failed on main too: each a catch. Bugs caught: a main failure counted as caught, and a
        # flaky or main sibling in the same file hid the card's own catch.
        *(x for c, n, fs, rr, vs in (
            ("cF-10", 10, ["x"], None, [("x", "main")]),
            ("cG-11", 11, ["y"], {"exit": 1, "failures": {"files": [{"file": "t/b.test.mjs", "cases": [{"line": "not ok 1 - x", "name": "x"}]}], "of": 2, "timeout": None},
                                     "tail": "first"},
             [("x", "flaky"), ("y", "card")]),
            ("cH-12", 12, ["x", "y"], None, [("x", "main"), ("y", "card")])) for x in (
            line(c, n, "test", "09T02:00:00", result="fail", failures={"files": [{"file": "t/b.test.mjs", "cases": [{"line": f"not ok - {k}", "name": k} for k in fs]}],
                                                                       "of": 2, "timeout": None},
                 verdicts=[{"case": f"t/b.test.mjs: {k}", "verdict": v} for k, v in vs], **({"rerun": rr} if rr else {})),
            line(c, n, "landed", "09T03:00:00", sha=s3, product=True)))))
    write(os.path.join(st, "retried.jsonl"), jl(line("cR-8", 8, "test", "08T05:00:00", times={"t/b.test.mjs": 0.75})))
    write(os.path.join(st, "archive", "ended.jsonl"), jl(line("cE-9", 9, "test", "07T05:00:00", times={"t/a.test.sh": 2.5}, clocks={"t/a.test.sh": 5})))
    write(os.path.join(st, "control.json"), json.dumps({"testsFrom": "2026-11-05T00:00:00Z", "tests": {"cli": "claude", "model": "claude-opus-5-5",
                                                                                                      "effort": "high"}}))
    write(os.path.join(st, "flaky.json"), json.dumps({"entries": [
        {"case": "t/a.test.sh: one", "time": "2026-11-09T00:00:00Z", "source": "s1", "card": "cA-4"},
        {"case": "t/a.test.sh", "time": "2026-11-10T00:00:00Z", "source": "s2"}, {"case": "t/a.test.sh", "time": "2026-11-01T00:00:00Z"}],
        "filed": [{"case": "t/a.test.sh", "issue": 40, "time": "2026-11-08T00:00:00Z"}]}))
    write(os.path.join(st, "slow.json"), json.dumps({"filed": [{"file": "t/a.test.sh", "issue": 30}]}))
    write(os.path.join(st, "suiteruns.jsonl"), jl({"time": "2026-11-09T00:00:00Z", "wall": 40, "files": {
        "t/a.test.sh": {"cpu": 2.0, "sec": 3, "result": "ok"}, "t/whole.test.sh": {"cpu": 1, "sec": 1.5}}}) + "not json\n")
    write(os.path.join(st, "testrules.json"), json.dumps({"time": "2026-11-09T00:00:00Z", "on": False, "matches": []}))
    write(os.path.join(st, "testrules.jsonl"), jl({"event": "filed", "file": "t/a.test.sh", "issue": 31, "time": "2026-11-08T00:00:00Z"}, {"event": "x"}))
    ta = os.path.join(st, "testactions")
    write(os.path.join(ta, "filed.jsonl"), jl({"event": "filed", "file": "t/old.test.sh", "issue": 6, "time": "2026-11-06T00:00:00Z"},
                                             {"event": "filed", "file": "t/b.test.mjs", "issue": 7, "time": "2026-11-07T00:00:00Z"}))
    write(os.path.join(ta, "cards.json"), json.dumps({"cards": [{"id": "x1", "file": "t/a.test.sh", "time": "2026-11-09T00:00:00Z", "card": None}]}))
    write(os.path.join(ta, "aaaaaaaaaaaa.json"), json.dumps({"id": "aaaaaaaaaaaa", "action": "judge", "state": "done", "file": "t/a.test.sh",
                                                             "start": "2026-11-09T01:00:00Z", "end": "2026-11-09T01:05:00Z", "verdict": "ok",
                                                             "waits": [{"case": "one", "kind": "sleep", "at": 3, "reason": "r"}]}))
    write(os.path.join(ta, "aaaaaaaaaaaa.txt"), "the judge said so\n")
    write(os.path.join(ta, "bbbbbbbbbbbb.json"), json.dumps({"id": "bbbbbbbbbbbb", "action": "run", "state": "running", "pid": DEAD,
                                                             "file": "t/b.test.mjs", "start": "2026-11-10T01:00:00Z"}))
    write(os.path.join(ta, "mutations", "m1.json"), json.dumps({"file": "t/a.test.sh", "at": "2026-11-09T02:00:00Z", "state": "done", "mutants": [1, 2],
                                                                "killed": 1, "survived": [], "sha": s2}))
    write(os.path.join(ta, "mutations", "asked"), "t/b.test.mjs\nt/a.test.sh\n")


def fixture(d, full, kept=False):
    """Main's checkout (its state folder inside it, as the shell finds it with no host file) and the facts the Python
    snapshot is asked with; full: the records and files records() writes and the pack's tunables.testActionTimeout
    (TALIMIT), else the state folder left empty and the tunable unset; kept: the
    pack's test.map names a map the project keeps itself (KEPT), with fields a made map has, which are not read."""
    main = os.path.join(d, "main")
    st = os.path.join(main, "conveyor", "state")
    pack = json.loads(json.dumps(PACK))
    if kept:
        pack["test"]["map"] = KEPT
    if full:
        pack["tunables"] = {"testActionTimeout": TALIMIT}
    write(os.path.join(main, ".conveyor", "project.json"), json.dumps(pack))
    subprocess.run(["git", "init", "-q", "-b", "main", main], check=True, capture_output=True)
    kmap = {KEPT: json.dumps({"sources": {"src/a.py": ["t/a.test.sh"]}, "tests": ["t/a.test.sh"], "made": "2026-11-09T00:00:00Z",
                              "seconds": 4, "notMapped": [{"file": "t/b.test.mjs", "why": "w"}]})} if kept else {}
    s1 = commit(main, "one", {**FILES, **kmap, ".gitignore": "conveyor/\n.conveyor/test-map*\n", "package.json": "{}\n",
                              ".conveyor/test-times.json": json.dumps({"files": {"t/a.test.sh": {"cpu": 1.5, "sec": 2}, "t/gone.test.sh": {"cpu": 1}}})})
    s2 = commit(main, "two", {"t/a.test.sh": FILES["t/a.test.sh"] + "# changed\n"})
    s3 = commit(main, "three", {"src/a.py": "x = 2\n"})
    os.makedirs(st, exist_ok=True)
    os.makedirs(os.path.join(d, "cards"))
    if full:
        records(st, s2, s3)
        write(os.path.join(main, ".conveyor", "test-map.json"), json.dumps({
            "commit": s1, "made": "2026-11-09T00:00:00Z", "seconds": 12, "updated": None, "notMapped": [{"file": "t/x.test.mjs", "why": "w", "more": 1}],
            "sources": {"src/a.py": ["t/a.test.sh"], "src/b.py": ["t/a.test.sh", "t/b.test.mjs"]}, "tests": ["t/a.test.sh", "t/b.test.mjs"]}))
        write(os.path.join(main, ".conveyor", "test-map.build.json"), json.dumps({"pid": DEAD, "start": 1, "end": None, "state": "running", "kind": "build"}))
    return main, st


# The engine's limits the snapshot is asked with (FLAKY_DAYS, lib/flaky.sh; TAMAX, lib/testaction.sh; TADEBUGMAX and
# TADEBUGLIMIT, lib/testdebug.sh).
LIMITS = {"fd": 7, "tam": 3, "tdx": 3, "tdl": 2700}


# Each placeholder of golden_snapshot_tests.py and its value on this machine (snapfix.fill()).
PLACES = {"{x1500}": "x" * 1500, "{linux}": sys.platform.startswith("linux")}
# Free KB that suite.testtmpfs() needs on this fixture: 2 * testpool * testTmpMB * 1024 (testpool=2 from snapfix.snapargs(),
# default testTmpMB=2048 with no host file).
SHM_NEED_KB = 2 * 2 * 2048 * 1024


class Same(unittest.TestCase):
    def test_paired_proof_reaches_snapshot(self):
        """The writer rejected paired timings and the check rejected inconclusive results."""
        schema = importlib.import_module("pylib.schema")
        history = importlib.import_module("pylib.snapshot.testhist")
        base = {"cpu": 5, "wallSec": 8, "caseSec": None}
        sides = {"base": base, "change": dict(base, cpu=4)}
        win = dict(sides, delta=1)
        loss = {"base": sides["change"], "change": base, "delta": -1}
        speed = {"file": "a", "before": 5, "after": 4, "fix": "split", "into": ["b"], "medians": sides}
        rows = [line("c1", 1, "bugproof", "08T02:00:00", result=outcome, speed=dict(speed, outcome=outcome, pairs=pairs, wins=3))
                for outcome, pairs in (("ok", [win] * 3), ("inconclusive", [win, loss, win, loss, win]))]
        rows.append(line("c1", 1, "bugproof", "08T02:00:00", result="fail",
                         speed={"file": "a", "before": None, "after": None, "outcome": "fail"}))
        # Flat or rising CPU in one pair must not erase a wall win or reject the small gain label.
        wall = {"base": base, "change": dict(base, wallSec=7.5)}
        wall_pairs = [dict(wall, delta=0), dict(wall, change=dict(wall["change"], cpu=4), delta=1),
                      dict(wall, change=dict(wall["change"], cpu=5.01), delta=-0.01)]
        # Recounting wall wins would quarantine this version 11 proof on the next record check.
        old = dict(speed, outcome="fail", after=5, medians=wall, pairs=wall_pairs, wins=1)
        rows.append(line("c1", 1, "bugproof", "08T02:00:00", result="fail", speed=old))
        rows.append(line("c1", 1, "bugproof", "08T02:00:00", result="ok",
                         speed=dict(old, outcome="small gain", winRule="cpu-or-wall", wins=3)))
        for row in rows:
            self.assertIsNone(schema.refused(row))
            self.assertEqual(schema.check([enc(row)]), [])
            self.assertEqual(history.testline(enc(row))["speed"], row["speed"])
            filing = history.optimize({"issue": 1}, [], [history.testline(enc(row))], [])
            self.assertEqual(filing["speed"], row["speed"], "Tests lost the outcome and pairs before landing")
        self.assertEqual(schema.check([enc(dict(rows[1], result="ok"))])[0][0], 1)
        self.assertEqual(schema.check([enc(dict(rows[-1], result="fail"))])[0][0], 1)
        for wrong in (dict(old, wins=3), dict(old, winRule="cpu-or-wall")):
            self.assertEqual(schema.check([enc(rows[-1]), enc(dict(rows[-2], speed=wrong))])[0][0], 2)

    def test_slow_not_caught_or_unknown(self):
        owners = tests.Owners({}, {})
        step = {"verdicts": [{"case": "a.test: two", "verdict": "slow"}]}
        self.assertTrue(owners.notown(step, "a.test"))
        self.assertEqual(owners.failure(step, "a.test")["verdict"], "slow")

    def build(self, full, kept=False, free_kb=SHM_NEED_KB):
        """One Python snapshot build on the fixture, with 16 cores and free_kb free KB for suite.testtmpfs()."""
        with tempfile.TemporaryDirectory() as d:
            main, st = fixture(d, full, kept)
            out, err = io.StringIO(), io.StringIO()
            with mock.patch.object(procs, "ncpu", lambda: 16), mock.patch.object(procs, "dfk", lambda _: free_kb), \
                    contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                rc = assemble.run(st, snapfix.snapargs(main, d, LIMITS))
            self.assertEqual(rc, 0, err.getvalue()[-2000:])
            return jqv.loads(out.getvalue())

    def compare(self, case, full, kept=False):
        """The Python snapshot's tests, testMap and testActions on the fixture, with 16 cores and SHM_NEED_KB free KB,
        each the same JSON text, number for number and key for key, as the golden record (GOLDEN[case]: the bash
        snapshot's, with tests.spine, which it never gave, the Python snapshot's alone). Gives (the record, those fields)."""
        # The record as printed: each number keeps its text, so enc() gives each field's text back as printed.
        py = self.build(full, kept)
        want = snapfix.fill(golden.GOLDEN[case], PLACES)
        for k, v in want.items():
            self.assertEqual(enc(py[k]), enc(v), f"{k}: the Python snapshot's is the first, the golden record's the second")
        return py, want

    def test_fields(self):
        """Bug caught: the Python snapshot has no tests, testMap or testActions (they were left to this part of the
        port), or makes one of them otherwise than the shell on the same records, files and checkout: a run, failure,
        catch, flaky count, filing, edit, case, hollow case, proxy line, never-run reason, total or setting; the map's
        state, age, tool and build; or the actions' list, texts, the Tests seat and an action's time limit (null where
        the shell gives the pack's tunables.testActionTimeout)."""
        py, want = self.compare("fields", True)
        # Bug caught: the limit is the schema's default (or null), not the project's tunables.testActionTimeout; the
        # comparison above then holds the Python limit to the same override.
        self.assertEqual(want["testActions"]["limit"], TALIMIT)
        t = py["tests"]
        # The fixture reaches the branches it is built for: without them the comparison above proves little.
        a = next(x for x in t["files"] if x["file"] == "t/a.test.sh")
        self.assertEqual((a["caught"], a["changedToPass"], a["flakyAgain"], a["issue"], a["slowOnPurpose"]), (0, 1, 40, 31, "it builds"))
        self.assertEqual([x["kind"] for x in a["proxy"]], ["runs", "polls"])
        self.assertEqual((a["cases"], [x["state"] for x in a["optimize"]]), (["one", "two"], ["open"]))
        b = next(x for x in t["files"] if x["file"] == "t/b.test.mjs")
        self.assertEqual(([x["kind"] for x in b["hollow"]], b["caught"], [x["state"] for x in b["optimize"]]),
                         (["no-assert", "defined-only"], 3, ["blocked"]))
        never = {x["file"]: (x["neverRun"] or {}).get("kind") for x in t["files"]}
        self.assertEqual([never[k] for k in ("t/bad.test.sh", "t/skip.test.py", "t/notes.test.md")], ["load", "skipped", "patterns"])
        self.assertEqual(next(x for x in t["files"] if x["file"] == "t/old.test.sh")["removed"], True)
        # Bug caught: a file main no longer has (old) marked tracked, so the Board's Card Spine picker offers a file
        # that `tests spine add` refuses; a file main has marked untracked, so the picker leaves it out.
        self.assertEqual({x["file"]: x["tracked"] for x in t["files"] if x["file"] in ("t/old.test.sh", "t/a.test.sh")},
                         {"t/old.test.sh": False, "t/a.test.sh": True})
        self.assertEqual((py["testMap"]["state"], py["testMap"]["age"], py["testMap"]["build"]["state"]), ("made", 2, "failed"))
        # testacts() lists every .json of testactions/, so the cards file (no id) is an entry there too.
        self.assertEqual([(x["id"], x["state"], x.get("text")) for x in py["testActions"]["actions"] if "id" in x],
                         [("bbbbbbbbbbbb", "failed", None), ("aaaaaaaaaaaa", "done", "the judge said so\n")])

    def test_no_source_state(self):
        """Bug caught: with no record, flaky list, suite run, filing, action or map in the state folder, the Python
        snapshot gives these fields otherwise than the shell (a list for none where the shell has none, a field
        missing, a state other than none), or, with the pack's tunables.testActionTimeout unset, a null action limit in
        place of the schema's default."""
        py, _ = self.compare("no_source_state", False)
        self.assertEqual((py["testMap"]["state"], py["testActions"]["actions"], py["tests"]["edits"]), ("none", [], []))

    def test_kept_map(self):
        """Bug caught: for a made map the project keeps itself (the pack's test.map set), the Python testMap leaves
        out made, seconds, updated and notMapped (the shell gives null, null, null and []), or reads them from that
        map."""
        py, _ = self.compare("kept_map", False, kept=True)
        m = py["testMap"]
        self.assertEqual((m["state"], m.get("made", "missing"), m.get("seconds", "missing"), m.get("updated", "missing"), m.get("notMapped")),
                         ("made", None, None, None, []))
        # Issue 2641: own names the project's own map, so the Board says "Project-maintained" and not "Made" beside
        # "No test map can be made".
        self.assertIs(m.get("own"), True, m)

    def test_low_shm_turns_test_tmpfs_off(self):
        """Bug caught: testTmpfs reports on when /dev/shm has less free space than the 2 * testpool * testTmpMB threshold
        (SHM_NEED_KB = 8388608 KB with snapfix.snapargs's testpool=2 and the default testTmpMB of 2048)."""
        got = self.build(False, free_kb=SHM_NEED_KB - 1)["tests"]["suiteNow"]["accelerators"]["testTmpfs"]
        self.assertIs(got["on"], False, got)


class LiveActs(unittest.TestCase):
    def test_cached_keep_id_survives_action_cut(self):
        """Optimize returned an old KEEP id that the Board could never find."""
        testmap = importlib.import_module("pylib.snapshot.testmap")
        with tempfile.TemporaryDirectory() as st, mock.patch.object(testmap, "SHOWN", 1):
            # A later run also used to push an unbuilt plan out of reach of Build.
            for i, (file, verdict) in enumerate((("x", "KEEP"), ("y", "OPTIMIZE"), ("y", None))):
                ident = f"{i:012x}"
                write(os.path.join(st, "testactions", ident + ".json"), json.dumps(
                    {"id": ident, "action": "optimize" if verdict else "run", "file": file + ".test.sh",
                     "state": "done", "start": str(i), "verdict": verdict}))
            records = assemble.acts.actrecords(os.path.join(st, "testactions"))
            self.assertEqual([(x["action"], x["verdict"]) for x in testmap.testacts(st, records.actions)],
                             [("run", None), ("optimize", "OPTIMIZE"), ("optimize", "KEEP")])

    def test_debug_round_whole_across_cut_and_older_rounds_limited_per_file(self):
        """Bug caught: testacts() cut a debug round across SHOWN when another round of the same file sat newer in old,
        dropped another file's newest older round, or kept older rounds past DEBUGKEPT per file."""
        testmap = importlib.import_module("pylib.snapshot.testmap")
        with tempfile.TemporaryDirectory() as st, mock.patch.object(testmap, "SHOWN", 1), mock.patch.object(testmap, "DEBUGKEPT", 1):
            actions = [("aa0000000001", "aa0000000001", "x", "06"), ("cc0000000001", "cc0000000001", "y", "05"),
                       ("dd0000000001", "dd0000000001", "x", "04"), ("aa0000000002", "aa0000000001", "x", "03"),
                       ("bb0000000001", "bb0000000001", "x", "02")]
            for ident, group, file, minute in actions:
                write(os.path.join(st, "testactions", ident + ".json"), json.dumps(
                    {"id": ident, "action": "debug", "round": group, "file": f"tests/{file}.test.sh",
                     "start": f"2026-11-01T10:{minute}:00Z", "state": "done"}))
            records = assemble.acts.actrecords(os.path.join(st, "testactions"))
            self.assertEqual([x["id"] for x in testmap.testacts(st, records.actions)],
                             ["aa0000000001", "cc0000000001", "dd0000000001", "aa0000000002"])

    def test_queued_past_the_cut_listed_once(self):
        """Bug caught: testacts() listed only the newest SHOWN records, so a queued action past the cut was left out and
        the Board's "Queued, N ahead" counted one too few; or a queued debug round past the cut was listed twice."""
        testmap = importlib.import_module("pylib.snapshot.testmap")
        with tempfile.TemporaryDirectory() as d:
            main, st = fixture(d, False)
            acts = [("dd0000000001", "judge", "done", None, "05"), ("dd0000000002", "run", "queued", None, "04"),
                    ("dd0000000003", "debug", "queued", "dd0000000003", "03")]
            for i, a, s, r, t in acts:
                write(os.path.join(st, "testactions", f"{i}.json"), json.dumps(
                    {"id": i, "action": a, "file": "tests/x.test.sh", "start": f"2026-11-01T10:{t}:00Z", "state": s, **({"round": r} if r else {})}))
            # The whole snapshot build (the one `conveyor.sh snapshot` runs), so the list checked is the one it publishes.
            out, err = io.StringIO(), io.StringIO()
            with mock.patch.object(testmap, "SHOWN", 1), mock.patch.object(procs, "ncpu", lambda: 16), \
                    contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                rc = assemble.run(st, snapfix.snapargs(main, d, LIMITS))
            self.assertEqual(rc, 0, err.getvalue()[-2000:])
            got = jqv.loads(out.getvalue())["testActions"]["actions"]
            self.assertEqual([x["id"] for x in got], [x[0] for x in acts])


class SuitePaths(unittest.TestCase):
    def test_old_durations_made_phantom_rows_and_hid_the_real_run(self):
        facts = importlib.import_module("pylib.snapshot.facts")
        with tempfile.TemporaryDirectory() as d:
            main, st = fixture(d, False)
            sha = commit(main, "suite", {"src/a.test.ts": "", "other/a.test.ts": ""})
            path = os.path.join(st, "suiteruns.jsonl")
            line = jl({"time": "2026-11-09T00:00:00Z", "how": "full", "sha": sha, "files": {
                "  src/a.test.ts   12s": {"result": "ok", "sec": None},
                "a.test.ts": {"result": "fail"}, "step": {"result": "fail"}}})
            write(path, line)
            snapfix.gitdo(main, "rm", "-q", "src/a.test.ts")
            snapfix.gitdo(main, "commit", "-qm", "remove")
            pk = os.path.join(main, ".conveyor", "project.json")
            pack = facts.readjson(pk)
            pack["test"]["cardSpine"] = ["src/a.test.ts"]
            write(pk, json.dumps(pack))
            f = facts.Facts(st, facts.parse(snapfix.snapargs(main, d, LIMITS)))
            part = tests.testspart(f, [], {}, "2026-11-01", None, None, [])
            # The live Spine lost padded durations and each rebuild reread the same commit tree.
            tabs = importlib.import_module("pylib.snapshot.tabs")
            files = importlib.import_module("pylib.snapshot.testfiles")
            fresh = facts.Facts(st, facts.parse(snapfix.snapargs(main, d, LIMITS)))
            with mock.patch.object(files, "git", wraps=files.git) as git:
                live = tabs.summary(fresh, {}, [], tabs.Owners([], []), [])
            self.assertEqual(live["spine"]["total"], 12)
            self.assertFalse([call for call in git.call_args_list if call.args[1] == "ls-tree"])
            self.assertEqual([(x["file"], r["sec"], r["result"]) for x in part["files"] for r in x["runs"] if r.get("whole")],
                             [("src/a.test.ts", 12, "ok")])
            with open(path, encoding="utf-8") as stream:
                self.assertEqual(stream.read(), line)


class HandRuns(unittest.TestCase):
    """One build on a state folder whose suiteruns.jsonl has a whole-suite run, then two newer lines with wall null: a
    line written by hand in the shape the Foreman wrote (how full, with a note), then a run of chosen files by hand
    (how hand) of t/b.test.mjs alone, with its result and no times (a results file may give none). The pack has a Card
    Spine of t/a.test.sh, and the build is given the fact releasestale."""

    @classmethod
    def setUpClass(cls):
        with tempfile.TemporaryDirectory() as d:
            main, st = fixture(d, False)
            pk = os.path.join(main, ".conveyor", "project.json")
            with open(pk, encoding="utf-8") as fh:
                pack = json.load(fh)
            pack["test"]["cardSpine"] = ["t/a.test.sh"]
            write(pk, json.dumps(pack))
            write(os.path.join(st, "suiteruns.jsonl"), jl(
                {"time": "2026-11-09T00:00:00Z", "how": "full", "wall": 40, "files": {"t/a.test.sh": {"cpu": 2.0, "sec": 3, "result": "ok"},
                                                                                       "t/gone.test.sh": {"cpu": 0, "sec": 1, "result": "ok"}}},
                {"time": "2026-11-09T06:00:00Z", "how": "full", "wall": None, "note": "written by hand",
                 "files": {"t/a.test.sh": {"result": "ok", "sec": None, "cpu": None}}},
                {"time": "2026-11-10T00:00:00Z", "how": "hand", "wall": None, "files": {"t/b.test.mjs": {"result": "ok", "sec": None, "cpu": None}}}))
            out, err = io.StringIO(), io.StringIO()
            with mock.patch.object(procs, "ncpu", lambda: 16), contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                rc = assemble.run(st, [*snapfix.snapargs(main, d, LIMITS), "releasestale=14"])
            assert rc == 0, err.getvalue()[-2000:]
            cls.t, cls.m = (jqv.loads(out.getvalue())[k] for k in ("tests", "testMap"))

    def test_suite_is_the_newest_line_with_a_wall(self):
        """Bug caught: the Tests part's suite (the last whole-suite run) was the newest line of suiteruns.jsonl, also a
        line with wall null (a run of chosen files, a line written by hand), in place of the whole-suite run."""
        self.assertEqual(enc(self.t["suite"]), enc({"time": "2026-11-09T00:00:00Z", "cpu": 2}))

    def test_map_cost_is_the_whole_suite_run(self):
        """Bug caught: the Test map's suiteSec (suitesec(), the cost the Board names for a map's run) read the newest
        line with files, here the run by hand of t/b.test.mjs with no times, and said no whole-suite run is recorded,
        in place of the whole-suite run's 3 + 1 s."""
        self.assertEqual(self.m["suiteSec"], 4)

    def test_release_tier_counts_files_outside_the_spine(self):
        """Bug caught: with a Card Spine, the Tests part has no releaseTier, counts the Spine's file among the
        Release Tier's (main tracks six *.test.* files, one of them in the Spine), or dates the last whole run by a
        newer run by hand or a line with wall null, so a Release Tier that no whole run reached looks fresh. With no
        Spine the part has no releaseTier: test_fields compares the whole part to the shell's, which has none."""
        self.assertEqual(self.t.get("releaseTier"), {"files": 5, "lastWhole": "2026-11-09T00:00:00Z", "staleDays": 14})

    def test_hand_run_counts_as_run_with_its_result(self):
        """Bug caught: a file whose only run is a run by hand shows as never run, with no result, or as a whole-suite
        run (the page then says "whole suite" for it); and a run by hand with a result but no clock or CPU seconds was
        dropped, so the file showed as never run."""
        b = next(x for x in self.t["files"] if x["file"] == "t/b.test.mjs")
        self.assertIs(b["everRun"], True, b)
        self.assertEqual([(r["result"], r["whole"], r.get("hand"), r["sec"], r["cpu"]) for r in b["runs"]],
                         [("ok", False, True, None, None)])
        self.assertEqual((b["lastRun"]["whole"], b["lastRun"].get("hand")), (False, True))

    def test_deleted_with_no_optimize_card_is_untracked(self):
        """Bug caught: a file deleted from main the usual way (no landed Optimize card: removed false), with a run on
        record, read as tracked, so the Board's Card Spine picker offered a file that `tests spine add` refuses."""
        g = next(x for x in self.t["files"] if x["file"] == "t/gone.test.sh")
        self.assertEqual((g["removed"], g["tracked"]), (False, False))


class Kept(unittest.TestCase):
    def test_cached_tests_panel_does_not_hide_new_unkept_count(self):
        with tempfile.TemporaryDirectory() as d:
            main, st = fixture(d, True)
            write(os.path.join(st, "snapshot.live.json"), enc(self.panel(main, st, d, "live")))
            for count in (2, 0):
                write(os.path.join(st, "unkept"), str(count))
                self.assertEqual(self.panel(main, st, d, "tests")["tests"]["unkept"], count)

    def panel(self, main, st, d, mode):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = assemble.run(st, [*snapfix.snapargs(main, d, LIMITS), "panel=" + mode])
        self.assertEqual(rc, 0, err.getvalue()[-2000:])
        return jqv.loads(out.getvalue())

    def test_run_during_publication_rebuilds_only_its_row_and_live_runs_do_not_stick(self):
        with tempfile.TemporaryDirectory() as d:
            main, st = fixture(d, True)
            live = os.path.join(st, "snapshot.live.json")
            with mock.patch.object(procs, "kill0", return_value=True):
                write(live, enc(self.panel(main, st, d, "live")))

            def rows():
                return {x["file"]: x for x in self.panel(main, st, d, "tests")["tests"]["files"]}

            def append(f, point):
                if point == "tests":
                    with open(os.path.join(st, "cards.jsonl"), "a", encoding="utf-8") as log:
                        log.write(jl(line("cNext-80", 80, "test", "10T02:00:00", times={"t/a.test.sh": 17},
                                          clocks={"t/a.test.sh": 23})))

            with mock.patch.object(procs, "snaphook", append):
                first = rows()
            self.assertTrue(first["t/b.test.mjs"]["running"])
            write(live, enc(self.panel(main, st, d, "live")))
            with mock.patch.object(tests.Part, "row", autospec=True, side_effect=tests.Part.row) as made, \
                    mock.patch.object(testkeys.testhist, "testline", wraps=testkeys.testhist.testline) as parsed, \
                    mock.patch.object(testkeys.testhist, "startlines", wraps=testkeys.testhist.startlines) as filtered, \
                    mock.patch.object(testkeys, "timings", wraps=testkeys.timings) as indexed:
                after = rows()
            indexed.assert_called_once()
            self.assertEqual([json.loads(c.args[0])["card"] for c in parsed.call_args_list], ["cNext-80"])
            self.assertEqual([x["card"] for c in filtered.call_args_list for x in c.args[0]], ["cNext-80"])
            self.assertEqual([call.args[1][0]["file"] for call in made.call_args_list], ["t/a.test.sh"])
            self.assertNotIn("running", after["t/b.test.mjs"])
            runs = after["t/a.test.sh"]["runs"]
            self.assertEqual([(x["cpu"], x["sec"]) for x in runs if x["card"] == "cNext-80"], [(17, 23)])

    def test_retry_shifting_a_pass_to_a_failure_position_keeps_both_runs(self):
        with tempfile.TemporaryDirectory() as d:
            main, st = fixture(d, True)
            write(os.path.join(st, "snapshot.live.json"), "{}")
            path = os.path.join(st, "cards.jsonl")
            moved = jl(line("cB-5", 5, "test", "06T00:00:00", times={"t/b.test.mjs": 1}),
                       line("cB-5", 5, "blocked", "06T01:00:00"))
            kept = jl(line("cA-4", 4, "test", "07T01:00:00", result="fail", times={"t/a.test.sh": 3}),
                      line("cA-4", 4, "review", "07T02:00:00"),
                      line("cA-4", 4, "test", "07T03:00:00", result="pass", times={"t/a.test.sh": 2}))
            write(path, moved + kept)
            self.panel(main, st, d, "tests")
            # Retry moves B between builds. A's pass now occupies its failure's old row.
            with open(os.path.join(st, "retried.jsonl"), "a", encoding="utf-8") as log:
                log.write(moved)
            write(path, kept)
            files = self.panel(main, st, d, "tests")["tests"]["files"]
            runs = next(x["runs"] for x in files if x["file"] == "t/a.test.sh")
            self.assertCountEqual([r["cpu"] for r in runs if r["card"] == "cA-4"], [3, 2])

    def test_kept_rows_match_cold_after_main_edits_adds_and_deletes_files(self):
        with tempfile.TemporaryDirectory() as d:
            main, st = fixture(d, True)
            write(os.path.join(st, "snapshot.live.json"), "{}")
            write(os.path.join(st, "testactions", "plan.json"), enc({
                "action": "suite-plan", "state": "done", "id": "plan", "filed": {"a": "#4", "b": "cB-5"}}))

            def panel():
                return self.panel(main, st, d, "tests")

            first = panel()
            self.assertEqual(first["tests"]["suitePlan"]["landed"], "2026-11-07T02:00:00Z")
            # A cache hit used to copy every card. A single blob edit rescanned every test.
            with mock.patch.object(assemble, "copied", wraps=assemble.copied) as copied, \
                    mock.patch.object(assemble.suite, "_eligible_whole", wraps=assemble.suite._eligible_whole) as trend, \
                    mock.patch.object(testkeys.testhist, "testline", wraps=testkeys.testhist.testline) as parsed, \
                    mock.patch.object(tests, "testowners", wraps=tests.testowners) as owners, \
                    mock.patch.object(tests, "cases", wraps=tests.cases) as scans, \
                    mock.patch.object(tests.Part, "row", autospec=True, side_effect=tests.Part.row) as made:
                self.assertEqual(first, panel())
                copied.assert_not_called()
                parsed.assert_not_called()
                scans.assert_not_called()
                owners.assert_not_called()
                made.assert_not_called()
                trend.assert_not_called()
                commit(main, "one edit", {"t/a.test.sh": "t_changed() { true; }\n"})
                edited = panel()
                self.assertEqual([p for call in scans.call_args_list for p in call.args[1]], ["t/a.test.sh"])
                self.assertEqual([p for call in owners.call_args_list for p in call.args[1]], ["t/a.test.sh"])
                self.assertEqual([c.args[1][0]["file"] for c in made.call_args_list], ["t/a.test.sh"])
                parsed.assert_not_called()
                self.assertNotEqual(first["tests"]["files"], edited["tests"]["files"])
            os.unlink(os.path.join(main, "t/bad.test.sh"))
            os.unlink(os.path.join(main, "t/whole.test.sh"))
            commit(main, "change tests", {"t/a.test.sh": "t_again() { true; }\n", "t/new.test.sh": "t_new() { true; }\n"})
            kept = panel()
            for name in ("tests", "testSteps", "suiteCards", "suiteHistory"):
                os.unlink(os.path.join(st, "snapparts", name + ".json"))
            self.assertEqual(kept, panel())
            tracked = {x["file"]: x["tracked"] for x in kept["tests"]["files"]}
            self.assertTrue(tracked["t/new.test.sh"])
            self.assertFalse(tracked["t/whole.test.sh"])
            self.assertNotIn("t/bad.test.sh", tracked)

    def test_live_tests_panel_lost_open_ids_and_hid_both_pattern_actions(self):
        from pylib.snapshot.panels_views import _tests_of

        with tempfile.TemporaryDirectory() as d:
            main, st = fixture(d, True)
            write(os.path.join(st, "selfheals.jsonl"), jl({"id": "h1"}, {"id": "h2", "batched": "c2"}))
            write(os.path.join(st, "docsdrift.jsonl"), jl({"id": "d1"}))
            live = self.panel(main, st, d, "live")
            self.assertEqual(_tests_of({"snap": live})["healsOpen"], ["h1"])

    def test_live_revisions_follow_queued_harm_and_closed_untaken_optimize(self):
        from pylib.snapshot.panels_views import _tests_of

        with tempfile.TemporaryDirectory() as d, mock.patch.object(assemble.issues, "snapissues") as issues:
            main, st = fixture(d, True)
            write(os.path.join(st, "healsdropped.jsonl"), jl({
                "id": "a", "dropped": {"why": "harm", "filed": 91, "time": "2026-11-09T00:00:00Z"}}))
            write(os.path.join(st, "testactions", "filed.jsonl"), jl({
                "event": "filed", "file": "t/a.test.sh", "issue": 92, "time": "2026-11-09T00:00:00Z"}))

            def live(*numbers):
                issues.return_value = [{"number": n, "title": "Work", "labels": []} for n in numbers]
                snap = self.panel(main, st, d, "live")
                write(os.path.join(st, "snapshot.live.json"), enc(snap))
                return snap["partRevs"]

            def states():
                sh = self.panel(main, st, d, "heals")["selfheals"]
                rows = _tests_of({"snap": self.panel(main, st, d, "tests")})["tests"]["files"]
                opt = next(x for row in rows for x in row["optimize"] if x["issue"] == 92)
                return sh["dropped"][0]["dropped"]["state"], opt["state"]

            first = live(92)
            self.assertEqual(states(), ("no record", "open"))
            self.assertEqual(live(92, 93), first)
            queued = live(91, 92)
            closed = live(91)
            with self.subTest(tab="heals"):
                self.assertNotEqual(first["heals"], queued["heals"])
                self.assertEqual(queued["heals"], closed["heals"])
            with self.subTest(tab="tests"):
                self.assertEqual(first["tests"], queued["tests"])
                self.assertNotEqual(queued["tests"], closed["tests"])
            self.assertEqual(states(), ("queued", "closed"))

    def test_runner_death_without_a_record_write_invalidates_both_running_panels(self):
        with tempfile.TemporaryDirectory() as d:
            main, st = fixture(d, True)
            for kind in ("check", "fix"):
                write(os.path.join(st, f"heals{kind}.json"), jl({"state": "running", "pid": DEAD}))

            def request(mode):
                return self.panel(main, st, d, mode)

            with mock.patch.object(procs, "kill0", return_value=True) as action, mock.patch.object(procs, "alive", return_value=True) as heal:
                first = request("live")
                write(os.path.join(st, "snapshot.live.json"), enc(first))
                self.assertEqual(request("heals")["selfheals"]["check"]["state"], "running")
                self.assertEqual(request("tests")["testActions"]["actions"][0]["state"], "running")
                action.return_value = False
                heal.return_value = False
                after = request("live")
                for tab in ("tests", "heals"):
                    self.assertNotEqual(first["partRevs"][tab], after["partRevs"][tab])
                self.assertEqual(request("tests")["testActions"]["actions"][0]["state"], "failed")
                sh = request("heals")["selfheals"]
                for kind in ("check", "fix"):
                    self.assertEqual(sh[kind]["state"], "failed")

    def test_live_skips_panels_and_details_but_keeps_badges_and_flaky_owners(self):
        with tempfile.TemporaryDirectory() as d:
            main, st = fixture(d, True)
            write(os.path.join(st, "selfheals.jsonl"), jl({"id": "a", "area": "docs", "finding": "a finding"}))

            def request(mode):
                return self.panel(main, st, d, mode)

            with mock.patch.object(testkeys, "keys", side_effect=AssertionError), mock.patch.object(tests, "parts", side_effect=AssertionError), \
                    mock.patch.object(assemble.suite, "parts", side_effect=AssertionError), mock.patch.object(tests, "testacts", side_effect=AssertionError):
                live = request("live")
            self.assertFalse({"tests", "testActions"} & live.keys())
            self.assertNotIn("entries", live["selfheals"])
            self.assertEqual(live["selfheals"]["areas"], [{"area": "docs", "count": 1}])
            self.assertEqual(live["testMap"]["state"], "made")
            self.assertIn("t/a.test.sh", live["flaky"][0]["files"])
            write(os.path.join(st, "snapshot.live.json"), enc(live))
            self.assertEqual(request("heals")["selfheals"]["entries"][0]["finding"], "a finding")
            part = request("tests")
            rows = part["tests"]["files"]
            summary = live["testSummary"]
            self.assertEqual(summary["spine"], part["tests"]["spine"])
            self.assertEqual(summary["warnings"], sum(x["tracked"] and bool(x["slower"] or x["flaky"]) for x in rows))
            self.assertEqual(summary["removed"], sorted(x["file"] for x in rows if x["removed"]))
            action = next(x for x in part["testActions"]["actions"] if x.get("hasText"))
            self.assertNotIn("text", action)
            self.assertEqual(assemble.tabs.detail(st, action["id"])["text"], "the judge said so\n")
            failure = next(x for r in rows for x in r["failures"] if "tailId" in x)
            self.assertNotIn("tail", failure)
            self.assertTrue(assemble.tabs.detail(st, failure["tailId"])["text"])

    def test_unrelated_picks_reviews_and_control_do_not_rebuild_tests(self):
        with tempfile.TemporaryDirectory() as d:
            main, st = fixture(d, True)
            self.build(main, st, d)
            path = os.path.join(st, "control.json")
            with open(path) as fh:
                ctl = json.load(fh)
            ctl["tests"]["effort"] = "medium"
            write(path, json.dumps(ctl))
            original = testkeys.lines
            extra = [enc(line("other", 99, step, "09T00:00:00")) for step in ("picked", "review")]
            with mock.patch.object(assemble.issues, "snapissues", return_value=[{"number": 99, "title": "Edited", "labels": []}]), \
                    mock.patch.object(testkeys, "lines", lambda f, k: [*original(f, k), *extra]):
                _, made, _ = self.build(main, st, d)
            self.assertEqual(made["tests"], 0)

    def build(self, main, st, d):
        """One real build of the snapshot on the fixture, with each maker of a Tests part (testspart(), mapboard(),
        testowners()) and the test line reader counted. Gives
        (the record, {maker: calls}, the record lines the reader parsed)."""
        calls, parsed = {"tests": 0, "testMap": 0, "owners": 0}, []
        fn = testkeys.testhist.testline

        def counted(part, real):
            def go(*a, **kw):
                calls[part] += 1
                return real(*a, **kw)
            return go

        def reader(b):
            parsed.append(b)
            return fn(b)
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(procs, "ncpu", lambda: 16), mock.patch.object(tests, "testspart", counted("tests", tests.testspart)), \
                mock.patch.object(tests, "mapboard", counted("testMap", tests.mapboard)), \
                mock.patch.object(assemble, "testowners", counted("owners", assemble.testowners)), \
                mock.patch.object(testkeys.testhist, "testline", reader), contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = assemble.run(st, snapfix.snapargs(main, d, LIMITS))
        self.assertEqual(rc, 0, err.getvalue()[-2000:])
        return jqv.loads(out.getvalue()), calls, parsed

    def test_second_build_reads_nothing_again(self):
        """Bug caught: a second build with no input changed computes the tests, testMap or owners part again (the parts
        kept in a form the build does not take, or a key that changes from build to build), or parses the card
        records' test lines again for the tests part's key."""
        with tempfile.TemporaryDirectory() as d:
            main, st = fixture(d, True)
            # A build record that names a pid keeps no testMap part (mapkey()): without one, all three are kept.
            os.unlink(os.path.join(main, ".conveyor", "test-map.build.json"))
            a, made, read = self.build(main, st, d)
            # The first build makes each part and reads the test lines: the counters see both.
            self.assertEqual(made, {"tests": 1, "testMap": 1, "owners": 1})
            self.assertGreater(len(read), 1, "the fixture's records gave the first build no test line to read")
            for p in ("tests", "testMap", "owners"):
                for x in ("json", "key"):
                    self.assertGreater(os.path.getsize(os.path.join(st, "snapparts", f"{p}.{x}")), 0, f"the first build kept no {p}.{x}")
            b, made, read = self.build(main, st, d)
            self.assertEqual((made, len(read)), ({"tests": 0, "testMap": 0, "owners": 0}, 0),
                             "a second build with no input changed made a Tests part again, or parsed record lines again")
            self.assertEqual(enc({k: b[k] for k in ("tests", "testMap")}), enc({k: a[k] for k in ("tests", "testMap")}))

    def test_kept_tests_reject_valid_json_damage_and_same_length_test_edit(self):
        with tempfile.TemporaryDirectory() as d:
            main, st = fixture(d, True)
            path = os.path.join(st, "snapparts", "tests.json")
            a, _, _ = self.build(main, st, d)
            b, made, _ = self.build(main, st, d)
            self.assertEqual(made["tests"], 0)
            self.assertEqual(b["tests"], a["tests"])
            write(path, "{}\n")
            repaired, made, _ = self.build(main, st, d)
            self.assertEqual(made["tests"], 1)
            self.assertEqual(repaired["tests"], a["tests"])
            record = os.path.join(st, "cards.jsonl")
            with open(record, encoding="utf-8") as f:
                data = f.read()
            write(record, data.replace('"t/a.test.sh":3.2', '"t/a.test.sh":7.2'))
            changed, made, _ = self.build(main, st, d)
            self.assertEqual(made["tests"], 1)
            self.assertNotEqual(changed["tests"], a["tests"])
            os.unlink(path)
            self.assertFalse(os.path.exists(record + ".tests.copy"))
            cold, _, _ = self.build(main, st, d)
            self.assertEqual(changed["tests"], cold["tests"])

    def test_map_miss_runs_the_tool_probe_once(self):
        """Bug caught: a build that makes the testMap part again ran maptool() (Ruby's or cargo's probe, up to 120 s)
        twice, once for the part's key (testkeys.mapkey()) and once for the part (mapboard())."""
        testmap = importlib.import_module("pylib.snapshot.testmap")
        probes, real = [], testmap.maptool

        def probe(*a):
            probes.append(a[1])
            return real(*a)
        with tempfile.TemporaryDirectory() as d:
            main, st = fixture(d, True)
            os.unlink(os.path.join(main, ".conveyor", "test-map.build.json"))
            with mock.patch.object(testmap, "maptool", probe), mock.patch.object(testkeys, "maptool", probe):
                a, made, _ = self.build(main, st, d)
        self.assertEqual((made["testMap"], probes, a["testMap"]["tool"]), (1, ["node"], "V8 coverage"))


class Spine(unittest.TestCase):
    def build(self, main, st, d):
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(procs, "ncpu", lambda: 16), contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = assemble.run(st, snapfix.snapargs(main, d, LIMITS))
        self.assertEqual(rc, 0, err.getvalue()[-2000:])
        return jqv.loads(out.getvalue())["tests"]["spine"]

    def test_spine_times_total_and_runs_off_under_skip(self):
        """Bug caught: the Tests part has no Card Spine for the Board to draw, or gives a file's mean (4) or newest
        time (9) in place of its median (2), lists a file the list names twice two times, leaves out a Spine file
        with no run, sums the total wrong, or says cards run the Spine while the rule Skip the Test step is on; and the
        kept part was not made again when only that rule changed, so it went on saying they run it."""
        with tempfile.TemporaryDirectory() as d:
            main, st = fixture(d, False)
            pack = json.loads(json.dumps(PACK))
            pack["test"]["cardSpine"] = ["t/a.test.sh", "t/whole.test.sh", "t/a.test.sh", "t/b.test.mjs"]
            write(os.path.join(main, ".conveyor", "project.json"), json.dumps(pack))
            write(os.path.join(st, "suiteruns.jsonl"), jl(*({"time": f"2026-11-0{i + 1}T00:00:00Z", "wall": 40, "files": fs} for i, fs in enumerate((
                {"t/a.test.sh": {"sec": 1}, "t/whole.test.sh": {"sec": 1.5}}, {"t/a.test.sh": {"sec": 2}, "t/whole.test.sh": {"sec": None}},
                {"t/a.test.sh": {"sec": 9}})))))
            want = [{"file": "t/a.test.sh", "sec": 2}, {"file": "t/whole.test.sh", "sec": 1.5}, {"file": "t/b.test.mjs", "sec": None}]
            write(os.path.join(st, "control.json"), json.dumps({"rules": {"testskip": False}}))
            self.assertEqual(enc(self.build(main, st, d)), enc({"files": want, "total": 3.5, "runs": True}))
            write(os.path.join(st, "control.json"), json.dumps({"rules": {"testskip": True}}))
            self.assertEqual(enc(self.build(main, st, d)), enc({"files": want, "total": 3.5, "runs": False}))

    def test_spine_total_is_the_recorded_sum(self):
        """Bug caught: the total is rounded, so it falls on the other side of the 120 s limit that spineshow() tests on
        the sum as recorded: rounding each median first gives 120.001 for a Spine of 120 s (60.063 + 59.938), and
        rounding the sum gives 120 for a Spine of 120.0004 s, which `tests spine` warns is over the limit."""
        su = [{"files": {"a.test.sh": {"sec": 60.062}, "b.test.sh": {"sec": 59.937}}},
              {"files": {"a.test.sh": {"sec": 60.063}, "b.test.sh": {"sec": 59.938}}}]
        got = tests.spine(["a.test.sh", "b.test.sh"], su, None)
        self.assertEqual(enc(got), enc({"files": [{"file": "a.test.sh", "sec": 60.063}, {"file": "b.test.sh", "sec": 59.938}],
                                        "total": 120, "runs": True}))
        over = tests.spine(["a.test.sh", "b.test.sh"], [{"files": {"a.test.sh": {"sec": 60.0006}, "b.test.sh": {"sec": 59.9998}}}], None)
        self.assertGreater(over["total"], 120, over)


class Reset(unittest.TestCase):
    def build(self, main, st, d):
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(procs, "ncpu", lambda: 16), mock.patch.object(subprocess, "run", wraps=subprocess.run) as runs, \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = assemble.run(st, snapfix.snapargs(main, d, LIMITS))
        self.assertEqual(rc, 0, err.getvalue()[-2000:])
        for call in runs.call_args_list:
            self.assertNotIn("reset", call.args[0], call)
        return jqv.loads(out.getvalue())["tests"]

    def test_snapshot_never_rebuilds_an_old_reset_report(self):
        """An hourly rebuild blocked snapshots and retried every failure. Read the view's latest file on each build."""
        with tempfile.TemporaryDirectory() as d:
            main, st = fixture(d, False)
            self.assertNotIn("reset", self.build(main, st, d), "the view was never opened")
            for age, whole in ((3500, 5), (3700, 4)):
                at = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(NOW - age))
                report = {"at": at, "whole": whole, "need": 3, "rows": [], "plan": None}
                write(os.path.join(st, "testsreset.json"), json.dumps(report))
                self.assertEqual(self.build(main, st, d)["reset"], report)

    def test_a_trim_result_ends_with_its_file_and_leaves_the_action_list(self):
        """Bugs caught: the review showed the verdicts of a file that changed after its scan; the scans of many files
        took the places of the other test actions in the list; a running scan was not in the progress."""
        with tempfile.TemporaryDirectory() as d:
            main, st = fixture(d, False)
            old = {"draft": None, "cards": [], "areas": {}, "areasError": None}
            self.assertNotIn("trim", self.build(main, st, d), "nothing was scanned")
            blob = snapfix.gitdo(main, "rev-parse", "main:t/a.test.sh")
            case = {"case": "one", "verdict": "keep", "reason": "why"}
            rec = {"action": "trim", "batch": "b", "whole": False, "cases": [case], "start": "2026-11-09T02:00:00Z", "end": None}

            def put(i, **x):
                write(os.path.join(st, "testactions", f"{i:012x}.json"), json.dumps({**rec, "id": f"{i:012x}", "asked": i, **x}))
            put(1, file="t/a.test.sh", state="done", blob=blob)
            put(2, file="t/b.test.mjs", state="done", blob="0" * 40)
            put(3, file="t/whole.test.sh", state="running", pid=os.getpid(), blob=None, cases=None)
            put(4, file="t/p.test.sh", action="optimize", state="done", profile={"cases": []})
            put(5, file="t/a.test.sh", action="optimize", state="done", profile={"cases": [{"case": "t_one", "sec": 7.5}]})
            t = self.build(main, st, d)["trim"]
            self.assertEqual({p: (x["state"], x["fresh"], x["cases"]) for p, x in t["files"].items()}, {
                "t/a.test.sh": ("done", True, [{**case, "sec": 7.5}]), "t/b.test.mjs": ("done", False, []),
                "t/whole.test.sh": ("running", False, [])})
            self.assertEqual(t["progress"], {"done": 2, "total": 3})
            self.assertEqual({k: t[k] for k in old}, old)
            write(os.path.join(st, "teststrim-press.json"), json.dumps({"time": "2026-11-09T02:00:00Z", "files": ["t/b.test.mjs"]}))
            self.assertEqual([t["scanned"], self.build(main, st, d)["trim"]["scanned"]], [[], ["t/b.test.mjs"]])
            acts = importlib.import_module("pylib.snapshot.acts").actrecords(os.path.join(st, "testactions")).actions
            listed = tests.testacts(st, [x for x in acts if x["asked"] != 4])
            self.assertEqual(sorted(x["id"][-1] for x in listed), ["3", "5"])

    def test_trim_areas_keep_each_label_apart(self):
        """Bug caught: area:engine/tests and area:engine both read Engine, so files of two areas went in one card."""
        teststrim = importlib.import_module("pylib.snapshot.teststrim")
        pack = {"labels.areaPrefix": "area:", "labels.areaPaths": {"paths": {"c/tests/": "area:engine/tests", "c/": "area:engine"}}}
        f = type("F", (), {"get": lambda _, k: pack[k], "text": lambda _, k: pack[k]})()
        with mock.patch.object(teststrim, "keyed", lambda _f, _name, _key, make: make()):
            self.assertEqual(teststrim.areas(f, ["c/tests/a.test.sh", "c/b.test.sh", "d.test.sh"]),
                             ({"c/tests/a.test.sh": "engine/tests", "c/b.test.sh": "engine"}, None))

    def test_mutation_runs_projected(self):
        """Bug caught (h43a65c3d8451): snapshot tests.py dropped mutation.runs, so a check that resumed and paused
        again with identical tried and reason looked unchanged to the Board and stayed Queued."""
        with tempfile.TemporaryDirectory() as d:
            main, st = fixture(d, False)
            mut = {"id": "abcdef012345", "file": "t/a.test.sh", "at": "2026-11-09T02:00:00Z", "sha": "a" * 40,
                   "seed": 1, "state": "stopped", "reason": "1 test run(s) on this machine ask for a test slot or hold one",
                   "mutants": [{}, {}], "tried": 1, "killed": 1, "survived": [], "noresult": 0, "notMutated": [], "end": None, "runs": 2}
            write(os.path.join(st, "testactions", "mutations", "abcdef012345.json"), json.dumps(mut))
            t = self.build(main, st, d)
            row = next(x for x in t["files"] if x["file"] == "t/a.test.sh")
            self.assertEqual(row["mutation"].get("runs"), 2)


class WeeklyCardCost(unittest.TestCase):
    def test_weekly_card_cost_excludes_non_card_caps_five_and_counts_unmeasured(self):
        """Bug caught: weeklyCardCost leaked surveys, hand runs, whole-suite runs, reused passes, carried timings
        (even when duplicated inside times), untracked files, or lines before historyStart into the top-5 sum; failed
        to cap at 5 or break ties deterministically; dropped the Spine flag; failed to count wall-only/untimed/carried-only
        card runs in unmeasuredRuns (or treated a recorded 0 CPU run as unmeasured); counted skipped steps or failed
        test.checkCommand lines (where no test ran) in unmeasuredRuns or totals; or leaked _weeklyCardCost on tests."""
        with tempfile.TemporaryDirectory() as d:
            main, st = fixture(d, False)
            extra = {f"t/{c}.test.sh": f"t_{c}() {{ true; }}\n" for c in "cdefg"}
            commit(main, "extra", extra)
            pack = json.loads(json.dumps(PACK))
            pack["test"]["cardSpine"] = ["t/a.test.sh"]
            write(os.path.join(main, ".conveyor", "project.json"), json.dumps(pack))
            write(os.path.join(st, "control.json"), json.dumps({"testsFrom": "2026-11-05T00:00:00Z"}))
            # Whole-suite and hand runs must be excluded (and never counted in unmeasuredRuns).
            write(os.path.join(st, "suiteruns.jsonl"), jl(
                {"time": "2026-11-09T00:00:00Z", "wall": 40, "files": {"t/a.test.sh": {"cpu": 40.0, "sec": 45, "result": "ok"}}},
                {"time": "2026-11-09T01:00:00Z", "how": "hand", "wall": None, "files": {"t/a.test.sh": {"cpu": 30.0, "sec": 35, "result": "ok"}}},
                {"time": "2026-11-09T02:00:00Z", "how": "hand", "wall": None, "files": {"t/a.test.sh": {"result": "ok"}}}))
            # Survey (.conveyor/test-times.json) is committed at 2026-12-01 with t/a.test.sh cpu 1.5; must be excluded.
            write(os.path.join(st, "cards.jsonl"), jl(
                line("c0", 0, "test", "03T12:00:00", times={"t/a.test.sh": 99.0}),  # before 7d window and historyStart
                line("c1", 1, "test", "04T12:00:00", times={"t/a.test.sh": 88.0}),  # inside 7d, before historyStart
                line("c1b", 1, "test", "04T13:00:00"),  # untimed, before historyStart -> excluded from unmeasuredRuns
                line("c2", 2, "test", "06T01:00:00", times={"t/a.test.sh": 2.0, "t/b.test.mjs": 4.0}),
                line("c3", 3, "test", "06T02:00:00", times={"t/a.test.sh": 3.0, "t/c.test.sh": 3.0, "t/d.test.sh": 2.5}),
                line("c4", 4, "test", "07T01:00:00", times={"t/e.test.sh": 2.5, "t/f.test.sh": 1.0, "t/g.test.sh": 0}),
                line("c5", 5, "test", "07T02:00:00", reused=True, times={"t/a.test.sh": 100.0}),  # reused pass excluded
                line("c6", 6, "test", "07T03:00:00", reused=True),  # reused untimed excluded from unmeasuredRuns
                line("c7", 7, "test", "08T01:00:00", times={"t/a.test.sh": 50.0}, carried=["t/a.test.sh"]),  # carried-only -> unmeasured
                line("c8", 8, "test", "08T02:00:00", clocks={"t/b.test.mjs": 4.0}),  # wall-only -> unmeasured
                line("c9", 9, "test", "08T03:00:00"),  # untimed -> unmeasured
                line("c10", 10, "test", "08T04:00:00", times={"t/untracked.test.sh": 99.0}),  # measured, but untracked
                line("c11", 11, "test", "08T05:00:00", result="skipped"),  # skipped step (no test ran) -> excluded
                line("c12", 12, "test", "08T06:00:00", result="skipped", skipped="owner", times={"t/a.test.sh": 12.0}),  # skipped -> excluded
                line("c13", 13, "test", "08T07:00:00", result="fail", checks=True)))  # failed test.checkCommand (no test ran) -> excluded
            out, err = io.StringIO(), io.StringIO()
            with mock.patch.object(procs, "ncpu", lambda: 16), contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                rc = assemble.run(st, snapfix.snapargs(main, d, LIMITS))
            self.assertEqual(rc, 0, err.getvalue()[-2000:])
            t = jqv.loads(out.getvalue())["tests"]
            self.assertNotIn("_weeklyCardCost", t)
            self.assertEqual(enc(t["suiteNow"]["weeklyCardCost"]), enc({
                "days": 7,
                "top": [
                    {"file": "t/a.test.sh", "cpu": 5.0, "runs": 2, "spine": True},
                    {"file": "t/b.test.mjs", "cpu": 4.0, "runs": 1, "spine": False},
                    {"file": "t/c.test.sh", "cpu": 3.0, "runs": 1, "spine": False},
                    {"file": "t/d.test.sh", "cpu": 2.5, "runs": 1, "spine": False},
                    {"file": "t/e.test.sh", "cpu": 2.5, "runs": 1, "spine": False},
                ],
                "unmeasuredRuns": 3,
            }))


if __name__ == "__main__":
    unittest.main()

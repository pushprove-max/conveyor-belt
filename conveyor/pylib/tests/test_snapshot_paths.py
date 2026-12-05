# SPDX-License-Identifier: Apache-2.0
"""The paths of a card in the snapshot's needsYou (paths(), pylib/snapshot/snapneeds.py) and where a card's step log
is (steplog(), pylib/snapshot/livefiles.py), on fixtures. Run by conveyor/unit/unit.sh when a module named below
changes, or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_paths.py."""
# unit: conveyor/pylib/snapshot/snapneeds.py
# unit: conveyor/pylib/snapshot/livefiles.py
import importlib
import os
import subprocess
import sys
import tempfile
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
needs = importlib.import_module("pylib.snapshot.snapneeds")
livefiles = importlib.import_module("pylib.snapshot.livefiles")


rowsview = importlib.import_module("pylib.rowsview")
# The engine's rule of a review line that is no finding, from its one source (lib/prompts.sh), as snapfacts() gives
# it to the snapshot (the fact notfinding).
NOTFINDING = subprocess.run(["bash", "-c", 'eval "$(grep -E "^(ROLLOUT|NOTFINDING)=" "$1")" && printf %s "$NOTFINDING"', "_",
                             os.path.join(CONVEYOR, "lib", "prompts.sh")], capture_output=True, text=True, check=True).stdout


class S:
    """The one part of the snapshot's state paths() reads: the cards folder, the state folder and the checkout
    (logdirs), and the rule of a review line that is no finding (notfinding)."""

    def __init__(self, cards=None, st=None, main=None):
        self.i = {"notfinding": NOTFINDING, **({} if cards is None else {"logdirs": [cards, st, main]})}


def card(*log):
    return {"card": "c1", "x": {"log": list(log)}}


def row(x):
    """Record line x as the snapshot's rows keep it in a card's log (logline(), pylib/rowsview.py)."""
    return rowsview.logline({"time": "2026-12-04T00:00:00Z", **x}, 0, None, {})


def failed(*files, of=None):
    return row({"step": "test", "result": "fail", "failures": {"of": len(files) if of is None else of, "files": list(files)}})


def review(text):
    """A NO-GO review's line as the engine records it: its findings in tail, its reason the verdict's."""
    return row({"step": "review", "result": "NO-GO", "reason": "the review found 2 P1", "tail": text})


BLOCKED = {"step": "blocked", "result": "blocked"}
LOG = [{"label": "log", "path": "c1.test", "line": None}]


class Paths(unittest.TestCase):
    def setUp(self):
        d = tempfile.TemporaryDirectory()
        self.addCleanup(d.cleanup)
        self.cards, self.main = os.path.join(d.name, "cards"), os.path.join(d.name, "main")
        self.st, self.away = os.path.join(self.main, "conveyor", "state"), os.path.join(d.name, "state")
        os.makedirs(self.cards)
        for s in (self.st, self.away):
            os.makedirs(os.path.join(s, "kept", "c1"))

    def put(self, *names, st=None):
        """Each file of names in the cards folder (a name under kept/: in the state folder st, else the one in the
        checkout); S of the folders."""
        st = st or self.st
        for n in names:
            with open(os.path.join(st if n.startswith("kept/") else self.cards, n), "w", encoding="utf-8") as o:
                o.write("x")
        return S(self.cards, st, self.main)

    def test_failed_files_with_their_line(self):
        # Bug it catches: a failed file's link with no line, or the line of another file (a helper the stack named).
        c = card(failed({"file": "t/a.test.mjs", "cases": [{"line": "not ok 1 - one (at t/a.test.mjs:4: assert.ok(x))"}]},
                        {"file": "t/b.test.sh", "cases": [], "at": "t/b.test.sh:9: fail x"},
                        {"file": "t/c.test.mjs", "cases": [{"line": "not ok 1 - two (at t/help.mjs:3: x)"}]}), BLOCKED)
        self.assertEqual(needs.paths(S(), c), [{"label": "test", "path": "t/a.test.mjs", "line": 4},
                                               {"label": "test", "path": "t/b.test.sh", "line": 9},
                                               {"label": "test", "path": "t/c.test.mjs", "line": None}])

    def test_at_most_three_failed_files_of_the_last_test_step_inside_the_checkout(self):
        # Bugs it catches: more than 3 test entries; a stale earlier Test step's files; a path outside the checkout.
        fs = [{"file": f, "cases": []} for f in ("/etc/x.test.sh", "../y.test.sh", "a.test.sh", "b.test.sh", "c.test.sh", "d.test.sh")]
        c = card(failed({"file": "old.test.sh", "cases": []}), {"step": "fix"}, failed(*fs), BLOCKED)
        self.assertEqual([p["path"] for p in needs.paths(S(), c)], ["a.test.sh", "b.test.sh", "c.test.sh"])
        # A last Test step that passed has no failed file, though an earlier one had.
        self.assertEqual(needs.paths(S(), card(failed({"file": "a.test.sh"}), {"step": "test", "result": "pass"}, BLOCKED)), [])

    def test_a_failed_run_of_the_project_checks_names_no_test_file(self):
        # Bug it catches: the check command that cardtest() (lib/cardland.sh) stores as the one failed file of a run of
        # the project's checks (failures.of 0: no test file ran) linked as a test file of the checkout.
        c = card(failed({"file": "bash .conveyor/test-changed.sh --checks", "cases": []}, of=0), {"step": "fix"}, BLOCKED)
        self.assertEqual(needs.paths(S(), c), [])

    def test_log_of_the_step_it_stopped_at_where_it_is_now(self):
        # Bugs it catches: a log link to a file neither folder holds, to another step's log, to the cards folder's
        # name of a log that block() (lib/push.sh) moved to the kept folder, or a path from the state folder, which is
        # neither the checkout nor the cards folder the paths are read from.
        c = card({"step": "review"}, {"step": "start", "of": "test"}, BLOCKED)
        self.assertEqual(needs.paths(self.put("c1.review"), c), [])
        self.assertEqual(needs.paths(self.put("c1.test"), c), LOG)
        self.assertEqual(needs.paths(self.put("kept/c1/c1.test"), c), [{"label": "log", "path": "conveyor/state/kept/c1/c1.test", "line": None}])
        # Bug it catches: a state folder outside the checkout (beside it and the cards folder) gave no path to the kept
        # log block() moved there. It is named from the cards folder, before a stale log of that name in the cards folder.
        away = [{"label": "log", "path": "../state/kept/c1/c1.test", "line": None}]
        self.assertEqual(needs.paths(self.put("kept/c1/c1.test", st=self.away), c), away)
        os.remove(os.path.join(self.cards, "c1.test"))
        self.assertEqual(needs.paths(S(self.cards, self.away, self.main), c), away)
        # With no checkout named, the kept log is still named from the cards folder; with no cards folder, none.
        self.assertEqual(needs.paths(S(self.cards, self.away, None), c), away)
        self.assertEqual(needs.paths(S("", self.away, self.main), c), [])
        os.remove(os.path.join(self.away, "kept", "c1", "c1.test"))
        self.assertEqual(needs.paths(S(self.cards, self.away, self.main), c), [])
        self.assertEqual(needs.paths(self.put("c1.out"), card({"step": "build"}, BLOCKED)), [{"label": "log", "path": "c1.out", "line": None}])
        # A step with no log of its own (the worktree), and a snapshot with no folders, give none.
        self.assertEqual(needs.paths(S(self.cards, self.st), card({"step": "build"}, {"step": "worktree"}, BLOCKED)), [])
        self.assertEqual(needs.paths(S(), card({"step": "build"}, BLOCKED)), [])

    def test_log_kept_in_a_state_folder_inside_the_cards_folder(self):
        # Bug it catches: with stateDir the cards folder's state subfolder, the kept log was named state/kept/c1/c1.test,
        # which the file mode of hooks/units-fetch.sh reads from the checkout ('no such file there'). It must start with
        # ../ to be read from the cards folder.
        inside = os.path.join(self.cards, "state")
        os.makedirs(os.path.join(inside, "kept", "c1"))
        c = card({"step": "review"}, {"step": "start", "of": "test"}, BLOCKED)
        want = [{"label": "log", "path": "../cards/state/kept/c1/c1.test", "line": None}]
        self.assertEqual(needs.paths(self.put("kept/c1/c1.test", st=inside), c), want)
        self.assertEqual(needs.paths(S(self.cards + "/", inside, None), c), want)

    def test_changed_at_most_three_inside_the_checkout(self):
        # Bug it catches: more than 3 changed files, or a path that is no file of the checkout.
        got = needs.paths(S(), card(BLOCKED), ["/abs.txt", "a/./b.txt", "a.txt", "web/pay.ts", "b.txt", "c.txt"])
        self.assertEqual(got, [{"label": "changed", "path": p, "line": None} for p in ("a.txt", "web/pay.ts", "b.txt")])

    def test_findings_of_the_last_review_with_file_and_line(self):
        # Bugs it catches: the findings of a NO-GO review lost (the rows keep them in tail, not reason); a declined
        # finding, a rollout step or the verdict line linked; a stale earlier review's finding; over 3.
        text = ("[P1] ./lib/a.sh:12 the guard is wrong\nDECLINED: [P2] lib/b.sh:3 x (judge: no)\nVERDICT: NO-GO\n"
                "ROLLOUT: set X | the deploy fails | lib/r.sh:5\n"
                "[P2] lib/c.sh:0 no line\n[P2] ../out.sh:4 outside\n[P3] no place at all\n"
                "[P2] lib/d.py:7-9 a range\n[P2] lib/e.js:1 e\n[P2] lib/f.js:2 f")
        c = card(review("[P1] old.sh:1 stale"), review(text), BLOCKED)
        self.assertEqual(needs.paths(S(), c), [{"label": "finding", "path": "lib/a.sh", "line": 12},
                                               {"label": "finding", "path": "lib/d.py", "line": 7},
                                               {"label": "finding", "path": "lib/e.js", "line": 1}])

    def test_eight_at_most_in_order(self):
        # Bug it catches: a list over 8, or out of the order test, log, changed, finding.
        fs = [{"file": f"t{n}.test.sh", "cases": []} for n in range(4)]
        c = card(review("[P1] a.sh:1 x\n[P1] b.sh:2 y"), failed(*fs), BLOCKED)
        got = needs.paths(self.put("c1.test"), c, ["x.txt", "y.txt", "z.txt", "w.txt"])
        self.assertEqual([p["label"] for p in got], ["test"] * 3 + ["log"] + ["changed"] * 3 + ["finding"])
        self.assertEqual(got[-1], {"label": "finding", "path": "a.sh", "line": 1})

    def test_odd_records_give_no_path(self):
        # Bug it catches: a card with no log, or a line of an odd shape, crashes the snapshot build.
        s = self.put("c1.test")
        for c, want in (({"card": "c1"}, []), ({"card": "c1", "x": {"log": "no list"}}, []),
                        ({"card": None, "x": {"log": [{"step": "test"}]}}, []),
                        ({"card": "../c1", "x": {"log": [{"step": "test"}]}}, []),
                        (card("x", {"step": "review", "tail": None}, failed("no file", {"file": 3}, {"cases": []}), BLOCKED), LOG),
                        (card({"step": "review", "tail": 5}, {"step": "test", "failures": "text"}, BLOCKED), LOG)):
            self.assertEqual(needs.paths(s, c), want, c)

    def test_steplog_takes_a_file_only(self):
        # Bug it catches: a log link to a folder that has a log's name.
        os.mkdir(os.path.join(self.cards, "c1.test"))
        self.assertIsNone(livefiles.steplog(self.cards, self.st, self.main, "c1", "test"))
        self.assertIsNone(livefiles.steplog(os.path.join(self.cards, "gone"), None, None, "c1", "test"))


if __name__ == "__main__":
    unittest.main()

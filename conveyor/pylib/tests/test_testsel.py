# SPDX-License-Identifier: Apache-2.0
"""pylib/testsel: the readers and rerun decisions for a card's tests. Run by
conveyor/unit/unit.sh when a module named below changes (PYTHONPATH=conveyor python3 -S -m unittest), or from the
repository's root: python3 -S -m unittest conveyor/pylib/tests/test_testsel.py."""
# unit: conveyor/pylib/testsel/__init__.py
# unit: conveyor/pylib/testsel/__main__.py
# unit: conveyor/pylib/testsel/readers.py
# unit: conveyor/pylib/testsel/rerun.py
import contextlib
import dataclasses
import importlib
import io
import json
import os
import sys
import tempfile
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
rd = importlib.import_module("pylib.testsel.readers")
rr = importlib.import_module("pylib.testsel.rerun")
cli = importlib.import_module("pylib.testsel.__main__")

LAST = {"t/a.test.sh":["src/x.sh", "src/y.sh"], "t/b.test.sh": ["src/"],
        "conveyor/tests/c.test.sh": ["conveyor/lib/z.sh", "conveyor/tests/d.test.sh", "e.txt"],
        "t/big.test.sh": ["src/x.sh", "a", "b", "c"]}
# The test files of LAST, as the engine's testpaths() gives them in each request.
TESTS = {*LAST, "conveyor/tests/d.test.sh"}


class Readers(unittest.TestCase):
    def test_a_pass_reads_an_input_a_listed_folder_and_no_engine_file(self):
        self.assertEqual(rd.readers([("M", "src/x.sh")], LAST, 3, TESTS), ["t/a.test.sh"])
        self.assertEqual(rd.readers([("A", "src/new.sh")], LAST, 3, TESTS), ["t/b.test.sh"])
        # Bug caught: a change to a library file picked each engine case file, whose trace names every library file.
        self.assertEqual(rd.readers([("M", "conveyor/lib/z.sh")], LAST, 3, TESTS), [])
        self.assertEqual(rd.readers([("M", "conveyor/tests/d.test.sh")], LAST, 3, TESTS), [])
        self.assertEqual(rd.readers([("M", "e.txt")], LAST, 3, TESTS), ["conveyor/tests/c.test.sh"])
        # A pass of more than <whole> inputs read most of the repository; empty changes read nothing.
        self.assertEqual(rd.readers([("M", "src/x.sh")], LAST, 4, TESTS), ["t/a.test.sh", "t/big.test.sh"])
        self.assertEqual(rd.readers([], LAST, 3, TESTS), [])

    def test_a_test_file_of_any_type_brings_no_reader(self):
        # An edit to hooks/sources.test.tsx picked each test whose pass read a fixture copy of hooks/.
        last = {"t/v.test.sh": ["hooks/sources.test.tsx", "hooks/u.test.d.ts", "hooks/s.tsx"]}
        tests = {"t/v.test.sh", "hooks/sources.test.tsx", "hooks/u.test.d.ts"}
        for p in ("hooks/sources.test.tsx", "hooks/u.test.d.ts"):
            with self.subTest(changed=p):
                self.assertEqual(rd.readers([("M", p)], last, 3, tests), [])
        self.assertEqual(rd.readers([("M", "hooks/s.tsx")], last, 3, tests), ["t/v.test.sh"])

    def test_a_test_file_is_one_the_projects_patterns_match_not_one_by_its_name(self):
        # A name check treated test_testsel.py as a source and x.test.sh as a test,
        # reversing the pack's tests.patterns for both files.
        py = "conveyor/pylib/tests/test_testsel.py"
        last = {py: [py, "conveyor/pylib/testsel/readers.py"], "t/v.test.sh": [py, "conveyor/pylib/testsel/readers.py", "x.test.sh"]}
        tests = {py, "t/v.test.sh"}
        self.assertEqual(rd.readers([("M", py)], last, 3, tests), [py])
        self.assertEqual(rd.readers([("M", "x.test.sh")], last, 3, tests), ["t/v.test.sh"])
        self.assertEqual(rd.readers([("M", "conveyor/pylib/testsel/readers.py")], last, 3, tests), [py, "t/v.test.sh"])

    def test_short_manifest_row_must_not_hide_missing_inputs(self):
        with self.assertRaisesRegex(rd.Refused, "manifest export line 2:"):
            rd.passes("h\tc\tt/a.test.sh\tsrc/x.sh\nh\tc\tt/b.test.sh", "manifest export")
        self.assertEqual(rd.passes("", "p"), {})


OLD = ("change\tid1\nbase\th1\ntree\tt1\npass\tt/a.test.sh\nok\tt/c.test.sh\tone\nok\tt/c.test.sh\ttwo\n"
       "fail\tt/c.test.sh\tthree\noff\tt/c.test.sh\tfour\npass\tt/r.test.sh\n")
PASSES = {"t/c.test.sh": ["t/c.test.sh"], "t/r.test.sh": ["src/x.sh"], "t/a.test.sh": ["src/y.sh"]}


def facts(**k):
    base = rr.Facts(changed=["t/c.test.sh", "src/x.sh", "doc.sh"], same=["doc.sh"], owncases={"t/c.test.sh": ["two"]},
                    status=[("M", "t/c.test.sh"), ("M", "src/x.sh"), ("M", "doc.sh")])
    return dataclasses.replace(base, **k)


def since(f, last=None, head="h1", text=OLD):
    return rr.since(rr.read(text, ".rerun"), "id2", head, "t2", f,
                    lambda ch: set(rd.readers(ch, last or PASSES, 50, {"t/c.test.sh", "t/r.test.sh", "t/a.test.sh"})))


class Rerun(unittest.TestCase):
    def test_case_delimiters_do_not_split_rows_or_turn_literal_escapes_into_controls(self):
        cases = ["a\tb", "a\nb", "a\rb", r"a\tb", "end\\"]
        old = rr.Rerun({"change": "id"}, [[k, "f", c] for k in ("ok", "fail", "off") for c in cases])
        self.assertEqual(rr.read(rr.write(old), ".rerun"), old)

    def test_broken_case_row_still_refused(self):
        for case in ("a\tb", "a\nb", "a\\", r"a\q"):
            with self.subTest(case=case), self.assertRaisesRegex(rd.Refused, r".rerun line [23]:"):
                rr.read(f"change\tid\nok\tf\t{case}\n", ".rerun")

    def test_a_fix_to_one_case_runs_that_case_and_the_failed_ones_alone(self):
        # Bug caught (#2140): a fix to 1 failing case of a file of many cases ran each of its passed cases again.
        rc, new, _, _ = since(facts())
        self.assertEqual(rc, 0)
        self.assertEqual(rr.write(new), "change\tid2\nbase\th1\ntree\tt2\ntested\tt1\npass\tt/a.test.sh\n"
                         "ok\tt/c.test.sh\tone\nfail\tt/c.test.sh\tthree\nchanged\tt/c.test.sh\nchanged\tsrc/x.sh\n")

    def test_a_fix_to_one_case_keeps_no_ok_line_of_a_case_flakyoff_kept_off(self):
        # Bug caught (self-heals list, #2906 D2): flakyoff()'s `ok` line of case four outlived its `off` line here, so
        # once four's flaky entry aged out, nodecases() still skipped it in the file the fix edits.
        text = OLD.replace("off\tt/c.test.sh\tfour\n", "ok\tt/c.test.sh\tfour\noff\tt/c.test.sh\tfour\n")
        rows = since(facts(), text=text)[1].rows
        self.assertEqual([x for x in rows if x[1] == "t/c.test.sh" and x[0] != "changed"],
                         [["ok", "t/c.test.sh", "one"], ["fail", "t/c.test.sh", "three"]])

    def test_a_fix_elsewhere_keeps_no_ok_line_of_a_case_flakyoff_kept_off(self):
        # Bug caught (self-heals list, E1): a fix to another file (src/z.sh, which no pass read) dropped the `off` line of
        # case four and kept its `ok` line, so once four's flaky entry aged out, a later fix to case two alone (no `off`
        # line left to clear it) still skipped four. flakyoff() adds both lines again while the entry keeps it off.
        text = OLD.replace("off\tt/c.test.sh\tfour\n", "ok\tt/c.test.sh\tfour\noff\tt/c.test.sh\tfour\n")
        rows = since(facts(changed=["src/z.sh"], same=[], owncases={}, status=[("M", "src/z.sh")]), text=text)[1].rows
        self.assertEqual([x for x in rows if x[1] == "t/c.test.sh"],
                         [["ok", "t/c.test.sh", "one"], ["ok", "t/c.test.sh", "two"], ["fail", "t/c.test.sh", "three"]])

    def test_a_case_file_edited_outside_its_cases_or_reading_another_change_keeps_nothing(self):
        for f, last in ((facts(owncases={}), None), (facts(), PASSES | {"t/c.test.sh": ["t/c.test.sh", "src/x.sh"]})):
            with self.subTest(owncases=f.owncases, last=last):
                kept = [x for x in since(f, last)[1].rows if x[1] == "t/c.test.sh" and x[0] != "changed"]
                self.assertEqual(kept, [])

    def test_shared_and_comment_only_files_drop_no_pass(self):
        # Catches #2140: a fix that edited only comments ran again each test of the files it touched.
        new = since(facts(shared=["src/x.sh"], same=["doc.sh", "t/c.test.sh"]))[1]
        self.assertIn(["pass", "t/r.test.sh"], new.rows)
        self.assertEqual([x[1] for x in new.rows if x[0] == "changed"], ["src/x.sh"])

    def test_the_same_change_on_the_same_head_keeps_the_list(self):
        # Catches a retried card's run again dropping (or narrowing) the list its last run kept.
        old = rr.read(OLD, ".rerun")
        rc, new, _, _ = rr.since(old, "id1", "h1", "t9", rr.Facts(), lambda ch: set())
        self.assertEqual((rc, new), (0, old))

    def test_a_list_that_cannot_be_compared_fails(self):
        # Catches a list kept with no tree or commit to compare, so a fix's changed files ran none of their tests.
        self.assertEqual(since(facts(), text="")[0], 1)
        self.assertEqual(since(facts(changed=None))[0], 1)
        self.assertEqual(since(facts(status=None))[0], 1)
        self.assertEqual(rr.since(rr.read(OLD, "r"), "", "h1", "t2", facts(), lambda ch: set())[0], 1)
        self.assertEqual(since(facts(), text="change\tid1\npass\tt/a.test.sh\n")[0], 1)
        self.assertEqual(since(facts(main=None), head="h2")[0], 1)

    def test_on_a_new_head_main_lines_and_a_merge_in_doubt(self):
        # Catches a rebuild that edited the card's file outside main's change keeping the card's passes (rc 2).
        f = facts(changed=["src/x.sh", "m.sh"], main=["src/x.sh", "m.sh", "n.sh"], card=["src/x.sh"],
                  status=[("M", "src/x.sh")])
        new = since(f, head="h2")[1]
        self.assertEqual(new.heads["from"], "h1")
        self.assertEqual([x for x in new.rows if x[0] in ("changed", "main")],
                         [["changed", "src/x.sh"], ["main", "src/x.sh"], ["main", "m.sh"], ["main", "n.sh"]])
        rc, _, why, _ = since(facts(changed=["k.sh"], main=["m.sh"], card=["k.sh"]), head="h2")
        self.assertEqual(rc, 2, why)

    def test_the_fast_resolvers_files_alone_are_mains(self):
        # Bug caught (#2172): a 1-file fast resolver merge dropped the passes of the tests of each file main changed.
        f = facts(changed=["m.sh"], main=["m.sh", "n.sh"], card=["m.sh"], status=[("M", "m.sh"), ("M", "src/x.sh")],
                  fastfit=["m.sh"])
        rc, new, _, ff = since(f, head="h2")
        self.assertEqual((rc, ff), (0, ["m.sh"]))
        self.assertEqual([x[1] for x in new.rows if x[0] == "main"], ["m.sh"])
        self.assertIn(["pass", "t/r.test.sh"], new.rows)  # src/x.sh, not merged by it, drops no pass
        self.assertEqual([x[1] for x in since(facts(changed=["m.sh"], main=["m.sh", "n.sh"], card=["m.sh"],
                                                    fastfit=[]), head="h2")[1].rows if x[0] == "main"], ["m.sh", "n.sh"])

    def test_read_refuses_a_line_it_does_not_know(self):
        # Catches an odd .rerun line (two bases, an ok with no case) read as a pass the run again skips.
        for text, line in (("change\ta\nbogus\tx", 2), ("change\ta\nbase\tb\nbase\tc", 3), ("base\tb", 1),
                           ("change\ta\nok\tf\t", 2), ("change\ta\npass\tf\tc", 2), ("change\ta\nchange\tb", 2)):
            with self.subTest(text=text), self.assertRaisesRegex(rd.Refused, f".rerun line {line}:"):
                rr.read(text, ".rerun")
        self.assertEqual(rr.read("", ".rerun"), rr.Rerun())


class Cli(unittest.TestCase):
    """The CLI in-process (main() with stdin and stdout swapped), one worktree for the file."""
    # The worktree's test files, a request's tests.
    TESTS = ("t/a.test.sh", "t/b.test.sh", "t/c.test.sh", "t/own.test.sh", "t/m1.test.sh")

    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.wt = cls.tmp.name
        cls.put("passes.tsv", "h\tc\tt/b.test.sh\tsrc/x.sh\n")
        cls.put("rerun", OLD)

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    @classmethod
    def put(cls, name, text):
        with open(os.path.join(cls.wt, name), "w", encoding="utf-8") as f:
            f.write(text)

    def run_cli(self, cmd, req):
        out, err = io.StringIO(), io.StringIO()
        stdin = io.StringIO(req if isinstance(req, str) else json.dumps(req))
        with mock.patch.object(sys, "stdin", stdin), contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = cli.main([cmd])
        return rc, out.getvalue(), err.getvalue()

    def test_rerun_prints_the_list_or_fails_with_why(self):
        # Catches a .rerun the CLI writes in another order or with `off` lines, and a failure with no why or exit.
        w = self.wt
        req = {"rerun": f"{w}/rerun", "change": "id2", "head": "h1", "tree": "t2", "changed": ["src/x.sh"],
               "status": [["M", "src/x.sh"]], "passes": f"{w}/passes.tsv", "tests": self.TESTS}
        self.assertEqual(self.run_cli("rerun", req), (0, OLD.replace("change\tid1\nbase\th1\ntree\tt1\n",
                         "change\tid2\nbase\th1\ntree\tt2\ntested\tt1\n").replace("off\tt/c.test.sh\tfour\n", "")
                         + "changed\tsrc/x.sh\n", ""))
        self.assertEqual(self.run_cli("rerun", req | {"rerun": f"{w}/none"})[0::2],
                         (1, "no list of what the last run passed\n"))
        self.assertEqual(self.run_cli("rerun", "[]")[0], 3)
        # Bug caught: a request with no test files of the engine's read each path as no test file, in silence.
        for bad in ({k: v for k, v in req.items() if k != "tests"}, req | {"tests": "t/b.test.sh"}):
            with self.subTest(tests=bad.get("tests")):
                self.assertEqual(self.run_cli("rerun", bad)[0::2], (3, "testsel: the request: tests is no list of strings\n"))
        self.assertEqual(self.run_cli("nope", "{}")[0], 3)


if __name__ == "__main__":
    unittest.main()

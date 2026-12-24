# SPDX-License-Identifier: Apache-2.0
"""pylib/testsel: the selection math of a card's tests, each function against what its shell twin gives. Run by
conveyor/unit/unit.sh when a module named below changes (PYTHONPATH=conveyor python3 -S -m unittest), or from the
repository's root: python3 -S -m unittest conveyor/pylib/tests/test_testsel.py."""
# unit: conveyor/pylib/testsel/__init__.py
# unit: conveyor/pylib/testsel/__main__.py
# unit: conveyor/pylib/testsel/readers.py
# unit: conveyor/pylib/testsel/rerun.py
# unit: conveyor/pylib/testsel/select.py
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
sl = importlib.import_module("pylib.testsel.select")
rd = importlib.import_module("pylib.testsel.readers")
rr = importlib.import_module("pylib.testsel.rerun")
cli = importlib.import_module("pylib.testsel.__main__")

X = "conveyor/lib/x.sh"
RUNNER = "conveyor/conveyor.test.sh"
MAP = [{"sha": "a" * 40}, {"testfile": 1, "path": "conveyor/tests/a.test.sh"}, {"testfile": 2, "path": RUNNER},
       {"unit": 10, "testfile": 1}, {"unit": 11, "testfile": 2, "case": "alpha"},
       {"unit": 12, "testfile": 2, "case": "beta"},
       {"file": X, "fn": "f", "sum": "s1", "units": [11, 10, 11]}, {"file": X, "fn": "g", "sum": "s2", "units": [12]},
       {"file": X, "fn": "f", "sum": "s0", "units": [12]}]


def rows(extra=()):
    return sl.read_map("\n".join(json.dumps(r) for r in [*MAP, *extra]), "coverage.jsonl")


class Coverage(unittest.TestCase):
    def test_units_become_cases_once_in_map_order(self):
        # Bug caught: a unit listed twice ran its case twice, and a whole-file unit lost its file.
        self.assertEqual(sl.cov_units(rows(), X, ["f"])[:2], [("f", RUNNER, "alpha"), ("f", "conveyor/tests/a.test.sh", "")])
        # The changed lines' units (covlines' LOV) stand for the function's.
        self.assertEqual(sl.cov_units(rows(), X, ["f"], {"f": [12]}), [("f", RUNNER, "beta")])
        # Each unit names the function whose row selected it first in the map (g's row is before f's second row).
        # Bug caught: units with no function, so covof refused each of them and the why file (CONVEYOR_TEST_WHY)
        # named no function for any test file.
        self.assertEqual(sl.cov_units(rows(), X, ["f", "g"])[2], ("g", RUNNER, "beta"))

    def test_a_map_that_lists_no_case_is_not_held(self):
        # Bug caught: a function with no case selected nothing, where the rules after the map pick.
        for extra in ([], [{"file": X, "fn": "h", "sum": "s", "units": []}]):
            with self.subTest(extra=extra), self.assertRaises(sl.NotHeld):
                sl.cov_units(rows(extra), X, ["h"])

    def test_a_line_whose_numbers_cannot_be_trusted_is_refused_naming_it(self):
        # Catches E9 (#2193): a merged map (a number named twice) or a unit the map does not name was left out with
        # no word of its line (NotHeld, which the selector does not report), so the user could not find it.
        for extra, fns, why in (([{"unit": 11, "testfile": 1}], ["f"], "unit number 11 is named twice"),
                                ([{"testfile": 2, "path": "b"}], ["f"], "test file number 2 is named twice"),
                                ([{"file": X, "fn": "h", "sum": "s", "units": [99]}], ["h"],
                                 "unit 99 of h names no test file")):
            with self.subTest(why=why), self.assertRaisesRegex(rd.Refused, f"^coverage.jsonl line 10: {why}"):
                sl.cov_units(rows(extra), X, fns)

    def test_units_of_another_shape_are_refused_naming_the_line(self):
        # Catches E2 (#2193): a row's units as a string ("11") were read as its characters, so the map selected unit 1
        # alone where the bash selector held no map; and a line row so, or one with no line number or no units.
        with self.assertRaisesRegex(rd.Refused, "coverage.jsonl line 10: the units of h are no list"):
            sl.cov_units(rows([{"file": X, "fn": "h", "sum": "s", "units": "11"}]), X, ["h"])
        q = {"f": {"lines": [6], "lo": 1, "hi": 9}}
        for bad in ({"file": X, "fn": "f", "line": 6, "units": "7"}, {"file": X, "fn": "f", "line": 6, "units": [True]},
                    {"file": X, "fn": "f", "line": "6", "units": [7]}, {"file": X, "fn": "f", "line": 6}):
            with self.subTest(bad=bad), self.assertRaisesRegex(rd.Refused, "coverage.jsonl line 10: "):
                sl.line_units(rows([bad]), X, q, {})

    def test_coverage_drift_marks_a_row_whose_sum_moved(self):
        # Bug caught: a row traced on another version of the function stood as current, so the map picked the file.
        self.assertEqual(sl.cov_stale(rows(), X, ["f", "g"], {"f": "s9", "g": "s2"}), ["f"])
        # The first row of a function counts (s1, not s0); main's comment-only edits (COVSAME) are not drift; an
        # added function (no old sum) never is.
        self.assertEqual(sl.cov_stale(rows(), X, ["f", "new"], {"f": "s1"}), [])
        self.assertEqual(sl.cov_stale(rows(), X, ["f"], {"f": "s9"}, same=["f"]), [])
        self.assertEqual(sl.cov_stale([], X, ["f"], {"f": "s1"}), ["f"])

    def test_read_map_refuses_a_line_it_does_not_know(self):
        # Catches a map line that is no object being skipped in silence, so a broken map still picked tests.
        for text, line in (('{"sha": "x"}\nnot json', 2), ('\n[1, 2]', 2)):
            with self.subTest(text=text), self.assertRaisesRegex(rd.Refused, f"coverage.jsonl line {line}:"):
                sl.read_map(text, "coverage.jsonl")

    def test_changed_lines_inside_the_function_only(self):
        # Catches a hunk outside the function, or a pure addition's place, read as a changed line of it.
        # A pure addition (count 0) touches the line before its place and the one after.
        self.assertEqual(sl.changed_lines([(3, None), (8, 0), (30, 2)], 5, 20), [8, 9])
        self.assertEqual(sl.changed_lines([], 5, 20), [])

    def test_lines_at_follows_main_comment_hunks_and_stops_at_code(self):
        # Bug caught: two comment lines main added above the function moved every line, so no row matched.
        self.assertEqual(sl.lines_at([(2, 0, 3, 2, False)], 10, 20, [12]), (8, 18, [10]))
        # A line of a comment hunk main added stands half a line after the line before it.
        self.assertEqual(sl.lines_at([(11, 0, 12, 1, False)], 10, 20, [12])[2], [11.5])
        self.assertIsNone(sl.lines_at([(14, 1, 15, 1, True)], 10, 20, [12]))
        self.assertEqual(sl.lines_at([(40, 1, 40, 1, True)], 10, 20, [12]), (10, 20, [12]))


HUB = [{"file": X, "fn": "f", "line": 5, "units": list(range(100, 100 + sl.HUB + 1))},
       {"file": X, "fn": "f", "line": 6, "units": [7]}, {"file": X, "fn": "f", "line": 7, "units": [8]},
       {"file": X, "fn": "g", "line": 6, "units": [9]}]


class HubLines(unittest.TestCase):
    def units(self, lines, guards, hub=None):
        q = {"f": {"lines": lines, "lo": 1, "hi": 9}}
        return sl.line_units(rows(hub or HUB), X, q, guards).get("f")

    def test_a_hub_line_stands_as_the_lines_its_condition_guards(self):
        # Bug caught: a change to a condition most cases run selected some 200 files.
        self.assertEqual(self.units([5], {"5": [6, 7]}), {"u": [7, 8], "b": True})

    def test_a_hub_line_keeps_its_units_without_guarded_rows_or_guard(self):
        # Catches a cap that ran no case: a hub line whose guarded lines have no rows, or no guard, keeps its units.
        whole = list(range(100, 100 + sl.HUB + 1))
        self.assertEqual(self.units([5], {"5": [9]}), {"u": whole, "b": False})
        self.assertEqual(self.units([5], {}), {"u": whole, "b": False})
        # At the cap itself (not more than HUB units) the line is no hub line.
        hub = [{"file": X, "fn": "f", "line": 5, "units": list(range(sl.HUB))}, *HUB[1:]]
        self.assertEqual(self.units([5], {"5": [6]}, hub)["u"], list(range(sl.HUB)))

    def test_a_line_with_no_row_stands_as_its_neighbours(self):
        # Catches a changed line with no row of its own (a line main moved half a line) selecting no case.
        self.assertEqual(self.units([8], {}), {"u": [8], "b": False})
        self.assertEqual(self.units([6.5], {}), {"u": [7, 8], "b": False})
        self.assertIsNone(sl.line_units(rows(HUB), X, {"f": {"lines": [5], "lo": 20, "hi": 30}}, {}).get("f"))


class Narrowing(unittest.TestCase):
    """.conveyor/test-changed.sh's narrowing decisions (narrowpy, #2193), each as its bash twin made it."""

    def test_a_linked_case_file_runs_by_the_maps_cases_only_when_the_map_stands_for_it(self):
        # Catches pickend's rule (issue 1829) lost: a linked case file ran by the map's cases though a file that links
        # it was not picked by the map, a case of it is not in the map, or it is not there; or ran whole when it could.
        a, b, c, d = (f"conveyor/tests/{x}.test.sh" for x in "abcd")
        linked = {a: {"by": [X], "cases": ["alpha", "beta"]}, b: {"by": [X, "y.sh"], "cases": ["alpha"]},
                  c: {"by": [X], "cases": ["alpha", "gamma"]}, d: {"by": [X], "cases": None}}
        read = []
        self.assertEqual(sl.linked_whole(linked, [X], lambda: read.append(1) or sl.runner_cases(rows())), [b, c, d])
        self.assertEqual(read, [1], "the map is read once")
        # A map that holds no case of the runner narrows none, and one no file can narrow by is not read.
        self.assertEqual(sl.linked_whole({a: linked[a]}, [X], set), [a])
        self.assertEqual(sl.linked_whole({b: linked[b]}, [X], lambda: self.fail("read")), [b])

    def test_cnarrow_holds_only_for_a_map_selection_with_no_whole_area_or_runner(self):
        # Catches issue 1723's cnarrow lost (a map's selection that never narrowed a card's run) or set where the
        # selection holds a whole area or the whole runner (the engine's cap then ran past every linked file).
        self.assertTrue(sl.case_narrow(True, False, False, []))
        self.assertTrue(sl.case_narrow(True, False, True, ["c1"]))
        for args in ((False, False, False, []), (True, True, False, []), (True, False, True, [])):
            with self.subTest(args=args):
                self.assertFalse(sl.case_narrow(*args))

    def test_a_file_main_changed_brings_only_the_runner_cases_both_select(self):
        # Catches freshen running a case main's file selects that the change's own selection does not hold.
        self.assertEqual(sl.fresh_cases(["z", "b", "a"], ["a", "b", "c"]), ["a", "b"])
        self.assertIsNone(sl.fresh_cases(["z"], ["a"]))
        self.assertEqual(sl.fresh_cases([], ["a", "b"]), ["a", "b"])
        self.assertEqual(sl.fresh_cases(["z"], []), ["z"])


LAST = {"t/a.test.sh":["src/x.sh", "src/y.sh"], "t/b.test.sh": ["src/"],
        "conveyor/tests/c.test.sh": ["conveyor/lib/z.sh", "conveyor/tests/d.test.sh", "e.txt"],
        "t/big.test.sh": ["src/x.sh", "a", "b", "c"]}
# The test files of LAST, as the engine's testpaths() gives them in each request (cachetests()).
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

    def test_a_test_file_of_any_type_brings_no_reader_and_keeps_its_link(self):
        # Bug caught: an edit to hooks/sources.test.tsx picked each test whose pass read it (a fixture copy of hooks/), and
        # its link to such a test was dropped, as only .test.sh, .test.mjs and .test.py named a test file.
        last = {"t/v.test.sh": ["hooks/sources.test.tsx", "hooks/u.test.d.ts", "hooks/s.tsx"]}
        tests = {"t/v.test.sh", "hooks/sources.test.tsx", "hooks/u.test.d.ts"}
        for p in ("hooks/sources.test.tsx", "hooks/u.test.d.ts"):
            with self.subTest(changed=p):
                self.assertEqual(rd.readers([("M", p)], last, 3, tests), [])
        self.assertEqual(rd.readers([("M", "hooks/s.tsx")], last, 3, tests), ["t/v.test.sh"])
        links = {"hooks/sources.test.tsx": ["t/v.test.sh"], "hooks/s.tsx": ["t/v.test.sh"]}
        self.assertEqual(sl.links_live(links, ["t/v.test.sh"], tests),
                         {"hooks/sources.test.tsx": ["t/v.test.sh"], "hooks/s.tsx": []})

    def test_a_test_file_is_one_the_projects_patterns_match_not_one_by_its_name(self):
        # Bug caught: readers() and links_live() told a test file by a private rule (<name>.test.<type>), not the
        # pack's tests.patterns (testpaths()): conveyor/pylib/tests/test_testsel.py, a test file by the default
        # patterns, brought t/v.test.sh, whose pass read it, and lost its link to it; and x.test.sh, which the
        # patterns do not match, brought no reader.
        py = "conveyor/pylib/tests/test_testsel.py"
        last = {py: [py, "conveyor/pylib/testsel/readers.py"], "t/v.test.sh": [py, "conveyor/pylib/testsel/readers.py", "x.test.sh"]}
        tests = {py, "t/v.test.sh"}
        self.assertEqual(rd.readers([("M", py)], last, 3, tests), [py])
        self.assertEqual(rd.readers([("M", "x.test.sh")], last, 3, tests), ["t/v.test.sh"])
        self.assertEqual(rd.readers([("M", "conveyor/pylib/testsel/readers.py")], last, 3, tests), [py, "t/v.test.sh"])
        self.assertEqual(sl.links_live({py: ["t/v.test.sh"], "x.test.sh": ["t/v.test.sh"]}, ["t/v.test.sh"], tests),
                         {py: ["t/v.test.sh"], "x.test.sh": []})

    def test_lines_on_record_narrow_a_reader_of_an_edited_file(self):
        # Bug caught: each page test that read a script ran for a change to one function none of them ran.
        rec = {("t/a.test.sh", "src/x.sh"): ("b1", "3-5", "5")}
        for h, want in (([(10, 1, 1)], []), ([(4, 1, 1)], ["t/a.test.sh"]), ([(5, 0, 2)], ["t/a.test.sh"]),
                        ([(7, 0, 2)], []), (None, ["t/a.test.sh"])):
            with self.subTest(hunks=h):
                self.assertEqual(rd.readers([("M", "src/x.sh")], LAST, 3, TESTS, rec,{"src/x.sh\tb1": h}), want)
        self.assertEqual(rd.readers([("M", "src/x.sh")], LAST, 3, TESTS, rec,{}), ["t/a.test.sh"])
        self.assertEqual(rd.ran_lines([("t", "s", "b", "3-", "")], {"s\tb": [(3, 1, 1)]}), ["t"])

    def test_moved_lines_follow_the_hunks_and_cover_each_line_of_a_hunk_that_touches_them(self):
        # Bug caught: a row a hunk touched (a fix of whitespace alone keeps its pass) stayed of the old blob, and a
        # moved row that claimed fewer lines than the test ran would keep a pass that a later change near them breaks.
        # Bug also caught: mapping an equal-count hunk (-3,2 +4,2) 1-to-1 left out a code line that moved from old
        # line 4 to new line 4 (when old line 3 was a comment removed and a blank added after), dropping coverage.
        hs = rd.hunks("K\ts\tb\n@@ -1,0 +2 @@\n@@ -3 +4,2 @@\n@@ -6 +6,0 @@\nK\tu\tc\n!\nK\teq\tb\n@@ -1,0 +2 @@\n@@ -3,2 +4,2 @@\n", "the hunks")
        rows = [("v", "s", "b", "8-9", "-"), ("w", "s", "b", "2-3", "6"), ("x", "u", "c", "1", "1"), ("y", "eq", "b", "4-6", "4-6")]
        self.assertEqual(rd.moved_lines(rows, hs), [("9-10", "-"), ("3-5", "7"), None, ("4-7", "4-7")])

    def test_the_files_refuse_lines_they_do_not_know(self):
        # Catches a short or long line of the passes, the lines or the hunks read as another file's, unnamed.
        with self.assertRaisesRegex(rd.Refused, "testpasses.tsv line 2:"):
            rd.passes("h\tc\tt/a.test.sh\tsrc/x.sh\nh\tc", "testpasses.tsv")
        with self.assertRaisesRegex(rd.Refused, "testlines.tsv line 1:"):
            rd.testlines("t\ts\tb\t1-2\t-\textra", "testlines.tsv")
        with self.assertRaisesRegex(rd.Refused, "d line 1:"):
            rd.hunks("@@ -1 +1 @@", "d")
        self.assertEqual(rd.hunks("K\ts\tb\n@@ -3,0 +4,2 @@\n@@ -9 +11 @@\nK\ts\tc\n!", "d"),
                         {"s\tb": [(3, 0, 2), (9, 1, 1)], "s\tc": None})
        self.assertEqual((rd.passes("", "p"), rd.testlines("", "t")), ({}, {}))
        # Catches a row that names its run's tree (lib/testlines.sh lineskeep()) refused, or a sixth field of another
        # shape read as one, unnamed.
        self.assertEqual(rd.testlines("t\ts\tb\t1-2\t-\t" + "a" * 40, "t"), {("t", "s"): ("b", "1-2", "-")})
        with self.assertRaisesRegex(rd.Refused, "testlines.tsv line 3:"):
            rd.testlines("t\ts\tb\t1-2\t-\n\nt\ts\tb\t1-2\t-\t" + "a" * 39, "testlines.tsv")

    def test_the_reader_cap_keeps_runners_out_and_recent_failures_first(self):
        # Bug caught: a change to a rules file every mock-card case reads added 36 files to one card.
        got = sl.read_cap(["./r.sh", "t1", "t2", "t3"], ["r.sh"], 2, ["t3", "gone"], ["t1"])
        self.assertEqual(got, {"runners": ["./r.sh"], "add": ["t3", "t1"], "out": ["t2"], "links": 1, "all": 3})
        self.assertEqual(sl.read_cap(["t1"], [], 2, [], [])["out"], [])
        self.assertEqual(sl.read_cap([], [], 2, [], [])["add"], [])

    def test_readers_in_adds_new_readers_and_runs_listed_partial_ones_whole(self):
        # Catches E7 (#2193): readersin()'s math (lib/testlist.sh) stayed in bash. A reader not on the list is added,
        # one on it with only some cases runs whole, one on it whole stays so; a file gone or a NOCASEOFF one is left
        # out; a change to a shared file (lib.sh) brings no reader and is named in shared.
        rs = {"a.test.sh", "b.test.sh", "c.test.sh", "gone.test.sh", "n.test.sh"}
        got = cli._readers_in([("M", "e.txt"), ("M", "lib.sh")], ["lib.sh", "z"], {"x": []},
                              lambda ch: rs if ch == [("M", "e.txt")] else set(), lambda p: p != "gone.test.sh",
                              {"n.test.sh"}, ["b.test.sh", "c.test.sh"], ["b.test.sh"])
        self.assertEqual(got, {"readers": sorted(rs), "shared": ["lib.sh"], "add": ["a.test.sh"],
                               "whole": ["b.test.sh"], "read": True})
        # Each change shared: no reader, not read (readersin() returns); no passes or no change: None.
        self.assertEqual(cli._readers_in([("M", "lib.sh")], ["lib.sh"], {"x": []}, lambda ch: rs, bool, set(), [], []),
                         {"readers": [], "shared": ["lib.sh"], "add": [], "whole": [], "read": False})
        self.assertIsNone(cli._readers_in([("M", "e.txt")], [], {}, lambda ch: rs, bool, set(), [], []))
        self.assertIsNone(cli._readers_in([], [], {"x": []}, lambda ch: rs, bool, set(), [], []))


LINKS = {"src/x.sh": ["t/a.test.sh", "t/gone.test.sh", "t/a.test.sh#bad case", "t/c.test.sh#one", 7],
         "conveyor/tests/*.test.sh": ["t/count.test.sh#fnclash"], "t/count.test.sh": ["t/count.test.sh"],
         "main:src/m.sh": ["t/a.test.sh", "t/gone.test.sh"], "odd": "t/a.test.sh"}
HAVE = {"t/a.test.sh", "t/c.test.sh", "t/count.test.sh", "x1", "x2"}


class Links(unittest.TestCase):
    def test_links_to_matches_globs_and_drops_self_gone_and_odd_links(self):
        # Catches a * key that crossed a / (each nested file got the link) and a bad case link run as a file.
        warned = []
        got = sl.links_to(LINKS, ["src/x.sh"], HAVE.__contains__, warned.append)
        self.assertEqual(got, [("t/a.test.sh", "src/x.sh"), ("t/c.test.sh#one", "src/x.sh")])
        self.assertIn("t/a.test.sh#bad case", warned[0])
        self.assertEqual(sl.links_to(LINKS, ["conveyor/tests/q.test.sh"], HAVE.__contains__, warned.append),
                         [("t/count.test.sh#fnclash", "conveyor/tests/*.test.sh")])
        self.assertEqual(sl.links_to(LINKS, ["conveyor/tests/s/q.test.sh", "t/count.test.sh", "odd"],
                                     HAVE.__contains__, warned.append), [])

    def test_links_to_double_star_part_matches_any_depth(self):
        # Catches #3175: src/x/** linked no file 7 folders deep (a key matched within one folder only), a * that
        # began to cross a / with it, and a key with ** inside a part (a/b**) read as a glob rather than named.
        links = {"src/x/**": ["t/a.test.sh"], "src/y/*": ["t/c.test.sh"], "**/k.ts": ["x1"], "a/b**": ["x2"]}
        warned = []
        self.assertEqual(sl.links_to(links, ["src/x/a/b/c/d/e/f/g/probe.ts", "src/y/a/b.ts", "q/r/k.ts", "a/bc"],
                                     HAVE.__contains__, warned.append),
                         [("t/a.test.sh", "src/x/**"), ("x1", "**/k.ts")])
        self.assertEqual(len(warned), 1)
        self.assertIn("the key a/b** has ** inside a path part", warned[0])
        # Catches a run of ** parts at the end that could not all match zero parts: README.md/**/** left out README.md,
        # which README.md/** links.
        self.assertEqual(sl.links_to({"README.md/**/**": ["t/a.test.sh"]}, ["README.md"], HAVE.__contains__, warned.append),
                         [("t/a.test.sh", "README.md/**/**")])

    def test_links_live_keeps_a_glob_keys_link_after_a_pass(self):
        # Catches links_live() dropping src/x/**'s link to a test with a pass on record: a file added under src/x, which
        # no pass read, then got no test. A key whose ** is inside a part (a/b**) names one file, so its link still goes.
        live = sl.links_live({"src/x/**": ["t/a.test.sh"], "src/x/*": ["t/a.test.sh"], "a/b**": ["t/a.test.sh"]},
                             ["t/a.test.sh"], {"t/a.test.sh"})
        self.assertEqual(live, {"src/x/**": ["t/a.test.sh"], "src/x/*": ["t/a.test.sh"], "a/b**": []})

    def test_links_live_drops_a_link_a_pass_rules_out(self):
        # Catches #1829: a link to a test file whose last pass did not read the linked file ran it anyway.
        live = sl.links_live({"src/x.sh": ["t/a.test.sh", "t/b.test.sh"], "conveyor/lib/l.sh": ["conveyor/tests/e.test.sh"],
                              "main:src/x.sh": ["t/a.test.sh"], "t/u.test.sh": ["t/a.test.sh"], "k": "v"},
                             ["t/a.test.sh", "conveyor/tests/e.test.sh"], {"t/a.test.sh", "t/u.test.sh", "conveyor/tests/e.test.sh"})
        self.assertEqual(live, {"src/x.sh": ["t/b.test.sh"], "conveyor/lib/l.sh": ["conveyor/tests/e.test.sh"],
                                "main:src/x.sh": ["t/a.test.sh"], "t/u.test.sh": ["t/a.test.sh"], "k": "v"})

    def test_case_links_run_alone_unless_a_link_names_the_file_whole(self):
        # Catches a case link that ran its whole file, and a file a link names whole cut to one case.
        pairs = [("t/c.test.sh#one", "k"), ("t/c.test.sh#two", "k"), ("t/d.test.sh#x", "k")]
        self.assertEqual(sl.change_cases(pairs), [("t/c.test.sh", "one"), ("t/c.test.sh", "two"), ("t/d.test.sh", "x")])
        self.assertEqual(sl.change_cases([*pairs, ("t/c.test.sh", "k")], ["t/d.test.sh"]), [])
        self.assertEqual(sl.change_links(pairs, ["t/d.test.sh"]), ["t/c.test.sh"])
        self.assertEqual(sl.main_links(LINKS, ["src/m.sh", "src/none.sh"], HAVE.__contains__), ["t/a.test.sh"])

    def test_main_links_match_a_glob_key(self):
        # Catches main_links() looking a main: key up as the changed path alone (self-heals list): main:src/x/** gave
        # src/x/a/b.ts no test, while main:src/x/* still stays in one folder.
        links = {"main:src/x/**": ["t/a.test.sh"], "main:src/y/*": ["t/c.test.sh"]}
        self.assertEqual(sl.main_links(links, ["src/x/a/b.ts", "src/y/a/b.ts"], HAVE.__contains__), ["t/a.test.sh"])


FS = ["l1", "l2", "l3"]


class Caps(unittest.TestCase):
    def test_a_narrowed_list_runs_what_it_selects_under_three_times_the_cap(self):
        # Bug caught: a change to a line most cases run, in builder(), ran some 200 files.
        got = sl.sel_first(FS, ["l2", "x1", "x2", "l1"], False, [], [], HAVE.__contains__, 1, ["x2"])
        self.assertEqual(got, {"files": ["x2", "l2", "l1", "l3"], "seln": 3, "selall": True, "out": ["x1"]})
        # A file only a dead link gives (off) is not added.
        got = sl.sel_first(FS, ["l2", "x1", "l1"], False, [], ["x1"], HAVE.__contains__, 1, [])
        self.assertEqual(got, {"files": ["l2", "l1", "l3"], "seln": 2, "selall": True, "out": []})

    def test_a_list_that_narrows_nothing_adds_no_unlinked_file(self):
        # Bug caught: a list that kept every linked file (a whole area) ran the files it added that no link gives.
        got = sl.sel_first(FS, ["l3", "l1", "l2", "x1", ""], False, [], [], HAVE.__contains__, 1, [])
        self.assertEqual(got, {"files": ["l3", "l1", "l2"], "seln": 3, "selall": False, "out": []})
        # The card's own file left out narrows nothing; capnarrow does.
        self.assertFalse(sl.sel_first(FS, ["l1", "l2"], False, ["l3"], [], HAVE.__contains__, 1, [])["selall"])
        self.assertTrue(sl.sel_first(FS, ["l1", "l2", "l3"], True, [], [], HAVE.__contains__, 1, [])["selall"])
        self.assertEqual(sl.sel_first(FS, None, True, [], [], HAVE.__contains__, 1, [])["files"], FS)
        self.assertEqual(sl.sel_first([], ["x1"], True, [], [], HAVE.__contains__, 1, [])["files"], [])

    def test_cap_keeps_the_first_then_recent_failures(self):
        # Catches #1723: a file that failed most recently took the place of a file the command selected first.
        self.assertEqual(sl.cap(["a", "b", "c", "d"], 2, ["d", "a"], first=1), ["a", "d"])
        self.assertEqual(sl.cap(["a", "b"], 2, ["b"]), ["a", "b"])
        self.assertEqual(sl.cap(["a", "b", "c"], 2, []), ["a", "b"])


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
    # The worktree's test files, a request's tests (cachetests()).
    TESTS = ("t/a.test.sh", "t/b.test.sh", "t/c.test.sh", "t/own.test.sh", "t/m1.test.sh")

    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.wt = cls.tmp.name
        for f in cls.TESTS:
            os.makedirs(os.path.dirname(os.path.join(cls.wt, f)), exist_ok=True)
            open(os.path.join(cls.wt, f), "w").close()
        hub = list(range(100, 100 + sl.HUB + 1))
        cls.put("cov.jsonl", "\n".join(json.dumps(r) for r in (
            {"testfile": 1, "path": "t/c.test.sh"}, {"unit": 1, "testfile": 1, "case": "history"},
            {"unit": 2, "testfile": 1, "case": "other"}, {"file": "src/h.sh", "fn": "f", "sum": "s", "units": [1, 2]},
            {"file": "src/h.sh", "fn": "f", "line": 5, "units": hub},
            {"file": "src/h.sh", "fn": "f", "line": 6, "units": [1]})))
        cls.put("links.json", json.dumps({"src/x.sh": ["t/a.test.sh", "t/c.test.sh#one"]}))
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

    def test_select_prints_the_testlist_object(self):
        # Catches the CLI losing a step's file (a link, a reader, a case link) or the .testlist keys the Board reads.
        w = self.wt
        rc, out, err = self.run_cli("select", {"worktree": w, "changes": [["M", "src/x.sh"]], "fs": ["t/a.test.sh"],
                                               "links": f"{w}/links.json", "passes": f"{w}/passes.tsv",
                                               "by": {"by": "map", "age": 3}, "cardFiles": 5, "tests": self.TESTS})
        self.assertEqual(rc, 0, err)
        got = json.loads(out)
        why = got.pop("why")
        self.assertEqual(got, {"mode": "changed", "files": 3, "by": "map", "age": 3, "reasons": {
            "t/a.test.sh": "link:src/x.sh", "t/b.test.sh": "reader:src/x.sh", "t/c.test.sh": "link:src/x.sh"},
            "cases": [{"file": "t/c.test.sh", "case": "one"}]})
        self.assertTrue(why.startswith("the change adds or changes no test file, so the cap chose 1 of the 1 "), why)

    def select(self, **req):
        rc, out, err = self.run_cli("select", {"worktree": self.wt, "cardFiles": 5, "tests": self.TESTS} | req)
        self.assertEqual(rc, 0, f"{req}: {err}")
        return json.loads(out)

    def test_coverage_cases_are_listed_with_the_hub_line_rule(self):
        # Catches E1: the map's cases were lost, so its file ran whole; a change to a hub line (5) the guarded line 6
        # stands for selects `history` alone, not `other`.
        got = self.select(changes=[["M", "src/h.sh"]], fs=["t/a.test.sh"], coverage={"map": f"{self.wt}/cov.jsonl",
                          "files": [{"file": "src/h.sh", "fns": ["f"], "ranges": {"f": [4, 8]}, "hunks": [[5, 1]],
                                     "main": [], "guards": {"5": [6]}}]})
        self.assertEqual((got["reasons"], got["cases"]), ({"t/c.test.sh": "cov:src/h.sh", "t/a.test.sh": "cov:src/h.sh"},
                                                          [{"file": "t/c.test.sh", "case": "history"}]))

    def test_coverage_cases_of_a_linked_file_are_kept(self):
        # Catches the CLI listing a file whole, its map cases dropped, when a link of the change also names it (its
        # reason link:, not cov:), as .conveyor/test-changed-lines.test.sh's linked a.test.sh runs only c01 and c02.
        # A link of main's (mainChanged) still lists it whole: main's change is not in the map's cases.
        self.put("hlinks.json", json.dumps({"src/h.sh": ["t/c.test.sh"], "main:src/m.sh": ["t/c.test.sh"]}))
        cov = {"map": f"{self.wt}/cov.jsonl", "files": [{"file": "src/h.sh", "fns": ["f"], "ranges": {"f": [4, 8]},
                                                         "hunks": [[5, 1]], "main": [], "guards": {"5": [6]}}]}
        req = {"changes": [["M", "src/h.sh"]], "fs": ["t/a.test.sh"], "coverage": cov, "links": f"{self.wt}/hlinks.json"}
        got = self.select(**req)
        self.assertEqual((got["reasons"]["t/c.test.sh"], got["cases"]), ("link:src/h.sh", [{"file": "t/c.test.sh", "case": "history"}]))
        os.makedirs(os.path.join(self.wt, "src"), exist_ok=True)
        open(os.path.join(self.wt, "src/m.sh"), "w").close()
        got = self.select(**req, mainChanged=["src/m.sh"])
        self.assertEqual((got["reasons"].get("t/c.test.sh"), got.get("cases", [])), ("link:src/h.sh", []), got)

    def test_cov_gives_covof_its_units_rules_and_drift(self):
        # Catches covof's math (.conveyor/test-changed.sh covpy) losing the hub line's branch rule, the drift of a row
        # whose sum moved, or a map said to hold a function it lists no case for.
        req = {"map": f"{self.wt}/cov.jsonl", "file": "src/h.sh", "fns": ["f"], "old": ["f"], "sums": {"f": "s2"},
               "ranges": {"f": [4, 8]}, "hunks": [[5, None]], "main": [], "guards": {"5": [6]}}
        rc, out, err = self.run_cli("cov", req)
        self.assertEqual((rc, json.loads(out)), (0, {"lines": ["f"], "branch": ["f"], "same": ["f"], "held": True,
                                                     "units": [["f", "t/c.test.sh", "history"]], "stale": []}), err)
        self.assertEqual(json.loads(self.run_cli("cov", req | {"ranges": {}})[1]), {
            "lines": [], "branch": [], "same": [], "held": True,
            "units": [["f", "t/c.test.sh", "history"], ["f", "t/c.test.sh", "other"]], "stale": ["f"]})
        self.assertEqual(json.loads(self.run_cli("cov", req | {"fns": ["g"], "ranges": {}})[1]),
                         {"lines": [], "branch": [], "same": [], "held": False, "why": "src/h.sh: the map lists no case for g"})

    def test_narrow_answers_each_decision_and_refuses_a_request_it_does_not_know(self):
        # Catches the CLI test-changed.sh's narrowpy runs dropping a decision's key, or reading a request of another
        # shape (cases as one string) as one it knows.
        rc, out, err = self.run_cli("narrow", {
            "linked": {"map": f"{self.wt}/cov.jsonl", "picked": ["src/h.sh"],
                       "files": {"t/x.test.sh": {"by": ["src/h.sh"], "cases": ["history"]}}},
            "cnarrow": {"covsel": True, "areawhole": False, "runner": False, "cases": []},
            "fresh": {"cases": ["b", "a"], "full": ["a"]}})
        self.assertEqual((rc, json.loads(out)), (0, {"whole": ["t/x.test.sh"], "cnarrow": True, "cases": ["a"]}), err)
        rc, out, err = self.run_cli("narrow", {"fresh": {"cases": "a b", "full": []}})
        self.assertEqual((rc, out, err), (3, "", "testsel: the request: fresh cases is no list of strings\n"))

    def test_the_cards_own_files_run_first_with_their_changed_cases(self):
        # Catches E2: the card's own test file, given by the map too, was left off the list. Catches E4: the list of a
        # card with own files said testsel()'s by: "map" and its map age, where listcmd() says by: "own" with no age.
        got = self.select(changes=[["A", "t/own.test.sh"], ["M", "s.txt"]], own=["t/own.test.sh"], by={"by": "map", "age": 3},
                          owncases={"t/own.test.sh": ["one"]}, testPaths=["t/own.test.sh"], fs=["t/own.test.sh", "t/m1.test.sh"])
        self.assertEqual(got, {"mode": "changed", "files": 2, "by": "own",
                               "reasons": {"t/own.test.sh": "own", "t/m1.test.sh": "cov:s.txt"},
                               "cases": [{"file": "t/own.test.sh", "case": "one"}],
                               "why": "the card ran 1 changed case of 1 test file, and 1 more test file for the other"
                                      " files that the change touches"})

    def test_the_commands_also_files_run_with_their_cases(self):
        # Catches E3: a page change's tests that only the changed-tests command names (CONVEYOR_TEST_ALSO) were lost.
        got = self.select(changes=[["M", "docs/board.md"]], also=[["t/b.test.sh"], ["t/c.test.sh", "x"], ["t/gone.sh"]])
        self.assertEqual(got, {"mode": "changed", "files": 2, "by": "map",
                               "reasons": {"t/b.test.sh": "also", "t/c.test.sh": "also"},
                               "cases": [{"file": "t/c.test.sh", "case": "x"}],
                               "why": "the card ran 2 test files that the test command names for the change"})
        rc, _, err = self.run_cli("select", {"worktree": self.wt, "also": [["a", "b", "c"]], "tests": self.TESTS})
        self.assertEqual(rc, 3, err)
        self.assertIn("also line 1", err)

    def test_no_test_and_a_changed_runner_say_why(self):
        # Catches E4: a card with no linked test gave no why, and a changed suite runner no notTests line.
        self.assertEqual(self.select(changes=[["M", "lib/other.js"], ["M", RUNNER]], testRunners=[RUNNER]), {
            "mode": "changed", "files": 0, "by": "map", "why": "no test file is linked to the files the change touches,"
            " so no test ran; the release's whole-suite run covers this change",
            "notTests": [{"file": RUNNER, "why": "the test runner, not a test"}]})

    def test_select_keeps_a_glob_link_for_a_new_file_after_a_recorded_pass(self):
        # Self-heals entry hefd432152512. Bug caught: select() feeds links_live() into links_to(); after t/a.test.sh
        # has a recorded pass that did not read the new file, a glob key (src/x/**) must still select t/a.test.sh for
        # a new file under src/x/, while an exact key (src/x.sh) whose pass did not read it is dropped.
        self.put("glinks.json", json.dumps({"src/x/**": ["t/a.test.sh"], "src/x.sh": ["t/a.test.sh"]}))
        self.put("gpasses.tsv", "h\tc\tt/a.test.sh\tsrc/other.sh\n")
        base = {"links": f"{self.wt}/glinks.json", "passes": f"{self.wt}/gpasses.tsv",
                "fs": ["t/b.test.sh", "t/a.test.sh"], "selected": ["t/b.test.sh"], "cardLinked": 1}
        got = self.select(changes=[["A", "src/x/new.ts"]], **base)
        self.assertEqual(got["reasons"].get("t/a.test.sh"), "link:src/x/**", got)
        dropped = self.select(changes=[["M", "src/x.sh"]], **base)
        self.assertNotIn("t/a.test.sh", dropped["reasons"], dropped)
        # Also via _ownlist() (no fs): the glob link adds t/a.test.sh, while the ruled-out exact key does not.
        own = {"own": ["t/own.test.sh"], "links": base["links"], "passes": base["passes"]}
        self.assertEqual(self.select(changes=[["A", "t/own.test.sh"], ["A", "src/x/new.ts"]], **own)["reasons"],
                         {"t/own.test.sh": "own", "t/a.test.sh": "link:src/x/**"})
        self.assertEqual(self.select(changes=[["A", "t/own.test.sh"], ["M", "src/x.sh"]], **own)["reasons"],
                         {"t/own.test.sh": "own"})

    def test_texts_refuse_a_line_they_do_not_know(self):
        # Catches a note text read from a line of other words, or a text no line sets, made up in silence.
        with self.assertRaisesRegex(rd.Refused, "p line 2:"):
            cli.texts("x\nLINKED='a' X=1", "p")
        with self.assertRaisesRegex(rd.Refused, "p line 1:"):
            cli.texts("LINKED='a", "p")
        with self.assertRaisesRegex(rd.Refused, "p: no line sets NONELINKED"):
            cli.texts("LINKED='a'", "p")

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

# SPDX-License-Identifier: Apache-2.0
"""The snapshot's helpers that do their repeated work once a build (#2951) give what the old ones gave (oldhelpers.py)
for each value of a table of odd values: views.text() and views.enc() (a direct path, else a memo), cardruns.epoch()
(a memo), jqv.jin() (a direct path), and the sort key rowsview.jkey() that sort_by(), group_by() and unique() work out
once for each value in place of rank() and isnum() in each comparison; and the memo emptied at its limit. The whole
snapshot built with the old helpers and the new is in test_snapshot_assemble.py (SameBytes). Run by
conveyor/unit/unit.sh when a module named below changes, or from the repository's root:
python3 -S -m unittest conveyor/pylib/tests/test_snapshot_helpers.py."""
# unit: conveyor/pylib/cardruns.py
# unit: conveyor/pylib/views.py
# unit: conveyor/pylib/rowsview.py
# unit: conveyor/pylib/snapshot/jqv.py
import importlib
import os
import sys
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
cardruns = importlib.import_module("pylib.cardruns")
views = importlib.import_module("pylib.views")
rowsview = importlib.import_module("pylib.rowsview")
jqv = importlib.import_module("pylib.snapshot.jqv")
old = importlib.import_module("pylib.tests.oldhelpers")

# The odd values: the issue's table, and the strings each direct path must leave to the old way (DEL, a lone
# surrogate, a control character), a date that matches the form but is no date, a float equal to a whole number, a
# JSON literal kept as written (Num) and -0.
ODD = ["", 'say "hi" \\ to Zoë', "42", 1.5, -7, 2 ** 70, True, False, None, [], {"a": {"b": [1, None, "x"]}, "": 0},
       "2026-12-05T16:24:48Z", "2026-12-05T16:24:48+00:00", "2026-02-30T00:00:00Z", "del\x7f", "half \ud800", "tab\tend",
       "plain text", 0, 7.0, -7.0, views.Num("1.50"), views.Num("-0"), [1, "1"], [1, 2], [[]], {"a": 1}, {"b": 0}]
NAN = float("nan")


def jsign(a, b):
    """The sign of a against b as the two jq keys order them (< and ==)."""
    ka, kb = rowsview.jkey(a), rowsview.jkey(b)
    return 0 if ka == kb else -1 if ka < kb else 1


class Parity(unittest.TestCase):
    def test_text_and_enc(self):
        """Bug caught: the direct path or the memo writes a string other than json.dumps did (a quote, a backslash, a
        non-ASCII letter, DEL or a lone surrogate written as is), or a whole number, true, false or null otherwise;
        each value twice, so a memo hit is held to it too."""
        for v in ODD * 2:
            if isinstance(v, str):
                self.assertEqual(views.text(v), old.text(v), repr(v))
            self.assertEqual(views.enc(v), old.enc(v), repr(v))

    def test_epoch(self):
        """Bug caught: the memo gives a time other than strptime did (a string with a zone, a date that is no date,
        a value that is no string); each value twice, so a memo hit is held to it too."""
        for v in ODD * 2:
            self.assertEqual(cardruns.epoch(v), old.epoch(v), repr(v))

    def test_jin(self):
        """Bug caught: the direct path finds a value IN a list where jcmp() did not, or not where it did: true and
        1, null and false, "42" and 42, -7 and -7.0, a NaN beside a whole number."""
        for v in ODD:
            for xs in [ODD, [NAN]] + [[x] for x in ODD]:
                self.assertEqual(jqv.jin(v, xs), old.jin(v, xs), f"{v!r} IN {xs!r}")

    def test_sort_key_orders_as_rank_and_isnum(self):
        """Bug caught: the sort key worked out once for a value (jkey()) orders two values otherwise than rank() and
        isnum() in each jcmp() did, so sort_by, group_by or unique give another order or other groups; a NaN, which no
        key orders as jcmp() does, takes the old way."""
        for a in ODD:
            for b in ODD:
                self.assertEqual(jsign(a, b), rowsview.jcmp(a, b), f"{a!r} against {b!r}")
        for xs in (ODD, ODD[::-1], ODD + [NAN, 3, NAN]):
            self.assertEqual(jqv.sort_by(xs), old.sort_by(xs))
            self.assertEqual(jqv.group_by(xs), old.group_by(xs))
            self.assertEqual(rowsview.unique(xs), old.unique(xs))
            self.assertEqual(jqv.sort_by(xs, lambda x: [jqv.jtype(x)]), old.sort_by(xs, lambda x: [jqv.jtype(x)]))

    def test_rows_again_and_versions_sort_by_the_key(self):
        """Bug caught: rows() (the card lines by card), _again() (a rerun's files) and benefit.versions() (an issue's
        edits by time) sorted through jcmp() as a key, so rank() and isnum() ran in each comparison; the comparison
        key is made to fail here, and each must still give jq's order from the key worked out once for each value."""
        def boom(*_):
            raise AssertionError("sorted through jcmp() in each comparison")
        c = {"max": 3, "nodeps": "worktree: none", "yes": "yes", "lintyes": "lintyes", "shut": ("a", "b", "c")}
        lines = [{"card": k, "issue": 1, "step": "picked", "time": f"2026-12-0{d}T00:00:00Z", "result": "ok"}
                 for d, k in ((1, "c3"), (2, "c1"), (3, "c2"), (4, "c1"))]
        test = {"step": "test", "result": "pass", "before": "review", "ranCases": {"b.sh": ["x"]},
                "rerun": {"failures": {"files": [{"file": "c.sh", "cases": [{"name": "y"}]}, {"file": "a.sh", "cases": []}],
                                       "ownLimit": ["b.sh", "a.sh"]}}}
        ed = {"author": {"login": "o"}, "userContentEdits": {"totalCount": 2, "nodes": [
            {"editor": {"login": "late"}, "diff": "2", "deletedAt": None, "editedAt": "2026-12-02T00:00:00Z"},
            {"editor": {"login": "early"}, "diff": "1", "deletedAt": None, "editedAt": "2026-12-01T00:00:00Z"}]}}
        benefit = importlib.import_module("pylib.snapshot.benefit")
        with mock.patch.object(rowsview, "_order", boom), mock.patch.object(jqv, "key", boom), \
                mock.patch.object(benefit, "key", boom, create=True):
            self.assertEqual([r["card"] for r in rowsview.rows(lines, c)], ["c1", "c2", "c3"])
            self.assertEqual(rowsview._again(test), [{"file": "a.sh", "cases": []}, {"file": "b.sh", "cases": ["x"]},
                                                     {"file": "c.sh", "cases": ["y"]}])
            self.assertEqual([v["by"] for v in benefit.versions(ed)], ["early", "late"])


class MemoLimit(unittest.TestCase):
    def test_emptied_at_its_limit(self):
        """Bug caught: the memo of a build grows past its limit (a long history keeps every time string it read), or
        gives a wrong time once it was emptied."""
        m = cardruns.Memo(limit=3)
        self.addCleanup(cardruns.MEMOS.remove, m)
        ts = [f"2026-12-0{d}T00:00:00Z" for d in range(1, 6)]
        with mock.patch.object(cardruns, "EPOCHS", m):
            for t in ts[:3]:
                cardruns.epoch(t)
            self.assertEqual(sorted(m), ts[:3])
            self.assertEqual(cardruns.epoch(ts[3]), old.epoch(ts[3]))
            self.assertEqual(list(m), [ts[3]], "the memo was not emptied at its limit")
            for t in ts:
                self.assertEqual(cardruns.epoch(t), old.epoch(t), t)
            self.assertLessEqual(len(m), 3)


if __name__ == "__main__":
    unittest.main()

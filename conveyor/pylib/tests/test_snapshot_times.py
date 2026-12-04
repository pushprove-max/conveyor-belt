# SPDX-License-Identifier: Apache-2.0
"""The snapshot build's stage times (pylib/snapshot/assemble.py run() and snaptimes(), procs.stage()): with the fact
times=1 one `snaptimes` line on stderr, as commands/snapshot.sh (snappytimes) reads it; with none, nothing. And the
feed's line in snapshot.json.times for a build killed at its limit (watch.snapshot_timed_out, facts.times_add). Run by
conveyor/unit/unit.sh when a module named below changes, or from the repository's root:
python3 -S -m unittest conveyor/pylib/tests/test_snapshot_times.py."""
# unit: conveyor/pylib/snapshot/assemble.py
# unit: conveyor/pylib/snapshot/procs.py
# unit: conveyor/pylib/snapshot/facts.py
# unit: conveyor/pylib/watch.py
import contextlib
import importlib
import io
import os
import re
import sys
import tempfile
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
assemble = importlib.import_module("pylib.snapshot.assemble")
facts = importlib.import_module("pylib.snapshot.facts")
procs = importlib.import_module("pylib.snapshot.procs")
snapfix = importlib.import_module("pylib.tests.snapfix")
watch = importlib.import_module("pylib.watch")

LIMITS = {"fd": 7, "tam": 3, "tdx": 3, "tdl": 60}
TIME = r"[0-9]+\.[0-9]{3}"


class Times(unittest.TestCase):
    def run_(self, record, *extra, raises=None):
        """assemble.run() with a build that times records and rows and gives record, or with raises, raises it in
        a third stage, archive, which run() must raise again: (exit, None when it raised; stdout, stderr)."""
        def build(_f, _err):
            for s in ("records", "rows"):
                with procs.stage(s):
                    pass
            if raises:
                with procs.stage("archive"):
                    raise raises
            return record
        d = tempfile.mkdtemp()
        self.addCleanup(lambda: __import__("shutil").rmtree(d, ignore_errors=True))
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(assemble, "build", build), contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            if raises:
                with self.assertRaises(type(raises)):
                    assemble.run(d, [*snapfix.snapargs(d, d, LIMITS), *extra])
                rc = None
            else:
                rc = assemble.run(d, [*snapfix.snapargs(d, d, LIMITS), *extra])
        return rc, out.getvalue(), err.getvalue()

    def test_line_of_a_build_kept(self):
        """Bug caught: the stages that ran not given, given out of order or not as <stage>=<seconds, 3 decimals>, or
        a stage that did not run (archive here) given: the shell refuses the line, or keeps a wrong stage."""
        rc, out, err = self.run_({"a": 1}, "times=1")
        self.assertEqual((rc, out), (0, '{"a":1}\n'))
        self.assertRegex(err, f"^snaptimes records={TIME} rows={TIME} parts={TIME} write={TIME}\n$")

    def test_line_of_a_build_failed(self):
        """Bug caught: a failed build gives no line (the shell then keeps none of its Python stages), or a write it did
        not make."""
        rc, out, err = self.run_(None, "times=1")
        self.assertEqual((rc, out), (1, ""))
        self.assertRegex(err, f"^snaptimes records={TIME} rows={TIME} parts={TIME}\n$")

    def test_line_of_a_build_that_raises(self):
        """Bug caught: a build that raises (an archive cut short gives EOFError) gives no line, so the failed build's
        line has none of the stages it ran, nor the one it raised in."""
        rc, out, err = self.run_({"a": 1}, "times=1", raises=EOFError("cut short"))
        self.assertEqual((rc, out), (None, ""))
        self.assertRegex(err, f"^snaptimes records={TIME} rows={TIME} archive={TIME} parts={TIME}\n$")

    def test_no_line_without_the_fact(self):
        """Bug caught: the line given to a caller that did not ask (a test's own build, which reads stderr with the
        record), or with times empty."""
        for extra in ((), ("times=",)):
            with self.subTest(extra=extra):
                self.assertEqual(self.run_({"a": 1}, *extra), (0, '{"a":1}\n', ""))

    def test_timeout_line_appended_then_cut(self):
        """Bug caught: the feed's line for a build killed at its limit (snapshot_timed_out, times_add) written over the
        lines before it, or with 500 there, not cutting the file to its last 500 with the new one last."""
        d = tempfile.mkdtemp()
        self.addCleanup(lambda: __import__("shutil").rmtree(d, ignore_errors=True))
        path = os.path.join(d, "snapshot.json.times")
        for before, after in ((2, ['{"n":1}', '{"n":2}']), (500, [f'{{"n":{n}}}' for n in range(2, 501)])):
            with self.subTest(before=before):
                with open(path, "w", encoding="utf-8") as f:
                    f.write("".join(f'{{"n":{n}}}\n' for n in range(1, before + 1)))
                self.assertIsNotNone(watch.snapshot_timed_out(d, -1, watch.kept_key(d), 2.5))
                with open(path, encoding="utf-8") as f:
                    lines = f.read().splitlines()
                self.assertEqual(lines[:-1], after)
                self.assertRegex(lines[-1], '^{"at":"[0-9-]+T[0-9:]+Z","pid":-1,"fresh":false,"ok":false,'
                                            '"why":"timed out after [0-9.]+ s","s":{"total":2.500}}$')
                os.remove(os.path.join(d, "snapshot.json.failed"))

    def test_times_other_than_1_refused(self):
        """Bug caught: a times fact of another value taken as yes or no."""
        with self.assertRaisesRegex(facts.Refused, re.escape("times is not 1 or empty: times=yes")):
            facts.parse([*snapfix.snapargs("/m", "/d", LIMITS), "times=yes"])


if __name__ == "__main__":
    unittest.main()

# SPDX-License-Identifier: Apache-2.0
"""The snapshot build's stage times (pylib/snapshot/assemble.py run() and snaptimes(), procs.stage()): with the fact
times=1 one `snaptimes` line on stderr, as commands/snapshot-times.sh (snappytimes) reads it; with none, nothing. And the
feed's line in snapshot.json.times for a build killed at its limit (watch.snapshot_timed_out, facts.times_add). Run by
conveyor/unit/unit.sh when a module named below changes, or from the repository's root:
python3 -S -m unittest conveyor/pylib/tests/test_snapshot_times.py."""
# unit: conveyor/pylib/snapshot/assemble.py
# unit: conveyor/pylib/snapshot/procs.py
# unit: conveyor/pylib/snapshot/facts.py
# unit: conveyor/pylib/watch.py
# unit: conveyor/pylib/watchsnap.py
import contextlib
import errno
import fcntl
import importlib
import io
import os
import re
import sys
import tempfile
import threading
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
    def run_(self, record, *extra, raises=None, out=None):
        """assemble.run() with a build that times records and rows and gives record, or with raises, raises it in
        a third stage, archive, which run() must raise again; with out, stdout is out, whose write of the record
        raises OSError, which run() must raise again: (exit, None when it raised; stdout, stderr)."""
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
        fails, err = raises or out is not None, io.StringIO()
        out = io.StringIO() if out is None else out
        with mock.patch.object(assemble, "build", build), contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            if fails:
                with self.assertRaises(type(raises) if raises else OSError):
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

    def test_line_of_a_build_whose_write_fails(self):
        """Bug caught: a record built whole whose write raised (no space left as stdout flushes) gave no line, so the
        failed build's line had none of its Python stages, nor the write it failed in."""
        class Full(io.StringIO):
            def flush(self):
                raise OSError(errno.ENOSPC, "No space left on device")
        rc, _out, err = self.run_({"a": 1}, "times=1", out=Full())
        self.assertIsNone(rc)
        self.assertRegex(err, f"^snaptimes records={TIME} rows={TIME} parts={TIME} write={TIME}\n$")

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
                os.remove(os.path.join(d, "snapshot.live.json.failed"))

    def test_build_lines_with_pending_ones_cut_once(self):
        """A build's line with the pending lines before it (snaptimesadd, commands/snapshot-times.sh, by PYMOD), one call
        of times_add. Bug caught: the lines past SNAPTIMESKEEP counted as one, so 499 lines and two more kept 501; or no
        line given read as written."""
        d = tempfile.mkdtemp()
        self.addCleanup(lambda: __import__("shutil").rmtree(d, ignore_errors=True))
        path = os.path.join(d, "snapshot.json.times")
        with open(path, "w", encoding="utf-8") as f:
            f.write("".join(f'{{"n":{n}}}\n' for n in range(1, 500)))
        self.assertTrue(facts.times_add(d, '{"n":500}', '{"n":501}'))
        with open(path, encoding="utf-8") as f:
            self.assertEqual(f.read().splitlines(), [f'{{"n":{n}}}' for n in range(2, 502)])
        self.assertFalse(facts.times_add(d))

    def timeout_stages(self, text, py=None):
        """The s of the feed's times line for a build killed at 2.5 s whose shell wrote <text> to its stages file and
        whose Python build wrote <py> to stages.py (None: no file), and the feed's stderr."""
        d = tempfile.mkdtemp()
        self.addCleanup(lambda: __import__("shutil").rmtree(d, ignore_errors=True))
        stages = os.path.join(d, "stages")
        for path, body in ((stages, text), (stages + ".py", py)):
            if body is not None:
                with open(path, "w", encoding="utf-8") as f:
                    f.write(body)
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            self.assertIsNotNone(watch.snapshot_timed_out(d, -1, watch.kept_key(d), 2.5, stages))
        with open(os.path.join(d, "snapshot.json.times"), encoding="utf-8") as f:
            lines = f.read().splitlines()
        self.assertEqual(len(lines), 1)
        self.assertRegex(lines[0], r'^{"at":"[^"]+","pid":-1,"fresh":false,"ok":false,"why":"timed out after [0-9.]+ s","s":{')
        return lines[0].split('"s":', 1)[1], err.getvalue()

    def test_timeout_line_has_the_stages_done(self):
        """Bug caught (#2865 review): the feed's line for a killed build had total alone, though its shell had written
        the stages it finished (snaptime); or the shell's own total kept over the feed's time to the kill."""
        self.assertEqual(self.timeout_stages('{"github":0.2,"lockWait":1.25,"facts":3,"total":0.5}\n'),
                         ('{"github":0.200,"lockWait":1.250,"facts":3.000,"total":2.500}}', ""))

    def test_timeout_line_has_the_python_stages_done(self):
        """Bug caught (#2865 review): the stages the Python build finished before the kill (records, in its stages.py
        file) left out of the feed's line, as only its snaptimes line at its end gave them; or put before the shell's."""
        self.assertEqual(self.timeout_stages('{"lockWait":0.1,"facts":3}\n', '{"records":1.5,"total":9}\n'),
                         ('{"lockWait":0.100,"facts":3.000,"records":1.500,"total":2.500}}', ""))

    def test_stages_file_written_as_each_stage_ends(self):
        """Bug caught (#2865 review): the Python build's stages written only at its end, so a build killed in rows
        had no records anywhere. Inside the build, after records and rows end, the stages fact's file has both; with
        no fact, no file."""
        d = tempfile.mkdtemp()
        self.addCleanup(lambda: __import__("shutil").rmtree(d, ignore_errors=True))
        path, seen = os.path.join(d, "stages.py"), []

        def build(_f, _err):
            for s in ("records", "rows"):
                with procs.stage(s):
                    pass
                seen.append(facts.stages_done(path) if os.path.exists(path) else None)
            return {"a": 1}
        for extra, want in (((f"stages={path}",), ["records", "rows"]), ((), None)):
            with self.subTest(extra=extra):
                seen.clear()
                with contextlib.suppress(FileNotFoundError):
                    os.remove(path)
                with mock.patch.object(assemble, "build", build), contextlib.redirect_stdout(io.StringIO()):
                    self.assertEqual(assemble.run(d, [*snapfix.snapargs(d, d, LIMITS), *extra]), 0)
                self.assertEqual([None if x is None else list(x) for x in seen], [want and want[:1], want])

    def test_timeout_line_pending_while_the_lock_is_held(self):
        """Bug caught (#2865 review): with another build holding the lock, the feed's line left to a thread of the
        feed, lost when the feed ends first; or written under that build's lock, or with a failure record. The line
        goes whole to snapshot.json.times.<group>.pending, which the next build adds (snaptimesadd).
        Also caught (self-heals list): the holder had scanned for pending files before the feed wrote its own, and no
        build came after, so the line never reached snapshot.json.times. Here the holder (the test) never scans: once it
        lets the lock go, the feed's thread adds the line and removes the pending file."""
        d = tempfile.mkdtemp()
        self.addCleanup(lambda: __import__("shutil").rmtree(d, ignore_errors=True))
        fd = os.open(os.path.join(d, "snapshot.json.lock"), os.O_WRONLY | os.O_CREAT)
        fcntl.flock(fd, fcntl.LOCK_EX)
        try:
            self.assertIsNone(watch.snapshot_timed_out(d, 77, watch.kept_key(d), 2.5))
            self.assertEqual(sorted(os.listdir(d)), ["snapshot.json.lock", "snapshot.json.times.77.pending"])
            with open(os.path.join(d, "snapshot.json.times.77.pending"), encoding="utf-8") as f:
                line = f.read()
            self.assertRegex(line, '^{"at":"[0-9-]+T[0-9:]+Z","pid":77,"fresh":false,"ok":false,'
                                   '"why":"timed out after [0-9.]+ s","s":{"total":2.500}}\n$')
        finally:
            os.close(fd)
        for t in [t for t in threading.enumerate() if t.name == "snaptimes-77"]:
            t.join(60)
        self.assertEqual(sorted(os.listdir(d)), ["snapshot.json.lock", "snapshot.json.times"])
        with open(os.path.join(d, "snapshot.json.times"), encoding="utf-8") as f:
            self.assertEqual(f.read(), line)

    def test_timeout_line_total_alone_without_stages(self):
        """Bug caught: a stages file missing or empty (a build killed before its first stage ended) taken as an error,
        or giving a stage."""
        for text in (None, ""):
            with self.subTest(text=text):
                self.assertEqual(self.timeout_stages(text), ('{"total":2.500}}', ""))

    def test_timeout_stages_of_another_shape_refused(self):
        """Bug caught: a stages file of a shape the feed does not know (half a line from a kill as the shell wrote it,
        two lines, a list, a stage that is no name, seconds that are text, a bool or below 0) put in the times line,
        or left out with no word of which line."""
        for text, at in (('{"facts":1.5', 1), ('{"facts":1}\n{"python":2}\n', 2), ("[1]\n", 1), ('{"no stage":1}\n', 1),
                         ('{"facts":"1"}\n', 1), ('{"facts":true}\n', 1), ('{"facts":-1}\n', 1)):
            with self.subTest(text=text):
                s, err = self.timeout_stages(text)
                self.assertEqual(s, '{"total":2.500}}')
                self.assertIn(f"stages line {at} is not one line {{<stage>: seconds}}", err)

    def test_times_other_than_1_refused(self):
        """Bug caught: a times fact of another value taken as yes or no."""
        with self.assertRaisesRegex(facts.Refused, re.escape("times is not 1 or empty: times=yes")):
            facts.parse([*snapfix.snapargs("/m", "/d", LIMITS), "times=yes"])

    def test_build_p95_counts_only_lines_with_a_total(self):
        """Bug caught (#2950): a line with no total, a total that is no number of seconds (a string, true, -1, NaN) or
        a line that is not JSON was counted as a build, or stopped the reader, so the Board's Old limit came from no
        real build time. Five good totals among them give their p95 (the last, 50 s); four give None; so does no file."""
        with tempfile.TemporaryDirectory() as d:
            self.assertIsNone(facts.times_p95(d), "no snapshot.json.times")
            odd = ['not json', '[]', '{"s": []}', '{"s": {"python": 3}}', '{"s": {"total": "9"}}', '{"s": {"total": true}}',
                   '{"s": {"total": -1}}', '{"s": {"total": NaN}}', '']
            good = [f'{{"s": {{"total": {t}}}}}' for t in (10, 50, 20, 40, 30)]
            for lines, want in ((odd + good[:4], None), (odd + good, 50)):
                with self.subTest(lines=len(lines)):
                    with open(os.path.join(d, "snapshot.json.times"), "w", encoding="utf-8") as f:
                        f.write("\n".join(lines) + "\n")
                    self.assertEqual(facts.times_p95(d), want)


if __name__ == "__main__":
    unittest.main()

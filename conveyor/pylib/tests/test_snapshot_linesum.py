# SPDX-License-Identifier: Apache-2.0
"""The running summaries of the records (pylib/snapshot/linesum.py), called directly: kept() as the shell's linesum()
calls it. A whole build for each step cost each case seconds for the one function under test. Run by
conveyor/unit/unit.sh when a module named below changes, or from the repository's root:
python3 -S -m unittest conveyor/pylib/tests/test_snapshot_linesum.py."""
# unit: conveyor/pylib/snapshot/linesum.py
import importlib
import json
import os
import shutil
import sys
import tempfile
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
linesum = importlib.import_module("pylib.snapshot.linesum")


def text(path):
    with open(path, encoding="utf-8") as fh:
        return fh.read()


def line(card, issue, step, minute, **kw):
    return json.dumps({"card": card, "issue": issue, "step": step, "time": f"2026-11-17T10:{minute:02d}:00Z",
                       "tokens": {"claude": 1, "codex": 0}, "result": "ok", "sha": "", "reason": "", "repo": "r", **kw},
                      separators=(",", ":"))


class Kept(unittest.TestCase):
    """kept(): what a form makes of each line, with the bytes each call gave it noted (made) and each read of the
    record (parts)."""

    def setUp(self):
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d, True)
        self.kp, self.made, self.parts = os.path.join(d, "cards.jsonl.health"), [], []

    def call(self, lines, form="health", sig=None):
        data = "".join(x + "\n" for x in lines).encode()

        def part(a, b):
            self.parts.append((a, b))
            return data[a:b]

        def make(b):
            self.made.append(b.decode().count("\n"))
            return linesum.FORMS[form][0](b)
        self.made.clear()
        self.parts.clear()
        return linesum.kept(self.kp, linesum.key(form), make, len(data), part, sig)

    def whole(self, lines, form="health"):
        os.remove(self.kp)
        return self.call(lines, form)

    def test_three_lines_added_are_the_only_ones_read(self):
        """Bug caught: each build parsed every line of the records (22,606 of them on the build machine). Three lines
        added since the last call are the only ones the form is given, and the summary is what a whole read makes."""
        for form in ("health", "tests"):
            with self.subTest(form=form):
                recs = [line(f"c{i}", i, s, i) for i in range(1, 6) for s in ("picked", "test")]
                self.call(recs, form)
                recs += [line("c6", 6, "picked", 30), line("c6", 6, "test", 31, times={"a.test.sh": 1}), line("c6", 6, "landed", 32)]
                got = self.call(recs, form)
                self.assertEqual(self.made, [3], f"{form}: the call after 3 lines were added read other lines than those 3")
                self.assertEqual(got, self.whole(recs, form), f"{form}: the summary brought up to date differs from a whole read")
                self.assertEqual(self.call(recs, form), got)
                self.assertEqual(self.made, [], f"{form}: a call with no line added read a line again")

    def test_shorter_record_is_read_from_the_start(self):
        """Bug caught: a summary read on from its offset in a record `retry` rewrote (its lines moved out): past the end
        of a shorter record, or, grown past the offset again, from the middle of a line, with the moved card's lines
        kept. Each is read again from the start."""
        recs = [line(f"c{i}", i, "picked", i) for i in (1, 2, 3)]
        self.call(recs)
        recs = recs[1:]
        got = self.call(recs)
        self.assertEqual((self.made, [json.loads(x)["card"] for x in got]), ([2], ["c2", "c3"]), "a record shorter than its offset was not read from the start")
        recs = recs[1:] + [line(f"c{i}", i, "picked", 30 + i) for i in (4, 5, 6)]
        self.assertGreater(len("".join(x + "\n" for x in recs)), int(text(self.kp).split()[0]), "the fixture's record is not past the offset")
        got = self.call(recs)
        self.assertEqual((self.made, [json.loads(x)["card"] for x in got]), ([4], ["c3", "c4", "c5", "c6"]),
                         "a record rewritten and grown past its offset was not read from the start")

    def test_other_summary_shapes_are_made_again(self):
        """Bug caught: a summary of another key (another form, or the code that makes it changed), a first line of
        another shape or a last line cut short was read as this one's. Each is made again from the start."""
        recs = [line("c1", 1, "picked", 1), line("c2", 2, "picked", 2)]
        good = self.call(recs)
        with open(self.kp, encoding="utf-8") as fh:
            head, body = fh.readline(), fh.read()
        o, s, k = head.split()
        for bad in (f"{o} {s} tests-0\n" + body, f"{o} {s}\n" + body, f"{o} {s} {k} x\n" + body, f"x {s} {k}\n" + body,
                    f"{o} {s} {k}\n" + body[:-1], ""):
            with self.subTest(head=bad[:80]):
                with open(self.kp, "w", encoding="utf-8") as fh:
                    fh.write(bad)
                self.assertEqual((self.call(recs), self.made), (good, [2]))

    def test_lineage_is_the_sum(self):
        """Bug caught: the snapshot's copy read whole to check its summary. With the copy's lineage the record's
        first bytes are not read; another lineage is a copy made anew, read from the start."""
        recs = [line("c1", 1, "picked", 1)]
        self.call(recs, sig="g1")
        recs.append(line("c1", 1, "worktree", 2, pid=1, started="x"))
        self.call(recs, sig="g1")
        self.assertEqual((self.made, [a for a, _ in self.parts]), ([1], [len(recs[0]) + 1]), "the copy's first bytes were read with its lineage the same")
        self.call(recs, sig="g2")
        self.assertEqual(self.made, [2], "a copy of another lineage was not read from the start")

    def test_empty_record(self):
        """An empty record makes no line, and leaves the summary of the one before as it is."""
        self.call([line("c1", 1, "picked", 1)])
        before = text(self.kp)
        self.assertEqual((self.call([]), self.made, text(self.kp)), ([], [], before))

    def test_bad_line_refused(self):
        """A record line the form cannot read stops the call with its line named, and no summary is written."""
        with self.assertRaisesRegex(linesum.SummaryError, "line 2 of the card lines"):
            self.call([line("c1", 1, "picked", 1), '{"card":1}'])
        self.assertFalse(os.path.exists(self.kp))

    def test_cli_jq_form_and_usage(self):
        """The shell's linesum() runs main(): a jq filter for another form, and a call of another shape refused (2)."""
        rec, to = self.kp + ".rec", self.kp + ".to"
        with open(rec, "w", encoding="utf-8") as fh:
            fh.write(line("c1", 7, "landed", 1) + "\n" + line("c2", 8, "picked", 2) + "\n")
        self.assertEqual(linesum.main([rec, self.kp, to, "jq", 'fromjson | select(.step == "landed") | .issue']), 0)
        self.assertEqual(text(to), "7\n")
        for argv in ([rec, self.kp, to, "jq"], [rec, self.kp, to, "health", "."], [rec, self.kp, to, "rows"]):
            with self.subTest(argv=argv[3:]):
                self.assertEqual(linesum.main(argv), 2)


if __name__ == "__main__":
    unittest.main()

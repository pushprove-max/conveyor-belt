# SPDX-License-Identifier: Apache-2.0
"""The snapshot's running summaries of the card records: the per-card figures kept by issue (runskept.py) and what
health and the Tests part read of each line (linesum.py). Each is checked against what the code gives from scratch,
and by which cards or lines it made again. Run by conveyor/unit/unit.sh when a module named below changes, or from
the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_kept.py."""
# unit: conveyor/pylib/snapshot/runskept.py
# unit: conveyor/pylib/snapshot/linesum.py
import hashlib
import importlib
import json
import os
import sys
import tempfile
import types
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
views = importlib.import_module("pylib.views")
metrics = importlib.import_module("pylib.snapshot.metrics")
runskept = importlib.import_module("pylib.snapshot.runskept")
linesum = importlib.import_module("pylib.snapshot.linesum")
enc = views.enc
YES = "Needs your yes"


def card(c, issue, picked, end, **x):
    """A landed card as the snapshot's priced cards hold it, picked and ended at those minutes of 2026-11-17T10."""
    p, e = f"2026-11-17T10:{picked}:00Z", f"2026-11-17T10:{end}:00Z"
    v = {"card": c, "issue": issue, "step": "landed", "startedAt": p, "usd": 1, "reviews": [], "reason": "build: failed",
         "steps": [{"step": "build", "time": p, "result": "ok", "usd": 1}],
         "x": {"endAt": e, "log": [{"step": "picked", "time": p}], "tokens": {"claude": 1, "codex": 0}, "followups": [], **x}}
    return views.parse(json.dumps(v), "a fixture card")


def sample(t):
    return views.parse(json.dumps({"time": f"2026-11-17T{t}:00Z", "slots": 1, "cap": 1}), "a fixture sample")


class Runs(unittest.TestCase):
    """Bug: the snapshot's final assembly made every card's metrics, its runs' sums and its waits again on each build,
    and grew with the card count. Only the issues whose figures can have changed are made again: their cards' lines,
    now (a card still blocked waits to now) or the samples in a card's queue time. Each result is what
    metrics.cardruns() gives from scratch; a kept card set by hand to "kept" shows which cards were not made again."""

    def setUp(self):
        self.d = tempfile.TemporaryDirectory()
        self.f = types.SimpleNamespace(state=os.path.join(self.d.name, "cards.jsonl"))
        self.kept = self.f.state + ".cardruns"
        # a0 and a are two runs of issue 1 (a0 blocked, retried); b is blocked, waiting to now; c's queue time, 10:15
        # to its pick at 10:20, holds a full sample.
        a0 = card("a0", 1, "40", "45", retried=True, retriedAt="2026-11-17T10:50:00Z")
        a0.update(step="blocked", startedAt="2026-11-17T09:40:00Z")
        a0["x"]["endAt"] = "2026-11-17T09:45:00Z"
        b = card("b", 2, "10", "12")
        b["step"] = "blocked"
        self.cs = [a0, card("a", 1, "00", "05"), b,
                   card("c", 3, "20", "25", log=[{"step": "picked", "time": "2026-11-17T10:20:00Z", "created": "2026-11-17T10:15:00Z"}])]
        self.smp = [sample("10:16")]

    def tearDown(self):
        self.d.cleanup()

    def runs(self, now):
        return runskept.cardruns(self.f, self.cs, now, self.smp, 60, YES)

    def same(self, now, what):
        got = self.runs(now)
        self.assertEqual(enc(list(got)), enc(list(metrics.cardruns(self.cs, now, self.smp, 60, YES))), what)
        return got

    def keep(self):
        """Each kept card's metrics set to "kept", the summary's first line made right for its body."""
        with open(self.kept, "rb") as fh:
            head, body = fh.read().split(b"\n", 1)
        rows = []
        for ln in body.split(b"\n")[:-1]:
            f = ln.split(b"\t")
            c = json.loads(f[1])
            c["metrics"] = "kept"
            f[1] = json.dumps(c, separators=(",", ":")).encode()
            rows.append(b"\t".join(f) + b"\n")
        body = b"".join(rows)
        with open(self.kept, "wb") as fh:
            fh.write(head.split()[0] + b" " + hashlib.sha256(body).hexdigest().encode() + b"\n" + body)

    def made(self, now):
        self.keep()
        return [c["card"] for c in self.runs(now)[0] if c["metrics"] != "kept"]

    def test_made_again_only_what_changed(self):
        out, waits = self.same(1794913200, "the first build differs from the cards made from scratch")
        self.assertEqual([[c["card"], c["metrics"]["runs"]] for c in out], [["a0", 1], ["a", 2], ["b", 1], ["c", 1]], "the fixture")
        self.assertEqual(len(waits), 2, "the fixture holds two waits")
        self.same(1794916800, "a build from the summary, at a later now, differs from the cards made from scratch")
        self.assertEqual(self.made(1794916800), [], "cards that did not change were made again")
        self.assertEqual(self.made(1794920400), ["b"], "a new now made other than the blocked card again")
        self.smp += [sample("10:17"), sample("11:00")]
        self.assertEqual(self.made(1794920400), ["c"], "a sample in c's queue time made other than c again")
        self.cs[1] = {**self.cs[1], "usd": 2}
        self.assertEqual(self.made(1794920400), ["a0", "a"], "a changed card made other than its issue's cards again")

    def test_name_in_two_issues(self):
        # A card name in two issues: every card is made again, as one issue (runs are found by name).
        self.runs(1794913200)
        self.cs.append(card("c", 4, "30", "35"))
        self.assertEqual(self.made(1794920400), ["a0", "a", "b", "c", "c"], "a card name in two issues was not made again whole")
        self.same(1794920400, "the cards of a name in two issues differ from those made from scratch")

    def test_no_cards(self):
        # Records with no priced card: none and no wait, and a summary of cards kept before is not given back.
        self.runs(1794913200)
        self.cs = []
        self.assertEqual(self.runs(1794913200), ([], []), "a build with no cards gave cards or waits")

    def test_summary_not_its_body(self):
        # A summary whose body is not the one its first line names, or of another key, is not used.
        self.runs(1794913200)
        self.keep()
        with open(self.kept, "ab") as fh:
            fh.write(b"x")
        self.assertEqual([c["metrics"] == "kept" for c in self.runs(1794913200)[0]], [False] * 4, "a summary with another body was used")


class Lines(unittest.TestCase):
    """Bug: health and the Tests part read every line of the records on each build, and grew with the history. A
    summary read on from its offset in a file `retry` rewrote (its lines moved out of the card records): past the end
    of a shorter file, or, grown past the offset again, from the middle of a line, with the moved card's lines kept.
    Each summary is read again from the start then, and the lines appended to a file that was not rewritten are the
    only ones read."""

    def setUp(self):
        self.d = tempfile.TemporaryDirectory()
        self.kept = os.path.join(self.d.name, "rec.tests")
        self.read = []

        def reads(data):
            self.read.append(len([y for y in data.split(b"\n") if y]))
            return linesum.testvals(data)
        self.reader = ("tests", reads, linesum.TESTS[2])

    def tearDown(self):
        self.d.cleanup()

    @staticmethod
    def line(c, issue, step, minute, **x):
        return json.dumps({"card": c, "issue": issue, "step": step, "time": f"2026-11-17T10:{minute}:00Z", "tokens": {"claude": 1, "codex": 0},
                           "result": "pass" if step == "test" else "ok", "sha": "", "reason": "", "repo": "r", **x}, separators=(",", ":"))

    def sum(self, lines, **kw):
        self.read.clear()
        return linesum.linesum(self.kept, lines, self.reader, **kw)

    def test_reads_only_new_lines(self):
        ls = [y for c in (1, 2, 3) for y in (self.line(f"c{c}", c, "picked", f"0{c}"), self.line(f"c{c}", c, "test", f"1{c}", times={"a.test.sh": 1}))]
        # A shell reader's summary of the same file (`history test`), of its own key: the snapshot's is kept apart
        # (<kept>.copy), so neither makes the other's anew from the whole file.
        with open(self.kept, "w", encoding="utf-8") as fh:
            fh.write("0 0 shell-key\n")
        self.sum(ls)
        self.assertEqual(self.read, [6], "the first summary did not read the whole file")
        with open(self.kept, encoding="utf-8") as fh:
            self.assertEqual(fh.read(), "0 0 shell-key\n", "the snapshot wrote over the shell reader's summary")
        ls.append(self.line("c3", 3, "landed", "20"))
        self.sum(ls)
        self.assertEqual(self.read, [1], "the summary of a grown file read other than the one line appended")
        self.assertEqual(self.sum(ls), linesum.testvals("".join(y + "\n" for y in ls).encode()), "the summary differs from the reading of the whole file")
        self.assertEqual(self.read, [], "a file not grown since was read")
        # Rewritten shorter (c1 moved out): read from the start, c1 gone.
        ls = [y for y in ls if '"card":"c1"' not in y]
        got = self.sum(ls)
        self.assertEqual((self.read, [x["card"] for x in got if x["card"] == "c1"]), ([5], []), "a file rewritten shorter was not read from the start")
        # Rewritten again (c2 moved out) and grown past the offset since: read from the start again.
        ls = [y for y in ls if '"card":"c2"' not in y] + [self.line(f"c{c}", c, "test", f"3{c}", times={"a.test.sh": 2}) for c in (4, 5, 6)]
        got = self.sum(ls)
        self.assertEqual(self.read, [6], "a file rewritten and grown past its offset was not read from the start")
        self.assertEqual(got, linesum.testvals("".join(y + "\n" for y in ls).encode()), "the summary differs from the reading of the whole file")

    def test_empty_file_and_bad_summary(self):
        self.assertEqual(self.sum([]), [], "an empty file gave lines")
        self.assertFalse(os.path.exists(self.kept + ".copy"), "an empty file wrote a summary")
        ls = [self.line("c1", 1, "test", "01", times={"a.test.sh": 1})]
        self.sum(ls)
        with open(self.kept + ".copy", "a", encoding="utf-8") as fh:
            fh.write("not json\n")
        self.assertEqual(self.sum(ls), linesum.testvals((ls[0] + "\n").encode()), "a summary line that does not read was used")
        self.assertEqual(self.read, [1], "a summary with a line that does not read was not made anew")

    def test_copy_by_lineage(self):
        # The snapshot's copy is summed by its lineage, its bytes read from the link only past the offset; another
        # lineage makes it anew.
        ls = [self.line("c1", 1, "test", "01", times={"a.test.sh": 1}), self.line("c2", 2, "test", "02", times={"a.test.sh": 2})]
        link = os.path.join(self.d.name, "link")
        data = "".join(y + "\n" for y in ls).encode()
        with open(link, "wb") as fh:
            fh.write(data + b"partial line past the copy's bytes")
        self.sum([], lineage=("g1", len(data) - len(ls[1]) - 1), link=link)
        with open(self.kept + ".copy", encoding="utf-8") as fh:
            self.assertEqual(fh.readline().split(" ")[1], "g1", "the copy's summary is not summed by its lineage")
        got = self.sum([], lineage=("g1", len(data)), link=link)
        self.assertEqual((self.read, [x["card"] for x in got]), ([1], ["c1", "c2"]), "the copy's summary did not read only the line past its offset")
        self.sum([], lineage=("g2", len(data)), link=link)
        self.assertEqual(self.read, [2], "a copy of another lineage was not read from the start")


if __name__ == "__main__":
    unittest.main()

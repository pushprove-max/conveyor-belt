# SPDX-License-Identifier: Apache-2.0
"""The running summaries of the records (pylib/snapshot/linesum.py), called directly: kept() as the shell's linesum()
and the snapshot's health and Tests part call it, and runs(), the card runs kept by issue. A whole build for each step
cost each case seconds for the one function under test. Run by conveyor/unit/unit.sh when a module named below
changes, or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_linesum.py."""
# unit: conveyor/pylib/snapshot/linesum.py
# unit: conveyor/pylib/snapshot/metrics.py
import hashlib
import importlib
import json
import os
import shutil
import sys
import tempfile
import types
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
linesum = importlib.import_module("pylib.snapshot.linesum")
metrics = importlib.import_module("pylib.snapshot.metrics")
enc = importlib.import_module("pylib.views").enc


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


def runcard(card, issue, picked, end, x=None, **kw):
    """A landed card as the snapshot's priced cards hold it: picked and ended at those minutes of 2026-11-17T10."""
    p, e = f"2026-11-17T10:{picked:02d}:00Z", f"2026-11-17T10:{end:02d}:00Z"
    return {"card": card, "issue": issue, "step": "landed", "startedAt": p, "usd": 1, "reviews": [], "reason": "build: failed",
            "steps": [{"step": "build", "time": p, "result": "ok", "usd": 1}],
            "x": {"endAt": e, "log": [{"step": "picked", "time": p}], "tokens": {"claude": 1, "codex": 0}, "followups": [], **(x or {})}, **kw}


class Runs(unittest.TestCase):
    """runs(): metrics.cardruns() made again only for the issues whose figures can have changed. A kept card set by
    hand to metrics "kept" shows which cards were not made again."""

    def setUp(self):
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d, True)
        self.f = types.SimpleNamespace(state=os.path.join(d, "cards.jsonl"))
        # a0 and a are two runs of issue 1 (a0 blocked, retried); b is blocked, waiting to now; c's queue time, 10:15
        # to its pick at 10:20, holds a full sample.
        self.cs = [runcard("a0", 1, 40, 45, {"retried": True, "retriedAt": "2026-11-17T10:50:00Z", "endAt": "2026-11-17T09:45:00Z"},
                           step="blocked", startedAt="2026-11-17T09:40:00Z"),
                   runcard("a", 1, 0, 5), runcard("b", 2, 10, 12, step="blocked"),
                   runcard("c", 3, 20, 25, {"log": [{"step": "picked", "time": "2026-11-17T10:20:00Z", "created": "2026-11-17T10:15:00Z"}]})]
        self.smp = [{"time": "2026-11-17T10:16:00Z", "slots": 1, "cap": 1}]

    def runs(self, now):
        got = linesum.runs(self.f, self.cs, now, self.smp, 60, "Needs your yes")
        # As jq -c writes them (enc()): the snapshot writes each value so.
        self.assertEqual(enc(list(got)), enc(list(metrics.cardruns(self.cs, now, self.smp, 60, "Needs your yes"))),
                         "the card runs from the summary differ from cardruns() of every card")
        return got

    def keep(self):
        """Each kept card's metrics set to "kept", the summary's first line made right for its body."""
        kp = self.f.state + ".cardruns"
        with open(kp, "rb") as fh:
            head, body = fh.readline(), fh.read()
        out = []
        for ln in body.decode().split("\n")[:-1]:
            g, c, w1, w2 = ln.split("\t")
            c = json.loads(c)
            c["metrics"] = "kept"
            out.append("\t".join([g, json.dumps(c, separators=(",", ":")), w1, w2]))
        body = "".join(x + "\n" for x in out).encode()
        with open(kp, "wb") as fh:
            fh.write(head.split()[0] + b" " + hashlib.sha256(body).hexdigest().encode() + b"\n" + body)

    def made(self, now):
        return [c["card"] for c in linesum.runs(self.f, self.cs, now, self.smp, 60, "Needs your yes")[0] if c["metrics"] != "kept"]

    def test_only_changed_issues_made_again(self):
        """Bug caught: the snapshot made every card's metrics, its runs' sums and its waits again on each build, and
        grew with the card count. A card is made again only when its issue's cards, now (a card still blocked waits
        to now) or the samples in a card's queue time changed."""
        cs, waits = self.runs(1794913200)
        self.assertEqual(([[c["card"], c["metrics"]["runs"]] for c in cs], len(waits)), ([["a0", 1], ["a", 2], ["b", 1], ["c", 1]], 2),
                         "the fixture does not hold two runs of issue 1 and two waits")
        self.runs(1794916800)
        self.keep()
        self.assertEqual(self.made(1794916800), [], "cards that did not change were made again")
        self.keep()
        self.assertEqual(self.made(1794920400), ["b"], "a new now made other than the blocked card again")
        self.keep()
        self.smp += [{"time": "2026-11-17T10:17:00Z", "slots": 1, "cap": 1}, {"time": "2026-11-17T11:00:00Z", "slots": 1, "cap": 1}]
        self.assertEqual(self.made(1794920400), ["c"], "a sample in c's queue time made other than c again")
        self.keep()
        self.cs[1] = {**self.cs[1], "usd": 2}
        self.assertEqual(self.made(1794920400), ["a0", "a"], "a changed card made other than its issue's cards again")

    def test_card_name_in_two_issues(self):
        """A card name in two issues: every card is made again, as one issue (the figures read cards by name then)."""
        self.runs(1794913200)
        self.keep()
        self.cs.append(runcard("c", 4, 30, 35))
        self.assertEqual(self.made(1794913200), ["a0", "a", "b", "c", "c"])
        self.runs(1794913200)

    def test_bad_summary_made_again(self):
        """A summary whose body is not the one its first line names, or of another key, is not used."""
        self.runs(1794913200)
        kp = self.f.state + ".cardruns"
        for name, bad in (("body changed", lambda t: t + "x"), ("another key", lambda t: "k " + t.split(" ", 1)[1])):
            with self.subTest(name):
                self.keep()
                t = text(kp)
                with open(kp, "w", encoding="utf-8") as fh:
                    fh.write(bad(t))
                self.assertEqual(self.made(1794913200), ["a0", "a", "b", "c"])


if __name__ == "__main__":
    unittest.main()

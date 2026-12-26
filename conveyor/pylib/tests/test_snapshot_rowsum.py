# SPDX-License-Identifier: Apache-2.0
"""The running summary of the card records that the snapshot makes its rows from (rowsio.keptrows(), the summary
kept in <state>/cards.jsonl.rows), called directly: a whole build for each step cost each case seconds for the one
function under test. Each run of the view rows (rowsview.rows()) is noted through a spy on the real function as
`<lines given>:<kept states given>`. Run by conveyor/unit/unit.sh when a module named below changes, or from the
repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_rowsum.py."""
# unit: conveyor/pylib/snapshot/rowsio.py
# unit: conveyor/pylib/snapshot/assemble.py
# unit: conveyor/pylib/snapshot/__main__.py
# unit: conveyor/pylib/cardruns.py
# unit: conveyor/pylib/views.py
# unit: conveyor/pylib/snapshot/release.py
# unit: conveyor/pylib/rowsview.py
import calendar
import contextlib
import gc
import importlib
import io
import json
import os
import runpy
import shutil
import subprocess
import sys
import tempfile
import time
import types
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
rowsio = importlib.import_module("pylib.snapshot.rowsio")
release = importlib.import_module("pylib.snapshot.release")
rowsview = importlib.import_module("pylib.rowsview")

NEW = "conveyor: the snapshot is being made from the whole card records (no summary of them is kept yet); this one takes longer"
ANEW = ("conveyor: the snapshot is being made anew from the whole card records (a retry or a resume rewrote them, or the engine changed);"
        " this one takes longer")


def line(card, issue, step, t, result="ok", reason="", **kw):
    return json.dumps({"card": card, "issue": issue, "step": step, "time": t, "tokens": {"claude": 0, "codex": 0}, "result": result,
                       "sha": "", "reason": reason, "repo": "r", **kw}, separators=(",", ":"))


def history80():
    """A long history: 80 cards, 79 landed with five lines each and the last on the belt (three lines), one issue each."""
    out = []
    for i in range(1, 81):
        t0 = calendar.timegm((2026, 3, 1, 0, 0, 0)) + i * 600
        steps = ["picked", "worktree", "brief"] + ([] if i == 80 else ["build", "landed"])
        for n, s in enumerate(steps):
            x = {"picked": {"title": f"card {i}"}, "landed": {"sha": f"abc{i}", "product": False}}.get(s, {})
            out.append(json.dumps({"card": f"c{i}", "issue": i, "step": s, "time": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t0 + n * 60)),
                                   "tokens": {"claude": 1, "codex": 0}, "result": "ok", "sha": "", "reason": "", **x}, separators=(",", ":")))
    return out


class Checksum(unittest.TestCase):
    def test_driftkey_uses_cksum_only_above_64_kib_and_survives_missing_command(self):
        # The empty cards list and the retried line each add one newline to the key input.
        line = '{"step":"closed","reason":"%s"}'
        reason = "x" * (65536 - len(line % "") - 2)
        with mock.patch.object(subprocess, "run", wraps=subprocess.run) as run:
            self.assertEqual(release.driftkey([], [line % reason]), "3056567350 65536")
            run.assert_not_called()
            large = line % (reason + "x")
            with contextlib.redirect_stderr(io.StringIO()) as err:
                self.assertEqual(release.driftkey([], [large]), "3079955613 65537")
            self.assertEqual(err.getvalue(), "")
            run.assert_called_once()
            self.assertEqual(run.call_args.args[0], ["cksum"])
            run.side_effect = FileNotFoundError("cksum missing")
            with contextlib.redirect_stderr(io.StringIO()) as err:
                self.assertEqual(release.driftkey([], [large]), "3079955613 65537")
            self.assertIn("cksum missing", err.getvalue())
        self.assertEqual(rowsio.crc(("\n" + large + "\n").encode()), "3079955613")


class SnapshotReuse(unittest.TestCase):
    def test_cli_alone_disables_gc(self):
        """Putting the switch inside assemble would disable collection for later daemon requests."""
        assemble = importlib.import_module("pylib.snapshot.assemble")
        with mock.patch.object(gc, "disable") as disable, mock.patch.object(assemble, "main", return_value=0):
            with self.assertRaises(SystemExit):
                runpy.run_module("pylib.snapshot", run_name="__main__")
            disable.assert_called_once_with()

    def test_build_does_not_reparse_copies_refold_retries_or_reprice_each_guard(self):
        asm = importlib.import_module("pylib.tests.asmfix")
        asm.putback(self)
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        st, args = asm.fixture(folder.name)
        cid = "c20261110T000000-ex-7"
        retry = [asm.line(cid, 7, step, f"00:0{i}:00") for i, step in enumerate(("picked", "review", "blocked"))]
        pushed = asm.line(asm.LANDED, 4, "pushed", "03:01:00")
        asm.write(os.path.join(st, "cards.jsonl"), "\n".join([*asm.CARDS, pushed]) + "\n")
        ended = asm.line("c20261110T000000-ex-8", 8, "landed", "00:10:00")
        asm.write(os.path.join(st, "retried.jsonl"), "\n".join(retry) + "\n")
        asm.write(os.path.join(st, "archive", "ended.jsonl"), ended + "\n")
        seats = {n: {"builder": {"model": "claude-unlisted"}} for n in ("4", "5")}
        asm.write(os.path.join(st, "control.json"), json.dumps({"guard": 90, "rules": {"dayusd": 100}, "cards": seats}))
        a = asm.assemble
        reads = dict.fromkeys([*asm.CARDS, pushed, *retry, ended], 0)
        decode = json.loads

        def count(text, *args, **kw):
            if text in reads:
                reads[text] += 1
            return decode(text, *args, **kw)

        with mock.patch.object(a.procs, "dfk", return_value=10 * 1048576), \
                mock.patch.object(a.hostcli, "guardread", return_value=None) as guard, \
                mock.patch.object(a.healthin, "dayspent", wraps=a.healthin.dayspent) as spent, \
                mock.patch.object(gc, "disable") as disable, mock.patch.object(json, "loads", count):
            rc, first, err = asm.run_in(st, args)
            self.assertEqual(rc, 0, err)
            self.assertEqual(reads, dict.fromkeys(reads, 1))
            self.assertGreaterEqual(guard.call_count, 3)
            spent.assert_called_once()
            with mock.patch.object(rowsview, "rows", wraps=rowsview.rows) as fold:
                rc, again, err = asm.run_in(st, args)
            self.assertEqual(rc, 0, err)
            self.assertEqual(reads, dict.fromkeys(reads, 2))
            self.assertEqual(spent.call_count, 2)
            disable.assert_not_called()
            self.assertFalse(any(row["card"] == cid for call in fold.call_args_list for row in call.args[0]))
        self.assertEqual(decode(first)["metrics"]["cards"], decode(again)["metrics"]["cards"])


class RowSummary(unittest.TestCase):

    def setUp(self):
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d, True)
        self.f = types.SimpleNamespace(state=os.path.join(d, "cards.jsonl"), code=CONVEYOR, maxreviews=3,
                                       nodeps="worktree: the engine could not link the dependencies of the main checkout",
                                       shut="the issue was closed by hand while the card was blocked", ownshut="shut by the owner",
                                       engshut="shut by the engine")
        self.c = rowsio.consts(self.f, "yes", "lintyes")
        self.runs, self.err = [], io.StringIO()
        real = rowsview.rows

        def spy(lines, consts, kept=None):
            # What the build had said on stderr when this run began: a reader that stops a slow build has the reason.
            self.runs.append(f"{len(lines)}:{len(kept or [])}:{int(ANEW in self.err.getvalue() or NEW in self.err.getvalue())}")
            return real(lines, consts, kept)
        p = mock.patch.object(rowsview, "rows", spy)
        p.start()
        self.addCleanup(p.stop)

    def snap(self, lines):
        """The rows of the copy <lines> (no lineage: the summary is summed by the crc of the copy), with the runs of
        the view rows and stderr of this call alone."""
        self.runs.clear()
        self.err = io.StringIO()
        return rowsio.keptrows(self.f, types.SimpleNamespace(lineage=None, cards=lines, link=None), self.c, self.err)

    def summary(self):
        with open(self.f.state + ".rows", encoding="utf-8") as fh:
            return fh.read()

    def offset(self):
        return int(self.summary().split("\n", 1)[0].split(" ")[2])

    def whole(self, lines):
        """The rows and the summary made from the whole copy, with no summary kept."""
        os.remove(self.f.state + ".rows")
        rows = self.snap(lines)
        self.assertEqual([r.split(":")[1] for r in self.runs], ["0"], "the reference build was not a whole one")
        return rows, self.summary()

    def test_first_unchanged_and_retried(self):
        """Bug caught: every snapshot made the rows of every card ever recorded anew, a fifth of a snapshot's work; or,
        keeping them, showed the rows of records changed since. Bug (#291) too: the first snapshot, with no summary
        kept yet, said a retry, a resume or an engine change had rewritten the records, which sends a reader after a
        cause that never happened."""
        recs = [line("c1", 5, "picked", "2026-03-02T00:00:00Z"), line("c1", 5, "blocked", "2026-03-02T00:10:00Z", "blocked", "build: failed")]
        one = self.snap(recs)
        self.assertEqual((self.err.getvalue().strip(), self.runs), (NEW, ["2:0:1"]))
        self.assertEqual([[r["card"], r["step"]] for r in one], [["c1", "blocked"]])
        # Nothing recorded since: no rows made, the same rows.
        self.assertEqual((self.snap(recs), self.runs, self.err.getvalue()), (one, [], ""), "a snapshot of unchanged records made their rows again")
        # `retry` moves the card's lines out of the records into the retried file (moveout(), lib/issues.sh): the rows
        # of the records are made anew, without it, and the retried file's rows hold c1 as the records' rows held it.
        self.assertEqual((self.snap([]), self.err.getvalue()), ([], ""), "the rows after a retry keep the records' rows as they were")
        self.assertEqual(rowsio.rows(recs, self.c), one, "the retried file's rows after a retry are not the rows c1 had in the records")

    def test_one_new_line_alone(self):
        """Bug caught (#531): each snapshot made the rows of every card from the whole history, where only the lines
        added since are new. After one more line the summary reads that line alone (#1564: c80's three older lines are
        its kept state, never searched for in the records) and has the rows and the summary a whole build makes."""
        recs = history80()
        self.snap(recs)
        size = len("".join(x + "\n" for x in recs).encode())
        self.assertEqual(self.offset(), size, "the summary has not read the whole copy")
        nl = line("c80", 80, "build", "2026-03-01T14:00:00Z")
        recs.append(nl)
        two = self.snap(recs)
        self.assertEqual((self.offset(), self.runs), (size + len(nl) + 1, ["1:1:0"]),
                         "the second snapshot did not make the row of the new line's card from that line and its kept state alone")
        self.assertEqual([r["step"] for r in two if r["card"] == "c80"], ["review"], "the rows do not show the new line")
        kept = self.summary()
        self.assertEqual(self.whole(recs), (two, kept), "the rows or the summary brought up to date differ from a whole build's")

    def test_push_line_alone(self):
        """Bug caught (#1564 review): a failed push appends a push line alone (pushone(), lib/push.sh), which names no
        row's card; the summary's split of its kept rows then took every row as a name and dropped each, and the Board
        showed an empty belt. The rows after a push line are the ones before it."""
        recs = history80()
        one = self.snap(recs)
        self.assertEqual(len(one), 80)
        recs.append(json.dumps({"card": "c79", "issue": 79, "step": "push", "time": "2026-03-01T14:00:00Z", "result": "fail", "sha": "abc79",
                                "kind": "transport", "reason": "no network", "repo": "r"}, separators=(",", ":")))
        self.assertEqual(self.snap(recs), one, "the rows after a push line alone differ from the ones before it")
        self.assertEqual(self.offset(), len("".join(x + "\n" for x in recs).encode()), "the summary did not read the push line")

    def test_rewritten_records_read_whole(self):
        """Bug caught (#531): a summary of records rewritten since (`retry` moves a card's lines out) read on from its
        offset: past the end of shorter records, or, once lines were added past it again, from the middle of a line,
        with the rows of moved cards kept. Either way the summary is made anew from the whole copy, and (#282) says so
        before the rows' long run, so a reader that stops a slow snapshot has the reason."""
        recs = history80()
        self.snap(recs)
        recs = [x for x in recs if json.loads(x)["card"] != "c1"]
        rows = self.snap(recs)
        self.assertEqual((self.err.getvalue().strip(), self.runs), (ANEW, [f"{len(recs)}:0:1"]))
        self.assertEqual(self.offset(), len("".join(x + "\n" for x in recs).encode()))
        self.assertEqual((sum(r["step"] == "landed" for r in rows), any(r["card"] == "c1" for r in rows)), (78, False),
                         "the rows of the shorter records still hold the moved card")
        was = self.offset()
        recs = [x for x in recs if json.loads(x)["card"] != "c2"] + [line("c90", 90, "picked", f"2026-03-01T15:0{t}:00Z") for t in range(10)]
        self.assertGreater(len("".join(x + "\n" for x in recs).encode()), was, "the fixture is wrong: the rewritten copy is not longer")
        rows = self.snap(recs)
        self.assertEqual(self.runs, [f"{len(recs)}:0:1"], "the summary of records rewritten and grown past its offset was not made anew")
        self.assertEqual((sum(r["step"] == "landed" for r in rows), sorted(r["card"] for r in rows if r["step"] != "landed")), (77, ["c80", "c90"]),
                         "the rows of the rewritten records hold a moved card or miss a new one")


if __name__ == "__main__":
    unittest.main()

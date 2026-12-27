# SPDX-License-Identifier: Apache-2.0
"""The archived cards in the snapshot: the landed commits main lacks of the archived cards (parts.onmain()), as the
queue's waitsFor shows them. A whole snapshot, assembled from a state folder and a cards folder (asmfix.py). An archive
file rewritten after the copy (rowsio.archived()) is tested with the real writers in conveyor/tests/snaparchived.test.sh.
Run by conveyor/unit/unit.sh when a module named below changes, or from the repository's root:
python3 -S -m unittest conveyor/pylib/tests/test_snapshot_archived.py."""
# unit: conveyor/pylib/snapshot/parts.py
# unit: conveyor/pylib/snapshot/rowsio.py
# unit: conveyor/pylib/snapshot/records.py
# unit: conveyor/pylib/snapshot/recent.py
import gzip
import importlib
import json
import os
import shutil
import sys
import tempfile
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
asm = importlib.import_module("pylib.tests.asmfix")
rowsio = importlib.import_module("pylib.snapshot.rowsio")
line = asm.line
A, B = "c20261109T010000-ex-1", "c20261109T010000-ex-2"
ARCHIVE = [line(A, 1, "picked", "00:01:00", title="café"), line(B, 2, "picked", "00:02:00"),
           line(A, 1, "landed", "00:03:00", sha="a" * 40), line(B, 2, "landed", "00:04:00", sha="b" * 40)]


class Archived(unittest.TestCase):
    # A fixture for each case: each writes an archive to its state folder.
    def setUp(self):
        asm.putback(self)
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d, True)
        self.st, self.args = asm.fixture(d)
        self.arch = os.path.join(self.st, "archive")
        os.makedirs(self.arch)

    def gz(self, name, lines):
        with open(os.path.join(self.arch, name), "wb") as g:
            g.write(gzip.compress("".join(x + "\n" for x in lines).encode("utf-8")))

    def test_reuse(self):
        """An unchanged build used to read every archived line again."""
        self.gz("cards-2026-11.jsonl.gz", ARCHIVE + [
            line(A, 1, "review", "00:05:00", stop="go"), line(A, 1, "pushed", "00:06:00", sec=3)])
        self.args.append(f"path={self.st}")
        with mock.patch.object(asm.assemble.procs, "dfk", return_value=1000), mock.patch("time.time", return_value=asm.NOW):
            rc, first, err = asm.run_in(self.st, self.args)
            self.assertEqual(rc, 0, err)
            with mock.patch.object(rowsio, "archived", side_effect=AssertionError("archive reread")):
                rc, second, err = asm.run_in(self.st, self.args)
            self.assertEqual(rc, 0, err)
        if first != second:
            self.fail(asm.snapshot_diff(first, second))

    def test_live_reused_stale_archived_titles_after_rowsview_upgrade(self):
        self.gz("cards-2026-11.jsonl.gz", ARCHIVE)
        row = rowsio.rowsview.row

        def old_row(state, consts):
            result = row(state, consts)
            if result["card"] == A:
                result["title"] = "old title"
            return result

        def live_title():
            rc, _, err = asm.run_in(self.st, self.args + ["panel=live"])
            self.assertEqual(rc, 0, err)
            with open(os.path.join(self.st, "snapparts", "recent.json"), encoding="utf-8") as src:
                return next(r["title"] for r in json.load(src)[0] if r["card"] == A)

        with mock.patch("time.time", return_value=asm.NOW):
            with mock.patch.multiple(rowsio.rowsview, __file__=__file__, row=old_row):
                self.assertEqual(live_title(), "old title")
            self.assertEqual(live_title(), "café")

    def test_live_keeps_both_weeks_after_archive_upgrade(self):
        """A live read lost both reporting weeks and the last review after the cards moved."""
        self.gz("cards-2026-11.jsonl.gz", ARCHIVE[:1] + [
            line(A, 1, "review", "00:02:00", stop="go", pick={
                "by": "auto", "choice": {"model": "m", "effort": None}, "group": "ex", "mode": "on"}),
            ARCHIVE[2], *[x.replace("11-10", "11-02") for x in ARCHIVE[1::2]]])
        with mock.patch.object(asm.assemble.procs, "dfk", return_value=1000), mock.patch("time.time", return_value=asm.NOW):
            rc, base, err = asm.run_in(self.st, self.args + ["panel=base"])
            self.assertEqual(rc, 0, err)
            with mock.patch.object(rowsio, "archived", side_effect=AssertionError("live read the archive")):
                rc, live, err = asm.run_in(self.st, self.args + ["panel=live"])
            self.assertEqual(rc, 0, err)
        full, live = json.loads(base), json.loads(live)
        for key in ("week", "prev"):
            self.assertEqual(live["metrics"][key], full["metrics"][key], key)
        self.assertEqual(live["metrics"]["rates"]["d7"], full["metrics"]["rates"]["d7"])
        self.assertEqual(live["cost"]["picks"], full["cost"]["picks"])
        self.assertEqual(live["reviewStops"], full["reviewStops"])

    def test_first_live_read_lost_recent_totals_and_requeued_old_landings(self):
        direct, renamed, retry, retained = (f"c20261001T0{n}0000-ex-0" for n in range(4))
        old = [x.replace("2026-11-10", "2026-10-01") for x in (
            line(direct, 0, "picked", "00:00:00"),
            line(direct, 0, "landed", "00:01:00", sha="c" * 40),
            line(renamed, 0, "picked", "01:00:00", entry="other"),
            line(renamed, 0, "landed", "01:01:00", sha="d" * 40))]
        self.gz("cards-2026-10.jsonl.gz", old)
        self.gz("cards-2026-11.jsonl.gz", ARCHIVE)
        asm.write(os.path.join(self.arch, "ended.jsonl"), "\n".join(old + ARCHIVE) + "\n")
        # Open follow-up #11 keeps this old landing in current records, where live used to requeue it.
        current = [x.replace("2026-11-10", "2026-10-01") for x in (
            line(retained, 0, "picked", "03:00:00"),
            line(retained, 0, "landed", "03:01:00", sha="e" * 40, filing=True),
            line(retained, 0, "filed", "03:02:00", followups=[11]),
            line(retained, 0, "pushed", "03:03:00"))]
        asm.write(os.path.join(self.st, "cards.jsonl"), "\n".join(current + asm.CARDS) + "\n")
        asm.write(os.path.join(self.st, "retried.jsonl"), line(retry, 0, "picked", "02:00:00", entry="again") + "\n"
                  + line(retry, 0, "blocked", "02:01:00") + "\n")
        entries = [{"id": key, "card": card, "title": key, "released": True, "time": "2026-10-01T00:00:00Z"}
                   for key, card in (("first", direct), ("other", None), ("again", retry), ("kept", retained))]
        asm.write(os.path.join(self.st, "testactions", "cards.json"), json.dumps({"cards": entries}))
        with mock.patch("time.time", return_value=asm.NOW):
            rc, live, err = asm.run_in(self.st, self.args + ["panel=live"])
            self.assertEqual(rc, 0, err)
            recent = asm.assemble.recent.read(self.arch).decode().splitlines()
            self.assertEqual({json.loads(x)["card"] for x in recent}, {A, B})
            rc, full, err = asm.run_in(self.st, self.args)
            self.assertEqual(rc, 0, err)
        live, full = json.loads(live), json.loads(full)
        self.assertEqual(live["metrics"]["week"], full["metrics"]["week"])
        q, expected = live["queue"], full["queue"]
        self.assertEqual([x["card"] for x in expected["cards"]], ["again"])
        self.assertEqual(q["cards"], expected["cards"])
        for key in ("ready", "waiting"):
            self.assertEqual(q["picks"][key], expected["picks"][key])

    def test_live_lost_checked_push_when_pre_upgrade_landing_left_recent(self):
        card = "c20261001T000000-ex-8"
        lines = [x.replace("2026-11-10", "2026-10-01") for x in (
            line(card, 8, "picked", "00:00:00"),
            line(card, 8, "landed", "00:01:00", sha="d" * 40, open=["D1"]),
            line(card, 8, "pushed", "00:02:00"),
            line(card, 8, "issue", "00:03:00"))]
        name = "cards-2026-10.jsonl.gz"
        self.gz(name, lines)
        asm.write(os.path.join(os.path.dirname(self.st), "github", "issues"), json.dumps([dict(asm.ISSUES[0], number=8)]))
        ended = os.path.join(self.arch, "ended.jsonl")
        asm.write(ended, "\n".join(lines[:-1]) + "\n")
        recent = os.path.join(self.arch, "recent.jsonl")

        def live():
            rc, out, err = asm.run_in(self.st, self.args + ["panel=live"])
            self.assertEqual(rc, 0, err)
            snap = json.loads(out)
            self.assertNotIn(card, [r["card"] for r in snap["belt"]])
            self.assertIn((8, 1), [(r["issue"], r["landedOpen"]) for r in snap["open"]["held"]])

        def append_after_copy(f, stage):
            # A concurrent archive append must not expose a partial gzip member to the live reader.
            if stage == "copied":
                with open(os.path.join(self.arch, name), "ab") as dst:
                    dst.write(gzip.compress(b"next")[:5])

        with mock.patch("time.time", return_value=asm.NOW):
            asm.write(recent, "\n".join(lines) + "\n")
            live()
            asm.write(recent, "")
            with mock.patch.object(asm.assemble.procs, "snaphook", append_after_copy):
                live()
            # A new archive move invalidates the fold but should not reread old checks.
            with open(ended, "a", encoding="utf-8") as dst:
                dst.write(ARCHIVE[0] + "\n")
            with mock.patch.object(rowsio, "archived", side_effect=AssertionError("archive reread")):
                live()

    def summary(self):
        name = "cards-2026-11.jsonl.gz"
        self.gz(name, ARCHIVE)
        self.path = os.path.join(self.arch, name)
        self.f = asm.assemble.Facts(self.st, asm.assemble.parse(self.args))
        self.c = rowsio.consts(self.f, *self.f.names()[1:])
        self.read([])

    def read(self, live):
        rows = rowsio.rows(live, self.c)
        return rowsio.archrows(self.f, [rowsio.archstat(self.path)], self.c, live, rows)[0]

    def rebuilt(self):
        # A monthly rebuild must retire the full archive summary too.
        legacy = [self.f.state + suffix for suffix in (".archive", ".archrows", ".archpushes", ".archjudged")]
        for path in legacy:
            asm.write(path, "old")
        with mock.patch.object(os, "replace", wraps=os.replace) as replace, \
                mock.patch.object(rowsio, "archived", wraps=rowsio.archived) as reader:
            self.read([])
        reader.assert_called_once()
        replace.assert_called_once()
        src, dest = replace.call_args.args
        self.assertNotEqual(src, dest)
        self.assertEqual(dest, "cards.jsonl.archive." + os.path.basename(self.path))
        self.assertFalse(any(map(os.path.exists, legacy)))

    def test_archive_change(self):
        """A file of the same size with a new modification time must invalidate the summary."""
        self.summary()
        t = os.stat(self.path).st_mtime_ns + 2_000_000_000
        os.utime(self.path, ns=(t, t))
        self.rebuilt()

    def test_month_append_reuses_older_fold_and_joins_split_card(self):
        self.summary()
        name = "cards-2026-12.jsonl.gz"
        extra = [line(A, 1, "review", "00:08:00", stop="go")]
        self.gz(name, extra)
        paths = [self.path, os.path.join(self.arch, name)]
        with mock.patch.object(rowsio, "archived", wraps=rowsio.archived) as read:
            got = rowsio.archrows(self.f, list(map(rowsio.archstat, paths)), self.c, [], [])
        read.assert_called_once_with([rowsio.archstat(paths[1])], [])
        self.assertEqual(got, (rowsio.rows(ARCHIVE + extra, self.c), [], rowsio.judgedline(ARCHIVE + extra)))

    def test_constant_change(self):
        """Reusing rows made with the old review limit leaves stale results."""
        self.summary()
        self.c["max"] += 1
        self.rebuilt()

    def test_whole_range(self):
        """A late whole review used to parse unrelated cards too, even across interleaved lines."""
        self.summary()
        live = [line(B, 2, "whole", "00:07:00", result="kept", tokens={"claude": 9, "codex": 0})]
        expected = rowsio.rows(ARCHIVE + live, self.c)
        with mock.patch.object(rowsio, "archived", side_effect=AssertionError("archive reread")), \
                mock.patch.object(rowsio.views, "records", wraps=rowsio.views.records) as parse:
            self.assertEqual(self.read(live), expected)
        seen = [x for call in parse.call_args_list for x in call.args[0].decode().splitlines() if x in ARCHIVE]
        self.assertEqual(seen, ARCHIVE[1::2])

    def test_archived_shut_card_stops_warning_after_release(self):
        """An archive copy hid the retry, so the snapshot told the owner to retry a queued dependency."""
        a, b = ([line(card, n, "picked", "00:01:00"),
                 line(card, n, "closed", "00:02:00", reason="shut by the owner")] for card, n in ((A, 1), (B, 2)))
        self.gz("cards-2026-11.jsonl.gz", a + b)
        # Release moves A's last line out of the ended list. The archive still holds both cards.
        asm.write(os.path.join(self.st, "retried.jsonl"), a[-1] + "\n")
        asm.write(os.path.join(self.arch, "ended.jsonl"), b[-1] + "\n")
        issues = [{**asm.ISSUES[-1], "number": n, "body": body} for n, body in
                  ((1, ""), (2, ""), (11, "Depends on: #1, #2"))]
        asm.write(os.path.join(self.st, "..", "github", "issues"), json.dumps(issues))
        rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        snap = json.loads(out)
        self.assertEqual([(x["issue"], x["dependency"], x["card"]) for x in snap["needsYou"]["shutDeps"]], [(11, 2, B)])
        waiting = next(w for w in snap["queue"]["waiting"] if w["issue"] == 11)
        self.assertEqual({w["issue"]: w["state"] for w in waiting["waitsOn"]}, {1: "queued", 2: "shut"})

    def test_part_waits_on_an_archived_part_off_main(self):
        """Bug caught (self-heals list, review E2): the snapshot read the landed commits main lacks (soff) from the live
        rows alone, while testpick() reads the ended list too (lib/testaction.sh). Part A landed with a commit main
        does not hold and was archived: the queue showed part B, which depends on A, waiting on nothing, while the pick
        keeps it back."""
        a = "c20261109T010000-ex-0"
        ls = [line(a, 0, "picked", "00:10:00", title="part A"), line(a, 0, "landed", "00:20:00", sha="f" * 40, product=True)]
        self.gz("cards-2026-11.jsonl.gz", ls)
        asm.write(os.path.join(self.arch, "ended.jsonl"), ls[1] + "\n")
        asm.write(os.path.join(self.st, "testactions", "cards.json"), json.dumps({"cards": [
            {"id": "e2", "card": None, "title": "Part B", "time": "2026-11-10T06:00:00Z", "body": f"Do it.\nDepends on: {a}",
             "released": True}]}))
        rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        self.assertEqual([c["waitsFor"] for c in json.loads(out)["queue"]["cards"]], [[a]], out[:600])


if __name__ == "__main__":
    unittest.main()

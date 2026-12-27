# SPDX-License-Identifier: Apache-2.0
"""The archived cards in the snapshot: the landed commits main lacks of the archived cards (parts.onmain()), as the
queue's waitsFor shows them. A whole snapshot, assembled from a state folder and a cards folder (asmfix.py). An archive
file rewritten after the copy (rowsio.archived()) is tested with the real writers in conveyor/tests/snaparchived.test.sh.
Run by conveyor/unit/unit.sh when a module named below changes, or from the repository's root:
python3 -S -m unittest conveyor/pylib/tests/test_snapshot_archived.py."""
# unit: conveyor/pylib/snapshot/parts.py
# unit: conveyor/pylib/snapshot/rowsio.py
# unit: conveyor/pylib/snapshot/records.py
# unit: conveyor/pylib/summaries.py
import contextlib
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
            with contextlib.closing(asm.assemble.records.tables.connect(self.st)) as db:
                row, = db.execute("SELECT row FROM card WHERE archived=1 AND card=?", (A,)).fetchone()
                return json.loads(row)["title"]

        with mock.patch("time.time", return_value=asm.NOW):
            summaries = asm.assemble.records.summaries
            with mock.patch.object(summaries, "version", summaries.version.__wrapped__), \
                    mock.patch.multiple(rowsio.rowsview, __file__=__file__, row=old_row):
                self.assertEqual(live_title(), "old title")
            self.assertEqual(live_title(), "café")

    def test_unchanged_live_read_skips_card_rows_but_sees_new_append(self):
        records = asm.assemble.records
        f = asm.assemble.Facts(self.st, asm.assemble.parse(self.args + ["panel=live"]))
        config = {"consts": rowsio.consts(f, *f.names()[1:]), "prices": {}}
        with mock.patch.dict(records.tables.MEMS, clear=True):
            first = records.copy(f, None, sys.stderr, config)[0]
            with mock.patch.object(records, "jload", wraps=records.jload) as decode, \
                    mock.patch.object(records.state, "answer", side_effect=AssertionError("unchanged samples or logs reread")):
                again = records.copy(f, None, sys.stderr, config)[0]
                self.assertIs(first.rows, again.rows)
                self.assertFalse(any('"startedAt"' in c.args[0] for c in decode.call_args_list))
            records.append(self.st, "samples", '{"time":"2026-11-10T00:00:00Z","slots":2}')
            sampled = records.copy(f, None, sys.stderr, config)[0]
            self.assertEqual(sampled.samples[-1]["slots"], 2)
            self.assertIs(first.rows, sampled.rows)
            records.append(self.st, "cards", line(A, 1, "picked", "00:01:00"))
            new = records.copy(f, None, sys.stderr, config)[0]
            self.assertIn(A, [x["card"] for x in new.rows["cards"]])
            self.assertGreater(new.revs["live"], first.revs["live"])

    def test_unchanged_live_request_does_not_reprice_or_rebuild_metrics(self):
        with open(os.path.join(self.st, "cards.jsonl"), "a", encoding="utf-8") as dst:
            dst.write(line(A, 11, "picked", "03:00:00") + "\n")
            dst.write(line(A, 11, "blocked", "03:01:00", result="blocked", reason="review: no-go") + "\n")
        args = [a for a in self.args if not a.startswith("now=")] + ["panel=live"]
        with mock.patch("time.time", return_value=asm.NOW) as clock, mock.patch.object(asm.assemble.procs, "dfk", return_value=1000):
            rc, first, err = asm.run_in(self.st, args)
            self.assertEqual(rc, 0, err)
            clock.return_value += 1
            with mock.patch.object(asm.assemble.parts, "priced", side_effect=AssertionError("repriced")), \
                    mock.patch.object(asm.assemble.metrics, "cardruns", side_effect=AssertionError("rebuilt runs")), \
                    mock.patch.object(asm.assemble, "guardwindows", side_effect=AssertionError("read samples again")), \
                    mock.patch.object(asm.assemble, "projection", side_effect=AssertionError("rebuilt projection")):
                rc, second, err = asm.run_in(self.st, args)
            self.assertEqual(rc, 0, err)
            before, after = json.loads(first), json.loads(second)
            self.assertNotEqual(before["time"], after["time"])
            self.assertEqual(after["time"], after["health"]["time"])
            self.assertEqual(after["metrics"]["today"]["waitMaxSec"], before["metrics"]["today"]["waitMaxSec"] + 1)
            with mock.patch.dict(asm.assemble.records.tables.MEMS, clear=True):
                rc, fresh, err = asm.run_in(self.st, args)
            self.assertEqual(rc, 0, err)
            self.assertEqual(after, json.loads(fresh))

    def test_archived_run_outside_live_window_is_not_never_run(self):
        old = [x.replace("2026-11-10", "2026-08-01") for x in (
            line(A, 50, "test", "00:01:00", times={"t/a.test.sh": 2}),
            line(A, 50, "landed", "00:02:00", sha="a" * 40))]
        asm.write(os.path.join(self.arch, "ended.jsonl"), "\n".join(old) + "\n")
        for panel in ("tests", "full"):
            asm.write(os.path.join(self.st, "snapshot.live.json" if panel == "tests" else "snapshot.json"), "{}")
            rc, out, err = asm.run_in(self.st, self.args + ["panel=" + panel])
            self.assertEqual(rc, 0, err)
            row = next(x for x in json.loads(out)["tests"]["files"] if x["file"] == "t/a.test.sh")
            self.assertEqual((row["everRun"], row["runsOnRecord"]), (True, 1))

    def test_full_and_heals_read_old_filed_issues_without_copying_all_records(self):
        old = [x.replace("2026-11-10", "2026-08-01") for x in (
            line(A, 50, "picked", "00:01:00"),
            line(A, 50, "bugproof", "00:02:00", speed={"file": "t/a.test.sh", "fix": "deleted"}),
            line(A, 50, "landed", "00:03:00", sha="a" * 40),
            line(B, 51, "landed", "00:04:00", sha="b" * 40))]
        asm.write(os.path.join(self.arch, "ended.jsonl"), "\n".join(old) + "\n")
        asm.write(os.path.join(self.st, "healsdropped.jsonl"), json.dumps(
            {"id": "h1", "dropped": {"why": "harm", "filed": 51, "time": "2026-11-09T00:00:00Z"}}) + "\n")
        asm.write(os.path.join(self.st, "testactions", "filed.jsonl"), json.dumps(
            {"event": "filed", "issue": 50, "file": "t/a.test.sh", "time": "2026-08-01T00:00:00Z"}) + "\n")
        with mock.patch.object(asm.assemble.records, "keepcopy", side_effect=AssertionError("full history copy")), \
                mock.patch("time.time", return_value=asm.NOW):
            rc, live, err = asm.run_in(self.st, self.args + ["panel=live"])
            self.assertEqual(rc, 0, err)
            self.assertIn("t/a.test.sh", json.loads(live)["testSummary"]["removed"])
            for name in ("snapshot.json", "snapshot.live.json"):
                asm.write(os.path.join(self.st, name), live)
            for panel in ("heals", "full", "tests"):
                rc, out, err = asm.run_in(self.st, self.args + ["panel=" + panel])
                self.assertEqual(rc, 0, err)
                if panel != "tests":
                    self.assertEqual(json.loads(out)["selfheals"]["dropped"][0]["dropped"]["state"], "landed")
                if panel != "heals":
                    files = json.loads(out)["tests"]["files"]
                    self.assertTrue(next(x for x in files if x["file"] == "t/a.test.sh")["removed"])

    def test_old_picks_and_branch_landings_survive_the_base_window(self):
        old = [x.replace("2026-11-10", "2026-08-01") for x in (
            line(A, 50, "picked", "00:01:00", title="picked"),
            line(A, 50, "build", "00:01:30", sec=3, model="claude-sonnet-4-5",
                 usage={"input": 1000000, "output": 0, "read": 0, "write": 0, "write1h": 0}),
            line(A, 50, "review", "00:02:00", pick={"by": "auto", "choice": {"model": "m", "effort": None}, "group": "ex", "mode": "on"}),
            line(A, 50, "landed", "00:03:00", sha="a" * 40),
            line(B, 0, "picked", "01:00:00", branch="feature", title="branch"),
            line(B, 0, "landed", "01:01:00", sha="b" * 40))]
        self.gz("cards-2026-08.jsonl.gz", old)
        with mock.patch("time.time", return_value=asm.NOW):
            rc, out, err = asm.run_in(self.st, self.args + ["panel=base"])
        self.assertEqual(rc, 0, err)
        record = json.loads(out)
        self.assertIn(B, [x["card"] for x in record["branches"]])
        pick = next(x for x in record["cost"]["picks"] if x["group"] == "ex")
        self.assertEqual([pick[k] for k in ("cards", "landed", "firstTry", "usd")], [1, 1, 1, 3])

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
            with contextlib.closing(asm.assemble.records.tables.connect(self.st)) as db:
                recent = db.execute("SELECT card FROM card WHERE archived=1 AND ended>=?", (asm.NOW - 14 * 86400,))
                self.assertEqual({cid for cid, in recent}, {A, B})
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
            live()
            # Updating the ended list should not reread old checks.
            with open(ended, "a", encoding="utf-8") as dst:
                dst.write(ARCHIVE[0] + "\n")
            with mock.patch.object(asm.assemble.records.summaries, "loadmonth", side_effect=AssertionError("archive reread")), \
                    mock.patch.object(asm.assemble.procs, "snaphook", append_after_copy):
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

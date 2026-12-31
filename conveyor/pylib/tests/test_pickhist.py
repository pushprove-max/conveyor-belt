# SPDX-License-Identifier: Apache-2.0
"""Unit tests for state.db history indexes."""
# unit: conveyor/pylib/reviewindex.py
# unit: conveyor/pylib/pickhist.py
# unit: conveyor/pylib/state.py
# unit: conveyor/pylib/tables.py
# unit: conveyor/pylib/summaries.py
# unit: conveyor/pylib/daemon.py
import contextlib
import gzip
import importlib
import io
import json
import os
import socket
import sqlite3
import struct
import sys
import tempfile
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
daemon = importlib.import_module("pylib.daemon")
pickhist = importlib.import_module("pylib.pickhist")
state = importlib.import_module("pylib.state")
tables = importlib.import_module("pylib.tables")
summaries = importlib.import_module("pylib.summaries")


def jline(**kw):
    base = {
        "card": "c1",
        "issue": 1,
        "step": "picked",
        "time": "2026-01-01T00:00:00Z",
        "tokens": {"claude": 0, "codex": 0},
        "result": "ok",
        "sha": "",
        "reason": "",
    }
    base.update(kw)
    return json.dumps(base, separators=(",", ":")) + "\n"


def run_state(folder, argv, stdin_bytes=b""):
    err = io.StringIO()
    out = io.StringIO()
    old_in = sys.stdin
    try:
        sys.stdin = io.TextIOWrapper(io.BytesIO(stdin_bytes), encoding="utf-8")
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            rc = state.main(["state.py", folder] + argv)
    finally:
        sys.stdin = old_in
    return rc, out.getvalue(), err.getvalue()


class PickHistTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.folder = self.tmp.name
        os.makedirs(os.path.join(self.folder, "archive"), exist_ok=True)
        self.retried = os.path.join(self.folder, "retried.jsonl")
        self.ended = os.path.join(self.folder, "archive", "ended.jsonl")
        # Otherwise a later call can collect an earlier connection and capture its warning on stderr.
        connect = tables.connect

        def tracked(folder):
            db = connect(folder)
            self.addCleanup(db.close)
            return db

        patch = mock.patch.object(tables, "connect", tracked)
        patch.start()
        self.addCleanup(patch.stop)

    def db(self):
        return sqlite3.connect(os.path.join(self.folder, "state.db"))

    def no_wait(self):
        connect = tables.connect

        def immediate(folder):
            db = connect(folder)
            db.execute("PRAGMA busy_timeout=0")
            return db

        return mock.patch.object(tables, "connect", immediate)

    def test_review_round_survives_retry_archive_and_same_second_append(self):
        query = ["findings", "2026-01-01T00:00:00Z", "2026-01-31T00:00:00Z", '["a.sh"]', ""]
        first = jline(step="review", reason="[P2] other.sh:1 unrelated.").encode()
        last = jline(step="review", reason="[P2] a.sh:2 second.").encode()

        def rounds():
            rc, out, err = run_state(self.folder, query)
            self.assertEqual((rc, err), (0, ""))
            return [json.loads(row)["round"] for row in out.splitlines()]

        for data in (first, last):
            self.assertEqual(run_state(self.folder, ["append", "cards"], data), (0, "", ""))
        with contextlib.closing(self.db()) as db:
            self.assertEqual(db.execute("SELECT path FROM review_findings ORDER BY n").fetchall(),
                             [("other.sh",), ("a.sh",)])
        self.assertEqual(rounds(), [2])
        self.assertEqual(run_state(self.folder, ["rewrite", "cards"], last), (0, "", ""))
        self.assertEqual(run_state(self.folder, ["append", "retried"], first), (0, "", ""))
        self.assertEqual(rounds(), [2])
        path = os.path.join(self.folder, "archive", "retried-2026-01.jsonl.gz")
        with gzip.open(path, "wb") as stream:
            stream.write(first)
        self.assertEqual(run_state(self.folder, ["rewrite", "retried"]), (0, "", ""))
        self.assertEqual(rounds(), [2])
        with mock.patch.object(gzip, "GzipFile", side_effect=AssertionError("reread unchanged archive")):
            self.assertEqual(rounds(), [2])
        with gzip.open(path, "ab") as stream:
            stream.write(first)
        self.assertEqual(rounds(), [3])
        with open(path, "wb") as stream:
            stream.write(b"bad member")
        rc, out, err = run_state(self.folder, query)
        self.assertEqual((rc, out), (1, ""))
        self.assertIn("gzip", err)
        os.unlink(path)
        self.assertEqual(rounds(), [1])

    def test_empty_review_index_backfills_and_rechecks_unknown_positions(self):
        # A newer engine's line must count again once a rewrite replaces it with a known review.
        query = ["findings", "2026-01-01T00:00:00Z", "2026-01-31T00:00:00Z", '["a.sh"]', "1"]
        other = jline(step="review", futureField=True)
        hit = jline(step="review", reason="[P2] ./a.sh:9 missing check.")
        with open(os.path.join(self.folder, "cards.jsonl"), "w", encoding="utf-8") as stream:
            stream.write(other + hit)
        rc, out, err = run_state(self.folder, query)
        self.assertEqual((rc, err, json.loads(out)["round"]), (0, "", 1))
        self.assertEqual(run_state(self.folder, ["rewrite", "cards"], (jline(step="review") + hit).encode()),
                         (0, "", ""))
        with contextlib.closing(self.db()) as db:
            db.execute("DELETE FROM review_findings")
            db.commit()
        rc, out, err = run_state(self.folder, query)
        self.assertEqual((rc, err, json.loads(out)["round"]), (0, "", 2))

    def test_append_does_not_refold_other_cards_or_double_hour_totals(self):
        def facts():
            with contextlib.closing(tables.opened(self.folder, ["cards", "retried"])) as db:
                db.commit()
                return [db.execute(f"SELECT * FROM {t} ORDER BY src,card").fetchall()
                        for t in ("card", "step", "hour", "test", "link")]

        picked = jline() + jline(card="legacy", issue=0)
        self.assertEqual(run_state(self.folder, ["append", "cards"], picked.encode()), (0, "", ""))
        build = jline(step="build", sec=3, model="claude-sonnet-4-5",
                      usage={"input": 1000000, "output": 0, "read": 0, "write": 0, "write1h": 0})
        self.assertEqual(run_state(self.folder, ["append", "cards"], build.encode()), (0, "", ""))
        tail = jline(step="test", times={"a": 2}) + jline(step="landed", followups=[2])
        with mock.patch.object(summaries.rowsview, "fold", wraps=summaries.rowsview.fold) as fold:
            self.assertEqual(run_state(self.folder, ["append", "cards"], tail.encode()), (0, "", ""))
            self.assertEqual(fold.call_count, 2)
        with contextlib.closing(self.db()) as db:
            self.assertEqual(db.execute("SELECT sum(usd),sum(landed) FROM hour").fetchone(), (3, 1))
            self.assertEqual(db.execute("SELECT file FROM test").fetchall(), [("a",)])
            self.assertEqual(db.execute("SELECT b FROM link").fetchall(), [(2,)])
        expected = facts()
        os.unlink(os.path.join(self.folder, "state.db"))
        self.assertEqual(facts(), expected)
        with contextlib.closing(self.db()) as db:
            db.execute("UPDATE meta SET v='obsolete' WHERE k='version'")
            db.execute("DELETE FROM hour")
            db.commit()
        self.assertEqual(facts(), expected)

    def test_damaged_archive_cannot_block_card_append_or_read_or_allow_trim(self):
        path = os.path.join(self.folder, "archive", "cards-2026-01.jsonl.gz")
        raw = jline().encode()
        member = gzip.compress(raw)
        for name, data in ((path, member[:-4]), (path, member[:10] + b"\xff" + member[11:]), (self.ended, b"{\n")):
            with self.subTest(name=name, size=len(data)):
                with open(name, "wb") as f:
                    f.write(data)
                rc, _, err = run_state(self.folder, ["append", "cards"], raw)
                self.assertEqual(rc, 0, err)
                self.assertIn(f"cannot index {name}", err)
                self.assertEqual(run_state(self.folder, ["rewrite", "cards", "archive"])[0], 1)
                rc, text, err = run_state(self.folder, ["ask", "lines", "cards"])
                self.assertEqual((rc, text), (0, raw.decode()), err)
                os.unlink(name)
                self.assertEqual(run_state(self.folder, ["rewrite", "cards"]), (0, "", ""))

    def test_archive_overlap_and_trim_keep_one_landing_after_rebuild(self):
        raw = (jline() + jline(step="build", sec=7) + jline(step="landed")).encode()
        self.assertEqual(run_state(self.folder, ["append", "cards"], raw), (0, "", ""))
        archive = os.path.join(self.folder, "archive")
        os.makedirs(archive, exist_ok=True)
        with gzip.open(os.path.join(archive, "cards-2026-01.jsonl.gz"), "wb") as f:
            f.write(raw)
        for phase in ("overlap", "trim", "lost database"):
            if phase == "trim":
                # The worker died after the archive commit. Its next run appends the same member.
                with gzip.open(os.path.join(archive, "cards-2026-01.jsonl.gz"), "ab") as f:
                    f.write(raw)
                self.assertEqual(run_state(self.folder, ["rewrite", "cards", "archive"], jline(card="c2").encode()), (0, "", ""))
            if phase == "lost database":
                os.unlink(os.path.join(self.folder, "state.db"))
            with contextlib.closing(tables.opened(self.folder, ["cards"])) as db:
                self.assertEqual(db.execute("SELECT archived FROM card WHERE card='c1'").fetchall(), [(1,)], phase)
                self.assertEqual(db.execute("SELECT sum(landed),sum(runsec) FROM hour").fetchone(), (1, 7), phase)
                db.commit()

    def test_rebuild_recovers_retried_test_missing_from_index(self):
        raw = (jline(issue=0) + jline(issue=0, step="test", result="pass", times={"a": 3})).encode()
        self.assertEqual(run_state(self.folder, ["append", "retried"], raw), (0, "", ""))
        with contextlib.closing(self.db()) as db:
            db.execute("DELETE FROM test")
            db.commit()
        self.assertEqual(run_state(self.folder, ["--rebuild"]), (0, "", ""))
        with contextlib.closing(self.db()) as db:
            self.assertEqual(db.execute("SELECT src,file,ok,sec FROM test").fetchall(), [("retried", "a", 1, 3)])

    def test_new_writer_and_old_server_do_not_rebuild_each_others_history(self):
        self.assertEqual(run_state(self.folder, ["append", "cards"], jline().encode()), (0, "", ""))
        config = {"consts": {"max": 3, "shut": [], "nodeps": "none", "yes": "yes", "lintyes": "lint"}, "prices": {}}
        with contextlib.closing(tables.opened(self.folder, ["cards"], config=config)) as db:
            db.commit()
        with mock.patch.object(summaries.rowsview, "fold", wraps=summaries.rowsview.fold) as fold:
            for cid in ("c2", "c3"):
                with mock.patch.object(summaries, "version", return_value="new"):
                    self.assertEqual(run_state(self.folder, ["append", "cards"], jline(card=cid).encode()), (0, "", ""))
                # The owner used to import the entire raw file again after each foreign append.
                with mock.patch.object(tables, "insert", wraps=tables.insert) as insert:
                    with contextlib.closing(tables.opened(self.folder, ["cards"])) as db, db:
                        self.assertEqual(db.execute("SELECT card FROM card WHERE card=?", (cid,)).fetchone(), (cid,))
                    insert.assert_not_called()
            self.assertEqual(fold.call_count, 2)
            with contextlib.closing(tables.opened(self.folder, ["cards"], config=config)) as db:
                self.assertEqual(db.execute("SELECT count(*) FROM card").fetchone(), (3,))
                self.assertEqual(fold.call_count, 2)  # Only the owner folds c2 and c3.

    def test_foreign_rewrite_leaves_all_summary_rows_to_the_owner(self):
        self.assertEqual(run_state(self.folder, ["append", "cards"], jline(title="longer").encode()), (0, "", ""))
        other = jline(card="c2")
        with mock.patch.object(summaries, "version", return_value="new"):
            self.assertEqual(run_state(self.folder, ["append", "cards"], other.encode()), (0, "", ""))
            data = other.encode()
            with mock.patch.object(summaries.rowsview, "fold", wraps=summaries.rowsview.fold) as fold:
                self.assertEqual(run_state(self.folder, ["rewrite", "cards"], data), (0, "", ""))
                fold.assert_not_called()
            # A shorter file used to be imported again on every foreign read until the owner returned.
            with mock.patch.object(tables, "insert", wraps=tables.insert) as insert:
                with contextlib.closing(tables.opened(self.folder, ["cards"])) as db, db:
                    self.assertEqual(db.execute("SELECT card FROM cards").fetchall(), [("c2",)])
                insert.assert_not_called()
        with contextlib.closing(self.db()) as db:
            self.assertEqual(db.execute("SELECT card FROM card").fetchall(), [("c1",)])
        # The raw table no longer names c1. The owner's next read must still remove its summary.
        with contextlib.closing(tables.opened(self.folder, ["cards"])) as db, db:
            self.assertEqual(db.execute("SELECT card FROM card").fetchall(), [("c2",)])

    def test_unchanged_window_skips_rows_while_writer_holds_wal(self):
        self.assertEqual(run_state(self.folder, ["append", "cards"], jline().encode()), (0, "", ""))
        with contextlib.closing(self.db()) as writer, self.no_wait():
            writer.execute("BEGIN IMMEDIATE")
            rev = summaries.revisions(writer)
            with contextlib.closing(tables.opened(self.folder, ["cards"])) as db:
                sql = []
                db.set_trace_callback(sql.append)
                self.assertEqual(summaries.window(db, 0, [], rev["live"]), (rev, None))
                self.assertEqual(len(sql), 1)
                self.assertIn("FROM revisions", sql[0])

    def test_current_readers_do_not_wait_for_writer(self):
        line = jline()
        with self.no_wait():
            self.assertEqual(run_state(self.folder, ["append", "retried"], line.encode())[0], 0)
            with contextlib.closing(self.db()) as writer:
                writer.execute("DELETE FROM retried")
                since = state.since

                def read_again(db, folder, args):
                    self.assertTrue(db.in_transaction)
                    self.assertEqual(run_state(folder, ["ask", "lines", "retried"]), (0, line, ""))
                    return since(db, folder, args)

                with mock.patch.object(state, "since", read_again):
                    rc, out, err = run_state(self.folder, ["ask", "hascard", "retried", "c1", "--", "since", "retried", "0", "-"])
                self.assertEqual((rc, err), (0, ""))
                self.assertEqual(out.splitlines()[::2], ["true", line.strip()])

    def test_rewrite_during_since_cannot_mix_two_snapshots(self):
        old, new = jline(), jline(card="c2")
        since = state.since

        def rewrite(db, folder, args):
            read.side_effect = since
            self.assertEqual(run_state(folder, ["rewrite", "retried"], new.encode()), (0, "", ""))
            return since(db, folder, args)

        with self.no_wait():
            self.assertEqual(run_state(self.folder, ["append", "retried"], old.encode())[0], 0)
            with mock.patch.object(state, "since", side_effect=rewrite) as read:
                rc, out, err = run_state(self.folder, ["ask", "lines", "retried", "--", "since", "retried", "0", "-"])
            self.assertEqual((rc, err), (0, ""))
            self.assertEqual(out.splitlines()[::2], [new.strip(), new.strip()])

    def test_upgrade_from_v3_and_one_row_per_issue_card(self):
        # Bug caught: upgrading a v3 state.db missed pickhist/pickmeta, or multiple lines per card created duplicate rows.
        con = self.db()
        con.execute("CREATE TABLE files (name TEXT PRIMARY KEY, size INTEGER NOT NULL, sum TEXT NOT NULL)")
        con.execute("PRAGMA user_version=3")
        con.commit()
        con.close()

        with open(self.ended, "w", encoding="utf-8") as f:
            f.write(jline(card="cA", issue=10, step="picked", time="2026-01-01T00:00:00Z", entry="eA"))
            f.write(jline(card="cA", issue=10, step="landed", time="2026-01-01T01:00:00Z", sha="abc123", filing=True))
            f.write(jline(card="cA", issue=10, step="filed", time="2026-01-01T02:00:00Z", followups=[20, 21]))
            f.write(jline(card="cA", issue=10, step="pushed", result="ok", time="2026-01-01T03:00:00Z"))
            f.write(jline(card="cB", issue=11, step="closed", result="ok", time="2026-01-01T04:00:00Z", reason="shut"))

        rc, out, err = run_state(self.folder, ["ask", "pickhist", "ended"])
        self.assertEqual(rc, 0)
        self.assertIn("rebuilt the ended pick index", err)
        rows = [json.loads(line) for line in out.strip().splitlines()]
        self.assertEqual([r["step"] for r in rows], ["picked", "landed", "filed", "pushed", "closed"])
        self.assertEqual(rows[0]["entry"], "eA")
        self.assertEqual(rows[1]["sha"], "abc123")
        self.assertTrue(rows[1]["filing"])
        self.assertEqual(rows[2]["followups"], [20, 21])
        self.assertEqual(rows[4]["reason"], "shut")

        con = self.db()
        self.assertEqual(con.execute("PRAGMA user_version").fetchone()[0], 5)
        stored = con.execute(
            "SELECT issue, card, step, result, time, picked_time, entry FROM pickhist WHERE source='ended' ORDER BY issue"
        ).fetchall()
        con.close()
        self.assertEqual(stored, [
            (10, "cA", "pushed", "ok", "2026-01-01T03:00:00Z", "2026-01-01T00:00:00Z", "eA"),
            (11, "cB", "closed", "ok", "2026-01-01T04:00:00Z", None, None),
        ])

    def test_append_and_rewrite_update_index_without_rebuild(self):
        # Bug caught: stdb append/rewrite of retried left pickmeta stale so the next pick needlessly rebuilt from disk.
        line1 = jline(card="c1", issue=5, step="picked", time="2026-01-01T00:00:00Z", entry="e1").encode("utf-8")
        line2 = jline(card="c1", issue=5, step="blocked", result="fail", time="2026-01-01T00:10:00Z").encode("utf-8")
        self.assertEqual(run_state(self.folder, ["append", "retried"], line1)[0], 0)
        self.assertEqual(run_state(self.folder, ["append", "retried"], line2)[0], 0)

        rc, out, err = run_state(self.folder, ["ask", "pickhist", "retried"])
        self.assertEqual(rc, 0)
        self.assertEqual(err, "")
        self.assertEqual([json.loads(l)["step"] for l in out.strip().splitlines()], ["picked"])
        con = self.db()
        self.assertEqual(
            con.execute("SELECT step, result, time, picked_time FROM pickhist WHERE source='retried'").fetchone(),
            ("blocked", "fail", "2026-01-01T00:10:00Z", "2026-01-01T00:00:00Z"),
        )
        con.close()

        # Rewriting retried keeps pickhist in sync without a rebuild log on the next read.
        kept = jline(card="c2", issue=6, step="picked", time="2026-01-02T00:00:00Z").encode("utf-8")
        self.assertEqual(run_state(self.folder, ["rewrite", "retried"], kept)[0], 0)
        rc, out, err = run_state(self.folder, ["ask", "hascard", "retried", "c1"])
        self.assertEqual((rc, out.strip(), err), (0, "false", ""))
        rc, out, err = run_state(self.folder, ["ask", "hascard", "retried", "c2"])
        self.assertEqual((rc, out.strip(), err), (0, "true", ""))

    def test_ended_pickindex_append_updates_incrementally(self):
        # Bug caught: archwrite's pickindex ended append failed to keep pickmeta in sync after archappend already updated mtime.
        l1 = jline(card="cE1", issue=1, step="landed", time="2026-01-01T00:00:00Z", sha="s1").encode("utf-8")
        l2 = jline(card="cE2", issue=2, step="closed", time="2026-01-01T01:00:00Z", reason="shut").encode("utf-8")
        with open(self.ended, "wb") as f:
            f.write(l1)
        self.assertEqual(run_state(self.folder, ["pickindex", "ended", "append"], l1)[0], 0)
        with open(self.ended, "ab") as f:
            f.write(l2)
        rc, _, err = run_state(self.folder, ["pickindex", "ended", "append"], l2)
        self.assertEqual((rc, err), (0, ""))
        rc, out, err = run_state(self.folder, ["ask", "pickhist", "ended"])
        self.assertEqual((rc, err), (0, ""))
        self.assertEqual([json.loads(l)["card"] for l in out.strip().splitlines()], ["cE1", "cE2"])

    def test_unreadable_files_not_opened_when_index_is_current(self):
        # Bug caught: pickhist opened retried.jsonl or archive/ended.jsonl even when pickmeta matched os.stat().
        with open(self.retried, "w", encoding="utf-8") as f:
            f.write(jline(card="cR", issue=7, step="picked", time="2026-01-01T00:00:00Z"))
        with open(self.ended, "w", encoding="utf-8") as f:
            f.write(jline(card="cE", issue=8, step="landed", time="2026-01-01T00:00:00Z", sha="aa"))
        self.assertEqual(run_state(self.folder, ["ask", "pickhist", "retried"])[0], 0)
        self.assertEqual(run_state(self.folder, ["ask", "pickhist", "ended"])[0], 0)

        os.chmod(self.retried, 0)
        os.chmod(self.ended, 0)
        self.addCleanup(lambda: (os.chmod(self.retried, 0o600), os.chmod(self.ended, 0o600)))

        rc, out, err = run_state(self.folder, ["ask", "pickhist", "retried", "--", "pickhist", "ended", "--", "hascard", "retried", "cR"])
        self.assertEqual((rc, err), (0, ""))
        lines = out.strip().splitlines()
        self.assertEqual(len(lines), 3)
        self.assertEqual(json.loads(lines[0])["issue"], 7)
        self.assertEqual(json.loads(lines[1])["issue"], 8)
        self.assertEqual(lines[2], "true")

    def test_dropped_table_and_external_edit_rebuild_with_log(self):
        # Bug caught: DROP TABLE pickhist or an external append to retried.jsonl was not detected and rebuilt.
        with open(self.retried, "w", encoding="utf-8") as f:
            f.write(jline(card="c1", issue=1, step="picked"))
        self.assertEqual(run_state(self.folder, ["ask", "pickhist", "retried"])[0], 0)

        con = self.db()
        con.execute("DROP TABLE pickhist")
        con.commit()
        con.close()
        rc, out, err = run_state(self.folder, ["ask", "pickhist", "retried"])
        self.assertEqual(rc, 0)
        self.assertIn("rebuilt the retried pick index", err)
        self.assertEqual(json.loads(out)["issue"], 1)

        with open(self.retried, "a", encoding="utf-8") as f:
            f.write(jline(card="c2", issue=2, step="picked"))
        rc, out, err = run_state(self.folder, ["ask", "pickhist", "retried"])
        self.assertEqual(rc, 0)
        self.assertIn("rebuilt the retried pick index", err)
        self.assertIn("indexed 1 lines", err)
        self.assertEqual([json.loads(l)["issue"] for l in out.strip().splitlines()], [1, 2])

    def test_retried_start_and_grown_fields_preserved(self):
        # Bug caught (E1): pickhist dropped grown.slices[].files, start.handed, start.time, and step on start lines
        # with replaces and no plan, so testpick() let a card start before the slice filed in place of its wait.
        with open(self.retried, "w", encoding="utf-8") as f:
            f.write(jline(card="cX", issue=7, step="start", time="2026-11-01T00:00:01Z",
                          replaces=[{"n": 101, "files": ["a.sh"], "open": True}]))
            f.write(jline(card="cX", issue=7, step="grown", time="2026-11-01T00:00:02Z",
                          grown={"filed": [102], "slices": [{"files": ["a.sh"]}]}))
            f.write(jline(card="cY", issue=7, step="start", time="2026-11-02T00:00:01Z",
                          handed=[{"n": 101, "files": ["b.sh"], "to": [102]}]))

        rc, out, err = run_state(self.folder, ["ask", "pickhist", "retried"])
        self.assertEqual(rc, 0)
        self.assertIn("rebuilt the retried pick index", err)
        rows = [json.loads(l) for l in out.strip().splitlines()]
        self.assertEqual(len(rows), 3)
        self.assertEqual(rows[0]["step"], "start")
        self.assertEqual(rows[0]["time"], "2026-11-01T00:00:01Z")
        self.assertEqual(rows[0]["replaces"], [{"n": 101, "files": ["a.sh"], "open": True}])
        self.assertEqual(rows[1]["step"], "grown")
        self.assertEqual(rows[1]["grown"], {"filed": [102], "slices": [{"files": ["a.sh"]}]})
        self.assertEqual(rows[2]["step"], "start")
        self.assertEqual(rows[2]["time"], "2026-11-02T00:00:01Z")
        self.assertEqual(rows[2]["handed"], [{"n": 101, "files": ["b.sh"], "to": [102]}])

    def test_deleted_rows_rebuild_with_log(self):
        # Bug caught (E4): DELETE FROM pickhist while leaving pickmeta returned empty history with no rebuild log.
        with open(self.ended, "w", encoding="utf-8") as f:
            f.write(jline(card="cE", issue=8, step="landed", time="2026-01-01T00:00:00Z", sha="aa"))
        self.assertEqual(run_state(self.folder, ["ask", "pickhist", "ended"])[0], 0)

        con = self.db()
        con.execute("DELETE FROM pickhist WHERE source = 'ended'")
        con.commit()
        con.close()
        rc, out, err = run_state(self.folder, ["ask", "pickhist", "ended"])
        self.assertEqual(rc, 0)
        self.assertIn("rebuilt the ended pick index", err)
        self.assertIn("index rows were missing", err)
        self.assertEqual(json.loads(out)["card"], "cE")

        # Bug caught: indexing a brand-new empty file (0 lines, no prior meta) logged a spurious rebuild to stderr,
        # which broke callers merging stderr on first upnext() after records.sh created an empty retried.jsonl.
        with open(self.retried, "w", encoding="utf-8"):
            pass
        self.assertEqual(run_state(self.folder, ["ask", "pickhist", "retried"]), (0, "", ""))
        self.assertEqual(run_state(self.folder, ["ask", "pickhist", "retried"]), (0, "", ""))

    def test_pickcard_without_opening_retried_and_tracks_changes(self):
        # Bug caught (E2): planstamp()/planlinesas() opened retried.jsonl via lines/retriedcard instead of pickhist.
        l1 = jline(card="cR1", issue=0, step="picked", time="2026-01-01T00:00:00Z", entry="e1")
        with open(self.retried, "w", encoding="utf-8") as f:
            f.write(l1)
        self.assertEqual(run_state(self.folder, ["pickindex", "retried", "rebuild"])[0], 0)

        os.chmod(self.retried, 0)
        self.addCleanup(lambda: os.chmod(self.retried, 0o600))
        rc, out, err = run_state(self.folder, ["ask", "pickcard", "retried", "cR1", "--", "pickcard", "retried", "cNOPE"])
        self.assertEqual((rc, err), (0, ""))
        first, missing = (json.loads(l) for l in out.strip().splitlines())
        self.assertEqual(missing, [])
        self.assertEqual(len(first), 1)
        self.assertEqual((first[0][0], first[0][1], first[0][4]), (0, "cR1", "picked"))

        os.chmod(self.retried, 0o600)
        l2 = jline(card="cR1", issue=0, step="blocked", result="fail", time="2026-01-01T00:05:00Z")
        with open(self.retried, "a", encoding="utf-8") as f:
            f.write(l2)
        rc, out, err = run_state(self.folder, ["ask", "pickcard", "retried", "cR1"])
        self.assertEqual(rc, 0)
        self.assertIn("rebuilt the retried pick index", err)
        second = json.loads(out)
        self.assertNotEqual(first, second)
        self.assertEqual(second[0][4], "blocked")

    def test_retried_main_red_preserved(self):
        # Bug caught (E6): pickhist dropped mainRed on retried picked lines, so redpick() could not read .was
        # from the index without opening retried.jsonl.
        l1 = jline(card="cR1", issue=0, step="picked", time="2026-01-01T00:00:00Z", mainRed="deadbeef1111").encode("utf-8")
        l2 = jline(card="cR1", issue=0, step="blocked", result="fail", time="2026-01-01T00:05:00Z").encode("utf-8")
        l3 = jline(card="cR2", issue=0, step="picked", time="2026-01-01T00:10:00Z", mainRed="deadbeef2222").encode("utf-8")
        with open(self.retried, "wb") as f:
            f.write(l1 + l2)
        self.assertEqual(run_state(self.folder, ["pickindex", "retried", "rebuild"])[0], 0)
        self.assertEqual(run_state(self.folder, ["append", "retried"], l3)[0], 0)

        rc, out, err = run_state(self.folder, ["ask", "pickhist", "retried"])
        self.assertEqual((rc, err), (0, ""))
        rows = [json.loads(line) for line in out.strip().splitlines()]
        self.assertEqual([(r["card"], r["step"], r.get("mainRed")) for r in rows], [
            ("cR1", "picked", "deadbeef1111"),
            ("cR2", "picked", "deadbeef2222"),
        ])

        with open(self.ended, "wb") as f:
            f.write(l1)
        rc, out, _ = run_state(self.folder, ["ask", "pickhist", "ended"])
        self.assertEqual(rc, 0)
        self.assertNotIn("mainRed", json.loads(out))

    def test_daemon_pickindex_append_reads_stdin(self):
        # Bug caught (E3): daemon only read stdin for append and rewrite, so pickindex ended append got None,
        # silently returned 0, and left pickmeta stale so the next pick rebuilt the ended file.
        def send_frame(sock, kind, payload=b""):
            sock.sendall(kind + struct.pack(">I", len(payload)) + payload)

        def call_daemon(folder, args, stdin_bytes=b""):
            s_srv, s_cli = socket.socketpair()
            try:
                send_frame(s_cli, b"M", b"state")
                send_frame(s_cli, b"F", folder.encode("utf-8"))
                for a in args:
                    send_frame(s_cli, b"A", a.encode("utf-8"))
                send_frame(s_cli, b"D")
                if daemon.MODULES["state"].reads(args):
                    if stdin_bytes:
                        send_frame(s_cli, b"I", stdin_bytes)
                    send_frame(s_cli, b"E")
                s_cli.shutdown(socket.SHUT_WR)
                req = type("Req", (), {"data": None, "out": io.StringIO(), "err": io.StringIO()})()
                with (
                    mock.patch.object(daemon, "REQ", req),
                    contextlib.redirect_stdout(req.out),
                    contextlib.redirect_stderr(req.err),
                ):
                    mod, got_folder, got_args = daemon.called(s_srv)
                    rc = mod.run(got_folder, got_args)
                return rc, req.out.getvalue(), req.err.getvalue()
            finally:
                s_srv.close()
                s_cli.close()

        self.assertFalse(daemon.MODULES["state"].reads(["pickindex", "ended", "rebuild"]))
        self.assertTrue(daemon.MODULES["state"].reads(["pickindex", "ended", "append"]))

        with (
            mock.patch.dict(os.environ),
            mock.patch.object(tables, "MEMLOCK", tables.MEMLOCK),
            mock.patch.object(tables, "NEWLOCK", tables.NEWLOCK),
            mock.patch.object(state, "DAEMON", state.DAEMON),
            mock.patch.dict(daemon.MODULES),
            mock.patch.dict(tables.MEMS, clear=True),
        ):
            daemon.statesetup()
            l1 = jline(card="cD1", issue=1, step="landed", time="2026-01-01T00:00:00Z", sha="s1").encode("utf-8")
            l2 = jline(card="cD2", issue=2, step="closed", time="2026-01-01T01:00:00Z", reason="shut").encode("utf-8")
            with open(self.ended, "wb") as f:
                f.write(l1)
            rc, _, err = call_daemon(self.folder, ["pickindex", "ended", "rebuild"])
            self.assertEqual(rc, 0)
            self.assertIn("rebuilt the ended pick index", err)
            with open(self.ended, "ab") as f:
                f.write(l2)
            rc, _, err = call_daemon(self.folder, ["pickindex", "ended", "append"], l2)
            self.assertEqual((rc, err), (0, ""))
            rc, out, err = call_daemon(self.folder, ["ask", "pickhist", "ended"])
            self.assertEqual((rc, err), (0, ""))
            self.assertEqual([json.loads(l)["card"] for l in out.strip().splitlines()], ["cD1", "cD2"])

    def test_records_qended_updates_pickhist(self):
        # Bug caught (E7, hd6165e0c389c): Python snapshot records.qended() replaced archive/ended.jsonl without
        # updating pickhist/pickmeta, so the next pick logged a rebuild of the ended pick index.
        records = importlib.import_module("pylib.snapshot.records")
        with open(self.ended, "w", encoding="utf-8") as f:
            f.write(jline(card="cQ1", issue=1, step="picked", time="2026-01-01T00:00:00Z"))
        self.assertEqual(run_state(self.folder, ["pickindex", "ended", "rebuild"])[0], 0)
        landed = jline(card="cQ1", issue=1, step="landed", time="2026-01-01T00:05:00Z", sha="abc").strip()
        records.qended(os.path.dirname(self.ended), [landed])
        rc, out, err = run_state(self.folder, ["ask", "pickhist", "ended"])
        self.assertEqual(rc, 0)
        self.assertNotIn("rebuilt the ended pick index", err)
        self.assertEqual([json.loads(l)["step"] for l in out.strip().splitlines()], ["picked", "landed"])

    def _seed_legacy_pickmeta(self, source, path, lines, extra_rows):
        # Recreate the pre-versioning 7-column pickmeta table and pre-fix grown rows (no result or cards).
        con = self.db()
        try:
            con.execute("DROP TABLE IF EXISTS pickmeta")
            con.execute(
                "CREATE TABLE pickmeta ("
                "source TEXT PRIMARY KEY, exists_flag INTEGER NOT NULL, "
                "size INTEGER NOT NULL, ino INTEGER NOT NULL, mtime_ns INTEGER NOT NULL, "
                "lines INTEGER NOT NULL, next_seq INTEGER NOT NULL)"
            )
            con.execute("DELETE FROM pickhist WHERE source = ?", (source,))
            st = os.stat(path)
            con.execute(
                "INSERT INTO pickmeta (source, exists_flag, size, ino, mtime_ns, lines, next_seq) VALUES (?, 1, ?, ?, ?, ?, ?)",
                (source, st.st_size, st.st_ino, st.st_mtime_ns, lines, lines),
            )
            con.executemany(
                "INSERT INTO pickhist (source, issue, card, first_n, last_n, step, result, time, picked_time, entry, main_red, extra) "
                "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                extra_rows,
            )
            con.commit()
        finally:
            con.close()

    def test_legacy_pickmeta_without_version_rebuilds_for_grown_split(self):
        # Bug caught (E1): existing pickhist rows lacked grown.result and grown.cards while pickmeta still matched
        # os.stat(), so splitparts skipped archived grown splits and pickindex ended append left stale rows in place.
        grown_both = jline(card="cG1", issue=9, step="grown", result="split",
                           grown={"filed": [12], "cards": ["cCard12"]})
        grown_cards = jline(card="cG2", issue=9, step="grown", result="split",
                            grown={"cards": ["cCardOnly"]})
        old_extra = json.dumps([[0, {"step": "grown", "grown": {"filed": [12]}, "card": "cG1", "issue": 9}]])
        old_rows = [("ended", 9, "cG1", 0, 0, "grown", "split", "2026-01-01T00:00:00Z", None, None, None, old_extra)]
        with open(self.ended, "w", encoding="utf-8") as f:
            f.write(grown_both + grown_cards)
        self.assertEqual(run_state(self.folder, ["pickindex", "ended", "rebuild"])[0], 0)
        self._seed_legacy_pickmeta("ended", self.ended, 2, old_rows)

        rc, out, err = run_state(self.folder, ["ask", "splitparts", "9"])
        self.assertEqual(rc, 0, err)
        self.assertIn("rebuilt the ended pick index", err)
        self.assertIn("index version changed from 0 to 2", err)
        self.assertEqual([json.loads(x) for x in out.splitlines()], [12, "cCard12", "cCardOnly"])
        rc, out, err = run_state(self.folder, ["ask", "splitparts", "9"])
        self.assertEqual((rc, err), (0, ""))
        self.assertEqual([json.loads(x) for x in out.splitlines()], [12, "cCard12", "cCardOnly"])

        # Same legacy state, but archwrite's pickindex ended append runs before any splitparts query.
        self._seed_legacy_pickmeta("ended", self.ended, 2, old_rows)
        tail = jline(card="cTail", issue=99, step="landed", time="2026-01-02T00:00:00Z", sha="a" * 40)
        with open(self.ended, "a", encoding="utf-8") as f:
            f.write(tail)
        rc, _, err = run_state(self.folder, ["pickindex", "ended", "append"], tail.encode("utf-8"))
        self.assertEqual(rc, 0, err)
        self.assertIn("rebuilt the ended pick index", err)
        self.assertIn("index version changed from 0 to 2", err)
        rc, out, err = run_state(self.folder, ["ask", "splitparts", "9"])
        self.assertEqual((rc, err), (0, ""))
        self.assertEqual([json.loads(x) for x in out.splitlines()], [12, "cCard12", "cCardOnly"])

        # Same legacy state for retried: append retried invalidates pickmeta instead of bumping version over stale rows.
        with open(self.retried, "w", encoding="utf-8") as f:
            f.write(grown_both)
        self.assertEqual(run_state(self.folder, ["pickindex", "retried", "rebuild"])[0], 0)
        self._seed_legacy_pickmeta(
            "retried", self.retried, 1,
            [("retried", 9, "cG1", 0, 0, "grown", "split", "2026-01-01T00:00:00Z", None, None, None, old_extra)],
        )
        rc, _, err = run_state(self.folder, ["append", "retried"], grown_cards.encode("utf-8"))
        self.assertEqual(rc, 0, err)
        rc, out, err = run_state(self.folder, ["ask", "pickhist", "retried"])
        self.assertEqual(rc, 0, err)
        self.assertIn("rebuilt the retried pick index", err)
        rows = [json.loads(l) for l in out.splitlines()]
        self.assertEqual(
            [(r["card"], r.get("result"), r["grown"]) for r in rows],
            [("cG1", "split", {"filed": [12], "cards": ["cCard12"]}), ("cG2", "split", {"cards": ["cCardOnly"]})],
        )


if __name__ == "__main__":
    unittest.main()

# SPDX-License-Identifier: Apache-2.0
"""Kept files and timeouts of the live snapshot writer."""
# unit: conveyor/pylib/watch.py
# unit: conveyor/pylib/watchsnap.py
# unit: conveyor/pylib/snapshot/cleanup.py
import contextlib
import io
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from pylib import locks, state, watch


class PushFeed(unittest.TestCase):
    def test_late_timeout_keeps_the_issue_list_published_during_the_read(self):
        with tempfile.TemporaryDirectory() as root:
            stream = watch.Stream(root, str(Path(root) / "cards"), root)
            self.addCleanup(shutil.rmtree, stream.github)
            issues = Path(stream.github) / "issues"
            issues.write_text("[]\n")
            os.utime(issues, (100, 100))
            writer = Path(__file__).resolve().parents[2] / "lib" / "github.sh"
            run = subprocess.run

            def slow_update(command, **kwargs):
                # Only the real writer can show that an unchanged answer is published before prsync.
                result = run(["bash", "-c", """
                    . "$1"
                    openissues() { echo '[]'; }
                    flakyreopened() { :; }
                    _tracker_type() { echo linear; }
                    cifeedsync() { :; }
                    prsync() { exit 124; }
                    github "$2"
                """, "bash", writer, command[-1]])
                self.assertEqual(result.returncode, 124)
                raise subprocess.TimeoutExpired(command, kwargs["timeout"])

            with mock.patch.object(subprocess, "run", side_effect=slow_update), mock.patch.object(watch.Out, "send") as send:
                self.assertFalse(stream.read_github())
            self.assertEqual(issues.read_text(), "[]\n")
            self.assertEqual(issues.stat().st_mtime, 100)
            self.assertIn("after the issue list was saved", send.call_args.kwargs["error"])

    def test_ci_feed_change_triggers_refresh_and_identical_poll_stays_quiet(self):
        """Bug caught: watch.py omitted 'ci' from github_files(), so remote CI state changes did not trigger a snapshot refresh."""
        with tempfile.TemporaryDirectory() as root:
            stream = watch.Stream(root, str(Path(root) / "cards"), root)
            self.addCleanup(shutil.rmtree, stream.github)
            ci_path = Path(stream.github) / "ci"
            payload = {"mode": "on", "sha": "a" * 40, "names": ["Gate"], "state": "green",
                       "reason": "all 1 check(s) passed", "url": "https://github.com/o/r/runs/1", "checks": [], "unpushed": 0}
            ci_path.write_text(json.dumps(payload) + "\n")
            with mock.patch.object(subprocess, "run") as run:
                self.assertFalse(stream.read_github())
                run.assert_called_once()

            def flip_ci(_cmd, **_kw):
                updated = {**payload, "state": "red", "reason": "Gate (ci: failure)"}
                ci_path.write_text(json.dumps(updated) + "\n")
                return mock.Mock(returncode=0)

            with mock.patch.object(subprocess, "run", side_effect=flip_ci):
                self.assertTrue(stream.read_github())

    def test_push_changes_reach_the_feed_within_five_seconds_without_a_build(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        root = Path(folder.name)
        stream = watch.Stream(folder.name, str(root / "cards"), folder.name)
        self.addCleanup(shutil.rmtree, stream.github)
        stream.started = True
        path = root / "pushing"
        pr = root / "landingpr.json"
        clock = stream.snapped = 100.0
        sent = []

        def read(env, state):
            self.assertEqual(env["CONVEYOR_SNAPWHY"], "kept")
            push = json.loads(path.read_text()) if path.exists() else None
            health = {"pushing": push, "landingMerged": json.loads(pr.read_text()) if pr.exists() else None}
            return mock.Mock(returncode=0, stdout=json.dumps({"health": health})), None

        def send(kind, **fields):
            if kind == "snapshot":
                sent.append((clock, fields["snap"]["health"]["pushing"]))

        # Run each queued read on the polling thread so the virtual clock also dates the send.
        def advance(delay):
            nonlocal clock
            if stream.pending:
                self.assertEqual(stream.pending, "kept")
                with mock.patch.object(stream.cond, "wait", side_effect=StopIteration), self.assertRaises(StopIteration):
                    stream.snapshots()
            clock += delay
            if clock > 115:
                raise StopIteration
            if clock in (100.5, 101, 101.5, 104):
                path.write_text(json.dumps({"stage": "hook" if clock == 104 else "tests", "done": int(clock * 2)}))
                os.utime(path, (clock, clock))
            if clock == 107:
                path.unlink()
            # A merge writes no push progress, but must still wake a kept read.
            if clock == 110:
                pr.write_text(json.dumps({"number": 42, "merged": "2026-12-28T12:00:00Z"}))

        with mock.patch.dict(os.environ, XDG_CACHE_HOME=folder.name, XDG_DATA_HOME=folder.name), \
                mock.patch.object(watch, "time", monotonic=lambda: clock, time=lambda: clock, sleep=advance), \
                mock.patch.object(watch.threading, "Thread"), mock.patch.object(watch, "run_snapshot", read), \
                mock.patch.object(watch.Out, "send", send), self.assertRaises(StopIteration):
            stream.run()
        self.assertEqual([p and p["stage"] for _, p in sent], ["tests", "tests", "hook", None, None])
        self.assertEqual(sent[1][1]["done"], 203)
        for (at, _), wrote in zip(sent, (100.5, 101.5, 104, 107, 110)):
            self.assertTrue(0 <= at - wrote <= 5)
        self.assertGreaterEqual(sent[1][0] - sent[0][0], 2)


class ClearBuildFiles(unittest.TestCase):
    def test_archive_skips_small_rewrites_and_releases_the_wal_with_a_live_connection(self):
        # Keep the daemon's connection open so closing the last connection cannot clear the WAL.
        with tempfile.TemporaryDirectory() as d, contextlib.closing(state.connect(d)) as db:
            wal = Path(d) / "state.db-wal"
            args = ["state", d, "vacuum"]
            db.execute("CREATE TABLE scratch(data BLOB)")
            db.execute("INSERT INTO scratch VALUES (zeroblob(131072)), (zeroblob(2097152))")
            db.execute("DELETE FROM scratch WHERE rowid = 1")
            free = db.execute("PRAGMA freelist_count").fetchone()[0]
            self.assertGreater(free, 0)
            self.assertGreater(wal.stat().st_size, 0)
            self.assertEqual(state.main(args), 0)
            self.assertEqual(db.execute("PRAGMA freelist_count").fetchone()[0], free)
            self.assertEqual(wal.stat().st_size, 0)

            db.execute("DELETE FROM scratch")
            self.assertEqual(state.main(args), 0)
            self.assertEqual(db.execute("PRAGMA freelist_count").fetchone()[0], 0)
            self.assertEqual(wal.stat().st_size, 0)

    def test_archive_reports_a_blocked_wal_truncation(self):
        with tempfile.TemporaryDirectory() as d, contextlib.closing(state.connect(d)) as writer:
            writer.execute("BEGIN IMMEDIATE")
            db = state.connect(d)
            db.execute("PRAGMA busy_timeout=0")
            with mock.patch.object(state, "connect", return_value=db), contextlib.redirect_stderr(io.StringIO()) as err:
                with self.assertRaises(SystemExit) as caught:
                    state.main(["state", d, "vacuum"])
                self.assertNotEqual(caught.exception.code, 0)
                self.assertIn("state.db-wal", err.getvalue())
                self.assertIn("busy", err.getvalue())

    def test_archive_vacuum_leaves_busy_snapshot_files_and_removes_only_idle_caches(self):
        # A live reader's hard link can outlast the checked lock. Neither may lose its input.
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            (root / "archive").mkdir()
            obsolete = ["cards.jsonl." + suffix for suffix in (
                "archive", "archive.cards-2026-11.jsonl.gz", "archrows", "cardruns", "cardruns.db",
                "cardruns.db.lanes", "rows", "copy", "copy.at", "copy.counts", "copy.r99999999",
                "health.copy", "tests.copy", "testRevs.copy")]
            obsolete += ["retried.jsonl.rows", "retried.jsonl.tests.copy", "archive/ended.jsonl.tests.copy",
                         "testcache.tsv", "snapshot.json.records.99999999", "snapshot.live.json.runs.99999999"]
            keep = ["cards.jsonl", "retried.jsonl", "archive/ended.jsonl", "archive/cards-2026-11.jsonl.gz",
                    "control.json", "cards.jsonl.copy.jsonl", "cards.jsonl.tests", "testcache.tsv.new",
                    "snapshot.json.records", "snapshot.json.runs", f"snapshot.json.records.{os.getpid()}"]
            for name in obsolete + keep:
                (root / name).write_bytes(b"original")
            args = ["state", d, "vacuum"]
            with locks.held(root / "snapshot.json.lock"):
                self.assertEqual(state.main(args), 0)
                self.assertTrue(all((root / n).exists() for n in obsolete))
            db = (root / "state.db").stat().st_ino
            link = root / f"cards.jsonl.copy.r{os.getpid()}"
            os.link(root / "cards.jsonl.copy", link)
            watch.cleanup(d)
            self.assertTrue(all((root / n).exists() for n in obsolete))
            link.unlink()
            with locks.held(root / "cards.jsonl.checked.lock"):
                watch.cleanup(d)
                self.assertTrue(all((root / n).exists() for n in obsolete))
            self.assertEqual(state.main(args), 0)
            self.assertFalse([n for n in obsolete if (root / n).exists()])
            self.assertEqual((root / "state.db").stat().st_ino, db)
            for name in keep:
                self.assertEqual((root / name).read_bytes(), b"original", name)

    def test_a_killed_build_s_map_and_runs_files_go_and_the_kept_ones_stay(self):
        """Bug caught (self-heals): SNAP_TEMP named only snapshot.json.<pid> and snapshot.json.records.<pid>, so a
        build killed at its limit left its snapshot.json.map.<pid> and snapshot.json.runs.<pid> (snapkeep) in the
        state folder. The build here is this process, of the group given; the kept files carry no pid and stay."""
        pid = os.getpid()
        with tempfile.TemporaryDirectory() as d:
            kept = [base + ext for base in ('snapshot.json', 'snapshot.live.json') for ext in ('', '.map', '.runs')]
            for n in kept + [f'{base}.{k}{pid}' for base in kept for k in ('', 'records.') if not k or base.endswith('.json')]:
                with open(os.path.join(d, n), 'w', encoding='utf-8') as f:
                    f.write('x\n')
            self.assertTrue(watch.clear_build_files(d, os.getpgid(0)))
            self.assertEqual(sorted(os.listdir(d)), kept, 'the state folder after the build files were cleared')

    def test_live_publish_during_timeout_prevents_stale_failure(self):
        # A live writer can replace its record while the feed kills a slow read. The full file never changes.
        with tempfile.TemporaryDirectory() as d:
            before = watch.kept_key(d)
            with open(os.path.join(d, 'snapshot.live.json'), 'w', encoding='utf-8') as f:
                f.write('{}\n')
            self.assertIsNone(watch.snapshot_timed_out(d, -1, before))
            self.assertFalse(os.path.exists(os.path.join(d, 'snapshot.live.json.failed')))

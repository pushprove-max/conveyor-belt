# SPDX-License-Identifier: Apache-2.0
"""Kept files and timeouts of the live snapshot writer."""
# unit: conveyor/pylib/watch.py
# unit: conveyor/pylib/snapshot/cleanup.py
import os
import tempfile
import unittest
from pathlib import Path

from pylib import locks, state, watch


class ClearBuildFiles(unittest.TestCase):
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

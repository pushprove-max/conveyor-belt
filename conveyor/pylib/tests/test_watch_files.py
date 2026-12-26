# SPDX-License-Identifier: Apache-2.0
"""Kept files and timeouts of the live snapshot writer."""
# unit: conveyor/pylib/watch.py
import os
import tempfile
import unittest

from pylib import watch


class ClearBuildFiles(unittest.TestCase):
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

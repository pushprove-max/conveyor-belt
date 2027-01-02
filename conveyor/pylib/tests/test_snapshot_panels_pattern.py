# SPDX-License-Identifier: Apache-2.0
"""Pattern-scan panel tests split from test_snapshot_panels.py to stay under 1000 lines."""
import json
import os
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
CONVEYOR = os.path.dirname(os.path.dirname(HERE))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)

from pylib.snapshot import heals as snapshot_heals
from pylib.tests.snap_panels_fix import AT, PanelsHarnessTestCase, _rich_fixture


class SnapshotPanelsPatternScanTest(PanelsHarnessTestCase):
    def test_heals_pattern_scan_falls_back_to_tests_when_absent_from_selfheals(self):
        """Bug caught (#4683): older full snapshots holding patternScan only under tests dropped it from Self-heals."""
        conv, lim, dec, lanes, fm, upd, fnt = _rich_fixture()
        pat_scan = {"running": None, "latest": None, "watermarkSha": None, "commitsSinceWatermark": None,
                    "lastScanId": None, "lastScanAt": None, "patterns": [], "tracked": []}
        s0 = conv["records"][0]["snap"]
        s0["selfheals"].pop("patternScan", None)
        s0["tests"]["patternScan"] = pat_scan
        paths = self._write_inputs(conv, lim, dec, lanes, fm, upd)
        full_doc = json.loads(self._run_py_panels("full", paths, fnt=json.dumps(fnt)))
        self.assertEqual(full_doc["panels"]["declined"]["data"]["heals"][0]["patternScan"], pat_scan)

    def test_running_pattern_scan_sets_has_text_and_tracks_log_in_heals_rev(self):
        """Bug caught (#4683 E1): selfheals.patternScan.running omitted hasText and tabs.revisions() ignored <id>.txt,
        so running Commit Patterns scans never showed Show output or Copy log in Code Audits."""
        from pylib.snapshot import acts as snap_acts
        from pylib.snapshot import tabs as snap_tabs
        from pylib.tests.test_snapshot_tail import F as TailF

        rid = "abcdef012345"
        with tempfile.TemporaryDirectory() as st:
            ta = os.path.join(st, "testactions")
            os.makedirs(ta, exist_ok=True)
            rec = {"id": rid, "action": "pattern-scan", "state": "running", "pid": os.getpid(), "start": AT}
            with open(os.path.join(ta, f"{rid}.json"), "w", encoding="utf-8") as fh:
                json.dump(rec, fh)
            f = TailF(st, pack={})
            k = type("K", (), {"revs": {"selfheals": "r1"}, "cards": [], "retried": [], "ended": [],
                               "actions": snap_acts.actrecords(ta)})()

            snap_no_log = snapshot_heals.healssnap(f)
            self.assertIs(snap_no_log["patternScan"]["running"]["hasText"], False)
            _, hs_no_log, _ = snap_tabs.revisions(f, k, {}, "c0")

            log_path = os.path.join(ta, f"{rid}.txt")
            with open(log_path, "w", encoding="utf-8") as fh:
                fh.write("scan line 1\n")
            snap_with_log = snapshot_heals.healssnap(f)
            self.assertIs(snap_with_log["patternScan"]["running"]["hasText"], True)
            _, hs_with_log, _ = snap_tabs.revisions(f, k, {}, "c0")
            self.assertNotEqual(hs_no_log, hs_with_log)

            with open(log_path, "a", encoding="utf-8") as fh:
                fh.write("scan line 2\n")
            _, hs_grown, _ = snap_tabs.revisions(f, k, {}, "c0")
            self.assertNotEqual(hs_with_log, hs_grown)


if __name__ == "__main__":
    unittest.main()

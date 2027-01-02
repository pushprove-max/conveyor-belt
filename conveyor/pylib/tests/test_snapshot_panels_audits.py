# SPDX-License-Identifier: Apache-2.0
"""Audit checkpoint snapshot tests split from test_snapshot_panels.py."""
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

AT = "2026-12-09T12:00:00Z"


class SnapshotPanelsAuditsTest(unittest.TestCase):
    def test_audit_partial_pair_does_not_finish_group_or_resume_stale_checkpoint(self):
        with tempfile.TemporaryDirectory() as tmp:
            acts = os.path.join(tmp, "testactions")
            os.makedirs(os.path.join(acts, "ssot"), exist_ok=True)
            cov = {"scannedFiles": 8, "candidateGroupsTotal": 2, "handledGroups": 1, "includedGroups": 1,
                   "reviewedGroups": 0, "remainingGroups": 1, "reviewedPairs": 1, "remainingPairs": 2,
                   "submittedPairs": 3, "resumable": True}
            run = {"id": "abcdef012345", "state": "running", "start": AT, "coverage": cov, "model": "m",
                   "cli": "claude", "effort": "low", "fallbacks": [], "commit": "a" * 40}
            run["retry"] = {"cli": "antigravity", "model": "gemini-helium-medium", "effort": "medium", "pairIds": ["b"]}
            part = snapshot_heals.auditpart(acts, [run], "ssot")
            self.assertEqual(part["run"]["model"], "gemini-helium-medium", "live retry showed the original judge")
            self.assertEqual((part["expectedPairs"], part["decidedPairs"], part["run"]["coverage"]["reviewedGroups"]), (3, 1, 0))
            run.update(state="timed out", end=AT)
            checkpoint = {"scanId": run["id"], "digest": json.dumps(["evidence", ["claude", "m", "low", [], None]]),
                          "result": {"cards": [], "findings": [], "skipped": [{"pairId": "a", "fingerprint": "b" * 64}]}}
            with open(os.path.join(acts, "ssot", "findings.json"), "w") as f:
                json.dump({"continuations": {"scope": checkpoint}}, f)
            self.assertFalse(snapshot_heals.auditpart(acts, [run], "ssot")["run"].get("canContinue"))
            checkpoint["pairBinding"] = 1
            with open(os.path.join(acts, "ssot", "findings.json"), "w") as f:
                json.dump({"continuations": {"scope": checkpoint}}, f)
            self.assertTrue(snapshot_heals.auditpart(acts, [run], "ssot")["run"]["canContinue"])
            run["model"] = "other"
            self.assertFalse(snapshot_heals.auditpart(acts, [run], "ssot")["run"].get("canContinue"))

    def test_auditpage_disambiguates_legacy_and_corrected_ssot_rows(self):
        from unittest import mock

        from pylib.snapshot import auditpage, tabs
        with tempfile.TemporaryDirectory() as tmp:
            state = os.path.join(tmp, "state")
            ssot_dir = os.path.join(state, "testactions", "ssot")
            os.makedirs(ssot_dir, exist_ok=True)
            pid = "diverged-contract:0123456789abcdef"
            corrected = {"pairId": pid, "key": "retry_window", "status": "Filed", "filedIssue": 8,
                         "canonical": {"path": "src/a.py", "symbol": "RETRY_WINDOW", "startLine": 1, "endLine": 1},
                         "copy": {"path": "src/b.py", "symbol": "RETRY_WINDOW", "startLine": 1, "endLine": 1}}
            legacy = {**corrected, "filedIssue": 7,
                      "canonical": {"path": "src/b.py", "symbol": "RETRY_WINDOW", "startLine": 1, "endLine": 1},
                      "copy": {"path": "src/c.py", "symbol": "RETRY_WINDOW", "startLine": 1, "endLine": 1}}
            with open(os.path.join(ssot_dir, "findings.json"), "w") as f:
                json.dump({"findings": [corrected], "legacyFindings": [legacy]}, f)
            groups = snapshot_heals.audit_groups({"findings": [corrected], "legacyFindings": [legacy]}, [], "ssot", None, project="app")
            self.assertEqual(len(groups["filed"]), 2)
            self.assertEqual(sum(1 for row in groups["filed"] if row.get("legacy")), 1)
            # E17: restored legacy row (status Open) with filedIssue stays visible in filed history.
            restored = {**legacy, "status": "Open", "filedIssues": [7], "restoredAt": AT}
            groups_open = snapshot_heals.audit_groups({"findings": [corrected], "legacyFindings": [restored]}, [], "ssot", None, project="app")
            self.assertEqual(sum(1 for row in groups_open["filed"] if row.get("legacy") and row.get("filedIssue") == 7), 1)
            with mock.patch.object(auditpage.local_checkout, "state_dir_for_main", return_value=state):
                for row in groups["filed"]:
                    ver = tabs.digest("app", "ssot", row)
                    got = auditpage.read("/tmp/main", {"audit": "ssot", "status": "filed", "repo": "app", "id": pid, "version": ver})
                    self.assertEqual(got["finding"]["filedIssue"], row["filedIssue"])
                    self.assertEqual(bool(got["finding"].get("legacy")), bool(row.get("legacy")))


if __name__ == "__main__":
    unittest.main()

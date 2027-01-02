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
                json.dump({"findings": [], "continuations": {"scope": checkpoint}}, f)
            self.assertFalse(snapshot_heals.auditpart(acts, [run], "ssot")["run"].get("canContinue"))
            checkpoint["pairBinding"] = 1
            with open(os.path.join(acts, "ssot", "findings.json"), "w") as f:
                json.dump({"findings": [], "continuations": {"scope": checkpoint}}, f)
            self.assertTrue(snapshot_heals.auditpart(acts, [run], "ssot")["run"]["canContinue"])
            # E5 (#4966): a Continue stopped before saving a decision stays continuable via resumedFrom.
            cont_stopped = {**run, "id": "fedcba987654", "state": "stopped", "resumedFrom": run["id"],
                            "continueId": run["id"], "end": "2026-12-09T12:05:00Z"}
            self.assertTrue(snapshot_heals.auditpart(acts, [run, cont_stopped], "ssot")["run"]["canContinue"])
            self.assertFalse(snapshot_heals.auditpart(acts, [run, {**cont_stopped, "model": "other"}], "ssot")["run"].get("canContinue"))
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

    # Bug it catches: Board and CLI drifting apart on held-status or owner-key rules instead of sharing
    # AUDIT_HELD_STATES and ssot_held_map when a legacy miscredited row is Still present.
    def test_ssot_legacy_still_present_blocks_board_and_cli(self):
        import importlib
        from unittest import mock

        tools = os.path.join(CONVEYOR, "tools")
        if tools not in sys.path:
            sys.path.insert(0, tools)
        gate = importlib.import_module("ssotaudit_gate")

        p_ab = gate.scan.pair_id("app", "diverged-contract", "retry_window",
                                 ("src/a.py", "retry_window"), ("src/b.py", "retry_window"))
        p_bc = gate.scan.pair_id("app", "diverged-contract", "retry_window",
                                 ("src/b.py", "retry_window"), ("src/c.py", "retry_window"))
        open_bc = {"pairId": p_bc, "key": "retry_window", "status": "Open",
                   "canonical": {"path": "src/b.py", "symbol": "RETRY_WINDOW", "startLine": 1, "endLine": 1},
                   "copy": {"path": "src/c.py", "symbol": "RETRY_WINDOW", "startLine": 1, "endLine": 1}}
        legacy = {**open_bc, "pairId": p_ab, "status": "Still present", "filedIssue": 7, "filedIssues": [7]}
        store = {"findings": [open_bc], "legacyFindings": [legacy]}
        groups = snapshot_heals.audit_groups(store, [], "ssot", None, project="app")
        self.assertTrue(groups["open"][0]["needsRereview"])
        self.assertIn(f"already Still present under `{p_ab}`", groups["open"][0]["rereviewReason"])
        with tempfile.TemporaryDirectory() as tmp:
            store_path = os.path.join(tmp, "findings.json")
            with open(store_path, "w", encoding="utf-8") as fh:
                json.dump(store, fh)
            why = gate.check_card_holds(store_path, "app", [{"n": 1, "pairId": p_bc}], {})
            self.assertIn(f"already Still present under {p_ab}", why)
            with mock.patch.object(snapshot_heals, "AUDIT_HELD_STATES", ("Dismissed",)):
                unheld_groups = snapshot_heals.audit_groups(store, [], "ssot", None, project="app")
                unheld_why = gate.check_card_holds(store_path, "app", [{"n": 1, "pairId": p_bc}], {})
            self.assertFalse(unheld_groups["open"][0].get("needsRereview"))
            self.assertEqual(unheld_why, "")

    # Bug it catches (#4975): auditpage.read omitted lastScanId on paginated list reads (so the Board could not
    # confirm findings.json matched the finished run), and tabs.revisions omitted *.facts / *.usage from hs or
    # assemble.py dropped hs from panel=heals's cache key, serving cached heals data instead of updated coverage/usage.
    def test_auditpage_reports_last_scan_id_and_heals_panel_tracks_facts_and_usage(self):
        from unittest import mock

        from pylib.snapshot import auditcost, auditpage, procs
        from pylib.tests import asmfix
        asmfix.putback(self)
        with tempfile.TemporaryDirectory() as tmp:
            st, args = asmfix.fixture(tmp)
            acts = os.path.join(st, "testactions")
            leaks_dir = os.path.join(acts, "leaks")
            os.makedirs(leaks_dir, exist_ok=True)
            scan_id = "e41533bb0fe9"
            with open(os.path.join(tmp, "host.json"), "w", encoding="utf-8") as fh:
                fh.write("{}")
            with open(os.path.join(leaks_dir, "findings.json"), "w", encoding="utf-8") as fh:
                json.dump({"lastScanId": scan_id, "findings": []}, fh)
            with mock.patch.object(auditpage.local_checkout, "state_dir_for_main", return_value=st):
                page = auditpage.read("/tmp/main", {"audit": "leak", "status": "open", "repo": "app", "page": "1"})
            self.assertEqual(page["lastScanId"], scan_id)

            with open(os.path.join(acts, f"{scan_id}.json"), "w", encoding="utf-8") as fh:
                json.dump({"id": scan_id, "action": "leak-audit", "state": "running", "start": AT,
                           "asked": 1796817600000000, "pid": os.getpid(), "model": "claude-sonnet-4-6"}, fh)
            facts_path = os.path.join(leaks_dir, f"{scan_id}.facts")
            with open(facts_path, "w", encoding="utf-8") as fh:
                fh.write('{"scannedFiles": 10}')

            def read_live(*, write=False):
                with mock.patch.object(procs, "kill0", return_value=True):
                    rc, out, err = asmfix.run_in(st, [*args, "panel=live"])
                    self.assertEqual(rc, 0, err[-2000:])
                    live_doc = json.loads(out)
                    if write:
                        with open(os.path.join(st, "snapshot.live.json"), "w", encoding="utf-8") as fh:
                            json.dump(live_doc, fh)
                    return live_doc["partRevs"]["heals"]

            def read_heals():
                with mock.patch.object(procs, "kill0", return_value=True):
                    rc, out, err = asmfix.run_in(st, [*args, "panel=heals"])
                    self.assertEqual(rc, 0, err[-2000:])
                    return json.loads(out)["selfheals"]["leaks"]

            rev1 = read_live(write=True)
            leaks1 = read_heals()
            self.assertEqual(leaks1["coverage"]["scannedFiles"], 10)
            self.assertEqual(leaks1["run"]["cost"]["freshness"], "waiting")
            self.assertEqual(leaks1["run"]["cost"]["attempts"], 0)

            # Leave snapshot.live.json pinned at rev1 so dropping hs from assemble.py's cache key fails here.
            with open(facts_path, "w", encoding="utf-8") as fh:
                fh.write('{"scannedFiles": 120}')
            leaks2 = read_heals()
            self.assertEqual(leaks2["coverage"]["scannedFiles"], 120,
                             "panel=heals must publish updated .facts via hs even while snapshot.live.json is stale")
            rev2 = read_live()
            self.assertNotEqual(rev1, rev2, "coverage .facts change must bump heals revision")

            auditcost.update_usage(acts, scan_id, {
                "attemptId": "w1.m0.t1",
                "state": "inflight",
                "cli": "claude",
                "model": "claude-sonnet-4-6",
                "effort": "medium",
                "of": "leak-audit",
                "time": AT,
                "usage": {"input": 1000, "write": 0, "write1h": 0, "read": 0, "output": 100},
            })
            leaks3 = read_heals()
            self.assertIsNotNone(leaks3["run"].get("cost"),
                                 "panel=heals must publish updated .usage cost via hs even while snapshot.live.json is stale")
            self.assertEqual(leaks3["run"]["cost"]["freshness"], "live")
            self.assertEqual(leaks3["run"]["cost"]["attempts"], 1)
            rev3 = read_live()
            self.assertNotEqual(rev2, rev3, "live .usage change must bump heals revision")


if __name__ == "__main__":
    unittest.main()

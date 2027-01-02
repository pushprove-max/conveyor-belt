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

from pylib.snapshot import auditskips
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
            self.assertEqual(page["lastScanToken"], auditskips.store_scan_token({"lastScanId": scan_id}))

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

    # Bug it catches (#4975 follow-ups F1, F2, F3): progress/auditpart lacked authoritative storeWritten
    # and previousResults facts from findings.json (lastScanId + skippedByRun).
    def test_run_store_written_and_previous_results_for_f1_f2_f3(self):
        from unittest import mock

        from pylib.snapshot import auditpage
        sha = "a" * 40
        with tempfile.TemporaryDirectory() as tmp:
            st = os.path.join(tmp, "state")
            acts = os.path.join(st, "testactions")
            ssot_dir = os.path.join(acts, "ssot")
            leaks_dir = os.path.join(acts, "leaks")
            os.makedirs(ssot_dir, exist_ok=True)
            os.makedirs(leaks_dir, exist_ok=True)
            with open(os.path.join(tmp, "host.json"), "w", encoding="utf-8") as fh:
                fh.write("{}")

            def write_rec(rec):
                with open(os.path.join(acts, f"{rec['id']}.json"), "w", encoding="utf-8") as fh:
                    json.dump(rec, fh)

            def read_prog(audit, rid):
                with mock.patch.object(auditpage.local_checkout, "state_dir_for_main", return_value=st):
                    return auditpage.read("/tmp/main", {"audit": audit, "status": "progress", "repo": "app", "id": rid})["run"]

            # F1: A1 saved in area A, B1 saved in disjoint area B (lastScanId=B1, ended before A2 started),
            # A2 continued A1 and stopped before saving.
            a1 = {"id": "a10000000001", "action": "ssot-audit", "state": "stopped", "start": AT, "end": AT, "commit": sha, "area": "area-a"}
            b1 = {"id": "b10000000001", "action": "ssot-audit", "state": "done", "start": AT, "end": "2026-12-09T12:01:00Z", "commit": sha, "area": "area-b"}
            a2 = {"id": "a20000000002", "action": "ssot-audit", "state": "stopped", "resumedFrom": a1["id"],
                  "start": "2026-12-09T12:02:00Z", "end": "2026-12-09T12:03:00Z", "commit": sha, "area": "area-a",
                  "coverage": {"scannedFiles": 5, "reviewedPairs": 1, "remainingPairs": 4}}
            for rec in (a1, b1, a2):
                write_rec(rec)
            b1_finding = {"pairId": "diverged-contract:0000000000000001", "status": "Open", "scanId": b1["id"]}
            f1_store = {"lastScanId": b1["id"], "lastScanAt": "2026-12-09T12:01:00Z", "findings": [b1_finding], "skippedByRun": {
                a1["id"]: {"sha": sha, "items": {}},
                b1["id"]: {"sha": sha, "items": {}},
            }}
            with open(os.path.join(ssot_dir, "findings.json"), "w", encoding="utf-8") as fh:
                json.dump(f1_store, fh)
            f1_tok = auditskips.store_scan_token(f1_store)
            prog_f1 = read_prog("ssot", a2["id"])
            self.assertIs(prog_f1["storeWritten"], False)
            self.assertEqual(prog_f1["previousScanToken"], f1_tok)
            self.assertNotIn("previousScanId", prog_f1)
            part_f1 = snapshot_heals.auditpart(acts, [a1, b1, a2], "ssot")
            self.assertIs(part_f1["run"]["storeWritten"], False)
            self.assertEqual(part_f1["run"]["previousScanToken"], f1_tok)
            self.assertIs(part_f1["run"]["previousResults"], True)
            self.assertNotIn("awaitingResults", part_f1["run"])
            self.assertEqual(len(part_f1["open"]), 1)

            # E1: A2 continues A1 (1 reviewed pair); while A2 runs, disjoint area B2 saves a finding (lastScanAt >= A2.start).
            # A2 stops before its first save: neither progress nor auditpart may accept B2 as previous results.
            b2 = {"id": "b20000000002", "action": "ssot-audit", "state": "running",
                  "start": "2026-12-09T12:00:30Z", "commit": sha, "area": "area-b"}
            write_rec(b2)
            b2_finding = {"pairId": "diverged-contract:0000000000000002", "status": "Open", "scanId": b2["id"]}
            with open(os.path.join(ssot_dir, "findings.json"), "w", encoding="utf-8") as fh:
                json.dump({"lastScanId": b2["id"], "lastScanAt": "2026-12-09T12:02:30Z", "findings": [b2_finding], "skippedByRun": {
                    a1["id"]: {"sha": sha, "items": {}},
                    b2["id"]: {"sha": sha, "items": {}},
                }}, fh)
            prog_e1_live = read_prog("ssot", a2["id"])
            self.assertIs(prog_e1_live["storeWritten"], False)
            self.assertNotIn("previousScanToken", prog_e1_live)
            b2_done = {**b2, "state": "done", "end": "2026-12-09T12:02:45Z"}
            write_rec(b2_done)
            prog_e1_done = read_prog("ssot", a2["id"])
            self.assertIs(prog_e1_done["storeWritten"], False)
            self.assertNotIn("previousScanToken", prog_e1_done)
            part_e1 = snapshot_heals.auditpart(acts, [a1, b2_done, a2], "ssot")
            self.assertIs(part_e1["run"]["storeWritten"], False)
            self.assertNotIn("previousScanToken", part_e1["run"])
            self.assertNotIn("previousResults", part_e1["run"])
            self.assertNotIn("awaitingResults", part_e1["run"])
            self.assertIs(part_e1["run"]["storeMismatch"], True)
            self.assertNotIn("laggingRunId", part_e1)
            self.assertNotIn("findingsRev", part_e1)
            self.assertNotIn("filedCounts", part_e1)
            self.assertEqual(part_e1["open"], [])

            # F2/E2: C1 continued C0 with 0 accepted decisions, saved only unjudged pairs (skippedByRun[C1]),
            # then disjoint B3 saved a finding and finished before C1 stopped.
            c0 = {"id": "c00000000000", "action": "ssot-audit", "state": "stopped", "start": AT, "end": AT, "commit": sha}
            c1 = {"id": "c10000000001", "action": "ssot-audit", "state": "stopped", "resumedFrom": c0["id"],
                  "start": "2026-12-09T12:04:00Z", "end": "2026-12-09T12:07:00Z", "commit": sha,
                  "coverage": {"scannedFiles": 5, "reviewedPairs": 0, "remainingPairs": 3}, "findings": [], "skipped": []}
            n2 = {"id": "c20000000002", "action": "ssot-audit", "state": "done",
                  "start": "2026-12-09T12:05:00Z", "end": "2026-12-09T12:06:00Z", "commit": sha}
            n2_finding = {"pairId": "diverged-contract:0000000000000003", "status": "Open", "scanId": n2["id"]}
            for rec in (c0, c1, n2):
                write_rec(rec)
            with open(os.path.join(ssot_dir, "findings.json"), "w", encoding="utf-8") as fh:
                json.dump({"lastScanId": c1["id"], "lastScanAt": "2026-12-09T12:04:30Z", "findings": [], "skippedByRun": {
                    c1["id"]: {"sha": sha, "items": {}},
                }}, fh)
            self.assertIs(read_prog("ssot", c1["id"])["storeWritten"], True)
            self.assertIs(snapshot_heals.auditpart(acts, [c0, c1], "ssot")["run"]["previousResults"], False)
            with open(os.path.join(ssot_dir, "findings.json"), "w", encoding="utf-8") as fh:
                json.dump({"lastScanId": n2["id"], "lastScanAt": "2026-12-09T12:06:00Z", "findings": [n2_finding], "skippedByRun": {
                    c1["id"]: {"sha": sha, "items": {}},
                    n2["id"]: {"sha": sha, "items": {}},
                }}, fh)
            prog_f2 = read_prog("ssot", c1["id"])
            self.assertIs(prog_f2["storeWritten"], True)
            self.assertNotIn("previousScanToken", prog_f2)
            part_e2 = snapshot_heals.auditpart(acts, [c0, c1, n2], "ssot")
            self.assertEqual(part_e2["run"]["id"], c1["id"])
            self.assertIs(part_e2["run"]["storeWritten"], True)
            self.assertNotIn("previousResults", part_e2["run"])
            self.assertNotIn("previousScanToken", part_e2["run"])
            self.assertNotIn("awaitingResults", part_e2["run"])
            self.assertIs(part_e2["run"]["storeMismatch"], True)
            self.assertNotIn("laggingRunId", part_e2)
            self.assertNotIn("findingsRev", part_e2)
            self.assertNotIn("filedCounts", part_e2)
            self.assertEqual(part_e2["open"], [])

            # E3 part 1: B saved before A2 started (lastScanAt < A2.start) and stopped after A2 started
            # without saving again. Both legacy (lastScanAt only) and startScanId/startScanSeq accept B.
            b_late_stop = {**b1, "state": "stopped", "end": "2026-12-09T12:03:00Z"}
            write_rec(b_late_stop)
            b1_w1 = {"lastScanId": b1["id"], "lastScanAt": "2026-12-09T12:01:00Z", "lastScanSeq": 1,
                     "findings": [b1_finding], "skippedByRun": {
                         a1["id"]: {"sha": sha, "items": {}},
                         b1["id"]: {"sha": sha, "items": {}},
                     }}
            b1_w1_tok = auditskips.store_scan_token(b1_w1)
            with open(os.path.join(ssot_dir, "findings.json"), "w", encoding="utf-8") as fh:
                json.dump(b1_w1, fh)
            part_e3_legacy = snapshot_heals.auditpart(acts, [a1, b_late_stop, a2], "ssot")
            self.assertEqual(part_e3_legacy["run"]["previousScanToken"], b1_w1_tok)
            self.assertIs(part_e3_legacy["run"]["previousResults"], True)
            self.assertNotIn("storeMismatch", part_e3_legacy["run"])
            self.assertEqual(len(part_e3_legacy["open"]), 1)

            # E6: capture A2's approved token for B1 wave 1; when B1 writes wave 2 (same lastScanId, higher
            # lastScanSeq, even with the same lastScanAt), auditpage.read returns a different lastScanToken.
            a2_seq = {**a2, "startScanId": b1["id"], "startScanSeq": 1}
            write_rec(a2_seq)
            prog_e6_w1 = read_prog("ssot", a2_seq["id"])
            self.assertEqual(prog_e6_w1["previousScanToken"], b1_w1_tok)

            # E3 part 1b / E6: if B wrote a second wave after A2 started (lastScanSeq > startScanSeq), reject B.
            b1_w2 = {**b1_w1, "lastScanSeq": 2}
            with open(os.path.join(ssot_dir, "findings.json"), "w", encoding="utf-8") as fh:
                json.dump(b1_w2, fh)
            with mock.patch.object(auditpage.local_checkout, "state_dir_for_main", return_value=st):
                page_e6_w2 = auditpage.read("/tmp/main", {"audit": "ssot", "status": "open", "repo": "app", "page": "1"})
            self.assertEqual(page_e6_w2["lastScanId"], b1["id"])
            self.assertNotEqual(page_e6_w2["lastScanToken"], prog_e6_w1["previousScanToken"])
            self.assertNotIn("previousScanToken", read_prog("ssot", a2_seq["id"]))
            part_e3_wave2 = snapshot_heals.auditpart(acts, [a1, b_late_stop, a2_seq], "ssot")
            self.assertIs(part_e3_wave2["run"]["storeMismatch"], True)
            self.assertNotIn("previousResults", part_e3_wave2["run"])
            self.assertEqual(part_e3_wave2["open"], [])

            # E6 legacy token: without lastScanSeq, advancing lastScanAt changes store_scan_token.
            self.assertNotEqual(
                auditskips.store_scan_token({"lastScanId": b1["id"], "lastScanAt": "2026-12-09T12:01:00Z"}),
                auditskips.store_scan_token({"lastScanId": b1["id"], "lastScanAt": "2026-12-09T12:01:05Z"}))
            # Partial start snapshot (startScanId without startScanSeq) fails closed.
            a2_partial = {**a2, "startScanId": b1["id"]}
            write_rec(a2_partial)
            with open(os.path.join(ssot_dir, "findings.json"), "w", encoding="utf-8") as fh:
                json.dump(b1_w1, fh)
            self.assertNotIn("previousScanToken", read_prog("ssot", a2_partial["id"]))

            # E4: A saved a wave, B saved and finished, then A stopped (A ends last). Snapshot keeps
            # storeMismatch without awaitingResults/laggingRunId so the Run button is not locked.
            self.assertEqual(part_e2["run"]["id"], c1["id"])
            self.assertNotIn("awaitingResults", part_e2["run"])
            self.assertIs(part_e2["run"]["storeMismatch"], True)

            # Mismatched skippedByRun sha fails closed (omits storeWritten and previousScanToken).
            with open(os.path.join(ssot_dir, "findings.json"), "w", encoding="utf-8") as fh:
                json.dump({"lastScanId": n2["id"], "lastScanAt": "2026-12-09T12:06:00Z", "findings": [], "skippedByRun": {
                    c1["id"]: {"sha": "b" * 40, "items": {}},
                }}, fh)
            prog_bad_sha = read_prog("ssot", c1["id"])
            self.assertNotIn("storeWritten", prog_bad_sha)
            self.assertNotIn("previousScanToken", prog_bad_sha)

            # Corrupt lastScanId action record fails closed in progress (omits previousScanToken).
            with open(os.path.join(acts, f"{b1['id']}.json"), "w", encoding="utf-8") as fh:
                fh.write("{broken")
            with open(os.path.join(ssot_dir, "findings.json"), "w", encoding="utf-8") as fh:
                json.dump({"lastScanId": b1["id"], "lastScanAt": "2026-12-09T12:01:00Z", "findings": [b1_finding], "skippedByRun": {
                    a1["id"]: {"sha": sha, "items": {}},
                    b1["id"]: {"sha": sha, "items": {}},
                }}, fh)
            self.assertNotIn("previousScanToken", read_prog("ssot", a2["id"]))

            # F3: fresh stopped run before saving with preceding run's findings sets previousResults=True and previousScanToken.
            p0 = {"id": "d00000000000", "action": "leak-audit", "state": "done", "start": AT, "end": AT, "commit": sha}
            s1 = {"id": "d10000000001", "action": "leak-audit", "state": "stopped",
                  "start": "2026-12-09T12:08:00Z", "end": "2026-12-09T12:09:00Z", "commit": sha}
            for rec in (p0, s1):
                write_rec(rec)
            six = [{"pairId": f"never-released:{i:016x}", "status": "Open", "scanId": p0["id"]} for i in range(6)]
            p0_store = {"lastScanId": p0["id"], "lastScanAt": AT, "findings": six, "skippedByRun": {
                p0["id"]: {"sha": sha, "items": {}},
            }}
            with open(os.path.join(leaks_dir, "findings.json"), "w", encoding="utf-8") as fh:
                json.dump(p0_store, fh)
            part_f3 = snapshot_heals.auditpart(acts, [p0, s1], "leaks")
            self.assertIs(part_f3["run"]["storeWritten"], False)
            self.assertEqual(part_f3["run"]["previousScanToken"], auditskips.store_scan_token(p0_store))
            self.assertIs(part_f3["run"]["previousResults"], True)
            self.assertEqual(len(part_f3["open"]), 6)

            # E3 part 2: queued fresh run starting in the exact same clock second as prior run's save/end
            # keeps all 6 previous findings on reload via (startScanId, startScanSeq).
            s1_same_sec = {**s1, "start": AT, "end": AT, "startScanId": p0["id"], "startScanSeq": 1}
            write_rec(s1_same_sec)
            p0_seq_store = {"lastScanId": p0["id"], "lastScanAt": AT, "lastScanSeq": 1, "findings": six, "skippedByRun": {
                p0["id"]: {"sha": sha, "items": {}},
            }}
            p0_seq_tok = auditskips.store_scan_token(p0_seq_store)
            with open(os.path.join(leaks_dir, "findings.json"), "w", encoding="utf-8") as fh:
                json.dump(p0_seq_store, fh)
            self.assertEqual(read_prog("leak", s1_same_sec["id"])["previousScanToken"], p0_seq_tok)
            part_e3_sec = snapshot_heals.auditpart(acts, [p0, s1_same_sec], "leaks")
            self.assertIs(part_e3_sec["run"]["previousResults"], True)
            self.assertEqual(part_e3_sec["run"]["previousScanToken"], p0_seq_tok)
            self.assertNotIn("storeMismatch", part_e3_sec["run"])
            self.assertEqual(len(part_e3_sec["open"]), 6)

            # Unreadable store omits storeWritten, previousScanToken and previousResults.
            with open(os.path.join(leaks_dir, "findings.json"), "w", encoding="utf-8") as fh:
                fh.write("{broken")
            bad_part = snapshot_heals.auditpart(acts, [p0, s1], "leaks")
            self.assertNotIn("storeWritten", bad_part["run"])
            self.assertNotIn("previousScanToken", bad_part["run"])
            self.assertNotIn("previousResults", bad_part["run"])
            self.assertNotIn("storeWritten", read_prog("leak", s1["id"]))


if __name__ == "__main__":
    unittest.main()

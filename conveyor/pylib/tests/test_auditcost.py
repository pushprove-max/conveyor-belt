# SPDX-License-Identifier: Apache-2.0
"""Unit and auditpage.py progress checks for live per-run audit cost snapshots."""
import json
import os
import signal
import tempfile
import unittest
from unittest import mock

from pylib.snapshot import acts as snap_acts
from pylib.snapshot import auditcost, auditpage

RUN_A = "aaaaaaaaaaaa"
RUN_B = "bbbbbbbbbbbb"
RETRY_A = "cccccccccccc"
MODEL_SONNET = "claude-sonnet-4-6"
MODEL_OPUS = "claude-opus-4-6"
MODEL_UNKNOWN = "unknown-model-xyz"


def _write_record(acts, run_id, action="concurrency-audit", state="running", model=MODEL_SONNET, **extra):
    os.makedirs(acts, exist_ok=True)
    rec = {
        "id": run_id,
        "action": action,
        "state": state,
        "cli": "claude",
        "model": model,
        "effort": "medium",
        "start": "2027-01-02T05:00:00Z",
        "pid": os.getpid(),
        **extra,
    }
    path = os.path.join(acts, f"{run_id}.json")
    with open(path, "w", encoding="utf-8") as fh:
        json.dump(rec, fh)
    return rec


class TestAuditCost(unittest.TestCase):
    def test_waiting_without_usage_file_never_fabricates_zero(self):
        with tempfile.TemporaryDirectory() as tmp:
            acts = os.path.join(tmp, "testactions")
            os.makedirs(acts)
            cost = auditcost.read_cost(acts, RUN_A, {"state": "running", "model": MODEL_SONNET, "cli": "claude"})
            self.assertIsNone(cost["usd"])
            self.assertEqual(cost["state"], "waiting")
            self.assertEqual(cost["freshness"], "waiting")
            self.assertFalse(cost["complete"])
            self.assertEqual(cost["model"], MODEL_SONNET)
            # Legacy ended run without usage file returns None.
            self.assertIsNone(auditcost.read_cost(acts, RUN_A, {"state": "done", "model": MODEL_SONNET}))

    def test_incremental_cumulative_replacement_cache_rates_and_no_raw_events(self):
        with tempfile.TemporaryDirectory() as tmp:
            acts = os.path.join(tmp, "testactions")
            # Repeated inflight samples for the same attemptId replace, never double count.
            auditcost.update_usage(acts, RUN_A, {
                "attemptId": "w1.m0.t1",
                "state": "inflight",
                "cli": "claude",
                "model": MODEL_SONNET,
                "effort": "medium",
                "of": "concurrency-audit",
                "time": "2027-01-02T05:00:10Z",
                "usage": {"input": 1000, "write": 500, "write1h": 200, "read": 2000, "output": 100},
                "rawEvents": ["SHOULD_NOT_BE_STORED"],
            })
            c1 = auditcost.read_cost(acts, RUN_A, {"state": "running", "model": MODEL_SONNET})
            self.assertGreater(c1["usd"], 0)
            self.assertEqual(c1["state"], "estimated")
            self.assertEqual(c1["freshness"], "live")
            self.assertTrue(c1["estimated"])
            self.assertFalse(c1["complete"])

            # Verify no raw events were stored on disk and file is named <runId>.usage (not .json).
            usage_path = os.path.join(acts, f"{RUN_A}.usage")
            self.assertTrue(os.path.exists(usage_path))
            self.assertFalse(os.path.exists(os.path.join(acts, f"{RUN_A}.usage.json")))
            with open(usage_path, encoding="utf-8") as fh:
                raw_text = fh.read()
            self.assertNotIn("SHOULD_NOT_BE_STORED", raw_text)
            self.assertNotIn("rawEvents", raw_text)
            # actrecords() must never treat usage snapshots as test-action or pattern-scan records (E2).
            recs = snap_acts.actrecords(acts)
            self.assertEqual(recs.valid, [])
            self.assertEqual(recs.scans, [])

            # Repeating the exact same cumulative sample gives identical USD (never doubled).
            auditcost.update_usage(acts, RUN_A, {
                "attemptId": "w1.m0.t1",
                "state": "inflight",
                "cli": "claude",
                "model": MODEL_SONNET,
                "effort": "medium",
                "of": "concurrency-audit",
                "time": "2027-01-02T05:00:12Z",
                "usage": {"input": 1000, "write": 500, "write1h": 200, "read": 2000, "output": 100},
            })
            c1_dup = auditcost.read_cost(acts, RUN_A, {"state": "running", "model": MODEL_SONNET})
            self.assertEqual(c1_dup["usd"], c1["usd"])

            # Larger cumulative sample updates USD upward.
            auditcost.update_usage(acts, RUN_A, {
                "attemptId": "w1.m0.t1",
                "state": "inflight",
                "cli": "claude",
                "model": MODEL_SONNET,
                "effort": "medium",
                "time": "2027-01-02T05:00:20Z",
                "usage": {"input": 2000, "write": 500, "write1h": 200, "read": 4000, "output": 300},
            })
            c2 = auditcost.read_cost(acts, RUN_A, {"state": "running", "model": MODEL_SONNET})
            self.assertGreater(c2["usd"], c1["usd"])

            # Final write replaces the inflight contribution (not added on top).
            auditcost.update_usage(acts, RUN_A, {
                "attemptId": "w1.m0.t1",
                "state": "final",
                "cli": "claude",
                "model": MODEL_SONNET,
                "effort": "medium",
                "time": "2027-01-02T05:00:25Z",
                "usage": {"input": 2000, "write": 500, "write1h": 200, "read": 4000, "output": 300},
            })
            cf = auditcost.read_cost(acts, RUN_A, {"state": "done", "model": MODEL_SONNET})
            self.assertEqual(cf["usd"], c2["usd"])
            self.assertEqual(cf["state"], "exact")
            self.assertEqual(cf["freshness"], "final")
            self.assertFalse(cf["estimated"])
            self.assertTrue(cf["complete"])

            # Stale inflight sample after final must not downgrade or overwrite.
            auditcost.update_usage(acts, RUN_A, {
                "attemptId": "w1.m0.t1",
                "state": "inflight",
                "cli": "claude",
                "model": MODEL_SONNET,
                "effort": "medium",
                "time": "2027-01-02T05:00:26Z",
                "usage": {"input": 99999, "write": 0, "write1h": 0, "read": 0, "output": 99999},
            })
            c_after = auditcost.read_cost(acts, RUN_A, {"state": "done", "model": MODEL_SONNET})
            self.assertEqual(c_after["usd"], cf["usd"])
            self.assertEqual(c_after["state"], "exact")
            # Monotonic seq increments on every write (E6).
            self.assertGreater(c2["seq"], c1_dup["seq"])
            self.assertGreater(cf["seq"], c2["seq"])
            self.assertEqual(c_after["seq"], cf["seq"] + 1)

    def test_live_progress_reads_newer_inflight_events_without_writing(self):
        with tempfile.TemporaryDirectory() as tmp:
            acts = os.path.join(tmp, "testactions")
            os.makedirs(acts)
            _write_record(acts, RUN_A, action="concurrency-audit", state="running", model=MODEL_SONNET)
            ev = os.path.join(acts, f"{RUN_A}.ev.try.1")
            ev1 = {
                "type": "assistant",
                "message": {"id": "m1", "model": MODEL_SONNET, "content": [],
                            "usage": {"input_tokens": 1000, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0, "output_tokens": 100}},
            }
            ev2 = {
                "type": "assistant",
                "message": {"id": "m2", "model": MODEL_SONNET, "content": [],
                            "usage": {"input_tokens": 2000, "cache_creation_input_tokens": 0, "cache_read_input_tokens": 0, "output_tokens": 300}},
            }
            with open(ev, "w", encoding="utf-8") as fh:
                fh.write(json.dumps(ev1) + "\n")
            ev1_sz = os.path.getsize(ev)
            auditcost.update_usage(acts, RUN_A, {
                "attemptId": "w1.m0.t1",
                "state": "inflight",
                "cli": "claude",
                "model": MODEL_SONNET,
                "effort": "medium",
                "usage": {"input": 1000, "write": 0, "write1h": 0, "read": 0, "output": 100},
                "liveSource": {"evPath": ev, "evSize": ev1_sz},
            })
            before = auditcost.read_cost(acts, RUN_A, {"state": "running", "model": MODEL_SONNET})
            usage_file = os.path.join(acts, f"{RUN_A}.usage")
            with open(usage_file, encoding="utf-8") as fh:
                before_disk = fh.read()
            # Provider writes step 2 right before progress read arrives (before writer's next tick).
            with open(ev, "a", encoding="utf-8") as fh:
                fh.write(json.dumps(ev2) + "\n")
            res = auditpage.progress(tmp, acts, {"audit": "concurrency", "id": RUN_A})
            after = res["run"]["cost"]
            self.assertGreater(after["usd"], before["usd"])
            self.assertGreater(after["liveBytes"], before["liveBytes"])
            self.assertNotIn("liveSource", after)
            self.assertNotIn("evPath", after)
            # Disk snapshot and ledger are untouched by progress read.
            with open(usage_file, encoding="utf-8") as fh:
                self.assertEqual(fh.read(), before_disk)
            self.assertFalse(os.path.exists(os.path.join(tmp, "testactions-spend.jsonl")))

    def test_opencode_final_without_cost_preserves_last_live_cost(self):
        with tempfile.TemporaryDirectory() as tmp:
            acts = os.path.join(tmp, "testactions")
            oc_model = "opencode:acme/model-1"
            auditcost.update_usage(acts, RUN_A, {
                "attemptId": "w1.m0.t1", "state": "inflight", "cli": "opencode", "model": oc_model,
                "usage": {"input": 100, "write": 0, "write1h": 0, "read": 0, "output": 50, "cost": 0.05},
                "unread": "1 of 2 steps started and did not finish",
                "liveCostPartial": True,
            })
            # Final reader returns tokens without cost because step 2 timed out open (E4).
            auditcost.update_usage(acts, RUN_A, {
                "attemptId": "w1.m0.t1", "state": "final", "cli": "opencode", "model": oc_model,
                "usage": {"input": 100, "write": 0, "write1h": 0, "read": 0, "output": 50},
                "unread": "1 of 2 steps started and did not finish",
            })
            fin = auditcost.read_cost(acts, RUN_A, {"state": "timed out", "model": oc_model})
            self.assertAlmostEqual(fin["usd"], 0.05, places=6)
            self.assertEqual(fin["state"], "estimated")
            self.assertTrue(fin["estimated"])
            self.assertFalse(fin["complete"])

    def test_true_zero_sub_cent_unavailable_pending_and_partial(self):
        with tempfile.TemporaryDirectory() as tmp:
            acts = os.path.join(tmp, "testactions")
            # True zero (final verified zero tokens).
            auditcost.update_usage(acts, "111111111111", {
                "attemptId": "w1.m0.t1", "state": "final", "cli": "claude", "model": MODEL_SONNET,
                "usage": {"input": 0, "write": 0, "write1h": 0, "read": 0, "output": 0},
            })
            cz = auditcost.read_cost(acts, "111111111111", {"state": "done", "model": MODEL_SONNET})
            self.assertEqual(cz["usd"], 0)
            self.assertEqual(cz["state"], "exact")
            self.assertTrue(cz["complete"])

            # Positive sub-cent amount stays strictly > 0 and below $0.01.
            auditcost.update_usage(acts, "222222222222", {
                "attemptId": "w1.m0.t1", "state": "final", "cli": "claude", "model": MODEL_SONNET,
                "usage": {"input": 10, "write": 0, "write1h": 0, "read": 0, "output": 1},
            })
            cs = auditcost.read_cost(acts, "222222222222", {"state": "done", "model": MODEL_SONNET})
            self.assertGreater(cs["usd"], 0)
            self.assertLess(cs["usd"], 0.01)

            # Bug it catches (F5): 10,000 tokens at $0.99998/1M = $0.0099998 must stay strictly < 0.01 (not round to 0.01).
            auditcost.update_usage(acts, "666666666666", {
                "attemptId": "w1.m0.t1", "state": "final", "cli": "claude", "model": "acme-subcent",
                "usage": {"input": 10000, "write": 0, "write1h": 0, "read": 0, "output": 0},
            })
            cs_edge = auditcost.read_cost(
                acts, "666666666666", {"state": "done", "model": "acme-subcent"},
                prices={"acme-subcent": {"input": 0.99998, "output": 0.0, "cacheRead": 0.0}},
            )
            self.assertGreater(cs_edge["usd"], 0)
            self.assertLess(cs_edge["usd"], 0.01)
            self.assertAlmostEqual(cs_edge["usd"], 0.0099998, places=7)

            # Unavailable pricing returns usd=None and state=unavailable.
            auditcost.update_usage(acts, "333333333333", {
                "attemptId": "w1.m0.t1", "state": "final", "cli": "claude", "model": MODEL_UNKNOWN,
                "usage": {"input": 1000, "write": 0, "write1h": 0, "read": 0, "output": 100},
            })
            cu = auditcost.read_cost(acts, "333333333333", {"state": "done", "model": MODEL_UNKNOWN})
            self.assertIsNone(cu["usd"])
            self.assertEqual(cu["state"], "unavailable")
            self.assertEqual(cu["unpriced"], 1)

            # Active exit-only call with no usage after a completed wave shows confirmed subtotal + pendingCall.
            auditcost.update_usage(acts, "444444444444", {
                "attemptId": "w1.m0.t1", "state": "final", "cli": "claude", "model": MODEL_SONNET,
                "usage": {"input": 1000, "write": 0, "write1h": 0, "read": 0, "output": 200},
            })
            auditcost.update_usage(acts, "444444444444", {
                "attemptId": "w2.m0.t1", "state": "inflight", "cli": "codex", "model": MODEL_OPUS,
            })
            cp = auditcost.read_cost(acts, "444444444444", {"state": "running", "model": MODEL_SONNET})
            self.assertGreater(cp["usd"], 0)
            self.assertEqual(cp["state"], "partial")
            self.assertTrue(cp["pendingCall"])
            self.assertEqual(cp["model"], MODEL_OPUS)
            self.assertFalse(cp["complete"])

    def test_stop_preserves_last_usage_and_runs_stay_isolated(self):
        with tempfile.TemporaryDirectory() as tmp:
            acts = os.path.join(tmp, "testactions")
            # Run A gets live sample then stop/final with empty usage -> preserved as estimated.
            auditcost.update_usage(acts, RUN_A, {
                "attemptId": "w1.m0.t1", "state": "inflight", "cli": "claude", "model": MODEL_SONNET,
                "usage": {"input": 500, "write": 0, "write1h": 0, "read": 0, "output": 100},
            })
            auditcost.update_usage(acts, RUN_A, {
                "attemptId": "w1.m0.t1", "state": "final", "cli": "claude", "model": MODEL_SONNET,
                "unread": "stopped before final result",
            })
            # Separate concurrent run B and retry C remain completely isolated.
            auditcost.update_usage(acts, RUN_B, {
                "attemptId": "w1.m0.t1", "state": "final", "cli": "claude", "model": MODEL_OPUS,
                "usage": {"input": 5000, "write": 0, "write1h": 0, "read": 0, "output": 1000},
            })
            auditcost.update_usage(acts, RETRY_A, {
                "attemptId": "w1.m0.t1", "state": "final", "cli": "claude", "model": MODEL_SONNET,
                "usage": {"input": 200, "write": 0, "write1h": 0, "read": 0, "output": 50},
            })
            ca = auditcost.read_cost(acts, RUN_A, {"state": "stopped", "model": MODEL_SONNET})
            cb = auditcost.read_cost(acts, RUN_B, {"state": "done", "model": MODEL_OPUS})
            cc = auditcost.read_cost(acts, RETRY_A, {"state": "done", "model": MODEL_SONNET})
            self.assertGreater(ca["usd"], 0)
            self.assertTrue(ca["estimated"])
            self.assertGreater(cb["usd"], ca["usd"])
            self.assertLess(cc["usd"], ca["usd"])

    def test_auditpage_progress_returns_cost_read_only_and_refuses_symlinks(self):
        with tempfile.TemporaryDirectory() as tmp:
            acts = os.path.join(tmp, "testactions")
            ledger = os.path.join(tmp, "testactions-spend.jsonl")
            with open(ledger, "w", encoding="utf-8") as fh:
                fh.write('{"usd": 99.0}\n')
            _write_record(acts, RUN_A, action="concurrency-audit", state="running", model=MODEL_SONNET)
            _write_record(acts, RUN_B, action="pattern-scan", state="running", model=MODEL_OPUS)
            auditcost.update_usage(acts, RUN_A, {
                "attemptId": "w1.m0.t1", "state": "final", "cli": "claude", "model": MODEL_SONNET,
                "usage": {"input": 1000, "write": 0, "write1h": 0, "read": 0, "output": 100},
            })
            auditcost.update_usage(acts, RUN_A, {
                "attemptId": "skeptic.1.t1", "state": "inflight", "cli": "claude", "model": MODEL_OPUS,
                "usage": {"input": 400, "write": 0, "write1h": 0, "read": 0, "output": 80},
            })
            res = auditpage.progress(tmp, acts, {"audit": "concurrency", "id": RUN_A})
            self.assertEqual(res["run"]["cost"]["model"], MODEL_OPUS)
            self.assertGreater(res["run"]["cost"]["usd"], 0)
            self.assertEqual(res["run"]["cost"]["attempts"], 2)
            self.assertEqual(res["run"]["cost"]["completed"], 1)
            self.assertEqual(res["run"]["cost"]["freshness"], "live")
            # Pattern scan waiting with no usage file returns waiting, never 0.
            pres = auditpage.progress(tmp, acts, {"audit": "patterns", "id": RUN_B})
            self.assertIsNone(pres["run"]["cost"]["usd"])
            self.assertEqual(pres["run"]["cost"]["state"], "waiting")
            # Ledger is strictly untouched by watching progress.
            with open(ledger, encoding="utf-8") as fh:
                self.assertEqual(fh.read(), '{"usd": 99.0}\n')

            # Symlinked usage file is refused cleanly by nofollow on both read and write (E8, E17).
            secret = os.path.join(tmp, "secret.json")
            with open(secret, "w", encoding="utf-8") as fh:
                fh.write(json.dumps({"runId": "555555555555", "attempts": {}}))
            os.symlink(secret, os.path.join(acts, "555555555555.usage"))
            sym_err = auditcost.read_cost(acts, "555555555555", {"state": "done"})
            self.assertIsNone(sym_err["usd"])
            self.assertEqual(sym_err["state"], "error")
            self.assertEqual(sym_err["freshness"], "error")
            self.assertIn("555555555555.usage", sym_err["error"])
            with self.assertRaises((OSError, ValueError)):
                auditcost.update_usage(acts, "555555555555", {"attemptId": "w1.m0.t1", "state": "final"})

    def test_opencode_live_partial_cost_and_final_reconciliation(self):
        with tempfile.TemporaryDirectory() as tmp:
            acts = os.path.join(tmp, "testactions")
            auditcost.update_usage(acts, RUN_A, {
                "attemptId": "w1.m0.t1", "state": "inflight", "cli": "opencode", "model": "opencode:acme/model-1",
                "usage": {"input": 100, "write": 0, "write1h": 0, "read": 0, "output": 50, "cost": 0.05},
                "unread": "1 of 2 steps started and did not finish",
                "liveCostPartial": True,
            })
            live = auditcost.read_cost(acts, RUN_A, {"state": "running", "model": "opencode:acme/model-1"})
            self.assertAlmostEqual(live["usd"], 0.05, places=6)
            self.assertTrue(live["estimated"])
            self.assertEqual(live["state"], "estimated")

            auditcost.update_usage(acts, RUN_A, {
                "attemptId": "w1.m0.t1", "state": "final", "cli": "opencode", "model": "opencode:acme/model-1",
                "usage": {"input": 200, "write": 0, "write1h": 0, "read": 0, "output": 90, "cost": 0.09},
                "liveCostPartial": False,
            })
            fin = auditcost.read_cost(acts, RUN_A, {"state": "done", "model": "opencode:acme/model-1"})
            self.assertAlmostEqual(fin["usd"], 0.09, places=6)
            self.assertFalse(fin["estimated"])
            self.assertEqual(fin["state"], "exact")
            self.assertTrue(fin["complete"])

    def test_codex_uses_cache_rates(self):
        with tempfile.TemporaryDirectory() as tmp:
            acts = os.path.join(tmp, "testactions")
            auditcost.update_usage(acts, RUN_A, {
                "attemptId": "w1.m0.t1", "state": "final", "cli": "codex", "model": "gpt-6.2-sol",
                "usage": {"input": 1000, "write": 0, "write1h": 0, "read": 0, "output": 100},
            })
            auditcost.update_usage(acts, RUN_B, {
                "attemptId": "w1.m0.t1", "state": "final", "cli": "codex", "model": "gpt-6.2-sol",
                "usage": {"input": 100, "write": 0, "write1h": 0, "read": 900, "output": 100},
            })
            full = auditcost.read_cost(acts, RUN_A, {"state": "done", "model": "gpt-6.2-sol"})
            cached = auditcost.read_cost(acts, RUN_B, {"state": "done", "model": "gpt-6.2-sol"})
            # Bug it catches (F6): fail if pricing returns null/non-exact instead of skipping the assertion.
            self.assertIsNotNone(full["usd"])
            self.assertIsNotNone(cached["usd"])
            self.assertEqual(full["state"], "exact")
            self.assertEqual(cached["state"], "exact")
            self.assertAlmostEqual(full["usd"], 0.003, places=6)
            self.assertAlmostEqual(cached["usd"], 0.00129, places=6)
            self.assertLess(cached["usd"], full["usd"])

    def test_invalid_run_id_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            acts = os.path.join(tmp, "testactions")
            with self.assertRaises(ValueError):
                auditcost.update_usage(acts, "../escape", {"attemptId": "a", "state": "final"})
            self.assertIsNone(auditcost.read_cost(acts, "../escape", {"state": "done"}))

    # Bug it catches (#4963 E12): Codex progress reads must discover a rollout file created after the writer
    # recorded liveSource without rollPath, even when stdout evPath size has not changed.
    def test_codex_live_progress_discovers_rollout_after_stdout_stops(self):
        with tempfile.TemporaryDirectory() as tmp:
            acts = os.path.join(tmp, "testactions")
            os.makedirs(acts)
            _write_record(acts, RUN_A, action="concurrency-audit", state="running", model="gpt-6.2-sol")
            ev = os.path.join(acts, f"{RUN_A}.ev.try.1")
            tid = "11111111-2222-3333-4444-555555555555"
            with open(ev, "w", encoding="utf-8") as fh:
                fh.write(json.dumps({"type": "thread.started", "thread_id": tid}) + "\n")
            ev_sz = os.path.getsize(ev)
            auditcost.update_usage(acts, RUN_A, {
                "attemptId": "w1.m0.t1",
                "state": "inflight",
                "cli": "codex",
                "model": "gpt-6.2-sol",
                "effort": "medium",
                "liveSource": {"evPath": ev, "evSize": ev_sz},
            })
            old_codex = os.environ.get("CODEX_HOME")
            old_xdg = os.environ.get("XDG_DATA_HOME")
            try:
                codex_home = os.path.join(tmp, "codex")
                sess_dir = os.path.join(codex_home, "sessions", "2027", "01", "02")
                os.makedirs(sess_dir)
                os.environ["CODEX_HOME"] = codex_home
                os.environ["XDG_DATA_HOME"] = os.path.join(tmp, "xdg")
                roll = os.path.join(sess_dir, f"rollout-2027-01-02T05-00-00-{tid}.jsonl")
                with open(roll, "w", encoding="utf-8") as fh:
                    fh.write(json.dumps({
                        "type": "event_msg",
                        "payload": {
                            "type": "token_count",
                            "info": {
                                "total_token_usage": {
                                    "input_tokens": 1200,
                                    "cached_input_tokens": 200,
                                    "output_tokens": 150,
                                }
                            },
                        },
                    }) + "\n")
                res = auditpage.progress(tmp, acts, {"audit": "concurrency", "id": RUN_A})
                cost = res["run"]["cost"]
                self.assertGreater(cost["usd"], 0)
                self.assertEqual(cost["state"], "estimated")
                self.assertEqual(cost["freshness"], "live")
                self.assertGreater(cost["liveBytes"], ev_sz)
                self.assertNotIn("rollPath", cost)
            finally:
                if old_codex is None:
                    os.environ.pop("CODEX_HOME", None)
                else:
                    os.environ["CODEX_HOME"] = old_codex
                if old_xdg is None:
                    os.environ.pop("XDG_DATA_HOME", None)
                else:
                    os.environ["XDG_DATA_HOME"] = old_xdg

    # Bug it catches (#4963 E13): Claude badges must show the model that answered (stats.byModel), ignoring <synthetic>,
    # instead of the requested model, both for new snapshots and older snapshots already on disk.
    def test_claude_actual_model_overrides_requested_model(self):
        with tempfile.TemporaryDirectory() as tmp:
            acts = os.path.join(tmp, "testactions")
            auditcost.update_usage(acts, RUN_A, {
                "attemptId": "w1.m0.t1",
                "state": "inflight",
                "cli": "claude",
                "model": MODEL_SONNET,
                "usage": {"input": 1000, "write": 0, "write1h": 0, "read": 0, "output": 100},
                "stats": {"models": [MODEL_OPUS], "byModel": {MODEL_OPUS: {"input": 1000, "write": 0, "read": 0, "output": 100}}},
            })
            c1 = auditcost.read_cost(acts, RUN_A, {"state": "running", "model": MODEL_SONNET})
            self.assertEqual(c1["model"], MODEL_OPUS)
            # Older snapshot on disk with requested model in active/attempt still resolves to stats.byModel.
            legacy_doc = {
                "version": 1, "seq": 1, "runId": RUN_B,
                "active": {"attemptId": "w1.m0.t1", "cli": "claude", "model": MODEL_SONNET},
                "attempts": {
                    "w1.m0.t1": {
                        "attemptId": "w1.m0.t1", "state": "inflight", "cli": "claude", "model": MODEL_SONNET,
                        "usage": {"input": 1000, "write": 0, "write1h": 0, "read": 0, "output": 100},
                        "stats": {"byModel": {MODEL_OPUS: {"input": 1000, "write": 0, "read": 0, "output": 100}, "<synthetic>": {"input": 0, "write": 0, "read": 0, "output": 0}}},
                    }
                },
            }
            os.makedirs(acts, exist_ok=True)
            with open(os.path.join(acts, f"{RUN_B}.usage"), "w", encoding="utf-8") as fh:
                json.dump(legacy_doc, fh)
            c2 = auditcost.read_cost(acts, RUN_B, {"state": "running", "model": MODEL_SONNET})
            self.assertEqual(c2["model"], MODEL_OPUS)
            # <synthetic> alone keeps the requested model.
            auditcost.update_usage(acts, RETRY_A, {
                "attemptId": "w1.m0.t1", "state": "final", "cli": "claude", "model": MODEL_SONNET,
                "usage": {"input": 100, "write": 0, "write1h": 0, "read": 0, "output": 10},
                "stats": {"byModel": {"<synthetic>": {"input": 0, "write": 0, "read": 0, "output": 0}}},
            })
            c3 = auditcost.read_cost(acts, RETRY_A, {"state": "done", "model": MODEL_SONNET})
            self.assertEqual(c3["model"], MODEL_SONNET)

    # Bug it catches (#4963 E14): Final snapshot with ok=false and no unread must not be marked exact or complete.
    def test_final_with_ok_false_is_estimated_and_incomplete(self):
        with tempfile.TemporaryDirectory() as tmp:
            acts = os.path.join(tmp, "testactions")
            auditcost.update_usage(acts, RUN_A, {
                "attemptId": "w1.m0.t1", "state": "final", "cli": "claude", "model": MODEL_SONNET,
                "usage": {"input": 500, "write": 0, "write1h": 0, "read": 0, "output": 50},
                "ok": False,
            })
            c = auditcost.read_cost(acts, RUN_A, {"state": "stopped", "model": MODEL_SONNET})
            self.assertGreater(c["usd"], 0)
            self.assertEqual(c["state"], "estimated")
            self.assertTrue(c["estimated"])
            self.assertFalse(c["complete"])
            # Zero tokens with ok=false must not fabricate a verified $0.00.
            auditcost.update_usage(acts, RUN_B, {
                "attemptId": "w1.m0.t1", "state": "final", "cli": "claude", "model": MODEL_SONNET,
                "usage": {"input": 0, "write": 0, "write1h": 0, "read": 0, "output": 0},
                "ok": False,
            })
            cz = auditcost.read_cost(acts, RUN_B, {"state": "stopped", "model": MODEL_SONNET})
            self.assertIsNone(cz["usd"])
            self.assertFalse(cz["complete"])

            # Bug it catches (F1, E1): Claude result with full usage and stop_reason max_tokens sets ok=false in
            # sessionread.jq even though all tokens are accounted for; structured causeKind must keep it exact regardless of wording.
            auditcost.update_usage(acts, RETRY_A, {
                "attemptId": "w1.m0.t1", "state": "final", "cli": "claude", "model": MODEL_SONNET,
                "usage": {"input": 500, "write": 0, "write1h": 0, "read": 0, "output": 50},
                "ok": False,
                "causeKind": "max_tokens",
            })
            cmt = auditcost.read_cost(acts, RETRY_A, {"state": "done", "model": MODEL_SONNET})
            self.assertGreater(cmt["usd"], 0)
            self.assertEqual(cmt["state"], "exact")
            self.assertFalse(cmt["estimated"])
            self.assertTrue(cmt["complete"])
            # Any other ok=false cause (missing result, error) still stays estimated and incomplete.
            auditcost.update_usage(acts, "777777777777", {
                "attemptId": "w1.m0.t1", "state": "final", "cli": "claude", "model": MODEL_SONNET,
                "usage": {"input": 500, "write": 0, "write1h": 0, "read": 0, "output": 50},
                "ok": False,
                "causeKind": "other",
            })
            cnr = auditcost.read_cost(acts, "777777777777", {"state": "stopped", "model": MODEL_SONNET})
            self.assertEqual(cnr["state"], "estimated")
            self.assertTrue(cnr["estimated"])
            self.assertFalse(cnr["complete"])

    # Bug it catches (#4963 E15): Audits that complete with modelSkipped=true and no usage file must show $0.00 exact.
    def test_model_skipped_completed_audit_reports_verified_zero(self):
        with tempfile.TemporaryDirectory() as tmp:
            acts = os.path.join(tmp, "testactions")
            os.makedirs(acts)
            c = auditcost.read_cost(acts, RUN_A, {"state": "done", "model": MODEL_SONNET, "cli": "claude", "modelSkipped": True, "end": "2027-01-02T05:01:00Z"})
            self.assertEqual(c["usd"], 0)
            self.assertEqual(c["state"], "exact")
            self.assertEqual(c["freshness"], "final")
            self.assertTrue(c["complete"])
            self.assertEqual(c["attempts"], 0)
            self.assertIsNone(auditcost.read_cost(acts, RUN_A, {"state": "done", "model": MODEL_SONNET, "modelSkipped": False}))

    # Bug it catches (#4963 E17): Corrupt or mismatched usage snapshots must return state=error with a reason
    # instead of masquerading as waiting (active) or vanishing (ended).
    def test_unreadable_usage_snapshot_reports_error_not_missing(self):
        with tempfile.TemporaryDirectory() as tmp:
            acts = os.path.join(tmp, "testactions")
            os.makedirs(acts)
            with open(os.path.join(acts, f"{RUN_A}.usage"), "w", encoding="utf-8") as fh:
                fh.write("{corrupt json")
            active_err = auditcost.read_cost(acts, RUN_A, {"state": "running", "model": MODEL_SONNET})
            done_err = auditcost.read_cost(acts, RUN_A, {"state": "done", "model": MODEL_SONNET})
            for res in (active_err, done_err):
                self.assertIsNone(res["usd"])
                self.assertEqual(res["state"], "error")
                self.assertEqual(res["freshness"], "error")
                self.assertFalse(res["complete"])
                self.assertIn(f"{RUN_A}.usage", res["error"])
            with open(os.path.join(acts, f"{RUN_B}.usage"), "w", encoding="utf-8") as fh:
                json.dump({"runId": RETRY_A, "attempts": {}}, fh)
            mismatch_err = auditcost.read_cost(acts, RUN_B, {"state": "done", "model": MODEL_SONNET})
            self.assertEqual(mismatch_err["state"], "error")
            self.assertIn("run ID mismatch", mismatch_err["error"])

    # Bug it catches (#4963 F3): _stat_live_file() duplicated nofollow.open_regular() without O_NONBLOCK,
    # so a FIFO event file or rollout file could block progress reads indefinitely.
    def test_stat_live_file_uses_nonblocking_nofollow_open(self):
        class _Blocked(BaseException):
            pass

        def _alarm(_sig, _frame):
            raise _Blocked("blocked opening FIFO")

        with tempfile.TemporaryDirectory() as tmp:
            acts = os.path.join(tmp, "testactions")
            os.makedirs(acts)
            fifo_ev = os.path.join(acts, f"{RUN_A}.ev.try.1")
            fifo_roll = os.path.join(tmp, "rollout-2027-01-02T05-00-00-fifo.jsonl")
            os.mkfifo(fifo_ev)
            os.mkfifo(fifo_roll)
            real = os.path.join(acts, f"{RUN_A}.real")
            hard = os.path.join(acts, f"{RUN_A}.hard")
            sym = os.path.join(acts, f"{RUN_A}.sym")
            with open(real, "w", encoding="utf-8") as fh:
                fh.write("ok\n")
            os.link(real, hard)
            os.symlink(real, sym)
            prev_handler = signal.signal(signal.SIGALRM, _alarm)
            try:
                signal.alarm(2)
                self.assertIsNone(auditcost._stat_live_file(fifo_ev, inside_dir=acts))
                self.assertIsNone(auditcost._stat_live_file(fifo_roll, rollout=True))
                self.assertIsNone(auditcost._stat_live_file(sym, inside_dir=acts))
                self.assertIsNone(auditcost._stat_live_file(hard, inside_dir=acts))
                # Hard-linked regular file is still rejected inside acts, allowed only for rollouts.
                roll_real = os.path.join(tmp, "rollout-2027-01-02T05-00-00-real.jsonl")
                roll_hard = os.path.join(tmp, "rollout-2027-01-02T05-00-00-hard.jsonl")
                with open(roll_real, "w", encoding="utf-8") as fh:
                    fh.write("ok\n")
                os.link(roll_real, roll_hard)
                self.assertEqual(auditcost._stat_live_file(roll_hard, rollout=True), 3)

                # Bug it catches (E3, E7): a recorded Codex rollout replaced by a FIFO or missing must report
                # state=error instead of silently falling back to saved usage or invoking _run_live_reader().
                ev_codex = os.path.join(acts, f"{RUN_A}.ev.try.cx")
                with open(ev_codex, "w", encoding="utf-8") as fh:
                    fh.write('{"type":"thread.started","thread_id":"fifo-tid"}\n')
                auditcost.update_usage(acts, RUN_A, {
                    "attemptId": "w1.m0.t1",
                    "state": "inflight",
                    "cli": "codex",
                    "model": "gpt-6.2-sol",
                    "effort": "medium",
                    "time": "2027-01-02T05:00:10Z",
                    "liveSource": {"evPath": ev_codex, "evSize": 0, "rollPath": fifo_roll, "rollSize": 10},
                })
                with mock.patch.object(auditcost, "_run_live_reader", side_effect=AssertionError("must not invoke live reader for rejected rollout")):
                    res = auditcost.read_cost(acts, RUN_A, {"state": "running", "cli": "codex", "model": "gpt-6.2-sol"}, live=True)
                self.assertIsNone(res["usd"])
                self.assertEqual(res["state"], "error")
                self.assertEqual(res["freshness"], "error")
                self.assertIn("FIFO", res["error"])

                missing_roll = os.path.join(tmp, "rollout-2027-01-02T05-00-00-missing.jsonl")
                auditcost.update_usage(acts, RUN_B, {
                    "attemptId": "w1.m0.t1",
                    "state": "inflight",
                    "cli": "codex",
                    "model": "gpt-6.2-sol",
                    "effort": "medium",
                    "time": "2027-01-02T05:00:10Z",
                    "liveSource": {"evPath": ev_codex, "evSize": 0, "rollPath": missing_roll, "rollSize": 10},
                })
                with mock.patch.object(auditcost, "_run_live_reader", side_effect=AssertionError("must not invoke live reader for missing rollout")):
                    res_missing = auditcost.read_cost(acts, RUN_B, {"state": "running", "cli": "codex", "model": "gpt-6.2-sol"}, live=True)
                self.assertIsNone(res_missing["usd"])
                self.assertEqual(res_missing["state"], "error")
                self.assertEqual(res_missing["freshness"], "error")
                self.assertIn(os.path.basename(missing_roll), res_missing["error"])

                # A live event file replaced by a FIFO must also report state=error instead of silently falling back.
                auditcost.update_usage(acts, RETRY_A, {
                    "attemptId": "w1.m0.t1",
                    "state": "inflight",
                    "cli": "claude",
                    "model": MODEL_SONNET,
                    "effort": "medium",
                    "time": "2027-01-02T05:00:10Z",
                    "liveSource": {"evPath": fifo_ev, "evSize": 0},
                })
                with mock.patch.object(auditcost, "_run_live_reader", side_effect=AssertionError("must not invoke live reader for rejected event file")):
                    res_ev = auditcost.read_cost(acts, RETRY_A, {"state": "running", "cli": "claude", "model": MODEL_SONNET}, live=True)
                self.assertIsNone(res_ev["usd"])
                self.assertEqual(res_ev["state"], "error")
                self.assertEqual(res_ev["freshness"], "error")
                self.assertIn("FIFO", res_ev["error"])

                # Direct _run_live_reader call with a FIFO rollout path is also rejected before cxtotal().
                self.assertIsNone(auditcost._run_live_reader("codex", ev_codex, "gpt-6.2-sol", "medium", 1, fifo_roll))
            finally:
                signal.alarm(0)
                signal.signal(signal.SIGALRM, prev_handler)


if __name__ == "__main__":
    unittest.main()

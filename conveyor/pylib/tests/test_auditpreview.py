# SPDX-License-Identifier: Apache-2.0
"""Unit tests for pre-dispatch audit preview cost estimation (pylib/snapshot/auditpreview.py)."""
import json
import os
import tempfile
import unittest

from pylib.snapshot import auditcost, auditpreview

MODEL_SONNET = "claude-sonnet-4-6"
MODEL_OPUS = "claude-opus-4-6"
MODEL_UNKNOWN = "unpriced-judge-xyz"


def _write_run(acts, run_id, action="concurrency-audit", state="done", model=MODEL_SONNET, effort="medium", attempts=()):
    os.makedirs(acts, exist_ok=True)
    with open(os.path.join(acts, f"{run_id}.json"), "w", encoding="utf-8") as fh:
        json.dump({
            "id": run_id,
            "action": action,
            "state": state,
            "cli": "claude",
            "model": model,
            "effort": effort,
            "start": "2027-01-02T05:00:00Z",
            "end": "2027-01-02T05:05:00Z",
        }, fh)
    for att in attempts:
        auditcost.update_usage(acts, run_id, att)


def _wave_att(attempt_id, model=MODEL_SONNET, effort="medium", of="concurrency-audit", inp=10000, out=2000, read=5000):
    return {
        "attemptId": attempt_id,
        "state": "final",
        "cli": "claude",
        "model": model,
        "effort": effort,
        "of": of,
        "ok": True,
        "time": "2027-01-02T05:01:00Z",
        "usage": {"input": inp, "write": 0, "write1h": 0, "read": read, "output": out},
    }


class TestAuditPreview(unittest.TestCase):
    def test_zero_batches_reports_verified_zero(self):
        with tempfile.TemporaryDirectory() as tmp:
            res = auditpreview.estimate_cost(tmp, "concurrency-audit", "claude", MODEL_SONNET, "medium", [], None, 0, {})
            self.assertEqual(res["state"], "zero")
            self.assertEqual(res["usd"], 0)
            self.assertEqual(res["usdLow"], 0)
            self.assertEqual(res["usdHigh"], 0)
            self.assertTrue(res["priced"])

    def test_missing_price_reports_unknown_never_zero(self):
        with tempfile.TemporaryDirectory() as tmp:
            res = auditpreview.estimate_cost(tmp, "concurrency-audit", "claude", MODEL_UNKNOWN, "medium", [], None, 48, {})
            self.assertEqual(res["state"], "unknown")
            self.assertEqual(res["basis"], "missing_price")
            self.assertIsNone(res["usd"])
            self.assertFalse(res["priced"])
            self.assertIn(MODEL_UNKNOWN, res["missingPrices"])
            self.assertIn("unknown", res["reason"].lower())

    def test_known_price_without_history_reports_unknown_with_rates(self):
        with tempfile.TemporaryDirectory() as tmp:
            res = auditpreview.estimate_cost(tmp, "concurrency-audit", "claude", MODEL_SONNET, "medium", [], None, 48, {})
            self.assertEqual(res["state"], "unknown")
            self.assertEqual(res["basis"], "no_history")
            self.assertIsNone(res["usd"])
            self.assertTrue(res["priced"])
            self.assertIsInstance(res["ratesPerMillion"], dict)
            self.assertGreater(res["ratesPerMillion"]["input"], 0)
            self.assertIn("unknown", res["reason"].lower())

    def test_measured_usage_repriced_with_range_and_uncertainty(self):
        with tempfile.TemporaryDirectory() as tmp:
            acts = os.path.join(tmp, "testactions")
            _write_run(acts, "aaaaaaaaaaaa", attempts=[
                _wave_att("w1.m0", inp=100_000, out=10_000, read=0),
                _wave_att("w2.m0", inp=200_000, out=20_000, read=0),
                # Split rescue and skeptic attempts are excluded from base per-wave samples.
                _wave_att("w2.split1", inp=999_000, out=99_000, read=0),
                _wave_att("sk1", inp=999_000, out=99_000, read=0),
            ])
            # Another audit scanner's run must not contaminate concurrency estimates.
            _write_run(acts, "bbbbbbbbbbbb", action="contract-audit", attempts=[
                _wave_att("w1.m0", of="contract-audit", inp=999_000, out=999_000, read=0),
            ])
            custom_prices = {MODEL_SONNET: {"input": 10.0, "output": 50.0, "cacheRead": 1.0}}
            res = auditpreview.estimate_cost(
                acts,
                "concurrency-audit",
                "claude",
                MODEL_SONNET,
                "medium",
                [{"cli": "claude", "model": MODEL_UNKNOWN, "effort": "low"}],
                {"cli": "claude", "model": MODEL_OPUS, "effort": "high"},
                48,
                prices=custom_prices,
            )
            # Sample 1: (100k*10 + 10k*50)/1M = $1.50; Sample 2: $3.00; Median: $2.25.
            self.assertEqual(res["state"], "estimated")
            self.assertEqual(res["basis"], "measured")
            self.assertEqual(res["sampleRuns"], 1)
            self.assertEqual(res["sampleCalls"], 2)
            self.assertAlmostEqual(res["perBatchUsd"], 2.25, places=6)
            self.assertAlmostEqual(res["usdLow"], 1.50 * 48, places=6)
            self.assertAlmostEqual(res["usd"], 2.25 * 48, places=6)
            self.assertAlmostEqual(res["usdHigh"], 3.00 * 48, places=6)
            self.assertIn(MODEL_UNKNOWN, res["missingPrices"])
            self.assertIn("Retries", res["uncertainty"])
            self.assertIn("Fallback", res["uncertainty"])
            self.assertIn("Skeptic", res["uncertainty"])

    def test_different_effort_labeled_explicitly(self):
        with tempfile.TemporaryDirectory() as tmp:
            acts = os.path.join(tmp, "testactions")
            _write_run(acts, "cccccccccccc", effort="low", attempts=[
                _wave_att("w1.m0", effort="low", inp=100_000, out=10_000, read=0),
            ])
            res = auditpreview.estimate_cost(acts, "concurrency-audit", "claude", MODEL_SONNET, "high", [], None, 10, {})
            self.assertEqual(res["state"], "estimated")
            self.assertEqual(res["basis"], "measured_different_effort")
            self.assertIn("different effort", res["uncertainty"].lower())

    def test_uses_current_rates_not_historical_rates(self):
        # Bug it catches (#4972 E1): future call previews must use current rates, not historical rates
        # from the timestamp of an earlier measured audit attempt (both override history and PRICES_FROM).
        with tempfile.TemporaryDirectory() as tmp:
            acts = os.path.join(tmp, "testactions")
            old_att = _wave_att("w1.m0", inp=1_000_000, out=0, read=0)
            old_att["time"] = "2026-11-01T00:00:00Z"
            _write_run(acts, "dddddddddddd", attempts=[old_att])
            prices_with_history = {
                MODEL_SONNET: {"input": 10.0, "output": 50.0, "cacheRead": 1.0},
                "": {"was": [{"until": "2026-12-01T00:00:00Z", "prices": {MODEL_SONNET: {"input": 1.0, "output": 5.0, "cacheRead": 0.1}}}]},
            }
            res = auditpreview.estimate_cost(acts, "concurrency-audit", "claude", MODEL_SONNET, "medium", [], None, 5, prices=prices_with_history)
            self.assertEqual(res["state"], "estimated")
            self.assertAlmostEqual(res["perBatchUsd"], 10.0, places=6)
            self.assertAlmostEqual(res["usd"], 50.0, places=6)

            acts2 = os.path.join(tmp, "testactions2")
            flash_att = _wave_att("w1.m0", model="gemini-3.8-flash", inp=1_000_000, out=0, read=0)
            flash_att["time"] = "2026-12-15T00:00:00Z"  # before 2027-01-01 doubling in PRICES_FROM
            _write_run(acts2, "eeeeeeeeeeee", model="gemini-3.8-flash", attempts=[flash_att])
            res2 = auditpreview.estimate_cost(acts2, "concurrency-audit", "claude", "gemini-3.8-flash", "medium", [], None, 2, prices={})
            self.assertEqual(res2["state"], "estimated")
            # Current rate from PRICES_FROM (2027-01-01): $1.50/1M input (not historical $0.75/1M).
            self.assertAlmostEqual(res2["perBatchUsd"], 1.50, places=6)
            self.assertAlmostEqual(res2["usd"], 3.00, places=6)


if __name__ == "__main__":
    unittest.main()

# SPDX-License-Identifier: Apache-2.0
"""Incremental cardruns cache invalidation (assemble.keptruns(), runskept.cardruns()): changing built-in prices,
pricing or rows code, or rows constants must recompute closed issues on the same local day, and an unread step whose
median estimate ages out must recompute its issue. Run by
conveyor/unit/unit.sh when a module named below changes, or from the repository's root:
python3 -S -m unittest conveyor/pylib/tests/test_snapshot_keptenv.py."""
# unit: conveyor/pylib/snapshot/assemble.py
# unit: conveyor/pylib/snapshot/runskept.py
import importlib
import json
import os
import sys
import tempfile
import types
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
asm = importlib.import_module("pylib.tests.asmfix")
healthin = importlib.import_module("pylib.snapshot.healthin")
runskept = importlib.import_module("pylib.snapshot.runskept")
rowsview = importlib.import_module("pylib.rowsview")


class KeptEnv(unittest.TestCase):
    def test_incremental_recomputes_when_builtin_prices_change(self):
        """Bug caught (E1): assemble.keptruns() omitted built-in price tables, pricing/rows code and rows constants
        from its incremental cache env digest, so updating PRICES in dashboard_limit.py left closed cards with stale
        cached dollar figures on the same local day."""
        asm.putback(self)
        with tempfile.TemporaryDirectory() as d:
            st, args = asm.fixture(d)
            c7 = "c20261110T033000-ex-7"
            usage = {"input": 1_000_000, "output": 0, "read": 0, "write": 0, "write1h": 0}
            more = [asm.line(c7, 7, "picked", "03:30:00", title="seven"),
                    asm.line(c7, 7, "build", "03:31:00", model="test-new-model", usage=usage),
                    asm.line(c7, 7, "landed", "03:32:00", sha="c" * 40, product=True)]
            with open(os.path.join(st, "cards.jsonl"), "a", encoding="utf-8") as fh:
                fh.write("".join(x + "\n" for x in more))
            rc, out1, err1 = asm.run_in(st, args)
            self.assertEqual(rc, 0, err1)
            cost1 = json.loads(out1)["cost"]
            self.assertEqual((cost1["today"], cost1["todayLeftOut"]), (0, 1), cost1)
            # Simulate an engine upgrade adding a built-in price for test-new-model with no card-line or day change.
            dl = healthin.dashboard(types.SimpleNamespace(code=CONVEYOR))
            with mock.patch.dict(dl._BUILTINS, {"PRICES": {**dl._BUILTINS["PRICES"], "test-new-model": (5.0, 10.0, 0.5)}}):
                priced_cache = os.path.join(st, "cards.jsonl.priced")
                if os.path.exists(priced_cache):
                    os.unlink(priced_cache)
                rc, out2, err2 = asm.run_in(st, args)
            self.assertEqual(rc, 0, err2)
            cost2 = json.loads(out2)["cost"]
            self.assertEqual((cost2["today"], cost2["week"], cost2["todayLeftOut"], cost2["perLanded"]),
                             (5.0, 5.0, 0, 2.5), cost2)

    def test_inputcode_and_consts_invalidate_incremental_cache(self):
        """Bug caught (E1): a change to rows/pricing code or rows constants (cst) did not change keptruns()'s env
        digest, so closed cards kept stale cached rows until the next local day."""
        asm.putback(self)
        with tempfile.TemporaryDirectory() as d:
            st, args = asm.fixture(d)
            rc, _, err1 = asm.run_in(st, args)
            self.assertEqual(rc, 0, err1)
            # Changing maxreviews changes cst and must invalidate env so the closed landed card is recomputed.
            encoded, real_enc = [], runskept.enc

            def spy_enc(v):
                if isinstance(v, dict) and "card" in v and "steps" in v:
                    encoded.append(v["card"])
                return real_enc(v)

            args2 = ["maxreviews=4" if a == "maxreviews=3" else a for a in args]
            with mock.patch.object(runskept, "enc", spy_enc):
                rc, _, err2 = asm.run_in(st, args2)
            self.assertEqual(rc, 0, err2)
            self.assertIn(asm.LANDED, encoded, f"changing cst (maxreviews) did not recompute closed card: {encoded}")
            # A code-only change in rowsview or dashboard_limit must also change _inputcode().
            f_ns = types.SimpleNamespace(code=CONVEYOR)
            dl = healthin.dashboard(f_ns)
            h0 = asm.assemble._inputcode(f_ns, True)
            alt_py = os.path.join(d, "alt.py")
            with open(alt_py, "wb") as fh:
                fh.write(b"# changed\n")
            with mock.patch.object(rowsview, "__file__", alt_py):
                self.assertNotEqual(asm.assemble._inputcode(f_ns, True), h0, "rowsview.py change did not alter env")
            with mock.patch.object(dl, "__file__", alt_py):
                self.assertNotEqual(asm.assemble._inputcode(f_ns, True), h0, "dashboard_limit.py change did not alter env")

    def test_incremental_recomputes_unread_card_when_median_estimate_ages_out(self):
        """Bug caught (E4): runskept._card_dirty() checked only step.estimate and not step.unread, so when a closed
        card's unread step lost its median estimate as its 30-day sample aged out on the same local day, the
        incremental cache kept the stale estimated dollars."""
        asm.putback(self)
        with tempfile.TemporaryDirectory() as d:
            st, args = asm.fixture(d)
            c_sample, c_unread = "c20261011T120400-ex-7", "c20261110T033000-ex-8"
            usage = {"input": 1_000_000, "output": 0, "read": 0, "write": 0, "write1h": 0}

            def at(card, issue, step, ts, **kw):
                return json.dumps({"card": card, "issue": issue, "step": step, "time": ts, "result": "ok", "sha": "",
                                   "reason": "", "repo": "ex", "tokens": {"claude": 0, "codex": 0}, **kw},
                                  separators=(",", ":"))

            more = [at(c_sample, 7, "picked", "2026-10-11T12:04:00Z", title="sample"),
                    at(c_sample, 7, "build", "2026-10-11T12:05:00Z", model="claude-sonnet-4-6", usage=usage),
                    at(c_sample, 7, "landed", "2026-10-11T12:06:00Z", sha="c" * 40, product=True),
                    asm.line(c_unread, 8, "picked", "03:30:00", title="unread"),
                    asm.line(c_unread, 8, "build", "03:31:00", model="claude-sonnet-4-6", unread="truncated"),
                    asm.line(c_unread, 8, "landed", "03:32:00", sha="d" * 40, product=True)]
            with open(os.path.join(st, "cards.jsonl"), "a", encoding="utf-8") as fh:
                fh.write("".join(x + "\n" for x in more))
            # At NOW (2026-11-10T12:00:00Z), c_sample (2026-10-11T12:05:00Z) is inside the 30-day median window.
            rc, out1, err1 = asm.run_in(st, args)
            self.assertEqual(rc, 0, err1)
            snap1 = json.loads(out1)
            u1 = next(c for c in snap1["metrics"]["cards"] if c["card"] == c_unread)["metrics"]
            self.assertEqual((u1["usd"], u1["estimate"], u1["unpriced"]), (3.0, True, 0), u1)
            self.assertEqual((snap1["cost"]["today"], snap1["cost"]["todayEstimate"], snap1["cost"]["todayLeftOut"]),
                             (3.0, 1, 0), snap1["cost"])
            # Ten minutes later on the same local day (unchanged cards.jsonl and env), c_sample ages past 30 days.
            encoded, real_enc = [], runskept.enc

            def spy_enc(v):
                if isinstance(v, dict) and "card" in v and "steps" in v:
                    encoded.append(v["card"])
                return real_enc(v)

            args2 = [f"now={asm.NOW + 600}" if a.startswith("now=") else a for a in args]
            with mock.patch.object(runskept, "enc", spy_enc):
                rc, out2, err2 = asm.run_in(st, args2)
            self.assertEqual(rc, 0, err2)
            self.assertNotIn(asm.LANDED, encoded, f"unchanged closed card was encoded instead of taking incremental path: {encoded}")
            self.assertIn(c_unread, encoded, f"closed card with unread step was not rechecked when estimate aged out: {encoded}")
            snap2 = json.loads(out2)
            u2 = next(c for c in snap2["metrics"]["cards"] if c["card"] == c_unread)["metrics"]
            self.assertEqual((u2["usd"], u2["estimate"], u2["unpriced"]), (None, False, 1), u2)
            self.assertEqual((snap2["cost"]["today"], snap2["cost"]["todayEstimate"], snap2["cost"]["todayLeftOut"]),
                             (0, 0, 1), snap2["cost"])


if __name__ == "__main__":
    unittest.main()

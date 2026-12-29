# SPDX-License-Identifier: Apache-2.0
"""Closed cards must reflect new prices and expired estimates on the same local day."""
# unit: conveyor/pylib/snapshot/assemble.py
import importlib
import json
import os
import runpy
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
asm = importlib.import_module("pylib.tests.asmfix")
healthin = importlib.import_module("pylib.snapshot.healthin")
builder = importlib.import_module("pylib.summarybuild")


class KeptEnv(unittest.TestCase):
    def test_incremental_recomputes_when_builtin_prices_change(self):
        """A built-in price change left closed cards with stale dollar figures."""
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
                rc, out2, err2 = asm.run_in(st, args)
            self.assertEqual(rc, 0, err2)
            cost2 = json.loads(out2)["cost"]
            self.assertEqual((cost2["today"], cost2["week"], cost2["todayLeftOut"], cost2["perLanded"]),
                             (5.0, 5.0, 0, 2.5), cost2)

    def test_comment_cannot_rebuild_or_reprice_cards_but_rule_change_must(self):
        asm.putback(self)
        with tempfile.TemporaryDirectory() as d, mock.patch.object(asm.assemble.procs, "alive", return_value=True):
            st, args = asm.fixture(d)
            # Without a live loop the first builder keeps ownership across rule versions.
            loop = {"pid": os.getpid(), "started": "now", "commit": "b" * 40, "checkout": CONVEYOR}
            Path(st, "loop.json").write_text(json.dumps(loop))
            views = asm.assemble.views
            edited = Path(d, "views.py")
            edited.write_bytes(Path(views.__file__).read_bytes() + b"\n# comment\n")
            f = asm.assemble.Facts(st, asm.assemble.parse(args))

            def read():
                builder.tables.opened(st, builder.s.SOURCES, config=asm.assemble.summary_config(f)).close()

            read()
            with mock.patch.object(builder, "rebuild", wraps=builder.rebuild) as rebuild:
                with mock.patch.object(views, "__file__", str(edited)):
                    read()
                rebuild.assert_not_called()
                with mock.patch.object(builder.s, "RULE_VERSION", builder.s.RULE_VERSION + 1):
                    read()
                    rebuild.assert_called_once()
                    # Without snapshot settings a price script edit left the old step and hour prices in place.
                    rates = Path(d, "dashboard_limit_pricing.py")
                    rates.write_text(builder.s.PRICE_SCRIPT.read_text().replace("PRICES = {", 'PRICES = {"sample": (1, 2, 3),', 1))
                    rebuild.reset_mock()
                    with mock.patch.object(builder.s, "PRICE_SCRIPT", rates):
                        builder.tables.opened(st, builder.s.SOURCES).close()
                    rebuild.assert_called_once()

    def test_pack_catches_imported_fold_rules_without_versioning_prose_or_price_tables(self):
        root = Path(CONVEYOR).parent
        rules = runpy.run_path(str(root / ".conveyor/checks/summary_rules.py"))["rules"]

        sources = {}
        def read(path):
            if path not in sources:
                sources[path] = (root / path).read_text()
            return sources[path]

        before = rules(read)
        rows = sources["conveyor/pylib/rowsview.py"]
        prices = sources[".claude/scripts/dashboard_limit_pricing.py"]
        start, fold = rows.split("\ndef fold(", 1)
        prose = start + "\ndef fold(" + fold.replace('"""', '"""Updated. ', 1)
        rates = prices.replace("PRICES = {", 'PRICES = {"sample": (1, 2, 3),', 1)
        self.assertNotEqual(rows, prose)
        self.assertNotEqual(prices, rates)
        sources["conveyor/pylib/rowsview.py"] = prose + "\n# comment\ndef unrelated(): pass\n"
        sources[".claude/scripts/dashboard_limit_pricing.py"] = rates
        self.assertEqual(before, rules(read))

        # Missing tuple bindings let a legacy filing rule change the stored end line unnoticed.
        sources["conveyor/pylib/rowsview.py"] = rows.replace("The findings are in the kept review", "Changed", 1)
        self.assertNotEqual(before[1], rules(read)[1])
        sources["conveyor/pylib/rowsview.py"] = rows

        changed = (("rowsview", "fold"), ("rowsview", "unique"), ("snapshot/rowsio", "movedout"),
                   ("snapshot/testfiles", "owners"), ("summarybuild", "batches"), ("summarybuild", "project"),
                   ("dashboard_limit_pricing", "card_costs"))
        for module, name in changed:
            folder = ".claude/scripts" if module == "dashboard_limit_pricing" else "conveyor/pylib"
            path = f"{folder}/{module}.py"
            sources[path] = sources[path].replace(f"def {name}(", f"@changed\ndef {name}(")
        after = rules(read)
        for key in changed:
            self.assertNotEqual(before[1][key], after[1][key], key)

    def test_incremental_recomputes_unread_card_when_median_estimate_ages_out(self):
        """A closed card kept stale estimated dollars when its 30-day sample aged out."""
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
            args2 = [f"now={asm.NOW + 600}" if a.startswith("now=") else a for a in args]
            rc, out2, err2 = asm.run_in(st, args2)
            self.assertEqual(rc, 0, err2)
            snap2 = json.loads(out2)
            u2 = next(c for c in snap2["metrics"]["cards"] if c["card"] == c_unread)["metrics"]
            self.assertEqual((u2["usd"], u2["estimate"], u2["unpriced"]), (None, False, 1), u2)
            self.assertEqual((snap2["cost"]["today"], snap2["cost"]["todayEstimate"], snap2["cost"]["todayLeftOut"]),
                             (0, 0, 1), snap2["cost"])


if __name__ == "__main__":
    unittest.main()

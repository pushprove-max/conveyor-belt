# SPDX-License-Identifier: Apache-2.0
"""The snapshot's cost.todayExact (cost() of pylib/snapshot/snapcost.py, given by snapmain.out()): today's dollars of
the steps priced exactly, the figure the daily limits count. Run by conveyor/unit/unit.sh when a module named below
changes, or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_todayexact.py."""
# unit: conveyor/pylib/snapshot/snapcost.py
# unit: conveyor/pylib/snapshot/snapdefs.py
# unit: conveyor/pylib/views.py
import importlib
import json
import os
import sys
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
snapmain = importlib.import_module("pylib.snapshot.snapmain")
snapfix = importlib.import_module("pylib.tests.snapfix")
views = importlib.import_module("pylib.views")


class TodayExact(unittest.TestCase):
    def test_card_indexes_preserve_issue_and_landed_cost_without_pairwise_scans(self):
        defs = importlib.import_module("pylib.snapshot.snapdefs")
        cost = importlib.import_module("pylib.snapshot.snapcost")
        comparisons = []

        class Id(str):
            __hash__ = str.__hash__

            def __eq__(self, other):
                comparisons.append(other)
                return super().__eq__(other)

        at = "2026-11-10T12:00:00Z"
        cards = [snapfix.card(Id(str(n)), n, "landed", at, at, sha=str(n), x={"from": str(n - 1)},
                              runSteps=[{"time": at, "usd": n}]) for n in range(1, 41)]
        cards.append(snapfix.card(Id("open"), 0, "build", at, None, runSteps=[{"time": at, "usd": 999}]))
        inputs = snapfix.inputs(cards, [])
        inputs["hs"]["unpushed"] = [{"sha": "4"}]
        with snapfix.awayzone():
            s = defs.Snap(inputs)
            self.assertEqual(cost.cost(s)["perLanded"], 20.5)
        self.assertEqual(list(s.rowof), [str(n) for n in range(1, 40)])
        self.assertEqual([c["issue"] for c in s.c if not c["x"]["shut"]], [4, 5, 11, 0])
        self.assertEqual([c["issue"] for c in s.c if c["x"]["after"] == "unpushed"], [4])
        self.assertLess(len(comparisons), 10 * len(cards))

    def test_today_exact_leaves_out_the_estimated_steps(self):
        """Bug caught: the Board's All projects bar, after a Save of a new limit, compared today's figure with the
        estimated steps in it against the new pause mark, while the engine counts the exact steps alone (dayspent(),
        work_cost() of dashboard_limit_pricing.py): with $450 exact and $1 estimated, it drew the pause colour the
        engine had dropped, or with an estimate in the figure it could not tell at all. Steps at noon UTC: today in the
        zone awayzone() sets."""
        steps = [{"step": "build", "time": "2026-11-10T12:00:00Z", "usd": 450},
                 {"step": "review", "time": "2026-11-10T12:10:00Z", "usd": 1, "estimate": 1},
                 {"step": "fix", "time": "2026-11-09T12:00:00Z", "usd": 7}]
        c = snapfix.card("e1", 7, "landed", "2026-11-10T12:00:00Z", "2026-11-10T12:20:00Z", steps=steps)
        with snapfix.awayzone():
            r = snapmain.out(snapfix.inputs([c], []))["cost"]
        self.assertEqual([r["today"], r["todayEstimate"], r["todayExact"]], [451, 1, 450], "yesterday's $7 in neither")

    def test_today_exact_leaves_out_split_calls_not_in_daily_limit(self):
        """Self-heals entry hcd676666e4ca. Bug caught: cost.todayExact summed priced split calls from rowsview.py even
        though views.steps() / dayspent() excludes split from the daily limit, so the Board kept the warning colour
        after the engine resumed."""
        steps = [{"step": "build", "time": "2026-11-10T12:00:00Z", "usd": 450},
                 {"step": "split", "time": "2026-11-10T12:05:00Z", "usd": 1},
                 {"step": "grown", "time": "2026-11-10T12:06:00Z", "usd": 2},
                 {"step": "fit", "time": "2026-11-10T12:07:00Z", "usd": 3},
                 {"step": "judge", "time": "2026-11-10T12:08:00Z", "usd": 4}]
        c = snapfix.card("e2", 8, "landed", "2026-11-10T12:00:00Z", "2026-11-10T12:20:00Z", steps=steps)
        with snapfix.awayzone():
            r = snapmain.out(snapfix.inputs([c], []))["cost"]
        self.assertEqual([r["today"], r["todayExact"]], [460, 459], "split is in today but not in todayExact")

    def test_today_exact_follows_views_steps_source(self):
        """Bug caught (E2 / hcd676666e4ca): snapcost.py kept a hand-made copy of the daily-limit steps instead of
        reading them from views.py, so a step added to views.steps() counted toward dayspent() while staying out of
        cost.todayExact."""
        rec = json.dumps({"card": "e3", "issue": 9, "step": "probe", "time": "2026-11-10T12:09:00Z",
                          "result": "ok", "sha": "", "reason": "", "repo": "ex",
                          "tokens": {"claude": 0, "codex": 0}, "usage": {"input": 1}}) + "\n"
        steps = [{"step": "build", "time": "2026-11-10T12:00:00Z", "usd": 450},
                 {"step": "split", "time": "2026-11-10T12:05:00Z", "usd": 1},
                 {"step": "probe", "time": "2026-11-10T12:09:00Z", "usd": 7}]
        c = snapfix.card("e3", 9, "landed", "2026-11-10T12:00:00Z", "2026-11-10T12:20:00Z", steps=steps)
        with mock.patch.object(views, "SPEND_USAGE", (*views.SPEND_USAGE, "probe")):
            self.assertEqual([x["step"] for x in views.steps(views.records(rec.encode()))], ["probe"],
                             "views.steps() must include a step added to SPEND_USAGE")
            with snapfix.awayzone():
                r = snapmain.out(snapfix.inputs([c], []))["cost"]
        self.assertEqual([r["today"], r["todayExact"]], [458, 457],
                         "todayExact must include a step added to views.SPEND_USAGE while leaving out split")


if __name__ == "__main__":
    unittest.main()

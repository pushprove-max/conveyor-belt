# SPDX-License-Identifier: Apache-2.0
"""The snapshot's cost.todayExact (cost() of pylib/snapshot/snapcost.py, given by snapmain.out()): today's dollars of
the steps priced exactly, the figure the daily limits count. Run by conveyor/unit/unit.sh when a module named below
changes, or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_todayexact.py."""
# unit: conveyor/pylib/snapshot/snapcost.py
import importlib
import os
import sys
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
snapmain = importlib.import_module("pylib.snapshot.snapmain")
snapfix = importlib.import_module("pylib.tests.snapfix")


class TodayExact(unittest.TestCase):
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


if __name__ == "__main__":
    unittest.main()

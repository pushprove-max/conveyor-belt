# SPDX-License-Identifier: Apache-2.0
"""The part of a blocked split part in the snapshot's needsYou (blocked(), pylib/snapshot/snapneeds.py, with partof()
and places(), pylib/snapshot/cards.py), through the record snapmain.out() gives: the Board offers Change Done-when
only on a part with a place, and never on one cut from a grown change. Run by conveyor/unit/unit.sh when a module
named below changes, or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_grownpart.py."""
# unit: conveyor/pylib/snapshot/snapneeds.py
# unit: conveyor/pylib/snapshot/cards.py
# unit: conveyor/pylib/snapshot/snapdefs.py
import importlib
import os
import sys
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
snapmain = importlib.import_module("pylib.snapshot.snapmain")
snapfix = importlib.import_module("pylib.tests.snapfix")

START, END = "2026-11-10T08:00:00Z", "2026-11-10T09:00:00Z"
NAME = "Split part of #50"
# What a blocked row has beside its part: the metrics of a block (metrics.jq's blockClass, which the totals count).
BLOCK = {"name": NAME, "reason": "r", "metrics": {"blockClass": "other"}}


class GrownPart(unittest.TestCase):
    def test_blocked_rows_carry_part_and_grown(self):
        # Bug it catches: the snapshot gave a blocked part no part, or no grown on one cut from a grown change, so the
        # Board offered Change Done-when on a part that partamendon() (conveyor/lib/partwait.sh) refuses. #50's split
        # line names the entry e1 (card p1); p1's grown change was cut into e4 (card p4), which no split line names.
        rows = [snapfix.card("s1", 50, "landed", START, END, x={"split": {"cards": ["e1"]}}),
                snapfix.card("p1", 0, "blocked", START, END, **BLOCK, log=[{"step": "grown", "grown": {"cards": ["e4"]}}]),
                snapfix.card("p4", 0, "blocked", START, END, **BLOCK)]
        i = snapfix.inputs(rows, [])
        i["tt"]["tid"] = {"e1": {"card": "p1", "all": ["e1", "p1"]}, "e4": {"card": "p4", "all": ["e4", "p4"]}}
        blocked = snapmain.out(i)["needsYou"]["blocked"]
        self.assertEqual({c["card"]: c.get("part") for c in blocked}, {"p1": {"n": 1, "of": 2}, "p4": {"n": 2, "of": 2, "grown": True}}, blocked)


if __name__ == "__main__":
    unittest.main()

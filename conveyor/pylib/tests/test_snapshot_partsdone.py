# SPDX-License-Identifier: Apache-2.0
"""The snapshot's parts done of a parent (open.umbrellas done, notClosed and built of the record snapmain.out() gives,
snapopen.partbuilt()): which landed parts still open on GitHub count as done. Run by conveyor/unit/unit.sh when a
module below changes, or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_partsdone.py."""
# unit: conveyor/pylib/snapshot/snapopen.py
# unit: conveyor/pylib/snapshot/snapmain.py
import importlib
import os
import sys
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
partsfx = importlib.import_module("pylib.tests.partsfx")
row = partsfx.row


class PartsDone(unittest.TestCase):
    # Bug it catches: a part whose card landed with a Done-when item unmet (75), and no card of it open, was left out
    # of the done count, though a part counts as done when its card landed and no card of it is open.
    def test_landed_with_unmet_items_counts_done(self):
        u = partsfx.parent([row(75, open=1), row(76)], closed=[])
        self.assertEqual((u["done"], u["notClosed"]), (2, 2))

    # Bug it catches: with Land as pr, a part (78) whose filed follow-up issue (91) also landed stayed not done while
    # that issue waits for its pull request to merge, though no card of the part is open. One whose follow-up issue
    # (90) has no landed card (77) stays not done.
    def test_landed_follow_up_issue_still_open_counts_done(self):
        u = partsfx.parent([row(77, followups=[90]), row(78, followups=[91]), row(91)], closed=[], more=[90, 91])
        self.assertEqual((u["done"], u["notClosed"]), (1, 1))

    # Bug it catches: the Board labelled a done part still open on GitHub "waiting" once Landed today dropped it, as the
    # snapshot gave the count but not which parts it counts. built names them: the open parts done counts, in the
    # record the snapshot writes (snapmain.out(), through partsfx.parent()), so a record that drops built fails here.
    def test_built_names_the_open_parts_done_counts(self):
        u = partsfx.nine()
        self.assertEqual((u["done"], u["built"]), (8, ["#75", "#76", "#77", "#81", "#82"]))


if __name__ == "__main__":
    unittest.main()

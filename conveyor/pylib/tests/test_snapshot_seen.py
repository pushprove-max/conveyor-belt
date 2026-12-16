# SPDX-License-Identifier: Apache-2.0
"""SEE's visible-change section reader (lib/prompts.sh and its Python mirror healthrun.py): a trailing Plan: line is
not wording, and wording after a carried Visible change approved: line still reads. Run by conveyor/unit/unit.sh when
a module named below changes, or from the repository's root:
python3 -S -m unittest conveyor/pylib/tests/test_snapshot_seen.py."""
# unit: conveyor/pylib/snapshot/healthrun.py
# unit: conveyor/lib/prompts.sh
import importlib
import json
import os
import sys
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
snapfix = importlib.import_module("pylib.tests.snapfix")


class SeenPlanLine(unittest.TestCase):
    def test_plan_line_is_no_visible_wording(self):
        # Bug it catches: the plan's line a filing puts after a last section `## What customers or staff will see` that
        # says `Nothing visible changes.` was read as its wording, so the issue waited for a yes it does not need.
        body = "## Cause\nx\n\n## What customers or staff will see\nNothing visible changes.\n\nPlan: plain 0123456789ab"
        self.assertEqual(snapfix.jq(snapfix.quoted("lib/prompts.sh", "SEE") + ' before("area:"; [])', {"body": body}), "false", "SEE (lib/prompts.sh)")
        self.assertFalse(importlib.import_module("pylib.snapshot.healthrun").before({"body": body}, "area:", []), "its mirror, healthrun.before")

    def test_wording_after_approval_line_is_wording(self):
        # Bug it catches: the section ended at a carried `Visible change approved:` line, so a sentence added below it
        # was never read: the Board's yes to the old wording (kept on the section text) still turned File on.
        body = ("## Cause\nx\n\n## What customers or staff will see\nThe list shows the batch.\nVisible change approved: as shown\n"
                "The list also shows a price.\n\nPlan: plain 0123456789ab\nVisible change approved: owner")
        want = "The list shows the batch.\nThe list also shows a price."
        self.assertEqual(snapfix.jq(snapfix.quoted("lib/prompts.sh", "SEE") + " section", {"body": body}), json.dumps(want), "SEE (lib/prompts.sh)")
        self.assertEqual(importlib.import_module("pylib.snapshot.healthrun").section(body), want, "its mirror, healthrun.section")


if __name__ == "__main__":
    unittest.main()

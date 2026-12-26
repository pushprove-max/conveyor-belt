# SPDX-License-Identifier: Apache-2.0
# unit: conveyor/pylib/snapshot/assemble.py
# unit: conveyor/pylib/snapshot/parts.py
# unit: conveyor/pylib/snapshot/snapneeds.py
import importlib
import json
import os
import sys
import tempfile
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
asm = importlib.import_module("pylib.tests.asmfix")


class LandIt(unittest.TestCase):
    def test_land_it_requires_both_files_on_the_same_blocked_card(self):
        asm.putback(self)
        with tempfile.TemporaryDirectory() as folder:
            st, args = asm.fixture(folder)
            lines = asm.CARDS.copy()
            for n in (7, 8, 9):
                card = f"c20261110T060000-ex-{n}"
                k = "kept/" + card
                lines.extend([asm.line(card, n, "picked", "06:00:00", title="change"),
                              asm.line(card, n, "blocked", "06:30:00", result="fail", kept=k, reason="review 2: limit")])
                if n != 8:
                    asm.write(os.path.join(st, k, card + ".patch"), "diff --git a/a b/a\n--- a/a\n+++ b/a\n@@ -1 +1 @@\n-a\n+b\n")
                if n != 9:
                    asm.write(os.path.join(st, k, card + ".review"), "[P2] a:1 missing check\nVERDICT: NO-GO\n")
            asm.write(os.path.join(st, "cards.jsonl"), "\n".join(lines) + "\n")
            rc, out, err = asm.run_in(st, args)
        self.assertEqual(rc, 0, err)
        rows = json.loads(out)["needsYou"]["blocked"]
        self.assertEqual({r["issue"]: r.get("canLand") for r in rows}, {7: True, 8: None, 9: None})


if __name__ == "__main__":
    unittest.main()

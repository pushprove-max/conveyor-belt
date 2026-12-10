# SPDX-License-Identifier: Apache-2.0
"""The Needs you line of a whole-feature review that did not run (wholefailed(), pylib/snapshot/parts.py; the engine
writes whole.jsonl: wrlocked(), lib/whole.sh). Run by conveyor/unit/unit.sh when a module named below changes, or
from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_whole.py."""
# unit: conveyor/pylib/snapshot/parts.py
import importlib
import json
import os
import sys
import tempfile
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
parts = importlib.import_module("pylib.snapshot.parts")


class F:
    def __init__(self, st):
        self.st = st


class WholeFailed(unittest.TestCase):
    # Issue 3214, D4. Bug it catches: a review that did not run closed its parent with no word in Needs you. Only the
    # parent's last line counts: #7 failed and #9 ran, so #7 alone is listed, with its reason; a line that is not
    # JSON is not read.
    def test_failed_lines_alone(self):
        with tempfile.TemporaryDirectory() as d:
            lines = [json.dumps(x) for x in ({"issue": 9, "time": "2026-12-01T00:00:00Z", "result": "failed", "reason": "old"},
                                             {"issue": 7, "time": "2026-12-02T00:00:00Z", "result": "failed", "reason": "review failed (exit 1)"},
                                             {"issue": 9, "time": "2026-12-03T00:00:00Z", "result": "none"})]
            with open(os.path.join(d, "whole.jsonl"), "w", encoding="utf-8") as fh:
                fh.write("\n".join([*lines, "not json"]) + "\n")
            self.assertEqual(parts.wholefailed(F(d)), [{"issue": 7, "title": "The whole-feature review of #7 did not run: review failed (exit 1)",
                                                        "since": "2026-12-02T00:00:00Z", "time": "2026-12-02T00:00:00Z"}])


if __name__ == "__main__":
    unittest.main()

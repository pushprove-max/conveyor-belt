# SPDX-License-Identifier: Apache-2.0
# unit: conveyor/pylib/tests/asmfix.py
"""Diagnostics for byte changes in the assembled snapshot."""
import importlib
import os
import sys
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
asmfix = importlib.import_module("pylib.tests.asmfix")


class SnapshotDiff(unittest.TestCase):
    def test_snapshot_diff_names_reordered_object_and_both_key_orders(self):
        old = '{"issues":[{"title":"x","id":1}]}'
        new = '{"issues":[{"id":1,"title":"x"}]}'
        self.assertEqual(asmfix.snapshot_diff(old, new),
                         "$.issues[0]: key order ['title', 'id'] / ['id', 'title']")

    def test_snapshot_diff_preserves_escaped_and_literal_del(self):
        escaped = r'{"issues":[{"title":"Zoë\u007f"}]}'
        literal = escaped.replace(r"\u007f", "\x7f")
        self.assertEqual(asmfix.snapshot_diff(escaped, literal),
                         '$.issues[0].title: "Zoë\\u007f" / "Zoë\x7f"')

# SPDX-License-Identifier: Apache-2.0
"""Folder sync behavior for state.py / pylib.tables.
Run by conveyor/unit/unit.sh when pylib/tables.py changes."""
# unit: conveyor/pylib/tables.py
import importlib
import os
import sys
import tempfile
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
state = importlib.import_module("pylib.state")


class SyncFolder(unittest.TestCase):
    def test_folder_and_its_entry(self):
        # Self-heals entry hfcf9bc5370fa. Bug it catches: `state.py sync` took a regular file alone, so block()'s new
        # kept/<card> folder could not be synced, and its entry in kept/ was lost in a power cut. A folder flushes
        # itself, then the folder it is in.
        with tempfile.TemporaryDirectory() as t:
            k = os.path.join(t, "kept", "c7")
            os.makedirs(k)
            seen = []
            with mock.patch.object(state.tables, "flushed", side_effect=lambda fd: seen.append(os.fstat(fd).st_ino)):
                self.assertEqual(state.tables.syncfile(k), 0)
            self.assertEqual(seen, [os.stat(k).st_ino, os.stat(os.path.dirname(k)).st_ino])


if __name__ == "__main__":
    unittest.main()

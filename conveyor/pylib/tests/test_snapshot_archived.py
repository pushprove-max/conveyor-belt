# SPDX-License-Identifier: Apache-2.0
"""The archived cards in the snapshot: the landed commits main lacks of the archived cards (parts.onmain()), as the
queue's waitsFor shows them. A whole snapshot, assembled from a state folder and a cards folder (asmfix.py). An archive
file rewritten after the copy (rowsio.archived()) is tested with the real writers in conveyor/tests/snaparchived.test.sh.
Run by conveyor/unit/unit.sh when a module named below changes, or from the repository's root:
python3 -S -m unittest conveyor/pylib/tests/test_snapshot_archived.py."""
# unit: conveyor/pylib/snapshot/parts.py
import gzip
import importlib
import json
import os
import shutil
import sys
import tempfile
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
asm = importlib.import_module("pylib.tests.asmfix")
line = asm.line


class Archived(unittest.TestCase):
    # A fixture for each case: each writes an archive to its state folder.
    def setUp(self):
        asm.putback(self)
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d, True)
        self.st, self.args = asm.fixture(d)
        self.arch = os.path.join(self.st, "archive")
        os.makedirs(self.arch)

    def gz(self, name, lines):
        with open(os.path.join(self.arch, name), "wb") as g:
            g.write(gzip.compress("".join(x + "\n" for x in lines).encode("utf-8")))

    def test_part_waits_on_an_archived_part_off_main(self):
        """Bug caught (self-heals list, review E2): the snapshot read the landed commits main lacks (soff) from the live
        rows alone, while testpick() reads the ended list too (lib/testaction.sh). Part A landed with a commit main
        does not hold and was archived: the queue showed part B, which depends on A, waiting on nothing, while the pick
        keeps it back."""
        a = "c20261109T010000-ex-0"
        ls = [line(a, 0, "picked", "00:10:00", title="part A"), line(a, 0, "landed", "00:20:00", sha="f" * 40, product=True)]
        self.gz("cards-2026-11.jsonl.gz", ls)
        asm.write(os.path.join(self.arch, "ended.jsonl"), ls[1] + "\n")
        asm.write(os.path.join(self.st, "testactions", "cards.json"), json.dumps({"cards": [
            {"id": "e2", "card": None, "title": "Part B", "time": "2026-11-10T06:00:00Z", "body": f"Do it.\nDepends on: {a}",
             "released": True}]}))
        rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        self.assertEqual([c["waitsFor"] for c in json.loads(out)["queue"]["cards"]], [[a]], out[:600])


if __name__ == "__main__":
    unittest.main()

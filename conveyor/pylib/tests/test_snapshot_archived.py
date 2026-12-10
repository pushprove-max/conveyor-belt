# SPDX-License-Identifier: Apache-2.0
"""The archived cards in the snapshot: an archive file written whole after the copy (rowsio.archived()), and the landed
commits main lacks of the archived cards (parts.onmain()), as the queue's waitsFor shows them. A whole snapshot,
assembled from a state folder and a cards folder (asmfix.py). Run by conveyor/unit/unit.sh when a module named below
changes, or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_archived.py."""
# unit: conveyor/pylib/snapshot/rowsio.py
# unit: conveyor/pylib/snapshot/parts.py
import gzip
import importlib
import json
import os
import shutil
import sys
import tempfile
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
asm = importlib.import_module("pylib.tests.asmfix")
rowsio = importlib.import_module("pylib.snapshot.rowsio")
line = asm.line
OLD = "c20261110T001000-ex-3"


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

    def test_archive_rewritten_after_the_copy_gives_a_card_one_row(self):
        """Bug caught (self-heals list, review E1): after the snapshot's copy, an archive run moved the landed card's
        lines into this month's file, and `conveyor.sh check` wrote that file whole (a new inode) with the card's test
        record, set aside at the copy, put back among them (qarchput(), lib/qsplit.sh). The snapshot read the new file
        whole, so the card came from the archive and from the copy's live records; with the copy's lines left out, the
        put-back line alone still made a second row, an open card on the belt. What must stay true: each card is one
        row, as the copy holds it. The writer acts at the weak point, between the copy and the archive read
        (rowsio.archrows()); the card archived before the copy (OLD) keeps its row."""
        old = [line(OLD, 3, "picked", "00:10:00", title="three"), line(OLD, 3, "landed", "00:20:00", sha="c" * 40, product=True)]
        self.gz("cards-2026-11.jsonl.gz", old)
        real, p = rowsio.archrows, os.path.join(self.arch, "cards-2026-11.jsonl.gz")

        def archrows(*a):
            self.gz("cards-2026-11.jsonl.gz.qput", old + [asm.CARDS[0], line(asm.LANDED, 4, "test", "02:00:00", result="pass"), asm.CARDS[1]])
            os.replace(p + ".qput", p)
            return real(*a)
        with mock.patch.object(rowsio, "archrows", archrows):
            rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        r = json.loads(out)
        self.assertEqual(sorted(c["card"] for c in r["landed"]), [OLD, asm.LANDED], out[:600])
        self.assertEqual([c["card"] for c in r["belt"]], [asm.OPEN], out[:600])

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

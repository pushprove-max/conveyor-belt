# SPDX-License-Identifier: Apache-2.0
"""A belt card's wait (waitof(), pylib/snapshot/snapbelt.py), as `foreman status` and the Board read it: of two cards
whose live records wait on each other, the stale one shows none. A whole snapshot, assembled from a state folder and a
cards folder (asmfix.py). Run by conveyor/unit/unit.sh when a module named below changes, or from the repository's
root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_mutualwait.py."""
# unit: conveyor/pylib/snapshot/snapbelt.py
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
OLD, NEW = "c20261110T030000-ex-7", "c20261110T031000-ex-8"
LINES = [line(OLD, 7, "picked", "03:00:00", title="seven"), line(OLD, 7, "start", "03:30:00", of="land"),
         line(NEW, 8, "picked", "03:10:00", title="eight"), line(NEW, 8, "start", "03:40:00", of="land")]


class MutualWait(unittest.TestCase):
    def setUp(self):
        asm.putback(self)
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d, True)
        self.st, self.args = asm.fixture(d)
        self.cards = os.path.join(d, "cards")

    def test_a_stale_wait_written_in_the_same_second_shows_as_none(self):
        """Bug caught: OLD chose its wait on NEW at its claim; NEW chose to wait on OLD 0.4 s later, in the same
        second, so both live records have at and last 03:44:10 (whole seconds) and those times cannot order them.
        Each card writes only its own record, so `foreman status` showed the two cards waiting on each other. The
        microsecond each claim chose its wait (waits.us, claim() in lib/claim.sh) orders them: OLD's stale wait shows
        as none; NEW's stays."""
        asm.write(os.path.join(self.st, "cards.jsonl"), "".join(x + "\n" for x in asm.CARDS + LINES))
        t = "2026-11-10T03:44:10Z"
        live = {OLD: (1762746250100000, NEW), NEW: (1762746250500000, OLD)}
        for c, (us, on) in live.items():
            asm.write(os.path.join(self.cards, c + ".live"), json.dumps({"step": "land", "at": t, "last": t, "turns": 0,
                                                                         "waits": {"on": on, "paths": ["a.txt"], "us": us}}) + "\n")
        rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        got = {c["card"]: (c["step"], (c["waitsOn"] or {}).get("card")) for c in json.loads(out)["belt"] if c["card"] in live}
        self.assertEqual(got, {OLD: ("landing", None), NEW: ("waiting", OLD)}, out[:800])
        # Bug caught: the track read the raw live record, so OLD's track still said it waited on a card at its claim
        # while its row waited on none. Its track names the wait only where the row does.
        claim = "waiting on a card that changes the same files"
        said = {c["card"]: claim in json.dumps(c["track"]) for c in json.loads(out)["belt"] if c["card"] in live}
        self.assertEqual(said, {OLD: False, NEW: True}, out[:800])


if __name__ == "__main__":
    unittest.main()

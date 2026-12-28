# SPDX-License-Identifier: Apache-2.0
"""A belt card's live action (liveof(), pylib/snapshot/snapbelt.py), as the Board shows it ("now: ..."): of two cards
whose live records wait on each other, the stale one's action, which names that wait, does not show. A whole snapshot,
assembled from a state folder and a cards folder (asmfix.py). Run by conveyor/unit/unit.sh when a module named below
changes, or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_staleaction.py."""
# unit: conveyor/pylib/snapshot/snapbelt.py
# unit: conveyor/pylib/snapshot/rowsio.py
# unit: conveyor/pylib/watch.py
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


class StaleAction(unittest.TestCase):
    def setUp(self):
        asm.putback(self)
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d, True)
        self.st, self.args = asm.fixture(d)
        self.cards = os.path.join(d, "cards")

    def test_live_overlay_preserves_the_action_clock_across_output(self):
        # Later output used to leave the reader only the step clock and the last output time.
        watch = importlib.import_module("pylib.watch")
        stream = watch.Stream(self.st, self.cards, os.path.dirname(self.st))
        self.addCleanup(shutil.rmtree, stream.github, True)
        stream.belt = {OLD: {"card": OLD, "step": "fix", "done": {"step": "fix"}}}
        start = "2026-11-10T03:44:10Z"
        asm.write(os.path.join(self.cards, OLD + ".live"), json.dumps({
            "step": "fix", "at": "2026-11-10T03:41:10Z", "action": "writing",
            "actionAt": start, "last": "2026-11-10T03:46:10Z"}))
        live = stream.live_cards()[OLD]["live"]
        self.assertEqual((live["step"], live["actionAt"]), ("fix", start))

    def test_review_drops_the_fix_even_when_it_was_waiting_for_a_cli(self):
        # The review start reaches the record before the next writer replaces the fix's live file.
        lines = [line(OLD, 7, "picked", "03:00:00", title="seven"), line(OLD, 7, "start", "03:30:00", of="fix"),
                 line(OLD, 7, "fix", "03:31:00"), line(OLD, 7, "start", "03:32:00", of="review")]
        asm.write(os.path.join(self.st, "cards.jsonl"), "".join(x + "\n" for x in asm.CARDS + lines))
        asm.write(os.path.join(self.cards, OLD + ".live"), json.dumps({
            "step": "fix", "cli": "codex", "at": "2026-11-10T03:30:00Z", "action": "waiting for codex"}))
        rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        card = next(c for c in json.loads(out)["belt"] if c["card"] == OLD)
        self.assertEqual((card["step"], card["live"]), ("review", None))

    def test_a_stale_wait_gives_no_action(self):
        """Bug caught: OLD chose its wait on NEW before NEW chose to wait on OLD (waits.us, claim() in lib/claim.sh),
        so OLD's row waits on none and is landing, but its live action still said it waits on NEW, and the Board
        showed that as what OLD does now. OLD's action is none; NEW's, a wait that holds, stays."""
        asm.write(os.path.join(self.st, "cards.jsonl"), "".join(x + "\n" for x in asm.CARDS + LINES))
        t = "2026-11-10T03:44:10Z"
        live = {OLD: (1762746250100000, NEW), NEW: (1762746250500000, OLD)}
        for c, (us, on) in live.items():
            asm.write(os.path.join(self.cards, c + ".live"), json.dumps({
                "step": "land", "at": t, "last": t, "turns": 0, "waits": {"on": on, "paths": ["a.txt"], "us": us},
                "action": f"waiting on card {on}, which changes the same files: a.txt"}) + "\n")
        rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        got = {c["card"]: (c["step"], (c["live"] or {}).get("action")) for c in json.loads(out)["belt"] if c["card"] in live}
        self.assertEqual(got, {OLD: ("landing", None),
                               NEW: ("waiting", f"waiting on card {OLD}, which changes the same files: a.txt")}, out[:800])


if __name__ == "__main__":
    unittest.main()

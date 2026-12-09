# SPDX-License-Identifier: Apache-2.0
"""The push block's line while its fix card is queued and the loop runs but picks no card: `conveyor.sh foreman
status` (watch_jq's PROBLEMS, through watch_conveyor.status_needs()) and the snapshot's Needs you item (pushwhy(),
pylib/snapshot/snapneeds.py) say "resume the loop" only for a pause or a stop. Bug it catches: both said it for each
state that is not running, also the disk floor (state(), lib/control.sh), where `control resume` leaves the loop
picking nothing. Run by conveyor/unit/unit.sh when a module named below changes: PYTHONPATH=conveyor python3 -S -m
unittest."""
# unit: conveyor/pylib/foreman/watch_jq.py
# unit: conveyor/pylib/snapshot/snapneeds.py
import contextlib
import io
import json
import os
import shutil
import tempfile
import unittest

from pylib.foreman import common, watch_conveyor, watch_jq
from pylib.foreman import watch_record as R
from pylib.snapshot import snapneeds

CODE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))))
NOW = 1796338200  # 2026-12-03T22:50:00Z
DISK = "paused: free disk 1 GB under the 3 GB floor"
FIX = {"card": None, "state": "queued", "needsYou": True}


def health(state):
    return {"loop": True, "gh": True, "time": "2026-12-03T22:48:00Z", "pushFailingSince": "2026-12-03T22:00:00Z", "state": state,
            "blocked": [], "waiting": [], "stuck": [], "pushError": {"kind": "check", "check": "hook", "sha": "abc", "issue": 5, "fix": FIX}}


class PushBlockResume(unittest.TestCase):
    def setUp(self):
        self.t = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.t, True)
        for m, k in ((common, "FD"), (R, "KINDS"), (R, "PROBLEMS"), (R, "SEEN")):
            self.addCleanup(setattr, m, k, getattr(m, k))
        # What watch_conveyor.setup() sets at the watcher's start, the Foreman folder an empty one.
        common.FD, R.SEEN = self.t, self.t + "/conveyor-reported.txt"
        R.KINDS, R.PROBLEMS = CODE + "/../.claude/scripts/dashboard_needs.json", watch_jq.problems()

    def status(self, state):
        s = json.dumps({"snapshotAt": "2026-12-03T22:48:00Z", "health": health(state), "belt": [], "queue": {}})
        with contextlib.redirect_stdout(io.StringIO()) as o:
            watch_conveyor.status_needs("acme", s, NOW)
        return [x for x in o.getvalue().splitlines() if "push blocked" in x]

    def test_disk_floor_asks_no_resume(self):
        # The disk floor: the line names the state, and no resume.
        for line in (self.status(DISK), [snapneeds.pushwhy(health(DISK), True, FIX, {})]):
            self.assertEqual(len(line), 1, line)
            self.assertIn(f"the loop is {DISK}, so it picks no card", line[0])
            self.assertNotIn("resume", line[0])
        # A pause of the owner's still asks for the resume that ends it.
        for line in (self.status("paused"), [snapneeds.pushwhy(health("paused"), True, FIX, {})]):
            self.assertIn("the loop is paused, so it picks no card: resume the loop", line[0])


if __name__ == "__main__":
    unittest.main()

# SPDX-License-Identifier: Apache-2.0
"""The push block's reason when the running loop is limited by `--only` and paused: Needs you (pushwhy(),
pylib/snapshot/snapneeds.py) and the Foreman's wake (PROBLEMS, pylib/foreman/watch_jq.py). Bug it catches: both
told the owner to resume the loop, but a resume keeps --only set, so pick() (lib/pick.sh) still picks no fix card.
Run by conveyor/unit/unit.sh when a module named below changes, or from the repository's root:
python3 -S -m unittest conveyor/pylib/tests/test_snapshot_pushonly.py."""
# unit: conveyor/pylib/snapshot/snapneeds.py
# unit: conveyor/pylib/foreman/watch_jq.py
import importlib
import json
import os
import sys
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
needs = importlib.import_module("pylib.snapshot.snapneeds")
watch_jq = importlib.import_module("pylib.foreman.watch_jq")
watch_record = importlib.import_module("pylib.foreman.watch_record")
KINDS = os.path.join(os.path.dirname(CONVEYOR), ".claude", "scripts", "dashboard_needs.json")

ONLY = "the loop runs only the issues given to --only, so it picks no fix card: stop it and start the loop without --only"
NOW = "2026-12-09T10:00:00Z"
# The fix card queued under a loop of --only (health(), lib/views.sh: needsYou and only true).
FIX = {"card": None, "state": "queued", "needsYou": True, "only": True}


def health(state):
    return {"loop": True, "gh": True, "state": state, "time": NOW, "pushFailingSince": NOW, "blocked": [], "waiting": [],
            "stuck": [], "unpushed": [], "pushError": {"kind": "check", "check": "lint", "sha": "abc1234", "issue": 5, "fix": FIX}}


class PausedOnly(unittest.TestCase):
    def test_needs_you_says_drop_only_not_resume(self):
        for st in ("running", "paused"):
            t = needs.pushwhy(health(st), True, FIX, {})
            self.assertIn(ONLY, t, st)
            self.assertNotIn("resume the loop", t, st)

    def test_foreman_wake_says_drop_only_not_resume(self):
        old = watch_record.PROBLEMS
        watch_record.PROBLEMS = watch_jq.problems()
        try:
            rc, rows = watch_record.problems(json.dumps({"health": health("paused")}), "--argjson", "push", "600", "--argjson", "now", "1796810400",
                                             "--argjson", "poll", "60", "--argjson", "await", "[]", "--argjson", "kept", "[]",
                                             "--argjson", "owed", "[]", "--argjson", "hist", "[null]", "--slurpfile", "kinds", KINDS)
        finally:
            watch_record.PROBLEMS = old
        self.assertEqual(rc, 0, rows)
        push = [x for x in rows if x.startswith("push:")]
        self.assertEqual(len(push), 1, rows)
        self.assertIn(ONLY, push[0])
        self.assertNotIn("resume the loop", push[0])


if __name__ == "__main__":
    unittest.main()

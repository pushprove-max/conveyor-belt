# SPDX-License-Identifier: Apache-2.0
"""The Foreman's Conveyor watcher (pylib/foreman/watch_record.py, watch_jq.py PROBLEMS, common_wake.py recheck()),
called directly at each point where a wake was made again or named a card falsely: a still-blocked reminder written
twice to conveyor-reported.txt, a cancelled wait that still woke for a landing already held, a GitHub alert sent
again in one outage, and a stuck line kept from an old snapshot. Run by conveyor/unit/unit.sh when one of those
files changes: PYTHONPATH=conveyor python3 -S -m unittest, or alone: python3
conveyor/pylib/tests/foreman/test_watch_heals.py."""
# unit: conveyor/pylib/foreman/watch_record.py
# unit: conveyor/pylib/foreman/watch_jq.py
# unit: conveyor/pylib/foreman/common_wake.py
import calendar
import importlib
import json
import os
import shutil
import sys
import tempfile
import unittest
from unittest import mock

CODE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))))
# Run alone (`python3 <file>`, .conveyor/test-file.sh) the file has no PYTHONPATH: put conveyor/ on the path itself.
if CODE not in sys.path:
    sys.path.insert(0, CODE)
common = importlib.import_module("pylib.foreman.common")
common_wake = importlib.import_module("pylib.foreman.common_wake")
watch_jq = importlib.import_module("pylib.foreman.watch_jq")
R = importlib.import_module("pylib.foreman.watch_record")
KINDS = f"{CODE}/../.claude/scripts/dashboard_needs.json"
T = "2026-12-03T08:00:00Z"
NOW = calendar.timegm((2026, 12, 3, 10, 0, 0))


class Watcher(unittest.TestCase):
    """The watcher's globals for the record acme, in a folder of the test's own; each given back at its end."""

    def setUp(self):
        self.t = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.t, True)
        for m, k in ((common, "FD"), (R, "SEEN"), (R, "KINDS"), (R, "PROBLEMS"), (R, "RECS"), (R, "GAP")):
            self.addCleanup(setattr, m, k, getattr(m, k))
        common.FD, R.SEEN, R.RECS, R.GAP = self.t, self.t + "/conveyor-reported.txt", [("acme", self.t)], R.POLL
        R.KINDS, R.PROBLEMS = KINDS, watch_jq.problems()

    def record(self, now=NOW):
        return R.Record("acme", self.t, now, "[]")


class StillBlockedOnHealth(Watcher):
    # Bug it catches: a poll read from health (the snapshot timed out) after a card's 30-minute reminder kept the
    # reminder's reported key and made it again in stillblocked(), so the poll wrote it twice to conveyor-reported.txt.
    def test_reminder_key_once(self):
        key = f"stillblocked:c1:{T}:0"
        with open(R.SEEN, "w", encoding="utf-8") as fh:
            fh.write(f"acme/blocked:c1\nacme/{key}\n")
        r = self.record()
        with open(r.blockf, "w", encoding="utf-8") as fh:
            fh.write(f"c1\t{T}\t{NOW - 1900}\n")
        r.used, r.hcur = "health", [f"blocked:c1\tblocked\t#7\t#7 is blocked since {T}: its review failed"]
        with mock.patch.object(R.Record, "asked", return_value=set()):
            r.notread()
        self.assertEqual([R.f(x, 0) for x in r.cur].count(key), 1, f"the reminder's key, in the rows the poll writes: {r.cur}")


class CancelledHeldLanding(Watcher):
    # Bug it catches: a landing held in conveyor-held.txt (landed:1:1) was made again from the kept row after the
    # Foreman appended "-1" (await_of() then gives no [1, 1]), so the next wake still named #1.
    def rows(self, awaited):
        kept = [{"key": "landed:1:1", "issues": "#1", "text": "#1 landed as abc123: your step is due"}]
        snap = json.dumps({"belt": [], "queue": {"next": []}, "recordsNewer": False, "controlNewer": False,
                           "health": {"loop": True, "gh": True, "blocked": [], "waiting": [], "stuck": [], "unpushed": [],
                                      "time": T, "pushFailingSince": None}})
        rc, out = R.problems(snap, "--argjson", "push", "600", "--argjson", "now", str(NOW), "--argjson", "poll", "60",
                             "--argjson", "await", awaited, "--argjson", "kept", json.dumps(kept), "--argjson", "owed", "[]",
                             "--argjson", "hist", "[null]", "--slurpfile", "kinds", KINDS)
        self.assertEqual(rc, 0, out)
        return [R.f(x, 0) for x in out if x]

    def test_cancelled_wait_drops_the_kept_landing(self):
        self.assertIn("landed:1:1", self.rows("[[1,1]]"), "a kept landing still awaited is made again")
        self.assertNotIn("landed:1:1", self.rows("[]"), "a kept landing whose wait the Foreman ended")


class GitHubAlertOnce(Watcher):
    # Bug it catches: the third bad poll (the alert) did not save its time, so a bad poll over 3 polls after the
    # second one began the count again, the key left the rows and its reported key went: the same outage alerted again.
    def test_outage_keeps_the_key(self):
        path = self.t + "/conveyor-ghout-acme.txt"
        row = "gh\tgh signed out\t\tgh is signed out"
        kept = []
        for now in (NOW, NOW + 60, NOW + 120, NOW + 300):
            r = self.record(now)
            r.cur = [row]
            r.thirdpoll("gh", path, "")
            kept.append(r.cur == [row])
        self.assertEqual(kept, [False, False, True, True], "polls 1 to 4 of one outage: the key in the rows")


# A snapshot's stuck entries: a build with no output and its process alive, and one whose process is gone.
SILENT = {"card": "c1", "issue": 7, "step": "build", "since": T, "late": True, "outputAt": None, "process": "idle"}
GONE = {"card": "c2", "issue": 8, "step": "build", "since": T, "late": True, "outputAt": None, "process": "gone"}


class StuckRecheck(Watcher):
    def stuck(self, snap_stuck, health):
        rec = json.dumps({"recordsNewer": False, "health": {"blocked": [], "stuck": snap_stuck}})
        with mock.patch.object(common_wake, "ask", return_value=health):
            out = common_wake.recheck("acme", self.t, rec, self.t + "/err")
        return json.loads(out)["health"]["stuck"]

    # Bug it catches: health, read now, lists the card at the same step as restarted for a stall ("ended and retried"),
    # but the status kept the snapshot's older no-output reason, as the recheck matched by card alone.
    def test_health_reason_replaces_the_old_one(self):
        now = dict(SILENT, since="2026-12-03T09:00:00Z", did="ended and retried")
        del now["process"], now["outputAt"]
        self.assertEqual(self.stuck([SILENT], (0, json.dumps({"stuck": [now]}))), [now])

    # Bug it catches (#1784's D1): with health not read (it timed out) and no card record newer, a build whose live
    # output came after the snapshot was still named stuck from it; one whose process is gone writes nothing, and stays.
    def test_health_unread_keeps_no_live_process(self):
        self.assertEqual(self.stuck([SILENT, GONE], (124, "")), [GONE])


if __name__ == "__main__":
    unittest.main()

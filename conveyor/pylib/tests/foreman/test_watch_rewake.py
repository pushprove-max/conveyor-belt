# SPDX-License-Identifier: Apache-2.0
"""The Foreman's Conveyor watcher (pylib/foreman/watch_record.py thirdpoll(), watch_conveyor.py holdlandings(),
common_wake.py recheck()), called directly where a fix of test_watch_heals.py left a wake that came again or a card
named falsely: a GitHub alert sent again after polls that did not read, a cancelled held landing kept in
conveyor-held.txt, and stuck cards with no live process dropped when health does not read. Run by
conveyor/unit/unit.sh when one of those files changes: PYTHONPATH=conveyor python3 -S -m unittest, or alone: python3
conveyor/pylib/tests/foreman/test_watch_rewake.py."""
# unit: conveyor/pylib/foreman/watch_record.py
# unit: conveyor/pylib/foreman/watch_conveyor.py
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
R = importlib.import_module("pylib.foreman.watch_record")
W = importlib.import_module("pylib.foreman.watch_conveyor")
T = "2026-12-03T08:00:00Z"
NOW = calendar.timegm((2026, 12, 3, 10, 0, 0))


class Watcher(unittest.TestCase):
    """The watcher's globals for the record acme, in a folder of the test's own; each given back at its end."""

    def setUp(self):
        self.t = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.t, True)
        for m, k in ((common, "FD"), (R, "SEEN"), (R, "HELDF"), (R, "GAP")):
            self.addCleanup(setattr, m, k, getattr(m, k))
        common.FD, R.SEEN, R.HELDF, R.GAP = self.t, self.t + "/conveyor-reported.txt", self.t + "/conveyor-held.txt", R.POLL

    def put(self, name, text):
        with open(f"{self.t}/{name}", "w", encoding="utf-8") as fh:
            fh.write(text)


class GitHubAlertAfterUnreadPolls(Watcher):
    # Bug it catches: after the alert, polls whose snapshot timed out kept the reported key but did not time the file,
    # so the next good read, over 3 polls on and still in the outage, counted from 1, dropped the key and alerted again.
    def test_reported_key_outlasts_unread_polls(self):
        self.put("conveyor-ghout-acme.txt", f"3 {NOW} \n")
        self.put("conveyor-reported.txt", "acme/gh\n")
        row = "gh\tgh signed out\t\tgh is signed out"
        r = R.Record("acme", self.t, NOW + 600, "[]")
        r.cur = [row]
        r.thirdpoll("gh", self.t + "/conveyor-ghout-acme.txt", "")
        self.assertEqual(r.cur, [row], "a reported outage key read again after unread polls")


class CancelledHeldFile(Watcher):
    # Bug it catches: the cancelled landing's row in conveyor-held.txt, with no row made for it, was kept as one of a
    # record that did not read and written back after the next landing went, so the file held it on each later poll.
    def test_cancelled_wait_leaves_the_held_file(self):
        held = "acme\tlanded:1:1\theld landing\t#1\t#1 landed as abc123: your step is due"
        self.put("conveyor-held.txt", f"42\n{held}\n")
        for wait, want in (("1\n2\n", [held]), ("1\n2\n-1\n", [])):
            self.put("await-acme.txt", wait)
            p = W.Poll(NOW)
            p.cur = ["acme\tlanded:2:1\tlanded\t#2\t#2 landed as def456: your step is due"]
            p.holdlandings()
            self.assertEqual(p.hnew[1:], want, f"conveyor-held.txt next, with await-acme.txt {wait!r}")


class LastBlockedBeforeReidle(Watcher):
    # Bug it catches: in a two-project group the last record read (beta) never woke early, so its newly blocked card
    # waited for reidle()'s snapshot ask of the idle record alpha, which can hang until the ask's limit, before it
    # went in pending.
    def test_blocked_wake_goes_before_the_idle_reread(self):
        self.addCleanup(setattr, R, "RECS", R.RECS)
        R.RECS = [("alpha", self.t), ("beta", self.t)]
        rows = {"alpha": ["alpha\tidle\tidle\t\talpha is idle"], "beta": ["beta\tblocked:c1\tblocked\t#7\t#7 is blocked"]}
        seen = []

        def put(text):
            seen.append(("put", text.split("\n")[0]))
            return True

        def ask(repo, *a, **k):
            seen.append(("ask", repo))
            return 124, ""
        with mock.patch.object(R.Record, "rows", lambda r: rows[r.repo]), mock.patch.object(R, "ask", side_effect=ask), \
                mock.patch.object(common, "pending_put", side_effect=put), mock.patch.object(W, "ended", return_value=False):
            self.assertEqual(W.Poll(NOW).run(), 0)
        self.assertEqual(seen[:2], [("put", "Conveyor: beta: blocked: #7"), ("ask", "alpha")], "the poll's wakes and asks in order")


class StuckHealthUnread(Watcher):
    # Bug it catches: with health not read, the stuck list kept only entries naming a gone or stopped process or a long
    # wait, so a test step whose process is gone (health names no process for a step that is not a session), an overdue
    # test case and a wait on a gone card were dropped, though no output clears them. A silent build still running goes.
    def test_unread_health_keeps_what_no_output_clears(self):
        silent = {"card": "c1", "issue": 7, "step": "build", "since": T, "late": True, "outputAt": None, "process": "idle"}
        kept = [{"card": "c3", "issue": 9, "step": "test", "since": T, "late": True},
                {"card": "c4", "issue": 10, "step": "test", "since": T, "late": True, "cases": ["t_x"], "alive": {"pid": 5}},
                {"card": "c5", "issue": 11, "step": "waiting", "since": T, "waitsOn": {"card": "c9", "state": "gone"}}]
        rec = json.dumps({"recordsNewer": False, "health": {"blocked": [], "stuck": [silent, *kept]}})
        with mock.patch.object(common_wake, "ask", return_value=(124, "")):
            out = common_wake.recheck("acme", self.t, rec, self.t + "/err")
        self.assertEqual(json.loads(out)["health"]["stuck"], kept)


if __name__ == "__main__":
    unittest.main()

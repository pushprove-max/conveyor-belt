# SPDX-License-Identifier: Apache-2.0
"""The Foreman's Conveyor watcher (pylib/foreman/watch_conveyor.py Poll, watch_record.py Record.ok()), called directly
where a poll's wake left out a reminder or its reported keys grew: the last record's early block wake with no "not
yet reported" line, and a kept owed-check key added again on each history timeout. Run by conveyor/unit/unit.sh when
one of those files changes: PYTHONPATH=conveyor python3 -S -m unittest, or alone: python3
conveyor/pylib/tests/foreman/test_watch_wakes.py."""
# unit: conveyor/pylib/foreman/watch_record.py
# unit: conveyor/pylib/foreman/watch_conveyor.py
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
NOW = calendar.timegm((2026, 12, 3, 10, 0, 0))


class Watcher(unittest.TestCase):
    """The watcher's globals in a folder of the test's own; each given back at its end."""

    def setUp(self):
        self.t = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.t, True)
        for m, k in ((common, "FD"), (common, "PENDING"), (R, "SEEN"), (R, "HELDF"), (R, "RECS")):
            self.addCleanup(setattr, m, k, getattr(m, k))
        common.FD, common.PENDING = self.t, self.t + "/pending"
        R.SEEN, R.HELDF = self.t + "/conveyor-reported.txt", self.t + "/conveyor-held.txt"
        os.makedirs(common.PENDING)

    def put(self, name, text):
        with open(f"{self.t}/{name}", "w", encoding="utf-8") as fh:
            fh.write(text)


class LastBlockedReminds(Watcher):
    # Bug it catches: the last record's new block woke at once, in place of the poll's own end wake, with no
    # "not yet reported" line for alpha's block whose wake still waits in pending, so the Foreman lost that reminder.
    # alpha's idle row makes run() read alpha again after beta, so beta's block wakes early, in putnow()'s wake.
    def test_last_block_wake_names_the_unreported_block(self):
        R.RECS = [("alpha", self.t), ("beta", self.t)]
        old = "#5 is blocked since 2026-12-03T08:00:00Z: tests failed"
        self.put("pending/1.wake", f"alpha: {old}\n")
        self.put("conveyor-reported.txt", "alpha/blocked:c5\n")
        rows = {"alpha": [f"alpha\tblocked:c5\tblocked\t#5\t{old}", "alpha\tidle\tidle\t\talpha is idle"],
                "beta": ["beta\tblocked:c1\tblocked\t#7\t#7 is blocked"]}
        puts = []
        with mock.patch.object(R.Record, "rows", lambda r: rows[r.repo]), mock.patch.object(W, "ended", return_value=False), \
                mock.patch.object(R, "ask", return_value=(1, "")), \
                mock.patch.object(common, "pending_put", side_effect=lambda t: puts.append(t) or True):
            self.assertEqual(W.Poll(NOW).run(), 0)
        self.assertEqual(len(puts), 1, puts)
        self.assertIn("beta: #7 is blocked", puts[0])
        self.assertIn("alpha: not yet reported: blocked #5 (card c5)\n", puts[0])

    def test_last_block_wakes_before_an_earlier_records_stuck_reread(self):
        # Bug it catches (review): with a new stuck row of alpha and no idle row, beta's new block waited for
        # restuck()'s health read of alpha, which can take minutes (its timeout), in place of waking before it.
        R.RECS = [("alpha", self.t), ("beta", self.t)]
        rows = {"alpha": ["alpha\tstuck:c2:build\tstuck\t#2\t#2 is stuck at build"],
                "beta": ["beta\tblocked:c1\tblocked\t#7\t#7 is blocked"]}
        puts, at = [], []

        def rows_of(r):
            r.rec = json.dumps({"health": {"stuck": [{"card": "c2"}]}})
            return rows[r.repo]
        with mock.patch.object(R.Record, "rows", rows_of), mock.patch.object(W, "ended", return_value=False), \
                mock.patch.object(common_wake, "recheck", side_effect=lambda *a: at.append(list(puts)) or "{}"), \
                mock.patch.object(common, "pending_put", side_effect=lambda t: puts.append(t) or True):
            self.assertEqual(W.Poll(NOW).run(), 0)
        self.assertEqual(len(at), 1, "restuck() did not ask alpha's health again")
        self.assertTrue(any("beta: #7 is blocked" in x for x in at[0]), f"beta's block was not put before the read: {at[0]}")

    def test_last_block_shares_the_wake_of_the_polls_other_rows_with_no_idle_reread(self):
        # Bug it catches (self-heals list): with no idle record read again after it, the last record's new block still
        # woke at once, and its owed check, new in the same poll, went in a second wake.
        R.RECS = [("alpha", self.t), ("beta", self.t)]
        rows = {"alpha": [], "beta": ["beta\tblocked:c1\tblocked\t#7\t#7 is blocked", "beta\towed:7:1\tcheck owed\t#7\ta check is owed for #7"]}
        puts = []
        with mock.patch.object(R.Record, "rows", lambda r: rows[r.repo]), mock.patch.object(W, "ended", return_value=False), \
                mock.patch.object(common, "pending_put", side_effect=lambda t: puts.append(t) or True):
            self.assertEqual(W.Poll(NOW).run(), 0)
        self.assertEqual(puts, [W.wake(rows["beta"])], "the block and the owed check went in two wakes")


class SessionEnded(Watcher):
    # Bug it catches: a poll that checked the session's process (ended()) after it put its wake left that wake in
    # pending, with poll's 2 and nothing marked reported; no session would relay it. With the process gone the poll puts
    # no wake: pending holds none, and conveyor-reported.txt holds no key of the block.
    def test_ended_session_puts_no_wake(self):
        R.RECS = [("beta", self.t)]
        rows = {"beta": ["beta\tblocked:c1\tblocked\t#7\t#7 is blocked"]}
        with mock.patch.object(R.Record, "rows", lambda r: rows[r.repo]), mock.patch.object(W, "ended", return_value=True):
            self.assertEqual(W.Poll(NOW).run(), 2)
        self.assertEqual([x for x in os.listdir(common.PENDING) if x.endswith(".wake")], [])
        self.assertNotIn("beta/blocked:c1", common_wake.lines_of(R.SEEN))


class OwedKeyOnce(Watcher):
    # Bug it catches: with the history not read, each reported owed-check key was added to the rows again, also when
    # the snapshot made its row and when conveyor-reported.txt held it twice, so each poll wrote it once more.
    def test_history_timeout_adds_each_owed_key_once(self):
        R.RECS = [("acme", self.t)]
        self.put("conveyor-reported.txt", "acme/owed:5:1\nacme/owed:6:2\nacme/owed:6:2\n")
        r = R.Record("acme", self.t, NOW, "[]")
        r.rec, r.histread = json.dumps({"belt": [], "open": {"held": []}, "health": {"before": []}}), False
        r.cur = ["owed:5:1\tcheck owed\t#5\ta check is owed for #5: x"]
        with mock.patch.object(R, "ask", return_value=(124, "")), mock.patch.object(R.Record, "asked", return_value=set()):
            r.ok()
        self.assertEqual(sorted(R.f(x, 0) for x in r.cur if R.f(x, 0).startswith("owed:")), ["owed:5:1", "owed:6:2"], r.cur)


if __name__ == "__main__":
    unittest.main()

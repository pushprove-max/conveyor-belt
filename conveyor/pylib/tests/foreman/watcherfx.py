# SPDX-License-Identifier: Apache-2.0
"""The fixture the tests of the Foreman's Conveyor watcher share (test_watch_heals.py, test_watch_rewake.py): the
watcher's globals for the record acme, in a folder of the test's own, each given back at its end."""
import calendar
import importlib
import os
import shutil
import tempfile
import unittest

CODE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))))
common = importlib.import_module("pylib.foreman.common")
watch_jq = importlib.import_module("pylib.foreman.watch_jq")
R = importlib.import_module("pylib.foreman.watch_record")
KINDS = f"{CODE}/../.claude/scripts/dashboard_needs.json"
T = "2026-12-03T08:00:00Z"
NOW = calendar.timegm((2026, 12, 3, 10, 0, 0))


class Watcher(unittest.TestCase):
    """The watcher's globals for the record acme, in a folder of the test's own (self.t); each given back at its end.
    R.RECS is saved and given back too, for a case that sets it."""

    def setUp(self):
        self.t = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.t, True)
        for m, k in ((common, "FD"), (R, "SEEN"), (R, "HELDF"), (R, "KINDS"), (R, "PROBLEMS"), (R, "RECS"), (R, "GAP")):
            self.addCleanup(setattr, m, k, getattr(m, k))
        common.FD, R.SEEN, R.HELDF, R.GAP = self.t, self.t + "/conveyor-reported.txt", self.t + "/conveyor-held.txt", R.POLL
        R.KINDS, R.PROBLEMS = KINDS, watch_jq.problems()

    def put(self, name, text):
        with open(f"{self.t}/{name}", "w", encoding="utf-8") as fh:
            fh.write(text)

    def record(self, now=NOW):
        return R.Record("acme", self.t, now, "[]")

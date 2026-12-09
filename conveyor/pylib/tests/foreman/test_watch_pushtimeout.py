# SPDX-License-Identifier: Apache-2.0
"""The Foreman's wake for a push whose pre-push hook ended at its own time budget (issue 3161): health's pushError of
kind timeout (pylib/snapshot/health.py pusherror(), the snapshot's port of health(), conveyor/lib/views.sh) and the
watcher's PROBLEMS (watch_jq.py). Run by conveyor/unit/unit.sh when a module named below changes:
PYTHONPATH=conveyor python3 -S -m unittest, or alone: python3 conveyor/pylib/tests/foreman/test_watch_pushtimeout.py."""
# unit: conveyor/pylib/foreman/watch_jq.py
# unit: conveyor/pylib/snapshot/health.py
import importlib
import json
import os
import sys
import unittest

CODE = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(__file__)))))
# Run alone (`python3 <file>`, .conveyor/test-file.sh) the file has no PYTHONPATH: put conveyor/ on the path itself.
if CODE not in sys.path:
    sys.path.insert(0, CODE)
health = importlib.import_module("pylib.snapshot.health")
watch_jq = importlib.import_module("pylib.foreman.watch_jq")
R = importlib.import_module("pylib.foreman.watch_record")
NOW = 1796338200  # 2026-12-03T22:50:00Z
SHA = "8d498751e476" + "0" * 28
# The end of the reason of a push that the hook's budget killed (pushone(), conveyor/lib/push.sh).
REASON = ('exit 1 (124 is the 900s timeout): push-checks: FAILED secret-scan\npush-checks: RED secret-scan\n'
          'push-checks: over budget: killed at 600s -- prune, do not raise (host {"host":"host1","load1":53.02,"at":"2026-12-03T22:40:00Z"})')
ARGS = ("--argjson", "push", "600", "--argjson", "now", str(NOW), "--argjson", "poll", "60", "--argjson", "await", "[]",
        "--argjson", "kept", "[]", "--argjson", "owed", "[]", "--argjson", "hist", "[null]",
        "--slurpfile", "kinds", CODE + "/../.claude/scripts/dashboard_needs.json")


def lines(n, kind="transport"):
    """A landing of SHA not pushed, then n failed pushes of it that timed out."""
    return [{"card": "c1", "issue": 1, "step": "landed", "time": "2026-12-03T22:00:00Z", "sha": SHA}] + [
        {"card": "c1", "issue": 1, "step": "push", "result": "fail", "time": f"2026-12-03T22:{10 + i:02d}:00Z", "sha": SHA,
         "reason": REASON, "kind": kind, "timedOut": True} for i in range(n)]


class PushTimeoutWake(unittest.TestCase):
    def setUp(self):
        self.addCleanup(setattr, R, "PROBLEMS", R.PROBLEMS)
        R.PROBLEMS = watch_jq.problems()

    def wake(self, n):
        """The push rows of the wake for the snapshot's health after n time-outs in a row."""
        e = health.pusherror(lines(n), [], {SHA}, [], {"loop": True, "state": "running", "ctl": {}, "only": False})
        h = {"loop": True, "gh": True, "time": "2026-12-03T22:48:00Z", "pushFailingSince": "2026-12-03T22:10:00Z", "state": "running",
             "blocked": [], "waiting": [], "stuck": [], "pushError": e}
        rc, rows = R.problems(json.dumps({"belt": [], "queue": {}, "health": h}), *ARGS)
        self.assertEqual(rc, 0, rows)
        return e, [r.split("\t") for r in rows if r.startswith("push")]

    def test_one_timeout_is_no_failed_check(self):
        # Bug it catches: the budget kill woke "push blocked: secret-scan failed ...; it will not pass on a retry",
        # naming a check that gave no result. Now: a time-out, with the kill time and the host load, asking nothing.
        e, rows = self.wake(1)
        self.assertEqual((e["kind"], e["check"], e["timeouts"], "fix" in e), ("timeout", None, 1, False), e)
        self.assertEqual(len(rows), 1, rows)
        self.assertEqual(rows[0][:2], [f"pushtimeout:{SHA}:2026-12-03T22:10:00Z", "push timed out"], rows)
        for want in ("push ran out of time", "at 600s", "host load 53.02", "nothing is asked of you"):
            self.assertIn(want, rows[0][3])
        for wrong in ("will not pass on a retry", "secret-scan", "too busy"):
            self.assertNotIn(wrong, rows[0][3])

    def test_third_timeout_in_a_row_wakes_too_busy_once(self):
        # Bug it catches: time-outs in a row on one commit never said the machine is too busy for the push checks, or
        # said it again at each one. The watcher reports a key once (conveyor-reported.txt): the third and the fourth
        # give the one key pushbusy:<sha>, the second does not say it.
        self.assertNotIn("too busy", self.wake(2)[1][0][3])
        keys = []
        for n in (3, 4):
            e, rows = self.wake(n)
            self.assertEqual(e["timeouts"], n, e)
            self.assertEqual(len(rows), 1, rows)
            self.assertIn(f"timed out {n} times in a row", rows[0][3])
            self.assertIn("the machine is too busy for the push checks", rows[0][3])
            keys.append(rows[0][0])
        self.assertEqual(keys, [f"pushbusy:{SHA}"] * 2, keys)


if __name__ == "__main__":
    unittest.main()

# SPDX-License-Identifier: Apache-2.0
"""dashboard_stream.py issuesNow and stale githubFix tests.

Moved from dashboard-stream-units.test.py to keep each test file under the 1000-line limit."""
import importlib.util
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("dashboard_stream", os.path.join(HERE, "..", "dashboard_stream.py"))
ds = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ds)


class IssuesNow(unittest.TestCase):
    def _feed(self):
        return ds.Feed("/nonexistent/stream.json", "/nonexistent", "/nonexistent/main", "host", "/nonexistent/main",
                       [("sample", "/nonexistent/main")], None)

    def test_issues_now_allowlist_and_refusal(self):
        # Bug it catches: malformed issuesNow lines (missing/extra keys, bool issue, bad areas/held/now/at) entering stream.json.
        row = {"issue": 42, "title": "Fix bug", "priority": "P1", "areas": ["area:board"], "held": True, "now": False}
        valid = {"type": "issuesNow", "at": "2026-12-22T03:05:00Z", "issues": [row]}
        self.assertEqual(ds.issues_now_of(valid), {"at": ds.at_of("2026-12-22T03:05:00Z"), "issues": [row]})
        self.assertEqual(ds.issues_now_of({"type": "issuesNow", "at": "2026-12-22T03:05:00Z", "issues": []})["issues"], [])
        for bad in (
            {"type": "issuesNow", "at": "not-a-date", "issues": []},
            {"type": "issuesNow", "at": "2026-12-22T03:05:00Z", "issues": "nope"},
            {"type": "issuesNow", "at": "2026-12-22T03:05:00Z", "issues": [{**row, "extra": 1}]},
            {"type": "issuesNow", "at": "2026-12-22T03:05:00Z", "issues": [{**row, "issue": True}]},
            {"type": "issuesNow", "at": "2026-12-22T03:05:00Z", "issues": [{**row, "issue": 0}]},
            {"type": "issuesNow", "at": "2026-12-22T03:05:00Z", "issues": [{**row, "areas": [1]}]},
            {"type": "issuesNow", "at": "2026-12-22T03:05:00Z", "issues": [{**row, "held": "yes"}]},
            {"type": "issuesNow", "at": "2026-12-22T03:05:00Z", "issues": [{**row, "now": 1}]},
        ):
            self.assertIs(ds.issues_now_of(bad), False, f"accepted malformed issuesNow: {bad}")
        f = self._feed()
        rec = f.recs[0]
        rec.update(up=True, snap={"snapshotAt": "2026-12-22T03:04:00Z"})
        self.assertTrue(f.take_issues_now(rec, {"type": "issuesNow", "at": "bad", "issues": []}, 1_700_000_000))
        self.assertIn("issuesNow line it cannot take", rec["failed"])

    def test_issues_now_snapshot_ordering_lag_and_stale_doc(self):
        # Bug it catches: a snapshot begun before or at issuesNow.at dropping rows, a later snapshot failing to clear
        # them, an empty revert line being dropped, or doc() exposing issuesNow when the stream is down/stale.
        f = self._feed()
        rec = f.recs[0]
        t0 = ds.at_of("2026-12-22T03:04:00Z")
        row = {"issue": 99, "title": "New task", "priority": "P1", "areas": ["area:ui"], "held": True, "now": False}
        f.take_snap(rec, {"type": "snapshot", "snap": {"snapshotAt": "2026-12-22T03:04:00Z"}}, t0 + 10)
        self.assertTrue(f.take_issues_now(rec, {"type": "issuesNow", "at": "2026-12-22T03:05:00Z", "issues": [row]}, t0 + 61))
        self.assertEqual(rec["issuesNow"], {"at": "2026-12-22T03:05:00Z", "issues": [row]})
        self.assertEqual(f.doc()["records"][0]["issuesNow"], rec["issuesNow"])

        # Lag keeps issuesNow.
        f.take_lag(rec, {"type": "snapshot", "lag": 12}, t0 + 70)
        self.assertEqual(rec["issuesNow"], {"at": "2026-12-22T03:05:00Z", "issues": [row]})

        # Snapshot begun before (and at the same second as) issuesNow.at keeps it.
        f.take_snap(rec, {"type": "snapshot", "snap": {"snapshotAt": "2026-12-22T03:04:30Z"}}, t0 + 80)
        self.assertEqual(rec["issuesNow"], {"at": "2026-12-22T03:05:00Z", "issues": [row]})
        f.take_same(rec, {"type": "same", "snapshotAt": "2026-12-22T03:05:00Z"}, t0 + 85)
        self.assertEqual(rec["issuesNow"], {"at": "2026-12-22T03:05:00Z", "issues": [row]})

        # Stale/down record hides issuesNow in doc().
        rec["up"] = False
        self.assertIsNone(f.doc()["records"][0]["issuesNow"])
        rec["up"] = True

        # Empty revert line is preserved with its timestamp so clients clear older rows.
        self.assertTrue(f.take_issues_now(rec, {"type": "issuesNow", "at": "2026-12-22T03:05:10Z", "issues": []}, t0 + 90))
        self.assertEqual(rec["issuesNow"], {"at": "2026-12-22T03:05:10Z", "issues": []})

        # Snapshot begun strictly after issuesNow.at replaces it.
        f.take_snap(rec, {"type": "snapshot", "snap": {"snapshotAt": "2026-12-22T03:05:11Z"}}, t0 + 100)
        self.assertIsNone(rec["issuesNow"])

    def test_merged_clears_stale_github_fix_on_step_or_attempt_change(self):
        # Bug it catches (#4893): dashboard_stream_belt.merge() left stale githubFix banners after a card moved
        # off fix (e.g. to review) or started a new fix attempt (same step, new stepAt).
        fix_info = {"workflow": "ci.yml", "job": "linux", "jobStep": "test", "fixRound": 1, "fixRounds": 3, "url": "https://github.com/o/r/actions/runs/1"}
        base = {"belt": [{"card": "c1", "step": "fix", "stepAt": "2026-12-22T03:00:00Z", "landed": False,
                          "githubFix": fix_info, "track": {"stage": "fix"}, "live": {"turns": 1}}]}

        same = ds.Feed.merged({"snap": base, "overlay": None, "keptAt": None, "loopNow": None,
                               "running": [{"card": "c1", "step": "fix", "stepAt": "2026-12-22T03:00:00Z"}]})
        self.assertEqual(same["belt"][0]["githubFix"], fix_info)

        moved_off = ds.Feed.merged({"snap": base, "overlay": None, "keptAt": None, "loopNow": None,
                                    "running": [{"card": "c1", "step": "review", "stepAt": "2026-12-22T03:01:00Z"}]})
        self.assertEqual(moved_off["belt"][0]["step"], "review")
        self.assertIsNone(moved_off["belt"][0]["githubFix"])

        new_attempt = ds.Feed.merged({"snap": base, "overlay": None, "keptAt": None, "loopNow": None,
                                      "running": [{"card": "c1", "step": "fix", "stepAt": "2026-12-22T03:02:00Z"}]})
        self.assertEqual(new_attempt["belt"][0]["step"], "fix")
        self.assertIsNone(new_attempt["belt"][0]["githubFix"])


if __name__ == "__main__":
    unittest.main()

# SPDX-License-Identifier: Apache-2.0
"""Unit tests for the github step in schema, rowsview, snapshot livefiles, track, and acts."""
import os
import tempfile
import unittest

from pylib import rowsview, schema
from pylib.snapshot import acts, livefiles, snapbelt, track


def _base_rec(card, issue, step, result="ok", time="2026-12-31T10:00:00Z", **extra):
    return {
        "card": card,
        "issue": issue,
        "step": step,
        "result": result,
        "sha": "",
        "reason": "",
        "repo": "r",
        "time": time,
        "tokens": {"claude": 0, "codex": 0},
        **extra,
    }


class CardChecksSnapshotTest(unittest.TestCase):
    def test_schema_accepts_github_step_and_fields(self):
        # Bug caught: schema rejected github step lines, start.of="github", or runId/url/commit/skippedBy fields.
        start = _base_rec("c1", 1, "start", of="github", reloadSec=0)
        passed = _base_rec("c1", 1, "github", "pass", runId="777", url="https://github.com/o/r/actions/runs/777",
                           commit="a" * 40, branch="conveyor/ci/c1")
        skipped = _base_rec("c1", 1, "github", "skipped", skippedBy="owner", reason="skipped by owner")
        self.assertTrue(schema.good(start))
        self.assertTrue(schema.good(passed))
        self.assertTrue(schema.good(skipped))
        # runId/commit/skippedBy are rejected on non-github steps.
        self.assertFalse(schema.good(_base_rec("c1", 1, "test", "pass", runId="777")))

    def test_offcaps_keeps_github_off_cap_with_idle(self):
        # Bug caught: snapshot offcaps() treated a waiting github card with .idle as holding a cap slot.
        with tempfile.TemporaryDirectory() as d:
            with open(os.path.join(d, "c1.nocap"), "w") as f:
                f.write("github\n")
            open(os.path.join(d, "c1.idle"), "w").close()
            with open(os.path.join(d, "c2.nocap"), "w") as f:
                f.write("land\n")
            open(os.path.join(d, "c2.idle"), "w").close()
            got = livefiles.offcaps(d, 1)
            self.assertEqual(got, {"c1": True})

    def test_offcaps_limits_parked_decisions_as_the_loop(self):
        # Bug caught: the Board left every parked card out of the cap, or none, while the loop leaves out max(4, 2 x cap).
        with tempfile.TemporaryDirectory() as d:
            for n in range(1, 8):
                with open(os.path.join(d, f"c{n}.nocap"), "w") as f:
                    f.write("decision\n")
                open(os.path.join(d, f"c{n}.idle"), "w").close()
            self.assertEqual([len(livefiles.offcaps(d, cap)) for cap in (1, 2, 3)], [4, 4, 6])

    def test_rowsview_and_track_github_step(self):
        # Bug caught: rowsview/track crashed or mislabelled cards in or after step github.
        self.assertEqual(rowsview.START_STEP["github"], "github")
        self.assertEqual(rowsview.STAGES["github"], 4)
        self.assertEqual(track.lname(_base_rec("c1", 1, "github", "pass"), 1), "GitHub checks passed")
        self.assertEqual(track.lname(_base_rec("c1", 1, "github", "fail"), 1), "GitHub checks failed")
        self.assertEqual(track.lname(_base_rec("c1", 1, "github", "skipped"), 1), "GitHub checks skipped")
        self.assertEqual(track.lstate(_base_rec("c1", 1, "github", "fail")), "failed")
        self.assertEqual(track.lstate(_base_rec("c1", 1, "github", "skipped")), "skipped")
        self.assertEqual(track.labelof(track.Seventeen(), "github", None, False, 11, 3, None, False),
                         "waiting on GitHub checks")
        self.assertTrue(acts.shutends("c1", "github", [_base_rec("c1", 1, "picked"), _base_rec("c1", 1, "start", of="github")]))
        self.assertEqual(
            rowsview._at({"first": {}, "l": _base_rec("c1", 1, "github", "fail")}, {"max": 3}),
            "fix",
        )
        self.assertEqual(
            rowsview._at({"first": {}, "l": _base_rec("c1", 1, "github", "pass")}, {"max": 3}),
            "landing",
        )
        six = track.Six()
        six.line(_base_rec("c1", 1, "github", "fail"))
        self.assertEqual(six.s[3]["state"], "failed")
        six.line(_base_rec("c1", 1, "github", "skipped"))
        self.assertEqual(six.s[3]["state"], "done")
        sev = track.Seventeen()
        sev.line(_base_rec("c1", 1, "github", "fail"), {})
        self.assertEqual(sev.s[11]["state"], "failed")
        sev.line(_base_rec("c1", 1, "github", "pass"), {})
        self.assertEqual(sev.s[11]["state"], "done")

    def test_failed_run_fields_and_the_fix_they_name(self):
        # Bugs caught: schema refused the line of a failed run that names its job and round, so the record was lost, or
        # took those fields elsewhere; a card past its fix, or blocked, was still said to repair the run.
        said = {"workflow": "ci.yml", "job": "linux", "jobStep": "Build"}
        fail = _base_rec("c1", 1, "github", "fail", url="https://github.com/o/r/actions/runs/7", fixRound=1, fixRounds=3, **said)
        self.assertTrue(schema.good(fail))
        self.assertTrue(schema.good(_base_rec("c1", 1, "github", "fail", **said)))
        self.assertFalse(schema.good(_base_rec("c1", 1, "github", "fail", fixRound=1, **said)))
        self.assertFalse(schema.good(_base_rec("c1", 1, "github", "pass", **said)))
        log = [{"step": "github", "githubFix": {**said, "fixRound": 1, "fixRounds": 3, "url": "u"}}, {"step": "start", "of": "fix"}]
        self.assertEqual(snapbelt.githubfix("fix", log), {"githubFix": log[0]["githubFix"]})
        self.assertEqual(snapbelt.githubfix("review", log), {})
        self.assertEqual(snapbelt.githubfix("fix", [*log, {"step": "fix"}, {"step": "start", "of": "fix"}]), {})


if __name__ == "__main__":
    unittest.main()

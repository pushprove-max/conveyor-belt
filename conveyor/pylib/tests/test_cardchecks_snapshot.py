# SPDX-License-Identifier: Apache-2.0
"""Unit tests for the github step in schema, rowsview, snapshot livefiles, track, and acts."""
import json
import os
import tempfile
import unittest
from types import SimpleNamespace
from unittest import mock

from pylib import rowsview, schema
from pylib.snapshot import acts, livefiles, release, snapbelt, track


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

    def test_release_prep_filter_and_panels_forward_health_github_jobs(self):
        # Bugs caught:
        # - E1: assemble/snapmain published a second top-level githubJobs field bypassing githubjobs.py's write filter;
        #   panels must forward health.githubJobs only.
        # - E2: release.release() attached an old failed prep.json to a newer release without _prep_active_beside().
        # - E18: concurrent release/prep.json skipped live file progress reading from release/wt.
        import fcntl

        from pylib.snapshot import githubjobs, panels_views, snapmain
        with tempfile.TemporaryDirectory() as d:
            st = os.path.join(d, "state")
            cards = os.path.join(d, "cards")
            ghc = os.path.join(st, "github-checks")
            rel = os.path.join(cards, "release")
            wt_log = os.path.join(rel, "wt.testlog")
            os.makedirs(ghc)
            os.makedirs(wt_log)
            f = SimpleNamespace(st=st, cards=cards, main=d, o={"branch": "main"},
                              path=lambda _k: os.path.join(d, "fulltest.jsonl"))

            # E1: githubjobs.githubjobs() skips kind == "write"; release no longer exposes a second reader.
            with open(os.path.join(ghc, "deploy-job.json"), "w", encoding="utf-8") as fh:
                json.dump({"purpose": "deploy", "kind": "write", "state": "running"}, fh)
            with open(os.path.join(ghc, "card-job.json"), "w", encoding="utf-8") as fh:
                json.dump({"purpose": "card", "kind": "setup", "state": "running"}, fh)
            self.assertFalse(hasattr(release, "github_jobs"))
            self.assertFalse(hasattr(release, "card_github_jobs"))
            gj = githubjobs.githubjobs(f, [], 1700000000)
            self.assertEqual([j["id"] for j in gj["jobs"]], ["card"])
            self.assertIsNone(panels_views._github_jobs_of({"githubJobs": [{"kind": "write", "state": "running"}]}))
            self.assertEqual(panels_views._github_jobs_of({"health": {"githubJobs": gj}}), gj)
            self.assertFalse(hasattr(snapmain, "card_github_jobs"))

            # Concurrent prep.json ignores stale parent release/wt.testlog during startup (no suiteStarted),
            # then reads live files counts once suiteStarted is set.
            with open(os.path.join(rel, "run.json"), "w", encoding="utf-8") as fh:
                json.dump({"kind": "release", "step": "release", "version": "1.0.0", "state": "running", "ended": None}, fh)
            with open(os.path.join(rel, "prep.json"), "w", encoding="utf-8") as fh:
                json.dump({"kind": "release", "step": "release-prep", "version": "1.1.0", "state": "running",
                           "sha": "a" * 40, "ended": None}, fh)
            with open(os.path.join(wt_log, "run.log"), "w", encoding="utf-8") as fh:
                fh.write("TESTRUN files=4\n-- ok one.test.sh\n-- ok two.test.sh\n")
            with open(os.path.join(rel, "prep.lock"), "a", encoding="utf-8") as lk:
                fcntl.flock(lk, fcntl.LOCK_EX | fcntl.LOCK_NB)
                with mock.patch.object(release, "git", return_value="a" * 40):
                    starting_rel = release.release(f)
                self.assertEqual(starting_rel["prep"]["files"], {"done": 0, "of": None, "failed": []})
                with open(os.path.join(rel, "prep.json"), "w", encoding="utf-8") as fh:
                    json.dump({"kind": "release", "step": "release-prep", "version": "1.1.0", "state": "running",
                               "sha": "a" * 40, "suiteStarted": "2027-01-01T12:00:00Z", "ended": None}, fh)
                with mock.patch.object(release, "git", return_value="a" * 40):
                    got_rel = release.release(f)
            self.assertEqual(got_rel["prep"]["files"], {"done": 2, "of": 4, "failed": []})

            # E2: old failed release-prep is NOT attached to a newer release waiting for deployment.
            with open(os.path.join(rel, "run.json"), "w", encoding="utf-8") as fh:
                json.dump({"kind": "release", "step": "release", "version": "2.0.0", "state": "running",
                           "since": "2027-01-02T11:55:00Z", "ended": None, "deploy": {"status": "running"}}, fh)
            with open(os.path.join(rel, "prep.json"), "w", encoding="utf-8") as fh:
                json.dump({"kind": "release", "step": "release-prep", "version": "1.9.0", "state": "failed",
                           "since": "2027-01-02T11:00:00Z", "ended": "2027-01-02T11:10:00Z",
                           "machine": {"kind": "actions", "run": 42}}, fh)
            with open(os.path.join(rel, "lock"), "a", encoding="utf-8") as rlk:
                fcntl.flock(rlk, fcntl.LOCK_EX | fcntl.LOCK_NB)
                newer_rel = release.release(f)
                suites = release.suites(f)
            self.assertNotIn("prep", newer_rel)
            self.assertEqual([s["version"] for s in suites], ["2.0.0"])

            # E5: a passed Actions release-prep that ran beside the current release stays in suites() after deploy
            # passes and prep exits (both while the release still tags and after it ends) so Pulse keeps it 600s.
            for r_ended in (None, "2027-01-02T11:58:00Z"):
                with open(os.path.join(rel, "run.json"), "w", encoding="utf-8") as fh:
                    json.dump({"kind": "release", "step": "release", "version": "2.1.0",
                               "state": "released" if r_ended else "running",
                               "since": "2027-01-02T11:50:00Z", "ended": r_ended,
                               "deploy": {"status": "passed", "ended": "2027-01-02T11:56:00Z"}}, fh)
                with open(os.path.join(rel, "prep.json"), "w", encoding="utf-8") as fh:
                    json.dump({"kind": "release", "step": "release-prep", "version": "2.2.0", "state": "passed",
                               "since": "2027-01-02T11:52:00Z", "ended": "2027-01-02T11:59:00Z",
                               "suiteEnded": "2027-01-02T11:59:00Z",
                               "machine": {"kind": "actions", "run": 43}}, fh)
                kept_rel = release.release(f)
                kept_suites = release.suites(f)
                self.assertEqual(kept_rel["prep"]["version"], "2.2.0")
                self.assertEqual([s["version"] for s in kept_suites], ["2.1.0", "2.2.0"])

    def test_githubjobs_captures_timeout_blocks_without_overwriting_same_attempt_fail(self):
        # Bug caught (E3): cc_stop() at testTimeout writes a blocked "github: ..." line with no github outcome line,
        # so unresolved timed-out runs vanished from health.githubJobs.cardChecks once the card left the belt.
        # Goes through assemble.run() (views.records -> views.health -> healthrun.health_ -> snapmain.out -> snaptail.tail).
        from pylib.tests import asmfix
        now = 1798891200  # 2027-01-02T12:00:00Z
        cards_recs = [
            _base_rec("c-tmo", 10, "picked", time="2027-01-02T10:59:00Z", repo="ex", title="timeout"),
            _base_rec("c-tmo", 10, "start", of="github", time="2027-01-02T11:00:00Z", repo="ex"),
            _base_rec("c-tmo", 10, "blocked", "blocked", time="2027-01-02T11:40:00Z", repo="ex",
                      reason="github: the run of ci.yml ended after the time limit of a test run, 3600 s (testTimeout); nothing landed (https://github.com/o/r/actions/runs/77)"),
            _base_rec("c-fail-stop", 11, "picked", time="2027-01-02T11:38:00Z", repo="ex", title="fail stop"),
            _base_rec("c-fail-stop", 11, "start", of="github", time="2027-01-02T11:39:00Z", repo="ex"),
            _base_rec("c-fail-stop", 11, "github", "fail", time="2027-01-02T11:40:00Z", repo="ex",
                      runId="88", url="https://github.com/o/r/actions/runs/88", commit="a" * 40, reason="linux: test failed"),
            _base_rec("c-fail-stop", 11, "blocked", "blocked", time="2027-01-02T11:40:01Z", repo="ex",
                      reason="github: the check failed (linux: test), and the repair of a failed check is off (cardChecksRepair); nothing landed (https://github.com/o/r/actions/runs/88)"),
            _base_rec("c-retry-tmo", 12, "picked", time="2027-01-02T09:59:00Z", repo="ex", title="retry timeout"),
            _base_rec("c-retry-tmo", 12, "github", "fail", time="2027-01-02T10:00:00Z", repo="ex",
                      runId="90", url="https://github.com/o/r/actions/runs/90", reason="linux: test failed"),
            _base_rec("c-retry-tmo", 12, "start", of="github", time="2027-01-02T11:00:00Z", repo="ex"),
            _base_rec("c-retry-tmo", 12, "blocked", "blocked", time="2027-01-02T11:45:00Z", repo="ex",
                      reason="github: the run of ci.yml went past the time limit of a test run, 3600 s (testTimeout); nothing landed (https://github.com/o/r/actions/runs/91)"),
            _base_rec("c-active-retry", 13, "picked", time="2027-01-02T08:59:00Z", repo="ex", title="active retry"),
            _base_rec("c-active-retry", 13, "github", "fail", time="2027-01-02T09:00:00Z", repo="ex",
                      runId="89", url="https://github.com/o/r/actions/runs/89", reason="old fail"),
            _base_rec("c-active-retry", 13, "blocked", "blocked", time="2027-01-02T10:00:00Z", repo="ex",
                      reason="github: the run of ci.yml went past the time limit of a test run, 3600 s (testTimeout); nothing landed (https://github.com/o/r/actions/runs/92)"),
            _base_rec("c-active-retry", 13, "start", of="github", time="2027-01-02T11:00:00Z", repo="ex"),
        ]
        retried_recs = [
            _base_rec("c-tmo-retried", 14, "picked", time="2027-01-02T11:50:00Z", repo="ex", title="retried timeout"),
            _base_rec("c-tmo-retried", 14, "blocked", "blocked", time="2027-01-02T11:55:00Z", repo="ex",
                      retriedAt="2027-01-02T11:56:00Z",
                      reason="github: the run of ci.yml ended after the time limit of a test run, 3600 s (testTimeout); nothing landed (https://github.com/o/r/actions/runs/93)"),
            _base_rec("c-dispatch-tmo-name", 15, "start", of="github", time="2027-01-02T11:50:00Z"),
            _base_rec("c-dispatch-tmo-name", 15, "blocked", time="2027-01-02T11:51:00Z",
                      reason="github: the run of testTimeout.yml did not start, after it was started again once; nothing landed"),
            _base_rec("c-tmo-wf-name", 16, "start", of="github", time="2027-01-02T10:50:00Z"),
            _base_rec("c-tmo-wf-name", 16, "blocked", time="2027-01-02T11:50:00Z",
                      reason="github: the run of testTimeout.yml went past the time limit of a test run, 3600 s (testTimeout); nothing landed"),
            _base_rec("c-tmo-block-note", 17, "start", of="github", time="2027-01-02T10:51:00Z"),
            _base_rec("c-tmo-block-note", 17, "blocked", time="2027-01-02T11:51:00Z",
                      reason="github: the run of ci.yml ended after the time limit of a test run, 3600 s (testTimeout); nothing landed (https://github.com/o/r/actions/runs/94) [this could not be posted on the issue]"),
            _base_rec("c-tmo-cut-note", 18, "start", of="github", time="2027-01-02T10:52:00Z"),
            _base_rec("c-tmo-cut-note", 18, "blocked", time="2027-01-02T11:52:00Z",
                      reason=(
                          f"github: the run of {'w' * 246}.yml could not be read 5 times in a row: {'e' * 240}, "
                          f"and the run of {'w' * 246}.yml went past the time limit of a test run, 3600 s (testTimeout); "
                          f"nothing landed (https://github.com/o/r/actions/runs/95) "
                          f"[this not posted on the issue: {'d' * 600}]"
                      )[:1500]),
            _base_rec("c-fail-stop-retried", 19, "start", of="github", time="2027-01-02T11:54:00Z", repo="ex"),
            _base_rec("c-fail-stop-retried", 19, "github", "fail", time="2027-01-02T11:55:00Z", repo="ex",
                      runId="96", url="https://github.com/o/r/actions/runs/96", commit="b" * 40, reason="linux: test failed"),
            _base_rec("c-fail-stop-retried", 19, "blocked", "blocked", time="2027-01-02T11:55:01Z", repo="ex",
                      retriedAt="2027-01-02T11:56:00Z",
                      reason="github: the check failed (linux: test), and the repair of a failed check is off (cardChecksRepair); nothing landed (https://github.com/o/r/actions/runs/96)"),
        ]
        asmfix.putback(self)
        with tempfile.TemporaryDirectory() as d:
            st, args = asmfix.fixture(d)
            args = [f"now={now}" if a == f"now={asmfix.NOW}" else a for a in args]
            asmfix.write(os.path.join(st, "cards.jsonl"), "".join(json.dumps(r) + "\n" for r in cards_recs))
            asmfix.write(os.path.join(st, "retried.jsonl"), "".join(json.dumps(r) + "\n" for r in retried_recs))
            rc, out, err = asmfix.run_in(st, args)
        self.assertEqual(rc, 0, err)
        snap = json.loads(out)
        got = {c["card"]: c for c in snap["health"]["githubJobs"]["cardChecks"]}
        self.assertEqual(got["c-tmo"]["result"], "timed out")
        self.assertEqual(got["c-tmo"]["url"], "https://github.com/o/r/actions/runs/77")
        self.assertEqual(got["c-tmo"]["workflow"], "ci.yml")
        self.assertTrue(got["c-tmo"]["unresolved"])
        self.assertEqual(got["c-fail-stop"]["result"], "fail")
        self.assertEqual(got["c-fail-stop"]["runId"], "88")
        self.assertEqual(got["c-fail-stop"]["commit"], "a" * 40)
        # Bug caught: un-retried blocked line after cc_failed() resolved the failure and dropped it after 10 min.
        self.assertTrue(got["c-fail-stop"]["unresolved"])
        self.assertEqual(got["c-fail-stop-retried"]["result"], "fail")
        self.assertFalse(got["c-fail-stop-retried"]["unresolved"])
        self.assertEqual(got["c-retry-tmo"]["result"], "timed out")
        self.assertEqual(got["c-retry-tmo"]["url"], "https://github.com/o/r/actions/runs/91")
        self.assertTrue(got["c-retry-tmo"]["unresolved"])
        self.assertNotIn("c-active-retry", got)
        self.assertEqual(got["c-tmo-retried"]["result"], "timed out")
        self.assertFalse(got["c-tmo-retried"]["unresolved"])
        # Bug caught: matching substring "testTimeout" labeled start/dispatch failures for testTimeout.yml as timed out.
        self.assertEqual(got["c-dispatch-tmo-name"]["result"], "fail")
        self.assertEqual(got["c-dispatch-tmo-name"]["workflow"], "testTimeout.yml")
        self.assertTrue(got["c-dispatch-tmo-name"]["unresolved"])
        self.assertEqual(got["c-tmo-wf-name"]["result"], "timed out")
        self.assertEqual(got["c-tmo-wf-name"]["workflow"], "testTimeout.yml")
        self.assertEqual(got["c-tmo-block-note"]["result"], "timed out")
        # Bug caught (E1): records.sh cuts reason at 1500 chars, dropping the closing "]" of a long block note.
        self.assertEqual(got["c-tmo-cut-note"]["result"], "timed out")


if __name__ == "__main__":
    unittest.main()

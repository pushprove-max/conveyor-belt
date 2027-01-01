# SPDX-License-Identifier: Apache-2.0
"""Tracker metadata, benefit-approval, and healthrun tests split from test_snapshot_panels.py."""
import json
import os
import sys
import tempfile
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
CONVEYOR = os.path.dirname(os.path.dirname(HERE))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)

NOW = 1796817600  # 2026-12-09T12:00:00Z
AT = "2026-12-09T12:00:00Z"


class SnapshotTrackerTest(unittest.TestCase):
    def test_login_diagnostic_is_not_a_token_without_auth_ref(self):
        from pylib.snapshot import healthin

        f = mock.Mock(github="", main=HERE)
        f.get.return_value = None
        with mock.patch.dict(os.environ, {}, clear=True), mock.patch("subprocess.run") as run:
            run.return_value = mock.Mock(returncode=0, stdout="", stderr="warning")
            self.assertEqual(healthin.ghok(f)[:2], (False, "gh auth token gave an empty token"))

    def test_snapshot_emitters_issue_meta_and_tracker_health(self):
        """Bug caught: snapshot/issues.py, snapshot/healthin.py, and snapshot/snapdefs.py never emitted
        issueKey, issueUrl, trackerType, or trackerHealth into snapshot records."""
        from pylib.snapshot import healthin as snap_healthin
        from pylib.snapshot import issues as snap_issues
        from pylib.snapshot.snapdefs import Snap

        fake_f = mock.Mock()
        fake_f.github = ""
        fake_f.main = "/repo"
        fake_f.now = "1700000000"
        fake_f.clock.return_value = 1700000000.0
        fake_f.get.return_value = "linear"
        fake_f.path.return_value = "/nonexistent-control"

        fake_drv = mock.Mock()
        fake_drv.list_issues.return_value = [
            {"number": 42, "key": "ENG-42", "url": "https://linear.example.com/issue/ENG-42", "body": "", "labels": []},
        ]
        fake_drv.reach_check.return_value = {"ok": True, "checks": [{"name": "auth", "ok": True}]}

        with mock.patch.object(snap_issues, "get_tracker", return_value=fake_drv), \
                mock.patch.object(snap_healthin, "get_tracker", return_value=fake_drv):
            got_issues = snap_issues.openissues(fake_f, snap_issues.FIELDS)
            tt, th = snap_healthin.trackerhealth(fake_f)

        self.assertEqual(got_issues[0]["key"], "ENG-42")
        self.assertEqual(got_issues[0]["url"], "https://linear.example.com/issue/ENG-42")
        self.assertEqual(tt, "linear")
        self.assertEqual((th["type"], th["ok"], th["reached"]), ("linear", True, True))

        s = Snap({
            "hs": {"time": AT, "trackerType": "linear", "unpushed": []},
            "control": {}, "all": [[], []], "iss": got_issues, "max": 3,
            "tt": {"tac": {}, "tid": {}}, "ow": [], "q": {}, "lim": [], "wait": 300,
        })
        self.assertEqual(s.issmeta({"issue": 42}), {
            "issueKey": "ENG-42",
            "issueUrl": "https://linear.example.com/issue/ENG-42",
        })
        self.assertEqual(s.issmeta({"issue": 99}), {"issueKey": "#99"})

        s_local = Snap({
            "hs": {"time": AT, "trackerType": "local", "unpushed": []},
            "control": {}, "all": [[], []], "iss": [{"number": 7, "key": "LOC-7", "url": None}], "max": 3,
            "tt": {"tac": {}, "tid": {}}, "ow": [], "q": {}, "lim": [], "wait": 300,
        })
        self.assertEqual(s_local.issmeta({"issue": 7}), {"issueKey": "LOC-7", "issueUrl": None})
        self.assertEqual(s_local.issmeta({"issue": 8}), {"issueKey": "#8", "issueUrl": None})

    def test_tracker_openissues_benefityes_no_edit_history(self):
        """Bug caught: snapshot/issues.py skipped benefit approval checks on non-GitHub trackers, leaving
        owner-approved issues held as nobenefit on the Board while the engine picked them."""
        from pylib.snapshot import benefitwait as snap_bw
        from pylib.snapshot import issues as snap_issues

        fake_f = mock.Mock()
        fake_f.github = ""
        fake_f.main = "/repo"
        fake_f.now = "1700000000"
        fake_f.clock.return_value = 1700000000.0
        fake_f.get.side_effect = lambda key: "local" if key == "tracker.type" else ["owner"] if key == "owners" else None
        fake_f.path.return_value = "/nonexistent-control"

        issues_data = [
            {"number": 1, "title": "A", "body": "Benefit: Not measured", "labels": []},
            {"number": 2, "title": "B", "body": "Benefit: Not measured", "labels": []},
            {"number": 3, "title": "C", "body": "Benefit: Not measured", "labels": []},
            {"number": 4, "title": "D", "body": "Benefit: Not measured", "labels": []},
        ]
        by_num = {
            1: {"comments": [{"author": {"login": "owner"}, "body": "Benefit approved: ship it", "lastEditedAt": None}]},
            2: {"comments": [{"author": {"login": "owner"}, "body": "Benefit approved: ship it", "lastEditedAt": "2026-12-20T00:00:00Z"}]},
            3: {"comments": []},
            4: {"comments": [{"author": {"login": "other"}, "body": "Benefit approved: lgtm", "lastEditedAt": None}]},
        }
        labels_by_num = {
            1: [],
            2: [],
            3: [{"event": "labeled", "actor": {"login": "owner"}, "label": {"name": "benefit-approved"}}],
            4: [{"event": "labeled", "actor": {"login": "other"}, "label": {"name": "benefit-approved"}}],
        }
        fake_drv = mock.Mock()
        fake_drv.capabilities.return_value = {"edit_history": False}
        fake_drv.auth_status.return_value = {"ok": True, "login": "owner"}
        fake_drv.list_issues.return_value = issues_data
        fake_drv.get_issue.side_effect = lambda n: by_num[n]
        fake_drv.label_events.side_effect = lambda n: labels_by_num[n]

        with mock.patch.object(snap_issues, "get_tracker", return_value=fake_drv), \
                mock.patch.object(snap_issues, "gh", side_effect=AssertionError("gh must not be called")):
            got = snap_issues.openissues(fake_f, snap_issues.FIELDS)

        self.assertEqual([i.get("benefitYes") for i in got], [True, False, True, False])
        self.assertEqual([snap_bw.benefitwait(i) for i in got], [False, True, False, True])

    def test_trackerhealth_reports_login_detail_before_skipped_checks(self):
        from pylib.snapshot import healthin

        f = mock.Mock(main="/repo")
        f.get.return_value = "azure-devops"
        with mock.patch.object(healthin, "get_tracker") as driver:
            driver.return_value.reach_check.return_value = {"ok": False, "checks": [
                {"name": "auth", "ok": False, "detail": "token expired"},
                {"name": "access", "ok": False, "detail": "skipped"},
            ]}
            _, health = healthin.trackerhealth(f)
        self.assertEqual((health["ok"], health["reached"], health["why"]), (False, None, "token expired"))

    def test_trackerhealth_preserves_why_on_reach_failure(self):
        """Bug caught: the Board lost the first failed connection check's detail."""
        from pylib.snapshot import healthin as snap_healthin

        fake_f = mock.Mock(main="/repo")
        fake_f.get.return_value = "linear"
        fake_drv = mock.Mock()
        fake_drv.reach_check.return_value = {"ok": False, "checks": [
            {"name": "auth", "ok": True},
            {"name": "team", "ok": False, "detail": "API endpoint unreachable"},
        ]}
        with mock.patch.object(snap_healthin, "get_tracker", return_value=fake_drv):
            tt, th = snap_healthin.trackerhealth(fake_f)
        self.assertEqual(tt, "linear")
        self.assertEqual((th["ok"], th["reached"], th["why"]), (True, False, "API endpoint unreachable"))

    def test_trackerhealth_emits_rate_limit_from_driver_and_ghlimit(self):
        """Bug caught (E8): healthin.trackerhealth() never emitted rateLimit, so Health never showed rate-limit detail."""
        from pylib.snapshot import healthin as snap_healthin

        fake_f = mock.Mock(main="/repo", github="")
        fake_f.get.return_value = "linear"
        fake_f.path.return_value = "/nonexistent-ghlimit"
        fake_drv = mock.Mock()
        fake_drv.reach_check.return_value = {"ok": True, "checks": [{"name": "auth", "ok": True}]}
        fake_drv.rate_limit.return_value = {"remaining": 420, "limit": 500, "resetAt": "2027-01-01T00:00:00Z"}
        with mock.patch.object(snap_healthin, "get_tracker", return_value=fake_drv):
            _tt, th = snap_healthin.trackerhealth(fake_f)
        self.assertEqual(th["rateLimit"], {"remaining": 420, "limit": 500, "resetAt": "2027-01-01T00:00:00Z"})

        with tempfile.TemporaryDirectory() as td:
            lim = os.path.join(td, "ghlimit")
            with open(lim, "w", encoding="utf-8") as fh:
                json.dump({"until": "2099-01-01T00:00:00Z"}, fh)
            fake_f.st = td
            _tt2, th2 = snap_healthin.trackerhealth(fake_f)
        self.assertEqual(th2["rateLimit"], {"limited": True, "until": "2099-01-01T00:00:00Z"})

    def test_card_limit_stops_queue_reads_without_reader_error(self):
        """A card can exhaust GitHub's limit after a clean save and leave no reader error."""
        from pylib.snapshot import healthin
        from pylib.tests import asmfix

        with tempfile.TemporaryDirectory() as tmp:
            asmfix.putback(self)
            st, args = asmfix.fixture(tmp)
            queue = os.path.join(st, "issues.json")
            asmfix.write(queue, "[]")
            saved = asmfix.NOW - 600
            os.utime(queue, (saved, saved))
            asmfix.write(os.path.join(st, "ghlimit"), '{"until":"2026-11-10T12:40:00Z"}')
            with mock.patch.object(healthin, "loopruns", return_value=True), mock.patch("time.time", return_value=asmfix.NOW):
                rc, out, err = asmfix.run_in(st, args)
            self.assertEqual(rc, 0, err)
            fault = json.loads(out)["health"]["queueError"]
            self.assertRegex(fault, "2026-11-10T11:50:00Z.*GitHub's limit.*2026-11-10T12:40:00Z")

    def test_healthrun_emits_tracker_type_health_and_before_meta(self):
        """Bug caught: healthrun.py omitted trackerType/trackerHealth from the health record or dropped
        issueKey/issueUrl on before entries for non-GitHub trackers."""
        from pylib.snapshot import healthin as snap_healthin
        from pylib.snapshot import healthrun as snap_healthrun

        fake_f = mock.Mock(main="/repo", cards="/nonexistent", st="/nonexistent", repo="example/ex", nowmax=3)
        fake_f.get.side_effect = lambda key: "gitlab" if key == "tracker.type" else [] if key == "labels.nonProductAreas" else None
        fake_f.o = {}
        fake_f.tun.return_value = 60
        fake_f.names.return_value = (None, "", "")
        fake_f.path.return_value = "/nonexistent-file"

        issues = [{
            "number": 12,
            "key": "GL-12",
            "url": "https://gitlab.example.com/grp/proj/-/issues/12",
            "title": "Visible change",
            "body": "## What customers or staff will see\n\nA new status badge.\n",
            "labels": [],
            "createdAt": AT,
        }]
        bf = snap_healthrun.befores(fake_f, issues, [], {})
        self.assertEqual([(b["issue"], b["issueKey"], b["issueUrl"]) for b in bf],
                         [(12, "GL-12", "https://gitlab.example.com/grp/proj/-/issues/12")])

        fake_th = {"type": "gitlab", "ok": True, "reached": True, "why": None, "readAt": "123"}
        quiet = {k: mock.Mock(return_value=None) for k in ("blocknow", "pushing", "pushlast", "mhost", "guardhold", "capnow")}
        with mock.patch.multiple(snap_healthin, loopruns=mock.Mock(return_value=False),
                                 machinedaywhy=mock.Mock(return_value=None),
                                 trackerhealth=mock.Mock(return_value=("gitlab", fake_th)),
                                 machineinfo=mock.Mock(return_value=(None, None)),
                                 machinerefuses=mock.Mock(return_value=False),
                                 **quiet), \
                mock.patch.multiple(snap_healthrun.procs, snaphook=mock.Mock(), dfk=mock.Mock(return_value=None)), \
                mock.patch.multiple(snap_healthrun.hostcli, inforce=mock.Mock(return_value={"models": {}, "efforts": {}}),
                                    homes=mock.Mock(return_value=[]), routesnow=mock.Mock(return_value={}),
                                    guardaccts=mock.Mock(return_value=[])), \
                mock.patch.object(snap_healthrun, "timesadd", side_effect=lambda _f, d: d):
            m = snap_healthrun.Machine(fake_f, {}, None, lambda: None, NOW)
            k = mock.Mock(redpush=[], cards="", unknown=None)
            v = {"m": m, "now": NOW, "files": {"live": {}, "proof": {}, "testout": {}}, "gone": [],
                 "st": {"engine": None, "cards": {}}, "ahead": [], "nt": [], "has_base": False, "own": {}, "guard": None,
                 "pool": None, "host": None, "cyc": [], "bf": bf, "pl": None, "lp": None, "lm": None}
            out = snap_healthrun.body(fake_f, k, {}, [], [], v)
        self.assertEqual(out["trackerType"], "gitlab")
        self.assertEqual(out["trackerHealth"], fake_th)
        self.assertEqual(out["before"], bf)

    def test_benefit_edit_history_false_ignores_body_edits(self):
        """Bug caught: benefit.benefityes(..., edit_history=False) still fell through to bytext() and accepted
        body-only approvals when a tracker had no edit history."""
        from pylib.snapshot import benefit as snap_benefit

        body_approval = "Benefit: Not measured\nBenefit approved: owner ok"
        iss = [{"number": 10, "body": "Benefit: Not measured"}]
        r = {
            "data": {
                "viewer": {"login": "owner"},
                "repository": {
                    "owner": {"login": "owner"},
                    "i10": {
                        "number": 10,
                        "body": body_approval,
                        "author": {"login": "owner"},
                        "userContentEdits": {"totalCount": 0, "nodes": []},
                        "comments": {"nodes": []},
                        "timelineItems": {"nodes": []},
                    },
                },
            },
        }
        self.assertEqual(snap_benefit.benefityes(iss, r, ["owner"], edit_history=True)[0]["benefitYes"], True)
        self.assertEqual(snap_benefit.benefityes(iss, r, ["owner"], edit_history=False)[0]["benefitYes"], False)


if __name__ == "__main__":
    unittest.main()

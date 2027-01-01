# SPDX-License-Identifier: Apache-2.0
"""Remote CI snapshot reader tests (pylib/snapshot/healthin.py). Run by conveyor/unit/unit.sh when healthin.py changes,
or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_remoteci.py."""
# unit: conveyor/pylib/snapshot/healthin.py
import importlib
import json
import os
import sys
import tempfile
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
healthin = importlib.import_module("pylib.snapshot.healthin")


class RemoteCi(unittest.TestCase):
    def test_remoteci_modes_and_fail_closed_validation(self):
        """Bug caught: missing, malformed, or green-without-SHA CI feeds reported green, or stale ci files overrode control.pushCi or push.ci."""
        with tempfile.TemporaryDirectory() as d:
            gh_dir = os.path.join(d, "gh")
            os.makedirs(gh_dir)
            fake_f = mock.Mock(github=gh_dir)
            ci_file = os.path.join(gh_dir, "ci")
            good = {"mode": "on", "sha": "a" * 40, "names": ["Gate"], "state": "green",
                    "reason": "ok", "url": "https://github.com/o/r/runs/1", "checks": [], "unpushed": 1}
            # Missing feed with push.ci configured -> unknown (never green).
            fake_f.get.return_value = ["Gate"]
            self.assertEqual(healthin.remoteci(fake_f, {})["state"], "unknown")
            # Missing feed with push.ci unset -> unconfigured; with pushCi false -> off; with pushCi true -> unknown.
            fake_f.get.return_value = None
            self.assertEqual(healthin.remoteci(fake_f, {}), {"mode": "unconfigured"})
            self.assertEqual(healthin.remoteci(fake_f, {"pushCi": False}), {"mode": "off"})
            self.assertEqual(healthin.remoteci(fake_f, {"pushCi": True})["state"], "unknown")
            # control.pushCi and push.ci take precedence over a stale cached ci file.
            with open(ci_file, "w", encoding="utf-8") as fh:
                json.dump(good, fh)
            fake_f.get.return_value = ["Gate"]
            self.assertEqual(healthin.remoteci(fake_f, {}), good)
            self.assertEqual(healthin.remoteci(fake_f, {"pushCi": False}), {"mode": "off"})
            fake_f.get.return_value = None
            self.assertEqual(healthin.remoteci(fake_f, {}), {"mode": "unconfigured"})
            # Stale cached off/unconfigured file contradicts configured push.ci or control.pushCi true -> unknown.
            fake_f.get.return_value = ["Gate"]
            for stale in ({"mode": "off"}, {"mode": "unconfigured"}):
                with open(ci_file, "w", encoding="utf-8") as fh:
                    json.dump(stale, fh)
                self.assertEqual(healthin.remoteci(fake_f, {})["state"], "unknown", stale)
                self.assertEqual(healthin.remoteci(fake_f, {"pushCi": True})["state"], "unknown", stale)
            # Bug caught (E4): remoteci ignored control.pushChecks when push.ci was unset.
            fake_f.get.return_value = None
            os.remove(ci_file)
            self.assertEqual(healthin.remoteci(fake_f, {"pushChecks": ["Build"]})["state"], "unknown")
            got_on = healthin.remoteci(fake_f, {"pushChecks": ["Build"], "pushCi": True})
            self.assertEqual((got_on["state"], got_on["reason"]), ("unknown", "remote CI status has not been collected yet"))
            self.assertEqual(healthin.remoteci(fake_f, {"pushChecks": ["Build"], "pushCi": False}), {"mode": "off"})
            self.assertIn("control.pushChecks", healthin.remoteci(fake_f, {"pushChecks": [""]})["reason"])
            self.assertIn("control.pushChecks", healthin.remoteci(fake_f, {"pushChecks": "Build"})["reason"])
            self.assertIn("neither control.pushChecks nor .conveyor/project.json push.ci is set",
                          healthin.remoteci(fake_f, {"pushChecks": [], "pushCi": True})["reason"])
            with open(ci_file, "w", encoding="utf-8") as fh:
                json.dump(good, fh)
            self.assertEqual(healthin.remoteci(fake_f, {"pushChecks": ["Build"]}), good)
            fake_f.get.return_value = ["Gate"]
            # normalize_remote_ci still passes through off/unconfigured verbatim for remote snapshots.
            self.assertEqual(healthin.normalize_remote_ci({"mode": "off"}), {"mode": "off"})
            self.assertEqual(healthin.normalize_remote_ci({"mode": "unconfigured"}), {"mode": "unconfigured"})
            # Corrupt JSON or green without sha -> unavailable, never green.
            for bad in ("{not json", json.dumps({**good, "sha": ""}), json.dumps({**good, "state": "passed"}),
                        json.dumps({**good, "unpushed": True})):
                with open(ci_file, "w", encoding="utf-8") as fh:
                    fh.write(bad)
                got = healthin.remoteci(fake_f, {})
                self.assertEqual(got["state"], "unavailable", bad)
            self.assertEqual(healthin.normalize_remote_ci(None)["state"], "unknown")
            self.assertEqual(healthin.normalize_remote_ci({"mode": "bogus"})["state"], "unknown")
            # Bug caught: normalize_remote_ci dropped a valid identical-tree landingParent or kept one on non-missing/malformed state.
            lp = {"sha": "b" * 40, "state": "green", "url": "https://github.com/example/app/runs/55", "identicalTree": True}
            miss = {**good, "state": "missing", "landingParent": lp}
            self.assertEqual(healthin.normalize_remote_ci(miss)["landingParent"], lp)
            self.assertNotIn("landingParent", healthin.normalize_remote_ci({**good, "state": "red", "landingParent": lp}))
            for bad_lp in ({**lp, "identicalTree": False}, {**lp, "state": "red"}, {**lp, "sha": ""}):
                self.assertNotIn("landingParent", healthin.normalize_remote_ci({**miss, "landingParent": bad_lp}), bad_lp)

    def test_normalize_repair_and_cirepair_needs(self):
        """Bug caught: normalize_remote_ci dropped valid repair summaries or leaked malformed ones; cirepair_needs surfaced unchecked or disabled checks."""
        remoteci_mod = importlib.import_module("pylib.snapshot.remoteci")
        rep = {
            "enabled": True,
            "checks": {
                "Gate": {
                    "status": "filed",
                    "card": "c1",
                    "landedInRow": 0,
                    "needsYou": False,
                    "url": "https://github.com/o/r/actions/runs/1",
                    "reason": "fix card c1 filed",
                }
            },
        }
        base = {
            "mode": "on", "sha": "a" * 40, "names": ["Gate"], "state": "red",
            "reason": "failed", "url": "https://github.com/o/r/actions/runs/1", "checks": [], "unpushed": 0,
        }
        self.assertNotIn("repair", healthin.normalize_remote_ci(base))
        self.assertEqual(healthin.normalize_remote_ci({**base, "repair": rep})["repair"], rep)
        self.assertNotIn("repair", healthin.normalize_remote_ci({**base, "repair": {"enabled": "yes", "checks": {}}}))
        # Bug caught: the Board could not say "Fix 1 of 2", or said "of" a count that is no count.
        self.assertEqual(healthin.normalize_remote_ci({**base, "repair": {**rep, "maxFixes": 2}})["repair"]["maxFixes"], 2)
        self.assertNotIn("maxFixes", healthin.normalize_remote_ci({**base, "repair": {**rep, "maxFixes": "2"}})["repair"])
        # Bug caught: a card pushed twice counted twice, and a push no card line names said 0 cards.
        lines = [{"card": "c1", "step": "pushed", "head": base["sha"]}, {"card": "c1", "step": "pushed", "head": base["sha"]},
                 {"card": "c2", "step": "pushed", "head": base["sha"]}, {"card": "c3", "step": "pushed", "head": "b" * 40}]
        self.assertEqual(remoteci_mod.withcards(base, lines)["cards"], 2)
        self.assertNotIn("cards", remoteci_mod.withcards(base, lines[3:]))
        # Bug caught: a failed check with a pending one before it in the list gave the link of the pending one's run.
        runs = {name: [{"id": i, "name": name, "app": {"slug": "ci", "id": 1}, "html_url": f"https://github.com/o/r/runs/{i}", **how}] for i, name, how in (
            (1, "smoke", {"status": "in_progress", "conclusion": None}), (2, "build", {"status": "completed", "conclusion": "failure"}))}
        got = importlib.import_module("pylib.forge.ci_eval").evaluate_ci_results("a" * 40, ["smoke", "build"], runs, [])
        self.assertEqual((got["state"], got["url"]), ("red", "https://github.com/o/r/runs/2"))
        with tempfile.TemporaryDirectory() as d:
            fake_f = mock.Mock(st=d)
            fake_f.get.return_value = ["Gate"]
            with open(os.path.join(d, "ci-repair.json"), "w", encoding="utf-8") as fh:
                json.dump({
                    "checks": {
                        "Gate": {
                            "landedInRow": 2,
                            "needsYou": True,
                            "needsYouSha": "a" * 40,
                            "needsYouUrl": "https://github.com/o/r/actions/runs/1",
                            "needsYouSince": "2026-12-31T10:00:00Z",
                            "filed": [{"sha": "a" * 40, "card": "c2"}],
                        },
                        "Other": {
                            "landedInRow": 2,
                            "needsYou": True,
                            "needsYouSha": "b" * 40,
                            "needsYouUrl": "https://github.com/o/r/actions/runs/2",
                            "needsYouSince": "2026-12-31T10:00:00Z",
                            "filed": [],
                        },
                    }
                }, fh)
            items = remoteci_mod.cirepair_needs(fake_f, {})
            self.assertEqual(len(items), 1)
            self.assertEqual(items[0]["check"], "Gate")
            self.assertEqual(items[0]["name"], "Gate")
            self.assertEqual(items[0]["url"], "https://github.com/o/r/actions/runs/1")
            self.assertEqual(items[0]["card"], "c2")
            self.assertEqual(remoteci_mod.cirepair_needs(fake_f, {"pushCi": False}), [])
            self.assertEqual(remoteci_mod.cirepair_needs(fake_f, {"pushChecks": ["Other"]})[0]["check"], "Other")
            # Bug caught: with no check chosen any more, the item of an earlier choice stayed in Needs you for good.
            fake_f.get.return_value = None
            self.assertEqual(remoteci_mod.cirepair_needs(fake_f, {}), [])
            fake_f.get.return_value = ["Gate"]
            # Bug caught (E5): missing or invalid landedInRow fabricated 2 in Needs you (or 0 in normalize_repair).
            bad_rep = {"enabled": True, "checks": {"Gate": {**rep["checks"]["Gate"], "landedInRow": "two"}}}
            self.assertIsNone(healthin.normalize_remote_ci({**base, "repair": bad_rep})["repair"]["checks"]["Gate"]["landedInRow"])
            for bad_lr in (None, "2", True, -1):
                entry = {"needsYou": True, "needsYouSha": "a" * 40, "needsYouUrl": "https://github.com/o/r/actions/runs/1", "filed": []}
                if bad_lr is not None:
                    entry["landedInRow"] = bad_lr
                with open(os.path.join(d, "ci-repair.json"), "w", encoding="utf-8") as fh:
                    json.dump({"checks": {"Gate": entry}}, fh)
                got = remoteci_mod.cirepair_needs(fake_f, {})
                self.assertEqual(len(got), 1, bad_lr)
                self.assertIsNone(got[0]["landedInRow"], bad_lr)
                self.assertNotIn("after 2 landed fixes", got[0]["title"], bad_lr)
                self.assertNotIn("both landed", got[0]["reason"], bad_lr)
                self.assertIn("unavailable", got[0]["title"], bad_lr)


if __name__ == "__main__":
    unittest.main()

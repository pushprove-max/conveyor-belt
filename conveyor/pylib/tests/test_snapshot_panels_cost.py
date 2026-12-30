# SPDX-License-Identifier: Apache-2.0
"""Tests for full Conveyor cost totals across Cost, Machine, and limit_summary."""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

from .test_snapshot_panels import AT, CONVEYOR, _rich_fixture


class SnapshotPanelsCostTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="panels-cost-")
        self.addCleanup(shutil.rmtree, self.tmp, True)

    def _run_py_panels(self, conv, lim, dec, lanes, fm, upd):
        paths = {}
        for name, obj in (("conv", conv), ("lim", lim), ("dec", dec), ("lanes", lanes), ("fm", fm), ("upd", upd)):
            p = os.path.join(self.tmp, f"{name}.json")
            with open(p, "w", encoding="utf-8") as f:
                json.dump(obj, f)
            paths[name] = p
        ctl0 = os.path.join(self.tmp, "ctl0.json")
        with open(ctl0, "w", encoding="utf-8") as f:
            json.dump({"defaults": {}}, f)
        kinds = os.path.join(CONVEYOR, "..", ".claude", "scripts", "dashboard_needs.json")
        cmd = [
            sys.executable, "-S", "-m", "pylib.snapshot.panels",
            "--mode", "full", "--limit",
            "--conv", paths["conv"], "--lim", paths["lim"], "--at", AT,
            "--dec", paths["dec"], "--lanes", paths["lanes"], "--fm", paths["fm"],
            "--kinds", kinds, "--ctl0", ctl0, "--upd-file", paths["upd"],
        ]
        res = subprocess.run(cmd, cwd=CONVEYOR, capture_output=True, text=True, check=False)
        self.assertEqual(res.returncode, 0, res.stderr)
        return res.stdout

    def test_full_cost_totals_and_limit_summary_keep_per_landed_card_only(self):
        # Bug it catches (#4638 D1/D4): Cost today, Cost 7 days, Machine and limit.json excluded outside spend,
        # while perLandedUsd and todayExact must stay card costs only.
        conv, lim, dec, lanes, fm, upd, *_ = _rich_fixture()
        for r in conv["records"]:
            r["snap"]["cost"]["outside"] = {
                k: {"tokens": 10, "usd": 0.5, "estimate": False}
                for k in ("Plans", "Self-heals", "Research reviews", "Compare readings", "Test actions")
            }
            r["snap"]["cost"]["outsideWeek"] = {
                k: {"tokens": 20, "usd": 1.0, "estimate": False}
                for k in ("Plans", "Self-heals", "Research reviews", "Compare readings", "Test actions")
            }
        # Cards today = 3.75 + 3.0 = 6.75; week = 20.5 + 9.5 = 30.0.
        # Each record's build host outside today = 2.5 (5.0 total), week = 5.0 (10.0 total).
        lim["limit"]["outside"] = {
            "Foreman": {"tokens": 100, "usd": 2.0, "estimate": False, "leftOut": 0, "partial": False},
            "Lanes": {"tokens": 200, "usd": 4.0, "estimate": False, "leftOut": 1, "partial": False},
        }
        lim["limit"]["outsideWeek"] = {
            "Foreman": {"tokens": 300, "usd": 6.0, "estimate": False, "leftOut": 0, "partial": False},
            "Lanes": {"tokens": 400, "usd": 10.0, "estimate": False, "leftOut": 1, "partial": False},
        }
        lim["limit"]["outsideByRepo"] = {
            "p0": {"today": {"Foreman": {"tokens": 100, "usd": 2.0}, "Lanes": {"tokens": 100, "usd": 1.5, "leftOut": 1}},
                   "week": {"Foreman": {"tokens": 300, "usd": 6.0}, "Lanes": {"tokens": 200, "usd": 4.0, "leftOut": 1}}},
            "p1": {"today": {"Foreman": {"tokens": 0, "usd": 0.0}, "Lanes": {"tokens": 100, "usd": 2.5}},
                   "week": {"Foreman": {"tokens": 0, "usd": 0.0}, "Lanes": {"tokens": 200, "usd": 6.0}}},
        }
        limit_line, full = self._run_py_panels(conv, lim, dec, lanes, fm, upd).splitlines()
        panels = json.loads(full)["panels"]
        lim_sum = json.loads(limit_line)
        # Full today = 6.75 (cards) + 2.0 (Foreman) + 4.0 (Lanes) + 5.0 (build host) = 17.75.
        # Full week = 30.0 (cards) + 6.0 (Foreman) + 10.0 (Lanes) + 10.0 (build host) = 56.0.
        self.assertAlmostEqual(panels["cost"]["data"]["sessions"]["totals"]["today"]["usd"], 17.75)
        self.assertAlmostEqual(panels["cost"]["data"]["sessions"]["totals"]["week"]["usd"], 56.0)
        self.assertAlmostEqual(panels["machine"]["data"]["todayUsd"], 17.75)
        self.assertAlmostEqual(panels["machine"]["data"]["todayCardUsd"], 6.75)
        self.assertAlmostEqual(panels["machine"]["data"]["todayExact"], 5.5)
        self.assertAlmostEqual(lim_sum["todayCost"]["usd"], 17.75)
        self.assertEqual(lim_sum["todayCost"]["leftOut"], panels["cost"]["data"]["sessions"]["totals"]["today"]["leftOut"])
        p0 = next(p for p in panels["machine"]["data"]["projects"] if p["repo"] == "p0")
        p1 = next(p for p in panels["machine"]["data"]["projects"] if p["repo"] == "p1")
        self.assertAlmostEqual(p0["todayUsd"], 3.75 + 2.0 + 1.5 + 2.5)
        self.assertAlmostEqual(p1["todayUsd"], 3.0 + 0.0 + 2.5 + 2.5)
        # Cost per landed card remains card-only.
        self.assertAlmostEqual(panels["cost"]["data"]["cards"]["perLandedUsd"], (4.1 * 5 + 3.1667 * 3) / 8, places=3)

    def test_single_project_empty_outside_by_repo_and_unread_host_tokens(self):
        # Bug it catches (E2/E8): empty outsideByRepo dropped Foreman spend on single-project hosts,
        # and an unread build-host kind reported 0 tokens instead of None.
        conv, lim, dec, lanes, fm, upd, *_ = _rich_fixture()
        conv["records"] = conv["records"][:1]
        conv["records"][0]["snap"]["cost"]["outside"] = {
            "Self-heals": {"tokens": None, "usd": None, "leftOut": 1, "estimate": False},
        }
        conv["records"][0]["snap"]["cost"]["outsideWeek"] = {
            "Self-heals": {"tokens": None, "usd": None, "leftOut": 1, "estimate": False},
        }
        lim["limit"]["outside"] = {
            "Foreman": {"tokens": 50, "usd": 2.5, "estimate": False, "leftOut": 0, "partial": False},
            "Lanes": {"tokens": 0, "usd": 0.0, "estimate": False, "leftOut": 0, "partial": False},
        }
        lim["limit"]["outsideWeek"] = {
            "Foreman": {"tokens": 100, "usd": 5.0, "estimate": False, "leftOut": 0, "partial": False},
            "Lanes": {"tokens": 0, "usd": 0.0, "estimate": False, "leftOut": 0, "partial": False},
        }
        lim["limit"]["outsideByRepo"] = {}
        _, full = self._run_py_panels(conv, lim, dec, lanes, fm, upd).splitlines()
        panels = json.loads(full)["panels"]
        p0 = panels["machine"]["data"]["projects"][0]
        self.assertAlmostEqual(p0["todayUsd"], 3.75 + 2.5)
        sh = next(pt for pt in panels["cost"]["data"]["sessions"]["totals"]["today"]["parts"] if pt["name"] == "Self-heals")
        self.assertIsNone(sh["tokens"])
        self.assertIsNone(sh["usd"])
        self.assertEqual(sh["leftOut"], 1)


if __name__ == "__main__":
    unittest.main()

# SPDX-License-Identifier: Apache-2.0
import importlib.util
import io
import json
import os
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path

spec = importlib.util.spec_from_file_location("dashboard_limit", Path(__file__).parents[1] / "dashboard_limit.py")
limit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(limit)


class UsagePricing(unittest.TestCase):
    def test_project_prices_keep_astra_long_prompt_rate(self):
        # A pack entry that repeats the short rate also overrides the long rate.
        board = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(board)
        pack = Path(__file__).parents[3] / ".conveyor/project.json"
        board.use_prices(json.loads(pack.read_text()).get("prices", {}))
        row = [0, "gpt-6.3-astra", 270_000, 1000, 0, 1000, 1000]
        self.assertAlmostEqual(board.price(row), 2.2104)
        row[2] += 1
        self.assertAlmostEqual(board.price(row), 4.400816)


class UsageHistory(unittest.TestCase):
    def test_poll_keeps_five_hour_samples_once_without_changing_weekly_rows(self):
        with tempfile.TemporaryDirectory() as tmp, redirect_stdout(io.StringIO()):
            cache = Path(tmp) / "cache"
            cache.mkdir()
            usage = cache / "usage.json"
            now = 1800000000
            reset = limit.iso(now + 3600)
            five = {"utilization": 0, "resets_at": reset}
            usage.write_text(json.dumps({"account": {"folder": "one"}, "five_hour": five,
                                         "seven_day": {"utilization": 42, "resets_at": limit.iso(now + limit.DAY)}}))
            os.utime(usage, (now, now))
            projects = str(Path(tmp) / "projects")
            limit.build("fresh", usage, now, str(cache), projects)
            limit.build("stale", usage, now + 1, str(cache), projects)
            history = cache / "limit-5h-history.jsonl"
            self.assertEqual(json.loads(history.read_text()),
                             {"at": limit.iso(now), "pct": 0, "resetsAt": reset, "folder": "one"})
            usage.write_text(json.dumps({"five_hour": {**five, "utilization": 12}}))
            os.utime(usage, (now, now))
            limit.build("fresh", usage, now + 2, str(cache), projects)
            self.assertEqual(limit.read_five_hour_history(history), [(now, 12, now + 3600)])
            self.assertEqual(limit.read_five_hour_history(history, "one"), [(now, 0, now + 3600)])
            self.assertEqual(json.loads((cache / "limit-history.jsonl").read_text()),
                             {"at": limit.iso(now), "pct": 42, "folder": "one"})

    def test_rewrite_trims_only_samples_older_than_thirty_days_across_accounts(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "limit-5h-history.jsonl"
            now = 1800000000
            cutoff = now - 30 * limit.DAY
            for at in (cutoff - 1, cutoff):
                limit.record_five_hour(path, at, 10, cutoff + 60, at, "one")
            limit.record_five_hour(path, now, 20, now + 60, now, "two")
            self.assertEqual(limit.read_five_hour_history(path, "one"), [(cutoff, 10, cutoff + 60)])
            self.assertEqual(limit.read_five_hour_history(path, "two"), [(now, 20, now + 60)])


if __name__ == "__main__":
    unittest.main()

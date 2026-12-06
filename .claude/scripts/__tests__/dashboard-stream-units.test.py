# SPDX-License-Identifier: Apache-2.0
"""units_snap() of dashboard_stream.py: the snapshot cut to what /units draws.

Bug it catches: each pushedCards row kept its whole landed line (about 35 KB), and the list keeps every card of an
open landing pull request, so the units feed of a project that merges at a release grew past the size cap of /units
(4.2 MB) and the pane refused it. /units reads only card and pr of a row (prCardsOf(), hooks/sources.ts)."""
import importlib.util
import json
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("dashboard_stream", os.path.join(HERE, "..", "dashboard_stream.py"))
ds = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ds)


class UnitsSnap(unittest.TestCase):
    def test_pushed_rows_keep_only_what_units_reads(self):
        row = {"card": "c1", "issue": 7, "pr": 12, "day": "2026-01-02", "time": "2026-01-02T03:04:05Z", "sha": "a" * 40,
               "name": "#7", "landed": {"track": "x" * 30000, "body": "y" * 2000}}
        out = ds.units_snap({"pushedCards": [row] * 2000, "health": {}})
        self.assertEqual(len(out["pushedCards"]), 2000, "a row was dropped: the pane counts the cards of the open pull request")
        self.assertEqual((out["pushedCards"][0]["card"], out["pushedCards"][0]["pr"]), ("c1", 12))
        self.assertNotIn("landed", out["pushedCards"][0], "the whole landed line is still in the feed")
        self.assertLess(len(json.dumps(out)), 1_000_000, "2,000 pushed cards make the feed too large for /units")

    def test_a_row_that_is_no_object_stays(self):
        self.assertEqual(ds.units_snap({"pushedCards": [None, "x"]})["pushedCards"], [None, "x"])


if __name__ == "__main__":
    unittest.main()

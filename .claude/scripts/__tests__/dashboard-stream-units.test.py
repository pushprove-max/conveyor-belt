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
        out = ds.units_snap({"pushedCards": [row] * 2000, "health": {"landingPr": {"number": 12, "merged": None}}})
        self.assertEqual(len(out["pushedCards"]), 2000, "a row was dropped: the pane counts the cards of the open pull request")
        self.assertEqual(out["pushedCards"][0], {"card": "c1", "pr": 12}, "a row keeps more than the card and pr the pane reads")
        self.assertLess(len(json.dumps(out)), 1_000_000, "2,000 pushed cards make the feed too large for /units")

    def test_only_rows_of_the_open_pull_request_stay(self):
        # Bug it catches: the pushes of other pull requests (pr 11), which prCardsOf() never counts, were kept in every
        # feed snapshot; the card the open pull request carried from a closed one (old1, pr 9) is counted, so it stays.
        rows = [{"card": "c1", "pr": 12}, {"card": "u1", "pr": 11}, {"card": "old1", "pr": 9}, None]
        lp = {"number": 12, "merged": None, "carried": ["old1"]}
        self.assertEqual(ds.units_snap({"pushedCards": rows, "health": {"landingPr": lp}})["pushedCards"],
                         [{"card": "c1", "pr": 12}, {"card": "old1", "pr": 9}])
        # With no open landing pull request (none, or it merged), the pane counts none, so none stays.
        merged = {**lp, "merged": "2026-01-02T03:04:05Z"}
        self.assertEqual(ds.units_snap({"pushedCards": rows, "health": {"landingPr": merged}})["pushedCards"], [])


class StreamDoc(unittest.TestCase):
    def test_rebuilding_names_when_the_kept_snapshot_was_made(self):
        # Bug it catches: stream.rebuilding gave only the lag counted when stream.json was written, which a beat does
        # not write, so Health's "Behind" kept the same minutes between two content lines. keptAt lets it count on.
        f = ds.Feed("/nonexistent/stream.json", "/nonexistent", "/nonexistent/main", "host", "/nonexistent/main", [("sample", "/nonexistent/main")], None)
        kept = 1_700_000_000
        f.recs[0].update(up=True, snap={}, heardAt=kept + 300, keptAt=kept)
        got = f.doc()["stream"]["rebuilding"]
        self.assertEqual([(x["repo"], x["keptAt"]) for x in got], [("sample", "2023-11-14T22:13:20Z")])
        self.assertGreater(got[0]["lag"], 0, "the lag the units pane reads is still given")


if __name__ == "__main__":
    unittest.main()

# SPDX-License-Identifier: Apache-2.0
"""The split-part and landed-ref questions of pylib/state.py, apart from test_state.py for the file size limit."""
# unit: conveyor/pylib/state.py
# unit: conveyor/pylib/tables.py
# unit: conveyor/pylib/tests/statehelp.py
import contextlib
import importlib
import json
import os
import sys
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
state = importlib.import_module("pylib.state")
statehelp = importlib.import_module("pylib.tests.statehelp")

line, Folder = statehelp.line, statehelp.Folder


class BriefQueries(Folder):
    def _write_ended(self, rows):
        os.makedirs(os.path.join(self.folder, "archive"), exist_ok=True)
        with open(os.path.join(self.folder, "archive", "ended.jsonl"), "w", encoding="utf-8") as f:
            f.writelines(state.dumps(r) + "\n" for r in rows)

    def test_splitparts_reads_active_retried_archived_and_rejects_bad_parent(self):
        """Bug caught: splitparts dropped archived grown/split events, included kept results, or broke (.split // .grown)
        precedence when resolving split siblings across ended, retried, and active cards."""
        self._write_ended([
            line("split", "split", card="ce1", issue=9, split={"verdict": "split", "filed": [11], "cards": ["cE"]}),
            line("split", "kept", card="ce2", issue=9, split={"verdict": "keep", "filed": [99]}),
            line("grown", "split", card="ce3", issue=9, grown={"verdict": "split", "files": 9, "limit": 8, "mode": "on",
                                                              "why": "w", "filed": [12], "cards": ["cG"]}),
            line("grown", "kept", card="ce4", issue=9, grown={"verdict": "keep", "files": 9, "limit": 8, "mode": "on",
                                                             "why": "w", "filed": [98]}),
        ])
        retried_rows = [
            line("split", "split", card="cr1", issue=9, split={"verdict": "split", "filed": [13], "cards": ["cR"]}),
            # Adopted/legacy row with both split and grown dicts: jq (.split // .grown) picks split alone.
            {"issue": 9, "step": "split", "result": "split", "split": {"filed": [14]}, "grown": {"filed": [97]}},
        ]
        good_split, good_grown = statehelp.SPLIT, statehelp.GROWN
        active_rows = [
            {**good_grown, "card": "ca1", "issue": 9, "result": "split",
             "grown": {**good_grown["grown"], "verdict": "split", "filed": [], "cards": ["cA"]}},
            {**good_split, "card": "ca2", "issue": 10, "result": "split",
             "split": {**good_split["split"], "filed": [96], "cards": []}},
        ]
        self.assertEqual(self.call("append", "retried", data="".join(state.dumps(r) + "\n" for r in retried_rows).encode())[0], 0)
        rc, _, err = self.call("append", "cards", data="".join(state.dumps(r) + "\n" for r in active_rows).encode())
        self.assertEqual(rc, 0, err)
        rc, out, err = self.call("ask", "splitparts", "9")
        self.assertEqual(rc, 0, err)
        self.assertIn("rebuilt the ended pick index", err)
        self.assertEqual([json.loads(x) for x in out.splitlines()], [11, "cE", 12, "cG", 13, "cR", 14, "cA"])
        rc, out, err = self.call("ask", "splitparts", "9")
        self.assertEqual((rc, err), (0, ""))
        self.assertEqual([json.loads(x) for x in out.splitlines()], [11, "cE", 12, "cG", 13, "cR", 14, "cA"])
        rc, _, err = self.call("ask", "splitparts", "bad")
        self.assertEqual(rc, 2)
        self.assertIn("bad", err)

    def test_landedrefs_merges_sources_ties_and_validates_refs(self):
        """Bug caught: landedrefs lost archived or retried landings, reversed equal-timestamp precedence, dropped
        malformed SHAs before max_by(.time), scanned all landed rows, or accepted malformed refs JSON."""
        s_end, s_ret, s_act, s_bad = "1" * 40, "2" * 40, "3" * 40, "not-hex"
        self._write_ended([
            line("landed", card="cE", issue=1, time="2026-11-01T00:00:00Z", sha=s_end),
            {"issue": 5, "step": "landed", "time": "2026-11-02T00:00:00Z", "sha": s_end},
            line("landed", card="cOther", issue=99, time="2026-11-05T00:00:00Z", sha=s_end),
        ])
        retried_rows = [
            line("landed", card="cR", issue=1, time="2026-11-01T00:00:00Z", sha=s_ret),
            line("landed", card="cCard", issue=0, time="2026-11-02T00:00:00Z", sha=s_ret),
        ]
        active_rows = [
            line("landed", card="cA", issue=1, time="2026-11-01T00:00:00Z", sha=s_act),
            line("landed", card="cBad", issue=2, time="2026-11-03T00:00:00Z", sha=s_bad),
        ]
        self.assertEqual(self.call("append", "retried", data="".join(state.dumps(r) + "\n" for r in retried_rows).encode())[0], 0)
        rc, _, err = self.call("append", "cards", data="".join(state.dumps(r) + "\n" for r in active_rows).encode())
        self.assertEqual(rc, 0, err)
        refs = json.dumps([1, 2, 5, "cCard"])
        rc, out, err = self.call("ask", "landedrefs", refs)
        self.assertEqual(rc, 0, err)
        self.assertIn("rebuilt the ended pick index", err)
        got = [json.loads(x) for x in out.splitlines()]
        self.assertEqual(got, [
            {"card": "cE", "issue": 1, "sha": s_end, "time": "2026-11-01T00:00:00Z", "step": "landed"},
            {"card": None, "issue": 5, "sha": s_end, "time": "2026-11-02T00:00:00Z", "step": "landed"},
            {"card": "cR", "issue": 1, "sha": s_ret, "time": "2026-11-01T00:00:00Z", "step": "landed"},
            {"card": "cCard", "issue": 0, "sha": s_ret, "time": "2026-11-02T00:00:00Z", "step": "landed"},
            {"card": "cA", "issue": 1, "sha": s_act, "time": "2026-11-01T00:00:00Z", "step": "landed"},
            {"card": "cBad", "issue": 2, "sha": s_bad, "time": "2026-11-03T00:00:00Z", "step": "landed"},
        ])
        rc, out, err = self.call("ask", "landedrefs", refs)
        self.assertEqual((rc, err), (0, ""))
        self.assertEqual([json.loads(x) for x in out.splitlines()], got)
        self.assertEqual(self.call("ask", "landedrefs", "[]"), (0, "", ""))
        for bad in ("{", "{}", "[true]", "[1.5]"):
            rc, _, err = self.call("ask", "landedrefs", bad)
            self.assertEqual(rc, 2, f"landedrefs {bad!r}")
            self.assertTrue(err, f"landedrefs {bad!r} printed no error")
        with contextlib.closing(state.connect(self.folder)) as db:
            plan_c = " | ".join(r[3] for r in db.execute(
                "EXPLAIN QUERY PLAN SELECT line FROM cards WHERE +step = 'landed' AND (issue IN (?, ?) OR card IN (?)) ORDER BY n",
                (1, 2, "cCard")))
            plan_p = " | ".join(r[3] for r in db.execute(
                "EXPLAIN QUERY PLAN SELECT card, issue, extra FROM pickhist WHERE source = 'ended' AND issue IN (?, ?) AND extra IS NOT NULL "
                "UNION SELECT card, issue, extra FROM pickhist WHERE source = 'ended' AND card IN (?) AND extra IS NOT NULL",
                (1, 2, "cCard")))
        self.assertIn("cards_issue", plan_c)
        self.assertIn("cards_card", plan_c)
        self.assertNotIn("cards_step", plan_c)
        self.assertIn("sqlite_autoindex_pickhist_1", plan_p)
        self.assertIn("pickhist_card", plan_p)


if __name__ == "__main__":
    unittest.main()

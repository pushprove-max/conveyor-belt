# SPDX-License-Identifier: Apache-2.0
"""The snapshot's held issues whose card landed and that stay open for unmet Done-when items (open.held landedOpen and
the card reason's open, pylib/snapshot/snapopen.py), which `foreman status` and the Board show as "landed, open for
<n> item(s)", apart from the issues that wait for the owner. Run by conveyor/unit/unit.sh when the module below
changes, or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_landedopen.py."""
# unit: conveyor/pylib/snapshot/snapopen.py
import importlib
import os
import sys
import types
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
snapopen = importlib.import_module("pylib.snapshot.snapopen")


def row(n, step="landed", card=None, **x):
    """A card row of issue n as rows.jq makes it, ended at step; x its x fields (open: rows.jq's count)."""
    return {"card": card or f"c{n}", "issue": n, "step": step, "result": "ok", "x": x}


def held(rows, mine=()):
    """open.held of the open issues the rows name (each held, none queued), with the owner's holds mine, by issue."""
    nums = sorted({r["issue"] for r in rows})
    i = {"iss": [{"number": n, "title": f"t{n}", "labels": [], "body": ""} for n in nums], "ua": [], "q": {"order": []},
         "fu": "follow-up", "builtl": "built", "nobenefit": "no live benefit", "ow": [], "prio": ["P0", "P1", "P2"],
         "shuts": ["shut", "owner shut", "engine shut"], "soff": [], "rb": {}}
    s = types.SimpleNamespace(i=i, c=rows, ctl={"held": list(mine)}, splits={}, tid={}, byis=lambda x: {})
    return {h["issue"]: h for h in snapopen.openpart(s)["held"]}


class LandedOpen(unittest.TestCase):
    # Bug it catches: an issue whose landed card left 2 Done-when items unmet showed only as "card landed", with the
    # issues that wait for the owner; its row now says landedOpen 2 and its card reason open 2.
    def test_landed_with_two_open_items(self):
        h = held([row(31, open=2)])[31]
        self.assertEqual((h["landedOpen"], h["reasons"]), (2, [{"kind": "card", "step": "landed", "card": "c31", "open": 2}]))

    # Bug it catches: an issue that also waits for the owner (their hold), or whose card is not pushed yet (shown as
    # Landed, not pushed), moved out of those lists; one with no open count, a closed card's count, or an older card's
    # count under a newer landed card with none (stale) read as landed and open.
    def test_odd_data_gives_no_landed_open(self):
        hs = held([row(33, open=1), row(34, open=1, after="wait"), row(35, step="closed", open=3), row(36),
                   row(37, card="c37a", open=2), row(37, card="c37b")], mine=[33])
        self.assertEqual({n: h["landedOpen"] for n, h in hs.items()}, {33: None, 34: None, 35: None, 36: None, 37: None})
        self.assertEqual([w.get("open") for w in hs[33]["reasons"] if w["kind"] == "card"], [1], "the owner's held issue keeps the count on its card reason")
        self.assertEqual([w.get("open") for n in (35, 36, 37) for w in hs[n]["reasons"]], [None, None, None])

    # Bug it catches: an open count of another shape (zero, a text, true) read as items unmet.
    def test_open_of_another_shape_is_none(self):
        hs = held([row(41, open=0), row(42, open="2"), row(43, open=True)])
        self.assertEqual({n: (h["landedOpen"], "open" in h["reasons"][0]) for n, h in hs.items()}, {41: (None, False), 42: (None, False), 43: (None, False)})


if __name__ == "__main__":
    unittest.main()

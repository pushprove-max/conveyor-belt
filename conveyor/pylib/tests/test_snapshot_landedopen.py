# SPDX-License-Identifier: Apache-2.0
"""The snapshot's held issues whose card landed and that stay open for unmet Done-when items (open.held landedOpen and
the card reason's open, pylib/snapshot/snapopen.py), which `foreman status` and the Board show as "landed, open for
<n> item(s)", apart from the issues that wait for the owner; and the owner's hold of a new issue that no one released
(its you reason's new), which the Board shows as "New, not released". Run by conveyor/unit/unit.sh when the module below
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
snapdefs = importlib.import_module("pylib.snapshot.snapdefs")
partsfx = importlib.import_module("pylib.tests.partsfx")


def row(n, step="landed", card=None, **x):
    """partsfx.row() of issue n, ended at step with result ok whatever the step (a closed card's too)."""
    return {**partsfx.row(n, step, card, **x), "result": "ok"}


def part(rows, mine=(), **ctl):
    """open of the open issues the rows name (none queued), with the owner's holds mine and the control record's other
    keys ctl."""
    nums = sorted({r["issue"] for r in rows})
    i = {"iss": [{"number": n, "title": f"t{n}", "labels": [], "body": ""} for n in nums], "ua": [], "q": {"order": []},
         "fu": "follow-up", "builtl": "built", "nobenefit": "no live benefit", "ow": [], "prio": ["P0", "P1", "P2"],
         "shuts": ["shut", "owner shut", "engine shut"], "soff": [], "rb": {}}
    s = types.SimpleNamespace(i=i, c=rows, ctl={**ctl, "held": list(mine)}, splits={}, tid={}, byis=lambda x: {})
    return snapopen.openpart(s)


def held(rows, mine=(), **ctl):
    """open.held of the open issues the rows name (each held, none queued), with the owner's holds mine and the control
    record's other keys ctl, by issue."""
    return {h["issue"]: h for h in part(rows, mine, **ctl)["held"]}


def pushed(n, issue, **x):
    """Card row of issue n, landed and pushed, whose issue line has result issue, with x.after as Snap.afterof() works it out."""
    r = row(n, log=[{"step": "pushed", "result": "ok", "time": "2026-12-01T00:00:00Z"}, {"step": "issue", "result": issue}], **x)
    me = object.__new__(snapdefs.Snap)  # the inputs afterof() reads alone, with no records to build the rest from
    me.h, me.un, me.ctl, me.i = {"time": "2026-12-01T01:00:00Z", "unpushed": []}, [], {}, {"wait": 600}
    r["x"]["after"] = me.afterof(r)
    return r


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

    # Bug it catches: GitHub refused dwkept()'s comment on the unmet items (issue fail), and afterof() read it as a
    # failed close (issuefail): the issue went on the belt and out of open.held, so neither view showed it landed and
    # open. A card that closes its issue (no open items) still shows a failed close on the belt.
    def test_refused_comment_keeps_the_issue_landed_and_open(self):
        rows = [pushed(51, "fail", open=2), pushed(52, "fail"), pushed(53, "ok", open=1)]
        self.assertEqual([r["x"]["after"] for r in rows], [None, "issuefail", None])
        o = part(rows)
        self.assertEqual(({h["issue"]: h["landedOpen"] for h in o["held"]}, o["split"]["belt"]), ({51: 2, 53: 1}, 1))

    # Bug it catches: an issue whose pushed card left 2 items unmet, and nothing else holds, was counted as held by a
    # label or skipped by a rule (split.labelOrRule); it now counts in split.landedOpen. One the owner also holds, a
    # landed card with no open items and one not pushed yet count as before (labelOrRule, labelOrRule, landed).
    def test_split_counts_landed_open_apart(self):
        self.assertEqual(part([row(61, open=2)])["split"], {"queued": 0, "you": 0, "labelOrRule": 0, "landed": 0, "landedOpen": 1, "belt": 0})
        self.assertEqual(part([row(61, open=2), row(62, open=2), row(63), row(64, open=1, after="wait")], mine=[62])["split"],
                         {"queued": 0, "you": 0, "labelOrRule": 2, "landed": 1, "landedOpen": 1, "belt": 0})


class NewHeld(unittest.TestCase):
    # Bug it catches: a new issue that the pick held under the start rule (held and startSeen, adopted() in
    # lib/control.sh) with no release on record showed as "Held by you", as a hold the owner made. Its you reason now
    # says new. A hold made by hand (not in startSeen) and one with a release on record (a split's or ask's hold keeps
    # it) do not.
    def test_a_new_issue_held_at_the_pick_is_new_not_released(self):
        hs = held([row(71), row(72), row(73)], mine=[71, 72, 73], startSeen=[71, 73], released={"73": "2026-12-01T00:00:00Z"})
        you = {n: [w for w in h["reasons"] if w["kind"] == "you"] for n, h in hs.items()}
        self.assertEqual(you, {71: [{"kind": "you", "new": True}], 72: [{"kind": "you"}], 73: [{"kind": "you"}]})


if __name__ == "__main__":
    unittest.main()

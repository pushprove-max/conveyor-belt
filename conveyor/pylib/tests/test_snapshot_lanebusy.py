# SPDX-License-Identifier: Apache-2.0
"""The snapshot's queue.laneBusy (lanebusy(), pylib/snapshot/snapbelt.py): the kinds queued that wait only because every
lane that takes them holds a card on the belt. Run by conveyor/unit/unit.sh when the module below changes, or from the
repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_lanebusy.py."""
# unit: conveyor/pylib/snapshot/snapbelt.py
import importlib
import os
import sys
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
snapbelt = importlib.import_module("pylib.snapshot.snapbelt")

# The live case: 8 lanes, Card 1 to Card 4 take follow-ups, Card 5 to Card 8 do not; lending off.
LANES = [["followup", "issue"]] * 4 + [["release", "heal", "test", "issue"]] * 2 + [["red", "hand", "issue"]] * 2
CTL = {"cap": 8, "lanes": LANES, "laneLend": False}
QUEUED = [{"id": f"f{n}", "kind": "followup"} for n in range(1, 6)] + [{"id": 7, "kind": "issue"}]
ONE = [{"kind": "followup", "count": 5, "cards": ["f1", "f2", "f3", "f4", "f5"], "lanes": [1, 2, 3, 4]}]


def belt(*lanes, **x):
    """A follow-up card in progress on each lane given (its picked line's lane)."""
    return [{"card": f"c{n}", "result": "", "x": {"lane": n, "cardKind": "followup", **x}} for n in lanes]


def busy(ctl=CTL, queued=QUEUED, cs=None, gone=(), cap0=6, mx=100):
    return snapbelt.lanebusy(ctl, cap0, mx, queued, belt(1, 2, 3, 4) if cs is None else cs, list(gone))


class LaneBusy(unittest.TestCase):
    def test_open_lane_keeps_followups_out_of_unserved(self):
        for ctl in ({"cap": 2, "lanes": [["issue"], []]}, {"lanes": [["issue"], ["issue"]]}):
            with self.subTest(control=ctl):
                self.assertEqual(snapbelt.unserved(ctl, 6, 100, QUEUED), [])

    # Bug it catches: 5 follow-ups waited for Card 1 to Card 4 to end while Card 5 to Card 8 sat free, and the snapshot
    # gave no reason, so a Foreman reported the project's own lane setting as a plugin fault. The queued issue (#7),
    # which a free lane takes, is not named.
    def test_live_case_names_followup_lanes(self):
        self.assertEqual(busy(), ONE)

    # Bug it catches: a kind named busy while lending lets a free lane start it, so the reason would be false.
    def test_lending_on_names_none(self):
        self.assertEqual(busy(ctl={**CTL, "laneLend": True}), [])

    # Bug it catches: a kind named busy while one of its lanes is free: a card that ended (result set) or that landed
    # (after set, beltrow() gives it no lane) does not hold its lane, and an absent card leaves it free too.
    def test_one_lane_free_names_none(self):
        for cs, why in ((belt(1, 2, 4), "Card 3 empty"), (belt(1, 2, 4) + [{"card": "c3", "result": "ok", "x": {"lane": 3}}], "Card 3's card ended"),
                        (belt(1, 2, 4) + belt(3, after="push"), "Card 3's card landed")):
            self.assertEqual(busy(cs=cs), [], why)

    # Bug it catches: an open lane (one that names no kind, or past the record's list at the cap) was left out of the
    # lanes that take the kind, so a free open lane did not stop the reason; when it is busy, it is named.
    def test_open_lane_counts(self):
        self.assertEqual(busy(ctl={**CTL, "lanes": LANES[:4] + [[]] + LANES[5:]}), [])
        self.assertEqual(busy(ctl={**CTL, "lanes": LANES[:4] + [[]] + LANES[5:]}, cs=belt(1, 2, 3, 4, 5)), [{**ONE[0], "lanes": [1, 2, 3, 4, 5]}])
        self.assertEqual(busy(ctl={"cap": 5, "lanes": LANES[:4]}), [], "Card 5 past the list is open and free")
        self.assertEqual(busy(ctl={"cap": 8, "lanes": LANES}, mx=4), [], "Cards 5 to 8 past the lanes limit are open and free")

    # Bug it catches: a lane saved past the cap (kept in the record, but no lane the pick uses) turned the reason on,
    # so with the cap at 2, Card 1 and Card 2 open and busy and only Card 3 naming followup, follow-ups were named busy.
    def test_lane_past_cap_names_none(self):
        self.assertEqual(busy(ctl={"cap": 2, "lanes": [[], [], ["followup"]]}, cs=belt(1, 2)), [])

    # Bug it catches: a reason given with no lanes in force (no record, no lanes, all lanes open, a cap under 2) or
    # with nothing of the kind queued, or a kind named both unserved and busy.
    def test_no_lanes_or_queue_names_none(self):
        for ctl in (None, {}, {"cap": 8}, {"cap": 8, "lanes": [[]] * 8}, {**CTL, "cap": 1}):
            self.assertEqual(busy(ctl=ctl), [], ctl)
        self.assertEqual(busy(ctl={"lanes": LANES}, cap0=1), [], "no cap in the record and a default cap of 1")
        self.assertEqual(busy(queued=[]), [])
        self.assertEqual(busy(gone=[{"kind": "followup", "count": 5, "cards": []}]), [])

    # Bug it catches: two busy kinds merged into one item, or their cards mixed. Card 1 to Card 4 also take test cards
    # here, and Card 5 to Card 8 do not.
    def test_two_kinds_one_item_each(self):
        ln = [["followup", "test"]] * 4 + [["release", "heal", "issue"]] * 2 + LANES[6:]
        got = busy(ctl={**CTL, "lanes": ln}, queued=QUEUED + [{"id": "t1", "kind": "test"}])
        self.assertEqual(got, ONE + [{"kind": "test", "count": 1, "cards": ["t1"], "lanes": [1, 2, 3, 4]}])


if __name__ == "__main__":
    unittest.main()

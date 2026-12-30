# SPDX-License-Identifier: Apache-2.0
"""The snapshot's parts done of a parent (open.umbrellas done, notClosed and built of the record snapmain.out() gives,
snapopen.partbuilt()): which landed parts still open on GitHub count as done. Run by conveyor/unit/unit.sh when a
module below changes, or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_partsdone.py."""
# unit: conveyor/pylib/snapshot/rowsio.py
# unit: conveyor/pylib/snapshot/snapopen.py
# unit: conveyor/pylib/snapshot/snapmain.py
import importlib
import os
import sys
import types
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
partsfx = importlib.import_module("pylib.tests.partsfx")
row = partsfx.row
rowsio = importlib.import_module("pylib.snapshot.rowsio")
snapopen = importlib.import_module("pylib.snapshot.snapopen")


class PartsDone(unittest.TestCase):
    # Bug it catches: a part whose card landed with a Done-when item unmet (75), and no card of it open, was left out
    # of the done count, though a part counts as done when its card landed and no card of it is open.
    def test_landed_with_unmet_items_counts_done(self):
        u = partsfx.parent([row(75, open=1), row(76)], closed=[])
        self.assertEqual((u["done"], u["notClosed"]), (2, 2))

    # Bug it catches: with Land as pr, a part (78) whose filed follow-up issue (91) also landed stayed not done while
    # that issue waits for its pull request to merge, though no card of the part is open. One whose follow-up issue
    # (90) has no landed card (77) stays not done.
    def test_landed_follow_up_issue_still_open_counts_done(self):
        u = partsfx.parent([row(77, followups=[90]), row(78, followups=[91]), row(91)], closed=[], more=[90, 91])
        self.assertEqual((u["done"], u["notClosed"]), (1, 1))

    # Bugs it catches: (#3111) with Land as pr, a part whose card landed stays open until its pull request is merged,
    # and the parent counted only its closed parts: 3 of 9 done while 8 were built; the one on the belt (83) is not
    # done. And the Board labelled a done part still open on GitHub "waiting" once Landed today dropped it, as the
    # snapshot gave the count but not which parts it counts. built names them: the open parts done counts, in the
    # record the snapshot writes (snapmain.out(), through partsfx.parent()), so a record that drops built fails here.
    def test_built_names_the_open_parts_done_counts(self):
        u = partsfx.nine()
        self.assertEqual((u["done"], u["all"], u["notClosed"], u["inFlight"], u["built"]),
                         (8, 9, 5, [83], ["#75", "#76", "#77", "#81", "#82"]))

    # Bug it catches: a part whose card landed counted as done while a card of it was still open: its review follow-up
    # card (75), or the follow-up issue its card filed (77). Once the follow-up card landed (76), the part is done.
    def test_open_follow_up_keeps_the_part_not_done(self):
        fus = [{"id": "t1", "card": "c-t1", "label": "Review follow-up of #75", "parent": 75},
               {"id": "t2", "card": "c-t2", "label": "Review follow-up of #76", "parent": 76}]
        u = partsfx.parent([row(75), row(76), row(77, followups=[90]), row(0, card="c-t2")], closed=[], more=[90], fus=fus)
        self.assertEqual((u["done"], u["notClosed"]), (1, 1))

    # Bug it catches (#3181): a split slice the owner dropped as moved out (`shut <card id> --moved`, marked movedOut
    # by rowsio.withlive()) was read as landed in sliceCards, so the Board said each slice landed. It is ended:
    # not landed and not waited for; a slice shut plainly stays shut.
    def test_moved_out_slice_is_ended_not_landed(self):
        mv, own = "moved out of its issue by the owner: not built", "shut by the owner"
        c = rowsio.withlive([{"issue": 5, "card": "c1-5", "step": "split", "x": {"split": {"cards": ["ca", "cb"]}}},
                             {"issue": 0, "card": "ca", "step": "closed", "reason": own},
                             {"issue": 0, "card": "ca", "step": "closed", "reason": mv},
                             {"issue": 0, "card": "cb", "step": "closed", "reason": own}],
                            [], {}, {}, {}, {}, {}, {}, mv)
        s = types.SimpleNamespace(splits={"5": ["ca", "cb"]}, tid={}, c=c,
                                  i={"shuts": ["shut", own, "shut by the engine"], "soff": []})
        self.assertEqual(snapopen.slicecards(s, 5), [{"card": "ca", "state": "ended"}, {"card": "cb", "state": "ended"}])

    # Bug it catches (#4583): sliceCards omitted the slice's title (needed when a slice landed on an earlier day and is
    # absent from Landed Today) and omitted the retried card id (now), so Umbrellas could not show names or act on
    # retried slice cards. Exercised through snapmain.out().
    def test_slice_cards_include_title_and_retried_now_through_snapmain(self):
        snapfix = importlib.import_module("pylib.tests.snapfix")
        snapmain = importlib.import_module("pylib.snapshot.snapmain")
        split = {"cards": ["c-land", "c-retry", "c-queued"], "filed": []}
        cards = [
            snapfix.card("c-parent", 10, "split", "2026-12-29T01:00:00Z", "2026-12-29T01:00:30Z", x={"split": split}),
            snapfix.card("c-parent", 10, "closed", "2026-12-29T01:00:00Z", "2026-12-29T01:01:00Z", reason="split"),
            snapfix.card("c-land", 0, "landed", "2026-12-29T01:30:00Z", "2026-12-29T02:00:00Z", title="Landed slice", sha="abc123"),
            snapfix.card("c-retry-2", 0, "build", "2026-12-30T02:00:00Z", None, title="Retried slice", x={"entry": "c-retry"}),
        ]
        i = snapfix.inputs(cards, [])
        i.update(cf={}, cp={})
        i["iss"] = [{"number": 10, "title": "Parent", "body": "", "labels": []}]
        i["tt"]["tid"] = {"c-retry": {"card": "c-retry-2", "all": ["c-retry", "c-retry-2"]}}
        i["tt"]["queued"] = [{"id": "c-queued", "title": "Queued slice", "body": "", "held": True}]
        out = snapmain.out(i)
        parent = next(h for h in out["open"]["held"] if h["issue"] == 10)
        self.assertEqual(parent["sliceCards"], [
            {"card": "c-land", "state": "landed", "title": "Landed slice"},
            {"card": "c-retry", "state": "waiting", "now": "c-retry-2", "title": "Retried slice"},
            {"card": "c-queued", "state": "waiting", "title": "Queued slice"},
        ])


if __name__ == "__main__":
    unittest.main()

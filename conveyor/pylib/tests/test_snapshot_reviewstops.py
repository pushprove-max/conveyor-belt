# SPDX-License-Identifier: Apache-2.0
"""The snapshot's reviewStops (snapcost.reviewstops()): why the last 50 cards that ended their reviews ended them, from
the stop of each card's last review line, on review lines read from record lines by the snapshot's own reader
(rowsio.judgedline()); and its packReviews (parts.reviewset()). The whole record's is in test_snapshot_assemble.py (ReviewStops). Run by conveyor/unit/unit.sh
when a module named below changes, or from the repository's root:
python3 -S -m unittest conveyor/pylib/tests/test_snapshot_reviewstops.py."""
# unit: conveyor/pylib/snapshot/snapcost.py
# unit: conveyor/pylib/snapshot/rowsio.py
# unit: conveyor/pylib/snapshot/parts.py
import calendar
import importlib
import json
import os
import sys
import time
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
rowsio = importlib.import_module("pylib.snapshot.rowsio")
snapcost = importlib.import_module("pylib.snapshot.snapcost")
parts = importlib.import_module("pylib.snapshot.parts")
facts = importlib.import_module("pylib.snapshot.facts")

T0 = calendar.timegm((2026, 11, 1, 0, 0, 0))
ZERO = {"go": 0, "newP2": 0, "maxReviews": 0, "repeat": 0, "other": 0}


def review(card, sec, stop=None, res="NO-GO"):
    """A review line of the records; with stop, the line that ended the card's reviews (loopstop(), lib/card.sh)."""
    return json.dumps({"card": card, "issue": int(card[1:]), "step": "review", "time": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(T0 + sec)),
                       "result": res, **({"stop": stop, "pass": 1, "rounds": 0} if stop else {})}, separators=(",", ":"))


def stops(*parts):
    """reviewStops of the record lines of each part (archive, set aside, live), as snaptail.tail() joins them."""
    return snapcost.reviewstops([x for p in parts for x in rowsio.judgedline(p)])


class ReviewStops(unittest.TestCase):

    def test_last_fifty_cards_counted(self):
        """Bug caught: reviewStops counts every card of the history, or the first 50 in place of the last 50: 55
        cards end their reviews in turn, the 5 oldest by repeat; only the 50 newest (all go) are counted."""
        lines = [review(f"c{i}", i * 600, "repeat" if i <= 5 else "go") for i in range(1, 56)]
        self.assertEqual(stops(lines), {**ZERO, "go": 50})

    def test_last_review_line_of_each_card(self):
        """Bug caught: each review line counts, or the first one of a card does: c1's first review ended nothing
        (a fix round), its second ended on new-p2; c2's ended on max-reviews; each card counts once, by its last
        line. Each of the four other stops counts as other."""
        lines = [review("c1", 60), review("c1", 180, "new-p2"), review("c2", 60, "max-reviews")]
        lines += [review(f"c{i}", 60, s) for i, s in enumerate(("rebased", "test-fix", "lint-fix", "land"), 3)]
        self.assertEqual(stops(lines), {**ZERO, "newP2": 1, "maxReviews": 1, "other": 4})

    def test_cards_of_one_second_same_whatever_file_holds_them(self):
        """Bug caught: two cards that end their reviews in one second were ordered by their lines' place in the joined
        list, so the archive or `retry` moving c1's go out of the live file, while c9's repeat stays live, flipped the
        50-card cutoff from 50 go to 49 go and 1 repeat. Cards of one second are ordered by card id (c9 after c1)
        wherever their lines are. Of one card's two lines in one second, the later written still counts (c8: repeat,
        then go, across the archive and the live file)."""
        go, rep = review("c1", 0, "go", "GO"), review("c9", 0, "repeat")
        newer = [review(f"c{i}", i * 60, "go", "GO") for i in range(100, 149)]
        want = {**ZERO, "go": 49, "repeat": 1}
        for name, parts in (("both live", ([], [], [rep, go, *newer])), ("go archived", ([go], [], [rep, *newer])),
                            ("go set aside", ([], [go], [rep, *newer])), ("repeat archived", ([rep], [], [go, *newer]))):
            with self.subTest(name):
                self.assertEqual(stops(*parts), want)
        self.assertEqual(stops([review("c8", 0, "repeat")], [review("c8", 0, "go", "GO")]), {**ZERO, "go": 1})

    def test_cards_that_did_not_end_their_reviews(self):
        """Bug caught: a card still in its review loop (its last review has no stop, though an earlier one had), a
        line with no time or card, a stop no engine writes, or no lines at all count, or break the snapshot."""
        self.assertEqual(snapcost.reviewstops([]), ZERO)
        odd = [None, {"step": "review"}, {"step": "review", "card": "c7", "stop": "go"}, {"step": "picked", "card": "c6", "time": "t", "stop": "go"},
               {"step": "review", "card": "c5", "time": "2026-11-01T00:00:00Z", "stop": "later"}]
        self.assertEqual(snapcost.reviewstops(odd), ZERO)
        self.assertEqual(stops([review("c1", 60, "go", "GO"), review("c1", 180)]), ZERO)

    def test_cold_warm_fix_stop_from_loopend_line(self):
        """Bug caught (review of #2903, F1): review 1's line, with no stop, is written before its warm-only fix round
        waits for the model API; the session goes cold there, so cardfix() ends the loop as new-p2 and writes a
        loopend line with that stop (lib/card.sh). The card was left out of newP2 when it had no filed line (it blocked
        at the approval gate): c1, with no filed line, counts as newP2. A loopend line before the card's last review
        (c2: a review followed it) changes nothing; a loopend line alone (c3, its review set aside) counts."""
        end = lambda c, sec: json.dumps({"card": c, "issue": int(c[1:]), "step": "loopend", "time": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(T0 + sec)),
                                         "result": "ok", "stop": "new-p2", "pass": 1, "rounds": 0})
        self.assertEqual(stops([review("c1", 60), end("c1", 400)]), {**ZERO, "newP2": 1})
        self.assertEqual(stops([end("c2", 30), review("c2", 60)]), ZERO)
        self.assertEqual(stops([review("c3", 60)], [end("c3", 61)]), {**ZERO, "newP2": 1})


class Pack:
    """Facts of a pack whose fields are got (packget, as Facts.get gives them: the schema's default already in place
    of a field left out); bad: the pack fails its check."""

    def __init__(self, got=None, bad=False):
        self.got, self.bad = got or {}, bad

    def get(self, field):
        if self.bad:
            raise facts.PackError("conveyor pack: the pack fails its check")
        return self.got[field]


class PackReviews(unittest.TestCase):
    """The snapshot's packReviews (parts.reviewset()), the review rules in force where the control record sets none,
    which the Rules tab's Reviews rows press."""

    def test_pack_values(self):
        """Bug caught: a field read from another key, or minReviews and maxReviews swapped, so the Rules tab presses
        another number than the one the engine reviews by."""
        p = Pack({"review.maxReviews": 6, "review.minReviews": 2, "review.minorStop": False})
        self.assertEqual(parts.reviewset(p), {"max": 6, "min": 2, "minorStop": False})

    def test_pack_that_fails(self):
        """Bug caught: a pack that fails its check breaks the whole snapshot, in place of a null packReviews."""
        self.assertIsNone(parts.reviewset(Pack(bad=True)))


if __name__ == "__main__":
    unittest.main()

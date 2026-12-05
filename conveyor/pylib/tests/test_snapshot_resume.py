# SPDX-License-Identifier: Apache-2.0
"""The snapshot's metrics.resume and metrics.warm (resumeroll() of jq/metrics.jq and of pylib/snapshot/snapcost.py,
given by snapcost.metrics()): the fixes that resumed the review's session against the cold ones, the lost resumes,
and each paid keep-warm ping paired with its card's next fix. Run by conveyor/unit/unit.sh when a module named below
changes, or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_resume.py."""
# unit: conveyor/pylib/snapshot/metrics.py
# unit: conveyor/pylib/snapshot/snapcost.py
import contextlib
import importlib
import os
import sys
import types
import unittest
from unittest import mock

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
snapcost = importlib.import_module("pylib.snapshot.snapcost")
jqv = importlib.import_module("pylib.snapshot.jqv")
snapfix = importlib.import_module("pylib.tests.snapfix")
enc = jqv.enc


def st(step, usd=None, **kw):
    """A card row's step as rows.jq writes it (usd added by the prices): usd None is a step with no price."""
    return {"step": step, "time": "2026-11-10T01:00:00Z", **({} if usd is None else {"usd": usd}), **kw}


# A warm line comes before its review's line (cardreview() stops the pings before the review line is written).
# cW: a ping then a fix that resumed (the ping is used); a ping, an unpriced ping, then a fix whose resume was lost
# (both unused: that fix ran cold); a last ping, then a GO review with no fix after it (unused).
# cC: one cold fix with no price and no ping. cN: no steps (null). cE: steps [].
CW = {"card": "cW", "steps": [st("build", 2), st("warm", 0.1), st("review", 1, result="NO-GO"), st("fix", 1, resumedFix=True),
                              st("warm", 0.2), st("warm"), st("review", 1, result="NO-GO"), st("fix", 2, resumeLost=True),
                              st("warm", 0.05), st("review", 1, result="GO")]}
CARDS = [CW, {"card": "cC", "steps": [st("review", 1, result="NO-GO"), st("fix")]}, {"card": "cN", "steps": None}, {"card": "cE", "steps": []}]
WANT = {"resume": {"fixes": 3, "resumedFix": 1, "cold": 2, "resumeLost": 1, "resumedFixRate": 0.333, "warmUsd": 1, "coldUsd": 2, "leftOut": 1},
        "warm": {"pings": 4, "used": 1, "unused": 3, "usedUsd": 0.1, "unusedUsd": 0.25, "leftOut": 1}}
NONE = {"resume": {"fixes": 0, "resumedFix": 0, "cold": 0, "resumeLost": 0, "resumedFixRate": None, "warmUsd": 0, "coldUsd": 0, "leftOut": 0},
        "warm": {"pings": 0, "used": 0, "unused": 0, "usedUsd": 0, "unusedUsd": 0, "leftOut": 0}}


def jq(cards):
    return snapfix.jq(snapfix.source("jq/metrics.jq") + " resumeroll(.)", cards)


class Roll(unittest.TestCase):
    def test_cold_warm_lost_and_pings(self):
        """Bug caught: a cold fix counted as resumed (or a resumed one as cold), a lost resume not counted, a ping
        paired with any fix of its card, not the next one (cW's second ping would read as used, as cW's first fix
        resumed), a
        ping before a GO review counted as used, or an unpriced fix or ping dropped from leftOut. The jq and the
        Python give the same JSON text."""
        got = snapcost.resumeroll(CARDS)
        self.assertEqual(got, WANT, "the Python rollup of the fixture")
        self.assertEqual(jq(CARDS), enc(got), "jq/metrics.jq's resumeroll() differs from the Python's (the jq's second)")

    def test_no_fix_and_no_ping(self):
        """Bug caught: a window with no fix gives a rate of 0 (read as every fix cold) or stops: the rate is null."""
        cards = CARDS[2:]
        self.assertEqual(snapcost.resumeroll(cards), NONE)
        self.assertEqual(jq(cards), enc(NONE))

    def test_a_ping_pairs_with_its_own_cards_fix(self):
        """Bug caught: the steps of two cards read as one list, so a ping that ended one card (its review said GO)
        paired with the next card's resumed fix and read as used."""
        cards = [{"card": "a", "steps": [st("warm", 0.1)]}, {"card": "b", "steps": [st("fix", 1, resumedFix=True)]}]
        got = snapcost.resumeroll(cards)
        self.assertEqual((got["warm"]["used"], got["warm"]["unused"]), (0, 1), got)
        self.assertEqual(jq(cards), enc(got))


class Snapshot(unittest.TestCase):
    def test_metrics_gives_the_7_days_cards_rollup(self):
        """Bug caught: the snapshot's metrics had no resume or warm, or rolled up cards outside the 7 days: a card that
        ended before them (cOld) or one still open (cOpen, no endAt), each with a resumed fix and a used ping that
        would raise the counts. The other parts of metrics are stubbed: this case is of resume and warm alone."""
        end = {"x": {"endAt": "2026-11-09T12:00:00Z"}}
        cw = {**CW, **end}
        old = {"card": "cOld", "x": {"endAt": "2026-10-01T12:00:00Z"}, "steps": [st("warm", 1), st("fix", 1, resumedFix=True)]}
        opn = {"card": "cOpen", "x": {}, "stepAt": "2026-11-10T11:00:00Z", "steps": [st("warm", 1), st("fix", 1, resumedFix=True)]}
        s = types.SimpleNamespace(i={"day": "2026-11-10", "since": "2026-11-04", "prev": "2026-10-28", "smp": [], "pu": [], "every": 60, "t0d": 0,
                                     "t0w": 0, "t0p": 0, "bwhy": {}, "yes": "", "shuts": []},
                                  h={"time": "2026-11-10T12:00:00Z"}, all0=[cw, old, opn], waits=[], ctl=None, laterk={})
        # The end times are at noon UTC: each falls on the same side of the 7 days in any time zone.
        with contextlib.ExitStack() as es:
            for n in ("totals", "days", "slots", "blockedspend", "splitgroups", "splitoutcome", "projection"):
                es.enter_context(mock.patch.object(snapcost, n, return_value={}))
            es.enter_context(mock.patch.object(snapcost, "rates", return_value={"h24": {}}))
            m = snapcost.metrics(s)
        # cW's alone: WANT less cC's cold fix with no price.
        want = {"resume": {**WANT["resume"], "fixes": 2, "cold": 1, "resumedFixRate": 0.5, "leftOut": 0}, "warm": WANT["warm"]}
        self.assertEqual({"resume": m.get("resume"), "warm": m.get("warm")}, want, "the snapshot's metrics.resume and metrics.warm")


if __name__ == "__main__":
    unittest.main()

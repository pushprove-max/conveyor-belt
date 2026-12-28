# SPDX-License-Identifier: Apache-2.0
"""The cards of the snapshot's needsYou (needsyou(), pylib/snapshot/snapneeds.py) give no paths: the evidence file
links under a card that needs the owner are gone (#3071), and no reader of those paths is left. Run by
conveyor/unit/unit.sh when a module named below changes, or from the repository's root:
python3 -S -m unittest conveyor/pylib/tests/test_snapshot_paths.py."""
# unit: conveyor/pylib/snapshot/snapneeds.py
import importlib
import os
import sys
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
needs = importlib.import_module("pylib.snapshot.snapneeds")

YES = "needs a yes: "
# A card's log as an older engine's snapshot read it to give paths: a failed Test step's file and a review finding at
# a file and line, each of which paths() named.
LOG = [{"step": "test", "result": "fail", "failures": {"of": 1, "files": [{"file": "t/a.test.sh", "cases": [], "at": "t/a.test.sh:4"}]}},
       {"step": "review", "result": "NO-GO", "tail": "[P1] lib/a.sh:12 a finding"}, {"step": "blocked", "result": "blocked"}]


def card(n, **kw):
    return {"card": n, "issue": 7, "title": "t", "result": "blocked", "step": "blocked", "reason": "it failed", "x": {"log": LOG}, **kw}


class S:
    """The parts of the snapshot's state needsyou() reads, with one card of each kind: an ask, one waiting for a yes,
    one blocked and the last unpushed card of a failing push."""

    def __init__(self):
        self.i: dict = {"yes": YES, "lintyes": "lint policy needs a yes: ", "allp": {"c2": ["a.txt"]}, "shots": {}, "onm": [], "eng": None,
                  "tr": None, "np": None, "iss": None, "q": None, "shuts": ["shut", "owner shut", "engine shut"]}
        pending = [{"card": "c4", "issue": 7}]
        self.h: dict = {"time": "2026-12-07T00:00:00Z", "pushFails": 2, "unpushed": pending,
                  "pushError": {"kind": "transport", "cards": pending}}
        self.ctl, self.perr = None, None
        self.c = [card("c1", result="", step="decision", x={"log": LOG, "decision": {"question": "q?", "options": ["a", "b"]}}),
                  card("c2", reason=YES + "a visible change", x={"log": LOG, "visible": "yes: a visible change"}),
                  card("c3"), card("c4", result="ok", step="landed", x={"log": LOG})]
        self.parent = lambda c: None
        self.track = lambda c, p, rv=None: None
        self.umbrella = self.byof = self.times = lambda c: {}
        self.partof = lambda c, n: {}
        self.issmeta = lambda c: {}


class NoPaths(unittest.TestCase):
    def test_push_does_not_replace_approval_with_retry(self):
        s = S()
        for prefix in (YES, s.i["lintyes"]):
            fix = s.c[1]
            fix["reason"] = prefix + "changed policy"
            s.h["pushError"].update(kind="check", check="lint", fix={**fix, "state": "blocked"})
            rows = needs.needsyou(s, [])
            self.assertEqual([c["card"] for c in rows["waiting"]], ["c2"])
            self.assertEqual([c["card"] for c in rows["blocked"]], ["c3"])

    def test_no_card_of_needsyou_gives_paths(self):
        # Bug it catches: the snapshot still writes paths (test, log, changed, finding) on an ask, a card waiting for a
        # yes, a blocked card or the push item, though no view reads them.
        n = needs.needsyou(S(), [])
        got = {k: [c["card"] for c in n[k]] for k in ("asks", "waiting", "blocked")}
        self.assertEqual(got, {"asks": ["c1"], "waiting": ["c2"], "blocked": ["c3", "push"]})
        for k in ("asks", "waiting", "blocked"):
            for c in n[k]:
                self.assertNotIn("paths", c, f"{k} {c['card']}")
        # The files of a visible change stay: the Board's Needs you lists them (files.paths).
        self.assertEqual(n["waiting"][0]["files"], {"count": 1, "paths": ["a.txt"]})


if __name__ == "__main__":
    unittest.main()

# SPDX-License-Identifier: Apache-2.0
"""A flaky case's cards (flaky(), pylib/snapshot/parts.py): the entries a card's test step added that the Tests page
can fix, which the Health panel's Fix failures button reads; and the queue's kind of a flaky issue (cards.py). A whole
snapshot, assembled from a state folder and a cards folder (asmfix.py). Run by conveyor/unit/unit.sh when a module
named below changes, or from the repository's root: python3 -S -m unittest conveyor/pylib/tests/test_snapshot_flakycards.py."""
# unit: conveyor/pylib/snapshot/parts.py
# unit: conveyor/pylib/snapshot/assemble.py
# unit: conveyor/pylib/snapshot/cards.py
import importlib
import json
import os
import shutil
import sys
import tempfile
import unittest

CONVEYOR = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
if CONVEYOR not in sys.path:
    sys.path.insert(0, CONVEYOR)
asm = importlib.import_module("pylib.tests.asmfix")


def entry(case, card, t, **kw):
    return {"case": case, "source": card, "time": f"2026-11-10T{t}Z", "card": card, "issue": 5, **kw}


class FlakyCards(unittest.TestCase):
    def setUp(self):
        asm.putback(self)
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d, True)
        self.st, self.args = asm.fixture(d)

    def test_cards_counts_only_the_failures_the_tests_page_can_fix(self):
        """Bug caught: cards counted every entry with a card, so Health offered Fix failures where the Tests page had
        none to fix: an entry flakycard() added (a note: the case failed in the card and passed on main, the card's
        verdict, which fixable() leaves out), and one from before the Test history start (testsFrom). A card's own
        rerun entry after that start still counts."""
        asm.write(os.path.join(self.st, "control.json"), json.dumps({"testsFrom": "2026-11-10T04:00:00Z"}) + "\n")
        asm.write(os.path.join(self.st, "flaky.json"), json.dumps({"entries": [
            entry("t/a.test.sh: before", asm.OPEN, "03:00:00"),
            entry("t/b.test.sh: passed on main", asm.OPEN, "05:00:00", note="failed in the card, passed on main at aaaaaaaaaaaa; the card does not change its file"),
            entry("t/c.test.sh: rerun", asm.OPEN, "06:00:00")], "filed": []}) + "\n")
        rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        got = {x["case"]: (x["count"], x["cards"]) for x in json.loads(out)["flaky"]}
        self.assertEqual(got, {"t/a.test.sh: before": (1, 0), "t/b.test.sh: passed on main": (1, 0), "t/c.test.sh: rerun": (1, 1)}, out[:800])

    def test_lists_a_filed_bundle_member_whose_entries_aged_out(self):
        """Bug caught: the list held only the cases with entries, but flakyoff() (lib/flaky.sh) keeps a filed case off
        while its issue is open after its entries age out. So the Tests page's Put back (putBack(), parts/tests-runs.js)
        named only the newer case of the bundle issue and closed it for both."""
        asm.write(os.path.join(self.st, "flaky.json"), json.dumps({"entries": [entry("t/b.test.sh: newer", asm.OPEN, "06:00:00")],
            "filed": [{"case": "t/a.test.sh: aged", "issue": 5}, {"case": "t/b.test.sh: newer", "issue": 5}]}) + "\n")
        rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        got = {x["case"]: (x["issue"], x["off"]) for x in json.loads(out)["flaky"]}
        self.assertEqual(got, {"t/a.test.sh: aged": (5, True), "t/b.test.sh: newer": (5, True)}, out[:800])

    def test_queue_calls_a_flaky_issue_of_an_area_a_test_card(self):
        """Bug caught: the snapshot's queue (cardkind(), pylib/snapshot/cards.py) knew only the title "Flaky test: ", so
        a flaky issue bundled by area (flakyfile(), lib/flaky.sh: "Flaky tests: <area>") was a plain issue on the
        Board's lanes. Issue 11, the one the pick list holds, gets that title."""
        gh = next(a[len("github="):] for a in self.args if a.startswith("github="))
        asm.write(os.path.join(gh, "issues"), json.dumps([dict(x, title="Flaky tests: area:engine") if x["number"] == 11 else x for x in asm.ISSUES]))
        rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        self.assertEqual([(x["issue"], x["cardKind"]) for x in json.loads(out)["queue"]["order"]], [(11, "test")], out[:800])

    def test_cards_zero_for_file_marked_removed_on_tests_page(self):
        """Self-heals entry h7955103d75b3. Bug caught: Health still offered Fix failures for a test file the Tests page
        marks removed after a cleanup card deleted it, so clicking Fix failures only said the file is not there."""
        cards = [*asm.CARDS, asm.line(asm.LANDED, 4, "bugproof", "02:50:00",
                                      speed={"file": "t/del.test.sh", "before": 4, "after": 1, "fix": "deleted", "into": []})]
        asm.write(os.path.join(self.st, "cards.jsonl"), "".join(x + "\n" for x in cards))
        asm.write(os.path.join(self.st, "testactions", "filed.jsonl"),
                  json.dumps({"event": "filed", "file": "t/del.test.sh", "issue": 4, "time": "2026-11-10T01:00:00Z"}) + "\n")
        asm.write(os.path.join(self.st, "flaky.json"), json.dumps({"entries": [
            entry("t/del.test.sh: gone", asm.OPEN, "05:00:00"),
            entry("t/live.test.sh: kept", asm.OPEN, "06:00:00")], "filed": []}) + "\n")
        rc, out, err = asm.run_in(self.st, self.args)
        self.assertEqual(rc, 0, err)
        snap = json.loads(out)
        rem = {x["file"]: x["removed"] for x in snap["tests"]["files"]}
        self.assertIs(rem.get("t/del.test.sh"), True, rem)
        got = {x["case"]: (x["count"], x["cards"]) for x in snap["flaky"]}
        self.assertEqual(got, {"t/del.test.sh: gone": (1, 0), "t/live.test.sh: kept": (1, 1)}, out[:800])


if __name__ == "__main__":
    unittest.main()

# SPDX-License-Identifier: Apache-2.0
"""The rules of Trim Tests (pylib/trimtests.py): what of a model's answer counts, and what a card may change. Its shell
side is in conveyor/tests/trimtests.test.sh."""
# unit: conveyor/pylib/trimtests.py
import json
import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".."))

from pylib import trimtests as tt

N = {"file": "a.test.sh", "whole": False, "cases": ["one", "two"], "group": [{"file": "b.test.sh", "cases": ["three"]}], "left": 0}


def said(*rows):
    return "My answer:\n" + "\n".join("TRIM: " + json.dumps({"reason": "why", **r}) for r in rows)


def verdicts(*rows):
    return [(c["case"], c["verdict"], bool(c["raised"])) for c in tt.result(said(*rows), N)["cases"]]


KEEP = {"case": "one", "verdict": "keep"}


class Answer(unittest.TestCase):
    def test_a_risk_is_never_remove(self):
        # Bug: a case that protects a secret was marked Remove because the model said so.
        got = verdicts(KEEP, {"case": "two", "verdict": "remove", "why": "same", "other": "three", "risk": "secret", "protects": "a key leaks"})
        self.assertEqual(got, [("one", "keep", False), ("two", "keep", True)])

    def test_two_cases_that_name_each_other_do_not_both_go(self):
        # Bug: each was removed as a copy of the other, and the check was lost.
        got = verdicts({"case": "one", "verdict": "remove", "why": "same", "other": "two"},
                       {"case": "two", "verdict": "remove", "why": "same", "other": "one"})
        self.assertEqual(got, [("one", "keep", True), ("two", "remove", False)])

    def test_a_wrong_answer_gives_no_verdict(self):
        # Bug: a part of a wrong answer was shown as if the file had been read.
        two = {"case": "two", "verdict": "keep"}
        for why, rows in {"gives no verdict for 1 of 2": [KEEP], "does not have": [KEEP, two, {"case": "x", "verdict": "keep"}],
                          "twice": [KEEP, two, KEEP], "no verdict of": [KEEP, {**two, "verdict": "maybe"}],
                          "no other known case": [KEEP, {**two, "verdict": "remove", "why": "same", "other": "gone"}],
                          "no reason": [KEEP, {**two, "reason": ""}]}.items():
            with self.subTest(why), self.assertRaisesRegex(tt.Refused, why):
                tt.result(said(*rows), N)


def listed(**x):
    return {"file": "a.test.sh", "whole": False, "remove": [], "direct": [], "keep": [], **x}


class Change(unittest.TestCase):
    def test_the_list_decides_what_may_change(self):
        # Bug: a card removed a case of its list and one more, or left a listed case in.
        x = listed(remove=["two"], keep=["one"])
        for old, new, why in (({"one", "two"}, {"one"}, None), ({"one", "two"}, set(), "removes cases"),
                              ({"one", "two"}, {"one", "two"}, "keeps cases"), ({"one", "two"}, {"one", "new"}, "adds cases")):
            with self.subTest(why):
                got = tt.wrong(x, old, new, True)
                self.assertTrue(got is None if why is None else why in got, got)

    def test_a_file_with_no_known_case_goes_or_stays_whole(self):
        # Bug: a file with one verdict for all of it had no case to compare, so each change passed.
        self.assertIn("which the list removes", tt.wrong(listed(whole=True, remove=["a.test.sh"]), set(), set(), True))
        self.assertIn("which the list keeps", tt.wrong(listed(whole=True, keep=["a.test.sh"]), set(), set(), False))

    def test_put_back_takes_the_case_and_no_other(self):
        # Bug: a Put back card added the case of its list and one that nobody asked for.
        x = {"file": "a.test.sh", "whole": False, "cases": ["two"]}
        self.assertIsNone(tt.wrong(x, {"one"}, {"one", "two"}, True))
        self.assertIn("adds cases", tt.wrong(x, {"one"}, {"one", "two", "new"}, True))
        self.assertIn("does not have the case", tt.wrong(x, {"one"}, {"one"}, True))


    def test_a_list_that_conveyor_does_not_make_is_refused(self):
        # Bug: an edited list with no entry, or with no case to trim, named nothing to compare, so any change passed.
        one = listed(remove=["two"])
        back = {"file": "a.test.sh", "whole": False, "cases": ["two"]}
        for v in ({"files": [one]}, {"back": [back]}):
            self.assertEqual(tt.listof("TRIM: " + json.dumps(v)), v)
        for v in ({"files": []}, {"back": []}, {"files": [listed(keep=["one"])]}, {"files": [listed()]}, {"back": [{**back, "cases": []}]},
                  {"files": [one, one]}, {"files": [{**one, "remove": "two"}]}, {"files": [listed(whole=True, remove=["two"])]}):
            with self.subTest(v), self.assertRaisesRegex(tt.Refused, "not a list that Conveyor makes: TRIM: "):
                tt.listof("TRIM: " + json.dumps(v))


class Card(unittest.TestCase):
    def test_a_name_cannot_leave_the_code_block_or_add_a_list(self):
        # Bug: a case name with backticks closed the block, and its text was Markdown and HTML on GitHub.
        name = "a ``` <img src=x onerror=alert(1)>"
        rec = {"state": "done", "file": "a.test.sh", "blob": "b", "whole": False,
               "cases": [{"case": name, "verdict": "remove", "reason": "why", "protects": None, "other": None}]}
        d = {"groups": [{"name": "Loop", "files": [{"file": "a.test.sh", "id": "0" * 12, "sec": 1, "picks": {}}]}]}
        body = tt.cards(d, {"0" * 12: rec}, {"a.test.sh": "b"})[0]["body"]
        self.assertEqual(body.count("````"), 2)
        self.assertLess(body.index("````text"), body.index(name))
        self.assertLess(body.index(name), body.rindex("````"))
        self.assertEqual(tt.listof(body)["files"][0]["remove"], [name])

    def test_a_card_with_nothing_to_trim_is_refused(self):
        # Bug: a group whose cases are all Keep made an empty card.
        rec = {"state": "done", "file": "a.test.sh", "blob": "b", "whole": False,
               "cases": [{"case": "one", "verdict": "remove", "reason": "why", "protects": None, "other": None}]}
        d = {"groups": [{"name": "Loop", "files": [{"file": "a.test.sh", "id": "0" * 12, "sec": 1, "picks": {"one": "keep"}}]}]}
        with self.assertRaisesRegex(tt.Refused, "nothing to trim"):
            tt.cards(d, {"0" * 12: rec}, {"a.test.sh": "b"})


if __name__ == "__main__":
    unittest.main()

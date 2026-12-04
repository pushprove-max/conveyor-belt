# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/filing_plan.py's yes: which row of the Foreman's rulings is the owner's yes to drop the plan file name.
The plan-drop command's own runs are in conveyor/foreman/filing-hook.test.sh (t_plandrop). Run by conveyor/unit/unit.sh
when pylib/foreman/filing_plan.py changes: PYTHONPATH=conveyor python3 -S -m unittest."""
import unittest

from pylib.foreman import filing_plan

AFTER = 0  # the plan was opened before every row below


def ask(question):
    return {"session": "s1", "utc": "2026-12-04T10:00:05Z", "source": "ask", "question": question, "answer": "Drop it"}


def typed(text):
    return {"session": "s1", "utc": "2026-12-04T10:00:05Z", "source": "prompt", "question": None, "answer": text}


class Yes(unittest.TestCase):
    def test_a_name_inside_an_email_is_no_yes(self):
        # Bug caught: "@" counted as a boundary, so a yes to drop something named by an email (or a handle) that holds
        # plan.md dropped plan.md.
        for row in (ask("Drop plan.md@example.com?"), typed("drop plan.md@example.com"),
                    ask("Drop @plan.md?"), typed("drop @plan.md")):
            self.assertFalse(filing_plan.yes(row, "s1", "plan.md", AFTER), row)

    def test_a_typed_yes_that_ends_a_sentence_is_a_yes(self):
        # Bug caught: the sentence's last period was read as part of the name, so "Please drop plan.md." was refused.
        for row in (typed("Please drop plan.md."), typed("Please drop plan.md..."), ask("Drop plan.md. Ok?"),
                    typed("plan.md: drop"), typed("drop `plan.md`!"), ask("Drop (plan.md)?"), typed('drop "plan.md",\nok')):
            self.assertTrue(filing_plan.yes(row, "s1", "plan.md", AFTER), row)

    def test_a_longer_name_is_still_no_yes(self):
        # Bug caught: a fix for the end of a sentence that lets a longer name count: one that goes on after a period
        # with a letter outside A-Z (plan.md.ébauche.md), after other punctuation (plan.md!draft@example.com) or as
        # part of a path (old/plan.md, another folder's plan of the same file name).
        for row in (typed("drop plan.md.bak"), typed("drop plan.md.d"), typed("drop other-plan.md."),
                    typed("drop plan.md2"), ask("Drop .plan.md?"), typed("Please drop plan.md.ébauche.md"),
                    ask("Drop plan.md.ébauche.md?"), typed("drop plan.md!draft@example.com"),
                    typed("drop plan.md,v2.md"), typed("drop éplan.md"), typed("drop old/plan.md")):
            self.assertFalse(filing_plan.yes(row, "s1", "plan.md", AFTER), row)


if __name__ == "__main__":
    unittest.main()

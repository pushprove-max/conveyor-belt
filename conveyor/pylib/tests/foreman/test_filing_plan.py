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

    def test_a_name_inside_a_longer_quoted_name_is_no_yes(self):
        # Bug caught: an opening quote counted as a boundary on its own, so the space inside a quoted file name
        # (`plan.md draft.md`) ended plan.md there, and a yes to drop that other file dropped plan.md.
        for row in (typed("Please drop `plan.md draft.md`"), ask("Drop `plan.md draft.md`?"),
                    typed('drop "plan.md draft.md"'), typed("drop 'plan.md draft.md'"),
                    typed("drop `old plan.md`"), ask('Drop "my plan.md"?'), typed("drop `plan.md draft.md"),
                    typed("drop `draft`plan.md"), typed('drop `"plan.md" draft.md`')):
            self.assertFalse(filing_plan.yes(row, "s1", "plan.md", AFTER), row)
        # The same quotes round the name alone still name it, beside an apostrophe and a second quoted name.
        for row in (typed("Don't keep it: drop 'plan.md'."), typed("drop `draft.md` and `plan.md`"),
                    ask("Drop (`plan.md`)?"), typed("Let's drop plan.md, it's old"), typed('drop "`plan.md`"')):
            self.assertTrue(filing_plan.yes(row, "s1", "plan.md", AFTER), row)

    def test_a_name_inside_a_quoted_name_of_another_quote_shape_is_no_yes(self):
        # Bug caught: only single backticks and straight quotes were read as quotes, so in ``draft plan.md notes.md``
        # or “draft plan.md notes.md” plan.md stood between spaces as a bare name, and a yes to drop that other file
        # dropped plan.md.
        for row in (ask("Drop ``draft plan.md notes.md``?"), ask("Drop “draft plan.md notes.md”?"),
                    typed("Please drop ``draft plan.md notes.md``"), typed("Please drop “draft plan.md notes.md”"),
                    typed("Please drop ‘draft plan.md notes.md’"), typed("Please drop «draft plan.md notes.md»"),
                    typed("Please drop „draft plan.md notes.md“"), typed("Please drop ``plan.md draft.md``")):
            self.assertFalse(filing_plan.yes(row, "s1", "plan.md", AFTER), row)
        # Those quotes round the name alone still name it, and a curly apostrophe inside a word is no quote.
        for row in (ask("Drop ``plan.md``?"), typed("Please drop “plan.md”."), typed("drop ‘plan.md’"),
                    typed("Let’s drop plan.md")):
            self.assertTrue(filing_plan.yes(row, "s1", "plan.md", AFTER), row)

    def test_a_name_quoted_inside_another_quoted_name_is_no_yes(self):
        # Bug caught: a backtick run was split (``draft `plan.md` notes.md`` read as `` then `plan.md`), and a quoted
        # span that was the name was a yes before an unpaired quote mark left in the text («, ») was checked, so a yes
        # to drop the other file "draft `plan.md` notes.md" dropped plan.md.
        for row in (ask("Drop ``draft `plan.md` notes.md``?"), ask("Drop «draft `plan.md` notes.md»?"),
                    typed("Please drop ``draft `plan.md` notes.md``"), typed('Please drop «draft "plan.md" notes.md»'),
                    ask("Drop ```plan.md`?"), ask("Drop `plan.md```?"), ask("Drop `plan.md` and «draft.md?")):
            self.assertFalse(filing_plan.yes(row, "s1", "plan.md", AFTER), row)
        # Bug caught: a backslash-escaped quote (\" or \') was read as a closing quote, so in
        # "draft \" `plan.md` \" notes.md" the inner `plan.md` named the file and no quote mark was left over.
        for row in (ask('Drop "draft \\" `plan.md` \\" notes.md"?'), ask("Drop 'draft \\' `plan.md` \\' notes.md'?"),
                    typed('Please drop "draft \\" plan.md \\" notes.md"'), ask("Drop plan.md\\?")):
            self.assertFalse(filing_plan.yes(row, "s1", "plan.md", AFTER), row)
        # A backtick run round the name alone, or round a span that holds one backtick, still pairs as before.
        for row in (ask("Drop ```plan.md```?"), ask("Drop `plan.md` and ``a`b``?")):
            self.assertTrue(filing_plan.yes(row, "s1", "plan.md", AFTER), row)


if __name__ == "__main__":
    unittest.main()

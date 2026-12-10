# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/filing_plan.py's yes: a backslash or a plural possessive that joins plan.md into another file's name is
no yes to drop plan.md. Its other cases are in test_filing_plan.py. Run by conveyor/unit/unit.sh when
pylib/foreman/filing_plan.py changes: PYTHONPATH=conveyor python3 -S -m unittest."""
# unit: conveyor/pylib/foreman/filing_plan.py
import unittest

from pylib.foreman import filing_plan

AFTER = 0  # the plan was opened before every row below


def ask(question):
    return {"session": "s1", "utc": "2026-12-04T10:00:05Z", "source": "ask", "question": question, "answer": "Drop it"}


def typed(text):
    return {"session": "s1", "utc": "2026-12-04T10:00:05Z", "source": "prompt", "question": None, "answer": text}


class JoinedName(unittest.TestCase):
    def test_a_backslash_before_a_space_joins_another_name(self):
        # Bug caught: only a backslash before a quote mark refused the text, so in old\ plan.md (one name, old plan.md)
        # plan.md stood alone, and a yes to drop that other file dropped plan.md.
        for row in (ask("Drop old\\ plan.md?"), typed("Please drop old\\ plan.md"), ask("Drop old\\\nplan.md?")):
            self.assertFalse(filing_plan.yes(row, "s1", "plan.md", AFTER), row)
        # A backslash before a letter (\d+) joins no name.
        self.assertTrue(filing_plan.yes(typed("Please drop plan.md. Keep the \\d+ example."), "s1", "plan.md", AFTER))

    def test_a_plural_possessive_that_opens_a_quote_joins_another_name(self):
        # Bug caught: an s' was no quote mark, so in drafts' plan.md backups' (one name in the shell, drafts plan.md
        # backups) plan.md stood alone, bare or in backticks, and a yes to drop that other file dropped plan.md.
        for row in (ask("Drop drafts' plan.md backups'?"), typed("Please drop drafts' plan.md backups'"),
                    ask("Drop drafts' `plan.md` backups'?"), ask("Drop it's plan.md drafts'?"),
                    ask("Drop drafts’ plan.md backups’?")):
            self.assertFalse(filing_plan.yes(row, "s1", "plan.md", AFTER), row)
        # A possessive after the name, bare or quoted, still leaves it standing alone.
        for row in (typed("Please drop plan.md. It was the reviewers' draft."), ask("Drop `plan.md`, the leads’ draft?")):
            self.assertTrue(filing_plan.yes(row, "s1", "plan.md", AFTER), row)


if __name__ == "__main__":
    unittest.main()

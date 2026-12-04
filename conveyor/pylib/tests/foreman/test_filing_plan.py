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
"""pylib/foreman/filing_plan.py mockup_left and its caller common_filing.ask (issue 2771): the Foreman's
`ask <project> planissues` is refused with no `--mockup <file>` while the session's transcript shows it opened an HTML
file over 100 KiB, and its bodies are counted after the two words of `--mockup <file>`. The session is given by a
stand-in for filing_plan._session (the transcript's path), so no Claude Code process or folder of the host is read; the
hook's own transcript runs are in conveyor/foreman/filing-hook.test.sh. Each case runs in a folder of its own. Run by
conveyor/unit/unit.sh when pylib/foreman/filing_plan.py changes: PYTHONPATH=conveyor python3 -S -m unittest."""
# unit: conveyor/pylib/foreman/common_filing.py
import io
import json
import os
import shutil
import tempfile
import unittest
from contextlib import redirect_stderr
from unittest import mock

from pylib.foreman import common_filing

BODY = "Benefit: the plan lands.\n## Cause\nThe item.\n## Done when\n- It lands."


class MockupLeft(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.d)
        self.tr = os.path.join(self.d, "s1.jsonl")
        self.big = self.html("big.html", filing_plan.MOCKUP_MIN + 1)
        self.edge = self.html("edge.html", filing_plan.MOCKUP_MIN)

    def html(self, name, size):
        p = os.path.join(self.d, name)
        with open(p, "w") as fh:
            fh.write("<html>" + "x" * (size - 6))
        return p

    def transcript(self, *calls):
        """Writes the transcript: a tool call an entry, each (tool name, input), or (tool name, input, (is_error,
        output)) with its result in the next entry."""
        parts = []
        for k, (name, inp, *res) in enumerate(calls):
            parts.append({"type": "tool_use", "id": f"t{k}", "name": name, "input": inp})
            parts += [{"type": "tool_result", "tool_use_id": f"t{k}", "is_error": e, "content": out} for e, out in res]
        with open(self.tr, "w") as fh:
            fh.writelines(json.dumps({"cwd": self.d, "message": {"content": [p]}}) + "\n" for p in parts)

    def left(self, args, session=None):
        with mock.patch.object(filing_plan, "_session", return_value=session or ("s1", [self.tr])):
            return filing_plan.mockup_left(args)

    def test_opened_mockup_needs_the_option(self):
        # Bug caught: the Foreman filed a plan made from a mockup with no --mockup, so no check of the mockup ran. The
        # file over 100 KiB, opened by a Bash cat by its relative path, is named; the one of 100 KiB exactly is not.
        self.transcript(("Read", {"file_path": self.edge}), ("Bash", {"command": "cat big.html | head"}))
        why = self.left(("planissues", "plan.md", "One", BODY))
        self.assertIn("--mockup <file>", why, "planissues with no --mockup after a 100 KiB + 1 HTML file was opened")
        self.assertIn(os.path.realpath(self.big), why)
        self.assertNotIn("edge.html", why, "an HTML file of 100 KiB exactly is no mockup by the size rule")

    def test_option_or_small_file_passes(self):
        # Bug caught: the refusal also hit a run that gives the mockup, or a session that opened only a small HTML file.
        self.transcript(("Read", {"file_path": self.big}))
        self.assertEqual(self.left(("planissues", "plan.md", "--mockup", self.big, "One", BODY)), "")
        self.transcript(("Read", {"file_path": self.edge}))
        self.assertEqual(self.left(("planissues", "plan.md", "One", BODY)), "")

    def test_mockup_removed_or_cut_since_still_counts(self):
        # Bug caught: the size was read at filing time only, so a mockup read and then removed, or cut below 100 KiB,
        # let a planissues with no --mockup through. The Read result shows over 100 KiB once its line prefix is off.
        shown = "     1\t" + "x" * filing_plan.MOCKUP_MIN
        cut = self.html("cut.html", 10)
        self.transcript(("Read", {"file_path": self.big}, (False, shown)))
        os.remove(self.big)
        self.assertIn(os.path.realpath(self.big), self.left(("planissues", "plan.md", "One", BODY)),
                      "a mockup removed after the session read it")
        self.transcript(("Read", {"file_path": cut}, (False, shown + "y")))
        self.assertIn("cut.html", self.left(("planissues", "plan.md", "One", BODY)),
                      "a mockup cut to 10 bytes after the session was shown 100 KiB + 1 of it")
        self.transcript(("Read", {"file_path": cut}, (False, shown)))
        self.assertEqual(self.left(("planissues", "plan.md", "One", BODY)), "",
                         "a Read shown 100 KiB exactly, its line prefix not counted, is no mockup")
        self.transcript(("Read", {"file_path": self.big}, (True, "File does not exist.")),
                        ("Bash", {"command": "cat cut.html edge.html"}, (False, shown + "y")))
        self.assertEqual(self.left(("planissues", "plan.md", "One", BODY)), "",
                         "a failed Read of a file not there, and a cat of two (its output not given to either), passed")

    def test_no_session_passes_and_unread_refuses(self):
        # Bug caught: a run outside any Claude Code session (none opened a file) was refused, or a session whose
        # transcript is not there or holds a line that is no JSON let the run through (the check failed open).
        self.assertEqual(self.left(("planissues", "plan.md", "One", BODY), ("", [])), "")
        self.assertIn("--mockup <file>", self.left(("planissues", "plan.md", "One", BODY), ("s1", [])))
        with open(self.tr, "w") as fh:
            fh.write("not json\n")
        self.assertIn("cannot read this session's transcript", self.left(("planissues", "plan.md", "One", BODY)))

    def test_ask_counts_bodies_after_the_mockup(self):
        # Bug caught: the ask read the bodies from the third word on, so `--mockup <file>` was checked as a title and a
        # body (no Benefit line) and a valid plan was refused; and its refusal ran the filing anyway.
        self.transcript(("Read", {"file_path": self.big}))
        got = []
        err = io.StringIO()
        with mock.patch.object(filing_plan, "_session", return_value=("s1", [self.tr])), \
                mock.patch.object(common_filing, "askfiling", side_effect=lambda *a, **k: got.append(a[3]) or 0), \
                mock.patch.dict(os.environ, {"ASK_LIMIT": "45"}), redirect_stderr(err):
            os.environ.pop("CONVEYOR_FOREMAN_ASK", None)  # patch.dict puts it back
            ok = common_filing.ask("alpha", self.d, "planissues", "plan.md", "--mockup", self.big, "One", BODY, "Two", BODY)
            no = common_filing.ask("alpha", self.d, "planissues", "plan.md", "One", BODY, "Two", BODY)
        self.assertEqual((ok, got[:1]), ((0, ""), [2]), f"ask planissues --mockup with two bodies: {err.getvalue()}")
        self.assertEqual((no, len(got)), ((2, ""), 1), "ask planissues with no --mockup after a mockup was opened")
        self.assertIn("--mockup <file>", err.getvalue())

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

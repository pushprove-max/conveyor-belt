# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/filing_plan.py's yes: which row of the Foreman's rulings is the owner's yes to drop the plan file name.
The plan-drop command's own runs are in conveyor/foreman/filing-hook.test.sh (t_plandrop). Run by conveyor/unit/unit.sh
when pylib/foreman/filing_plan.py changes: PYTHONPATH=conveyor python3 -S -m unittest."""
# unit: conveyor/pylib/foreman/common_filing.py
import io
import json
import os
import shutil
import tempfile
import unittest
from contextlib import redirect_stderr
from unittest import mock

from pylib.foreman import actions, common_filing, filing_plan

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

    def test_a_plural_possessive_or_a_backslash_beside_no_quote_is_still_a_yes(self):
        # Bugs caught (self-heals list): the apostrophe of a plural possessive (reviewers') was read as an unpaired
        # quote, and any backslash (\d+) as one that may escape a quote, so plan-drop refused a plain yes.
        for row in (typed("Please drop plan.md. It was the reviewers' draft."), ask("Drop plan.md, the leads’ draft?"),
                    typed("Please drop plan.md. Keep the \\d+ example."), ask("Drop plan.md (see C:\\notes)?")):
            self.assertTrue(filing_plan.yes(row, "s1", "plan.md", AFTER), row)
        # A backslash before a quote mark, and an s' that closes a quote round a longer name, still refuse.
        for row in (typed("Please drop plan.md, not \\'x"), typed("drop 'old plan.md drafts'")):
            self.assertFalse(filing_plan.yes(row, "s1", "plan.md", AFTER), row)


# pylib/foreman/filing_plan.py mockup_left and its caller common_filing.ask (issue 2771): the Foreman's
# `ask <project> planissues` is refused with no `--mockup <file>` while the session's transcript shows it opened an HTML
# file over 100 KiB, and its bodies are counted after the two words of `--mockup <file>`. The session is given by a
# stand-in for filing_plan._session (the transcript's path), so no Claude Code process or folder of the host is read; the
# hook's own transcript runs are in conveyor/foreman/filing-hook.test.sh. Each case runs in a folder of its own.
BODY = "Benefit: the plan lands.\n## Cause\nThe item.\n## Done when\n- It lands."


class Terminal(unittest.TestCase):
    def test_reading_a_plan_does_not_block_card_or_new_parts(self):
        with tempfile.TemporaryDirectory() as main:
            with open(os.path.join(main, "plan.md"), "w") as plan:
                plan.write(BODY + "\n" + BODY)
            history = mock.Mock()
            history.evidence.return_value = [({"kind": "read"}, {"root": "project", "path": "plan.md", "utc": 1})]
            for verb, args in (("card", ["Title", BODY]), ("parts", [1, "--new", "One", BODY, "Two", BODY])):
                with self.subTest(verb=verb):
                    act = {"project": "project", "verb": verb, "args": args}
                    proposal = {"main": main, "act": act}
                    self.assertIsNone(filing_plan.terminal(history, proposal, actions.arguments(verb, args), None))

    def test_terminal_accepts_absolute_checkout_paths_and_rejects_outside_or_symlinked(self):
        # Bug caught (E5): _local() passed an absolute path inside the checkout straight to directory() as rel,
        # pausing valid planissues/mockup calls that used the full checkout path logged by files.read().
        from pylib.foreman.step import Pause

        with tempfile.TemporaryDirectory() as tmp:
            main = os.path.join(tmp, "repo")
            other = os.path.join(tmp, "other")
            os.makedirs(os.path.join(main, "docs"))
            os.makedirs(other)
            plan = os.path.join(main, "docs", "plan.md")
            html = os.path.join(main, "docs", "view.html")
            outside = os.path.join(other, "plan.md")
            with open(plan, "wb") as f:
                f.write(b"# Plan\n")
            with open(html, "wb") as f:
                f.write(b"<html>ok</html>")
            with open(outside, "wb") as f:
                f.write(b"# Outside\n")
            os.symlink(other, os.path.join(main, "link"))
            linked = os.path.join(main, "link", "plan.md")

            class FakeHistory:
                mark = "s1"

                def evidence(self):
                    return [
                        ({"kind": "read"}, {"root": "repo", "path": plan, "size": 7, "utc": 1}),
                        ({"kind": "read"}, {"root": "repo", "path": html, "size": 15, "utc": 2}),
                        ({"kind": "read"}, {"root": "repo", "path": linked, "size": 10, "utc": 3}),
                    ]

            with mock.patch.object(filing_plan, "_mockup_max", return_value=1024):
                proposal = {"main": main, "act": {"project": "repo", "verb": "planissues",
                            "args": [plan, "--mockup", html, "One", "Body"]}}
                argv = ["planissues", plan, "--mockup", html, "One", "Body"]
                self.assertEqual(filing_plan.terminal(FakeHistory(), proposal, argv, None), b"<html>ok</html>")
                self.assertEqual(argv[1], plan)
                self.assertEqual(argv[3], "-")

                proposal = {"main": main, "act": {"project": "repo", "verb": "mockup", "args": [1, html]}}
                argv = ["mockup", "1", html]
                self.assertEqual(filing_plan.terminal(FakeHistory(), proposal, argv, None), b"<html>ok</html>")
                self.assertEqual(argv[2], "-")

                # A symlinked folder inside the checkout pauses through terminal(); an outside path pauses in _local().
                proposal = {"main": main, "act": {"project": "repo", "verb": "planissues",
                            "args": [linked, "One", "Body"]}}
                with self.assertRaisesRegex(Pause, "Check .* and read it again"):
                    filing_plan.terminal(FakeHistory(), proposal, ["planissues", linked, "One", "Body"], None)
                with self.assertRaisesRegex(Pause, "Check .* and read it again"):
                    filing_plan._local(main, outside, 1024)

    def test_terminal_uses_local_checkout_when_remote_main_differs(self):
        # Bug caught (F1, E3): actions.dispatch() used remote proposal["main"] instead of real local_checkout()
        # when host is set, failing reads logged under local and trying to open remote main locally.
        import hashlib
        import subprocess

        from pylib.foreman import common, common_local
        from pylib.foreman import main as fmain
        from pylib.foreman.step import Pause

        with tempfile.TemporaryDirectory() as tmp:
            local = os.path.realpath(os.path.join(tmp, "alpha"))
            os.makedirs(os.path.join(local, ".conveyor"))
            with open(os.path.join(local, ".conveyor", "project.json"), "w", encoding="utf-8") as f:
                json.dump({"plugin": {"follow": "main"}}, f)
            subprocess.run(["git", "init", "-q", local], check=True)
            subprocess.run(["git", "-C", local, "remote", "add", "origin", "https://github.com/example/alpha.git"],
                           check=True)
            remote = "/mnt/build/alpha"
            host_json = os.path.join(tmp, "host.json")
            with open(host_json, "w", encoding="utf-8") as f:
                json.dump({"ssh": "build@host.example.com", "records": [{"repo": "alpha", "main": remote}]}, f)
            plan_bytes = b"# Plan\n- Build it\n"
            plan_local = os.path.join(local, "plan.md")
            html_local = os.path.join(local, "tiny.html")
            with open(plan_local, "wb") as f:
                f.write(plan_bytes)
            with open(html_local, "wb") as f:
                f.write(b"<p>small</p>")

            class FakeHistory:
                mark = "s1"

                def __init__(self):
                    self.sent = {}
                    self.rows = []

                def evidence(self):
                    return [
                        ({"kind": "read"}, {"root": "alpha", "path": plan_local, "size": len(plan_bytes), "utc": 1}),
                        ({"kind": "read"}, {"root": "alpha", "path": html_local, "size": 12, "utc": 2}),
                    ]

                def _put(self, kind, data):
                    self.rows.append((kind, data))
                    return {"seq": len(self.rows)}

            sent_plans = []

            def fake_askrun(cmd, _limit, **kwargs):
                with open(kwargs["infile"], "rb") as f:
                    sent_plans.append(f.read())
                return 0, "checked"

            with mock.patch.object(common, "CONVEYOR_MAIN", local), \
                    mock.patch.object(common, "HOSTF", host_json), \
                    mock.patch.object(common, "FD", tmp), \
                    mock.patch.object(common, "filed_put"), \
                    mock.patch.object(common_local, "host_identity", return_value=("github.com", "example", "alpha")), \
                    mock.patch.object(actions, "guard"), \
                    mock.patch.object(actions.common_claim, "launcher_path", return_value="/bin/foreman"), \
                    mock.patch.object(actions.proc, "check_push"), \
                    mock.patch.object(common_filing.plugin_issue, "refusal", return_value=("", "")), \
                    mock.patch.object(common, "askrun", side_effect=fake_askrun), \
                    mock.patch.dict(os.environ, {"CONVEYOR_FOREMAN_ASK": ""}):
                self.assertEqual(fmain.member("alpha", require_record=True), remote)
                for plan_arg in ("plan.md", remote + "/plan.md"):
                    act = {"project": "alpha", "verb": "planissues",
                           "args": [plan_arg, "--check", "One", BODY], "rulingId": None}
                    page = actions.dispatch(FakeHistory(), act)
                    self.assertTrue(page.startswith("Exit 0\n"), page)
                self.assertEqual(sent_plans, [plan_bytes, plan_bytes])

                # A missing local checkout must pause rather than falling back to remote main.
                with tempfile.TemporaryDirectory() as isolated, \
                        mock.patch.object(common, "CONVEYOR_MAIN", isolated), \
                        mock.patch.object(fmain, "member", return_value=remote), \
                        self.assertRaisesRegex(Pause, "local checkout"):
                    act = {"project": "alpha", "verb": "planissues",
                           "args": ["plan.md", "--check", "One", BODY], "rulingId": None}
                    actions.dispatch(FakeHistory(), act)
            self.assertEqual(hashlib.sha256(sent_plans[0]).hexdigest()[:12],
                             hashlib.sha256(plan_bytes).hexdigest()[:12])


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

    def transcript(self, *calls, timestamp=None):
        """Writes the transcript: a tool call an entry, each (tool name, input), or (tool name, input, (is_error,
        output)) with its result in the next entry."""
        parts = []
        for k, (name, inp, *res) in enumerate(calls):
            parts.append({"type": "tool_use", "id": f"t{k}", "name": name, "input": inp})
            parts += [{"type": "tool_result", "tool_use_id": f"t{k}", "is_error": e, "content": out} for e, out in res]
        with open(self.tr, "w") as fh:
            fh.writelines(json.dumps({"cwd": self.d, "timestamp": timestamp, "message": {"content": [p]}}) + "\n"
                          for p in parts)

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

    def test_another_plans_mockup_needs_only_this_plans_no_mockup_ruling(self):
        # An earlier plan's HTML blocked even a plan the owner confirmed had no mockup.
        plan = os.path.join(self.d, "plan.md")
        opened = "2026-12-04T10:00:04Z"
        self.transcript(("Read", {"file_path": self.big}), ("Read", {"file_path": plan}), timestamp=opened)
        args = ("planissues", plan, "One", BODY)
        question = "Does the plan `plan.md` have no mockup?"
        row = dict(ask(question), answer="Yes")
        log = os.path.join(self.d, "rulings.jsonl")
        with mock.patch.object(filing_plan.common, "FD", self.d):
            for bad in (None, dict(row, session="s2"), dict(row, void=True), dict(row, utc=opened),
                        dict(row, utc="2026-12-04T10:00:03Z"), dict(row, question="No mockup for other-plan.md?"),
                        dict(row, answer="No"), dict(row, question="File plan.md?"), typed("plan.md has no mockups")):
                with open(log, "w") as fh:
                    if bad:
                        print(json.dumps(bad), file=fh)
                self.assertIn(f'ask the owner by the picker "{question}" and run the ask again', self.left(args), bad)
            with open(log, "a") as fh:
                print(json.dumps(row), file=fh)
            self.assertEqual(self.left(args), "")
            with open(log, "w") as fh:
                print(json.dumps(typed("plan.md has no mockup")), file=fh)
            with mock.patch.object(filing_plan, "_session", return_value=("s1", [self.tr])), \
                    mock.patch.object(common_filing.plugin_issue, "refusal", return_value=("", "")), \
                    mock.patch.object(common_filing, "askfiling", return_value=0) as file_plan, \
                    mock.patch.dict(os.environ, {"CONVEYOR_FOREMAN_ASK": ""}):
                self.assertEqual(common_filing.ask("alpha", self.d, *args), (0, ""))
                file_plan.assert_called_once()

    def test_line_continuation_inside_double_quotes_opens_the_file(self):
        # Bug this would catch: Bash takes a backslash and line break out inside double quotes too, so
        # `cat "big.\<newline>html"` reads big.html; read as the text `big.\<newline>html`, it opened no mockup.
        self.transcript(("Bash", {"command": 'cat "big.\\\nhtml"'}))
        self.assertIn(os.path.realpath(self.big), self.left(("planissues", "plan.md", "One", BODY)))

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

    def test_mockup_searched_by_grep_or_rg_needs_the_option(self):
        # Bug caught: only cat, sed, head, tail, less, awk and cp counted as opening a file, so a mockup over 100 KiB
        # searched with rg or grep was not counted and a plan that does not name it filed without --mockup.
        # The mockup (`<html>` and x characters) holds no `Done when`, so a search for it exits 1 and Claude Code marks
        # its result an error: the file was still opened (bug caught: an error result was dropped as a call that opened
        # nothing). Options that take a value, and a pattern given by -e, leave the file an operand. Each command has
        # the result it gives on the fixture: a search for x or `>` matches and prints the fixture's one line whole
        # (100 KiB + 1 bytes, with `1:` for -n), and the rg --file one fails on notes.txt, which is not there, after it
        # read its patterns from big.html.
        with open(self.big) as fh:
            x = fh.read()
        for cmd, res in (("rg -n 'Done when' big.html", (True, "Exit code 1\n")),
                         ("grep -n 'Done when' big.html", (True, "Exit code 1\n")), ("egrep -c x big.html", (False, "1")),
                         ("rg -g '*.html' -A 3 x big.html", (False, x)), ("grep -e big.htm -nA3 big.html", (True, "Exit code 1\n")),
                         ("rg --type=html -- x big.html", (False, x)), ("rg -n -F '>' big.html", (False, "1:" + x)),
                         ("grep -F -f big.html /dev/null", (True, "Exit code 1\n")),
                         ("rg --file=big.html notes.txt", (True, "Exit code 2\nrg: notes.txt: No such file or directory (os error 2)"))):
            # Bugs caught by the last three: a quoted `>` was read as a redirection and its next word skipped, and a
            # pattern file given by -f or --file (read whole) was left out.
            self.transcript(("Bash", {"command": cmd}, res))
            self.assertIn(os.path.realpath(self.big), self.left(("planissues", "plan.md", "One", BODY)), cmd)

    def test_search_with_no_match_counts_after_the_mockup_moved(self):
        # Bug caught: whether a call that ended in an error opened a file was judged by the file being there at filing
        # time, so a mockup searched with no match (exit 1) and then moved let the plan file without --mockup.
        self.transcript(("Bash", {"command": "rg -n 'Done when' big.html"}, (True, "Exit code 1\n")))
        os.rename(self.big, self.big + ".old")
        self.assertIn(os.path.realpath(self.big), self.left(("planissues", "plan.md", "One", BODY)))

    def test_search_pattern_is_no_opened_file(self):
        # Searching for the text big.html asked for --mockup even though the search never opened that file.
        # A quoted `<` is a word, not a redirection: `printf '<' big.html` feeds no file (bug caught: it was read as one).
        for cmd in ("rg -n -F 'big.html' notes.txt", "grep -m 1 big.html notes.txt", "fgrep --regexp=x -e big.html f",
                    "printf '%s\\n' '<' big.html"):
            self.transcript(("Bash", {"command": cmd}, (False, "")))
            self.assertEqual(self.left(("planissues", "plan.md", "One", BODY)), "", cmd)

    def test_failed_call_counts_only_the_files_its_result_shows_read(self):
        # Bug caught: counting every error result opened a mockup that the call's own error says it never read: a file
        # not there, or one a search did not reach past a bad pattern (exit 2), still there now. A cat that fails on a
        # second file read the first.
        gone = "Exit code 2\nrg: gone.html: No such file or directory (os error 2)"
        bad = "Exit code 2\nrg: regex parse error:\n    [\n    ^\nerror: unclosed character class"
        self.transcript(("Bash", {"command": "rg x gone.html"}, (True, gone)),
                        ("Bash", {"command": "rg '[' big.html"}, (True, bad)),
                        ("Bash", {"command": "grep '[' edge.html big.html"}, (True, "Exit code 2\ngrep: Unmatched [")))
        self.assertEqual(self.left(("planissues", "plan.md", "One", BODY)), "")
        # Bug caught: only a lone error line of a call of one command counted, so a cat of two files not there, a
        # cat after a pwd, and a sed of a file not there each counted the files as read and asked for --mockup.
        for cmd, out in (("cat gone.html lost.html", ("Exit code 1\ncat: gone.html: No such file or directory\n"
                                                       "cat: lost.html: No such file or directory")),
                         ("pwd && cat gone.html", f"Exit code 1\n{self.d}\ncat: gone.html: No such file or directory"),
                         ("sed -n '1p' gone.html", "Exit code 2\nsed: can't read gone.html: No such file or directory"),
                         # Bugs caught by the next two: two real missing-file errors were not trusted, so a grep of two
                         # files (each output line starts with its file's name, so none is a printed error) and a cat -n
                         # (each output line starts with a number) counted both files as read.
                         ("grep -F needle gone.html lost.html", ("Exit code 2\ngrep: gone.html: No such file or directory\n"
                                                                 "grep: lost.html: No such file or directory")),
                         ("cat -n gone.html lost.html", ("Exit code 1\ncat: gone.html: No such file or directory\n"
                                                         "cat: lost.html: No such file or directory")),
                         # Bug this would catch: head's whole phrase `cannot open 'gone.html' for reading` was also
                         # read as a bare file name that the glob `*` may name, so the line named no file and
                         # gone.html counted as read.
                         ("head -n 1 gone.html *",
                          "Exit code 1\nhead: cannot open 'gone.html' for reading: No such file or directory")):
            self.transcript(("Bash", {"command": cmd}, (True, out)))
            self.assertEqual(self.left(("planissues", "plan.md", "One", BODY)), "", cmd)
        self.transcript(("Bash", {"command": "cat big.html gone.html"},
                         (True, "Exit code 1\n<html>xx\ncat: gone.html: No such file or directory")))
        why = self.left(("planissues", "plan.md", "One", BODY))
        self.assertIn(os.path.realpath(self.big), why, "the file a cat read before it failed on the next")
        self.assertNotIn("gone.html", why)

    def test_search_error_on_another_file_still_counts_the_mockup(self):
        # Bugs caught by the first group: an exit 2 whose error lines named no HTML path was read as a bad pattern that
        # opened no file, so `grep -n 'Done when' big.html missing.txt` (grep read big.html, then failed on missing.txt)
        # let a plan that omits the mockup file without --mockup. Same for an error on a file rg found under a folder it
        # searched. Here the mockup quotes `grep: Unmatched [`, which the `grep -F 'grep:'` cases below print.
        with open(self.big, "a") as fh:
            fh.write("\ngrep: Unmatched [\n")
        for cmd, out in (("grep -n 'Done when' big.html missing.txt",
                          "Exit code 2\ngrep: missing.txt: No such file or directory"),
                         ("rg -n 'Done when' big.html dir/",
                          "Exit code 2\nrg: dir/sub/x.txt: Permission denied (os error 13)"),
                         # Bugs caught by the next three: the exit-2 error on a pattern file dropped every path of
                         # the call, so a mockup read as an earlier pattern file, or by another command of the call,
                         # went uncounted; and an operand written `$PWD/x` failed under its expanded name, which no
                         # written operand matches, so the mockup read before it went uncounted.
                         ("grep -F -f big.html -f missing.txt /dev/null",
                          "Exit code 2\ngrep: missing.txt: No such file or directory"),
                         ("head -c 80 big.html; grep -f missing.txt notes.txt",
                          "Exit code 2\n<html>\ngrep: missing.txt: No such file or directory"),
                         ("grep -n 'Done when' big.html \"$PWD/missing.txt\"",
                          f"Exit code 2\ngrep: {self.d}/missing.txt: No such file or directory"),
                         # Bug this would catch: the bad-pattern error of a second grep in the call read as the first
                         # one's, so the first counted as stopped and big.html, which it searched, as not read.
                         ("grep -n 'Done when' big.html; grep '[' notes.txt", "Exit code 2\ngrep: Unmatched ["),
                         # Bugs caught by the next three: a line that looks like a search error but is text printed
                         # from the mockup made the search that printed it count as stopped: one that is not the
                         # call's last command (the exit 2 is rg's), and one whose own errors are hidden (-s, 2>).
                         ("grep -F 'grep:' big.html; rg -n 'Done when' missing.txt",
                          "Exit code 2\ngrep: Unmatched [\nrg: missing.txt: No such file or directory (os error 2)"),
                         ("grep -s -h -F 'grep:' big.html missing.txt", "Exit code 2\ngrep: Unmatched ["),
                         ("grep -h -F 'grep:' big.html missing.txt 2>/dev/null", "Exit code 2\ngrep: Unmatched ["),
                         # Bug this would catch: `<&` was not read as a redirection that hides errors, so with
                         # stderr closed by `2<&-` the printed mockup line made the search count as stopped.
                         ("grep -h -F 'grep:' big.html missing.txt 2<&-", "Exit code 2\ngrep: Unmatched ["),
                         # Bugs caught by the next seven: with standard output no longer read as hiding errors, a
                         # redirection that sends standard error away too must still hide them (`>f 2>&1`, `&>`, `>&f`,
                         # `2>&-`, a group's `2>`; `2<&-` is above), and a digit word that is no fd number (`"2">`,
                         # `2 >`) is no `2>&1` that shows them again. Where grep prints nothing, a printf prints the line.
                         ("printf '%s\\n' 'grep: Unmatched ['; grep -F 'grep:' big.html missing.txt >/dev/null 2>&1",
                          "Exit code 2\ngrep: Unmatched ["),
                         ("printf '%s\\n' 'grep: Unmatched ['; grep -F 'grep:' big.html missing.txt &>/dev/null",
                          "Exit code 2\ngrep: Unmatched ["),
                         ("printf '%s\\n' 'grep: Unmatched ['; grep -F 'grep:' big.html missing.txt >&/dev/null",
                          "Exit code 2\ngrep: Unmatched ["),
                         ("grep -h -F 'grep:' big.html missing.txt 2>&-", "Exit code 2\ngrep: Unmatched ["),
                         ("{ grep -h -F 'grep:' big.html missing.txt; } 2>/dev/null", "Exit code 2\ngrep: Unmatched ["),
                         ("grep -h -F 'grep:' big.html missing.txt 2>/dev/null \"2\">&1", "Exit code 2\ngrep: Unmatched ["),
                         ("grep -h -F 'grep:' big.html missing.txt 2>/dev/null 2 >&1", "Exit code 2\ngrep: Unmatched ["),
                         # Bug this would catch: a backslash and line break, which Bash takes out, kept `2` apart from
                         # `>`, so `2\<newline>>/dev/null` read as a stdout redirect and showed the errors again.
                         ("grep -h -F 'grep:' big.html missing.txt 2\\\n>/dev/null", "Exit code 2\ngrep: Unmatched ["),
                         # Bug this would catch: a line break after a backslash inside an operator split `&\<newline>>`
                         # into `&` and `>`, so the `&>` that hides both of grep's streams went unread and the printed
                         # line counted as grep's error.
                         ("printf '%s\\n' 'grep: Unmatched ['; grep -F 'grep:' big.html missing.txt &\\\n>/dev/null",
                          "Exit code 2\ngrep: Unmatched ["),
                         # Bug this would catch: a grep run by its path had the printed mockup line, not its own error
                         # (`/usr/bin/grep: ...`), read as its stop.
                         ("/usr/bin/grep -h -F 'grep:' big.html missing.txt",
                          "Exit code 2\ngrep: Unmatched [\n/usr/bin/grep: missing.txt: No such file or directory"),
                         # Bugs caught by the next two: an error on writing the output (stdout to /dev/full, or closed)
                         # was read as a stop before any operand, though the search read big.html to write it.
                         ("grep -c . big.html >/dev/full", "Exit code 2\ngrep: write error: No space left on device"),
                         ("grep -n x big.html >&-", "Exit code 2\ngrep: write error: Bad file descriptor")):
            self.transcript(("Bash", {"command": cmd}, (True, out)))
            self.assertIn(os.path.realpath(self.big), self.left(("planissues", "plan.md", "One", BODY)), cmd)
        # Here each mockup holds the exact line its command prints so every fixture matches real command output.
        pad = "<html>" + "x" * filing_plan.MOCKUP_MIN
        with open(self.big, "w") as fh:
            fh.write(pad + "\ngrep: big.html: No such file or directory\n")
        for cmd, out in (
                         # Bugs caught by the next six: a line printed from the mockup that names it as not found was
                         # taken as the error of its read, so big.html counted as not read: with stderr closed (no
                         # real error line shows), beside the real error on another file, in a call of two commands,
                         # by a grep run by its path (its real errors start with the path), by an awk that exits 1
                         # itself, and by a grep whose own errors -s hides.
                         ("grep -h -F 'grep:' big.html missing.txt 2<&-",
                          "Exit code 2\ngrep: big.html: No such file or directory"),
                         ("grep -h -F 'grep:' big.html missing.txt",
                          ("Exit code 2\ngrep: big.html: No such file or directory\n"
                           "grep: missing.txt: No such file or directory")),
                         ("grep -h -F 'grep:' big.html; exit 1", "Exit code 1\ngrep: big.html: No such file or directory"),
                         ("/usr/bin/grep -h -F 'grep:' big.html missing.txt",
                          ("Exit code 2\ngrep: big.html: No such file or directory\n"
                           "/usr/bin/grep: missing.txt: No such file or directory")),
                         ("awk '/^grep:/; END {exit 1}' big.html", "Exit code 1\ngrep: big.html: No such file or directory"),
                         ("grep -s -h -F 'grep:' big.html missing.txt",
                          "Exit code 2\ngrep: big.html: No such file or directory"),
                         # Bug this would catch: the same printed line trusted from a head before a search that exits 1
                         # with no match.
                         ("head -n 5 big.html && grep -q zzz notes.txt",
                          f"Exit code 1\n{pad}\ngrep: big.html: No such file or directory"),
                         # Bug this would catch: `--no-mess`, which GNU grep takes as --no-messages, did not count as
                         # hiding grep's errors, so the printed line was trusted as one.
                         ("grep --no-mess -h -F 'grep:' big.html missing.txt",
                          "Exit code 2\ngrep: big.html: No such file or directory")):
            self.transcript(("Bash", {"command": cmd}, (True, out)))
            self.assertIn(os.path.realpath(self.big), self.left(("planissues", "plan.md", "One", BODY)), cmd)
        # Bugs this would catch: a printed missing-file line trusted from a cat that printed more than error lines,
        # from an rg --passthru (it prints every line and exits 1), from a sed whose q sets the exit or comes from a
        # script file (-f), from a head followed by a pwd with words (which can fail, exit 2, its error no FAIL_LINE),
        # and from a grep --group-separator printed with no file name before it.
        for content, cmd, out in (
            (pad + "\ncat: big.html: No such file or directory\n", "cat big.html gone.html",
             f"Exit code 1\n{pad}\ncat: big.html: No such file or directory\ncat: gone.html: No such file or directory"),
            (pad + "\nrg: big.html: No such file or directory\n", "rg --passthru zzz big.html",
             f"Exit code 1\n{pad}\nrg: big.html: No such file or directory"),
            (pad + "\nsed: can't read big.html: No such file or directory\n", "sed -n '/^sed:/p;$q1' big.html",
             "Exit code 1\nsed: can't read big.html: No such file or directory"),
            (pad + "\nsed: can't read big.html: No such file or directory\n", "sed -n -f rules.sed big.html",
             "Exit code 1\nsed: can't read big.html: No such file or directory"),
            ("head: cannot open 'big.html' for reading: No such file or directory\n" + pad + "\n",
             "head -n 1 big.html; pwd --bad",
             ("Exit code 2\nhead: cannot open 'big.html' for reading: No such file or directory\n"
              "bash: line 1: pwd: --: invalid option\npwd: usage: pwd [-LP]")),
            ("needle\nx\n" + pad + "\nx\nneedle\n",
             "grep -C 1 --group-separator='grep: big.html: No such file or directory' -F needle big.html missing.txt",
             ("Exit code 2\nbig.html:needle\nbig.html-x\ngrep: big.html: No such file or directory\n"
              "big.html-x\nbig.html:needle\ngrep: missing.txt: No such file or directory")),
        ):
            with open(self.big, "w") as fh:
                fh.write(content)
            self.transcript(("Bash", {"command": cmd}, (True, out)))
            self.assertIn(os.path.realpath(self.big), self.left(("planissues", "plan.md", "One", BODY)), cmd)
        # Here the mockup holds neither `needle` nor ` big.html: No`, so each search below prints only the errors (or
        # the match from the file named `grep`) shown.
        with open(self.big, "w") as fh:
            fh.write(pad + "\n")
        for cmd, out in (
                         # Bug this would catch: a line naming `missing big.html` named big.html.
                         ("grep -F needle big.html 'missing big.html'",
                          "Exit code 2\ngrep: missing big.html: No such file or directory"),
                         # Bug this would catch: two grep error lines trusted when an operand's own name (`grep`) can
                         # start a printed line like one: `grep:` and then the line of the file named grep.
                         ("grep -F ' big.html: No' grep big.html missing.txt",
                          ("Exit code 2\ngrep: big.html: No such file or directory\n"
                           "grep: missing.txt: No such file or directory")),
                         # Bug this would catch: a line about the operand `'big.html'` (its quotes part of its name,
                         # which grep writes bare) was also read as naming big.html.
                         ("grep -F needle big.html \"'big.html'\"",
                          "Exit code 2\ngrep: 'big.html': No such file or directory"),
                         # Bug this would catch: an operand that Bash expands to `'big.html'` was not counted as a
                         # word that can be that name, so the line was read as naming big.html.
                         ("grep -F needle big.html ${missing:-\"'big.html'\"}",
                          "Exit code 2\ngrep: 'big.html': No such file or directory"),
                         # Bug this would catch: a nested expansion left its outer `}` as literal text, so the operand
                         # did not count as one that can be `'big.html'`, and the line was read as naming big.html.
                         ("grep -F needle big.html ${missing:-${also_missing:-\"'big.html'\"}}",
                          "Exit code 2\ngrep: 'big.html': No such file or directory"),
                         # Bug this would catch: an operand that Bash decodes to `'big.html'` (`$'\047'` is an
                         # apostrophe) had its escapes read as literal text, and the line was read as naming big.html.
                         ("grep -F needle big.html $'\\047big.html\\047'",
                          "Exit code 2\ngrep: 'big.html': No such file or directory"),
                         # Bug this would catch: any assignment before a grep passed as one that keeps its errors in
                         # English, so a translated error on another file read as a stop before big.html.
                         ("LANG=de_DE.UTF-8 grep -F needle big.html missing.txt",
                          "Exit code 2\ngrep: missing.txt: Datei oder Verzeichnis nicht gefunden"),
                         # Bugs caught by the next four: a C setting that does not fix the language of error lines
                         # passed as one that does: LC_TIME sets no messages, an exported LC_ALL overrides LANG and
                         # LC_MESSAGES, and an exported LANGUAGE overrides C.UTF-8 (GNU gettext skips it only in C), so
                         # the translated error on missing.txt read as a stop before big.html.
                         ("LC_TIME=C grep -F needle big.html missing.txt",
                          "Exit code 2\ngrep: missing.txt: Datei oder Verzeichnis nicht gefunden"),
                         ("LANG=C grep -F needle big.html missing.txt",
                          "Exit code 2\ngrep: missing.txt: Datei oder Verzeichnis nicht gefunden"),
                         ("LC_MESSAGES=C grep -F needle big.html missing.txt",
                          "Exit code 2\ngrep: missing.txt: Datei oder Verzeichnis nicht gefunden"),
                         ("LC_ALL=C.UTF-8 grep -F needle big.html missing.txt",
                          "Exit code 2\ngrep: missing.txt: Datei oder Verzeichnis nicht gefunden"),
                         # Bug this would catch: a bare grep after a command of the same call that sets the language
                         # (export) was still taken to write its errors in English.
                         ("export LC_ALL=de_DE.UTF-8; grep -F needle big.html missing.txt",
                          "Exit code 2\ngrep: missing.txt: Datei oder Verzeichnis nicht gefunden"),
                         # Bug this would catch: any error line that is no English file error read as a bad pattern,
                         # so a bare grep, its language set before the call (Foreman started with LC_ALL=de_DE.UTF-8),
                         # had its German error on missing.txt read as a stop before big.html.
                         ("grep -F needle big.html missing.txt",
                          "Exit code 2\ngrep: missing.txt: Datei oder Verzeichnis nicht gefunden"),
                         # Bugs caught by the next five: a stop reason that ends in free text (`Unmatched [.*`,
                         # `invalid matcher .+`, `error parsing glob '.+`, `error parsing flag ...: .+`, `unrecognized
                         # flag .+`) matched a whole error on an operand whose name starts like one, so the search
                         # counted as stopped before big.html: a translated grep error, or an rg error of no FILE_FAIL.
                         ("grep -F needle big.html 'Unmatched [draft].txt'",
                          "Exit code 2\ngrep: Unmatched [draft].txt: Datei oder Verzeichnis nicht gefunden"),
                         ("grep -F needle big.html 'invalid matcher x'",
                          "Exit code 2\ngrep: invalid matcher x: Datei oder Verzeichnis nicht gefunden"),
                         ("rg -n needle big.html \"error parsing glob 'x\"",
                          "Exit code 2\nrg: error parsing glob 'x: Invalid argument (os error 22)"),
                         ("rg -n needle big.html 'error parsing flag --x: y'",
                          "Exit code 2\nrg: error parsing flag --x: y: Invalid argument (os error 22)"),
                         ("rg -n needle big.html 'unrecognized flag -x'",
                          "Exit code 2\nrg: unrecognized flag -x: Invalid argument (os error 22)"),
                         # Bugs caught by the next three: an operand whose name holds a line break split a translated
                         # error on it in two, and its first line (`grep: Unmatched [`, or an English FILE_FAIL on a
                         # pattern file) read as a stop before big.html: a name decoded by Bash or quoted.
                         ("grep -F needle big.html $'Unmatched [\\nmissing.txt'",
                          "Exit code 2\ngrep: Unmatched [\nmissing.txt: Datei oder Verzeichnis nicht gefunden"),
                         ("grep -F needle big.html 'Unmatched [\nmissing.txt'",
                          "Exit code 2\ngrep: Unmatched [\nmissing.txt: Datei oder Verzeichnis nicht gefunden"),
                         ("grep -F -f pats.txt big.html 'pats.txt: No such file or directory\nx'",
                          ("Exit code 2\ngrep: pats.txt: No such file or directory\nx: Datei oder Verzeichnis nicht "
                           "gefunden"))):
            self.transcript(("Bash", {"command": cmd}, (True, out)))
            self.assertIn(os.path.realpath(self.big), self.left(("planissues", "plan.md", "One", BODY)), cmd)

    def test_search_option_error_opens_no_file(self):
        # Bug caught: any `<word>: <text>: <text>` error line was read as an error on a file, so an rg that stopped on
        # a bad option value or glob (exit 2, no file reached) counted big.html as opened and asked for --mockup.
        for cmd, out in (("rg --max-count many -n 'Done when' big.html",
                          ("Exit code 2\nrg: error parsing flag --max-count: value is not a valid number: "
                           "invalid digit found in string")),
                         ("rg --glob '[' -n 'Done when' big.html",
                          "Exit code 2\nrg: error parsing glob '[': unclosed character class; missing ']'"),
                         # Bug caught: a system error phrase anywhere in the line made it a file error, so a glob
                         # quoting one (`[: Permission denied`) counted big.html as opened.
                         ("rg --glob '[: Permission denied' -n 'Done when' big.html",
                          ("Exit code 2\nrg: error parsing glob '[: Permission denied': unclosed character class; "
                           "missing ']'"))):
            self.transcript(("Bash", {"command": cmd}, (True, out)))
            self.assertEqual(self.left(("planissues", "plan.md", "One", BODY)), "", cmd)

    def test_missing_pattern_file_opens_no_file(self):
        # Bug caught: an error on the pattern file of -f or --file (read before any searched file) was taken as an
        # error on a file the search went on to, so `grep -f missing.txt big.html` (exit 2, big.html never read)
        # counted big.html as opened and asked for --mockup.
        for cmd, out in (("grep -f missing.txt big.html", "Exit code 2\ngrep: missing.txt: No such file or directory"),
                         ("rg --file missing.txt big.html",
                          "Exit code 2\nrg: missing.txt: No such file or directory (os error 2)"),
                         # Bugs caught by the next two: only a whole call of one search in literal words could stop
                         # before its operands, so a pattern file written `$PWD/x` (the error shows it expanded), or a
                         # search after a command that opens no file, counted big.html as opened.
                         ("grep -f \"$PWD/missing.txt\" big.html",
                          f"Exit code 2\ngrep: {self.d}/missing.txt: No such file or directory"),
                         ("pwd && grep -f missing.txt big.html",
                          f"Exit code 2\n{self.d}\ngrep: missing.txt: No such file or directory"),
                         # Bug this would catch: `2>&1` read as hiding the search's errors, so its stop did not count.
                         ("grep -f missing.txt big.html 2>&1", "Exit code 2\ngrep: missing.txt: No such file or directory"),
                         # Bugs caught by the next three: a redirection of standard output alone was read as hiding the
                         # search's errors, though they still reach the result on standard error.
                         ("grep -f missing.txt big.html >/dev/null",
                          "Exit code 2\ngrep: missing.txt: No such file or directory"),
                         ("grep -f missing.txt big.html 2>&1 >/dev/null",
                          "Exit code 2\ngrep: missing.txt: No such file or directory"),
                         ("grep -f missing.txt big.html 2>/dev/null 2>&1",
                          "Exit code 2\ngrep: missing.txt: No such file or directory"),
                         # Bug this would catch: a search after a C locale setting (its errors still start `grep:`)
                         # was not judged, so its stop before big.html did not count.
                         ("LC_ALL=C grep -f missing.txt big.html",
                          "Exit code 2\ngrep: missing.txt: No such file or directory"),
                         # Bug this would catch: an earlier language setting in the call refused a search whose own
                         # LC_ALL=C overrides it, so its stop before big.html did not count.
                         ("export LANG=de_DE.UTF-8; LC_ALL=C grep -f missing.txt big.html",
                          "Exit code 2\ngrep: missing.txt: No such file or directory")):
            self.transcript(("Bash", {"command": cmd}, (True, out)))
            self.assertEqual(self.left(("planissues", "plan.md", "One", BODY)), "", cmd)

    def test_search_stopped_before_a_command_it_skipped_opens_no_file(self):
        # Bug caught: the last command written was judged as the one that exited 2, so in `grep -f missing.txt big.html
        # && pwd` (grep stopped before big.html, Bash skipped pwd) the gate judged pwd and counted big.html as opened.
        stop = "Exit code 2\ngrep: missing.txt: No such file or directory"
        # Bugs caught by the last three: only commands joined by `&&` with no group, and no printf, were passed over,
        # so a skipped `(pwd)`, `{ pwd; }` or `printf '%s\n' done` was still judged and big.html counted.
        for cmd in ("grep -f missing.txt big.html && pwd", "grep -f missing.txt big.html &&\n  echo done && true",
                    "grep -f missing.txt big.html && (pwd)", "grep -f missing.txt big.html && { pwd; }",
                    "grep -f missing.txt big.html && printf '%s\\n' done"):
            self.transcript(("Bash", {"command": cmd}, (True, stop)))
            self.assertEqual(self.left(("planissues", "plan.md", "One", BODY)), "", cmd)
        # A later command that can exit 2 itself may have run after the search read big.html, and printed the grep
        # line from a file (here sed), so the exit is not known to be grep's and big.html still counts.
        self.transcript(("Bash", {"command": "grep -f pats.txt big.html && sed -n p notes.txt gone.txt"},
                         (True, ("Exit code 2\ngrep: pats.txt: No such file or directory\n"
                                 "sed: can't read gone.txt: No such file or directory"))))
        self.assertIn(os.path.realpath(self.big), self.left(("planissues", "plan.md", "One", BODY)))
        # Bug this would catch: any printf passed over, though one with an option error or no format exits 2 itself.
        # Here grep reads big.html, whose line `grep: pats.txt: ...` matches the pattern in pats.txt, prints it and
        # ends 0; the printf then exits 2. Passed over, grep's printed line read as its stop on its pattern file.
        with open(self.big, "w") as fh:
            fh.write("<html>\ngrep: pats.txt: No such file or directory\n" + "x" * filing_plan.MOCKUP_MIN)
        with open(os.path.join(self.d, "pats.txt"), "w") as fh:
            fh.write("grep:\n")
        printed, bad = "Exit code 2\ngrep: pats.txt: No such file or directory\n", "printf: -x: invalid option\n"
        usage = "printf: usage: printf [-v var] format [arguments]"
        for cmd, out in (("grep -F -f pats.txt big.html && printf -x", printed + "bash: line 1: " + bad + usage),
                         ("fmt=-x; grep -F -f pats.txt big.html && printf \"$fmt\"", printed + "bash: line 1: " + bad + usage),
                         ("grep -F -f pats.txt big.html && (printf)", printed + usage)):
            self.transcript(("Bash", {"command": cmd}, (True, out)))
            self.assertIn(os.path.realpath(self.big), self.left(("planissues", "plan.md", "One", BODY)), cmd)

    def test_mockup_fed_on_standard_input_needs_the_option(self):
        # Bug caught: the target of every redirection was skipped, so a mockup over 100 KiB read through standard input
        # (`head -n 20 < mock.html`) was not counted and a plan that does not name it filed without --mockup.
        for cmd in ("head -n 20 < big.html", "wc -c <big.html", "< big.html head", "x=$(<big.html)"):
            self.transcript(("Bash", {"command": cmd}, (False, "<html>")))
            self.assertIn(os.path.realpath(self.big), self.left(("planissues", "plan.md", "One", BODY)), cmd)
        # A here-document, a here-string and an output redirection open no file to read.
        self.transcript(("Bash", {"command": "cat <<big.html\nx\nbig.html"}),
                        ("Bash", {"command": "cat <<< big.html"}), ("Bash", {"command": "echo x > big.html"}))
        self.assertEqual(self.left(("planissues", "plan.md", "One", BODY)), "")

    def test_comment_and_quoted_here_document_open_no_file(self):
        # Bug caught: a comment and the body of a quoted here-document, which Bash never runs, were read as commands,
        # so `pwd # head < big.html` and a here-document holding the line `head < big.html` asked for --mockup.
        for cmd in ("pwd # head < big.html", "pwd;# cat big.html", "cat > notes.txt <<'EOF'\nhead < big.html\nEOF",
                    "cat > n.txt <<-\"EOF\"\n\t(head < big.html)\n\tEOF\npwd", "cat <<'A' <<\\B # x\ncat big.html\nA\n< big.html\nB",
                    # Bug caught by these two: one here-document whose delimiter had no quote made every body of the
                    # command, and its own plain text, read as commands, though Bash runs only a command substitution
                    # in such a body.
                    "cat <<'A' <<B\nhead < big.html\nA\nplain\nB", "cat <<B\nhead < big.html\nB",
                    # Bug caught by these two (review F1): the text from a `$(` or backquote to the body's end was read
                    # as commands, so a literal line after `$(pwd)` or `` `pwd` `` asked for --mockup.
                    "cat <<'A' <<B\nplain\nA\n$(pwd)\nhead < big.html\nB", "cat <<B\n`pwd` x\nhead < big.html\nB",
                    # Bug caught (follow-up F1): a quoted `case` in a substitution read the rest of the body as commands.
                    "cat <<B\n$(printf '%s' 'case')\nhead < big.html\nB",
                    # Bug caught (follow-up F2): a `$'EOF'` delimiter read the body's literal lines as commands.
                    "cat <<$'EOF'\nhead < big.html\nEOF",
                    # Bug caught (follow-up E2): a substitution in a quoted delimiter was read as a command, and a
                    # delimiter that was not one plain word read the body as commands; Bash runs neither.
                    "cat <<\"#$(head < big.html)\"\nplain\n#$(head < big.html)",
                    # Bug caught (follow-up F2 of round 3): the escapes of `$'E\x4fF'` were not read, so its body,
                    # which Bash ends at EOF and never runs, was read as commands.
                    "cat <<$'E\\x4fF'\nhead < big.html\nEOF",
                    # Bug caught (follow-up F5 of round 3): `case` as a plain argument was taken as a case statement,
                    # so the rest of the double quote, literal text, was read as commands.
                    "echo \"$(printf '%s' case) head < big.html\"",
                    # Bug caught (follow-up E1): a here-string's `<<<` in a substitution taken as a here-document read
                    # the rest of the double quote, literal text, as commands (the open case below passes either way).
                    "echo \"$(printf '%s' <<< x) head < big.html\""):
            self.transcript(("Bash", {"command": cmd}, (False, "")))
            self.assertEqual(self.left(("planissues", "plan.md", "One", BODY)), "", cmd)
        # Bash runs a `$(...)` or backquoted command in the body of one whose delimiter has no quote, also next to a
        # quoted one, and the commands after a body, and reads a `#` inside a word as text: each still opens big.html.
        for cmd in ("cat <<EOF\n$(head < big.html)\nEOF", "cat > n.txt <<'EOF'\nx\nEOF\nhead < big.html",
                    "cat > n.txt <<'EOF'; head < big.html\nx\nEOF", "echo a#b; head < big.html",
                    "cat <<B\n`head < big.html`\nB", "cat <<'A' <<B\nx\nA\nit's $(head < big.html)\nB",
                    # Bug caught: an ANSI-C quoted delimiter (`$'EOF'`) never found its end line, so the commands
                    # after its body were skipped.
                    "cat <<$'EOF'\nx\nEOF\nhead < big.html",
                    # Bug caught (review F2): with a `$'EOF'` delimiter the body was read as words, so the apostrophe
                    # of `it's` opened a quote that hid the `head < big.html` Bash runs after the body.
                    "cat <<$'EOF'\nit's plain text\nEOF\nhead < big.html",
                    # A substitution is read to its own close, not to the first `)` or line: a `)` in quotes, a nested
                    # `$(...)` in double quotes, a comment, a line break, a `case` pattern and an escaped backquote
                    # do not end it early, so the open after each still counts.
                    "cat <<B\n$(echo \")\"; head < big.html)\nB", "cat <<B\n$(echo \"$(pwd)\"; head < big.html)\nB",
                    "cat <<B\n$(pwd # )\nhead < big.html)\nB", "cat <<B\n$(case x in x) head < big.html;; esac)\nB",
                    "cat <<B\n`echo \\`pwd\\`; head < big.html`\nB",
                    # Bug caught (follow-up F2): after a `$'EOF'` body the rest was cut at each line break, so the
                    # quote over two lines left `second' < big.html` an open quote that hid the redirection.
                    "cat <<$'EOF'\nplain\nEOF\nprintf '%s' 'first\nsecond' < big.html",
                    # The same two shapes through the fallback, for a delimiter whose escapes the reader does not read
                    # (`$'E\cAF'`): the rest is read whole and loose, so neither quote hides the open.
                    "cat <<$'E\\cAF'\nit's text\nE\x01F\nhead < big.html",
                    "cat <<$'E\\cAF'\nx\nE\x01F\nprintf '%s' 'first\nsecond' < big.html",
                    # Bug caught (follow-up E3): both shapes in one command; the body's apostrophe put the whole read
                    # out of step and the line read cut the quote, so neither read saw the open.
                    "cat <<$'E\\x4fF'\nit's plain text\nEOF\nprintf '%s' 'first\nsecond' < big.html",
                    # Bug caught (follow-up F3): a substitution inside double quotes was read as quoted text, never run.
                    "cat <<B\n$(printf '%s' \"$(head < big.html)\")\nB", "echo \"$(head < big.html)\"",
                    # Bug caught (follow-up E1): a here-string's `<<<` in a substitution was taken as a here-document,
                    # so the quote ran to the command's end and hid the `< big.html` after it.
                    "echo \"$(printf '%s' <<< x)\" < big.html",
                    # Bug caught: a substitution with no `)` found (a here-document in it) was read to the end as one
                    # command, so a quote in that rest hid the open after it.
                    "echo \"$(cat <<X\nfoo\nX\n)\" < big.html",
                    "cat <<B\n$(case x in x) echo;; esac) it's\n$(head < big.html)\nB",
                    # Bug caught (follow-up F1 of round 3): the loose read split `<>` into `<` and `>`, so a read-write
                    # open after the body was not counted; the first row reads the escapes, the second (`\cA`, an
                    # escape the reader does not read) goes through the loose read.
                    "cat <<$'E\\x4fF'\nit's plain text\nEOF\nprintf '%s' 'first\nsecond' <> big.html",
                    "cat <<$'E\\cAF'\nit's plain text\nE\x01F\nprintf '%s' 'first\nsecond' <> big.html",
                    # Bug caught (follow-up F3 of round 3): an escaped `$'...'` target ended in a line break, so the
                    # HTML name check missed the file Bash opens.
                    "head < $'b\\x69g.html'",
                    # Bug caught (follow-up F4 of round 3): a line continuation before `case` hid the word, so the
                    # substitution ended at the pattern's `)` and the open Bash runs was missed.
                    "cat <<B\n$(\\\ncase x in x) head < big.html;; esac)\nB"):
            self.transcript(("Bash", {"command": cmd}, (False, "")))
            self.assertIn(os.path.realpath(self.big), self.left(("planissues", "plan.md", "One", BODY)), cmd)

    def test_mockup_opened_early_in_a_long_session_still_counts(self):
        # Bug caught: only the last 20 MiB of the transcript was read, so a mockup opened before more than 20 MiB of
        # later entries dropped out, and the plan filed without --mockup.
        self.transcript(("Read", {"file_path": self.big}))
        filler = json.dumps({"cwd": self.d, "message": {"content": "x" * (1024 * 1024)}}) + "\n"
        with open(self.tr, "a") as fh:
            fh.writelines(filler for _ in range(21))
        self.assertIn(os.path.realpath(self.big), self.left(("planissues", "plan.md", "One", BODY)))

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

    def test_refused_umbrella_does_not_suggest_attaching_unfiled_children(self):
        for rc, issues in ((2, 1), (1, 2)):  # too few issues, then a plan item in no body
            err = io.StringIO()
            with self.subTest(rc=rc), mock.patch.dict(os.environ), redirect_stderr(err), \
                    mock.patch.object(common_filing.common, "askrun", return_value=(rc, "")) as run:
                os.environ.pop("CONVEYOR_FOREMAN_ASK", None)
                result = common_filing.ask("alpha", self.d, "planissues", "plan.md", "--umbrella",
                                           *("T", BODY) * issues)
                self.assertIn("planissues plan.md --umbrella", run.call_args.args[0])
                self.assertEqual(result, (rc, ""), err.getvalue())
                self.assertNotIn("attach any missing children", err.getvalue())

    def test_ask_allows_time_to_attach_every_umbrella_child(self):
        # The ask could time out after filing all 40 issues but before attaching the last child.
        err = io.StringIO()
        with mock.patch.object(common_filing.common, "askrun", return_value=(124, "")) as run, \
                mock.patch.object(common_filing.common, "filed_put"), \
                mock.patch.dict(os.environ), redirect_stderr(err):
            os.environ.pop("CONVEYOR_FOREMAN_ASK", None)
            result = common_filing.ask("alpha", self.d, "planissues", "plan.md", "--mockup", self.big,
                                       "--umbrella", "--filed", "12", *("Title", BODY) * 40, limit=45)
        self.assertEqual(result, (124, ""), err.getvalue())
        self.assertEqual(run.call_args.args[1], 45 + (40 * 2 + 39 * 2) * 60)
        self.assertIn("attach any missing children", err.getvalue())

    def test_ask_finds_the_bodies_after_check_and_filed(self):
        # Bug caught (issue 3293): the ask did not know --check or --filed <n>, so it read a title (after --check) or the
        # number <n> (after --filed) as the first body, refused a valid plan with "the body has no line Benefit:" and
        # named no issue. The stub engine records the arguments it got.
        os.makedirs(self.d + "/.conveyor")
        os.makedirs(self.d + "/conveyor")
        with open(self.d + "/.conveyor/project.json", "w") as fh:
            fh.write("{}")
        got = self.d + "/got"
        with open(self.d + "/conveyor/conveyor.sh", "w") as fh:
            fh.write(f'printf "%s\\0" "$@" > {got}\n')
        bad = "## Cause\nThe item.\n## Done when\n- It lands."
        err = io.StringIO()
        with mock.patch.object(filing_plan, "_session", return_value=("", [])), \
                mock.patch.object(common_filing.plugin_issue, "refusal", return_value=("", "")), \
                mock.patch.dict(os.environ, {"ASK_LIMIT": "45"}), redirect_stderr(err):
            os.environ.pop("CONVEYOR_FOREMAN_ASK", None)  # patch.dict puts it back
            # Skipping --umbrella keeps the titles out of the body checks.
            for opts in (("--mockup", self.big, "--check"), ("--filed", "12"), ("--umbrella",)):
                args = ("planissues", "plan.md", *opts, "One", BODY, "Two", BODY)
                if os.path.exists(got):
                    os.unlink(got)
                self.assertEqual(common_filing.ask("alpha", self.d, *args), (0, ""), f"{opts}: {err.getvalue()}")
                with open(got) as fh:
                    self.assertEqual(tuple(fh.read().split("\0")[:-1]), args, f"{opts}: the engine got each argument")
                os.unlink(got)
                err.truncate(0)
                rc = common_filing.ask("alpha", self.d, *args[:-1], bad)
                self.assertEqual(rc, (2, ""), f"{opts}: a body with no Benefit line is refused")
                self.assertIn("not filed: issue 2: the body has no line", err.getvalue(), opts)
                self.assertFalse(os.path.exists(got), f"{opts}: the refused ask ran the engine")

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


class Ansi(unittest.TestCase):
    def test_escapes_read_as_bash_reads_them(self):
        # Bug caught (follow-ups F2, F3 of round 3): `$'...'` escapes were not read, so `$'E\x4fF'` was no EOF and
        # `$'b\x69g.html'` no big.html. An unknown pair stays as Bash leaves it; a shape whose text Bash cuts or gives
        # by the locale is None, so the caller reads it as text it cannot know.
        ansi = filing_plan.filing_heredoc.ansi
        for body, text in (("", ""), ("EOF", "EOF"), ("E\\x4fF", "EOF"), ("b\\151g", "big"), ("a\\tb\\\\c\\'", "a\tb\\c'"),
                           ("\\q\\x\\8", "\\q\\x\\8"), ("\\x41\\x42", "AB")):
            self.assertEqual(ansi(body), text, body)
        for body in ("E\\cAF", "\\u00e9", "\\U1F600", "a\\0b", "\\x80", "\\377"):
            self.assertIsNone(ansi(body), body)


if __name__ == "__main__":
    unittest.main()

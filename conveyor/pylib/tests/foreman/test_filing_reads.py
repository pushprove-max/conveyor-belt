# SPDX-License-Identifier: Apache-2.0
"""The filing hook's verdict (pylib/foreman/filing_cause.py main and verdict) on a search that names a filing command
and on a Done-when section with an indented heading (filing_exceptions.py) or with no item (filing_donewhen.py), and its
refusal when the checks stop on an error (filing.py _cause). Run by conveyor/unit/unit.sh when one changes: PYTHONPATH=conveyor python3 -S -m unittest."""
# unit: conveyor/pylib/foreman/filing_cause.py
# unit: conveyor/pylib/foreman/filing_exceptions.py
# unit: conveyor/pylib/foreman/filing_donewhen.py
# unit: conveyor/pylib/foreman/filing.py
# unit: conveyor/pylib/foreman/filing_fast.py
# unit: conveyor/pylib/foreman/start.py
# unit: conveyor/pylib/foreman/common.py
import io
import json
import os
import shutil
import subprocess
import tempfile
import unittest
from unittest import mock

from pylib.foreman import (
    common,
    filing,
    filing_cause,
    filing_donewhen,
    filing_exceptions,
    filing_fast,
    main,
    run,
    start,
)

GOOD = """## What happens now
The pane shows no board.
## Cause
The file is never trimmed.
Benefit: the pane shows the board in the live case.
## Done when
- A test shows the board in the pane."""


def hook(cmd):
    """The hook input of a Bash call of cmd."""
    return json.dumps({"tool_input": {"command": cmd}})


class Verdict(unittest.TestCase):
    """A temp folder (TMPDIR) that holds the body file, and a repository folder (CONVEYOR_MAIN)."""

    def setUp(self):
        self.t = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.t, True)
        os.mkdir(self.t + "/tmp")
        os.mkdir(self.t + "/alpha")
        env = mock.patch.dict(os.environ, TMPDIR=self.t + "/tmp", CONVEYOR_MAIN=self.t + "/alpha")
        env.start()
        self.addCleanup(env.stop)

    @staticmethod
    def run_main(raw):
        """(exit, stdout) of the hook's main on the hook input raw."""
        stdin, out = io.TextIOWrapper(io.BytesIO(raw.encode())), io.TextIOWrapper(io.BytesIO(), encoding="utf-8")
        with mock.patch("sys.stdin", stdin), mock.patch("sys.stdout", out):
            rc = filing_cause.main([])
            out.flush()
        return rc, out.buffer.getvalue().decode()

    def body(self, text):
        """The hook's verdict on gh issue create of a body file that holds text."""
        p = self.t + "/tmp/body.md"
        with open(p, "w", encoding="utf-8") as f:
            f.write(text)
        return self.run_main(hook(f"gh issue create --title t --body-file {p}"))

    def test_search_with_a_redirection_is_no_filing(self):
        # Bug caught: a search that names `conveyor.sh testissue` and ends with a stream redirection (2>/dev/null) was
        # not read word for word, so its pattern was read as a testissue filing and the search refused.
        for cmd in ("rg -n 'conveyor.sh testissue' docs/foreman.md 2>/dev/null", "grep -rn 'ask alpha testissue' docs 2>&1"):
            self.assertEqual(self.run_main(hook(cmd)), (3, ""), cmd)

    def test_search_of_a_file_glob_is_no_filing(self):
        # Bug caught (self-heals list, E2): a glob (docs/*.md) in a search was refused by the word-for-word read, so
        # the search's quoted pattern was read as a testissue filing and the search refused.
        self.assertEqual(self.run_main(hook("rg -n 'conveyor.sh testissue' docs/*.md 2>/dev/null")), (3, ""))

    def test_search_with_line_continuation_is_no_filing(self):
        # Bug caught (self-heals h594cbc163060): _command_parts() split at a Bash line continuation (\ + newline), so
        # strict_words() refused the trailing backslash and card_text() exposed the search pattern as a filing.
        for cmd in ("rg -n 'conveyor.sh testissue' \\\n docs/*.md 2>/dev/null",
                    "rg -n 'conveyor.sh testissue' docs/*.md \\\n 2>/dev/null"):
            self.assertEqual(self.run_main(hook(cmd)), (3, ""), cmd)

    def test_line_continuation_hides_no_filing(self):
        # Guard check: escaped backslash before newline, backslash in double quotes, command separators after a
        # continuation, pipes and heredocs must not hide a real filing command.
        for cmd in ("rg -n 'conveyor.sh testissue' \\\\\nforeman.sh ask alpha testissue t.test.sh 'Title' 'body'",
                    "rg -n x docs/*.md \\\n && foreman.sh ask alpha testissue t.test.sh 'Title' 'body'",
                    "rg -n x docs/*.md \\\n ; foreman.sh ask alpha testissue t.test.sh 'Title' 'body'",
                    "rg -n x docs/*.md \\\n | foreman.sh ask alpha testissue t.test.sh 'Title' 'body'",
                    'rg -n "foo\\" ; foreman.sh ask alpha testissue t.test.sh Title body',
                    "rg -n x <<EOF\nforeman.sh ask alpha testissue t.test.sh 'Title' 'body'\nEOF"):
            rc, out = self.run_main(hook(cmd))
            self.assertTrue(rc == 0 and out, f"{cmd}: {(rc, out)}")

    def test_redirection_hides_no_filing(self):
        # Catches a SEARCH_REDIR read that hid a real command: a testissue in a search's command substitution, and one
        # with a redirection that is no search, are still checked filings (refused here: no Cause in their body).
        for cmd in ("rg x $(conveyor.sh testissue t.test.sh 'Title' 'body') 2>/dev/null",
                    "bash conveyor.sh testissue t.test.sh 'Title' 'body' 2>/dev/null"):
            rc, out = self.run_main(hook(cmd))
            self.assertTrue(rc == 0 and out, f"{cmd}: {(rc, out)}")

    def test_say_and_says_do_not_turn_card_behaviour_into_a_docs_rule(self):
        for line in ("- The card page says the reason when no log exists",
                     "- The cards say when no log exists"):
            self.assertEqual(self.body(GOOD + "\n" + line), (0, ""), line)
        rule = "- A page in docs/ must always state a rule"
        self.assertEqual(self.body(GOOD + "\n" + rule),
                         (0, filing_exceptions.NO_EXCEPTIONS % rule + "\n"), rule)

    def test_flat_doc_rule_requires_doc_outside_quotes_and_doc_verb(self):
        # Bug caught (#4688): DOC and FLAT matched quoted example text (`# AGENTS.md instructions`) and lines with no
        # verb asking a doc to state a rule (docs/board.md and no-actions.sh passing checks).
        for line in (
            "- A Codex user record that starts with `# AGENTS.md instructions` and a line break gives no bubble",
            "- A Codex user record that starts with `# AGENTS.md instructions` and says no bubble",
            "- Docs (docs/board.md) and narrowed `.conveyor/checks/no-actions.sh` pass `bash .conveyor/checks.sh`",
            '- A line quoting "docs/board.md says that a card never waits" passes',
            "- A line quoting 'docs/board.md says that a card never waits' passes",
            "- A line quoting “docs/board.md says that a card never waits” passes",
            "- A line quoting ‘docs/board.md says that a card never waits’ passes",
        ):
            self.assertEqual(self.body(GOOD + "\n" + line), (0, ""), line)
        for rule in (
            "- docs/board.md says that a card never waits",
            "- `docs/board.md` says that a card never waits",
            "- docs/board.md gives the rule that no card waits",
            '- docs/board.md says "never wait"',
            "- A line with ``unclosed and docs/board.md says no`",
        ):
            self.assertEqual(self.body(GOOD + "\n" + rule),
                             (0, filing_exceptions.NO_EXCEPTIONS % rule + "\n"), rule)

    def test_indented_heading_in_done_when_ends_no_section(self):
        # Bug caught: an indented `## Done when` heading inside the real section ended it for the Exceptions check, so
        # DONEWHEN's flat docs item after it went unchecked and the issue was filed with no Exceptions line.
        self.assertEqual(self.body(GOOD + "\n ## Done when\n- docs/x.md says no tests run\n"),
                         (0, filing_exceptions.NO_EXCEPTIONS % "- docs/x.md says no tests run" + "\n"))

    def test_no_break_space_heading_leaves_no_item(self):
        # Bug caught (review E1): with `- <no-break space>`, then `##<no-break space>Notes` and `- y`, both filing gates
        # counted the no-break space bullet as text (stopping there), though DONEWHEN drops it, ends the section at the
        # Notes heading and reads no item.
        # The hook, then gh_write's issueform in bash: no direct Python call runs the bash function.
        text = GOOD.replace("- A test shows the board in the pane.", "- \xa0\n##\xa0Notes\n- y\n")
        rc, out = self.body(text)
        self.assertTrue(rc == 0 and filing_donewhen.ISSUEFORM_WHY in out, f"the hook's verdict of {text!r}: {(rc, out)}")
        r = subprocess.run(["bash", "-c", '. "$1" || exit 3; issueform "$2"', "_", f"{common.CODE}/lib/issueform.sh", text],
                           check=False, capture_output=True, text=True)
        self.assertEqual((r.returncode, r.stdout), (1, filing_donewhen.ISSUEFORM_WHY + "\n"),
                         f"lib/issueform.sh on {text!r}: {r.stderr}")

    def test_indented_example_under_notes_is_no_section(self):
        # Bug caught: an indented `## Done when` example under `## Notes` was read as the Done-when section and its
        # flat docs line refused, though issueform reads only a heading at the line start.
        self.assertEqual(self.body(GOOD + "\n## Notes\n- Example:\n ## Done when\n - docs/x.md says no tests run\n"),
                         (0, ""))


class InProcess(unittest.TestCase):
    """foreman.sh filing's checks run in its own process (filing._cause: filing_cause.decision), not in filing-cause.sh."""

    def test_ordinary_filing_without_a_hold_allows_background_and_empty_records(self):
        with tempfile.NamedTemporaryFile() as body, mock.patch.dict(os.environ, CONVEYOR_LANE=""), \
                mock.patch.object(common, "foreman", return_value=False):
            body.write(b"A short question.")
            body.flush()
            cmd = f"gh issue create -R example/outside --title t --body-file {body.name}"
            for background, records in [(True, [("alpha", os.path.dirname(body.name))]), (False, [])]:
                payload = {"tool_input": {"command": cmd, "run_in_background": background}}
                out = io.StringIO()
                with self.subTest(background=background), mock.patch.object(common, "records", return_value=records), \
                        mock.patch.object(run, "IN", json.dumps(payload)), mock.patch.object(run, "VALS", [payload]), \
                        mock.patch("sys.stdout", out):
                    self.assertEqual(main._filing_hook("filing"), 0, payload)
                    self.assertEqual(out.getvalue(), "", payload)

    def test_ordinary_filing_unreadable_target_denies_without_hold_reason(self):
        # Bug caught (self-heals hcb8dc6c6bb60): an ordinary session (check_only=True) takes no hold, but an expansion
        # in -R was still refused with the Foreman's "cannot set only that project's new issues to start held" reason.
        with tempfile.TemporaryDirectory() as d, mock.patch.dict(os.environ, CONVEYOR_LANE=""), \
                mock.patch.object(common, "foreman", return_value=False), \
                mock.patch.object(common, "records", return_value=[("alpha", d)]):
            payload = {"tool_input": {"command": 'gh issue create -R "$R" --title t --body-file b.md'}}
            out = io.StringIO()
            with mock.patch.object(run, "IN", json.dumps(payload)), mock.patch.object(run, "VALS", [payload]), \
                    mock.patch("sys.stdout", out):
                self.assertEqual(main._filing_hook("filing"), 0, payload)
        got = json.loads(out.getvalue())["hookSpecificOutput"]
        self.assertEqual(got["permissionDecision"], "deny", got)
        self.assertIn("cannot check whether this project runs Conveyor", got["permissionDecisionReason"])
        self.assertNotIn("start held", got["permissionDecisionReason"])

    def test_a_check_that_stops_on_an_error_refuses_the_filing(self):
        # Bug caught: an error in the checks printed no refusal, and was read as an issue that passed every check.
        out = io.StringIO()
        with mock.patch.object(run, "IN", hook("gh issue create --title t --body-file b.md")), \
                mock.patch.object(common, "foreman", lambda _sid: True), \
                mock.patch.object(filing, "decision", mock.Mock(side_effect=ValueError("bad body"))), \
                mock.patch("sys.stdout", out):
            admitted = filing.admit()
        self.assertFalse(admitted, out.getvalue())
        d = json.loads(out.getvalue())["hookSpecificOutput"]
        self.assertEqual(d["permissionDecision"], "deny", d)
        self.assertIn("the filing checks did not run (ValueError: bad body)", d["permissionDecisionReason"])

    def test_fast_check_no_regex_bypass(self):
        # Quoted gh and computed subcommands still need scoping when the target is present.
        denied_cmds = [
            "gh issue -R other/beta edit 5 --body x",
            "gh -R other/beta issue edit 5 --body x",
            'g"h" issue edit 5 -R other/beta --body x',
            r"gh issue -R other/beta $'\x65dit' 5 --body x",
            "e=ed; gh issue -R other/beta ${e}it 5 --body x",
            "bash -c 'conveyor.sh control release 5'",
            "eval 'gh issue -R other/beta edit 5 --body x'",
        ]
        allowed_cmds = [
            # Built-up names with no target in the text are outside the Fast check.
            (r"g$''h issue -R other/beta $'\x65dit' 5 --body x", None),
            ("g=g; e=ed; ${g}h issue -R other/beta ${e}it 5 --body x", None),
            (r"printf '\x67h issue -R other/beta \x65dit 5 --body x' | bash", None),
            ("gh issue edit 5 --body-file b.md", True),
            ("gh issue edit 5 -R example/alpha --title 'Updated'", True),
            ("ls -la", None),
            ('git commit -m "document gh issue edit"', None),
            ("git add -A && git commit -m \"$(cat <<'EOF'\nfix: scope control release\nEOF\n)\"", None),
            ("gh issue view 5", None),
        ]
        with mock.patch.object(filing_fast, "fast_lane_context", lambda _ev: ("/tmp/alpha", "example/alpha")), \
                mock.patch.object(filing_fast, "_git_main", lambda _d: "/tmp/alpha"):
            for cmd in denied_cmds:
                reasons = []
                with mock.patch.object(run, "IN", hook(cmd)):
                    got = filing_fast.fast_check(reasons.append)
                self.assertIs(got, False, f"expected deny for {cmd!r}, got {got!r}")
                self.assertTrue(reasons, f"missing deny reason for {cmd!r}")
            for cmd, want in allowed_cmds:
                reasons = []
                with mock.patch.object(run, "IN", hook(cmd)):
                    got = filing_fast.fast_check(reasons.append)
                self.assertIs(got, want, f"for {cmd!r}: got {got!r} want {want!r} reasons={reasons}")

    def test_fast_check_gh_allowlist(self):
        # Bug caught (follow-up #0 F1 / E1): _fast_words_unsafe() checked only for "edit" in gh commands, letting
        # gh api PATCH, gh alias set / alias invocation, non-allowlisted gh subcommands, env overrides, and wrappers
        # bypass fast_check() and admit() with no lane-fast deny or ruling log.
        denied_cmds = [
            "gh api -X PATCH repos/other/beta/issues/5 -f body=x",
            "gh alias set e 'issue edit'",
            "gh e 5 -R other/beta --body x",
            "gh api repos/other/beta/issues/5",
            "gh issue close 5 -R other/beta",
            "gh -R other/beta issue view 5",
            "gh issue -R other/beta view 5",
            "GH_REPO=other/beta gh issue view 5",
            "GH_PAGER=\"sh -c 'gh issue edit 5 -R other/beta --body x'\" gh issue view 5",
            "gh-write issue view 5",
            "/usr/bin/gh issue view 5",
            "env gh api -X PATCH repos/other/beta/issues/5 -f body=x",
            "env /usr/bin/gh e 5 -R other/beta --body x",
            "env -S 'gh api -X PATCH repos/other/beta/issues/5 -f body=x'",
            "nice gh e 5 -R other/beta --body x",
            "gh issue view 5 && gh api -X PATCH repos/other/beta/issues/5 -f body=x",
        ]
        allowed_cmds = [
            # A shell with -c used to be refused even when it ran only git.
            ("bash -c 'git status'", None),
            ("gh issue view 5", None),
            ("gh issue list", None),
            ("gh pr view 12", None),
            ("gh repo view", None),
            ("gh issue create --title t --body-file b.md", None),
            ("git add -- conveyor/tests/stubs/gh", None),
            ("gh issue edit 5 --body-file b.md", True),
        ]
        with mock.patch.object(filing_fast, "fast_lane_context", lambda _ev: ("/tmp/alpha", "example/alpha")), \
                mock.patch.object(filing_fast, "_git_main", lambda _d: "/tmp/alpha"):
            for cmd in denied_cmds:
                reasons = []
                with mock.patch.object(run, "IN", hook(cmd)):
                    got = filing_fast.fast_check(reasons.append)
                self.assertIs(got, False, f"expected deny for {cmd!r}, got {got!r}")
                self.assertTrue(reasons, f"missing deny reason for {cmd!r}")
            for cmd, want in allowed_cmds:
                reasons = []
                with mock.patch.object(run, "IN", hook(cmd)):
                    got = filing_fast.fast_check(reasons.append)
                self.assertIs(got, want, f"for {cmd!r}: got {got!r} want {want!r} reasons={reasons}")
            # Verify through filing.admit() so files.jq kept_tokens dropping gh api PATCH cannot skip denial.
            payload = hook("gh api -X PATCH repos/other/beta/issues/5 -f body=x")
            out = io.StringIO()
            with mock.patch.object(run, "IN", payload), mock.patch.object(run, "VALS", [json.loads(payload)]), \
                    mock.patch("sys.stdout", out):
                self.assertFalse(filing.admit(), out.getvalue())
        got = json.loads(out.getvalue())["hookSpecificOutput"]
        self.assertEqual(got["permissionDecision"], "deny", got)

    def test_fast_check_data_sed_noexec_allowlists(self):
        # Bug caught (self-heals h9ef05eae78b8 / E5): _FAST_DATA_CMDS, _fast_is_safe_sed, and _fast_is_safe_noexec
        # had no tests exercising their allowed gh-named paths or the mutating/exec shapes they must still refuse.
        allowed_cmds = [
            "sed -n 1,40p conveyor/commands/gh-write.sh",
            "sed -n '1p;5,10p' conveyor/commands/gh-write.sh",
            "sed -n 1p -- -gh.sh",
            "cat conveyor/commands/gh-write.sh",
            "head -n 20 conveyor/commands/gh-write.sh",
            "tail -n 20 conveyor/commands/gh-write.sh",
            "wc -l conveyor/commands/gh-write.sh",
            "chmod +x conveyor/tests/stubs/gh",
            "shellcheck conveyor/commands/gh-write.sh",
            "bash -n conveyor/commands/gh-write.sh",
            "sh -n conveyor/commands/gh-write.sh",
            "dash -n conveyor/commands/gh-write.sh",
            "bash -n -- -gh.sh",
        ]
        denied_cmds = [
            "sed -i 's/a/b/' conveyor/commands/gh-write.sh",
            "sed 1e conveyor/commands/gh-write.sh",
            "sed -n 1p conveyor/commands/gh-write.sh -i",
            "sed -n '1p;2e' conveyor/commands/gh-write.sh",
            "bash -n -c 'gh issue edit 5 -R other/beta'",
            "bash -n -x conveyor/commands/gh-write.sh",
            "GH_PAGER=x bash -n conveyor/commands/gh-write.sh",
            "cat conveyor/commands/gh-write.sh | bash",
        ]
        with mock.patch.object(filing_fast, "fast_lane_context", lambda _ev: ("/tmp/alpha", "example/alpha")), \
                mock.patch.object(filing_fast, "_git_main", lambda _d: "/tmp/alpha"):
            for cmd in allowed_cmds:
                reasons = []
                with mock.patch.object(run, "IN", hook(cmd)):
                    got = filing_fast.fast_check(reasons.append)
                self.assertIs(got, None, f"expected allow for {cmd!r}, got {got!r} reasons={reasons}")
            for cmd in denied_cmds:
                reasons = []
                with mock.patch.object(run, "IN", hook(cmd)):
                    got = filing_fast.fast_check(reasons.append)
                self.assertIs(got, False, f"expected deny for {cmd!r}, got {got!r}")
                self.assertTrue(reasons, f"missing deny reason for {cmd!r}")

    def test_fast_filing_does_not_refuse_git_substitution_without_a_target(self):
        payload = hook('x=$(git rev-parse HEAD); git log -1 "$x"')
        out = io.StringIO()
        with mock.patch.object(run, "IN", payload), mock.patch.object(run, "VALS", [json.loads(payload)]), \
                mock.patch.object(filing_fast, "fast_lane_context", return_value=("/tmp/alpha", "example/alpha")), \
                mock.patch.object(filing.lane_files, "activity", return_value=()), \
                mock.patch.object(common, "foreman", return_value=False), mock.patch("sys.stdout", out):
            self.assertEqual(main._filing_hook("filing"), 0)
        self.assertEqual(out.getvalue(), "", payload)

    def test_fast_check_unparsed_ordinary_commands(self):
        # Unparsed commands without a target used to be refused even for ordinary shell work.
        allowed_cmds = [
            "echo $HOME",
            'printf \'%s\\n\' "$HOME"',
            "ls *.md",
            "npm test > /tmp/out 2>&1",
            "bash conveyor/conveyor.test.sh lanefastedit 2>&1 | tail -5",
            "cat foo > /tmp/out",
            'echo "$HOME" && ls *.md',
            "bash conveyor/conveyor.test.sh 2>&1 | bash",
            "g*h issue edit 5 -R other/beta",
            "env /usr/bin/g[h] issue edit 5 -R other/beta --body x",
            "timeout 9 /usr/bin/g? issue edit 5 -R other/beta --body x",
            "ls | xargs /usr/bin/g[h] issue edit 5 -R other/beta --body x",
            "g=g; ${g}h issue -R other/beta",
            "env $CMD",
            "echo $HOME | sh",
        ]
        denied_cmds = [
            "echo $(gh issue edit 5 -R other/beta --body x)",
            "echo `gh issue edit 5 -R other/beta --body x`",
            "npm test > $(gh issue edit 5 -R other/beta)",
            "e=ed; gh issue -R other/beta ${e}it 5 --body x",
            "gh issue view $N",
            "cat <<EOF\ngh issue edit 5\nEOF",
            "npm test > /tmp/out 2>&1 && gh api repos/other/beta",
        ]
        with mock.patch.object(filing_fast, "fast_lane_context", lambda _ev: ("/tmp/alpha", "example/alpha")), \
                mock.patch.object(filing_fast, "_git_main", lambda _d: "/tmp/alpha"):
            for cmd in allowed_cmds:
                reasons = []
                with mock.patch.object(run, "IN", hook(cmd)):
                    got = filing_fast.fast_check(reasons.append)
                self.assertIs(got, None, f"expected allow for {cmd!r}, got {got!r} reasons={reasons}")
            for cmd in denied_cmds:
                reasons = []
                with mock.patch.object(run, "IN", hook(cmd)):
                    got = filing_fast.fast_check(reasons.append)
                self.assertIs(got, False, f"expected deny for {cmd!r}, got {got!r}")
                self.assertTrue(reasons, f"missing deny reason for {cmd!r}")

    def test_fast_lane_own_config(self):
        """Bug caught (#4593): filing_fast.fast_lane_context() and start.fastlane() called git config --worktree,
        opening sibling worktrees' HEAD files and reading shared config protocol.allow=never when
        extensions.worktreeConfig was unset."""
        with tempfile.TemporaryDirectory() as d:
            repo, fast, card, bad = (os.path.join(d, n) for n in ("repo", "fast", "card", "bad"))
            git = ["git", "-c", "user.name=t", "-c", "user.email=t@example.com"]

            def grun(*a, cwd=repo):
                subprocess.run([*git, "-C", cwd, *a], check=True, capture_output=True)

            os.makedirs(repo)
            grun("init", "-q", "-b", "main")
            grun("commit", "-q", "--allow-empty", "-m", "init")
            grun("worktree", "add", "-q", "-b", "fast-wt", fast)
            grun("worktree", "add", "-q", "-b", "card-wt", card)
            grun("worktree", "add", "-q", "-b", "bad-wt", bad)
            bad_head = os.path.join(
                subprocess.run(["git", "-C", bad, "rev-parse", "--path-format=absolute", "--git-dir"],
                               check=True, capture_output=True, text=True).stdout.strip(),
                "HEAD",
            )
            # Shared config alone (without extensions.worktreeConfig) must not mark any checkout as a fast lane.
            grun("config", "protocol.allow", "never")
            os.chmod(bad_head, 0o000)
            try:
                calls = []
                real_out = common._out

                def spy_out(argv, *a, **kw):
                    calls.append(list(argv))
                    return real_out(argv, *a, **kw)

                with mock.patch.object(common, "_out", side_effect=spy_out), \
                        mock.patch.dict(os.environ, {"CONVEYOR_LANE": ""}, clear=False), \
                        mock.patch.object(run, "say", lambda _obj: None):
                    for path in (repo, card):
                        self.assertIsNone(filing_fast.fast_lane_context({"cwd": path}))
                        with mock.patch.object(run, "VALS", [{"cwd": path, "source": "compact"}]):
                            self.assertFalse(start.fastlane())
                    grun("config", "extensions.worktreeConfig", "true")
                    grun("config", "--worktree", "protocol.allow", "never", cwd=fast)
                    ctx = filing_fast.fast_lane_context({"cwd": fast})
                    self.assertIsNotNone(ctx)
                    self.assertEqual(os.path.realpath(ctx[0]), os.path.realpath(repo))
                    with mock.patch.object(run, "VALS", [{"cwd": fast, "source": "compact"}]):
                        self.assertTrue(start.fastlane())
                    self.assertIsNone(filing_fast.fast_lane_context({"cwd": card}))
                    with mock.patch.object(run, "VALS", [{"cwd": card, "source": "compact"}]):
                        self.assertFalse(start.fastlane())
                self.assertFalse(any("--worktree" in c for c in calls), f"called git config --worktree: {calls}")
            finally:
                os.chmod(bad_head, 0o644)


if __name__ == "__main__":
    unittest.main()

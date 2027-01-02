# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/context.py: the manual line of the Foreman's start (context_head, issue 2736). Without it a Foreman in
another project searched the code and its history for what a release fixed, and named fixed problems as open. Each
case runs in a folder of its own and puts back the module's globals and the environment. Run by conveyor/unit/unit.sh
when pylib/foreman/context.py changes: PYTHONPATH=conveyor python3 -S -m unittest."""
import contextlib
import io
import os
import re
import shutil
import tempfile
import unittest
from unittest import mock

from pylib.foreman import common, context, start

# The checkout this test runs from: pylib/tests/foreman/ is three folders under conveyor/.
CHECKOUT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.realpath(
    __file__))))))
PAGES = ("docs/foreman.md", "docs/commands.md", "docs/releases.md", "conveyor/README.md")


class ManualLine(unittest.TestCase):
    def setUp(self):
        self.t = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.t, True)
        saved = {k: getattr(common, k) for k in ("CODE", "FD", "NAME")}
        self.addCleanup(lambda: [setattr(common, k, v) for k, v in saved.items()])
        env = mock.patch.dict(os.environ, {"XDG_DATA_HOME": self.t + "/data"})
        env.start()
        self.addCleanup(env.stop)
        common.FD, common.NAME = self.t + "/fd", "Foreman"  # no state.md: no archive run
        names = mock.patch.object(context, "names", return_value="alpha")  # no records to read
        names.start()
        self.addCleanup(names.stop)

    def test_main_repair(self):
        # Without filing instructions a Foreman can leave the repair waiting for a slot.
        self.assertIn("start the title with 'Fix tests on main'", context.context_head())

    def test_session_browser_default(self):
        """A missing default sends pages to a browser the owner cannot see in the dock."""
        default = "Virtual Browser by default"
        with mock.patch.dict(os.environ, {"CONVEYOR_CARD": ""}), \
                mock.patch.multiple(context.run, SID="", VALS=[{"source": "compact"}]), \
                mock.patch.object(context.run, "say") as say, mock.patch.object(start, "title", return_value=""), \
                mock.patch.object(common, "foreman") as foreman, \
                mock.patch.object(common, "worktree_protocol_allow", return_value="never"), \
                mock.patch.object(context, "launcher", return_value=""), \
                mock.patch.object(context, "_subagent_warning", return_value=""), \
                mock.patch.object(context, "context_mid", return_value="\n"), mock.patch.object(context, "live", return_value=[]):
            for url, pane, path, expected in (
                    ("http://127.0.0.1:9000", "", self.t, True),
                    ("", "%1", CHECKOUT + "/bin", True),
                    ("", "%1", self.t, False),
                    ("", "", CHECKOUT + "/bin", False)):
                os.environ.update(CB_BROWSER_URL=url, TMUX_PANE=pane, PATH=path)
                for role in ("Foreman", "Fast lane"):
                    with self.subTest(role=role, url=url, pane=pane, path=path):
                        foreman.return_value = role == "Foreman"
                        say.reset_mock()
                        self.assertEqual(start.start(), 0)
                        say.assert_called_once()
                        text = say.call_args.args[0]["hookSpecificOutput"]["additionalContext"]
                        self.assertIn("# " + role, text)
                        self.assertEqual(default in text, expected)
                        self.assertIn("Build a mockup where the owner can watch it.", text)
                        self.assertIn("If a subagent builds it, give it this rule and the file's path.", text)
                        self.assertNotIn("watch <file>", text)
                        self.assertEqual("The Browser dock opens it by itself." in text, expected)
                if expected:
                    terminal = context.terminal_text("")
                    self.assertNotIn(default, terminal["start"])
                    self.assertNotIn("watch <file>", terminal["start"] + terminal["rules"])
                    self.assertIn("Build a mockup where the owner can watch it.", terminal["rules"])
                    self.assertIn("If a subagent builds it, give it this rule and the file's path.", terminal["rules"])
                    self.assertNotIn("The Browser dock opens it by itself.", terminal["rules"])

    def test_each_cli_gets_blocked_cards_first(self):
        """Bug: a Foreman on one CLI never learned of its first look, so each blocked card waited 10 minutes for it."""
        with mock.patch.object(context, "names", return_value="alpha"), mock.patch.object(context, "launcher", return_value=""), \
                mock.patch.object(context, "_subagent_warning", return_value=""), \
                mock.patch.object(context, "context_mid", return_value="\n"), mock.patch.object(context, "live", return_value=[]):
            for cli in ("claude", *common.CLIENTS):
                with self.subTest(cli), contextlib.redirect_stdout(io.StringIO()):
                    text = context.context() if cli == "claude" else context.terminal_text("")["start"]
                    self.assertIn("You get each blocked card first: look at it at once", text)
                    self.assertIn("a plain retry is not one", text)
                    self.assertIn("note <card> --ask <question> --options <file>" if cli == "claude" else "note (ask true, options)", text)

    def test_foreign_project_without_local_rules_gets_overlap_rule(self):
        rules = context.rules_text(context.run.RULES_LIMIT)
        self.assertIn("same part of each file", rules)
        self.assertIn("Depends on: #N", rules)
        self.assertIn("Beside: #N <reason>", rules)

    def line(self):
        """The start's one manual line, after the procedures line."""
        lines = context.context_head().splitlines()
        hits = [i for i, x in enumerate(lines) if x.startswith("# Manual, in ")]
        self.assertEqual(len(hits), 1, f"the start has {len(hits)} manual lines, not one")
        self.assertTrue(lines[hits[0] - 1].startswith("# Procedures: "), "the manual line is not after the procedures")
        return lines[hits[0]]

    def check(self, root):
        """The line names root's pages and release notes folder, and each path it names exists under root."""
        got = self.line()
        m = re.match(r"# Manual, in (/\S+): ", got)
        if m is None:
            self.fail(f"the line names no full root: {got}")
        self.assertEqual(m.group(1), root, f"the line's root is not the engine's folder: {got}")
        # Each path the line names after the root: words with a "/" in them, the trailing ; , or . left out.
        named = re.findall(r"(?<=\s)([\w.]+/[\w./<>]*?)[.;,]?(?=\s|$)", got[m.end() - 1:])
        self.assertEqual(sorted(named), sorted(PAGES + ("docs/releases/<version>.md",)),
                         f"the line names other paths: {got}")
        for p in PAGES + ("docs/releases",):
            self.assertTrue(os.path.exists(f"{root}/{p}"), f"{root}/{p}, named by the line, does not exist: {got}")

    def test_installed_engine_names_its_own_pages(self):
        # Catches a line that names the project's checkout, or no folder, in place of the install folder of the engine
        # that runs the Foreman: in another project the pages are only there.
        root = self.t + "/versions/abc123"
        for p in PAGES:
            os.makedirs(os.path.dirname(f"{root}/{p}"), exist_ok=True)
            shutil.copy(f"{CHECKOUT}/{p}", f"{root}/{p}")
        shutil.copytree(CHECKOUT + "/docs/releases", root + "/docs/releases")
        common.CODE = root + "/conveyor"
        self.check(root)
        self.assertNotIn(CHECKOUT + "/", self.line(), "the line names the checkout, not the engine that runs")

    def test_plugin_repository_names_the_checkout(self):
        # Catches a line whose root is not the checkout when the Foreman runs the plugin's own repository's engine.
        self.assertEqual(common.CODE, CHECKOUT + "/conveyor")
        self.check(CHECKOUT)

    def test_launcher_warning_includes_os_error(self):
        # Bug caught (self-heals h5cfdfa6df6f5): _install() dropped the OSError reason when writing the launcher failed,
        # so the start's # WARNING line hid Permission denied.
        d = self.t + "/data/conveyor"
        os.makedirs(d)
        os.chmod(d, 0o555)
        self.addCleanup(os.chmod, d, 0o755)
        head, _ = context._start_parts(checks="")
        warn = next((line for line in head.splitlines() if line.startswith("# WARNING: ")), "")
        self.assertIn("cannot be made new", warn, head)
        self.assertIn("Permission denied", warn, warn)

    def test_pitfalls_due_line_on_missing_and_overdue_state(self):
        # Bug caught (self-heals h8f729fe2e3a4): SessionStart did not tell the Foreman to run pitfalls when state.md
        # lacked a pitfalls item or held one older than 7 days, so an active Foreman missed the weekly report.
        os.makedirs(common.FD, exist_ok=True)
        self.assertIn('procedures "Findings that repeat"', context.context_head())
        with open(common.FD + "/state.md", "w", encoding="utf-8") as f:
            f.write("- 2020-01-01 pitfalls: run conveyor.sh pitfalls again (foreman.sh procedures, Findings that repeat)\n")
        self.assertIn('procedures "Findings that repeat"', context.context_head())
        with open(common.FD + "/state.md", "w", encoding="utf-8") as f:
            f.write("- 2099-01-01 pitfalls: run conveyor.sh pitfalls again (foreman.sh procedures, Findings that repeat)\n")
        self.assertNotIn('procedures "Findings that repeat"', context.context_head())


class PluginNotes(unittest.TestCase):
    def test_start_leaves_out_a_note_that_names_its_issue(self):
        # Catches a Foreman start that reads conveyor/foreman/filed-note.ere's [[:space:]] as a Python character class
        # instead of \s: the start then asked again to file a note already filed as "#12 .".
        t = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, t, True)
        saved = common.FD
        self.addCleanup(setattr, common, "FD", saved)
        common.FD = t
        home = mock.patch.object(common, "plugin_home", return_value=True)
        home.start()
        self.addCleanup(home.stop)
        with open(t + "/plugin-bugs.md", "w", encoding="utf-8") as f:
            f.write("# Plugin problems the Foreman noted (for the conveyor-belt repo)\n"
                    "- 2026-12-01T00:00:00Z · card c1 · setup fails, filed as #12 . · evidence: one.log\n"
                    "- 2026-12-01T00:00:00Z · card c2 · review stops · evidence: two.log\n")
        got = context.context_notes(10_000)
        self.assertIn("review stops", got, f"the open note is not listed: {got}")
        self.assertNotIn("setup fails", got, f"the note filed as #12 is listed to file again: {got}")

    def test_terminal_start_notes_overflow_omits_claude_code_text(self):
        # Bug caught (self-heals h227fc1c16da1): a terminal start (`foreman --cli codex`) with more open plugin notes
        # than fit still used Claude-only FIT text ("Claude Code cuts a start over 10,000 characters") on the overflow
        # line.
        t = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, t, True)
        saved = (common.FD, common.NAME)
        self.addCleanup(lambda: setattr(common, "FD", saved[0]) or setattr(common, "NAME", saved[1]))
        common.FD, common.NAME = t, "Foreman"
        with open(t + "/plugin-bugs.md", "w", encoding="utf-8") as f:
            f.write("# Plugin problems\n" + "".join(
                f"- 2026-12-01T00:00:00Z · card c{i} · {'x' * 300} note {i} · evidence: e{i}.log\n" for i in range(40)))
        with mock.patch.object(common, "plugin_home", return_value=True), \
                mock.patch.object(context, "names", return_value="alpha"), \
                mock.patch.object(context, "launcher", return_value=""), \
                mock.patch.object(context, "_subagent_warning", return_value=""), \
                mock.patch.object(context, "context_mid", return_value="\n"), \
                mock.patch.object(context, "live", return_value=[]), \
                contextlib.redirect_stdout(io.StringIO()):
            got = context.context(checks="")
        self.assertIn("more such notes did not fit in this start: Read ", got)
        self.assertNotIn("Claude Code cuts", got)
        with mock.patch.object(common, "plugin_home", return_value=True):
            claude_notes = context.context_notes(2000)
        self.assertIn(context.FIT, claude_notes)


if __name__ == "__main__":
    unittest.main()

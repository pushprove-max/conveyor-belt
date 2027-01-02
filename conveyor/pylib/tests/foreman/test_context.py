# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/context.py: the manual line of the Foreman's start (context_head, issue 2736). Without it a Foreman in
another project searched the code and its history for what a release fixed, and named fixed problems as open. Each
case runs in a folder of its own and puts back the module's globals and the environment. Run by conveyor/unit/unit.sh
when pylib/foreman/context.py changes: PYTHONPATH=conveyor python3 -S -m unittest."""
import contextlib
import fcntl
import io
import json
import os
import re
import select
import shutil
import subprocess
import sys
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


class OwnerRulesRefresh(unittest.TestCase):
    def setUp(self):
        self.t = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.t, True)
        saved = {k: getattr(common, k) for k in ("FHERE", "FD", "MARK", "NAME")}
        self.addCleanup(lambda: [setattr(common, k, v) for k, v in saved.items()])
        saved_run = {k: getattr(context.run, k) for k in ("SID", "WORDS", "RULES_APART", "STATE_APART", "CTX_LIMIT")}
        self.addCleanup(lambda: [setattr(context.run, k, v) for k, v in saved_run.items()])
        common.FHERE = self.t + "/engine"
        common.FD = self.t + "/fd"
        common.MARK = common.FD + "/session"
        common.NAME = "Foreman"
        os.makedirs(common.FHERE, exist_ok=True)
        os.makedirs(common.FD, exist_ok=True)
        self.write_rules("# Owner rules A\nRule one.\n")
        with open(common.MARK, "w", encoding="utf-8") as f:
            f.write("s-foreman 2027-01-02T00:00:00Z\n")
        with open(common.FD + "/titled", "w", encoding="utf-8") as f:
            f.write("s-foreman\n")
        context.run.SID = "s-foreman"
        context.run.WORDS = True
        context.run.RULES_APART = False
        context.run.STATE_APART = False

    def write_rules(self, text):
        with open(common.FHERE + "/owner-rules.md", "w", encoding="utf-8") as f:
            f.write(text)

    def run_words(self, sid="s-foreman"):
        context.run.SID = sid
        buf = io.StringIO()
        with mock.patch.object(start, "inmain", return_value=True), \
                mock.patch.object(start, "title", return_value="alpha - foreman"), \
                contextlib.redirect_stdout(buf):
            rc = start.words()
        self.assertEqual(rc, 0)
        return buf.getvalue()

    def test_owner_rules_sent_once_when_engine_rules_change(self):
        # Bug caught (#4979): a running Foreman kept old owner rules after the engine updated under it.
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(context.rules(), 0)
        self.assertIn("# Owner rules A", out.getvalue())

        # Unchanged text: next prompt prints nothing.
        self.assertEqual(self.run_words(), "")

        # Engine changes to rules text B: next prompt sends B once with replacement line.
        self.write_rules("# Owner rules B\nRule two.\n")
        first = self.run_words()
        self.assertTrue(first, "expected updated owner rules on first prompt after change")
        ctx = json.loads(first)["hookSpecificOutput"]["additionalContext"]
        self.assertTrue(ctx.startswith(context.OWNER_RULES_REPLACED))
        self.assertIn("# Owner rules B", ctx)

        # Following prompt with no further change prints nothing.
        self.assertEqual(self.run_words(), "")

    def test_embedded_start_and_claim_record_owner_rules_digest(self):
        # Codex/OpenCode/Antigravity starts and claim_cmd embed rules without --rules-apart.
        with mock.patch.object(context, "names", return_value="alpha"), \
                mock.patch.object(context, "launcher", return_value=""), \
                mock.patch.object(context, "_subagent_warning", return_value=""), \
                mock.patch.object(context, "context_mid", return_value="\n"), \
                mock.patch.object(context, "live", return_value=[]):
            text = context.context(record_sid="s-foreman")
        self.assertIn("# Owner rules A", text)
        self.assertEqual(self.run_words(), "")

        # When owner-rules.md does not fit (Read line used) and digest is absent, pending is saved so the next prompt
        # delivers it once.
        os.unlink(context.owner_rules_digest_path())
        with mock.patch.object(context.run, "CTX_LIMIT", 100), \
                mock.patch.object(context, "names", return_value="alpha"), \
                mock.patch.object(context, "launcher", return_value=""), \
                mock.patch.object(context, "_subagent_warning", return_value=""), \
                mock.patch.object(context, "context_mid", return_value="\n"), \
                mock.patch.object(context, "live", return_value=[]):
            overflow = context.context(record_sid="s-foreman")
        self.assertIn("did not fit in this start", overflow)
        self.assertEqual(common._read(context.owner_rules_digest_path()), f"s-foreman {context.OWNER_RULES_PENDING}")
        delivered = self.run_words()
        self.assertIn("# Owner rules A", json.loads(delivered)["hookSpecificOutput"]["additionalContext"])
        self.assertEqual(self.run_words(), "")

        # Bug caught (F5): resuming the same session when an overflowed start emits a Read line must keep a matching
        # digest instead of overwriting it with pending and resending unchanged rules at the next prompt.
        digest_a = common._read(context.owner_rules_digest_path())
        with mock.patch.object(context.run, "CTX_LIMIT", 100), \
                mock.patch.object(context, "names", return_value="alpha"), \
                mock.patch.object(context, "launcher", return_value=""), \
                mock.patch.object(context, "_subagent_warning", return_value=""), \
                mock.patch.object(context, "context_mid", return_value="\n"), \
                mock.patch.object(context, "live", return_value=[]):
            resumed = context.context(record_sid="s-foreman")
        self.assertIn("did not fit in this start", resumed)
        self.assertEqual(common._read(context.owner_rules_digest_path()), digest_a)
        self.assertEqual(self.run_words(), "")

        # If rules changed before the overflowed resume, pending is recorded so the next prompt sends B once.
        self.write_rules("# Owner rules B\nRule two.\n")
        with mock.patch.object(context.run, "CTX_LIMIT", 100), \
                mock.patch.object(context, "names", return_value="alpha"), \
                mock.patch.object(context, "launcher", return_value=""), \
                mock.patch.object(context, "_subagent_warning", return_value=""), \
                mock.patch.object(context, "context_mid", return_value="\n"), \
                mock.patch.object(context, "live", return_value=[]):
            resumed_b = context.context(record_sid="s-foreman")
        self.assertIn("did not fit in this start", resumed_b)
        self.assertEqual(common._read(context.owner_rules_digest_path()), f"s-foreman {context.OWNER_RULES_PENDING}")
        delivered_b = self.run_words()
        self.assertIn("# Owner rules B", json.loads(delivered_b)["hookSpecificOutput"]["additionalContext"])
        self.assertEqual(self.run_words(), "")

    def test_pre_digest_session_sends_current_rules_once(self):
        # Bug caught (F1): a session with no owner-rules-digest (pre-digest upgrade) cannot prove it already holds
        # the current rules, so silently seeding B left outdated rules A in place. Send current rules once and record.
        self.write_rules("# Owner rules B\nRule two.\n")
        self.assertFalse(os.path.exists(context.owner_rules_digest_path()))
        first = self.run_words()
        self.assertTrue(first, "expected current owner rules when digest is absent")
        self.assertIn("# Owner rules B", json.loads(first)["hookSpecificOutput"]["additionalContext"])
        self.assertEqual(
            common._read(context.owner_rules_digest_path()),
            f"s-foreman {context.owner_rules_digest(context.owner_rules_text())}",
        )
        self.assertEqual(self.run_words(), "")

    def test_concurrent_words_send_owner_rules_once(self):
        # Bug caught (#4979 E2 / F6 / E5): two concurrent real start.words() hooks on the same session must serialize
        # compare-and-write under claim.lock so only one emits updated owner rules. Child 2 proves it entered
        # common.lockturn while claim.lock was contended (no timeout guess, no sleep poll).
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(context.rules(), 0)
        self.write_rules("# Owner rules B\nRule two.\n")
        env = dict(os.environ, PYTHONPATH=os.path.join(CHECKOUT, "conveyor"))
        code = """
import contextlib, fcntl, io, os, sys
from unittest import mock
from pylib.foreman import common, context, start
common.FHERE, common.FD, common.MARK = sys.argv[1], sys.argv[2], sys.argv[2] + "/session"
context.run.SID, context.run.WORDS = "s-foreman", True
in_lock_fd, in_write_fd, go_fd, done_fd = (int(x) for x in sys.argv[3:7])
orig_lockturn = common.lockturn
def probed_lockturn(fd):
    if in_lock_fd >= 0:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            os.write(in_lock_fd, b"1")
        else:
            fcntl.flock(fd, fcntl.LOCK_UN)
            os.write(in_lock_fd, b"0")
    return orig_lockturn(fd)
common.lockturn = probed_lockturn
orig_write = context._write_owner_rules_digest
def paused_write(sid, value):
    os.write(in_write_fd, b"1")
    os.read(go_fd, 1)
    return orig_write(sid, value)
context._write_owner_rules_digest = paused_write
buf = io.StringIO()
try:
    with mock.patch.object(start, "inmain", return_value=True), \\
            mock.patch.object(start, "title", return_value="alpha - foreman"), \\
            contextlib.redirect_stdout(buf):
        rc = start.words()
    assert rc == 0, rc
    sys.stdout.write(buf.getvalue())
finally:
    if done_fd >= 0:
        os.write(done_fd, b"1")
"""
        pipes = [os.pipe() for _ in range(6)]
        c1_write_r, c1_write_w = pipes[0]
        c1_go_r, c1_go_w = pipes[1]
        c2_lock_r, c2_lock_w = pipes[2]
        c2_write_r, c2_write_w = pipes[3]
        c2_go_r, c2_go_w = pipes[4]
        c2_done_r, c2_done_w = pipes[5]
        open_fds = {fd for pair in pipes for fd in pair}

        def close_fd(fd):
            if fd in open_fds:
                open_fds.discard(fd)
                os.close(fd)

        self.addCleanup(lambda: [close_fd(fd) for fd in list(open_fds)])
        p1 = subprocess.Popen(
            [sys.executable, "-S", "-c", code, common.FHERE, common.FD,
             "-1", str(c1_write_w), str(c1_go_r), "-1"],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env,
            pass_fds=(c1_write_w, c1_go_r),
        )
        for fd in (c1_write_w, c1_go_r):
            close_fd(fd)
        self.assertEqual(os.read(c1_write_r, 1), b"1")

        p2 = subprocess.Popen(
            [sys.executable, "-S", "-c", code, common.FHERE, common.FD,
             str(c2_lock_w), str(c2_write_w), str(c2_go_r), str(c2_done_w)],
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env,
            pass_fds=(c2_lock_w, c2_write_w, c2_go_r, c2_done_w),
        )
        for fd in (c2_lock_w, c2_write_w, c2_go_r, c2_done_w):
            close_fd(fd)
        # Child 2 must actually block on contended claim.lock before entering _write_owner_rules_digest or finishing.
        ready, _, _ = select.select([c2_lock_r, c2_write_r, c2_done_r], [], [], 10)
        contended = os.read(c2_lock_r, 1) if c2_lock_r in ready else b""
        os.write(c1_go_w, b"1")
        os.write(c2_go_w, b"1")
        out1, err1 = p1.communicate(timeout=10)
        out2, err2 = p2.communicate(timeout=10)
        self.assertEqual(p1.returncode, 0, err1)
        self.assertEqual(p2.returncode, 0, err2)
        self.assertNotIn(c2_write_r, ready, "second start.words() bypassed claim.lock and entered _write_owner_rules_digest")
        self.assertNotIn(c2_done_r, ready, "second start.words() bypassed claim.lock and finished while lock was held")
        self.assertEqual(contended, b"1", "second start.words() did not observe claim.lock held by first start.words()")
        emitted = [json.loads(x)["hookSpecificOutput"]["additionalContext"] for x in (out1, out2) if x]
        self.assertEqual(len(emitted), 1, (out1, out2))
        self.assertTrue(emitted[0].startswith(context.OWNER_RULES_REPLACED))
        self.assertIn("# Owner rules B", emitted[0])

    def test_rules_update_busy_lock_warns_and_legacy_caller_keeps_digest(self):
        # Bug caught (E2): busy claim.lock silently returned 0 on rules-update and rules-update --commit.
        # Bug caught (E1): older #4979 waiters call rules-update without --defer, so it must not advance the digest.
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(context.rules(), 0)
        digest_a = common._read(context.owner_rules_digest_path())
        self.write_rules("# Owner rules B\nRule two.\n")

        # Legacy caller without --defer emits B without advancing owner-rules-digest.
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            self.assertEqual(context.rules_update_cmd("s-foreman"), 0)
        self.assertIn("# Owner rules B", out.getvalue())
        self.assertEqual(common._read(context.owner_rules_digest_path()), digest_a)

        # Hold claim.lock and verify non-blocking rules-update / --commit report failure instead of exiting 0.
        meta = os.path.join(common.FD, "owner-rules.sent-s-foreman.101")
        with open(meta, "w", encoding="utf-8") as f:
            json.dump({"sid": "s-foreman", "want": "b", "base": digest_a.strip(), "stop": "k1"}, f)
        lock_fd = os.open(os.path.join(common.FD, "claim.lock"), os.O_WRONLY | os.O_CREAT, 0o666)
        try:
            fcntl.flock(lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            out, err = io.StringIO(), io.StringIO()
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                rc = context.rules_update_cmd("s-foreman", defer_name="owner-rules.pending.abc123", stop_key="k1")
            self.assertEqual(rc, 1)
            self.assertIn("# WARNING: could not lock claim.lock", out.getvalue())
            self.assertIn("could not lock claim.lock", err.getvalue())

            out, err = io.StringIO(), io.StringIO()
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                rc = context.rules_commit_cmd("owner-rules.sent-s-foreman.101")
            self.assertEqual(rc, 1)
            self.assertIn("could not lock claim.lock", err.getvalue())
        finally:
            os.close(lock_fd)

    def test_accepted_wake_interrupted_before_next_stop_does_not_repeat_rules(self):
        # Bug caught (E3): an accepted Claude Stop wake interrupted before its next Stop left owner-rules-digest at A,
        # so the next prompt (words) resent rules B. A refused stop must still resend B.
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(context.rules(), 0)
        self.write_rules("# Owner rules B\nRule two.\n")
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(context.rules_update_cmd("s-foreman", defer_name="owner-rules.pending.w1", stop_key="k1"), 0)
        self.assertIn("# Owner rules B", out.getvalue())
        pending = os.path.join(common.FD, "owner-rules.pending.w1")
        sent = os.path.join(common.FD, "owner-rules.sent-s-foreman.101")
        os.replace(pending, sent)
        self.assertEqual(self.run_words(), "")
        self.assertFalse(os.path.exists(sent))
        self.assertEqual(
            common._read(context.owner_rules_digest_path()),
            f"s-foreman {context.owner_rules_digest(context.owner_rules_text())}",
        )

        # Refused stop: words delivers rules C once and removes the refused sent file.
        self.write_rules("# Owner rules C\nRule three.\n")
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(context.rules_update_cmd("s-foreman", defer_name="owner-rules.pending.w2", stop_key="k2"), 0)
        sent2 = os.path.join(common.FD, "owner-rules.sent-s-foreman.102")
        os.replace(os.path.join(common.FD, "owner-rules.pending.w2"), sent2)
        with open(os.path.join(common.FD, "refused-stops"), "w", encoding="utf-8") as f:
            f.write("k2\n")
        delivered = self.run_words()
        self.assertIn("# Owner rules C", json.loads(delivered)["hookSpecificOutput"]["additionalContext"])
        self.assertFalse(os.path.exists(sent2))

        # Engine upgraded again (C -> D) after accepted wake: words sends D instead of trusting stale sent C.
        self.write_rules("# Owner rules D\nRule four.\n")
        with open(sent2, "w", encoding="utf-8") as f:
            json.dump({"sid": "s-foreman", "want": "old-digest", "base": common._read(context.owner_rules_digest_path()).strip(), "stop": "k3"}, f)
        delivered_d = self.run_words()
        self.assertIn("# Owner rules D", json.loads(delivered_d)["hookSpecificOutput"]["additionalContext"])
        self.assertFalse(os.path.exists(sent2))

    def test_rules_update_rejects_paths_outside_foreman_dir(self):
        # Bug caught (E4): --defer and --commit accepted arbitrary paths, allowing overwrite/read outside common.FD.
        outside = os.path.join(self.t, "README.md")
        with open(outside, "w", encoding="utf-8") as f:
            f.write("keep me\n")
        self.write_rules("# Owner rules B\nRule two.\n")
        sym_pending = os.path.join(common.FD, "owner-rules.pending.sym1")
        sym_sent = os.path.join(common.FD, "owner-rules.sent-s-foreman.999")
        os.symlink(outside, sym_pending)
        os.symlink(outside, sym_sent)

        for bad in (outside, "../README.md", "README.md", "owner-rules.pending.sym1"):
            with self.subTest(defer=bad), contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(context.rules_update_cmd("s-foreman", defer_name=bad), 2)
        for bad in (outside, "../README.md", "README.md", "owner-rules.sent-s-foreman.999"):
            with self.subTest(commit=bad), contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(context.rules_commit_cmd(bad), 2)
        sym_rules = os.path.join(self.t, "owner-rules.md")
        os.symlink(outside, sym_rules)
        for bad in (outside, "owner-rules.md", sym_rules):
            with self.subTest(rules_file=bad), contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(context.rules_update_cmd("s-foreman", rules_file=bad, if_tracked=True), 2)
        self.assertIsNone(context.rules_update_args(["s-foreman", "--defer", "owner-rules.pending.x", "--if-tracked"]))
        self.assertIsNone(context.rules_update_args(["s-foreman", "--defer", "owner-rules.pending.x", "--rules-file", sym_rules]))
        with open(outside, encoding="utf-8") as f:
            self.assertEqual(f.read(), "keep me\n")

    def test_resume_gets_owner_rules_when_start_is_slow(self):
        # Bug caught (#4979): rules() waited unconditionally for $FD/started even when the session already held the mark
        # or became marked before a slow start finished.
        out = io.StringIO()
        with mock.patch.object(context, "await_start") as wait, contextlib.redirect_stdout(out):
            self.assertEqual(context.rules(), 0)
        wait.assert_not_called()
        self.assertIn("# Owner rules A", out.getvalue())

        # New-ID resume where claim.lock contention delays adoption past 10 s (poll 60 = 12 s): rules() must keep
        # waiting and deliver the rules as soon as start writes the mark.
        context.run.SID = "s-resumed"
        polls = [0]

        def fake_sleep(_):
            polls[0] += 1
            if polls[0] == 60:
                with open(common.MARK, "w", encoding="utf-8") as f:
                    f.write("s-resumed 2027-01-02T00:00:00Z\n")

        out = io.StringIO()
        with mock.patch("pylib.foreman.common_claim.time.sleep", side_effect=fake_sleep), \
                contextlib.redirect_stdout(out):
            self.assertEqual(context.rules(), 0)
        self.assertEqual(polls[0], 60)
        self.assertIn("# Owner rules A", out.getvalue())

    def test_non_foreman_gets_nothing_and_leaves_digest(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(context.rules(), 0)
        digest_before = common._read(context.owner_rules_digest_path())
        self.write_rules("# Owner rules B\nRule two.\n")

        context.run.SID = "s-other"
        out = io.StringIO()
        with mock.patch.object(context, "await_start"), contextlib.redirect_stdout(out):
            self.assertEqual(context.rules(), 0)
        self.assertEqual(out.getvalue(), "")
        self.assertEqual(self.run_words(sid="s-other"), "")
        self.assertEqual(common._read(context.owner_rules_digest_path()), digest_before)

    def test_missing_and_empty_owner_rules_warn_without_saving_digest(self):
        # Bug caught (#4979 E5): missing or empty owner-rules.md looked like an unchanged file with no warning.
        os.unlink(common.FHERE + "/owner-rules.md")
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            reply = self.run_words()
        ctx = json.loads(reply)["hookSpecificOutput"]["additionalContext"]
        self.assertIn("# WARNING: could not read owner rules", ctx)
        self.assertIn("could not read owner rules", err.getvalue())
        self.assertFalse(os.path.exists(context.owner_rules_digest_path()))

        self.write_rules("")
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            reply = self.run_words()
        ctx = json.loads(reply)["hookSpecificOutput"]["additionalContext"]
        self.assertIn("# WARNING: owner rules file is empty", ctx)
        self.assertIn("owner rules file is empty", err.getvalue())
        self.assertFalse(os.path.exists(context.owner_rules_digest_path()))

    def test_legacy_rules_update_tracks_sent_wakes_without_advancing_digest(self):
        # Bug caught (#4979 F2 / E3): a running #4979 waiter calling rules-update without --defer emitted B without
        # saving a digest or delivery record, so an accepted wake interrupted before the next Stop resent B at words().
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(context.rules(), 0)
        digest_a = common._read(context.owner_rules_digest_path())
        pdir = os.path.join(common.FD, "pending")
        os.makedirs(pdir, exist_ok=True)
        with mock.patch.dict(os.environ, {"CONVEYOR_FOREMAN_SESSION_PID": "222"}):
            # Accepted legacy wake interrupted before next Stop: words() commits B without resending B.
            self.write_rules("# Owner rules B\nRule two.\n")
            digest_b = context.owner_rules_digest(context.owner_rules_text())
            with open(os.path.join(pdir, "1.wake"), "w", encoding="utf-8") as f:
                f.write("wake 1\n")
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                self.assertEqual(context.rules_update_cmd("s-foreman"), 0)
            self.assertIn("# Owner rules B", out.getvalue())
            self.assertEqual(common._read(context.owner_rules_digest_path()), digest_a)
            os.replace(os.path.join(pdir, "1.wake"), os.path.join(pdir, "1.wake.sent-s-foreman.222"))
            with open(os.path.join(common.FD, "sent-stop"), "w", encoding="utf-8") as f:
                f.write("k1\n")
            self.assertEqual(self.run_words(), "")
            self.assertEqual(common._read(context.owner_rules_digest_path()), f"s-foreman {digest_b}")
            self.assertFalse(os.path.exists(os.path.join(common.FD, "owner-rules.sent-s-foreman.222")))

            # Refused legacy wake: words() must resend C.
            self.write_rules("# Owner rules C\nRule three.\n")
            with open(os.path.join(pdir, "2.wake"), "w", encoding="utf-8") as f:
                f.write("wake 2\n")
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                self.assertEqual(context.rules_update_cmd("s-foreman"), 0)
            os.replace(os.path.join(pdir, "2.wake"), os.path.join(pdir, "2.wake.sent-s-foreman.222"))
            with open(os.path.join(common.FD, "sent-stop"), "w", encoding="utf-8") as f:
                f.write("k2\n")
            with open(os.path.join(common.FD, "refused-stops"), "w", encoding="utf-8") as f:
                f.write("k2\n")
            delivered_c = self.run_words()
            self.assertIn("# Owner rules C", json.loads(delivered_c)["hookSpecificOutput"]["additionalContext"])

            # Failed stderr write (wake stays .wake): words() must resend D.
            self.write_rules("# Owner rules D\nRule four.\n")
            with open(os.path.join(pdir, "3.wake"), "w", encoding="utf-8") as f:
                f.write("wake 3\n")
            out = io.StringIO()
            with contextlib.redirect_stdout(out):
                self.assertEqual(context.rules_update_cmd("s-foreman"), 0)
            delivered_d = self.run_words()
            self.assertIn("# Owner rules D", json.loads(delivered_d)["hookSpecificOutput"]["additionalContext"])

    def test_revert_to_earlier_pin_delivers_reverted_rules(self):
        # Bug caught (#4979 F3): after a Claude wake delivered B and was interrupted before the next Stop, pinning A
        # again left owner-rules-digest at A, so _owner_rules_update_locked returned early before reading the B record.
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(context.rules(), 0)
        digest_a = context.owner_rules_digest(context.owner_rules_text())

        # A -> B (sent, interrupted) -> pin A: words() must deliver A and commit A.
        self.write_rules("# Owner rules B\nRule two.\n")
        digest_b = context.owner_rules_digest(context.owner_rules_text())
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(context.rules_update_cmd("s-foreman", defer_name="owner-rules.pending.r1", stop_key="k1"), 0)
        sent1 = os.path.join(common.FD, "owner-rules.sent-s-foreman.101")
        os.replace(os.path.join(common.FD, "owner-rules.pending.r1"), sent1)
        self.write_rules("# Owner rules A\nRule one.\n")
        reverted = self.run_words()
        self.assertTrue(reverted, "expected A to be resent after interrupted B wake")
        self.assertIn("# Owner rules A", json.loads(reverted)["hookSpecificOutput"]["additionalContext"])
        self.assertFalse(os.path.exists(sent1))
        self.assertEqual(common._read(context.owner_rules_digest_path()), f"s-foreman {digest_a}")

        # A -> B (refused) -> pin A: words() sends nothing and drops the refused record.
        self.write_rules("# Owner rules B\nRule two.\n")
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(context.rules_update_cmd("s-foreman", defer_name="owner-rules.pending.r2", stop_key="k2"), 0)
        sent2 = os.path.join(common.FD, "owner-rules.sent-s-foreman.102")
        os.replace(os.path.join(common.FD, "owner-rules.pending.r2"), sent2)
        with open(os.path.join(common.FD, "refused-stops"), "w", encoding="utf-8") as f:
            f.write("k2\n")
        self.write_rules("# Owner rules A\nRule one.\n")
        self.assertEqual(self.run_words(), "")
        self.assertFalse(os.path.exists(sent2))

        # A -> B (confirmed, commit failed) -> pin A during deferred Stop: emits A with base=B.
        self.write_rules("# Owner rules B\nRule two.\n")
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(context.rules_update_cmd("s-foreman", defer_name="owner-rules.pending.r3", stop_key="k3"), 0)
        conf = os.path.join(common.FD, "owner-rules.confirmed-s-foreman.103")
        os.replace(os.path.join(common.FD, "owner-rules.pending.r3"), conf)
        self.write_rules("# Owner rules A\nRule one.\n")
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.assertEqual(context.rules_update_cmd("s-foreman", defer_name="owner-rules.pending.r4", stop_key="k4"), 0)
        self.assertIn("# Owner rules A", out.getvalue())
        self.assertFalse(os.path.exists(conf))
        self.assertEqual(common._read(context.owner_rules_digest_path()), f"s-foreman {digest_b}")
        with open(os.path.join(common.FD, "owner-rules.pending.r4"), encoding="utf-8") as f:
            self.assertEqual(json.load(f)["base"], f"s-foreman {digest_b}")

        # Chained A -> B (confirmed) -> C (sent) -> pin B: words() must emit B instead of stopping at confirmed B.
        with open(os.path.join(common.FD, "owner-rules-digest"), "w", encoding="utf-8") as f:
            f.write(f"s-foreman {digest_a}\n")
        with open(os.path.join(common.FD, "owner-rules.confirmed-s-foreman.104"), "w", encoding="utf-8") as f:
            json.dump({"sid": "s-foreman", "want": digest_b, "base": f"s-foreman {digest_a}", "stop": "k5"}, f)
        with open(os.path.join(common.FD, "owner-rules.sent-s-foreman.105"), "w", encoding="utf-8") as f:
            json.dump({"sid": "s-foreman", "want": "c" * 64, "base": f"s-foreman {digest_b}", "stop": "k6"}, f)
        self.write_rules("# Owner rules B\nRule two.\n")
        chained = self.run_words()
        self.assertTrue(chained, "expected B to be resent after confirmed B and sent C")
        self.assertIn("# Owner rules B", json.loads(chained)["hookSpecificOutput"]["additionalContext"])
        self.assertEqual(common._read(context.owner_rules_digest_path()), f"s-foreman {digest_b}")


if __name__ == "__main__":
    unittest.main()

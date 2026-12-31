# SPDX-License-Identifier: Apache-2.0
"""The Conveyor plugin of a Claude Code Foreman (pylib/claudeplugin.py), through main.launch: a Foreman of a project
whose settings did not have the plugin ran as a plain session, with no rules, no wakes and no filing guard."""
# unit: conveyor/pylib/claudeplugin.py
import fcntl
import io
import json
import os
import plistlib
import shutil
import subprocess
import tempfile
import threading
import unittest
from pathlib import Path
from unittest import mock

from pylib import claudeplugin
from pylib.foreman import common, main, run

FAKE = Path(__file__).resolve().parents[1] / "fakeclaudeplugins.py"
ID = "conveyor-belt@follows-main"  # the Board's project follows main, so its marketplace is not the release's
INSTALL = "/plugin install conveyor-belt@conveyor-belt"


class ClaudePlugin(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.addCleanup(os.chdir, os.getcwd())  # launch goes to the main checkout
        self.top = Path(tmp.name).resolve()
        self.bin, self.shop, self.board = self.top / "bin", self.top / "shop", self.top / "board"
        self.bin.mkdir()
        shutil.copy(FAKE, self.bin / "claude")
        (self.bin / "claude").chmod(0o755)
        for repo in (self.shop, self.board):
            subprocess.run(["git", "init", "-q", str(repo)], check=True)
        self.settings(self.board, {"enabledPlugins": {ID: True}})
        self.records({"id": ID, "projectPath": str(self.board)})
        self.fd = self.top / "fd"
        self.fd.mkdir()
        (self.fd / "settings.json").write_text('{"env": {}}', encoding="utf-8")
        for p in (mock.patch.dict(os.environ, HOME=str(self.top), XDG_CONFIG_HOME=str(self.top / "config"),
                                  XDG_DATA_HOME=str(self.top / "data"),
                                  GIT_CONFIG_GLOBAL=os.devnull, CONVEYOR_BOARD_MAIN=str(self.board),
                                  CLAUDE_CONFIG_DIR=str(self.top / "claude"),
                                  PATH=f"{self.bin}{os.pathsep}{os.environ['PATH']}"),
                  mock.patch.object(claudeplugin, "MANAGED", str(self.top / "managed")),
                  mock.patch.object(claudeplugin, "PROFILES", (str(self.top / "mine.plist"), str(self.top / "all.plist"))),
                  mock.patch.object(common, "FD", str(self.fd)), mock.patch.object(common, "HOSTF", "/host.json"),
                  mock.patch.object(common, "_hostjson", return_value={}), mock.patch.object(run, "MAIN", str(self.shop)),
                  mock.patch.object(common, "marked", return_value=""), mock.patch.object(main, "_strict_ok", return_value=True),
                  mock.patch.object(main, "_launch_ok", return_value=str(self.bin / "claude"))):
            p.start()
            self.addCleanup(p.stop)

    def settings(self, repo, doc=None):
        path = repo / ".claude" / "settings.local.json"
        if doc is not None:
            path.parent.mkdir(exist_ok=True)
            path.write_text(json.dumps(doc), encoding="utf-8")
        return json.loads(path.read_text(encoding="utf-8")) if path.exists() else None

    def records(self, *records):
        (self.bin / "records.json").write_text(json.dumps(records), encoding="utf-8")

    def launch(self, *args):
        """(exit code, whether a session started, stderr) of `foreman --cli claude <args>`."""
        started, err = [], io.StringIO()
        (self.fd / "launch").unlink(missing_ok=True)  # of an earlier start in this case
        with mock.patch("os.execvp", side_effect=lambda f, a: started.append(a)), mock.patch("sys.stderr", err), \
                mock.patch("sys.stdout", io.StringIO()):
            rc = main.launch(["--cli", "claude", *args])
        return rc, bool(started), err.getvalue()

    def refused(self, *texts, args=()):
        rc, started, err = self.launch(*args)
        self.assertEqual((rc, started), (1, False), err)
        for text in texts:
            self.assertIn(text, err)
        self.assertFalse((self.fd / "launch").exists(), "a refused start left its launch file")

    def test_start_turns_on_the_plugin_of_the_boards_project(self):
        # Bug: the start ran a plain session. An entry of the release would also take this machine off main.
        self.settings(self.shop, {"model": "opus", "enabledPlugins": {"other@place": False}})
        self.assertEqual(self.launch()[:2], (None, True))
        self.assertEqual(self.settings(self.shop), {"model": "opus", "enabledPlugins": {"other@place": False, ID: True}})
        claudeplugin.check(str(self.shop))
        status = subprocess.run(["git", "-C", str(self.shop), "status", "--porcelain"], capture_output=True, text=True, check=True)
        self.assertEqual(status.stdout, "", "the settings file shows as a change of the project")

    def test_shell_start_reads_the_project_that_the_board_wrote(self):
        # Bug it catches: a start in a shell, which has no CONVEYOR_BOARD_MAIN, could take no entry, also while a Board
        # ran in the foreground, or with an XDG_DATA_HOME that is not the shell's. dashboard-service.test.sh checks that
        # the Board writes the file here.
        del os.environ["CONVEYOR_BOARD_MAIN"]
        self.refused("no Board has run on this machine", INSTALL)
        wrote = self.top / ".local" / "share" / "conveyor" / "board-main"
        wrote.parent.mkdir(parents=True)
        wrote.write_text(f"{self.board}\n", encoding="utf-8")
        self.assertEqual(self.launch()[:2], (None, True))
        self.assertEqual(self.settings(self.shop), {"enabledPlugins": {ID: True}})

    def test_start_with_the_plugin_on_changes_nothing(self):
        self.records({"id": ID})  # the user's own
        self.assertEqual(self.launch()[:2], (None, True))
        self.assertIsNone(self.settings(self.shop))
        calls = (self.bin / "calls").read_text(encoding="utf-8").splitlines()
        self.assertEqual([json.loads(c)[1] for c in calls],
                         [["--settings", str(self.fd / "settings.json"), "plugin", "list", "--json"]])

    def test_boards_entry_goes_beside_one_that_does_not_load(self):
        # Bug it catches: an enabled entry with a missing folder kept the start from trying the Board's working one.
        gone = "conveyor-belt@gone"
        self.settings(self.shop, {"enabledPlugins": {gone: True}})
        broken = {"id": gone, "projectPath": str(self.shop), "errors": ["Plugin directory not found"]}
        self.records(broken, {"id": ID, "projectPath": str(self.board), "errors": ["Marketplace not found"]})
        self.refused("Plugin directory not found", "Marketplace not found", INSTALL)
        self.records(broken, {"id": ID, "projectPath": str(self.board)})
        self.assertEqual(self.launch()[:2], (None, True))
        self.assertEqual(self.settings(self.shop), {"enabledPlugins": {gone: True, ID: True}})

    def test_check_uses_the_settings_that_the_session_starts_with(self):
        # Bug it catches: the check read the project's local settings, and the session started without them.
        self.settings(self.shop, {"enabledPlugins": {ID: True}})
        no_hooks = self.shop / "no-hooks.json"
        no_hooks.write_text('{"disableAllHooks": true}', encoding="utf-8")
        for args, text in ((["--setting-sources", "user"], "--setting-sources leaves out"),
                           (["--setting-sources=user,project"], "--setting-sources leaves out"),
                           (["--settings", json.dumps({"enabledPlugins": {ID: False}})], "Other settings"),
                           (["--settings", '{"disableAllHooks": true}'], "the --settings of this start"),
                           (["--settings=no-hooks.json"], "the --settings of this start"),
                           (["--bare"], "with --bare"), (["--safe-mode"], "with --safe-mode")):
            with self.subTest(args=args):
                self.refused(text, args=args)
        self.assertEqual(self.launch("--setting-sources", "user,local")[:2], (None, True))
        self.assertEqual(self.launch("--", "--bare")[:2], (None, True), "a prompt was read as a flag")
        # A plugin of the user's own is on without the project's settings.
        self.records({"id": ID})
        self.assertEqual(self.launch("--setting-sources", "user")[:2], (None, True))

    def test_no_session_when_the_boards_project_has_no_plugin(self):
        self.settings(self.board, {})
        self.refused(str(self.board), INSTALL)
        self.assertIsNone(self.settings(self.shop))

    def test_settings_that_do_not_read_are_kept(self):
        path = self.shop / ".claude" / "settings.local.json"
        path.parent.mkdir()
        path.write_text("{ mine", encoding="utf-8")
        self.refused(f"{path} could not be written")
        self.assertEqual(path.read_text(encoding="utf-8"), "{ mine")

    def test_entry_is_of_a_plugin_that_the_boards_project_loads(self):
        # Bug it catches: the first record was taken, also when it was another project's release or did not load.
        release, broken = "conveyor-belt@conveyor-belt", "conveyor-belt@broken"
        self.settings(self.board, {"enabledPlugins": {release: True, broken: True, ID: True}})
        self.records({"id": release, "projectPath": str(self.top / "other")},
                     {"id": broken, "projectPath": str(self.board), "errors": ["no such folder"]},
                     {"id": ID, "projectPath": str(self.board)})
        self.assertEqual(self.launch()[:2], (None, True))
        self.assertEqual(self.settings(self.shop), {"enabledPlugins": {ID: True}})

    def test_no_session_when_the_settings_turn_the_hooks_off(self):
        # Bug it catches: the plugin was on, but its SessionStart hook did not run, so the session was a plain one.
        self.records({"id": ID})
        local, shared = self.shop / ".claude" / "settings.local.json", self.shop / ".claude" / "settings.json"
        user, policy = self.top / "claude" / "settings.json", self.top / "managed" / "managed-settings.json"
        for path in (local, user, policy):
            path.parent.mkdir()
        for path, doc, key in ((local, {"disableAllHooks": True}, "disableAllHooks"),
                               (shared, {"disableAllHooks": True}, "disableAllHooks"),
                               (user, {"disableAllHooks": True}, "disableAllHooks"),
                               (policy, {"disableAllHooks": True}, "disableAllHooks"),
                               (policy, {"allowManagedHooksOnly": True}, "allowManagedHooksOnly")):
            with self.subTest(path=path.name, key=key):
                path.write_text(json.dumps(doc), encoding="utf-8")
                self.refused(f"{key} is true in", str(path.parent if path == policy else path))
                path.unlink()
        # The project's own setting is over the user's.
        user.write_text('{"disableAllHooks": true}', encoding="utf-8")
        shared.write_text('{"disableAllHooks": false}', encoding="utf-8")
        self.assertEqual(self.launch()[:2], (None, True))

    def test_plugin_of_the_organization_runs_where_other_hooks_do_not(self):
        # Bug it catches: --safe-mode was refused with the plugin on in managed settings, whose hooks Claude Code still
        # runs. The same rule holds for the other cases that turn off only the hooks of a user's plugin.
        drop = self.top / "managed" / "managed-settings.d"
        drop.mkdir(parents=True)
        (drop / "10.json").write_text(json.dumps({"enabledPlugins": {ID: True}}), encoding="utf-8")
        (drop / "20.json").write_text('{"enabledPlugins": {"other@place": true}}', encoding="utf-8")
        # The user's own plugin loads, but its hooks do not run.
        self.records({"id": ID, "errors": ["Marketplace not found"]}, {"id": "conveyor-belt@mine"})
        self.refused("with --safe-mode", "Marketplace not found", args=["--safe-mode"])
        self.assertIsNone(self.settings(self.shop))
        self.records({"id": ID})
        (drop / "30.json").write_text('{"disableAllHooks": true}', encoding="utf-8")
        self.refused("disableAllHooks is true in your organization's settings", args=["--safe-mode"])
        (drop / "30.json").unlink()
        for args in (["--safe-mode"], ["--bare"], ["--settings", '{"disableAllHooks": true}']):
            with self.subTest(args=args):
                self.assertEqual(self.launch(*args)[:2], (None, True))

    def test_plugin_of_a_profile_or_a_server_runs_with_safe_mode(self):
        # Bug it catches: only the managed files were read, so --safe-mode was refused where a macOS configuration
        # profile, or the settings that Claude Code gets from a server, turn on the plugin.
        self.records({"id": ID})
        on, off = {"enabledPlugins": {ID: True}}, {"enabledPlugins": {ID: False}}
        files, server = self.top / "managed" / "managed-settings.json", self.top / "claude" / "remote-settings.json"
        for path in (files, server):
            path.parent.mkdir()
        for name in ("mine.plist", "all.plist"):
            with self.subTest(source=name):
                (self.top / name).write_bytes(plistlib.dumps(on, fmt=plistlib.FMT_BINARY))
                self.assertEqual(self.launch("--safe-mode")[:2], (None, True))
                (self.top / name).unlink()
        server.write_text(json.dumps(on), encoding="utf-8")
        self.assertEqual(self.launch("--safe-mode")[:2], (None, True))
        # Claude Code uses the first source with a setting alone, unless that one says to merge.
        files.write_text(json.dumps({**on, "disableAllHooks": True}), encoding="utf-8")
        self.assertEqual(self.launch("--safe-mode")[:2], (None, True))
        server.write_text(json.dumps({**on, "managedSourcesBehavior": "merge"}), encoding="utf-8")
        self.refused("disableAllHooks is true in", f"{server} and {files.parent}", args=["--safe-mode"])
        files.write_text(json.dumps(on), encoding="utf-8")
        server.write_text(json.dumps(off), encoding="utf-8")
        self.refused("with --safe-mode", args=["--safe-mode"])
        server.write_text("{}", encoding="utf-8")  # the organization has none there
        self.assertEqual(self.launch("--safe-mode")[:2], (None, True))

    def test_plugin_folder_of_this_start_counts(self):
        # Bug it catches: the check left out --plugin-dir, so a start that loads Conveyor from a folder was refused.
        self.records()
        manifest = self.shop / "linked" / ".claude-plugin" / "plugin.json"
        manifest.parent.mkdir(parents=True)
        manifest.write_text('{"name": "conveyor-belt"}', encoding="utf-8")
        for args in (["--plugin-dir", str(self.shop / "linked")], ["--plugin-dir=linked"]):
            with self.subTest(args=args):
                self.assertEqual(self.launch(*args)[:2], (None, True))
        self.assertIsNone(self.settings(self.shop))
        # Claude Code does not run the hooks of such a plugin with --safe-mode.
        self.refused("with --safe-mode", args=["--safe-mode", "--plugin-dir=linked"])

    def test_settings_that_git_tracks_are_kept(self):
        # Bug it catches: the entry went into a tracked file, which no exclude line keeps out of the next commit.
        self.settings(self.shop, {"model": "opus"})
        subprocess.run(["git", "-C", str(self.shop), "add", ".claude"], check=True)
        self.refused("git tracks it", "git rm --cached .claude/settings.local.json")
        self.assertEqual(self.settings(self.shop), {"model": "opus"})
        subprocess.run(["git", "-C", str(self.shop), "rm", "-q", "--cached", ".claude/settings.local.json"], check=True)
        self.assertEqual(self.launch()[:2], (None, True))

    def setup_foreman(self):
        """`foreman setup`, with the other CLIs' hooks left out."""
        with mock.patch.multiple(main, _pinned=lambda _: True, _compact=lambda: "", _subagent_model=lambda: "",
                                 _mcp_config=lambda: "", _agy_hooks=lambda _: True, _codex_hooks=lambda: True,
                                 _opencode_plugin=lambda: True), \
                mock.patch.object(common, "mine", return_value=[("shop", str(self.shop))]), mock.patch.object(run, "out"):
            return main.setup([])

    def race(self, first, second, owner, name, at):
        """Run first, and second in the gap after first's read of the settings and before its write: owner's function
        name, called where at(its first argument) holds, is that gap. It ends when second waits for the lock or ends."""
        self.settings(self.shop, {"model": "opus"})
        free, real_lock, real, results = threading.Event(), fcntl.flock, getattr(owner, name), []

        def other():
            try:
                results.append(second())
            finally:
                free.set()

        thread = threading.Thread(target=other)

        def flock(fd, how):
            try:
                return real_lock(fd, how | fcntl.LOCK_NB)
            except BlockingIOError:
                free.set()
                return real_lock(fd, how)

        def gap(*args, **kw):
            got = real(*args, **kw) if name == "cat" else None
            if at(args[0]) and thread.ident is None:
                thread.start()
                self.assertTrue(free.wait(timeout=30))
            return got if name == "cat" else real(*args, **kw)

        with mock.patch.object(fcntl, "flock", flock), mock.patch.object(owner, name, gap):
            results.append(first())
            thread.join(timeout=30)
        self.assertFalse(thread.is_alive())
        got = self.settings(self.shop)
        self.assertEqual((got["model"], got["enabledPlugins"], got["env"]["CLAUDE_CODE_PROMPT_CACHE_TTL"]),
                         ("opus", {ID: True}, "1h"), results)

    def test_start_during_setup_keeps_both_writes(self):
        # Bug it catches: with no lock in `foreman setup`, its write took out the entry of a start in between.
        path = str(self.shop / ".claude" / "settings.local.json")
        self.race(self.setup_foreman, self.launch, run, "cat", lambda p: p == path)

    def test_setup_during_a_start_keeps_both_writes(self):
        # Bug it catches: with no lock in the start, its write took out what `foreman setup` wrote in between.
        self.race(self.launch, self.setup_foreman, claudeplugin.nofollow, "replace_atomic", lambda _: True)


if __name__ == "__main__":
    unittest.main()

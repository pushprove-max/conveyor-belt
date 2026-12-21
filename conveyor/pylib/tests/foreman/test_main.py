# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/main.py: foreman.sh procedures "<section>" (issue 2751), _pinned/_launch_ok (issue 3771),
and the subagents' model (SubagentModel, issue 3134), and Claude Code takeover (ClaudeTakeover, issue 3773).
AskPlanMockup and AskReleaseSkip live in test_main_ask.py; McpConfig lives in test_main_mcp.py. The Foreman read all of procedures.md (12.7K
characters) at each step that needed one section of it, and each read stayed in its context. Each case calls
main.procedures on the plugin's own procedures.md, with stdout and stderr caught, and puts them back. Run by
conveyor/unit/unit.sh when pylib/foreman/main.py changes: PYTHONPATH=conveyor python3 -S -m unittest."""
import fcntl
import io
import json
import os
import shlex
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from pylib.foreman import common, common_claim, main, run, start, step
from pylib.tests.foreman.common_fixture import Base

PROC = os.path.join(common.FHERE, "procedures.md")


class Words(Base):
    def test_invalid_native_event_does_not_suggest_wait(self):
        with mock.patch.object(main, "_err") as error:
            self.assertEqual(main.main(["native", "Bogus", "s1"]), 2)
        self.assertIn("foreman.sh native", error.call_args.args[0])

    def assert_prompt_notice(self, say, first, second):
        say.assert_called_once()
        notice = say.call_args.args[0]["hookSpecificOutput"]
        self.assertEqual(notice["hookEventName"], "UserPromptSubmit")
        self.assertIn(first, notice["additionalContext"])
        self.assertIn(second, notice["additionalContext"])

    def test_live_successor(self):
        """A displaced Foreman used to keep working silently until it restarted."""
        os.environ.update(XDG_STATE_HOME=self.t, CLAUDE_CONFIG_DIR=self.t)
        self.assertEqual(common_claim.claim("off"), 0)
        with mock.patch.object(run, "out"):
            self.assertEqual(start.off("off"), 0)
        self.assertEqual(common_claim.claim("old"), 0)
        self.assertEqual(common_claim.claim("successor"), 0)
        sessions = Path(self.t, "sessions")
        sessions.mkdir()
        pid = os.getpid()
        (sessions / f"{pid}.json").write_text(json.dumps({"sessionId": "successor", "pid": pid}))
        waiter = Path(common.FD, "waiter.pid")
        record = f"{pid} 0 {pid} successor\n"
        waiter.write_text(record)
        with mock.patch.object(start, "inmain", return_value=True), mock.patch.object(run, "say") as say, \
                mock.patch.multiple(run, SID="old", WORDS=True), mock.patch.object(common_claim, "_waiter_stop") as stop:
            self.assertEqual(start.words(), 0)
            self.assert_prompt_notice(say, "no longer", "live session successor")
            for run.SID in ("old", "off", "ordinary"):
                self.assertEqual(start.words(), 0)
            say.assert_called_once()
            with mock.patch.object(run, "VALS", [{"source": "resume", "cwd": common.CONVEYOR_MAIN}]):
                run.SID = "old"
                self.assertEqual(start.start(), 0)
                say.assert_called_once()
                run.SID = "off"
                self.assertEqual(start.start(), 0)
                self.assertIn("turned off", say.call_args.args[0]["systemMessage"])
            stop.assert_not_called()
        self.assertEqual(common.marked(), "successor")
        self.assertEqual(waiter.read_text(), record)

        # A warning used to leave the old Foreman without watchers after the successor exited.
        (sessions / f"{pid}.json").unlink()
        os.environ.update(HOME=self.t, CONVEYOR_MAIN=common.CONVEYOR_MAIN, CONVEYOR_FOREMAN_DIR=common.FD,
                          CONVEYOR_FOREMAN_SESSION_PID=str(pid))
        self.addCleanup(common_claim._waiter_stop, "")
        with mock.patch.object(start, "inmain", return_value=True), mock.patch.object(run, "say") as say, \
                mock.patch.multiple(run, SID="old", WORDS=True):
            self.assertEqual(start.words(), 0)  # The session PID still lives without a waiter.
            waiter.write_text("99999999 - 99999999 successor\n")
            with Path(common.FD, "waiter.lock").open("a") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX)
                self.assertEqual(start.words(), 0)
            for run.SID in ("off", "ordinary"):
                self.assertEqual(start.words(), 0)
            say.assert_not_called()
            self.assertEqual(common.marked(), "successor")
            run.SID = "old"
            self.assertEqual(start.words(), 0)
            self.assertEqual(common.marked(), "old")
            self.assertTrue(start.running("old"))
            self.assertFalse(common_claim._free(common.FD + "/waiter.lock", 0))
            self.assert_prompt_notice(say, "ended session successor", "watchers restarted")

    def test_missing_waiter_pid_reclaim(self):
        # Bug caught (#3778): _reclaim() returned 0 as a no-op when a dead holder had no waiter.pid entry.
        os.environ.update(HOME=self.t, XDG_STATE_HOME=self.t, CLAUDE_CONFIG_DIR=self.t,
                          CONVEYOR_MAIN=common.CONVEYOR_MAIN, CONVEYOR_FOREMAN_DIR=common.FD,
                          CONVEYOR_FOREMAN_SESSION_PID=str(os.getpid()))
        self.addCleanup(common_claim._waiter_stop, "")
        self.assertEqual(common_claim.claim("old"), 0)
        self.assertEqual(common_claim.claim("successor"), 0)
        Path(common.FD, "waiter.pid").unlink(missing_ok=True)
        with mock.patch.object(start, "inmain", return_value=True), mock.patch.object(run, "say") as say, \
                mock.patch.multiple(run, SID="old", WORDS=True):
            with Path(common.FD, "waiter.lock").open("a") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX)
                self.assertEqual(start.words(), 0)
            say.assert_not_called()
            self.assertEqual(common.marked(), "successor")
            self.assertEqual(start.words(), 0)
            self.assertEqual(common.marked(), "old")
            self.assertTrue(start.running("old"))
            self.assertFalse(common_claim._free(common.FD + "/waiter.lock", 0))
            self.assert_prompt_notice(say, "ended session successor", "watchers restarted")


class Procedures(unittest.TestCase):
    def run_it(self, *args):
        out, err = io.TextIOWrapper(io.BytesIO(), encoding="utf-8"), io.StringIO()
        with mock.patch("sys.stdout", out), mock.patch("sys.stderr", err):
            rc = main.procedures(list(args))
        return rc, out.buffer.getvalue().decode("utf-8"), err.getvalue()

    def test_section_alone(self):
        """Bug it catches: a section form that printed the whole file, ran on into the next section ("A mockup issue"),
        or lost a line of its own (its Benefit:/Guards: rule): the output is the file's section, byte for byte."""
        rc, out, err = self.run_it("filing an issue")  # case ignored: the heading is "Filing an issue"
        with open(PROC, encoding="utf-8") as f:
            text = f.read()
        want = "## Filing an issue\n" + text.split("\n## Filing an issue\n", 1)[1].split("\n## ", 1)[0] + "\n"
        self.assertIn("Benefit:", want)
        self.assertEqual((rc, out, err), (0, want, ""))
        self.assertNotIn("## A mockup issue", out)

    def test_last_section(self):
        """Bug it catches: the last section, with no heading after it, cut short or empty."""
        with open(PROC, encoding="utf-8") as f:
            text = f.read()
        last = text[text.rindex("\n## ") + 1:]
        rc, out, _ = self.run_it(last.splitlines()[0][3:].upper())
        self.assertEqual((rc, out), (0, last))

    def test_no_such_section(self):
        """Bug it catches: a name that matches no heading printing the whole file or nothing to say why, so the Foreman
        reads 12.7K characters or guesses."""
        rc, out, err = self.run_it("nosuch")
        with open(PROC, encoding="utf-8") as f:
            heads = [x[3:] for x in f.read().splitlines() if x.startswith("## ")]
        self.assertGreaterEqual(len(heads), 2)
        self.assertEqual((rc, out), (2, ""))
        self.assertEqual(err, 'no section "nosuch"; sections:\n' + "".join(h + "\n" for h in heads))

    def test_part_of_a_heading(self):
        """Bug it catches: a match on part of a heading ("issue" is in two), which picks one at random for the step."""
        rc, out, err = self.run_it("issue")
        self.assertEqual((rc, out), (2, ""))
        self.assertTrue(err.startswith('no section "issue"; sections:\n'), err)

    def test_empty_name(self):
        """Bug it catches: an empty name (an unset shell variable) matching the first heading or the whole file."""
        rc, out, err = self.run_it("")
        self.assertEqual((rc, out), (2, ""))
        self.assertTrue(err.startswith('no section ""; sections:\n'), err)

    def test_no_argument_whole_file(self):
        """Bug it catches: the plain form losing the whole file, which a step with no section name still needs."""
        with open(PROC, "rb") as f:
            whole = f.read()
        rc, out, err = self.run_it()
        self.assertEqual((rc, out.encode("utf-8"), err), (0, whole, ""))

    def test_two_arguments(self):
        """Bug it catches: a section name not quoted (two words, two arguments) read as its first word alone."""
        rc, out, err = self.run_it("filing", "an issue")
        self.assertEqual((rc, out), (2, ""))
        self.assertIn('usage: foreman.sh procedures ["<section>"]', err)


class Launch(unittest.TestCase):
    def test_login_cli_dispatch_and_isolation(self):
        # Bug caught: foreman login --cli dropping CLI args, running in the checkout or with loose umask,
        # leaking API keys/config overrides, bypassing linked-worktree or profile-isolation checks, or failing
        # on a fresh project without common.FD.
        probe_script = f"""#!{sys.executable}
import json, os, sys
from pathlib import Path
report = {{
    'argv': sys.argv[1:],
    'cwd': os.getcwd(),
    'cwd_mode': os.stat('.').st_mode & 0o777,
    'umask': os.umask(0o077),
    'home': os.environ['HOME'],
    'home_mode': os.stat(os.environ['HOME']).st_mode & 0o777,
    'env': dict(os.environ),
}}
Path(os.environ['DBUS_SESSION_BUS_ADDRESS']).write_text(json.dumps(report), encoding='utf-8')
sys.exit(int(os.environ.get('XDG_RUNTIME_DIR', '0')))
"""
        sys_path = os.environ["PATH"]
        with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(os.environ, {"HOME": tmp}, clear=True):
            base = os.path.realpath(tmp)
            root = os.path.join(base, "alpha")
            linked = os.path.join(base, "linked")
            bindir = os.path.join(base, "bin")
            os.mkdir(bindir)
            subprocess.run(["git", "init", "-q", root], check=True)
            subprocess.run(["git", "-C", root, "-c", "user.email=t@example.com", "-c", "user.name=t",
                            "commit", "-q", "--allow-empty", "-m", "one"], check=True)
            subprocess.run(["git", "-C", root, "worktree", "add", "-q", "--detach", linked], check=True)
            os.mkdir(os.path.join(root, ".conveyor"))
            Path(root, ".conveyor/project.json").write_text(json.dumps({"plugin": {"follow": "main"}}), encoding="utf-8")
            os.mkdir(os.path.join(base, "conveyor"))
            host_codex = Path(base, ".codex")
            host_codex.mkdir()
            (host_codex / "auth.json").write_text("host-token", encoding="utf-8")
            Path(base, "conveyor/host.json").write_text(
                json.dumps({"records": [{"repo": "alpha", "main": root}]}), encoding="utf-8")
            report_file = Path(base, "report.json")
            env = {
                "HOME": base,
                "XDG_CONFIG_HOME": base,
                "XDG_STATE_HOME": os.path.join(base, "state"),
                "PATH": bindir + os.pathsep + sys_path,
                "DBUS_SESSION_BUS_ADDRESS": str(report_file),
                "OPENAI_API_KEY": "secret-key",
                "OPENCODE_CONFIG_CONTENT": '{"mcp":{}}',
                "CONVEYOR_MAIN": root,
            }
            for binary in ("codex", "opencode", "agy"):
                cli_path = Path(bindir, binary)
                cli_path.write_text(probe_script, encoding="utf-8")
                cli_path.chmod(0o700)

            bad = subprocess.run(["bash", common.ENGINE, "foreman", "login", "--cli", "codex"],
                                 cwd=linked, env=env, capture_output=True, text=True, check=False)
            self.assertNotEqual(bad.returncode, 0)
            self.assertIn("main checkout root", bad.stderr)
            self.assertFalse(report_file.exists())
            fd = os.path.join(root, "conveyor/state/foreman")
            self.assertFalse(os.path.exists(fd))

            for cli, binary, expected_argv, rc in (
                ("codex", "codex", ["login"], 0),
                ("opencode", "opencode", ["--standalone", "auth", "login"], 0),
                ("antigravity", "agy", [], 7),
            ):
                report_file.unlink(missing_ok=True)
                run_env = dict(env, XDG_RUNTIME_DIR=str(rc))
                if cli == "codex":
                    # Only one CLI runs through the full engine here; the linked-worktree check above is the second
                    # smoke run and proves commands/foreman.sh keeps $CALLED.
                    res = subprocess.run(["bash", common.ENGINE, "foreman", "login", "--cli", cli],
                                         cwd=root, env=run_env, capture_output=True, text=True, check=False)
                    self.assertEqual(res.returncode, rc, res.stderr)
                else:
                    with mock.patch.object(common, "FD", fd), mock.patch.dict(os.environ, run_env, clear=True):
                        rc_got = main.client.run_login(cli, str(Path(bindir, binary)))
                    self.assertEqual(rc_got, rc)
                self._check_login_report(cli, expected_argv, report_file, root)

            self.assertTrue(os.path.isfile(os.path.join(fd, "state.md")))

    def _check_login_report(self, cli, expected_argv, report_file, root):
        report = json.loads(report_file.read_text(encoding="utf-8"))
        self.assertEqual(report["argv"], expected_argv)
        self.assertEqual(report["cwd_mode"], 0o700)
        self.assertEqual(report["umask"], 0o077)
        self.assertFalse(os.path.exists(report["cwd"]))
        self.assertFalse(report["cwd"].startswith(root))
        self.assertTrue(report["home"].endswith(f"/clients/{cli}"))
        self.assertEqual(report["home_mode"], 0o700)
        for leaked in ("OPENAI_API_KEY", "CODEX_API_KEY", "OPENCODE_CONFIG_CONTENT", "CONVEYOR_MAIN"):
            self.assertNotIn(leaked, report["env"])
        self.assertEqual(report["env"]["DBUS_SESSION_BUS_ADDRESS"], str(report_file))
        if cli == "codex":
            codex_home = Path(report["env"]["CODEX_HOME"])
            self.assertEqual(codex_home, Path(report["home"], ".codex"))
            # Explicit login must not mirror host auth.json into the private profile.
            self.assertFalse(os.path.lexists(codex_home / "auth.json"))
        elif cli == "opencode":
            for key in ("CONFIG", "DATA", "CACHE", "STATE"):
                self.assertEqual(report["env"][f"XDG_{key}_HOME"], os.path.join(report["home"], key.lower()))

    def test_login_usage_and_profile_isolation_refusals(self):
        # Bug caught: foreman login accepting claude/unknown flags or launching when antigravity config is linked
        # or holds personal hooks/mcp/plugins, when clients/<cli> is a symlink, or when the binary is in a checkout.
        with mock.patch.object(main, "_err") as err:
            for args in (["login"], ["login", "--cli"], ["login", "--cli", "claude"],
                         ["login", "--cli", "agy"], ["login", "--cli=codex"],
                         ["login", "--cli", "codex", "--extra"]):
                err.reset_mock()
                self.assertEqual(main.main(args), 2, args)
                self.assertIn("usage: conveyor.sh foreman login --cli", err.call_args.args[0])

        with tempfile.TemporaryDirectory() as tmp:
            base = os.path.realpath(tmp)
            fd = os.path.join(base, "fd")
            os.mkdir(fd)
            repo = os.path.join(base, "repo")
            subprocess.run(["git", "init", "-q", repo], check=True)
            in_repo_bin = Path(repo, "codex")
            in_repo_bin.write_text(f"#!{sys.executable}\nimport sys; sys.exit(99)\n", encoding="utf-8")
            in_repo_bin.chmod(0o700)
            marker = Path(base, "ran")
            outside_bin = Path(base, "agy")
            outside_bin.write_text(f"#!{sys.executable}\nfrom pathlib import Path\nPath({str(marker)!r}).touch()\n",
                                   encoding="utf-8")
            outside_bin.chmod(0o700)
            with mock.patch.object(common, "FD", fd):
                with self.assertRaises(ValueError):
                    main.client.run_login("codex", str(in_repo_bin))
                # Symlinked private client directory must fail at O_NOFOLLOW before launching the CLI.
                os.mkdir(os.path.join(fd, "clients"), 0o700)
                os.chmod(os.path.join(fd, "clients"), 0o700)
                os.symlink(base, os.path.join(fd, "clients/opencode"))
                with self.assertRaisesRegex(ValueError, r"cannot open private directory .*clients/opencode"):
                    main.client.run_login("opencode", str(outside_bin))
                # Antigravity isolation: symlinked config, personal hooks/plugins, or non-empty/invalid/linked mcp_config.json must stop login.
                agy_gemini = Path(fd, "clients/antigravity/.gemini")
                agy_gemini.mkdir(parents=True, mode=0o700)
                os.chmod(os.path.join(fd, "clients/antigravity"), 0o700)
                (agy_gemini / "config").symlink_to(repo)
                with self.assertRaises(step.Pause):
                    main.client.run_login("antigravity", str(outside_bin))
                (agy_gemini / "config").unlink()
                (agy_gemini / "config").mkdir(mode=0o700)
                for item in ("hooks.json", "plugins"):
                    target = agy_gemini / "config" / item
                    target.touch()
                    with self.assertRaises(step.Pause):
                        main.client.run_login("antigravity", str(outside_bin))
                    target.unlink()
                self._assert_antigravity_login_mcp(base, agy_gemini, outside_bin, marker)

    def _assert_antigravity_login_mcp(self, base, agy_gemini, outside_bin, marker):
        # Bug caught: non-empty, malformed, or symlinked mcp_config.json must still block login.
        mcp = agy_gemini / "config/mcp_config.json"
        for bad in ('{"mcpServers":{"srv":{"command":"x"}}}', "{bad"):
            mcp.write_text(bad, encoding="utf-8")
            with self.assertRaises(step.Pause, msg=bad):
                main.client.run_login("antigravity", str(outside_bin))
            mcp.unlink()
        empty_outside = Path(base, "empty.json")
        empty_outside.write_bytes(b"")
        mcp.symlink_to(empty_outside)
        with self.assertRaises(step.Pause):
            main.client.run_login("antigravity", str(outside_bin))
        mcp.unlink()
        self.assertFalse(marker.exists())
        # Bug caught: agy 1.6.x creates a 0-byte mcp_config.json, which must not block login.
        for allowed in (b"", b'{"mcpServers":{}}'):
            mcp.write_bytes(allowed)
            self.assertEqual(main.client.run_login("antigravity", str(outside_bin)), 0, allowed)
            self.assertTrue(marker.exists(), allowed)
            marker.unlink()
            mcp.unlink()

    def _check_profile_and_state(self, fd, cli, message):
        self.assertIn(f"{cli} cannot start", message)
        home = os.path.realpath(fd) + "/clients/" + cli
        self.assertNotIn("HOME=", message)
        self.assertNotIn("umask 077", message)
        self.assertNotIn("mktemp", message)
        self.assertEqual(os.stat(home).st_mode & 0o777, 0o700)
        self.assertNotIn("OPENCODE_CONFIG_CONTENT", message)
        with open(fd + "/state.md", "r+", encoding="utf-8") as f:
            if cli == "codex":
                self.assertIn("saved state", f.read())
                f.write("keep")
            else:
                self.assertTrue(f.read().endswith("keep"))

    def test_refusals_leave_no_marks_and_other_clis_never_write_claude_settings(self):
        with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(os.environ, {"HOME": tmp, "PATH": os.environ["PATH"]},
                                                                  clear=True):
            root = os.path.realpath(tmp) + "/alpha"
            linked = tmp + "/linked"
            os.environ.update(XDG_CONFIG_HOME=tmp)
            subprocess.run(["git", "init", "-q", root], check=True)
            self.addCleanup(os.chdir, os.getcwd())
            os.chdir(root)
            subprocess.run(["git", "-c", "user.email=t@example.com", "-c", "user.name=t", "commit", "-q",
                            "--allow-empty", "-m", "one"], check=True)
            subprocess.run(["git", "worktree", "add", "-q", "--detach", linked], check=True)
            os.mkdir(".conveyor")
            with open(".conveyor/project.json", "w", encoding="utf-8") as f:
                json.dump({"plugin": {"follow": "main"}}, f)
            os.mkdir(tmp + "/conveyor")
            host = common.host_file()
            with open(host, "w", encoding="utf-8") as f:
                json.dump({"records": [{"repo": "alpha", "main": root}]}, f)
            # The default state folder is in the checkout and must still allow private sign-in.
            with mock.patch.multiple(common, CONVEYOR_MAIN="", HOSTF="", FD="", NAME="", MARK="", PENDING=""):
                common.init()
                fd = common.FD
            self.assertTrue(fd.startswith(root + "/"))
            # Only the dispatcher changes directory before launch and can hide a linked checkout.
            result = subprocess.run(["bash", common.ENGINE, "foreman"], cwd=linked,
                                    capture_output=True, text=True, check=False)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("main checkout root", result.stderr)
            self.assertFalse(os.path.exists(fd))
            with mock.patch.object(common, "CONVEYOR_MAIN", root), mock.patch.object(common, "HOSTF", host), \
                    mock.patch.object(common, "FD", fd), mock.patch.object(run, "MAIN", root), \
                    mock.patch("shutil.which", return_value=None) as which, mock.patch("os.execvp") as execute, \
                    mock.patch("sys.stderr", new_callable=io.StringIO) as err:
                self.assertEqual(main.launch([]), 1)
                self.assertIn("install claude", err.getvalue())
                which.return_value = "/bin/cli"
                for args in (["--cli"], ["--cli", "agy"], ["--cli=codex"], ["--new", "--new"],
                             ["--cli", "claude"] * 2, ["--cli", "codex", "-p"]):
                    self.assertEqual(main.launch(args), 2, args)
                for key in ("CONVEYOR_CARD", "CONVEYOR_LANE"):
                    with mock.patch.dict(os.environ, {key: "active"}):
                        self.assertEqual(main.launch(["--cli", "codex"]), 1)
                with mock.patch.object(common, "_hostjson", return_value={"records": []}):
                    self.assertEqual(main.launch(["--cli", "codex"]), 1)
                with mock.patch.object(common, "_hostjson", return_value={}):
                    self.assertEqual(main.launch(["--cli", "codex"]), 1)
                execute.assert_not_called()
                self.assertFalse(os.path.exists(fd))
                # A raw interactive launch would load the checkout hook and inherited MCP server.
                os.mkdir(".claude")
                with open(".claude/settings.json", "w", encoding="utf-8") as f:
                    json.dump({"hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": "exit 1"}]}]}}, f)
                os.environ["OPENCODE_CONFIG_CONTENT"] = '{"mcp":{"host":{"type":"local","command":["false"]}}}'
                for cli, binary in (("codex", "codex"), ("opencode", "opencode"), ("antigravity", "agy")):
                    self.assertEqual(main.launch(["--new", "--cli", cli]), 1)
                    which.assert_called_with(binary)
                    execute.assert_not_called()
                    self._check_profile_and_state(fd, cli, err.getvalue())
                self.assertFalse(os.path.exists(".claude/settings.local.json"))
                # A linked profile must never redirect sign-in into the user's own settings.
                os.rename(fd + "/clients/opencode", fd + "/clients/saved")
                os.symlink(tmp, fd + "/clients/opencode")
                self.assertEqual(main.launch(["--cli", "opencode"]), 1)
                self.assertIn("private directory", err.getvalue())

    def test_launch_ok_remote_ssh(self):
        # Bug caught: _launch_ok() rejected launching Foreman from the workstation's local main checkout when host.json
        # points over SSH to a remote build host record.main, or let a worktree, conflicting checkout, or wrong repo pass.
        with tempfile.TemporaryDirectory() as tmp, mock.patch.dict(os.environ, {"HOME": tmp, "PATH": os.environ["PATH"]},
                                                                  clear=True):
            root = os.path.realpath(tmp) + "/alpha"
            linked = tmp + "/linked"
            other = os.path.realpath(tmp) + "/other-alpha"
            remote = "/mnt/build/alpha"
            subprocess.run(["git", "init", "-q", root], check=True)
            subprocess.run(["git", "-C", root, "remote", "add", "origin", "https://github.com/example/alpha.git"], check=True)
            self.addCleanup(os.chdir, os.getcwd())
            os.chdir(root)
            subprocess.run(["git", "-c", "user.email=t@example.com", "-c", "user.name=t", "commit", "-q",
                            "--allow-empty", "-m", "one"], check=True)
            subprocess.run(["git", "worktree", "add", "-q", "--detach", linked], check=True)
            subprocess.run(["git", "init", "-q", other], check=True)
            os.mkdir(".conveyor")
            with open(".conveyor/project.json", "w", encoding="utf-8") as f:
                json.dump({"plugin": {"follow": "main"}}, f)
            host = tmp + "/host.json"

            def write_host(data):
                with open(host, "w", encoding="utf-8") as f:
                    json.dump(data, f)

            write_host({"ssh": "buildhost", "records": [{"repo": "alpha", "main": remote}]})
            with mock.patch.object(common, "CONVEYOR_MAIN", root), mock.patch.object(common, "HOSTF", host), \
                    mock.patch.object(run, "MAIN", root), mock.patch("shutil.which", return_value="/bin/claude"), \
                    mock.patch.object(common, "host_slug", return_value="example/alpha") as slug, \
                    mock.patch("sys.stderr", new_callable=io.StringIO):
                self.assertEqual(main._launch_ok("claude"), "/bin/claude")
                self.assertEqual(main.member("alpha", require_record=True), remote)
                with mock.patch.object(common, "host_slug", return_value="other/alpha"):
                    self.assertIsNone(main._launch_ok("claude"))
                os.chdir(linked)
                self.assertIsNone(main._launch_ok("claude"))
                os.chdir(root)
                for bad in ({"records": [{"repo": "alpha", "main": remote}]},
                            {"ssh": "buildhost", "records": [{"repo": "alpha", "main": other}]},
                            {"ssh": "buildhost", "records": [{"repo": "beta", "main": "/mnt/build/beta"}]}):
                    write_host(bad)
                    slug.reset_mock()
                    self.assertIsNone(main._launch_ok("claude"), bad)
                    slug.assert_not_called()


class PinAndLaunchOk(unittest.TestCase):
    """_pinned and _launch_ok (issue 3771): follow: "releases" was rejected and all three launch checks shared one
    misleading "run from the main checkout root" message."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.addCleanup(os.chdir, os.getcwd())
        self.base = os.path.realpath(self.tmp.name)
        self.root = os.path.join(self.base, "alpha")
        self.linked = os.path.join(self.base, "linked")
        subprocess.run(["git", "init", "-q", self.root], check=True)
        subprocess.run(["git", "-C", self.root, "-c", "user.email=t@example.com", "-c", "user.name=t",
                        "commit", "-q", "--allow-empty", "-m", "one"], check=True)
        subprocess.run(["git", "-C", self.root, "worktree", "add", "-q", "--detach", self.linked], check=True)
        os.makedirs(os.path.join(self.root, ".conveyor"), exist_ok=True)
        self.pack = os.path.join(self.root, ".conveyor/project.json")
        self.host = os.path.join(self.base, "host.json")
        Path(self.host).write_text(json.dumps({"records": [{"repo": "alpha", "main": self.root}]}), encoding="utf-8")
        os.chdir(self.root)

    def _write_pack(self, data):
        Path(self.pack).write_text(data if isinstance(data, str) else json.dumps(data), encoding="utf-8")

    def _run_launch_ok(self, main_dir=None):
        err = io.StringIO()
        target = self.root if main_dir is None else main_dir
        with mock.patch.dict(os.environ, {"HOME": self.base, "PATH": os.environ["PATH"]}, clear=True), \
                mock.patch.object(common, "CONVEYOR_MAIN", target), \
                mock.patch.object(common, "HOSTF", self.host), \
                mock.patch.object(run, "MAIN", target), \
                mock.patch("shutil.which", return_value="/bin/claude"), \
                mock.patch("sys.stderr", err):
            res = main._launch_ok("claude")
        return res, err.getvalue()

    def test_pinned_accepts_valid_and_rejects_invalid_values(self):
        # Bug caught: _pinned rejected plugin.follow "releases" (setup's default) and cross-accepted "main" as commit
        # or a 40-hex SHA as follow.
        sha = "a" * 40
        for valid in (
            {"plugin": {"follow": "releases"}},
            {"plugin": {"follow": "main"}},
            {"plugin": {"commit": sha}},
            {"plugin": {"commit": False, "follow": "releases"}},
            {"plugin": {"commit": None, "follow": "main"}},
        ):
            self._write_pack(valid)
            self.assertTrue(main._pinned(self.root), valid)
            res, err = self._run_launch_ok()
            self.assertEqual((res, err), ("/bin/claude", ""), valid)

        for invalid in (
            {"plugin": {"commit": "releases"}},
            {"plugin": {"commit": "main"}},
            {"plugin": {"commit": "A" * 40}},
            {"plugin": {"commit": "a" * 39}},
            {"plugin": {"commit": "a" * 40 + "\n"}},
            {"plugin": {"commit": ""}},
            {"plugin": {"commit": False}},
            {"plugin": {"commit": 0, "follow": "releases"}},
            {"plugin": {"commit": True}},
            {"plugin": {"follow": sha}},
            {"plugin": {"follow": "beta"}},
            {"plugin": {"follow": "releases\n"}},
            {"plugin": {"follow": ""}},
            {"plugin": {"follow": True}},
            {"plugin": {}},
            {"plugin": None},
            {"plugin": "releases"},
            {},
            [],
            "{bad json",
        ):
            self._write_pack(invalid)
            self.assertFalse(main._pinned(self.root), invalid)

        os.unlink(self.pack)
        self.assertFalse(main._pinned(self.root))

    def test_launch_ok_reports_distinct_error_for_each_failure(self):
        # Bug caught: _launch_ok combined cwd != main, non-main checkout, and invalid/missing pack into one
        # misleading "run from the main checkout root" message.
        self._write_pack({"plugin": {"follow": "releases"}})

        # 1. Wrong directory (cwd != _real(main))
        os.chdir(self.linked)
        res, err_cwd = self._run_launch_ok(self.root)
        self.assertIsNone(res)
        self.assertIn("main checkout root", err_cwd)
        self.assertIn(self.root, err_cwd)
        self.assertIn(self.linked, err_cwd)
        self.assertNotIn("project.json", err_cwd)

        # 2. Not the git main checkout (CONVEYOR_MAIN points to the linked worktree itself)
        res, err_wt = self._run_launch_ok(self.linked)
        self.assertIsNone(res)
        self.assertIn(self.linked, err_wt)
        self.assertIn("not the repository's main checkout", err_wt)
        self.assertIn("worktree", err_wt)
        self.assertNotIn("main checkout root", err_wt)

        # 3. Invalid / missing / unreadable pack settings
        os.chdir(self.root)
        for pack, setting, value in (
            ({"plugin": {"follow": "nightly"}}, "plugin.follow", '"nightly"'),
            ({"plugin": {"commit": "releases"}}, "plugin.commit", '"releases"'),
            ({"plugin": {"commit": False}}, "plugin.commit", "false"),
            ({"plugin": {}}, "plugin.commit or plugin.follow", "missing"),
            ({"plugin": "releases"}, "plugin", '"releases"'),
            ({}, "plugin", "missing"),
            ("{bad json", "project.json", "not valid JSON"),
        ):
            self._write_pack(pack)
            res, err_pack = self._run_launch_ok(self.root)
            self.assertIsNone(res, pack)
            self.assertIn(self.pack, err_pack, pack)
            self.assertIn(setting, err_pack, pack)
            self.assertIn(value, err_pack, pack)
            self.assertIn("/conveyor-belt:setup", err_pack, pack)
            self.assertNotIn("main checkout root", err_pack, pack)

        os.unlink(self.pack)
        res, err_missing = self._run_launch_ok(self.root)
        self.assertIsNone(res)
        self.assertIn(self.pack, err_missing)
        self.assertIn("unreadable", err_missing)
        self.assertIn("/conveyor-belt:setup", err_missing)
        self.assertNotIn("main checkout root", err_missing)


class SubagentModel(unittest.TestCase):
    """foreman.subagentModel and CLAUDE_CODE_SUBAGENT_MODEL (issue 3134): the Foreman's subagents ran on its own top
    model. Each case runs main.setup or main.launch (os.execvp caught) on a scratch Foreman folder and main checkout,
    with the host file's value given."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.fd, self.sl = os.path.join(self.tmp.name, "fd"), os.path.join(self.tmp.name, ".claude/settings.local.json")
        self.addCleanup(os.chdir, os.getcwd())  # launch goes to the main checkout
        for p in (mock.patch.dict(os.environ), mock.patch.object(common, "FD", self.fd),
                  mock.patch.object(common, "HOSTF", "/host.json"), mock.patch.object(run, "MAIN", self.tmp.name),
                  mock.patch.object(common, "marked", return_value=""),
                  mock.patch.object(main, "_launch_ok", return_value=True),
                  mock.patch.object(common, "mine", return_value=[("alpha", self.tmp.name)]),
                  mock.patch.object(main, "_pinned", return_value=True)):
            p.start()
            self.addCleanup(p.stop)

        os.environ.pop("CONVEYOR_OPENCODE_PLUGINS", None)
        os.environ.update(HOME=self.tmp.name, XDG_DATA_HOME=self.tmp.name, XDG_CONFIG_HOME=self.tmp.name,
                          CONVEYOR_AGY_HOOKS=self.tmp.name + "/hooks.json")
        # Ensure _local() stays exercised on hosts without claude on PATH.
        which = mock.patch("shutil.which", side_effect=lambda name: f"/bin/{name}" if name == "claude" else None)
        which.start()
        self.addCleanup(which.stop)

    def test_codex_hooks(self):
        """Setup missed interactive OpenCode. Installing both twice must preserve other handlers."""
        oc = Path(self.tmp.name, "opencode")
        folder = Path(self.tmp.name, ".codex")
        os.environ["CODEX_HOME"] = str(folder)
        os.environ.pop("CONVEYOR_CODEX_HOOKS", None)
        with mock.patch.object(main.shutil, "which", return_value=None):
            self.assertEqual(self.setup(...)[0], 0)
            self.assertFalse(folder.exists())
            self.assertFalse(oc.exists())
        oc.mkdir()
        plugins = oc / "custom"
        os.environ["CONVEYOR_OPENCODE_PLUGINS"] = str(plugins)
        folder.mkdir()
        hooks = folder / "custom.json"
        os.environ["CONVEYOR_CODEX_HOOKS"] = str(hooks)
        other = {"hooks": [{"type": "command", "command": "echo ok"}]}
        hooks.write_text(json.dumps({"hooks": {"Stop": [other]}, "keep": True}))
        for _ in range(2):
            self.assertEqual(self.setup(...)[0], 0)
        launcher = Path(self.tmp.name, "conveyor/codex-hook.sh")
        self.assertTrue(os.access(launcher.with_name("opencode-hook.sh"), os.X_OK))
        self.assertEqual((plugins / "conveyor-foreman.js").read_bytes(),
                         (Path(__file__).resolve().parents[4] / "hooks/opencode-foreman.js").read_bytes())
        self.assertTrue(os.access(launcher, os.X_OK))
        config = json.loads(hooks.read_text())
        self.assertTrue(config["keep"])
        for event in ("SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop"):
            entry = {"hooks": [{"type": "command", "command": f"{launcher} {event}", "timeout": 30}]}
            if event == "PreToolUse":
                entry["matcher"] = "^(Bash|Edit|Write|MultiEdit|apply_patch)$"
            self.assertEqual(config["hooks"][event], [other, entry] if event == "Stop" else [entry])
        # Bug caught (#3677 E1): re-running setup must upgrade a legacy ^Bash$ PreToolUse entry in place without duplicates.
        legacy = {"matcher": "^Bash$", "hooks": [{"type": "command", "command": f"{launcher} PreToolUse", "timeout": 30}]}
        hooks.write_text(json.dumps({"hooks": {"PreToolUse": [other, legacy]}, "keep": True}))
        self.assertEqual(self.setup(...)[0], 0)
        upgraded = json.loads(hooks.read_text())["hooks"]["PreToolUse"]
        self.assertEqual(upgraded, [
            other,
            {"matcher": "^(Bash|Edit|Write|MultiEdit|apply_patch)$",
             "hooks": [{"type": "command", "command": f"{launcher} PreToolUse", "timeout": 30}]},
        ])
        for bad in ("[]", "{", '{"hooks":{"Stop":{}}}', '{"hooks":{"Stop":[null]}}'):
            hooks.write_text(bad)
            self.assertIn(str(hooks), self.setup(...)[1])
            self.assertEqual(hooks.read_text(), bad)

    def test_interactive_hooks(self):
        # Setup left interactive Antigravity without hooks. It must also keep other groups and unreadable settings.
        hooks = Path(os.environ["CONVEYOR_AGY_HOOKS"])
        hooks.write_text('{"other-status":{}}')
        self.assertEqual(self.setup(...)[0], 0)
        launcher = Path(self.tmp.name, "conveyor", "agy-hook.sh")
        self.assertTrue(os.access(launcher, os.X_OK))
        config = json.loads(hooks.read_text())
        self.assertEqual(config["other-status"], {})
        payload = json.dumps({"cwd": self.tmp.name, "conversationId": "s1", "invocationNum": 0})
        # Antigravity rejects matcher groups on non-tool events and leaves the session without hooks.
        expected = {}
        for event in ("SessionStart", "PreInvocation", "PreToolUse", "PostToolUse", "Stop"):
            handler = {"type": "command", "timeout": 30, "command": shlex.join([str(launcher), event])}
            expected[event] = [handler] if event in ("SessionStart", "PreInvocation", "Stop") else [
                {"matcher": "*", "hooks": [handler]}]
        self.assertEqual(config["conveyor"], expected)
        for event, entries in config["conveyor"].items():
            handler = entries[0].get("hooks", entries)[0]
            out = subprocess.check_output(handler["command"], shell=True, input=payload, text=True)
            self.assertEqual(json.loads(out), {"Stop": {"decision": ""}, "PreToolUse": {"decision": "allow"}}.get(event, {}))
        self.assertFalse(Path(self.fd, "session").exists())
        hooks.write_text("[]")
        self.assertIn(str(hooks), self.setup(...)[1])
        self.assertEqual(hooks.read_text(), "[]")

    def setup(self, value):
        """(rc, stderr, the env of $FD/settings.json or None, the env of settings.local.json or None) of a setup with
        foreman.subagentModel <value> (... for none)."""
        host = {"foreman": {} if value is ... else {"subagentModel": value}}
        err = io.StringIO()
        with mock.patch.object(common, "_hostjson", return_value=host), mock.patch("sys.stderr", err), \
                mock.patch("sys.stdout", io.TextIOWrapper(io.BytesIO(), encoding="utf-8")):
            rc = main.setup([])
        got = []
        for p in (self.fd + "/settings.json", self.sl):
            with open(p, encoding="utf-8") if os.path.exists(p) else io.StringIO("null") as f:
                d = json.loads(f.read())
            got.append(d["env"] if d else None)
        return rc, err.getvalue(), *got

    def test_default_model(self):
        # Bug it catches: a setup with no setting leaving the subagents on the Foreman's own top model.
        with open(os.path.join(common.CODE, "lib", "control-defaults.json"), encoding="utf-8") as f:
            default = json.load(f)["defaults"]["foremanSubagent"]
        self.assertEqual(default, "claude-sonnet-5-6")
        for v, reply in ((..., (1, "")), (None, (0, json.dumps(
                {"modelSettings": {"builder": {"allowed": {"claude": ["other", default]}}}})))):
            with mock.patch.object(common, "ask", return_value=reply):
                rc, err, fs, ls = self.setup(v)
            self.assertNotIn("is not in force", err)
            self.assertEqual((rc, fs.get("CLAUDE_CODE_SUBAGENT_MODEL"), ls.get("CLAUDE_CODE_SUBAGENT_MODEL")),
                             (0, default, default), f"foreman.subagentModel {v!r}")

    def test_stale_default(self):
        # A removed default used to reach both settings files and fail at launch.
        snapshot = {"modelSettings": {"builder": {"allowed": {"claude": ["first", "second"]}}}}
        with mock.patch.object(common, "ask", return_value=(0, json.dumps(snapshot))):
            rc, err, fs, ls = self.setup(...)
        self.assertIn("is not in force; first is used", err)
        self.assertEqual((rc, fs["CLAUDE_CODE_SUBAGENT_MODEL"], ls["CLAUDE_CODE_SUBAGENT_MODEL"]),
                         (0, "first", "first"))

    def test_custom_model(self):
        # Bug it catches: the host file's model ignored for the default one.
        snapshot = {"modelSettings": {"builder": {"allowed": {"claude": ["other", "claude-haiku-5-5"]}}}}
        with mock.patch.object(common, "ask", return_value=(0, json.dumps(snapshot))):
            rc, _, fs, ls = self.setup("claude-haiku-5-5")
        self.assertEqual((rc, fs["CLAUDE_CODE_SUBAGENT_MODEL"], ls["CLAUDE_CODE_SUBAGENT_MODEL"]),
                         (0, "claude-haiku-5-5", "claude-haiku-5-5"))

    def test_missing_model_inherits_and_warns_only_with_readable_list(self):
        # A stale name reached Claude, but an offline setup must still keep a configured name.
        model = "old-model"
        snapshot = {"modelSettings": {"builder": {"allowed": {"claude": ["other"]}}}}
        key = "CLAUDE_CODE_SUBAGENT_MODEL"
        ctx = main.context

        def records(quiet=False, own_only=False):
            own = [("alpha", self.tmp.name)]
            return own if own_only else [("peer", "/peer"), *own]

        with mock.patch.object(common, "ask", return_value=(0, json.dumps(snapshot))) as ask, \
                mock.patch.object(common, "mine", records), \
                mock.patch.object(common, "_hostjson", return_value={"foreman": {"subagentModel": model}}), \
                mock.patch.object(ctx, "launcher", return_value=""), mock.patch.object(ctx, "context_head", return_value=""), \
                mock.patch.object(ctx, "context_mid", return_value=""):
            rc, _, fs, ls = self.setup(model)
            self.assertEqual(ask.call_args.args[:2], ("alpha", self.tmp.name))
            self.assertEqual(rc, 0)
            self.assertNotIn(key, fs)
            self.assertNotIn(key, ls)
            head, _ = ctx._start_parts(None)
            self.assertEqual(len(head.splitlines()), 1)
            self.assertIn(model, head)
            self.assertIn("Subagents use the Foreman's model", head)

            # A host edit after inherit setup must not blame the project for rejecting a valid model.
            self.assertEqual(self.setup("inherit")[0], 0)
            snapshot["modelSettings"]["builder"]["allowed"]["claude"].append(model)
            ask.return_value = (0, json.dumps(snapshot))
            self.assertNotIn(model, ctx._start_parts(None)[0])

            ask.return_value = (1, "")
            self.assertNotIn(model, ctx._start_parts(None)[0])
            rc, _, fs, ls = self.setup(model)
            self.assertEqual((rc, fs[key], ls[key]), (0, model, model))
            self.assertNotIn(model, ctx._start_parts(None)[0])

    def test_inherit_removes_prior_key(self):
        # Bug it catches: "inherit" leaving an earlier setup's model in settings.local.json, or dropping its other keys.
        os.makedirs(os.path.dirname(self.sl))
        with open(self.sl, "w", encoding="utf-8") as f:
            f.write('{"model": "x", "env": {"CLAUDE_CODE_SUBAGENT_MODEL": "sonnet", "OTHER": "1"}}')
        rc, _, fs, ls = self.setup("inherit")
        self.assertEqual(rc, 0)
        self.assertNotIn("CLAUDE_CODE_SUBAGENT_MODEL", fs)
        self.assertEqual(ls, {"OTHER": "1", "CLAUDE_CODE_PROMPT_CACHE_TTL": "1h"})
        with open(self.sl, encoding="utf-8") as f:
            self.assertEqual(json.loads(f.read())["model"], "x")

    def test_bad_values_fail_setup_with_no_file_changed(self):
        # Bug it catches: a bad value written into the settings, so claude gets a model name it cannot use.
        os.makedirs(os.path.dirname(self.sl))
        before = '{"env": {"CLAUDE_CODE_SUBAGENT_MODEL": "sonnet"}}'
        for v in (True, 3, [], {}, "", "claude sonnet", "a/b"):
            with open(self.sl, "w", encoding="utf-8") as f:
                f.write(before)
            rc, err, fs, _ = self.setup(v)
            self.assertEqual((rc, fs), (1, None), f"foreman.subagentModel {v!r}")
            self.assertIn("foreman.subagentModel in /host.json is " + json.dumps(v, separators=(",", ":")), err)
            with open(self.sl, encoding="utf-8") as f:
                self.assertEqual(f.read(), before, f"foreman.subagentModel {v!r} changed settings.local.json")

    def test_launch_exports_setup_model(self):
        # Bug it catches: a claude started by conveyor.sh foreman without the model setup chose, as when the
        # settings.json env does not reach it; and "inherit" (no key) setting one.
        for env, want in (({"CLAUDE_CODE_SUBAGENT_MODEL": "claude-haiku-5-5"}, "claude-haiku-5-5"), ({}, None)):
            os.environ.pop("CLAUDE_CODE_SUBAGENT_MODEL", None)
            os.makedirs(self.fd, exist_ok=True)
            with open(self.fd + "/settings.json", "w", encoding="utf-8") as f:
                f.write(json.dumps({"env": env}))
            seen = []
            with mock.patch.object(common, "_hostjson", return_value={}), \
                    mock.patch.object(main, "_strict_ok", return_value=True), \
                    mock.patch("os.execvp", side_effect=lambda f, a, s=seen: s.append(os.environ.get(
                        "CLAUDE_CODE_SUBAGENT_MODEL"))):
                main.launch([])
            self.assertEqual(seen, [want], f"settings.json env {env}")


class ClaudeTakeover(unittest.TestCase):
    """End-to-end Claude Code launch and takeover without a pre-existing settings.json (issue 3773)."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.addCleanup(os.chdir, os.getcwd())
        self.repo = os.path.realpath(os.path.join(self.tmp.name, "repo"))
        self.home = os.path.join(self.tmp.name, "home")
        self.fd = os.path.join(self.repo, "conveyor", "state", "foreman")
        self.bindir = os.path.join(self.tmp.name, "bin")
        self.cc = os.path.join(self.home, ".claude")
        self.hostf = os.path.join(self.home, "conveyor", "host.json")
        os.makedirs(os.path.join(self.repo, ".conveyor"), exist_ok=True)
        os.makedirs(self.fd, exist_ok=True)
        os.makedirs(self.bindir, exist_ok=True)
        os.makedirs(os.path.join(self.cc, "sessions"), exist_ok=True)
        os.makedirs(os.path.dirname(self.hostf), exist_ok=True)
        subprocess.run(["git", "init", "-q", self.repo], check=True)
        Path(self.repo, ".conveyor", "project.json").write_text(
            json.dumps({"plugin": {"follow": "releases"}}), encoding="utf-8")
        Path(self.fd, "state.md").write_text("# Foreman: saved state\n", encoding="utf-8")
        Path(self.fd, "session").write_text("old-sid\n", encoding="utf-8")
        # Live session file so start.running("old-sid") treats the external Foreman as active.
        Path(self.cc, "sessions", f"{os.getpid()}.json").write_text(
            json.dumps({"pid": os.getpid(), "sessionId": "old-sid", "startedAt": 1700000000000}), encoding="utf-8")
        self.write_host({"compactAt": 72, "subagentModel": "claude-haiku-5-5"})
        self.seen = os.path.join(self.tmp.name, "claude-seen.json")
        # stub: replaces real claude so execvp invokes foreman.sh start with the launcher's env and argv.
        self.claude = os.path.join(self.bindir, "claude")
        Path(self.claude).write_text(
            "#!/usr/bin/env python3\n"
            "import json, os, subprocess, sys\n"
            "if sys.argv[1:] == ['--help']:\n"
            "    print('  --strict-mcp-config  Only use MCP servers')\n"
            "    sys.exit(0)\n"
            f"with open({self.seen!r}, 'w', encoding='utf-8') as f:\n"
            "    json.dump({'argv': sys.argv[1:], 'env': {k: os.environ.get(k) for k in ("
            "'CONVEYOR_FOREMAN', 'CONVEYOR_FOREMAN_DIR', 'CONVEYOR_FOREMAN_TAKEOVER', "
            "'CLAUDE_AUTOCOMPACT_PCT_OVERRIDE', 'CLAUDE_CODE_SUBAGENT_MODEL')}}, f)\n"
            f"r = subprocess.run(['bash', {os.path.join(common.CODE, 'foreman', 'foreman.sh')!r}, 'start'], "
            "input=json.dumps({'session_id': 'new-sid', 'source': 'startup', 'cwd': os.environ['CONVEYOR_MAIN']}), "
            "text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=False)\n"
            "if r.returncode != 0:\n"
            "    sys.stderr.write(r.stderr)\n"
            "    sys.exit(r.returncode)\n",
            encoding="utf-8",
        )
        os.chmod(self.claude, 0o755)
        env = {
            "HOME": self.home,
            "XDG_CONFIG_HOME": self.home,
            "XDG_DATA_HOME": self.home,
            "XDG_STATE_HOME": self.home,
            "CLAUDE_CONFIG_DIR": self.cc,
            "CONVEYOR_MAIN": self.repo,
            "PATH": self.bindir + os.pathsep + os.environ.get("PATH", ""),
        }
        for p in (
            mock.patch.dict(os.environ, env),
            mock.patch.object(common, "FD", self.fd),
            mock.patch.object(common, "HOSTF", self.hostf),
            mock.patch.object(common, "CONVEYOR_MAIN", self.repo),
            mock.patch.object(common, "NAME", "Foreman"),
            mock.patch.object(common, "MARK", self.fd + "/session"),
            mock.patch.object(common, "PENDING", self.fd + "/pending"),
            mock.patch.object(run, "MAIN", self.repo),
        ):
            p.start()
            self.addCleanup(p.stop)
        os.environ.pop("CONVEYOR_CARD", None)
        os.environ.pop("CONVEYOR_LANE", None)
        os.environ.pop("CLAUDE_AUTOCOMPACT_PCT_OVERRIDE", None)
        os.environ.pop("CLAUDE_CODE_SUBAGENT_MODEL", None)
        os.chdir(self.repo)

    def write_host(self, foreman):
        Path(self.hostf).write_text(json.dumps({
            "records": [{"repo": "alpha", "main": self.repo}],
            "foreman": foreman,
        }), encoding="utf-8")

    def test_takeover_writes_settings_and_transfers_claim(self):
        # Bug caught (#3773): launching Claude Code with CONVEYOR_FOREMAN_TAKEOVER=1 failed when settings.json was
        # missing instead of auto-writing settings.json from host.json and transferring the active claim.
        os.environ["CONVEYOR_FOREMAN_TAKEOVER"] = "1"
        err = io.StringIO()
        exec_calls = []

        def fake_execvp(file, argv):
            exec_calls.append((file, argv))
            r = subprocess.run([self.claude, *argv[1:]], check=False)
            if r.returncode != 0:
                raise AssertionError(f"stub claude failed with {r.returncode}")

        with mock.patch("os.execvp", side_effect=fake_execvp), mock.patch("sys.stderr", err), \
                mock.patch("sys.stdout", io.TextIOWrapper(io.BytesIO(), encoding="utf-8")):
            rc = main.launch(["--cli", "claude"])
        self.assertEqual((rc, err.getvalue()), (None, ""))
        self.assertEqual(len(exec_calls), 1)
        settings_path = self.fd + "/settings.json"
        self.assertTrue(os.path.isfile(settings_path))
        settings = json.loads(Path(settings_path).read_text(encoding="utf-8"))["env"]
        self.assertEqual(settings["CONVEYOR_FOREMAN"], "1")
        self.assertEqual(settings["CONVEYOR_FOREMAN_DIR"], self.fd)
        self.assertEqual(settings["CLAUDE_CODE_PROMPT_CACHE_TTL"], "1h")
        self.assertEqual(settings["CLAUDE_AUTOCOMPACT_PCT_OVERRIDE"], "72")
        self.assertEqual(settings["CLAUDE_CODE_SUBAGENT_MODEL"], "claude-haiku-5-5")
        self.assertFalse(os.path.exists(os.path.join(self.repo, ".claude", "settings.local.json")))
        seen = json.loads(Path(self.seen).read_text(encoding="utf-8"))
        self.assertEqual(seen["argv"][:2], ["--settings", settings_path])
        self.assertEqual(seen["env"]["CONVEYOR_FOREMAN_TAKEOVER"], "1")
        self.assertEqual(seen["env"]["CLAUDE_AUTOCOMPACT_PCT_OVERRIDE"], "72")
        self.assertEqual(seen["env"]["CLAUDE_CODE_SUBAGENT_MODEL"], "claude-haiku-5-5")
        self.assertEqual(common.marked(), "new-sid")
        self.assertTrue(any(line.split()[:1] == ["old-sid"]
                            for line in Path(self.fd, "former").read_text(encoding="utf-8").splitlines()))

    def test_missing_settings_refuses_invalid_host_values(self):
        # Bug caught (#3773): auto-writing settings.json on launch must still fail cleanly before creating files when
        # foreman.compactAt or foreman.subagentModel is invalid.
        for key, bad in (("compactAt", 150), ("subagentModel", "bad model")):
            self.write_host({key: bad})
            err = io.StringIO()
            with mock.patch("os.execvp") as execvp, mock.patch("sys.stderr", err), \
                    mock.patch("sys.stdout", io.TextIOWrapper(io.BytesIO(), encoding="utf-8")):
                rc = main.launch(["--cli", "claude"])
            self.assertEqual(rc, 1, key)
            self.assertIn(f"foreman.{key}", err.getvalue())
            self.assertFalse(os.path.exists(self.fd + "/settings.json"), key)
            self.assertFalse(os.path.exists(self.fd + "/launch"), key)
            execvp.assert_not_called()

    def test_setup_unpinned_error_names_releases_and_main(self):
        # Bug caught (#3773): setup() printed "follows no release or main" instead of naming plugin.commit and
        # plugin.follow ("releases" or "main").
        err = io.StringIO()
        with mock.patch.object(common, "mine", return_value=[("alpha", self.repo)]), \
                mock.patch.object(main, "_pinned", return_value=False), \
                mock.patch("sys.stderr", err):
            rc = main.setup([])
        self.assertEqual(rc, 1)
        self.assertIn('"releases"', err.getvalue())
        self.assertIn('"main"', err.getvalue())
        self.assertIn("plugin.commit", err.getvalue())
        self.assertIn("plugin.follow", err.getvalue())


if __name__ == "__main__":
    unittest.main()

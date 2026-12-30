# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/main.py: ask planissues --mockup (AskPlanMockup, issue 2771), ask timeout messages (AskTimeout),
ask release-run skip (AskReleaseSkip), and ask land-branch (AskLandBranch, issue 4542), split from test_main.py to keep
it under the 1000-line size limit."""
# unit: conveyor/pylib/foreman/main.py
import io
import json
import os
import subprocess
import tempfile
import unittest
from unittest import mock

from pylib.foreman import common, main

PROC = os.path.join(common.FHERE, "procedures.md")
LIB_SH = os.path.join(common.FHERE, "lib.sh")


class AskPlanMockup(unittest.TestCase):
    """foreman.sh ask <project> planissues <plan> --mockup <file> (issue 2771): the mockup is a file of the Foreman's
    machine, so the ask sends it on stdin (ASK_IN) and the command reads `-`, as `ask <project> mockup` does. Bug it
    catches: the path was passed on to a project run over ssh, where the file is not, and the filing was refused."""

    def ask(self, *rest):
        calls, err = [], io.StringIO()
        with mock.patch.object(common, "mine", return_value=[("alpha", "/main")]), \
                mock.patch.object(main.common_filing, "ask", side_effect=lambda *a, **k: calls.append((a, k)) or (0, "")), \
                mock.patch("sys.stderr", err):
            rc = main.ask_cmd(["alpha", *rest])
        return rc, calls, err.getvalue()

    def test_local_mockup_goes_on_stdin(self):
        rc, calls, _ = self.ask("planissues", "plan.md", "--mockup", PROC, "One", "body")
        self.assertEqual((rc, calls), (0, [(("alpha", "/main", "planissues", "plan.md", "--mockup", "-", "One", "body"),
                                            {"envs": {"ASK_IN": PROC}})]), "ask planissues --mockup <a local file>")

    def test_missing_mockup_files_nothing(self):
        # Bug it catches: a mockup path the Foreman's machine cannot read was sent on, so the refusal came from the
        # build machine with no word of whose machine lacks it.
        gone = PROC + ".none.html"  # beside procedures.md in the plugin, never there
        rc, calls, err = self.ask("planissues", "plan.md", "--mockup", gone, "One", "body")
        self.assertEqual((rc, calls), (1, []), f"ask planissues --mockup {gone}")
        self.assertIn(f"the mockup {gone} is not a file that can be read: nothing filed", err)


class AskTimeout(unittest.TestCase):
    def test_retry_stopped_at_limit_was_silent(self):
        err = io.StringIO()
        with mock.patch.object(common, "mine", return_value=[("alpha", "/main")]), \
                mock.patch.object(common, "host_ssh", return_value=""), \
                mock.patch.object(common, "ask_line", return_value="exec sleep 30"), \
                mock.patch.dict(os.environ, {"ASK_LIMIT": "0.1", "CONVEYOR_FOREMAN_ASK": ""}), \
                mock.patch("sys.stderr", err):
            rc = main.ask_cmd(["alpha", "retry", "7", "--usd", "88"])
        self.assertEqual(rc, 124)
        self.assertIn("retry was stopped at its 0.1-second limit", err.getvalue())

    def test_remote_timeout_says_command_can_still_run(self):
        # Bug caught (issue 4542): over ssh, timeout ends only the local ssh process, yet the message said the command
        # was stopped, risking a second run or false failure report.
        for code in (124, 137):
            err = io.StringIO()
            with self.subTest(rc=code), \
                    mock.patch.object(common, "mine", return_value=[("alpha", "/main")]), \
                    mock.patch.object(common, "host_ssh", return_value="build@host.example.com"), \
                    mock.patch.object(common, "askrun", return_value=(code, "")) as run, \
                    mock.patch.dict(os.environ, {"ASK_LIMIT": "45", "CONVEYOR_FOREMAN_ASK": ""}), \
                    mock.patch("sys.stderr", err):
                rc = main.ask_cmd(["alpha", "retry", "7"])
            self.assertEqual(rc, code)
            self.assertEqual(run.call_args.kwargs["host"], "build@host.example.com")
            msg = err.getvalue()
            self.assertNotIn("was stopped at its", msg)
            self.assertIn("local ssh call for retry ended at its 45-second limit", msg)
            self.assertIn("can still be running on build@host.example.com", msg)
            self.assertIn("foreman.sh ask alpha health", msg)
            self.assertIn("ssh build@host.example.com", msg)

    def test_bash_lib_remote_timeout_and_land_branch(self):
        # Bug caught (issue 4542): conveyor/foreman/lib.sh ask said a timed-out remote command was stopped and applied
        # ASK_LIMIT to land-branch.
        with tempfile.TemporaryDirectory() as tmp:
            cfg = os.path.join(tmp, "cfg", "conveyor")
            bin_dir = os.path.join(tmp, "bin")
            os.makedirs(cfg)
            os.makedirs(bin_dir)
            with open(os.path.join(cfg, "host.json"), "w", encoding="utf-8") as f:
                json.dump({"ssh": "build@host.example.com", "stateDir": os.path.join(tmp, "state")}, f)
            ssh = os.path.join(bin_dir, "ssh")
            with open(ssh, "w", encoding="utf-8") as f:
                f.write('#!/usr/bin/env bash\nprintf "%s\\n" "$*"\nexit "${FAKE_SSH_RC:-0}"\n')
            os.chmod(ssh, 0o755)
            # Fail loudly if land-branch is wrapped in timeout.
            timeout_bin = os.path.join(bin_dir, "timeout")
            with open(timeout_bin, "w", encoding="utf-8") as f:
                f.write('#!/usr/bin/env bash\nif [[ "$*" == *"land-branch"* ]]; then echo "TIMEOUT_USED" >&2; exit 99; fi\nshift 3\nexec "$@"\n')
            os.chmod(timeout_bin, 0o755)
            base_env = {**os.environ, "XDG_CONFIG_HOME": os.path.join(tmp, "cfg"),
                        "CONVEYOR_FOREMAN_DIR": os.path.join(tmp, "fd"),
                        "CONVEYOR_MAIN": tmp, "ASK_LIMIT": "45", "CONVEYOR_FOREMAN_ASK": "",
                        "PATH": bin_dir + ":" + os.environ.get("PATH", "")}

            r_to = subprocess.run(["bash", "-c", '. "$1" && ask alpha /main retry 7', "_", LIB_SH],
                                  capture_output=True, text=True, env={**base_env, "FAKE_SSH_RC": "124"}, check=False)
            self.assertEqual(r_to.returncode, 124)
            self.assertNotIn("was stopped at its", r_to.stderr)
            self.assertIn("local ssh call for retry 7 ended at its 45-second limit", r_to.stderr)
            self.assertIn("can still be running on build@host.example.com", r_to.stderr)
            self.assertIn("foreman.sh ask alpha health", r_to.stderr)
            self.assertIn("ssh build@host.example.com", r_to.stderr)

            r_lb = subprocess.run(["bash", "-c", '. "$1" && ask alpha /main land-branch topic', "_", LIB_SH],
                                  capture_output=True, text=True, env=base_env, check=False)
            self.assertEqual(r_lb.returncode, 0, r_lb.stderr)
            self.assertNotIn("TIMEOUT_USED", r_lb.stderr)
            self.assertIn("land-branch topic", r_lb.stdout)


class AskLandBranch(unittest.TestCase):
    """foreman.sh ask <project> land-branch <branch> (issue 4542): land-branch waits for the landing to finish, so
    ask_cmd runs it with no ask time limit rather than the 45-second default."""

    def test_land_branch_has_no_ask_limit(self):
        # Bug caught (issue 4542): ask_cmd routed land-branch through common_filing.ask with default ASK_LIMIT 45,
        # ending the caller's ssh call while land-branch kept running on the host.
        seen = []

        def fake_limited(argv, limit=None, merge=False, env=None, err=None, infile=None, inherit=False):
            seen.append((argv, limit, err, inherit))
            return 0, ""

        with mock.patch.object(common, "mine", return_value=[("alpha", "/main")]), \
                mock.patch.object(common, "host_ssh", return_value="build@host.example.com"), \
                mock.patch.object(common, "_limited", side_effect=fake_limited), \
                mock.patch.dict(os.environ, {"ASK_LIMIT": "45", "CONVEYOR_FOREMAN_ASK": ""}):
            rc = main.ask_cmd(["alpha", "land-branch", "topic", "--lint-policy", "yes"])
        self.assertEqual(rc, 0)
        self.assertEqual(len(seen), 1)
        argv, limit, err, inherit = seen[0]
        self.assertIsNone(limit, f"land-branch got ask limit {limit!r}")
        self.assertIs(err, common.INHERIT)
        self.assertTrue(inherit)
        self.assertIn("land-branch topic --lint-policy yes", argv[-1])


class AskReleaseSkip(unittest.TestCase):
    """foreman.sh ask <project> release-run skip ... (self-heals he52cc4a0b527): release-run skip waits until the
    detached release finishes, so ask_cmd must run it with no ask time limit rather than the 45-second default."""

    def test_release_skip_has_no_ask_limit(self):
        # Bug it catches (E1): ask_cmd routed `release-run skip` through common_filing.ask with default ASK_LIMIT 45,
        # stopping a slow release at 45 s (exit 124) instead of waiting for the tag address or refusal.
        seen = []

        def fake_limited(argv, limit=None, merge=False, env=None, err=None, infile=None, inherit=False):
            seen.append((argv, limit, err, inherit))
            return 0, ""

        with mock.patch.object(common, "mine", return_value=[("alpha", "/main")]), \
                mock.patch.object(common, "host_ssh", return_value=""), \
                mock.patch.object(common, "_limited", side_effect=fake_limited), \
                mock.patch.dict(os.environ, {}, clear=False):
            os.environ.pop("ASK_LIMIT", None)
            os.environ.pop("CONVEYOR_FOREMAN_ASK", None)
            rc = main.ask_cmd(["alpha", "release-run", "skip", "1.2.3", "--by", "owner"])
            self.assertEqual(rc, 0)
            self.assertEqual(len(seen), 1)
            argv, limit, err, inherit = seen[0]
            self.assertIsNone(limit, f"release-run skip got ask limit {limit!r}")
            self.assertIs(err, common.INHERIT)
            self.assertTrue(inherit)
            self.assertIn("release-run skip 1.2.3 --by owner", argv[-1])

            # An ASK_LIMIT in the environment still does not cut off release-run skip.
            seen.clear()
            os.environ["ASK_LIMIT"] = "45"
            rc = main.ask_cmd(["alpha", "release-run", "skip", "1.2.3", "--by", "owner"])
            self.assertEqual((rc, seen[0][1]), (0, None))

            # Another non-filing ask still keeps the default 45-second limit.
            seen.clear()
            os.environ.pop("ASK_LIMIT", None)
            rc = main.ask_cmd(["alpha", "health"])
            self.assertEqual((rc, seen[0][1]), (0, 45))


if __name__ == "__main__":
    unittest.main()

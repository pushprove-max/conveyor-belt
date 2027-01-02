# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/main.py: ask planissues --mockup (AskPlanMockup, issue 2771), ask timeout messages (AskTimeout),
ask release-run skip (AskReleaseSkip), and ask land-branch (AskLandBranch, issue 4542), split from test_main.py to keep
it under the 1000-line size limit."""
# unit: conveyor/pylib/foreman/main.py
import hashlib
import io
import json
import os
import subprocess
import tempfile
import unittest
from unittest import mock

from pylib.foreman import actions, common, common_filing, filing_plan, main
from pylib.tests.foreman.filing_data_fixture import ssh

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


class AskPlanOverSsh(unittest.TestCase):
    """foreman.sh ask <project> planissues <local plan> ... over ssh (issue 4982): copy the plan from the Foreman's
    machine to a new temp dir on the record's machine under the same basename so `Plan: <name> <sha>` matches, and
    remove the temp dir after the run. Bug caught: the local path was passed on unchanged, so planissues failed on the
    record's machine."""

    BODY = (
        "Benefit: remote plan filing works.\n"
        "## Cause\nThe path was local.\n"
        "## What to build\n- Build the thing\n"
        "## Design\nCopy the plan to a temp folder on the host under its base name.\n"
        "## Done when\n- Issues are filed with the local plan name and checksum."
    )

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = self.tmp.name
        self.plan = os.path.join(self.root, "approved-plan.md")
        self.plan_bytes = b"# Plan\n- Build the thing\n"
        with open(self.plan, "wb") as f:
            f.write(self.plan_bytes)
        self.plan_sha = hashlib.sha256(self.plan_bytes).hexdigest()[:12]
        self.mockup = os.path.join(self.root, "view.html")
        self.mockup_bytes = b"<!doctype html><html><body><p>ok</p></body></html>\n"
        with open(self.mockup, "wb") as f:
            f.write(self.mockup_bytes)

        self.main_dir = os.path.join(self.root, "repo")
        os.makedirs(os.path.join(self.main_dir, ".conveyor"))
        os.symlink(common.CODE, os.path.join(self.main_dir, "conveyor"))
        with open(os.path.join(self.main_dir, ".conveyor", "project.json"), "w", encoding="utf-8") as f:
            json.dump({
                "remote": "origin",
                "defaultBranch": "main",
                "owner": {"name": "Owner"},
                "owners": [],
                "labels": {
                    "built": "awaiting-deploy",
                    "followup": "followup",
                    "type": "bug",
                    "areaPrefix": "area:",
                    "nonProductAreas": [],
                    "priorities": ["p2"],
                },
                "productPaths": ["conveyor/"],
                "test": {"command": "true", "full": "true"},
                "linkFromMain": [],
                "push": {"env": {}},
                "models": {},
            }, f)
        subprocess.run(["git", "init", "-q", "-b", "main", self.main_dir], check=True)
        subprocess.run(["git", "-C", self.main_dir, "remote", "add", "origin",
                        "https://github.com/example/alpha.git"], check=True)
        self.gh_body = os.path.join(self.root, "gh-body.md")
        self.ssh_log = os.path.join(self.root, "ssh.log")
        self.state_dir = os.path.join(self.root, "state")
        os.makedirs(self.state_dir)

        bin_dir = os.path.join(self.root, "bin")
        os.makedirs(bin_dir)
        # stub: capture the filed issue body and return an issue link so the real planissues runs without GitHub.
        gh_path = os.path.join(bin_dir, "gh")
        with open(gh_path, "w", encoding="utf-8") as f:
            f.write(
                "#!/usr/bin/env bash\n"
                "set -euo pipefail\n"
                'if [ "${1:-}" = repo ] && [ "${2:-}" = view ]; then echo PRIVATE; exit 0; fi\n'
                'if [ "${1:-}" = issue ] && [ "${2:-}" = create ]; then\n'
                '  while [ $# -gt 0 ]; do\n'
                '    if [ "$1" = --body ]; then printf "%s" "$2" > "$GH_BODY"; shift 2; else shift; fi\n'
                '  done\n'
                '  echo "https://github.com/example/alpha/issues/42"\n'
                '  exit 0\n'
                'fi\n'
                'if [ "${1:-}" = issue ] && [ "${2:-}" = edit ]; then exit 0; fi\n'
                'if [ "${1:-}" = auth ] && [ "${2:-}" = token ]; then echo "stub-token"; exit 0; fi\n'
                'exit 0\n'
            )
        os.chmod(gh_path, 0o755)

        ssh_dir = ssh(
            self,
            'if [ "${FAKE_UPLOAD_FAIL:-0}" = 1 ]; then echo "upload failed" >&2; exit 255; fi\n'
            'if [ "${FAKE_UPLOAD_BAD_DIR:-0}" = 1 ]; then printf "not-a-dir\\n"; exit 0; fi\n'
            'cmd=${!#}\n'
            'printf "%s\\n" "$cmd" >> "$SSH_LOG"\n'
            'exec bash -c "$cmd"',
        )
        self.env = {
            "PATH": ssh_dir + ":" + bin_dir + ":" + os.environ.get("PATH", ""),
            "TMPDIR": self.root,
            "XDG_CONFIG_HOME": os.path.join(self.root, "xdg-cfg"),
            "XDG_DATA_HOME": os.path.join(self.root, "xdg-data"),
            "CONVEYOR_STATE_DIR": self.state_dir,
            "GH_BODY": self.gh_body,
            "SSH_LOG": self.ssh_log,
            "ASK_LIMIT": "45",
            "CONVEYOR_FOREMAN_ASK": "",
        }

    def run_ask(self, *rest, extra_env=None, mockup_left=None):
        out, err = io.StringIO(), io.StringIO()
        env = {**self.env, **(extra_env or {})}
        with mock.patch.object(common, "mine", return_value=[("alpha", self.main_dir)]), \
                mock.patch.object(common, "host_ssh", return_value="build@host.example.com"), \
                mock.patch.object(common, "filed_put"), \
                mock.patch.object(common_filing.plugin_issue, "refusal", return_value=("", "")), \
                mock.patch.object(filing_plan, "mockup_left", side_effect=mockup_left or (lambda _a: "")), \
                mock.patch.dict(os.environ, env), \
                mock.patch("sys.stdout", out), \
                mock.patch("sys.stderr", err):
            rc = main.ask_cmd(["alpha", *rest])
        return rc, out.getvalue(), err.getvalue()

    def _remote_plan_from_output(self, out):
        line = next(x for x in out.splitlines() if x.startswith("Plan filed: "))
        _, rest = line.split("Plan filed: ", 1)
        remote_plan, sha = rest.rsplit(" ", 1)
        return remote_plan, sha

    def test_copies_plan_with_basename_mockup_and_cleans_up(self):
        seen_paths = []
        rc, out, err = self.run_ask(
            "planissues", self.plan, "--mockup", self.mockup, "One", self.BODY,
            mockup_left=lambda a: (seen_paths.append(a[1]), "")[1],
        )
        self.assertEqual(rc, 0, f"stdout={out}\nstderr={err}")
        self.assertEqual(seen_paths, [self.plan])
        with open(self.gh_body, encoding="utf-8") as f:
            filed_body = f.read()
        self.assertTrue(filed_body.endswith(f"\nPlan: approved-plan.md {self.plan_sha}"), filed_body)
        remote_plan, sha = self._remote_plan_from_output(out)
        self.assertEqual(sha, self.plan_sha)
        self.assertEqual(os.path.basename(remote_plan), "approved-plan.md")
        self.assertFalse(os.path.exists(os.path.dirname(remote_plan)), "remote temp folder should be removed")

    def test_mockup_left_sees_local_plan_and_failure_cleans_up(self):
        seen = []
        bad_body = self.BODY.replace("Build the thing", "Different item")
        rc, out, err = self.run_ask(
            "planissues", self.plan, "One", bad_body,
            mockup_left=lambda a: (seen.append(a[1]), "")[1],
        )
        self.assertEqual(rc, 1, f"stdout={out}\nstderr={err}")
        self.assertEqual(seen, [self.plan])
        self.assertFalse(os.path.exists(self.gh_body), "planissues should refuse a body missing a plan item")
        with open(self.ssh_log, encoding="utf-8") as f:
            ssh_cmds = f.read()
        self.assertIn("rm -rf -- ", ssh_cmds, "remote temp folder should be removed on failure")
        rm_dir = ssh_cmds.splitlines()[-1].split("rm -rf -- ", 1)[1].strip("'")
        self.assertFalse(os.path.exists(rm_dir), "remote temp folder should be removed on failure")

    def test_unreadable_local_plan_exits_nonzero_and_skips_ssh(self):
        missing = os.path.join(self.root, "missing-plan.md")
        rc, _, err = self.run_ask("planissues", missing, "One", self.BODY)
        self.assertNotEqual(rc, 0)
        self.assertIn(missing, err)
        self.assertIn("nothing filed", err)
        self.assertFalse(os.path.exists(self.ssh_log), "ssh should not run for an unreadable local plan")

    def test_upload_failure_and_bad_temp_dir_file_nothing(self):
        for flag, expected_rc in (("FAKE_UPLOAD_FAIL", 255), ("FAKE_UPLOAD_BAD_DIR", 1)):
            with self.subTest(flag=flag):
                rc, out, err = self.run_ask("planissues", self.plan, "One", self.BODY, extra_env={flag: "1"})
                self.assertEqual(rc, expected_rc)
                self.assertEqual(out, "")
                self.assertIn(self.plan, err)
                self.assertIn("build@host.example.com", err)
                self.assertIn("nothing filed", err)
                self.assertFalse(os.path.exists(self.gh_body), "planissues should not run when upload fails")
                self.assertFalse(os.path.exists(self.ssh_log), "rm -rf should not run on an invalid temp dir")

    def test_upload_uses_filing_timeout_when_ask_limit_is_zero(self):
        limits = []
        real_askrun = common.askrun

        def spy(cmd, limit=45, *args, **kwargs):
            limits.append((cmd, limit))
            return real_askrun(cmd, limit, *args, **kwargs)

        with mock.patch.object(common, "askrun", side_effect=spy):
            rc, out, err = self.run_ask(
                "planissues", self.plan, "One", self.BODY,
                extra_env={"ASK_LIMIT": "0"},
            )
        self.assertEqual(rc, 0, f"stdout={out}\nstderr={err}")
        self.assertEqual(len(limits), 3, limits)
        upload_lim, run_lim, rm_lim = (lim for _, lim in limits)
        self.assertEqual(upload_lim, run_lim, "plan upload should get the same timeout as the filing command")
        self.assertEqual(upload_lim, 120)
        self.assertEqual(rm_lim, common_filing.GHWAIT)

    def test_terminal_actions_copy_plan_over_ssh_and_verify_remote_path(self):
        class FakeHistory:
            def __init__(self):
                self.sent = {}
                self.rows = []

            def _put(self, kind, data):
                self.rows.append((kind, data))
                return {"seq": len(self.rows)}

        history = FakeHistory()
        proposal = {"main": self.main_dir, "host": "build@host.example.com", "files": self.plan_sha}
        act = {"project": "alpha", "verb": "planissues", "args": [self.plan, "One", self.BODY], "rulingId": "r1"}
        argv = ["planissues", self.plan, "One", self.BODY]
        with mock.patch.object(common, "filed_put"), \
                mock.patch.object(common, "host_ssh", return_value="build@host.example.com"), \
                mock.patch.object(common_filing.plugin_issue, "refusal", return_value=("", "")), \
                mock.patch.dict(os.environ, self.env):
            page = actions._execute(history, act, proposal, argv, None, "k", {"seq": 1})
        self.assertTrue(page.startswith("Exit 0\n"), page)
        with open(self.gh_body, encoding="utf-8") as f:
            filed_body = f.read()
        self.assertTrue(filed_body.endswith(f"\nPlan: approved-plan.md {self.plan_sha}"), filed_body)
        remote_plan, sha = self._remote_plan_from_output(page)
        self.assertEqual(sha, self.plan_sha)
        self.assertEqual(os.path.basename(remote_plan), "approved-plan.md")
        self.assertFalse(os.path.exists(os.path.dirname(remote_plan)), "remote temp folder should be removed")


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

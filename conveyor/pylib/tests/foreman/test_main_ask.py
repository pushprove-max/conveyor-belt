# SPDX-License-Identifier: Apache-2.0
"""pylib/foreman/main.py: ask planissues --mockup (AskPlanMockup, issue 2771), ask timeout messages (AskTimeout),
ask release-run skip (AskReleaseSkip), and ask land-branch (AskLandBranch, issue 4542), split from test_main.py to keep
it under the 1000-line size limit."""
# unit: conveyor/pylib/foreman/main.py
import glob
import hashlib
import io
import json
import os
import shutil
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
            'cmd=${!#}\n'
            'if [ "${FAKE_DROP_AFTER_WRITE:-0}" = 1 ]; then\n'
            '  if [ -e "$SSH_LOG.dropped" ]; then echo "ssh outage" >&2; exit 255; fi\n'
            '  : > "$SSH_LOG.dropped"\n'
            '  printf "%s\\0" "$cmd" >> "$SSH_LOG"\n'
            '  bash -c "$cmd" >/dev/null\n'
            '  exit 255\n'
            'fi\n'
            'printf "%s\\0" "$cmd" >> "$SSH_LOG"\n'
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
            ssh_cmds = [c for c in f.read().split("\0") if c]
        self.assertEqual(len(ssh_cmds), 1, ssh_cmds)
        self.assertEqual(glob.glob(os.path.join(self.root, "conveyor-plan.*")), [], "remote temp dir leaked")

    def test_unreadable_local_plan_exits_nonzero_and_skips_ssh(self):
        missing = os.path.join(self.root, "missing-plan.md")
        rc, _, err = self.run_ask("planissues", missing, "One", self.BODY)
        self.assertNotEqual(rc, 0)
        self.assertIn(missing, err)
        self.assertIn("nothing filed", err)
        self.assertFalse(os.path.exists(self.ssh_log), "ssh should not run for an unreadable local plan")

    def test_upload_failure_files_nothing_and_leaves_no_temp_dir(self):
        rc, out, err = self.run_ask("planissues", self.plan, "One", self.BODY, extra_env={"FAKE_UPLOAD_FAIL": "1"})
        self.assertEqual(rc, 255)
        self.assertEqual(out, "")
        self.assertIn("lost its connection", err)
        self.assertFalse(os.path.exists(self.gh_body), "planissues should not run when upload fails")
        self.assertFalse(os.path.exists(self.ssh_log))
        self.assertEqual(glob.glob(os.path.join(self.root, "conveyor-plan.*")), [], "remote temp dir leaked")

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
        self.assertEqual(len(limits), 1, limits)
        self.assertEqual(limits[0][1], 120)

    def _fake_history(self, reads=()):
        class FakeHistory:
            mark = "s1"

            def __init__(self):
                self.sent = {}
                self.rows = []
                self.active = []

            def evidence(self):
                return list(reads)

            def _put(self, kind, data):
                self.rows.append((kind, data))
                row = {"seq": len(self.rows), "kind": kind, "data": data}
                self.active.append(row)
                return row

        return FakeHistory()

    def _dispatch_approved(self, history, act, host, mutate_before_exec=None):
        def mutate_guard(_main, _host, _cmd):
            if mutate_before_exec is not None:
                mutate_before_exec()

        with mock.patch.object(common, "filed_put"), \
                mock.patch.object(common, "host_ssh", return_value=host), \
                mock.patch.object(common_filing.plugin_issue, "refusal", return_value=("", "")), \
                mock.patch.object(actions, "guard", side_effect=mutate_guard), \
                mock.patch.object(actions, "approved", return_value=True), \
                mock.patch.object(actions.common_claim, "launcher_path", return_value="/bin/foreman"), \
                mock.patch.object(actions.proc, "check_push"), \
                mock.patch.dict(os.environ, self.env), \
                mock.patch("pylib.foreman.main.member", return_value=self.main_dir):
            return actions.dispatch(history, act)

    def test_terminal_actions_copy_plan_over_ssh_and_verify_remote_path(self):
        history = self._fake_history()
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

    def test_terminal_plan_change_after_approval_files_approved_bytes_or_refuses(self):
        # Bug caught (F2, E3, E5): dispatch() must pass the captured plan snapshot so changing prose with the same
        # bullets after approval still uploads/files the approved bytes, and local filing prints the checkout path.
        changed_bytes = b"# Plan\nChanged prose.\n- Build the thing\n"
        reads = [({"kind": "read"}, {"root": "alpha", "path": self.plan, "size": len(self.plan_bytes), "utc": 1})]
        act = {"project": "alpha", "verb": "planissues", "args": [self.plan, "One", self.BODY], "rulingId": "r1"}

        def overwrite():
            with open(self.plan, "wb") as f:
                f.write(changed_bytes)

        # Through actions.dispatch() over SSH: file changes after _prepare() captures it.
        with mock.patch.object(common, "local_checkout", return_value=os.path.dirname(self.plan)):
            page = self._dispatch_approved(self._fake_history(reads), act, "build@host.example.com", overwrite)
        self.assertTrue(page.startswith("Exit 0\n"), page)
        with open(self.gh_body, encoding="utf-8") as f:
            self.assertTrue(f.read().endswith(f"\nPlan: approved-plan.md {self.plan_sha}"))
        _, sha = self._remote_plan_from_output(page)
        self.assertEqual(sha, self.plan_sha)
        self.assertEqual(glob.glob(os.path.join(self.root, "conveyor-plan.*")), [], "remote temp dir leaked")

        # Without plan_body, checksum mismatch must refuse before SSH upload or filing.
        os.unlink(self.gh_body)
        os.unlink(self.ssh_log)
        proposal = {"main": self.main_dir, "host": "build@host.example.com", "files": self.plan_sha}
        argv = ["planissues", self.plan, "One", self.BODY]
        with mock.patch.object(common, "filed_put"), \
                mock.patch.object(common, "host_ssh", return_value="build@host.example.com"), \
                mock.patch.object(common_filing.plugin_issue, "refusal", return_value=("", "")), \
                mock.patch.dict(os.environ, self.env):
            refused = actions._execute(self._fake_history(), act, proposal, list(argv), None, "k1", {"seq": 1})
        self.assertTrue(refused.startswith("Exit 2\n"), refused)
        self.assertIn("changed after approval", refused)
        self.assertFalse(os.path.exists(self.ssh_log))
        self.assertFalse(os.path.exists(self.gh_body))

        # Local (non-SSH) filing through actions.dispatch(): files approved bytes and prints the checkout path (E5).
        local_checkout_plan = os.path.join(self.main_dir, "approved-plan.md")
        with open(local_checkout_plan, "wb") as f:
            f.write(self.plan_bytes)
        local_reads = [({"kind": "read"}, {"root": "alpha", "path": local_checkout_plan,
                                          "size": len(self.plan_bytes), "utc": 1})]
        local_act = {"project": "alpha", "verb": "planissues",
                     "args": [local_checkout_plan, "One", self.BODY], "rulingId": "r1"}

        def overwrite_local():
            with open(local_checkout_plan, "wb") as f:
                f.write(changed_bytes)

        local_page = self._dispatch_approved(self._fake_history(local_reads), local_act, "", overwrite_local)
        self.assertTrue(local_page.startswith("Exit 0\n"), local_page)
        with open(self.gh_body, encoding="utf-8") as f:
            self.assertTrue(f.read().endswith(f"\nPlan: approved-plan.md {self.plan_sha}"))
        local_plan, local_sha = self._remote_plan_from_output(local_page)
        self.assertEqual(local_sha, self.plan_sha)
        self.assertEqual(local_plan, os.path.realpath(local_checkout_plan))
        self.assertTrue(os.path.exists(local_plan))
        self.assertEqual(glob.glob(os.path.join(self.root, "conveyor-plan.*")), [], "local temp dir leaked")

    def test_oversized_plan_refused_before_ssh(self):
        # Bug caught (F3): _plan_push() streamed oversized plans over SSH before parts.sh enforced the 1 MiB limit.
        big = os.path.join(self.root, "big-plan.md")
        with open(big, "wb") as f:
            f.write(b"# Plan\n- Build the thing\n" + b"x" * (2 * 1024 * 1024))
        rc, out, err = self.run_ask("planissues", big, "One", self.BODY)
        self.assertEqual(rc, 2)
        self.assertEqual(out, "")
        self.assertIn("1 MiB", err)
        self.assertIn("nothing filed", err)
        self.assertFalse(os.path.exists(self.ssh_log), "ssh should not run for an oversized plan")
        self.assertFalse(os.path.exists(self.gh_body))

    def test_broken_ssh_after_write_cleans_remote_temp_dir(self):
        # Bug caught (F4, E2): SSH exit 255 during a permanent outage after writing the plan leaked conveyor-plan.*.
        # One remote shell call runs upload, filing, and EXIT/HUP/INT/TERM cleanup so no second SSH call is needed.
        rc, out, err = self.run_ask(
            "planissues", self.plan, "One", self.BODY,
            extra_env={"FAKE_DROP_AFTER_WRITE": "1"},
        )
        self.assertEqual(rc, 255)
        self.assertEqual(out, "")
        self.assertIn("lost its connection", err)
        self.assertEqual(glob.glob(os.path.join(self.root, "conveyor-plan.*")), [], "remote temp dir leaked")
        with open(self.ssh_log, encoding="utf-8") as f:
            cmds = [c for c in f.read().split("\0") if c]
        self.assertEqual(len(cmds), 1, cmds)

    def test_remote_plan_upload_prefers_homebrew_python3_over_failing_shim(self):
        # Bug caught (E6): engine_at() appends Homebrew after /usr/bin, so a failing Xcode python3 shim ran first.
        real_python = shutil.which("python3")
        assert real_python is not None
        fake_brew = os.path.join(self.root, "fake-brew-bin")
        min_bin = os.path.join(self.root, "min-bin")
        os.makedirs(fake_brew)
        os.makedirs(min_bin)
        os.symlink(real_python, os.path.join(fake_brew, "python3"))
        for d in self.env["PATH"].split(":"):
            if not d or not os.path.isdir(d):
                continue
            for entry in os.listdir(d):
                if entry == "python3":
                    continue
                src = os.path.join(d, entry)
                dst = os.path.join(min_bin, entry)
                if not os.path.lexists(dst) and os.access(src, os.X_OK):
                    os.symlink(src, dst)
        shim = os.path.join(min_bin, "python3")
        with open(shim, "w", encoding="utf-8") as f:
            f.write('#!/bin/sh\necho "xcode-select: no developer tools" >&2\nexit 1\n')
        os.chmod(shim, 0o755)

        # Replace the symlinked engine with a minimal script so Linux tests do not fail inside conveyor.sh after
        # _PLAN_READER succeeds (on macOS, p_path() puts Homebrew first inside conveyor.sh).
        os.unlink(os.path.join(self.main_dir, "conveyor"))
        eng_dir = os.path.join(self.main_dir, "conveyor")
        os.makedirs(eng_dir)
        eng_sh = os.path.join(eng_dir, "conveyor.sh")
        with open(eng_sh, "w", encoding="utf-8") as f:
            f.write(
                "#!/usr/bin/env bash\n"
                'set -euo pipefail\n'
                'cmp -s "$2" "$EXPECT_PLAN" || exit 3\n'
                'printf "Plan filed: %s %s\\n" "$2" "$EXPECT_SHA"\n'
            )
        os.chmod(eng_sh, 0o755)

        stderr_lines = []
        real_askrun = common.askrun

        def capture_askrun(cmd, limit=45, *args, **kwargs):
            kwargs["err"] = stderr_lines.append
            return real_askrun(cmd, limit, *args, **kwargs)

        with mock.patch.object(common_filing, "_BREW_BIN", (fake_brew,)), \
                mock.patch.object(common, "askrun", side_effect=capture_askrun):
            rc, out, err = self.run_ask(
                "planissues", self.plan, "One", self.BODY,
                extra_env={"PATH": min_bin, "EXPECT_PLAN": self.plan, "EXPECT_SHA": self.plan_sha},
            )
        combined_err = err + "\n".join(stderr_lines)
        self.assertEqual(rc, 0, f"stdout={out}\nstderr={combined_err}")
        self.assertNotIn("xcode-select", combined_err)
        remote_plan, sha = self._remote_plan_from_output(out)
        self.assertEqual(sha, self.plan_sha)
        self.assertEqual(os.path.basename(remote_plan), "approved-plan.md")
        self.assertEqual(glob.glob(os.path.join(self.root, "conveyor-plan.*")), [], "remote temp dir leaked")

    def test_stale_checkout_exits_without_mkdir_error(self):
        # Bug caught: ';' after engine_at() let mkdir -- "" run when a stale checkout failed engine_at().
        os.unlink(os.path.join(self.main_dir, ".conveyor", "project.json"))
        stderr_lines = []
        real_askrun = common.askrun

        def capture_askrun(cmd, limit=45, *args, **kwargs):
            kwargs["err"] = stderr_lines.append
            return real_askrun(cmd, limit, *args, **kwargs)

        with mock.patch.object(common, "askrun", side_effect=capture_askrun):
            rc, out, err = self.run_ask("planissues", self.plan, "One", self.BODY)
        combined_err = err + "\n".join(stderr_lines)
        self.assertNotEqual(rc, 0)
        self.assertEqual(out, "")
        self.assertIn("project.json", combined_err)
        self.assertNotIn("mkdir", combined_err)
        self.assertFalse(os.path.exists(self.gh_body))
        self.assertEqual(glob.glob(os.path.join(self.root, "conveyor-plan.*")), [], "remote temp dir leaked")

    def test_oversized_mockup_refused_before_staging_or_ssh(self):
        # Bug caught (E7): _plan_stdin copied an oversized mockup in full into TMPDIR before checking MOCKUP_MAX.
        limit = filing_plan._mockup_max()
        big_mockup = os.path.join(self.root, "big-mockup.html")
        with open(big_mockup, "wb") as f:
            f.write(b"<!doctype html>")
            f.truncate(limit + 1)
        with mock.patch.object(tempfile, "NamedTemporaryFile",
                               side_effect=AssertionError("must not stage oversized mockup")):
            rc, out, err = self.run_ask(
                "planissues", self.plan, "--mockup", big_mockup, "One", self.BODY,
            )
        self.assertEqual(rc, 2, f"stdout={out}\nstderr={err}")
        self.assertEqual(out, "")
        self.assertIn(f"larger than {limit} bytes", err)
        self.assertIn("nothing filed", err)
        self.assertFalse(os.path.exists(self.ssh_log), "ssh should not run for an oversized mockup")
        self.assertFalse(os.path.exists(self.gh_body))

        # Non-regular or growing mockup: bounded read stops at MOCKUP_MAX + 1 without touching TMPDIR or SSH.
        out_buf, err_buf = io.StringIO(), io.StringIO()
        with mock.patch.object(common_filing.stat, "S_ISREG", return_value=False), \
                mock.patch.object(common, "host_ssh", return_value="build@host.example.com"), \
                mock.patch.object(common_filing.plugin_issue, "refusal", return_value=("", "")), \
                mock.patch.object(tempfile, "NamedTemporaryFile",
                                  side_effect=AssertionError("must not stage oversized mockup")), \
                mock.patch.dict(os.environ, self.env), \
                mock.patch("sys.stdout", out_buf), \
                mock.patch("sys.stderr", err_buf):
            rc, _ = common_filing.ask(
                "alpha", self.main_dir, "planissues", self.plan, "--mockup", "-", "One", self.BODY,
                envs={"ASK_IN": big_mockup}, host="build@host.example.com", copy_plan=True,
            )
        self.assertEqual(rc, 2, f"stdout={out_buf.getvalue()}\nstderr={err_buf.getvalue()}")
        self.assertEqual(out_buf.getvalue(), "")
        self.assertIn(f"larger than {limit} bytes", err_buf.getvalue())
        self.assertIn("nothing filed", err_buf.getvalue())
        self.assertFalse(os.path.exists(self.ssh_log), "ssh should not run for an oversized mockup")
        self.assertFalse(os.path.exists(self.gh_body))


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

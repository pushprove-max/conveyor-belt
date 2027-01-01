# SPDX-License-Identifier: Apache-2.0
# unit: conveyor/pylib/project.py
"""Unit tests for conveyor/pylib/project.py.

Run with: PYTHONPATH=conveyor python3 -S -m unittest pylib.tests.test_project.
"""
import io
import json
import os
import subprocess
import tempfile
import unittest
from unittest import mock

from pylib import local_checkout, project, projectreview
from pylib.forge.base import ForgeError
from pylib.tracker import linear_config


class ProjectUnitTests(unittest.TestCase):
    def test_run_git_timeout_does_not_leak_url_or_command(self):
        # Bug caught: TimeoutExpired formatted the raw git command containing a token-in-username URL.
        secret_url = "https://ghp_timeout_secret@github.example.com/acme/private.git"
        timeout_err = subprocess.TimeoutExpired(
            cmd=["git", "clone", "--", secret_url, "/tmp/copy"],
            timeout=60,
        )
        with (
            mock.patch("pylib.project.subprocess.run", side_effect=timeout_err),
            self.assertRaises(project.ProjectError) as ctx,
        ):
            project._run_git(["clone", "--", secret_url, "/tmp/copy"], timeout=60, raw_urls=(secret_url,))
        self.assertNotIn("ghp_timeout_secret", str(ctx.exception))
        self.assertIn("timed out", str(ctx.exception))

    def test_redact_text_strips_origin_and_scp_credentials(self):
        # Bug caught: git errors printing only scheme://TOKEN@host or user:pass@host leaked credentials.
        self.assertEqual(
            project._redact_text(
                "fatal: could not read Password for 'https://ghp_abc@github.example.com': terminal prompts disabled",
                ("https://ghp_abc@github.example.com/acme/private.git",),
            ),
            "fatal: could not read Password for 'https://github.example.com': terminal prompts disabled",
        )
        self.assertEqual(
            project._redact_text(
                "fatal: auth failed for user:s3cret@gitlab.example.com:grp/app.git",
                ("user:s3cret@gitlab.example.com:grp/app.git",),
            ),
            "fatal: auth failed for user@gitlab.example.com:grp/app.git",
        )

    def test_validate_url_refuses_malformed_ipv6_and_port_with_usage_error(self):
        # Bug caught: malformed IPv6 or port URLs raised raw ValueError tracebacks instead of exit-2 usage errors.
        for bad in (
            "https://[::1/acme/app.git",
            "https://user:s3cret@[::1/acme/app.git",
            "https://github.com:badport/acme/app.git",
        ):
            with self.subTest(bad=bad):
                with self.assertRaises(project._UsageError) as ctx:
                    project._validate_url(bad)
                self.assertNotIn("s3cret", str(ctx.exception))

    def test_is_local_dir_remote_matches_setup_forms(self):
        # Bug caught: project.py omitted file:// remotes, sending local file:// origins to _cmd_detect().
        with tempfile.TemporaryDirectory() as tmp:
            bare = os.path.join(tmp, "origin.git")
            os.mkdir(bare)
            self.assertTrue(local_checkout.is_local_dir_remote(f"file://{bare}", tmp))
            self.assertTrue(local_checkout.is_local_dir_remote(f"file://localhost{bare}", tmp))
            self.assertTrue(local_checkout.is_local_dir_remote(bare, tmp))
            self.assertTrue(local_checkout.is_local_dir_remote("origin.git", tmp))
            self.assertFalse(local_checkout.is_local_dir_remote("file://", tmp))
            self.assertFalse(local_checkout.is_local_dir_remote("https://github.com/acme/app.git", tmp))
            self.assertFalse(local_checkout.is_local_dir_remote("git@github.com:acme/app.git", tmp))

    def test_parse_inspect_args_requires_json(self):
        # Bug caught: undocumented plain-text output branch ran when --json was omitted.
        with self.assertRaises(project._UsageError):
            project._parse_inspect_args(["/tmp/repo"])
        self.assertEqual(project._parse_inspect_args(["/tmp/repo", "--json"]), "/tmp/repo")

    def test_check_tracker_linear_remote_url_pairing(self):
        # Bug caught: E18 URL with Linear tracker (default forge=auto) failed outside a git checkout.
        with tempfile.TemporaryDirectory() as tmp:
            spec = os.path.join(tmp, "spec.json")
            tracker = {"type": "linear", "team": "ENG", "authRef": "lin"}
            with open(spec, "w", encoding="utf-8") as fh:
                json.dump({"tracker": tracker, "remoteUrl": "https://github.com/acme/app.git"}, fh)
            seen: list[tuple[dict, str | None]] = []

            def fake_run(t, root, *, remote=None, env=None):
                seen.append((dict(t), root))
                return None, None, "private", [
                    {"name": "auth", "ok": True, "detail": "ok"},
                    {"name": "forge", "ok": True, "mode": "none", "detail": "skipped"},
                ]

            with (
                # E5: enclosing git repo (e.g. ~/.config) must be ignored when remoteUrl is set.
                mock.patch("pylib.project.tracker_cli._git_toplevel", return_value="/tmp/config-repo"),
                mock.patch("pylib.project.tracker_cli._run_test_checks", side_effect=fake_run),
                mock.patch("sys.stdout", new_callable=io.StringIO) as out,
            ):
                rc = project._cmd_check_tracker(["--spec", spec])
            self.assertEqual(rc, 0)
            self.assertEqual(seen[0][0]["forge"], "none")
            self.assertIsNone(seen[0][1])
            payload = json.loads(out.getvalue())
            forge = next(c for c in payload["checks"] if c["name"] == "forge")
            self.assertTrue(forge["ok"])
            self.assertEqual(forge["provider"], "github")
            self.assertEqual(forge["slug"], "acme/app")

        # Unsupported provider remote URL still fails the forge check without a git checkout.
        bad = linear_config.forge_pairing_check("auto", "origin", remote_url="ssh://user@example.com/repo.git")
        self.assertFalse(bad["ok"])
        self.assertIn("unsupported forge provider", bad["detail"])

        # Auth failure skips forge pairing just like LinearTracker.reach_check().
        with tempfile.TemporaryDirectory() as tmp:
            spec = os.path.join(tmp, "spec.json")
            with open(spec, "w", encoding="utf-8") as fh:
                json.dump({"tracker": tracker, "remoteUrl": "ssh://user@example.com/repo.git"}, fh)

            def fake_auth_fail(t, root, *, remote=None, env=None):
                return None, None, None, [{"name": "auth", "ok": False, "detail": "bad key"}]

            with (
                mock.patch("pylib.project.tracker_cli._git_toplevel", return_value=None),
                mock.patch("pylib.project.tracker_cli._run_test_checks", side_effect=fake_auth_fail),
                mock.patch("sys.stdout", new_callable=io.StringIO) as out,
            ):
                rc = project._cmd_check_tracker(["--spec", spec])
            self.assertEqual(rc, 1)
            self.assertEqual([c["name"] for c in json.loads(out.getvalue())["checks"]], ["auth"])

    def test_check_tracker_jira_remote_url_pairing(self):
        # Bug caught (F1): _check-tracker only handled remoteUrl forge pairing for linear,
        # leaving Jira with default forge=auto to fail outside a git checkout.
        tracker = {"type": "jira", "host": "https://example.atlassian.net", "project": "CHK", "authRef": "jira"}
        with tempfile.TemporaryDirectory() as tmp:
            spec = os.path.join(tmp, "spec.json")
            with open(spec, "w", encoding="utf-8") as fh:
                json.dump({"tracker": tracker, "remoteUrl": "https://github.com/acme/app.git"}, fh)
            seen: list[tuple[dict, str | None]] = []

            def fake_run(t, root, *, remote=None, env=None):
                seen.append((dict(t), root))
                return "https://example.atlassian.net", "CHK", "private", [
                    {"name": "auth", "ok": True, "detail": "ok"},
                    {"name": "access", "ok": True, "detail": "ok"},
                    {"name": "forge", "ok": True, "mode": "none", "detail": "skipped"},
                ]

            with (
                mock.patch("pylib.project.tracker_cli._git_toplevel", return_value="/tmp/config-repo"),
                mock.patch("pylib.project.tracker_cli._run_test_checks", side_effect=fake_run),
                mock.patch("sys.stdout", new_callable=io.StringIO) as out,
            ):
                rc = project._cmd_check_tracker(["--spec", spec])
            self.assertEqual(rc, 0)
            self.assertEqual(seen[0][0]["forge"], "none")
            self.assertIsNone(seen[0][1])
            forge = next(c for c in json.loads(out.getvalue())["checks"] if c["name"] == "forge")
            self.assertTrue(forge["ok"])
            self.assertEqual(forge["provider"], "github")
            self.assertEqual(forge["slug"], "acme/app")

            # Unsupported remote URL still fails the forge check; explicit forge=none stays skipped.
            with open(spec, "w", encoding="utf-8") as fh:
                json.dump({"tracker": tracker, "remoteUrl": "ssh://user@example.com/repo.git"}, fh)
            with (
                mock.patch("pylib.project.tracker_cli._git_toplevel", return_value=None),
                mock.patch("pylib.project.tracker_cli._run_test_checks", side_effect=fake_run),
                mock.patch("sys.stdout", new_callable=io.StringIO) as out,
            ):
                rc_bad = project._cmd_check_tracker(["--spec", spec])
            self.assertEqual(rc_bad, 1)
            self.assertFalse(next(c for c in json.loads(out.getvalue())["checks"] if c["name"] == "forge")["ok"])

            with open(spec, "w", encoding="utf-8") as fh:
                json.dump({"tracker": {**tracker, "forge": "none"}, "remoteUrl": "ssh://user@example.com/repo.git"}, fh)
            with (
                mock.patch("pylib.project.tracker_cli._git_toplevel", return_value=None),
                mock.patch("pylib.project.tracker_cli._run_test_checks", side_effect=fake_run),
                mock.patch("sys.stdout", new_callable=io.StringIO) as out,
            ):
                rc_none = project._cmd_check_tracker(["--spec", spec])
            self.assertEqual(rc_none, 0)
            self.assertEqual(next(c for c in json.loads(out.getvalue())["checks"] if c["name"] == "forge")["mode"], "none")

    def test_check_tracker_fills_host_repo_from_remote_url(self):
        # Bug caught: E4/E5 _check-tracker ignored remoteUrl for github/gitlab (when cwd had no git root or was
        # inside an unrelated git repo like ~/.config), running `gh repo view` without or against the wrong repo.
        cases = [
            ({"type": "github"}, "https://github.com/example/empty.git", None, {"type": "github", "host": "github.com", "repo": "example/empty"}),
            ({"type": "github", "host": "github.example.com", "repo": "org/issues"}, "https://github.com/example/empty.git", None, {"type": "github", "host": "github.example.com", "repo": "org/issues"}),
            ({"type": "gitlab"}, "https://gitlab.example.com/grp/sub/app.git", None, {"type": "gitlab", "host": "gitlab.example.com", "repo": "grp/sub/app"}),
            ({"type": "github"}, "https://github.com/example/empty.git", "/tmp/config-repo", {"type": "github", "host": "github.com", "repo": "example/empty"}),
        ]
        seen: list[tuple[dict, str | None]] = []

        def fake_run(t, root, *, remote=None, env=None):
            seen.append((dict(t), root))
            return t.get("host"), t.get("repo"), "private", [{"name": "repo", "ok": True, "detail": "ok"}]

        for tracker, remote_url, root_val, want in cases:
            with self.subTest(tracker=tracker, root=root_val), tempfile.TemporaryDirectory() as tmp:
                seen.clear()
                spec = os.path.join(tmp, "spec.json")
                with open(spec, "w", encoding="utf-8") as fh:
                    json.dump({"tracker": tracker, "remoteUrl": remote_url}, fh)
                with (
                    mock.patch("pylib.project.tracker_cli._git_toplevel", return_value=root_val),
                    mock.patch("pylib.project.tracker_cli._run_test_checks", side_effect=fake_run),
                    mock.patch("sys.stdout", new_callable=io.StringIO),
                ):
                    rc = project._cmd_check_tracker(["--spec", spec])
                self.assertEqual(rc, 0)
                self.assertEqual(seen[0], (want, None))

    def test_parse_options_args_requires_json_once(self):
        # Bug caught: project options accepted missing/duplicate --json or unexpected args.
        project._parse_options_args(["--json"])
        for bad in ([], ["--json", "--json"], ["--bogus"], ["extra", "--json"]):
            with self.subTest(bad=bad), self.assertRaises(project._UsageError):
                project._parse_options_args(bad)

    def test_parse_gh_auth_status_selects_active_account_for_host(self):
        # Bug caught: auth status parser picked an inactive account, ignored stderr/legacy format, or matched wrong host.
        multi = (
            "github.com\n"
            "  ✓ Logged in to github.com account inactiveuser (keyring)\n"
            "  - Active account: false\n\n"
            "  ✓ Logged in to github.com account activeuser (keyring)\n"
            "  - Active account: true\n"
        )
        self.assertEqual(project._parse_gh_auth_status(multi, "github.com"), (True, "activeuser"))
        self.assertEqual(project._parse_gh_auth_status(multi, "github.example.com"), (True, None))
        legacy = "github.com\n  ✓ Logged in to github.com as olduser (/tmp/hosts.yml)\n"
        self.assertEqual(project._parse_gh_auth_status(legacy, "github.com"), (True, "olduser"))
        inactive_only = (
            "github.com\n"
            "  ✓ Logged in to github.com account onlyinactive (keyring)\n"
            "  - Active account: false\n"
        )
        self.assertEqual(project._parse_gh_auth_status(inactive_only, "github.com"), (True, None))
        self.assertEqual(project._parse_gh_auth_status("", "github.com"), (False, None))

    def test_github_options_missing_and_timeout(self):
        # Bug caught: missing gh reported installed=true, or auth status failure/timeout flipped a logged-in gh to signed out.
        token_ok = subprocess.CompletedProcess(args=["gh", "auth", "token"], returncode=0, stdout="stub-token\n", stderr="")
        token_empty = subprocess.CompletedProcess(args=["gh", "auth", "token"], returncode=0, stdout="  \n", stderr="")
        token_out = subprocess.CompletedProcess(args=["gh", "auth", "token"], returncode=1, stdout="", stderr="no token")

        def run_with(token_res, status_res=None):
            calls = []

            def fake_exec(args, **kwargs):
                calls.append(tuple(args))
                if args[:2] == ["auth", "token"]:
                    if isinstance(token_res, Exception):
                        raise token_res
                    return token_res
                if args[:2] == ["auth", "status"]:
                    if isinstance(status_res, Exception):
                        raise status_res
                    return status_res
                raise AssertionError(f"unexpected gh call: {args}")

            with (
                mock.patch("pylib.project.shutil.which", return_value="/usr/bin/gh"),
                mock.patch("pylib.project.resolve_host", return_value="github.com"),
                mock.patch("pylib.tracker.github.exec_gh", side_effect=fake_exec),
                mock.patch("pylib.project.exec_gh", side_effect=fake_exec),
            ):
                return project._github_options(), calls

        with mock.patch("pylib.project.shutil.which", return_value=None):
            self.assertEqual(
                project._github_options(),
                {"installed": False, "signedIn": False, "account": None},
            )

        # Signed-out, empty, or timed-out `gh auth token` reads as signed out without calling auth status.
        for bad_token in (token_out, token_empty, ForgeError("timed out")):
            with self.subTest(bad_token=bad_token):
                res, calls = run_with(bad_token)
                self.assertEqual(res, {"installed": True, "signedIn": False, "account": None})
                self.assertEqual(calls, [("auth", "token")])

        # When `gh auth token` succeeds, auth status timeout keeps signedIn=True.
        res, calls = run_with(token_ok, ForgeError("timed out"))
        self.assertEqual(res, {"installed": True, "signedIn": True, "account": None})
        self.assertEqual(calls, [("auth", "token"), ("auth", "status")])

        # Failed auth status still parses account output, ignores failed blocks, and skips `gh api user`.
        partial_fail = subprocess.CompletedProcess(
            args=["gh", "auth", "status"],
            returncode=1,
            stdout="",
            stderr=(
                "github.com\n"
                "  ✓ Logged in to github.com account okuser (keyring)\n"
                "  - Active account: true\n\n"
                "  X Failed to log in to github.com account baduser (keyring)\n"
                "  - Active account: true\n"
            ),
        )
        res, calls = run_with(token_ok, partial_fail)
        self.assertEqual(res, {"installed": True, "signedIn": True, "account": "okuser"})
        self.assertEqual(calls, [("auth", "token"), ("auth", "status")])

        only_fail = subprocess.CompletedProcess(
            args=["gh", "auth", "status"],
            returncode=1,
            stdout="",
            stderr=(
                "github.com\n"
                "  X Failed to log in to github.com account baduser (keyring)\n"
                "  - Active account: true\n"
            ),
        )
        res, calls = run_with(token_ok, only_fail)
        self.assertEqual(res, {"installed": True, "signedIn": True, "account": None})
        self.assertEqual(calls, [("auth", "token"), ("auth", "status")])

        stderr_proc = subprocess.CompletedProcess(
            args=["gh", "auth", "status"],
            returncode=0,
            stdout="",
            stderr="github.com\n  ✓ Logged in to github.com account erruser (keyring)\n",
        )
        res, calls = run_with(token_ok, stderr_proc)
        self.assertEqual(res, {"installed": True, "signedIn": True, "account": "erruser"})
        self.assertEqual(calls, [("auth", "token"), ("auth", "status")])

    def test_options_reports_question_failure_and_removes_repo(self):
        with (
            mock.patch.object(project, "_read_setup_questions", side_effect=project.ProjectError("setup failed")) as read,
            self.assertRaisesRegex(project.ProjectError, "setup failed"),
        ):
            project._cmd_options(["--json"])
        self.assertFalse(os.path.exists(read.call_args.args[0]))

    def test_validate_create_allowlist_and_repo_dir(self):
        # Bug caught: _validate-create accepted unsupported starter/home/tracker, unknown keys, skipped XDG_DATA_HOME,
        # or injected --pin into setupArgs (projectadd.sh adds --pin only when ownclone() is true).
        with tempfile.TemporaryDirectory() as tmp:
            ans = os.path.join(tmp, "answers.json")
            with open(ans, "w", encoding="utf-8") as fh:
                json.dump({"setupArgs": ["--owner", "Dana"]}, fh)
            data_home = os.path.join(tmp, "data")
            folder = os.path.join(tmp, "app")
            with (
                mock.patch.dict(os.environ, {"XDG_DATA_HOME": data_home}),
                mock.patch("sys.stdout", new_callable=io.StringIO) as out,
            ):
                rc = project._cmd_validate_create(
                    ["--name", "demo", "--folder", folder, "--starter", "empty", "--home", "local", "--answers", ans]
                )
            self.assertEqual(rc, 0)
            spec = json.loads(out.getvalue())
            self.assertEqual(spec["kind"], "create")
            self.assertEqual(spec["home"], "local")
            self.assertEqual(spec["starterKind"], "builtin")
            self.assertEqual(spec["starter"], "empty")
            self.assertEqual(spec["safeStarter"], "empty")
            self.assertEqual(spec["setupArgs"], ["--owner", "Dana", "--no-tests"])
            self.assertEqual(spec["repoDir"], os.path.join(data_home, "conveyor", "repos", "demo.git"))
            with open(ans, "w", encoding="utf-8") as fh:
                json.dump({"setupArgs": ["--owner", "Dana", "--pin"]}, fh)
            with (
                mock.patch.dict(os.environ, {"XDG_DATA_HOME": data_home}),
                mock.patch("sys.stdout", new_callable=io.StringIO) as out,
            ):
                rc = project._cmd_validate_create(
                    ["--name", "demo", "--folder", folder, "--starter", "empty", "--home", "local", "--answers", ans]
                )
            self.assertEqual(rc, 0)
            self.assertEqual(json.loads(out.getvalue())["setupArgs"], ["--owner", "Dana", "--pin", "--no-tests"])
            for bad_args in (
                ["--name", "../evil", "--folder", folder, "--starter", "empty", "--home", "local", "--answers", ans],
                ["--name", "demo", "--folder", folder, "--starter", "ruby", "--home", "local", "--answers", ans],
                ["--name", "demo", "--folder", folder, "--starter", "empty", "--home", "local", "--public", "--answers", ans],
            ):
                with self.subTest(bad_args=bad_args), self.assertRaises(project._UsageError):
                    project._cmd_validate_create(bad_args)
            bad_ans = os.path.join(tmp, "bad.json")
            with open(bad_ans, "w", encoding="utf-8") as fh:
                json.dump({"tracker": {"type": "github"}}, fh)
            with self.assertRaises(project._UsageError):
                project._cmd_validate_create(
                    ["--name", "demo", "--folder", folder, "--starter", "empty", "--home", "local", "--answers", bad_ans]
                )
            with open(bad_ans, "w", encoding="utf-8") as fh:
                json.dump({"token": "secret"}, fh)
            with self.assertRaises(project._UsageError):
                project._cmd_validate_create(
                    ["--name", "demo", "--folder", folder, "--starter", "empty", "--home", "local", "--answers", bad_ans]
                )

    def test_validate_create_about(self):
        # Bug caught: _validate-create changed the --about text, dropped it in silence for a template, or accepted text
        # that the job or the tracker cannot take once the project exists.
        with tempfile.TemporaryDirectory() as tmp:
            ans = os.path.join(tmp, "answers.json")
            with open(ans, "w", encoding="utf-8") as fh:
                json.dump({}, fh)

            def about(*args, starter="empty"):
                with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                    project._cmd_validate_create([
                        "--name", "demo", "--folder", os.path.join(tmp, "app"), "--starter", starter,
                        "--home", "local", "--answers", ans, *args,
                    ])
                return json.loads(out.getvalue())["about"]

            text = " --about $(x) `y`\r\n\t\"é\"\n"
            self.assertEqual(about("--about", text), text)
            self.assertEqual(about(), "")
            self.assertEqual(about("--about", " \n"), "")
            self.assertEqual(len(about("--about", "x" * 10000)), 10000)
            for bad, why in (("x" * 10001, "10001 characters"), ("a\x1bb", "control"), ("a\rb", "control"), ("a\udcff", "UTF-8")):
                with self.subTest(bad=bad[:5]), self.assertRaisesRegex(project._UsageError, why):
                    about("--about", bad)
            with self.assertRaisesRegex(project._UsageError, "--starter empty"):
                about("--about", "an app", starter="https://github.com/example/template.git")

    def test_validate_create_main_module_usage_error(self):
        # Bug caught: projectcreate.py imported a second copy of pylib.project when run as __main__, so main() missed
        # _UsageError from both projectcreate.py and delegated project.py helpers and printed a traceback with exit 1.
        import runpy
        import sys

        with tempfile.TemporaryDirectory() as tmp:
            folder = os.path.join(tmp, "app")
            ans = os.path.join(tmp, "answers.json")
            with open(ans, "w", encoding="utf-8") as fh:
                json.dump({"tracker": {"type": "github"}}, fh)
            cases = [
                ["--name", "demo", "--folder", folder, "--starter", "empty", "--home", "local", "--public", "--answers", ans],
                ["--name", "demo", "--folder", folder, "--starter", "empty", "--home", "local", "--answers", ans],
                ["--name", "demo", "--name", "other", "--folder", folder, "--starter", "empty", "--home", "local", "--answers", ans],
                ["--name", "demo", "--folder", folder, "--starter", "empty", "--home", "local", "--answers", os.path.join(tmp, "missing.json")],
                ["--help"],
            ]
            for argv in cases:
                with (
                    self.subTest(argv=argv),
                    mock.patch.object(sys, "argv", ["pylib.project", "_validate-create", *argv]),
                    mock.patch("sys.stderr", new_callable=io.StringIO) as err,
                    mock.patch("sys.stdout", new_callable=io.StringIO) as out,
                    self.assertRaises(SystemExit) as ctx,
                ):
                    runpy.run_module("pylib.project", run_name="__main__", alter_sys=False)
                self.assertEqual(ctx.exception.code, 2, err.getvalue())
                self.assertEqual(out.getvalue(), "")
                self.assertIn("conveyor: project:", err.getvalue())
                self.assertIn("usage: conveyor.sh project", err.getvalue())
                self.assertNotIn("Traceback", err.getvalue())

    def test_validate_create_url_and_token(self):
        # Bug caught: _validate-create rejected valid https/ssh repository homes, dropped checkTracker host/repo
        # defaults, leaked raw tokens, or accepted unsafe URLs/schemes or --has-token on --home local.
        import sys

        with tempfile.TemporaryDirectory() as tmp:
            folder = os.path.join(tmp, "app")
            ans = os.path.join(tmp, "answers.json")
            with open(ans, "w", encoding="utf-8") as fh:
                json.dump(
                    {
                        "tracker": {"type": "github", "authRef": "gh-tok"},
                        "authRef": {"ref": "gh-tok", "type": "github", "method": "token"},
                    },
                    fh,
                )
            raw_tok = "ghp_secret_create_token_12345"
            for repo_url, want_host, want_repo in (
                ("https://github.com/example/empty.git", "github.com", "example/empty"),
                ("git@git.example.com:team/empty.git", "git.example.com", "team/empty"),
            ):
                with (
                    self.subTest(repo_url=repo_url),
                    mock.patch.object(sys, "stdin", io.TextIOWrapper(io.BytesIO((raw_tok + "\n").encode("utf-8")))),
                    mock.patch("sys.stdout", new_callable=io.StringIO) as out,
                ):
                    rc = project._cmd_validate_create(
                        [
                            "--name", "demo", "--folder", folder, "--starter", "empty",
                            "--home", repo_url, "--answers", ans, "--has-token",
                        ]
                    )
                    self.assertEqual(rc, 0)
                    text = out.getvalue()
                    self.assertNotIn(raw_tok, text)
                    spec = json.loads(text)
                    self.assertEqual(spec["home"], "url")
                    self.assertEqual(spec["source"], repo_url)
                    self.assertIsNone(spec["repoDir"])
                    self.assertEqual(spec["checkTracker"]["host"], want_host)
                    self.assertEqual(spec["checkTracker"]["repo"], want_repo)
                    self.assertEqual(spec["authRef"], {"ref": "gh-tok", "type": "github", "method": "token"})
            for bad_home in (
                "file:///tmp/repo.git",
                "http://git.example.com/team/empty.git",
                "https://user@github.example.com/example/empty.git",
                "https://user:pass@github.example.com/example/empty.git",
                "/tmp/local.git",
            ):
                with self.subTest(bad_home=bad_home), self.assertRaises(project._UsageError):
                    project._cmd_validate_create(
                        ["--name", "demo", "--folder", folder, "--starter", "empty", "--home", bad_home, "--answers", ans]
                    )
            with (
                mock.patch.object(sys, "stdin", io.TextIOWrapper(io.BytesIO((raw_tok + "\n").encode("utf-8")))),
                self.assertRaises(project._UsageError),
            ):
                project._cmd_validate_create(
                    ["--name", "demo", "--folder", folder, "--starter", "empty", "--home", "local", "--answers", ans, "--has-token"]
                )
            with self.assertRaises(project._UsageError):
                project._cmd_validate_create(
                    ["--name", "demo", "--folder", folder, "--starter", "empty", "--home", "local", "--answers", ans]
                )
            no_auth = os.path.join(tmp, "no-auth.json")
            with open(no_auth, "w", encoding="utf-8") as fh:
                json.dump({"tracker": {"type": "github"}}, fh)
            with (
                mock.patch.object(sys, "stdin", io.TextIOWrapper(io.BytesIO((raw_tok + "\n").encode("utf-8")))),
                self.assertRaises(project._UsageError),
            ):
                project._cmd_validate_create(
                    [
                        "--name", "demo", "--folder", folder, "--starter", "empty",
                        "--home", "https://github.com/example/empty.git", "--answers", no_auth, "--has-token",
                    ]
                )


    def test_validate_create_starter_template_url(self):
        # Bug caught: _validate-create rejected template addresses allowed by project inspect, failed to redact
        # userinfo in safeStarter, or accepted schemes/passwords/paths that project inspect refuses.
        with tempfile.TemporaryDirectory() as tmp:
            folder = os.path.join(tmp, "app")
            ans = os.path.join(tmp, "answers.json")
            with open(ans, "w", encoding="utf-8") as fh:
                json.dump({"setupArgs": ["--owner", "Dana"]}, fh)
            valid_cases = (
                ("https://github.com/example/tpl.git", "https://github.com/example/tpl.git"),
                ("https://alice@github.example.com/example/tpl.git", "https://github.example.com/example/tpl.git"),
                ("ssh://git@git.example.com/team/tpl.git", "ssh://git@git.example.com/team/tpl.git"),
                ("git@git.example.com:team/tpl.git", "git@git.example.com:team/tpl.git"),
            )
            for starter_url, want_safe in valid_cases:
                with (
                    self.subTest(starter_url=starter_url),
                    mock.patch("sys.stdout", new_callable=io.StringIO) as out,
                ):
                    rc = project._cmd_validate_create(
                        [
                            "--name", "demo", "--folder", folder, "--starter", starter_url,
                            "--home", "local", "--answers", ans,
                        ]
                    )
                    self.assertEqual(rc, 0)
                    spec = json.loads(out.getvalue())
                    self.assertEqual(spec["starterKind"], "url")
                    self.assertEqual(spec["starter"], starter_url)
                    self.assertEqual(spec["safeStarter"], want_safe)
            for bad_starter in (
                "ruby",
                "file:///tmp/tpl.git",
                "http://example.com/org/tpl.git",
                "https://user:pass@github.example.com/example/tpl.git",
                "-bad",
                folder,
            ):
                with self.subTest(bad_starter=bad_starter), self.assertRaises(project._UsageError):
                    project._cmd_validate_create(
                        [
                            "--name", "demo", "--folder", folder, "--starter", bad_starter,
                            "--home", "local", "--answers", ans,
                        ]
                    )


    def test_validate_create_github_home(self):
        # Bug caught: _validate-create rejected --home github, dropped --public, or accepted --public on non-github
        # homes or accepted a token without a login or a login without a tracker.
        import sys

        with tempfile.TemporaryDirectory() as tmp:
            folder = os.path.join(tmp, "app")
            ans = os.path.join(tmp, "answers.json")
            with open(ans, "w", encoding="utf-8") as fh:
                json.dump({"setupArgs": ["--owner", "Dana"]}, fh)
            for extra, want_pub in (([], False), (["--public"], True)):
                with (
                    self.subTest(extra=extra),
                    mock.patch("sys.stdout", new_callable=io.StringIO) as out,
                ):
                    rc = project._cmd_validate_create(
                        [
                            "--name", "demo", "--folder", folder, "--starter", "empty",
                            "--home", "github", "--answers", ans, *extra,
                        ]
                    )
                    self.assertEqual(rc, 0)
                    spec = json.loads(out.getvalue())
                    self.assertEqual(spec["home"], "github")
                    self.assertIs(spec["public"], want_pub)
                    self.assertEqual(spec["safeSource"], "github")
                    self.assertEqual(spec["source"], "")
                    self.assertIsNone(spec["repoDir"])
                    self.assertIsNone(spec["authRef"])
            with self.assertRaises(project._UsageError):
                project._cmd_validate_create(
                    [
                        "--name", "demo", "--folder", folder, "--starter", "empty",
                        "--home", "github", "--public", "--public", "--answers", ans,
                    ]
                )
            with self.assertRaises(project._UsageError):
                project._cmd_validate_create(
                    [
                        "--name", "demo", "--folder", folder, "--starter", "empty",
                        "--home", "https://github.com/example/empty.git", "--public", "--answers", ans,
                    ]
                )
            with (
                mock.patch.object(sys, "stdin", io.TextIOWrapper(io.BytesIO(b"ghp_tok\n"))),
                self.assertRaises(project._UsageError),
            ):
                project._cmd_validate_create(
                    [
                        "--name", "demo", "--folder", folder, "--starter", "empty",
                        "--home", "github", "--answers", ans, "--has-token",
                    ]
                )
            auth_ans = os.path.join(tmp, "auth.json")
            with open(auth_ans, "w", encoding="utf-8") as fh:
                json.dump({"authRef": {"ref": "gh", "type": "github", "method": "cli"}}, fh)
            with self.assertRaises(project._UsageError):
                project._cmd_validate_create(
                    [
                        "--name", "demo", "--folder", folder, "--starter", "empty",
                        "--home", "github", "--answers", auth_ans,
                    ]
                )

    def test_check_tracker_auth_only_skips_repo_reach_and_validates_shape(self):
        # Bug caught: --home github either skipped authRef checks or called gh repo view on the uncreated repo.
        from pylib.tracker import auth as tracker_auth

        class FakeDriver:
            host = "github.com"

            def __init__(self):
                self.auth_calls = 0
                self.reach_calls = 0

            def auth_status(self):
                self.auth_calls += 1
                return {"ok": True, "method": "cli", "host": self.host, "detail": "ok"}

            def reach_check(self):
                self.reach_calls += 1
                return {"ok": False, "checks": [{"name": "repo", "ok": False, "detail": "not found"}]}

        drv = FakeDriver()
        with tempfile.TemporaryDirectory() as tmp:
            spec = os.path.join(tmp, "spec.json")
            with open(spec, "w", encoding="utf-8") as fh:
                json.dump(
                    {
                        "tracker": {"type": "github", "authRef": "my-gh"},
                        "remoteUrl": "https://github.com/octocat/new-app.git",
                        "authOnly": True,
                    },
                    fh,
                )
            with (
                mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": tmp}),
                mock.patch("pylib.tracker.get_tracker", return_value=drv),
                mock.patch("pylib.tracker.cli._check_cli", return_value={"name": "auth", "ok": True, "method": "cli", "detail": "ok"}),
                mock.patch("sys.stdout", new_callable=io.StringIO) as out,
            ):
                tracker_auth.set_ref("my-gh", tracker_type="github", method="cli")
                rc = project._cmd_check_tracker(["--spec", spec])
            self.assertEqual(rc, 0)
            self.assertTrue(json.loads(out.getvalue())["ok"])
            self.assertEqual(drv.auth_calls, 1)
            self.assertEqual(drv.reach_calls, 0)

            for bad_spec in (
                {"tracker": {"type": "github"}, "authOnly": "yes"},
                {"tracker": {"type": "linear", "team": "ENG"}, "authOnly": True},
            ):
                with self.subTest(bad_spec=bad_spec):
                    with open(spec, "w", encoding="utf-8") as fh:
                        json.dump(bad_spec, fh)
                    with self.assertRaises(project._UsageError):
                        project._cmd_check_tracker(["--spec", spec])

    def test_extract_pack_commands_lists_all_runnable_fields(self):
        # Bug caught: project inspect omitted runnable pack command fields (lint, test, setup, release, checks, land.parse)
        # or treated built-in lint size entries as shell commands.
        self.assertEqual(projectreview.extract_pack_commands({}), [])
        pack = {
            "test": {
                "command": "pytest",
                "fileCommand": "pytest -q",
                "poolCommand": "pool.py",
                "checkCommand": "check.sh",
                "main": "pytest --all",
                "full": "pytest --full",
                "changed": "changed.sh",
                "wholeCommands": ["npm test", "yarn test"],
            },
            "worktree": {"setup": "npm ci"},
            "coverageMap": {"command": "cov.sh", "file": "map.json"},
            "release": {"after": "notify.sh", "versionCommand": "bump.sh {version}"},
            "review": {"screenshots": {"dir": "shots", "command": "shots.sh"}},
            "lint": {
                "commands": [
                    {"files": ["*.py"], "run": "ruff check {files}"},
                    {"files": ["*.py"], "size": {"file": 1000, "exempt": "exempt.txt"}},
                ]
            },
            "checks": {"run": ["c1.sh", "c2.sh"], "progress": "prog.sh"},
            "land": {"parse": {"*.sh": "bash -n"}},
        }
        got = projectreview.extract_pack_commands(pack)
        self.assertEqual(
            got,
            [
                {"field": "test.command", "command": "pytest"},
                {"field": "test.fileCommand", "command": "pytest -q"},
                {"field": "test.poolCommand", "command": "pool.py"},
                {"field": "test.checkCommand", "command": "check.sh"},
                {"field": "test.main", "command": "pytest --all"},
                {"field": "test.full", "command": "pytest --full"},
                {"field": "test.changed", "command": "changed.sh"},
                {"field": "worktree.setup", "command": "npm ci"},
                {"field": "coverageMap.command", "command": "cov.sh"},
                {"field": "release.after", "command": "notify.sh"},
                {"field": "release.versionCommand", "command": "bump.sh {version}"},
                {"field": "review.screenshots.command", "command": "shots.sh"},
                {"field": "test.wholeCommands[0]", "command": "npm test"},
                {"field": "test.wholeCommands[1]", "command": "yarn test"},
                {"field": "lint.commands[0].run", "command": "ruff check {files}"},
                {"field": "checks.run[0]", "command": "c1.sh"},
                {"field": "checks.run[1]", "command": "c2.sh"},
                {"field": "checks.progress", "command": "prog.sh"},
                {"field": "land.parse.*.sh", "command": "bash -n"},
            ],
        )
        # Array form of checks is also reported.
        self.assertEqual(
            projectreview.extract_pack_commands({"checks": ["a.sh", "b.sh"]}),
            [{"field": "checks[0]", "command": "a.sh"}, {"field": "checks[1]", "command": "b.sh"}],
        )

    def test_validate_reviewed_allowlist(self):
        # Bug caught: malformed reviewed objects (short/uppercase SHA, non-bool commands, missing/extra keys) passed validation.
        sha40 = "a" * 40
        sha64 = "b" * 64
        self.assertIsNone(projectreview.validate_reviewed(None, project._UsageError))
        self.assertEqual(
            projectreview.validate_reviewed({"commit": sha40, "commands": True}, project._UsageError),
            {"commit": sha40, "commands": True},
        )
        self.assertEqual(
            projectreview.validate_reviewed({"commit": sha64, "commands": False}, project._UsageError),
            {"commit": sha64, "commands": False},
        )
        for bad in (
            True,
            [],
            {},
            {"commit": sha40},
            {"commands": True},
            {"commit": sha40, "commands": True, "extra": 1},
            {"commit": "a" * 39, "commands": True},
            {"commit": "A" * 40, "commands": True},
            {"commit": sha40, "commands": "yes"},
            {"commit": sha40, "commands": 1},
        ):
            with self.subTest(bad=bad), self.assertRaises(project._UsageError):
                projectreview.validate_reviewed(bad, project._UsageError)

    def test_verify_reviewed_checkout_detects_commit_and_pack_changes(self):
        # Bug caught: changed commit SHA, edited/added/deleted pack bytes, or symlinked pack escaped verification.
        with tempfile.TemporaryDirectory() as tmp:
            repo = os.path.join(tmp, "repo")
            os.makedirs(os.path.join(repo, ".conveyor"))
            pack_path = os.path.join(repo, ".conveyor", "project.json")
            env = {**os.environ, "GIT_AUTHOR_NAME": "T", "GIT_AUTHOR_EMAIL": "t@example.com", "GIT_COMMITTER_NAME": "T", "GIT_COMMITTER_EMAIL": "t@example.com"}

            def git(*args):
                return subprocess.run(["git", "-C", repo, *args], check=True, capture_output=True, text=True, env=env).stdout.strip()

            git("init", "-q", "-b", "main")
            with open(os.path.join(repo, "README.md"), "w", encoding="utf-8") as fh:
                fh.write("hello\n")
            git("add", "README.md")
            git("commit", "-q", "-m", "no-pack")
            sha_nopack = git("rev-parse", "HEAD")
            self.assertEqual(projectreview.verify_reviewed_checkout(repo, sha_nopack), (True, ""))
            with open(pack_path, "w", encoding="utf-8") as fh:
                fh.write("{}\n")
            self.assertEqual(projectreview.verify_reviewed_checkout(repo, sha_nopack), (False, projectreview.CHANGED_MSG))
            git("add", ".conveyor/project.json")
            git("commit", "-q", "-m", "with-pack")
            sha_pack = git("rev-parse", "HEAD")
            self.assertEqual(projectreview.verify_reviewed_checkout(repo, sha_pack), (True, ""))
            self.assertEqual(projectreview.verify_reviewed_checkout(repo, sha_nopack), (False, projectreview.CHANGED_MSG))
            with open(pack_path, "w", encoding="utf-8") as fh:
                fh.write('{"changed":true}\n')
            self.assertEqual(projectreview.verify_reviewed_checkout(repo, sha_pack), (False, projectreview.CHANGED_MSG))
            os.unlink(pack_path)
            self.assertEqual(projectreview.verify_reviewed_checkout(repo, sha_pack), (False, projectreview.CHANGED_MSG))
            outside = os.path.join(tmp, "outside.json")
            with open(outside, "w", encoding="utf-8") as fh:
                fh.write("{}\n")
            os.symlink(outside, pack_path)
            self.assertEqual(projectreview.verify_reviewed_checkout(repo, sha_pack), (False, projectreview.CHANGED_MSG))

    def test_validate_retry_takes_new_answers_or_names_what_it_cannot_change(self):
        # Bug caught: a retry took an answer that setup had written before it failed, or could no longer read, so the
        # user's new answer was lost and the job ended with the old one.
        with tempfile.TemporaryDirectory() as tmp:
            repo = os.path.join(tmp, "repo")
            os.makedirs(os.path.join(repo, ".conveyor"))
            files = {name: os.path.join(tmp, name) for name in ("answers", "job", "state", "host")}
            files["pack"] = os.path.join(repo, ".conveyor", "project.json")
            old = ["--owner", "Dana", "--claude-key", "/gone"]
            args = [part for name in ("answers", "job", "state", "host") for part in (f"--{name}", files[name])]

            def retry(new, name="demo", kind="add", setup="failed", host=None, pack=None, check="done", **job):
                docs = {
                    "answers": {"name": name, "setupArgs": new} if name else {"setupArgs": new},
                    "job": {"kind": kind, "name": "demo", "targetDir": repo, "setupArgs": old, "tracker": {"type": "github"}, **job},
                    "state": {"steps": [{"name": "check", "state": check}, {"name": "setup", "state": setup}]},
                    "host": host or {},
                    "pack": pack or {},
                }
                for key, doc in docs.items():
                    with open(files[key], "w", encoding="utf-8") as fh:
                        json.dump(doc, fh)
                with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                    self.assertEqual(project._cmd_validate_retry(args), 0)
                return json.loads(out.getvalue())

            new = ["--owner", "Dana", "--claude-key", "none"]
            spec = retry(new, name="demo-2", pack={"owner": {"name": "Dana"}})
            self.assertEqual((spec["name"], spec["setupArgs"], spec["tracker"]), ("demo-2", new, {"type": "github"}))
            made = retry(new, name=None, kind="create", starterKind="builtin")
            self.assertEqual((made["name"], made["setupArgs"]), ("demo", [*new, "--no-tests"]))
            # A CLI on its own login takes a new key answer: setup checks its routes again.
            self.assertEqual(retry(new, host={"claudeProxy": {"kind": "subscription"}})["setupArgs"], new)
            # A value that starts with -- is a value, as setup reads it.
            dashed = ["--owner", "--team", "--claude-key"]
            self.assertEqual(retry([*dashed, "none"], setupArgs=[*dashed, "/gone"], pack={"owner": {"name": "x"}})["setupArgs"], [*dashed, "none"])
            # The tracker of a new GitHub project goes with its new name; another repository does not. The account is the
            # one on the tracker's host.
            for owner, moved in (("me", "me/demo-2"), ("team", "team/demo")):
                tracker = {"type": "github", "host": "ghe.example.com", "repo": f"{owner}/demo"}
                accounts = {"ghe.example.com": {"account": "me"}}
                with mock.patch.object(project, "_github_options", side_effect=lambda host=None, by_host=accounts: by_host.get(host, {"account": None})):
                    spec = retry(new, name="demo-2", kind="create", check="failed", home="github", tracker=tracker, checkTracker=tracker)
                self.assertEqual((spec["tracker"]["repo"], spec["checkTracker"]["repo"]), (moved, moved))
            api = {"claudeProxy": {"kind": "api", "roles": {"builder": "api", "reviewer": "subscription"}}}
            with self.assertRaisesRegex(project._UsageError, "null for setupArgs"):
                retry(None)
            for said, call in {
                "--owner": lambda: retry(["--owner", "Lee", "--claude-key", "none"], pack={"owner": {"name": "Dana"}}),
                "setup wrote --owner in": lambda: retry(["--owner", "--crew"], setupArgs=["--owner", "--team"], pack={"owner": {"name": "--team"}}),
                "--claude-key": lambda: retry(new, host=api),
                "--builder-route": lambda: retry([*old, "--builder-route", "subscription"], setupArgs=[*old, "--builder-route", "api"], host=api),
                "setup step is done": lambda: retry(new, setup="done"),
                "name of a new project": lambda: retry(new, name="demo-2", kind="create"),
                "keep that name": lambda: retry(new, name="demo-2", host={"records": [{"main": repo, "repo": "demo"}]}),
            }.items():
                with self.subTest(said=said), self.assertRaisesRegex(project.ProjectError, said):
                    call()

    def test_validate_add_and_create_handle_reviewed(self):
        # Bug caught: _validate-add or _validate-create dropped or rejected valid reviewed, or accepted invalid reviewed.
        sha = "c" * 40
        with tempfile.TemporaryDirectory() as tmp:
            repo = os.path.join(tmp, "repo")
            os.mkdir(repo)
            ans = os.path.join(tmp, "answers.json")
            with open(ans, "w", encoding="utf-8") as fh:
                json.dump({"reviewed": {"commit": sha, "commands": False}}, fh)
            with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                rc = project._cmd_validate_add([repo, "--answers", ans])
            self.assertEqual(rc, 0)
            self.assertEqual(json.loads(out.getvalue())["reviewed"], {"commit": sha, "commands": False})
            with mock.patch("sys.stdout", new_callable=io.StringIO) as out:
                rc = project._cmd_validate_create([
                    "--name", "demo",
                    "--folder", os.path.join(tmp, "new-demo"),
                    "--starter", "empty",
                    "--home", "local",
                    "--answers", ans,
                ])
            self.assertEqual(rc, 0)
            self.assertEqual(json.loads(out.getvalue())["reviewed"], {"commit": sha, "commands": False})
            with open(ans, "w", encoding="utf-8") as fh:
                json.dump({"reviewed": {"commit": "short", "commands": True}}, fh)
            with self.assertRaises(project._UsageError):
                project._cmd_validate_add([repo, "--answers", ans])
            with self.assertRaises(project._UsageError):
                project._cmd_validate_create([
                    "--name", "demo",
                    "--folder", os.path.join(tmp, "new-demo"),
                    "--starter", "empty",
                    "--home", "local",
                    "--answers", ans,
                ])

    def test_has_pack_commands_and_saved_state_and_ignore_tracker(self):
        # Bug caught: E1/E2/E4 helpers misclassified packs with no commands, rejected tracker-only removal on create,
        # or accepted a changed commit, tampered pack bytes, or malformed saved state file.
        with tempfile.TemporaryDirectory() as tmp:
            repo = os.path.join(tmp, "repo")
            os.mkdir(repo)

            def git(*args):
                return subprocess.check_output(["git", "-C", repo, *args], text=True).strip()

            git("init", "-q", "-b", "main")
            git("config", "user.name", "Test")
            git("config", "user.email", "test@example.com")
            self.assertFalse(projectreview.has_pack_commands(repo))
            pack_dir = os.path.join(repo, ".conveyor")
            os.mkdir(pack_dir)
            pack_path = os.path.join(pack_dir, "project.json")
            with open(pack_path, "w", encoding="utf-8") as fh:
                json.dump({"owner": {"name": "Dana"}, "tracker": {"type": "local"}, "lint": {"commands": []}}, fh)
            self.assertFalse(projectreview.has_pack_commands(repo))
            with open(pack_path, "w", encoding="utf-8") as fh:
                json.dump(
                    {
                        "owner": {"name": "Dana"},
                        "tracker": {"type": "local"},
                        "lint": {"commands": [{"files": ["*.py"], "run": "ruff check {files}"}]},
                    },
                    fh,
                )
            self.assertTrue(projectreview.has_pack_commands(repo))
            git("add", ".conveyor/project.json")
            git("commit", "-q", "-m", "pack")
            state = projectreview.read_reviewed_state(repo)
            assert state is not None
            state_path = os.path.join(tmp, "reviewed-state.json")
            with open(state_path, "w", encoding="utf-8") as fh:
                json.dump(state, fh)
            self.assertEqual(projectreview.verify_saved_state(repo, state_path), (True, ""))
            with open(pack_path, "w", encoding="utf-8") as fh:
                json.dump(
                    {
                        "owner": {"name": "Dana"},
                        "lint": {"commands": [{"files": ["*.py"], "run": "ruff check {files}"}]},
                    },
                    fh,
                )
            self.assertEqual(projectreview.verify_saved_state(repo, state_path), (False, projectreview.CHANGED_MSG))
            self.assertEqual(projectreview.verify_pack_matches_head_ignore_tracker(repo), (True, ""))
            with open(pack_path, "w", encoding="utf-8") as fh:
                json.dump(
                    {
                        "owner": {"name": "Dana"},
                        "lint": {"commands": [{"files": ["*.py"], "run": "evil"}]},
                    },
                    fh,
                )
            self.assertEqual(
                projectreview.verify_pack_matches_head_ignore_tracker(repo), (False, projectreview.CHANGED_MSG)
            )
            with open(pack_path, "w", encoding="utf-8") as fh:
                fh.write("{not json")
            self.assertTrue(projectreview.has_pack_commands(repo))
            bad_state = os.path.join(tmp, "bad-state.json")
            with open(bad_state, "w", encoding="utf-8") as fh:
                json.dump({**state, "extra": 1}, fh)
            self.assertEqual(projectreview.verify_saved_state(repo, bad_state), (False, projectreview.CHANGED_MSG))


if __name__ == "__main__":
    unittest.main()

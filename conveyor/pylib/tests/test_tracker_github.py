# SPDX-License-Identifier: Apache-2.0
# unit: conveyor/pylib/forge/github.py
# unit: conveyor/pylib/tracker/github.py
# unit: conveyor/pylib/tracker/__init__.py
# unit: conveyor/pylib/tracker/__main__.py
# unit: conveyor/pylib/tracker/cli.py
"""Unit tests for GitHub/GHES Tracker and Forge drivers, factory, and bridge CLI."""
from __future__ import annotations

import contextlib
import io
import json
import os
import subprocess
import tempfile
import unittest
from unittest import mock

from pylib.forge import github as forge_github
from pylib.forge.base import ForgeError
from pylib.tracker import __main__ as tracker_main
from pylib.tracker import auth as tracker_auth
from pylib.tracker import cli, get_forge, get_tracker, resolve_tracker_config
from pylib.tracker.base import CAPABILITY_KEYS, TrackerError
from pylib.tracker.github import GitHubTracker


def _completed(stdout: str = "", stderr: str = "", returncode: int = 0) -> subprocess.CompletedProcess[str]:
    return subprocess.CompletedProcess(args=["gh"], returncode=returncode, stdout=stdout, stderr=stderr)


class GitHubHostAndEnvTests(unittest.TestCase):
    def test_host_validation_and_env_precedence(self):
        # Bug caught: invalid GHES hostnames accepted, or ambient GH_HOST overriding configured tracker.host.
        self.assertEqual(forge_github.resolve_host(None, {}), "github.com")
        self.assertEqual(forge_github.resolve_host(None, {"GH_HOST": "GHE.Corp.Example.COM"}), "ghe.corp.example.com")
        self.assertEqual(
            forge_github.resolve_host("git.corp.example.com", {"GH_HOST": "other.example.com"}),
            "git.corp.example.com",
        )
        self.assertEqual(
            forge_github.gh_env("git.corp.example.com", {"PATH": "/usr/bin"})["GH_HOST"],
            "git.corp.example.com",
        )
        self.assertNotIn("GH_HOST", forge_github.gh_env("github.com", {"PATH": "/usr/bin"}))
        self.assertEqual(
            forge_github.gh_env("github.com", {"GH_HOST": "wrong.example.com"})["GH_HOST"],
            "github.com",
        )
        for bad in (
            "https://git.corp.example.com",
            "git.corp.example.com:8443",
            "git.corp.example.com/path",
            "bad host",
            "a..b.example.com",
            "x" * 254,
        ):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                forge_github.validate_host(bad)

    def test_detect_repo_requires_matching_host_and_two_segments(self):
        # Bug caught: GHES repo detection failing on hosts without 'github'/'ghe' label, or accepting wrong host.
        with mock.patch("pylib.local_checkout._run", return_value="https://git.corp.example.com/Acme/App.git"):
            self.assertEqual(forge_github.detect_repo(host="git.corp.example.com"), "acme/app")
            self.assertIsNone(forge_github.detect_repo(host="github.com"))
        with mock.patch("pylib.local_checkout._run", return_value="https://git.corp.example.com/grp/sub/app.git"):
            self.assertIsNone(forge_github.detect_repo(host="git.corp.example.com"))

    def test_factory_resolution_and_unimplemented_refusal(self):
        # Bug caught: get_tracker/get_forge ignoring tracker.host/forge=none or silently returning wrong driver.
        cfg = resolve_tracker_config(
            {"type": "github", "host": "git.corp.example.com", "repo": "Acme/App"},
            repo_root="/tmp/none",
            env={"GH_HOST": "ignored.example.com"},
        )
        self.assertEqual(cfg["host"], "git.corp.example.com")
        tracker = get_tracker(
            {"type": "github", "host": "git.corp.example.com", "repo": "Acme/App"},
            repo_root="/tmp/none",
            env={},
        )
        self.assertIsInstance(tracker, GitHubTracker)
        self.assertIsNone(
            get_forge({"type": "github", "host": "git.corp.example.com", "forge": "none"}, repo_root="/tmp/none")
        )
        with self.assertRaises(TrackerError):
            get_tracker({"type": "unknown"}, repo_root="/tmp/none")
        with self.assertRaises(TrackerError):
            get_tracker({"type": "github", "host": "https://bad.example.com"}, repo_root="/tmp/none")


class GitHubTrackerDriverTests(unittest.TestCase):
    def setUp(self):
        self.calls: list[tuple[list[str], dict[str, str], str | None]] = []

    def _make_tracker(self, handler, *, host="git.corp.example.com", repo="acme/app"):
        def fake_run(cmd, cwd=None, env=None, capture_output=True, text=True, timeout=None, check=False, **kw):
            self.calls.append((list(cmd), dict(env or {}), kw.get("input")))
            return handler(list(cmd), kw.get("input"))

        patcher = mock.patch("pylib.forge.github.subprocess.run", side_effect=fake_run)
        patcher.start()
        self.addCleanup(patcher.stop)
        return GitHubTracker(host=host, repo=repo, env={"PATH": "/usr/bin"})

    def test_capabilities_keys_and_url_normalization(self):
        # Bug caught: GitHubTracker missing CAPABILITY_KEYS flags or emitting github.com URL for a GHES host.
        tracker = self._make_tracker(lambda _cmd, _inp: _completed(""))
        caps = tracker.capabilities()
        self.assertEqual(tuple(caps.keys()), CAPABILITY_KEYS)
        self.assertTrue(all(caps.values()))
        self.assertEqual(tracker.issue_url("#42"), "https://git.corp.example.com/acme/app/issues/42")
        with self.assertRaises(ValueError):
            tracker.issue_url(0)

    def test_reach_check_propagates_gh_host_and_never_leaks_token(self):
        # Bug caught: reach_check leaking raw gh auth token or missing repo/labels/visibility checks.
        secret = "gho_super_secret_token_9999"

        def handler(cmd, _inp):
            if cmd[1:3] == ["auth", "token"]:
                return _completed(stdout=secret + "\n")
            if cmd[1:3] == ["repo", "view"]:
                return _completed(stdout=json.dumps({"nameWithOwner": "acme/app", "visibility": "PRIVATE"}))
            if cmd[1:3] == ["label", "list"]:
                return _completed(stdout=json.dumps([{"name": "bug"}]))
            return _completed(returncode=1, stderr=f"unexpected {cmd}")

        tracker = self._make_tracker(handler)
        res = tracker.reach_check()
        self.assertTrue(res["ok"])
        self.assertEqual(res["visibility"], "private")
        self.assertNotIn(secret, json.dumps(res))
        self.assertEqual(len(self.calls), 3)
        for _cmd, env, _inp in self.calls:
            self.assertEqual(env.get("GH_HOST"), "git.corp.example.com")

    def test_reach_check_fails_when_auth_or_labels_fail(self):
        # Bug caught: reach_check reporting ok=True when auth token or label read fails.
        def bad_auth(cmd, _inp):
            return _completed(returncode=1, stderr="not logged in")

        res = self._make_tracker(bad_auth).reach_check()
        self.assertFalse(res["ok"])
        self.assertEqual(res["checks"][0]["name"], "auth")
        self.assertFalse(res["checks"][0]["ok"])

        def bad_labels(cmd, _inp):
            if cmd[1:3] == ["auth", "token"]:
                return _completed(stdout="tok\n")
            if cmd[1:3] == ["repo", "view"]:
                return _completed(stdout=json.dumps({"nameWithOwner": "acme/app", "visibility": "PUBLIC"}))
            return _completed(returncode=1, stderr="forbidden")

        res2 = self._make_tracker(bad_labels).reach_check()
        self.assertFalse(res2["ok"])
        labels_check = next(c for c in res2["checks"] if c["name"] == "labels")
        self.assertFalse(labels_check["ok"])

    def test_list_issues_pagination_and_editor_body_guard(self):
        # Bug caught: authorAssociation passed to `gh issue list`, or editor credited for a mismatched body.
        def handler(cmd, _inp):
            if cmd[1:3] == ["issue", "list"]:
                self.assertNotIn("authorAssociation", cmd[cmd.index("--json") + 1].split(","))
                return _completed(
                    stdout=json.dumps([
                        {"number": 1, "title": "One", "body": "same", "labels": [], "stateReason": None},
                        {"number": 2, "title": "Two", "body": "old", "labels": [], "stateReason": "REOPENED"},
                    ])
                )
            if cmd[1:3] == ["api", "graphql"]:
                return _completed(
                    stdout=json.dumps({
                        "data": {
                            "repository": {
                                "nameWithOwner": "acme/app",
                                "issues": {
                                    "nodes": [
                                        {
                                            "number": 1,
                                            "body": "same",
                                            "authorAssociation": "OWNER",
                                            "author": {"login": "alice"},
                                            "editor": {"login": "bob"},
                                            "parent": {"number": 10, "repository": {"nameWithOwner": "acme/app"}},
                                            "subIssues": {
                                                "nodes": [
                                                    {
                                                        "number": 2,
                                                        "state": "OPEN",
                                                        "repository": {"nameWithOwner": "acme/app"},
                                                    }
                                                ]
                                            },
                                        },
                                        {
                                            "number": 2,
                                            "body": "new",
                                            "authorAssociation": "CONTRIBUTOR",
                                            "author": {"login": "carol"},
                                            "editor": {"login": "eve"},
                                            "parent": None,
                                            "subIssues": {"nodes": []},
                                        },
                                    ],
                                    "pageInfo": {"hasNextPage": False, "endCursor": None},
                                },
                            }
                        }
                    })
                )
            return _completed(returncode=1, stderr="unexpected")

        issues = self._make_tracker(handler).list_issues(state="open")
        self.assertEqual(issues[0]["key"], "#1")
        self.assertEqual(issues[0]["url"], "https://git.corp.example.com/acme/app/issues/1")
        self.assertEqual(issues[0]["editor"], "bob")
        self.assertEqual(issues[0]["repoOwner"], "acme")
        self.assertEqual(issues[0]["umbrella"], 10)
        self.assertEqual(issues[0]["parts"], [{"ref": "#2", "number": 2, "open": True}])
        self.assertEqual(issues[1]["key"], "#2")
        self.assertEqual(issues[1]["authorAssociation"], "CONTRIBUTOR")
        self.assertNotIn("editor", issues[1])

    def test_edit_history_subissues_and_rate_limit(self):
        # Bug caught: optional GraphQL/REST methods dropping userContentEdits, sub_issue_id, or rate-limit headers.
        def handler(cmd, _inp):
            text = " ".join(cmd)
            if "userContentEdits" in text:
                return _completed(
                    stdout=json.dumps({
                        "data": {
                            "repository": {
                                "issue": {
                                    "userContentEdits": {
                                        "totalCount": 1,
                                        "nodes": [
                                            {
                                                "editedAt": "2026-12-20T00:00:00Z",
                                                "deletedAt": None,
                                                "diff": "body",
                                                "editor": {"login": "alice"},
                                            }
                                        ],
                                    }
                                }
                            }
                        }
                    })
                )
            if "fullDatabaseId" in text:
                return _completed(
                    stdout=json.dumps({"data": {"repository": {"issue": {"fullDatabaseId": "6488700007"}}}})
                )
            if "sub_issues" in text:
                return _completed(stdout="{}")
            if "rateLimit" in text:
                return _completed(
                    stdout=(
                        "HTTP/2.0 200 OK\r\n"
                        "X-RateLimit-Remaining: 42\r\n"
                        "X-RateLimit-Reset: 1800000000\r\n"
                        "Retry-After: 15\r\n\r\n"
                        '{"data":{"rateLimit":{"remaining":42,"resetAt":"2027-01-01T00:00:00Z"}}}'
                    )
                )
            return _completed(returncode=1, stderr=f"unexpected {cmd}")

        tracker = self._make_tracker(handler)
        edits = tracker.edit_history(5)
        self.assertEqual(len(edits), 1)
        self.assertEqual(edits[0]["editor"]["login"], "alice")
        attached = tracker.attach_subissues(5, [7])
        self.assertEqual(attached, {"parent": "#5", "attached": ["#7"]})
        rl = tracker.rate_limit()
        self.assertEqual(rl["remaining"], 42)
        self.assertEqual(rl["resetAt"], "2027-01-01T00:00:00Z")
        self.assertEqual(rl["retryAfter"], 15)

    def test_rate_limit_errors_when_gh_fails_without_headers(self):
        # Bug caught: rate_limit() returning all-null values and exit 0 when gh failed with no token or bad body.
        def no_token(_cmd, _inp):
            return _completed(stdout="", stderr="no oauth token found", returncode=1)

        with self.assertRaises(TrackerError) as ctx:
            self._make_tracker(no_token).rate_limit()
        self.assertIn("no oauth token found", str(ctx.exception))

        def bad_body_ok_exit(_cmd, _inp):
            return _completed(stdout="HTTP/2.0 200 OK\r\n\r\n<html>bad gateway</html>", returncode=0)

        with self.assertRaises(TrackerError):
            self._make_tracker(bad_body_ok_exit).rate_limit()

        def limited_nonzero(_cmd, _inp):
            return _completed(
                stdout=(
                    "HTTP/2.0 403 Forbidden\r\n"
                    "X-RateLimit-Remaining: 0\r\n"
                    "X-RateLimit-Reset: 1800000000\r\n"
                    "Retry-After: 60\r\n\r\n"
                    '{"data":null,"errors":[{"message":"API rate limit exceeded"}]}'
                ),
                stderr="API rate limit exceeded",
                returncode=1,
            )

        rl = self._make_tracker(limited_nonzero).rate_limit()
        self.assertEqual(rl["remaining"], 0)
        self.assertEqual(rl["resetEpoch"], 1800000000)
        self.assertEqual(rl["retryAfter"], 60)


class GitHubForgeAndBridgeTests(unittest.TestCase):
    def test_forge_operations_and_error_handling(self):
        # Bug caught: GitHubForge PR/status/release commands dropping GH_HOST or accepting invalid merge method.
        seen: list[tuple[list[str], str | None]] = []

        def fake_run(cmd, cwd=None, env=None, capture_output=True, text=True, timeout=None, check=False, **kw):
            seen.append((list(cmd), env.get("GH_HOST") if env else None))
            text_cmd = " ".join(cmd)
            if cmd[1:3] == ["repo", "view"]:
                return _completed(stdout=json.dumps({"visibility": "INTERNAL"}))
            if "mergeCommitAllowed" in text_cmd:
                return _completed(stdout=json.dumps({"data": {"repository": {"mergeCommitAllowed": True}}}))
            if cmd[1:3] == ["pr", "create"]:
                return _completed(stdout="https://git.corp.example.com/acme/app/pull/12\n")
            if cmd[1:3] == ["pr", "merge"]:
                return _completed(stdout="")
            if "statuses" in text_cmd and "-X" not in cmd:
                return _completed(stdout=json.dumps([{"state": "success", "context": "ci"}]))
            if "statuses" in text_cmd and "-X" in cmd:
                return _completed(stdout=json.dumps({"state": "success", "context": "conveyor/release-suite"}))
            if cmd[1:3] == ["release", "create"]:
                return _completed(stdout="https://git.corp.example.com/acme/app/releases/tag/v1.0.0\n")
            return _completed(returncode=1, stderr="unexpected")

        with mock.patch("pylib.forge.github.subprocess.run", side_effect=fake_run):
            forge = forge_github.GitHubForge(host="git.corp.example.com", repo="acme/app", env={"PATH": "/usr/bin"})
            self.assertEqual(forge.repo_visibility(), "private")
            self.assertTrue(forge.merge_commit_allowed())
            pr = forge.pr_create(title="T", body="B", head="feat", base="main")
            self.assertEqual(pr["number"], 12)
            self.assertTrue(forge.pr_merge(12, method="squash", head="a" * 40)["merged"])
            self.assertEqual(seen[-1][0][-2:], ["--match-head-commit", "a" * 40])
            self.assertEqual(forge.commit_status_get("abc123")[0]["state"], "success")
            self.assertEqual(
                forge.commit_status_set("abc123", state="success", context="conveyor/release-suite")["state"],
                "success",
            )
            self.assertEqual(forge.release_create("v1.0.0", notes="notes")["tag"], "v1.0.0")
            with self.assertRaises(ValueError):
                forge.pr_merge(12, method="fast-forward")
            with self.assertRaises(ForgeError):
                forge.pr_view(99)
        self.assertTrue(all(host == "git.corp.example.com" for _cmd, host in seen))

    def test_bridge_main_refuses_unknown_op_and_wires_cli_test(self):
        # Bug caught: __main__ allowing arbitrary getattr calls or cli.py skipping reach_check on GitHub configs.
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            rc = tracker_main.main(["call", "__init__"])
        self.assertEqual(rc, 2)
        self.assertIn("unknown tracker op", err.getvalue())

        with tempfile.TemporaryDirectory() as tmp:
            os.makedirs(os.path.join(tmp, ".conveyor"), exist_ok=True)
            with open(os.path.join(tmp, ".conveyor", "project.json"), "w", encoding="utf-8") as f:
                json.dump({"tracker": {"type": "github", "host": "git.corp.example.com", "repo": "acme/app"}}, f)
            subprocess.run(["git", "init", "-q", tmp], check=True)
            orig = os.getcwd()
            os.chdir(tmp)
            try:
                real_run = subprocess.run

                def fake_run(cmd, *args, **kw):
                    if cmd[0] != "gh":
                        return real_run(cmd, *args, **kw)
                    if cmd[1:3] == ["auth", "token"]:
                        return _completed(stdout="gho_hidden\n")
                    if cmd[1:3] == ["repo", "view"]:
                        return _completed(stdout=json.dumps({"nameWithOwner": "acme/app", "visibility": "PRIVATE"}))
                    if cmd[1:3] == ["label", "list"]:
                        return _completed(stdout=json.dumps([{"name": "P1"}]))
                    return _completed(returncode=1, stderr="unexpected")

                out, err2 = io.StringIO(), io.StringIO()
                with (
                    mock.patch("pylib.forge.github.subprocess.run", side_effect=fake_run),
                    contextlib.redirect_stdout(out),
                    contextlib.redirect_stderr(err2),
                ):
                    rc = cli.main(["test", "--json"])
                self.assertEqual(rc, 0, err2.getvalue())
                data = json.loads(out.getvalue())
                self.assertTrue(data["ok"])
                self.assertEqual(data["host"], "git.corp.example.com")
                self.assertEqual(data["visibility"], "private")
                self.assertNotIn("gho_hidden", out.getvalue())
            finally:
                os.chdir(orig)

    def test_cli_test_honors_pack_remote_over_origin(self):
        # Bug caught: cli._driver_reach dropping pack.remote so `tracker test` probed origin fork instead of upstream.
        with tempfile.TemporaryDirectory() as tmp:
            os.makedirs(os.path.join(tmp, ".conveyor"), exist_ok=True)
            with open(os.path.join(tmp, ".conveyor", "project.json"), "w", encoding="utf-8") as f:
                json.dump({"remote": "upstream", "tracker": {"type": "github", "host": "git.corp.example.com"}}, f)
            subprocess.run(["git", "init", "-q", tmp], check=True)
            subprocess.run(
                ["git", "-C", tmp, "remote", "add", "origin", "https://git.corp.example.com/me/fork.git"], check=True
            )
            subprocess.run(
                ["git", "-C", tmp, "remote", "add", "upstream", "https://git.corp.example.com/corp/real.git"],
                check=True,
            )
            orig = os.getcwd()
            os.chdir(tmp)
            try:
                real_run = subprocess.run
                seen_repo_args: list[list[str]] = []

                def fake_run(cmd, *args, **kw):
                    if cmd[0] != "gh":
                        return real_run(cmd, *args, **kw)
                    if cmd[1:3] == ["auth", "token"]:
                        return _completed(stdout="gho_hidden\n")
                    if cmd[1:3] == ["repo", "view"]:
                        seen_repo_args.append(list(cmd))
                        return _completed(stdout=json.dumps({"nameWithOwner": "corp/real", "visibility": "PRIVATE"}))
                    if cmd[1:3] == ["label", "list"]:
                        return _completed(stdout=json.dumps([{"name": "P1"}]))
                    return _completed(returncode=1, stderr="unexpected")

                out, err2 = io.StringIO(), io.StringIO()
                with (
                    mock.patch("pylib.forge.github.subprocess.run", side_effect=fake_run),
                    contextlib.redirect_stdout(out),
                    contextlib.redirect_stderr(err2),
                ):
                    rc = cli.main(["test", "--json"])
                self.assertEqual(rc, 0, err2.getvalue())
                data = json.loads(out.getvalue())
                self.assertEqual(data["repo"], "corp/real")
                self.assertEqual(seen_repo_args[0][3], "corp/real")
            finally:
                os.chdir(orig)


class GitHubAuthRefTests(unittest.TestCase):
    def _init_project(self, tmp: str, tracker: dict[str, object], *, remote_url: str = "https://github.com/acme/app.git") -> tuple[str, str]:
        repo = os.path.join(tmp, "repo")
        xdg = os.path.join(tmp, "xdg")
        os.makedirs(os.path.join(repo, ".conveyor"), exist_ok=True)
        os.makedirs(xdg, exist_ok=True)
        subprocess.run(["git", "init", "-q", repo], check=True)
        subprocess.run(["git", "-C", repo, "remote", "add", "origin", remote_url], check=True)
        with open(os.path.join(repo, ".conveyor", "project.json"), "w", encoding="utf-8") as fh:
            json.dump({"tracker": tracker}, fh)
        return repo, xdg

    def _fake_gh_recorder(self, recorded: list[tuple[list[str], dict[str, str]]]):
        real_run = subprocess.run

        def fake_run(cmd, *args, **kw):
            if cmd[0] != "gh":
                return real_run(cmd, *args, **kw)
            recorded.append((list(cmd), dict(kw.get("env") or {})))
            if cmd[1:3] == ["api", "user"]:
                return _completed(stdout="bot-account\n")
            if cmd[1:3] == ["repo", "view"]:
                return _completed(stdout=json.dumps({"nameWithOwner": "acme/app", "visibility": "PRIVATE"}))
            if cmd[1:3] == ["label", "list"]:
                return _completed(stdout=json.dumps([{"name": "P1"}]))
            if cmd[1:3] == ["issue", "list"]:
                return _completed(stdout=json.dumps([{"number": 7, "title": "One", "body": "b", "labels": []}]))
            if cmd[1:3] == ["pr", "list"]:
                return _completed(stdout=json.dumps([{"number": 12, "title": "PR", "state": "OPEN"}]))
            return _completed(returncode=1, stderr=f"unexpected {cmd}")

        return fake_run

    def test_no_remote_disables_forge_but_issue_list_targets_configured_repo(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo, _ = self._init_project(tmp, {"type": "github", "repo": "issues/board"})
            subprocess.run(["git", "-C", repo, "remote", "remove", "origin"], check=True)
            self.assertIsNone(get_forge(repo_root=repo, env={}))
            recorded = []
            with mock.patch("pylib.forge.github.subprocess.run", side_effect=self._fake_gh_recorder(recorded)):
                tracker = get_tracker(repo_root=repo, env={})
                assert isinstance(tracker, GitHubTracker)
                tracker.list_issues(state="open", include_metadata=False)
            cmd, _env = recorded[0]
            self.assertEqual(cmd[cmd.index("--repo") + 1], "issues/board")

    def test_saved_token_auth_ref_used_by_tracker_forge_and_cli_test(self):
        # Bug caught: get_tracker/get_forge dropped tracker.authRef so GitHub calls used the machine gh login.
        saved_tok = "ghp_saved_profile_secret_1111"
        with tempfile.TemporaryDirectory() as tmp:
            repo, xdg = self._init_project(tmp, {"type": "github", "repo": "acme/app", "authRef": "gh-saved"})
            tracker_auth.set_ref(
                "gh-saved", tracker_type="github", method="token", token=saved_tok, path=tracker_auth.auth_path({"XDG_CONFIG_HOME": xdg})
            )
            recorded: list[tuple[list[str], dict[str, str]]] = []
            base_env = {"XDG_CONFIG_HOME": xdg, "PATH": os.environ.get("PATH", ""), "GH_ENTERPRISE_TOKEN": "ambient-ent"}
            with mock.patch("pylib.forge.github.subprocess.run", side_effect=self._fake_gh_recorder(recorded)):
                tr = get_tracker(repo_root=repo, env=base_env)
                fg = get_forge(repo_root=repo, env=base_env)
                self.assertIsInstance(tr, GitHubTracker)
                self.assertIsInstance(fg, forge_github.GitHubForge)
                assert isinstance(tr, GitHubTracker) and isinstance(fg, forge_github.GitHubForge)
                self.assertEqual(tr.list_issues(state="open", include_metadata=False)[0]["key"], "#7")
                self.assertEqual(fg.pr_list(state="open")[0]["number"], 12)
                for cmd, env in recorded:
                    self.assertNotIn(saved_tok, " ".join(cmd))
                    self.assertEqual(env.get("GH_TOKEN"), saved_tok)
                    self.assertNotIn("GH_ENTERPRISE_TOKEN", env)

                orig = os.getcwd()
                os.chdir(repo)
                try:
                    out, err = io.StringIO(), io.StringIO()
                    with (
                        mock.patch.dict(os.environ, base_env, clear=True),
                        contextlib.redirect_stdout(out),
                        contextlib.redirect_stderr(err),
                    ):
                        rc = cli.main(["test", "--json"])
                finally:
                    os.chdir(orig)
                self.assertEqual(rc, 0, err.getvalue())
                self.assertNotIn(saved_tok, out.getvalue() + err.getvalue())
                data = json.loads(out.getvalue())
                self.assertTrue(data["ok"])
                auth_c = next(c for c in data["checks"] if c["name"] == "auth")
                self.assertEqual(auth_c["login"], "bot-account")
                self.assertTrue(any(c[1:3] == ["api", "user"] for c, _e in recorded))

    def test_ghes_token_and_env_auth_ref_scope_token_vars(self):
        # Bug caught: GHES authRef used GH_TOKEN instead of GH_ENTERPRISE_TOKEN, or env authRef ignored envVar.
        ghes_tok = "ghp_ghes_profile_secret_2222"
        env_tok = "ghp_env_profile_secret_3333"
        with tempfile.TemporaryDirectory() as tmp:
            repo, xdg = self._init_project(tmp, {"type": "github", "repo": "acme/app"})
            store = tracker_auth.auth_path({"XDG_CONFIG_HOME": xdg})
            tracker_auth.set_ref("gh-ghes", tracker_type="github", method="token", host="git.corp.example.com", token=ghes_tok, path=store)
            tracker_auth.set_ref("gh-env", tracker_type="github", method="env", env_var="MY_GH_TOK", path=store)
            recorded: list[tuple[list[str], dict[str, str]]] = []
            with mock.patch("pylib.forge.github.subprocess.run", side_effect=self._fake_gh_recorder(recorded)):
                ghes_env = {"XDG_CONFIG_HOME": xdg, "PATH": os.environ.get("PATH", ""), "GH_TOKEN": "ambient-com"}
                ghes_tr = get_tracker({"type": "github", "host": "git.corp.example.com", "repo": "acme/app", "authRef": "gh-ghes"}, repo_root=repo, env=ghes_env)
                self.assertEqual(ghes_tr.auth_status()["login"], "bot-account")
                self.assertEqual(recorded[0][1].get("GH_ENTERPRISE_TOKEN"), ghes_tok)
                self.assertNotIn("GH_TOKEN", recorded[0][1])

                recorded.clear()
                env_env = {"XDG_CONFIG_HOME": xdg, "PATH": os.environ.get("PATH", ""), "MY_GH_TOK": env_tok}
                env_fg = get_forge({"type": "github", "repo": "acme/app", "authRef": "gh-env"}, repo_root=repo, env=env_env)
                self.assertIsInstance(env_fg, forge_github.GitHubForge)
                assert isinstance(env_fg, forge_github.GitHubForge)
                self.assertEqual(env_fg.pr_list(state="open")[0]["number"], 12)
                self.assertEqual(recorded[0][1].get("GH_TOKEN"), env_tok)

    def test_invalid_missing_mismatched_and_refused_auth_ref_fails_without_fallback(self):
        # Bug caught: missing/mismatched/refused authRef silently fell back to gh login, hid profile name, or leaked token.
        bad_tok = "ghp_bad_secret_token_9876"
        with tempfile.TemporaryDirectory() as tmp:
            repo, xdg = self._init_project(tmp, {"type": "github", "repo": "acme/app", "authRef": "gh-missing"})
            store = tracker_auth.auth_path({"XDG_CONFIG_HOME": xdg})
            tracker_auth.set_ref("gh-bad", tracker_type="github", method="token", token=bad_tok, path=store)
            tracker_auth.set_ref("gh-gl", tracker_type="gitlab", method="token", token="gl-tok", path=store)
            tracker_auth.set_ref("gh-other-host", tracker_type="github", method="token", host="ghe.example.com", token="x", path=store)
            tracker_auth.set_ref("gh-unset-env", tracker_type="github", method="env", env_var="NO_SUCH_GH_VAR", path=store)
            calls: list[tuple[list[str], dict[str, str]]] = []
            real_run = subprocess.run

            def fake_run(cmd, *args, **kw):
                if cmd[0] != "gh":
                    return real_run(cmd, *args, **kw)
                calls.append((list(cmd), dict(kw.get("env") or {})))
                return _completed(returncode=1, stderr=f"HTTP 401 Bad credentials for {bad_tok}")

            base_env = {"XDG_CONFIG_HOME": xdg, "PATH": os.environ.get("PATH", "")}
            with mock.patch("pylib.forge.github.subprocess.run", side_effect=fake_run):
                for ref in ("gh-missing", "gh-gl", "gh-other-host", "gh-unset-env"):
                    with self.subTest(ref=ref):
                        tr = get_tracker({"type": "github", "repo": "acme/app", "authRef": ref}, repo_root=repo, env=base_env)
                        self.assertIsInstance(tr, GitHubTracker)
                        assert isinstance(tr, GitHubTracker)
                        with self.assertRaises(TrackerError) as ctx:
                            tr.list_issues(state="open", include_metadata=False)
                        self.assertIn(ref, str(ctx.exception))
                        st = tr.auth_status()
                        self.assertFalse(st["ok"])
                        self.assertIn(ref, st["detail"])
                        self.assertEqual(calls, [])

                # Refused token calls gh once with bad_tok, fails naming profile, redacts token, and never falls back.
                bad_tr = get_tracker({"type": "github", "repo": "acme/app", "authRef": "gh-bad"}, repo_root=repo, env=base_env)
                st = bad_tr.auth_status()
                self.assertFalse(st["ok"])
                self.assertEqual(st["authRef"], "gh-bad")
                self.assertIn("gh-bad", st["detail"])
                self.assertNotIn(bad_tok, json.dumps(st))
                self.assertEqual(len(calls), 1)
                self.assertEqual(calls[0][1].get("GH_TOKEN"), bad_tok)

                bad_fg = get_forge({"type": "github", "repo": "acme/app", "authRef": "gh-bad"}, repo_root=repo, env=base_env)
                self.assertIsInstance(bad_fg, forge_github.GitHubForge)
                assert isinstance(bad_fg, forge_github.GitHubForge)
                with self.assertRaises(ForgeError) as fctx:
                    bad_fg.pr_list()
                self.assertIn("gh-bad", str(fctx.exception))
                self.assertNotIn(bad_tok, str(fctx.exception))

    def test_no_auth_ref_and_cli_method_keep_existing_behavior(self):
        # Bug caught: authRef changes altered calls for projects with no authRef or broke method=cli live check.
        with tempfile.TemporaryDirectory() as tmp:
            repo, xdg = self._init_project(tmp, {"type": "github", "repo": "acme/app"})
            tracker_auth.set_ref("gh-cli", tracker_type="github", method="cli", path=tracker_auth.auth_path({"XDG_CONFIG_HOME": xdg}))
            calls: list[tuple[list[str], dict[str, str]]] = []
            real_run = subprocess.run

            def fake_run(cmd, *args, **kw):
                if cmd[0] != "gh":
                    return real_run(cmd, *args, **kw)
                calls.append((list(cmd), dict(kw.get("env") or {})))
                if cmd[1:3] == ["auth", "token"]:
                    return _completed(stdout="gho_cli_tok\n")
                if cmd[1:3] == ["api", "user"]:
                    return _completed(stdout="cli-user\n")
                if cmd[1:3] == ["repo", "view"]:
                    return _completed(stdout=json.dumps({"nameWithOwner": "acme/app", "visibility": "PRIVATE"}))
                if cmd[1:3] == ["label", "list"]:
                    return _completed(stdout=json.dumps([]))
                return _completed(returncode=1, stderr="unexpected")

            base_env = {"XDG_CONFIG_HOME": xdg, "PATH": os.environ.get("PATH", "")}
            with mock.patch("pylib.forge.github.subprocess.run", side_effect=fake_run):
                res = get_tracker(repo_root=repo, env=base_env).reach_check()
                self.assertTrue(res["ok"])
                self.assertEqual([c[1:3] for c, _e in calls], [["auth", "token"], ["repo", "view"], ["label", "list"]])
                for _c, env in calls:
                    self.assertNotIn("GH_TOKEN", env)
                    self.assertNotIn("GH_ENTERPRISE_TOKEN", env)

                calls.clear()
                res_cli = get_tracker({"type": "github", "repo": "acme/app", "authRef": "gh-cli"}, repo_root=repo, env=base_env).reach_check()
                self.assertTrue(res_cli["ok"])
                self.assertEqual([c[1:3] for c, _e in calls], [["api", "user"], ["repo", "view"], ["label", "list"]])


    def test_snapshot_gh_uses_auth_ref_when_configured(self):
        # Bug caught: snapshot/issues.py and snapshot/healthin.py bypassed tracker.authRef on direct gh calls.
        from pylib.snapshot import healthin as snap_healthin
        from pylib.snapshot import issues as snap_issues

        tok = "ghp_snap_secret_4444"
        with tempfile.TemporaryDirectory() as tmp:
            repo, xdg = self._init_project(tmp, {"type": "github", "repo": "acme/app", "authRef": "gh-snap"})
            tracker_auth.set_ref("gh-snap", tracker_type="github", method="token", token=tok, path=tracker_auth.auth_path({"XDG_CONFIG_HOME": xdg}))
            seen: list[tuple[list[str], dict[str, str]]] = []
            real_run = subprocess.run

            def fake_run(cmd, *args, **kw):
                if cmd[0] != "gh":
                    return real_run(cmd, *args, **kw)
                seen.append((list(cmd), dict(kw.get("env") or {})))
                if cmd[1:3] == ["api", "user"]:
                    return _completed(stdout="snap-bot\n")
                return _completed(stdout="[]")

            class FakeFacts:
                main = repo
                github = ""

                def get(self, key):
                    return {"tracker.type": "github", "tracker.authRef": "gh-snap", "tracker.host": ""}.get(key)

            with (
                mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": xdg, "PATH": os.environ.get("PATH", "")}, clear=True),
                mock.patch("pylib.forge.github.subprocess.run", side_effect=fake_run),
            ):
                self.assertEqual(snap_issues.gh(FakeFacts(), ["issue", "list", "--json", "number"]), "[]")
                self.assertEqual(snap_healthin._ghjson(FakeFacts(), ["pr", "view", "12", "--json", "state"], 20), [])
                # Bug caught: ghok() ran a live network call for authRef, so a slow/down GitHub read as signed out.
                ok, why, _rd = snap_healthin.ghok(FakeFacts())
                self.assertTrue(ok, why)
                self.assertTrue(snap_healthin.ghreach(FakeFacts()))
            self.assertEqual(len(seen), 3)
            for _cmd, env in seen:
                self.assertEqual(env.get("GH_TOKEN"), tok)

            # With network down (gh fails), saved-token ghok() stays True while ghreach() returns False.
            def fail_run(cmd, *args, **kw):
                return _completed(returncode=1, stderr="network unreachable")

            with (
                mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": xdg, "PATH": os.environ.get("PATH", "")}, clear=True),
                mock.patch("pylib.forge.github.subprocess.run", side_effect=fail_run),
            ):
                ok, why, _rd = snap_healthin.ghok(FakeFacts())
                self.assertTrue(ok, why)
                self.assertFalse(snap_healthin.ghreach(FakeFacts()))

            # Missing authRef fails ghok() locally naming the profile without calling gh.
            class MissingFacts(FakeFacts):
                def get(self, key):
                    return {"tracker.type": "github", "tracker.authRef": "gh-missing", "tracker.host": ""}.get(key)

            called = []
            with (
                mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": xdg, "PATH": os.environ.get("PATH", "")}, clear=True),
                mock.patch("pylib.forge.github.subprocess.run", side_effect=lambda *a, **kw: called.append(a)),
            ):
                ok, why, _rd = snap_healthin.ghok(MissingFacts())
                self.assertFalse(ok)
                self.assertIn("gh-missing", why)
                self.assertEqual(called, [])

            # method=cli checks `gh auth token` locally with GH_HOST and no network call.
            tracker_auth.set_ref("gh-cli-loc", tracker_type="github", method="cli", path=tracker_auth.auth_path({"XDG_CONFIG_HOME": xdg}))
            cli_seen: list[list[str]] = []

            def cli_run(cmd, *args, **kw):
                cli_seen.append(list(cmd))
                return _completed(stdout="gho_local_tok\n")

            with mock.patch("pylib.forge.github.subprocess.run", side_effect=cli_run):
                ok, why = forge_github.auth_check_local(host="github.com", auth_ref="gh-cli-loc", env={"XDG_CONFIG_HOME": xdg})
                self.assertTrue(ok, why)
                self.assertEqual(cli_seen, [["gh", "auth", "token"]])

    def test_error_names_profile_when_name_appears_in_url(self):
        # Bug caught: substring check skipped (authRef 'github') when stderr already contained 'github' in a URL.
        from pylib.snapshot import issues as snap_issues

        tok = "ghp_sub_secret_7777"
        with tempfile.TemporaryDirectory() as tmp:
            repo, xdg = self._init_project(tmp, {"type": "github", "repo": "acme/app", "authRef": "github"})
            tracker_auth.set_ref(
                "github", tracker_type="github", method="token", token=tok, path=tracker_auth.auth_path({"XDG_CONFIG_HOME": xdg})
            )
            base_env = {"XDG_CONFIG_HOME": xdg, "PATH": os.environ.get("PATH", "")}
            gh_err = "HTTP 401: Bad credentials (https://api.github.com/graphql)"

            def fake_run(cmd, *args, **kw):
                return _completed(returncode=1, stderr=gh_err)

            class FakeFacts:
                main = repo
                github = ""

                def get(self, key):
                    return {"tracker.type": "github", "tracker.authRef": "github", "tracker.host": ""}.get(key)

            with (
                mock.patch.dict(os.environ, base_env, clear=True),
                mock.patch("pylib.forge.github.subprocess.run", side_effect=fake_run),
            ):
                tr = get_tracker({"type": "github", "repo": "acme/app", "authRef": "github"}, repo_root=repo, env=base_env)
                assert isinstance(tr, GitHubTracker)
                st = tr.auth_status()
                self.assertFalse(st["ok"])
                self.assertIn("authRef 'github'", st["detail"])
                with self.assertRaises(ForgeError) as fctx:
                    forge_github.GitHubForge(host="github.com", repo="acme/app", auth_ref="github", env=base_env).pr_list()
                self.assertIn("authRef 'github'", str(fctx.exception))
                with self.assertRaises(snap_issues.GhFailed) as sctx:
                    snap_issues.gh(FakeFacts(), ["issue", "list", "--json", "number"])
                self.assertIn("authRef 'github'", str(sctx.exception))
                err_buf = io.StringIO()
                with contextlib.redirect_stderr(err_buf):
                    rc = forge_github.main(["exec", "--auth-ref", "github", "--", "issue", "list"])
                self.assertEqual(rc, 1)
                self.assertIn("authRef 'github'", err_buf.getvalue())

    def test_ci_state_check_runs_statuses_pagination_and_rules(self):
        # Bug caught: ci_state missing pagination, mis-grouping reruns/producers, treating non-success as green,
        # falling back on 403/404, or ignoring the shared deadline.
        self.assertIn("ci_state", tracker_main._FORGE_OPS)
        sha = "a" * 40
        forge = forge_github.GitHubForge(host="github.com", repo="acme/app", env={"PATH": "/usr/bin"})

        def _http(code, body, headers=""):
            head = f"HTTP/2 {code}\r\n{headers}\r\n\r\n" if headers else f"HTTP/2 {code}\r\n\r\n"
            return head + json.dumps(body)

        # 1) Pagination past 100 check runs + statuses, case-insensitive status context, rerun recovery, exact name match.
        def fake_paginated(cmd, *args, **kw):
            path = cmd[-1]
            if "check-runs?check_name=Build" in path and path.endswith("&page=1"):
                runs = [{"id": i, "name": "Build", "status": "completed", "conclusion": "failure",
                         "completed_at": "2026-01-01T00:00:00Z", "app": {"slug": "ci-app", "id": 1},
                         "html_url": "https://github.com/acme/app/runs/1"} for i in range(1, 101)]
                return _completed(stdout=_http(200, {"total_count": 101, "check_runs": runs},
                                               'Link: <https://api.github.com/next>; rel="next"'))
            if "check-runs?check_name=Build" in path and path.endswith("&page=2"):
                runs = [{"id": 200, "name": "Build", "status": "completed", "conclusion": "success",
                         "completed_at": "2026-01-01T00:05:00Z", "app": {"slug": "ci-app", "id": 1},
                         "html_url": "https://github.com/acme/app/runs/200"}]
                return _completed(stdout=_http(200, {"total_count": 101, "check_runs": runs}))
            if "check-runs?check_name=Deploy" in path:
                return _completed(stdout=_http(200, {"total_count": 1, "check_runs": [
                    {"id": 50, "name": "deploy", "status": "completed", "conclusion": "failure",
                     "completed_at": "2026-01-01T00:05:00Z", "app": {"slug": "ci-app", "id": 1}},
                ]}))
            if "/statuses?" in path and path.endswith("&page=1"):
                sts = [{"id": i, "context": "other", "state": "failure", "updated_at": "2026-01-01T00:00:00Z"}
                       for i in range(1, 101)]
                return _completed(stdout=_http(200, sts, 'Link: <https://api.github.com/s2>; rel="next"'))
            if "/statuses?" in path and path.endswith("&page=2"):
                return _completed(stdout=_http(200, [
                    {"id": 300, "context": "deploy", "state": "success", "updated_at": "2026-01-01T00:06:00Z",
                     "target_url": "https://ci.example.com/deploy/300"},
                    {"id": 299, "context": "DEPLOY", "state": "failure", "updated_at": "2026-01-01T00:01:00Z"},
                ]))
            return _completed(returncode=1, stderr=f"unexpected {path}")

        with mock.patch("pylib.forge.github.subprocess.run", side_effect=fake_paginated):
            res = forge.ci_state(sha, ["Build", "Deploy"])
        self.assertEqual(res["state"], "green", res)
        self.assertEqual(len(res["checks"]), 2)

        # 2) Duplicate producers AND check-run+status combined: both must succeed.
        def fake_dup(cmd, *args, **kw):
            path = cmd[-1]
            if "check-runs" in path:
                return _completed(stdout=_http(200, {"total_count": 2, "check_runs": [
                    {"id": 1, "name": "Gate", "status": "completed", "conclusion": "success",
                     "completed_at": "2026-01-01T00:01:00Z", "app": {"slug": "app-a", "id": 1}},
                    {"id": 2, "name": "Gate", "status": "completed", "conclusion": "failure",
                     "completed_at": "2026-01-01T00:01:00Z", "app": {"slug": "app-b", "id": 2},
                     "html_url": "https://github.com/acme/app/runs/2"},
                ]}))
            return _completed(stdout=_http(200, [{"id": 9, "context": "gate", "state": "success"}]))

        with mock.patch("pylib.forge.github.subprocess.run", side_effect=fake_dup):
            res = forge.ci_state(sha, ["Gate"])
        self.assertEqual(res["state"], "red")
        self.assertEqual(res["url"], "https://github.com/acme/app/runs/2")

        # 3) Non-success conclusions, missing, and ambiguous producer identity are never green.
        for conclusion in ("skipped", "neutral", "cancelled", "timed_out", "action_required"):
            def fake_conc(cmd, *args, _c=conclusion, **kw):
                if "check-runs" in cmd[-1]:
                    return _completed(stdout=_http(200, {"total_count": 1, "check_runs": [
                        {"id": 1, "name": "Gate", "status": "completed", "conclusion": _c,
                         "app": {"slug": "ci", "id": 1}}]}))
                return _completed(stdout=_http(200, []))
            with mock.patch("pylib.forge.github.subprocess.run", side_effect=fake_conc):
                self.assertNotEqual(forge.ci_state(sha, ["Gate"])["state"], "green", conclusion)

        with mock.patch("pylib.forge.github.subprocess.run", side_effect=lambda cmd, *a, **k: _completed(
            stdout=_http(200, {"total_count": 0, "check_runs": []} if "check-runs" in cmd[-1] else [])
        )):
            self.assertEqual(forge.ci_state(sha, ["Missing"])["state"], "missing")

        with mock.patch("pylib.forge.github.subprocess.run", side_effect=lambda cmd, *a, **k: _completed(
            stdout=_http(200, {"total_count": 1, "check_runs": [
                {"id": 1, "name": "Gate", "status": "completed", "conclusion": "success", "app": {}}
            ]} if "check-runs" in cmd[-1] else [])
        )):
            self.assertEqual(forge.ci_state(sha, ["Gate"])["state"], "unavailable")

        # 4) HTTP 403/404 on check-runs yields unavailable with fine-grained PAT message (never falls back to statuses).
        seen_paths: list[str] = []
        def fake_403(cmd, *args, **kw):
            seen_paths.append(cmd[-1])
            return _completed(returncode=1, stdout=_http(403, {"message": "Resource not accessible by personal access token"}),
                              stderr="gh: Resource not accessible by personal access token (HTTP 403)")
        with mock.patch("pylib.forge.github.subprocess.run", side_effect=fake_403):
            res = forge.ci_state(sha, ["Gate"])
        self.assertEqual(res["state"], "unavailable")
        self.assertIn("fine-grained PATs", res["reason"])
        self.assertTrue(all("check-runs" in p for p in seen_paths))

        # 5) Rate limit (429) and malformed JSON and partial page failure yield unavailable.
        with mock.patch("pylib.forge.github.subprocess.run", return_value=_completed(
            returncode=1, stdout=_http(429, {"message": "API rate limit"}), stderr="HTTP 429"
        )):
            self.assertEqual(forge.ci_state(sha, ["Gate"])["state"], "unavailable")
        with mock.patch("pylib.forge.github.subprocess.run", return_value=_completed(stdout=_http(200, {}) )):
            self.assertEqual(forge.ci_state(sha, ["Gate"])["state"], "unavailable")
        def fake_partial(cmd, *args, **kw):
            if "page=1" in cmd[-1]:
                return _completed(stdout=_http(200, {"total_count": 2, "check_runs": [
                    {"id": 1, "name": "Gate", "status": "completed", "conclusion": "success", "app": {"slug": "ci"}}
                ]}, 'Link: <https://api.github.com/p2>; rel="next"'))
            return _completed(returncode=1, stderr="timeout")
        with mock.patch("pylib.forge.github.subprocess.run", side_effect=fake_partial):
            self.assertEqual(forge.ci_state(sha, ["Gate"])["state"], "unavailable")

        # 6) Shared deadline stops subsequent calls once elapsed.
        clock_vals = iter([100.0, 100.0, 125.0])
        calls: list[float | None] = []
        def fake_deadline(cmd, *args, timeout=None, **kw):
            calls.append(timeout)
            return _completed(stdout=_http(200, {"total_count": 1, "check_runs": [
                {"id": 1, "name": "A", "status": "completed", "conclusion": "success", "app": {"slug": "ci"}}
            ]}))
        with (
            mock.patch("pylib.forge.github.time.monotonic", side_effect=lambda: next(clock_vals)),
            mock.patch("pylib.forge.github.subprocess.run", side_effect=fake_deadline),
        ):
            res = forge.ci_state(sha, ["A", "B"], timeout_sec=20)
        self.assertEqual(res["state"], "unavailable")
        self.assertIn("timed out", res["reason"])
        self.assertEqual(len(calls), 1)
        self.assertEqual(calls[0], 20.0)

        # 7) Bug caught: ordering check runs by (ts, run_id) let an older completed success hide a newer rerun.
        rerun_cases = [
            ({"id": 200, "name": "Gate", "status": "queued", "started_at": None, "completed_at": None,
              "app": {"slug": "ci", "id": 1}}, "pending"),
            ({"id": 200, "name": "Gate", "status": "in_progress", "started_at": "2026-01-01T00:04:00Z",
              "completed_at": None, "app": {"slug": "ci", "id": 1}}, "pending"),
            ({"id": 200, "name": "Gate", "status": "completed", "conclusion": "failure",
              "completed_at": "2026-01-01T00:04:00Z", "app": {"slug": "ci", "id": 1}}, "red"),
        ]
        older_ok = {"id": 100, "name": "Gate", "status": "completed", "conclusion": "success",
                    "completed_at": "2026-01-01T00:05:00Z", "app": {"slug": "ci", "id": 1}}
        for newer, want in rerun_cases:
            def fake_rerun(cmd, *args, _n=newer, **kw):
                if "check-runs" in cmd[-1]:
                    return _completed(stdout=_http(200, {"total_count": 2, "check_runs": [older_ok, _n]}))
                return _completed(stdout=_http(200, []))
            with mock.patch("pylib.forge.github.subprocess.run", side_effect=fake_rerun):
                self.assertEqual(forge.ci_state(sha, ["Gate"])["state"], want, newer)

        # 8) Bug caught: ranking missing above pending let a missing downstream job mask an active check.
        def fake_pending_and_missing(cmd, *args, **kw):
            if "check_name=build" in cmd[-1]:
                return _completed(stdout=_http(200, {"total_count": 1, "check_runs": [
                    {"id": 1, "name": "build", "status": "in_progress", "app": {"slug": "ci", "id": 1}}
                ]}))
            if "check_name=Gate" in cmd[-1]:
                return _completed(stdout=_http(200, {"total_count": 0, "check_runs": []}))
            return _completed(stdout=_http(200, []))
        with mock.patch("pylib.forge.github.subprocess.run", side_effect=fake_pending_and_missing):
            self.assertEqual(forge.ci_state(sha, ["build", "Gate"])["state"], "pending")


if __name__ == "__main__":
    unittest.main()

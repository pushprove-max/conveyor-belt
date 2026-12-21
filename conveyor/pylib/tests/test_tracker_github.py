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
            self.assertTrue(forge.pr_merge(12, method="squash")["merged"])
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


if __name__ == "__main__":
    unittest.main()

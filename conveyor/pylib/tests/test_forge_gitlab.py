# SPDX-License-Identifier: Apache-2.0
# unit: conveyor/pylib/forge/gitlab.py
# unit: conveyor/pylib/forge/__init__.py
# unit: conveyor/pylib/tracker/__init__.py
"""Unit tests for GitLab Forge driver, shared HTTP/auth/addressing helpers, and factory wiring.

Run by conveyor/unit/unit.sh when pylib/forge/gitlab.py, pylib/forge/__init__.py, or
pylib/tracker/__init__.py changes:
PYTHONPATH=conveyor python3 -S -m unittest pylib.tests.test_forge_gitlab.
"""
from __future__ import annotations

import contextlib
import email.message
import io
import json
import os
import subprocess
import tempfile
import unittest
import urllib.error
import urllib.parse
from typing import Any, cast
from unittest import mock

from pylib import forge as forge_pkg
from pylib.forge import gitlab as forge_gitlab
from pylib.forge.base import ForgeError
from pylib.tracker import __main__ as tracker_main
from pylib.tracker import auth as tracker_auth
from pylib.tracker import get_forge, get_tracker, resolve_tracker_config
from pylib.tracker.base import TrackerError


class _FakeResponse:
    def __init__(self, body: Any, headers: dict[str, str] | None = None, status: int = 200) -> None:
        raw = body if isinstance(body, (bytes, bytearray)) else json.dumps(body).encode("utf-8")
        self._buf = io.BytesIO(raw)
        self.headers = headers or {}
        self.status = status

    def read(self, n: int = -1) -> bytes:
        return self._buf.read(n)

    def __enter__(self):
        return self

    def __exit__(self, *_exc: object) -> None:
        return None


def _http_error(url: str, code: int, body: str, headers: dict[str, str] | None = None) -> urllib.error.HTTPError:
    msg = email.message.Message()
    for key, value in (headers or {}).items():
        msg[key] = value
    return urllib.error.HTTPError(url, code, "Error", msg, io.BytesIO(body.encode("utf-8")))


class _OpenerRecorder:
    def __init__(self, handler) -> None:
        self._handler = handler
        self.requests: list[tuple[str, str, dict[str, str], Any]] = []
        self.handlers: list[Any] = []

    def build(self, *handlers):
        self.handlers.extend(handlers)
        recorder = self

        class _Opener:
            def open(self, req, timeout=None):
                body = json.loads(req.data.decode("utf-8")) if req.data is not None else None
                headers = {k.lower(): v for k, v in req.header_items()}
                recorder.requests.append((req.get_method(), req.full_url, headers, body))
                return recorder._handler(req.get_method(), req.full_url, headers, body, timeout)

        return _Opener()


def _completed(stdout: str = "", stderr: str = "", returncode: int = 0) -> subprocess.CompletedProcess[str]:
    return subprocess.CompletedProcess(args=["glab"], returncode=returncode, stdout=stdout, stderr=stderr)


class GitLabAddressingTests(unittest.TestCase):
    def test_host_validation_and_env_precedence(self):
        # Bug caught: invalid GitLab hostnames accepted or ambient GITLAB_HOST overriding explicit host.
        self.assertEqual(forge_gitlab.resolve_host(None, {}), "gitlab.com")
        self.assertEqual(
            forge_gitlab.resolve_host(None, {"GITLAB_HOST": "GitLab.Corp.Example.COM"}),
            "gitlab.corp.example.com",
        )
        self.assertEqual(
            forge_gitlab.resolve_host("gl.corp.example.com", {"GITLAB_HOST": "other.example.com"}),
            "gl.corp.example.com",
        )
        for bad in (
            "https://gitlab.example.com",
            "gitlab.example.com:8443",
            "gitlab.example.com/group/proj",
            "bad host",
            "a..b.example.com",
            "x" * 254,
        ):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                forge_gitlab.validate_host(bad)
        with self.assertRaises(TypeError):
            forge_gitlab.validate_host(cast(Any, 123))

    def test_nested_subgroup_validation_encoding_and_detect_repo(self):
        # Bug caught: nested subgroup slashes rejected, mis-encoded, or matched against the wrong host.
        repo = "Platform/Core/infra-api"
        self.assertEqual(forge_gitlab.validate_repo(repo), repo)
        self.assertEqual(
            forge_gitlab.encode_project("platform/core/infra-api"),
            "platform%2Fcore%2Finfra-api",
        )
        for bad in ("", "single", "/a/b", "a/b/", "a//b", "a/../b", "a/./b", "a/b\nc", 42):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                forge_gitlab.validate_repo(cast(Any, bad))

        with mock.patch(
            "pylib.local_checkout._run",
            return_value="https://gitlab.corp.example.com/Platform/Core/infra-api.git",
        ):
            self.assertEqual(
                forge_gitlab.detect_repo(host="gitlab.corp.example.com"),
                "platform/core/infra-api",
            )
            self.assertIsNone(forge_gitlab.detect_repo(host="gitlab.com"))


class GitLabAuthTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.xdg = os.path.join(self.tmp.name, "xdg")
        self.home = os.path.join(self.tmp.name, "home")
        self.store = os.path.join(self.xdg, "conveyor", tracker_auth.AUTH_FILE)
        self.env = {"XDG_CONFIG_HOME": self.xdg, "HOME": self.home, "PATH": "/usr/bin"}

    def test_auth_ref_token_env_cli_and_refusals(self):
        # Bug caught: authRef falling back silently, leaking credentials across hosts, or missing glab/env lookup.
        tok = "glpat-store-secret-1234"
        tracker_auth.set_ref(
            "gl-tok", tracker_type="gitlab", method="token", host="gitlab.example.com", token=tok, path=self.store
        )
        tracker_auth.set_ref(
            "gl-env",
            tracker_type="gitlab",
            method="env",
            host="gitlab.example.com",
            env_var="MY_GL_TOKEN",
            path=self.store,
        )
        tracker_auth.set_ref(
            "gl-cli", tracker_type="gitlab", method="cli", host="gitlab.com", path=self.store
        )
        tracker_auth.set_ref(
            "gh-other", tracker_type="github", method="token", host="github.com", token="ghp_x", path=self.store
        )

        self.assertEqual(
            forge_gitlab.resolve_auth(host="gitlab.example.com", auth_ref="gl-tok", env=self.env),
            (tok, "token"),
        )
        # Wrong host must refuse the stored credential instead of sending it to another server.
        with self.assertRaisesRegex(ForgeError, "configured for host"):
            forge_gitlab.resolve_auth(host="other.example.com", auth_ref="gl-tok", env=self.env)
        # Wrong tracker type must fail.
        with self.assertRaisesRegex(ForgeError, "expected 'gitlab'"):
            forge_gitlab.resolve_auth(host="gitlab.example.com", auth_ref="gh-other", env=self.env)
        # Missing ref must fail without falling back to GITLAB_TOKEN.
        with self.assertRaisesRegex(ForgeError, "not found"):
            forge_gitlab.resolve_auth(
                host="gitlab.example.com",
                auth_ref="missing-ref",
                env={**self.env, "GITLAB_TOKEN": "should-not-use"},
            )
        # Empty/non-string authRef must fail via canonical tracker_auth validator.
        with self.assertRaisesRegex(ForgeError, "invalid auth ref"):
            forge_gitlab.resolve_auth(host="gitlab.example.com", auth_ref="", env=self.env)

        # env method fails when unset, succeeds when set.
        with self.assertRaisesRegex(ForgeError, "MY_GL_TOKEN"):
            forge_gitlab.resolve_auth(host="gitlab.example.com", auth_ref="gl-env", env=self.env)
        self.assertEqual(
            forge_gitlab.resolve_auth(
                host="gitlab.example.com",
                auth_ref="gl-env",
                env={**self.env, "MY_GL_TOKEN": "glpat-env-5678"},
            ),
            ("glpat-env-5678", "env"),
        )

        # cli method calls glab with --host and fails loudly if glab returns no token.
        seen_cmds: list[list[str]] = []

        def fake_glab(cmd, **_kw):
            seen_cmds.append(list(cmd))
            return _completed(stdout="glpat-cli-9999\n")

        with mock.patch("pylib.forge.gitlab.subprocess.run", side_effect=fake_glab):
            self.assertEqual(
                forge_gitlab.resolve_auth(host="gitlab.com", auth_ref="gl-cli", env=self.env),
                ("glpat-cli-9999", "cli"),
            )
        self.assertEqual(seen_cmds, [["glab", "config", "get", "token", "--host", "gitlab.com"]])

        with (
            mock.patch("pylib.forge.gitlab.subprocess.run", return_value=_completed(returncode=1)),
            self.assertRaisesRegex(ForgeError, "glab CLI has no token"),
        ):
            forge_gitlab.resolve_auth(
                host="gitlab.com",
                auth_ref="gl-cli",
                env={**self.env, "GITLAB_TOKEN": "must-not-fallback"},
            )

    def test_gitlab_token_env_glab_fallback_and_control_char_rejection(self):
        # Bug caught: GITLAB_TOKEN ignored, glab host omitted on self-hosted host, or CRLF token accepted.
        self.assertEqual(
            forge_gitlab.resolve_auth(host="gitlab.example.com", env={**self.env, "GITLAB_TOKEN": "glpat-env"}),
            ("glpat-env", "env"),
        )
        with self.assertRaisesRegex(ForgeError, "control characters"):
            forge_gitlab.resolve_auth(host="gitlab.com", env={**self.env, "GITLAB_TOKEN": "bad\r\nheader"})

        seen_cmds: list[list[str]] = []

        def fake_glab(cmd, **_kw):
            seen_cmds.append(list(cmd))
            return _completed(stdout="glpat-self-hosted\n")

        with mock.patch("pylib.forge.gitlab.subprocess.run", side_effect=fake_glab):
            self.assertEqual(
                forge_gitlab.resolve_auth(host="git.corp.example.com", env=self.env),
                ("glpat-self-hosted", "cli"),
            )
        self.assertEqual(seen_cmds, [["glab", "config", "get", "token", "--host", "git.corp.example.com"]])

        with (
            mock.patch("pylib.forge.gitlab.subprocess.run", side_effect=FileNotFoundError("no glab")),
            self.assertRaisesRegex(ForgeError, "no GitLab token configured"),
        ):
            forge_gitlab.resolve_auth(host="git.corp.example.com", env=self.env)


class GitLabHttpClientTests(unittest.TestCase):
    def test_redirect_refused_error_redacts_token_and_graphql_base_path(self):
        # Bug caught: redirect forwarding Authorization, OAuth token rejected via PRIVATE-TOKEN,
        # HTTP error leaking token, or GraphQL base path blocked.
        secret = "glpat-never-leak-token"
        rec = _OpenerRecorder(lambda *_a: _FakeResponse({"data": {"ok": True}}))
        with mock.patch("pylib.forge.gitlab.urllib.request.build_opener", side_effect=rec.build):
            headers, data = forge_gitlab.api_request(
                "POST",
                "",
                host="gitlab.example.com",
                token=secret,
                body={"query": "{ currentUser { username } }"},
                base_path="/api/graphql",
            )
        self.assertEqual(headers, {})
        self.assertEqual(data, {"data": {"ok": True}})
        self.assertEqual(rec.requests[0][1], "https://gitlab.example.com/api/graphql")
        self.assertEqual(rec.requests[0][2]["authorization"], f"Bearer {secret}")
        self.assertNotIn("private-token", rec.requests[0][2])
        # Verify the registered redirect handler refuses redirects.
        redirect_handler = rec.handlers[0]()
        with self.assertRaises(forge_gitlab.GitLabHTTPError) as ctx:
            redirect_handler.redirect_request(None, None, 302, "Found", {"Location": "http://evil.example.com"}, "")
        self.assertEqual(ctx.exception.status, 302)

        # Verify HTTP error preserves status/headers and redacts echoed token.
        err_url = "https://gitlab.example.com/api/v4/projects/a%2Fb"
        err = _http_error(
            err_url,
            429,
            json.dumps({"message": f"rate limited for {secret}"}),
            headers={"Retry-After": "30"},
        )
        rec_err = _OpenerRecorder(lambda *_a: (_ for _ in ()).throw(err))
        with (
            mock.patch("pylib.forge.gitlab.urllib.request.build_opener", side_effect=rec_err.build),
            self.assertRaises(forge_gitlab.GitLabHTTPError) as ctx2,
        ):
            forge_gitlab.api_request("GET", "/projects/a%2Fb", host="gitlab.example.com", token=secret)
        self.assertEqual(ctx2.exception.status, 429)
        self.assertEqual(ctx2.exception.headers.get("retry-after"), "30")
        self.assertNotIn(secret, str(ctx2.exception))
        self.assertIn("[redacted]", str(ctx2.exception))

        # Reject invalid HTTP methods, base paths, and absolute/control paths.
        with self.assertRaises(ValueError):
            forge_gitlab.api_request("TRACE", "/projects", host="gitlab.com", token=secret)
        with self.assertRaises(ValueError):
            forge_gitlab.api_request("GET", "/x", host="gitlab.com", token=secret, base_path="/other")
        with self.assertRaises(ValueError):
            forge_gitlab.api_request("GET", "https://evil.example.com/x", host="gitlab.com", token=secret)


class GitLabForgeDriverTests(unittest.TestCase):
    def setUp(self):
        self.host = "gitlab.corp.example.com"
        self.repo = "platform/core/infra-api"
        self.enc = urllib.parse.quote(self.repo, safe="")
        self.env = {"GITLAB_TOKEN": "glpat-forge-test", "PATH": "/usr/bin"}

    def _forge(self) -> forge_gitlab.GitLabForge:
        return forge_gitlab.GitLabForge(host=self.host, repo=self.repo, env=self.env)

    def test_visibility_and_merge_commit_allowed_mapping(self):
        # Bug caught: GitLab internal visibility treated as public, or ff merge method allowing merge commits.
        cases = [
            ({"visibility": "public", "merge_method": "merge"}, "public", True),
            ({"visibility": "internal", "merge_method": "rebase_merge"}, "private", True),
            ({"visibility": "private", "merge_method": "ff"}, "private", False),
        ]
        for payload, want_vis, want_mc in cases:
            rec = _OpenerRecorder(lambda *_a, p=payload: _FakeResponse(p))
            with mock.patch("pylib.forge.gitlab.urllib.request.build_opener", side_effect=rec.build):
                forge = self._forge()
                self.assertEqual(forge.repo_visibility(), want_vis)
                self.assertIs(forge.merge_commit_allowed(), want_mc)
            self.assertEqual(rec.requests[0][1], f"https://{self.host}/api/v4/projects/{self.enc}")

        rec_bad = _OpenerRecorder(lambda *_a: _FakeResponse({"visibility": "mystery", "merge_method": "unknown"}))
        with mock.patch("pylib.forge.gitlab.urllib.request.build_opener", side_effect=rec_bad.build):
            forge = self._forge()
            with self.assertRaises(ForgeError):
                forge.repo_visibility()
            with self.assertRaises(ForgeError):
                forge.merge_commit_allowed()

    def test_mr_operations_pagination_and_nested_subgroup_urls(self):
        # Bug caught: MR list/view/create/edit/merge mis-encoding subgroup path, state, draft prefix, or rebase refusal.
        def handler(method, url, _headers, body, _timeout):
            parsed = urllib.parse.urlsplit(url)
            qs = urllib.parse.parse_qs(parsed.query)
            if method == "GET" and parsed.path == f"/api/v4/projects/{self.enc}/merge_requests":
                page = qs.get("page", ["1"])[0]
                if page == "1":
                    return _FakeResponse(
                        [{
                            "iid": 7,
                            "title": "First",
                            "state": "opened",
                            "source_branch": "feat-1",
                            "target_branch": "main",
                            "source_project_id": 10,
                            "target_project_id": 10,
                            "web_url": f"https://{self.host}/{self.repo}/-/merge_requests/7",
                        }],
                        headers={"X-Next-Page": "2"},
                    )
                return _FakeResponse([{
                    "iid": 8,
                    "title": "Second",
                    "state": "merged",
                    "source_branch": "feat-2",
                    "target_branch": "main",
                    "source_project_id": 11,
                    "target_project_id": 10,
                    "merge_commit_sha": "deadbeef",
                    "web_url": f"https://{self.host}/{self.repo}/-/merge_requests/8",
                }])
            if method == "GET" and parsed.path == f"/api/v4/projects/{self.enc}/merge_requests/7":
                return _FakeResponse({
                    "iid": 7,
                    "title": "First",
                    "description": "Body text",
                    "state": "opened",
                    "source_branch": "feat-1",
                    "target_branch": "main",
                })
            if method == "POST" and parsed.path == f"/api/v4/projects/{self.enc}/merge_requests":
                return _FakeResponse({"iid": 12})
            if method == "PUT" and parsed.path == f"/api/v4/projects/{self.enc}/merge_requests/12":
                return _FakeResponse({"iid": 12, "title": body.get("title")})
            if method == "PUT" and parsed.path == f"/api/v4/projects/{self.enc}/merge_requests/12/merge":
                return _FakeResponse({"iid": 12, "state": "merged"})
            raise AssertionError(f"unexpected request: {method} {url}")

        rec = _OpenerRecorder(handler)
        with mock.patch("pylib.forge.gitlab.urllib.request.build_opener", side_effect=rec.build):
            forge = self._forge()
            mrs = forge.pr_list(state="open", head="feat-1", base="main")
            self.assertEqual([m["number"] for m in mrs], [7, 8])
            self.assertEqual(mrs[0]["state"], "OPEN")
            self.assertEqual(mrs[1]["mergeCommit"], {"oid": "deadbeef"})
            self.assertTrue(mrs[1]["isCrossRepository"])
            self.assertIn("state=opened", rec.requests[0][1])
            self.assertIn("source_branch=feat-1", rec.requests[0][1])
            self.assertIn("target_branch=main", rec.requests[0][1])

            view = forge.pr_view("#7")
            self.assertEqual(view["body"], "Body text")
            self.assertEqual(view["url"], f"https://{self.host}/{self.repo}/-/merge_requests/7")

            created = forge.pr_create(title="Add driver", body="Notes", head="feat", base="main", draft=True)
            self.assertEqual(created["number"], 12)
            self.assertEqual(created["title"], "Draft: Add driver")
            self.assertEqual(created["url"], f"https://{self.host}/{self.repo}/-/merge_requests/12")

            self.assertTrue(forge.pr_edit(12, title="Ready", body="Updated")["updated"])
            with self.assertRaises(ValueError):
                forge.pr_edit(12)

            self.assertEqual(forge.pr_merge(12, method="squash"), {"number": 12, "merged": True, "method": "squash"})
            self.assertEqual(rec.requests[-1][3], {"squash": True})
            self.assertEqual(forge.pr_merge(12), {"number": 12, "merged": True, "method": "merge"})
            self.assertEqual(rec.requests[-1][3], {})
            with self.assertRaisesRegex(ForgeError, "rebase"):
                forge.pr_merge(12, method="rebase")
            with self.assertRaises(ValueError):
                forge.pr_merge(12, method="fast-forward")

        # Bug caught: pr_list silently dropping non-object rows instead of failing.
        rec_bad_mr = _OpenerRecorder(lambda *_a: _FakeResponse(["not-an-object"]))
        with (
            mock.patch("pylib.forge.gitlab.urllib.request.build_opener", side_effect=rec_bad_mr.build),
            self.assertRaisesRegex(ForgeError, "non-object"),
        ):
            self._forge().pr_list()

    def test_commit_statuses_and_releases(self):
        # Bug caught: status POST using wrong path/state mapping, or release_create silently publishing
        # drafts or prereleases.
        def handler(method, url, _headers, body, _timeout):
            parsed = urllib.parse.urlsplit(url)
            if method == "GET" and parsed.path == f"/api/v4/projects/{self.enc}/repository/commits/abc123/statuses":
                return _FakeResponse([{"status": "failed", "name": "ci/unit"}])
            if method == "POST" and parsed.path == f"/api/v4/projects/{self.enc}/statuses/abc123":
                return _FakeResponse({"status": body["state"], "name": body["name"], "description": body["description"]})
            if method == "POST" and parsed.path == f"/api/v4/projects/{self.enc}/releases":
                return _FakeResponse({
                    "tag_name": body["tag_name"],
                    "_links": {"self": f"https://{self.host}/{self.repo}/-/releases/{body['tag_name']}"},
                })
            raise AssertionError(f"unexpected request: {method} {url}")

        rec = _OpenerRecorder(handler)
        with mock.patch("pylib.forge.gitlab.urllib.request.build_opener", side_effect=rec.build):
            forge = self._forge()
            got = forge.commit_status_get("abc123")
            self.assertEqual(got[0]["state"], "failure")
            self.assertEqual(got[0]["context"], "ci/unit")

            posted = forge.commit_status_set(
                "abc123",
                state="failure",
                context="conveyor/release-suite",
                description="1 failed",
                target_url="https://ci.example.com/run/1",
            )
            self.assertEqual(posted["state"], "failure")
            self.assertEqual(posted["context"], "conveyor/release-suite")
            self.assertEqual(
                rec.requests[1][3],
                {
                    "state": "failed",
                    "name": "conveyor/release-suite",
                    "description": "1 failed",
                    "target_url": "https://ci.example.com/run/1",
                },
            )
            with self.assertRaises(ValueError):
                forge.commit_status_set("abc123", state="bogus", context="ci")

            rel = forge.release_create("v1.0.0", title="Release 1.0.0", notes="Notes")
            self.assertEqual(rel["url"], f"https://{self.host}/{self.repo}/-/releases/v1.0.0")
            self.assertEqual(
                rec.requests[2][3],
                {"tag_name": "v1.0.0", "name": "Release 1.0.0", "description": "Notes"},
            )
            with self.assertRaisesRegex(ForgeError, "draft"):
                forge.release_create("v1.0.1", draft=True)
            with self.assertRaisesRegex(ForgeError, "prerelease"):
                forge.release_create("v1.0.2", prerelease=True)

        # Bug caught: commit_status_get silently dropping non-object rows instead of failing.
        rec_bad_status = _OpenerRecorder(lambda *_a: _FakeResponse([123]))
        with (
            mock.patch("pylib.forge.gitlab.urllib.request.build_opener", side_effect=rec_bad_status.build),
            self.assertRaisesRegex(ForgeError, "non-object"),
        ):
            self._forge().commit_status_get("abc123")

    def test_factory_registration_and_lazy_export(self):
        # Bug caught: GitLab missing from resolve_tracker_config/get_forge/get_tracker, or unimplemented type passing.
        self.assertIs(forge_pkg.GitLabForge, forge_gitlab.GitLabForge)
        cfg = resolve_tracker_config(
            {"type": "gitlab", "host": "gitlab.corp.example.com", "repo": "Platform/Core/infra-api"},
            repo_root="/tmp/none",
            env={"GITLAB_HOST": "ignored.example.com"},
        )
        self.assertEqual(cfg["host"], "gitlab.corp.example.com")
        self.assertEqual(cfg["repo"], "Platform/Core/infra-api")

        forge = get_forge(
            {
                "type": "gitlab",
                "host": "gitlab.corp.example.com",
                "repo": "platform/core/infra-api",
                "authRef": "gl-main",
            },
            repo_root="/tmp/none",
            env={},
        )
        self.assertIsInstance(forge, forge_gitlab.GitLabForge)
        assert isinstance(forge, forge_gitlab.GitLabForge)
        self.assertEqual(forge.host, "gitlab.corp.example.com")
        self.assertEqual(forge.repo_slug(), "platform/core/infra-api")

        self.assertIsNone(get_forge({"type": "gitlab", "forge": "none"}, repo_root="/tmp/none"))
        with self.assertRaises(TrackerError):
            get_forge({"type": "gitlab", "host": "https://bad.example.com"}, repo_root="/tmp/none")
        with self.assertRaises(TrackerError):
            get_forge({"type": "gitlab", "authRef": ""}, repo_root="/tmp/none")
        from pylib.tracker.gitlab import GitLabTracker

        tracker = get_tracker({"type": "gitlab", "host": "gitlab.corp.example.com", "repo": "platform/core/infra-api"}, repo_root="/tmp/none")
        self.assertIsInstance(tracker, GitLabTracker)
        with self.assertRaises(TrackerError):
            get_tracker({"type": "linear"}, repo_root="/tmp/none")

    def test_bridge_call_passes_auth_ref_through_get_forge(self):
        # Bug caught: get_forge dropping tracker.authRef so calls silently fall back to GITLAB_TOKEN.
        auth_ref_token = "glpat-from-authref"
        ambient_token = "glpat-ambient-wrong"
        with tempfile.TemporaryDirectory() as tmp:
            xdg = os.path.join(tmp, "xdg")
            home = os.path.join(tmp, "home")
            store = os.path.join(xdg, "conveyor", tracker_auth.AUTH_FILE)
            tracker_auth.set_ref(
                "gl-main",
                tracker_type="gitlab",
                method="token",
                host=self.host,
                token=auth_ref_token,
                path=store,
            )
            repo_dir = os.path.join(tmp, "repo")
            os.makedirs(os.path.join(repo_dir, ".conveyor"), exist_ok=True)
            with open(os.path.join(repo_dir, ".conveyor", "project.json"), "w", encoding="utf-8") as f:
                json.dump(
                    {
                        "tracker": {
                            "type": "gitlab",
                            "host": self.host,
                            "repo": self.repo,
                            "authRef": "gl-main",
                        }
                    },
                    f,
                )
            subprocess.run(["git", "init", "-q", repo_dir], check=True)
            rec = _OpenerRecorder(lambda *_a: _FakeResponse({"visibility": "internal"}))
            out, err = io.StringIO(), io.StringIO()
            orig_cwd = os.getcwd()
            os.chdir(repo_dir)
            try:
                with (
                    mock.patch.dict(
                        os.environ,
                        {
                            "XDG_CONFIG_HOME": xdg,
                            "HOME": home,
                            "GITLAB_TOKEN": ambient_token,
                        },
                        clear=False,
                    ),
                    mock.patch("pylib.forge.gitlab.urllib.request.build_opener", side_effect=rec.build),
                    contextlib.redirect_stdout(out),
                    contextlib.redirect_stderr(err),
                ):
                    rc = tracker_main.main(["call", "forge.repo_visibility"])
            finally:
                os.chdir(orig_cwd)

            self.assertEqual(rc, 0, err.getvalue())
            self.assertEqual(json.loads(out.getvalue()), "private")
            self.assertEqual(len(rec.requests), 1)
            self.assertEqual(rec.requests[0][2]["authorization"], f"Bearer {auth_ref_token}")
            self.assertNotIn(auth_ref_token, out.getvalue())
            self.assertNotIn(auth_ref_token, err.getvalue())


if __name__ == "__main__":
    unittest.main()

# SPDX-License-Identifier: Apache-2.0
# unit: conveyor/pylib/tracker/gitlab.py
# unit: conveyor/pylib/tracker/base.py
# unit: conveyor/pylib/tracker/__init__.py
# unit: conveyor/pylib/tracker/cli.py
# unit: conveyor/pylib/tests/httphelp.py
"""Unit tests for GitLab Tracker driver, factory wiring, and `tracker test` integration.

Run by conveyor/unit/unit.sh when pylib/tracker/gitlab.py, pylib/tracker/base.py,
pylib/tracker/__init__.py, or pylib/tracker/cli.py changes:
PYTHONPATH=conveyor python3 -S -m unittest pylib.tests.test_tracker_gitlab.
"""
from __future__ import annotations

import contextlib
import io
import json
import os
import subprocess
import tempfile
import unittest
import urllib.parse
from typing import Any
from unittest import mock

from pylib.forge.azdo import AzdoForge
from pylib.forge.github import GitHubForge
from pylib.forge.gitlab import GitLabForge
from pylib.tests.httphelp import FakeResponse, OpenerRecorder, http_error
from pylib.tracker import auth as tracker_auth
from pylib.tracker import cli, get_forge, get_tracker
from pylib.tracker.base import CAPABILITY_KEYS, TrackerError, UnsupportedCapabilityError
from pylib.tracker.gitlab import WITHDRAWN_LABEL, GitLabTracker


def _parse_url(url: str) -> tuple[str, dict[str, str]]:
    parsed = urllib.parse.urlparse(url)
    qs = {k: v[0] for k, v in urllib.parse.parse_qs(parsed.query).items()}
    return parsed.path, qs


def _init_git_repo(path: str, *, remote_url: str | None = None, pack: dict[str, Any] | None = None, remote: str = "origin") -> None:
    os.makedirs(path, exist_ok=True)
    subprocess.run(["git", "init", "-q", path], check=True)
    if remote_url is not None:
        subprocess.run(["git", "-C", path, "remote", "add", remote, remote_url], check=True)
    if pack is not None:
        os.makedirs(os.path.join(path, ".conveyor"), exist_ok=True)
        with open(os.path.join(path, ".conveyor", "project.json"), "w", encoding="utf-8") as f:
            json.dump(pack, f)


class GitLabTrackerContractTests(unittest.TestCase):
    host = "gitlab.corp.example.com"
    repo = "platform/core/infra-api"
    encoded = "platform%2Fcore%2Finfra-api"
    token = "glpat-unit-secret-8765"

    def _tracker(self, **kw: Any) -> GitLabTracker:
        env = kw.pop("env", {"GITLAB_TOKEN": self.token})
        return GitLabTracker(host=kw.pop("host", self.host), repo=kw.pop("repo", self.repo), env=env, **kw)

    def test_capabilities_edit_history_false_and_nested_url(self):
        # Bug caught: GitLab advertising edit_history=True, close_on_push=False, or dropping nested subgroup slashes in URLs.
        tr = self._tracker()
        caps = tr.capabilities()
        self.assertEqual(tuple(caps.keys()), CAPABILITY_KEYS)
        self.assertFalse(caps["edit_history"])
        self.assertTrue(caps["close_on_push"])
        self.assertTrue(caps["subissues"])
        self.assertTrue(caps["label_events"])
        self.assertTrue(caps["forge"])
        with self.assertRaises(UnsupportedCapabilityError):
            tr.edit_history(1)
        self.assertEqual(tr.issue_url("#42"), f"https://{self.host}/{self.repo}/-/issues/42")
        self.assertEqual(
            self._tracker(host="gitlab.com", repo="org/sub/app").issue_url(7),
            "https://gitlab.com/org/sub/app/-/issues/7",
        )
        with self.assertRaises(ValueError):
            tr.issue_url(0)

    def test_auth_status_and_reach_check_visibility_and_failures(self):
        # Bug caught: reach_check leaking tokens, mis-mapping internal visibility, or reporting ok=True when labels fail.
        def ok_handler(method, url, _headers, _body, _timeout):
            path, _qs = _parse_url(url)
            if path == "/api/v4/user":
                return FakeResponse({"username": "alice"}, headers={"RateLimit-Remaining": "42"})
            if path == f"/api/v4/projects/{self.encoded}":
                return FakeResponse({"path_with_namespace": self.repo, "visibility": "internal"})
            if path == f"/api/v4/projects/{self.encoded}/labels":
                return FakeResponse([{"name": "P1"}])
            raise AssertionError(f"unexpected {method} {url}")

        rec = OpenerRecorder(ok_handler)
        with mock.patch("pylib.forge.gitlab.urllib.request.build_opener", side_effect=rec.build):
            from pylib.snapshot import healthin

            tracker = self._tracker()
            f = mock.Mock(main="/repo", github="")
            f.get.return_value = "gitlab"
            with mock.patch.object(healthin, "get_tracker", return_value=tracker):
                _, health = healthin.trackerhealth(f)
            self.assertEqual(health["rateLimit"]["remaining"], 42)
            self.assertEqual(sum(url.endswith("/user") for _, url, _, _ in rec.requests), 1,
                             "Board login, reach and rate checks repeated GET /user")
            res = tracker.reach_check()
        self.assertTrue(res["ok"])
        self.assertEqual(res["visibility"], "private")
        self.assertEqual(res["repo"], self.repo)
        self.assertNotIn(self.token, json.dumps(res))
        auth_check = next(c for c in res["checks"] if c["name"] == "auth")
        self.assertEqual(auth_check["login"], "alice")

        # 403 on labels must fail reach_check.
        def bad_labels(method, url, _headers, _body, _timeout):
            path, _qs = _parse_url(url)
            if path == "/api/v4/user":
                return FakeResponse({"username": "alice"})
            if path == f"/api/v4/projects/{self.encoded}":
                return FakeResponse({"path_with_namespace": self.repo, "visibility": "public"})
            if path == f"/api/v4/projects/{self.encoded}/labels":
                raise http_error(url, 403, json.dumps({"message": "Forbidden"}))
            raise AssertionError(f"unexpected {method} {url}")

        rec2 = OpenerRecorder(bad_labels)
        with mock.patch("pylib.forge.gitlab.urllib.request.build_opener", side_effect=rec2.build):
            res2 = self._tracker().reach_check()
        self.assertFalse(res2["ok"])
        self.assertEqual(res2["visibility"], "public")
        self.assertFalse(next(c for c in res2["checks"] if c["name"] == "labels")["ok"])

        # 401 on /user must fail auth_status without leaking token.
        rec3 = OpenerRecorder(
            lambda _m, u, *_a: (_ for _ in ()).throw(
                http_error(u, 401, json.dumps({"message": f"invalid token {self.token}"}))
            )
        )
        with mock.patch("pylib.forge.gitlab.urllib.request.build_opener", side_effect=rec3.build):
            res3 = self._tracker().reach_check()
        self.assertFalse(res3["ok"])
        self.assertNotIn(self.token, json.dumps(res3))

    def test_list_reuses_only_unchanged_reopen_results_across_feed_reads(self):
        rows = [{"iid": i, "state": "opened", "updated_at": "2026-12-20T01:00:00Z"} for i in (1, 2)]
        notes = []

        def handler(_method, url, *_args):
            path, _ = _parse_url(url)
            if path.endswith("/issues"):
                return FakeResponse(rows)
            if path.endswith("/members/all"):
                return FakeResponse([])
            if path.endswith("/notes"):
                iid = int(path.split("/")[-2])
                notes.append(iid)
                return FakeResponse([{"system": True, "body": "reopened"}] if iid == 1 or len(notes) > 2 else [])
            raise AssertionError(path)

        rec = OpenerRecorder(handler)
        with tempfile.TemporaryDirectory() as folder, mock.patch.dict(os.environ, XDG_DATA_HOME=folder), \
                mock.patch("pylib.forge.gitlab.urllib.request.build_opener", side_effect=rec.build):
            def read():
                return [i["stateReason"] for i in self._tracker(use_work_items=False).list_issues()]

            self.assertEqual(read(), ["REOPENED", None])
            rows[1]["updated_at"] = "2026-12-20T02:00:00Z"
            self.assertEqual(read(), ["REOPENED", "REOPENED"])
            self.assertEqual(notes, [1, 2, 2])

    def test_list_get_reopened_detection_comments_and_author_association(self):
        # Bug caught: missed pagination, uncached members/all, system notes leaked into comments,
        # edited comments missing lastEditedAt, or reopened system note missed when user_notes_count == 0.
        member_calls = 0
        notes_by_iid = {
            "1": [
                {"id": 10, "system": True, "body": "closed", "author": {"username": "owner_gl"}},
                {"id": 11, "system": True, "body": "reopened", "author": {"username": "owner_gl"}},
                {
                    "id": 12,
                    "system": False,
                    "body": "Benefit approved: yes",
                    "author": {"username": "owner_gl"},
                    "created_at": "2026-12-20T01:00:00Z",
                    "updated_at": "2026-12-20T01:00:00Z",
                },
                {
                    "id": 13,
                    "system": False,
                    "body": "Edited note",
                    "author": {"username": "owner_gl"},
                    "created_at": "2026-12-20T02:00:00Z",
                    "updated_at": "2026-12-20T02:05:00Z",
                },
            ],
            # Even with user_notes_count == 0, system reopen note must be detected.
            "2": [{"id": 20, "system": True, "body": "reopened"}],
            "3": [
                {"id": 30, "system": True, "body": "reopened"},
                {"id": 31, "system": True, "body": "closed"},
                {"id": 32, "system": False, "body": "reopened"},
            ],
            "4": [],
        }
        pages = {
            "1": (
                [
                    {"iid": 1, "title": "One", "description": "desc", "labels": ["P1"], "state": "opened", "author": {"username": "owner_gl"}},
                    {"iid": 2, "title": "Two", "description": "Follow-up of #1", "labels": [], "state": "opened", "author": {"username": "dev_gl"}, "user_notes_count": 0},
                ],
                {"X-Next-Page": "2"},
            ),
            "2": (
                [
                    {"iid": 3, "title": "Three", "description": "", "labels": [], "state": "opened", "author": {"username": "listed_owner"}},
                    {"iid": 4, "title": "Four", "description": "", "labels": [], "state": "opened", "author": {"username": "guest_gl"}},
                ],
                {},
            ),
        }

        def handler(method, url, _headers, body, _timeout):
            nonlocal member_calls
            path, qs = _parse_url(url)
            if path == f"/api/v4/projects/{self.encoded}/members/all":
                member_calls += 1
                return FakeResponse([
                    {"username": "owner_gl", "access_level": 50},
                    {"username": "dev_gl", "access_level": 30},
                    {"username": "guest_gl", "access_level": 10},
                ])
            if path == f"/api/v4/projects/{self.encoded}/issues" and method == "GET":
                self.assertEqual(qs.get("state"), "opened")
                rows, hdrs = pages[qs["page"]]
                return FakeResponse(rows, headers=hdrs)
            if path.endswith("/notes"):
                iid = path.rsplit("/", 2)[-2]
                return FakeResponse(notes_by_iid[iid])
            if path == f"/api/v4/projects/{self.encoded}/issues/1" and method == "GET":
                return FakeResponse({"iid": 1, "title": "One", "description": "desc", "labels": ["P1"], "state": "opened", "author": {"username": "owner_gl"}, "milestone": {"title": "v1.0"}})
            if path == "/api/graphql":
                return FakeResponse({"data": {"project": {"workItems": {"nodes": [{"iid": "1", "state": "OPEN", "widgets": [{"parent": None, "children": {"nodes": [{"iid": "2", "state": "OPEN"}]}}]}], "pageInfo": {"hasNextPage": False, "endCursor": None}}}}})
            raise AssertionError(f"unexpected {method} {url} {body}")

        rec = OpenerRecorder(handler)
        tr = self._tracker(env={"GITLAB_TOKEN": self.token, "PACKOWNERS": json.dumps(["listed_owner"])})
        with mock.patch("pylib.forge.gitlab.urllib.request.build_opener", side_effect=rec.build):
            issues = tr.list_issues(state="open")
            detail = tr.get_issue(1)

        self.assertEqual(member_calls, 1)
        by_num = {i["number"]: i for i in issues}
        self.assertEqual(by_num[1]["authorAssociation"], "OWNER")
        self.assertEqual(by_num[1]["stateReason"], "REOPENED")
        self.assertEqual(by_num[1]["parts"], [{"ref": "#2", "number": 2, "open": True}])
        self.assertEqual(by_num[1]["labels"], [{"name": "P1"}])
        self.assertEqual(by_num[2]["authorAssociation"], "COLLABORATOR")
        self.assertEqual(by_num[2]["stateReason"], "REOPENED")
        self.assertEqual(by_num[2]["umbrella"], 1)
        self.assertEqual(by_num[3]["authorAssociation"], "OWNER")
        # Latest system note was 'closed' and non-system 'reopened' must not trigger REOPENED.
        self.assertIsNone(by_num[3]["stateReason"])
        self.assertEqual(by_num[4]["authorAssociation"], "NONE")

        self.assertEqual(detail["milestone"], {"title": "v1.0"})
        self.assertEqual(len(detail["comments"]), 2)
        self.assertIsNone(detail["comments"][0]["lastEditedAt"])
        self.assertEqual(detail["comments"][1]["lastEditedAt"], "2026-12-20T02:05:00Z")

    def test_crud_close_not_planned_and_reopen(self):
        # Bug caught: wrong REST payloads for create/edit/comment/close/reopen, or missing withdrawal comment
        # and conveyor-withdrawn label on not_planned.
        def handler(method, url, _headers, body, _timeout):
            path, _qs = _parse_url(url)
            if path == f"/api/v4/projects/{self.encoded}/members/all":
                return FakeResponse([{"username": "alice", "access_level": 50}])
            if path == f"/api/v4/projects/{self.encoded}/issues" and method == "POST":
                self.assertEqual(body, {"title": "New", "description": "Body", "labels": "P1,bug"})
                return FakeResponse({"iid": 9, "title": "New", "description": "Body", "state": "opened", "labels": ["P1", "bug"], "author": {"username": "alice"}})
            if path == f"/api/v4/projects/{self.encoded}/issues/9" and method == "PUT":
                if body.get("state_event") == "close":
                    return FakeResponse({"iid": 9, "state": "closed"})
                if body.get("state_event") == "reopen":
                    return FakeResponse({"iid": 9, "state": "opened"})
                return FakeResponse({"iid": 9, "title": body.get("title", "New"), "description": body.get("description", ""), "labels": [], "state": "opened"})
            if path == f"/api/v4/projects/{self.encoded}/issues/9/notes" and method == "POST":
                return FakeResponse({"id": 77, "body": body["body"], "created_at": "2026-12-20T03:00:00Z"})
            raise AssertionError(f"unexpected {method} {url} {body}")

        rec = OpenerRecorder(handler)
        tr = self._tracker()
        with mock.patch("pylib.forge.gitlab.urllib.request.build_opener", side_effect=rec.build):
            created = tr.create_issue("New", "Body", labels=["P1", "bug"])
            self.assertEqual(created["key"], "#9")
            self.assertEqual(created["authorAssociation"], "OWNER")

            edited = tr.edit_issue(9, labels=[])
            self.assertEqual(edited["labels"], [])
            put_edit = next(r for r in rec.requests if r[0] == "PUT" and r[3] == {"labels": ""})
            self.assertIsNotNone(put_edit)
            # Bug caught: taking one label off reads the issue first, or replaces the labels it did not name.
            seen = len(rec.requests)
            tr.edit_issue(9, remove_labels=["P1"])
            self.assertEqual([(r[0], r[3]) for r in rec.requests[seen:]], [("PUT", {"remove_labels": "P1"})])

            note = tr.comment_issue(9, "Hello")
            self.assertEqual(note["url"], f"https://{self.host}/{self.repo}/-/issues/9#note_77")

            closed = tr.close_issue(9, reason="not_planned", withdrawn_label=True)
            self.assertEqual(closed["stateReason"], "not_planned")
            close_req = [r for r in rec.requests if r[0] == "PUT" and r[3].get("state_event") == "close"][-1]
            self.assertEqual(close_req[3]["add_labels"], WITHDRAWN_LABEL)
            note_bodies = [r[3]["body"] for r in rec.requests if r[0] == "POST" and r[1].endswith("/notes")]
            self.assertIn("Closed as not planned (withdrawn).", note_bodies)

            reopened = tr.reopen_issue(9, comment="Back open")
            self.assertEqual(reopened["stateReason"], "REOPENED")

        with self.assertRaises(ValueError):
            tr.close_issue(9, reason="duplicate")
        with self.assertRaises(ValueError):
            tr.edit_issue(9)

    def test_labels_events_search_and_rate_limit(self):
        # Bug caught: wrong REST payloads for labels/resource_label_events/description search, or dropped rate-limit headers.
        def handler(method, url, _headers, body, _timeout):
            path, qs = _parse_url(url)
            if path == f"/api/v4/projects/{self.encoded}/members/all":
                return FakeResponse([{"username": "alice", "access_level": 50}])
            if path == f"/api/v4/projects/{self.encoded}/labels" and method == "GET":
                return FakeResponse([{"name": "P1", "color": "#ff0000", "description": "urgent"}])
            if path == f"/api/v4/projects/{self.encoded}/labels" and method == "POST":
                return FakeResponse({"name": body["name"], "color": body["color"], "description": body.get("description", "")})
            if path == f"/api/v4/projects/{self.encoded}/issues/9/resource_label_events":
                return FakeResponse([
                    {"action": "add", "created_at": "2026-12-20T04:00:00Z", "user": {"username": "alice"}, "label": {"name": "benefit-approved"}},
                    {"action": "remove", "created_at": "2026-12-20T04:05:00Z", "user": {"username": "bob"}, "label": {"name": "benefit-approved"}},
                ])
            if path == f"/api/v4/projects/{self.encoded}/issues" and method == "GET":
                self.assertEqual(qs, {"state": "all", "search": "needle", "in": "description", "per_page": "100", "page": "1"})
                return FakeResponse([{"iid": 9, "title": "Found", "description": "has needle", "state": "closed", "labels": [WITHDRAWN_LABEL]}])
            if path == "/api/v4/user":
                return FakeResponse(
                    {"username": "alice"},
                    headers={"RateLimit-Remaining": "599", "RateLimit-Limit": "600", "RateLimit-Reset": "1800000000", "Retry-After": "12"},
                )
            raise AssertionError(f"unexpected {method} {url} {body}")

        rec = OpenerRecorder(handler)
        tr = self._tracker()
        with mock.patch("pylib.forge.gitlab.urllib.request.build_opener", side_effect=rec.build):
            self.assertEqual(tr.list_labels()[0]["name"], "P1")
            self.assertEqual(tr.create_label("triage", color="123456", description="desc")["color"], "#123456")
            self.assertEqual(tr.create_label("plain")["color"], "#6b7280")

            evs = tr.label_events(9)
            self.assertEqual((evs[0]["__typename"], evs[0]["actor"], evs[0]["label"]), ("LabeledEvent", {"login": "alice"}, {"name": "benefit-approved"}))
            self.assertEqual((evs[1]["__typename"], evs[1]["event"]), ("UnlabeledEvent", "unlabeled"))

            self.assertEqual(tr.search_issues("needle")[0]["stateReason"], "NOT_PLANNED")

            rl = tr.rate_limit()
            self.assertEqual((rl["remaining"], rl["limit"], rl["retryAfter"]), (599, 600, 12))
            self.assertIsNotNone(rl["resetAt"])

    def test_work_items_attach_and_followup_fallback_with_no_error_swallow(self):
        # Bug caught: Work Item mutation sending wrong hierarchyWidget input, missing Follow-up of #N fallback on
        # older GitLab, duplicating Follow-up marker, or swallowing HTTP 500 GraphQL errors as fallback.
        def wi_handler(method, url, _headers, body, _timeout):
            path, _qs = _parse_url(url)
            if path == "/api/graphql" and "workItems(iids" in body["query"]:
                return FakeResponse({
                    "data": {
                        "project": {
                            "workItems": {
                                "nodes": [
                                    {"id": "gid://gitlab/WorkItem/100", "iid": "10"},
                                    {"id": "gid://gitlab/WorkItem/101", "iid": "11"},
                                ]
                            }
                        }
                    }
                })
            if path == "/api/graphql" and "workItemUpdate" in body["query"]:
                self.assertEqual(
                    body["variables"]["input"],
                    {"id": "gid://gitlab/WorkItem/101", "hierarchyWidget": {"parentId": "gid://gitlab/WorkItem/100"}},
                )
                return FakeResponse({
                    "data": {"workItemUpdate": {"workItem": {"id": "gid://gitlab/WorkItem/101", "iid": "11"}, "errors": []}}
                })
            raise AssertionError(f"unexpected {method} {url} {body}")

        rec = OpenerRecorder(wi_handler)
        with mock.patch("pylib.forge.gitlab.urllib.request.build_opener", side_effect=rec.build):
            res = self._tracker().attach_subissues(10, [11])
        self.assertEqual(res, {"parent": "#10", "attached": ["#11"], "method": "work_items"})

        # Older self-hosted GitLab lacks workItems field -> idempotent Follow-up of #N fallback.
        edited_bodies: list[str] = []

        def old_gl_handler(method, url, _headers, body, _timeout):
            path, _qs = _parse_url(url)
            if path == "/api/graphql":
                return FakeResponse({"errors": [{"message": "Field 'workItems' doesn't exist on type 'Project'"}]})
            if path == f"/api/v4/projects/{self.encoded}/issues/11" and method == "GET":
                return FakeResponse({"iid": 11, "description": "Child body"})
            if path == f"/api/v4/projects/{self.encoded}/issues/12" and method == "GET":
                return FakeResponse({"iid": 12, "description": "Follow-up of #10\n\nAlready linked"})
            if path == f"/api/v4/projects/{self.encoded}/issues/11" and method == "PUT":
                edited_bodies.append(body["description"])
                return FakeResponse({"iid": 11, "description": body["description"], "state": "opened"})
            raise AssertionError(f"unexpected {method} {url} {body}")

        rec_old = OpenerRecorder(old_gl_handler)
        with mock.patch("pylib.forge.gitlab.urllib.request.build_opener", side_effect=rec_old.build):
            fb = self._tracker().attach_subissues(10, [11, 12])
        self.assertEqual(fb, {"parent": "#10", "attached": ["#11", "#12"], "method": "followup_note"})
        self.assertEqual(edited_bodies, ["Follow-up of #10\n\nChild body"])

        # HTTP 500 must fail loudly, not fall back to Follow-up note.
        rec_500 = OpenerRecorder(
            lambda _m, u, *_a: (_ for _ in ()).throw(http_error(u, 500, json.dumps({"message": "boom"})))
        )
        with (
            mock.patch("pylib.forge.gitlab.urllib.request.build_opener", side_effect=rec_500.build),
            self.assertRaises(TrackerError),
        ):
            self._tracker().attach_subissues(10, [11])

    def _run_cli_test(self, env: dict[str, str], rec: OpenerRecorder) -> tuple[int, dict[str, Any], str]:
        out, err = io.StringIO(), io.StringIO()
        with (
            mock.patch.dict(os.environ, env, clear=False),
            mock.patch("pylib.forge.gitlab.urllib.request.build_opener", side_effect=rec.build),
            contextlib.redirect_stdout(out),
            contextlib.redirect_stderr(err),
        ):
            rc = cli.main(["test", "--json"])
        return rc, json.loads(out.getvalue()), out.getvalue()

    def test_matching_remote_keeps_api_host_and_login_even_with_ssh_alias_or_port(self):
        for provider, driver, alias in (("github", GitHubForge, "ssh.github.com"), ("gitlab", GitLabForge, "altssh.gitlab.com")):
            for url, host in (
                ("https://git.example.com", "git.example.com"),
                (f"ssh://git@{provider}.example.com:2222", f"{provider}.example.com"),
                (f"ssh://git@{alias}:443", f"{provider}.com"),
            ):
                with self.subTest(provider=provider, url=url), tempfile.TemporaryDirectory() as repo:
                    _init_git_repo(repo, remote_url=f"{url}/code/app.git")
                    cfg = {"type": provider, "host": host, "repo": "issues/board", "authRef": "shared"}
                    forge = get_forge(cfg, repo_root=repo, env={})
                    self.assertIsInstance(forge, driver)
                    assert isinstance(forge, (GitHubForge, GitLabForge))
                    self.assertEqual((forge.host, forge.repo_slug(), forge._auth_ref), (host, "code/app", "shared"))

    def test_legacy_azure_remote_keeps_cloud_login_instead_of_selecting_gitlab(self):
        for url in ("https://acme.visualstudio.com/proj/_git/app", "acme" + "@vs-ssh.visualstudio.com:v3/acme/proj/app"):
            with self.subTest(url=url), tempfile.TemporaryDirectory() as repo:
                _init_git_repo(repo, remote_url=url)
                cfg = {"type": "azure-devops", "org": "acme", "project": "proj", "repo": "app", "authRef": "shared"}
                forge = get_forge(cfg, repo_root=repo, env={})
                self.assertIsInstance(forge, AzdoForge)
                assert isinstance(forge, AzdoForge)
                self.assertEqual((forge.host, forge.repo_slug(), forge.auth_ref), ("dev.azure.com", "acme/proj/app", "shared"))

    def test_server_collection_path_is_not_a_gitlab_subgroup(self):
        with tempfile.TemporaryDirectory() as repo:
            _init_git_repo(repo, remote_url="https://ado.example.com/TFS/coll/proj/_git/app")
            cfg = {"type": "azure-devops", "host": "https://ado.example.com/TFS", "org": "coll",
                   "project": "work", "repo": "board", "authRef": "shared"}
            forge = get_forge(cfg, repo_root=repo, env={})
            self.assertIsInstance(forge, AzdoForge)
            assert isinstance(forge, AzdoForge)
            self.assertEqual((forge.host, forge.repo_slug(), forge.auth_ref),
                             ("ado.example.com/TFS", "coll/proj/app", "shared"))

    def test_remote_selects_code_repo_without_leaking_another_services_auth_ref(self):
        for tracker, host, driver in (
            ({"type": "github", "repo": "issues/board"}, "gitlab.com", GitLabForge),
            ({"type": "azure-devops", "org": "org", "project": "work", "repo": "board"}, "github.com", GitHubForge),
            ({"type": "gitlab", "host": self.host, "repo": self.repo}, "gitlab.com", GitLabForge),
        ):
            with self.subTest(tracker=tracker), tempfile.TemporaryDirectory() as repo:
                _init_git_repo(repo, remote_url=f"https://{host}/code/app.git")
                forge = get_forge({**tracker, "authRef": "issues-only"}, repo_root=repo, env={})
                self.assertIsInstance(forge, driver)
                assert isinstance(forge, (GitHubForge, GitLabForge))
                self.assertEqual((forge.host, forge.repo_slug()), (host, "code/app"))
                self.assertIsNone(forge._auth_ref)

    def test_gitlab_issues_and_landing_pr_go_to_separate_services(self):
        with tempfile.TemporaryDirectory() as repo:
            env = {"XDG_CONFIG_HOME": repo, "GH_TOKEN": "code-token"}
            tracker_auth.set_ref("issues", tracker_type="gitlab", method="token", host=self.host,
                                 token=self.token, path=tracker_auth.auth_path(env))
            tracker = {"type": "gitlab", "host": self.host, "repo": self.repo, "authRef": "issues", "useWorkItems": False}
            _init_git_repo(repo, remote="upstream", remote_url="https://github.com/code/app.git",
                           pack={"remote": "upstream", "tracker": tracker})
            routes = {
                f"/api/v4/projects/{self.encoded}/issues": [{"iid": 7, "title": "Fix", "state": "opened"}],
                f"/api/v4/projects/{self.encoded}/members/all": [],
                f"/api/v4/projects/{self.encoded}/issues/7/notes": [],
            }
            rec = OpenerRecorder(lambda _m, u, *_a: FakeResponse(routes[_parse_url(u)[0]]))
            with mock.patch("pylib.forge.gitlab.urllib.request.build_opener", side_effect=rec.build):
                issues = get_tracker(repo_root=repo, env=env).list_issues(state="open")
            self.assertEqual(issues[0]["number"], 7)
            self.assertEqual(rec.requests[0][2]["authorization"], f"Bearer {self.token}")
            forge = get_forge(repo_root=repo, env=env)
            assert isinstance(forge, GitHubForge)
            self.assertEqual((forge.host, forge.repo_slug()), ("github.com", "code/app"))
            self.assertIsNone(forge._auth_ref)
            result = subprocess.CompletedProcess([], 0, "https://github.com/code/app/pull/12", "")
            with mock.patch("pylib.forge.github.subprocess.run", return_value=result) as gh:
                pr = forge.pr_create(title=issues[0]["title"], body="Fix", head="conveyor/landing", base="main")
            self.assertEqual(pr["number"], 12)
            self.assertEqual(gh.call_args.args[0][:5], ["gh", "pr", "create", "--repo", "code/app"])
            self.assertEqual(gh.call_args.kwargs["env"]["GH_TOKEN"], "code-token")

    def test_factory_and_cli_test_with_auth_ref_and_pack_remote(self):
        # Bug caught: get_tracker dropping owners/useWorkItems or cli `tracker test` skipping GitLab API probes,
        # leaking authRef tokens, ignoring pack.remote, or hiding authRef host mismatches.
        secret = "glpat-cli-check-4321"
        with tempfile.TemporaryDirectory() as tmp:
            xdg = os.path.join(tmp, "xdg")
            env = {"XDG_CONFIG_HOME": xdg, "HOME": os.path.join(tmp, "home")}
            store = os.path.join(xdg, "conveyor", tracker_auth.AUTH_FILE)
            tracker_auth.set_ref("gl-ref", tracker_type="gitlab", method="token", host=self.host, token=secret, path=store)
            repo_dir = os.path.join(tmp, "repo")
            _init_git_repo(
                repo_dir,
                remote_url=f"https://{self.host}/fork/ignored.git",
                pack={"remote": "upstream", "owners": ["pack_owner"], "tracker": {"type": "gitlab", "host": self.host, "authRef": "gl-ref", "useWorkItems": False}},
            )
            subprocess.run(["git", "-C", repo_dir, "remote", "add", "upstream", f"https://{self.host}/{self.repo}.git"], check=True)
            routes = {
                "/api/v4/user": {"username": "alice"},
                f"/api/v4/projects/{self.encoded}": {"path_with_namespace": self.repo, "visibility": "internal"},
                f"/api/v4/projects/{self.encoded}/labels": [{"name": "P1"}],
            }
            rec = OpenerRecorder(lambda _m, u, *_a: FakeResponse(routes[_parse_url(u)[0]]))
            orig_cwd = os.getcwd()
            os.chdir(repo_dir)
            try:
                with mock.patch.dict(os.environ, env, clear=False), mock.patch("pylib.forge.gitlab.urllib.request.build_opener", side_effect=rec.build):
                    drv = get_tracker()
                    self.assertIsInstance(drv, GitLabTracker)
                    assert isinstance(drv, GitLabTracker)
                    self.assertFalse(drv._use_work_items)
                    self.assertIn("pack_owner", drv._owners)
                rc, data, raw = self._run_cli_test(env, rec)
                self.assertEqual(rc, 0, raw)
                self.assertEqual((data["ok"], data["repo"], data["visibility"]), (True, self.repo, "private"))
                self.assertNotIn(secret, raw)
                self.assertIn("****4321", raw)
                self.assertEqual({c["name"] for c in data["checks"]}, {"config", "auth", "repo", "visibility", "labels"})

                # Host mismatch must fail the auth check.
                with open(os.path.join(repo_dir, ".conveyor", "project.json"), "w", encoding="utf-8") as f:
                    json.dump({"tracker": {"type": "gitlab", "host": "other.example.com", "repo": self.repo, "authRef": "gl-ref"}}, f)
                rc2, data2, _raw2 = self._run_cli_test(env, rec)
                self.assertEqual(rc2, 1)
                auth_c = next(c for c in data2["checks"] if c["name"] == "auth")
                self.assertFalse(auth_c["ok"])
                self.assertIn("configured for host", auth_c["detail"])
            finally:
                os.chdir(orig_cwd)

    def test_hierarchy_cache_reused_and_invalidated(self):
        # Bug caught (self-heals hfe6993a8940c): get_issue() called _fetch_work_item_hierarchy() uncached on every
        # call, so list_issues() + N get_issue() calls ran N+1 full GraphQL project scans per snapshot.
        hierarchy_calls = 0
        child_state = "OPEN"

        def handler(method, url, _headers, body, _timeout):
            nonlocal hierarchy_calls, child_state
            path, _qs = _parse_url(url)
            if path == f"/api/v4/projects/{self.encoded}/members/all":
                return FakeResponse([{"username": "owner_gl", "access_level": 50}])
            if path == f"/api/v4/projects/{self.encoded}/issues" and method == "GET":
                return FakeResponse([
                    {"iid": 1, "title": "Parent", "description": "", "labels": [], "state": "opened", "author": {"username": "owner_gl"}},
                    {"iid": 2, "title": "Child", "description": "", "labels": [], "state": "opened", "author": {"username": "owner_gl"}},
                ], headers={"X-Next-Page": ""})
            if path == f"/api/v4/projects/{self.encoded}/issues/1" and method == "GET":
                return FakeResponse({"iid": 1, "title": "Parent", "description": "", "labels": [], "state": "opened", "author": {"username": "owner_gl"}})
            if path == f"/api/v4/projects/{self.encoded}/issues/2" and method == "GET":
                return FakeResponse({"iid": 2, "title": "Child", "description": "", "labels": [], "state": "opened", "author": {"username": "owner_gl"}})
            if path == f"/api/v4/projects/{self.encoded}/issues/2" and method == "PUT":
                if body.get("state_event") == "close":
                    child_state = "CLOSED"
                return FakeResponse({"iid": 2, "state": "closed"})
            if path.endswith("/notes"):
                return FakeResponse([])
            if path == "/api/graphql":
                hierarchy_calls += 1
                return FakeResponse({"data": {"project": {"workItems": {"nodes": [
                    {"iid": "1", "state": "OPEN", "widgets": [{"parent": None, "children": {"nodes": [{"iid": "2", "state": child_state}]}}]},
                    {"iid": "2", "state": child_state, "widgets": [{"parent": {"iid": "1"}, "children": {"nodes": []}}]},
                ], "pageInfo": {"hasNextPage": False, "endCursor": None}}}}})
            raise AssertionError(f"unexpected {method} {url} {body}")

        rec = OpenerRecorder(handler)
        tr = self._tracker(env={"GITLAB_TOKEN": self.token})
        with mock.patch("pylib.forge.gitlab.urllib.request.build_opener", side_effect=rec.build):
            tr.list_issues(state="open")
            p1 = tr.get_issue(1)
            tr.get_issue(2)
            self.assertEqual(hierarchy_calls, 1, "list_issues + 2 get_issue calls should scan hierarchy once")
            self.assertEqual(p1["parts"], [{"ref": "#2", "number": 2, "open": True}])
            # Closing child invalidates the hierarchy cache so parent's parts reflect the closed child.
            tr.close_issue(2)
            p2 = tr.get_issue(1)
            self.assertEqual(hierarchy_calls, 2, "close_issue should invalidate cached hierarchy")
            self.assertEqual(p2["parts"], [{"ref": "#2", "number": 2, "open": False}])


if __name__ == "__main__":
    unittest.main()

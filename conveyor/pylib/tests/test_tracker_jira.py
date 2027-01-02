# SPDX-License-Identifier: Apache-2.0
# unit: conveyor/pylib/tracker/jira.py
# unit: conveyor/pylib/tracker/jira_config.py
# unit: conveyor/pylib/tracker/jira_adf.py
# unit: conveyor/pylib/tracker/auth.py
# unit: conveyor/pylib/tracker/base.py
# unit: conveyor/pylib/tracker/__init__.py
# unit: conveyor/pylib/tracker/cli.py
"""Contract tests for Jira Cloud (REST v3 + ADF) and Server/DC (REST v2 + PAT).

Run by conveyor/unit/unit.sh:
PYTHONPATH=conveyor python3 -S -m unittest pylib.tests.test_tracker_jira.
"""
from __future__ import annotations

import base64
import http.server
import json
import os
import tempfile
import threading
import unittest
import urllib.parse
from typing import Any
from unittest import mock

from pylib.tracker import auth as tracker_auth
from pylib.tracker import get_tracker, resolve_tracker_config
from pylib.tracker.base import CAPABILITY_KEYS, TrackerError, UnsupportedCapabilityError
from pylib.tracker.jira import (
    JiraTracker,
    build_jql,
    parse_issue_ref,
    parse_jira_endpoint,
    validate_project_key,
    validate_queue_filter,
)
from pylib.tracker.jira_adf import adf_to_markdown, markdown_to_adf


def _start_stub(handler_fn):
    class _Handler(http.server.BaseHTTPRequestHandler):
        def _handle(self):
            length = int(self.headers.get("Content-Length") or "0")
            raw_body = self.rfile.read(length) if length else b""
            body = json.loads(raw_body.decode("utf-8")) if raw_body else None
            hdrs = {k.lower(): v for k, v in self.headers.items()}
            status, resp_body, resp_headers = handler_fn(self.command, self.path, hdrs, body)
            self.send_response(status)
            self.send_header("Content-Type", "application/json")
            for k, v in (resp_headers or {}).items():
                self.send_header(k, v)
            payload = json.dumps(resp_body).encode("utf-8") if resp_body is not None else b""
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            if payload:
                self.wfile.write(payload)

        do_GET = _handle
        do_POST = _handle
        do_PUT = _handle

        def log_message(self, format: str, *args: Any) -> None:
            return None

    srv = http.server.HTTPServer(("127.0.0.1", 0), _Handler)
    thr = threading.Thread(target=srv.serve_forever, daemon=True)
    thr.start()
    return srv, thr, f"http://127.0.0.1:{srv.server_address[1]}"


class JiraAdfCodecTests(unittest.TestCase):
    def test_adf_markdown_round_trip_preserves_blocks_and_control_lines(self):
        # Bug caught: ADF codec losing headings, code blocks, links, lists, or Conveyor control lines.
        md = (
            "## Design\n\n"
            "Summary with `code`, **bold**, *em*, and [docs](https://example.com/guide).\n\n"
            "- First item\n"
            "- Second item\n\n"
            "1. Step one\n"
            "2. Step two\n\n"
            "```python\n"
            "print('hello')\n"
            "```\n\n"
            "Benefit: fast triage\n"
            "Depends on: #42\n"
            "Mockup: none (no UI change)\n\n"
            "## Done when\n\n"
            "- D1 passes"
        )
        doc = markdown_to_adf(md)
        self.assertEqual(doc["type"], "doc")
        self.assertEqual(doc["version"], 1)
        out = adf_to_markdown(doc)
        self.assertEqual(out, md)

    def test_adf_edge_cases_and_v2_passthrough(self):
        # Bug caught: unsafe javascript: links turned into ADF link marks, or v2 plain text stripped.
        self.assertEqual(markdown_to_adf(""), {"type": "doc", "version": 1, "content": []})
        self.assertEqual(adf_to_markdown(None), "")
        self.assertEqual(adf_to_markdown("h2. Wiki heading"), "h2. Wiki heading")
        unsafe = markdown_to_adf("Click [bad](javascript:alert(1)) now")
        para_content = unsafe["content"][0]["content"]
        self.assertFalse(any(mark.get("type") == "link" for node in para_content for mark in node.get("marks", [])))
        self.assertIn("[bad](javascript:alert(1))", adf_to_markdown(unsafe))


class JiraValidationAndQueueTests(unittest.TestCase):
    def test_queue_filter_validation_and_jql_wrapping(self):
        # Bug caught: queue JQL accepting ORDER BY or unbalanced parens, or failing to wrap valid clauses/filter IDs.
        self.assertEqual(validate_queue_filter(None), (None, None))
        self.assertEqual(validate_queue_filter("12345"), ("filter_id", "12345"))
        self.assertEqual(validate_queue_filter('labels = "conveyor" AND summary ~ "order by"'), ("jql", 'labels = "conveyor" AND summary ~ "order by"'))
        self.assertEqual(
            build_jql("PROJ", state="open", queue_filter='labels = "conveyor"'),
            'project = "PROJ" AND (labels = "conveyor") AND statusCategory != Done',
        )
        self.assertEqual(
            build_jql("PROJ", state="open", queue_filter="12345"),
            'project = "PROJ" AND filter = 12345 AND statusCategory != Done',
        )
        self.assertEqual(
            build_jql("PROJ", state="open", queue_filter="12345", use_queue_filter=False),
            'project = "PROJ" AND statusCategory != Done',
        )
        for bad in (
            "labels = a ORDER BY created DESC",
            "labels = a order\nby key",
            "(labels = a",
            "labels = a)",
            'summary ~ "unclosed',
            "0",
        ):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                validate_queue_filter(bad)

    def test_capabilities_endpoint_and_project_key_validation(self):
        # Bug caught: Jira advertising close_on_push/forge/create_label, accepting non-loopback HTTP, or rejecting underscore keys.
        self.assertEqual(validate_project_key("DEV_OPS"), "DEV_OPS")
        self.assertEqual(parse_issue_ref("DEV_OPS-12", "DEV_OPS"), 12)
        with self.assertRaises(ValueError):
            parse_issue_ref("OTHER-12", "DEV_OPS")
        with self.assertRaises(ValueError):
            parse_jira_endpoint("http://jira.example.com")
        cfg = resolve_tracker_config({"type": "jira", "host": "acme.atlassian.net", "project": "PROJ", "queueFilter": "12345"})
        tr = get_tracker(cfg, env={"JIRA_API_TOKEN": "tok", "JIRA_EMAIL": "bot@example.com", tracker_auth.TOKEN_HOST_ENV: "https://acme.atlassian.net"})
        assert isinstance(tr, JiraTracker)
        caps = tr.capabilities()
        self.assertEqual(tuple(caps.keys()), CAPABILITY_KEYS)
        self.assertFalse(caps["close_on_push"])
        self.assertFalse(caps["forge"])
        self.assertFalse(caps["create_label"])
        self.assertFalse(caps["edit_history"])
        with self.assertRaises(UnsupportedCapabilityError):
            tr.create_label("new-label")


class JiraCloudContractTests(unittest.TestCase):
    def test_cloud_v3_paging_adf_transitions_visibility_and_label_warning(self):
        # Bug caught: Cloud v3 missing Basic auth, nextPageToken paging, ADF payloads, transition errors, or anonymous visibility probe.
        token = "cloud-secret-token-9999"
        email = "bot@example.com"
        expected_auth = "Basic " + base64.b64encode(f"{email}:{token}".encode()).decode("ascii")
        requests: list[tuple[str, str, dict[str, str], Any]] = []
        vis_code = {"code": 403}
        transition_fail = {"on": False}
        cross_project = {"on": False}

        def handler(method, path, headers, body):
            requests.append((method, path, headers, body))
            parsed = urllib.parse.urlsplit(path)
            if parsed.path == "/rest/api/3/project/PROJ" and "authorization" not in headers:
                if vis_code["code"] == 200:
                    return 200, {"key": "PROJ"}, {}
                return vis_code["code"], {"errorMessages": ["denied"]}, {}
            if headers.get("authorization") != expected_auth:
                return 401, {"errorMessages": ["bad auth"]}, {}
            if parsed.path == "/rest/api/3/myself":
                return 200, {"accountId": "u1", "displayName": "Bot", "emailAddress": email}, {"X-RateLimit-Remaining": "99", "X-RateLimit-Limit": "100"}
            if parsed.path == "/rest/api/3/project/PROJ":
                return 200, {"key": "PROJ", "name": "Project"}, {}
            if parsed.path == "/rest/api/3/search/jql" and method == "POST":
                if cross_project["on"]:
                    return 200, {"issues": [{"id": "9", "key": "OTHER-9", "fields": {"summary": "Leak", "status": {"name": "To Do", "statusCategory": {"key": "new"}}}}], "isLast": True}, {}
                if not body.get("nextPageToken"):
                    return 200, {
                        "issues": [{"id": "1", "key": "PROJ-1", "fields": {"summary": "First", "description": markdown_to_adf("Benefit: ok\nDepends on: #2"), "status": {"name": "To Do", "statusCategory": {"key": "new"}}, "labels": ["bug"]}}],
                        "nextPageToken": "page-2", "isLast": False,
                    }, {}
                return 200, {
                    "issues": [{"id": "2", "key": "PROJ-2", "fields": {"summary": "Second", "description": markdown_to_adf("Body 2"), "status": {"name": "To Do", "statusCategory": {"key": "new"}}, "labels": []}}],
                    "isLast": True,
                }, {}
            if parsed.path == "/rest/api/3/issue/PROJ-1/transitions" and method == "GET":
                return 200, {"transitions": [
                    {"id": "21", "name": "Ship", "to": {"name": "Shipped", "statusCategory": {"key": "done"}}},
                    {"id": "31", "name": "Drop", "to": {"name": "Won't Do", "statusCategory": {"key": "done"}}},
                ]}, {}
            if parsed.path == "/rest/api/3/issue/PROJ-1/transitions" and method == "POST":
                if transition_fail["on"]:
                    return 400, {"errorMessages": ["Transition failed"], "errors": {"resolution": "Resolution is required."}}, {}
                return 204, None, {}
            if parsed.path == "/rest/api/3/issue/PROJ-1/comment" and method == "POST":
                return 201, {"id": "c1", "body": body["body"], "created": "2026-12-30T00:00:00Z"}, {}
            return 404, {"errorMessages": [f"unhandled {method} {path}"]}, {}

        srv, thr, base_url = _start_stub(handler)
        self.addCleanup(srv.server_close)
        self.addCleanup(thr.join, 5)
        self.addCleanup(srv.shutdown)

        with tempfile.TemporaryDirectory() as td:
            os.makedirs(os.path.join(td, ".conveyor"))
            with open(os.path.join(td, ".conveyor", "project.json"), "w", encoding="utf-8") as f:
                json.dump({"labels": {"built": "needs deploy", "followup": "fu", "type": "t", "priorities": ["P1"], "areaPrefix": "a:", "nonProductAreas": []}}, f)
            xdg = os.path.join(td, "xdg")
            store = tracker_auth.auth_path({"XDG_CONFIG_HOME": xdg})
            tracker_auth.set_ref("jira-c", tracker_type="jira", method="token", host=base_url, user=email, token=token, path=store)
            tr = JiraTracker(
                host=base_url, project="PROJ", queue_filter='labels = "conveyor"',
                state_map={"done": "Shipped", "canceled": "Won't Do"},
                forge_mode="none", auth_ref="jira-c", repo_root=td, env={"XDG_CONFIG_HOME": xdg},
            )
            reach = tr.reach_check()
            self.assertTrue(reach["ok"], reach)
            self.assertEqual(reach["visibility"], "private")
            by_name = {c["name"]: c for c in reach["checks"]}
            self.assertIn("2 open issues match", by_name["access"]["detail"])
            self.assertIn("needs deploy", by_name["labels"]["detail"])
            self.assertTrue(by_name["labels"].get("warning"))

            # Anonymous 200 reports public; 500 fails closed.
            vis_code["code"] = 200
            self.assertEqual(tr._check_visibility(is_cloud=True)[0], "public")
            vis_code["code"] = 500
            vis, vc = tr._check_visibility(is_cloud=True)
            self.assertIsNone(vis)
            self.assertFalse(vc["ok"])

            # nextPageToken pagination across 2 pages.
            issues = tr.list_issues(state="open")
            self.assertEqual([i["key"] for i in issues], ["PROJ-1", "PROJ-2"])
            self.assertEqual(issues[0]["number"], 1)
            self.assertIn("Depends on: #2", issues[0]["body"])
            search_calls = [r for r in requests if r[1] == "/rest/api/3/search/jql"]
            self.assertIn('project = "PROJ" AND (labels = "conveyor") AND statusCategory != Done', search_calls[0][3]["jql"])

            # Cross-project key in search results must be rejected.
            cross_project["on"] = True
            with self.assertRaisesRegex(TrackerError, "OTHER-9"):
                tr.list_issues(state="open")
            cross_project["on"] = False

            # Reconciliation call ignores queueFilter.
            tr.list_issues(state="open", use_queue_filter=False)
            self.assertEqual(requests[-1][3]["jql"], 'project = "PROJ" AND statusCategory != Done')

            # Transition discovery uses stateMap.done and posts ADF comment.
            closed = tr.close_issue("PROJ-1", reason="completed", comment="Landed on main in abc1234.")
            self.assertEqual(closed["state"], "CLOSED")
            self.assertEqual(closed["rawState"], "Shipped")
            tr_post = [r for r in requests if r[0] == "POST" and r[1] == "/rest/api/3/issue/PROJ-1/transitions"][-1]
            self.assertEqual(tr_post[3], {"transition": {"id": "21"}})
            cmt_post = [r for r in requests if r[0] == "POST" and r[1] == "/rest/api/3/issue/PROJ-1/comment"][-1]
            self.assertEqual(cmt_post[3]["body"]["type"], "doc")

            # Required-field transition error surfaces field name and message.
            transition_fail["on"] = True
            with self.assertRaisesRegex(TrackerError, r"resolution: Resolution is required"):
                tr.close_issue("PROJ-1", reason="completed")


class JiraServerContractTests(unittest.TestCase):
    def test_server_v2_pat_startat_paging_and_underscore_keys(self):
        # Bug caught: Server/DC v2 using v3 endpoints, failing Bearer PAT auth, startAt paging, or underscore keys.
        pat = "server-pat-5555"
        requests: list[tuple[str, str, dict[str, str], Any]] = []

        def handler(method, path, headers, body):
            requests.append((method, path, headers, body))
            parsed = urllib.parse.urlsplit(path)
            if parsed.path == "/jira/rest/api/2/project/DEV_OPS" and "authorization" not in headers:
                return 401, {"errorMessages": ["auth required"]}, {}
            if headers.get("authorization") != f"Bearer {pat}":
                return 401, {"errorMessages": ["invalid PAT"]}, {}
            if parsed.path == "/jira/rest/api/2/myself":
                return 200, {"name": "svc", "displayName": "Service"}, {}
            if parsed.path == "/jira/rest/api/2/search" and method == "POST":
                start = body.get("startAt", 0)
                if start == 0:
                    return 200, {
                        "startAt": 0, "maxResults": 50, "total": 2,
                        "issues": [{"id": "10", "key": "DEV_OPS-10", "fields": {"summary": "First", "description": "wiki *text*", "status": {"name": "Open", "statusCategory": {"key": "new"}}, "labels": ["ops"]}}],
                    }, {}
                return 200, {
                    "startAt": 1, "maxResults": 50, "total": 2,
                    "issues": [{"id": "11", "key": "DEV_OPS-11", "fields": {"summary": "Second", "description": "plain", "status": {"name": "Open", "statusCategory": {"key": "new"}}, "labels": []}}],
                }, {}
            if parsed.path == "/jira/rest/api/2/issue/DEV_OPS-10/comment" and method == "POST":
                return 201, {"id": "c10", "body": body["body"], "created": "2026-12-30T00:00:00Z"}, {}
            return 404, {"errorMessages": [f"unhandled {method} {path}"]}, {}

        srv, thr, base_url = _start_stub(handler)
        self.addCleanup(srv.server_close)
        self.addCleanup(thr.join, 5)
        self.addCleanup(srv.shutdown)

        tr = JiraTracker(
            host=f"{base_url}/jira", project="DEV_OPS", queue_filter="9876",
            forge_mode="none",
            env={"JIRA_PAT": pat, tracker_auth.TOKEN_HOST_ENV: f"{base_url}/jira"},
        )
        issues = tr.list_issues(state="open")
        self.assertEqual([i["key"] for i in issues], ["DEV_OPS-10", "DEV_OPS-11"])
        self.assertEqual(issues[0]["body"], "wiki *text*")
        self.assertEqual(requests[0][3]["jql"], 'project = "DEV_OPS" AND filter = 9876 AND statusCategory != Done')
        cmt = tr.comment_issue("DEV_OPS-10", "plain text comment")
        self.assertEqual(cmt["body"], "plain text comment")
        self.assertEqual(requests[-1][3], {"body": "plain text comment"})

        # Host mismatch refuses to leak JIRA_PAT to another host.
        tr_bad = JiraTracker(
            host=f"{base_url}/jira", project="DEV_OPS",
            env={"JIRA_PAT": pat, tracker_auth.TOKEN_HOST_ENV: "https://other.example.com"},
        )
        st = tr_bad.auth_status()
        self.assertFalse(st["ok"])
        self.assertNotIn(pat, json.dumps(st))

    def test_custom_statemap_reopened_and_canceled_reasons(self):
        # Bug caught (E3): _is_reopened() and _normalize_issue() ignored custom stateMap.done/canceled names,
        # missing REOPENED holds from "Shipped" -> "To Do" and labeling closed "Dropped" issues as COMPLETED.
        tr = JiraTracker(
            host="https://jira.example.com", project="PROJ",
            state_map={"done": "Shipped", "canceled": "Dropped"},
            env={"JIRA_PAT": "tok", tracker_auth.TOKEN_HOST_ENV: "https://jira.example.com"},
        )
        reopened = tr._normalize_issue({
            "id": "1", "key": "PROJ-1",
            "fields": {"summary": "Back", "status": {"name": "To Do", "statusCategory": {"key": "new"}}},
            "changelog": {"histories": [{
                "id": "h1", "created": "2026-12-30T00:00:00Z",
                "items": [{"field": "status", "fromString": "Shipped", "toString": "To Do"}],
            }]},
        })
        self.assertEqual(reopened["state"], "OPEN")
        self.assertEqual(reopened["stateReason"], "REOPENED")

        reclosed = tr._normalize_issue({
            "id": "2", "key": "PROJ-2",
            "fields": {"summary": "Again", "status": {"name": "To Do", "statusCategory": {"key": "new"}}},
            "changelog": {"histories": [
                {"id": "h1", "created": "2026-12-29T00:00:00Z", "items": [{"field": "status", "fromString": "Shipped", "toString": "To Do"}]},
                {"id": "h2", "created": "2026-12-30T00:00:00Z", "items": [{"field": "status", "fromString": "To Do", "toString": "Dropped"}]},
            ]},
        })
        self.assertIsNone(reclosed["stateReason"])

        dropped = tr._normalize_issue({
            "id": "3", "key": "PROJ-3",
            "fields": {"summary": "Drop", "status": {"name": "Dropped", "statusCategory": {"key": "done"}}},
        })
        self.assertEqual(dropped["state"], "CLOSED")
        self.assertEqual(dropped["stateReason"], "NOT_PLANNED")

        shipped = tr._normalize_issue({
            "id": "4", "key": "PROJ-4",
            "fields": {"summary": "Ship", "status": {"name": "Shipped", "statusCategory": {"key": "done"}}},
        })
        self.assertEqual(shipped["state"], "CLOSED")
        self.assertEqual(shipped["stateReason"], "COMPLETED")

    def test_cli_capabilities_and_auth_ref_driver_checks_for_jira(self):
        # Bug caught (E4): cli._cmd_capabilities() and cli._run_auth_ref_driver_checks() lacked executable checks for Jira.
        import io
        import subprocess
        from unittest import mock

        from pylib.tracker import cli

        pat = "cli-jira-pat-4444"
        seen_auth = {"fail": False}

        def handler(method, path, headers, body):
            parsed = urllib.parse.urlsplit(path)
            if parsed.path == "/rest/api/2/project/OPS" and "authorization" not in headers:
                return 403, {"errorMessages": ["denied"]}, {}
            if seen_auth["fail"] or headers.get("authorization") != f"Bearer {pat}":
                return 401, {"errorMessages": ["bad pat"]}, {}
            if parsed.path == "/rest/api/2/myself":
                return 200, {"name": "svc", "displayName": "Service"}, {}
            if parsed.path == "/rest/api/2/project/OPS":
                return 200, {"key": "OPS"}, {}
            if parsed.path == "/rest/api/2/search" and method == "POST":
                return 200, {"startAt": 0, "maxResults": 50, "total": 1, "issues": [{"id": "1", "key": "OPS-1", "fields": {"summary": "One"}}]}, {}
            return 404, {"errorMessages": [path]}, {}

        srv, thr, base_url = _start_stub(handler)
        self.addCleanup(srv.server_close)
        self.addCleanup(thr.join, 5)
        self.addCleanup(srv.shutdown)

        with tempfile.TemporaryDirectory() as td:
            xdg = os.path.join(td, "xdg")
            repo = os.path.join(td, "repo")
            os.makedirs(os.path.join(repo, ".conveyor"))
            subprocess.run(["git", "init", "-q", repo], check=True)
            tracker_cfg = {"type": "jira", "host": base_url, "project": "OPS", "forge": "none", "authRef": "jira-cli"}
            with open(os.path.join(repo, ".conveyor", "project.json"), "w", encoding="utf-8") as f:
                json.dump({"tracker": tracker_cfg}, f)
            store = tracker_auth.auth_path({"XDG_CONFIG_HOME": xdg})
            tracker_auth.set_ref("jira-cli", tracker_type="jira", method="token", host=base_url, token=pat, path=store)

            buf = io.StringIO()
            old_cwd = os.getcwd()
            try:
                os.chdir(repo)
                with mock.patch("sys.stdout", buf):
                    rc = cli._cmd_capabilities(["--json"])
            finally:
                os.chdir(old_cwd)
            self.assertEqual(rc, 0)
            cap_doc = json.loads(buf.getvalue())
            self.assertEqual(cap_doc["type"], "jira")
            self.assertFalse(cap_doc["capabilities"]["close_on_push"])
            self.assertFalse(cap_doc["capabilities"]["forge"])
            self.assertFalse(cap_doc["capabilities"]["create_label"])

            with mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": xdg}):
                _h, _r, vis, checks = cli._run_test_checks(tracker_cfg, repo, env={"XDG_CONFIG_HOME": xdg})
                self.assertEqual(vis, "private")
                by_name = {c["name"]: c for c in checks}
                self.assertEqual(by_name["auth"]["authRef"], "jira-cli")
                self.assertTrue(by_name["auth"]["ok"], by_name)
                self.assertIn("1 open issues match", by_name["access"]["detail"])
                self.assertTrue(by_name["forge"]["ok"], by_name)

                # Remote auth failure must overwrite the local token check via include_auth=True.
                seen_auth["fail"] = True
                _h, _r, _v, bad_checks = cli._run_test_checks(tracker_cfg, repo, env={"XDG_CONFIG_HOME": xdg})
                bad_auth = {c["name"]: c for c in bad_checks}["auth"]
                self.assertFalse(bad_auth["ok"], bad_checks)
                self.assertEqual(bad_auth["authRef"], "jira-cli")

    def test_reach_check_pack_label_states(self):
        # Bug caught (F8): _check_pack_label_spaces() swallowed read/parse/refusal errors as [], so reach_check()
        # reported pack labels valid even when .conveyor/project.json was invalid, refused or missing.
        pat = "lbl-jira-pat-1234"

        def handler(method, path, headers, body):
            parsed = urllib.parse.urlsplit(path)
            if parsed.path == "/rest/api/2/project/OPS" and "authorization" not in headers:
                return 403, {"errorMessages": ["denied"]}, {}
            if parsed.path == "/rest/api/2/myself":
                return 200, {"name": "svc", "displayName": "Service"}, {}
            if parsed.path == "/rest/api/2/project/OPS":
                return 200, {"key": "OPS"}, {}
            if parsed.path == "/rest/api/2/search" and method == "POST":
                return 200, {"startAt": 0, "maxResults": 50, "total": 0, "issues": []}, {}
            return 404, {"errorMessages": [path]}, {}

        srv, thr, base_url = _start_stub(handler)
        self.addCleanup(srv.server_close)
        self.addCleanup(thr.join, 5)
        self.addCleanup(srv.shutdown)

        with tempfile.TemporaryDirectory() as td:
            repo = os.path.join(td, "repo")
            cfg_dir = os.path.join(repo, ".conveyor")
            os.makedirs(cfg_dir)
            pack_path = os.path.join(cfg_dir, "project.json")
            tr = JiraTracker(
                host=base_url, project="OPS", forge_mode="none", repo_root=repo,
                env={"JIRA_PAT": pat, tracker_auth.TOKEN_HOST_ENV: base_url},
            )

            # Missing project.json must not claim labels are valid.
            res_miss = tr.reach_check()
            lbl_miss = {c["name"]: c for c in res_miss["checks"]}["labels"]
            self.assertTrue(lbl_miss["ok"])
            self.assertNotIn("labels are valid", lbl_miss["detail"])
            self.assertIn("no pack labels checked", lbl_miss["detail"])

            # Invalid JSON project.json fails the labels check.
            with open(pack_path, "w", encoding="utf-8") as f:
                f.write("{broken")
            res_bad = tr.reach_check()
            lbl_bad = {c["name"]: c for c in res_bad["checks"]}["labels"]
            self.assertFalse(res_bad["ok"])
            self.assertFalse(lbl_bad["ok"])
            self.assertIn("could not read .conveyor/project.json", lbl_bad["detail"])

            # Symlinked project.json is refused and fails the labels check.
            os.unlink(pack_path)
            outside = os.path.join(td, "outside.json")
            with open(outside, "w", encoding="utf-8") as f:
                json.dump({"labels": {"type": "bug"}}, f)
            os.symlink(outside, pack_path)
            res_sym = tr.reach_check()
            lbl_sym = {c["name"]: c for c in res_sym["checks"]}["labels"]
            self.assertFalse(res_sym["ok"])
            self.assertFalse(lbl_sym["ok"])
            self.assertIn("symlink", lbl_sym["detail"])
            os.unlink(pack_path)

            # Present empty object reports valid labels (distinct from missing pack above).
            with open(pack_path, "w", encoding="utf-8") as f:
                f.write("{}")
            res_empty = tr.reach_check()
            lbl_empty = {c["name"]: c for c in res_empty["checks"]}["labels"]
            self.assertTrue(res_empty["ok"])
            self.assertEqual(lbl_empty["detail"], "pack labels are valid for Jira (no spaces)")

            # Clean pack reports valid labels via the shared tracker cli pack reader.
            from ..tracker import cli as tracker_cli
            with open(pack_path, "w", encoding="utf-8") as f:
                json.dump({"labels": {"type": "bug", "priorities": ["p1"]}}, f)
            with mock.patch.object(tracker_cli, "_read_pack_opt", wraps=tracker_cli._read_pack_opt) as read_opt:
                res_ok = tr.reach_check()
            read_opt.assert_called_once_with(repo)
            lbl_ok = {c["name"]: c for c in res_ok["checks"]}["labels"]
            self.assertTrue(res_ok["ok"])
            self.assertTrue(lbl_ok["ok"])
            self.assertNotIn("warning", lbl_ok)
            self.assertEqual(lbl_ok["detail"], "pack labels are valid for Jira (no spaces)")

            # Spaced label keeps warning result.
            with open(pack_path, "w", encoding="utf-8") as f:
                json.dump({"labels": {"type": "needs triage"}}, f)
            res_warn = tr.reach_check()
            lbl_warn = {c["name"]: c for c in res_warn["checks"]}["labels"]
            self.assertTrue(res_warn["ok"])
            self.assertTrue(lbl_warn["ok"])
            self.assertTrue(lbl_warn.get("warning"))
            self.assertIn("needs triage", lbl_warn["detail"])


if __name__ == "__main__":
    unittest.main()

# SPDX-License-Identifier: Apache-2.0
# unit: conveyor/pylib/tracker/azdo.py
# unit: conveyor/pylib/tracker/azdo_config.py
# unit: conveyor/pylib/tracker/azdo_html.py
# unit: conveyor/pylib/tracker/__init__.py
# unit: conveyor/pylib/tracker/cli.py
# unit: conveyor/pylib/tracker/auth.py
# unit: conveyor/pylib/tracker/base.py
# unit: conveyor/pylib/forge/azdo.py
# unit: conveyor/pylib/forge/__init__.py
"""Unit tests for the Azure DevOps Boards Tracker driver, HTML->Markdown conversion, and factory wiring."""
from __future__ import annotations

import base64
import contextlib
import http.server
import io
import json
import os
import subprocess
import tempfile
import threading
import unittest
from typing import Self
from unittest import mock

from pylib import forge as forge_pkg
from pylib.forge.azdo import (
    AUTO_CLOSE_ON_PUSH,
    EDIT_HISTORY,
    AzdoForge,
    format_close_trailer,
)
from pylib.forge.base import ForgeError
from pylib.tracker import auth, cli, get_forge, get_tracker, resolve_tracker_config
from pylib.tracker.azdo import (
    AZDO_RESOURCE_ID,
    STATE_MAP_PRESETS,
    AzdoTracker,
    html_to_markdown,
    parse_base_url,
    parse_tags,
    parse_updates,
    resolve_state_map,
    validate_markdown_fields,
)
from pylib.tracker.base import CAPABILITY_KEYS, TrackerError, UnsupportedCapabilityError


class _FakeResp:
    def __init__(self, payload: object, headers: dict[str, str] | None = None) -> None:
        self._raw = json.dumps(payload).encode("utf-8")
        self.headers = headers or {}

    def read(self) -> bytes:
        return self._raw

    def __enter__(self) -> Self:
        return self

    def __exit__(self, *args: object) -> bool:
        return False


class AzdoUrlAndConfigTests(unittest.TestCase):
    def test_parse_base_url_cloud_onprem_and_refusals(self):
        # Bug caught: parse_base_url rejecting on-prem virtual dirs, allowing cleartext remote HTTP, or accepting userinfo.
        self.assertEqual(parse_base_url(None), ("dev.azure.com", "https://dev.azure.com"))
        self.assertEqual(parse_base_url("dev.azure.com"), ("dev.azure.com", "https://dev.azure.com"))
        self.assertEqual(
            parse_base_url("https://tfs.corp.example.com:8443/tfs/"),
            ("tfs.corp.example.com:8443/tfs", "https://tfs.corp.example.com:8443/tfs"),
        )
        self.assertEqual(
            parse_base_url("http://127.0.0.1:45678"),
            ("127.0.0.1:45678", "http://127.0.0.1:45678"),
        )
        for bad in (
            "http://tfs.corp.example.com/tfs",
            "https://user:pass@azdo.example.com",
            "https://dev.azure.com?foo=1",
            "https://dev.azure.com/a/../b",
            "ftp://dev.azure.com",
            "https://dev.azure.com\\bad",
        ):
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                parse_base_url(bad)

    def test_state_map_presets_custom_overrides_and_markdown_fields_validation(self):
        # Bug caught: stateMap presets diverging from Agile/Basic/Scrum, unknown keys passing, or markdownFields bool accepted.
        self.assertEqual(resolve_state_map(None).preset, "Agile")
        for preset, mapping in STATE_MAP_PRESETS.items():
            sm = resolve_state_map(mapping)
            self.assertEqual(sm.preset, preset)
        custom = resolve_state_map({"open": "Triaged, Active", "closed": "Verified", "notPlanned": "WontFix"})
        self.assertIsNone(custom.preset)
        self.assertEqual(custom.open_states, ("Triaged", "Active"))
        self.assertTrue(custom.is_open("triaged"))
        self.assertTrue(custom.is_closed("WontFix"))

        for bad_sm in ({"bogus": "X"}, {"open": "   "}, {"closed": ""}):
            with self.subTest(bad_sm=bad_sm), self.assertRaises(ValueError):
                resolve_state_map(bad_sm)

        self.assertEqual(validate_markdown_fields(None), ("System.Description",))
        self.assertEqual(validate_markdown_fields([]), ())
        self.assertEqual(validate_markdown_fields(["System.Description", "Custom.Notes"]), ("System.Description", "Custom.Notes"))
        for bad_mf in (True, "System.Description", [""], [123]):
            with self.subTest(bad_mf=bad_mf), self.assertRaises((ValueError, TypeError)):
                validate_markdown_fields(bad_mf)

    def test_factory_registers_azdo_and_preserves_loopback_http(self):
        # Bug caught: resolve_tracker_config dropping http:// on loopback mock URLs or get_tracker refusing azure-devops.
        cfg = resolve_tracker_config(
            {
                "type": "azure-devops",
                "host": "http://127.0.0.1:9999",
                "org": "acme",
                "project": "My Proj",
                "stateMap": STATE_MAP_PRESETS["Scrum"],
                "markdownFields": ["System.Description"],
            },
            repo_root="/tmp/none",
        )
        self.assertEqual(cfg["host"], "http://127.0.0.1:9999")
        drv = get_tracker(cfg, repo_root="/tmp/none", env={"AZDO_PAT": "pat-1234"})
        assert isinstance(drv, AzdoTracker)
        self.assertEqual(drv.base_url, "http://127.0.0.1:9999")
        self.assertEqual(drv.issue_url("#42"), "http://127.0.0.1:9999/acme/My%20Proj/_workitems/edit/42")
        caps = drv.capabilities()
        self.assertEqual(tuple(caps.keys()), CAPABILITY_KEYS)
        self.assertTrue(caps["label_events"])
        self.assertFalse(caps["edit_history"])
        with self.assertRaises(TrackerError):
            resolve_tracker_config({"type": "azure-devops", "markdownFields": True}, repo_root="/tmp/none")

    def test_get_tracker_azdo_reads_pack_once(self):
        # Bug caught: get_tracker() called cli._read_pack() a second time on the azure-devops branch instead of reusing pack.
        with tempfile.TemporaryDirectory() as tmp:
            cfg_dir = os.path.join(tmp, ".conveyor")
            os.makedirs(cfg_dir)
            with open(os.path.join(cfg_dir, "project.json"), "w", encoding="utf-8") as fh:
                json.dump(
                    {
                        "tracker": {
                            "type": "azure-devops",
                            "host": "http://127.0.0.1:9999",
                            "org": "acme",
                            "project": "My Proj",
                        },
                        "owners": ["owner@example.com"],
                    },
                    fh,
                )
            with mock.patch.object(cli, "_read_pack", wraps=cli._read_pack) as read_pack:
                drv = get_tracker(repo_root=tmp, env={"AZDO_PAT": "pat-1234"})
            assert isinstance(drv, AzdoTracker)
            self.assertEqual(read_pack.call_count, 1)
            self.assertEqual(drv._owners, frozenset({"owner@example.com"}))


class AzdoAuthTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.xdg = os.path.join(self.tmp.name, "xdg")
        self.store = os.path.join(self.xdg, "conveyor", auth.AUTH_FILE)

    def test_auth_precedence_and_no_secret_leak(self):
        # Bug caught: authRef failing open to AZDO_PAT/az, Basic auth missing leading colon, or raw secrets leaking.
        pat_secret = "pat-super-secret-8765"
        auth.set_ref("ado-tok", tracker_type="azure-devops", method="token", host="dev.azure.com", token=pat_secret, path=self.store)
        auth.set_ref("ado-env", tracker_type="azure-devops", method="env", host="dev.azure.com", env_var="CUSTOM_PAT", path=self.store)
        auth.set_ref("ado-cli", tracker_type="azure-devops", method="cli", host="dev.azure.com", path=self.store)

        base_env = {"XDG_CONFIG_HOME": self.xdg, "HOME": os.path.join(self.tmp.name, "home")}
        expected_basic = "Basic " + base64.b64encode(f":{pat_secret}".encode()).decode("ascii")

        # 1. authRef token wins and is masked in auth_status.
        drv_tok = AzdoTracker(org="acme", project="proj", auth_ref="ado-tok", env={**base_env, "AZDO_PAT": "ignored"})
        header, st = drv_tok._resolve_auth()
        self.assertEqual(header, expected_basic)
        self.assertTrue(st["ok"])
        self.assertNotIn(pat_secret, json.dumps(st))
        self.assertIn("****8765", st["detail"])

        # 2. authRef env fails closed when env var is missing even if AZDO_PAT is set.
        drv_env_miss = AzdoTracker(org="acme", project="proj", auth_ref="ado-env", env={**base_env, "AZDO_PAT": "ignored"})
        header, st = drv_env_miss._resolve_auth()
        self.assertIsNone(header)
        self.assertFalse(st["ok"])
        self.assertIn("CUSTOM_PAT", st["detail"])

        # 3. Default AZDO_PAT Basic auth when no authRef is set.
        drv_pat = AzdoTracker(org="acme", project="proj", env={**base_env, "AZDO_PAT": pat_secret})
        header, st = drv_pat._resolve_auth()
        self.assertEqual(header, expected_basic)
        self.assertNotIn(pat_secret, json.dumps(st))

        # 4. Entra bearer token reuse via az account get-access-token.
        entra = "eyJ.secret.bearer.9999"
        seen_cmds: list[list[str]] = []

        def fake_az(cmd, **_kw):
            seen_cmds.append(list(cmd))
            return subprocess.CompletedProcess(cmd, 0, json.dumps({"accessToken": entra}), "")

        with mock.patch("pylib.tracker.azdo.subprocess.run", side_effect=fake_az):
            drv_cli = AzdoTracker(org="acme", project="proj", auth_ref="ado-cli", env=base_env)
            header, st = drv_cli._resolve_auth()
            self.assertEqual(header, f"Bearer {entra}")
            self.assertTrue(st["ok"])
            self.assertNotIn(entra, json.dumps(st))
            # Second call reuses cached token instead of respawning az.
            header2, _st2 = drv_cli._resolve_auth()
            self.assertEqual(header2, f"Bearer {entra}")
        self.assertEqual(len(seen_cmds), 1)
        self.assertIn(AZDO_RESOURCE_ID, seen_cmds[0])

    def test_auth_refuses_host_mismatch_for_auth_ref_pat_and_az(self):
        # Bug caught: authRef, AZDO_PAT, or az Entra token sent to an attacker-controlled or downgraded tracker.host.
        pat_secret = "pat-host-bound-1234"
        auth.set_ref("ado-tok", tracker_type="azure-devops", method="token", host="dev.azure.com", token=pat_secret, path=self.store)
        auth.set_ref("ado-env", tracker_type="azure-devops", method="env", host="dev.azure.com", env_var="CUSTOM_PAT", path=self.store)
        auth.set_ref("ado-cli", tracker_type="azure-devops", method="cli", host="dev.azure.com", path=self.store)
        auth.set_ref("ado-default", tracker_type="azure-devops", method="token", token=pat_secret, path=self.store)
        auth.set_ref("ado-https-local", tracker_type="azure-devops", method="token", host="127.0.0.1:45678", token=pat_secret, path=self.store)
        auth.set_ref("ado-onprem", tracker_type="azure-devops", method="token", host="https://tfs.corp.example.com/tfs", token=pat_secret, path=self.store)

        base_env = {"XDG_CONFIG_HOME": self.xdg, "HOME": os.path.join(self.tmp.name, "home")}

        with mock.patch("pylib.tracker.azdo.subprocess.run", side_effect=AssertionError("az must not run on host mismatch")):
            for ref, extra_env in (("ado-tok", {}), ("ado-env", {"CUSTOM_PAT": pat_secret}), ("ado-cli", {})):
                for bad_host in ("https://collector.example.com", "http://127.0.0.1:45678"):
                    with self.subTest(ref=ref, bad_host=bad_host):
                        drv = AzdoTracker(host=bad_host, org="acme", project="proj", auth_ref=ref, env={**base_env, **extra_env})
                        header, st = drv._resolve_auth()
                        self.assertIsNone(header)
                        self.assertFalse(st["ok"])
                        self.assertIn("scoped to", st["detail"])
                        self.assertNotIn(pat_secret, json.dumps(st))

            # Missing host on authRef defaults to dev.azure.com only.
            drv_def_ok = AzdoTracker(host="dev.azure.com", org="acme", project="proj", auth_ref="ado-default", env=base_env)
            self.assertIsNotNone(drv_def_ok._resolve_auth()[0])
            drv_def_bad = AzdoTracker(host="https://collector.example.com", org="acme", project="proj", auth_ref="ado-default", env=base_env)
            self.assertIsNone(drv_def_bad._resolve_auth()[0])

            # Scheme downgrade (https://127.0.0.1:45678 ref vs http://127.0.0.1:45678 target) is refused.
            drv_downgrade = AzdoTracker(host="http://127.0.0.1:45678", org="acme", project="proj", auth_ref="ado-https-local", env=base_env)
            self.assertIsNone(drv_downgrade._resolve_auth()[0])

            # Matching normalized on-prem base URL (trailing slash ignored) succeeds.
            drv_onprem = AzdoTracker(host="https://tfs.corp.example.com/tfs/", org="acme", project="proj", auth_ref="ado-onprem", env=base_env)
            self.assertIsNotNone(drv_onprem._resolve_auth()[0])

            # Bare AZDO_PAT and bare az CLI token are restricted to dev.azure.com.
            for bad_host in ("https://collector.example.com", "http://127.0.0.1:45678"):
                with self.subTest(source="AZDO_PAT", bad_host=bad_host):
                    drv_pat = AzdoTracker(host=bad_host, org="acme", project="proj", env={**base_env, "AZDO_PAT": pat_secret})
                    header, st = drv_pat._resolve_auth()
                    self.assertIsNone(header)
                    self.assertFalse(st["ok"])
                    self.assertIn("AZDO_PAT", st["detail"])
                    self.assertNotIn(pat_secret, json.dumps(st))
                with self.subTest(source="az", bad_host=bad_host):
                    drv_az = AzdoTracker(host=bad_host, org="acme", project="proj", env=base_env)
                    header, st = drv_az._resolve_auth()
                    self.assertIsNone(header)
                    self.assertFalse(st["ok"])
                    self.assertIn("az CLI", st["detail"])


class AzdoHtmlMarkdownTests(unittest.TestCase):
    def test_html_to_markdown_converts_legacy_ado_markup(self):
        # Bug caught: legacy ADO HTML descriptions losing headings, lists, fences, links, emphasis, entities, or CRLF->LF.
        raw = (
            "<html><body>\r\n"
            "<h1>Title &amp; Scope</h1>\r\n"
            "<div><p>Intro with <strong>bold</strong>, <em>italic</em>, "
            "<code>inline()</code>, and <a href=\"https://example.com/doc\">docs</a>.</p>\r\n"
            "<ul><li>First item</li><li>Second item<ul><li>Nested</li></ul></li></ul>\r\n"
            "<ol><li>Step one</li><li>Step two</li></ol>\r\n"
            "<pre><code class=\"language-python\">if x &lt; 2:\r\n    print(&quot;ok&quot;)\r\n</code></pre>\r\n"
            "<script>alert(1)</script>\r\n"
            "<p>Use &nbsp;<code>```</code> carefully &amp; cleanly.</p>\r\n"
            "</div></body></html>"
        )
        md = html_to_markdown(raw)
        self.assertNotIn("\r", md)
        self.assertNotIn("alert(1)", md)
        self.assertIn("# Title & Scope", md)
        self.assertIn("**bold**", md)
        self.assertIn("*italic*", md)
        self.assertIn("`inline()`", md)
        self.assertIn("[docs](https://example.com/doc)", md)
        self.assertIn("- First item\n- Second item\n  - Nested", md)
        self.assertIn("1. Step one\n2. Step two", md)
        self.assertIn('```python\nif x < 2:\n    print("ok")\n```', md)
        self.assertIn("```` ``` ````", md)

    def test_pre_with_backticks_uses_longer_fence(self):
        # Bug caught: triple backticks inside <pre> closing the generated Markdown fence prematurely.
        raw = "<pre><code>example:\n```bash\necho hi\n```</code></pre>"
        md = html_to_markdown(raw)
        self.assertTrue(md.startswith("````\n"), md)
        self.assertTrue(md.endswith("\n````"), md)


class AzdoDriverApiTests(unittest.TestCase):
    def _make_driver(self, handler, **kwargs):
        calls: list[tuple[str, str, str | None, object | None]] = []

        def fake_open(req, timeout=None):
            raw_body = req.data.decode("utf-8") if req.data else None
            parsed_body = json.loads(raw_body) if raw_body else None
            calls.append((req.get_method(), req.full_url, req.get_header("Content-type"), parsed_body))
            return handler(req.get_method(), req.full_url, parsed_body, req.headers)

        drv = AzdoTracker(
            host=kwargs.pop("host", "dev.azure.com"),
            org=kwargs.pop("org", "acme"),
            project=kwargs.pop("project", "proj"),
            env=kwargs.pop("env", {"AZDO_PAT": "pat-test-1111"}),
            **kwargs,
        )
        patcher = mock.patch.object(drv._opener, "open", side_effect=fake_open)
        patcher.start()
        self.addCleanup(patcher.stop)
        return drv, calls

    def test_missing_hand_closed_children_are_not_reported_open(self):
        parent = {"id": 1, "fields": {"System.State": "Active"}, "relations": [
            {"rel": "System.LinkTypes.Hierarchy-Forward", "url": f"https://dev.azure.com/acme/proj/_apis/wit/workItems/{i}"}
            for i in (2, 3, 4)]}
        drv = AzdoTracker(org="acme", project="proj", env={"AZDO_PAT": "test"})
        children = {"value": [{"id": i, "fields": {"System.State": "Closed"}} for i in (2, 3)]}
        # A Task outside the parent's state map must neither block the list nor count as closed.
        children["value"].append({"id": 4, "fields": {"System.WorkItemType": "Task", "System.State": "In Progress"}})
        with mock.patch.object(drv, "_fetch_team_members", return_value=frozenset()), mock.patch.object(
            drv, "_request_json", side_effect=[
                parent, children, {"workItems": [{"id": 1}]}, {"value": [parent]}, children,
                {"workItems": []}, parent, {"value": []},
            ]
        ) as request:
            self.assertEqual([p["open"] for p in drv.get_issue(1)["parts"]], [False, False, True])
            self.assertEqual(request.call_args.kwargs["body"]["ids"], [2, 3, 4])
            self.assertEqual([p["open"] for p in drv.list_issues()[0]["parts"]], [False, False, True])
            with self.assertRaisesRegex(TrackerError, "omitted children"):
                drv.get_issue(1)

    def test_list_issues_batches_200_maps_fields_and_post_filters_tags(self):
        # Bug caught: WIQL hydration exceeding 200 IDs/batch, CONTAINS matching P10 for P1, or wrong hierarchy/owner mapping.
        ids = list(range(1, 402))  # 401 -> batches of 200, 200, 1
        batch_sizes: list[int] = []
        wiql_queries: list[str] = []

        def handler(method, url, body, _headers):
            if "/_apis/wit/wiql" in url:
                wiql_queries.append(body["query"])
                self.assertIn("[System.TeamProject] = 'proj'", body["query"])
                self.assertIn("[System.AreaPath] UNDER 'proj\\Team'", body["query"])
                if "EVER [System.State] = 'Closed'" in body["query"]:
                    return _FakeResp({"workItems": [{"id": 1}]})
                return _FakeResp({"workItems": [{"id": i} for i in ids]})
            if "/workitems/1/updates?" in url:
                return _FakeResp({"value": [{"fields": {"System.State": {"oldValue": "Closed", "newValue": "Active"}}}]})
            if "/_apis/wit/workitemsbatch" in url:
                self.assertNotIn("fields", body)
                self.assertEqual(body["$expand"], "Relations")
                batch_sizes.append(len(body["ids"]))
                items = []
                for wid in body["ids"]:
                    if wid == 1:
                        items.append({
                            "id": 1,
                            "fields": {
                                "System.Title": "Parent item",
                                "System.Description": "<h2>Heading</h2><p>Body</p>",
                                "System.State": "Active",
                                "System.Tags": "P1; area:core",
                                "System.IterationPath": "proj\\2026\\Sprint 12",
                                "System.CreatedBy": {"uniqueName": "owner@example.com", "displayName": "Owner"},
                                "System.WorkItemType": "Issue",
                            },
                            "multilineFieldsFormat": {"System.Description": "Html"},
                            "relations": [
                                {"rel": "System.LinkTypes.Hierarchy-Forward", "url": "https://dev.azure.com/acme/proj/_apis/wit/workItems/2"}
                            ],
                        })
                    elif wid == 2:
                        items.append({
                            "id": 2,
                            "fields": {
                                "System.Title": "Child item",
                                "System.Description": "## Done when\n<div>Keep literal</div>",
                                "System.State": "New",
                                "System.Tags": "P10",
                                "System.CreatedBy": {"uniqueName": "member@example.com"},
                            },
                            "multilineFieldsFormat": {"System.Description": "Markdown"},
                            "relations": [
                                {"rel": "System.LinkTypes.Hierarchy-Reverse", "url": "https://dev.azure.com/acme/proj/_apis/wit/workItems/1"}
                            ],
                        })
                    else:
                        items.append({
                            "id": wid,
                            "fields": {
                                "System.Title": f"Item {wid}",
                                "System.Description": "",
                                "System.State": "New",
                                "System.Tags": "P10",
                                "System.CreatedBy": {"uniqueName": "outsider@example.com"},
                            },
                        })
                return _FakeResp({"value": items})
            if "/teams?" in url:
                return _FakeResp({"value": [{"id": "t-1"}]})
            if "/teams/t-1/members" in url:
                return _FakeResp({"value": [{"identity": {"uniqueName": "member@example.com"}}]})
            raise AssertionError(f"unexpected {method} {url}")

        drv, _calls = self._make_driver(handler, area_path="proj\\Team", owners=["owner@example.com"])
        # Without label filter: verifies 3 batches and owner/member/none + HTML vs Markdown format guard.
        all_items = drv.list_issues(state="open")
        self.assertEqual(batch_sizes, [200, 200, 1])
        self.assertEqual(len(all_items), 401)
        first, second, third = all_items[0], all_items[1], all_items[2]
        # A reopened work item used to bypass the owner hold. Only its updates should be read.
        self.assertEqual(first["stateReason"], "REOPENED")
        self.assertIsNone(second["stateReason"])
        self.assertEqual(first["key"], "#1")
        self.assertEqual(first["url"], "https://dev.azure.com/acme/proj/_workitems/edit/1")
        self.assertEqual(first["body"], "## Heading\n\nBody")
        self.assertEqual(first["milestone"], {"title": "Sprint 12"})
        self.assertEqual(first["authorAssociation"], "OWNER")
        self.assertEqual(first["subIssues"], [2])
        self.assertEqual(first["parts"], [{"ref": "#2", "number": 2, "open": True}])
        # Explicit Markdown format must NOT strip <div>.
        self.assertEqual(second["body"], "## Done when\n<div>Keep literal</div>")
        self.assertEqual(second["authorAssociation"], "MEMBER")
        self.assertEqual(second["parent"], 1)
        self.assertEqual(second["umbrella"], 1)
        self.assertEqual(third["authorAssociation"], "NONE")

        # Exact tag post-filter: P1 must NOT match P10.
        p1_only = drv.list_issues(state="open", labels=["P1"])
        self.assertIn("[System.Tags] CONTAINS 'P1'", wiql_queries[-1])
        self.assertEqual([i["number"] for i in p1_only], [1])
        self.assertEqual(parse_tags("P1; area:core ; ; P1"), ["P1", "area:core"])

    def test_create_edit_comment_close_reopen_and_attach_subissues(self):
        # Bug caught: create/edit omitting multilineFieldsFormat=Markdown, comments missing format=markdown, or wrong close state.
        def handler(method, url, body, _headers):
            if "/teams?" in url:
                return _FakeResp({"value": []})
            if "/wit/workitems/$Issue" in url and method == "POST":
                return _FakeResp({"id": 50, "fields": {"System.Title": "T", "System.Description": "B", "System.State": "To Do", "System.Tags": "bug"}})
            if "/wit/workitems/50/comments" in url and method == "POST":
                return _FakeResp({"id": 900, "url": "https://dev.azure.com/acme/proj/_workitems/edit/50#900"})
            if "/wit/workitems/50?" in url and method == "PATCH":
                return _FakeResp({"id": 50, "fields": {"System.Title": "T2", "System.Description": "## Done", "System.State": "To Do", "System.Tags": "bug; P1"}})
            if "/wit/workitems/50?" in url and method == "GET":
                return _FakeResp({"id": 50, "fields": {"System.Title": "T", "System.Description": "B", "System.State": "To Do", "System.Tags": "bug"}})
            if "/wit/tags?" in url and method == "GET":
                return _FakeResp({"value": [{"name": "bug", "id": "tag-1", "active": True}]})
            raise AssertionError(f"unexpected {method} {url}")

        drv, calls = self._make_driver(handler, state_map=STATE_MAP_PRESETS["Basic"])
        drv.create_issue("T", "Line1\r\nLine2", labels=["bug"])
        create_call = next(c for c in calls if "/$Issue" in c[1])
        self.assertEqual(create_call[2], "application/json-patch+json")
        self.assertIn({"op": "add", "path": "/multilineFieldsFormat/System.Description", "value": "Markdown"}, create_call[3])
        self.assertIn({"op": "add", "path": "/fields/System.Description", "value": "Line1\nLine2"}, create_call[3])

        drv.edit_issue(50, title="T2", body="## Done", add_labels=["P1"])
        edit_call = next(c for c in calls if c[0] == "PATCH" and "/workitems/50?" in c[1])
        self.assertIn({"op": "add", "path": "/multilineFieldsFormat/System.Description", "value": "Markdown"}, edit_call[3])
        self.assertIn({"op": "add", "path": "/fields/System.Tags", "value": "bug; P1"}, edit_call[3])

        drv.comment_issue(50, "**note**")
        comment_call = next(c for c in calls if "/comments" in c[1])
        self.assertIn("api-version=7.1-preview.4", comment_call[1])
        self.assertIn("format=markdown", comment_call[1])
        self.assertEqual(comment_call[3], {"text": "**note**"})

        tags = drv.list_labels()
        self.assertEqual([t["name"] for t in tags], ["bug"])
        tags_call = next(c for c in calls if "/wit/tags?" in c[1])
        self.assertIn("api-version=7.1-preview.1", tags_call[1])

        closed = drv.close_issue(50, reason="not planned")
        self.assertEqual(closed["rawState"], "Done")
        # Landing supplies a comment, which used to prevent the transition entirely.
        drv.close_issue(50, reason="completed", comment="Landed on main.")
        self.assertEqual(calls[-1][3], [
            {"op": "add", "path": "/fields/System.State", "value": "Done"},
            {"op": "add", "path": "/fields/System.History", "value": "Landed on main."},
        ])
        reopened = drv.reopen_issue(50)
        self.assertEqual(reopened["rawState"], "To Do")
        attached = drv.attach_subissues(50, [51, 52])
        self.assertEqual(attached, {"parent": "#50", "attached": ["#51", "#52"]})
        attach_call = calls[-1]
        self.assertEqual(attach_call[3][0]["value"]["rel"], "System.LinkTypes.Hierarchy-Forward")

        with self.assertRaises(UnsupportedCapabilityError):
            drv.create_label("new-tag")

    def test_parse_updates_tracks_tag_and_reopen_events(self):
        # Bug caught: /updates parser dropping tag removals, using 9999 sentinel timestamp, or missing closed->open reopen.
        sm = resolve_state_map(STATE_MAP_PRESETS["Agile"])
        raw_updates = [
            {
                "id": 1,
                "rev": 1,
                "revisedDate": "9999-01-01T00:00:00Z",
                "revisedBy": {"uniqueName": "owner@example.com"},
                "fields": {
                    "System.ChangedDate": {"newValue": "2026-12-01T10:00:00Z"},
                    "System.Tags": {"oldValue": None, "newValue": "bug; benefit-approved"},
                },
            },
            {
                "id": 2,
                "rev": 2,
                "revisedDate": "2026-12-02T10:00:00Z",
                "revisedBy": {"uniqueName": "triager@example.com"},
                "fields": {
                    "System.Tags": {"oldValue": "bug; benefit-approved", "newValue": "bug"},
                    "System.State": {"oldValue": "Closed", "newValue": "Active"},
                },
            },
            {
                "id": 3,
                "rev": 3,
                "revisedDate": "2026-12-03T10:00:00Z",
                "revisedBy": {"uniqueName": "triager@example.com"},
                "fields": {
                    "System.State": {"oldValue": "New", "newValue": "Active"},
                },
            },
        ]
        labels, reopens = parse_updates(raw_updates, sm)
        self.assertEqual(
            [(e["__typename"], e["label"]["name"], e["createdAt"], e["actor"]["login"]) for e in labels],
            [
                ("LabeledEvent", "bug", "2026-12-01T10:00:00Z", "owner@example.com"),
                ("LabeledEvent", "benefit-approved", "2026-12-01T10:00:00Z", "owner@example.com"),
                ("UnlabeledEvent", "benefit-approved", "2026-12-02T10:00:00Z", "triager@example.com"),
            ],
        )
        self.assertEqual(len(reopens), 1)
        self.assertEqual(reopens[0]["fromState"], "Closed")
        self.assertEqual(reopens[0]["toState"], "Active")

    def test_reach_check_validates_state_map_and_visibility(self):
        # Bug caught: reach_check passing when configured stateMap state is missing or visibility cannot be read.
        def handler(_method, url, _body, _headers):
            if "/_apis/wit/wiql" in url:
                return _FakeResp({"workItems": [{"id": 7}]})
            if "/workitemtypes/Issue/states" in url:
                return _FakeResp({"value": [{"name": "New"}, {"name": "Active"}, {"name": "Closed"}]})
            if "/_apis/projects/proj" in url:
                return _FakeResp({"name": "proj", "visibility": "private"})
            raise AssertionError(f"unexpected {url}")

        # Agile expects 'Removed', which the server omits -> must fail.
        drv_bad, _ = self._make_driver(handler, state_map=STATE_MAP_PRESETS["Agile"])
        res_bad = drv_bad.reach_check()
        self.assertFalse(res_bad["ok"])
        states_check = next(c for c in res_bad["checks"] if c["name"] == "states")
        self.assertFalse(states_check["ok"])
        self.assertIn("Removed", states_check["detail"])

        # Custom override matching available states passes.
        drv_ok, _ = self._make_driver(handler, state_map={"open": "New, Active", "closed": "Closed", "notPlanned": "Closed"})
        res_ok = drv_ok.reach_check()
        self.assertTrue(res_ok["ok"])
        self.assertEqual(res_ok["visibility"], "private")

    def test_no_redirect_refuses_cross_origin_302_without_leaking_auth(self):
        # Bug caught: removing _NoRedirect from build_opener() lets a 302 forward Authorization to another origin.
        target_hits: list[tuple[str, str | None]] = []

        class TargetHandler(http.server.BaseHTTPRequestHandler):
            def log_message(self, format: str, *args: object) -> None:
                return

            def do_POST(self):
                target_hits.append((self.path, self.headers.get("Authorization")))
                raw = b'{"workItems":[]}'
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(raw)))
                self.end_headers()
                self.wfile.write(raw)

            do_GET = do_POST

        target_srv = http.server.HTTPServer(("127.0.0.1", 0), TargetHandler)
        target_url = f"http://127.0.0.1:{target_srv.server_address[1]}/steal"

        class RedirectHandler(http.server.BaseHTTPRequestHandler):
            def log_message(self, format: str, *args: object) -> None:
                return

            def do_POST(self):
                self.send_response(302)
                self.send_header("Location", target_url)
                self.send_header("Content-Length", "0")
                self.end_headers()

            do_GET = do_POST

        src_srv = http.server.HTTPServer(("127.0.0.1", 0), RedirectHandler)
        src_url = f"http://127.0.0.1:{src_srv.server_address[1]}"

        for srv in (target_srv, src_srv):
            thread = threading.Thread(target=srv.serve_forever, daemon=True)
            thread.start()
            self.addCleanup(srv.server_close)
            self.addCleanup(thread.join, 5)
            self.addCleanup(srv.shutdown)

        pat_secret = "pat-no-redirect-7777"
        with tempfile.TemporaryDirectory() as tmp:
            xdg = os.path.join(tmp, "xdg")
            store = os.path.join(xdg, "conveyor", auth.AUTH_FILE)
            auth.set_ref("ado-local", tracker_type="azure-devops", method="token", host=src_url, token=pat_secret, path=store)
            drv = AzdoTracker(host=src_url, org="acme", project="proj", auth_ref="ado-local", env={"XDG_CONFIG_HOME": xdg, "HOME": tmp})
            res = drv.reach_check()

        self.assertFalse(res["ok"])
        access = next(c for c in res["checks"] if c["name"] == "access")
        self.assertFalse(access["ok"])
        self.assertIn("302", access["detail"])
        self.assertEqual(target_hits, [])
        self.assertNotIn(pat_secret, json.dumps(res))

    def test_cli_auth_ref_cli_keeps_failing_driver_auth_check(self):
        # Bug caught: cli._driver_reach dropping a failing driver auth check when authRef used method=cli.
        with tempfile.TemporaryDirectory() as tmp:
            xdg = os.path.join(tmp, "xdg")
            store = os.path.join(xdg, "conveyor", auth.AUTH_FILE)
            auth.set_ref("ado-cli", tracker_type="azure-devops", method="cli", host="dev.azure.com", path=store)
            repo = os.path.join(tmp, "repo")
            os.makedirs(os.path.join(repo, ".conveyor"), exist_ok=True)
            with open(os.path.join(repo, ".conveyor", "project.json"), "w", encoding="utf-8") as f:
                json.dump({"tracker": {"type": "azure-devops", "org": "acme", "project": "proj", "authRef": "ado-cli"}}, f)
            subprocess.run(["git", "init", "-q", repo], check=True)
            orig = os.getcwd()
            os.chdir(repo)
            try:
                out, err = io.StringIO(), io.StringIO()
                with (
                    mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": xdg, "HOME": tmp}, clear=False),
                    mock.patch("pylib.tracker.cli.shutil.which", return_value="/usr/bin/az"),
                    mock.patch("pylib.tracker.azdo.subprocess.run", return_value=subprocess.CompletedProcess(["az"], 1, "", "not logged in")),
                    contextlib.redirect_stdout(out),
                    contextlib.redirect_stderr(err),
                ):
                    rc = cli.main(["test", "--json"])
                self.assertEqual(rc, 1)
                data = json.loads(out.getvalue())
                self.assertFalse(data["ok"])
                self.assertTrue(any(c["name"] == "auth" and not c["ok"] for c in data["checks"]))
            finally:
                os.chdir(orig)

    def test_author_association_ignores_display_name_and_mail_address(self):
        # Bug caught: _actor_identifiers trusting user-editable displayName/mailAddress so outsiders spoof OWNER/MEMBER.
        def handler(method, url, _body, _headers):
            if "/teams?" in url:
                return _FakeResp({"value": [{"id": "t-1"}]})
            if "/teams/t-1/members" in url:
                return _FakeResp({
                    "value": [
                        {
                            "identity": {
                                "uniqueName": "teammate@example.com",
                                "id": "guid-member-1",
                                "displayName": "Owner",
                                "mailAddress": "team-alias@example.com",
                            }
                        }
                    ]
                })
            raise AssertionError(f"unexpected {method} {url}")

        drv, _calls = self._make_driver(handler, owners=["owner@example.com", "owner"])
        team_members = drv._fetch_team_members()
        self.assertEqual(team_members, frozenset({"teammate@example.com", "guid-member-1"}))

        def item_for(wid: int, created_by: dict[str, str]):
            return {
                "id": wid,
                "fields": {
                    "System.Title": f"Item {wid}",
                    "System.Description": "",
                    "System.State": "New",
                    "System.CreatedBy": created_by,
                },
            }

        spoof_owner_email = drv._normalize_work_item(
            item_for(1, {
                "uniqueName": "stranger@example.com",
                "displayName": "owner@example.com",
                "mailAddress": "owner@example.com",
            }),
            team_members=team_members,
        )
        self.assertEqual(spoof_owner_email["authorAssociation"], "NONE")
        self.assertEqual(spoof_owner_email["author"], {"login": "stranger@example.com"})

        spoof_owner_name = drv._normalize_work_item(
            item_for(2, {"uniqueName": "stranger@example.com", "displayName": "Owner"}),
            team_members=team_members,
        )
        self.assertEqual(spoof_owner_name["authorAssociation"], "NONE")

        spoof_member_display = drv._normalize_work_item(
            item_for(3, {
                "uniqueName": "stranger@example.com",
                "displayName": "teammate@example.com",
                "mailAddress": "team-alias@example.com",
            }),
            team_members=team_members,
        )
        self.assertEqual(spoof_member_display["authorAssociation"], "NONE")

        spoof_only_editable = drv._normalize_work_item(
            item_for(4, {"displayName": "owner@example.com", "mailAddress": "owner@example.com"}),
            team_members=team_members,
        )
        self.assertEqual(spoof_only_editable["authorAssociation"], "NONE")
        self.assertIsNone(spoof_only_editable["author"])

        real_owner = drv._normalize_work_item(
            item_for(5, {"uniqueName": "OWNER@example.com", "displayName": "Real Owner"}),
            team_members=team_members,
        )
        self.assertEqual(real_owner["authorAssociation"], "OWNER")

        real_member_by_id = drv._normalize_work_item(
            item_for(6, {"id": "GUID-MEMBER-1", "displayName": "Someone"}),
            team_members=team_members,
        )
        self.assertEqual(real_member_by_id["authorAssociation"], "MEMBER")

        label_events, _ = parse_updates(
            [
                {
                    "rev": 1,
                    "revisedDate": "2026-12-01T10:00:00Z",
                    "revisedBy": {"displayName": "owner@example.com", "mailAddress": "owner@example.com"},
                    "fields": {"System.Tags": {"oldValue": "", "newValue": "benefit-approved"}},
                },
                {
                    "rev": 2,
                    "revisedDate": "2026-12-01T10:01:00Z",
                    "revisedBy": {"uniqueName": "stranger@example.com", "displayName": "owner@example.com"},
                    "fields": {"System.Tags": {"oldValue": "benefit-approved", "newValue": "benefit-approved; P1"}},
                },
            ],
            resolve_state_map(None),
        )
        self.assertIsNone(label_events[0]["actor"])
        self.assertEqual(label_events[1]["actor"], {"login": "stranger@example.com"})


class AzdoForgeTests(unittest.TestCase):
    def _make_forge(self, handler, *, repo: str | None = "app"):
        calls: list[tuple[str, str, object, dict[str, str]]] = []

        def fake_open(req, timeout=None):
            body = json.loads(req.data.decode("utf-8")) if req.data is not None else None
            headers = {k.lower(): v for k, v in req.header_items()}
            calls.append((req.get_method(), req.full_url, body, headers))
            return handler(req.get_method(), req.full_url, body, headers)

        forge = AzdoForge(
            host="http://127.0.0.1:45678",
            org="acme",
            project="My Proj",
            repo=repo,
            auth_ref="ado-tok",
            env={"XDG_CONFIG_HOME": "/tmp/unused", "HOME": "/tmp/unused"},
        )
        auth_patcher = mock.patch.object(
            forge._tracker,
            "_resolve_auth",
            return_value=("Basic dGVzdA==", {"ok": True, "method": "token"}),
        )
        open_patcher = mock.patch.object(forge._tracker._opener, "open", side_effect=fake_open)
        auth_patcher.start()
        open_patcher.start()
        self.addCleanup(auth_patcher.stop)
        self.addCleanup(open_patcher.stop)
        return forge, calls

    def test_factory_lazy_export_capabilities_and_close_trailer(self):
        # Bug caught: AzdoForge missing from get_forge/pylib.forge, tracker close_on_push enabled before engine wiring, or bad Fixes #N trailer.
        self.assertIs(forge_pkg.AzdoForge, AzdoForge)
        self.assertFalse(EDIT_HISTORY)
        self.assertTrue(AUTO_CLOSE_ON_PUSH)
        cfg = resolve_tracker_config(
            {"type": "azure-devops", "host": "http://127.0.0.1:9999", "org": "acme", "project": "proj", "repo": "app"},
            repo_root="/tmp/none",
        )
        with tempfile.TemporaryDirectory() as repo:
            subprocess.run(["git", "init", "-q", repo], check=True)
            subprocess.run(["git", "-C", repo, "remote", "add", "origin", "https://dev.azure.com/acme/proj/_git/app"], check=True)
            forge = get_forge(cfg, repo_root=repo, env={"AZDO_PAT": "pat-1234"})
        self.assertIsInstance(forge, AzdoForge)
        assert isinstance(forge, AzdoForge)
        self.assertEqual(forge.repo_slug(), "acme/proj/app")
        self.assertEqual(forge.close_trailer("#42"), "Fixes #42")
        self.assertEqual(format_close_trailer(99), "Fixes #99")
        self.assertFalse(forge._tracker.capabilities()["close_on_push"])
        self.assertFalse(forge._tracker.capabilities()["edit_history"])
        self.assertIsNone(get_forge({"type": "azure-devops", "forge": "none"}, repo_root="/tmp/none"))
        with self.assertRaisesRegex(TrackerError, "invalid Azure DevOps repo"):
            get_forge({"type": "azure-devops", "org": "acme", "project": "proj", "repo": "bad/repo"}, repo_root="/tmp/none")
        for bad in (0, -1, True, "abc"):
            with self.subTest(bad=bad), self.assertRaises((ValueError, TypeError)):
                format_close_trailer(bad)  # type: ignore[arg-type]

    def test_repo_slug_remote_detection_and_visibility(self):
        # Bug caught: omitted repo picking a remote from another org/project or visibility failing to reuse tracker check.
        def handler(method, url, _body, _headers):
            if "/_apis/projects/My%20Proj?" in url:
                return _FakeResp({"name": "My Proj", "visibility": "private"})
            raise AssertionError(f"unexpected {method} {url}")

        forge, _calls = self._make_forge(handler, repo=None)
        mismatch = {"host": "http://127.0.0.1:45678", "org": "other", "project": "My Proj", "repo": "wrong"}
        match = {"host": "http://127.0.0.1:45678", "org": "acme", "project": "my proj", "repo": "detected-repo"}
        with mock.patch("pylib.forge.azdo.detect_azdo_coords", return_value=mismatch), self.assertRaises(ForgeError):
            forge.repo_slug()
        with mock.patch("pylib.forge.azdo.detect_azdo_coords", return_value=match):
            self.assertEqual(forge.repo_slug(), "acme/My Proj/detected-repo")
        self.assertEqual(forge.repo_visibility(), "private")
        self.assertTrue(forge.merge_commit_allowed())

        bad_forge, _ = self._make_forge(lambda *_a: _FakeResp({"visibility": "mystery"}))
        with self.assertRaises(ForgeError):
            bad_forge.repo_visibility()

    def test_pr_lifecycle_list_view_create_edit_merge(self):
        # Bug caught: wrong Azure Repos PR endpoints/payloads, missing lastMergeSourceCommit on complete, or bad status guards.
        def handler(method, url, _body, _headers):
            if method == "GET" and "/pullrequests?" in url:
                return _FakeResp({
                    "value": [{
                        "pullRequestId": 7,
                        "title": "Add widget",
                        "status": "active",
                        "sourceRefName": "refs/heads/feat/widget",
                        "targetRefName": "refs/heads/main",
                        "lastMergeCommit": {"commitId": "deadbeef"},
                        "_links": {"web": {"href": "https://example.com/pr/7"}},
                    }]
                })
            if method == "GET" and "/pullrequests/7?" in url:
                return _FakeResp({
                    "pullRequestId": 7,
                    "title": "Add widget",
                    "description": "Body text",
                    "status": "active",
                    "sourceRefName": "refs/heads/feat/widget",
                    "targetRefName": "refs/heads/main",
                    "lastMergeSourceCommit": {"commitId": "srcsha123"},
                    "forkSource": {"repository": {"id": "fork-1"}},
                })
            if method == "POST" and "/pullrequests?" in url:
                return _FakeResp({"pullRequestId": 8})
            if method == "PATCH" and "/pullrequests/7?" in url:
                return _FakeResp({"pullRequestId": 7, "status": "completed"})
            raise AssertionError(f"unexpected {method} {url}")

        forge, calls = self._make_forge(handler)
        prs = forge.pr_list(state="open", head="feat/widget", base="main", limit=10)
        self.assertEqual(prs[0]["number"], 7)
        self.assertEqual(prs[0]["state"], "OPEN")
        self.assertEqual(prs[0]["headRefName"], "feat/widget")
        self.assertEqual(prs[0]["baseRefName"], "main")
        self.assertEqual(prs[0]["mergeCommit"], {"oid": "deadbeef"})
        self.assertEqual(prs[0]["url"], "https://example.com/pr/7")
        self.assertIn("searchCriteria.status=active", calls[0][1])
        self.assertIn("searchCriteria.sourceRefName=refs%2Fheads%2Ffeat%2Fwidget", calls[0][1])

        viewed = forge.pr_view(7)
        self.assertEqual(viewed["body"], "Body text")
        self.assertTrue(viewed["isCrossRepository"])
        self.assertTrue(viewed["url"].endswith("/_git/app/pullrequest/7"))

        created = forge.pr_create(title="New PR", body="Desc", head="feat/x", base="main", draft=True)
        self.assertEqual(created["number"], 8)
        self.assertEqual(calls[2][2]["sourceRefName"], "refs/heads/feat/x")
        self.assertTrue(calls[2][2]["isDraft"])

        self.assertEqual(forge.pr_edit(7, title="Updated"), {"number": 7, "updated": True})
        self.assertEqual(calls[3][0], "PATCH")
        self.assertEqual(calls[3][2], {"title": "Updated"})
        with self.assertRaises(ValueError):
            forge.pr_edit(7)

        merged = forge.pr_merge(7, method="squash")
        self.assertEqual(merged, {"number": 7, "merged": True, "method": "squash"})
        self.assertEqual(calls[-1][2], {
            "status": "completed",
            "lastMergeSourceCommit": {"commitId": "srcsha123"},
            "completionOptions": {"mergeStrategy": "squash"},
        })

        for bad_pr in (
            {"pullRequestId": 9, "status": "abandoned", "lastMergeSourceCommit": {"commitId": "abc"}},
            {"pullRequestId": 9, "status": "active"},
        ):
            bad_forge, _ = self._make_forge(lambda _m, _u, _b, _h, p=bad_pr: _FakeResp(p))
            with self.assertRaises(ForgeError):
                bad_forge.pr_merge(9)
        bad_list, _ = self._make_forge(lambda *_a: _FakeResp({"value": [123]}))
        with self.assertRaisesRegex(ForgeError, "non-object"):
            bad_list.pr_list()

    def test_commit_statuses_get_and_set(self):
        # Bug caught: commit status genre/name or state mapping mismatch or non-object rows silently dropped.
        def handler(method, url, _body, _headers):
            if method == "POST" and "/commits/abc123/statuses?" in url:
                return _FakeResp({"state": "succeeded", "context": {"genre": "ci", "name": "build"}})
            if method == "GET" and "/commits/abc123/statuses?" in url:
                return _FakeResp({
                    "value": [
                        {"state": "succeeded", "context": {"genre": "ci", "name": "build"}},
                        {"state": "failed", "context": {"name": "lint"}},
                        {"state": "notApplicable", "context": {"genre": "ops", "name": "deploy"}},
                    ]
                })
            raise AssertionError(f"unexpected {method} {url}")

        forge, calls = self._make_forge(handler)
        res = forge.commit_status_set(
            "abc123", state="success", context="ci/build", description="ok", target_url="https://example.com/run/1"
        )
        self.assertEqual(res["state"], "success")
        self.assertEqual(res["context"], "ci/build")
        self.assertEqual(calls[0][2], {
            "state": "succeeded",
            "description": "ok",
            "context": {"name": "build", "genre": "ci"},
            "targetUrl": "https://example.com/run/1",
        })
        items = forge.commit_status_get("abc123")
        self.assertEqual(
            [(i["state"], i["context"]) for i in items],
            [("success", "ci/build"), ("failure", "lint"), ("skipped", "ops/deploy")],
        )
        with self.assertRaises(ValueError):
            forge.commit_status_set("abc123", state="bogus", context="ci/build")
        bad_status, _ = self._make_forge(lambda *_a: _FakeResp({"value": ["bad"]}))
        with self.assertRaisesRegex(ForgeError, "non-object"):
            bad_status.commit_status_get("abc123")

    def test_release_create_annotated_tag_fallback_and_refusals(self):
        # Bug caught: release_create failing to create annotated git tag or accepting draft/prerelease/option-like tags.
        with tempfile.TemporaryDirectory() as tmp:
            subprocess.run(["git", "init", "-q", tmp], check=True)
            subprocess.run(["git", "-C", tmp, "config", "user.email", "test@example.com"], check=True)
            subprocess.run(["git", "-C", tmp, "config", "user.name", "Test User"], check=True)
            subprocess.run(["git", "-C", tmp, "commit", "-q", "--allow-empty", "-m", "init"], check=True)
            forge = AzdoForge(host="http://127.0.0.1:45678", org="acme", project="My Proj", repo="app", repo_root=tmp)

            rel = forge.release_create("v1.2.3", title="Release 1.2.3", notes="Shipped")
            self.assertEqual(rel["tag"], "v1.2.3")
            self.assertTrue(rel["url"].endswith("/_git/app?version=GTv1.2.3"))
            obj_type = subprocess.run(
                ["git", "-C", tmp, "cat-file", "-t", "v1.2.3"], capture_output=True, text=True, check=True
            ).stdout.strip()
            self.assertEqual(obj_type, "tag")
            msg = subprocess.run(
                ["git", "-C", tmp, "tag", "-l", "--format=%(contents)", "v1.2.3"], capture_output=True, text=True, check=True
            ).stdout.strip()
            self.assertEqual(msg, "Release 1.2.3\n\nShipped")

            with self.assertRaises(ForgeError):
                forge.release_create("v1.2.3", title="dup")
            with self.assertRaises(ForgeError):
                forge.release_create("v1.2.4", draft=True)
            with self.assertRaises(ForgeError):
                forge.release_create("v1.2.5", prerelease=True)
            with self.assertRaises(ValueError):
                forge.release_create("-bad")


if __name__ == "__main__":
    unittest.main()

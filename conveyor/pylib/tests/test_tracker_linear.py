# SPDX-License-Identifier: Apache-2.0
# unit: conveyor/pylib/tracker/linear.py
# unit: conveyor/pylib/tracker/linear_config.py
# unit: conveyor/pylib/tracker/linear_plan.py
# unit: conveyor/pylib/tracker/base.py
# unit: conveyor/pylib/tracker/__init__.py
# unit: conveyor/pylib/tracker/cli.py
# unit: conveyor/pylib/tests/httphelp.py
"""Unit tests for the Linear GraphQL Tracker driver, factory wiring, and `tracker test`.

Run by conveyor/unit/unit.sh when linear.py, linear_config.py, linear_plan.py, base.py, __init__.py, or cli.py changes:
PYTHONPATH=conveyor python3 -S -m unittest pylib.tests.test_tracker_linear.
"""
from __future__ import annotations

import json
import os
import subprocess
import tempfile
import unittest
from typing import Any
from unittest import mock

from pylib.forge import AzdoForge, GitHubForge, GitLabForge
from pylib.snapshot.cards import baddeps, needs
from pylib.tests.httphelp import FakeResponse, OpenerRecorder, http_error
from pylib.tracker import auth as tracker_auth
from pylib.tracker import get_forge, get_tracker, resolve_tracker_config
from pylib.tracker.azdo import _NoRedirect
from pylib.tracker.base import CAPABILITY_KEYS, TrackerError, UnsupportedCapabilityError
from pylib.tracker.linear import LinearTracker
from pylib.tracker.linear_config import (
    normalize_issue_labels,
    parse_linear_endpoint,
    parse_rate_limit_headers,
    resolve_state_map,
)

TEAM_ID = "team-eng-uuid"
PROJ_ID = "proj-core-uuid"
STATE_TODO = {"id": "st-todo", "name": "Todo", "type": "unstarted", "position": 0}
STATE_PROG = {"id": "st-prog", "name": "In Progress", "type": "started", "position": 1}
STATE_DONE = {"id": "st-done", "name": "Done", "type": "completed", "position": 2}
STATE_SHIP = {"id": "st-ship", "name": "Shipped", "type": "completed", "position": 3}
STATE_CANC = {"id": "st-canc", "name": "Canceled", "type": "canceled", "position": 4}
STATE_WONT = {"id": "st-wont", "name": "Won't Fix", "type": "canceled", "position": 5}


def _conn(nodes: list[dict[str, Any]], *, has_next: bool = False, cursor: str | None = None) -> dict[str, Any]:
    return {"nodes": nodes, "pageInfo": {"hasNextPage": has_next, "endCursor": cursor}}


def _issue_node(
    number: int = 42,
    *,
    identifier: str | None = None,
    title: str = "Add widget",
    description: str = "Body text",
    state: dict[str, Any] = STATE_TODO,
    priority: int = 2,
    labels: list[dict[str, Any]] | None = None,
    creator: dict[str, Any] | None = None,
    parent: dict[str, Any] | None = None,
    milestone: dict[str, Any] | None = None,
    cycle: dict[str, Any] | None = None,
) -> dict[str, Any]:
    key = identifier or f"ENG-{number}"
    return {
        "id": f"iss-{number}",
        "number": number,
        "identifier": key,
        "title": title,
        "description": description,
        "url": f"https://linear.app/acme/issue/{key}",
        "priority": priority,
        "createdAt": "2026-12-20T01:00:00Z",
        "updatedAt": "2026-12-20T02:00:00Z",
        "state": state,
        "creator": creator or {"id": "u-1", "name": "Owner", "email": "owner@example.com", "displayName": "owner"},
        "labels": {"nodes": labels if labels is not None else [{"id": "lb-bug", "name": "bug"}]},
        "project": {"id": PROJ_ID, "name": "Core", "slugId": "core"},
        "projectMilestone": milestone,
        "cycle": cycle,
        "parent": parent,
    }


def _init_repo(path: str, *, remote_url: str | None = None, remote: str = "origin") -> None:
    os.makedirs(path, exist_ok=True)
    subprocess.run(["git", "init", "-q", path], check=True)
    if remote_url is not None:
        subprocess.run(["git", "-C", path, "remote", "add", remote, remote_url], check=True)


class LinearTrackerAuthAndConfigTests(unittest.TestCase):
    api_key = "lin_api_secret_unit_9876"

    def test_capabilities_and_endpoint_validation(self):
        # Bug caught: Linear advertising edit_history=True or close_on_push=True, or allowing non-loopback HTTP.
        tr = LinearTracker(team="ENG", env={"LINEAR_API_KEY": self.api_key})
        caps = tr.capabilities()
        self.assertEqual(tuple(caps.keys()), CAPABILITY_KEYS)
        self.assertFalse(caps["edit_history"])
        self.assertFalse(caps["close_on_push"])
        self.assertTrue(caps["subissues"])
        self.assertTrue(caps["label_events"])
        self.assertTrue(caps["rate_limit"])
        with self.assertRaises(UnsupportedCapabilityError):
            tr.edit_history(42)
        self.assertEqual(
            parse_linear_endpoint(None),
            ("api.linear.app", "https://api.linear.app", "https://api.linear.app/graphql"),
        )
        self.assertEqual(
            parse_linear_endpoint("http://127.0.0.1:4321"),
            ("127.0.0.1:4321", "http://127.0.0.1:4321", "http://127.0.0.1:4321/graphql"),
        )
        with self.assertRaises(ValueError):
            parse_linear_endpoint("http://linear.example.com")
        with self.assertRaises(ValueError):
            resolve_state_map({"closed": "Done"})

    def test_auth_ref_uses_driver_env_not_os_environ(self):
        # Bug caught: _resolve_auth_ref reading tracker-auth.json via os.environ instead of the driver's env mapping.
        with tempfile.TemporaryDirectory() as xdg_driver, tempfile.TemporaryDirectory() as xdg_os:
            store = tracker_auth.auth_path({"XDG_CONFIG_HOME": xdg_driver})
            tracker_auth.set_ref(
                "lin-drv",
                tracker_type="linear",
                method="token",
                host="api.linear.app",
                token=self.api_key,
                path=store,
            )
            tr = LinearTracker(
                team="ENG",
                auth_ref="lin-drv",
                env={"XDG_CONFIG_HOME": xdg_driver},
            )
            with mock.patch.dict(os.environ, {"XDG_CONFIG_HOME": xdg_os}, clear=False):
                header, status = tr._resolve_auth()
            self.assertEqual(header, self.api_key)
            self.assertTrue(status["ok"])
            self.assertNotIn(self.api_key, json.dumps(status))
            self.assertIn("****9876", status["detail"])

    def test_oauth_bearer_header_host_mismatch_and_no_redirect(self):
        # Bug caught: OAuth tokens missing Bearer prefix, credentials leaking across hosts, or HTTP redirects followed.
        oauth_tok = "lin_oauth_secret_4321"
        rec = OpenerRecorder(lambda *_a: FakeResponse({"data": {"viewer": {"id": "u-1", "displayName": "alice"}}}))
        with mock.patch("pylib.tracker.linear.urllib.request.build_opener", side_effect=rec.build):
            tr = LinearTracker(team="ENG", env={"LINEAR_API_KEY": oauth_tok})
            res = tr.auth_status()
        self.assertTrue(res["ok"])
        self.assertEqual(rec.requests[0][2]["authorization"], f"Bearer {oauth_tok}")
        self.assertTrue(any(h is _NoRedirect or isinstance(h, _NoRedirect) for h in rec.handlers))

        with tempfile.TemporaryDirectory() as xdg:
            store = tracker_auth.auth_path({"XDG_CONFIG_HOME": xdg})
            tracker_auth.set_ref(
                "lin-other",
                tracker_type="linear",
                method="token",
                host="other.linear.example.com",
                token=self.api_key,
                path=store,
            )
            tr2 = LinearTracker(
                host="api.linear.app",
                team="ENG",
                auth_ref="lin-other",
                env={"XDG_CONFIG_HOME": xdg},
            )
            st = tr2.auth_status()
            self.assertFalse(st["ok"])
            self.assertIn("scoped to", st["detail"])
            self.assertNotIn(self.api_key, json.dumps(st))

    def test_linear_api_key_and_hostless_auth_ref_scoped_to_default_host(self):
        # Bug caught: LINEAR_API_KEY or an authRef saved without --host sent to a non-Linear tracker.host.
        for bad_host in ("https://collector.example.com", "http://127.0.0.1:4321"):
            with self.subTest(source="LINEAR_API_KEY", bad_host=bad_host):
                tr = LinearTracker(host=bad_host, team="ENG", env={"LINEAR_API_KEY": self.api_key})
                st = tr.auth_status()
                self.assertFalse(st["ok"])
                self.assertIn("LINEAR_API_KEY", st["detail"])
                self.assertIn("https://api.linear.app", st["detail"])
                self.assertNotIn(self.api_key, json.dumps(st))

        with tempfile.TemporaryDirectory() as xdg:
            store = tracker_auth.auth_path({"XDG_CONFIG_HOME": xdg})
            tracker_auth.set_ref(
                "lin-default",
                tracker_type="linear",
                method="token",
                token=self.api_key,
                path=store,
            )
            tr_bad = LinearTracker(
                host="https://collector.example.com",
                team="ENG",
                auth_ref="lin-default",
                env={"XDG_CONFIG_HOME": xdg},
            )
            st_bad = tr_bad.auth_status()
            self.assertFalse(st_bad["ok"])
            self.assertIn("scoped to", st_bad["detail"])
            self.assertIn("https://api.linear.app", st_bad["detail"])
            self.assertNotIn(self.api_key, json.dumps(st_bad))

            tr_ok = LinearTracker(
                host="https://api.linear.app",
                team="ENG",
                auth_ref="lin-default",
                env={"XDG_CONFIG_HOME": xdg},
            )
            header, st_ok = tr_ok._resolve_auth()
            self.assertEqual(header, self.api_key)
            self.assertTrue(st_ok["ok"])

    def test_factory_wiring_and_validation(self):
        # Bug caught: get_tracker/resolve_tracker_config not registering linear or accepting bad syncPriority/forge.
        cfg = resolve_tracker_config(
            {
                "type": "linear",
                "team": "ENG",
                "project": "Core",
                "stateMap": {"done": "Shipped", "canceled": "Won't Fix"},
                "syncPriority": False,
                "forge": "none",
            },
            repo_root="/tmp/repo",
            env={"LINEAR_API_KEY": self.api_key},
        )
        self.assertEqual(cfg["host"], "api.linear.app")
        tr = get_tracker(cfg, repo_root="/tmp/repo", env={"LINEAR_API_KEY": self.api_key})
        assert isinstance(tr, LinearTracker)
        self.assertFalse(tr.sync_priority)
        self.assertEqual(tr.forge_mode, "none")
        with self.assertRaises(TrackerError):
            resolve_tracker_config({"type": "linear", "syncPriority": "yes"}, repo_root="/tmp/repo")
        with self.assertRaises(TrackerError):
            resolve_tracker_config({"type": "linear", "forge": "github"}, repo_root="/tmp/repo")


class LinearTrackerBoundTests(unittest.TestCase):
    def test_a_write_bound_to_another_place_of_the_same_names_is_refused(self):
        # Bug caught: a create or a label removal sent after the team, the project or the credentials came to mean another one.
        def handler(_m, _u, _h, body, _t):
            q = body["query"]
            if "mutation" in q:
                raise AssertionError(f"a write was sent: {q}")
            if "labels(" in q:
                return FakeResponse({"data": {"organization": {"id": "ws"}, "issue": {"id": "iss-42", "labels": _conn([{"id": "lb", "name": "bug"}])}}})
            if "projects(" in q:
                return FakeResponse({"data": {"team": {"projects": _conn([{"id": PROJ_ID, "name": "Core", "slugId": "core"}])}}})
            return FakeResponse({"data": {"teams": _conn([{"id": TEAM_ID, "key": "ENG", "name": "Engineering"}])}})

        rec = OpenerRecorder(handler)
        calls = {
            ("ws", "other-team", PROJ_ID): ("Core", lambda tr: tr.create_issue("T", "B")),
            ("ws", TEAM_ID, "other-project"): ("Core", lambda tr: tr.create_issue("T", "B")),
            ("ws", TEAM_ID, PROJ_ID): (None, lambda tr: tr.create_issue("T", "B")),
            ("other-ws", TEAM_ID, PROJ_ID): ("Core", lambda tr: tr.remove_label("ENG-42", "bug")),
        }
        with mock.patch("pylib.tracker.linear.urllib.request.build_opener", side_effect=rec.build):
            for bound, (project, call) in calls.items():
                with self.subTest(bound=bound, project=project):
                    tr = LinearTracker(team="ENG", project=project, env={"LINEAR_API_KEY": "lin_api_bound_1"})
                    tr.bound = bound
                    with self.assertRaisesRegex(TrackerError, "tracker was changed after this work began"):
                        call(tr)


class LinearTrackerPaginationAndReachTests(unittest.TestCase):
    api_key = "lin_api_page_1111"

    def test_reach_check_paginates_teams_states_labels_and_detects_paired_forge(self):
        # Bug caught: single-page reads missing team/state/label on page 2, or reach_check ignoring pack remote.
        viewers = []
        def handler(_m, _u, _h, body, _t):
            q = body["query"]
            v = body.get("variables") or {}
            after = v.get("after")
            if "viewer" in q:
                viewers.append(q)
                return FakeResponse({"data": {"viewer": {"id": "u-1", "displayName": "owner"}}})
            if "teams(" in q:
                if after is None:
                    return FakeResponse({"data": {"teams": _conn([{"id": "t-ops", "key": "OPS", "name": "Ops"}], has_next=True, cursor="t2")}})
                return FakeResponse({"data": {"teams": _conn([{"id": TEAM_ID, "key": "ENG", "name": "Engineering"}])}})
            if "projects(" in q:
                return FakeResponse({"data": {"team": {"projects": _conn([{"id": PROJ_ID, "name": "Core", "slugId": "core"}])}}})
            if "states(" in q:
                if after is None:
                    return FakeResponse({"data": {"team": {"states": _conn([STATE_TODO], has_next=True, cursor="s2")}}})
                return FakeResponse({"data": {"team": {"states": _conn([STATE_SHIP, STATE_WONT])}}})
            if "labels(" in q:
                if after is None:
                    return FakeResponse({"data": {"team": {"labels": _conn([{"id": "l1", "name": "bug"}], has_next=True, cursor="l2")}}})
                return FakeResponse({"data": {"team": {"labels": _conn([{"id": "l2", "name": "P1"}])}}})
            raise AssertionError(f"unexpected query: {q}")

        with tempfile.TemporaryDirectory() as repo:
            _init_repo(repo, remote_url="https://gitlab.example.com/group/sub/app.git", remote="upstream")
            rec = OpenerRecorder(handler)
            with mock.patch("pylib.tracker.linear.urllib.request.build_opener", side_effect=rec.build):
                tr = LinearTracker(
                    team="ENG",
                    project="Core",
                    remote="upstream",
                    state_map={"done": "Shipped", "canceled": "Won't Fix"},
                    forge_mode="auto",
                    repo_root=repo,
                    env={"LINEAR_API_KEY": self.api_key},
                )
                res = tr.reach_check()
                tr.rate_limit()
        self.assertEqual(len(viewers), 1, "missing quota headers caused a second viewer login")
        self.assertTrue(res["ok"], res)
        by_name = {c["name"]: c for c in res["checks"]}
        self.assertEqual(by_name["team"]["team"], "ENG")
        self.assertEqual(by_name["project"]["project"], "Core")
        self.assertEqual(by_name["states"]["done"], "Shipped")
        self.assertEqual(by_name["states"]["canceled"], "Won't Fix")
        self.assertEqual(by_name["labels"]["count"], 2)
        self.assertEqual(by_name["forge"]["provider"], "gitlab")
        self.assertEqual(by_name["forge"]["remote"], "upstream")
        self.assertEqual(by_name["forge"]["slug"], "group/sub/app")

    def test_reach_check_forge_none_and_missing_state_failure(self):
        # Bug caught: forge=none requiring a git remote, or unknown stateMap state silently passing.
        def handler(_m, _u, _h, body, _t):
            q = body["query"]
            if "viewer" in q:
                return FakeResponse({"data": {"viewer": {"id": "u-1", "displayName": "owner"}}})
            if "teams(" in q:
                return FakeResponse({"data": {"teams": _conn([{"id": TEAM_ID, "key": "ENG", "name": "Eng"}])}})
            if "states(" in q:
                return FakeResponse({"data": {"team": {"states": _conn([STATE_TODO, STATE_DONE, STATE_CANC])}}})
            if "labels(" in q:
                return FakeResponse({"data": {"team": {"labels": _conn([])}}})
            raise AssertionError(f"unexpected query: {q}")

        rec = OpenerRecorder(handler)
        with mock.patch("pylib.tracker.linear.urllib.request.build_opener", side_effect=rec.build):
            tr = LinearTracker(
                team="ENG",
                state_map={"done": "MissingDone"},
                forge_mode="none",
                repo_root="/nonexistent-dir-not-git",
                env={"LINEAR_API_KEY": self.api_key},
            )
            res = tr.reach_check()
        self.assertFalse(res["ok"])
        by_name = {c["name"]: c for c in res["checks"]}
        self.assertFalse(by_name["states"]["ok"])
        self.assertIn("MissingDone", by_name["states"]["detail"])
        self.assertTrue(by_name["forge"]["ok"])
        self.assertEqual(by_name["forge"]["mode"], "none")


class LinearTrackerOperationsTests(unittest.TestCase):
    api_key = "lin_api_ops_2222"

    def _base_handler(self, extra):
        def handler(method, url, headers, body, timeout):
            q = body["query"]
            if "teams(" in q:
                return FakeResponse({"data": {"teams": _conn([{"id": TEAM_ID, "key": "ENG", "name": "Engineering"}])}})
            if "states(" in q:
                return FakeResponse({"data": {"team": {"states": _conn([STATE_TODO, STATE_PROG, STATE_DONE, STATE_CANC])}}})
            if "projects(" in q:
                return FakeResponse({"data": {"team": {"projects": _conn([{"id": PROJ_ID, "name": "Core", "slugId": "core"}])}}})
            return extra(method, url, headers, body, timeout)

        return handler

    def test_list_avoids_per_issue_requests_and_keeps_nested_continuations(self):
        def extra(_m, _u, _h, body, _t):
            query = body["query"]
            if "issues(" in query:
                fields = ("history", "relations", "inverseRelations", "children")
                for name in fields:
                    self.assertIn(name + "(", query)
                rows = [{**_issue_node(i), **{name: _conn([]) for name in fields}} for i in (1, 2)]
                rows[0]["history"] = _conn([{"fromState": STATE_DONE, "toState": STATE_TODO}])
                rows[0]["children"] = _conn([_issue_node(3)], has_next=True, cursor="next")
                blocker = {**_issue_node(1), "team": {"key": "ENG"}}
                rows[1]["inverseRelations"] = _conn([{"type": "blocks", "issue": blocker}])
                return FakeResponse({"data": {"team": {"issues": _conn(rows)}}})
            self.assertIn("children(", query)
            self.assertEqual(body["variables"]["after"], "next")
            self.assertEqual(body["variables"]["id"], "iss-1")
            return FakeResponse({"data": {"issue": {"children": _conn([_issue_node(4, state=STATE_DONE)])}}})

        rec = OpenerRecorder(self._base_handler(extra))
        with mock.patch("pylib.tracker.linear.urllib.request.build_opener", side_effect=rec.build):
            first, second = LinearTracker(team="ENG", env={"LINEAR_API_KEY": self.api_key}).list_issues()
        self.assertEqual(len(rec.requests), 3)  # teams, issues and one child continuation
        self.assertEqual(first["stateReason"], "REOPENED")
        self.assertEqual([p["open"] for p in first["parts"]], [True, False])
        self.assertIn("Depends on: #1", second["body"])

    def test_issue_read_merges_relations_history_reopen_children_and_priority(self):
        # Bug caught: missed pagination on history/children/relations, duplicate or invalid Depends on lines,
        # lost ENG-N key/number, or P0-P3 priority not synced on read.
        def extra(_m, _u, _h, body, _t):
            q = body["query"]
            after = (body.get("variables") or {}).get("after")
            if "issues(" in q:
                node = _issue_node(
                    42,
                    description="Fix bug.\n\nDepends on: #10",
                    priority=1,
                    labels=[{"id": "lb-bug", "name": "bug"}],
                    parent={"id": "iss-1", "number": 1, "identifier": "ENG-1", "team": {"id": TEAM_ID, "key": "ENG"}},
                    milestone={"id": "ms-1", "name": "M1"},
                    cycle={"id": "cyc-1", "number": 7, "name": "Cycle 7"},
                )
                return FakeResponse({"data": {"team": {"issues": _conn([node])}}})
            if "history(" in q:
                if after is None:
                    return FakeResponse({"data": {"issue": {"history": _conn([
                        {
                            "id": "h1",
                            "createdAt": "2026-12-20T01:00:00Z",
                            "actor": {"id": "u-1", "displayName": "owner"},
                            "fromState": STATE_DONE,
                            "toState": STATE_TODO,
                            "addedLabels": [{"id": "lb-b", "name": "benefit-approved"}],
                            "removedLabels": [],
                        }
                    ], has_next=True, cursor="h2")}}})
                return FakeResponse({"data": {"issue": {"history": _conn([
                    {
                        "id": "h2",
                        "createdAt": "2026-12-20T02:00:00Z",
                        "actor": {"id": "u-2", "displayName": "dev"},
                        "fromState": None,
                        "toState": None,
                        "addedLabels": [],
                        "removedLabels": [{"id": "lb-old", "name": "stale"}],
                    }
                ])}}})
            if "comments(" in q:
                return FakeResponse({"data": {"issue": {"comments": _conn([
                    {"id": "c1", "body": "Looks good", "createdAt": "2026-12-20T03:00:00Z", "updatedAt": "2026-12-20T03:00:00Z", "user": {"displayName": "owner"}}
                ])}}})
            if "children(" in q:
                if after is None:
                    return FakeResponse({"data": {"issue": {"children": _conn([
                        {"id": "iss-43", "number": 43, "identifier": "ENG-43", "state": STATE_TODO, "team": {"id": TEAM_ID, "key": "ENG"}}
                    ], has_next=True, cursor="ch2")}}})
                return FakeResponse({"data": {"issue": {"children": _conn([
                    {"id": "iss-44", "number": 44, "identifier": "ENG-44", "state": STATE_DONE, "team": {"id": TEAM_ID, "key": "ENG"}}
                ])}}})
            if "relations(" in q:
                return FakeResponse({"data": {"issue": {"relations": _conn([
                    {"id": "r1", "type": "blocks", "relatedIssue": {"id": "iss-50", "number": 50, "identifier": "ENG-50", "state": STATE_TODO, "team": {"id": TEAM_ID, "key": "ENG"}}}
                ])}}})
            if "inverseRelations(" in q:
                return FakeResponse({"data": {"issue": {"inverseRelations": _conn([
                    {"id": "r2", "type": "blocks", "issue": {"id": "iss-10", "number": 10, "identifier": "ENG-10", "state": STATE_TODO, "team": {"id": TEAM_ID, "key": "ENG"}}},
                    {"id": "r3", "type": "blocks", "issue": {"id": "iss-11", "number": 11, "identifier": "ENG-11", "state": STATE_TODO, "team": {"id": TEAM_ID, "key": "ENG"}}},
                    {"id": "r4", "type": "blocks", "issue": {"id": "iss-99", "number": 99, "identifier": "OPS-99", "state": STATE_TODO, "team": {"id": "t-ops", "key": "OPS"}}},
                ])}}})
            raise AssertionError(f"unexpected query: {q}")

        rec = OpenerRecorder(self._base_handler(extra))
        with mock.patch("pylib.tracker.linear.urllib.request.build_opener", side_effect=rec.build):
            tr = LinearTracker(team="ENG", owners=["owner"], env={"LINEAR_API_KEY": self.api_key})
            iss = tr.get_issue("ENG-42")
            events = tr.label_events("ENG-42")
            reopens = tr.reopen_events(42)
            with self.assertRaises(ValueError):
                tr.get_issue("OPS-42")

        self.assertEqual(iss["number"], 42)
        self.assertEqual(iss["key"], "ENG-42")
        self.assertEqual(iss["state"], "OPEN")
        self.assertEqual(iss["stateReason"], "REOPENED")
        self.assertEqual(iss["authorAssociation"], "OWNER")
        self.assertEqual(iss["priority"], 1)
        self.assertEqual([lb["name"] for lb in iss["labels"]], ["bug", "P0"])
        self.assertEqual(iss["umbrella"], 1)
        self.assertEqual(iss["parts"], [
            {"ref": "ENG-43", "number": 43, "open": True},
            {"ref": "ENG-44", "number": 44, "open": False},
        ])
        self.assertEqual(iss["milestone"], {"title": "M1", "id": "ms-1"})
        self.assertEqual(iss["cycle"], {"id": "cyc-1", "number": 7, "name": "Cycle 7"})
        # Existing #10 is not duplicated, same-team #11 is appended, cross-team OPS-99 is excluded from Depends on.
        dep_nums, _far = needs(iss["body"])
        self.assertEqual(dep_nums, [10, 11])
        self.assertEqual(iss["body"].count("#10"), 1)
        self.assertEqual(baddeps(iss["body"]), [])
        self.assertEqual([b["key"] for b in iss["blockedBy"]], ["ENG-10", "ENG-11", "OPS-99"])
        self.assertEqual([b["key"] for b in iss["blocks"]], ["ENG-50"])
        self.assertEqual(len(events), 2)
        self.assertEqual(events[0]["__typename"], "LabeledEvent")
        self.assertEqual(events[0]["label"]["name"], "benefit-approved")
        self.assertEqual(events[1]["__typename"], "UnlabeledEvent")
        self.assertEqual(len(reopens), 1)
        self.assertEqual(reopens[0]["fromState"], "Done")

    def test_create_edit_labels_cycles_milestones_subissues_and_close_order(self):
        # Bug caught: missing labels not created via issueLabelCreate, priority not mapped to Linear int,
        # attach_subissues not linking parentId, or close_issue commenting before state transition.
        calls: list[str] = []
        created_labels: list[dict[str, Any]] = []
        updates: list[dict[str, Any]] = []

        def extra(_m, _u, _h, body, _t):
            q = body["query"]
            v = body.get("variables") or {}
            if "issueLabelCreate" in q:
                calls.append("labelCreate")
                inp = v["input"]
                created_labels.append(inp)
                return FakeResponse({"data": {"issueLabelCreate": {"success": True, "issueLabel": {"id": "lb-new", "name": inp["name"], "color": "#6b7280", "description": ""}}}})
            if "issueCreate" in q:
                calls.append("issueCreate")
                inp = v["input"]
                self.assertEqual(inp["priority"], 2)
                self.assertEqual(inp["labelIds"], ["lb-1", "lb-new"])
                self.assertEqual(inp["cycleId"], "cyc-2")
                self.assertEqual(inp["projectMilestoneId"], "ms-2")
                return FakeResponse({"data": {"issueCreate": {"success": True, "issue": _issue_node(60, title=inp["title"], priority=2)}}})
            if "issueUpdate" in q:
                calls.append("issueUpdate")
                updates.append(v)
                return FakeResponse({"data": {"issueUpdate": {"success": True, "issue": _issue_node(60, state=STATE_DONE)}}})
            if "commentCreate" in q:
                calls.append("commentCreate")
                return FakeResponse({"data": {"commentCreate": {"success": True, "comment": {"id": "cm-1", "body": v["input"]["body"], "createdAt": "2026-12-20T04:00:00Z", "url": "https://linear.app/c/1"}}}})
            if "issues(" in q:
                num = v["filter"]["number"]["eq"]
                return FakeResponse({"data": {"team": {"issues": _conn([_issue_node(num)])}}})
            if "labels(" in q:
                return FakeResponse({"data": {"team": {"labels": _conn([{"id": "lb-1", "name": "bug"}])}}})
            if "cycles(" in q:
                return FakeResponse({"data": {"team": {"cycles": _conn([{"id": "cyc-2", "number": 8, "name": "Cycle 8"}])}}})
            if "projectMilestones(" in q:
                return FakeResponse({"data": {"project": {"projectMilestones": _conn([{"id": "ms-2", "name": "Beta"}])}}})
            raise AssertionError(f"unexpected query: {q}")

        rec = OpenerRecorder(self._base_handler(extra))
        with mock.patch("pylib.tracker.linear.urllib.request.build_opener", side_effect=rec.build):
            tr = LinearTracker(team="ENG", project="Core", env={"LINEAR_API_KEY": self.api_key})
            created = tr.create_issue("New feature", "Details", labels=["bug", "P1"], cycle=8, milestone="Beta")
            attached = tr.attach_subissues("ENG-1", ["ENG-2", "ENG-3"])
            closed = tr.close_issue(60, reason="completed", comment="Landed on main in abc123.")

        self.assertEqual(created["key"], "ENG-60")
        self.assertEqual(created_labels[0]["name"], "P1")
        self.assertEqual(attached, {"parent": "ENG-1", "attached": ["ENG-2", "ENG-3"]})
        self.assertEqual(updates[0]["input"], {"parentId": "iss-1"})
        self.assertEqual(closed["state"], "CLOSED")
        self.assertEqual(closed["rawState"], "Done")
        self.assertLess(calls.index("issueUpdate"), calls.index("commentCreate"))

    def test_bidirectional_priority_sync(self):
        # Bug caught: real P0-P3 labels overriding Linear's priority field on read, remove_labels/labels
        # clearing priority labels without setting priority=0 on write, or stale P0-P3 labels overwriting
        # Linear's priority during unrelated add_labels/remove_labels/labels edits (and overriding an added P label).
        labels_p0, prio_p0 = normalize_issue_labels(
            {"priority": 1, "labels": {"nodes": [{"name": "P1"}]}},
            sync_priority=True,
        )
        self.assertEqual(prio_p0, 1)
        self.assertEqual([lb["name"] for lb in labels_p0], ["P0"])

        labels_cleared, prio_cleared = normalize_issue_labels(
            {"priority": 0, "labels": {"nodes": [{"name": "bug"}, {"name": "P1"}]}},
            sync_priority=True,
        )
        self.assertEqual(prio_cleared, 0)
        self.assertEqual([lb["name"] for lb in labels_cleared], ["bug"])

        labels_multi, _ = normalize_issue_labels(
            {"priority": 3, "labels": {"nodes": [{"name": "bug"}, {"name": "P1"}, {"name": "P2"}]}},
            sync_priority=True,
        )
        self.assertEqual([lb["name"] for lb in labels_multi], ["bug", "P2"])

        updates: list[dict[str, Any]] = []
        current_node: list[dict[str, Any]] = []

        def extra(_m, _u, _h, body, _t):
            q = body["query"]
            v = body.get("variables") or {}
            if "issueUpdate" in q:
                updates.append(v["input"])
                return FakeResponse({"data": {"issueUpdate": {"success": True, "issue": current_node[0]}}})
            if "issues(" in q:
                return FakeResponse({"data": {"team": {"issues": _conn(current_node)}}})
            if "labels(" in q:
                return FakeResponse({"data": {"team": {"labels": _conn([
                    {"id": "lb-bug", "name": "bug"},
                    {"id": "lb-p1", "name": "P1"},
                    {"id": "lb-p0", "name": "P0"},
                    {"id": "lb-p2", "name": "P2"},
                    {"id": "lb-docs", "name": "docs"},
                ])}}})
            raise AssertionError(f"unexpected query: {q}")

        rec = OpenerRecorder(self._base_handler(extra))
        with mock.patch("pylib.tracker.linear.urllib.request.build_opener", side_effect=rec.build):
            tr = LinearTracker(team="ENG", env={"LINEAR_API_KEY": self.api_key})
            current_node[:] = [_issue_node(42, priority=2, labels=[{"id": "lb-bug", "name": "bug"}, {"id": "lb-p1", "name": "P1"}])]
            tr.edit_issue(42, remove_labels=["P1"])
            tr.edit_issue(42, labels=["bug"])
            tr.edit_issue(42, remove_labels=["P1"], add_labels=["P0"])
            current_node[:] = [_issue_node(42, priority=2, labels=[{"id": "lb-bug", "name": "bug"}])]
            tr.edit_issue(42, remove_labels=["P1"])
            tr.edit_issue(42, add_labels=["docs"])
            current_node[:] = [_issue_node(42, priority=1, labels=[{"id": "lb-p1", "name": "P1"}])]
            tr.edit_issue(42, add_labels=["docs"])
            tr.edit_issue(42, add_labels=["P2"])
            current_node[:] = [_issue_node(42, priority=1, labels=[{"id": "lb-bug", "name": "bug"}, {"id": "lb-p1", "name": "P1"}])]
            tr.edit_issue(42, remove_labels=["bug"])
            tr.edit_issue(42, labels=["bug", "P1", "docs"])

        self.assertEqual(updates[0]["priority"], 0)
        self.assertEqual(updates[1]["priority"], 0)
        self.assertEqual(updates[2]["priority"], 1)
        self.assertEqual(updates[3]["priority"], 0)
        self.assertNotIn("priority", updates[4])
        self.assertNotIn("priority", updates[5])
        self.assertEqual(updates[6]["priority"], 3)
        self.assertNotIn("priority", updates[7])
        self.assertNotIn("priority", updates[8])

    def test_rate_limit_ms_reset_and_429_error(self):
        # Bug caught: X-RateLimit-Requests-Reset in milliseconds treated as seconds or dropped on HTTP 429.
        parsed = parse_rate_limit_headers({
            "X-RateLimit-Requests-Limit": "1500",
            "X-RateLimit-Requests-Remaining": "1200",
            "X-RateLimit-Requests-Reset": "1766188800000",
        })
        assert parsed is not None
        self.assertEqual(parsed["resetEpoch"], 1766188800)
        self.assertEqual(parsed["resetAt"], "2025-12-20T00:00:00Z")

        def handler(_m, url, *_a):
            raise http_error(
                url,
                429,
                json.dumps({"errors": [{"message": "Rate limit exceeded"}]}),
                headers={
                    "X-RateLimit-Requests-Remaining": "0",
                    "X-RateLimit-Requests-Reset": "1766188800000",
                    "Retry-After": "12",
                },
            )

        rec = OpenerRecorder(handler)
        with mock.patch("pylib.tracker.linear.urllib.request.build_opener", side_effect=rec.build):
            tr = LinearTracker(team="ENG", env={"LINEAR_API_KEY": self.api_key})
            with self.assertRaises(TrackerError):
                tr._graphql("query { viewer { id } }")
            rl = tr.rate_limit()
        self.assertEqual(rl["remaining"], 0)
        self.assertEqual(rl["retryAfter"], 12)
        self.assertEqual(rl["resetEpoch"], 1766188800)


class LinearForgePairingTests(unittest.TestCase):
    api_key = "lin_api_forge_2222"

    def test_get_forge_pairs_github_gitlab_and_azdo_without_forwarding_auth_ref(self):
        # Bug caught: get_forge() rejecting linear, misrouting GitHub/GitLab/Azure Repos remotes,
        # or forwarding Linear's authRef to the paired Forge driver.
        cases = [
            ("https://github.com/acme/widget.git", GitHubForge, {"host": "github.com", "_repo": "acme/widget", "_remote": "upstream"}),
            ("https://github.corp.example.com/acme/widget.git", GitHubForge, {"host": "github.corp.example.com", "_repo": "acme/widget"}),
            ("https://gitlab.example.com/group/sub/app.git", GitLabForge, {"host": "gitlab.example.com", "_repo": "group/sub/app", "_auth_ref": None}),
            ("https://dev.azure.com/acme/My%20Proj/_git/My%20Repo", AzdoForge, {"host": "dev.azure.com", "org": "acme", "project": "my proj", "_repo": "my repo", "auth_ref": None}),
            ("git@ssh.dev.azure.com:v3/acme/proj/repo.git", AzdoForge, {"host": "dev.azure.com", "org": "acme", "project": "proj", "_repo": "repo", "auth_ref": None}),
        ]
        for url, cls, attrs in cases:
            with self.subTest(url=url), tempfile.TemporaryDirectory() as repo:
                _init_repo(repo, remote_url=url, remote="upstream")
                cfg = {
                    "type": "linear",
                    "team": "ENG",
                    "remote": "upstream",
                    "forge": "auto",
                    "authRef": "lin-ref",
                }
                forge = get_forge(cfg, repo_root=repo, env={"LINEAR_API_KEY": self.api_key})
                self.assertIsInstance(forge, cls)
                for attr, expected in attrs.items():
                    self.assertEqual(getattr(forge, attr), expected)
                self.assertIsNone(get_forge({**cfg, "forge": "none"}, repo_root=repo, env={"LINEAR_API_KEY": self.api_key}))

    def test_get_forge_and_reach_check_fail_closed_for_bad_or_unsupported_remotes(self):
        # Bug caught: unsupported/missing/unparseable remotes silently succeeding, or reach_check omitting
        # visibility (breaking tracker_write forge.* pairing on private repos or failing open on auth error).
        def handler(_m, _u, _h, body, _t):
            q = body["query"]
            if "viewer" in q:
                return FakeResponse({"data": {"viewer": {"id": "u-1", "displayName": "owner"}}})
            if "teams(" in q:
                return FakeResponse({"data": {"teams": _conn([{"id": TEAM_ID, "key": "ENG", "name": "Eng"}])}})
            if "states(" in q:
                return FakeResponse({"data": {"team": {"states": _conn([STATE_TODO, STATE_DONE, STATE_CANC])}}})
            if "labels(" in q:
                return FakeResponse({"data": {"team": {"labels": _conn([])}}})
            raise AssertionError(f"unexpected query: {q}")

        with tempfile.TemporaryDirectory() as repo:
            _init_repo(repo, remote_url=None)
            self.assertIsNone(get_forge({"type": "linear", "team": "ENG", "forge": "auto"}, repo_root=repo))
            subprocess.run(["git", "-C", repo, "remote", "add", "upstream", "https://github.com/acme/app"], check=True)
            with self.assertRaisesRegex(TrackerError, "not found"):
                get_forge({"type": "linear", "team": "ENG", "forge": "auto"}, repo_root=repo)
            subprocess.run(["git", "-C", repo, "remote", "add", "origin", "not-a-valid-url"], check=True)
            with self.assertRaisesRegex(TrackerError, "could not parse"):
                get_forge({"type": "linear", "team": "ENG", "forge": "auto"}, repo_root=repo)
            subprocess.run(["git", "-C", repo, "remote", "set-url", "origin", "git@git.example.com:widget.git"], check=True)
            with self.assertRaisesRegex(TrackerError, "unsupported forge provider 'ssh'"):
                get_forge({"type": "linear", "team": "ENG", "forge": "auto"}, repo_root=repo)
            subprocess.run(["git", "-C", repo, "remote", "set-url", "origin", "https://git.example.com/acme/widget.git"], check=True)
            with self.assertRaisesRegex(TrackerError, "unsupported forge provider 'unknown'"):
                get_forge({"type": "linear", "team": "ENG", "forge": "auto"}, repo_root=repo)

            rec = OpenerRecorder(handler)
            with mock.patch("pylib.tracker.linear.urllib.request.build_opener", side_effect=rec.build):
                tr_ok = LinearTracker(team="ENG", forge_mode="auto", repo_root=repo, env={"LINEAR_API_KEY": self.api_key})
                res_ok = tr_ok.reach_check()
                self.assertEqual(res_ok["visibility"], "private")
                self.assertFalse(res_ok["ok"])
                by_name = {c["name"]: c for c in res_ok["checks"]}
                self.assertFalse(by_name["forge"]["ok"])
                self.assertIn("unsupported forge provider", by_name["forge"]["detail"])

                tr_noauth = LinearTracker(team="ENG", forge_mode="auto", repo_root=repo, env={})
                res_noauth = tr_noauth.reach_check()
                self.assertFalse(res_noauth["ok"])
                self.assertIsNone(res_noauth["visibility"])


if __name__ == "__main__":
    unittest.main()

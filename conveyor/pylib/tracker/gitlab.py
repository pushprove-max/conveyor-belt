# SPDX-License-Identifier: Apache-2.0
"""GitLab (GitLab.com and Self-Hosted) Tracker driver backed by stdlib HTTPS.

Reuses host/repo validation, nested-subgroup URL encoding, credential resolution, and HTTP/pagination
helpers from `pylib.forge.gitlab`. Advertises `edit_history: False` (Free/CE) and `close_on_push: True`.
"""
from __future__ import annotations

import contextlib
import json
import os
import re
import sqlite3
import time
from collections.abc import Mapping
from typing import Any

from ..forge.base import ForgeError
from ..forge.github import normalize_visibility, parse_number
from ..forge.gitlab import (
    DEFAULT_HTTP_TIMEOUT,
    GitLabForge,
    GitLabHTTPError,
    api_paginate,
    api_request,
    resolve_host,
    validate_repo,
)
from ..local_checkout import cache_dir
from .base import TrackerBase, TrackerError, capabilities_for, positive_int
from .github import _parse_int_header

WITHDRAWN_LABEL = "conveyor-withdrawn"
_DEFAULT_LABEL_COLOR = "#6b7280"
_ALLOWED_ISSUE_STATES = frozenset({"open", "closed", "all"})
_TO_GL_ISSUE_STATE = {"open": "opened", "closed": "closed", "all": "all"}
_FROM_GL_ISSUE_STATE = {"opened": "OPEN", "closed": "CLOSED"}
_ALLOWED_CLOSE_REASONS = frozenset({"completed", "not planned", "not_planned"})
_FOLLOWUP_RE = re.compile(r"(?m)^\s*Follow-up of #([1-9][0-9]*)\b")
_UNSUPPORTED_WORK_ITEM_RE = re.compile(
    r"field ['\"]?(?:workItems|hierarchyWidget|workItemUpdate|WorkItemWidgetHierarchy)['\"]? "
    r"(?:doesn't exist|does not exist|is not defined)"
    r"|unknown (?:field|type|argument).*(?:workItem|hierarchyWidget)"
    r"|doesn't exist on type ['\"]?(?:Project|WorkItem|Mutation|Query)['\"]?",
    re.IGNORECASE,
)

_WORK_ITEMS_HIERARCHY_QUERY = """query($fullPath: ID!, $after: String) {
  project(fullPath: $fullPath) {
    workItems(types: [ISSUE, TASK], first: 100, after: $after) {
      nodes {
        iid
        state
        widgets {
          ... on WorkItemWidgetHierarchy {
            parent { iid }
            children(first: 100) {
              nodes { iid state }
            }
          }
        }
      }
      pageInfo { hasNextPage endCursor }
    }
  }
}"""

_WORK_ITEM_IDS_QUERY = """query($fullPath: ID!, $iids: [String!]!) {
  project(fullPath: $fullPath) {
    workItems(iids: $iids, first: 100) {
      nodes { id iid }
    }
  }
}"""

_WORK_ITEM_SET_PARENT_MUTATION = """mutation($input: WorkItemUpdateInput!) {
  workItemUpdate(input: $input) {
    workItem { id iid }
    errors
  }
}"""


def _resolve_owners(owners: list[str] | tuple[str, ...] | None, env: Mapping[str, str] | None) -> frozenset[str]:
    if owners is not None:
        return frozenset(o for o in owners if isinstance(o, str) and o)
    environ = os.environ if env is None else env
    raw = environ.get("PACKOWNERS", "")
    if not raw:
        return frozenset()
    try:
        parsed = json.loads(raw)
    except ValueError:
        raise ValueError(f"invalid PACKOWNERS JSON: {raw!r}") from None
    if not isinstance(parsed, list):
        raise TypeError("invalid PACKOWNERS: expected a JSON array of strings")
    return frozenset(o for o in parsed if isinstance(o, str) and o)


def _is_reopened_by_notes(notes: list[dict[str, Any]]) -> bool:
    """Return True when the latest state-transition system note is 'reopened'."""
    last_transition: str | None = None
    for note in notes:
        if note.get("system") is not True:
            continue
        body = note.get("body")
        if not isinstance(body, str):
            continue
        text = body.strip().lower()
        if text in ("reopened", "closed"):
            last_transition = text
    return last_transition == "reopened"


def _normalize_comments(notes: list[dict[str, Any]]) -> list[dict[str, Any]]:
    comments: list[dict[str, Any]] = []
    for note in notes:
        if note.get("system") is True:
            continue
        author = note.get("author")
        uname = author.get("username") if isinstance(author, dict) and isinstance(author.get("username"), str) else None
        created = note.get("created_at") if isinstance(note.get("created_at"), str) else None
        updated = note.get("updated_at") if isinstance(note.get("updated_at"), str) else None
        # GitLab CE has no edit history; mark edited comments so benefit approvals ignore them.
        last_edited = updated if (created and updated and updated != created) else None
        comments.append({
            "id": note.get("id"),
            "author": {"login": uname} if uname else None,
            "body": note.get("body") if isinstance(note.get("body"), str) else "",
            "createdAt": created,
            "updatedAt": updated,
            "lastEditedAt": last_edited,
        })
    return comments


def _normalize_label_event(row: dict[str, Any]) -> dict[str, Any]:
    action = row.get("action")
    if action == "add":
        typename, event = "LabeledEvent", "labeled"
    elif action == "remove":
        typename, event = "UnlabeledEvent", "unlabeled"
    else:
        typename, event = "", str(action or "")
    user = row.get("user")
    uname = user.get("username") if isinstance(user, dict) and isinstance(user.get("username"), str) else None
    lbl = row.get("label")
    lname = lbl.get("name") if isinstance(lbl, dict) and isinstance(lbl.get("name"), str) else ""
    return {
        "__typename": typename,
        "event": event,
        "action": action,
        "createdAt": row.get("created_at"),
        "actor": {"login": uname} if uname else None,
        "label": {"name": lname},
    }


def _followup_parent(body: str) -> int | None:
    match = _FOLLOWUP_RE.search(body)
    return int(match.group(1)) if match else None


def _is_unsupported_graphql_error(message: str) -> bool:
    return bool(_UNSUPPORTED_WORK_ITEM_RE.search(message))


def _normalize_color(color: str | None) -> str:
    if color is None or color == "":
        return _DEFAULT_LABEL_COLOR
    return color if color.startswith("#") else f"#{color}"


def _parse_hierarchy_widget(widget: dict[str, Any]) -> tuple[int | None, list[dict[str, Any]]]:
    parent = widget.get("parent")
    parent_iid = positive_int(parent.get("iid")) if isinstance(parent, dict) else None
    children = widget.get("children")
    child_nodes = children.get("nodes") if isinstance(children, dict) else None
    parts: list[dict[str, Any]] = []
    for child in child_nodes if isinstance(child_nodes, list) else ():
        if not isinstance(child, dict):
            continue
        c_iid = positive_int(child.get("iid"))
        if c_iid is None:
            continue
        c_state = child.get("state")
        is_open = c_state.upper() in ("OPEN", "OPENED") if isinstance(c_state, str) else False
        parts.append({"ref": f"#{c_iid}", "number": c_iid, "open": is_open})
    return parent_iid, parts


def _parse_hierarchy_nodes(nodes: list[Any]) -> dict[int, tuple[int | None, list[dict[str, Any]]]]:
    out: dict[int, tuple[int | None, list[dict[str, Any]]]] = {}
    for node in nodes:
        if not isinstance(node, dict):
            continue
        iid = positive_int(node.get("iid"))
        if iid is None:
            continue
        parent_iid: int | None = None
        parts: list[dict[str, Any]] = []
        widgets = node.get("widgets")
        for widget in widgets if isinstance(widgets, list) else ():
            if not isinstance(widget, dict):
                continue
            w_parent, w_parts = _parse_hierarchy_widget(widget)
            if w_parent is not None:
                parent_iid = w_parent
            parts.extend(w_parts)
        if parent_iid is not None or parts:
            out[iid] = (parent_iid, parts)
    return out


class GitLabTracker(TrackerBase):
    """GitLab.com and Self-Hosted GitLab implementation of TrackerBase backed by stdlib HTTPS."""

    def __init__(
        self,
        *,
        host: str | None = None,
        repo: str | None = None,
        remote: str = "origin",
        auth_ref: str | None = None,
        use_work_items: bool = True,
        owners: list[str] | tuple[str, ...] | None = None,
        repo_root: str | None = None,
        env: Mapping[str, str] | None = None,
        timeout: float | None = DEFAULT_HTTP_TIMEOUT,
    ) -> None:
        self.host = resolve_host(host, env)
        self._explicit_repo = validate_repo(repo) if repo is not None and repo != "" else None
        self._repo = self._explicit_repo
        self._remote = remote or "origin"
        self._use_work_items = bool(use_work_items)
        self._owners = _resolve_owners(owners, env)
        self.repo_root = repo_root
        self._env = env
        self.timeout = timeout
        self.forge = GitLabForge(
            host=self.host,
            repo=self._explicit_repo,
            remote=self._remote,
            auth_ref=auth_ref,
            repo_root=repo_root,
            env=env,
            timeout=timeout,
        )
        self._auth_headers: dict[str, str] | None = None
        self._members_cache: dict[str, int] | None = None
        self._work_items_supported: bool | None = None
        self._hierarchy_cache: dict[int, tuple[int | None, list[dict[str, Any]]]] | None = None

    def _auth_token(self) -> str:
        return self.forge._auth_token()

    def _repo_slug(self) -> str:
        try:
            slug = self.forge.repo_slug()
        except ForgeError as err:
            raise TrackerError(str(err)) from None
        self._repo = slug
        return slug

    def _project_path(self) -> str:
        try:
            path = self.forge._project_path()
        except ForgeError as err:
            raise TrackerError(str(err)) from None
        self._repo = self.forge._repo
        return path

    def _api(
        self,
        method: str,
        path: str,
        *,
        params: Mapping[str, Any] | None = None,
        body: Any = None,
        base_path: str = "/api/v4",
    ) -> tuple[dict[str, str], Any]:
        return api_request(
            method,
            path,
            host=self.host,
            token=self._auth_token(),
            params=params,
            body=body,
            timeout=self.timeout,
            base_path=base_path,
        )

    def _paginate(
        self,
        path: str,
        *,
        params: Mapping[str, Any] | None = None,
        limit: int | None = None,
    ) -> list[dict[str, Any]]:
        try:
            return api_paginate(
                path,
                host=self.host,
                token=self._auth_token(),
                params=params,
                limit=limit,
                timeout=self.timeout,
            )
        except ForgeError as err:
            raise TrackerError(str(err)) from None

    def _graphql(self, query: str, variables: dict[str, Any]) -> dict[str, Any]:
        _headers, data = self._api(
            "POST",
            "",
            body={"query": query, "variables": variables},
            base_path="/api/graphql",
        )
        if not isinstance(data, dict):
            raise ForgeError("GitLab GraphQL API did not return a JSON object")
        errors = data.get("errors")
        if isinstance(errors, list) and errors:
            messages = [
                e.get("message", str(e)) if isinstance(e, dict) else str(e)
                for e in errors
            ]
            raise ForgeError(f"GitLab GraphQL error: {'; '.join(messages)}")
        inner = data.get("data")
        if not isinstance(inner, dict):
            raise ForgeError("GitLab GraphQL response did not include a data object")
        return inner

    def _load_members(self) -> dict[str, int]:
        if self._members_cache is not None:
            return self._members_cache
        rows = self._paginate(f"{self._project_path()}/members/all")
        cache: dict[str, int] = {}
        for row in rows:
            uname = row.get("username")
            level = row.get("access_level")
            if (
                isinstance(uname, str)
                and uname
                and isinstance(level, int)
                and not isinstance(level, bool)
                and (uname not in cache or level > cache[uname])
            ):
                cache[uname] = level
        self._members_cache = cache
        return cache

    def _author_association(self, username: str | None) -> str:
        if username:
            if username in self._owners:
                return "OWNER"
            level = self._load_members().get(username)
            if level is not None:
                if level >= 50:
                    return "OWNER"
                if level >= 30:
                    return "COLLABORATOR"
        return "NONE"

    def _fetch_notes(self, iid: int) -> list[dict[str, Any]]:
        return self._paginate(
            f"{self._project_path()}/issues/{iid}/notes",
            params={"sort": "asc", "order_by": "created_at"},
        )

    def _is_work_item_fallback(self, err: ForgeError) -> bool:
        if isinstance(err, GitLabHTTPError):
            return err.status in (404, 405, 501)
        return _is_unsupported_graphql_error(str(err))

    def _read_work_item_page(self, repo: str, after: str | None) -> tuple[list[Any] | None, str | None]:
        variables: dict[str, Any] = {"fullPath": repo}
        if after is not None:
            variables["after"] = after
        data = self._graphql(_WORK_ITEMS_HIERARCHY_QUERY, variables)
        project = data.get("project")
        if not isinstance(project, dict):
            raise TrackerError(f"GitLab GraphQL project {repo!r} not found")
        wi = project.get("workItems")
        if not isinstance(wi, dict):
            return None, None
        nodes = wi.get("nodes")
        page_info = wi.get("pageInfo")
        has_next = isinstance(page_info, dict) and bool(page_info.get("hasNextPage"))
        end_cursor = page_info.get("endCursor") if isinstance(page_info, dict) else None
        next_after = end_cursor if (has_next and isinstance(end_cursor, str) and end_cursor and end_cursor != after) else None
        return (nodes if isinstance(nodes, list) else []), next_after

    def _fetch_work_item_hierarchy(self) -> dict[int, tuple[int | None, list[dict[str, Any]]]] | None:
        if not self._use_work_items or self._work_items_supported is False:
            return None
        if self._hierarchy_cache is not None:
            return self._hierarchy_cache
        repo = self._repo_slug()
        after: str | None = None
        hierarchy: dict[int, tuple[int | None, list[dict[str, Any]]]] = {}
        try:
            while True:
                nodes, next_after = self._read_work_item_page(repo, after)
                if nodes is None:
                    self._work_items_supported = False
                    return None
                hierarchy.update(_parse_hierarchy_nodes(nodes))
                if next_after is None:
                    break
                after = next_after
        except ForgeError as err:
            if self._is_work_item_fallback(err):
                self._work_items_supported = False
                return None
            raise TrackerError(str(err)) from None
        self._work_items_supported = True
        self._hierarchy_cache = hierarchy
        return hierarchy

    def _normalize_issue(
        self,
        raw: dict[str, Any],
        *,
        notes: list[dict[str, Any]] | None = None,
        include_comments: bool = False,
        hierarchy: dict[int, tuple[int | None, list[dict[str, Any]]]] | None = None,
    ) -> dict[str, Any]:
        iid = positive_int(raw.get("iid"))
        if iid is None:
            raise TrackerError("GitLab issue response did not include a positive integer iid")
        repo = self._repo_slug()
        raw_state = raw.get("state")
        state = _FROM_GL_ISSUE_STATE.get(raw_state, str(raw_state).upper()) if isinstance(raw_state, str) else None
        labels_raw = raw.get("labels") or []
        labels = [
            {"name": lb} if isinstance(lb, str) else lb
            for lb in labels_raw
            if isinstance(lb, (str, dict))
        ]
        label_names = {lb["name"] for lb in labels if isinstance(lb, dict) and isinstance(lb.get("name"), str)}
        state_reason: str | None = None
        if raw_state == "opened" and notes is not None and _is_reopened_by_notes(notes):
            state_reason = "REOPENED"
        elif raw_state == "closed" and WITHDRAWN_LABEL in label_names:
            state_reason = "NOT_PLANNED"
        author = raw.get("author")
        uname = author.get("username") if isinstance(author, dict) and isinstance(author.get("username"), str) else None
        ms = raw.get("milestone")
        milestone = {"title": ms["title"]} if isinstance(ms, dict) and isinstance(ms.get("title"), str) else None
        url = raw.get("web_url")
        if not isinstance(url, str) or not url:
            url = f"https://{self.host}/{repo}/-/issues/{iid}"
        raw_desc = raw.get("description")
        body = raw_desc if isinstance(raw_desc, str) else ""
        out: dict[str, Any] = {
            "number": iid,
            "key": f"#{iid}",
            "url": url,
            "provider": "gitlab",
            "host": self.host,
            "title": raw.get("title"),
            "body": body,
            "labels": labels,
            "milestone": milestone,
            "state": state,
            "stateReason": state_reason,
            "createdAt": raw.get("created_at"),
            "updatedAt": raw.get("updated_at"),
            "author": {"login": uname} if uname else None,
            "authorAssociation": self._author_association(uname),
        }
        if include_comments:
            out["comments"] = _normalize_comments(notes or [])
        parent_iid: int | None = None
        parts: list[dict[str, Any]] = []
        if hierarchy is not None and iid in hierarchy:
            parent_iid, parts = hierarchy[iid]
        if parent_iid is None:
            parent_iid = _followup_parent(body)
        if parent_iid is not None:
            out["umbrella"] = parent_iid
        if parts:
            out["parts"] = parts
        return out

    def capabilities(self) -> dict[str, bool]:
        """Return GitLab capabilities (`edit_history: False`, `close_on_push: True`)."""
        return capabilities_for("gitlab")

    def auth_status(self) -> dict[str, Any]:
        """Verify resolved GitLab credentials against `GET /user` without exposing the raw token."""
        try:
            self._auth_headers = None
            headers, data = self._api("GET", "/user")
        except ForgeError as err:
            return {"ok": False, "method": self.forge.auth_method, "host": self.host, "detail": str(err)}
        if not isinstance(data, dict):
            return {
                "ok": False,
                "method": self.forge.auth_method,
                "host": self.host,
                "detail": "GitLab /user API did not return a JSON object",
            }
        username = data.get("username")
        if not isinstance(username, str) or not username:
            return {
                "ok": False,
                "method": self.forge.auth_method,
                "host": self.host,
                "detail": "GitLab /user API did not return a username",
            }
        self._auth_headers = headers
        return {
            "ok": True,
            "method": self.forge.auth_method,
            "host": self.host,
            "login": username,
            "detail": f"authenticated as {username} on {self.host}",
        }

    def _read_project(self, project_path: str) -> dict[str, Any]:
        _headers, project = self._api("GET", project_path)
        if not isinstance(project, dict):
            raise TrackerError("GitLab project API did not return a JSON object")
        return project

    def check_place(self) -> None:
        """Raise TrackerError or ForgeError unless the project answers, with one read."""
        self._read_project(self._project_path())

    def reach_check(self) -> dict[str, Any]:
        """Verify auth, nested-subgroup project access, visibility, and labels on self.host."""
        checks: list[dict[str, Any]] = []
        auth = self.auth_status()
        checks.append({"name": "auth", **auth})
        resolved_repo = self._repo
        visibility: str | None = None
        if not auth["ok"]:
            return {
                "ok": False,
                "type": "gitlab",
                "host": self.host,
                "repo": resolved_repo,
                "visibility": visibility,
                "checks": checks,
            }

        try:
            project_path = self._project_path()
            resolved_repo = self._repo
            project = self._read_project(project_path)
            pwn = project.get("path_with_namespace")
            if isinstance(pwn, str) and pwn:
                resolved_repo = validate_repo(pwn)
                self._repo = resolved_repo
                self.forge._repo = resolved_repo
            checks.append({
                "name": "repo",
                "ok": True,
                "detail": f"reached {resolved_repo} on {self.host}",
            })
            visibility = normalize_visibility(project.get("visibility"))
            if visibility is not None:
                checks.append({"name": "visibility", "ok": True, "detail": f"visibility is {visibility}"})
            else:
                checks.append({
                    "name": "visibility",
                    "ok": False,
                    "detail": "GitLab project API did not report a recognized visibility",
                })
        except (TrackerError, ForgeError, ValueError) as err:
            checks.append({"name": "repo", "ok": False, "detail": str(err)})
            checks.append({"name": "visibility", "ok": False, "detail": "repository could not be read"})
            checks.append({"name": "labels", "ok": False, "detail": "repository could not be read"})
            return {
                "ok": False,
                "type": "gitlab",
                "host": self.host,
                "repo": resolved_repo,
                "visibility": visibility,
                "checks": checks,
            }

        try:
            _headers, labels = self._api("GET", f"{self._project_path()}/labels", params={"per_page": 1})
            if not isinstance(labels, list):
                raise TrackerError("GitLab labels API did not return a JSON array")
            checks.append({"name": "labels", "ok": True, "detail": "labels readable"})
        except (TrackerError, ForgeError) as err:
            checks.append({"name": "labels", "ok": False, "detail": str(err)})

        return {
            "ok": all(item["ok"] for item in checks),
            "type": "gitlab",
            "host": self.host,
            "repo": resolved_repo,
            "visibility": visibility,
            "checks": checks,
        }

    def issue_url(self, number: int | str) -> str:
        """Return `https://<host>/<project>/-/issues/<iid>`."""
        num = parse_number(number, "issue number")
        return f"https://{self.host}/{self._repo_slug()}/-/issues/{num}"

    def _reopened(self, rows: list[dict[str, Any]]) -> set[int]:
        # The feed starts a fresh process each time. Share only the reopen bit for
        # the exact project, issue and update timestamp, never notes or credentials.
        versions = {}
        reopened = set()
        for row in rows:
            iid = positive_int(row.get("iid"))
            if iid is None or row.get("state") != "opened":
                continue
            updated = row.get("updated_at")
            if isinstance(updated, str) and updated:
                versions[iid] = updated
            elif _is_reopened_by_notes(self._fetch_notes(iid)):
                reopened.add(iid)
        if not versions:
            return reopened

        folder = cache_dir()
        if not folder:
            raise TrackerError("GitLab issue cache needs XDG_DATA_HOME or HOME")
        project = (self.host, self._repo_slug())
        try:
            os.makedirs(folder, exist_ok=True)
            with contextlib.closing(sqlite3.connect(os.path.join(folder, "gitlab-issues.db"))) as db:
                db.execute("CREATE TABLE IF NOT EXISTS issues (host TEXT, repo TEXT, iid INTEGER, updated TEXT, "
                           "reopened INTEGER, PRIMARY KEY(host, repo, iid))")
                for iid, updated in versions.items():
                    key = (*project, iid, updated)
                    hit = db.execute("SELECT reopened FROM issues WHERE host=? AND repo=? AND iid=? AND updated=?",
                                     key).fetchone()
                    if hit is None:
                        flag = _is_reopened_by_notes(self._fetch_notes(iid))
                        # Keep completed lookups even if the feed times out on a later issue.
                        with db:
                            db.execute("INSERT INTO issues VALUES (?, ?, ?, ?, ?) ON CONFLICT(host, repo, iid) "
                                       "DO UPDATE SET updated=excluded.updated, reopened=excluded.reopened "
                                       "WHERE excluded.updated > issues.updated", (*key, flag))
                    else:
                        flag = hit[0]
                    if flag:
                        reopened.add(iid)
        except (OSError, sqlite3.Error) as err:
            raise TrackerError(f"GitLab issue cache failed: {err}") from err
        return reopened

    def list_issues(
        self,
        *,
        state: str | None = None,
        labels: list[str] | None = None,
        limit: int | None = None,
    ) -> list[dict[str, Any]]:
        """List paginated GitLab issues with authorAssociation, reopened state, and hierarchy."""
        eff_state = "open" if state is None else state
        if eff_state not in _ALLOWED_ISSUE_STATES:
            raise ValueError(
                f"invalid issue state {eff_state!r} (expected one of {', '.join(sorted(_ALLOWED_ISSUE_STATES))})"
            )
        params: dict[str, Any] = {"state": _TO_GL_ISSUE_STATE[eff_state]}
        if labels:
            params["labels"] = ",".join(labels)
        rows = self._paginate(f"{self._project_path()}/issues", params=params, limit=limit)
        if rows:
            self._load_members()
        self._hierarchy_cache = None
        hierarchy = self._fetch_work_item_hierarchy() if rows else None
        reopened = self._reopened(rows)
        out = [self._normalize_issue(row, hierarchy=hierarchy) for row in rows]
        for issue in out:
            if issue["number"] in reopened:
                issue["stateReason"] = "REOPENED"
        return out

    def get_issue(self, number: int | str) -> dict[str, Any]:
        """Fetch one GitLab issue with its non-system comments and reopen stateReason."""
        num = parse_number(number, "issue number")
        try:
            _headers, data = self._api("GET", f"{self._project_path()}/issues/{num}")
        except ForgeError as err:
            raise TrackerError(str(err)) from None
        if not isinstance(data, dict):
            raise TrackerError("GitLab issue API did not return a JSON object")
        notes = self._fetch_notes(num)
        hierarchy = self._fetch_work_item_hierarchy()
        return self._normalize_issue(data, notes=notes, include_comments=True, hierarchy=hierarchy)

    def create_issue(
        self,
        title: str,
        body: str = "",
        *,
        labels: list[str] | None = None,
    ) -> dict[str, Any]:
        """Create a GitLab issue and return its normalized record."""
        if not isinstance(title, str) or not title:
            raise ValueError("issue title must be a non-empty string")
        payload: dict[str, Any] = {"title": title, "description": body}
        if labels:
            payload["labels"] = ",".join(labels)
        try:
            _headers, data = self._api("POST", f"{self._project_path()}/issues", body=payload)
        except ForgeError as err:
            raise TrackerError(str(err)) from None
        if not isinstance(data, dict):
            raise TrackerError("GitLab create issue API did not return a JSON object")
        return self._normalize_issue(data)

    def edit_issue(
        self,
        number: int | str,
        *,
        title: str | None = None,
        body: str | None = None,
        labels: list[str] | None = None,
        remove_labels: list[str] | None = None,
    ) -> dict[str, Any]:
        """Edit an existing GitLab issue and return its normalized updated record."""
        num = parse_number(number, "issue number")
        payload: dict[str, Any] = {}
        if title is not None:
            payload["title"] = title
        if body is not None:
            payload["description"] = body
        if labels is not None:
            payload["labels"] = ",".join(labels)
        if remove_labels:
            payload["remove_labels"] = ",".join(remove_labels)
        if not payload:
            raise ValueError("edit_issue requires at least one of title, body, labels, or remove_labels")
        try:
            _headers, data = self._api("PUT", f"{self._project_path()}/issues/{num}", body=payload)
        except ForgeError as err:
            raise TrackerError(str(err)) from None
        if not isinstance(data, dict):
            raise TrackerError("GitLab edit issue API did not return a JSON object")
        return self._normalize_issue(data)

    def remove_label(self, number: int | str, label: str) -> None:
        """Take one label off a GitLab issue, with one write and no read."""
        self.edit_issue(number, remove_labels=[label])

    def comment_issue(self, number: int | str, body: str) -> dict[str, Any]:
        """Add a note to a GitLab issue and return its normalized comment record."""
        num = parse_number(number, "issue number")
        if not isinstance(body, str):
            raise TypeError("comment body must be a string")
        try:
            _headers, data = self._api("POST", f"{self._project_path()}/issues/{num}/notes", body={"body": body})
        except ForgeError as err:
            raise TrackerError(str(err)) from None
        if not isinstance(data, dict):
            raise TrackerError("GitLab create note API did not return a JSON object")
        note_id = data.get("id")
        base_url = self.issue_url(num)
        url = f"{base_url}#note_{note_id}" if note_id is not None else base_url
        return {
            "key": f"#{num}",
            "number": num,
            "id": note_id,
            "body": data.get("body", body),
            "createdAt": data.get("created_at"),
            "url": url,
        }

    def close_issue(
        self,
        number: int | str,
        *,
        reason: str | None = None,
        comment: str | None = None,
        withdrawn_label: bool = False,
    ) -> dict[str, Any]:
        """Close a GitLab issue; `not_planned` posts a withdrawal comment and optional label."""
        num = parse_number(number, "issue number")
        norm_reason: str | None = None
        if reason is not None:
            low = reason.lower()
            if low not in _ALLOWED_CLOSE_REASONS:
                raise ValueError(
                    f"invalid close reason {reason!r} (expected one of {', '.join(sorted(_ALLOWED_CLOSE_REASONS))})"
                )
            norm_reason = "not_planned" if low in ("not planned", "not_planned") else "completed"
        if norm_reason == "not_planned":
            withdrawal_text = comment if comment is not None else "Closed as not planned (withdrawn)."
            self.comment_issue(num, withdrawal_text)
        elif comment is not None:
            self.comment_issue(num, comment)
        payload: dict[str, Any] = {"state_event": "close"}
        if norm_reason == "not_planned" and withdrawn_label:
            payload["add_labels"] = WITHDRAWN_LABEL
        try:
            _headers, data = self._api("PUT", f"{self._project_path()}/issues/{num}", body=payload)
        except ForgeError as err:
            raise TrackerError(str(err)) from None
        if not isinstance(data, dict):
            raise TrackerError("GitLab close issue API did not return a JSON object")
        self._hierarchy_cache = None
        return {"key": f"#{num}", "number": num, "state": "CLOSED", "stateReason": norm_reason}

    def reopen_issue(self, number: int | str, *, comment: str | None = None) -> dict[str, Any]:
        """Reopen a closed GitLab issue."""
        num = parse_number(number, "issue number")
        if comment is not None:
            self.comment_issue(num, comment)
        try:
            _headers, data = self._api("PUT", f"{self._project_path()}/issues/{num}", body={"state_event": "reopen"})
        except ForgeError as err:
            raise TrackerError(str(err)) from None
        if not isinstance(data, dict):
            raise TrackerError("GitLab reopen issue API did not return a JSON object")
        self._hierarchy_cache = None
        return {"key": f"#{num}", "number": num, "state": "OPEN", "stateReason": "REOPENED"}

    def list_labels(self) -> list[dict[str, Any]]:
        """List labels available in the GitLab project."""
        rows = self._paginate(f"{self._project_path()}/labels")
        return [
            {
                "name": row["name"],
                "color": row.get("color"),
                "description": row.get("description") or "",
            }
            for row in rows
            if isinstance(row.get("name"), str)
        ]

    def create_label(
        self,
        name: str,
        *,
        color: str | None = None,
        description: str | None = None,
    ) -> dict[str, Any]:
        """Create a label in the GitLab project (defaulting color to #6b7280 when omitted)."""
        if not isinstance(name, str) or not name:
            raise ValueError("label name must be non-empty")
        gl_color = _normalize_color(color)
        payload: dict[str, Any] = {"name": name, "color": gl_color}
        if description is not None:
            payload["description"] = description
        try:
            _headers, data = self._api("POST", f"{self._project_path()}/labels", body=payload)
        except ForgeError as err:
            raise TrackerError(str(err)) from None
        if not isinstance(data, dict):
            raise TrackerError("GitLab create label API did not return a JSON object")
        return {
            "name": data.get("name", name),
            "color": data.get("color", gl_color),
            "description": data.get("description", description or ""),
        }

    def label_events(self, number: int | str) -> list[dict[str, Any]]:
        """List normalized resource_label_events for a GitLab issue."""
        num = parse_number(number, "issue number")
        rows = self._paginate(f"{self._project_path()}/issues/{num}/resource_label_events")
        return [_normalize_label_event(row) for row in rows]

    def search_issues(self, query: str, *, limit: int | None = None) -> list[dict[str, Any]]:
        """Search GitLab issue descriptions across all states."""
        if not isinstance(query, str) or not query.strip():
            raise ValueError("search query must be a non-empty string")
        rows = self._paginate(
            f"{self._project_path()}/issues",
            params={"state": "all", "search": query, "in": "description"},
            limit=limit,
        )
        if rows:
            self._load_members()
        return [self._normalize_issue(row) for row in rows]

    def _attach_via_followup_note(self, parent_num: int, child_nums: list[int]) -> dict[str, Any]:
        marker = f"Follow-up of #{parent_num}"
        attached: list[str] = []
        for child_num in child_nums:
            try:
                _headers, data = self._api("GET", f"{self._project_path()}/issues/{child_num}")
            except ForgeError as err:
                raise TrackerError(str(err)) from None
            if not isinstance(data, dict):
                raise TrackerError(f"GitLab issue API did not return a JSON object for #{child_num}")
            desc = data.get("description") if isinstance(data.get("description"), str) else ""
            if not re.search(rf"(?m)^\s*Follow-up of #{parent_num}\b", desc):
                new_desc = f"{marker}\n\n{desc}" if desc else marker
                self.edit_issue(child_num, body=new_desc)
            attached.append(f"#{child_num}")
        return {"parent": f"#{parent_num}", "attached": attached, "method": "followup_note"}

    def _resolve_work_item_gids(self, repo: str, parent_num: int, child_nums: list[int]) -> dict[int, str] | None:
        wanted_iids = [str(parent_num), *(str(c) for c in child_nums)]
        data = self._graphql(_WORK_ITEM_IDS_QUERY, {"fullPath": repo, "iids": wanted_iids})
        project = data.get("project")
        if not isinstance(project, dict):
            raise TrackerError(f"GitLab GraphQL project {repo!r} not found")
        wi = project.get("workItems")
        if not isinstance(wi, dict):
            return None
        gid_by_iid: dict[int, str] = {}
        for node in wi.get("nodes") or ():
            if not isinstance(node, dict):
                continue
            n_iid, n_id = positive_int(node.get("iid")), node.get("id")
            if n_iid is not None and isinstance(n_id, str) and n_id:
                gid_by_iid[n_iid] = n_id
        for label, num in (("parent", parent_num), *(("child", c) for c in child_nums)):
            if num not in gid_by_iid:
                raise TrackerError(f"GitLab work item ID not found for {label} #{num}")
        return gid_by_iid

    def _link_work_item_children(
        self, parent_num: int, child_nums: list[int], gid_by_iid: dict[int, str]
    ) -> list[str] | None:
        parent_gid = gid_by_iid[parent_num]
        attached: list[str] = []
        for child_num in child_nums:
            res = self._graphql(
                _WORK_ITEM_SET_PARENT_MUTATION,
                {"input": {"id": gid_by_iid[child_num], "hierarchyWidget": {"parentId": parent_gid}}},
            )
            update = res.get("workItemUpdate")
            if not isinstance(update, dict):
                return None
            errs = update.get("errors")
            if isinstance(errs, list) and errs:
                raise TrackerError(f"GitLab workItemUpdate failed for #{child_num}: {'; '.join(map(str, errs))}")
            attached.append(f"#{child_num}")
        return attached

    def attach_subissues(self, parent: int | str, children: list[int | str]) -> dict[str, Any]:
        """Link child issues under parent via GraphQL Work Item hierarchyWidget or Follow-up of #N fallback."""
        parent_num = parse_number(parent, "parent issue number")
        child_nums = [parse_number(c, "child issue number") for c in children]
        if not self._use_work_items or self._work_items_supported is False:
            return self._attach_via_followup_note(parent_num, child_nums)
        if not child_nums:
            return {"parent": f"#{parent_num}", "attached": [], "method": "work_items"}

        repo = self._repo_slug()
        try:
            gid_by_iid = self._resolve_work_item_gids(repo, parent_num, child_nums)
            attached = (
                self._link_work_item_children(parent_num, child_nums, gid_by_iid)
                if gid_by_iid is not None
                else None
            )
        except ForgeError as err:
            self._hierarchy_cache = None
            if self._is_work_item_fallback(err):
                self._work_items_supported = False
                return self._attach_via_followup_note(parent_num, child_nums)
            raise TrackerError(str(err)) from None
        self._hierarchy_cache = None
        if attached is None:
            self._work_items_supported = False
            return self._attach_via_followup_note(parent_num, child_nums)

        self._work_items_supported = True
        return {"parent": f"#{parent_num}", "attached": attached, "method": "work_items"}

    def rate_limit(self) -> dict[str, Any]:
        """Read GitLab rate-limit headers from `GET /user`."""
        headers = self._auth_headers
        self._auth_headers = None
        if headers is None:
            try:
                headers, _data = self._api("GET", "/user")
            except ForgeError as err:
                raise TrackerError(str(err)) from None
        remaining = _parse_int_header(headers, "ratelimit-remaining")
        limit = _parse_int_header(headers, "ratelimit-limit")
        reset_epoch = _parse_int_header(headers, "ratelimit-reset")
        retry_after = _parse_int_header(headers, "retry-after")
        reset_at = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(reset_epoch)) if reset_epoch is not None else None
        return {
            "remaining": remaining,
            "limit": limit,
            "resetAt": reset_at,
            "resetEpoch": reset_epoch,
            "retryAfter": retry_after,
        }

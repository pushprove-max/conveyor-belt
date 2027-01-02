# SPDX-License-Identifier: Apache-2.0
"""Jira Cloud (REST v3 + ADF) and Server/Data Center (REST v2 + PAT) Tracker driver.

Supports project-scoped keys (`PROJ-123` and Server underscore keys like `DEV_OPS-12`),
validated JQL or saved numeric filter ID queue scoping, transition discovery on close/reopen
(`close_on_push: False`), anonymous project visibility probing, and space-in-label warnings.
"""
from __future__ import annotations

import base64
import json
import os
import time
import urllib.error
import urllib.parse
import urllib.request
from collections.abc import Mapping, Sequence
from typing import Any

from . import auth, cli
from .azdo import _NoRedirect
from .azdo_config import _load_owners, _parse_int_header
from .base import (
    TrackerBase,
    TrackerError,
    UnsupportedCapabilityError,
    capabilities_for,
)
from .jira_adf import adf_to_markdown, markdown_to_adf
from .jira_config import (
    _CANCELED_NAMES,
    _DONE_NAMES,
    _ISSUE_KEY_RE,
    _OPEN_NAMES,
    _SEARCH_FIELDS,
    DEFAULT_ISSUE_TYPE,
    DEFAULT_TIMEOUT,
    PAGE_SIZE,
    _actor_ids,
    _actor_obj,
    _collect_pack_labels,
    _parse_jira_error,
    _status_category_key,
    _validate_labels_no_spaces,
    build_jql,
    parse_issue_ref,
    parse_jira_endpoint,
    validate_project_key,
    validate_queue_filter,
)
from .linear_config import (
    ALLOWED_CLOSE_REASONS,
    ALLOWED_ISSUE_STATES,
    forge_pairing_check,
    merge_depends_on_body,
    resolve_state_map,
    validate_forge_mode,
    validate_opt_text,
)

__all__ = [
    "JiraTracker",
    "build_jql",
    "parse_issue_ref",
    "parse_jira_endpoint",
    "resolve_state_map",
    "validate_forge_mode",
    "validate_project_key",
    "validate_queue_filter",
]


class JiraTracker(TrackerBase):
    """Jira Cloud (v3 + ADF) and Server/Data Center (v2 + PAT) TrackerBase implementation."""

    def __init__(
        self,
        *,
        host: str | None = None,
        project: str | None = None,
        queue_filter: str | None = None,
        remote: str = "origin",
        state_map: Mapping[str, Any] | None = None,
        forge_mode: str | None = None,
        auth_ref: str | None = None,
        issue_type: str = DEFAULT_ISSUE_TYPE,
        owners: Sequence[str] | None = None,
        repo_root: str | None = None,
        env: Mapping[str, str] | None = None,
        timeout: float = DEFAULT_TIMEOUT,
    ) -> None:
        self._env: dict[str, str] = dict(os.environ if env is None else env)
        self.host, self.base_url, self._is_cloud_host = parse_jira_endpoint(host)
        self.project = validate_project_key(project)
        self.queue_filter_kind, self.queue_filter = validate_queue_filter(queue_filter)
        self._remote = remote or "origin"
        self.state_map = resolve_state_map(state_map)
        self._canceled_names: frozenset[str] = _CANCELED_NAMES | (
            {self.state_map["canceled"].lower()} if "canceled" in self.state_map else frozenset()
        )
        self._closed_names: frozenset[str] = _DONE_NAMES | self._canceled_names | (
            {self.state_map["done"].lower()} if "done" in self.state_map else frozenset()
        )
        self.forge_mode = validate_forge_mode(forge_mode)
        self.auth_ref = validate_opt_text(auth_ref, "tracker.authRef")
        self.issue_type = validate_opt_text(issue_type, "issueType") or DEFAULT_ISSUE_TYPE
        self.repo_root = repo_root
        self.timeout = timeout
        self._owners = _load_owners(owners, self._env)
        self._opener = urllib.request.build_opener(_NoRedirect)
        self._last_rate_limit: dict[str, Any] | None = None

    def _auth_host_mismatch(
        self,
        raw_host: str | None,
        *,
        auth_ref: str | None = None,
        source: str = "credential",
    ) -> dict[str, Any] | None:
        meta = {"authRef": auth_ref} if auth_ref is not None else {}
        if not raw_host:
            ref_hint = auth_ref or "<ref>"
            return {
                "ok": False, "host": self.host, **meta,
                "detail": (
                    f"{source} has no host scope; save an authRef with --host {self.base_url} via "
                    f"'conveyor.sh tracker auth set {ref_hint} --type jira --method <env|token> --host {self.base_url}'"
                ),
            }
        try:
            allowed_display, allowed_base, _c = parse_jira_endpoint(raw_host)
        except (ValueError, TypeError) as err:
            return {"ok": False, "host": self.host, **meta, "detail": f"invalid host on {source}: {err}"}
        if allowed_base == self.base_url:
            return None
        return {
            "ok": False, "host": self.host, **meta,
            "detail": f"{source} is scoped to {allowed_display!r} ({allowed_base}), not {self.host!r} ({self.base_url})",
        }

    def _build_auth_header(self, token: str, user: str | None, meta: dict[str, Any]) -> tuple[str | None, bool, dict[str, Any]]:
        if auth._has_ctrl(token):
            return None, self._is_cloud_host, {**meta, "ok": False, "detail": "Jira token contains control characters"}
        is_cloud = self._is_cloud_host or bool(user)
        if is_cloud:
            if not user:
                return None, True, {
                    **meta, "ok": False,
                    "detail": "Jira Cloud requires an email/user with the API token; configure authRef --user <email> or set JIRA_EMAIL",
                }
            if ":" in user or auth._has_ctrl(user) or any(c.isspace() for c in user):
                return None, True, {**meta, "ok": False, "detail": "invalid Jira user email"}
            encoded = base64.b64encode(f"{user}:{token}".encode()).decode("ascii")
            return f"Basic {encoded}", True, {**meta, "ok": True}
        return f"Bearer {token}", False, {**meta, "ok": True}

    def _resolve_auth(self) -> tuple[str | None, bool, dict[str, Any]]:
        if self.auth_ref is not None:
            try:
                entry = auth.get_ref(self.auth_ref, path=auth.auth_path(self._env))
            except auth.AuthError as err:
                return None, self._is_cloud_host, {"ok": False, "authRef": self.auth_ref, "host": self.host, "detail": str(err)}
            if entry["type"] != "jira":
                return None, self._is_cloud_host, {
                    "ok": False, "authRef": self.auth_ref, "host": self.host,
                    "detail": f"authRef {self.auth_ref!r} is for type {entry['type']!r}, expected 'jira'",
                }
            method = entry["method"]
            mismatch = self._auth_host_mismatch(entry.get("host"), auth_ref=self.auth_ref, source=f"authRef {self.auth_ref!r}")
            if mismatch is not None:
                return None, self._is_cloud_host, {"method": method, **mismatch}
            user = entry.get("user")
            if method == "token":
                tok = entry["token"]
                meta = {"method": "token", "authRef": self.auth_ref, "host": self.host, "detail": f"token configured ({auth.mask_token(tok)})"}
                return self._build_auth_header(tok, user, meta)
            if method == "env":
                env_var = entry["envVar"]
                tok = self._env.get(env_var, "")
                if not tok:
                    return None, self._is_cloud_host or bool(user), {
                        "ok": False, "method": "env", "authRef": self.auth_ref, "host": self.host,
                        "detail": f"env var {env_var} is not set",
                    }
                meta = {"method": "env", "authRef": self.auth_ref, "host": self.host, "detail": f"env var {env_var} is set"}
                return self._build_auth_header(tok, user, meta)
            return None, self._is_cloud_host, {
                "ok": False, "method": "cli", "authRef": self.auth_ref, "host": self.host,
                "detail": "Jira has no default CLI; configure authRef with --method token or --method env",
            }
        env_var = "JIRA_API_TOKEN" if self._env.get("JIRA_API_TOKEN") else ("JIRA_PAT" if self._env.get("JIRA_PAT") else "")
        if env_var:
            mismatch = self._auth_host_mismatch(self._env.get(auth.TOKEN_HOST_ENV), source=env_var)
            if mismatch is not None:
                return None, self._is_cloud_host, {"method": "env", **mismatch}
            tok = self._env[env_var]
            user = self._env.get("JIRA_EMAIL") or None
            meta = {"method": "env", "host": self.host, "detail": f"env var {env_var} is set"}
            return self._build_auth_header(tok, user, meta)
        return None, self._is_cloud_host, {
            "ok": False, "method": "env", "host": self.host,
            "detail": "no Jira credentials configured; set JIRA_API_TOKEN/JIRA_PAT or configure tracker.authRef",
        }

    def _api_prefix(self, is_cloud: bool) -> str:
        return "/rest/api/3" if is_cloud else "/rest/api/2"

    def _record_rate_limit(self, headers: Mapping[str, str] | None) -> None:
        if not headers:
            return
        remaining = _parse_int_header(headers, "x-ratelimit-remaining")
        limit = _parse_int_header(headers, "x-ratelimit-limit")
        raw_reset = _parse_int_header(headers, "x-ratelimit-reset")
        retry_after = _parse_int_header(headers, "retry-after")
        if all(v is None for v in (remaining, limit, raw_reset, retry_after)):
            return
        reset_at = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(raw_reset)) if raw_reset is not None else None
        self._last_rate_limit = {
            "remaining": remaining, "limit": limit, "resetAt": reset_at,
            "resetEpoch": raw_reset, "retryAfter": retry_after,
        }

    def _request(
        self,
        method: str,
        path: str,
        *,
        body: Mapping[str, Any] | None = None,
        is_cloud: bool | None = None,
        anonymous: bool = False,
    ) -> tuple[Any, int, dict[str, str]]:
        if anonymous:
            cloud = self._is_cloud_host if is_cloud is None else is_cloud
            headers = {"Accept": "application/json"}
        else:
            auth_header, resolved_cloud, status = self._resolve_auth()
            if auth_header is None:
                raise TrackerError(status.get("detail") or "Jira authentication failed")
            cloud = resolved_cloud if is_cloud is None else is_cloud
            headers = {"Accept": "application/json", "Authorization": auth_header}
        url = f"{self.base_url}{self._api_prefix(cloud)}{path}"
        data: bytes | None = None
        if body is not None:
            data = json.dumps(body).encode("utf-8")
            headers["Content-Type"] = "application/json"
        req = urllib.request.Request(url, data=data, headers=headers, method=method)
        try:
            with self._opener.open(req, timeout=self.timeout) as resp:
                resp_headers = dict(resp.headers.items()) if resp.headers is not None else {}
                if not anonymous:
                    self._record_rate_limit(resp_headers)
                raw = resp.read().decode("utf-8", errors="replace")
                status_code = getattr(resp, "status", 200)
        except urllib.error.HTTPError as err:
            try:
                err_headers = dict(err.headers.items()) if err.headers is not None else {}
                if not anonymous:
                    self._record_rate_limit(err_headers)
                payload = err.read().decode("utf-8", errors="replace")
            finally:
                err.close()
            if anonymous:
                return payload, err.code, err_headers
            detail = _parse_jira_error(payload, err.code, err.reason)
            raise TrackerError(f"Jira API {method} {path} failed: {detail}") from None
        except urllib.error.URLError as err:
            raise TrackerError(f"Jira API {method} {path} failed: {err.reason}") from None
        except TimeoutError:
            raise TrackerError(f"Jira API {method} {path} timed out") from None
        if not raw.strip():
            return None, status_code, resp_headers
        try:
            return json.loads(raw), status_code, resp_headers
        except ValueError:
            raise TrackerError(f"Jira API {method} {path} returned invalid JSON") from None

    def _verify_issue_project(self, key: object) -> tuple[str, int]:
        if not isinstance(key, str):
            raise TrackerError(f"Jira response missing issue key for project {self.project!r}")
        match = _ISSUE_KEY_RE.fullmatch(key.strip())
        if not match:
            raise TrackerError(f"Jira returned malformed issue key {key!r}")
        prefix, num_s = match.group(1), match.group(2)
        if prefix.upper() != self.project.upper():
            raise TrackerError(
                f"Jira returned issue key {key!r} outside configured project {self.project!r}"
            )
        return key.strip(), int(num_s)

    def _search_jql(
        self,
        jql: str,
        *,
        limit: int | None = None,
        fields: Sequence[str] = _SEARCH_FIELDS,
        expand_changelog: bool = True,
    ) -> tuple[list[dict[str, Any]], int | None]:
        _hdr, is_cloud, status = self._resolve_auth()
        if not status["ok"]:
            raise TrackerError(status.get("detail") or "Jira authentication failed")
        items: list[dict[str, Any]] = []
        total: int | None = None
        if is_cloud:
            next_token: str | None = None
            while True:
                page_size = PAGE_SIZE if limit is None else min(PAGE_SIZE, max(1, limit - len(items)))
                payload: dict[str, Any] = {"jql": jql, "maxResults": page_size, "fields": list(fields)}
                if expand_changelog:
                    payload["expand"] = "changelog"
                if next_token is not None:
                    payload["nextPageToken"] = next_token
                data, _code, _h = self._request("POST", "/search/jql", body=payload, is_cloud=True)
                if not isinstance(data, Mapping) or not isinstance(data.get("issues"), list):
                    raise TrackerError("Jira Cloud /search/jql response missing issues list")
                for row in data["issues"]:
                    if isinstance(row, Mapping):
                        self._verify_issue_project(row.get("key"))
                        items.append(dict(row))
                if limit is not None and len(items) >= limit:
                    return items[:limit], total
                if data.get("isLast") is True:
                    return items, total
                new_token = data.get("nextPageToken")
                if not new_token:
                    return items, total
                if not isinstance(new_token, str) or new_token == next_token:
                    raise TrackerError("Jira Cloud /search/jql nextPageToken did not advance")
                next_token = new_token
        else:
            start_at = 0
            while True:
                page_size = PAGE_SIZE if limit is None else min(PAGE_SIZE, max(1, limit - len(items)))
                payload = {
                    "jql": jql, "startAt": start_at, "maxResults": page_size, "fields": list(fields),
                }
                if expand_changelog:
                    payload["expand"] = ["changelog"]
                data, _code, _h = self._request("POST", "/search", body=payload, is_cloud=False)
                if not isinstance(data, Mapping) or not isinstance(data.get("issues"), list):
                    raise TrackerError("Jira Server /search response missing issues list")
                raw_total = data.get("total")
                if isinstance(raw_total, int) and not isinstance(raw_total, bool):
                    total = raw_total
                batch = [dict(row) for row in data["issues"] if isinstance(row, Mapping)]
                for row in batch:
                    self._verify_issue_project(row.get("key"))
                items.extend(batch)
                if limit is not None and len(items) >= limit:
                    return items[:limit], total
                if not batch:
                    return items, total
                start_at += len(batch)
                if total is not None and start_at >= total:
                    return items, total
                if total is None and len(batch) < page_size:
                    return items, total

    def _issue_key(self, number: int | str) -> str:
        num = parse_issue_ref(number, self.project)
        return f"{self.project}-{num}"

    def _body_payload(self, text: str, is_cloud: bool) -> Any:
        return markdown_to_adf(text) if is_cloud else text

    def stored_bodies(self, bodies: list[str]) -> list[str]:
        """Return each body as a read gives it back: Cloud keeps ADF, whose Markdown numbers a list again."""
        _hdr, is_cloud, _status = self._resolve_auth()
        return [adf_to_markdown(self._body_payload(body, is_cloud)) for body in bodies]

    def _fetch_comments(self, key: str) -> list[dict[str, Any]]:
        comments: list[dict[str, Any]] = []
        start_at = 0
        while True:
            data, _code, _h = self._request("GET", f"/issue/{urllib.parse.quote(key)}/comment?startAt={start_at}&maxResults={PAGE_SIZE}")
            if not isinstance(data, Mapping):
                raise TrackerError(f"Jira comments response for {key} was not an object")
            rows = data.get("comments")
            if not isinstance(rows, list):
                break
            for row in rows:
                if not isinstance(row, Mapping):
                    continue
                comments.append({
                    "id": row.get("id"),
                    "author": _actor_obj(row.get("author")),
                    "body": adf_to_markdown(row.get("body")),
                    "createdAt": row.get("created"),
                    "updatedAt": row.get("updated"),
                    "lastEditedAt": row.get("updated") if row.get("updated") and row.get("updated") != row.get("created") else None,
                })
            total = data.get("total")
            start_at += len(rows)
            if not rows or (isinstance(total, int) and start_at >= total) or (total is None and len(rows) < PAGE_SIZE):
                break
        return comments

    def _extract_links(self, raw_links: object) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
        blocked_by: list[dict[str, Any]] = []
        blocks: list[dict[str, Any]] = []
        if not isinstance(raw_links, list):
            return blocked_by, blocks
        for link in raw_links:
            if not isinstance(link, Mapping):
                continue
            ltype = link.get("type")
            if not isinstance(ltype, Mapping):
                continue
            name = str(ltype.get("name") or "").lower()
            inward_lbl = str(ltype.get("inward") or "").lower()
            outward_lbl = str(ltype.get("outward") or "").lower()
            if name != "blocks" and "block" not in inward_lbl and "block" not in outward_lbl:
                continue
            for field, target in (("inwardIssue", blocked_by), ("outwardIssue", blocks)):
                issue = link.get(field)
                if not isinstance(issue, Mapping):
                    continue
                ikey = issue.get("key")
                match = _ISSUE_KEY_RE.fullmatch(ikey) if isinstance(ikey, str) else None
                if not match:
                    continue
                prefix, num_s = match.group(1), match.group(2)
                st = (issue.get("fields") or {}).get("status") if isinstance(issue.get("fields"), Mapping) else None
                target.append({
                    "number": int(num_s),
                    "key": ikey,
                    "open": _status_category_key(st) != "done",
                    "sameTeam": prefix.upper() == self.project.upper(),
                })
        return blocked_by, blocks

    def _sorted_histories(self, raw: Mapping[str, Any]) -> list[Mapping[str, Any]]:
        cl = raw.get("changelog")
        histories = cl.get("histories") if isinstance(cl, Mapping) else None
        if not isinstance(histories, list):
            return []
        return sorted(
            (h for h in histories if isinstance(h, Mapping)),
            key=lambda h: (str(h.get("created") or ""), str(h.get("id") or "")),
        )

    def _is_reopened(self, raw: Mapping[str, Any]) -> bool:
        last: str | None = None
        for hist in self._sorted_histories(raw):
            for item in hist.get("items") or ():
                if not isinstance(item, Mapping) or item.get("field") != "status":
                    continue
                from_s = str(item.get("fromString") or "").strip().lower()
                to_s = str(item.get("toString") or "").strip().lower()
                if from_s in self._closed_names and to_s not in self._closed_names:
                    last = "reopened"
                elif to_s in self._closed_names and from_s not in self._closed_names:
                    last = "closed"
        return last == "reopened"

    def _author_association(self, actor: object) -> str:
        if self._owners and _actor_ids(actor) & {o.lower() for o in self._owners}:
            return "OWNER"
        return "COLLABORATOR" if actor is not None else "NONE"

    def _normalize_issue(self, raw: Mapping[str, Any], *, include_comments: bool = False) -> dict[str, Any]:
        key, num = self._verify_issue_project(raw.get("key"))
        raw_fields = raw.get("fields")
        fields: Mapping[str, Any] = raw_fields if isinstance(raw_fields, Mapping) else {}
        status_obj = fields.get("status")
        cat = _status_category_key(status_obj)
        raw_state = status_obj.get("name") if isinstance(status_obj, Mapping) and isinstance(status_obj.get("name"), str) else None
        if cat == "done":
            state = "CLOSED"
            state_reason: str | None = "NOT_PLANNED" if (raw_state or "").strip().lower() in self._canceled_names else "COMPLETED"
        else:
            state = "OPEN"
            state_reason = "REOPENED" if self._is_reopened(raw) else None
        labels = [{"name": lb} for lb in (fields.get("labels") or ()) if isinstance(lb, str) and lb]
        blocked_by, blocks = self._extract_links(fields.get("issuelinks"))
        base_body = adf_to_markdown(fields.get("description"))
        body = merge_depends_on_body(base_body, blocked_by)
        creator = fields.get("reporter") or fields.get("creator")
        out: dict[str, Any] = {
            "id": str(raw.get("id") or key),
            "number": num,
            "key": key,
            "url": f"{self.base_url}/browse/{key}",
            "provider": "jira",
            "host": self.host,
            "title": fields.get("summary") or "",
            "body": body,
            "labels": labels,
            "state": state,
            "rawState": raw_state,
            "stateReason": state_reason,
            "createdAt": fields.get("created"),
            "updatedAt": fields.get("updated"),
            "author": _actor_obj(creator),
            "authorAssociation": self._author_association(creator),
            "blockedBy": blocked_by,
            "blocks": blocks,
        }
        parent = fields.get("parent")
        if isinstance(parent, Mapping) and isinstance(parent.get("key"), str):
            pm = _ISSUE_KEY_RE.fullmatch(parent["key"])
            if pm and pm.group(1).upper() == self.project.upper():
                out["umbrella"] = int(pm.group(2))
        subtasks = fields.get("subtasks")
        if isinstance(subtasks, list) and subtasks:
            parts = []
            for st in subtasks:
                if not isinstance(st, Mapping) or not isinstance(st.get("key"), str):
                    continue
                sm = _ISSUE_KEY_RE.fullmatch(st["key"])
                if not sm:
                    continue
                raw_sfields = st.get("fields")
                sfields: Mapping[str, Any] = raw_sfields if isinstance(raw_sfields, Mapping) else {}
                parts.append({
                    "ref": st["key"],
                    "number": int(sm.group(2)),
                    "open": _status_category_key(sfields.get("status")) != "done",
                })
            if parts:
                out["parts"] = parts
        if include_comments:
            out["comments"] = self._fetch_comments(key)
        return out

    def _find_transition(self, transitions: Sequence[Mapping[str, Any]], kind: str) -> Mapping[str, Any]:
        available = [str(t.get("name") or t.get("id") or "") for t in transitions]
        override = self.state_map.get(kind) if kind in ("done", "canceled") else None
        if override is not None:
            wanted = override.lower()
            for tr in transitions:
                tname = str(tr.get("name") or "").strip().lower()
                to_name = str((tr.get("to") or {}).get("name") or "").strip().lower() if isinstance(tr.get("to"), Mapping) else ""
                if wanted in (tname, to_name):
                    return tr
            raise TrackerError(
                f"Jira transition {override!r} (stateMap.{kind}) not found; available transitions: {', '.join(available) or 'none'}"
            )
        if kind == "done":
            done_trs = [tr for tr in transitions if _status_category_key(tr.get("to")) == "done"]
            for tr in done_trs:
                to_name = str((tr.get("to") or {}).get("name") or "").strip().lower()
                if str(tr.get("name") or "").strip().lower() in _DONE_NAMES or to_name in _DONE_NAMES:
                    return tr
            if done_trs:
                return done_trs[0]
        elif kind == "canceled":
            for tr in transitions:
                to_name = str((tr.get("to") or {}).get("name") or "").strip().lower() if isinstance(tr.get("to"), Mapping) else ""
                if str(tr.get("name") or "").strip().lower() in _CANCELED_NAMES or to_name in _CANCELED_NAMES:
                    return tr
            done_trs = [tr for tr in transitions if _status_category_key(tr.get("to")) == "done"]
            if done_trs:
                return done_trs[0]
        else:
            open_trs = [tr for tr in transitions if _status_category_key(tr.get("to")) != "done"]
            for tr in open_trs:
                to_name = str((tr.get("to") or {}).get("name") or "").strip().lower() if isinstance(tr.get("to"), Mapping) else ""
                if str(tr.get("name") or "").strip().lower() in _OPEN_NAMES or to_name in _OPEN_NAMES:
                    return tr
            if open_trs:
                return open_trs[0]
        raise TrackerError(f"no {kind!r} Jira transition found; available transitions: {', '.join(available) or 'none'}")

    def _transition_issue(self, key: str, kind: str) -> str:
        quoted = urllib.parse.quote(key)
        data, _code, _h = self._request("GET", f"/issue/{quoted}/transitions?expand=transitions.fields")
        raw_trs = data.get("transitions") if isinstance(data, Mapping) else None
        if not isinstance(raw_trs, list):
            raise TrackerError(f"Jira transitions response for {key} missing transitions list")
        tr = self._find_transition([t for t in raw_trs if isinstance(t, Mapping)], kind)
        tid = tr.get("id")
        tname = str(tr.get("name") or tid or "")
        to_name = str((tr.get("to") or {}).get("name") or tname) if isinstance(tr.get("to"), Mapping) else tname
        if not tid:
            raise TrackerError(f"Jira transition {tname!r} on {key} has no id")
        try:
            self._request("POST", f"/issue/{quoted}/transitions", body={"transition": {"id": str(tid)}})
        except TrackerError as err:
            raise TrackerError(f"Jira transition {tname!r} on {key} failed: {err}") from None
        return to_name

    def _check_visibility(self, *, is_cloud: bool | None = None) -> tuple[str | None, dict[str, Any]]:
        try:
            data, code, _h = self._request(
                "GET", f"/project/{urllib.parse.quote(self.project)}", is_cloud=is_cloud, anonymous=True,
            )
        except TrackerError as err:
            return None, {"name": "visibility", "ok": False, "detail": f"anonymous probe failed: {err}"}
        if code == 200 and isinstance(data, Mapping) and str(data.get("key") or "").upper() == self.project.upper():
            return "public", {"name": "visibility", "ok": True, "detail": "public (anonymous project probe succeeded)"}
        if code in (401, 403, 404):
            return "private", {"name": "visibility", "ok": True, "detail": f"private (anonymous project probe refused: HTTP {code})"}
        return None, {"name": "visibility", "ok": False, "detail": f"could not determine project visibility (anonymous HTTP {code})"}

    def _check_pack_label_spaces(self) -> list[str] | None:
        pack = cli._read_pack_opt(self.repo_root)
        if pack is None:
            return None
        return sorted({lb for lb in _collect_pack_labels(pack) if any(ch.isspace() for ch in lb)})

    def capabilities(self) -> dict[str, bool]:
        """Return Jira capability flags (`close_on_push: False`, `forge: False`, `create_label: False`)."""
        return capabilities_for("jira")

    def auth_status(self) -> dict[str, Any]:
        """Verify Jira credentials against `/myself` without exposing raw secrets."""
        _hdr, is_cloud, local_status = self._resolve_auth()
        if not local_status["ok"]:
            return local_status
        try:
            data, _code, _h = self._request("GET", "/myself", is_cloud=is_cloud)
        except TrackerError as err:
            return {**local_status, "ok": False, "detail": str(err)}
        if not isinstance(data, Mapping):
            return {**local_status, "ok": False, "detail": "Jira /myself did not return a user object"}
        who = _actor_obj(data)
        login = who["login"] if who else "authenticated"
        mode = "Cloud v3" if is_cloud else "Server/DC v2"
        return {**local_status, "ok": True, "login": login, "detail": f"authenticated as {login} on {self.host} ({mode})"}

    def check_place(self) -> None:
        """Raise TrackerError unless the project answers, with one read."""
        proj, _code, _h = self._request("GET", f"/project/{urllib.parse.quote(self.project)}")
        if not isinstance(proj, Mapping):
            raise TrackerError(f"Jira project {self.project!r} returned unexpected payload")

    def reach_check(self) -> dict[str, Any]:
        """Verify auth, project access, queue match count, label spaces, anonymous visibility, and forge."""
        _hdr, is_cloud, _st = self._resolve_auth()
        auth_res = self.auth_status()
        checks: list[dict[str, Any]] = [{"name": "auth", **auth_res}]
        if not auth_res["ok"]:
            return {"ok": False, "type": "jira", "host": self.host, "project": self.project, "visibility": None, "checks": checks}
        try:
            self.check_place()
            jql = build_jql(self.project, state="open", queue_filter=self.queue_filter)
            rows, total = self._search_jql(jql, fields=["summary"], expand_changelog=False)
            count = total if total is not None else len(rows)
            checks.append({
                "name": "access", "ok": True, "project": self.project, "openCount": count,
                "detail": f"project {self.project}; {count} open issues match",
            })
        except TrackerError as err:
            checks.append({"name": "access", "ok": False, "detail": str(err)})

        try:
            bad_labels = self._check_pack_label_spaces()
        except TrackerError as err:
            checks.append({
                "name": "labels", "ok": False,
                "detail": f"could not read .conveyor/project.json to check Jira labels: {err}",
            })
        else:
            if bad_labels is None:
                why = "no repository root" if not self.repo_root else ".conveyor/project.json not found"
                checks.append({"name": "labels", "ok": True, "detail": f"no pack labels checked ({why})"})
            elif bad_labels:
                checks.append({
                    "name": "labels", "ok": True, "warning": True,
                    "detail": f"warning: pack label(s) contain spaces (disallowed by Jira): {', '.join(bad_labels)}",
                })
            else:
                checks.append({"name": "labels", "ok": True, "detail": "pack labels are valid for Jira (no spaces)"})

        vis, vis_check = self._check_visibility(is_cloud=is_cloud)
        checks.append(vis_check)
        checks.append(forge_pairing_check(self.forge_mode, self._remote, repo_root=self.repo_root))
        return {
            "ok": all(item["ok"] for item in checks),
            "type": "jira", "host": self.host, "project": self.project,
            "visibility": vis, "checks": checks,
        }

    def issue_url(self, number: int | str) -> str | None:
        """Return the Jira web URL for an issue in the configured project."""
        return f"{self.base_url}/browse/{self._issue_key(number)}"

    def list_issues(
        self,
        *,
        state: str | None = None,
        labels: list[str] | None = None,
        limit: int | None = None,
        use_queue_filter: bool = True,
    ) -> list[dict[str, Any]]:
        """List project-scoped Jira issues; queue filter applies only when state='open' and use_queue_filter=True."""
        eff_state = "open" if state is None else state
        if eff_state not in ALLOWED_ISSUE_STATES:
            raise ValueError(f"invalid issue state {eff_state!r} (expected one of {', '.join(sorted(ALLOWED_ISSUE_STATES))})")
        if limit is not None and (isinstance(limit, bool) or not isinstance(limit, int) or limit <= 0):
            raise ValueError(f"invalid limit {limit!r}: expected a positive integer")
        jql = build_jql(
            self.project, state=eff_state, queue_filter=self.queue_filter,
            labels=labels, use_queue_filter=use_queue_filter,
        )
        rows, _total = self._search_jql(jql, limit=limit)
        return [self._normalize_issue(row) for row in rows]

    def get_issue(self, number: int | str) -> dict[str, Any]:
        """Fetch one Jira issue by integer, `#N`, or `PROJ-N` key (independent of queue filter)."""
        return self._read_issue(self._issue_key(number), include_comments=True)

    def _read_issue(self, key: str, *, include_comments: bool = False) -> dict[str, Any]:
        data, _code, _h = self._request("GET", f"/issue/{urllib.parse.quote(key)}?expand=changelog")
        if not isinstance(data, Mapping):
            raise TrackerError(f"Jira issue {key} returned unexpected payload")
        return self._normalize_issue(data, include_comments=include_comments)

    def create_issue(self, title: str, body: str = "", *, labels: list[str] | None = None) -> dict[str, Any]:
        """Create a Jira issue in the configured project using ADF on Cloud or text on Server/DC."""
        if not isinstance(title, str) or not title:
            raise ValueError("issue title must be a non-empty string")
        _validate_labels_no_spaces(labels)
        _hdr, is_cloud, status = self._resolve_auth()
        if not status["ok"]:
            raise TrackerError(status.get("detail") or "Jira authentication failed")
        fields: dict[str, Any] = {
            "project": {"key": self.project},
            "summary": title,
            "description": self._body_payload(body, is_cloud),
            "issuetype": {"name": self.issue_type},
        }
        if labels:
            fields["labels"] = list(labels)
        data, _code, _h = self._request("POST", "/issue", body={"fields": fields}, is_cloud=is_cloud)
        if not isinstance(data, Mapping) or not data.get("key"):
            raise TrackerError("Jira issue create response missing key")
        key, _num = self._verify_issue_project(data["key"])
        return self._read_issue(key)

    def edit_issue(
        self,
        number: int | str,
        *,
        title: str | None = None,
        body: str | None = None,
        labels: list[str] | None = None,
    ) -> dict[str, Any]:
        """Edit an existing Jira issue's summary, description, or labels."""
        key = self._issue_key(number)
        _validate_labels_no_spaces(labels)
        _hdr, is_cloud, status = self._resolve_auth()
        if not status["ok"]:
            raise TrackerError(status.get("detail") or "Jira authentication failed")
        fields: dict[str, Any] = {}
        if title is not None:
            fields["summary"] = title
        if body is not None:
            fields["description"] = self._body_payload(body, is_cloud)
        if labels is not None:
            fields["labels"] = list(labels)
        if not fields:
            raise ValueError("edit_issue requires at least one field to update")
        self._request("PUT", f"/issue/{urllib.parse.quote(key)}", body={"fields": fields}, is_cloud=is_cloud)
        return self._read_issue(key)

    def remove_label(self, number: int | str, label: str) -> None:
        """Take one label off a Jira issue, with one write and no read."""
        key = self._issue_key(number)
        self._request("PUT", f"/issue/{urllib.parse.quote(key)}", body={"update": {"labels": [{"remove": label}]}})

    def comment_issue(self, number: int | str, body: str) -> dict[str, Any]:
        """Post a comment (ADF on Cloud, plain/wiki text on Server/DC) on a Jira issue."""
        if not isinstance(body, str):
            raise TypeError("comment body must be a string")
        key = self._issue_key(number)
        num = parse_issue_ref(key, self.project)
        _hdr, is_cloud, status = self._resolve_auth()
        if not status["ok"]:
            raise TrackerError(status.get("detail") or "Jira authentication failed")
        data, _code, _h = self._request(
            "POST", f"/issue/{urllib.parse.quote(key)}/comment",
            body={"body": self._body_payload(body, is_cloud)}, is_cloud=is_cloud,
        )
        row = data if isinstance(data, Mapping) else {}
        return {
            "key": key, "number": num, "id": row.get("id"),
            "body": adf_to_markdown(row.get("body")) if "body" in row else body,
            "createdAt": row.get("created"), "url": f"{self.base_url}/browse/{key}",
        }

    def close_issue(self, number: int | str, *, reason: str | None = None, comment: str | None = None) -> dict[str, Any]:
        """Close a Jira issue via discovered transition ID and post an optional comment."""
        norm_reason = "completed"
        if reason is not None:
            low = reason.strip().lower()
            if low not in ALLOWED_CLOSE_REASONS:
                raise ValueError(f"invalid close reason {reason!r} (expected one of {', '.join(sorted(ALLOWED_CLOSE_REASONS))})")
            norm_reason = "not_planned" if low in ("not planned", "not_planned") else "completed"
        key = self._issue_key(number)
        num = parse_issue_ref(key, self.project)
        raw_state = self._transition_issue(key, "canceled" if norm_reason == "not_planned" else "done")
        if comment is not None:
            self.comment_issue(key, comment)
        return {"key": key, "number": num, "state": "CLOSED", "rawState": raw_state, "stateReason": norm_reason}

    def reopen_issue(self, number: int | str, *, comment: str | None = None) -> dict[str, Any]:
        """Reopen a closed Jira issue via discovered open transition ID."""
        key = self._issue_key(number)
        num = parse_issue_ref(key, self.project)
        raw_state = self._transition_issue(key, "open")
        if comment is not None:
            self.comment_issue(key, comment)
        return {"key": key, "number": num, "state": "OPEN", "rawState": raw_state, "stateReason": "REOPENED"}

    def list_labels(self) -> list[dict[str, Any]]:
        """List labels reported by Jira `/label`."""
        labels: list[dict[str, Any]] = []
        start_at = 0
        while True:
            data, _code, _h = self._request("GET", f"/label?startAt={start_at}&maxResults={PAGE_SIZE}")
            if not isinstance(data, Mapping):
                raise TrackerError("Jira /label response was not an object")
            vals = data.get("values")
            if not isinstance(vals, list):
                break
            labels.extend({"name": v} for v in vals if isinstance(v, str) and v)
            if data.get("isLast") is True or not vals:
                break
            start_at += len(vals)
        return labels

    def create_label(self, name: str, *, color: str | None = None, description: str | None = None) -> dict[str, Any]:
        """Jira creates labels implicitly on issues; standalone creation is unsupported."""
        raise UnsupportedCapabilityError("Jira creates labels on issues and does not support create_label")

    def label_events(self, number: int | str) -> list[dict[str, Any]]:
        """Return label add/remove events derived from Jira issue changelog."""
        key = self._issue_key(number)
        data, _code, _h = self._request("GET", f"/issue/{urllib.parse.quote(key)}?expand=changelog&fields=summary")
        if not isinstance(data, Mapping):
            raise TrackerError(f"Jira issue {key} returned unexpected payload")
        events: list[dict[str, Any]] = []
        for hist in self._sorted_histories(data):
            created_at = hist.get("created")
            actor = _actor_obj(hist.get("author"))
            for item in hist.get("items") or ():
                if not isinstance(item, Mapping) or item.get("field") != "labels":
                    continue
                old_set = set(str(item.get("fromString") or "").split())
                new_set = set(str(item.get("toString") or "").split())
                for name in sorted(new_set - old_set):
                    events.append({"__typename": "LabeledEvent", "event": "labeled", "action": "add", "createdAt": created_at, "actor": actor, "label": {"name": name}})
                for name in sorted(old_set - new_set):
                    events.append({"__typename": "UnlabeledEvent", "event": "unlabeled", "action": "remove", "createdAt": created_at, "actor": actor, "label": {"name": name}})
        return events

    def search_issues(self, query: str, *, limit: int | None = None) -> list[dict[str, Any]]:
        """Search project issues across all states (independent of queue filter)."""
        if not isinstance(query, str) or not query.strip():
            raise ValueError("search query must be a non-empty string")
        if limit is not None and (isinstance(limit, bool) or not isinstance(limit, int) or limit <= 0):
            raise ValueError(f"invalid limit {limit!r}: expected a positive integer")
        jql = build_jql(self.project, state="all", query=query.strip(), use_queue_filter=False)
        rows, _total = self._search_jql(jql, limit=limit)
        return [self._normalize_issue(row) for row in rows]

    def attach_subissues(self, parent: int | str, children: list[int | str]) -> dict[str, Any]:
        """Link child issues under `parent` by setting `fields.parent`."""
        parent_key = self._issue_key(parent)
        attached: list[str] = []
        for child in children:
            child_key = self._issue_key(child)
            self._request("PUT", f"/issue/{urllib.parse.quote(child_key)}", body={"fields": {"parent": {"key": parent_key}}})
            attached.append(child_key)
        return {"parent": parent_key, "attached": attached}

    def rate_limit(self) -> dict[str, Any]:
        """Return latest Jira rate-limit headers (probing `/myself` if none recorded yet)."""
        if self._last_rate_limit is None:
            self._request("GET", "/myself")
        return dict(self._last_rate_limit or {"remaining": None, "limit": None, "resetAt": None, "resetEpoch": None, "retryAfter": None})

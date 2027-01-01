# SPDX-License-Identifier: Apache-2.0
"""Azure DevOps Boards Tracker driver backed by stdlib HTTPS and REST API 7.1.

Supports both cloud (`https://dev.azure.com/{org}/{project}`) and on-prem Azure DevOps Server
base URLs (including virtual directory prefixes). Authenticates via `tracker-auth.json` (`authRef`)
bound to the matching host, or on `dev.azure.com` via `AZDO_PAT` (Basic auth) or
`az account get-access-token` Entra bearer token reuse.
"""
from __future__ import annotations

import base64
import json
import os
import subprocess
import urllib.error
import urllib.parse
import urllib.request
from collections.abc import Mapping, Sequence
from typing import Any

from ..forge.github import normalize_visibility, parse_number
from . import auth
from .azdo_config import (
    API_VERSION,
    COMMENTS_API_VERSION,
    DEFAULT_AZDO_HOST,
    DEFAULT_STATE_MAP,
    DEFAULT_WORK_ITEM_TYPE,
    STATE_MAP_PRESETS,
    TAGS_API_VERSION,
    StateMap,
    _actor_identifiers,
    _actor_login,
    _has_ctrl,
    _iteration_leaf,
    _load_owners,
    _parse_int_header,
    _parse_str_header,
    _parse_work_item_id,
    _validate_segment,
    _wiql_escape,
    detect_azdo_coords,
    parse_base_url,
    parse_tags,
    parse_updates,
    resolve_state_map,
    validate_markdown_fields,
)
from .azdo_html import (
    _description_format,
    _norm_newlines,
    _normalize_description,
    html_to_markdown,
)
from .base import (
    TrackerBase,
    TrackerError,
    UnsupportedCapabilityError,
    capabilities_for,
)

__all__ = [
    "API_VERSION",
    "AZDO_RESOURCE_ID",
    "BATCH_SIZE",
    "COMMENTS_API_VERSION",
    "DEFAULT_STATE_MAP",
    "DEFAULT_WORK_ITEM_TYPE",
    "STATE_MAP_PRESETS",
    "TAGS_API_VERSION",
    "AzdoTracker",
    "StateMap",
    "detect_azdo_coords",
    "html_to_markdown",
    "parse_base_url",
    "parse_tags",
    "parse_updates",
    "resolve_state_map",
    "validate_markdown_fields",
]

DEFAULT_TIMEOUT = 30
BATCH_SIZE = 200
AZDO_RESOURCE_ID = "499b84ac-1321-427f-aa17-267ca6975798"
_DEFAULT_BASE_URL = f"https://{DEFAULT_AZDO_HOST}"

_ALLOWED_ISSUE_STATES = frozenset({"open", "closed", "all"})
_ALLOWED_CLOSE_REASONS = frozenset({"completed", "not planned"})
_HIERARCHY_FORWARD = "System.LinkTypes.Hierarchy-Forward"
_HIERARCHY_REVERSE = "System.LinkTypes.Hierarchy-Reverse"


class _AzdoHTTPError(TrackerError):
    """TrackerError carrying an HTTP status code from the Azure DevOps API."""

    def __init__(self, message: str, *, status: int) -> None:
        super().__init__(message)
        self.status = status


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    """Refuse HTTP redirects so Authorization headers cannot leak across origins or downgrade to HTTP."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise urllib.error.HTTPError(
            req.full_url,
            code,
            f"refusing HTTP redirect ({code})",
            headers,
            fp,
        )


def _basic_auth_header(pat: str) -> str:
    encoded = base64.b64encode(f":{pat}".encode()).decode("ascii")
    return f"Basic {encoded}"


def _extract_hierarchy(relations: object) -> tuple[int | None, list[int]]:
    parent_id: int | None = None
    child_ids: list[int] = []
    if not isinstance(relations, list):
        return parent_id, child_ids
    for rel in relations:
        if not isinstance(rel, Mapping):
            continue
        rel_id = _parse_work_item_id(rel.get("url"))
        if rel_id is None:
            continue
        rel_type = rel.get("rel")
        if rel_type == _HIERARCHY_REVERSE and parent_id is None:
            parent_id = rel_id
        elif rel_type == _HIERARCHY_FORWARD and rel_id not in child_ids:
            child_ids.append(rel_id)
    return parent_id, child_ids


def _state_reason(raw_state: str | None, state_map: StateMap) -> tuple[str, str | None]:
    if state_map.is_open(raw_state):
        return "OPEN", None
    if isinstance(raw_state, str):
        low = raw_state.strip().lower()
        if low == state_map.not_planned_state.lower() and low != state_map.closed_state.lower():
            return "CLOSED", "NOT_PLANNED"
    return "CLOSED", "COMPLETED"


class AzdoTracker(TrackerBase):
    """Azure DevOps Boards implementation of TrackerBase over REST API 7.1."""

    def __init__(
        self,
        *,
        host: str | None = None,
        org: str | None = None,
        project: str | None = None,
        repo: str | None = None,
        remote: str = "origin",
        repo_root: str | None = None,
        work_item_type: str | None = None,
        area_path: str | None = None,
        state_map: Mapping[str, Any] | None = None,
        markdown_fields: Sequence[str] | None = None,
        auth_ref: str | None = None,
        owners: Sequence[str] | None = None,
        env: Mapping[str, str] | None = None,
        timeout: float = DEFAULT_TIMEOUT,
    ) -> None:
        self._env: dict[str, str] = dict(os.environ if env is None else env)
        self._remote = remote or "origin"
        self.repo_root = repo_root
        self.timeout = timeout

        detected = detect_azdo_coords(remote=self._remote, repo_root=repo_root) if (not org or not project) else None
        raw_host = host or (detected.get("host") if detected else None)
        self.host, self.base_url = parse_base_url(raw_host)

        raw_org = org or (detected.get("org") if detected else None)
        raw_project = project or (detected.get("project") if detected else None)
        self.org = _validate_segment(raw_org, "org") if raw_org is not None else ""
        self.project = _validate_segment(raw_project, "project") if raw_project is not None else ""
        self.repo = repo or (detected.get("repo") if detected else None)

        if work_item_type is not None and (not isinstance(work_item_type, str) or not work_item_type.strip()):
            raise ValueError(f"invalid tracker.workItemType {work_item_type!r}: expected a non-empty string")
        self.work_item_type = work_item_type.strip() if isinstance(work_item_type, str) else DEFAULT_WORK_ITEM_TYPE
        if area_path is not None and (not isinstance(area_path, str) or _has_ctrl(area_path)):
            raise ValueError(f"invalid tracker.areaPath {area_path!r}: expected a string without control chars")
        self.area_path = area_path.strip() if isinstance(area_path, str) and area_path.strip() else None

        self.state_map = resolve_state_map(state_map)
        self.markdown_fields = validate_markdown_fields(markdown_fields)
        if auth_ref is not None and (not isinstance(auth_ref, str) or not auth_ref.strip()):
            raise ValueError("invalid tracker.authRef: expected a non-empty string")
        self.auth_ref = auth_ref.strip() if isinstance(auth_ref, str) else None
        self._owners = _load_owners(owners, self._env)

        self._opener = urllib.request.build_opener(_NoRedirect)
        self._az_token: str | None = None
        self._team_members: frozenset[str] | None = None
        self._last_rate_limit: dict[str, Any] | None = None

    def _require_coords(self) -> tuple[str, str]:
        if not self.org or not self.project:
            raise TrackerError(
                "Azure DevOps org and project are required; set tracker.org and tracker.project in .conveyor/project.json"
            )
        return self.org, self.project

    def _org_base_url(self) -> str:
        org, _project = self._require_coords()
        return f"{self.base_url}/{urllib.parse.quote(org, safe='')}"

    def _project_base_url(self) -> str:
        _org, project = self._require_coords()
        return f"{self._org_base_url()}/{urllib.parse.quote(project, safe='')}"

    def _az_access_token(self) -> str:
        if self._az_token:
            return self._az_token
        try:
            proc = subprocess.run(
                ["az", "account", "get-access-token", "--resource", AZDO_RESOURCE_ID, "--output", "json"],
                env=self._env,
                stdin=subprocess.DEVNULL,
                capture_output=True,
                text=True,
                timeout=self.timeout,
                check=False,
            )
        except OSError as err:
            raise TrackerError(f"az CLI unavailable ({err}); install Azure CLI, set AZDO_PAT, or configure tracker.authRef") from None
        except subprocess.TimeoutExpired:
            raise TrackerError("az account get-access-token timed out") from None
        if proc.returncode != 0:
            raise TrackerError(f"az account get-access-token failed (exit {proc.returncode}); run 'az login' or set AZDO_PAT")
        try:
            data = json.loads(proc.stdout)
        except ValueError:
            raise TrackerError("az account get-access-token returned invalid JSON") from None
        token = data.get("accessToken") if isinstance(data, dict) else None
        if not isinstance(token, str) or not token.strip() or _has_ctrl(token):
            raise TrackerError("az account get-access-token returned no valid accessToken")
        self._az_token = token.strip()
        return self._az_token

    def _resolve_cli_auth(self, auth_ref: str | None = None) -> tuple[str | None, dict[str, Any]]:
        meta = {"authRef": auth_ref} if auth_ref is not None else {}
        try:
            token = self._az_access_token()
        except TrackerError as err:
            return None, {"ok": False, "method": "cli", "host": self.host, **meta, "detail": str(err)}
        return f"Bearer {token}", {
            "ok": True,
            "method": "cli",
            "host": self.host,
            **meta,
            "detail": "Entra bearer token acquired via az CLI",
        }

    def _auth_host_mismatch(
        self,
        raw_host: str | None,
        *,
        auth_ref: str | None = None,
        source: str = "credential",
    ) -> dict[str, Any] | None:
        meta = {"authRef": auth_ref} if auth_ref is not None else {}
        if raw_host is None or raw_host == "":
            allowed_display, allowed_base = DEFAULT_AZDO_HOST, _DEFAULT_BASE_URL
        else:
            try:
                allowed_display, allowed_base = parse_base_url(raw_host)
            except (ValueError, TypeError) as err:
                return {"ok": False, "host": self.host, **meta, "detail": f"invalid host on {source}: {err}"}
        if allowed_base == self.base_url:
            return None
        ref_hint = auth_ref or "<ref>"
        return {
            "ok": False,
            "host": self.host,
            **meta,
            "detail": (
                f"{source} is scoped to {allowed_display!r} ({allowed_base}), not {self.host!r} ({self.base_url}); "
                f"save an authRef with --host {self.base_url} via "
                f"'conveyor.sh tracker auth set {ref_hint} --type azure-devops --method <cli|env|token> --host {self.base_url}'"
            ),
        }

    def _resolve_auth_ref(self, ref: str) -> tuple[str | None, dict[str, Any]]:
        try:
            entry = auth.get_ref(ref, path=auth.auth_path(self._env))
        except auth.AuthError as err:
            return None, {"ok": False, "authRef": ref, "host": self.host, "detail": str(err)}
        if entry["type"] != "azure-devops":
            return None, {
                "ok": False,
                "authRef": ref,
                "host": self.host,
                "detail": f"authRef {ref!r} is for type {entry['type']!r}, expected 'azure-devops'",
            }
        method = entry["method"]
        mismatch = self._auth_host_mismatch(entry.get("host"), auth_ref=ref, source=f"authRef {ref!r}")
        if mismatch is not None:
            return None, {"method": method, **mismatch}
        if method == "token":
            tok = entry["token"]
            return _basic_auth_header(tok), {
                "ok": True,
                "method": "token",
                "authRef": ref,
                "host": self.host,
                "detail": f"token configured ({auth.mask_token(tok)})",
            }
        if method == "env":
            env_var = entry["envVar"]
            val = self._env.get(env_var, "")
            if not val or _has_ctrl(val):
                return None, {"ok": False, "method": "env", "authRef": ref, "host": self.host, "detail": f"env var {env_var} is not set"}
            return _basic_auth_header(val), {"ok": True, "method": "env", "authRef": ref, "host": self.host, "detail": f"env var {env_var} is set"}
        return self._resolve_cli_auth(ref)

    def _resolve_auth(self) -> tuple[str | None, dict[str, Any]]:
        if self.auth_ref is not None:
            return self._resolve_auth_ref(self.auth_ref)
        pat = self._env.get("AZDO_PAT", "")
        if pat:
            mismatch = self._auth_host_mismatch(self._env.get(auth.TOKEN_HOST_ENV), source="AZDO_PAT")
            if mismatch is not None:
                return None, {"method": "env", **mismatch}
            if _has_ctrl(pat):
                return None, {"ok": False, "method": "env", "host": self.host, "detail": "AZDO_PAT contains control characters"}
            return _basic_auth_header(pat), {"ok": True, "method": "env", "host": self.host, "detail": "env var AZDO_PAT is set"}
        mismatch = self._auth_host_mismatch(None, source="az CLI Entra token")
        if mismatch is not None:
            return None, {"method": "cli", **mismatch}
        return self._resolve_cli_auth()

    def _record_rate_limit(self, headers: Mapping[str, str] | None) -> None:
        if not headers:
            return
        remaining = _parse_int_header(headers, "x-ratelimit-remaining")
        limit = _parse_int_header(headers, "x-ratelimit-limit")
        reset_epoch = _parse_int_header(headers, "x-ratelimit-reset")
        retry_after = _parse_int_header(headers, "retry-after")
        reset_at = _parse_str_header(headers, "x-ratelimit-reset-at")
        if any(v is not None for v in (remaining, limit, reset_epoch, retry_after, reset_at)):
            self._last_rate_limit = {
                "remaining": remaining,
                "limit": limit,
                "resetAt": reset_at,
                "resetEpoch": reset_epoch,
                "retryAfter": retry_after,
            }

    def _request_json(
        self,
        method: str,
        url: str,
        *,
        body: Any | None = None,
        content_type: str = "application/json",
    ) -> Any:
        auth_header, status = self._resolve_auth()
        if auth_header is None:
            raise TrackerError(status.get("detail") or "Azure DevOps authentication failed")
        headers = {"Accept": "application/json", "Authorization": auth_header}
        data: bytes | None = None
        if body is not None:
            data = json.dumps(body).encode()
            headers["Content-Type"] = content_type
        req = urllib.request.Request(url, data=data, headers=headers, method=method)
        try:
            with self._opener.open(req, timeout=self.timeout) as resp:
                self._record_rate_limit(resp.headers)
                raw = resp.read().decode("utf-8", errors="replace")
        except urllib.error.HTTPError as err:
            try:
                self._record_rate_limit(dict(err.headers.items()) if err.headers is not None else None)
                detail = self._format_http_error(err)
            finally:
                err.close()
            raise _AzdoHTTPError(f"Azure DevOps API {method} failed: {detail}", status=int(err.code)) from None
        except urllib.error.URLError as err:
            raise TrackerError(f"Azure DevOps API request failed: {err.reason}") from None
        except TimeoutError:
            raise TrackerError("Azure DevOps API request timed out") from None
        if not raw.strip():
            return {}
        try:
            return json.loads(raw)
        except ValueError:
            raise TrackerError("Azure DevOps API returned invalid JSON") from None

    @staticmethod
    def _format_http_error(err: urllib.error.HTTPError) -> str:
        msg = f"HTTP {err.code}"
        try:
            payload = err.read().decode("utf-8", errors="replace")
        except OSError:
            payload = ""
        if payload:
            try:
                parsed = json.loads(payload)
            except ValueError:
                parsed = None
            if isinstance(parsed, dict) and isinstance(parsed.get("message"), str) and parsed["message"].strip():
                msg = f"HTTP {err.code}: {parsed['message'].strip()}"
            elif err.reason:
                msg = f"HTTP {err.code}: {err.reason}"
        elif err.reason:
            msg = f"HTTP {err.code}: {err.reason}"
        return msg[:300]

    def capabilities(self) -> dict[str, bool]:
        """Return Azure DevOps capability flags keyed by CAPABILITY_KEYS."""
        return capabilities_for("azure-devops")

    def auth_status(self) -> dict[str, Any]:
        """Report whether Azure DevOps credentials are available without exposing raw secrets."""
        _header, status = self._resolve_auth()
        return status

    def issue_url(self, number: int | str) -> str:
        """Return `<project_base>/_workitems/edit/<id>`."""
        num = parse_number(number, "work item id")
        return f"{self._project_base_url()}/_workitems/edit/{num}"

    def _wiql_url(self) -> str:
        return f"{self._project_base_url()}/_apis/wit/wiql?api-version={API_VERSION}"

    def _batch_url(self) -> str:
        return f"{self._project_base_url()}/_apis/wit/workitemsbatch?api-version={API_VERSION}"

    def _build_wiql(
        self,
        *,
        state: str | None = "open",
        labels: Sequence[str] | None = None,
        search: str | None = None,
        previously_closed: bool = False,
    ) -> str:
        _org, project = self._require_coords()
        clauses = [
            f"[System.TeamProject] = '{_wiql_escape(project)}'",
            f"[System.WorkItemType] = '{_wiql_escape(self.work_item_type)}'",
        ]
        if state == "open":
            states_sql = ", ".join(f"'{_wiql_escape(s)}'" for s in self.state_map.open_states)
            clauses.append(f"[System.State] IN ({states_sql})")
        elif state == "closed":
            states_sql = ", ".join(f"'{_wiql_escape(s)}'" for s in self.state_map.closed_states())
            clauses.append(f"[System.State] IN ({states_sql})")
        if previously_closed:
            clauses.append("(" + " OR ".join(
                f"EVER [System.State] = '{_wiql_escape(s)}'" for s in self.state_map.closed_states()
            ) + ")")
        if self.area_path:
            clauses.append(f"[System.AreaPath] UNDER '{_wiql_escape(self.area_path)}'")
        for label in labels or ():
            if label.strip():
                clauses.append(f"[System.Tags] CONTAINS '{_wiql_escape(label.strip())}'")
        if search is not None:
            escaped = _wiql_escape(search.strip())
            clauses.append(f"([System.Title] CONTAINS '{escaped}' OR [System.Description] CONTAINS '{escaped}')")
        return "SELECT [System.Id] FROM WorkItems WHERE " + " AND ".join(clauses) + " ORDER BY [System.Id] ASC"

    def _query_wiql_ids(self, query: str) -> list[int]:
        data = self._request_json("POST", self._wiql_url(), body={"query": query})
        if not isinstance(data, Mapping) or not isinstance(data.get("workItems"), list):
            raise TrackerError("Azure DevOps WIQL response missing workItems list")
        ids: list[int] = []
        for entry in data["workItems"]:
            if isinstance(entry, Mapping):
                wid = entry.get("id")
                if isinstance(wid, int) and not isinstance(wid, bool) and wid > 0 and wid not in ids:
                    ids.append(wid)
        return ids

    def _hydrate_batches(self, ids: Sequence[int]) -> list[dict[str, Any]]:
        results: list[dict[str, Any]] = []
        for start in range(0, len(ids), BATCH_SIZE):
            chunk = list(ids[start : start + BATCH_SIZE])
            # Azure DevOps rejects workitemsbatch requests that send both `fields` and `$expand`.
            data = self._request_json("POST", self._batch_url(), body={"ids": chunk, "$expand": "Relations"})
            if not isinstance(data, Mapping) or not isinstance(data.get("value"), list):
                raise TrackerError("Azure DevOps workitemsbatch response missing value list")
            results.extend(item for item in data["value"] if isinstance(item, dict))
        return results

    def _fetch_team_members(self) -> frozenset[str]:
        if self._team_members is not None:
            return self._team_members
        _org, project = self._require_coords()
        org_base = self._org_base_url()
        proj_enc = urllib.parse.quote(project, safe="")
        data = self._request_json("GET", f"{org_base}/_apis/projects/{proj_enc}/teams?api-version={API_VERSION}")
        if not isinstance(data, Mapping) or not isinstance(data.get("value"), list):
            raise TrackerError("Azure DevOps teams response missing value list")
        members: set[str] = set()
        for team in data["value"]:
            tid = team.get("id") if isinstance(team, Mapping) else None
            if not isinstance(tid, str) or not tid.strip():
                continue
            tid_enc = urllib.parse.quote(tid.strip(), safe="")
            mdata = self._request_json(
                "GET",
                f"{org_base}/_apis/projects/{proj_enc}/teams/{tid_enc}/members?api-version={API_VERSION}",
            )
            if not isinstance(mdata, Mapping) or not isinstance(mdata.get("value"), list):
                raise TrackerError("Azure DevOps team members response missing value list")
            for entry in mdata["value"]:
                if isinstance(entry, Mapping):
                    ident = entry.get("identity") if isinstance(entry.get("identity"), Mapping) else entry
                    members.update(name.lower() for name in _actor_identifiers(ident))
        self._team_members = frozenset(members)
        return self._team_members

    def _author_association(self, actor: object, team_members: frozenset[str]) -> str:
        ids = {name.lower() for name in _actor_identifiers(actor)}
        if ids & self._owners:
            return "OWNER"
        if ids & team_members:
            return "MEMBER"
        return "NONE"

    def _normalize_work_item(
        self,
        item: Mapping[str, Any],
        *,
        team_members: frozenset[str],
    ) -> dict[str, Any]:
        wid = item.get("id")
        if not isinstance(wid, int) or isinstance(wid, bool) or wid <= 0:
            raise TrackerError(f"Azure DevOps work item missing valid integer id: {wid!r}")
        raw_fields = item.get("fields")
        fields: Mapping[str, Any] = raw_fields if isinstance(raw_fields, Mapping) else {}
        raw_state = fields.get("System.State") if isinstance(fields.get("System.State"), str) else None
        state, state_reason = _state_reason(raw_state, self.state_map)
        tags = parse_tags(fields.get("System.Tags"))
        iteration = _iteration_leaf(fields.get("System.IterationPath"))
        created_by = fields.get("System.CreatedBy")
        login = _actor_login(created_by)
        parent_id, child_ids = _extract_hierarchy(item.get("relations"))
        out: dict[str, Any] = {
            "number": wid,
            "key": f"#{wid}",
            "url": self.issue_url(wid),
            "title": fields.get("System.Title") if isinstance(fields.get("System.Title"), str) else "",
            "body": _normalize_description(fields.get("System.Description"), _description_format(item)),
            "labels": [{"name": tag} for tag in tags],
            "milestone": {"title": iteration} if iteration else None,
            "state": state,
            "stateReason": state_reason,
            "createdAt": fields.get("System.CreatedDate"),
            "updatedAt": fields.get("System.ChangedDate"),
            "author": {"login": login} if login else None,
            "authorAssociation": self._author_association(created_by, team_members),
            "provider": "azure-devops",
            "host": self.host,
            "workItemType": fields.get("System.WorkItemType"),
            "rawState": raw_state,
            "areaPath": fields.get("System.AreaPath"),
            "iterationPath": fields.get("System.IterationPath"),
        }
        if parent_id is not None:
            out["parent"] = parent_id
            out["umbrella"] = parent_id
        if child_ids:
            out["subIssues"] = child_ids
        return out

    def _normalize_batch(
        self,
        items: Sequence[Mapping[str, Any]],
        *,
        labels_filter: Sequence[str] | None = None,
        limit: int | None = None,
    ) -> list[dict[str, Any]]:
        team_members = self._fetch_team_members()
        want_labels = {lbl.strip().lower() for lbl in (labels_filter or ()) if lbl.strip()}
        normalized: list[dict[str, Any]] = []
        for item in items:
            norm = self._normalize_work_item(item, team_members=team_members)
            if want_labels and not want_labels.issubset({entry["name"].lower() for entry in norm["labels"]}):
                continue
            normalized.append(norm)
            if limit is not None and len(normalized) >= limit:
                break

        children = {cid for issue in normalized for cid in issue.get("subIssues", ())}
        missing = children.difference(item.get("id") for item in items)
        open_by_id = {}
        for item in (*items, *self._hydrate_batches(sorted(missing))):
            wid = item.get("id")
            if wid not in children:
                continue
            fields = item.get("fields")
            state = fields.get("System.State") if isinstance(fields, Mapping) else None
            if not isinstance(state, str) or not state.strip():
                raise TrackerError(f"Azure DevOps child #{wid} has no valid System.State")
            # A child of another work item type can have its own open states.
            open_by_id[wid] = not self.state_map.is_closed(state)
        omitted = children.difference(open_by_id)
        if omitted:
            raise TrackerError(f"Azure DevOps batch omitted children {sorted(omitted)}")

        for issue in normalized:
            if "subIssues" in issue:
                issue["parts"] = [
                    {"ref": f"#{cid}", "number": cid, "open": open_by_id[cid]}
                    for cid in issue["subIssues"]
                ]
        return normalized

    def _fetch_updates(self, number: int | str) -> list[Mapping[str, Any]]:
        num = parse_number(number, "work item id")
        url = f"{self._project_base_url()}/_apis/wit/workitems/{num}/updates?api-version={API_VERSION}"
        data = self._request_json("GET", url)
        if not isinstance(data, Mapping) or not isinstance(data.get("value"), list):
            raise TrackerError(f"Azure DevOps updates for work item #{num} missing value list")
        return [u for u in data["value"] if isinstance(u, Mapping)]

    def _check_states(self) -> list[dict[str, Any]]:
        try:
            wit_enc = urllib.parse.quote(self.work_item_type, safe="")
            url = f"{self._project_base_url()}/_apis/wit/workitemtypes/{wit_enc}/states?api-version={API_VERSION}"
            states_data = self._request_json("GET", url)
            raw_states = states_data.get("value") if isinstance(states_data, Mapping) else None
            if not isinstance(raw_states, list):
                raise TrackerError("workitemtypes states response missing value list")
            available = {
                s["name"].strip().lower()
                for s in raw_states
                if isinstance(s, Mapping) and isinstance(s.get("name"), str) and s["name"].strip()
            }
            missing = [st for st in self.state_map.all_states() if st.lower() not in available]
            label = f"{self.state_map.preset} preset" if self.state_map.preset else "custom stateMap"
            if missing:
                detail = f"{label}: missing state(s) for {self.work_item_type}: {', '.join(missing)}"
                return [{"name": "states", "ok": False, "detail": detail}, {"name": "labels", "ok": False, "detail": detail}]
            detail = f"{label} verified ({', '.join(self.state_map.all_states())})"
            return [{"name": "states", "ok": True, "detail": detail}, {"name": "labels", "ok": True, "detail": f"tags readable; {detail}"}]
        except TrackerError as err:
            return [{"name": "states", "ok": False, "detail": str(err)}, {"name": "labels", "ok": False, "detail": str(err)}]

    def _check_visibility(self) -> tuple[str | None, dict[str, Any]]:
        try:
            proj_enc = urllib.parse.quote(self.project, safe="")
            proj_data = self._request_json("GET", f"{self._org_base_url()}/_apis/projects/{proj_enc}?api-version={API_VERSION}")
            if not isinstance(proj_data, Mapping):
                raise TrackerError("projects response was not a JSON object")
            visibility = normalize_visibility(proj_data.get("visibility"))
            if visibility is not None:
                return visibility, {"name": "visibility", "ok": True, "detail": f"visibility is {visibility}"}
            return None, {"name": "visibility", "ok": False, "detail": f"unrecognized project visibility {proj_data.get('visibility')!r}"}
        except TrackerError as err:
            return None, {"name": "visibility", "ok": False, "detail": str(err)}

    def _reach_payload(self, checks: list[dict[str, Any]], visibility: str | None = None) -> dict[str, Any]:
        return {
            "ok": all(item["ok"] for item in checks),
            "type": "azure-devops",
            "host": self.host,
            "org": self.org or None,
            "project": self.project or None,
            "repo": self.repo,
            "visibility": visibility,
            "stateMap": self.state_map.to_dict(),
            "checks": checks,
        }

    def check_place(self) -> None:
        """Raise TrackerError unless the project answers a query for its open items, with one read."""
        self._query_wiql_ids(self._build_wiql(state="open"))

    def reach_check(self) -> dict[str, Any]:
        """Verify auth, WIQL query execution, configured `stateMap` states, and project visibility."""
        auth_status = self.auth_status()
        checks: list[dict[str, Any]] = [{"name": "auth", **auth_status}]
        if not auth_status["ok"]:
            return self._reach_payload(checks)
        try:
            self._require_coords()
        except TrackerError as err:
            checks.extend([
                {"name": "access", "ok": False, "detail": str(err)},
                {"name": "labels", "ok": False, "detail": "org and project not configured"},
                {"name": "visibility", "ok": False, "detail": "org and project not configured"},
            ])
            return self._reach_payload(checks)
        try:
            ids = self._query_wiql_ids(self._build_wiql(state="open"))
            checks.append({"name": "access", "ok": True, "detail": f"WIQL query returned {len(ids)} open {self.work_item_type} item(s)"})
        except TrackerError as err:
            if isinstance(err, _AzdoHTTPError) and err.status == 401:
                checks[0] = {**auth_status, "name": "auth", "ok": False, "detail": str(err)}
                checks.extend([
                    {"name": "access", "ok": False, "detail": "skipped until authenticated"},
                    {"name": "labels", "ok": False, "detail": "skipped until authenticated"},
                    {"name": "visibility", "ok": False, "detail": "skipped until authenticated"},
                ])
                return self._reach_payload(checks)
            checks.append({"name": "access", "ok": False, "detail": str(err)})
        checks.extend(self._check_states())
        visibility, vis_check = self._check_visibility()
        checks.append(vis_check)
        return self._reach_payload(checks, visibility)

    def list_issues(
        self,
        *,
        state: str | None = None,
        labels: list[str] | None = None,
        limit: int | None = None,
    ) -> list[dict[str, Any]]:
        """Query work item IDs via WIQL and hydrate in batches of 200 via `workitemsbatch`."""
        eff_state = "open" if state is None else state
        if eff_state not in _ALLOWED_ISSUE_STATES:
            raise ValueError(f"invalid issue state {eff_state!r} (expected one of {', '.join(sorted(_ALLOWED_ISSUE_STATES))})")
        if limit is not None and (isinstance(limit, bool) or not isinstance(limit, int) or limit <= 0):
            raise ValueError(f"invalid limit {limit!r}: expected a positive integer")
        ids = self._query_wiql_ids(self._build_wiql(state=eff_state, labels=labels))
        issues = self._normalize_batch(self._hydrate_batches(ids), labels_filter=labels, limit=limit) if ids else []
        # WIQL sees closed revisions even when a close and reopen fall between two reads.
        opened = [issue for issue in issues if issue["state"] == "OPEN"]
        if opened:
            seen_closed = set(self._query_wiql_ids(self._build_wiql(
                state="open", labels=labels, previously_closed=True)))
            for issue in opened:
                if issue["number"] in seen_closed and self.reopen_events(issue["number"]):
                    issue["stateReason"] = "REOPENED"
        return issues

    def get_issue(self, number: int | str) -> dict[str, Any]:
        """Fetch one normalized work item by positive integer id or `#<id>`."""
        num = parse_number(number, "work item id")
        url = f"{self._project_base_url()}/_apis/wit/workitems/{num}?$expand=Relations&api-version={API_VERSION}"
        item = self._request_json("GET", url)
        if not isinstance(item, Mapping):
            raise TrackerError(f"Azure DevOps work item #{num} response was not a JSON object")
        return self._normalize_batch([item])[0]

    def _patch_ops_markdown(self) -> list[dict[str, Any]]:
        if "System.Description" in self.markdown_fields:
            return [{"op": "add", "path": "/multilineFieldsFormat/System.Description", "value": "Markdown"}]
        return []

    def stored_bodies(self, bodies: list[str]) -> list[str]:
        """Return each body as a read gives it back: a description not kept as Markdown is read as HTML."""
        fmt = "markdown" if "System.Description" in self.markdown_fields else "html"
        return [_normalize_description(body, fmt) for body in bodies]

    def create_issue(
        self,
        title: str,
        body: str = "",
        *,
        labels: list[str] | None = None,
        milestone: str | None = None,
    ) -> dict[str, Any]:
        """Create a work item with `multilineFieldsFormat: Markdown` when enabled."""
        ops: list[dict[str, Any]] = [
            {"op": "add", "path": "/fields/System.Title", "value": title},
            {"op": "add", "path": "/fields/System.Description", "value": _norm_newlines(body)},
            *self._patch_ops_markdown(),
        ]
        if labels:
            clean_tags = [t.strip() for t in labels if isinstance(t, str) and t.strip()]
            if clean_tags:
                ops.append({"op": "add", "path": "/fields/System.Tags", "value": "; ".join(clean_tags)})
        if self.area_path:
            ops.append({"op": "add", "path": "/fields/System.AreaPath", "value": self.area_path})
        if milestone:
            ops.append({"op": "add", "path": "/fields/System.IterationPath", "value": milestone})
        wit_enc = urllib.parse.quote(self.work_item_type, safe="")
        url = f"{self._project_base_url()}/_apis/wit/workitems/${wit_enc}?api-version={API_VERSION}"
        created = self._request_json("POST", url, body=ops, content_type="application/json-patch+json")
        if not isinstance(created, Mapping):
            raise TrackerError("Azure DevOps work item create response was not a JSON object")
        return self._normalize_batch([created])[0]

    def edit_issue(
        self,
        number: int | str,
        *,
        title: str | None = None,
        body: str | None = None,
        labels: list[str] | None = None,
        add_labels: list[str] | None = None,
        remove_labels: list[str] | None = None,
    ) -> dict[str, Any]:
        """Patch an existing work item, preserving `multilineFieldsFormat: Markdown` on body edits."""
        num = parse_number(number, "work item id")
        ops: list[dict[str, Any]] = []
        if title is not None:
            ops.append({"op": "add", "path": "/fields/System.Title", "value": title})
        if body is not None:
            ops.append({"op": "add", "path": "/fields/System.Description", "value": _norm_newlines(body)})
            ops.extend(self._patch_ops_markdown())
        if labels is not None or add_labels or remove_labels:
            merged = (
                [t.strip() for t in labels if isinstance(t, str) and t.strip()]
                if labels is not None
                else [entry["name"] for entry in self.get_issue(num)["labels"]]
            )
            existing_low = {t.lower() for t in merged}
            for t in add_labels or ():
                clean = t.strip()
                if clean and clean.lower() not in existing_low:
                    merged.append(clean)
                    existing_low.add(clean.lower())
            if remove_labels:
                drop_low = {t.strip().lower() for t in remove_labels if t.strip()}
                merged = [t for t in merged if t.lower() not in drop_low]
            ops.append({"op": "add", "path": "/fields/System.Tags", "value": "; ".join(merged)})
        if not ops:
            return self.get_issue(num)
        url = f"{self._project_base_url()}/_apis/wit/workitems/{num}?api-version={API_VERSION}"
        updated = self._request_json("PATCH", url, body=ops, content_type="application/json-patch+json")
        if not isinstance(updated, Mapping):
            raise TrackerError(f"Azure DevOps work item #{num} edit response was not a JSON object")
        return self._normalize_batch([updated])[0]

    def remove_label(self, number: int | str, label: str) -> None:
        """Take one tag off a work item: one read of its tags alone, as Azure DevOps only replaces them all, and one
        write, which Azure DevOps refuses when the item was saved after the read: it would delete a tag added since."""
        num = parse_number(number, "work item id")
        url = f"{self._project_base_url()}/_apis/wit/workitems/{num}?api-version={API_VERSION}"
        item = self._request_json("GET", f"{url}&fields=System.Tags")
        if not isinstance(item, Mapping) or not isinstance(item.get("fields", {}), Mapping):
            raise TrackerError(f"Azure DevOps work item #{num} response was not a JSON object with fields")
        tags = parse_tags(item.get("fields", {}).get("System.Tags"))
        left = [tag for tag in tags if tag.lower() != label.strip().lower()]
        if left != tags:
            rev = item.get("rev")
            if type(rev) is not int:
                raise TrackerError(f"Azure DevOps work item #{num} response has no revision, so its tags were not changed")
            ops = [{"op": "test", "path": "/rev", "value": rev},
                   {"op": "add", "path": "/fields/System.Tags", "value": "; ".join(left)}]
            self._request_json("PATCH", url, body=ops, content_type="application/json-patch+json")

    def comment_issue(self, number: int | str, body: str) -> dict[str, Any]:
        """Add a comment to a work item with `format=markdown` when markdownFields is enabled."""
        num = parse_number(number, "work item id")
        fmt_param = "&format=markdown" if self.markdown_fields else ""
        url = f"{self._project_base_url()}/_apis/wit/workitems/{num}/comments?api-version={COMMENTS_API_VERSION}{fmt_param}"
        created = self._request_json("POST", url, body={"text": _norm_newlines(body)})
        cid = created.get("id") if isinstance(created, Mapping) else None
        return {
            "key": f"#{num}",
            "number": num,
            "id": cid,
            "body": _norm_newlines(body),
            "url": created.get("url") if isinstance(created, Mapping) else None,
        }

    def close_issue(self, number: int | str, *, reason: str | None = None, comment: str | None = None) -> dict[str, Any]:
        """Transition a work item to the configured `closed` or `notPlanned` state."""
        num = parse_number(number, "work item id")
        target = self.state_map.closed_state
        if reason is not None:
            low = reason.strip().lower()
            if low not in _ALLOWED_CLOSE_REASONS:
                raise ValueError(f"invalid close reason {reason!r} (expected one of {', '.join(sorted(_ALLOWED_CLOSE_REASONS))})")
            if low == "not planned":
                target = self.state_map.not_planned_state
        url = f"{self._project_base_url()}/_apis/wit/workitems/{num}?api-version={API_VERSION}"
        patch = [{"op": "add", "path": "/fields/System.State", "value": target}]
        if comment:
            patch.append({"op": "add", "path": "/fields/System.History", "value": comment})
        self._request_json("PATCH", url, body=patch, content_type="application/json-patch+json")
        return {"key": f"#{num}", "number": num, "state": "CLOSED", "rawState": target, "stateReason": reason}

    def reopen_issue(self, number: int | str) -> dict[str, Any]:
        """Transition a closed work item back to the first configured open state."""
        num = parse_number(number, "work item id")
        target = self.state_map.open_states[0]
        url = f"{self._project_base_url()}/_apis/wit/workitems/{num}?api-version={API_VERSION}"
        self._request_json("PATCH", url, body=[{"op": "add", "path": "/fields/System.State", "value": target}], content_type="application/json-patch+json")
        return {"key": f"#{num}", "number": num, "state": "OPEN", "rawState": target}

    def list_labels(self) -> list[dict[str, Any]]:
        """List tags defined in the Azure DevOps project."""
        data = self._request_json("GET", f"{self._project_base_url()}/_apis/wit/tags?api-version={TAGS_API_VERSION}")
        if not isinstance(data, Mapping) or not isinstance(data.get("value"), list):
            raise TrackerError("Azure DevOps tags response missing value list")
        return [
            {"name": entry["name"], "id": entry.get("id"), "active": entry.get("active")}
            for entry in data["value"]
            if isinstance(entry, Mapping) and isinstance(entry.get("name"), str)
        ]

    def create_label(self, name: str, *, color: str | None = None, description: str | None = None) -> dict[str, Any]:
        """Azure DevOps creates tags implicitly on work items; standalone creation is unsupported."""
        raise UnsupportedCapabilityError("Azure DevOps creates tags on work items and does not support create_label")

    def work_item_updates(self, number: int | str) -> dict[str, list[dict[str, Any]]]:
        """Return both tag add/remove events and reopen transitions from `/updates`."""
        label_events, reopen_events = parse_updates(self._fetch_updates(number), self.state_map)
        return {"labelEvents": label_events, "reopenEvents": reopen_events}

    def label_events(self, number: int | str) -> list[dict[str, Any]]:
        """Return tag addition/removal events from `GET /wit/workitems/{id}/updates`."""
        return self.work_item_updates(number)["labelEvents"]

    def reopen_events(self, number: int | str) -> list[dict[str, Any]]:
        """Return reopen transitions (closed -> open) from `GET /wit/workitems/{id}/updates`."""
        return self.work_item_updates(number)["reopenEvents"]

    def search_issues(self, query: str, *, limit: int | None = None) -> list[dict[str, Any]]:
        """Search work items by title or description via WIQL and hydrate in batches of 200."""
        if not isinstance(query, str) or not query.strip():
            raise ValueError("search query must be a non-empty string")
        if limit is not None and (isinstance(limit, bool) or not isinstance(limit, int) or limit <= 0):
            raise ValueError(f"invalid limit {limit!r}: expected a positive integer")
        ids = self._query_wiql_ids(self._build_wiql(state="all", search=query))
        return self._normalize_batch(self._hydrate_batches(ids), limit=limit) if ids else []

    def attach_subissues(self, parent: int | str, children: list[int | str]) -> dict[str, Any]:
        """Link child work items under a parent via `System.LinkTypes.Hierarchy-Forward` relations."""
        parent_num = parse_number(parent, "parent work item id")
        child_nums = [parse_number(c, "child work item id") for c in children]
        if not child_nums:
            return {"parent": f"#{parent_num}", "attached": []}
        proj_base = self._project_base_url()
        ops = [
            {"op": "add", "path": "/relations/-", "value": {"rel": _HIERARCHY_FORWARD, "url": f"{proj_base}/_apis/wit/workItems/{cid}"}}
            for cid in child_nums
        ]
        url = f"{proj_base}/_apis/wit/workitems/{parent_num}?api-version={API_VERSION}"
        self._request_json("PATCH", url, body=ops, content_type="application/json-patch+json")
        return {"parent": f"#{parent_num}", "attached": [f"#{cid}" for cid in child_nums]}

    def rate_limit(self) -> dict[str, Any]:
        """Return last observed Azure DevOps rate-limit headers (probing project endpoint if unset)."""
        if self._last_rate_limit is None:
            _org, project = self._require_coords()
            proj_enc = urllib.parse.quote(project, safe="")
            self._request_json("GET", f"{self._org_base_url()}/_apis/projects/{proj_enc}?api-version={API_VERSION}")
        return dict(self._last_rate_limit or {"remaining": None, "limit": None, "resetAt": None, "resetEpoch": None, "retryAfter": None})

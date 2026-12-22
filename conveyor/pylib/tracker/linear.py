# SPDX-License-Identifier: Apache-2.0
"""Linear GraphQL Tracker driver backed by Python stdlib HTTPS.

Supports team-scoped integer `number` values paired with `ENG-N` display `key`s, workflow state
resolution (`stateMap.done` / `stateMap.canceled`), bidirectional `P0`–`P3` priority sync,
labels/cycles/milestones, `parent`/`children` sub-issues, native `blocks`/`blockedBy` relations
merged with `Depends on: #N` lines, paginated `issue.history` label/reopen events, rate-limit
header mapping, and explicit close-on-push (`close_on_push: False`, `edit_history: False`).
"""
from __future__ import annotations

import json
import os
import urllib.error
import urllib.request
from collections.abc import Callable, Mapping, Sequence
from typing import Any

from . import auth
from .azdo import _NoRedirect
from .azdo_config import _load_owners
from .base import (
    TrackerBase,
    TrackerError,
    UnsupportedCapabilityError,
    capabilities_for,
    positive_int,
)
from .linear_config import (
    ALLOWED_CLOSE_REASONS,
    ALLOWED_ISSUE_STATES,
    CREATE_COMMENT_MUTATION,
    CREATE_ISSUE_MUTATION,
    CREATE_LABEL_MUTATION,
    DEFAULT_LINEAR_HOST,
    DEFAULT_TIMEOUT,
    ISSUE_CHILDREN_QUERY,
    ISSUE_COMMENTS_QUERY,
    ISSUE_HISTORY_QUERY,
    ISSUE_INVERSE_RELATIONS_QUERY,
    ISSUE_RELATIONS_QUERY,
    OPEN_STATE_PREFERENCE,
    OPEN_STATE_TYPES,
    PAGE_SIZE,
    PROJECT_MILESTONES_QUERY,
    TEAM_CYCLES_QUERY,
    TEAM_ISSUES_QUERY,
    TEAM_LABELS_QUERY,
    TEAM_PROJECTS_QUERY,
    TEAM_STATES_QUERY,
    TEAMS_QUERY,
    UPDATE_ISSUE_MUTATION,
    VIEWER_QUERY,
    _extract_conn,
    actor_identifiers,
    actor_obj,
    auth_header_value,
    extract_label_events,
    extract_relations,
    extract_reopen_events,
    label_names_from_node,
    merge_depends_on_body,
    merge_label_names,
    normalize_children,
    normalize_issue_labels,
    normalize_issue_meta,
    normalize_state,
    parse_issue_ref,
    parse_linear_endpoint,
    parse_rate_limit_headers,
    resolve_paired_forge,
    resolve_priority_update,
    resolve_state_map,
    validate_forge_mode,
    validate_opt_text,
)

__all__ = [
    "DEFAULT_LINEAR_HOST",
    "LinearTracker",
    "parse_linear_endpoint",
    "resolve_state_map",
    "validate_forge_mode",
]


_DEFAULT_BASE_URL = f"https://{DEFAULT_LINEAR_HOST}"


class LinearTracker(TrackerBase):
    """Linear GraphQL implementation of TrackerBase over stdlib HTTPS."""

    def __init__(
        self,
        *,
        host: str | None = None,
        team: str | None = None,
        project: str | None = None,
        remote: str = "origin",
        state_map: Mapping[str, Any] | None = None,
        sync_priority: bool = True,
        forge_mode: str | None = None,
        auth_ref: str | None = None,
        owners: Sequence[str] | None = None,
        repo_root: str | None = None,
        env: Mapping[str, str] | None = None,
        timeout: float = DEFAULT_TIMEOUT,
    ) -> None:
        self._env: dict[str, str] = dict(os.environ if env is None else env)
        self.host, self.base_url, self.graphql_url = parse_linear_endpoint(host)
        self.team = validate_opt_text(team, "tracker.team")
        self.project = validate_opt_text(project, "tracker.project")
        self._remote = remote or "origin"
        self.state_map = resolve_state_map(state_map)
        if not isinstance(sync_priority, bool):
            raise TypeError(f"invalid tracker.syncPriority {sync_priority!r}: expected a boolean")
        self.sync_priority = sync_priority
        self.forge_mode = validate_forge_mode(forge_mode)
        self.auth_ref = validate_opt_text(auth_ref, "tracker.authRef")
        self.repo_root = repo_root
        self.timeout = timeout
        self._owners = _load_owners(owners, self._env)
        self._opener = urllib.request.build_opener(_NoRedirect)
        self._last_rate_limit: dict[str, Any] | None = None
        self._team_cache: dict[str, Any] | None = None
        self._states_cache: list[dict[str, Any]] | None = None
        self._labels_cache: list[dict[str, Any]] | None = None
        self._project_cache: dict[str, Any] | None = None
        self._project_resolved = False

    def _auth_host_mismatch(
        self,
        raw_host: str | None,
        *,
        auth_ref: str | None = None,
        source: str = "credential",
    ) -> dict[str, Any] | None:
        meta = {"authRef": auth_ref} if auth_ref is not None else {}
        if raw_host is None or raw_host == "":
            allowed_display, allowed_base = DEFAULT_LINEAR_HOST, _DEFAULT_BASE_URL
        else:
            try:
                allowed_display, allowed_base, _ep = parse_linear_endpoint(raw_host)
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
                f"'conveyor.sh tracker auth set {ref_hint} --type linear --method <env|token> --host {self.base_url}'"
            ),
        }

    def _resolve_auth_ref(self, ref: str) -> tuple[str | None, dict[str, Any]]:
        try:
            entry = auth.get_ref(ref, path=auth.auth_path(self._env))
        except auth.AuthError as err:
            return None, {"ok": False, "authRef": ref, "host": self.host, "detail": str(err)}
        if entry["type"] != "linear":
            return None, {
                "ok": False,
                "authRef": ref,
                "host": self.host,
                "detail": f"authRef {ref!r} is for type {entry['type']!r}, expected 'linear'",
            }
        method = entry["method"]
        mismatch = self._auth_host_mismatch(entry.get("host"), auth_ref=ref, source=f"authRef {ref!r}")
        if mismatch is not None:
            return None, {"method": method, **mismatch}
        if method == "token":
            tok = entry["token"]
            return auth_header_value(tok), {
                "ok": True,
                "method": "token",
                "authRef": ref,
                "host": self.host,
                "detail": f"token configured ({auth.mask_token(tok)})",
            }
        if method == "env":
            env_var = entry["envVar"]
            val = self._env.get(env_var, "")
            if not val or auth._has_ctrl(val):
                return None, {"ok": False, "method": "env", "authRef": ref, "host": self.host, "detail": f"env var {env_var} is not set"}
            return auth_header_value(val), {"ok": True, "method": "env", "authRef": ref, "host": self.host, "detail": f"env var {env_var} is set"}
        return None, {
            "ok": False,
            "method": "cli",
            "authRef": ref,
            "host": self.host,
            "detail": "Linear has no default CLI; configure authRef with --method token or --method env",
        }

    def _resolve_auth(self) -> tuple[str | None, dict[str, Any]]:
        if self.auth_ref is not None:
            return self._resolve_auth_ref(self.auth_ref)
        api_key = self._env.get("LINEAR_API_KEY", "")
        if api_key:
            mismatch = self._auth_host_mismatch(self._env.get(auth.TOKEN_HOST_ENV), source="LINEAR_API_KEY")
            if mismatch is not None:
                return None, {"method": "env", **mismatch}
            if auth._has_ctrl(api_key):
                return None, {"ok": False, "method": "env", "host": self.host, "detail": "LINEAR_API_KEY contains control characters"}
            return auth_header_value(api_key), {"ok": True, "method": "env", "host": self.host, "detail": "env var LINEAR_API_KEY is set"}
        return None, {
            "ok": False,
            "method": "env",
            "host": self.host,
            "detail": "no Linear API key configured; set LINEAR_API_KEY or configure tracker.authRef",
        }

    def _record_rate_limit(self, headers: Mapping[str, str] | None) -> None:
        if not headers:
            return
        parsed = parse_rate_limit_headers(headers)
        if parsed is not None:
            self._last_rate_limit = parsed

    def _graphql(self, query: str, variables: Mapping[str, Any] | None = None) -> dict[str, Any]:
        auth_header, status = self._resolve_auth()
        if auth_header is None:
            raise TrackerError(status.get("detail") or "Linear authentication failed")
        payload: dict[str, Any] = {"query": query}
        if variables:
            payload["variables"] = dict(variables)
        req = urllib.request.Request(
            self.graphql_url,
            data=json.dumps(payload).encode("utf-8"),
            headers={"Accept": "application/json", "Content-Type": "application/json", "Authorization": auth_header},
            method="POST",
        )
        try:
            with self._opener.open(req, timeout=self.timeout) as resp:
                self._record_rate_limit(dict(resp.headers.items()) if resp.headers is not None else None)
                raw = resp.read().decode("utf-8", errors="replace")
        except urllib.error.HTTPError as err:
            try:
                self._record_rate_limit(dict(err.headers.items()) if err.headers is not None else None)
                detail = self._format_http_error(err)
            finally:
                err.close()
            raise TrackerError(f"Linear GraphQL request failed: {detail}") from None
        except urllib.error.URLError as err:
            raise TrackerError(f"Linear GraphQL request failed: {err.reason}") from None
        except TimeoutError:
            raise TrackerError("Linear GraphQL request timed out") from None
        try:
            data = json.loads(raw)
        except ValueError:
            raise TrackerError("Linear GraphQL API returned invalid JSON") from None
        if not isinstance(data, dict):
            raise TrackerError("Linear GraphQL API did not return a JSON object")
        errors = data.get("errors")
        if isinstance(errors, list) and errors:
            messages = [e.get("message", str(e)) if isinstance(e, Mapping) else str(e) for e in errors]
            raise TrackerError(f"Linear GraphQL error: {'; '.join(messages)[:300]}")
        inner = data.get("data")
        if not isinstance(inner, dict):
            raise TrackerError("Linear GraphQL response did not include a data object")
        return inner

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
            if isinstance(parsed, dict):
                errors = parsed.get("errors")
                if isinstance(errors, list) and errors and isinstance(errors[0], Mapping) and isinstance(errors[0].get("message"), str):
                    msg = f"HTTP {err.code}: {errors[0]['message'].strip()}"
                elif isinstance(parsed.get("message"), str) and parsed["message"].strip():
                    msg = f"HTTP {err.code}: {parsed['message'].strip()}"
            elif err.reason:
                msg = f"HTTP {err.code}: {err.reason}"
        elif err.reason:
            msg = f"HTTP {err.code}: {err.reason}"
        return msg[:300]

    def _graphql_paginate(
        self,
        query: str,
        variables: Mapping[str, Any],
        extract: Callable[[Mapping[str, Any]], Mapping[str, Any]],
        *,
        limit: int | None = None,
    ) -> list[dict[str, Any]]:
        items: list[dict[str, Any]] = []
        after: str | None = None
        while True:
            page_vars = dict(variables)
            page_vars["first"] = PAGE_SIZE if limit is None else min(PAGE_SIZE, max(1, limit - len(items)))
            if after is not None:
                page_vars["after"] = after
            conn = extract(self._graphql(query, page_vars))
            nodes = conn.get("nodes")
            if not isinstance(nodes, list):
                raise TrackerError("Linear GraphQL connection missing nodes list")
            items.extend(node for node in nodes if isinstance(node, dict))
            if limit is not None and len(items) >= limit:
                return items[:limit]
            page_info = conn.get("pageInfo")
            if not isinstance(page_info, Mapping) or not page_info.get("hasNextPage"):
                return items
            end_cursor = page_info.get("endCursor")
            if not isinstance(end_cursor, str) or not end_cursor or end_cursor == after:
                return items
            after = end_cursor

    def _require_team(self) -> dict[str, Any]:
        if self._team_cache is not None:
            return self._team_cache
        if not self.team:
            raise TrackerError("Linear team is required; set tracker.team in .conveyor/project.json")
        teams = self._graphql_paginate(TEAMS_QUERY, {}, lambda d: _extract_conn(d, "teams"))
        wanted = self.team.lower()
        for team in teams:
            tid, key, name = team.get("id"), team.get("key"), team.get("name")
            if not isinstance(tid, str) or not tid:
                continue
            if (isinstance(key, str) and key.lower() == wanted) or tid.lower() == wanted or (isinstance(name, str) and name.lower() == wanted):
                self._team_cache = team
                return team
        raise TrackerError(f"Linear team {self.team!r} not found")

    def _load_states(self) -> list[dict[str, Any]]:
        if self._states_cache is not None:
            return self._states_cache
        team = self._require_team()
        states = self._graphql_paginate(
            TEAM_STATES_QUERY,
            {"teamId": team["id"]},
            lambda d: _extract_conn(d, "team", "states"),
        )
        self._states_cache = states
        return states

    def _resolve_target_state(self, kind: str) -> dict[str, Any]:
        states = self._load_states()
        if kind in ("done", "canceled"):
            state_type = "completed" if kind == "done" else "canceled"
            override = self.state_map.get(kind)
            if override is not None:
                target = override.lower()
                for st in states:
                    if isinstance(st.get("name"), str) and st["name"].strip().lower() == target:
                        return st
                raise TrackerError(f"Linear workflow state {override!r} (stateMap.{kind}) not found for team {self._require_team().get('key')!r}")
            for st in states:
                if st.get("type") == state_type:
                    return st
            raise TrackerError(f"no {state_type!r} workflow state found for team {self._require_team().get('key')!r}")
        for pref in OPEN_STATE_PREFERENCE:
            for st in states:
                if st.get("type") == pref:
                    return st
        raise TrackerError(f"no open workflow state found for team {self._require_team().get('key')!r}")

    def _load_labels(self, *, refresh: bool = False) -> list[dict[str, Any]]:
        if self._labels_cache is not None and not refresh:
            return self._labels_cache
        team = self._require_team()
        labels = self._graphql_paginate(
            TEAM_LABELS_QUERY,
            {"teamId": team["id"]},
            lambda d: _extract_conn(d, "team", "labels"),
        )
        self._labels_cache = labels
        return labels

    def _resolve_project(self) -> dict[str, Any] | None:
        if self._project_resolved:
            return self._project_cache
        if not self.project:
            self._project_resolved = True
            return None
        team = self._require_team()
        projects = self._graphql_paginate(
            TEAM_PROJECTS_QUERY,
            {"teamId": team["id"]},
            lambda d: _extract_conn(d, "team", "projects"),
        )
        wanted = self.project.lower()
        for proj in projects:
            if any(isinstance(proj.get(k), str) and proj[k].strip().lower() == wanted for k in ("id", "name", "slugId")):
                self._project_cache = proj
                self._project_resolved = True
                return proj
        raise TrackerError(f"Linear project {self.project!r} not found in team {team.get('key')!r}")

    def _resolve_label_ids(self, names: Sequence[str]) -> list[str]:
        existing = self._load_labels()
        by_name = {
            lb["name"].strip().lower(): lb["id"]
            for lb in existing
            if isinstance(lb.get("name"), str) and isinstance(lb.get("id"), str) and lb["id"]
        }
        ids: list[str] = []
        seen: set[str] = set()
        for raw in names:
            clean = raw.strip() if isinstance(raw, str) else ""
            if not clean:
                continue
            low = clean.lower()
            if low in seen:
                continue
            seen.add(low)
            lid = by_name.get(low)
            if lid is None:
                created = self.create_label(clean)
                lid = created.get("id")
                if not isinstance(lid, str) or not lid:
                    raise TrackerError(f"Linear create_label did not return an id for {clean!r}")
                by_name[low] = lid
            ids.append(lid)
        return ids

    def _resolve_cycle_id(self, cycle: str | int) -> str:
        team = self._require_team()
        cycles = self._graphql_paginate(
            TEAM_CYCLES_QUERY,
            {"teamId": team["id"]},
            lambda d: _extract_conn(d, "team", "cycles"),
        )
        wanted_s = str(cycle).strip().lower()
        wanted_n = positive_int(cycle)
        for cyc in cycles:
            if isinstance(cyc.get("id"), str) and cyc["id"].lower() == wanted_s:
                return cyc["id"]
            if wanted_n is not None and cyc.get("number") == wanted_n:
                return cyc["id"]
            if isinstance(cyc.get("name"), str) and cyc["name"].strip().lower() == wanted_s:
                return cyc["id"]
        raise TrackerError(f"Linear cycle {cycle!r} not found in team {team.get('key')!r}")

    def _resolve_milestone_id(self, milestone: str) -> str:
        proj = self._resolve_project()
        if proj is None:
            raise TrackerError("Linear tracker.project is required to resolve milestones")
        milestones = self._graphql_paginate(
            PROJECT_MILESTONES_QUERY,
            {"projectId": proj["id"]},
            lambda d: _extract_conn(d, "project", "projectMilestones"),
        )
        wanted = milestone.strip().lower()
        for ms in milestones:
            if any(isinstance(ms.get(k), str) and ms[k].strip().lower() == wanted for k in ("id", "name")):
                return ms["id"]
        raise TrackerError(f"Linear milestone {milestone!r} not found in project {proj.get('name')!r}")

    def _fetch_issue_node(self, number: int | str) -> dict[str, Any]:
        team = self._require_team()
        num = parse_issue_ref(number, team.get("key") or "")
        rows = self._graphql_paginate(
            TEAM_ISSUES_QUERY,
            {"teamId": team["id"], "filter": {"number": {"eq": num}}},
            lambda d: _extract_conn(d, "team", "issues"),
            limit=1,
        )
        if not rows:
            raise TrackerError(f"Linear issue {team.get('key') or ''}-{num} not found")
        return rows[0]

    def _fetch_comments(self, issue_id: str) -> list[dict[str, Any]]:
        rows = self._graphql_paginate(
            ISSUE_COMMENTS_QUERY,
            {"id": issue_id},
            lambda d: _extract_conn(d, "issue", "comments"),
        )
        return [
            {
                "id": row.get("id"),
                "author": actor_obj(row.get("user")),
                "body": row.get("body") if isinstance(row.get("body"), str) else "",
                "createdAt": row.get("createdAt"),
                "updatedAt": row.get("updatedAt"),
                "lastEditedAt": row.get("updatedAt") if row.get("updatedAt") and row.get("updatedAt") != row.get("createdAt") else None,
            }
            for row in rows
        ]

    def _fetch_history(self, issue_id: str) -> list[dict[str, Any]]:
        return self._graphql_paginate(
            ISSUE_HISTORY_QUERY,
            {"id": issue_id},
            lambda d: _extract_conn(d, "issue", "history"),
        )

    def _fetch_children(self, issue_id: str) -> list[dict[str, Any]]:
        return self._graphql_paginate(
            ISSUE_CHILDREN_QUERY,
            {"id": issue_id},
            lambda d: _extract_conn(d, "issue", "children"),
        )

    def _fetch_relations(self, issue_id: str) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
        rels = self._graphql_paginate(
            ISSUE_RELATIONS_QUERY,
            {"id": issue_id},
            lambda d: _extract_conn(d, "issue", "relations"),
        )
        inv = self._graphql_paginate(
            ISSUE_INVERSE_RELATIONS_QUERY,
            {"id": issue_id},
            lambda d: _extract_conn(d, "issue", "inverseRelations"),
        )
        return rels, inv

    def _author_association(self, creator: object) -> str:
        if self._owners and actor_identifiers(creator) & {o.lower() for o in self._owners}:
            return "OWNER"
        return "COLLABORATOR" if creator is not None else "NONE"

    def _normalize_issue(
        self,
        raw: Mapping[str, Any],
        *,
        include_comments: bool = False,
        include_relations: bool = True,
        include_children: bool = True,
        history: list[dict[str, Any]] | None = None,
    ) -> dict[str, Any]:
        num = positive_int(raw.get("number"))
        if num is None:
            raise TrackerError("Linear issue response missing positive integer number")
        team = self._require_team()
        raw_team_key = team.get("key")
        team_key = raw_team_key if isinstance(raw_team_key, str) else ""
        key = raw.get("identifier") if isinstance(raw.get("identifier"), str) and raw["identifier"] else f"{team_key}-{num}"
        issue_id = raw.get("id") if isinstance(raw.get("id"), str) else ""
        state, state_name, state_reason = normalize_state(raw, history)
        labels, prio = normalize_issue_labels(raw, sync_priority=self.sync_priority)
        raw_body = raw.get("description")
        base_body = raw_body if isinstance(raw_body, str) else ""
        blocked_by, blocks = extract_relations(*self._fetch_relations(issue_id), team_key) if (include_relations and issue_id) else ([], [])
        body = merge_depends_on_body(base_body, blocked_by)
        milestone, cycle, umbrella = normalize_issue_meta(raw, team_key)
        creator = raw.get("creator")
        out: dict[str, Any] = {
            "id": issue_id,
            "number": num,
            "key": key,
            "url": raw.get("url") if isinstance(raw.get("url"), str) else None,
            "provider": "linear",
            "host": self.host,
            "title": raw.get("title"),
            "body": body,
            "labels": labels,
            "priority": prio,
            "milestone": milestone,
            "cycle": cycle,
            "state": state,
            "rawState": state_name,
            "stateReason": state_reason,
            "createdAt": raw.get("createdAt"),
            "updatedAt": raw.get("updatedAt"),
            "author": actor_obj(creator),
            "authorAssociation": self._author_association(creator),
            "blockedBy": blocked_by,
            "blocks": blocks,
        }
        if umbrella is not None:
            out["umbrella"] = umbrella
        if include_children and issue_id:
            parts = normalize_children(self._fetch_children(issue_id))
            if parts:
                out["parts"] = parts
        if include_comments and issue_id:
            out["comments"] = self._fetch_comments(issue_id)
        return out

    def _check_forge_pairing(self) -> dict[str, Any]:
        if self.forge_mode == "none":
            return {"name": "forge", "ok": True, "mode": "none", "detail": "forge disabled (tracker.forge=none)"}
        try:
            _root, parsed = resolve_paired_forge(self._remote, self.repo_root)
        except TrackerError as err:
            return {"name": "forge", "ok": False, "mode": self.forge_mode, "remote": self._remote, "detail": str(err)}
        return {
            "name": "forge",
            "ok": True,
            "mode": self.forge_mode,
            "remote": self._remote,
            "provider": parsed.provider,
            "host": parsed.host,
            "slug": parsed.slug,
            "detail": f"paired {parsed.provider} forge ({parsed.host}/{parsed.slug}) via remote {self._remote}",
        }

    def capabilities(self) -> dict[str, bool]:
        """Return Linear capability flags (`edit_history: False`, `close_on_push: False`)."""
        return capabilities_for("linear")

    def auth_status(self) -> dict[str, Any]:
        """Verify Linear API key/token against `viewer` without exposing secrets."""
        _header, local_status = self._resolve_auth()
        if not local_status["ok"]:
            return local_status
        try:
            data = self._graphql(VIEWER_QUERY)
        except TrackerError as err:
            return {**local_status, "ok": False, "detail": str(err)}
        viewer = data.get("viewer")
        if not isinstance(viewer, Mapping) or not isinstance(viewer.get("id"), str):
            return {**local_status, "ok": False, "detail": "Linear viewer query did not return a user"}
        who = actor_obj(viewer)
        login = who["login"] if who else viewer["id"]
        return {**local_status, "ok": True, "login": login, "detail": f"authenticated as {login} on {self.host}"}

    def reach_check(self) -> dict[str, Any]:
        """Verify auth, team lookup, optional project filter, workflow states, labels, and forge pairing."""
        auth_res = self.auth_status()
        checks: list[dict[str, Any]] = [{"name": "auth", **auth_res}]
        if not auth_res["ok"]:
            return {"ok": False, "type": "linear", "host": self.host, "team": self.team, "visibility": None, "checks": checks}
        try:
            team = self._require_team()
            checks.append({"name": "team", "ok": True, "team": team.get("key"), "id": team.get("id"), "detail": f"resolved team {team.get('key')} ({team.get('name') or team.get('key')})"})
        except TrackerError as err:
            checks.append({"name": "team", "ok": False, "detail": str(err)})
            checks.append({"name": "states", "ok": False, "detail": "team not resolved"})
            checks.append({"name": "labels", "ok": False, "detail": "team not resolved"})
            checks.append(self._check_forge_pairing())
            return {"ok": False, "type": "linear", "host": self.host, "team": self.team, "visibility": "private", "checks": checks}

        if self.project:
            try:
                proj = self._resolve_project()
                assert proj is not None
                checks.append({"name": "project", "ok": True, "project": proj.get("name"), "id": proj.get("id"), "detail": f"resolved project {proj.get('name')}"})
            except TrackerError as err:
                checks.append({"name": "project", "ok": False, "detail": str(err)})

        try:
            done_st = self._resolve_target_state("done")
            canceled_st = self._resolve_target_state("canceled")
            checks.append({
                "name": "states",
                "ok": True,
                "done": done_st.get("name"),
                "canceled": canceled_st.get("name"),
                "detail": f"done={done_st.get('name')}, canceled={canceled_st.get('name')}",
            })
        except TrackerError as err:
            checks.append({"name": "states", "ok": False, "detail": str(err)})

        try:
            labels = self._load_labels()
            checks.append({"name": "labels", "ok": True, "count": len(labels), "detail": f"{len(labels)} label(s) readable"})
        except TrackerError as err:
            checks.append({"name": "labels", "ok": False, "detail": str(err)})

        checks.append(self._check_forge_pairing())
        return {
            "ok": all(item["ok"] for item in checks),
            "type": "linear",
            "host": self.host,
            "team": team.get("key"),
            "project": self.project,
            "visibility": "private",
            "checks": checks,
        }

    def issue_url(self, number: int | str) -> str | None:
        """Return the Linear web URL for an issue."""
        node = self._fetch_issue_node(number)
        url = node.get("url")
        return url if isinstance(url, str) and url else None

    def _issue_filter(self, *, state: str, labels: list[str] | None = None, query: str | None = None) -> dict[str, Any]:
        flt: dict[str, Any] = {}
        if state == "open":
            flt["state"] = {"type": {"in": sorted(OPEN_STATE_TYPES)}}
        elif state == "closed":
            flt["state"] = {"type": {"in": ["completed", "canceled"]}}
        if labels:
            flt["labels"] = {"and": [{"name": {"eqIgnoreCase": lb}} for lb in labels if lb]}
        proj = self._resolve_project()
        if proj is not None:
            flt["project"] = {"id": {"eq": proj["id"]}}
        if query:
            flt["or"] = [{"title": {"containsIgnoreCase": query}}, {"description": {"containsIgnoreCase": query}}]
        return flt

    def list_issues(
        self,
        *,
        state: str | None = None,
        labels: list[str] | None = None,
        limit: int | None = None,
    ) -> list[dict[str, Any]]:
        """List paginated Linear team issues with `number`, `key`, priority sync, blockers, and reopen state."""
        eff_state = "open" if state is None else state
        if eff_state not in ALLOWED_ISSUE_STATES:
            raise ValueError(f"invalid issue state {eff_state!r} (expected one of {', '.join(sorted(ALLOWED_ISSUE_STATES))})")
        if limit is not None and (isinstance(limit, bool) or not isinstance(limit, int) or limit <= 0):
            raise ValueError(f"invalid limit {limit!r}: expected a positive integer")
        team = self._require_team()
        rows = self._graphql_paginate(
            TEAM_ISSUES_QUERY,
            {"teamId": team["id"], "filter": self._issue_filter(state=eff_state, labels=labels)},
            lambda d: _extract_conn(d, "team", "issues"),
            limit=limit,
        )
        out: list[dict[str, Any]] = []
        for row in rows:
            st = row.get("state")
            is_open = isinstance(st, Mapping) and st.get("type") in OPEN_STATE_TYPES
            history = self._fetch_history(row["id"]) if (is_open and isinstance(row.get("id"), str) and row["id"]) else None
            out.append(self._normalize_issue(row, history=history))
        return out

    def get_issue(self, number: int | str) -> dict[str, Any]:
        """Fetch one Linear issue by integer, `#N`, or `TEAM-N` key with comments, history, relations, and children."""
        node = self._fetch_issue_node(number)
        issue_id = node.get("id")
        history = self._fetch_history(issue_id) if isinstance(issue_id, str) and issue_id else None
        return self._normalize_issue(node, include_comments=True, history=history)

    def _apply_issue_options(
        self,
        inp: dict[str, Any],
        *,
        label_names: list[str] | None,
        previous_labels: list[str] | None = None,
        current_priority: int | None = None,
        replace_labels: bool = False,
        added_labels: list[str] | None = None,
        removed_labels: list[str] | None = None,
        priority: int | str | None,
        cycle: str | int | None,
        milestone: str | None,
    ) -> None:
        if label_names is not None:
            label_ids = self._resolve_label_ids(label_names)
            if label_ids or "labelIds" not in inp:
                inp["labelIds"] = label_ids
        prio = resolve_priority_update(
            sync_priority=self.sync_priority,
            priority=priority,
            label_names=label_names,
            previous_labels=previous_labels,
            current_priority=current_priority,
            replace_labels=replace_labels,
            added_labels=added_labels,
            removed_labels=removed_labels,
        )
        if prio is not None:
            inp["priority"] = prio
        if cycle is not None:
            inp["cycleId"] = self._resolve_cycle_id(cycle)
        if milestone is not None:
            inp["projectMilestoneId"] = self._resolve_milestone_id(milestone)

    def create_issue(
        self,
        title: str,
        body: str = "",
        *,
        labels: list[str] | None = None,
        priority: int | str | None = None,
        cycle: str | int | None = None,
        milestone: str | None = None,
    ) -> dict[str, Any]:
        """Create a Linear issue, creating missing labels and syncing priority when enabled."""
        if not isinstance(title, str) or not title:
            raise ValueError("issue title must be a non-empty string")
        team = self._require_team()
        inp: dict[str, Any] = {"teamId": team["id"], "title": title, "description": body}
        proj = self._resolve_project()
        if proj is not None:
            inp["projectId"] = proj["id"]
        self._apply_issue_options(inp, label_names=labels if labels else None, priority=priority, cycle=cycle, milestone=milestone)
        data = self._graphql(CREATE_ISSUE_MUTATION, {"input": inp})
        created = _extract_conn(data, "issueCreate")
        if not created.get("success") or not isinstance(created.get("issue"), Mapping):
            raise TrackerError("Linear issueCreate mutation did not succeed")
        return self._normalize_issue(created["issue"], include_relations=False, include_children=False)

    def edit_issue(
        self,
        number: int | str,
        *,
        title: str | None = None,
        body: str | None = None,
        labels: list[str] | None = None,
        add_labels: list[str] | None = None,
        remove_labels: list[str] | None = None,
        priority: int | str | None = None,
        cycle: str | int | None = None,
        milestone: str | None = None,
    ) -> dict[str, Any]:
        """Edit an existing Linear issue (title, body, labels, priority, cycle, or milestone)."""
        node = self._fetch_issue_node(number)
        inp: dict[str, Any] = {}
        if title is not None:
            inp["title"] = title
        if body is not None:
            inp["description"] = body
        raw_priority = node.get("priority")
        current_priority = raw_priority if isinstance(raw_priority, int) and not isinstance(raw_priority, bool) else None
        prev_labels = label_names_from_node(node)
        merged = (
            merge_label_names(node, labels=labels, add_labels=add_labels, remove_labels=remove_labels)
            if (labels is not None or add_labels or remove_labels)
            else None
        )
        self._apply_issue_options(
            inp,
            label_names=merged,
            previous_labels=prev_labels,
            current_priority=current_priority,
            replace_labels=labels is not None,
            added_labels=add_labels,
            removed_labels=remove_labels,
            priority=priority,
            cycle=cycle,
            milestone=milestone,
        )
        if not inp:
            raise ValueError("edit_issue requires at least one field to update")
        data = self._graphql(UPDATE_ISSUE_MUTATION, {"id": node["id"], "input": inp})
        updated = _extract_conn(data, "issueUpdate")
        if not updated.get("success") or not isinstance(updated.get("issue"), Mapping):
            raise TrackerError("Linear issueUpdate mutation did not succeed")
        return self._normalize_issue(updated["issue"], include_relations=False, include_children=False)

    def comment_issue(self, number: int | str, body: str) -> dict[str, Any]:
        """Add a Markdown comment to a Linear issue."""
        if not isinstance(body, str):
            raise TypeError("comment body must be a string")
        node = self._fetch_issue_node(number)
        data = self._graphql(CREATE_COMMENT_MUTATION, {"input": {"issueId": node["id"], "body": body}})
        created = _extract_conn(data, "commentCreate")
        comment = created.get("comment")
        if not created.get("success") or not isinstance(comment, Mapping):
            raise TrackerError("Linear commentCreate mutation did not succeed")
        num = positive_int(node.get("number")) or 0
        key = node.get("identifier") or f"{self._require_team().get('key', '')}-{num}"
        return {
            "key": key,
            "number": num,
            "id": comment.get("id"),
            "body": comment.get("body", body),
            "createdAt": comment.get("createdAt"),
            "url": comment.get("url") or node.get("url"),
        }

    def close_issue(
        self,
        number: int | str,
        *,
        reason: str | None = None,
        comment: str | None = None,
    ) -> dict[str, Any]:
        """Transition a Linear issue to `done` or `canceled`, then post any optional comment."""
        norm_reason = "completed"
        if reason is not None:
            low = reason.strip().lower()
            if low not in ALLOWED_CLOSE_REASONS:
                raise ValueError(f"invalid close reason {reason!r} (expected one of {', '.join(sorted(ALLOWED_CLOSE_REASONS))})")
            norm_reason = "not_planned" if low in ("not planned", "not_planned") else "completed"
        node = self._fetch_issue_node(number)
        target_state = self._resolve_target_state("canceled" if norm_reason == "not_planned" else "done")
        data = self._graphql(UPDATE_ISSUE_MUTATION, {"id": node["id"], "input": {"stateId": target_state["id"]}})
        updated = _extract_conn(data, "issueUpdate")
        if not updated.get("success"):
            raise TrackerError(f"Linear issueUpdate failed while closing {node.get('identifier')!r}")
        if comment is not None:
            self.comment_issue(node["number"], comment)
        num = positive_int(node.get("number")) or 0
        return {
            "key": node.get("identifier") or f"{self._require_team().get('key', '')}-{num}",
            "number": num,
            "state": "CLOSED",
            "rawState": target_state.get("name"),
            "stateReason": norm_reason,
        }

    def reopen_issue(self, number: int | str, *, comment: str | None = None) -> dict[str, Any]:
        """Transition a closed Linear issue back to an open workflow state."""
        node = self._fetch_issue_node(number)
        target_state = self._resolve_target_state("open")
        data = self._graphql(UPDATE_ISSUE_MUTATION, {"id": node["id"], "input": {"stateId": target_state["id"]}})
        updated = _extract_conn(data, "issueUpdate")
        if not updated.get("success"):
            raise TrackerError(f"Linear issueUpdate failed while reopening {node.get('identifier')!r}")
        if comment is not None:
            self.comment_issue(node["number"], comment)
        num = positive_int(node.get("number")) or 0
        return {
            "key": node.get("identifier") or f"{self._require_team().get('key', '')}-{num}",
            "number": num,
            "state": "OPEN",
            "rawState": target_state.get("name"),
            "stateReason": "REOPENED",
        }

    def list_labels(self) -> list[dict[str, Any]]:
        """List all labels for the configured Linear team."""
        return [
            {
                "id": row.get("id"),
                "name": row["name"],
                "color": row.get("color"),
                "description": row.get("description") or "",
            }
            for row in self._load_labels(refresh=True)
            if isinstance(row.get("name"), str)
        ]

    def create_label(
        self,
        name: str,
        *,
        color: str | None = None,
        description: str | None = None,
    ) -> dict[str, Any]:
        """Create a team label via `issueLabelCreate`."""
        if not isinstance(name, str) or not name.strip():
            raise ValueError("label name must be non-empty")
        team = self._require_team()
        inp: dict[str, Any] = {"name": name.strip(), "teamId": team["id"]}
        if color is not None:
            inp["color"] = color if color.startswith("#") else f"#{color}"
        if description is not None:
            inp["description"] = description
        data = self._graphql(CREATE_LABEL_MUTATION, {"input": inp})
        created = _extract_conn(data, "issueLabelCreate")
        lbl = created.get("issueLabel")
        if not created.get("success") or not isinstance(lbl, Mapping):
            raise TrackerError(f"Linear issueLabelCreate failed for {name!r}")
        self._labels_cache = None
        return {
            "id": lbl.get("id"),
            "name": lbl.get("name", name.strip()),
            "color": lbl.get("color"),
            "description": lbl.get("description") or "",
        }

    def label_events(self, number: int | str) -> list[dict[str, Any]]:
        """Return normalized label add/remove events from paginated `issue.history`."""
        node = self._fetch_issue_node(number)
        return extract_label_events(self._fetch_history(node["id"]))

    def reopen_events(self, number: int | str) -> list[dict[str, Any]]:
        """Return closed -> open transitions from paginated `issue.history`."""
        node = self._fetch_issue_node(number)
        return extract_reopen_events(self._fetch_history(node["id"]))

    def search_issues(self, query: str, *, limit: int | None = None) -> list[dict[str, Any]]:
        """Search team issues across all states by title or description."""
        if not isinstance(query, str) or not query.strip():
            raise ValueError("search query must be a non-empty string")
        if limit is not None and (isinstance(limit, bool) or not isinstance(limit, int) or limit <= 0):
            raise ValueError(f"invalid limit {limit!r}: expected a positive integer")
        team = self._require_team()
        rows = self._graphql_paginate(
            TEAM_ISSUES_QUERY,
            {"teamId": team["id"], "filter": self._issue_filter(state="all", query=query.strip())},
            lambda d: _extract_conn(d, "team", "issues"),
            limit=limit,
        )
        return [self._normalize_issue(row) for row in rows]

    def edit_history(self, number: int | str) -> list[dict[str, Any]]:
        """Linear does not expose comment/body edit history for approvals."""
        raise UnsupportedCapabilityError("LinearTracker does not support edit_history")

    def attach_subissues(self, parent: int | str, children: list[int | str]) -> dict[str, Any]:
        """Link child issues under `parent` via `issueUpdate(parentId: ...)`."""
        parent_node = self._fetch_issue_node(parent)
        parent_id = parent_node["id"]
        parent_key = parent_node.get("identifier") or str(parent_node.get("number"))
        attached: list[str] = []
        for child in children:
            child_node = self._fetch_issue_node(child)
            data = self._graphql(UPDATE_ISSUE_MUTATION, {"id": child_node["id"], "input": {"parentId": parent_id}})
            updated = _extract_conn(data, "issueUpdate")
            if not updated.get("success"):
                raise TrackerError(f"Linear issueUpdate failed linking {child_node.get('identifier')!r} under {parent_key!r}")
            attached.append(child_node.get("identifier") or str(child_node.get("number")))
        return {"parent": parent_key, "attached": attached}

    def rate_limit(self) -> dict[str, Any]:
        """Return latest Linear rate-limit headers (probing `viewer` if none recorded yet)."""
        if self._last_rate_limit is None:
            self._graphql(VIEWER_QUERY)
        return dict(self._last_rate_limit or {"remaining": None, "limit": None, "resetAt": None, "resetEpoch": None, "retryAfter": None})

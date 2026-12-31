# SPDX-License-Identifier: Apache-2.0
"""Configuration, JQL validation, error parsing, and pure helpers for the Jira Tracker driver."""
from __future__ import annotations

import json
import re
import urllib.parse
from collections.abc import Mapping, Sequence
from typing import Any

from ..forge.github import parse_number
from . import auth
from .azdo_config import parse_base_url

DEFAULT_TIMEOUT = 30
PAGE_SIZE = 50
DEFAULT_ISSUE_TYPE = "Task"

_PROJECT_KEY_RE = re.compile(r"^[A-Z][A-Z0-9_]*$")
_ISSUE_KEY_RE = re.compile(r"^([A-Za-z][A-Za-z0-9_]*)-([1-9][0-9]*)$")
_ORDER_BY_RE = re.compile(r"\border\s+by\b", re.IGNORECASE)
_CANCELED_NAMES = frozenset({"canceled", "cancelled", "won't do", "won't fix", "rejected", "declined"})
_DONE_NAMES = frozenset({"done", "closed", "resolved", "complete", "completed"})
_OPEN_NAMES = frozenset({"reopen", "reopened", "open", "to do", "backlog", "selected for development"})
_SEARCH_FIELDS = [
    "summary", "description", "status", "labels", "created", "updated",
    "creator", "reporter", "issuelinks", "subtasks", "parent",
]


def parse_jira_endpoint(raw_host: str | None) -> tuple[str, str, bool]:
    """Return `(display_host, base_url, is_cloud_host)` validating HTTPS (or loopback HTTP for tests)."""
    if not isinstance(raw_host, str) or not raw_host.strip():
        raise ValueError("Jira host is required; set tracker.host in .conveyor/project.json")
    display_host, base_url = parse_base_url(raw_host)
    hostname = (urllib.parse.urlsplit(base_url).hostname or "").lower()
    is_cloud_host = hostname == "atlassian.net" or hostname.endswith(".atlassian.net")
    return display_host, base_url, is_cloud_host


def validate_project_key(raw: object) -> str:
    """Validate a Jira project key (uppercase letters, digits, underscores; starting with a letter)."""
    if not isinstance(raw, str) or not raw.strip():
        raise ValueError("Jira project key is required; set tracker.project in .conveyor/project.json")
    clean = raw.strip()
    if not _PROJECT_KEY_RE.fullmatch(clean):
        raise ValueError(
            f"invalid Jira project key {raw!r}: expected uppercase letters, digits, or underscores starting with a letter"
        )
    return clean


def _strip_jql_quotes(clause: str) -> str:
    out: list[str] = []
    i = 0
    n = len(clause)
    in_quote: str | None = None
    while i < n:
        ch = clause[i]
        if in_quote is not None:
            if ch == "\\" and i + 1 < n:
                i += 2
                continue
            if ch == in_quote:
                if i + 1 < n and clause[i + 1] == in_quote:
                    i += 2
                    continue
                in_quote = None
            out.append(" ")
            i += 1
        elif ch in ("'", '"'):
            in_quote = ch
            out.append(" ")
            i += 1
        else:
            out.append(ch)
            i += 1
    if in_quote is not None:
        raise ValueError("invalid tracker.queueFilter: unclosed string quote in JQL clause")
    return "".join(out)


def validate_queue_filter(raw: object) -> tuple[str | None, str | None]:
    """Validate `tracker.queueFilter` as either a saved numeric filter ID or a JQL clause."""
    if raw is None:
        return None, None
    if not isinstance(raw, str):
        raise TypeError(f"invalid tracker.queueFilter {raw!r}: expected a filter ID or JQL clause string")
    if auth._has_ctrl(raw):
        raise ValueError("invalid tracker.queueFilter: control characters are not allowed")
    clean = raw.strip()
    if not clean:
        return None, None
    if clean.isascii() and clean.isdigit():
        if int(clean) <= 0:
            raise ValueError(f"invalid tracker.queueFilter {raw!r}: saved filter ID must be positive")
        return "filter_id", clean
    unquoted = _strip_jql_quotes(clean)
    depth = 0
    for ch in unquoted:
        if ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
            if depth < 0:
                raise ValueError("invalid tracker.queueFilter: unbalanced parentheses in JQL clause")
    if depth != 0:
        raise ValueError("invalid tracker.queueFilter: unbalanced parentheses in JQL clause")
    if _ORDER_BY_RE.search(unquoted):
        raise ValueError("invalid tracker.queueFilter: ORDER BY is not allowed in JQL clause")
    return "jql", clean


def _jql_quote(value: str) -> str:
    escaped = value.replace("\\", "\\\\").replace('"', '\\"')
    return f'"{escaped}"'


def build_jql(
    project: str,
    *,
    state: str = "open",
    queue_filter: str | None = None,
    labels: Sequence[str] | None = None,
    query: str | None = None,
    use_queue_filter: bool = True,
) -> str:
    """Build a project-scoped JQL query string."""
    parts = [f"project = {_jql_quote(project)}"]
    if state == "open":
        if use_queue_filter and queue_filter is not None:
            kind, val = validate_queue_filter(queue_filter)
            if kind == "filter_id":
                parts.append(f"filter = {val}")
            elif kind == "jql":
                parts.append(f"({val})")
        parts.append("statusCategory != Done")
    elif state == "closed":
        parts.append("statusCategory = Done")
    if labels:
        for lb in labels:
            if lb:
                parts.append(f"labels = {_jql_quote(lb)}")
    if query:
        esc = _jql_quote(query)
        parts.append(f"(summary ~ {esc} OR description ~ {esc})")
    return " AND ".join(parts)


def parse_issue_ref(ref: int | str, project_key: str) -> int:
    """Parse an integer, `#N`, or `PROJ-N` reference, verifying the project prefix."""
    if isinstance(ref, str):
        stripped = ref.strip()
        match = _ISSUE_KEY_RE.fullmatch(stripped)
        if match:
            prefix, num_s = match.group(1), match.group(2)
            if project_key and prefix.upper() != project_key.upper():
                raise ValueError(
                    f"issue key {stripped!r} belongs to project {prefix.upper()!r}, expected {project_key.upper()!r}"
                )
            return int(num_s)
    return parse_number(ref, "issue number")


def _actor_obj(raw: object) -> dict[str, Any] | None:
    if not isinstance(raw, Mapping):
        return None
    login = next(
        (raw[k].strip() for k in ("displayName", "name", "emailAddress", "accountId")
         if isinstance(raw.get(k), str) and raw[k].strip()),
        None,
    )
    if login is None:
        return None
    out: dict[str, Any] = {"login": login}
    for src, dst in (("displayName", "name"), ("emailAddress", "email"), ("accountId", "id")):
        val = raw.get(src)
        if isinstance(val, str) and val.strip():
            out[dst] = val.strip()
    return out


def _actor_ids(raw: object) -> set[str]:
    if not isinstance(raw, Mapping):
        return set()
    return {
        raw[k].strip().lower()
        for k in ("displayName", "name", "emailAddress", "accountId")
        if isinstance(raw.get(k), str) and raw[k].strip()
    }


def _status_category_key(status_obj: object) -> str:
    if not isinstance(status_obj, Mapping):
        return ""
    cat = status_obj.get("statusCategory")
    key = cat.get("key") if isinstance(cat, Mapping) else None
    return key.lower() if isinstance(key, str) else ""


def _parse_jira_error(payload: str, code: int, reason: str | None) -> str:
    parts: list[str] = []
    if payload:
        try:
            parsed = json.loads(payload)
        except ValueError:
            parsed = None
        if isinstance(parsed, Mapping):
            err_msgs = parsed.get("errorMessages")
            if isinstance(err_msgs, list):
                parts.extend(str(m).strip() for m in err_msgs if str(m).strip())
            field_errs = parsed.get("errors")
            if isinstance(field_errs, Mapping):
                parts.extend(f"{k}: {str(v).strip()}" for k, v in field_errs.items() if str(v).strip())
            if not parts and isinstance(parsed.get("message"), str) and parsed["message"].strip():
                parts.append(parsed["message"].strip())
    if parts:
        return f"HTTP {code}: {'; '.join(parts)}"[:400]
    return f"HTTP {code}: {reason}"[:400] if reason else f"HTTP {code}"


def _collect_pack_labels(pack: Mapping[str, Any]) -> list[str]:
    labels_cfg = pack.get("labels")
    if not isinstance(labels_cfg, Mapping):
        return []
    found: list[str] = []
    for key in ("built", "followup", "type", "areaPrefix"):
        val = labels_cfg.get(key)
        if isinstance(val, str) and val:
            found.append(val)
    for key in ("priorities", "nonProductAreas"):
        arr = labels_cfg.get(key)
        if isinstance(arr, list):
            found.extend(x for x in arr if isinstance(x, str) and x)
    area_paths = labels_cfg.get("areaPaths")
    if isinstance(area_paths, Mapping):
        other = area_paths.get("other")
        if isinstance(other, str) and other:
            found.append(other)
        paths = area_paths.get("paths")
        if isinstance(paths, Mapping):
            found.extend(v for v in paths.values() if isinstance(v, str) and v)
    return found


def _validate_labels_no_spaces(labels: Sequence[str] | None) -> None:
    if not labels:
        return
    bad = [lb for lb in labels if isinstance(lb, str) and any(ch.isspace() for ch in lb)]
    if bad:
        raise ValueError(f"Jira labels must not contain spaces: {', '.join(bad)}")

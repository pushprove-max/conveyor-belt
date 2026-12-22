# SPDX-License-Identifier: Apache-2.0
"""Configuration, GraphQL queries, and pure normalization helpers for the Linear Tracker driver."""
from __future__ import annotations

import re
import time
from collections.abc import Mapping
from typing import Any

from .. import local_checkout
from ..forge.github import parse_number
from ..forge.slug import RemoteSlug, parse_remote
from ..snapshot.cards import needs as parse_depends_on
from . import auth
from .azdo_config import _parse_int_header, parse_base_url
from .base import TrackerError, positive_int

DEFAULT_LINEAR_HOST = "api.linear.app"
DEFAULT_TIMEOUT = 30
PAGE_SIZE = 100
DEFAULT_LABEL_COLOR = "#6b7280"

OPEN_STATE_TYPES = frozenset({"triage", "backlog", "unstarted", "started"})
CLOSED_STATE_TYPES = frozenset({"completed", "canceled"})
OPEN_STATE_PREFERENCE = ("unstarted", "backlog", "triage", "started")
ALLOWED_ISSUE_STATES = frozenset({"open", "closed", "all"})
ALLOWED_CLOSE_REASONS = frozenset({"completed", "not planned", "not_planned"})
ALLOWED_FORGE_MODES = frozenset({"auto", "same", "none"})
SUPPORTED_FORGE_PROVIDERS = frozenset({"github", "gitlab", "azure-devops"})
ALLOWED_STATE_MAP_KEYS = frozenset({"done", "canceled"})

# Linear priority ints: 1=Urgent, 2=High, 3=Medium, 4=Low, 0=No priority.
PRIORITY_TO_LABEL: dict[int, str] = {1: "P0", 2: "P1", 3: "P2", 4: "P3"}
LABEL_TO_PRIORITY: dict[str, int] = {v.lower(): k for k, v in PRIORITY_TO_LABEL.items()}
_MS_EPOCH_THRESHOLD = 10_000_000_000
_ISSUE_KEY_RE = re.compile(r"^([A-Za-z][A-Za-z0-9]*)-([1-9][0-9]*)$")

VIEWER_QUERY = "query { viewer { id name email displayName } }"

TEAMS_QUERY = """query($first: Int!, $after: String) {
  teams(first: $first, after: $after) {
    nodes { id key name }
    pageInfo { hasNextPage endCursor }
  }
}"""

TEAM_STATES_QUERY = """query($teamId: String!, $first: Int!, $after: String) {
  team(id: $teamId) {
    states(first: $first, after: $after) {
      nodes { id name type position }
      pageInfo { hasNextPage endCursor }
    }
  }
}"""

TEAM_LABELS_QUERY = """query($teamId: String!, $first: Int!, $after: String) {
  team(id: $teamId) {
    labels(first: $first, after: $after) {
      nodes { id name color description }
      pageInfo { hasNextPage endCursor }
    }
  }
}"""

TEAM_PROJECTS_QUERY = """query($teamId: String!, $first: Int!, $after: String) {
  team(id: $teamId) {
    projects(first: $first, after: $after) {
      nodes { id name slugId state }
      pageInfo { hasNextPage endCursor }
    }
  }
}"""

TEAM_CYCLES_QUERY = """query($teamId: String!, $first: Int!, $after: String) {
  team(id: $teamId) {
    cycles(first: $first, after: $after) {
      nodes { id number name }
      pageInfo { hasNextPage endCursor }
    }
  }
}"""

PROJECT_MILESTONES_QUERY = """query($projectId: String!, $first: Int!, $after: String) {
  project(id: $projectId) {
    projectMilestones(first: $first, after: $after) {
      nodes { id name }
      pageInfo { hasNextPage endCursor }
    }
  }
}"""

_ISSUE_CORE_FIELDS = """
  id
  number
  identifier
  title
  description
  url
  priority
  createdAt
  updatedAt
  state { id name type }
  creator { id name email displayName }
  labels(first: 100) { nodes { id name color description } }
  project { id name slugId }
  projectMilestone { id name }
  cycle { id number name }
  parent { id number identifier team { id key } }
"""

TEAM_ISSUES_QUERY = (
    """query($teamId: String!, $filter: IssueFilter, $first: Int!, $after: String) {
  team(id: $teamId) {
    issues(filter: $filter, first: $first, after: $after) {
      nodes {"""
    + _ISSUE_CORE_FIELDS
    + """
      }
      pageInfo { hasNextPage endCursor }
    }
  }
}"""
)

ISSUE_BY_ID_QUERY = (
    """query($id: String!) {
  issue(id: $id) {"""
    + _ISSUE_CORE_FIELDS
    + """
  }
}"""
)

ISSUE_COMMENTS_QUERY = """query($id: String!, $first: Int!, $after: String) {
  issue(id: $id) {
    comments(first: $first, after: $after) {
      nodes {
        id
        body
        createdAt
        updatedAt
        url
        user { id name email displayName }
      }
      pageInfo { hasNextPage endCursor }
    }
  }
}"""

ISSUE_HISTORY_QUERY = """query($id: String!, $first: Int!, $after: String) {
  issue(id: $id) {
    history(first: $first, after: $after) {
      nodes {
        id
        createdAt
        actor { id name email displayName }
        fromState { id name type }
        toState { id name type }
        addedLabels { id name }
        removedLabels { id name }
      }
      pageInfo { hasNextPage endCursor }
    }
  }
}"""

ISSUE_CHILDREN_QUERY = """query($id: String!, $first: Int!, $after: String) {
  issue(id: $id) {
    children(first: $first, after: $after) {
      nodes {
        id
        number
        identifier
        state { id name type }
        team { id key }
      }
      pageInfo { hasNextPage endCursor }
    }
  }
}"""

ISSUE_RELATIONS_QUERY = """query($id: String!, $first: Int!, $after: String) {
  issue(id: $id) {
    relations(first: $first, after: $after) {
      nodes {
        id
        type
        relatedIssue { id number identifier state { type } team { id key } }
      }
      pageInfo { hasNextPage endCursor }
    }
  }
}"""

ISSUE_INVERSE_RELATIONS_QUERY = """query($id: String!, $first: Int!, $after: String) {
  issue(id: $id) {
    inverseRelations(first: $first, after: $after) {
      nodes {
        id
        type
        issue { id number identifier state { type } team { id key } }
      }
      pageInfo { hasNextPage endCursor }
    }
  }
}"""

CREATE_ISSUE_MUTATION = (
    """mutation($input: IssueCreateInput!) {
  issueCreate(input: $input) {
    success
    issue {"""
    + _ISSUE_CORE_FIELDS
    + """
    }
  }
}"""
)

UPDATE_ISSUE_MUTATION = (
    """mutation($id: String!, $input: IssueUpdateInput!) {
  issueUpdate(id: $id, input: $input) {
    success
    issue {"""
    + _ISSUE_CORE_FIELDS
    + """
    }
  }
}"""
)

CREATE_COMMENT_MUTATION = """mutation($input: CommentCreateInput!) {
  commentCreate(input: $input) {
    success
    comment {
      id
      body
      createdAt
      url
    }
  }
}"""

CREATE_LABEL_MUTATION = """mutation($input: IssueLabelCreateInput!) {
  issueLabelCreate(input: $input) {
    success
    issueLabel { id name color description }
  }
}"""


def _extract_conn(data: Mapping[str, Any], *path: str) -> Mapping[str, Any]:
    cur: Any = data
    for key in path:
        if not isinstance(cur, Mapping):
            raise TrackerError(f"Linear GraphQL response missing {'.'.join(path)}")
        cur = cur.get(key)
    if not isinstance(cur, Mapping):
        raise TrackerError(f"Linear GraphQL response missing {'.'.join(path)}")
    return cur


def parse_linear_endpoint(raw_host: str | None) -> tuple[str, str, str]:
    """Return `(display_host, base_url, graphql_url)` validating HTTPS (or loopback HTTP for tests)."""
    target = raw_host.strip() if isinstance(raw_host, str) and raw_host.strip() else DEFAULT_LINEAR_HOST
    display_host, base_url = parse_base_url(target)
    if base_url.endswith("/graphql"):
        graphql_url = base_url
        base_url = base_url.removesuffix("/graphql")
        display_host = display_host.removesuffix("/graphql")
    else:
        graphql_url = f"{base_url}/graphql"
    return display_host, base_url, graphql_url


def resolve_state_map(raw: object) -> dict[str, str]:
    """Validate optional `tracker.stateMap` for Linear (keys: `done`, `canceled`)."""
    if raw is None:
        return {}
    if not isinstance(raw, Mapping):
        raise TypeError(f"invalid tracker.stateMap {raw!r}: expected an object")
    extra = set(raw) - ALLOWED_STATE_MAP_KEYS
    if extra:
        allowed = ", ".join(sorted(ALLOWED_STATE_MAP_KEYS))
        raise ValueError(f"invalid tracker.stateMap key(s): {', '.join(sorted(map(str, extra)))} (allowed: {allowed})")
    out: dict[str, str] = {}
    for key in ("done", "canceled"):
        if key not in raw:
            continue
        val = raw[key]
        if not isinstance(val, str) or not val.strip() or auth._has_ctrl(val):
            raise ValueError(f"invalid tracker.stateMap.{key} {val!r}: expected a non-empty string")
        out[key] = val.strip()
    return out


def validate_forge_mode(raw: object) -> str:
    """Validate optional `tracker.forge` mode for Linear ('auto', 'same', or 'none')."""
    if raw is None:
        return "auto"
    if not isinstance(raw, str) or raw not in ALLOWED_FORGE_MODES:
        allowed = ", ".join(sorted(ALLOWED_FORGE_MODES))
        raise ValueError(f"invalid tracker.forge {raw!r} (expected one of {allowed})")
    return raw


def parse_paired_forge_url(url: str, remote: str = "origin") -> RemoteSlug:
    """Validate and parse a remote URL as a supported paired Git forge for Linear."""
    eff_remote = remote or "origin"
    parsed = parse_remote(url)
    if parsed is None:
        raise TrackerError(f"could not parse git remote {eff_remote!r}; set tracker.forge=none or use a supported remote URL")
    if parsed.provider not in SUPPORTED_FORGE_PROVIDERS:
        allowed = ", ".join(sorted(SUPPORTED_FORGE_PROVIDERS))
        raise TrackerError(
            f"unsupported forge provider {parsed.provider!r} for remote {eff_remote!r} "
            f"(supported: {allowed}); set tracker.forge=none"
        )
    return parsed


def resolve_paired_forge(remote: str = "origin", repo_root: str | None = None) -> tuple[str, RemoteSlug]:
    """Resolve and validate the paired Git forge coordinates for a Linear checkout."""
    root = repo_root or local_checkout._run(["git", "rev-parse", "--show-toplevel"])
    if not root:
        raise TrackerError("not inside a git repository; set tracker.forge=none or run in a checkout")
    eff_remote = remote or "origin"
    url = local_checkout._run(["git", "-C", root, "remote", "get-url", "--", eff_remote])
    if not url:
        raise TrackerError(f"git remote {eff_remote!r} not found; set tracker.forge=none or configure the remote")
    return root, parse_paired_forge_url(url, eff_remote)


def forge_pairing_check(
    mode: str,
    remote: str,
    *,
    repo_root: str | None = None,
    remote_url: str | None = None,
) -> dict[str, Any]:
    """Build the `forge` reach-check entry from a checkout or an explicit remote URL."""
    if mode == "none":
        return {"name": "forge", "ok": True, "mode": "none", "detail": "forge disabled (tracker.forge=none)"}
    eff_remote = remote or "origin"
    try:
        if remote_url is not None and repo_root is None:
            parsed = parse_paired_forge_url(remote_url, eff_remote)
        else:
            _root, parsed = resolve_paired_forge(eff_remote, repo_root)
    except TrackerError as err:
        return {"name": "forge", "ok": False, "mode": mode, "remote": eff_remote, "detail": str(err)}
    return {
        "name": "forge",
        "ok": True,
        "mode": mode,
        "remote": eff_remote,
        "provider": parsed.provider,
        "host": parsed.host,
        "slug": parsed.slug,
        "detail": f"paired {parsed.provider} forge ({parsed.host}/{parsed.slug}) via remote {eff_remote}",
    }


def validate_opt_text(raw: object, field: str) -> str | None:
    """Validate an optional non-empty config string without control characters."""
    if raw is None:
        return None
    if not isinstance(raw, str) or not raw.strip() or auth._has_ctrl(raw):
        raise ValueError(f"invalid {field} {raw!r}: expected a non-empty string")
    return raw.strip()


def auth_header_value(token: str) -> str:
    """Format Linear Authorization header (raw API key, Bearer for OAuth tokens)."""
    if token.startswith("Bearer "):
        return token
    if token.startswith("lin_oauth_"):
        return f"Bearer {token}"
    return token


def actor_obj(raw: object) -> dict[str, Any] | None:
    """Normalize a Linear User object into `{login, name, email}` or None."""
    if not isinstance(raw, Mapping):
        return None
    login = next(
        (raw[k].strip() for k in ("displayName", "name", "email", "id") if isinstance(raw.get(k), str) and raw[k].strip()),
        None,
    )
    if login is None:
        return None
    out: dict[str, Any] = {"login": login}
    for key in ("name", "email", "id"):
        val = raw.get(key)
        if isinstance(val, str) and val.strip():
            out[key] = val.strip()
    return out


def actor_identifiers(raw: object) -> set[str]:
    """Return lowercased identifiers for owner matching against `pack.owners`."""
    if not isinstance(raw, Mapping):
        return set()
    return {
        raw[k].strip().lower()
        for k in ("displayName", "name", "email", "id", "login")
        if isinstance(raw.get(k), str) and raw[k].strip()
    }


def parse_issue_ref(ref: int | str, team_key: str) -> int:
    """Parse an integer, `#N`, or `TEAM-N` issue reference, verifying the team key prefix."""
    if isinstance(ref, str):
        stripped = ref.strip()
        match = _ISSUE_KEY_RE.fullmatch(stripped)
        if match:
            prefix, num_s = match.group(1), match.group(2)
            if team_key and prefix.upper() != team_key.upper():
                raise ValueError(f"issue key {stripped!r} belongs to team {prefix.upper()!r}, expected {team_key.upper()!r}")
            return int(num_s)
    return parse_number(ref, "issue number")


def normalize_priority_arg(raw: object) -> int:
    """Validate an explicit priority argument (0..4 int or 'P0'..'P3' string)."""
    if isinstance(raw, bool):
        raise TypeError(f"invalid priority {raw!r}: expected 0-4 or P0-P3")
    if isinstance(raw, int):
        if 0 <= raw <= 4:
            return raw
        raise ValueError(f"invalid priority {raw!r}: expected 0-4 or P0-P3")
    if isinstance(raw, str):
        low = raw.strip().lower()
        if low in LABEL_TO_PRIORITY:
            return LABEL_TO_PRIORITY[low]
    raise ValueError(f"invalid priority {raw!r}: expected 0-4 or P0-P3")


def priority_from_labels(labels: list[str]) -> int | None:
    """Return the highest-urgency Linear priority (1=P0 .. 4=P3) implied by labels, or None."""
    best: int | None = None
    for name in labels:
        mapped = LABEL_TO_PRIORITY.get(name.strip().lower())
        if mapped is not None and (best is None or mapped < best):
            best = mapped
    return best


def sync_priority_labels(labels: list[dict[str, Any]], priority: int | None) -> list[dict[str, Any]]:
    """Keep `P0`–`P3` labels aligned with Linear's `priority` field (Linear priority is authoritative)."""
    prio = priority if isinstance(priority, int) and not isinstance(priority, bool) else None
    mapped = PRIORITY_TO_LABEL.get(prio) if prio is not None else None
    prio_keys = set(LABEL_TO_PRIORITY)
    non_prio = [
        lb
        for lb in labels
        if not (isinstance(lb, Mapping) and isinstance(lb.get("name"), str) and lb["name"].strip().lower() in prio_keys)
    ]
    if mapped is None:
        return non_prio if prio == 0 else labels
    if len(labels) - len(non_prio) == 1:
        for lb in labels:
            if isinstance(lb, Mapping) and isinstance(lb.get("name"), str) and lb["name"].strip().lower() == mapped.lower():
                return labels
    return [*non_prio, {"name": mapped}]


def parse_rate_limit_headers(headers: Mapping[str, str]) -> dict[str, Any] | None:
    """Parse Linear rate-limit headers, converting `X-RateLimit-Requests-Reset` ms timestamps to seconds."""
    remaining = _parse_int_header(headers, "x-ratelimit-requests-remaining")
    if remaining is None:
        remaining = _parse_int_header(headers, "x-ratelimit-remaining")
    limit = _parse_int_header(headers, "x-ratelimit-requests-limit")
    if limit is None:
        limit = _parse_int_header(headers, "x-ratelimit-limit")
    raw_reset = _parse_int_header(headers, "x-ratelimit-requests-reset")
    if raw_reset is None:
        raw_reset = _parse_int_header(headers, "x-ratelimit-reset")
    retry_after = _parse_int_header(headers, "retry-after")
    if all(v is None for v in (remaining, limit, raw_reset, retry_after)):
        return None
    reset_epoch: int | None = None
    reset_at: str | None = None
    if raw_reset is not None:
        reset_epoch = raw_reset // 1000 if raw_reset >= _MS_EPOCH_THRESHOLD else raw_reset
        reset_at = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(reset_epoch))
    return {
        "remaining": remaining,
        "limit": limit,
        "resetAt": reset_at,
        "resetEpoch": reset_epoch,
        "retryAfter": retry_after,
    }


def _sorted_history(entries: list[dict[str, Any]]) -> list[dict[str, Any]]:
    return sorted(
        entries,
        key=lambda e: (e.get("createdAt") if isinstance(e.get("createdAt"), str) else "", str(e.get("id") or "")),
    )


def extract_label_events(history: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Convert Linear `issue.history` nodes into normalized LabeledEvent/UnlabeledEvent records."""
    events: list[dict[str, Any]] = []
    for entry in _sorted_history(history):
        created_at = entry.get("createdAt")
        actor = actor_obj(entry.get("actor"))
        for field, typename, event, action in (
            ("addedLabels", "LabeledEvent", "labeled", "add"),
            ("removedLabels", "UnlabeledEvent", "unlabeled", "remove"),
        ):
            raw_labels = entry.get(field)
            if not isinstance(raw_labels, list):
                continue
            for lbl in raw_labels:
                name = lbl.get("name") if isinstance(lbl, Mapping) else None
                if not isinstance(name, str) or not name:
                    continue
                events.append({
                    "__typename": typename,
                    "event": event,
                    "action": action,
                    "createdAt": created_at,
                    "actor": actor,
                    "label": {"name": name},
                })
    return events


def extract_reopen_events(history: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Return chronological closed -> open state transitions from Linear `issue.history`."""
    reopens: list[dict[str, Any]] = []
    for entry in _sorted_history(history):
        from_state = entry.get("fromState")
        to_state = entry.get("toState")
        if not isinstance(from_state, Mapping) or not isinstance(to_state, Mapping):
            continue
        from_type = from_state.get("type")
        to_type = to_state.get("type")
        if from_type in CLOSED_STATE_TYPES and to_type in OPEN_STATE_TYPES:
            reopens.append({
                "createdAt": entry.get("createdAt"),
                "actor": actor_obj(entry.get("actor")),
                "fromState": from_state.get("name"),
                "toState": to_state.get("name"),
            })
    return reopens


def is_reopened_by_history(history: list[dict[str, Any]]) -> bool:
    """Return True when the latest closed/open transition in `history` moved from closed to open."""
    last: str | None = None
    for entry in _sorted_history(history):
        from_state = entry.get("fromState")
        to_state = entry.get("toState")
        if not isinstance(from_state, Mapping) or not isinstance(to_state, Mapping):
            continue
        from_type = from_state.get("type")
        to_type = to_state.get("type")
        if from_type in CLOSED_STATE_TYPES and to_type in OPEN_STATE_TYPES:
            last = "reopened"
        elif from_type in OPEN_STATE_TYPES and to_type in CLOSED_STATE_TYPES:
            last = "closed"
    return last == "reopened"


def _relation_issue_entry(node: object, team_key: str) -> dict[str, Any] | None:
    if not isinstance(node, Mapping):
        return None
    num = positive_int(node.get("number"))
    key = node.get("identifier")
    if num is None or not isinstance(key, str) or not key:
        return None
    st = node.get("state")
    st_type = st.get("type") if isinstance(st, Mapping) else None
    team = node.get("team")
    node_team_key = team.get("key") if isinstance(team, Mapping) and isinstance(team.get("key"), str) else None
    same_team = bool(node_team_key and team_key and node_team_key.upper() == team_key.upper())
    return {
        "number": num,
        "key": key,
        "open": st_type in OPEN_STATE_TYPES,
        "sameTeam": same_team,
    }


def extract_relations(
    relations: list[dict[str, Any]],
    inverse_relations: list[dict[str, Any]],
    team_key: str,
) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    """Return `(blocked_by, blocks)` lists from paginated Linear `relations` and `inverseRelations`."""
    blocked_by: list[dict[str, Any]] = []
    blocks: list[dict[str, Any]] = []
    seen_blocked: set[str] = set()
    seen_blocks: set[str] = set()
    for rel in relations:
        rtype = rel.get("type")
        entry = _relation_issue_entry(rel.get("relatedIssue"), team_key)
        if entry is None:
            continue
        if rtype == "blocks" and entry["key"] not in seen_blocks:
            blocks.append(entry)
            seen_blocks.add(entry["key"])
        elif rtype == "blockedBy" and entry["key"] not in seen_blocked:
            blocked_by.append(entry)
            seen_blocked.add(entry["key"])
    for rel in inverse_relations:
        if rel.get("type") != "blocks":
            continue
        entry = _relation_issue_entry(rel.get("issue"), team_key)
        if entry is not None and entry["key"] not in seen_blocked:
            blocked_by.append(entry)
            seen_blocked.add(entry["key"])
    return blocked_by, blocks


def merge_depends_on_body(body: str, blocked_by: list[dict[str, Any]]) -> str:
    """Append `Depends on: #<n>` lines for same-team native blockers absent from existing body lines."""
    existing_nums, _far = parse_depends_on(body)
    existing = set(existing_nums)
    missing = [
        item["number"]
        for item in blocked_by
        if item.get("sameTeam") and isinstance(item.get("number"), int) and item["number"] not in existing
    ]
    if not missing:
        return body
    seen: set[int] = set()
    lines: list[str] = []
    for num in missing:
        if num in seen:
            continue
        seen.add(num)
        lines.append(f"Depends on: #{num}")
    block = "\n".join(lines)
    if not body:
        return block
    sep = "\n" if body.endswith("\n") else "\n\n"
    return f"{body}{sep}{block}"


def normalize_state(raw: Mapping[str, Any], history: list[dict[str, Any]] | None) -> tuple[str, str | None, str | None]:
    """Return `(state, raw_state_name, state_reason)` from a Linear issue node and optional history."""
    state_raw = raw.get("state")
    state_obj = state_raw if isinstance(state_raw, Mapping) else {}
    state_type_raw = state_obj.get("type")
    state_type = state_type_raw if isinstance(state_type_raw, str) else ""
    state_name_raw = state_obj.get("name")
    state_name = state_name_raw if isinstance(state_name_raw, str) else None
    is_open = state_type in OPEN_STATE_TYPES
    if not is_open:
        return "CLOSED", state_name, ("NOT_PLANNED" if state_type == "canceled" else "COMPLETED")
    reason = "REOPENED" if (history is not None and is_reopened_by_history(history)) else None
    return "OPEN", state_name, reason


def normalize_issue_labels(raw: Mapping[str, Any], *, sync_priority: bool) -> tuple[list[dict[str, Any]], int]:
    """Return `(labels, priority_int)` applying bidirectional priority label sync when enabled."""
    labels_conn = raw.get("labels")
    label_nodes = labels_conn.get("nodes") if isinstance(labels_conn, Mapping) else []
    labels = [
        {"name": lb["name"]}
        for lb in (label_nodes if isinstance(label_nodes, list) else [])
        if isinstance(lb, Mapping) and isinstance(lb.get("name"), str) and lb["name"]
    ]
    raw_priority = raw.get("priority")
    prio = raw_priority if isinstance(raw_priority, int) and not isinstance(raw_priority, bool) else 0
    if sync_priority:
        labels = sync_priority_labels(labels, prio if isinstance(raw_priority, int) else None)
    return labels, prio


def normalize_issue_meta(raw: Mapping[str, Any], team_key: str) -> tuple[dict[str, Any] | None, dict[str, Any] | None, int | None]:
    """Return `(milestone, cycle, umbrella)` extracted from a Linear issue node."""
    ms = raw.get("projectMilestone")
    milestone = {"title": ms["name"], "id": ms.get("id")} if isinstance(ms, Mapping) and isinstance(ms.get("name"), str) else None
    cyc = raw.get("cycle")
    cycle = (
        {"id": cyc.get("id"), "number": cyc.get("number"), "name": cyc.get("name")}
        if isinstance(cyc, Mapping) and cyc.get("id")
        else None
    )
    umbrella: int | None = None
    parent = raw.get("parent")
    if isinstance(parent, Mapping):
        p_num = positive_int(parent.get("number"))
        p_team = parent.get("team")
        p_team_key_raw = p_team.get("key") if isinstance(p_team, Mapping) else None
        p_team_key = p_team_key_raw if isinstance(p_team_key_raw, str) else ""
        if p_num is not None and (not p_team_key or p_team_key.upper() == team_key.upper()):
            umbrella = p_num
    return milestone, cycle, umbrella


def normalize_children(children: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Convert Linear child issue nodes into Conveyor `parts` entries."""
    parts: list[dict[str, Any]] = []
    for child in children:
        c_num = positive_int(child.get("number"))
        c_key = child.get("identifier")
        if c_num is None or not isinstance(c_key, str) or not c_key:
            continue
        c_st = child.get("state")
        c_type = c_st.get("type") if isinstance(c_st, Mapping) else None
        parts.append({"ref": c_key, "number": c_num, "open": c_type in OPEN_STATE_TYPES})
    return parts


def label_names_from_node(node: Mapping[str, Any]) -> list[str]:
    """Return raw label names attached to a Linear issue node."""
    labels_conn = node.get("labels")
    cur_nodes = labels_conn.get("nodes") if isinstance(labels_conn, Mapping) else []
    return [
        lb["name"]
        for lb in (cur_nodes if isinstance(cur_nodes, list) else [])
        if isinstance(lb, Mapping) and isinstance(lb.get("name"), str)
    ]


def _priority_label_keys(labels: list[str] | None) -> set[str]:
    if not labels:
        return set()
    return {name.strip().lower() for name in labels if isinstance(name, str) and name.strip().lower() in LABEL_TO_PRIORITY}


def _removed_priority_update(
    removed_labels: list[str] | None,
    *,
    prev_keys: set[str],
    label_names: list[str],
    current_priority: int | None,
) -> int | None:
    removed_keys = _priority_label_keys(removed_labels)
    if not removed_keys:
        return None
    if current_priority is not None:
        current_label = PRIORITY_TO_LABEL.get(current_priority)
        return 0 if current_label is not None and current_label.lower() in removed_keys else None
    if removed_keys & prev_keys:
        mapped = priority_from_labels(label_names)
        return mapped if mapped is not None else 0
    return None


def resolve_priority_update(
    *,
    sync_priority: bool,
    priority: int | str | None,
    label_names: list[str] | None,
    previous_labels: list[str] | None = None,
    current_priority: int | None = None,
    replace_labels: bool = False,
    added_labels: list[str] | None = None,
    removed_labels: list[str] | None = None,
) -> int | None:
    """Return the Linear priority int to write (0 clears priority), or None to leave it unchanged."""
    if priority is not None:
        return normalize_priority_arg(priority)
    if not sync_priority or label_names is None:
        return None
    if previous_labels is None:
        return priority_from_labels(label_names)
    prev_keys = _priority_label_keys(previous_labels)
    next_keys = _priority_label_keys(label_names)
    if added_keys := _priority_label_keys(added_labels) & next_keys:
        return priority_from_labels(list(added_keys))
    if replace_labels and (new_keys := next_keys - prev_keys):
        return priority_from_labels(list(new_keys))
    rem_prio = _removed_priority_update(
        removed_labels, prev_keys=prev_keys, label_names=label_names, current_priority=current_priority,
    )
    if rem_prio is not None:
        return rem_prio
    if not replace_labels or prev_keys == next_keys:
        return None
    mapped = priority_from_labels(label_names)
    return mapped if mapped is not None else (0 if prev_keys else None)


def merge_label_names(
    node: Mapping[str, Any],
    *,
    labels: list[str] | None,
    add_labels: list[str] | None,
    remove_labels: list[str] | None,
) -> list[str]:
    """Compute final label name list from explicit replacement or add/remove deltas."""
    if labels is not None:
        merged = [x.strip() for x in labels if isinstance(x, str) and x.strip()]
    else:
        merged = label_names_from_node(node)
    seen = {x.lower() for x in merged}
    for x in add_labels or ():
        clean = x.strip()
        if clean and clean.lower() not in seen:
            merged.append(clean)
            seen.add(clean.lower())
    if remove_labels:
        drop = {x.strip().lower() for x in remove_labels if x.strip()}
        merged = [x for x in merged if x.lower() not in drop]
    return merged

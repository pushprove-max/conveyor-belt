# SPDX-License-Identifier: Apache-2.0
"""Configuration, URL validation, state mapping, and update parsing helpers for Azure DevOps Boards."""
from __future__ import annotations

import json
import re
import urllib.parse
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from typing import Any

from .. import local_checkout
from ..forge.slug import parse_remote

API_VERSION = "7.1"
COMMENTS_API_VERSION = "7.1-preview.4"
TAGS_API_VERSION = "7.1-preview.1"
DEFAULT_AZDO_HOST = "dev.azure.com"
DEFAULT_WORK_ITEM_TYPE = "Issue"
DEFAULT_MARKDOWN_FIELDS = ("System.Description",)
SENTINEL_CHANGED_DATE = "9999-01-01T00:00:00Z"

_LOOPBACK_HOSTS = frozenset({"127.0.0.1", "localhost", "::1"})
_MAX_FIELD_LEN = 253
_WORK_ITEM_URL_ID_RE = re.compile(r"/workitems/([0-9]+)(?:$|[/?#])", re.IGNORECASE)

# Match the process-template presets exposed by the Board UI (rules-tracker.js ADO_PRESETS).
STATE_MAP_PRESETS: dict[str, dict[str, str]] = {
    "Agile": {"open": "New, Active", "closed": "Closed", "notPlanned": "Removed"},
    "Basic": {"open": "To Do, Doing", "closed": "Done", "notPlanned": "Done"},
    "Scrum": {"open": "New, Approved, Committed", "closed": "Done", "notPlanned": "Removed"},
}
DEFAULT_STATE_MAP = STATE_MAP_PRESETS["Agile"]
_ALLOWED_STATE_MAP_KEYS = frozenset({"open", "closed", "notPlanned"})


def _has_ctrl(text: str) -> bool:
    return any(ord(c) < 0x20 or 0x7F <= ord(c) <= 0x9F for c in text)


def _wiql_escape(value: str) -> str:
    return value.replace("'", "''")


def _parse_int_header(headers: Mapping[str, str], name: str) -> int | None:
    raw = _parse_str_header(headers, name)
    return int(raw) if raw is not None and raw.isascii() and raw.isdigit() else None


def _parse_str_header(headers: Mapping[str, str], name: str) -> str | None:
    target = name.lower()
    for key, val in headers.items():
        if key.lower() == target:
            raw = val.strip()
            return raw or None
    return None


def _validate_segment(value: object, label: str) -> str:
    if not isinstance(value, str) or not value.strip():
        raise ValueError(f"invalid Azure DevOps {label} {value!r}: expected a non-empty string")
    clean = value.strip()
    if len(clean) > _MAX_FIELD_LEN or _has_ctrl(clean):
        raise ValueError(f"invalid Azure DevOps {label}: contains control characters or exceeds {_MAX_FIELD_LEN} chars")
    if clean in (".", "..") or any(ch in clean for ch in ("/", "\\", "?", "#")):
        raise ValueError(f"invalid Azure DevOps {label} {value!r}: must be a single path segment")
    return clean


def _validate_url_parts(raw_host: str, parsed: urllib.parse.SplitResult) -> tuple[str, str, int | None, str]:
    scheme = parsed.scheme.lower()
    if scheme not in ("https", "http"):
        raise ValueError(f"invalid Azure DevOps host {raw_host!r}: unsupported scheme {scheme!r}")
    if parsed.username is not None or parsed.password is not None or parsed.query or parsed.fragment:
        raise ValueError(f"invalid Azure DevOps host {raw_host!r}: userinfo, query, and fragment are not allowed")
    hostname = parsed.hostname
    if not hostname:
        raise ValueError(f"invalid Azure DevOps host {raw_host!r}: missing hostname")
    try:
        port = parsed.port
    except ValueError:
        raise ValueError(f"invalid Azure DevOps host {raw_host!r}: invalid port") from None
    low_host = hostname.lower()
    if scheme == "http" and low_host not in _LOOPBACK_HOSTS:
        raise ValueError(f"invalid Azure DevOps host {raw_host!r}: non-loopback Server URLs must use https://")
    parts = [p for p in parsed.path.rstrip("/").split("/") if p]
    if any(p in (".", "..") for p in parts):
        raise ValueError(f"invalid Azure DevOps host {raw_host!r}: path must not contain '.' or '..'")
    return scheme, low_host, port, ("/" + "/".join(parts)) if parts else ""


def parse_base_url(raw_host: str | None) -> tuple[str, str]:
    """Validate an Azure DevOps cloud or on-prem Server host/URL.

    Returns `(display_host, base_url)` without trailing slash. Non-loopback hosts must use HTTPS;
    loopback HTTP (`127.0.0.1`, `localhost`, `::1`) is allowed for local mocked integration tests.
    """
    if raw_host is None or raw_host == "":
        return DEFAULT_AZDO_HOST, f"https://{DEFAULT_AZDO_HOST}"
    if not isinstance(raw_host, str):
        raise TypeError(f"invalid Azure DevOps host {raw_host!r}: expected a hostname or URL string")
    text = raw_host.strip()
    if not text or _has_ctrl(text) or "\\" in text or any(c.isspace() for c in text):
        raise ValueError(f"invalid Azure DevOps host {raw_host!r}: contains whitespace, backslash, or control chars")
    parsed = urllib.parse.urlsplit(text if "://" in text else f"https://{text}")
    scheme, low_host, port, clean_path = _validate_url_parts(raw_host, parsed)
    host_part = f"[{low_host}]" if ":" in low_host else low_host
    default_port = 443 if scheme == "https" else 80
    netloc = f"{host_part}:{port}" if port is not None and port != default_port else host_part
    display_host = f"{netloc}{clean_path}"
    return display_host, f"{scheme}://{netloc}{clean_path}"


def validate_markdown_fields(raw: object) -> tuple[str, ...]:
    """Validate `tracker.markdownFields` against pack.schema.json (array of non-empty strings)."""
    if raw is None:
        return DEFAULT_MARKDOWN_FIELDS
    if isinstance(raw, (str, bytes, bool)) or not isinstance(raw, Sequence):
        raise TypeError(
            f"invalid tracker.markdownFields {raw!r}: expected an array of non-empty field names"
        )
    out: list[str] = []
    for item in raw:
        if not isinstance(item, str) or not item.strip() or _has_ctrl(item):
            raise ValueError(f"invalid tracker.markdownFields entry {item!r}: expected a non-empty string")
        name = item.strip()
        if name not in out:
            out.append(name)
    return tuple(out)


@dataclass(frozen=True)
class StateMap:
    """Resolved Azure DevOps workflow state mapping."""

    open_states: tuple[str, ...]
    closed_state: str
    not_planned_state: str
    preset: str | None = None

    def open_lower(self) -> frozenset[str]:
        return frozenset(s.lower() for s in self.open_states)

    def closed_lower(self) -> frozenset[str]:
        return frozenset({self.closed_state.lower(), self.not_planned_state.lower()})

    def all_states(self) -> tuple[str, ...]:
        seen: list[str] = []
        for st in (*self.open_states, self.closed_state, self.not_planned_state):
            if st not in seen:
                seen.append(st)
        return tuple(seen)

    def closed_states(self) -> tuple[str, ...]:
        if self.not_planned_state == self.closed_state:
            return (self.closed_state,)
        return (self.closed_state, self.not_planned_state)

    def is_open(self, raw_state: str | None) -> bool:
        return isinstance(raw_state, str) and raw_state.strip().lower() in self.open_lower()

    def is_closed(self, raw_state: str | None) -> bool:
        return isinstance(raw_state, str) and raw_state.strip().lower() in self.closed_lower()

    def to_dict(self) -> dict[str, str]:
        return {
            "open": ", ".join(self.open_states),
            "closed": self.closed_state,
            "notPlanned": self.not_planned_state,
        }


def resolve_state_map(raw: Mapping[str, Any] | None = None) -> StateMap:
    """Resolve `tracker.stateMap` with Agile defaults, validating keys and non-empty state names."""
    if raw is None:
        merged = dict(DEFAULT_STATE_MAP)
    elif not isinstance(raw, Mapping):
        raise ValueError(f"invalid tracker.stateMap {raw!r}: expected an object")
    else:
        extra = set(raw.keys()) - _ALLOWED_STATE_MAP_KEYS
        if extra:
            raise ValueError(
                f"invalid tracker.stateMap key(s): {', '.join(sorted(map(str, extra)))} "
                f"(expected subset of {', '.join(sorted(_ALLOWED_STATE_MAP_KEYS))})"
            )
        merged = dict(DEFAULT_STATE_MAP)
        for key, value in raw.items():
            if not isinstance(value, str) or not value.strip() or _has_ctrl(value):
                raise ValueError(f"invalid tracker.stateMap.{key} {value!r}: expected a non-empty string")
            merged[key] = value.strip()

    open_states: list[str] = []
    for part in merged["open"].split(","):
        st = part.strip()
        if st and st not in open_states:
            open_states.append(st)
    if not open_states:
        raise ValueError("invalid tracker.stateMap.open: expected at least one state name")
    closed_state = merged["closed"].strip()
    not_planned_state = merged["notPlanned"].strip()
    if not closed_state or not not_planned_state:
        raise ValueError("invalid tracker.stateMap: closed and notPlanned must be non-empty")

    as_dict = {"open": ", ".join(open_states), "closed": closed_state, "notPlanned": not_planned_state}
    preset = next((name for name, vals in STATE_MAP_PRESETS.items() if vals == as_dict), None)
    return StateMap(
        open_states=tuple(open_states),
        closed_state=closed_state,
        not_planned_state=not_planned_state,
        preset=preset,
    )


def detect_azdo_coords(
    *,
    remote: str = "origin",
    repo_root: str | None = None,
) -> dict[str, str] | None:
    """Detect Azure DevOps host, org, project, and repo from a git remote via `parse_remote`."""
    if not remote or remote.startswith("-") or local_checkout._has_control(remote):
        return None
    cmd = ["git"]
    if repo_root:
        cmd.extend(["-C", repo_root])
    cmd.extend(["remote", "get-url", "--", remote])
    url = local_checkout._run(cmd)
    if not url:
        return None
    parsed = parse_remote(url)
    if parsed is None or parsed.provider != "azure-devops":
        return None
    out: dict[str, str] = {"host": parsed.host}
    if parsed.org:
        out["org"] = parsed.org
    if parsed.project:
        out["project"] = parsed.project
    if parsed.repo:
        out["repo"] = parsed.repo
    return out


def parse_tags(raw: object) -> list[str]:
    """Split semicolon-delimited `System.Tags` into trimmed, non-empty, order-preserving names."""
    if not isinstance(raw, str) or not raw.strip():
        return []
    out: list[str] = []
    for part in raw.split(";"):
        tag = part.strip()
        if tag and tag not in out:
            out.append(tag)
    return out


def _iteration_leaf(path: object) -> str | None:
    if not isinstance(path, str) or not path.strip():
        return None
    parts = [p.strip() for p in path.split("\\") if p.strip()]
    return parts[-1] if parts else None


def _parse_work_item_id(url: object) -> int | None:
    if not isinstance(url, str):
        return None
    match = _WORK_ITEM_URL_ID_RE.search(url)
    if not match:
        return None
    num = int(match.group(1))
    return num if num > 0 else None


def _actor_identifiers(actor: object) -> list[str]:
    if isinstance(actor, str):
        val = actor.strip()
        return [val] if val else []
    if not isinstance(actor, Mapping):
        return []
    out: list[str] = []
    # Only trust immutable/directory-verified identifiers; displayName and mailAddress are user-editable.
    for key in ("uniqueName", "id"):
        val = actor.get(key)
        if isinstance(val, str) and val.strip():
            clean = val.strip()
            if clean not in out:
                out.append(clean)
    return out


def _actor_login(actor: object) -> str | None:
    ids = _actor_identifiers(actor)
    return ids[0] if ids else None


def _load_owners(explicit: Sequence[str] | None, env: Mapping[str, str]) -> frozenset[str]:
    names = [item.strip().lower() for item in (explicit or ()) if isinstance(item, str) and item.strip()]
    raw_env = env.get("PACKOWNERS", "")
    if raw_env:
        try:
            parsed = json.loads(raw_env)
        except ValueError:
            parsed = None
        if isinstance(parsed, list):
            names.extend(item.strip().lower() for item in parsed if isinstance(item, str) and item.strip())
    return frozenset(names)


def _parse_update_timestamp(update: Mapping[str, Any]) -> str | None:
    fields = update.get("fields")
    if isinstance(fields, Mapping):
        changed = fields.get("System.ChangedDate")
        if isinstance(changed, Mapping):
            new_val = changed.get("newValue")
            if isinstance(new_val, str) and new_val and new_val != SENTINEL_CHANGED_DATE:
                return new_val
    revised = update.get("revisedDate")
    if isinstance(revised, str) and revised and revised != SENTINEL_CHANGED_DATE:
        return revised
    return None


def parse_updates(
    updates: Sequence[Mapping[str, Any]],
    state_map: StateMap,
) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    """Parse `/wit/workitems/{id}/updates` into `(label_events, reopen_events)`."""
    ordered = sorted(
        (u for u in updates if isinstance(u, Mapping)),
        key=lambda u: (u.get("rev") or 0, u.get("id") or 0),
    )
    label_events: list[dict[str, Any]] = []
    reopen_events: list[dict[str, Any]] = []
    for upd in ordered:
        fields = upd.get("fields")
        if not isinstance(fields, Mapping):
            continue
        ts = _parse_update_timestamp(upd)
        login = _actor_login(upd.get("revisedBy"))
        actor = {"login": login} if login else None

        tags_diff = fields.get("System.Tags")
        if isinstance(tags_diff, Mapping):
            old_tags = parse_tags(tags_diff.get("oldValue"))
            new_tags = parse_tags(tags_diff.get("newValue"))
            old_set = {t.lower() for t in old_tags}
            new_set = {t.lower() for t in new_tags}
            for tag in new_tags:
                if tag.lower() not in old_set:
                    label_events.append({
                        "__typename": "LabeledEvent",
                        "event": "labeled",
                        "createdAt": ts,
                        "actor": actor,
                        "label": {"name": tag},
                    })
            for tag in old_tags:
                if tag.lower() not in new_set:
                    label_events.append({
                        "__typename": "UnlabeledEvent",
                        "event": "unlabeled",
                        "createdAt": ts,
                        "actor": actor,
                        "label": {"name": tag},
                    })

        state_diff = fields.get("System.State")
        if isinstance(state_diff, Mapping):
            old_state = state_diff.get("oldValue")
            new_state = state_diff.get("newValue")
            if state_map.is_closed(old_state) and state_map.is_open(new_state):
                reopen_events.append({
                    "event": "reopened",
                    "createdAt": ts,
                    "actor": actor,
                    "fromState": old_state,
                    "toState": new_state,
                })
    return label_events, reopen_events

# SPDX-License-Identifier: Apache-2.0
"""Pure Markdown/YAML-frontmatter codec and field validation for LocalTracker issue files.

Format:
- Frontmatter delimited by `---` lines with keys in `_FRONTMATTER_ORDER`. Values are written as JSON
  scalars/arrays (valid YAML 1.2) and parsed strictly (JSON values plus minimal hand-edited YAML
  plain scalars, single-quoted strings, flow lists, and block lists for `labels`).
- Issue body followed by an append-only `<!-- conveyor:comments -->` section, split on the earliest
  standalone marker line whose remainder parses cleanly as length-framed comments (or plain comments
  at the last marker), so markers inside either bodies or comments round-trip verbatim.
- Comments written as `<!-- conveyor:comment {"author":...,"createdAt":...,"lastEditedAt":null,"len":N} -->`
  followed by exact UTF-8 byte-length body text.
"""
from __future__ import annotations

import json
import re
from typing import Any

from .auth import _has_ctrl
from .base import TrackerError

DEFAULT_AUTHOR = "owner"
COMMENTS_MARKER = "<!-- conveyor:comments -->"

_ALLOWED_FILE_STATES = frozenset({"open", "closed"})
_FRONTMATTER_ORDER = (
    "number",
    "title",
    "state",
    "stateReason",
    "labels",
    "milestone",
    "createdAt",
    "closedAt",
    "author",
)
_FRONTMATTER_KEYS = frozenset(_FRONTMATTER_ORDER)
_REQUIRED_FM_KEYS = frozenset({"number", "title", "state", "createdAt", "author"})
_FM_LINE_RE = re.compile(r"^([A-Za-z][A-Za-z0-9]*):(.*)$")
_COMMENT_HEAD_RE = re.compile(rb"^<!-- conveyor:comment (\{.*\}) -->\n")
_STATE_REASON_MAP = {
    "completed": "COMPLETED",
    "not planned": "NOT_PLANNED",
    "not_planned": "NOT_PLANNED",
    "reopened": "REOPENED",
}


def validate_title(title: Any) -> str:
    """Validate an issue title as a non-empty string without control characters."""
    if not isinstance(title, str) or not title.strip():
        raise ValueError("issue title must be a non-empty string")
    if _has_ctrl(title):
        raise ValueError("issue title must not contain control characters")
    return title


def validate_label_name(name: Any) -> str:
    """Validate a label name as a non-empty string without control characters."""
    if not isinstance(name, str) or not name.strip():
        raise ValueError(f"invalid label name {name!r}: expected a non-empty string")
    if _has_ctrl(name):
        raise ValueError(f"invalid label name {name!r}: must not contain control characters")
    return name


def normalize_labels(labels: list[str] | None) -> list[str]:
    """Validate and deduplicate a list of label names while preserving order."""
    if labels is None:
        return []
    if not isinstance(labels, list):
        raise TypeError("labels must be a list of non-empty strings")
    out: list[str] = []
    seen: set[str] = set()
    for item in labels:
        name = validate_label_name(item)
        if name not in seen:
            seen.add(name)
            out.append(name)
    return out


def validate_opt_str(value: Any, field: str) -> str | None:
    """Validate an optional string field (None or string without control characters)."""
    if value is None:
        return None
    if not isinstance(value, str):
        raise TypeError(f"{field} must be a string or null")
    if _has_ctrl(value):
        raise ValueError(f"{field} must not contain control characters")
    return value


def norm_state_reason(raw: str | None) -> str | None:
    """Map stored stateReason strings to normalized enum names ('COMPLETED', 'NOT_PLANNED', 'REOPENED')."""
    if raw is None:
        return None
    return _STATE_REASON_MAP.get(raw.lower(), raw)


def _parse_yaml_scalar(raw: str, key: str, label: str, lineno: int) -> Any:
    val = raw.strip()
    if val in ("", "null", "~"):
        if val == "" and key in ("title", "author", "createdAt", "state"):
            raise TrackerError(f"{label} line {lineno}: {key} cannot be empty")
        return None
    if val[0] == '"':
        try:
            return json.loads(val)
        except ValueError as err:
            raise TrackerError(f"{label} line {lineno}: invalid quoted value for {key}: {err}") from None
    if val[0] == "'":
        if len(val) < 2 or val[-1] != "'":
            raise TrackerError(f"{label} line {lineno}: unterminated single-quoted value for {key}")
        return val[1:-1].replace("''", "'")
    if key == "number":
        if val.isascii() and val.isdigit() and int(val) >= 1:
            return int(val)
        raise TrackerError(f"{label} line {lineno}: invalid number {val!r}")
    return val


def _parse_flow_list(raw: str, label: str, lineno: int) -> list[str]:
    val = raw.strip()
    if not val.startswith("[") or not val.endswith("]"):
        raise TrackerError(f"{label} line {lineno}: invalid labels list {val!r}")
    try:
        parsed = json.loads(val)
    except ValueError:
        inner = val[1:-1].strip()
        if not inner:
            return []
        items: list[str] = []
        for part in inner.split(","):
            item = _parse_yaml_scalar(part, "labels", label, lineno)
            if not isinstance(item, str) or not item.strip():
                raise TrackerError(f"{label} line {lineno}: invalid label item {part!r}")
            items.append(item.strip())
        return items
    if not isinstance(parsed, list):
        raise TrackerError(f"{label} line {lineno}: labels must be a list")
    out: list[str] = []
    for item in parsed:
        if not isinstance(item, str) or not item.strip():
            raise TrackerError(f"{label} line {lineno}: invalid label item {item!r}")
        out.append(item)
    return out


def _check_required_str(data: dict[str, Any], key: str, label: str) -> str:
    val = data[key]
    if not isinstance(val, str) or not val.strip() or _has_ctrl(val):
        raise TrackerError(f"{label}: frontmatter {key} must be a non-empty string without control characters")
    return val


def _validate_frontmatter(data: dict[str, Any], expected_num: int, label: str) -> dict[str, Any]:
    missing = _REQUIRED_FM_KEYS - set(data)
    if missing:
        raise TrackerError(f"{label}: missing required frontmatter key(s): {', '.join(sorted(missing))}")
    num = data["number"]
    if isinstance(num, bool) or not isinstance(num, int) or num <= 0:
        raise TrackerError(f"{label}: frontmatter number must be a positive integer, got {num!r}")
    if num != expected_num:
        raise TrackerError(f"{label}: frontmatter number {num} does not match filename #{expected_num}")
    state = data["state"]
    if not isinstance(state, str) or state.lower() not in _ALLOWED_FILE_STATES:
        raise TrackerError(f"{label}: invalid frontmatter state {state!r} (expected 'open' or 'closed')")
    raw_labels = data.get("labels", [])
    if not isinstance(raw_labels, list):
        raise TrackerError(f"{label}: frontmatter labels must be a list")
    try:
        labels = normalize_labels(raw_labels)
        opt_fields = {key: validate_opt_str(data.get(key), f"frontmatter {key}") for key in ("stateReason", "milestone", "closedAt")}
    except (TypeError, ValueError) as err:
        raise TrackerError(f"{label}: {err}") from None
    return {
        "number": num,
        "title": _check_required_str(data, "title", label),
        "state": state.lower(),
        "labels": labels,
        "createdAt": _check_required_str(data, "createdAt", label),
        "author": _check_required_str(data, "author", label),
        **opt_fields,
    }


def _parse_fm_line(
    line: str,
    lineno: int,
    data: dict[str, Any],
    in_labels_list: bool,
    label: str,
) -> bool:
    if not line.strip():
        return in_labels_list
    if in_labels_list and line.lstrip().startswith("- "):
        item_raw = line.lstrip()[2:]
        item = _parse_yaml_scalar(item_raw, "labels", label, lineno)
        if not isinstance(item, str) or not item.strip():
            raise TrackerError(f"{label} line {lineno}: invalid label item {item_raw!r}")
        data["labels"].append(item)
        return True
    match = _FM_LINE_RE.match(line)
    if not match:
        raise TrackerError(f"{label} line {lineno}: invalid frontmatter line {line!r}")
    key, raw_val = match.group(1), match.group(2)
    if key not in _FRONTMATTER_KEYS:
        raise TrackerError(f"{label} line {lineno}: unknown frontmatter key {key!r}")
    if key in data:
        raise TrackerError(f"{label} line {lineno}: duplicate frontmatter key {key!r}")
    if key == "labels":
        stripped = raw_val.strip()
        if stripped == "":
            data[key] = []
            return True
        data[key] = _parse_flow_list(stripped, label, lineno)
        return False
    data[key] = _parse_yaml_scalar(raw_val, key, label, lineno)
    return False


def _parse_frontmatter(text: str, expected_num: int, label: str) -> tuple[dict[str, Any], str]:
    if "\r" in text:
        text = text.replace("\r\n", "\n")
        if "\r" in text:
            raise TrackerError(f"{label}: unexpected CR character")
    if not text.startswith("---\n"):
        raise TrackerError(f"{label} line 1: expected YAML frontmatter opening '---'")
    lines = text.split("\n")
    end_idx = next((i for i in range(1, len(lines)) if lines[i] == "---"), None)
    if end_idx is None:
        raise TrackerError(f"{label}: missing YAML frontmatter closing '---'")

    data: dict[str, Any] = {}
    in_labels_list = False
    for idx in range(1, end_idx):
        in_labels_list = _parse_fm_line(lines[idx], idx + 1, data, in_labels_list, label)
    rest = "\n".join(lines[end_idx + 1 :])
    return _validate_frontmatter(data, expected_num, label), rest


def _parse_comment_meta(raw_meta: bytes, label: str) -> tuple[str, str, str | None, int | None]:
    try:
        meta = json.loads(raw_meta.decode("utf-8"))
    except (UnicodeDecodeError, ValueError) as err:
        raise TrackerError(f"{label}: invalid comment metadata JSON: {err}") from None
    if not isinstance(meta, dict):
        raise TrackerError(f"{label}: comment metadata must be a JSON object")
    author = meta.get("author")
    created_at = meta.get("createdAt")
    last_edited = meta.get("lastEditedAt")
    length = meta.get("len")
    if not isinstance(author, str) or not author:
        raise TrackerError(f"{label}: comment metadata missing valid author")
    if not isinstance(created_at, str) or not created_at:
        raise TrackerError(f"{label}: comment metadata missing valid createdAt")
    if last_edited is not None and not isinstance(last_edited, str):
        raise TrackerError(f"{label}: comment metadata lastEditedAt must be a string or null")
    if length is not None and (isinstance(length, bool) or not isinstance(length, int) or length < 0):
        raise TrackerError(f"{label}: comment metadata len must be a non-negative integer")
    return author, created_at, last_edited, length


def _read_comment_body(raw: bytes, pos: int, length: int | None, label: str) -> tuple[str, int]:
    total = len(raw)
    if length is not None:
        if pos + length > total:
            raise TrackerError(f"{label}: truncated comment body (expected {length} bytes)")
        body_bytes = raw[pos : pos + length]
        pos += length
        if pos < total:
            if raw[pos : pos + 1] != b"\n":
                raise TrackerError(f"{label}: expected newline after comment body")
            pos += 1
    else:
        next_idx = raw.find(b"\n<!-- conveyor:comment ", pos)
        if next_idx == -1:
            body_bytes = raw[pos:].removesuffix(b"\n")
            pos = total
        else:
            body_bytes = raw[pos:next_idx]
            pos = next_idx + 1
    try:
        return body_bytes.decode("utf-8"), pos
    except UnicodeDecodeError as err:
        raise TrackerError(f"{label}: comment body is not valid UTF-8: {err}") from None


def _parse_comments(comments_text: str, label: str, *, require_len: bool = False) -> list[dict[str, Any]]:
    raw = comments_text.encode("utf-8")
    pos = 0
    total = len(raw)
    comments: list[dict[str, Any]] = []
    while pos < total:
        while pos < total and raw[pos : pos + 1] == b"\n":
            pos += 1
        if pos >= total:
            break
        match = _COMMENT_HEAD_RE.match(raw[pos:])
        if not match:
            snippet = raw[pos : pos + 60].decode("utf-8", "replace")
            raise TrackerError(f"{label}: unexpected content in comments section: {snippet!r}")
        author, created_at, last_edited, length = _parse_comment_meta(match.group(1), label)
        if require_len and length is None:
            raise TrackerError(f"{label}: comment metadata missing required len")
        body, pos = _read_comment_body(raw, pos + match.end(), length, label)
        comments.append({
            "author": {"login": author},
            "body": body,
            "createdAt": created_at,
            "lastEditedAt": last_edited,
        })
    return comments


def parse_issue_bytes(data: bytes, expected_num: int, label: str) -> dict[str, Any]:
    """Decode an `NNNN.md` file into an internal issue dict."""
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError as err:
        raise TrackerError(f"{label}: not valid UTF-8: {err}") from None
    meta, rest = _parse_frontmatter(text, expected_num, label)
    lines = rest.split("\n")
    candidates = [i for i, line in enumerate(lines) if line == COMMENTS_MARKER]
    if not candidates:
        meta["body"] = rest
        meta["comments"] = []
        return meta
    first_err: TrackerError | None = None
    last_idx = candidates[-1]
    for marker_idx in candidates:
        try:
            comments = _parse_comments(
                "\n".join(lines[marker_idx + 1 :]),
                label,
                require_len=(marker_idx != last_idx),
            )
        except TrackerError as err:
            if first_err is None:
                first_err = err
            continue
        meta["body"] = "\n".join(lines[:marker_idx])
        meta["comments"] = comments
        return meta
    assert first_err is not None
    raise first_err


def serialize_issue(issue: dict[str, Any]) -> bytes:
    """Encode an internal issue dict as UTF-8 YAML-frontmatter Markdown with comments section."""
    lines = ["---"]
    for key in _FRONTMATTER_ORDER:
        lines.append(f"{key}: {json.dumps(issue.get(key), ensure_ascii=False)}")
    lines.append("---")
    parts = ["\n".join(lines), "\n", issue.get("body", ""), "\n", COMMENTS_MARKER, "\n"]
    for comment in issue.get("comments", []):
        c_body = comment["body"]
        author_val = comment.get("author")
        author_login = author_val["login"] if isinstance(author_val, dict) else DEFAULT_AUTHOR
        meta = json.dumps(
            {
                "author": author_login,
                "createdAt": comment["createdAt"],
                "lastEditedAt": comment.get("lastEditedAt"),
                "len": len(c_body.encode("utf-8")),
            },
            ensure_ascii=False,
            separators=(",", ":"),
            sort_keys=True,
        )
        parts.append(f"\n<!-- conveyor:comment {meta} -->\n{c_body}\n")
    return "".join(parts).encode("utf-8")


def normalize_issue(raw: dict[str, Any]) -> dict[str, Any]:
    """Convert an internal issue dict to the normalized Tracker contract shape."""
    num = raw["number"]
    milestone = raw.get("milestone")
    return {
        "number": num,
        "key": f"#{num}",
        "url": None,
        "provider": "local",
        "title": raw["title"],
        "body": raw.get("body", ""),
        "state": "OPEN" if raw["state"] == "open" else "CLOSED",
        "stateReason": norm_state_reason(raw.get("stateReason")),
        "labels": [{"name": name} for name in raw.get("labels", [])],
        "milestone": {"title": milestone} if milestone else None,
        "createdAt": raw["createdAt"],
        "closedAt": raw.get("closedAt"),
        "author": {"login": raw["author"]},
        "authorAssociation": "OWNER",
        "comments": list(raw.get("comments", [])),
    }

# SPDX-License-Identifier: Apache-2.0
"""Offline Local Markdown Tracker driver storing issues as YAML-frontmatter Markdown files.

Supports two storage modes:
- `storage: "state"` (default): `<state>/<path>` (default `local-issues`), keeping the git tree clean.
- `storage: "repo"`: `<main>/<path>` (default `.conveyor/issues`), git-tracked in the repository.

All mutations take an exclusive flock on `<dir>/.lock`, refuse symlinks and hard links, and replace
files atomically with fsync/F_FULLFSYNC via `pylib.nofollow.replace_atomic` and `pylib.tables.flushed`.
Never makes network calls, never runs `gh`, and never requires credentials.
"""
from __future__ import annotations

import contextlib
import errno
import fcntl
import json
import os
import re
import stat
import time
from collections.abc import Generator, Mapping
from typing import Any

from .. import local_checkout, nofollow
from ..forge.github import parse_number
from ..tables import flushed
from . import auth, cli
from .base import TrackerBase, TrackerError, capabilities_for
from .local_md import (
    COMMENTS_MARKER,
    DEFAULT_AUTHOR,
    norm_state_reason,
    normalize_issue,
    normalize_labels,
    parse_issue_bytes,
    serialize_issue,
    validate_label_name,
    validate_opt_str,
    validate_title,
)

__all__ = [
    "COMMENTS_MARKER",
    "DEFAULT_AUTHOR",
    "DEFAULT_REPO_PATH",
    "DEFAULT_STATE_SUBDIR",
    "DEFAULT_STORAGE",
    "LocalTracker",
    "validate_rel_dir",
    "validate_storage",
]

DEFAULT_STORAGE = "state"
ALLOWED_STORAGES = frozenset({"state", "repo"})
DEFAULT_STATE_SUBDIR = "local-issues"
DEFAULT_REPO_PATH = ".conveyor/issues"
LOCK_FILE = ".lock"
NEXT_ID_FILE = "next-id"
LABELS_FILE = "labels.json"
EVENTS_FILE = "events.jsonl"
MAX_ISSUE_BYTES = 4 * 1024 * 1024
MAX_LABELS_BYTES = 256 * 1024
MAX_EVENTS_BYTES = 16 * 1024 * 1024
MAX_NEXT_ID_BYTES = 64
MAX_HOST_BYTES = 1024 * 1024

_ALLOWED_ISSUE_STATES = frozenset({"open", "closed", "all"})
_ALLOWED_CLOSE_REASONS = frozenset({"completed", "not planned"})
_ALLOWED_VISIBILITIES = frozenset({"public", "private"})
_ALLOWED_EVENTS = frozenset({"labeled", "unlabeled", "reopened", "closed"})
_ISSUE_FILE_RE = re.compile(r"^([0-9]+)\.md$")


def _utc_now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def _validate_abs_base(path: str, label: str) -> str:
    if not isinstance(path, str):
        raise TrackerError(f"{label} {path!r}: must be an absolute path without '..' or control characters")
    try:
        auth._check_abs_path(path, label)
    except auth.AuthError as err:
        raise TrackerError(str(err)) from None
    clean = local_checkout._clean_abs_dir(path)
    if clean is None:
        raise TrackerError(f"{label} {path!r}: must be an absolute path without '..' or control characters")
    return clean


def validate_storage(raw: Any) -> str:
    """Validate `tracker.storage` ('state' or 'repo', defaulting to 'state')."""
    if raw is None:
        return DEFAULT_STORAGE
    if not isinstance(raw, str) or raw not in ALLOWED_STORAGES:
        raise TrackerError(
            f"invalid tracker.storage {raw!r} (expected one of {', '.join(sorted(ALLOWED_STORAGES))})"
        )
    return raw


def _check_rel_segment(part: str, raw: str) -> None:
    if part == "":
        raise TrackerError(f"invalid tracker.path {raw!r}: empty path component")
    if part in (".", ".."):
        raise TrackerError(f"invalid tracker.path {raw!r}: path traversal is not allowed")
    if part == ".git":
        raise TrackerError(f"invalid tracker.path {raw!r}: .git is not allowed")


def validate_rel_dir(raw: Any, default: str) -> str:
    """Validate a relative storage directory path under `<state>` or `<main>`."""
    if raw is None:
        return default
    if not isinstance(raw, str) or not raw:
        raise TrackerError(f"invalid tracker.path {raw!r}: expected a non-empty relative path")
    if auth._has_ctrl(raw):
        raise TrackerError(f"invalid tracker.path {raw!r}: contains control characters")
    if raw.startswith("/"):
        raise TrackerError(f"invalid tracker.path {raw!r}: must be relative, not absolute")
    if "\\" in raw or (len(raw) >= 2 and raw[1] == ":" and raw[0].isalpha()):
        raise TrackerError(f"invalid tracker.path {raw!r}: invalid path separator or drive prefix")
    cleaned = raw.removesuffix("/")
    if not cleaned:
        raise TrackerError(f"invalid tracker.path {raw!r}: empty path")
    parts = cleaned.split("/")
    for part in parts:
        _check_rel_segment(part, raw)
    return "/".join(parts)


def _validate_visibility(raw: Any, storage: str) -> str:
    if raw is None:
        return "private" if storage == "state" else "public"
    if not isinstance(raw, str) or raw not in _ALLOWED_VISIBILITIES:
        raise TrackerError(
            f"invalid tracker.visibility {raw!r} (expected one of {', '.join(sorted(_ALLOWED_VISIBILITIES))})"
        )
    return raw


def _validate_limit(limit: int | None) -> int | None:
    if limit is None:
        return None
    if isinstance(limit, bool) or not isinstance(limit, int) or limit <= 0:
        raise ValueError(f"invalid limit {limit!r}: expected a positive integer")
    return limit


def _resolve_main(repo_root: str | None, env: Mapping[str, str]) -> str | None:
    candidate = repo_root or env.get("CONVEYOR_MAIN") or cli._git_toplevel()
    if not candidate:
        return None
    if not os.path.isabs(candidate):
        candidate = os.path.abspath(candidate)
    common = local_checkout._git_common_dir(candidate)
    if common and os.path.basename(common) == ".git":
        return os.path.dirname(common)
    return candidate


def _read_host_config(env: Mapping[str, str]) -> dict[str, Any]:
    if not env.get("XDG_CONFIG_HOME") and not env.get("HOME"):
        return {}
    try:
        host_path = os.path.join(os.path.dirname(auth.auth_path(env)), "host.json")
    except auth.AuthError as err:
        raise TrackerError(str(err)) from None
    folder, name = os.path.split(host_path)
    try:
        with nofollow.directory(folder) as dir_fd:
            raw = nofollow.read_regular_file(dir_fd, name, MAX_HOST_BYTES, label=host_path)
    except FileNotFoundError:
        return {}
    except (OSError, ValueError) as err:
        raise TrackerError(f"cannot read host file {host_path}: {err}") from None
    try:
        cfg = json.loads(raw.decode("utf-8"))
        local_checkout.records_from_host(cfg)
    except (UnicodeDecodeError, TypeError, ValueError) as err:
        raise TrackerError(f"invalid host file {host_path}: {err}") from None
    return cfg


def _resolve_base_dir(
    *,
    storage: str,
    main: str | None,
    state_dir: str | None,
    env: Mapping[str, str],
) -> str:
    if storage == "state":
        if state_dir is not None:
            return _validate_abs_base(state_dir, "state_dir")
        if main is None:
            raise TrackerError("cannot locate main checkout for local tracker (storage='state')")
        resolved_main = _validate_abs_base(main, "main checkout")
        host_cfg = _read_host_config(env)
        return _validate_abs_base(local_checkout.state_dir_for_main(resolved_main, host_cfg), "state directory")
    if main is None:
        raise TrackerError("cannot locate main checkout for local tracker (storage='repo')")
    return _validate_abs_base(main, "main checkout")


def _open_dir_error(err: OSError, parent_fd: int, part: str, label: str) -> TrackerError:
    if err.errno == errno.ELOOP:
        return TrackerError(f"{label}: {part!r} is a symlink")
    if err.errno == errno.ENOTDIR:
        try:
            if stat.S_ISLNK(os.lstat(part, dir_fd=parent_fd).st_mode):
                return TrackerError(f"{label}: {part!r} is a symlink")
        except OSError:
            pass
        return TrackerError(f"{label}: {part!r} is not a directory")
    return TrackerError(f"{label}: cannot open {part!r}: {err.strerror or err}")


def _step_storage_dir(fd: int, part: str, *, create: bool, dir_mode: int, label: str) -> int:
    if create:
        try:
            os.mkdir(part, dir_mode, dir_fd=fd)
            flushed(fd)
        except FileExistsError:
            pass
        except OSError as err:
            raise TrackerError(f"{label}: cannot create {part!r}: {err.strerror or err}") from None
    try:
        return os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
    except FileNotFoundError:
        if not create:
            raise
        raise TrackerError(f"{label}: directory {part!r} missing after create") from None
    except OSError as err:
        raise _open_dir_error(err, fd, part, label) from None


@contextlib.contextmanager
def _open_storage_dir(
    base: str,
    rel: str,
    *,
    create: bool,
    dir_mode: int,
    create_base: bool,
    label: str,
) -> Generator[int]:
    """Open `base/rel` walking each segment with O_NOFOLLOW; optionally create missing segments."""
    if create and create_base and not os.path.exists(base):
        try:
            os.makedirs(base, mode=0o700, exist_ok=True)
        except OSError as err:
            raise TrackerError(f"{label}: cannot create base directory {base!r}: {err.strerror or err}") from None
    try:
        fd = os.open(base, os.O_RDONLY | os.O_DIRECTORY)
    except FileNotFoundError:
        if create:
            raise TrackerError(f"{label}: base directory {base!r} does not exist") from None
        raise
    except OSError as err:
        raise TrackerError(f"{label}: cannot open base directory {base!r}: {err.strerror or err}") from None
    try:
        for part in rel.split("/"):
            child = _step_storage_dir(fd, part, create=create, dir_mode=dir_mode, label=label)
            os.close(fd)
            fd = child
        yield fd
    finally:
        os.close(fd)


@contextlib.contextmanager
def _lock_dir(dir_fd: int, file_mode: int, label: str) -> Generator[int]:
    flags = os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK
    try:
        fd = os.open(LOCK_FILE, flags, file_mode, dir_fd=dir_fd)
    except OSError as err:
        if err.errno == errno.ELOOP:
            raise TrackerError(f"{label}: lock file {LOCK_FILE!r} is a symlink") from None
        raise TrackerError(f"{label}: cannot open lock file {LOCK_FILE!r}: {err.strerror or err}") from None
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_nlink != 1:
            raise TrackerError(f"{label}: lock file {LOCK_FILE!r} is not a single-link regular file")
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield fd
    finally:
        os.close(fd)


def _scan_issue_numbers(dir_fd: int) -> list[int]:
    nums: list[int] = []
    for name in os.listdir(dir_fd):
        match = _ISSUE_FILE_RE.fullmatch(name)
        if match and int(match.group(1)) >= 1:
            nums.append(int(match.group(1)))
    return sorted(nums)


def _read_next_id(dir_fd: int, label: str) -> int | None:
    try:
        raw = nofollow.read_regular_file(dir_fd, NEXT_ID_FILE, MAX_NEXT_ID_BYTES, label=f"{label}/{NEXT_ID_FILE}")
    except FileNotFoundError:
        return None
    except (OSError, ValueError) as err:
        raise TrackerError(f"{label}/{NEXT_ID_FILE}: {err}") from None
    try:
        text = raw.decode("utf-8").strip()
    except UnicodeDecodeError as err:
        raise TrackerError(f"{label}/{NEXT_ID_FILE}: not valid UTF-8: {err}") from None
    if not text or not text.isascii() or not text.isdigit() or int(text) < 1:
        raise TrackerError(f"{label}/{NEXT_ID_FILE}: invalid next-id {text!r}")
    return int(text)


def _read_labels(dir_fd: int, label: str) -> list[dict[str, Any]]:
    path_label = f"{label}/{LABELS_FILE}"
    try:
        raw = nofollow.read_regular_file(dir_fd, LABELS_FILE, MAX_LABELS_BYTES, label=path_label)
    except FileNotFoundError:
        return []
    except (OSError, ValueError) as err:
        raise TrackerError(f"{path_label}: {err}") from None
    try:
        parsed = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, ValueError) as err:
        raise TrackerError(f"{path_label}: invalid JSON: {err}") from None
    if not isinstance(parsed, list):
        raise TrackerError(f"{path_label}: expected a JSON array")
    out: list[dict[str, Any]] = []
    seen: set[str] = set()
    for idx, entry in enumerate(parsed):
        if not isinstance(entry, dict):
            raise TrackerError(f"{path_label}[{idx}]: expected a JSON object")
        try:
            name = validate_label_name(entry.get("name"))
            color = validate_opt_str(entry.get("color"), f"{path_label}[{idx}].color")
            description = validate_opt_str(entry.get("description"), f"{path_label}[{idx}].description")
        except (TypeError, ValueError) as err:
            raise TrackerError(f"{path_label}[{idx}]: {err}") from None
        if name in seen:
            raise TrackerError(f"{path_label}[{idx}]: duplicate label {name!r}")
        seen.add(name)
        out.append({"name": name, "color": color, "description": description})
    return sorted(out, key=lambda item: item["name"])


def _validate_event_line(line: str, path_label: str, lineno: int) -> dict[str, Any]:
    try:
        entry = json.loads(line)
    except ValueError as err:
        raise TrackerError(f"{path_label} line {lineno}: invalid JSON: {err}") from None
    if not isinstance(entry, dict):
        raise TrackerError(f"{path_label} line {lineno}: expected a JSON object")
    num = entry.get("number")
    event = entry.get("event")
    if isinstance(num, bool) or not isinstance(num, int) or num <= 0:
        raise TrackerError(f"{path_label} line {lineno}: invalid issue number {num!r}")
    if not isinstance(event, str) or event not in _ALLOWED_EVENTS:
        raise TrackerError(f"{path_label} line {lineno}: invalid event {event!r}")
    if not isinstance(entry.get("createdAt"), str) or not entry["createdAt"]:
        raise TrackerError(f"{path_label} line {lineno}: missing createdAt")
    if not isinstance(entry.get("actor"), str) or not entry["actor"]:
        raise TrackerError(f"{path_label} line {lineno}: missing actor")
    if event in ("labeled", "unlabeled"):
        lbl = entry.get("label")
        if not isinstance(lbl, str) or not lbl.strip():
            raise TrackerError(f"{path_label} line {lineno}: {event} event missing label")
    return entry


def _read_events(dir_fd: int, label: str) -> list[dict[str, Any]]:
    path_label = f"{label}/{EVENTS_FILE}"
    try:
        raw = nofollow.read_regular_file(dir_fd, EVENTS_FILE, MAX_EVENTS_BYTES, label=path_label)
    except FileNotFoundError:
        return []
    except (OSError, ValueError) as err:
        raise TrackerError(f"{path_label}: {err}") from None
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as err:
        raise TrackerError(f"{path_label}: not valid UTF-8: {err}") from None
    return [
        _validate_event_line(line, path_label, lineno)
        for lineno, line in enumerate(text.splitlines(), 1)
        if line.strip()
    ]


def _append_events(dir_fd: int, events: list[dict[str, Any]], file_mode: int, label: str) -> None:
    if not events:
        return
    path_label = f"{label}/{EVENTS_FILE}"
    existed = True
    try:
        os.lstat(EVENTS_FILE, dir_fd=dir_fd)
    except FileNotFoundError:
        existed = False
    flags = os.O_WRONLY | os.O_CREAT | os.O_APPEND | os.O_NOFOLLOW | os.O_NONBLOCK
    try:
        fd = nofollow.open_regular(dir_fd, EVENTS_FILE, flags=flags, mode=file_mode, single_link=True, label=path_label)
    except (OSError, ValueError) as err:
        raise TrackerError(f"{path_label}: {err}") from None
    try:
        payload = "".join(json.dumps(ev, ensure_ascii=False, sort_keys=True) + "\n" for ev in events).encode("utf-8")
        view = memoryview(payload)
        written = 0
        while written < len(view):
            written += os.write(fd, view[written:])
        flushed(fd)
    finally:
        os.close(fd)
    if not existed:
        flushed(dir_fd)


def _write_atomic(dir_fd: int, name: str, data: bytes, file_mode: int, label: str) -> None:
    try:
        nofollow.replace_atomic(
            dir_fd,
            name,
            data,
            sync=flushed,
            prefix=".local-issue-",
            mode=file_mode,
            check_existing=True,
            label=f"{label}/{name}",
        )
    except (OSError, ValueError) as err:
        raise TrackerError(f"{label}/{name}: {err}") from None


def _matches_search(issue: dict[str, Any], terms: list[str]) -> bool:
    label_names = [item["name"] for item in issue.get("labels", []) if isinstance(item, dict) and "name" in item]
    comment_bodies = [c.get("body", "") for c in issue.get("comments", []) if isinstance(c, dict)]
    haystack = "\n".join([
        f"#{issue['number']}",
        issue.get("title", ""),
        issue.get("body", ""),
        *label_names,
        *comment_bodies,
    ]).lower()
    return all(term in haystack for term in terms)


def _check_missing_base(base: str, label: str, *, allow_missing_base: bool) -> dict[str, Any]:
    if not allow_missing_base:
        return {"name": "storage", "ok": False, "detail": f"base directory does not exist: {base}"}
    probe = base
    while probe != "/" and not os.path.exists(probe):
        parent = os.path.dirname(probe)
        if parent == probe:
            break
        probe = parent
    if not os.path.isdir(probe) or not os.access(probe, os.W_OK | os.X_OK):
        return {"name": "storage", "ok": False, "detail": f"base parent directory not writable: {probe}"}
    return {"name": "storage", "ok": True, "detail": f"ready to create {label} (under {probe})"}


def _check_storage_access(base: str, rel: str, label: str, *, allow_missing_base: bool) -> dict[str, Any]:
    """Verify `base/rel` has no symlinks and is accessible/creatable without creating directories."""
    if not os.path.exists(base):
        return _check_missing_base(base, label, allow_missing_base=allow_missing_base)
    try:
        fd = os.open(base, os.O_RDONLY | os.O_DIRECTORY)
    except OSError as err:
        return {"name": "storage", "ok": False, "detail": f"cannot open {base!r}: {err.strerror or err}"}
    cur_path = base
    try:
        parts = rel.split("/")
        for idx, part in enumerate(parts):
            try:
                child = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
            except FileNotFoundError:
                if not os.access(cur_path, os.W_OK | os.X_OK):
                    return {"name": "storage", "ok": False, "detail": f"directory not writable: {cur_path}"}
                return {"name": "storage", "ok": True, "detail": f"ready to create {label} ({'/'.join(parts[idx:])} under {cur_path})"}
            except OSError as err:
                return {"name": "storage", "ok": False, "detail": str(_open_dir_error(err, fd, part, label))}
            os.close(fd)
            fd = child
            cur_path = os.path.join(cur_path, part)
        if not os.access(cur_path, os.R_OK | os.W_OK | os.X_OK):
            return {"name": "storage", "ok": False, "detail": f"storage directory not readable/writable: {cur_path}"}
        return {"name": "storage", "ok": True, "detail": f"storage directory ready: {cur_path}"}
    finally:
        os.close(fd)


def _apply_label_changes(
    issue: dict[str, Any],
    *,
    num: int,
    replace_labels: list[str] | None,
    to_add: list[str],
    to_remove: set[str],
    ts: str,
) -> list[dict[str, Any]]:
    old_labels = list(issue["labels"])
    new_labels = list(old_labels) if replace_labels is None else list(replace_labels)
    for lbl in to_add:
        if lbl not in new_labels:
            new_labels.append(lbl)
    if to_remove:
        new_labels = [lbl for lbl in new_labels if lbl not in to_remove]
    issue["labels"] = new_labels
    old_set, new_set = set(old_labels), set(new_labels)
    events = [
        {"number": num, "event": "labeled", "label": lbl, "actor": DEFAULT_AUTHOR, "createdAt": ts}
        for lbl in new_labels
        if lbl not in old_set
    ]
    events.extend(
        {"number": num, "event": "unlabeled", "label": lbl, "actor": DEFAULT_AUTHOR, "createdAt": ts}
        for lbl in old_labels
        if lbl not in new_set
    )
    return events


class LocalTracker(TrackerBase):
    """Offline Local Markdown implementation of TrackerBase."""

    def __init__(
        self,
        *,
        storage: str | None = None,
        path: str | None = None,
        visibility: str | None = None,
        repo_root: str | None = None,
        state_dir: str | None = None,
        env: Mapping[str, str] | None = None,
    ) -> None:
        self.storage = validate_storage(storage)
        default_rel = DEFAULT_STATE_SUBDIR if self.storage == "state" else DEFAULT_REPO_PATH
        self.rel_path = validate_rel_dir(path, default_rel)
        self.visibility = _validate_visibility(visibility, self.storage)
        self._env = os.environ if env is None else env
        self._main = _resolve_main(repo_root, self._env)
        self._base_dir = _resolve_base_dir(
            storage=self.storage,
            main=self._main,
            state_dir=state_dir,
            env=self._env,
        )
        self.issues_dir = os.path.join(self._base_dir, *self.rel_path.split("/"))
        self._dir_mode = 0o700 if self.storage == "state" else 0o755
        self._file_mode = 0o600 if self.storage == "state" else 0o644

    @contextlib.contextmanager
    def _open_dir(self, *, create: bool) -> Generator[int]:
        with _open_storage_dir(
            self._base_dir,
            self.rel_path,
            create=create,
            dir_mode=self._dir_mode,
            create_base=(self.storage == "state"),
            label=self.issues_dir,
        ) as dir_fd:
            yield dir_fd

    def _read_issue(self, dir_fd: int, number: int) -> dict[str, Any]:
        filename = f"{number:04d}.md"
        path_label = f"{self.issues_dir}/{filename}"
        try:
            raw = nofollow.read_regular_file(dir_fd, filename, MAX_ISSUE_BYTES, label=path_label)
        except FileNotFoundError:
            raise TrackerError(f"issue #{number} not found") from None
        except (OSError, ValueError) as err:
            raise TrackerError(f"{path_label}: {err}") from None
        return parse_issue_bytes(raw, number, path_label)

    def _write_issue(self, dir_fd: int, issue: dict[str, Any]) -> None:
        _write_atomic(dir_fd, f"{issue['number']:04d}.md", serialize_issue(issue), self._file_mode, self.issues_dir)

    def _append_comment(self, issue: dict[str, Any], body: str, *, author: str | None = None) -> dict[str, Any]:
        if not isinstance(body, str) or not body.strip():
            raise ValueError("comment body must be a non-empty string")
        author_name = DEFAULT_AUTHOR if author is None else author
        if not isinstance(author_name, str) or not author_name.strip() or auth._has_ctrl(author_name):
            raise ValueError("comment author must be a non-empty string without control characters")
        entry = {
            "author": {"login": author_name},
            "body": body,
            "createdAt": _utc_now(),
            "lastEditedAt": None,
        }
        issue.setdefault("comments", []).append(entry)
        return entry

    def capabilities(self) -> dict[str, bool]:
        """Return local tracker capabilities keyed by CAPABILITY_KEYS."""
        return capabilities_for("local")

    def auth_status(self) -> dict[str, Any]:
        """Local tracker requires no credentials."""
        return {
            "ok": True,
            "method": "none",
            "login": DEFAULT_AUTHOR,
            "storage": self.storage,
            "detail": f"local tracker needs no credentials (storage={self.storage}, path={self.rel_path})",
        }

    def reach_check(self) -> dict[str, Any]:
        """Verify local storage path is safe (no symlinks) and readable/writable."""
        auth_check = {"name": "auth", **self.auth_status()}
        storage_check = _check_storage_access(
            self._base_dir,
            self.rel_path,
            self.issues_dir,
            allow_missing_base=(self.storage == "state"),
        )
        checks = [auth_check, storage_check]
        return {
            "ok": all(item["ok"] for item in checks),
            "type": "local",
            "storage": self.storage,
            "path": self.rel_path,
            "dir": self.issues_dir,
            "visibility": self.visibility,
            "checks": checks,
        }

    def issue_url(self, number: int | str) -> None:
        """Local issues have no external web URL; validate number and return None implicitly."""
        parse_number(number, "issue number")

    def list_issues(
        self,
        *,
        state: str | None = None,
        labels: list[str] | None = None,
        limit: int | None = None,
    ) -> list[dict[str, Any]]:
        """List normalized local issues matching optional state, labels, and limit filters."""
        eff_state = "open" if state is None else state
        if eff_state not in _ALLOWED_ISSUE_STATES:
            raise ValueError(
                f"invalid issue state {eff_state!r} (expected one of {', '.join(sorted(_ALLOWED_ISSUE_STATES))})"
            )
        eff_limit = _validate_limit(limit)
        want_labels = set(normalize_labels(labels)) if labels else set()
        try:
            with self._open_dir(create=False) as dir_fd:
                out: list[dict[str, Any]] = []
                for num in _scan_issue_numbers(dir_fd):
                    raw = self._read_issue(dir_fd, num)
                    if eff_state != "all" and raw["state"] != eff_state:
                        continue
                    if want_labels and not want_labels.issubset(raw["labels"]):
                        continue
                    out.append(normalize_issue(raw))
                    if eff_limit is not None and len(out) >= eff_limit:
                        break
                return out
        except FileNotFoundError:
            return []

    def get_issue(self, number: int | str) -> dict[str, Any]:
        """Fetch one normalized local issue by number or `#<number>`."""
        num = parse_number(number, "issue number")
        try:
            with self._open_dir(create=False) as dir_fd:
                return normalize_issue(self._read_issue(dir_fd, num))
        except FileNotFoundError:
            raise TrackerError(f"issue #{num} not found") from None

    def create_issue(
        self,
        title: str,
        body: str = "",
        *,
        labels: list[str] | None = None,
        milestone: str | None = None,
        author: str | None = None,
    ) -> dict[str, Any]:
        """Atomically allocate the next sequential `#N`, write `NNNN.md`, and record initial label events."""
        clean_title = validate_title(title)
        if not isinstance(body, str):
            raise TypeError("issue body must be a string")
        clean_labels = normalize_labels(labels)
        clean_milestone = validate_opt_str(milestone, "milestone")
        clean_author = DEFAULT_AUTHOR if author is None else author
        if not isinstance(clean_author, str) or not clean_author.strip() or auth._has_ctrl(clean_author):
            raise ValueError("issue author must be a non-empty string without control characters")

        with self._open_dir(create=True) as dir_fd, _lock_dir(dir_fd, self._file_mode, self.issues_dir):
            stored_next = _read_next_id(dir_fd, self.issues_dir)
            existing = _scan_issue_numbers(dir_fd)
            num = max(stored_next or 1, (existing[-1] if existing else 0) + 1)
            ts = _utc_now()
            issue = {
                "number": num,
                "title": clean_title,
                "state": "open",
                "stateReason": None,
                "labels": clean_labels,
                "milestone": clean_milestone,
                "createdAt": ts,
                "closedAt": None,
                "author": clean_author,
                "body": body,
                "comments": [],
            }
            _write_atomic(dir_fd, NEXT_ID_FILE, f"{num + 1}\n".encode("ascii"), self._file_mode, self.issues_dir)
            self._write_issue(dir_fd, issue)
            events = [
                {"number": num, "event": "labeled", "label": lbl, "actor": clean_author, "createdAt": ts}
                for lbl in clean_labels
            ]
            _append_events(dir_fd, events, self._file_mode, self.issues_dir)
            return normalize_issue(issue)

    def edit_issue(
        self,
        number: int | str,
        *,
        title: str | None = None,
        body: str | None = None,
        labels: list[str] | None = None,
        add_labels: list[str] | None = None,
        remove_labels: list[str] | None = None,
        milestone: str | None = None,
    ) -> dict[str, Any]:
        """Edit an existing local issue under flock and append label change events to `events.jsonl`."""
        num = parse_number(number, "issue number")
        clean_title = validate_title(title) if title is not None else None
        if body is not None and not isinstance(body, str):
            raise TypeError("issue body must be a string")
        clean_milestone = validate_opt_str(milestone, "milestone") if milestone is not None else None
        replace_labels = normalize_labels(labels) if labels is not None else None
        to_add = normalize_labels(add_labels) if add_labels is not None else []
        to_remove = set(normalize_labels(remove_labels)) if remove_labels is not None else set()

        try:
            with self._open_dir(create=False) as dir_fd, _lock_dir(dir_fd, self._file_mode, self.issues_dir):
                issue = self._read_issue(dir_fd, num)
                if clean_title is not None:
                    issue["title"] = clean_title
                if body is not None:
                    issue["body"] = body
                if milestone is not None:
                    issue["milestone"] = clean_milestone or None
                events = _apply_label_changes(
                    issue,
                    num=num,
                    replace_labels=replace_labels,
                    to_add=to_add,
                    to_remove=to_remove,
                    ts=_utc_now(),
                )
                self._write_issue(dir_fd, issue)
                _append_events(dir_fd, events, self._file_mode, self.issues_dir)
                return normalize_issue(issue)
        except FileNotFoundError:
            raise TrackerError(f"issue #{num} not found") from None

    def remove_label(self, number: int | str, label: str) -> None:
        """Take one label off a local issue."""
        self.edit_issue(number, remove_labels=[label])

    def comment_issue(self, number: int | str, body: str, *, author: str | None = None) -> dict[str, Any]:
        """Append a comment to the issue's `<!-- conveyor:comments -->` section under flock."""
        num = parse_number(number, "issue number")
        if not isinstance(body, str) or not body.strip():
            raise ValueError("comment body must be a non-empty string")
        try:
            with self._open_dir(create=False) as dir_fd, _lock_dir(dir_fd, self._file_mode, self.issues_dir):
                issue = self._read_issue(dir_fd, num)
                entry = self._append_comment(issue, body, author=author)
                self._write_issue(dir_fd, issue)
                return {
                    "key": f"#{num}",
                    "number": num,
                    "body": entry["body"],
                    "author": entry["author"],
                    "createdAt": entry["createdAt"],
                    "lastEditedAt": entry["lastEditedAt"],
                    "url": None,
                }
        except FileNotFoundError:
            raise TrackerError(f"issue #{num} not found") from None

    def close_issue(
        self,
        number: int | str,
        *,
        reason: str | None = None,
        comment: str | None = None,
    ) -> dict[str, Any]:
        """Close a local issue explicitly, recording reason, closedAt, optional comment, and event."""
        num = parse_number(number, "issue number")
        low_reason = "completed" if reason is None else reason.lower()
        if low_reason not in _ALLOWED_CLOSE_REASONS:
            raise ValueError(
                f"invalid close reason {reason!r} (expected one of {', '.join(sorted(_ALLOWED_CLOSE_REASONS))})"
            )
        try:
            with self._open_dir(create=False) as dir_fd, _lock_dir(dir_fd, self._file_mode, self.issues_dir):
                issue = self._read_issue(dir_fd, num)
                ts = _utc_now()
                issue["state"] = "closed"
                issue["stateReason"] = low_reason
                issue["closedAt"] = ts
                if comment is not None:
                    self._append_comment(issue, comment)
                self._write_issue(dir_fd, issue)
                _append_events(
                    dir_fd,
                    [{"number": num, "event": "closed", "reason": low_reason, "actor": DEFAULT_AUTHOR, "createdAt": ts}],
                    self._file_mode,
                    self.issues_dir,
                )
                return {
                    "key": f"#{num}",
                    "number": num,
                    "state": "CLOSED",
                    "stateReason": norm_state_reason(low_reason),
                    "closedAt": ts,
                }
        except FileNotFoundError:
            raise TrackerError(f"issue #{num} not found") from None

    def reopen_issue(self, number: int | str, *, comment: str | None = None) -> dict[str, Any]:
        """Reopen a closed local issue, setting stateReason='REOPENED' and recording a reopened event."""
        num = parse_number(number, "issue number")
        try:
            with self._open_dir(create=False) as dir_fd, _lock_dir(dir_fd, self._file_mode, self.issues_dir):
                issue = self._read_issue(dir_fd, num)
                was_closed = issue["state"] == "closed"
                ts = _utc_now()
                if was_closed:
                    issue["state"] = "open"
                    issue["stateReason"] = "reopened"
                    issue["closedAt"] = None
                if comment is not None:
                    self._append_comment(issue, comment)
                if was_closed or comment is not None:
                    self._write_issue(dir_fd, issue)
                if was_closed:
                    _append_events(
                        dir_fd,
                        [{"number": num, "event": "reopened", "actor": DEFAULT_AUTHOR, "createdAt": ts}],
                        self._file_mode,
                        self.issues_dir,
                    )
                return {
                    "key": f"#{num}",
                    "number": num,
                    "state": "OPEN",
                    "stateReason": norm_state_reason(issue.get("stateReason")),
                }
        except FileNotFoundError:
            raise TrackerError(f"issue #{num} not found") from None

    def list_labels(self) -> list[dict[str, Any]]:
        """List labels stored in `labels.json`, sorted by name."""
        try:
            with self._open_dir(create=False) as dir_fd:
                return _read_labels(dir_fd, self.issues_dir)
        except FileNotFoundError:
            return []

    def create_label(
        self,
        name: str,
        *,
        color: str | None = None,
        description: str | None = None,
    ) -> dict[str, Any]:
        """Create a label in `labels.json` under flock."""
        clean_name = validate_label_name(name)
        clean_color = validate_opt_str(color, "label color")
        clean_desc = validate_opt_str(description, "label description")
        with self._open_dir(create=True) as dir_fd, _lock_dir(dir_fd, self._file_mode, self.issues_dir):
            labels = _read_labels(dir_fd, self.issues_dir)
            if any(item["name"] == clean_name for item in labels):
                raise TrackerError(f"label {clean_name!r} already exists")
            entry = {"name": clean_name, "color": clean_color, "description": clean_desc}
            labels.append(entry)
            labels.sort(key=lambda item: item["name"])
            payload = (json.dumps(labels, ensure_ascii=False, indent=2, sort_keys=True) + "\n").encode("utf-8")
            _write_atomic(dir_fd, LABELS_FILE, payload, self._file_mode, self.issues_dir)
            return dict(entry)

    def label_events(self, number: int | str) -> list[dict[str, Any]]:
        """Return chronological labeled/unlabeled events for an issue from `events.jsonl`."""
        num = parse_number(number, "issue number")
        try:
            with self._open_dir(create=False) as dir_fd:
                self._read_issue(dir_fd, num)
                events = _read_events(dir_fd, self.issues_dir)
        except FileNotFoundError:
            raise TrackerError(f"issue #{num} not found") from None
        return [
            {
                "__typename": "LabeledEvent" if ev["event"] == "labeled" else "UnlabeledEvent",
                "event": ev["event"],
                "createdAt": ev["createdAt"],
                "actor": {"login": ev["actor"]},
                "label": {"name": ev["label"]},
            }
            for ev in events
            if ev["number"] == num and ev["event"] in ("labeled", "unlabeled")
        ]

    def search_issues(self, query: str, *, limit: int | None = None) -> list[dict[str, Any]]:
        """Search all issues (open and closed) across number, title, body, labels, and comments."""
        if not isinstance(query, str) or not query.strip():
            raise ValueError("search query must be a non-empty string")
        eff_limit = _validate_limit(limit)
        terms = query.lower().split()
        matches: list[dict[str, Any]] = []
        for issue in self.list_issues(state="all"):
            if _matches_search(issue, terms):
                matches.append(issue)
                if eff_limit is not None and len(matches) >= eff_limit:
                    break
        return matches

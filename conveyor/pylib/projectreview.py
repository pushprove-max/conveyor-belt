# SPDX-License-Identifier: Apache-2.0
"""Pack command extraction, review approval validation, and checkout verification for project add/create.

Reads `.conveyor/project.json` through the shared `pylib.tracker.cli._read_pack` helper without executing
any project command, validates `reviewed: {commit, commands}` with a strict allowlist, and verifies both
the commit SHA and raw `.conveyor/project.json` bytes against the inspected commit before setup runs.
"""
import hashlib
import json
import os
import re
import subprocess
import sys
from collections.abc import Sequence
from typing import Any

from . import local_checkout, nofollow
from .tracker import cli as tracker_cli
from .tracker.base import TrackerError

CHANGED_MSG = "The project changed after you read it: inspect it again"
_REVIEWED_KEYS = frozenset({"commit", "commands"})
_COMMIT_SHA_RE = re.compile(r"^[0-9a-f]{40}([0-9a-f]{24})?$")
_SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
_REVIEWED_STATE_KEYS = frozenset({"commit", "packSha256"})
_GIT_TIMEOUT = 15
_SINGLE_COMMAND_FIELDS: tuple[tuple[str, ...], ...] = (
    ("test", "command"),
    ("test", "fileCommand"),
    ("test", "poolCommand"),
    ("test", "checkCommand"),
    ("test", "main"),
    ("test", "full"),
    ("test", "changed"),
    ("worktree", "setup"),
    ("coverageMap", "command"),
    ("release", "after"),
    ("release", "versionCommand"),
    ("review", "screenshots", "command"),
)


def _get_nested(obj: dict[str, Any], path: tuple[str, ...]) -> Any:
    cur: Any = obj
    for key in path:
        if not isinstance(cur, dict):
            return None
        cur = cur.get(key)
    return cur


def _add_command(out: list[dict[str, str]], field: str, value: Any) -> None:
    if isinstance(value, str) and value:
        out.append({"field": field, "command": value})


def _extract_list_commands(out: list[dict[str, str]], items: Any, field_prefix: str, key: str | None = None) -> None:
    if not isinstance(items, list):
        return
    for idx, item in enumerate(items):
        if key is None:
            _add_command(out, f"{field_prefix}[{idx}]", item)
        elif isinstance(item, dict):
            _add_command(out, f"{field_prefix}[{idx}].{key}", item.get(key))


def _extract_checks_commands(out: list[dict[str, str]], checks: Any) -> None:
    if isinstance(checks, list):
        _extract_list_commands(out, checks, "checks")
    elif isinstance(checks, dict):
        _extract_list_commands(out, checks.get("run"), "checks.run")
        _add_command(out, "checks.progress", checks.get("progress"))


def _extract_land_parse(out: list[dict[str, str]], land_parse: Any) -> None:
    if not isinstance(land_parse, dict):
        return
    for glob_key, cmd in land_parse.items():
        if isinstance(glob_key, str):
            _add_command(out, f"land.parse.{glob_key}", cmd)


def extract_pack_commands(pack: dict[str, Any]) -> list[dict[str, str]]:
    """Return `{field, command}` entries for every runnable command field in a pack object."""
    if not isinstance(pack, dict):
        return []
    out: list[dict[str, str]] = []
    for path in _SINGLE_COMMAND_FIELDS:
        _add_command(out, ".".join(path), _get_nested(pack, path))
    _extract_list_commands(out, _get_nested(pack, ("test", "wholeCommands")), "test.wholeCommands")
    lint = _get_nested(pack, ("lint", "commands"))
    for key in ("run", "fix"):
        _extract_list_commands(out, lint, "lint.commands", key)
    _extract_checks_commands(out, pack.get("checks"))
    _extract_land_parse(out, _get_nested(pack, ("land", "parse")))
    return out


def read_pack_commands(
    root: str,
    *,
    error_cls: type[Exception],
    redact_fn: Any,
    raw_urls: Sequence[str] = (),
) -> list[dict[str, str]]:
    """Read `.conveyor/project.json` under `root` via the shared pack reader and list its commands."""
    try:
        pack = tracker_cli._read_pack(root)
    except TrackerError as err:
        raise error_cls(f"could not read .conveyor/project.json: {redact_fn(str(err), raw_urls)}") from None
    return extract_pack_commands(pack)


def validate_reviewed(raw: Any, usage_error: type[Exception]) -> dict[str, Any] | None:
    """Validate optional `reviewed: {commit, commands: true|false}` using a strict allowlist."""
    if raw is None:
        return None
    if not isinstance(raw, dict):
        raise usage_error("reviewed must be a JSON object with 'commit' and 'commands'")
    extra = sorted(set(raw) - _REVIEWED_KEYS)
    if extra:
        raise usage_error(f"reviewed has unknown key(s): {', '.join(extra)}")
    missing = sorted(_REVIEWED_KEYS - set(raw))
    if missing:
        raise usage_error(f"reviewed is missing required key(s): {', '.join(missing)}")
    commit = raw["commit"]
    commands = raw["commands"]
    if not isinstance(commit, str) or not _COMMIT_SHA_RE.fullmatch(commit):
        raise usage_error("reviewed.commit must be a full lowercase hexadecimal commit SHA (40 or 64 chars)")
    if not isinstance(commands, bool):
        raise usage_error("reviewed.commands must be a boolean")
    return {"commit": commit, "commands": commands}


def _git_bytes(args: list[str]) -> subprocess.CompletedProcess[bytes]:
    env = dict(os.environ)
    env["GIT_OPTIONAL_LOCKS"] = "0"
    env["GIT_TERMINAL_PROMPT"] = "0"
    return subprocess.run(
        ["git", "-c", "core.fsmonitor=false", *args],
        stdin=subprocess.DEVNULL,
        capture_output=True,
        env=env,
        timeout=_GIT_TIMEOUT,
        check=False,
    )


def _read_worktree_pack_bytes(root: str) -> tuple[bool, bytes | None]:
    """Return `(ok, bytes_or_none)` for `.conveyor/project.json` without following symlinks."""
    try:
        with nofollow.directory(root, ".conveyor") as dir_fd:
            raw = nofollow.read_regular_file(dir_fd, "project.json", local_checkout.PACK_MAX, label="project.json")
        return True, raw
    except FileNotFoundError:
        return True, None
    except (OSError, ValueError):
        return False, None


def _read_commit_pack_bytes(root: str, commit: str) -> tuple[bool, bytes | None]:
    """Return `(ok, bytes_or_none)` for `<commit>:.conveyor/project.json`."""
    try:
        ls = _git_bytes(["-C", root, "ls-tree", "-z", "--", commit, ".conveyor/project.json"])
    except (OSError, subprocess.TimeoutExpired):
        return False, None
    if ls.returncode != 0:
        return False, None
    if not ls.stdout:
        return True, None
    try:
        show = _git_bytes(["-C", root, "show", f"{commit}:.conveyor/project.json"])
    except (OSError, subprocess.TimeoutExpired):
        return False, None
    if show.returncode != 0:
        return False, None
    return True, show.stdout


def _read_head_commit(root: str) -> str | None:
    try:
        res = _git_bytes(["-C", root, "rev-parse", "--verify", "HEAD"])
    except (OSError, subprocess.TimeoutExpired):
        return None
    if res.returncode != 0:
        return None
    sha = res.stdout.decode("ascii", "ignore").strip()
    return sha if _COMMIT_SHA_RE.fullmatch(sha) else None


def verify_pack_matches_commit(root: str, commit: str) -> tuple[bool, str]:
    """Return `(True, '')` when working-tree pack bytes match `<commit>:.conveyor/project.json`."""
    ok_c, committed = _read_commit_pack_bytes(root, commit)
    ok_w, working = _read_worktree_pack_bytes(root)
    if not ok_c or not ok_w or working != committed:
        return False, CHANGED_MSG
    return True, ""


def verify_reviewed_checkout(root: str, expected_commit: str) -> tuple[bool, str]:
    """Return `(True, '')` when `HEAD` and raw `.conveyor/project.json` bytes match `expected_commit`."""
    if not _COMMIT_SHA_RE.fullmatch(expected_commit):
        return False, CHANGED_MSG
    head = _read_head_commit(root)
    if head != expected_commit:
        return False, CHANGED_MSG
    return verify_pack_matches_commit(root, expected_commit)


def has_pack_commands(root: str) -> bool:
    """Return True when `.conveyor/project.json` names runnable commands, or when the pack cannot be read."""
    try:
        pack = tracker_cli._read_pack(root)
    except TrackerError:
        return True
    return bool(extract_pack_commands(pack))


def _pack_sha256(raw: bytes | None) -> str | None:
    if raw is None:
        return None
    return hashlib.sha256(raw).hexdigest()


def _strip_tracker_key(raw: bytes | None) -> tuple[bool, Any]:
    if raw is None:
        return True, None
    try:
        data = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, ValueError):
        return False, None
    if not isinstance(data, dict):
        return False, None
    return True, {k: v for k, v in data.items() if k != "tracker"}


def verify_pack_matches_head(root: str) -> tuple[bool, str]:
    """Return `(True, '')` when working-tree pack bytes match `HEAD:.conveyor/project.json`."""
    head = _read_head_commit(root)
    if head is None:
        return False, CHANGED_MSG
    return verify_pack_matches_commit(root, head)


def verify_pack_matches_head_ignore_tracker(root: str) -> tuple[bool, str]:
    """Return `(True, '')` when working-tree pack matches `HEAD` except for top-level `tracker`."""
    head = _read_head_commit(root)
    if head is None:
        return False, CHANGED_MSG
    ok_c, committed = _read_commit_pack_bytes(root, head)
    ok_w, working = _read_worktree_pack_bytes(root)
    if not ok_c or not ok_w:
        return False, CHANGED_MSG
    if working == committed:
        return True, ""
    ok_ct, stripped_c = _strip_tracker_key(committed)
    ok_wt, stripped_w = _strip_tracker_key(working)
    if not ok_ct or not ok_wt or stripped_w != stripped_c:
        return False, CHANGED_MSG
    return True, ""


def read_reviewed_state(root: str) -> dict[str, Any] | None:
    """Return `{commit, packSha256}` for the current checkout, or None if HEAD or the pack cannot be read."""
    head = _read_head_commit(root)
    if head is None:
        return None
    ok_w, working = _read_worktree_pack_bytes(root)
    if not ok_w:
        return None
    return {"commit": head, "packSha256": _pack_sha256(working)}


def verify_saved_state(root: str, state_path: str) -> tuple[bool, str]:
    """Verify HEAD and working-tree pack sha256 against a saved `{commit, packSha256}` JSON file."""
    try:
        with open(state_path, encoding="utf-8") as fh:
            data = json.load(fh)
    except (OSError, UnicodeDecodeError, ValueError):
        return False, CHANGED_MSG
    if not isinstance(data, dict) or set(data) != _REVIEWED_STATE_KEYS:
        return False, CHANGED_MSG
    expected_commit = data["commit"]
    expected_hash = data["packSha256"]
    if not isinstance(expected_commit, str) or not _COMMIT_SHA_RE.fullmatch(expected_commit):
        return False, CHANGED_MSG
    if expected_hash is not None and (not isinstance(expected_hash, str) or not _SHA256_RE.fullmatch(expected_hash)):
        return False, CHANGED_MSG
    cur = read_reviewed_state(root)
    if cur is None or cur["commit"] != expected_commit or cur["packSha256"] != expected_hash:
        return False, CHANGED_MSG
    return True, ""


def cmd_verify_reviewed(args: list[str], usage_error: type[Exception]) -> int:
    if len(args) == 2 and args[1] == "--head-pack-only":
        ok, msg = verify_pack_matches_head(args[0])
    elif len(args) == 2 and args[1] == "--head-pack-ignore-tracker":
        ok, msg = verify_pack_matches_head_ignore_tracker(args[0])
    elif len(args) == 3 and args[1] == "--commit":
        ok, msg = verify_reviewed_checkout(args[0], args[2])
    elif len(args) == 3 and args[1] == "--saved":
        ok, msg = verify_saved_state(args[0], args[2])
    else:
        raise usage_error(
            "_verify-reviewed requires <dir> (--commit <sha> | --head-pack-only | --head-pack-ignore-tracker | --saved <file>)"
        )
    if not ok:
        sys.stderr.write(f"{msg}\n")
        return 1
    return 0


def cmd_reviewed_state(args: list[str], usage_error: type[Exception]) -> int:
    if len(args) != 1:
        raise usage_error("_reviewed-state requires <dir>")
    state = read_reviewed_state(args[0])
    if state is None:
        sys.stderr.write(f"{CHANGED_MSG}\n")
        return 1
    sys.stdout.write(json.dumps(state) + "\n")
    return 0


def cmd_has_pack_commands(args: list[str], usage_error: type[Exception]) -> int:
    if len(args) != 1:
        raise usage_error("_has-pack-commands requires <dir>")
    return 0 if has_pack_commands(args[0]) else 1

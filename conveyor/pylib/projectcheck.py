# SPDX-License-Identifier: Apache-2.0
"""Tracker reachability check helper for `conveyor.sh project add|create` (split from `pylib/project.py`)."""
import contextlib
import json
import os
import sys
from typing import Any, Protocol

from .forge.slug import parse_remote
from .tracker import auth as tracker_auth
from .tracker import cli as tracker_cli
from .tracker.base import TrackerError
from .tracker.linear_config import forge_pairing_check


def apply_remote_defaults(tracker: dict[str, Any], parsed_remote: Any) -> dict[str, Any]:
    """Return a copy of tracker with host/repo filled from parsed_remote for GitHub/GitLab."""
    out = dict(tracker)
    if parsed_remote is not None and out.get("type") in ("github", "gitlab"):
        out.setdefault("host", parsed_remote.host)
        out.setdefault("repo", parsed_remote.slug)
    return out


class _ReadAnswers(Protocol):
    def __call__(self, path: str, allowed_keys: frozenset[str] = ...) -> dict[str, Any]: ...


def _parse_check_tracker_args(args: list[str], usage_error: type[Exception]) -> tuple[str, bool]:
    spec_path: str | None = None
    has_token = False
    idx = 0
    while idx < len(args):
        arg = args[idx]
        if arg == "--has-token":
            has_token = True
            idx += 1
        elif arg == "--spec":
            if idx + 1 >= len(args):
                raise usage_error("--spec requires a file path")
            spec_path = args[idx + 1]
            idx += 2
        else:
            raise usage_error(f"unknown option {arg!r}")
    if spec_path is None:
        raise usage_error("missing --spec <file>")
    return spec_path, has_token


def _redact_all(text: str, secrets: list[str]) -> str:
    for secret in secrets:
        text = tracker_cli._redact_secret(text, secret)
    return text


def _prepare_check_tracker(
    tracker: dict[str, Any], auth_ref: Any, token: str | None, usage_error: type[Exception]
) -> tuple[dict[str, Any], dict[str, str], Any, list[str]]:
    secrets = [token] if token else []
    env = dict(os.environ)
    env.pop(tracker_auth.TOKEN_HOST_ENV, None)
    if isinstance(auth_ref, dict) and tracker.get("authRef") == auth_ref.get("ref"):
        method = auth_ref.get("method")
        ref = auth_ref["ref"]
        entry = {k: v for k, v in auth_ref.items() if k != "ref"}
        if method == "env" and isinstance(entry.get("envVar"), str) and env.get(entry["envVar"]):
            secrets.append(env[entry["envVar"]])
        if method == "token" and token is not None and tracker["type"] != "github":
            return tracker, env, tracker_auth.scoped_entry(ref, {**entry, "token": token}), secrets
        if method in ("env", "cli"):
            return tracker, env, tracker_auth.scoped_entry(ref, entry), secrets
        if method == "token" and token is None:
            return tracker, env, contextlib.nullcontext(), secrets
    if token is not None:
        if tracker["type"] == "local":
            raise usage_error("--token-stdin is not supported for tracker type 'local'")
        test_tracker = {k: v for k, v in tracker.items() if k != "authRef"}
        return test_tracker, tracker_cli._token_env(test_tracker, token, base_env=env), contextlib.nullcontext(), secrets
    return tracker, env, contextlib.nullcontext(), secrets


def cmd_check_tracker(
    args: list[str],
    usage_error: type[Exception],
    read_answers_file: _ReadAnswers,
    allowed_keys: frozenset[str],
) -> int:
    """Run tracker reachability checks for a temporary `_check-tracker` spec file."""
    spec_path, has_token = _parse_check_tracker_args(args, usage_error)
    data = read_answers_file(spec_path, allowed_keys=allowed_keys)
    raw_remote_url = data.get("remoteUrl")
    has_remote_url = isinstance(raw_remote_url, str) and bool(raw_remote_url)
    auth_only = data.get("authOnly", False)
    if not isinstance(auth_only, bool):
        raise usage_error("authOnly must be a boolean")
    try:
        tracker = tracker_cli._validate_tracker_block(data.get("tracker"), "tracker")
        # A remoteUrl check targets that repository address, never a git repo enclosing cwd (e.g. ~/.config).
        root = None if has_remote_url else tracker_cli._git_toplevel()
        pack = tracker_cli._read_pack(root)
    except TrackerError as err:
        raise usage_error(str(err)) from None
    if auth_only and tracker["type"] != "github":
        raise usage_error("authOnly is only supported for tracker type 'github'")
    if has_remote_url:
        tracker = apply_remote_defaults(tracker, parse_remote(raw_remote_url))
    token = tracker_auth._read_token_stdin() if has_token else None
    test_tracker, env, scoped_cm, secrets = _prepare_check_tracker(tracker, data.get("authRef"), token, usage_error)
    remote_url = (
        raw_remote_url
        if (tracker["type"] in ("linear", "jira") and has_remote_url and tracker.get("forge", "auto") != "none")
        else None
    )
    if remote_url is not None:
        test_tracker = {**test_tracker, "forge": "none"}
    try:
        with scoped_cm:
            if auth_only:
                _h, _r, _v, checks = tracker_cli._run_test_checks(
                    test_tracker, root, remote=tracker_cli._default_remote(pack), env=env, auth_only=True
                )
            else:
                _h, _r, _v, checks = tracker_cli._run_test_checks(
                    test_tracker, root, remote=tracker_cli._default_remote(pack), env=env
                )
    except (TrackerError, tracker_auth.AuthError) as err:
        sys.stderr.write(f"conveyor: tracker: {_redact_all(str(err), secrets)}\n")
        return 1
    if remote_url is not None:
        forge_check = forge_pairing_check(
            tracker.get("forge", "auto"), tracker_cli._default_remote(pack), remote_url=remote_url
        )
        checks = [forge_check if item.get("name") == "forge" else item for item in checks]
    for secret in secrets:
        checks = tracker_cli._redact_checks(checks, secret)
    ok = all(item["ok"] for item in checks)
    sys.stdout.write(json.dumps({"ok": ok, "checks": checks}) + "\n")
    return 0 if ok else 1

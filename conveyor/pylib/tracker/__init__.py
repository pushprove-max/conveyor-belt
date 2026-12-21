# SPDX-License-Identifier: Apache-2.0
"""Tracker factory resolution and lazy contract re-exports for Conveyor issue trackers.

Submodules are imported lazily so `runpy.run_module('pylib.tracker.auth')` and
`runpy.run_module('pylib.tracker.cli')` never trigger runpy's pre-import RuntimeWarning.
"""
from __future__ import annotations

from collections.abc import Mapping
from typing import TYPE_CHECKING, Any

if TYPE_CHECKING:
    from ..forge.base import ForgeBase
    from .base import TrackerBase

__all__ = [
    "CAPABILITY_KEYS",
    "TRACKER_TYPES",
    "TrackerBase",
    "TrackerError",
    "UnsupportedCapabilityError",
    "capabilities_for",
    "get_forge",
    "get_tracker",
    "resolve_tracker_config",
]

_BASE_EXPORTS = frozenset({
    "CAPABILITY_KEYS",
    "TRACKER_TYPES",
    "TrackerBase",
    "TrackerError",
    "UnsupportedCapabilityError",
    "capabilities_for",
})


def __getattr__(name: str) -> Any:
    if name in _BASE_EXPORTS:
        from . import base

        return getattr(base, name)
    raise AttributeError(f"module {__name__!r} has no attribute {name!r}")


def resolve_tracker_config(
    config: Mapping[str, Any] | None = None,
    *,
    repo_root: str | None = None,
    env: Mapping[str, str] | None = None,
) -> dict[str, Any]:
    """Resolve effective tracker settings from explicit config or `.conveyor/project.json`."""
    from . import cli
    from .base import TRACKER_TYPES, TrackerError

    root = repo_root if repo_root is not None else cli._git_toplevel()
    pack = cli._read_pack(root) if config is None else {}
    raw = cli._tracker_block(pack) if config is None else dict(config)
    tracker_type = raw.get("type", "github")
    if not isinstance(tracker_type, str) or tracker_type not in TRACKER_TYPES:
        raise TrackerError(
            f"invalid tracker.type {tracker_type!r} (expected one of {', '.join(TRACKER_TYPES)})"
        )
    out = dict(raw)
    out["type"] = tracker_type
    if "remote" not in out:
        out["remote"] = cli._default_remote(pack)
    if tracker_type in ("github", "gitlab"):
        if tracker_type == "github":
            from ..forge.github import resolve_host, validate_repo
        else:
            from ..forge.gitlab import resolve_host, validate_repo

        raw_host = out.get("host")
        if raw_host is not None and not isinstance(raw_host, str):
            raise TrackerError(f"invalid tracker.host {raw_host!r}: expected a hostname string")
        try:
            out["host"] = resolve_host(raw_host, env)
        except ValueError as err:
            raise TrackerError(str(err)) from None
        raw_repo = out.get("repo")
        if raw_repo is not None and raw_repo != "":
            try:
                out["repo"] = validate_repo(raw_repo)
            except ValueError as err:
                raise TrackerError(str(err)) from None
    elif tracker_type == "local":
        from .local import (
            DEFAULT_REPO_PATH,
            DEFAULT_STATE_SUBDIR,
            validate_rel_dir,
            validate_storage,
        )

        out["storage"] = validate_storage(out.get("storage"))
        default_rel = DEFAULT_STATE_SUBDIR if out["storage"] == "state" else DEFAULT_REPO_PATH
        out["path"] = validate_rel_dir(out.get("path"), default_rel)
    out["repoRoot"] = root
    return out


def get_tracker(
    config: Mapping[str, Any] | None = None,
    *,
    repo_root: str | None = None,
    env: Mapping[str, str] | None = None,
) -> TrackerBase:
    """Instantiate the active tracker driver for the project or explicit config."""
    from .base import TrackerError

    cfg = resolve_tracker_config(config, repo_root=repo_root, env=env)
    tracker_type = cfg["type"]
    if tracker_type == "github":
        from .github import GitHubTracker

        return GitHubTracker(
            host=cfg["host"],
            repo=cfg.get("repo"),
            remote=cfg.get("remote", "origin"),
            repo_root=cfg.get("repoRoot"),
            env=env,
        )
    if tracker_type == "local":
        from .local import LocalTracker

        return LocalTracker(
            storage=cfg.get("storage"),
            path=cfg.get("path"),
            visibility=cfg.get("visibility"),
            repo_root=cfg.get("repoRoot"),
            env=env,
        )
    raise TrackerError(f"tracker driver for {tracker_type!r} is not implemented yet")


def get_forge(
    config: Mapping[str, Any] | None = None,
    *,
    repo_root: str | None = None,
    env: Mapping[str, str] | None = None,
) -> ForgeBase | None:
    """Instantiate the active forge driver, or return None when `tracker.forge == 'none'`."""
    from .base import TrackerError

    cfg = resolve_tracker_config(config, repo_root=repo_root, env=env)
    if cfg.get("forge") == "none":
        return None
    tracker_type = cfg["type"]
    if tracker_type == "github":
        from ..forge.github import GitHubForge

        return GitHubForge(
            host=cfg["host"],
            repo=cfg.get("repo"),
            remote=cfg.get("remote", "origin"),
            repo_root=cfg.get("repoRoot"),
            env=env,
        )
    if tracker_type == "gitlab":
        from ..forge.gitlab import GitLabForge

        auth_ref = cfg.get("authRef")
        if auth_ref is not None and (not isinstance(auth_ref, str) or not auth_ref):
            raise TrackerError("invalid tracker.authRef: expected a non-empty string")
        return GitLabForge(
            host=cfg["host"],
            repo=cfg.get("repo"),
            remote=cfg.get("remote", "origin"),
            auth_ref=auth_ref,
            repo_root=cfg.get("repoRoot"),
            env=env,
        )
    raise TrackerError(f"forge driver for {tracker_type!r} is not implemented yet")

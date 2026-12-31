# SPDX-License-Identifier: Apache-2.0
"""Optional Forge contract for PR/MR lifecycle, commit statuses, releases, and repository visibility."""
from __future__ import annotations

import os
from abc import ABC, abstractmethod
from collections.abc import Callable, Mapping
from typing import Any

from .. import local_checkout
from ..tracker import auth as tracker_auth


class ForgeError(RuntimeError):
    """Base error for forge contract failures."""


def check_token(raw: object, source: str) -> str:
    # Never include the token value in exception messages.
    if not isinstance(raw, str) or not raw:
        raise ForgeError(f"{source} is empty")
    if local_checkout._has_control(raw) or any(c.isspace() for c in raw):
        raise ForgeError(f"{source} contains invalid whitespace or control characters")
    return raw


def load_auth_entry(
    auth_ref: str,
    *,
    expected_type: str,
    host: str,
    env: Mapping[str, str],
    validate_host: Callable[[str | None], str],
    fallback_os_env: bool = False,
    host_msg: str = "configured for host",
) -> tuple[str, dict[str, Any]]:
    store_env = env if (not fallback_os_env or env.get("XDG_CONFIG_HOME") or env.get("HOME")) else os.environ
    try:
        clean_ref = tracker_auth._validate_ref(auth_ref)
        entry = tracker_auth.get_ref(clean_ref, path=tracker_auth.auth_path(store_env))
    except tracker_auth.AuthError as err:
        msg = str(err)
        if "not found in tracker-auth.json" in msg:
            raise ForgeError(
                f"authRef {auth_ref!r} not found in tracker-auth.json; "
                f"run conveyor.sh tracker auth set {auth_ref} --type {expected_type} --method <cli|env|token>"
            ) from None
        raise ForgeError(msg) from None

    if entry["type"] != expected_type:
        raise ForgeError(f"authRef {clean_ref!r} is for type {entry['type']!r}, expected {expected_type!r}")
    if "host" in entry:
        try:
            entry_host = validate_host(entry["host"])
        except (TypeError, ValueError) as err:
            raise ForgeError(f"authRef {clean_ref!r} has invalid host: {err}") from None
        if entry_host != host:
            raise ForgeError(f"authRef {clean_ref!r} is {host_msg} {entry_host!r}, not {host!r}")
    return clean_ref, entry


class ForgeBase(ABC):
    """Abstract contract implemented by every optional Conveyor Git forge adapter."""

    @abstractmethod
    def repo_slug(self) -> str:
        """Return the normalized repository slug for this forge repository."""

    @abstractmethod
    def repo_visibility(self) -> str:
        """Return repository visibility (for example 'public' or 'private')."""

    @abstractmethod
    def pr_list(
        self,
        *,
        state: str | None = None,
        head: str | None = None,
        base: str | None = None,
    ) -> list[dict[str, Any]]:
        """List pull or merge requests matching the optional state, head, and base filters."""

    @abstractmethod
    def pr_view(self, number: int | str) -> dict[str, Any]:
        """Fetch details for a single pull or merge request."""

    @abstractmethod
    def pr_create(
        self,
        *,
        title: str,
        body: str = "",
        head: str,
        base: str,
        draft: bool = False,
    ) -> dict[str, Any]:
        """Create a pull or merge request."""

    @abstractmethod
    def pr_edit(
        self,
        number: int | str,
        *,
        title: str | None = None,
        body: str | None = None,
    ) -> dict[str, Any]:
        """Update a pull or merge request's title or body."""

    @abstractmethod
    def pr_merge(self, number: int | str, *, method: str | None = None, head: str | None = None) -> dict[str, Any]:
        """Merge a pull or merge request using an optional merge method."""

    @abstractmethod
    def merge_commit_allowed(self) -> bool:
        """Return True when the forge allows standard merge commits on the repository."""

    @abstractmethod
    def commit_status_get(self, ref: str) -> list[dict[str, Any]]:
        """Return commit status entries recorded for ref."""

    @abstractmethod
    def commit_status_set(
        self,
        ref: str,
        *,
        state: str,
        context: str,
        description: str = "",
        target_url: str | None = None,
    ) -> dict[str, Any]:
        """Record a commit status check on ref."""

    @abstractmethod
    def release_create(
        self,
        tag: str,
        *,
        title: str = "",
        notes: str = "",
        draft: bool = False,
        prerelease: bool = False,
    ) -> dict[str, Any]:
        """Create a release for tag."""

    def ci_state(self, ref: str, names: list[str], timeout_sec: float = 20) -> dict[str, Any]:
        """Read named remote CI check runs and commit statuses for ref."""
        raise ForgeError("remote CI checks are not supported on this forge")

    def repo_url(self) -> str:
        """Return https://<host>/<owner>/<name>, the start of each GitHub link of this repository."""
        raise ForgeError("GitHub links are not supported on this forge")

    def actions_get(self, path: str) -> str:
        """Read one GitHub Actions job or job log as text."""
        raise ForgeError("GitHub Actions jobs are not supported on this forge")

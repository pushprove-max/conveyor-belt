# SPDX-License-Identifier: Apache-2.0
"""Optional Forge contract for PR/MR lifecycle, commit statuses, releases, and repository visibility."""
from abc import ABC, abstractmethod
from typing import Any


class ForgeError(RuntimeError):
    """Base error for forge contract failures."""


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
    def pr_merge(self, number: int | str, *, method: str | None = None) -> dict[str, Any]:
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

# SPDX-License-Identifier: Apache-2.0
"""Normalized Tracker contract and capability descriptors for issue tracker providers."""
from abc import ABC, abstractmethod
from typing import Any

from .auth import AUTH_TYPES

TRACKER_TYPES = AUTH_TYPES
PLACE_CHANGED = "the project's issue tracker was changed after this work began; nothing sent. Set it back to go on"

CAPABILITY_KEYS = (
    "comments",
    "search",
    "labels",
    "create_label",
    "label_events",
    "edit_history",
    "subissues",
    "rate_limit",
    "close_on_push",
    "forge",
    "issue_url",
    "auth_required",
)

_DEFAULT_CAPABILITIES: dict[str, dict[str, bool]] = {
    "github": {
        "comments": True,
        "search": True,
        "labels": True,
        "create_label": True,
        "label_events": True,
        "edit_history": True,
        "subissues": True,
        "rate_limit": True,
        "close_on_push": True,
        "forge": True,
        "issue_url": True,
        "auth_required": True,
    },
    "gitlab": {
        "comments": True,
        "search": True,
        "labels": True,
        "create_label": True,
        "label_events": True,
        "edit_history": False,
        "subissues": True,
        "rate_limit": True,
        "close_on_push": True,
        "forge": True,
        "issue_url": True,
        "auth_required": True,
    },
    "azure-devops": {
        "comments": True,
        "search": True,
        "labels": True,
        "create_label": False,
        "label_events": True,
        "edit_history": False,
        "subissues": True,
        "rate_limit": True,
        # Keep false until cardsubject() emits Fixes #N and pushclosed() polls non-GitHub trackers.
        "close_on_push": False,
        "forge": True,
        "issue_url": True,
        "auth_required": True,
    },
    "linear": {
        "comments": True,
        "search": True,
        "labels": True,
        "create_label": True,
        "label_events": True,
        "edit_history": False,
        "subissues": True,
        "rate_limit": True,
        "close_on_push": False,
        "forge": False,
        "issue_url": True,
        "auth_required": True,
    },
    "jira": {
        "comments": True,
        "search": True,
        "labels": True,
        "create_label": False,
        "label_events": True,
        "edit_history": False,
        "subissues": True,
        "rate_limit": True,
        "close_on_push": False,
        "forge": False,
        "issue_url": True,
        "auth_required": True,
    },
    "local": {
        "comments": True,
        "search": True,
        "labels": True,
        "create_label": True,
        "label_events": True,
        "edit_history": False,
        "subissues": False,
        "rate_limit": False,
        "close_on_push": False,
        "forge": False,
        "issue_url": False,
        "auth_required": False,
    },
}


class TrackerError(RuntimeError):
    """Base error for tracker contract and CLI failures."""


class UnsupportedCapabilityError(TrackerError):
    """Raised when an optional tracker operation is not supported by a provider."""


def capabilities_for(tracker_type: str) -> dict[str, bool]:
    """Return a fresh copy of the default capability descriptor for tracker_type."""
    if not isinstance(tracker_type, str) or tracker_type not in _DEFAULT_CAPABILITIES:
        raise ValueError(
            f"unknown tracker type {tracker_type!r} (expected one of {', '.join(TRACKER_TYPES)})"
        )
    return dict(_DEFAULT_CAPABILITIES[tracker_type])


def positive_int(raw: object) -> int | None:
    if isinstance(raw, bool):
        return None
    if isinstance(raw, int):
        return raw if raw > 0 else None
    if isinstance(raw, str) and raw.isascii() and raw.isdigit():
        val = int(raw)
        return val if val > 0 else None
    return None


class TrackerBase(ABC):
    """Abstract contract implemented by every Conveyor issue tracker adapter."""

    @abstractmethod
    def capabilities(self) -> dict[str, bool]:
        """Return the adapter's capability flags keyed by CAPABILITY_KEYS."""

    @abstractmethod
    def auth_status(self) -> dict[str, Any]:
        """Report whether credentials are available without exposing raw secrets."""

    @abstractmethod
    def reach_check(self) -> dict[str, Any]:
        """Verify the configured tracker endpoint or local store is reachable."""

    def check_place(self) -> None:
        """Raise TrackerError unless the place new issues go to answers. A driver with a network reads it once."""
        bad = [item for item in self.reach_check()["checks"] if not item["ok"]]
        if bad:
            raise TrackerError("; ".join(str(item.get("detail") or item["name"]) for item in bad))

    @abstractmethod
    def list_issues(
        self,
        *,
        state: str | None = None,
        labels: list[str] | None = None,
        limit: int | None = None,
    ) -> list[dict[str, Any]]:
        """List normalized issues matching the optional state, label, and limit filters."""

    @abstractmethod
    def get_issue(self, number: int | str) -> dict[str, Any]:
        """Fetch one normalized issue by number or identifier."""

    @abstractmethod
    def create_issue(
        self,
        title: str,
        body: str = "",
        *,
        labels: list[str] | None = None,
    ) -> dict[str, Any]:
        """Create a new issue and return its normalized record."""

    @abstractmethod
    def edit_issue(
        self,
        number: int | str,
        *,
        title: str | None = None,
        body: str | None = None,
        labels: list[str] | None = None,
    ) -> dict[str, Any]:
        """Edit an existing issue and return its updated normalized record."""

    @abstractmethod
    def comment_issue(self, number: int | str, body: str) -> dict[str, Any]:
        """Add a comment to an issue and return the normalized comment record."""

    @abstractmethod
    def close_issue(self, number: int | str, *, reason: str | None = None) -> dict[str, Any]:
        """Close an issue with an optional reason."""

    @abstractmethod
    def reopen_issue(self, number: int | str) -> dict[str, Any]:
        """Reopen a closed issue."""

    @abstractmethod
    def list_labels(self) -> list[dict[str, Any]]:
        """List labels available in the tracker."""

    @abstractmethod
    def create_label(
        self,
        name: str,
        *,
        color: str | None = None,
        description: str | None = None,
    ) -> dict[str, Any]:
        """Create a label in the tracker."""

    @abstractmethod
    def label_events(self, number: int | str) -> list[dict[str, Any]]:
        """List label add/remove events for an issue."""

    @abstractmethod
    def search_issues(self, query: str, *, limit: int | None = None) -> list[dict[str, Any]]:
        """Search issues with a query string."""

    @abstractmethod
    def issue_url(self, number: int | str) -> str | None:
        """Return the web URL for an issue, or None when the tracker has no remote URL."""

    def edit_history(self, number: int | str) -> list[dict[str, Any]]:
        """Optional: return revision history entries for an issue."""
        raise UnsupportedCapabilityError(f"{type(self).__name__} does not support edit_history")

    def attach_subissues(self, parent: int | str, children: list[int | str]) -> dict[str, Any]:
        """Optional: link child issues under a parent issue."""
        raise UnsupportedCapabilityError(f"{type(self).__name__} does not support attach_subissues")

    def remove_label(self, number: int | str, label: str) -> None:
        """Optional: take one label off an issue and keep its others, with no more requests than that needs."""
        raise UnsupportedCapabilityError(f"{type(self).__name__} does not support remove_label")

    def stored_bodies(self, bodies: list[str]) -> list[str]:
        """Return each body as a read gives it back once it was filed, with no network call."""
        return list(bodies)

    def rate_limit(self) -> dict[str, Any]:
        """Optional: return current API rate-limit status."""
        raise UnsupportedCapabilityError(f"{type(self).__name__} does not support rate_limit")

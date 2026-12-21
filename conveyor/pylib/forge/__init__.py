# SPDX-License-Identifier: Apache-2.0
"""Optional Git forge contract, remote slug parser, and GitHub/GitLab/Azure Repos forge drivers.

Forge driver modules are imported lazily so `runpy.run_module` never triggers pre-import warnings.
"""
from __future__ import annotations

from typing import Any

from .base import ForgeBase, ForgeError

__all__ = ["AzdoForge", "ForgeBase", "ForgeError", "GitHubForge", "GitLabForge"]


def __getattr__(name: str) -> Any:
    if name == "AzdoForge":
        from .azdo import AzdoForge

        return AzdoForge
    if name == "GitHubForge":
        from .github import GitHubForge

        return GitHubForge
    if name == "GitLabForge":
        from .gitlab import GitLabForge

        return GitLabForge
    raise AttributeError(f"module {__name__!r} has no attribute {name!r}")

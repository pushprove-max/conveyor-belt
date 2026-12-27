# SPDX-License-Identifier: Apache-2.0
"""Resolve a project's code host independently of its issue tracker."""
from __future__ import annotations

from dataclasses import replace

from .. import local_checkout
from ..forge.slug import _SSH_SCHEMES, RemoteSlug, _host_without_port, parse_remote
from .base import TrackerError

_SSH_API_HOSTS = {"ssh.github.com": "github.com", "altssh.gitlab.com": "gitlab.com"}


class UnrecognizedRemote(TrackerError):
    """The configured remote exists, but its URL cannot identify a forge."""


def parse_paired_forge_url(url: str, remote: str = "origin", *, tracker_type: str = "", tracker_host: str = "") -> RemoteSlug:
    """Identify the remote even when no driver can open a pull request on it."""
    eff_remote = remote or "origin"
    parsed = parse_remote(url)
    if parsed is None:
        raise UnrecognizedRemote(f"could not parse git remote {eff_remote!r}; set tracker.forge=none or use a supported remote URL")
    # SSH endpoints can use a different port and hostname from the API.
    if "://" not in url or url.partition("://")[0].strip().lower() in _SSH_SCHEMES:
        host = _host_without_port(parsed.host)
        parsed = replace(parsed, host=_SSH_API_HOSTS.get(host, host))
    if parsed.confidence == "low":
        if tracker_type in ("github", "gitlab") and parsed.host == tracker_host:
            parsed = replace(parsed, provider=tracker_type)
        elif tracker_type == "azure-devops" and parsed.host == tracker_host.partition("/")[0]:
            # Azure DevOps Server can have a base path before collection/project/_git.
            prefix = tracker_host.lower() + "/"
            path = f"{parsed.host}/{parsed.owner_path}"
            parts = path.removeprefix(prefix).split("/")
            if not path.startswith(prefix) or len(parts) != 3 or parts[2] != "_git":
                raise TrackerError(f"invalid Azure DevOps Server path for remote {eff_remote!r}")
            parsed = replace(parsed, provider=tracker_type, host=tracker_host, org=parts[0],
                             project=parts[1], repo=parsed.name, slug=f"{parts[0]}/{parts[1]}/{parsed.name}")
    return parsed


def resolve_paired_forge(remote: str = "origin", repo_root: str | None = None, *,
                         tracker_type: str = "", tracker_host: str = "") -> tuple[str, RemoteSlug | None]:
    """Resolve and validate the paired Git forge coordinates for a checkout."""
    root = repo_root or local_checkout._run(["git", "rev-parse", "--show-toplevel"])
    if not root:
        raise TrackerError("not inside a git repository; set tracker.forge=none or run in a checkout")
    if not isinstance(remote, str) or not remote or remote.startswith("-") or local_checkout._has_control(remote):
        raise TrackerError(f"invalid git remote {remote!r}")
    url = local_checkout._run(["git", "-C", root, "remote", "get-url", "--", remote])
    if not url:
        remotes = local_checkout._run(["git", "-C", root, "remote"])
        if remotes == "":
            return root, None
        if remotes is None or remote in remotes.splitlines():
            raise TrackerError(f"could not read git remote {remote!r}")
        raise TrackerError(f"git remote {remote!r} not found; set tracker.forge=none or configure the remote")
    return root, parse_paired_forge_url(url, remote, tracker_type=tracker_type, tracker_host=tracker_host)

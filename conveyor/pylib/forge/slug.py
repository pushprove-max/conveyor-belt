# SPDX-License-Identifier: Apache-2.0
"""Strict remote URL parser mapping Git remotes to normalized tracker and forge coordinates.

Reuses pylib.local_checkout's canonical URL validation (parse_git_remote, SCP_RE, GIT_SEG_RE,
_norm_git_host) and adds provider classification for GitHub/GHES, GitLab (including nested
subgroups), Azure Repos (dev.azure.com and ssh.dev.azure.com, including %20 spaces), and bare
SSH remotes (single-segment or absolute path).
"""
import re
import urllib.parse
from dataclasses import dataclass
from typing import Any

from .. import local_checkout

_KNOWN_NON_BARE_HOSTS = frozenset({"github.com", "gitlab.com", "dev.azure.com", "ssh.dev.azure.com"})
_SSH_SCHEMES = {"ssh": 22, "git+ssh": 22}
_ADO_SEG_RE = re.compile(r"[a-z0-9._-]+(?:%20[a-z0-9._-]+)*")


@dataclass(frozen=True)
class RemoteSlug:
    """Normalized coordinates extracted from a Git remote URL."""

    provider: str
    host: str
    remote_host: str
    slug: str
    repo: str
    org: str | None = None
    project: str | None = None
    owner_path: str = ""
    name: str = ""
    forge: str = "same"
    confidence: str = "high"

    def suggested_tracker(self) -> dict[str, Any]:
        """Return a non-secret pack.tracker suggestion matching pack.schema.json."""
        if self.provider == "azure-devops":
            return {
                "type": "azure-devops",
                "host": self.host,
                "org": self.org,
                "project": self.project,
                "repo": self.repo,
                "forge": self.forge,
            }
        if self.provider == "ssh":
            return {"type": "local", "forge": "none"}
        tracker_type = "gitlab" if self.provider == "gitlab" else "github"
        return {
            "type": tracker_type,
            "host": self.host,
            "repo": self.repo,
            "forge": self.forge,
        }

    def suggested_forge(self) -> dict[str, Any]:
        """Return suggested forge coordinates for this remote."""
        provider = "none" if self.provider == "ssh" else self.provider
        return {
            "provider": provider,
            "host": self.host,
            "slug": self.slug,
            "mode": self.forge,
        }

    def to_detect_dict(self, *, remote: str, remote_url: str) -> dict[str, Any]:
        """Return the JSON payload emitted by `conveyor.sh tracker detect --json`."""
        return {
            "remote": remote,
            "remoteUrl": redact_remote_url(remote_url),
            "provider": self.provider,
            "host": self.host,
            "remoteHost": self.remote_host,
            "slug": self.slug,
            "org": self.org,
            "project": self.project,
            "repo": self.repo,
            "confidence": self.confidence,
            "tracker": self.suggested_tracker(),
            "forge": self.suggested_forge(),
        }


def _host_without_port(host: str) -> str:
    if host.startswith("["):
        end = host.find("]")
        return host[: end + 1] if end >= 0 else host
    return host.rsplit(":", 1)[0]


def _redact_malformed_url(raw: str) -> str:
    """Strip credentials from a URL with a scheme that urlsplit cannot parse."""
    scheme, rest = raw.split("://", 1)
    scheme_low = scheme.lower()
    if "@" not in rest:
        return raw
    userinfo, hostport = rest.rsplit("@", 1)
    if scheme_low in ("http", "https"):
        return f"{scheme}://{hostport}"
    if scheme_low in _SSH_SCHEMES and ":" in userinfo:
        user = userinfo.split(":", 1)[0]
        return f"{scheme}://{user}@{hostport}" if user else f"{scheme}://{hostport}"
    return raw


def redact_remote_url(url: str) -> str:
    """Strip userinfo from http/https remote URLs and passwords from ssh URLs."""
    raw = url.strip()
    if "://" not in raw:
        return raw
    try:
        parsed = urllib.parse.urlsplit(raw)
        scheme = parsed.scheme.lower()
        if scheme in ("http", "https"):
            if parsed.username is None and parsed.password is None:
                return raw
            keep_user = None
        elif scheme in _SSH_SCHEMES:
            if parsed.password is None:
                return raw
            keep_user = parsed.username
        else:
            return raw
        host = parsed.hostname or ""
    except ValueError:
        return _redact_malformed_url(raw)
    if ":" in host and not host.startswith("["):
        host = f"[{host}]"
    try:
        port = parsed.port
    except ValueError:
        port = None
    netloc = f"{host}:{port}" if port is not None else host
    if keep_user:
        netloc = f"{keep_user}@{netloc}"
    return urllib.parse.urlunsplit((parsed.scheme, netloc, parsed.path, parsed.query, parsed.fragment))


def _split_remote(raw: str, schemes: dict[str, int]) -> tuple[str, str, bool] | None:
    """Return (normalized_host, raw_path, is_ssh) for allowed URL schemes or SCP syntax, else None."""
    if not raw or any(ord(c) <= 32 or ord(c) >= 127 for c in raw) or raw.startswith(("/", ".", "~")):
        return None
    if "\\" in raw:
        return None
    if "://" in raw:
        parsed = urllib.parse.urlsplit(raw)
        scheme = parsed.scheme.lower()
        if scheme not in schemes or parsed.query or parsed.fragment:
            return None
        try:
            port = parsed.port
        except ValueError:
            return None
        host = local_checkout._norm_git_host(parsed.hostname, port=port, default_port=schemes[scheme])
        return (host, parsed.path, scheme in _SSH_SCHEMES) if host is not None else None
    match = local_checkout.SCP_RE.fullmatch(raw)
    if not match:
        return None
    host = local_checkout._norm_git_host(match.group(1), port=None, default_port=22)
    return (host, match.group(2), True) if host is not None else None


def _make_azure_slug(remote_host: str, org: str, project: str, name: str, owner_path: str) -> RemoteSlug:
    return RemoteSlug(
        provider="azure-devops",
        host="dev.azure.com",
        remote_host=remote_host,
        slug=f"{org}/{project}/{name}",
        repo=name,
        org=org,
        project=project,
        owner_path=owner_path,
        name=name,
    )


def _valid_seg(seg: str, pattern: re.Pattern[str]) -> bool:
    return bool(seg) and seg not in (".", "..") and pattern.fullmatch(seg) is not None


def _parse_azure_encoded(host: str, raw_path: str) -> RemoteSlug | None:
    """Parse Azure Repos URLs containing %20 spaces in project or repo names."""
    if host not in ("dev.azure.com", "ssh.dev.azure.com"):
        return None
    path = raw_path.strip("/")
    if not path or "?" in path or "#" in path:
        return None
    parts = [p.lower() for p in path.removesuffix(".git").split("/")]
    if len(parts) != 4:
        return None
    if host == "dev.azure.com":
        if parts[2] != "_git":
            return None
        org, raw_project, raw_repo = parts[0], parts[1], parts[3]
        owner_path = f"{org}/{raw_project.replace('%20', ' ')}/_git"
    else:
        if parts[0] != "v3":
            return None
        org, raw_project, raw_repo = parts[1], parts[2], parts[3]
        owner_path = f"v3/{org}/{raw_project.replace('%20', ' ')}"
    if not _valid_seg(org, local_checkout.GIT_SEG_RE):
        return None
    if not _valid_seg(raw_project, _ADO_SEG_RE) or not _valid_seg(raw_repo, _ADO_SEG_RE):
        return None
    return _make_azure_slug(host, org, raw_project.replace("%20", " "), raw_repo.replace("%20", " "), owner_path)


def _parse_bare_ssh(raw: str, host: str, raw_path: str) -> RemoteSlug | None:
    """Parse single-segment SSH remotes or SSH remotes with an absolute path (:/ or ssh://host//)."""
    path = raw_path.strip("/")
    if not path or "?" in path or "#" in path:
        return None
    is_abs = raw_path.startswith("//") if "://" in raw else raw_path.startswith("/")
    parts = [p.lower() for p in path.removesuffix(".git").split("/")]
    if not is_abs and len(parts) != 1:
        return None
    if any(not _valid_seg(p, local_checkout.GIT_SEG_RE) for p in parts):
        return None
    name = parts[-1]
    owner_path = "/".join(parts[:-1])
    full_path = "/".join(parts)
    return RemoteSlug(
        provider="ssh",
        host=host,
        remote_host=host,
        slug=full_path,
        repo=full_path,
        owner_path=owner_path,
        name=name,
        forge="none",
        confidence="high",
    )


def _classify_multi_segment(remote_host: str, owner_path: str, name: str) -> RemoteSlug | None:
    host_base = _host_without_port(remote_host)
    owner_parts = owner_path.split("/")
    full_path = f"{owner_path}/{name}"

    if host_base == "dev.azure.com":
        if remote_host != "dev.azure.com" or len(owner_parts) != 3 or owner_parts[2] != "_git":
            return None
        return _make_azure_slug(remote_host, owner_parts[0], owner_parts[1], name, owner_path)

    if host_base == "ssh.dev.azure.com":
        if remote_host != "ssh.dev.azure.com" or len(owner_parts) != 3 or owner_parts[0] != "v3":
            return None
        return _make_azure_slug(remote_host, owner_parts[1], owner_parts[2], name, owner_path)

    if host_base == "github.com":
        if len(owner_parts) != 1:
            return None
        return RemoteSlug(
            provider="github",
            host=remote_host,
            remote_host=remote_host,
            slug=full_path,
            repo=full_path,
            org=owner_parts[0],
            owner_path=owner_path,
            name=name,
        )

    labels = host_base.split(".")
    if "github" in labels or "ghe" in labels:
        return RemoteSlug(
            provider="github",
            host=remote_host,
            remote_host=remote_host,
            slug=full_path,
            repo=full_path,
            org=owner_parts[0],
            owner_path=owner_path,
            name=name,
        )

    if host_base == "gitlab.com" or "gitlab" in labels:
        return RemoteSlug(
            provider="gitlab",
            host=remote_host,
            remote_host=remote_host,
            slug=full_path,
            repo=full_path,
            org=owner_parts[0],
            owner_path=owner_path,
            name=name,
        )

    is_nested = len(owner_parts) > 1
    return RemoteSlug(
        provider="gitlab" if is_nested else "unknown",
        host=remote_host,
        remote_host=remote_host,
        slug=full_path,
        repo=full_path,
        org=owner_parts[0],
        owner_path=owner_path,
        name=name,
        forge="auto",
        confidence="low",
    )


def parse_remote(url: str) -> RemoteSlug | None:
    """Parse a Git remote URL into a normalized RemoteSlug, or None if invalid or unsupported."""
    if not isinstance(url, str):
        return None
    raw = url.strip()
    split = _split_remote(raw, local_checkout.GIT_SCHEMES)
    if split is None:
        return None
    host, raw_path, is_ssh = split
    if is_ssh and _host_without_port(host) not in _KNOWN_NON_BARE_HOSTS:
        bare = _parse_bare_ssh(raw, host, raw_path)
        if bare is not None:
            return bare
    parsed = local_checkout.parse_git_remote(raw)
    if parsed is not None:
        return _classify_multi_segment(parsed[0], parsed[1], parsed[2])
    return _parse_azure_encoded(host, raw_path)

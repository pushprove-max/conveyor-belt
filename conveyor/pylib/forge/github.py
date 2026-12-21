# SPDX-License-Identifier: Apache-2.0
"""GitHub and GHES Forge driver backed by the `gh` CLI.

Also provides the shared host/repo validation, `GH_HOST` environment propagation, and `gh`
subprocess helpers reused by `pylib.tracker.github`.
"""
from __future__ import annotations

import json
import os
import subprocess
from collections.abc import Mapping
from typing import Any

from .. import local_checkout
from .base import ForgeBase, ForgeError
from .slug import parse_remote

DEFAULT_GITHUB_HOST = "github.com"
DEFAULT_GH_TIMEOUT = 60
_MAX_HOST_LEN = 253
_ALLOWED_PR_STATES = frozenset({"open", "closed", "merged", "all"})
_ALLOWED_MERGE_METHODS = frozenset({"merge", "squash", "rebase"})
_ALLOWED_STATUS_STATES = frozenset({"error", "failure", "pending", "success"})


def validate_host(raw_host: str | None) -> str:
    """Validate and lowercase a plain DNS hostname (no scheme, path, port, or metacharacters)."""
    if raw_host is None or raw_host == "":
        return DEFAULT_GITHUB_HOST
    if not isinstance(raw_host, str):
        raise TypeError(f"invalid GitHub host {raw_host!r}: expected a hostname string")
    low = raw_host.lower()
    if len(low) > _MAX_HOST_LEN or not local_checkout.GIT_HOST_RE.fullmatch(low):
        raise ValueError(
            f"invalid GitHub host {raw_host!r}: expected a plain DNS hostname without scheme, port, or path"
        )
    return low


def validate_repo(raw_repo: str | None) -> str:
    """Validate a GitHub/GHES `<owner>/<repo>` slug, preserving original case."""
    if not isinstance(raw_repo, str) or not raw_repo:
        raise ValueError(f"invalid GitHub repo {raw_repo!r}: expected '<owner>/<repo>'")
    if local_checkout._has_control(raw_repo) or raw_repo.count("/") != 1:
        raise ValueError(f"invalid GitHub repo {raw_repo!r}: expected '<owner>/<repo>'")
    owner, name = raw_repo.split("/", 1)
    for seg in (owner, name):
        if not seg or seg in (".", "..") or not local_checkout.GIT_SEG_RE.fullmatch(seg.lower()):
            raise ValueError(f"invalid GitHub repo {raw_repo!r}: invalid path segment {seg!r}")
    return raw_repo


def resolve_host(host: str | None = None, env: Mapping[str, str] | None = None) -> str:
    """Resolve the effective GitHub/GHES host: explicit host > GH_HOST env > github.com."""
    environ = os.environ if env is None else env
    if host is not None and host != "":
        return validate_host(host)
    env_host = environ.get("GH_HOST")
    if env_host:
        return validate_host(env_host)
    return DEFAULT_GITHUB_HOST


def gh_env(host: str, env: Mapping[str, str] | None = None) -> dict[str, str]:
    """Return a subprocess environment with `GH_HOST` propagated for configured or overridden hosts."""
    out = dict(os.environ if env is None else env)
    if host != DEFAULT_GITHUB_HOST or "GH_HOST" in out:
        out["GH_HOST"] = host
    return out


def exec_gh(
    args: list[str] | tuple[str, ...],
    *,
    host: str,
    repo_root: str | None = None,
    env: Mapping[str, str] | None = None,
    timeout: float | None = DEFAULT_GH_TIMEOUT,
    stdin: str | None = None,
) -> subprocess.CompletedProcess[str]:
    """Execute `gh` with `GH_HOST` propagated, raising ForgeError on spawn failure or timeout."""
    cmd = ["gh", *args]
    try:
        if stdin is None:
            return subprocess.run(
                cmd,
                cwd=repo_root or None,
                env=gh_env(host, env),
                stdin=subprocess.DEVNULL,
                capture_output=True,
                text=True,
                timeout=timeout,
                check=False,
            )
        return subprocess.run(
            cmd,
            cwd=repo_root or None,
            env=gh_env(host, env),
            input=stdin,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired) as err:
        raise ForgeError(f"gh {args[0] if args else ''} failed: {err}") from None


def run_gh(
    args: list[str] | tuple[str, ...],
    *,
    host: str,
    repo_root: str | None = None,
    env: Mapping[str, str] | None = None,
    timeout: float | None = DEFAULT_GH_TIMEOUT,
    stdin: str | None = None,
    failed_out: bool = False,
) -> str:
    """Run `gh` and return stdout, raising ForgeError on non-zero exit unless failed_out is True."""
    proc = exec_gh(args, host=host, repo_root=repo_root, env=env, timeout=timeout, stdin=stdin)
    if proc.returncode != 0 and not failed_out:
        detail = (proc.stderr or proc.stdout or f"exit {proc.returncode}").strip()
        raise ForgeError(detail)
    return proc.stdout


def parse_json(text: str, label: str) -> Any:
    """Parse JSON stdout from `gh`, raising ForgeError on invalid JSON."""
    try:
        return json.loads(text)
    except ValueError as err:
        raise ForgeError(f"{label} returned invalid JSON: {err}") from None


def parse_number(number: int | str, label: str = "number") -> int:
    """Parse a positive integer issue or PR number (accepting optional leading '#')."""
    if isinstance(number, bool):
        raise TypeError(f"invalid {label} {number!r}: expected a positive integer")
    if isinstance(number, int):
        if number <= 0:
            raise ValueError(f"invalid {label} {number!r}: must be positive")
        return number
    if isinstance(number, str):
        raw = number.strip().removeprefix("#")
        if raw.isascii() and raw.isdigit() and int(raw) > 0:
            return int(raw)
    raise ValueError(f"invalid {label} {number!r}: expected a positive integer")


def normalize_visibility(raw: str | None) -> str | None:
    """Map GitHub visibility enums to 'public' or 'private', else None."""
    if not isinstance(raw, str):
        return None
    up = raw.upper()
    if up == "PUBLIC":
        return "public"
    if up in ("PRIVATE", "INTERNAL"):
        return "private"
    return None


def detect_repo(
    *,
    host: str,
    remote: str = "origin",
    repo_root: str | None = None,
) -> str | None:
    """Detect `<owner>/<repo>` from git remote if its host matches the resolved GitHub/GHES host."""
    if not remote or remote.startswith("-") or local_checkout._has_control(remote):
        return None
    cmd = ["git"]
    if repo_root:
        cmd.extend(["-C", repo_root])
    cmd.extend(["remote", "get-url", "--", remote])
    url = local_checkout._run(cmd)
    if not url:
        return None
    parsed = parse_remote(url)
    if parsed is None:
        return None
    remote_host = parsed.host.split(":", 1)[0].lower()
    if remote_host != host:
        return None
    if "/" in parsed.owner_path:
        return None
    return validate_repo(parsed.slug)


class GitHubForge(ForgeBase):
    """GitHub and GHES implementation of ForgeBase backed by the `gh` CLI."""

    def __init__(
        self,
        *,
        host: str | None = None,
        repo: str | None = None,
        remote: str = "origin",
        repo_root: str | None = None,
        env: Mapping[str, str] | None = None,
        timeout: float | None = DEFAULT_GH_TIMEOUT,
    ) -> None:
        self.host = resolve_host(host, env)
        self._explicit_repo = validate_repo(repo) if repo is not None and repo != "" else None
        self._repo = self._explicit_repo
        self._remote = remote or "origin"
        self.repo_root = repo_root
        self._env = env
        self.timeout = timeout

    def _run(
        self,
        args: list[str] | tuple[str, ...],
        *,
        stdin: str | None = None,
        failed_out: bool = False,
    ) -> str:
        return run_gh(
            args,
            host=self.host,
            repo_root=self.repo_root,
            env=self._env,
            timeout=self.timeout,
            stdin=stdin,
            failed_out=failed_out,
        )

    def _repo_args(self) -> list[str]:
        return ["--repo", self._repo] if self._repo else []

    def _api_repo(self) -> str:
        if self._repo:
            return self._repo
        detected = detect_repo(host=self.host, remote=self._remote, repo_root=self.repo_root)
        if detected:
            self._repo = detected
            return detected
        return "{owner}/{repo}"

    def repo_slug(self) -> str:
        """Return the normalized `<owner>/<repo>` slug for this repository."""
        if self._repo:
            return self._repo
        detected = detect_repo(host=self.host, remote=self._remote, repo_root=self.repo_root)
        if detected:
            self._repo = detected
            return detected
        out = self._run(["repo", "view", "--json", "nameWithOwner"])
        data = parse_json(out, "gh repo view")
        if isinstance(data, dict) and isinstance(data.get("nameWithOwner"), str):
            self._repo = validate_repo(data["nameWithOwner"])
            return self._repo
        raise ForgeError("could not resolve GitHub repository slug")

    def repo_visibility(self) -> str:
        """Return 'public' or 'private' from `gh repo view --json visibility`."""
        args = ["repo", "view"]
        if self._repo:
            args.append(self._repo)
        args.extend(["--json", "visibility"])
        data = parse_json(self._run(args), "gh repo view")
        vis = normalize_visibility(data.get("visibility") if isinstance(data, dict) else None)
        if vis is None:
            raise ForgeError("gh repo view did not return a recognized repository visibility")
        return vis

    def pr_list(
        self,
        *,
        state: str | None = None,
        head: str | None = None,
        base: str | None = None,
        limit: int = 100,
    ) -> list[dict[str, Any]]:
        """List pull requests matching optional state, head, and base filters."""
        if state is not None and state not in _ALLOWED_PR_STATES:
            raise ValueError(f"invalid PR state {state!r} (expected one of {', '.join(sorted(_ALLOWED_PR_STATES))})")
        args = [
            "pr",
            "list",
            *self._repo_args(),
            "--limit",
            str(limit),
            "--json",
            "number,title,state,headRefName,baseRefName,mergedAt,closedAt,mergeCommit,isCrossRepository,url",
        ]
        if state is not None:
            args.extend(["--state", state])
        if head is not None:
            args.extend(["--head", head])
        if base is not None:
            args.extend(["--base", base])
        data = parse_json(self._run(args), "gh pr list")
        if not isinstance(data, list):
            raise ForgeError("gh pr list did not return a JSON array")
        return data

    def pr_view(self, number: int | str) -> dict[str, Any]:
        """Fetch details for a single pull request."""
        num = parse_number(number, "PR number")
        args = [
            "pr",
            "view",
            str(num),
            *self._repo_args(),
            "--json",
            "number,title,body,state,headRefName,baseRefName,mergedAt,closedAt,mergeCommit,isCrossRepository,url",
        ]
        data = parse_json(self._run(args), "gh pr view")
        if not isinstance(data, dict):
            raise ForgeError("gh pr view did not return a JSON object")
        return data

    def pr_create(
        self,
        *,
        title: str,
        body: str = "",
        head: str,
        base: str,
        draft: bool = False,
    ) -> dict[str, Any]:
        """Create a pull request and return its normalized summary."""
        args = [
            "pr",
            "create",
            *self._repo_args(),
            "--title",
            title,
            "--body-file",
            "-",
            "--head",
            head,
            "--base",
            base,
        ]
        if draft:
            args.append("--draft")
        url = self._run(args, stdin=body).strip().splitlines()[-1].strip()
        num: int | None = None
        if "/pull/" in url:
            tail = url.rsplit("/pull/", 1)[1].split("/", 1)[0]
            if tail.isdigit():
                num = int(tail)
        return {"number": num, "url": url, "title": title, "head": head, "base": base, "draft": draft}

    def pr_edit(
        self,
        number: int | str,
        *,
        title: str | None = None,
        body: str | None = None,
    ) -> dict[str, Any]:
        """Update a pull request's title or body."""
        num = parse_number(number, "PR number")
        args = ["pr", "edit", str(num), *self._repo_args()]
        stdin: str | None = None
        if title is not None:
            args.extend(["--title", title])
        if body is not None:
            args.extend(["--body-file", "-"])
            stdin = body
        if title is None and body is None:
            raise ValueError("pr_edit requires at least one of title or body")
        self._run(args, stdin=stdin)
        return {"number": num, "updated": True}

    def pr_merge(self, number: int | str, *, method: str | None = None) -> dict[str, Any]:
        """Merge a pull request using merge, squash, or rebase."""
        num = parse_number(number, "PR number")
        merge_method = "merge" if method is None else method
        if merge_method not in _ALLOWED_MERGE_METHODS:
            raise ValueError(
                f"invalid merge method {method!r} (expected one of {', '.join(sorted(_ALLOWED_MERGE_METHODS))})"
            )
        args = ["pr", "merge", str(num), *self._repo_args(), f"--{merge_method}"]
        self._run(args)
        return {"number": num, "merged": True, "method": merge_method}

    def merge_commit_allowed(self) -> bool:
        """Return True when the repository allows standard merge commits."""
        repo = self._api_repo()
        if repo == "{owner}/{repo}":
            owner, name = "{owner}", "{repo}"
        else:
            owner, name = repo.split("/", 1)
        out = self._run([
            "api",
            "graphql",
            "-F",
            f"owner={owner}",
            "-F",
            f"repo={name}",
            "-f",
            "query=query($owner: String!, $repo: String!) { repository(owner: $owner, name: $repo) { mergeCommitAllowed } }",
        ])
        data = parse_json(out, "gh api graphql")
        allowed = (
            data.get("data", {}).get("repository", {}).get("mergeCommitAllowed")
            if isinstance(data, dict)
            else None
        )
        if not isinstance(allowed, bool):
            raise ForgeError("gh api graphql did not return boolean mergeCommitAllowed")
        return allowed

    def commit_status_get(self, ref: str) -> list[dict[str, Any]]:
        """Return commit status entries recorded for ref."""
        if not ref or local_checkout._has_control(ref):
            raise ValueError(f"invalid commit ref {ref!r}")
        repo = self._api_repo()
        out = self._run(["api", f"repos/{repo}/commits/{ref}/statuses?per_page=100"])
        data = parse_json(out, "gh api statuses")
        if not isinstance(data, list):
            raise ForgeError("gh api statuses did not return a JSON array")
        return data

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
        if not ref or local_checkout._has_control(ref):
            raise ValueError(f"invalid commit ref {ref!r}")
        if state not in _ALLOWED_STATUS_STATES:
            raise ValueError(
                f"invalid status state {state!r} (expected one of {', '.join(sorted(_ALLOWED_STATUS_STATES))})"
            )
        repo = self._api_repo()
        args = [
            "api",
            "-X",
            "POST",
            f"repos/{repo}/statuses/{ref}",
            "-f",
            f"state={state}",
            "-f",
            f"context={context}",
            "-f",
            f"description={description}",
        ]
        if target_url is not None:
            args.extend(["-f", f"target_url={target_url}"])
        data = parse_json(self._run(args), "gh api POST status")
        if not isinstance(data, dict):
            raise ForgeError("gh api POST status did not return a JSON object")
        return data

    def release_create(
        self,
        tag: str,
        *,
        title: str = "",
        notes: str = "",
        draft: bool = False,
        prerelease: bool = False,
    ) -> dict[str, Any]:
        """Create a GitHub release for tag."""
        if not tag or local_checkout._has_control(tag):
            raise ValueError(f"invalid release tag {tag!r}")
        args = ["release", "create", tag, *self._repo_args()]
        if title:
            args.extend(["--title", title])
        if draft:
            args.append("--draft")
        if prerelease:
            args.append("--prerelease")
        args.extend(["--notes-file", "-"])
        url = self._run(args, stdin=notes).strip()
        return {"tag": tag, "title": title, "url": url, "draft": draft, "prerelease": prerelease}

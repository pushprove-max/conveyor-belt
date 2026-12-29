# SPDX-License-Identifier: Apache-2.0
"""GitHub and GHES Forge driver backed by the `gh` CLI.

Also provides the shared host/repo validation, `GH_HOST` environment propagation, and `gh`
subprocess helpers reused by `pylib.tracker.github`.
"""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from collections.abc import Mapping
from typing import Any

from .. import local_checkout
from .base import ForgeBase, ForgeError, check_token, load_auth_entry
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


def _redact_token(text: str, token: str | None) -> str:
    if not token or not text:
        return text
    return text.replace(token, "[redacted]")


def resolve_auth(
    *,
    host: str,
    auth_ref: str | None = None,
    env: Mapping[str, str] | None = None,
) -> tuple[str | None, str]:
    """Resolve `(token, method)` for host via authRef; returns `(None, 'cli')` for no authRef or method 'cli'."""
    clean_host = validate_host(host)
    environ = os.environ if env is None else env
    if auth_ref is None:
        return None, "cli"
    clean_ref, entry = load_auth_entry(
        auth_ref,
        expected_type="github",
        host=clean_host,
        env=environ,
        validate_host=validate_host,
        fallback_os_env=True,
        host_msg="scoped to",
    )
    method = entry["method"]
    if method == "token":
        return check_token(entry["token"], f"authRef {clean_ref!r} token"), "token"
    if method == "env":
        env_var = entry["envVar"]
        val = environ.get(env_var)
        if not val:
            raise ForgeError(f"env var {env_var} is not set for authRef {clean_ref!r}")
        return check_token(val, f"env var {env_var} for authRef {clean_ref!r}"), "env"
    return None, "cli"


def gh_env(
    host: str,
    env: Mapping[str, str] | None = None,
    *,
    token: str | None = None,
) -> dict[str, str]:
    """Return a subprocess environment with `GH_HOST` and optional scoped token propagated."""
    out = dict(os.environ if env is None else env)
    if host != DEFAULT_GITHUB_HOST or "GH_HOST" in out:
        out["GH_HOST"] = host
    if token is not None:
        out.pop("GH_TOKEN", None)
        out.pop("GH_ENTERPRISE_TOKEN", None)
        if host != DEFAULT_GITHUB_HOST:
            out["GH_ENTERPRISE_TOKEN"] = token
        else:
            out["GH_TOKEN"] = token
    return out


def _annotate_auth_error(detail: str, auth_ref: str | None, token: str | None) -> str:
    clean = _redact_token(detail, token)
    if auth_ref and token is not None and f"authRef {auth_ref!r}" not in clean:
        clean = f"{clean} (authRef {auth_ref!r})"
    return clean


def _exec_with_token(
    args: list[str] | tuple[str, ...],
    *,
    host: str,
    auth_ref: str | None = None,
    repo_root: str | None = None,
    env: Mapping[str, str] | None = None,
    timeout: float | None = DEFAULT_GH_TIMEOUT,
    stdin: str | None = None,
) -> tuple[subprocess.CompletedProcess[str], str | None]:
    token, _method = resolve_auth(host=host, auth_ref=auth_ref, env=env)
    cmd = ["gh", *args]
    try:
        if stdin is None:
            proc = subprocess.run(
                cmd,
                cwd=repo_root or None,
                env=gh_env(host, env, token=token),
                stdin=subprocess.DEVNULL,
                capture_output=True,
                text=True,
                timeout=timeout,
                check=False,
            )
        else:
            proc = subprocess.run(
                cmd,
                cwd=repo_root or None,
                env=gh_env(host, env, token=token),
                input=stdin,
                capture_output=True,
                text=True,
                timeout=timeout,
                check=False,
            )
    except (OSError, subprocess.TimeoutExpired) as err:
        detail = _annotate_auth_error(f"gh {args[0] if args else ''} failed: {err}", auth_ref, token)
        raise ForgeError(detail) from None
    if token is not None:
        proc = subprocess.CompletedProcess(
            proc.args,
            proc.returncode,
            _redact_token(proc.stdout, token),
            _redact_token(proc.stderr, token),
        )
    return proc, token


def exec_gh(
    args: list[str] | tuple[str, ...],
    *,
    host: str,
    auth_ref: str | None = None,
    repo_root: str | None = None,
    env: Mapping[str, str] | None = None,
    timeout: float | None = DEFAULT_GH_TIMEOUT,
    stdin: str | None = None,
) -> subprocess.CompletedProcess[str]:
    """Execute `gh` with `GH_HOST` and optional authRef token propagated, raising ForgeError on spawn failure."""
    proc, _token = _exec_with_token(
        args,
        host=host,
        auth_ref=auth_ref,
        repo_root=repo_root,
        env=env,
        timeout=timeout,
        stdin=stdin,
    )
    return proc


def run_gh(
    args: list[str] | tuple[str, ...],
    *,
    host: str,
    auth_ref: str | None = None,
    repo_root: str | None = None,
    env: Mapping[str, str] | None = None,
    timeout: float | None = DEFAULT_GH_TIMEOUT,
    stdin: str | None = None,
    failed_out: bool = False,
) -> str:
    """Run `gh` and return stdout, raising ForgeError on non-zero exit unless failed_out is True."""
    proc, token = _exec_with_token(
        args,
        host=host,
        auth_ref=auth_ref,
        repo_root=repo_root,
        env=env,
        timeout=timeout,
        stdin=stdin,
    )
    if proc.returncode != 0 and not failed_out:
        detail = (proc.stderr or proc.stdout or f"exit {proc.returncode}").strip()
        raise ForgeError(_annotate_auth_error(detail, auth_ref, token))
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
        auth_ref: str | None = None,
        repo_root: str | None = None,
        env: Mapping[str, str] | None = None,
        timeout: float | None = DEFAULT_GH_TIMEOUT,
    ) -> None:
        if auth_ref is not None and (not isinstance(auth_ref, str) or not auth_ref):
            raise ValueError("invalid auth_ref: expected a non-empty string")
        self.host = resolve_host(host, env)
        self._explicit_repo = validate_repo(repo) if repo is not None and repo != "" else None
        self._repo = self._explicit_repo
        self._remote = remote or "origin"
        self._auth_ref = auth_ref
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
            auth_ref=self._auth_ref,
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
            "number,title,state,headRefName,headRefOid,baseRefName,mergedAt,closedAt,mergeCommit,isCrossRepository,url",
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

    def pr_merge(self, number: int | str, *, method: str | None = None, head: str | None = None) -> dict[str, Any]:
        """Merge a pull request using merge, squash, or rebase."""
        num = parse_number(number, "PR number")
        merge_method = "merge" if method is None else method
        if merge_method not in _ALLOWED_MERGE_METHODS:
            raise ValueError(
                f"invalid merge method {method!r} (expected one of {', '.join(sorted(_ALLOWED_MERGE_METHODS))})"
            )
        args = ["pr", "merge", str(num), *self._repo_args(), f"--{merge_method}"]
        if head is not None:
            args.extend(["--match-head-commit", head])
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


def _parse_timeout(raw_t: str) -> float:
    try:
        timeout = float(raw_t)
    except ValueError:
        raise ValueError(f"invalid --timeout {raw_t!r}") from None
    if timeout <= 0:
        raise ValueError(f"invalid --timeout {raw_t!r}: must be positive")
    return timeout


def _parse_exec_args(args: list[str]) -> tuple[str | None, str | None, float | None, list[str]]:
    opts: dict[str, str] = {}
    idx = 0
    while idx < len(args):
        flag = args[idx]
        if flag == "--":
            rest = args[idx + 1:]
            break
        if flag not in ("--host", "--auth-ref", "--timeout"):
            raise ValueError(f"unknown option {flag!r}")
        if idx + 1 >= len(args):
            raise ValueError(f"{flag} requires a value")
        opts[flag] = args[idx + 1]
        idx += 2
    else:
        rest = []
    timeout = _parse_timeout(opts["--timeout"]) if "--timeout" in opts else None
    return opts.get("--host"), opts.get("--auth-ref"), timeout, rest


def auth_check_local(
    *,
    host: str,
    auth_ref: str | None,
    repo_root: str | None = None,
    env: Mapping[str, str] | None = None,
    timeout: float = 20.0,
) -> tuple[bool, str]:
    """Check a GitHub authRef locally without network calls."""
    try:
        _token, method = resolve_auth(host=host, auth_ref=auth_ref, env=env)
    except (ForgeError, TypeError, ValueError) as err:
        return False, str(err)
    if method in ("token", "env"):
        return True, ""
    try:
        proc = subprocess.run(
            ["gh", "auth", "token"],
            cwd=repo_root or None,
            env=gh_env(host, env),
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
    except subprocess.TimeoutExpired:
        secs = int(timeout) if timeout == int(timeout) else timeout
        return False, f"gh auth token timed out after {secs} s"
    except OSError as err:
        return False, f"gh auth token failed (exit 127): {str(err)[:200]}"
    if proc.returncode == 0 and proc.stdout.strip():
        return True, ""
    if proc.returncode == 0:
        return False, "gh auth token gave an empty token"
    out = re.sub(r"[\n\t\r]", " ", (proc.stderr or proc.stdout).rstrip("\n"))
    return False, f"gh auth token failed (exit {proc.returncode})" + (f": {out[:200]}" if out else "")


def _main_exec(host: str, auth_ref: str | None, timeout: float | None, gh_args: list[str]) -> int:
    try:
        token, _method = resolve_auth(host=host, auth_ref=auth_ref, env=os.environ)
    except (ForgeError, TypeError, ValueError) as err:
        sys.stderr.write(f"conveyor: {err}\n")
        return 1
    if not gh_args:
        sys.stderr.write("conveyor: missing gh arguments\n")
        return 2
    try:
        proc = subprocess.run(
            ["gh", *gh_args],
            env=gh_env(host, os.environ, token=token),
            stdin=sys.stdin,
            stdout=sys.stdout,
            stderr=subprocess.PIPE,
            text=True,
            timeout=timeout,
            check=False,
        )
    except subprocess.TimeoutExpired:
        detail = _annotate_auth_error(f"gh {gh_args[0]} timed out after {timeout} s", auth_ref, token)
        sys.stderr.write(f"conveyor: {detail}\n")
        return 124
    except OSError as err:
        detail = _annotate_auth_error(f"gh {gh_args[0]} failed: {err}", auth_ref, token)
        sys.stderr.write(f"conveyor: {detail}\n")
        return 127
    if proc.stderr:
        err_text = (
            f"{_annotate_auth_error(proc.stderr.rstrip(chr(10)), auth_ref, token)}\n"
            if proc.returncode != 0
            else _redact_token(proc.stderr, token)
        )
        sys.stderr.write(err_text)
    elif proc.returncode != 0 and auth_ref and token is not None:
        sys.stderr.write(f"conveyor: gh {gh_args[0]} exited {proc.returncode} (authRef {auth_ref!r})\n")
    return proc.returncode if proc.returncode >= 0 else 128 - proc.returncode


def main(argv: list[str] | None = None) -> int:
    """CLI bridge for Bash `gh_run` and `gh_auth_local`: `exec|auth-local [--host <h>] [--auth-ref <r>] [--timeout <s>] [-- <gh args...>]`."""
    args = list(sys.argv[1:] if argv is None else argv)
    if not args or args[0] not in ("exec", "auth-local"):
        sys.stderr.write("usage: pylib.forge.github exec|auth-local [--host <h>] [--auth-ref <r>] [--timeout <s>] [-- <gh args...>]\n")
        return 2
    sub = args[0]
    try:
        raw_host, auth_ref, timeout, gh_args = _parse_exec_args(args[1:])
        host = resolve_host(raw_host, os.environ)
    except (ForgeError, TypeError, ValueError) as err:
        sys.stderr.write(f"conveyor: {err}\n")
        return 1
    if sub == "auth-local":
        if gh_args or auth_ref is None:
            sys.stderr.write("conveyor: auth-local requires --auth-ref <ref> and takes no gh arguments\n")
            return 2
        ok, detail = auth_check_local(host=host, auth_ref=auth_ref, timeout=timeout or 20.0)
        if not ok:
            sys.stderr.write(f"conveyor: {detail}\n")
            return 1
        return 0
    return _main_exec(host, auth_ref, timeout, gh_args)


if __name__ == "__main__":
    raise SystemExit(main())

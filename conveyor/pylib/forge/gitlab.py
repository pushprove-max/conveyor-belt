# SPDX-License-Identifier: Apache-2.0
"""GitLab (GitLab.com and Self-Hosted) Forge driver backed by stdlib HTTPS.

Also provides the shared host/repo validation, nested-subgroup URL encoding, credential resolution
(`tracker-auth.json`, `GITLAB_TOKEN`, or optional `glab` CLI token reuse), and REST/GraphQL HTTPS
client helpers reused by `pylib.tracker.gitlab`.
"""
from __future__ import annotations

import json
import os
import subprocess
import urllib.error
import urllib.parse
import urllib.request
from collections.abc import Mapping
from typing import Any

from .. import local_checkout
from ..tracker import auth as tracker_auth
from .base import ForgeBase, ForgeError
from .github import (
    normalize_visibility,
    parse_json,
    parse_number,
)
from .github import (
    validate_host as _gh_validate_host,
)
from .slug import parse_remote

DEFAULT_GITLAB_HOST = "gitlab.com"
DEFAULT_HTTP_TIMEOUT = 60
DEFAULT_GLAB_TIMEOUT = 15
_MAX_RESPONSE_BYTES = 16 * 1024 * 1024
_MAX_ERROR_BYTES = 64 * 1024
_ALLOWED_METHODS = frozenset({"GET", "POST", "PUT", "DELETE"})
_ALLOWED_BASE_PATHS = frozenset({"/api/v4", "/api/graphql"})
_ALLOWED_PR_STATES = frozenset({"open", "closed", "merged", "all"})
_ALLOWED_MERGE_METHODS = frozenset({"merge", "squash", "rebase"})
_TO_GL_PR_STATE = {"open": "opened", "closed": "closed", "merged": "merged", "all": "all"}
_FROM_GL_PR_STATE = {"opened": "OPEN", "closed": "CLOSED", "merged": "MERGED"}
_TO_GL_STATUS = {"success": "success", "pending": "pending", "failure": "failed", "error": "failed"}
_FROM_GL_STATUS = {
    "success": "success",
    "pending": "pending",
    "running": "pending",
    "failed": "failure",
    "canceled": "failure",
    "skipped": "skipped",
}


class GitLabHTTPError(ForgeError):
    """HTTP error returned by the GitLab API, preserving status code and lowercase headers."""

    def __init__(self, message: str, *, status: int, headers: dict[str, str] | None = None) -> None:
        super().__init__(message)
        self.status = status
        self.headers = {} if headers is None else headers


def validate_host(raw_host: str | None) -> str:
    """Validate and lowercase a plain GitLab DNS hostname (defaulting empty/None to gitlab.com)."""
    if raw_host is None or raw_host == "":
        return DEFAULT_GITLAB_HOST
    try:
        return _gh_validate_host(raw_host)
    except TypeError as err:
        raise TypeError(str(err).replace("GitHub host", "GitLab host", 1)) from None
    except ValueError as err:
        raise ValueError(str(err).replace("GitHub host", "GitLab host", 1)) from None


def resolve_host(host: str | None = None, env: Mapping[str, str] | None = None) -> str:
    """Resolve the effective GitLab host: explicit host > GITLAB_HOST env > gitlab.com."""
    environ = os.environ if env is None else env
    if host is not None and host != "":
        return validate_host(host)
    env_host = environ.get("GITLAB_HOST")
    if env_host:
        return validate_host(env_host)
    return DEFAULT_GITLAB_HOST


def validate_repo(raw_repo: str | None) -> str:
    """Validate a GitLab namespace/project path (allowing nested subgroups), preserving original case."""
    if not isinstance(raw_repo, str) or not raw_repo:
        raise ValueError(f"invalid GitLab repo {raw_repo!r}: expected '<namespace>/<project>'")
    if local_checkout._has_control(raw_repo) or raw_repo.startswith("/") or raw_repo.endswith("/"):
        raise ValueError(f"invalid GitLab repo {raw_repo!r}: expected '<namespace>/<project>'")
    parts = raw_repo.split("/")
    if len(parts) < 2:
        raise ValueError(f"invalid GitLab repo {raw_repo!r}: expected '<namespace>/<project>'")
    for seg in parts:
        if not seg or seg in (".", "..") or not local_checkout.GIT_SEG_RE.fullmatch(seg.lower()):
            raise ValueError(f"invalid GitLab repo {raw_repo!r}: invalid path segment {seg!r}")
    return raw_repo


def encode_project(repo: str) -> str:
    """URL-encode a validated GitLab project path (including nested subgroup slashes)."""
    return urllib.parse.quote(validate_repo(repo), safe="")


def detect_repo(
    *,
    host: str,
    remote: str = "origin",
    repo_root: str | None = None,
) -> str | None:
    """Detect a GitLab namespace/project path (including nested subgroups) if remote host matches."""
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
    if remote_host != validate_host(host):
        return None
    return validate_repo(parsed.slug)


def _check_token(raw: object, source: str) -> str:
    # Never include the token value in exception messages.
    if not isinstance(raw, str) or not raw:
        raise ForgeError(f"{source} is empty")
    if local_checkout._has_control(raw) or any(c.isspace() for c in raw):
        raise ForgeError(f"{source} contains invalid whitespace or control characters")
    return raw


def glab_token(
    host: str,
    *,
    env: Mapping[str, str] | None = None,
    timeout: float | None = DEFAULT_GLAB_TIMEOUT,
) -> str | None:
    """Read a GitLab token for host from the optional `glab` CLI, or return None if unavailable."""
    clean_host = validate_host(host)
    environ = dict(os.environ if env is None else env)
    try:
        proc = subprocess.run(
            ["glab", "config", "get", "token", "--host", clean_host],
            env=environ,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        return None
    if proc.returncode != 0:
        return None
    tok = proc.stdout.strip()
    if not tok:
        return None
    return _check_token(tok, "glab token")


def _load_auth_entry(auth_ref: str, *, host: str, env: Mapping[str, str]) -> tuple[str, dict[str, Any]]:
    try:
        clean_ref = tracker_auth._validate_ref(auth_ref)
        store_path = tracker_auth.auth_path(env)
        target, folder, name = tracker_auth._resolve_target(store_path)
        with tracker_auth._open_dir(folder, create=False, label=target) as dir_fd:
            doc = tracker_auth._read_store(dir_fd, name, target)
    except FileNotFoundError:
        raise ForgeError(
            f"authRef {auth_ref!r} not found in tracker-auth.json; "
            f"run conveyor.sh tracker auth set {auth_ref} --type gitlab --method <cli|env|token>"
        ) from None
    except tracker_auth.AuthError as err:
        raise ForgeError(str(err)) from None

    entry = doc["refs"].get(clean_ref)
    if entry is None:
        raise ForgeError(
            f"authRef {clean_ref!r} not found in tracker-auth.json; "
            f"run conveyor.sh tracker auth set {clean_ref} --type gitlab --method <cli|env|token>"
        )
    if entry["type"] != "gitlab":
        raise ForgeError(f"authRef {clean_ref!r} is for type {entry['type']!r}, expected 'gitlab'")
    if "host" in entry:
        try:
            entry_host = validate_host(entry["host"])
        except (TypeError, ValueError) as err:
            raise ForgeError(f"authRef {clean_ref!r} has invalid host: {err}") from None
        if entry_host != host:
            raise ForgeError(f"authRef {clean_ref!r} is configured for host {entry_host!r}, not {host!r}")
    return clean_ref, entry


def _resolve_auth_ref(
    auth_ref: str,
    *,
    host: str,
    env: Mapping[str, str],
    timeout: float | None,
) -> tuple[str, str]:
    clean_ref, entry = _load_auth_entry(auth_ref, host=host, env=env)
    method = entry["method"]
    if method == "token":
        return _check_token(entry["token"], f"authRef {clean_ref!r} token"), "token"
    if method == "env":
        env_var = entry["envVar"]
        val = env.get(env_var)
        if not val:
            raise ForgeError(f"env var {env_var} is not set for authRef {clean_ref!r}")
        return _check_token(val, f"env var {env_var}"), "env"
    tok = glab_token(host, env=env, timeout=timeout)
    if not tok:
        raise ForgeError(
            f"glab CLI has no token for {host} (authRef {clean_ref!r}); run 'glab auth login --hostname {host}'"
        )
    return tok, "cli"


def resolve_auth(
    *,
    host: str,
    auth_ref: str | None = None,
    env: Mapping[str, str] | None = None,
    timeout: float | None = DEFAULT_GLAB_TIMEOUT,
) -> tuple[str, str]:
    """Resolve `(token, method)` for host via authRef, GITLAB_TOKEN, or optional glab CLI reuse."""
    clean_host = validate_host(host)
    environ = os.environ if env is None else env
    if auth_ref is not None:
        return _resolve_auth_ref(auth_ref, host=clean_host, env=environ, timeout=timeout)
    env_tok = environ.get("GITLAB_TOKEN")
    if env_tok:
        return _check_token(env_tok, "GITLAB_TOKEN"), "env"
    tok = glab_token(clean_host, env=environ, timeout=timeout)
    if tok:
        return tok, "cli"
    raise ForgeError(
        f"no GitLab token configured for {clean_host}; "
        "set GITLAB_TOKEN, configure tracker.authRef, or log in with glab"
    )


def _lower_headers(headers: Any) -> dict[str, str]:
    out: dict[str, str] = {}
    if headers is None:
        return out
    for key, value in headers.items():
        low = str(key).lower()
        if low not in out:
            out[low] = str(value).strip()
    return out


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    """Refuse HTTP redirects so Authorization is never forwarded across hosts or downgraded to HTTP."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        raise GitLabHTTPError(
            f"GitLab API refused HTTP {code} redirect",
            status=int(code),
            headers=_lower_headers(headers),
        )


def _read_bounded(stream: Any, max_bytes: int, label: str) -> bytes:
    data = stream.read(max_bytes + 1)
    if len(data) > max_bytes:
        raise ForgeError(f"{label} exceeds {max_bytes}-byte cap")
    return data


def _format_http_error(raw: bytes, reason: str, token: str) -> str:
    detail = reason.strip() if reason else "HTTP error"
    text = raw.decode("utf-8", errors="replace").strip()
    if text:
        try:
            parsed = json.loads(text)
        except ValueError:
            detail = text[:500]
        else:
            if isinstance(parsed, dict) and ("message" in parsed or "error" in parsed):
                val = parsed.get("message", parsed.get("error"))
                detail = val if isinstance(val, str) else json.dumps(val, sort_keys=True)
            else:
                detail = json.dumps(parsed, sort_keys=True)[:500]
    if token:
        detail = detail.replace(token, "[redacted]")
    return detail


def _build_api_url(
    method: str,
    path: str,
    *,
    host: str,
    params: Mapping[str, Any] | None,
    base_path: str,
) -> str:
    if method not in _ALLOWED_METHODS:
        raise ValueError(f"invalid HTTP method {method!r}")
    if base_path not in _ALLOWED_BASE_PATHS:
        raise ValueError(f"invalid GitLab API base path {base_path!r}")
    if not isinstance(path, str) or local_checkout._has_control(path) or "://" in path:
        raise ValueError(f"invalid GitLab API path {path!r}")
    if path and not path.startswith("/"):
        raise ValueError(f"invalid GitLab API path {path!r}: must start with '/'")
    if base_path == "/api/v4" and not path:
        raise ValueError("GitLab REST API path must not be empty")
    url = f"https://{validate_host(host)}{base_path}{path}"
    if params:
        pairs = [(str(k), str(v)) for k, v in params.items() if v is not None]
        if pairs:
            url = f"{url}?{urllib.parse.urlencode(pairs)}"
    return url


def _read_http_error(err: urllib.error.HTTPError, label: str, clean_token: str) -> GitLabHTTPError:
    err_headers = _lower_headers(getattr(err, "headers", None))
    try:
        err_raw = err.read(_MAX_ERROR_BYTES)
    except OSError:
        err_raw = b""
    finally:
        close = getattr(err, "close", None)
        if callable(close):
            close()
    detail = _format_http_error(err_raw, str(getattr(err, "reason", "")), clean_token)
    return GitLabHTTPError(
        f"{label} failed (HTTP {err.code}): {detail}",
        status=int(err.code),
        headers=err_headers,
    )


def api_request(
    method: str,
    path: str,
    *,
    host: str,
    token: str,
    params: Mapping[str, Any] | None = None,
    body: Any = None,
    timeout: float | None = DEFAULT_HTTP_TIMEOUT,
    base_path: str = "/api/v4",
) -> tuple[dict[str, str], Any]:
    """Perform an HTTPS GitLab API request (redirects refused) and return `(headers, json_data)`."""
    url = _build_api_url(method, path, host=host, params=params, base_path=base_path)
    clean_token = _check_token(token, "GitLab token")
    headers = {
        "Authorization": f"Bearer {clean_token}",
        "Accept": "application/json",
        "User-Agent": "conveyor",
    }
    data: bytes | None = None
    if body is not None:
        data = json.dumps(body).encode("utf-8")
        headers["Content-Type"] = "application/json"

    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    opener = urllib.request.build_opener(_NoRedirect)
    label = f"GitLab {method} {base_path}{path}"
    try:
        with opener.open(req, timeout=timeout) as resp:
            resp_headers = _lower_headers(getattr(resp, "headers", None))
            raw = _read_bounded(resp, _MAX_RESPONSE_BYTES, label)
    except GitLabHTTPError:
        raise
    except urllib.error.HTTPError as err:
        raise _read_http_error(err, label, clean_token) from None
    except (urllib.error.URLError, OSError, TimeoutError) as err:
        msg = str(err).replace(clean_token, "[redacted]")
        raise ForgeError(f"{label} failed: {msg}") from None

    if not raw.strip():
        return resp_headers, None
    return resp_headers, parse_json(raw.decode("utf-8", errors="replace"), label)


def api_paginate(
    path: str,
    *,
    host: str,
    token: str,
    params: Mapping[str, Any] | None = None,
    limit: int | None = None,
    timeout: float | None = DEFAULT_HTTP_TIMEOUT,
) -> list[dict[str, Any]]:
    """Fetch paginated GitLab REST list items following `X-Next-Page`, optionally capped at limit."""
    if limit is not None and (isinstance(limit, bool) or not isinstance(limit, int) or limit < 1):
        raise ValueError(f"invalid limit {limit!r}: expected a positive integer")
    base_params = dict(params or {})
    per_page = min(limit, 100) if limit is not None else 100
    base_params["per_page"] = per_page
    items: list[dict[str, Any]] = []
    page = 1
    while True:
        page_params = {**base_params, "page": page}
        headers, data = api_request("GET", path, host=host, token=token, params=page_params, timeout=timeout)
        if not isinstance(data, list):
            raise ForgeError(f"GitLab GET {path} did not return a JSON array")
        for row in data:
            if not isinstance(row, dict):
                raise ForgeError(f"GitLab GET {path} returned a non-object list item")
            items.append(row)
            if limit is not None and len(items) >= limit:
                return items
        next_raw = headers.get("x-next-page", "")
        if not next_raw or not next_raw.isascii() or not next_raw.isdigit():
            break
        next_page = int(next_raw)
        if next_page <= page:
            break
        page = next_page
    return items


def _norm_mr(mr: dict[str, Any], *, host: str, repo: str, include_body: bool = False) -> dict[str, Any]:
    iid = mr.get("iid")
    if isinstance(iid, bool) or not isinstance(iid, int) or iid <= 0:
        raise ForgeError("GitLab merge request response did not include a positive integer iid")
    raw_state = mr.get("state")
    state = _FROM_GL_PR_STATE.get(raw_state, str(raw_state).upper()) if isinstance(raw_state, str) else None
    sha = mr.get("merge_commit_sha")
    src_id = mr.get("source_project_id")
    dst_id = mr.get("target_project_id")
    is_cross = isinstance(src_id, int) and isinstance(dst_id, int) and src_id != dst_id
    url = mr.get("web_url")
    if not isinstance(url, str) or not url:
        url = f"https://{host}/{repo}/-/merge_requests/{iid}"
    out: dict[str, Any] = {
        "number": iid,
        "title": mr.get("title"),
        "state": state,
        "headRefName": mr.get("source_branch"),
        "baseRefName": mr.get("target_branch"),
        "mergedAt": mr.get("merged_at"),
        "closedAt": mr.get("closed_at"),
        "mergeCommit": {"oid": sha} if isinstance(sha, str) and sha else None,
        "isCrossRepository": is_cross,
        "url": url,
    }
    if include_body:
        out["body"] = mr.get("description") or ""
    return out


def _validate_ref(ref: str, label: str) -> str:
    if not isinstance(ref, str) or not ref or local_checkout._has_control(ref):
        raise ValueError(f"invalid {label} {ref!r}")
    return ref


class GitLabForge(ForgeBase):
    """GitLab.com and Self-Hosted GitLab implementation of ForgeBase backed by stdlib HTTPS."""

    def __init__(
        self,
        *,
        host: str | None = None,
        repo: str | None = None,
        remote: str = "origin",
        auth_ref: str | None = None,
        repo_root: str | None = None,
        env: Mapping[str, str] | None = None,
        timeout: float | None = DEFAULT_HTTP_TIMEOUT,
    ) -> None:
        self.host = resolve_host(host, env)
        self._explicit_repo = validate_repo(repo) if repo is not None and repo != "" else None
        self._repo = self._explicit_repo
        self._remote = remote or "origin"
        self._auth_ref = auth_ref
        self.repo_root = repo_root
        self._env = env
        self.timeout = timeout
        self._token: str | None = None
        self.auth_method: str | None = None

    def _auth_token(self) -> str:
        if self._token is None:
            token, method = resolve_auth(
                host=self.host,
                auth_ref=self._auth_ref,
                env=self._env,
                timeout=min(self.timeout, DEFAULT_GLAB_TIMEOUT) if self.timeout is not None else DEFAULT_GLAB_TIMEOUT,
            )
            self._token = token
            self.auth_method = method
        return self._token

    def _project_path(self) -> str:
        return f"/projects/{encode_project(self.repo_slug())}"

    def _request(
        self,
        method: str,
        path: str,
        *,
        params: Mapping[str, Any] | None = None,
        body: Any = None,
    ) -> Any:
        _headers, data = api_request(
            method,
            path,
            host=self.host,
            token=self._auth_token(),
            params=params,
            body=body,
            timeout=self.timeout,
        )
        return data

    def _get_project(self) -> dict[str, Any]:
        data = self._request("GET", self._project_path())
        if not isinstance(data, dict):
            raise ForgeError("GitLab project API did not return a JSON object")
        return data

    def repo_slug(self) -> str:
        """Return the normalized `<namespace>/<project>` slug for this repository."""
        if self._repo:
            return self._repo
        detected = detect_repo(host=self.host, remote=self._remote, repo_root=self.repo_root)
        if detected:
            self._repo = detected
            return detected
        raise ForgeError("could not resolve GitLab repository slug; set tracker.repo or configure a git remote")

    def repo_visibility(self) -> str:
        """Return 'public' or 'private' (mapping GitLab 'internal' and 'private' to 'private')."""
        data = self._get_project()
        vis = normalize_visibility(data.get("visibility"))
        if vis is None:
            raise ForgeError("GitLab project API did not return a recognized repository visibility")
        return vis

    def merge_commit_allowed(self) -> bool:
        """Return True when the repository merge method creates a merge commit."""
        method = self._get_project().get("merge_method")
        if method in ("merge", "rebase_merge"):
            return True
        if method == "ff":
            return False
        raise ForgeError(f"GitLab project API returned unrecognized merge_method {method!r}")

    def pr_list(
        self,
        *,
        state: str | None = None,
        head: str | None = None,
        base: str | None = None,
        limit: int = 100,
    ) -> list[dict[str, Any]]:
        """List merge requests matching optional state, head, and base filters."""
        if state is not None and state not in _ALLOWED_PR_STATES:
            raise ValueError(f"invalid MR state {state!r} (expected one of {', '.join(sorted(_ALLOWED_PR_STATES))})")
        params: dict[str, Any] = {}
        if state is not None:
            params["state"] = _TO_GL_PR_STATE[state]
        if head is not None:
            params["source_branch"] = head
        if base is not None:
            params["target_branch"] = base
        repo = self.repo_slug()
        rows = api_paginate(
            f"/projects/{encode_project(repo)}/merge_requests",
            host=self.host,
            token=self._auth_token(),
            params=params,
            limit=limit,
            timeout=self.timeout,
        )
        return [_norm_mr(row, host=self.host, repo=repo) for row in rows]

    def pr_view(self, number: int | str) -> dict[str, Any]:
        """Fetch details for a single merge request."""
        num = parse_number(number, "MR number")
        repo = self.repo_slug()
        data = self._request("GET", f"/projects/{encode_project(repo)}/merge_requests/{num}")
        if not isinstance(data, dict):
            raise ForgeError("GitLab merge request API did not return a JSON object")
        return _norm_mr(data, host=self.host, repo=repo, include_body=True)

    def pr_create(
        self,
        *,
        title: str,
        body: str = "",
        head: str,
        base: str,
        draft: bool = False,
    ) -> dict[str, Any]:
        """Create a merge request and return its normalized summary."""
        mr_title = title
        if draft and not mr_title.startswith("Draft: "):
            mr_title = f"Draft: {mr_title}"
        repo = self.repo_slug()
        data = self._request(
            "POST",
            f"/projects/{encode_project(repo)}/merge_requests",
            body={
                "source_branch": head,
                "target_branch": base,
                "title": mr_title,
                "description": body,
            },
        )
        if not isinstance(data, dict):
            raise ForgeError("GitLab create MR API did not return a JSON object")
        iid = data.get("iid")
        if isinstance(iid, bool) or not isinstance(iid, int) or iid <= 0:
            raise ForgeError("GitLab create MR API did not return a positive integer iid")
        url = data.get("web_url")
        if not isinstance(url, str) or not url:
            url = f"https://{self.host}/{repo}/-/merge_requests/{iid}"
        return {"number": iid, "url": url, "title": mr_title, "head": head, "base": base, "draft": draft}

    def pr_edit(
        self,
        number: int | str,
        *,
        title: str | None = None,
        body: str | None = None,
    ) -> dict[str, Any]:
        """Update a merge request's title or body."""
        num = parse_number(number, "MR number")
        payload: dict[str, Any] = {}
        if title is not None:
            payload["title"] = title
        if body is not None:
            payload["description"] = body
        if not payload:
            raise ValueError("pr_edit requires at least one of title or body")
        data = self._request("PUT", f"{self._project_path()}/merge_requests/{num}", body=payload)
        if not isinstance(data, dict):
            raise ForgeError("GitLab edit MR API did not return a JSON object")
        return {"number": num, "updated": True}

    def pr_merge(self, number: int | str, *, method: str | None = None) -> dict[str, Any]:
        """Merge a merge request using merge or squash (refuses unsupported synchronous rebase)."""
        num = parse_number(number, "MR number")
        merge_method = "merge" if method is None else method
        if merge_method not in _ALLOWED_MERGE_METHODS:
            raise ValueError(
                f"invalid merge method {method!r} (expected one of {', '.join(sorted(_ALLOWED_MERGE_METHODS))})"
            )
        if merge_method == "rebase":
            raise ForgeError("GitLab merge API does not support synchronous method='rebase'; use 'merge' or 'squash'")
        payload = {"squash": True} if merge_method == "squash" else {}
        data = self._request("PUT", f"{self._project_path()}/merge_requests/{num}/merge", body=payload)
        if not isinstance(data, dict):
            raise ForgeError("GitLab merge MR API did not return a JSON object")
        return {"number": num, "merged": True, "method": merge_method}

    def commit_status_get(self, ref: str) -> list[dict[str, Any]]:
        """Return commit status entries recorded for ref."""
        clean_ref = _validate_ref(ref, "commit ref")
        quoted_ref = urllib.parse.quote(clean_ref, safe="")
        rows = api_paginate(
            f"{self._project_path()}/repository/commits/{quoted_ref}/statuses",
            host=self.host,
            token=self._auth_token(),
            limit=100,
            timeout=self.timeout,
        )
        out: list[dict[str, Any]] = []
        for item in rows:
            raw_status = item.get("status")
            norm_state = _FROM_GL_STATUS.get(raw_status, raw_status) if isinstance(raw_status, str) else None
            out.append({**item, "state": norm_state, "context": item.get("name")})
        return out

    def commit_status_set(
        self,
        ref: str,
        *,
        state: str,
        context: str,
        description: str = "",
        target_url: str | None = None,
    ) -> dict[str, Any]:
        """Record a commit status check on ref via `POST /projects/:id/statuses/:sha`."""
        clean_ref = _validate_ref(ref, "commit ref")
        clean_context = _validate_ref(context, "status context")
        if state not in _TO_GL_STATUS:
            raise ValueError(
                f"invalid status state {state!r} (expected one of {', '.join(sorted(_TO_GL_STATUS))})"
            )
        payload: dict[str, Any] = {
            "state": _TO_GL_STATUS[state],
            "name": clean_context,
            "description": description,
        }
        if target_url is not None:
            payload["target_url"] = target_url
        quoted_ref = urllib.parse.quote(clean_ref, safe="")
        data = self._request("POST", f"{self._project_path()}/statuses/{quoted_ref}", body=payload)
        if not isinstance(data, dict):
            raise ForgeError("GitLab POST status API did not return a JSON object")
        return {**data, "state": state, "context": data.get("name", clean_context)}

    def release_create(
        self,
        tag: str,
        *,
        title: str = "",
        notes: str = "",
        draft: bool = False,
        prerelease: bool = False,
    ) -> dict[str, Any]:
        """Create a GitLab release for tag via `POST /projects/:id/releases`."""
        clean_tag = _validate_ref(tag, "release tag")
        if draft:
            raise ForgeError("GitLab releases API does not support draft releases")
        if prerelease:
            raise ForgeError("GitLab releases API does not support prerelease releases")
        repo = self.repo_slug()
        payload: dict[str, Any] = {
            "tag_name": clean_tag,
            "name": title or clean_tag,
            "description": notes,
        }
        data = self._request("POST", f"/projects/{encode_project(repo)}/releases", body=payload)
        if not isinstance(data, dict):
            raise ForgeError("GitLab create release API did not return a JSON object")
        links = data.get("_links")
        url = links.get("self") if isinstance(links, dict) and isinstance(links.get("self"), str) else ""
        if not url:
            url = f"https://{self.host}/{repo}/-/releases/{urllib.parse.quote(clean_tag, safe='')}"
        return {"tag": clean_tag, "title": title, "url": url, "draft": False, "prerelease": False}

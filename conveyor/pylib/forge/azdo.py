# SPDX-License-Identifier: Apache-2.0
"""Azure Repos Forge driver backed by stdlib HTTPS and REST API 7.1.

Composes `pylib.tracker.azdo.AzdoTracker` so URL parsing, host-bound auth (`tracker-auth.json`,
`AZDO_PAT`, or `az` CLI Entra bearer token), redirect refusal, rate-limit tracking, HTTP error
formatting, and project visibility checks share a single implementation.
"""
from __future__ import annotations

import subprocess
import urllib.parse
from collections.abc import Mapping
from typing import Any

from ..tracker.azdo import (
    API_VERSION,
    DEFAULT_TIMEOUT,
    AzdoTracker,
    _has_ctrl,
    _validate_segment,
    detect_azdo_coords,
    parse_base_url,
)
from ..tracker.base import TrackerError
from .base import ForgeBase, ForgeError
from .github import parse_number

__all__ = [
    "AUTO_CLOSE_ON_PUSH",
    "CLOSE_KEYWORD",
    "EDIT_HISTORY",
    "AzdoForge",
    "format_close_trailer",
]

EDIT_HISTORY = False
# Describes Azure Repos commit-trailer support; tracker/base.py keeps close_on_push=False
# until cardsubject() emits Fixes #N and pushclosed() checks non-GitHub trackers.
AUTO_CLOSE_ON_PUSH = True
CLOSE_KEYWORD = "Fixes"

_ALLOWED_PR_STATES = frozenset({"open", "closed", "merged", "all"})
_TO_AZDO_PR_STATUS = {
    "open": "active",
    "closed": "abandoned",
    "merged": "completed",
    "all": "all",
}
_FROM_AZDO_PR_STATUS = {
    "active": "OPEN",
    "abandoned": "CLOSED",
    "completed": "MERGED",
}
_MERGE_STRATEGIES = {
    "merge": "noFastForward",
    "squash": "squash",
    "rebase": "rebase",
}
_TO_AZDO_STATUS = {
    "success": "succeeded",
    "pending": "pending",
    "failure": "failed",
    "error": "error",
}
_FROM_AZDO_STATUS = {
    "succeeded": "success",
    "pending": "pending",
    "failed": "failure",
    "error": "error",
    "notSet": "pending",
    "notApplicable": "skipped",
}


def format_close_trailer(number: int | str) -> str:
    """Format an Azure Repos closing commit trailer (`Fixes #<N>`)."""
    num = parse_number(number, "work item id")
    return f"{CLOSE_KEYWORD} #{num}"


def _validate_ref(ref: str, label: str, *, reject_leading_dash: bool = False) -> str:
    if not isinstance(ref, str) or not ref or _has_ctrl(ref):
        raise ValueError(f"invalid {label} {ref!r}")
    if reject_leading_dash and ref.startswith("-"):
        raise ValueError(f"invalid {label} {ref!r}: must not start with '-'")
    return ref


def _ref_name(branch: str, label: str) -> str:
    clean = _validate_ref(branch, label)
    if clean.startswith("refs/heads/"):
        if len(clean) == len("refs/heads/"):
            raise ValueError(f"invalid {label} {branch!r}: missing branch name")
        return clean
    return f"refs/heads/{clean}"


def _strip_ref(ref: object) -> str | None:
    if not isinstance(ref, str):
        return None
    return ref.removeprefix("refs/heads/")


def _split_status_context(context: str) -> tuple[str, str]:
    if "/" in context:
        genre, name = context.split("/", 1)
        if genre and name:
            return genre, name
    return "conveyor", context


def _join_status_context(raw_ctx: object) -> str | None:
    if not isinstance(raw_ctx, Mapping):
        return None
    name = raw_ctx.get("name")
    genre = raw_ctx.get("genre")
    if not isinstance(name, str) or not name:
        return None
    if isinstance(genre, str) and genre:
        return f"{genre}/{name}"
    return name


class AzdoForge(ForgeBase):
    """Azure Repos implementation of ForgeBase backed by Azure DevOps REST API 7.1."""

    EDIT_HISTORY = EDIT_HISTORY
    AUTO_CLOSE_ON_PUSH = AUTO_CLOSE_ON_PUSH
    CLOSE_KEYWORD = CLOSE_KEYWORD

    def __init__(
        self,
        *,
        host: str | None = None,
        org: str | None = None,
        project: str | None = None,
        repo: str | None = None,
        remote: str = "origin",
        auth_ref: str | None = None,
        repo_root: str | None = None,
        env: Mapping[str, str] | None = None,
        timeout: float = DEFAULT_TIMEOUT,
    ) -> None:
        self._tracker = AzdoTracker(
            host=host,
            org=org,
            project=project,
            repo=repo,
            remote=remote,
            repo_root=repo_root,
            auth_ref=auth_ref,
            env=env,
            timeout=timeout,
        )
        self.host = self._tracker.host
        self.base_url = self._tracker.base_url
        self.org = self._tracker.org
        self.project = self._tracker.project
        self._repo: str | None = _validate_segment(self._tracker.repo, "repo") if self._tracker.repo else None
        self._remote = remote or "origin"
        self.auth_ref = self._tracker.auth_ref
        self.repo_root = repo_root
        self.timeout = timeout

    def _require_coords(self) -> tuple[str, str]:
        try:
            return self._tracker._require_coords()
        except TrackerError as err:
            raise ForgeError(str(err)) from None

    def _project_base_url(self) -> str:
        try:
            return self._tracker._project_base_url()
        except TrackerError as err:
            raise ForgeError(str(err)) from None

    def _require_repo(self) -> str:
        if self._repo:
            return self._repo
        org, project = self._require_coords()
        detected = detect_azdo_coords(remote=self._remote, repo_root=self.repo_root)
        if detected and detected.get("repo"):
            try:
                _display, det_base = parse_base_url(detected.get("host"))
            except (ValueError, TypeError):
                det_base = ""
            if (
                det_base == self.base_url
                and (detected.get("org") or "").lower() == org.lower()
                and (detected.get("project") or "").lower() == project.lower()
            ):
                self._repo = _validate_segment(detected["repo"], "repo")
                self._tracker.repo = self._repo
                return self._repo
        raise ForgeError("could not resolve Azure Repos repository name; set tracker.repo or configure a git remote")

    def _repo_api_url(self, path: str, *, params: Mapping[str, str] | None = None) -> str:
        repo_enc = urllib.parse.quote(self._require_repo(), safe="")
        query_items: list[tuple[str, str]] = [("api-version", API_VERSION)]
        if params:
            query_items.extend(params.items())
        return f"{self._project_base_url()}/_apis/git/repositories/{repo_enc}{path}?{urllib.parse.urlencode(query_items)}"

    def _repo_web_url(self) -> str:
        repo_enc = urllib.parse.quote(self._require_repo(), safe="")
        return f"{self._project_base_url()}/_git/{repo_enc}"

    def _pr_web_url(self, pr: Mapping[str, Any], pr_id: int) -> str:
        links = pr.get("_links")
        if isinstance(links, Mapping):
            web = links.get("web")
            if isinstance(web, Mapping):
                href = web.get("href")
                if isinstance(href, str) and href:
                    return href
        return f"{self._repo_web_url()}/pullrequest/{pr_id}"

    def _request(self, method: str, url: str, *, body: Any | None = None) -> Any:
        try:
            return self._tracker._request_json(method, url, body=body)
        except TrackerError as err:
            raise ForgeError(str(err)) from None

    def _norm_pr(self, pr: Mapping[str, Any], *, include_body: bool = False) -> dict[str, Any]:
        pr_id = pr.get("pullRequestId")
        if isinstance(pr_id, bool) or not isinstance(pr_id, int) or pr_id <= 0:
            raise ForgeError("Azure Repos pull request response did not include a positive integer pullRequestId")
        raw_status = pr.get("status")
        state = _FROM_AZDO_PR_STATUS.get(raw_status, raw_status.upper()) if isinstance(raw_status, str) else None
        closed_date = pr.get("closedDate") if isinstance(pr.get("closedDate"), str) else None
        last_merge = pr.get("lastMergeCommit")
        source = pr.get("lastMergeSourceCommit")
        merge_oid = (
            last_merge.get("commitId")
            if isinstance(last_merge, Mapping) and isinstance(last_merge.get("commitId"), str) and last_merge.get("commitId")
            else None
        )
        out: dict[str, Any] = {
            "number": pr_id,
            "title": pr.get("title"),
            "state": state,
            "headRefName": _strip_ref(pr.get("sourceRefName")),
            "headRefOid": source.get("commitId") if isinstance(source, Mapping) else None,
            "baseRefName": _strip_ref(pr.get("targetRefName")),
            "mergedAt": closed_date if raw_status == "completed" else None,
            "closedAt": closed_date if raw_status in ("completed", "abandoned") else None,
            "mergeCommit": {"oid": merge_oid} if merge_oid else None,
            "isCrossRepository": isinstance(pr.get("forkSource"), Mapping),
            "url": self._pr_web_url(pr, pr_id),
        }
        if include_body:
            out["body"] = pr.get("description") or ""
        return out

    def close_trailer(self, number: int | str) -> str:
        """Format an Azure Repos closing commit trailer (`Fixes #<N>`)."""
        return format_close_trailer(number)

    def repo_slug(self) -> str:
        """Return the normalized `<org>/<project>/<repo>` slug for this repository."""
        org, project = self._require_coords()
        repo = self._require_repo()
        return f"{org}/{project}/{repo}"

    def repo_visibility(self) -> str:
        """Return 'public' or 'private' via the shared Azure DevOps project visibility check."""
        self._require_coords()
        visibility, check = self._tracker._check_visibility()
        if visibility is None:
            raise ForgeError(check.get("detail") or "could not determine Azure DevOps project visibility")
        return visibility

    def merge_commit_allowed(self) -> bool:
        """Azure Repos allows standard merge commits by default unless blocked by branch policies."""
        return True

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
        if isinstance(limit, bool) or not isinstance(limit, int) or limit < 1:
            raise ValueError(f"invalid limit {limit!r}: expected a positive integer")
        params: dict[str, str] = {"$top": str(limit)}
        if state is not None:
            params["searchCriteria.status"] = _TO_AZDO_PR_STATUS[state]
        if head is not None:
            params["searchCriteria.sourceRefName"] = _ref_name(head, "head branch")
        if base is not None:
            params["searchCriteria.targetRefName"] = _ref_name(base, "base branch")
        data = self._request("GET", self._repo_api_url("/pullrequests", params=params))
        rows = data.get("value") if isinstance(data, Mapping) else None
        if not isinstance(rows, list):
            raise ForgeError("Azure Repos pull requests API did not return a value list")
        out: list[dict[str, Any]] = []
        for row in rows[:limit]:
            if not isinstance(row, Mapping):
                raise ForgeError("Azure Repos pull requests API returned a non-object list item")
            out.append(self._norm_pr(row))
        return out

    def pr_view(self, number: int | str) -> dict[str, Any]:
        """Fetch details for a single pull request."""
        num = parse_number(number, "PR number")
        data = self._request("GET", self._repo_api_url(f"/pullrequests/{num}"))
        if not isinstance(data, Mapping):
            raise ForgeError("Azure Repos pull request API did not return a JSON object")
        return self._norm_pr(data, include_body=True)

    def pr_create(
        self,
        *,
        title: str,
        body: str = "",
        head: str,
        base: str,
        draft: bool = False,
    ) -> dict[str, Any]:
        """Create an Azure Repos pull request and return its normalized summary."""
        payload = {
            "sourceRefName": _ref_name(head, "head branch"),
            "targetRefName": _ref_name(base, "base branch"),
            "title": title,
            "description": body,
            "isDraft": bool(draft),
        }
        data = self._request("POST", self._repo_api_url("/pullrequests"), body=payload)
        if not isinstance(data, Mapping):
            raise ForgeError("Azure Repos create PR API did not return a JSON object")
        pr_id = data.get("pullRequestId")
        if isinstance(pr_id, bool) or not isinstance(pr_id, int) or pr_id <= 0:
            raise ForgeError("Azure Repos create PR API did not return a positive integer pullRequestId")
        return {
            "number": pr_id,
            "url": self._pr_web_url(data, pr_id),
            "title": title,
            "head": head,
            "base": base,
            "draft": bool(draft),
        }

    def pr_edit(
        self,
        number: int | str,
        *,
        title: str | None = None,
        body: str | None = None,
    ) -> dict[str, Any]:
        """Update an Azure Repos pull request's title or description."""
        num = parse_number(number, "PR number")
        payload: dict[str, Any] = {}
        if title is not None:
            payload["title"] = title
        if body is not None:
            payload["description"] = body
        if not payload:
            raise ValueError("pr_edit requires at least one of title or body")
        data = self._request("PATCH", self._repo_api_url(f"/pullrequests/{num}"), body=payload)
        if not isinstance(data, Mapping):
            raise ForgeError("Azure Repos update PR API did not return a JSON object")
        return {"number": num, "updated": True}

    def pr_merge(self, number: int | str, *, method: str | None = None, head: str | None = None) -> dict[str, Any]:
        """Complete an active Azure Repos pull request using merge, squash, or rebase."""
        num = parse_number(number, "PR number")
        merge_method = "merge" if method is None else method
        if merge_method not in _MERGE_STRATEGIES:
            raise ValueError(
                f"invalid merge method {method!r} (expected one of {', '.join(sorted(_MERGE_STRATEGIES))})"
            )
        url = self._repo_api_url(f"/pullrequests/{num}")
        current = self._request("GET", url)
        if not isinstance(current, Mapping):
            raise ForgeError("Azure Repos pull request API did not return a JSON object")
        status = current.get("status")
        if status != "active":
            raise ForgeError(f"Azure Repos PR #{num} has status {status!r} and cannot be completed")
        source_commit = current.get("lastMergeSourceCommit")
        commit_id = source_commit.get("commitId") if isinstance(source_commit, Mapping) else None
        if not isinstance(commit_id, str) or not commit_id:
            raise ForgeError(f"Azure Repos PR #{num} did not include lastMergeSourceCommit.commitId")
        if head is not None and head != commit_id:
            raise ForgeError(f"Azure Repos PR #{num} moved from {head} to {commit_id}")
        payload = {
            "status": "completed",
            "lastMergeSourceCommit": {"commitId": commit_id},
            "completionOptions": {"mergeStrategy": _MERGE_STRATEGIES[merge_method]},
        }
        updated = self._request("PATCH", url, body=payload)
        if not isinstance(updated, Mapping):
            raise ForgeError("Azure Repos complete PR API did not return a JSON object")
        return {"number": num, "merged": True, "method": merge_method}

    def commit_status_get(self, ref: str) -> list[dict[str, Any]]:
        """Return commit status entries recorded for ref."""
        clean_ref = _validate_ref(ref, "commit ref")
        quoted_ref = urllib.parse.quote(clean_ref, safe="")
        data = self._request("GET", self._repo_api_url(f"/commits/{quoted_ref}/statuses"))
        rows = data.get("value") if isinstance(data, Mapping) else None
        if not isinstance(rows, list):
            raise ForgeError("Azure Repos commit statuses API did not return a value list")
        out: list[dict[str, Any]] = []
        for item in rows:
            if not isinstance(item, Mapping):
                raise ForgeError("Azure Repos commit statuses API returned a non-object list item")
            raw_state = item.get("state")
            norm_state = _FROM_AZDO_STATUS.get(raw_state, raw_state) if isinstance(raw_state, str) else None
            out.append({**item, "state": norm_state, "context": _join_status_context(item.get("context"))})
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
        """Record a commit status check via `POST /git/repositories/{repo}/commits/{sha}/statuses`."""
        clean_ref = _validate_ref(ref, "commit ref")
        clean_context = _validate_ref(context, "status context")
        if state not in _TO_AZDO_STATUS:
            raise ValueError(
                f"invalid status state {state!r} (expected one of {', '.join(sorted(_TO_AZDO_STATUS))})"
            )
        genre, name = _split_status_context(clean_context)
        payload: dict[str, Any] = {
            "state": _TO_AZDO_STATUS[state],
            "description": description,
            "context": {"name": name, "genre": genre},
        }
        if target_url is not None:
            payload["targetUrl"] = target_url
        quoted_ref = urllib.parse.quote(clean_ref, safe="")
        data = self._request("POST", self._repo_api_url(f"/commits/{quoted_ref}/statuses"), body=payload)
        if not isinstance(data, Mapping):
            raise ForgeError("Azure Repos POST status API did not return a JSON object")
        return {**data, "state": state, "context": _join_status_context(data.get("context")) or clean_context}

    def release_create(
        self,
        tag: str,
        *,
        title: str = "",
        notes: str = "",
        draft: bool = False,
        prerelease: bool = False,
    ) -> dict[str, Any]:
        """Create a local annotated git tag as Azure Repos has no Releases API (caller pushes the tag)."""
        clean_tag = _validate_ref(tag, "release tag", reject_leading_dash=True)
        if draft:
            raise ForgeError("Azure Repos release tag fallback does not support draft releases")
        if prerelease:
            raise ForgeError("Azure Repos release tag fallback does not support prerelease releases")
        if title and notes:
            message = f"{title}\n\n{notes}"
        else:
            message = title or notes or clean_tag
        cmd = ["git"]
        if self.repo_root:
            cmd.extend(["-C", self.repo_root])
        cmd.extend(["tag", "-a", "-m", message, "--", clean_tag])
        try:
            proc = subprocess.run(
                cmd,
                stdin=subprocess.DEVNULL,
                capture_output=True,
                text=True,
                timeout=self.timeout,
                check=False,
            )
        except (OSError, subprocess.TimeoutExpired) as err:
            raise ForgeError(f"git tag failed for {clean_tag!r}: {err}") from None
        if proc.returncode != 0:
            detail = (proc.stderr or proc.stdout or f"exit {proc.returncode}").strip()
            raise ForgeError(f"git tag failed for {clean_tag!r}: {detail}")
        url = ""
        if self._tracker.org and self._tracker.project and self._repo:
            url = f"{self._repo_web_url()}?version=GT{urllib.parse.quote(clean_tag, safe='')}"
        return {"tag": clean_tag, "title": title, "url": url, "draft": False, "prerelease": False}

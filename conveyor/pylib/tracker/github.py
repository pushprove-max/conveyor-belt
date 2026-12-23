# SPDX-License-Identifier: Apache-2.0
"""GitHub and GHES Tracker driver backed by the `gh` CLI.

Preserves existing GitHub JSON shapes (`number`, `title`, `body`, `labels`, `milestone`,
`createdAt`, `authorAssociation`, `stateReason`, `author`, `editor`, `repoOwner`, `umbrella`,
`parts`) while normalizing `key` to `"#<number>"` and `url` to
`"https://<host>/<owner>/<repo>/issues/<number>"`.
"""
from __future__ import annotations

import re
import time
from collections.abc import Mapping
from typing import Any

from ..forge.base import ForgeError
from ..forge.github import (
    DEFAULT_GH_TIMEOUT,
    GitHubForge,
    detect_repo,
    exec_gh,
    normalize_visibility,
    parse_json,
    parse_number,
    resolve_auth,
    resolve_host,
    run_gh,
    validate_repo,
)
from ..snapshot.issues import (
    FIELDS as DEFAULT_FIELDS,
)
from ..snapshot.issues import (
    LABELQ,
)
from ..snapshot.issues import (
    docs as parse_json_docs,
)
from ..snapshot.issues import (
    node as parse_issue_node,
)
from .base import TrackerBase, TrackerError, capabilities_for

_ALLOWED_ISSUE_STATES = frozenset({"open", "closed", "all"})
_ALLOWED_CLOSE_REASONS = frozenset({"completed", "not planned"})
_OPEN_METADATA_QUERY = """query($owner: String!, $repo: String!, $endCursor: String) {
  repository(owner: $owner, name: $repo) {
    nameWithOwner
    issues(states: OPEN, first: 100, after: $endCursor) {
      nodes {
        number
        body
        authorAssociation
        author { login }
        editor { login }
        parent { number repository { nameWithOwner } }
        subIssues(first: 100) { nodes { number state repository { nameWithOwner } } }
      }
      pageInfo { hasNextPage endCursor }
    }
  }
}"""
_EDIT_HISTORY_QUERY = """query($owner: String!, $repo: String!, $number: Int!) {
  repository(owner: $owner, name: $repo) {
    issue(number: $number) {
      number
      body
      author { login }
      userContentEdits(first: 100) {
        totalCount
        nodes { editedAt deletedAt diff editor { login } }
      }
    }
  }
}"""
_ISSUE_LABEL_EVENTS_QUERY = """query($owner: String!, $repo: String!, $number: Int!) {
  repository(owner: $owner, name: $repo) {
    issue(number: $number) {
      timelineItems(itemTypes: [LABELED_EVENT, UNLABELED_EVENT], last: 100) {
        nodes {
          __typename
          ... on LabeledEvent { createdAt actor { login } label { name } }
          ... on UnlabeledEvent { createdAt actor { login } label { name } }
        }
      }
    }
  }
}"""
_FULL_DB_ID_QUERY = """query($owner: String!, $repo: String!, $number: Int!) {
  repository(owner: $owner, name: $repo) {
    issue(number: $number) { fullDatabaseId }
  }
}"""
_ISSUE_URL_NUM_RE = re.compile(r"/issues/([0-9]+)(?:$|[/?#])")
_DEFAULT_VIEW_FIELDS = "number,title,body,labels,milestone,state,stateReason,createdAt,updatedAt,author,url"
_DEFAULT_SEARCH_FIELDS = "number,title,body,labels,milestone,state,stateReason,createdAt,url"


def _split_headers_and_body(raw: str) -> tuple[dict[str, str], str]:
    text = raw.replace("\r", "")
    parts = text.split("\n\n", 1)
    head_text = parts[0]
    body_text = parts[1] if len(parts) > 1 else ""
    headers: dict[str, str] = {}
    for line in head_text.splitlines():
        if ":" not in line:
            continue
        k, v = line.split(":", 1)
        key = k.strip().lower()
        if key not in headers:
            headers[key] = v.strip()
    return headers, body_text


def _parse_int_header(headers: dict[str, str], name: str) -> int | None:
    raw = headers.get(name, "")
    return int(raw) if raw.isascii() and raw.isdigit() else None


def _parse_rate_limit_body(body: str) -> tuple[int | None, int | None, str | None, ForgeError | None]:
    if not body.strip():
        return None, None, None, None
    try:
        parsed = parse_json(body, "gh api rate_limit")
    except ForgeError as err:
        return None, None, None, err
    data = parsed.get("data") if isinstance(parsed, dict) else None
    rl = data.get("rateLimit") if isinstance(data, dict) else None
    if not isinstance(rl, dict):
        return None, None, None, None
    rem = rl.get("remaining")
    remaining = int(rem) if isinstance(rem, (int, float)) and not isinstance(rem, bool) else None
    lim = rl.get("limit")
    limit = int(lim) if isinstance(lim, (int, float)) and not isinstance(lim, bool) else None
    reset_at = rl.get("resetAt") if isinstance(rl.get("resetAt"), str) else None
    return remaining, limit, reset_at, None


class GitHubTracker(TrackerBase):
    """GitHub and GHES implementation of TrackerBase backed by the `gh` CLI."""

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
        self.forge = GitHubForge(
            host=self.host,
            repo=self._explicit_repo,
            remote=self._remote,
            auth_ref=auth_ref,
            repo_root=repo_root,
            env=env,
            timeout=timeout,
        )

    def _run(
        self,
        args: list[str] | tuple[str, ...],
        *,
        stdin: str | None = None,
        failed_out: bool = False,
    ) -> str:
        try:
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
        except ForgeError as err:
            raise TrackerError(str(err)) from None

    def _exec(
        self,
        args: list[str] | tuple[str, ...],
        *,
        stdin: str | None = None,
    ):
        try:
            return exec_gh(
                args,
                host=self.host,
                auth_ref=self._auth_ref,
                repo_root=self.repo_root,
                env=self._env,
                timeout=self.timeout,
                stdin=stdin,
            )
        except ForgeError as err:
            raise TrackerError(str(err)) from None

    def _repo_args(self) -> list[str]:
        return ["--repo", self._repo] if self._repo else []

    def _resolved_repo(self) -> str | None:
        if self._repo:
            return self._repo
        detected = detect_repo(host=self.host, remote=self._remote, repo_root=self.repo_root)
        if detected:
            self._repo = detected
            self.forge._repo = detected
        return self._repo

    def _api_owner_repo(self) -> tuple[str, str]:
        repo = self._resolved_repo()
        if repo:
            owner, name = repo.split("/", 1)
            return owner, name
        return "{owner}", "{repo}"

    def _normalize_issue(self, raw: dict[str, Any]) -> dict[str, Any]:
        out = dict(raw)
        num = out.get("number")
        if isinstance(num, int) and not isinstance(num, bool) and num > 0:
            out["key"] = f"#{num}"
            repo = self._resolved_repo()
            if repo:
                out["url"] = f"https://{self.host}/{repo}/issues/{num}"
        out["provider"] = "github"
        out["host"] = self.host
        return out

    def capabilities(self) -> dict[str, bool]:
        """Return full GitHub capabilities keyed by CAPABILITY_KEYS."""
        return capabilities_for("github")

    def _auth_ref_status(self, auth_ref: str) -> dict[str, Any]:
        """Verify an authRef credential with a live GitHub user lookup."""
        try:
            _tok, method = resolve_auth(host=self.host, auth_ref=auth_ref, env=self._env)
        except ForgeError as err:
            return {
                "ok": False,
                "method": "authRef",
                "authRef": auth_ref,
                "host": self.host,
                "detail": str(err),
            }

        def _fail(detail: str) -> dict[str, Any]:
            if f"authRef {auth_ref!r}" not in detail:
                detail = f"{detail} (authRef {auth_ref!r})"
            return {"ok": False, "method": method, "authRef": auth_ref, "host": self.host, "detail": detail}

        try:
            proc = self._exec(["api", "user", "--jq", ".login"])
        except TrackerError as err:
            return _fail(str(err))
        if proc.returncode != 0:
            return _fail((proc.stderr or proc.stdout or f"gh api user exited {proc.returncode}").strip())
        login = proc.stdout.strip()
        if not login:
            return _fail(f"gh api user returned no login for {self.host}")
        return {
            "ok": True,
            "method": method,
            "authRef": auth_ref,
            "host": self.host,
            "login": login,
            "detail": f"authenticated as {login} on {self.host} (authRef {auth_ref!r})",
        }

    def auth_status(self) -> dict[str, Any]:
        """Verify GitHub credentials for self.host without exposing the raw token."""
        if self._auth_ref is not None:
            return self._auth_ref_status(self._auth_ref)
        try:
            proc = self._exec(["auth", "token"])
        except TrackerError as err:
            return {"ok": False, "method": "cli", "host": self.host, "detail": str(err)}
        if proc.returncode != 0:
            detail = (proc.stderr or f"gh auth token exited {proc.returncode}").strip()
            return {"ok": False, "method": "cli", "host": self.host, "detail": detail}
        if not proc.stdout.strip():
            return {
                "ok": False,
                "method": "cli",
                "host": self.host,
                "detail": f"gh auth token returned an empty token for {self.host}",
            }
        return {
            "ok": True,
            "method": "cli",
            "host": self.host,
            "detail": f"gh auth token available for {self.host}",
        }

    def reach_check(self) -> dict[str, Any]:
        """Verify auth token, repo view, label readability, and visibility for self.host."""
        checks: list[dict[str, Any]] = []
        auth = self.auth_status()
        checks.append({"name": "auth", **auth})
        resolved_repo = self._resolved_repo()
        visibility: str | None = None
        if not auth["ok"]:
            return {
                "ok": False,
                "type": "github",
                "host": self.host,
                "repo": resolved_repo,
                "visibility": visibility,
                "checks": checks,
            }

        repo_args = ["repo", "view"]
        if resolved_repo:
            repo_args.append(resolved_repo)
        repo_args.extend(["--json", "nameWithOwner,visibility"])
        try:
            repo_data = parse_json(self._run(repo_args), "gh repo view")
            if not isinstance(repo_data, dict):
                raise TrackerError("gh repo view did not return a JSON object")
            nwo = repo_data.get("nameWithOwner")
            if isinstance(nwo, str) and nwo:
                resolved_repo = validate_repo(nwo)
                self._repo = resolved_repo
                self.forge._repo = resolved_repo
            checks.append({
                "name": "repo",
                "ok": True,
                "detail": f"reached {resolved_repo or 'repository'} on {self.host}",
            })
            visibility = normalize_visibility(repo_data.get("visibility"))
            if visibility is not None:
                checks.append({"name": "visibility", "ok": True, "detail": f"visibility is {visibility}"})
            else:
                checks.append({
                    "name": "visibility",
                    "ok": False,
                    "detail": "gh repo view did not report a recognized visibility",
                })
        except (TrackerError, ForgeError, ValueError) as err:
            checks.append({"name": "repo", "ok": False, "detail": str(err)})
            checks.append({"name": "visibility", "ok": False, "detail": "repository could not be read"})

        label_args = ["label", "list", *self._repo_args(), "--limit", "1", "--json", "name"]
        try:
            labels = parse_json(self._run(label_args), "gh label list")
            if not isinstance(labels, list):
                raise TrackerError("gh label list did not return a JSON array")
            checks.append({"name": "labels", "ok": True, "detail": "labels readable"})
        except (TrackerError, ForgeError) as err:
            checks.append({"name": "labels", "ok": False, "detail": str(err)})

        return {
            "ok": all(item["ok"] for item in checks),
            "type": "github",
            "host": self.host,
            "repo": resolved_repo,
            "visibility": visibility,
            "checks": checks,
        }

    def issue_url(self, number: int | str) -> str:
        """Return `https://<host>/<owner>/<repo>/issues/<number>`."""
        num = parse_number(number, "issue number")
        try:
            repo = self.forge.repo_slug()
        except ForgeError as err:
            raise TrackerError(str(err)) from None
        self._repo = repo
        return f"https://{self.host}/{repo}/issues/{num}"

    def _list_raw_issues(
        self,
        *,
        state: str,
        field_list: list[str],
        labels: list[str] | None = None,
        limit: int | None = None,
        search: str | None = None,
    ) -> list[dict[str, Any]]:
        if limit is not None:
            if isinstance(limit, bool) or not isinstance(limit, int) or limit <= 0:
                raise ValueError(f"invalid limit {limit!r}: expected a positive integer")
            caps = [limit]
            grow = False
        else:
            caps = [1000]
            grow = True
        lim = caps[0]
        while True:
            args = [
                "issue",
                "list",
                *self._repo_args(),
                "--state",
                state,
                "--limit",
                str(lim),
                "--json",
                ",".join(field_list),
            ]
            for label in labels or ():
                args.extend(["--label", label])
            if search is not None:
                args.extend(["--search", search])
            try:
                data = parse_json(self._run(args), "gh issue list")
            except ForgeError as err:
                raise TrackerError(str(err)) from None
            if not isinstance(data, list):
                raise TrackerError("gh issue list did not return a JSON array")
            if not grow or len(data) < lim:
                return data
            lim *= 10

    def _enrich_open_metadata(self, issues: list[dict[str, Any]]) -> list[dict[str, Any]]:
        owner, name = self._api_owner_repo()
        raw = self._run([
            "api",
            "graphql",
            "--paginate",
            "-F",
            f"owner={owner}",
            "-F",
            f"repo={name}",
            "-f",
            f"query={_OPEN_METADATA_QUERY}",
        ])
        try:
            got: dict[str, tuple[dict[str, Any], str | None, str]] = {}
            for page in parse_json_docs(raw):
                rep = page["data"]["repository"]
                me = rep["nameWithOwner"]
                if isinstance(me, str) and not self._repo:
                    self._repo = validate_repo(me)
                    self.forge._repo = self._repo
                repo_owner = me.split("/", 1)[0] if isinstance(me, str) and "/" in me else ""
                for item in rep["issues"]["nodes"]:
                    meta = parse_issue_node(item, me)
                    got[str(item["number"])] = (meta, item.get("body"), repo_owner)
        except (ValueError, KeyError, TypeError):
            raise TrackerError("who opened the open issues could not be read (gh api graphql)") from None

        out: list[dict[str, Any]] = []
        for issue in issues:
            entry = got.get(str(issue.get("number")))
            if entry is None:
                out.append(dict(issue))
                continue
            meta, gql_body, repo_owner = entry
            merged = {
                **issue,
                "authorAssociation": meta.get("authorAssociation"),
                "author": meta.get("author"),
            }
            # Never credit an earlier body to the editor of a later version.
            if meta.get("editor") is not None and issue.get("body") == gql_body:
                merged["editor"] = meta["editor"]
                merged["repoOwner"] = repo_owner
            else:
                merged.pop("editor", None)
            if meta.get("umbrella") is not None:
                merged["umbrella"] = meta["umbrella"]
            if meta.get("parts"):
                merged["parts"] = meta["parts"]
            out.append(merged)
        return out

    def list_issues(
        self,
        *,
        state: str | None = None,
        labels: list[str] | None = None,
        limit: int | None = None,
        fields: str | None = None,
        include_metadata: bool | None = None,
    ) -> list[dict[str, Any]]:
        """List normalized issues preserving GraphQL authorAssociation, editor, umbrella, and subIssues."""
        eff_state = "open" if state is None else state
        if eff_state not in _ALLOWED_ISSUE_STATES:
            raise ValueError(
                f"invalid issue state {eff_state!r} (expected one of {', '.join(sorted(_ALLOWED_ISSUE_STATES))})"
            )
        raw_fields = DEFAULT_FIELDS if fields is None else fields
        requested = [f.strip() for f in raw_fields.split(",") if f.strip()]
        if not requested:
            raise ValueError("fields must contain at least one field name")
        wants_auth = "authorAssociation" in requested
        cli_fields = [f for f in requested if f != "authorAssociation"]
        raw = self._list_raw_issues(
            state=eff_state,
            field_list=cli_fields,
            labels=labels,
            limit=limit,
        )
        enrich = (eff_state == "open" and wants_auth) if include_metadata is None else include_metadata
        if enrich:
            raw = self._enrich_open_metadata(raw)
        return [self._normalize_issue(item) for item in raw]

    def get_issue(self, number: int | str) -> dict[str, Any]:
        """Fetch one normalized issue by number or `#<number>`."""
        num = parse_number(number, "issue number")
        args = ["issue", "view", str(num), *self._repo_args(), "--json", _DEFAULT_VIEW_FIELDS]
        try:
            data = parse_json(self._run(args), "gh issue view")
        except ForgeError as err:
            raise TrackerError(str(err)) from None
        if not isinstance(data, dict):
            raise TrackerError("gh issue view did not return a JSON object")
        return self._normalize_issue(data)

    def create_issue(
        self,
        title: str,
        body: str = "",
        *,
        labels: list[str] | None = None,
        milestone: str | None = None,
    ) -> dict[str, Any]:
        """Create an issue and return its normalized record."""
        args = ["issue", "create", *self._repo_args(), "--title", title, "--body-file", "-"]
        for label in labels or ():
            args.extend(["--label", label])
        if milestone:
            args.extend(["--milestone", milestone])
        out = self._run(args, stdin=body).strip()
        match = _ISSUE_URL_NUM_RE.search(out)
        if not match:
            raise TrackerError(f"gh issue create did not return an issue URL: {out}")
        num = int(match.group(1))
        url_line = out.splitlines()[-1].strip()
        return self._normalize_issue({
            "number": num,
            "title": title,
            "body": body,
            "labels": [{"name": name} for name in (labels or ())],
            "milestone": {"title": milestone} if milestone else None,
            "url": url_line,
        })

    def edit_issue(
        self,
        number: int | str,
        *,
        title: str | None = None,
        body: str | None = None,
        labels: list[str] | None = None,
        add_labels: list[str] | None = None,
        remove_labels: list[str] | None = None,
    ) -> dict[str, Any]:
        """Edit an existing issue and return its normalized updated record."""
        num = parse_number(number, "issue number")
        args = ["issue", "edit", str(num), *self._repo_args()]
        stdin: str | None = None
        if title is not None:
            args.extend(["--title", title])
        if body is not None:
            args.extend(["--body-file", "-"])
            stdin = body
        if labels is not None:
            current = self.get_issue(num)
            cur_names = {
                item["name"] for item in (current.get("labels") or []) if isinstance(item, dict) and "name" in item
            }
            want = set(labels)
            for name in sorted(want - cur_names):
                args.extend(["--add-label", name])
            for name in sorted(cur_names - want):
                args.extend(["--remove-label", name])
        for name in add_labels or ():
            args.extend(["--add-label", name])
        for name in remove_labels or ():
            args.extend(["--remove-label", name])
        self._run(args, stdin=stdin)
        return self.get_issue(num)

    def comment_issue(self, number: int | str, body: str) -> dict[str, Any]:
        """Add a comment to an issue and return its normalized record."""
        num = parse_number(number, "issue number")
        out = self._run(["issue", "comment", str(num), *self._repo_args(), "--body-file", "-"], stdin=body).strip()
        return {"key": f"#{num}", "number": num, "body": body, "url": out or None}

    def close_issue(
        self,
        number: int | str,
        *,
        reason: str | None = None,
        comment: str | None = None,
    ) -> dict[str, Any]:
        """Close an issue with an optional reason ('completed' or 'not planned')."""
        num = parse_number(number, "issue number")
        args = ["issue", "close", str(num), *self._repo_args()]
        if reason is not None:
            low = reason.lower()
            if low not in _ALLOWED_CLOSE_REASONS:
                raise ValueError(
                    f"invalid close reason {reason!r} (expected one of {', '.join(sorted(_ALLOWED_CLOSE_REASONS))})"
                )
            args.extend(["--reason", low])
        if comment is not None:
            args.extend(["--comment", comment])
        self._run(args)
        return {"key": f"#{num}", "number": num, "state": "CLOSED", "stateReason": reason}

    def reopen_issue(self, number: int | str, *, comment: str | None = None) -> dict[str, Any]:
        """Reopen a closed issue."""
        num = parse_number(number, "issue number")
        args = ["issue", "reopen", str(num), *self._repo_args()]
        if comment is not None:
            args.extend(["--comment", comment])
        self._run(args)
        return {"key": f"#{num}", "number": num, "state": "OPEN"}

    def list_labels(self) -> list[dict[str, Any]]:
        """List labels available in the repository."""
        args = ["label", "list", *self._repo_args(), "--limit", "1000", "--json", "name,color,description"]
        try:
            data = parse_json(self._run(args), "gh label list")
        except ForgeError as err:
            raise TrackerError(str(err)) from None
        if not isinstance(data, list):
            raise TrackerError("gh label list did not return a JSON array")
        return data

    def create_label(
        self,
        name: str,
        *,
        color: str | None = None,
        description: str | None = None,
    ) -> dict[str, Any]:
        """Create a label in the repository."""
        if not name:
            raise ValueError("label name must be non-empty")
        args = ["label", "create", name, *self._repo_args()]
        if color is not None:
            args.extend(["--color", color])
        if description is not None:
            args.extend(["--description", description])
        self._run(args)
        return {"name": name, "color": color, "description": description}

    def label_events(self, number: int | str) -> list[dict[str, Any]]:
        """List label add/remove timeline events for an issue."""
        num = parse_number(number, "issue number")
        owner, name = self._api_owner_repo()
        out = self._run([
            "api",
            "graphql",
            "-F",
            f"owner={owner}",
            "-F",
            f"repo={name}",
            "-F",
            f"number={num}",
            "-f",
            f"query={_ISSUE_LABEL_EVENTS_QUERY}",
        ])
        try:
            data = parse_json(out, "gh api graphql")
            nodes = data["data"]["repository"]["issue"]["timelineItems"]["nodes"]
        except (ForgeError, KeyError, TypeError):
            raise TrackerError(f"label events for issue #{num} could not be read") from None
        if not isinstance(nodes, list):
            raise TrackerError(f"label events for issue #{num} did not return a list")
        return nodes

    def labeled_open_issues(self, label: str) -> list[dict[str, Any]]:
        """Return open issues carrying `label` with their LabeledEvent history (reusing snapshot LABELQ)."""
        owner, name = self._api_owner_repo()
        out = self._run([
            "api",
            "graphql",
            "-F",
            f"owner={owner}",
            "-F",
            f"repo={name}",
            "-F",
            f"label={label}",
            "-f",
            f"query={LABELQ}",
        ])
        try:
            data = parse_json(out, "gh api graphql")
            nodes = data["data"]["repository"]["issues"]["nodes"]
        except (ForgeError, KeyError, TypeError):
            raise TrackerError(f"labeled issues for {label!r} could not be read") from None
        if not isinstance(nodes, list):
            raise TrackerError(f"labeled issues for {label!r} did not return a list")
        return nodes

    def search_issues(self, query: str, *, limit: int | None = None) -> list[dict[str, Any]]:
        """Search issues across all states using GitHub search syntax."""
        if not isinstance(query, str) or not query.strip():
            raise ValueError("search query must be a non-empty string")
        raw = self._list_raw_issues(
            state="all",
            field_list=[f for f in _DEFAULT_SEARCH_FIELDS.split(",") if f],
            limit=limit,
            search=query,
        )
        return [self._normalize_issue(item) for item in raw]

    def edit_history(self, number: int | str) -> list[dict[str, Any]]:
        """Return userContentEdits history entries for an issue."""
        num = parse_number(number, "issue number")
        owner, name = self._api_owner_repo()
        out = self._run([
            "api",
            "graphql",
            "-F",
            f"owner={owner}",
            "-F",
            f"repo={name}",
            "-F",
            f"number={num}",
            "-f",
            f"query={_EDIT_HISTORY_QUERY}",
        ])
        try:
            data = parse_json(out, "gh api graphql")
            issue = data["data"]["repository"]["issue"]
            edits = issue["userContentEdits"]["nodes"]
        except (ForgeError, KeyError, TypeError):
            raise TrackerError(f"edit history for issue #{num} could not be read") from None
        if not isinstance(edits, list):
            raise TrackerError(f"edit history for issue #{num} did not return a list")
        return edits

    def attach_subissues(self, parent: int | str, children: list[int | str]) -> dict[str, Any]:
        """Link child issues under a parent issue via fullDatabaseId + sub_issues API."""
        parent_num = parse_number(parent, "parent issue number")
        child_nums = [parse_number(c, "child issue number") for c in children]
        owner, name = self._api_owner_repo()
        repo = f"{owner}/{name}"
        attached: list[str] = []
        for child_num in child_nums:
            out = self._run([
                "api",
                "graphql",
                "-F",
                f"owner={owner}",
                "-F",
                f"repo={name}",
                "-F",
                f"number={child_num}",
                "-f",
                f"query={_FULL_DB_ID_QUERY}",
            ])
            try:
                data = parse_json(out, "gh api graphql")
                sub_id = data["data"]["repository"]["issue"]["fullDatabaseId"]
            except (ForgeError, KeyError, TypeError):
                raise TrackerError(f"fullDatabaseId for issue #{child_num} could not be read") from None
            self._run(["api", "-X", "POST", f"repos/{repo}/issues/{parent_num}/sub_issues", "-F", f"sub_issue_id={sub_id}"])
            attached.append(f"#{child_num}")
        return {"parent": f"#{parent_num}", "attached": attached}

    def rate_limit(self) -> dict[str, Any]:
        """Query GraphQL rateLimit and HTTP rate-limit headers via `gh api -i`."""
        proc = self._exec(["api", "-i", "graphql", "-f", "query={rateLimit{limit remaining resetAt}}"])
        headers, body = _split_headers_and_body(proc.stdout)
        remaining, limit, reset_at, parse_err = _parse_rate_limit_body(body)
        body_ok = remaining is not None or limit is not None or reset_at is not None
        if remaining is None:
            remaining = _parse_int_header(headers, "x-ratelimit-remaining")
        if limit is None:
            limit = _parse_int_header(headers, "x-ratelimit-limit")
        reset_epoch = _parse_int_header(headers, "x-ratelimit-reset")
        retry_after = _parse_int_header(headers, "retry-after")
        has_limit = body_ok or remaining is not None or limit is not None or reset_epoch is not None or retry_after is not None
        if not has_limit:
            if proc.returncode != 0:
                detail = (proc.stderr or proc.stdout or f"gh api graphql exited {proc.returncode}").strip()
                raise TrackerError(detail)
            if parse_err is not None:
                raise TrackerError(str(parse_err))
        if reset_at is None and reset_epoch is not None:
            reset_at = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(reset_epoch))
        return {
            "remaining": remaining,
            "limit": limit,
            "resetAt": reset_at,
            "resetEpoch": reset_epoch,
            "retryAfter": retry_after,
        }

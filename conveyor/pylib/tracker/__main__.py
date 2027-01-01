# SPDX-License-Identifier: Apache-2.0
"""Package entry point for `python3 -S -c "$PYMOD" pylib.tracker`.

Backs `conveyor/lib/tracker.sh` (`tracker_call`, `tracker_caps`, `tracker_auth_ok`,
`tracker_reach`, `tracker_openissues`) and delegates `detect|capabilities|test` to
`pylib.tracker.cli`.
"""
from __future__ import annotations

import json
import os
import sys
from typing import Any

from ..forge.base import ForgeError
from . import (
    bound_tracker,
    cli,
    get_forge,
    issue_target,
    plan_issues,
    resolve_tracker_config,
    shares_issue_repo,
)
from .auth import AuthError
from .base import TrackerBase, TrackerError, UnsupportedCapabilityError

_USAGE = (
    "usage: python3 -S -c \"$PYMOD\" pylib.tracker <cmd> [args...]\n"
    "  caps | capabilities [--type <type>] [--json]\n"
    "  auth-ok\n"
    "  reach\n"
    "  openissues [--fields <f>] [--label <l>]...\n"
    "  call <op> [<json-args> | -]\n"
    "  detect | test [--config <file>] [--token-stdin] [--json]"
)
_TRACKER_OPS = frozenset({
    "capabilities",
    "auth_status",
    "reach_check",
    "list_issues",
    "get_issue",
    "create_issue",
    "edit_issue",
    "comment_issue",
    "close_issue",
    "reopen_issue",
    "list_labels",
    "create_label",
    "label_events",
    "search_issues",
    "issue_url",
    "edit_history",
    "attach_subissues",
    "rate_limit",
    "stored_bodies",
    "remove_label",
})
_FORGE_OPS = frozenset({
    "repo_slug",
    "repo_url",
    "repo_visibility",
    "pr_list",
    "pr_view",
    "pr_create",
    "pr_edit",
    "pr_merge",
    "merge_commit_allowed",
    "commit_status_get",
    "commit_status_set",
    "ci_state",
    "actions_get",
    "release_create",
})


class _UsageError(ValueError):
    """Raised for invalid bridge CLI arguments (exit 2)."""


def _write_json(payload: Any) -> None:
    sys.stdout.write(json.dumps(payload, sort_keys=True) + "\n")


def _parse_call_kwargs(rest: list[str]) -> dict[str, Any]:
    if not rest:
        return {}
    if len(rest) != 1:
        raise _UsageError("call accepts at most one JSON object argument (or '-' for stdin)")
    raw = sys.stdin.read() if rest[0] == "-" else rest[0]
    try:
        data = json.loads(raw)
    except ValueError as err:
        raise _UsageError(f"call arguments must be valid JSON: {err}") from None
    if not isinstance(data, dict):
        raise _UsageError("call arguments must be a JSON object")
    return data


def _tracker() -> TrackerBase:
    return bound_tracker(os.environ.get("TRACKERTARGET", ""))


def _cmd_caps(args: list[str]) -> int:
    if args:
        return cli.main(["capabilities", *args])
    driver = _tracker()
    _write_json(driver.capabilities())
    return 0


def _cmd_auth_ok(args: list[str]) -> int:
    if args:
        raise _UsageError("auth-ok takes no arguments")
    status = _tracker().auth_status()
    _write_json(status)
    return 0 if status.get("ok") else 1


def _cmd_reach(args: list[str]) -> int:
    if args:
        raise _UsageError("reach takes no arguments")
    result = _tracker().reach_check()
    _write_json(result)
    return 0 if result.get("ok") else 1


def _cmd_openissues(args: list[str]) -> int:
    fields: str | None = None
    labels: list[str] = []
    idx = 0
    while idx < len(args):
        flag = args[idx]
        if flag == "--fields":
            if idx + 1 >= len(args):
                raise _UsageError("--fields requires a value")
            fields = args[idx + 1]
            idx += 2
        elif flag == "--label":
            if idx + 1 >= len(args):
                raise _UsageError("--label requires a value")
            labels.append(args[idx + 1])
            idx += 2
        else:
            raise _UsageError(f"unknown openissues option {flag!r}")
    driver = _tracker()
    if fields is not None:
        from .github import GitHubTracker

        if not isinstance(driver, GitHubTracker):
            raise TrackerError(f"--fields is not supported by {type(driver).__name__}")
        issues = driver.list_issues(state="open", labels=labels or None, fields=fields)
    else:
        issues = driver.list_issues(state="open", labels=labels or None)
    _write_json(issues)
    return 0


def _cmd_call(args: list[str]) -> int:
    if not args:
        raise _UsageError("call requires <op>")
    op, rest = args[0], args[1:]
    kwargs = _parse_call_kwargs(rest)
    if op == "shares_issue_repo":
        result = shares_issue_repo()
    elif op == "issue_target":
        result = issue_target(**kwargs)
    elif op == "plan_issues":
        result = plan_issues(**kwargs)
    elif op == "tracker_type":
        result = resolve_tracker_config()["type"]
    elif op.startswith("forge."):
        name = op[len("forge."):]
        if name not in _FORGE_OPS:
            raise _UsageError(f"unknown forge op {op!r}")
        forge = get_forge()
        if forge is None:
            raise TrackerError("forge is disabled for this project (tracker.forge=none or no Git remotes)")
        result = getattr(forge, name)(**kwargs)
    else:
        if op not in _TRACKER_OPS:
            raise _UsageError(f"unknown tracker op {op!r}")
        driver = _tracker()
        result = getattr(driver, op)(**kwargs)
    _write_json(result)
    return 0


def main(argv: list[str] | None = None) -> int:
    """Entry point for `python3 -S -c "$PYMOD" pylib.tracker`."""
    args = list(sys.argv[1:] if argv is None else argv)
    try:
        if not args or args in (["--help"], ["-h"]):
            sys.stdout.write(_USAGE + "\n")
            return 0
        sub, rest = args[0], args[1:]
        if sub == "caps":
            return _cmd_caps(rest)
        if sub == "auth-ok":
            return _cmd_auth_ok(rest)
        if sub == "reach":
            return _cmd_reach(rest)
        if sub == "openissues":
            return _cmd_openissues(rest)
        if sub == "call":
            return _cmd_call(rest)
        if sub in ("detect", "capabilities", "test"):
            return cli.main(args)
        raise _UsageError(f"unknown tracker bridge command {sub!r}")
    except _UsageError as err:
        sys.stderr.write(f"conveyor: tracker: {err}\n{_USAGE}\n")
        return 2
    except (TrackerError, UnsupportedCapabilityError, ForgeError, AuthError, ValueError, TypeError) as err:
        sys.stderr.write(f"conveyor: tracker: {err}\n")
        return 1


if __name__ == "__main__":
    raise SystemExit(main())

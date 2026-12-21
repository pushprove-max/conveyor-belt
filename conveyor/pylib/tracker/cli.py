# SPDX-License-Identifier: Apache-2.0
"""CLI implementation for `conveyor.sh tracker detect|capabilities|test`.

Runs before lib/paths.sh and lib/records.sh so it works in any checkout (or outside one for
`capabilities --type <type>`) without reading host.json or creating a state folder.
"""
import json
import os
import shutil
import sys
from collections.abc import Mapping
from typing import Any

from .. import local_checkout, nofollow
from ..forge.slug import parse_remote, redact_remote_url
from .auth import AUTH_TYPES, AuthError, list_refs
from .base import TrackerError, capabilities_for

_USAGE = (
    "usage: conveyor.sh tracker detect [--json] [--remote <name>]\n"
    "       conveyor.sh tracker capabilities [--type <github|gitlab|azure-devops|linear|local>] [--json]\n"
    "       conveyor.sh tracker test [--json]\n"
    "       conveyor.sh tracker auth set <ref> --type <github|gitlab|azure-devops|linear|local>"
    " --method <cli|env|token> [--host <host>] [--org <org>] [--env-var <NAME>] [--token-stdin]\n"
    "       conveyor.sh tracker auth list [--json]\n"
    "       conveyor.sh tracker auth remove <ref>"
)
_PROVIDER_CLI = {
    "github": "gh",
    "gitlab": "glab",
    "azure-devops": "az",
}


class _UsageError(ValueError):
    """Raised for invalid CLI arguments (exit 2)."""


def _git_toplevel() -> str | None:
    return local_checkout._run(["git", "rev-parse", "--show-toplevel"])


def _read_pack(root: str | None) -> dict[str, Any]:
    """Read .conveyor/project.json under root, or {} when absent; raise TrackerError if invalid or unsafe."""
    if not root:
        return {}
    try:
        with nofollow.directory(root, ".conveyor") as dir_fd:
            raw = nofollow.read_regular_file(dir_fd, "project.json", local_checkout.PACK_MAX, label="project.json")
    except FileNotFoundError:
        return {}
    except (OSError, ValueError) as err:
        raise TrackerError(f"cannot read .conveyor/project.json: {err}") from None
    try:
        data = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, ValueError) as err:
        raise TrackerError(f".conveyor/project.json is not valid JSON: {err}") from None
    if not isinstance(data, dict):
        raise TrackerError(".conveyor/project.json must be a JSON object")
    return data


def _tracker_block(pack: dict[str, Any]) -> dict[str, Any]:
    raw = pack.get("tracker")
    if raw is None:
        if "tracker" in pack:
            raise TrackerError(".conveyor/project.json tracker must be a JSON object, not null")
        return {"type": "github"}
    if not isinstance(raw, dict):
        raise TrackerError(".conveyor/project.json tracker must be a JSON object")
    tracker_type = raw.get("type", "github")
    if not isinstance(tracker_type, str) or tracker_type not in AUTH_TYPES:
        raise TrackerError(
            f"invalid tracker.type {tracker_type!r} (expected one of {', '.join(AUTH_TYPES)})"
        )
    out = dict(raw)
    out["type"] = tracker_type
    return out


def _default_remote(pack: dict[str, Any]) -> str:
    remote = pack.get("remote")
    if isinstance(remote, str) and remote and not remote.startswith("-") and not local_checkout._has_control(remote):
        return remote
    return "origin"


def _parse_detect_args(args: list[str]) -> tuple[bool, str | None]:
    as_json = False
    remote = None
    idx = 0
    while idx < len(args):
        flag = args[idx]
        if flag == "--json":
            if as_json:
                raise _UsageError("--json may be given only once")
            as_json = True
            idx += 1
        elif flag == "--remote":
            if remote is not None:
                raise _UsageError("--remote may be given only once")
            if idx + 1 >= len(args):
                raise _UsageError("--remote requires a value")
            remote = args[idx + 1]
            if not remote or remote.startswith("-") or local_checkout._has_control(remote):
                raise _UsageError(f"invalid remote name {remote!r}")
            idx += 2
        else:
            raise _UsageError(f"unknown option {flag!r}")
    return as_json, remote


def _cmd_detect(args: list[str]) -> int:
    as_json, remote_opt = _parse_detect_args(args)
    root = _git_toplevel()
    if not root:
        raise TrackerError("not inside a git repository")
    pack = _read_pack(root)
    remote = remote_opt if remote_opt is not None else _default_remote(pack)
    url = local_checkout._run(["git", "-C", root, "remote", "get-url", "--", remote])
    if not url:
        raise TrackerError(f"git remote {remote!r} not found")
    parsed = parse_remote(url)
    if parsed is None:
        raise TrackerError(f"could not parse remote URL for {remote!r}: {redact_remote_url(url)}")
    payload = parsed.to_detect_dict(remote=remote, remote_url=url)
    if as_json:
        sys.stdout.write(json.dumps(payload, indent=2, sort_keys=True) + "\n")
    else:
        sys.stdout.write(
            f"remote: {payload['remote']}\n"
            f"provider: {payload['provider']}\n"
            f"host: {payload['host']}\n"
            f"slug: {payload['slug']}\n"
            f"tracker.type: {payload['tracker']['type']}\n"
            f"forge.mode: {payload['forge']['mode']}\n"
        )
    return 0


def _parse_capabilities_args(args: list[str]) -> tuple[bool, str | None]:
    as_json = False
    tracker_type = None
    idx = 0
    while idx < len(args):
        flag = args[idx]
        if flag == "--json":
            if as_json:
                raise _UsageError("--json may be given only once")
            as_json = True
            idx += 1
        elif flag == "--type":
            if tracker_type is not None:
                raise _UsageError("--type may be given only once")
            if idx + 1 >= len(args):
                raise _UsageError("--type requires a value")
            tracker_type = args[idx + 1]
            idx += 2
        else:
            raise _UsageError(f"unknown option {flag!r}")
    if tracker_type is not None and tracker_type not in AUTH_TYPES:
        raise _UsageError(f"invalid tracker type {tracker_type!r} (expected one of {', '.join(AUTH_TYPES)})")
    return as_json, tracker_type


def _cmd_capabilities(args: list[str]) -> int:
    as_json, type_opt = _parse_capabilities_args(args)
    if type_opt is not None:
        tracker_type = type_opt
        caps = capabilities_for(tracker_type)
    else:
        pack = _read_pack(_git_toplevel())
        tracker = _tracker_block(pack)
        tracker_type = tracker["type"]
        if tracker_type in ("github", "gitlab", "azure-devops", "linear"):
            from . import get_tracker

            caps = get_tracker(tracker).capabilities()
        else:
            caps = capabilities_for(tracker_type)
    if as_json:
        sys.stdout.write(json.dumps({"type": tracker_type, "capabilities": caps}, indent=2, sort_keys=True) + "\n")
    else:
        sys.stdout.write(f"tracker: {tracker_type}\n")
        for key, value in caps.items():
            sys.stdout.write(f"  {key}: {'yes' if value else 'no'}\n")
    return 0


def _check_cli(tracker_type: str) -> dict[str, Any]:
    cli = _PROVIDER_CLI.get(tracker_type)
    if cli is None:
        return {
            "name": "auth",
            "ok": False,
            "method": "cli",
            "detail": f"no default CLI for {tracker_type}; configure tracker.authRef",
        }
    found = shutil.which(cli)
    if found:
        return {"name": "auth", "ok": True, "method": "cli", "detail": f"found {cli} CLI"}
    return {
        "name": "auth",
        "ok": False,
        "method": "cli",
        "detail": f"{cli} CLI not found on PATH; install {cli} or configure tracker.authRef",
    }


def _check_auth_ref(tracker_type: str, auth_ref: str) -> dict[str, Any]:
    entries = {item["ref"]: item for item in list_refs()}
    entry = entries.get(auth_ref)
    if entry is None:
        return {
            "name": "auth",
            "ok": False,
            "authRef": auth_ref,
            "detail": (
                f"authRef {auth_ref!r} not found in tracker-auth.json; "
                f"run conveyor.sh tracker auth set {auth_ref} --type {tracker_type} --method <cli|env|token>"
            ),
        }
    if entry["type"] != tracker_type:
        return {
            "name": "auth",
            "ok": False,
            "authRef": auth_ref,
            "detail": f"authRef {auth_ref!r} is for type {entry['type']!r}, expected {tracker_type!r}",
        }
    method = entry["method"]
    if method == "token":
        return {
            "name": "auth",
            "ok": True,
            "authRef": auth_ref,
            "method": "token",
            "detail": f"token configured ({entry['token']})",
        }
    if method == "env":
        env_var = entry["envVar"]
        if os.environ.get(env_var):
            return {
                "name": "auth",
                "ok": True,
                "authRef": auth_ref,
                "method": "env",
                "detail": f"env var {env_var} is set",
            }
        return {
            "name": "auth",
            "ok": False,
            "authRef": auth_ref,
            "method": "env",
            "detail": f"env var {env_var} is not set",
        }
    return {**_check_cli(tracker_type), "authRef": auth_ref}


def _local_reach(tracker: dict[str, Any], root: str | None) -> list[dict[str, Any]]:
    from . import get_tracker

    reach = get_tracker(tracker, repo_root=root).reach_check()
    return reach.get("checks", [])


def _driver_reach(
    tracker: dict[str, Any],
    root: str | None,
    *,
    include_auth: bool,
    remote: str | None = None,
    env: Mapping[str, str] | None = None,
) -> tuple[str | None, str | None, str | None, list[dict[str, Any]]]:
    from . import get_tracker

    cfg = tracker if remote is None or "remote" in tracker else {**tracker, "remote": remote}
    reach = get_tracker(cfg, repo_root=root, env=env).reach_check()
    items = reach.get("checks", [])
    if not include_auth:
        items = [item for item in items if item.get("name") != "auth" or not item.get("ok")]
    return (
        reach.get("host") or tracker.get("host"),
        reach.get("repo") or tracker.get("repo"),
        reach.get("visibility"),
        items,
    )


def _run_test_checks(
    tracker: dict[str, Any], root: str | None, *, remote: str | None = None
) -> tuple[str | None, str | None, str | None, list[dict[str, Any]]]:
    tracker_type = tracker["type"]
    auth_ref = tracker.get("authRef")
    checks: list[dict[str, Any]] = [{"name": "config", "ok": True, "detail": f"tracker type {tracker_type}"}]
    resolved_host = tracker.get("host")
    resolved_repo = tracker.get("repo")
    visibility: str | None = None
    if tracker_type == "local":
        checks.extend(_local_reach(tracker, root))
    elif "authRef" in tracker:
        if not isinstance(auth_ref, str) or not auth_ref:
            raise TrackerError("invalid tracker.authRef: expected a non-empty string")
        auth_check = _check_auth_ref(tracker_type, auth_ref)
        checks.append(auth_check)
        if auth_check["ok"] and (
            (tracker_type == "github" and auth_check.get("method") == "cli")
            or tracker_type == "azure-devops"
        ):
            resolved_host, resolved_repo, visibility, extra = _driver_reach(
                tracker, root, include_auth=False, remote=remote
            )
            checks.extend(extra)
        elif tracker_type in ("gitlab", "linear") and auth_check["ok"]:
            resolved_host, resolved_repo, visibility, extra = _driver_reach(
                tracker, root, include_auth=True, remote=remote
            )
            for item in extra:
                if item.get("name") == "auth":
                    if not item["ok"]:
                        checks[-1] = {**item, "authRef": auth_ref}
                else:
                    checks.append(item)
    elif tracker_type in ("github", "gitlab", "azure-devops", "linear"):
        resolved_host, resolved_repo, visibility, extra = _driver_reach(
            tracker, root, include_auth=True, remote=remote
        )
        checks.extend(extra)
    else:
        checks.append(_check_cli(tracker_type))
    return resolved_host, resolved_repo, visibility, checks


def _cmd_test(args: list[str]) -> int:
    if args == ["--json"]:
        as_json = True
    elif not args:
        as_json = False
    else:
        raise _UsageError("tracker test accepts only optional --json")
    root = _git_toplevel()
    pack = _read_pack(root)
    tracker = _tracker_block(pack)
    tracker_type = tracker["type"]
    resolved_host, resolved_repo, visibility, checks = _run_test_checks(
        tracker, root, remote=_default_remote(pack)
    )
    ok = all(item["ok"] for item in checks)
    payload: dict[str, Any] = {
        "ok": ok,
        "type": tracker_type,
        "host": resolved_host,
        "repo": resolved_repo,
        "authRef": tracker.get("authRef"),
        "checks": checks,
    }
    if visibility is not None:
        payload["visibility"] = visibility
    if as_json:
        sys.stdout.write(json.dumps(payload, indent=2, sort_keys=True) + "\n")
    else:
        status = "ok" if ok else "failed"
        sys.stdout.write(f"tracker test ({tracker_type}): {status}\n")
        for item in checks:
            mark = "ok" if item["ok"] else "fail"
            sys.stdout.write(f"  {mark} {item['name']}: {item['detail']}\n")
    return 0 if ok else 1


def main(argv=None) -> int:
    """CLI entry point for `conveyor.sh tracker detect|capabilities|test`."""
    args = list(sys.argv[1:] if argv is None else argv)
    try:
        if not args or args in (["--help"], ["-h"]):
            sys.stdout.write(_USAGE + "\n")
            return 0
        sub, rest = args[0], args[1:]
        if rest in (["--help"], ["-h"]):
            sys.stdout.write(_USAGE + "\n")
            return 0
        if sub == "detect":
            return _cmd_detect(rest)
        if sub == "capabilities":
            return _cmd_capabilities(rest)
        if sub == "test":
            return _cmd_test(rest)
        raise _UsageError(f"unknown tracker subcommand {sub!r}")
    except _UsageError as err:
        sys.stderr.write(f"conveyor: tracker: {err}\n{_USAGE}\n")
        return 2
    except (TrackerError, AuthError) as err:
        sys.stderr.write(f"conveyor: tracker: {err}\n")
        return 1


if __name__ == "__main__":
    raise SystemExit(main())

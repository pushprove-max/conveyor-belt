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
from ..forge import github as forge_github
from ..forge.slug import parse_remote, redact_remote_url
from .auth import (
    AUTH_TYPES,
    TOKEN_HOST_ENV,
    AuthError,
    _read_token_stdin,
    get_ref,
    list_refs,
)
from .base import TrackerError, capabilities_for

_USAGE = (
    "usage: conveyor.sh tracker detect [--json] [--remote <name>]\n"
    "       conveyor.sh tracker capabilities [--type <github|gitlab|azure-devops|linear|local>] [--json]\n"
    "       conveyor.sh tracker test [--config <file>] [--token-stdin] [--json]\n"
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


def _validate_tracker_block(raw: Any, label: str) -> dict[str, Any]:
    if not isinstance(raw, dict):
        raise TrackerError(f"{label} must be a JSON object")
    tracker_type = raw.get("type", "github")
    if not isinstance(tracker_type, str) or tracker_type not in AUTH_TYPES:
        raise TrackerError(
            f"invalid tracker.type {tracker_type!r} (expected one of {', '.join(AUTH_TYPES)})"
        )
    out = dict(raw)
    out["type"] = tracker_type
    return out


def _tracker_block(pack: dict[str, Any]) -> dict[str, Any]:
    raw = pack.get("tracker")
    if raw is None:
        if "tracker" in pack:
            raise TrackerError(".conveyor/project.json tracker must be a JSON object, not null")
        return {"type": "github"}
    return _validate_tracker_block(raw, ".conveyor/project.json tracker")


def _read_config_file(path: str) -> dict[str, Any]:
    """Read an unsaved tracker config JSON object from path without following symlinks."""
    abs_path = os.path.abspath(path)
    folder, name = os.path.split(abs_path)
    try:
        with nofollow.directory(folder) as dir_fd:
            raw = nofollow.read_regular_file(dir_fd, name, local_checkout.PACK_MAX, label=path)
    except FileNotFoundError:
        raise TrackerError(f"config file not found: {path}") from None
    except (OSError, ValueError) as err:
        raise TrackerError(f"cannot read config file {path}: {err}") from None
    try:
        data = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, ValueError) as err:
        raise TrackerError(f"config file {path} is not valid JSON: {err}") from None
    return _validate_tracker_block(data, f"config file {path}")


def _redact_secret(text: str, token: str | None) -> str:
    if not token or not text:
        return text
    return text.replace(token, "[redacted]")


def _redact_checks(checks: list[dict[str, Any]], token: str | None) -> list[dict[str, Any]]:
    if not token:
        return checks
    out: list[dict[str, Any]] = []
    for item in checks:
        if isinstance(item, dict) and isinstance(item.get("detail"), str):
            out.append({**item, "detail": _redact_secret(item["detail"], token)})
        else:
            out.append(item)
    return out


def _token_env(
    tracker: Mapping[str, Any],
    token: str,
    base_env: Mapping[str, str] | None = None,
) -> dict[str, str]:
    """Return a copy of base_env with unsaved credentials scoped to tracker's type and host."""
    env = dict(os.environ if base_env is None else base_env)
    env.pop(TOKEN_HOST_ENV, None)
    tracker_type = tracker.get("type", "github")
    host = tracker.get("host")
    clean_host = host.strip() if isinstance(host, str) and host.strip() else ""
    if tracker_type == "github":
        try:
            resolved = forge_github.resolve_host(clean_host or None, env)
        except (TypeError, ValueError) as err:
            raise TrackerError(str(err)) from None
        env = forge_github.gh_env(resolved, env)
        env.pop("GH_TOKEN", None)
        env.pop("GH_ENTERPRISE_TOKEN", None)
        if resolved != forge_github.DEFAULT_GITHUB_HOST:
            env["GH_ENTERPRISE_TOKEN"] = token
        else:
            env["GH_TOKEN"] = token
    elif tracker_type == "gitlab":
        env["GITLAB_TOKEN"] = token
    elif tracker_type == "azure-devops":
        env["AZDO_PAT"] = token
        if clean_host:
            env[TOKEN_HOST_ENV] = clean_host
    elif tracker_type == "linear":
        env["LINEAR_API_KEY"] = token
        if clean_host:
            env[TOKEN_HOST_ENV] = clean_host
    return env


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


def _check_auth_ref(
    tracker_type: str, auth_ref: str, *, env: Mapping[str, str] | None = None
) -> dict[str, Any]:
    environ = os.environ if env is None else env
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
        if environ.get(env_var):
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
    auth_only: bool = False,
) -> tuple[str | None, str | None, str | None, list[dict[str, Any]]]:
    from . import get_tracker

    cfg = tracker if remote is None or "remote" in tracker else {**tracker, "remote": remote}
    drv = get_tracker(cfg, repo_root=root, env=env)
    if auth_only:
        auth = drv.auth_status()
        items = [{"name": "auth", **auth}] if (include_auth or not auth["ok"]) else []
        return (
            getattr(drv, "host", None) or tracker.get("host"),
            tracker.get("repo"),
            None,
            items,
        )
    reach = drv.reach_check()
    items = reach.get("checks", [])
    if not include_auth:
        items = [item for item in items if item.get("name") != "auth" or not item.get("ok")]
    return (
        reach.get("host") or tracker.get("host"),
        reach.get("repo") or tracker.get("repo"),
        reach.get("visibility"),
        items,
    )


def _github_auth_driver_env(
    tracker: Mapping[str, Any], auth_ref: str, method: str, env: Mapping[str, str]
) -> tuple[dict[str, str] | None, str | None, dict[str, Any] | None]:
    """Resolve a GitHub env/token authRef into a scoped driver env, secret to redact, or failure check."""
    try:
        entry = get_ref(auth_ref)
    except AuthError as err:
        return None, None, {"name": "auth", "ok": False, "authRef": auth_ref, "method": method, "detail": str(err)}
    entry_host = entry.get("host")
    if entry_host is not None:
        try:
            target_host = forge_github.resolve_host(tracker.get("host"), env)
            allowed_host = forge_github.validate_host(entry_host)
        except (TypeError, ValueError) as err:
            return None, None, {"name": "auth", "ok": False, "authRef": auth_ref, "method": method, "detail": str(err)}
        if allowed_host != target_host:
            return (
                None,
                None,
                {
                    "name": "auth",
                    "ok": False,
                    "authRef": auth_ref,
                    "method": method,
                    "detail": f"authRef {auth_ref!r} is scoped to {allowed_host!r}, not {target_host!r}",
                },
            )
    if method == "token":
        tok = entry.get("token", "")
    else:
        env_var = entry.get("envVar", "")
        tok = env.get(env_var, "") if isinstance(env_var, str) else ""
    if not tok:
        return (
            None,
            None,
            {
                "name": "auth",
                "ok": False,
                "authRef": auth_ref,
                "method": method,
                "detail": f"authRef {auth_ref!r} resolved an empty token",
            },
        )
    return _token_env(tracker, tok, base_env=env), tok, None


def _redact_reach(
    host: str | None,
    repo: str | None,
    visibility: str | None,
    extra: list[dict[str, Any]],
    secret: str,
) -> tuple[str | None, str | None, str | None, list[dict[str, Any]]]:
    return (
        _redact_secret(host, secret) if isinstance(host, str) else host,
        _redact_secret(repo, secret) if isinstance(repo, str) else repo,
        _redact_secret(visibility, secret) if isinstance(visibility, str) else visibility,
        _redact_checks(extra, secret),
    )


def _run_auth_ref_driver_checks(
    tracker: dict[str, Any],
    root: str | None,
    auth_ref: str,
    auth_check: dict[str, Any],
    checks: list[dict[str, Any]],
    *,
    remote: str | None,
    env: Mapping[str, str] | None,
    auth_only: bool = False,
) -> tuple[str | None, str | None, str | None]:
    tracker_type = tracker["type"]
    driver_env: Mapping[str, str] | None = env
    gh_secret: str | None = None
    if tracker_type == "github" and auth_check.get("method") in ("env", "token"):
        environ = os.environ if env is None else env
        driver_env, gh_secret, fail_check = _github_auth_driver_env(
            tracker, auth_ref, auth_check["method"], environ
        )
        if fail_check is not None or driver_env is None:
            checks[-1] = fail_check or {
                "name": "auth",
                "ok": False,
                "authRef": auth_ref,
                "detail": "could not resolve GitHub authRef token",
            }
            return tracker.get("host"), tracker.get("repo"), None
    include_auth = tracker_type in ("gitlab", "linear")
    try:
        if auth_only:
            resolved_host, resolved_repo, visibility, extra = _driver_reach(
                tracker, root, include_auth=include_auth, remote=remote, env=driver_env, auth_only=True
            )
        else:
            resolved_host, resolved_repo, visibility, extra = _driver_reach(
                tracker, root, include_auth=include_auth, remote=remote, env=driver_env
            )
    except (TrackerError, AuthError) as err:
        if gh_secret:
            raise type(err)(_redact_secret(str(err), gh_secret)) from None
        raise
    if gh_secret:
        resolved_host, resolved_repo, visibility, extra = _redact_reach(
            resolved_host, resolved_repo, visibility, extra, gh_secret
        )
    for item in extra:
        if item.get("name") == "auth":
            if not item["ok"]:
                checks[-1] = {**item, "authRef": auth_ref}
        else:
            checks.append(item)
    return resolved_host, resolved_repo, visibility


def _run_test_checks(
    tracker: dict[str, Any],
    root: str | None,
    *,
    remote: str | None = None,
    env: Mapping[str, str] | None = None,
    auth_only: bool = False,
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
        auth_check = _check_auth_ref(tracker_type, auth_ref, env=env)
        checks.append(auth_check)
        use_driver = auth_check["ok"] and tracker_type in ("github", "gitlab", "azure-devops", "linear")
        if use_driver:
            if auth_only:
                resolved_host, resolved_repo, visibility = _run_auth_ref_driver_checks(
                    tracker, root, auth_ref, auth_check, checks, remote=remote, env=env, auth_only=True
                )
            else:
                resolved_host, resolved_repo, visibility = _run_auth_ref_driver_checks(
                    tracker, root, auth_ref, auth_check, checks, remote=remote, env=env
                )
    elif tracker_type in ("github", "gitlab", "azure-devops", "linear"):
        if auth_only:
            resolved_host, resolved_repo, visibility, extra = _driver_reach(
                tracker, root, include_auth=True, remote=remote, env=env, auth_only=True
            )
        else:
            resolved_host, resolved_repo, visibility, extra = _driver_reach(
                tracker, root, include_auth=True, remote=remote, env=env
            )
        checks.extend(extra)
    else:
        checks.append(_check_cli(tracker_type))
    return resolved_host, resolved_repo, visibility, checks


def _take_config_path(args: list[str], idx: int) -> tuple[str, int]:
    if idx + 1 >= len(args):
        raise _UsageError("--config requires a file path")
    config_path = args[idx + 1]
    if not config_path or config_path.startswith("-") or local_checkout._has_control(config_path):
        raise _UsageError(f"invalid config path {config_path!r}")
    return config_path, idx + 2


def _parse_test_args(args: list[str]) -> tuple[bool, str | None, bool]:
    as_json = False
    config_path: str | None = None
    token_stdin = False
    idx = 0
    while idx < len(args):
        flag = args[idx]
        if flag == "--token":
            raise _UsageError("--token is not accepted on the command line; pass --token-stdin instead")
        if flag == "--json":
            if as_json:
                raise _UsageError("--json may be given only once")
            as_json = True
            idx += 1
        elif flag == "--token-stdin":
            if token_stdin:
                raise _UsageError("--token-stdin may be given only once")
            token_stdin = True
            idx += 1
        elif flag == "--config":
            if config_path is not None:
                raise _UsageError("--config may be given only once")
            config_path, idx = _take_config_path(args, idx)
        else:
            raise _UsageError(f"unknown option {flag!r}")
    return as_json, config_path, token_stdin


def _cmd_test(args: list[str]) -> int:
    as_json, config_path, token_stdin = _parse_test_args(args)
    root = _git_toplevel()
    pack = _read_pack(root)
    tracker = _read_config_file(config_path) if config_path is not None else _tracker_block(pack)
    tracker_type = tracker["type"]
    token: str | None = None
    if token_stdin:
        if tracker_type == "local":
            raise TrackerError("--token-stdin is not supported for tracker type 'local'")
        token = _read_token_stdin()
        test_tracker = {k: v for k, v in tracker.items() if k != "authRef"}
        env = _token_env(test_tracker, token)
    else:
        test_tracker = tracker
        env = dict(os.environ)
        env.pop(TOKEN_HOST_ENV, None)
    try:
        resolved_host, resolved_repo, visibility, checks = _run_test_checks(
            test_tracker, root, remote=_default_remote(pack), env=env
        )
    except (TrackerError, AuthError) as err:
        if token is not None:
            raise type(err)(_redact_secret(str(err), token)) from None
        raise
    if token is not None:
        resolved_host, resolved_repo, visibility, checks = _redact_reach(
            resolved_host, resolved_repo, visibility, checks, token
        )
    ok = all(item["ok"] for item in checks)
    payload: dict[str, Any] = {
        "ok": ok,
        "type": tracker_type,
        "host": resolved_host,
        "repo": resolved_repo,
        "authRef": None if token is not None else tracker.get("authRef"),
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

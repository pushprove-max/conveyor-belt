# SPDX-License-Identifier: Apache-2.0
"""Tracker factory resolution and lazy contract re-exports for Conveyor issue trackers.

Submodules are imported lazily so `runpy.run_module('pylib.tracker.auth')` and
`runpy.run_module('pylib.tracker.cli')` never trigger runpy's pre-import RuntimeWarning.
"""
from __future__ import annotations

from collections.abc import Callable, Mapping
from typing import TYPE_CHECKING, Any

if TYPE_CHECKING:
    from ..forge.base import ForgeBase
    from .base import TrackerBase

__all__ = [
    "CAPABILITY_KEYS",
    "TRACKER_TYPES",
    "TrackerBase",
    "TrackerError",
    "UnsupportedCapabilityError",
    "capabilities_for",
    "get_forge",
    "get_tracker",
    "resolve_tracker_config",
]

_BASE_EXPORTS = frozenset({
    "CAPABILITY_KEYS",
    "TRACKER_TYPES",
    "TrackerBase",
    "TrackerError",
    "UnsupportedCapabilityError",
    "capabilities_for",
})


def __getattr__(name: str) -> Any:
    if name in _BASE_EXPORTS:
        from . import base

        return getattr(base, name)
    raise AttributeError(f"module {__name__!r} has no attribute {name!r}")


def _resolve_host_repo_config(
    out: dict[str, Any],
    env: Mapping[str, str] | None,
    resolve_host: Callable[[str | None, Mapping[str, str] | None], str],
    validate_repo: Callable[[str | None], str],
) -> None:
    from .base import TrackerError

    raw_host = out.get("host")
    if raw_host is not None and not isinstance(raw_host, str):
        raise TrackerError(f"invalid tracker.host {raw_host!r}: expected a hostname string")
    try:
        out["host"] = resolve_host(raw_host, env)
    except ValueError as err:
        raise TrackerError(str(err)) from None
    raw_repo = out.get("repo")
    if raw_repo is not None and raw_repo != "":
        try:
            out["repo"] = validate_repo(raw_repo)
        except ValueError as err:
            raise TrackerError(str(err)) from None


def _resolve_azdo_config(out: dict[str, Any]) -> None:
    from .azdo import parse_base_url, resolve_state_map, validate_markdown_fields
    from .azdo_config import _validate_segment
    from .base import TrackerError

    raw_host = out.get("host")
    if raw_host is not None and not isinstance(raw_host, str):
        raise TrackerError(f"invalid tracker.host {raw_host!r}: expected a hostname or URL string")
    try:
        display_host, base_url = parse_base_url(raw_host)
        out["host"] = base_url if base_url.startswith("http://") else display_host
        if out.get("repo"):
            out["repo"] = _validate_segment(out["repo"], "repo")
        if "stateMap" in out:
            out["stateMap"] = resolve_state_map(out.get("stateMap")).to_dict()
        if "markdownFields" in out:
            out["markdownFields"] = list(validate_markdown_fields(out.get("markdownFields")))
    except (ValueError, TypeError) as err:
        raise TrackerError(str(err)) from None
    raw_auth_ref = out.get("authRef")
    if raw_auth_ref is not None and (not isinstance(raw_auth_ref, str) or not raw_auth_ref.strip()):
        raise TrackerError("invalid tracker.authRef: expected a non-empty string")


def _resolve_linear_config(out: dict[str, Any]) -> None:
    from .base import TrackerError
    from .linear_config import (
        parse_linear_endpoint,
        resolve_state_map,
        validate_forge_mode,
        validate_opt_text,
    )

    raw_host = out.get("host")
    if raw_host is not None and not isinstance(raw_host, str):
        raise TrackerError(f"invalid tracker.host {raw_host!r}: expected a hostname or URL string")
    try:
        display_host, base_url, _graphql_url = parse_linear_endpoint(raw_host)
        out["host"] = base_url if base_url.startswith("http://") else display_host
        for key in ("team", "project", "authRef"):
            if key in out:
                out[key] = validate_opt_text(out.get(key), f"tracker.{key}")
        if "stateMap" in out:
            out["stateMap"] = resolve_state_map(out.get("stateMap"))
        if "forge" in out:
            out["forge"] = validate_forge_mode(out.get("forge"))
    except (ValueError, TypeError) as err:
        raise TrackerError(str(err)) from None
    raw_sp = out.get("syncPriority")
    if raw_sp is not None and not isinstance(raw_sp, bool):
        raise TrackerError(f"invalid tracker.syncPriority {raw_sp!r}: expected a boolean")


def _build_linear_tracker(
    cfg: Mapping[str, Any],
    pack: Mapping[str, Any],
    config: Mapping[str, Any] | None,
    env: Mapping[str, str] | None,
) -> TrackerBase:
    from .base import TrackerError
    from .linear import LinearTracker

    raw_owners = pack.get("owners") if config is None else config.get("owners")
    owners = [x for x in raw_owners if isinstance(x, str)] if isinstance(raw_owners, list) else None
    try:
        return LinearTracker(
            host=cfg.get("host"),
            team=cfg.get("team"),
            project=cfg.get("project"),
            remote=cfg.get("remote", "origin"),
            state_map=cfg.get("stateMap"),
            sync_priority=cfg.get("syncPriority", True),
            forge_mode=cfg.get("forge"),
            auth_ref=cfg.get("authRef"),
            owners=owners,
            repo_root=cfg.get("repoRoot"),
            env=env,
        )
    except (ValueError, TypeError) as err:
        raise TrackerError(str(err)) from None


def _resolve_jira_config(out: dict[str, Any]) -> None:
    from .base import TrackerError
    from .jira import (
        parse_jira_endpoint,
        resolve_state_map,
        validate_forge_mode,
        validate_opt_text,
        validate_project_key,
        validate_queue_filter,
    )

    raw_host = out.get("host")
    if raw_host is not None and not isinstance(raw_host, str):
        raise TrackerError(f"invalid tracker.host {raw_host!r}: expected a hostname or URL string")
    try:
        display_host, base_url, _is_cloud = parse_jira_endpoint(raw_host)
        out["host"] = base_url if base_url.startswith("http://") else display_host
        out["project"] = validate_project_key(out.get("project"))
        if "queueFilter" in out:
            _kind, clean_qf = validate_queue_filter(out.get("queueFilter"))
            if clean_qf is None:
                out.pop("queueFilter", None)
            else:
                out["queueFilter"] = clean_qf
        if "authRef" in out:
            out["authRef"] = validate_opt_text(out.get("authRef"), "tracker.authRef")
        if "stateMap" in out:
            out["stateMap"] = resolve_state_map(out.get("stateMap"))
        if "forge" in out:
            out["forge"] = validate_forge_mode(out.get("forge"))
    except (ValueError, TypeError) as err:
        raise TrackerError(str(err)) from None


def _build_jira_tracker(
    cfg: Mapping[str, Any],
    pack: Mapping[str, Any],
    config: Mapping[str, Any] | None,
    env: Mapping[str, str] | None,
) -> TrackerBase:
    from .base import TrackerError
    from .jira import JiraTracker

    raw_owners = pack.get("owners") if config is None else config.get("owners")
    owners = [x for x in raw_owners if isinstance(x, str)] if isinstance(raw_owners, list) else None
    try:
        return JiraTracker(
            host=cfg.get("host"),
            project=cfg.get("project"),
            queue_filter=cfg.get("queueFilter"),
            remote=cfg.get("remote", "origin"),
            state_map=cfg.get("stateMap"),
            forge_mode=cfg.get("forge"),
            auth_ref=cfg.get("authRef"),
            owners=owners,
            repo_root=cfg.get("repoRoot"),
            env=env,
        )
    except (ValueError, TypeError) as err:
        raise TrackerError(str(err)) from None


def _resolve_with_pack(
    config: Mapping[str, Any] | None = None,
    *,
    repo_root: str | None = None,
    env: Mapping[str, str] | None = None,
) -> tuple[dict[str, Any], dict[str, Any]]:
    from . import cli
    from .base import TRACKER_TYPES, TrackerError

    root = repo_root if repo_root is not None else cli._git_toplevel()
    pack = cli._read_pack(root) if config is None else {}
    raw = cli._tracker_block(pack) if config is None else dict(config)
    tracker_type = raw.get("type", "github")
    if not isinstance(tracker_type, str) or tracker_type not in TRACKER_TYPES:
        raise TrackerError(
            f"invalid tracker.type {tracker_type!r} (expected one of {', '.join(TRACKER_TYPES)})"
        )
    out = dict(raw)
    out["type"] = tracker_type
    if "remote" not in out:
        out["remote"] = cli._default_remote(pack)
    if tracker_type == "github":
        from ..forge.github import resolve_host, validate_repo

        _resolve_host_repo_config(out, env, resolve_host, validate_repo)
    elif tracker_type == "gitlab":
        from ..forge.gitlab import resolve_host, validate_repo

        _resolve_host_repo_config(out, env, resolve_host, validate_repo)
    elif tracker_type == "azure-devops":
        _resolve_azdo_config(out)
    elif tracker_type == "linear":
        _resolve_linear_config(out)
    elif tracker_type == "jira":
        _resolve_jira_config(out)
    elif tracker_type == "local":
        from .local import (
            DEFAULT_REPO_PATH,
            DEFAULT_STATE_SUBDIR,
            validate_rel_dir,
            validate_storage,
        )

        out["storage"] = validate_storage(out.get("storage"))
        default_rel = DEFAULT_STATE_SUBDIR if out["storage"] == "state" else DEFAULT_REPO_PATH
        out["path"] = validate_rel_dir(out.get("path"), default_rel)
    out["repoRoot"] = root
    return out, pack


def _auth_ref(cfg: Mapping[str, Any]) -> str | None:
    from .base import TrackerError

    auth_ref = cfg.get("authRef")
    if auth_ref is not None and (not isinstance(auth_ref, str) or not auth_ref):
        raise TrackerError("invalid tracker.authRef: expected a non-empty string")
    return auth_ref


def resolve_tracker_config(
    config: Mapping[str, Any] | None = None,
    *,
    repo_root: str | None = None,
    env: Mapping[str, str] | None = None,
) -> dict[str, Any]:
    """Resolve effective tracker settings from explicit config or `.conveyor/project.json`."""
    return _resolve_with_pack(config, repo_root=repo_root, env=env)[0]


def get_tracker(
    config: Mapping[str, Any] | None = None,
    *,
    repo_root: str | None = None,
    env: Mapping[str, str] | None = None,
) -> TrackerBase:
    """Instantiate the active tracker driver for the project or explicit config."""
    cfg, pack = _resolve_with_pack(config, repo_root=repo_root, env=env)
    return _driver(cfg, pack, config, env)


def _driver(
    cfg: Mapping[str, Any],
    pack: Mapping[str, Any],
    config: Mapping[str, Any] | None = None,
    env: Mapping[str, str] | None = None,
) -> TrackerBase:
    """Instantiate the driver of settings that _resolve_with_pack() gave, with no other read of the pack."""
    from .base import TrackerError

    tracker_type = cfg["type"]
    if tracker_type == "github":
        from .github import GitHubTracker

        return GitHubTracker(
            host=cfg["host"],
            repo=cfg.get("repo"),
            remote=cfg.get("remote", "origin"),
            auth_ref=_auth_ref(cfg),
            repo_root=cfg.get("repoRoot"),
            env=env,
        )
    if tracker_type == "gitlab":
        from .gitlab import GitLabTracker

        raw_wi = cfg.get("useWorkItems", True)
        if not isinstance(raw_wi, bool):
            raise TrackerError(f"invalid tracker.useWorkItems {raw_wi!r}: expected a boolean")
        raw_owners = pack.get("owners") if config is None else config.get("owners")
        owners = raw_owners if isinstance(raw_owners, list) else None
        return GitLabTracker(
            host=cfg["host"],
            repo=cfg.get("repo"),
            remote=cfg.get("remote", "origin"),
            auth_ref=_auth_ref(cfg),
            use_work_items=raw_wi,
            owners=owners,
            repo_root=cfg.get("repoRoot"),
            env=env,
        )
    if tracker_type == "azure-devops":
        from .azdo import AzdoTracker

        owners = None
        if config is None:
            raw_owners = pack.get("owners")
            if isinstance(raw_owners, list):
                owners = [x for x in raw_owners if isinstance(x, str)]
        try:
            return AzdoTracker(
                host=cfg.get("host"),
                org=cfg.get("org"),
                project=cfg.get("project"),
                repo=cfg.get("repo"),
                remote=cfg.get("remote", "origin"),
                repo_root=cfg.get("repoRoot"),
                work_item_type=cfg.get("workItemType"),
                area_path=cfg.get("areaPath"),
                state_map=cfg.get("stateMap"),
                markdown_fields=cfg.get("markdownFields"),
                auth_ref=cfg.get("authRef"),
                owners=owners,
                env=env,
            )
        except (ValueError, TypeError) as err:
            raise TrackerError(str(err)) from None
    if tracker_type == "linear":
        return _build_linear_tracker(cfg, pack, config, env)
    if tracker_type == "jira":
        return _build_jira_tracker(cfg, pack, config, env)
    if tracker_type == "local":
        from .local import LocalTracker

        return LocalTracker(
            storage=cfg.get("storage"),
            path=cfg.get("path"),
            visibility=cfg.get("visibility"),
            repo_root=cfg.get("repoRoot"),
            env=env,
        )
    raise TrackerError(f"tracker driver for {tracker_type!r} is not implemented yet")


def shares_issue_repo() -> bool:
    """A numeric closing reference must target the tracker's own repository."""
    from .pairing import UnrecognizedRemote, resolve_paired_forge

    cfg = resolve_tracker_config()
    if cfg["type"] not in ("github", "gitlab") or cfg.get("forge") == "none":
        return False
    try:
        _, parsed = resolve_paired_forge(cfg["remote"], cfg["repoRoot"], tracker_type=cfg["type"], tracker_host=cfg["host"])
    except UnrecognizedRemote:
        return False
    return (parsed is not None and parsed.provider == cfg["type"] and parsed.host == cfg["host"]
            and (not cfg.get("repo") or parsed.repo == cfg["repo"].lower()))


def issue_target(*, check: bool = False) -> str:
    """Name the place that holds the active tracker's issues, as `<type>:<place>`.

    A plan keeps it, so a write after the project changed its tracker is refused, not sent to another place. In Linear
    and Azure DevOps it ends in `#<project or area path>`, where new issues go (tracker_holder(), lib/tracker.sh).
    Linear is read once, for the ids of its workspace, team and project (LinearPlanCalls.place()). No other tracker is
    read, unless check is set: then the tracker must answer for the place (check_place()).
    """
    cfg, pack = _resolve_with_pack()
    return _target(cfg, _driver(cfg, pack), check)


def bound_tracker(target: str) -> TrackerBase:
    """Return the active driver, or raise TrackerError when the project no longer keeps its issues at target.

    target is TRACKERTARGET (_tracker_type(), lib/tracker.sh): "" for any place, "github", a target of issue_target(),
    or its part before the `#` for work on an issue that is there already. One read of the pack gives the check and the
    driver, so no tracker saved in between gets the call. Linear's ids are checked in the call itself (bound).
    """
    from .base import PLACE_CHANGED, TrackerError

    cfg, pack = _resolve_with_pack()
    tracker: Any = _driver(cfg, pack)
    kind = cfg["type"]
    if not target:
        return tracker
    if kind == "github":
        same = target == kind
    elif kind == "linear":
        holder, mark, project = target.partition("#")
        head, *ids = holder.rsplit("/", 2)
        same = head == f"{kind}:{cfg['host']}" and len(ids) == 2
        if same:
            tracker.bound = (*ids, project if mark else None)
    else:
        now = _target(cfg, tracker, False)
        same = target == now or (kind == "azure-devops" and target == now.partition("#")[0])
    if not same:
        raise TrackerError(PLACE_CHANGED)
    return tracker


def plan_issues(*, type: str) -> dict[str, Any]:
    """Return the open issues of a project whose tracker is of this type, for the Plan page.

    One read of the pack gives the type and the driver: the caller has decided who may read a list of this type, and a
    tracker saved since then must not answer in its place. `from` is where an issue with no link is: the target of a
    Local Markdown store, else the type.
    """
    from .base import TrackerError

    cfg, pack = _resolve_with_pack()
    if cfg["type"] != type:
        raise TrackerError("the project's issue tracker was changed during the read; load the list again")
    tracker: Any = _driver(cfg, pack)
    # Jira's queue filter says what the belt may pick. A plan can start from any open issue.
    options = {"use_queue_filter": False} if type == "jira" else {}
    return {
        "from": _target(cfg, tracker, False) if type == "local" else type,
        "issues": tracker.list_issues(state="open", **options),
    }


def _target(cfg: Mapping[str, Any], tracker: Any, check: bool) -> str:
    kind = cfg["type"]
    if kind == "linear":
        return f"{kind}:{cfg['host']}/{tracker.place()}"
    if check:
        tracker.check_place()
    if kind == "jira":
        place = f"{cfg['host']}/{cfg['project']}"
    else:
        if kind == "local":
            place = tracker.issues_dir  # storage and path alone are the same in each project
        else:
            place = str(tracker.issue_url(1)).removesuffix("/1")
        if kind == "azure-devops":
            place += f"#{tracker.area_path or ''}"
    return f"{kind}:{place}"


def get_forge(
    config: Mapping[str, Any] | None = None,
    *,
    repo_root: str | None = None,
    env: Mapping[str, str] | None = None,
) -> ForgeBase | None:
    """Instantiate the active forge driver, or return None when disabled or the checkout has no remotes."""
    from .base import TrackerError
    from .pairing import resolve_paired_forge

    cfg = resolve_tracker_config(config, repo_root=repo_root, env=env)
    if cfg.get("forge") == "none":
        return None
    auth_ref = _auth_ref(cfg)
    remote = cfg["remote"]
    root, parsed = resolve_paired_forge(remote, cfg["repoRoot"], tracker_type=cfg["type"], tracker_host=cfg.get("host", ""))
    if parsed is None:
        return None
    if parsed.provider != cfg["type"] or parsed.host != cfg.get("host"):
        auth_ref = None
    try:
        if parsed.provider == "github":
            from ..forge.github import GitHubForge

            return GitHubForge(host=parsed.host, repo=parsed.repo, remote=remote, auth_ref=auth_ref, repo_root=root, env=env)
        if parsed.provider == "gitlab":
            from ..forge.gitlab import GitLabForge

            return GitLabForge(host=parsed.host, repo=parsed.repo, remote=remote, auth_ref=auth_ref, repo_root=root, env=env)
        if parsed.provider == "azure-devops":
            from ..forge.azdo import AzdoForge

            return AzdoForge(
                host=parsed.host,
                org=parsed.org,
                project=parsed.project,
                repo=parsed.repo,
                remote=remote,
                auth_ref=auth_ref,
                repo_root=root,
                env=env,
            )
    except (ValueError, TypeError) as err:
        raise TrackerError(str(err)) from None
    raise TrackerError(f"unsupported forge provider {parsed.provider!r} for remote {remote!r}; set tracker.forge=none")

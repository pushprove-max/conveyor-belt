# SPDX-License-Identifier: Apache-2.0
"""Validation helper for `conveyor.sh project create` (split from `pylib/project.py`)."""
import json
import os
import re
import sys
import unicodedata
from collections.abc import Callable
from typing import Any, Protocol

from . import projectreview
from .forge.slug import parse_remote, redact_remote_url
from .tracker import cli as tracker_cli
from .tracker.base import TrackerError

_CREATE_KEYS = frozenset({"setupArgs", "tracker", "authRef", "preset", "commitPack", "reviewed"})
STARTERS = ("empty",)
# The job spec is one argument of jq, which Linux limits to 128 KiB; a character takes at most 12 bytes there.
ABOUT_MAX = 10000


class _ReadAnswers(Protocol):
    def __call__(self, path: str, allowed_keys: frozenset[str] = ...) -> dict[str, Any]: ...


class _ValidateAuthRef(Protocol):
    def __call__(self, raw: Any, *, has_token: bool) -> dict[str, Any]: ...


def _parse_create_args(
    args: list[str], usage_error: type[Exception]
) -> tuple[str, str, str, str, str, str, bool, bool]:
    opts: dict[str, str] = {}
    has_token = False
    is_public = False
    flag_set = {"--name", "--folder", "--starter", "--home", "--answers", "--about"}
    idx = 0
    while idx < len(args):
        arg = args[idx]
        if arg == "--has-token":
            has_token = True
            idx += 1
        elif arg == "--public":
            if is_public:
                raise usage_error("--public may be given only once")
            is_public = True
            idx += 1
        elif arg in flag_set:
            if idx + 1 >= len(args):
                raise usage_error(f"{arg} requires a value")
            if arg in opts:
                raise usage_error(f"{arg} may be given only once")
            opts[arg] = args[idx + 1]
            idx += 2
        elif arg.startswith("-"):
            raise usage_error(f"unknown option {arg!r}")
        else:
            raise usage_error("unexpected extra argument")
    missing = [f for f in ("--name", "--folder", "--starter", "--home", "--answers") if f not in opts]
    if missing:
        raise usage_error(f"missing required option(s): {', '.join(missing)}")
    return (
        opts["--name"], opts["--folder"], opts["--starter"], opts["--home"], opts["--answers"],
        opts.get("--about", ""), has_token, is_public,
    )


def _validate_about(about: str, starter_kind: str, usage_error: type[Exception]) -> str:
    """The text for the body of the first issue, unchanged; "" when it is blank."""
    if not about.strip():
        return ""
    if starter_kind != "builtin":
        raise usage_error("--about is only supported with --starter empty")
    if len(about) > ABOUT_MAX:
        raise usage_error(f"--about has {len(about)} characters; the most is {ABOUT_MAX}")
    # Cs: bytes of the argument that are not UTF-8 (surrogateescape).
    if any(unicodedata.category(c) in ("Cc", "Cs") and c not in "\n\t" for c in about.replace("\r\n", "\n")):
        raise usage_error("--about must be UTF-8 text with no control characters")
    return about


def _validate_create_starter(
    starter: str,
    usage_error: type[Exception],
    validate_starter_url: Callable[[str], str],
) -> tuple[str, str, str]:
    if starter in STARTERS:
        return "builtin", starter, starter
    try:
        url = validate_starter_url(starter)
    except usage_error as err:
        raise usage_error(
            f"unsupported starter {redact_remote_url(starter)!r}; "
            f"expected {', '.join(STARTERS)} or a template address ({err})"
        ) from None
    return "url", url, redact_remote_url(url)


def _validate_create_home(
    home: str,
    has_token: bool,
    is_public: bool,
    usage_error: type[Exception],
    validate_url: Callable[[str], str],
) -> tuple[str, str]:
    if home == "local":
        if has_token:
            raise usage_error("--token-stdin is not supported with --home local")
        if is_public:
            raise usage_error("--public is only supported with --home github")
        return "local", ""
    if home == "github":
        return "github", ""
    if is_public:
        raise usage_error("--public is only supported with --home github")
    return "url", validate_url(home)


def _validate_create_tracker(raw: Any, usage_error: type[Exception]) -> dict[str, Any] | None:
    if raw is None:
        return None
    try:
        tracker = tracker_cli._validate_tracker_block(raw, "answers.tracker")
    except TrackerError as err:
        raise usage_error(str(err)) from None
    if tracker["type"] != "local":
        raise usage_error(f"answers.tracker.type {tracker['type']!r} cannot be used with --home local")
    return tracker


def local_repo_dir(name: str) -> str:
    """The bare repository of a project with --home local."""
    data_home = os.environ.get("XDG_DATA_HOME") or os.path.join(os.path.expanduser("~"), ".local", "share")
    return os.path.normpath(os.path.join(data_home, "conveyor", "repos", f"{name}.git"))


# The options of setup that take no value (setup() in lib/setup.sh). --no-tests can have a yes or a no.
_BARE_FLAGS = frozenset({"--questions", "--json", "--board-only", "--start-held", "--foreman", "--pin"})


def args_by_flag(setup_args: list[str]) -> dict[str, list[str]]:
    """Each option's values, read as setup() reads them: what comes after an option is its value, also when it starts
    with --. An option with no value has an empty list."""
    out: dict[str, list[str]] = {}
    rest = iter(setup_args)
    flag = next(rest, None)
    while flag is not None:
        vals = out.setdefault(flag, [])
        arg = next(rest, None)
        if arg is not None and flag not in _BARE_FLAGS and (flag != "--no-tests" or arg in ("yes", "no")):
            vals.append(arg)
            arg = next(rest, None)
        flag = arg
    return out


def starter_setup_args(starter_kind: str | None, setup_args: list[str]) -> list[str]:
    """The setup answers of a job: a built-in starter has no tests yet."""
    if starter_kind == "builtin" and "--no-tests" not in args_by_flag(setup_args):
        return [*setup_args, "--no-tests"]
    return setup_args


def _resolve_home_fields(
    home_kind: str,
    url: str,
    raw_name: str,
    data: dict[str, Any],
    has_token: bool,
    usage_error: type[Exception],
    validate_auth_ref_spec: _ValidateAuthRef,
    validate_add_tracker: Callable[
        [dict[str, Any], dict[str, Any] | None, Any],
        tuple[dict[str, Any] | None, dict[str, Any] | None],
    ],
) -> tuple[str, str, str | None, dict[str, Any] | None, dict[str, Any] | None, dict[str, Any] | None]:
    if home_kind == "local":
        if data.get("authRef") is not None:
            raise usage_error("answers.authRef cannot be used with --home local")
        tracker = _validate_create_tracker(data.get("tracker"), usage_error)
        check_tracker = dict(tracker) if tracker is not None else None
        repo_dir = local_repo_dir(raw_name)
        return repo_dir, repo_dir, repo_dir, tracker, check_tracker, None
    auth_ref: dict[str, Any] | None = None
    if data.get("authRef") is not None:
        auth_ref = validate_auth_ref_spec(data["authRef"], has_token=has_token)
    elif has_token:
        raise usage_error("--token-stdin requires authRef with method 'token' in answers file")
    if home_kind == "github":
        if auth_ref and data.get("tracker") is None:
            raise usage_error("answers.authRef requires answers.tracker with --home github")
        tracker, check_tracker = validate_add_tracker(data, auth_ref, None)
        return "", "github", None, tracker, check_tracker, auth_ref
    tracker, check_tracker = validate_add_tracker(data, auth_ref, parse_remote(url))
    return url, redact_remote_url(url), None, tracker, check_tracker, auth_ref


def cmd_validate_create(
    args: list[str],
    usage_error: type[Exception],
    name_re: re.Pattern[str],
    preset_re: re.Pattern[str],
    validate_target_dir: Callable[[Any, str], str],
    read_answers_file: _ReadAnswers,
    contains_key: Callable[[Any, str], bool],
    validate_setup_args: Callable[[Any], list[str]],
    validate_url: Callable[[str], str],
    validate_starter_url: Callable[[str], str],
    validate_auth_ref_spec: _ValidateAuthRef,
    validate_add_tracker: Callable[
        [dict[str, Any], dict[str, Any] | None, Any],
        tuple[dict[str, Any] | None, dict[str, Any] | None],
    ],
) -> int:
    """Validate `project create` arguments and write the normalized job spec JSON to stdout."""
    raw_name, raw_folder, starter, home, answers_path, raw_about, has_token, is_public = _parse_create_args(
        args, usage_error
    )
    if not name_re.fullmatch(raw_name) or raw_name in (".", ".."):
        raise usage_error("name must match ^[A-Za-z0-9._-]+$ and not be '.' or '..'")
    starter_kind, starter_val, safe_starter = _validate_create_starter(starter, usage_error, validate_starter_url)
    about = _validate_about(raw_about, starter_kind, usage_error)
    home_kind, url = _validate_create_home(home, has_token, is_public, usage_error, validate_url)
    target_dir = validate_target_dir(raw_folder, "--folder")
    data = read_answers_file(answers_path, allowed_keys=_CREATE_KEYS)
    if contains_key(data, "token"):
        raise usage_error("answers file must not contain a token field; pass --token-stdin instead")
    setup_args = starter_setup_args(starter_kind, validate_setup_args(data.get("setupArgs")))
    preset = data.get("preset")
    if preset is not None and (not isinstance(preset, str) or not preset_re.fullmatch(preset)):
        raise usage_error("preset must match ^[a-z0-9][a-z0-9-]{0,63}$")
    commit_pack = data.get("commitPack", True)
    if not isinstance(commit_pack, bool):
        raise usage_error("commitPack must be a boolean")
    reviewed = projectreview.validate_reviewed(data.get("reviewed"), usage_error)
    source, safe_source, repo_dir, tracker, check_tracker, auth_ref = _resolve_home_fields(
        home_kind, url, raw_name, data, has_token, usage_error, validate_auth_ref_spec, validate_add_tracker
    )
    payload: dict[str, Any] = {
        "kind": "create",
        "home": home_kind,
        "public": is_public,
        "starterKind": starter_kind,
        "starter": starter_val,
        "safeStarter": safe_starter,
        "about": about,
        "source": source,
        "safeSource": safe_source,
        "name": raw_name,
        "targetDir": target_dir,
        "repoDir": repo_dir,
        "setupArgs": setup_args,
        "tracker": tracker,
        "checkTracker": check_tracker,
        "authRef": auth_ref,
        "preset": preset,
        "commitPack": commit_pack,
        "reviewed": reviewed,
    }
    sys.stdout.write(json.dumps(payload) + "\n")
    return 0

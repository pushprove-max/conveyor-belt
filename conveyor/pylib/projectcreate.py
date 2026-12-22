# SPDX-License-Identifier: Apache-2.0
"""Validation helper for `conveyor.sh project create` (split from `pylib/project.py`)."""
import json
import os
import re
import sys
from collections.abc import Callable
from typing import Any, Protocol

from .tracker import cli as tracker_cli
from .tracker.base import TrackerError

_CREATE_KEYS = frozenset({"setupArgs", "tracker", "preset", "commitPack"})
_STARTERS = frozenset({"node", "python"})
_CREATE_HOMES = frozenset({"local"})


class _ReadAnswers(Protocol):
    def __call__(self, path: str, allowed_keys: frozenset[str] = ...) -> dict[str, Any]: ...


def _parse_create_args(args: list[str], usage_error: type[Exception]) -> tuple[str, str, str, str, str]:
    opts: dict[str, str] = {}
    flag_set = {"--name", "--folder", "--starter", "--home", "--answers"}
    idx = 0
    while idx < len(args):
        arg = args[idx]
        if arg in flag_set:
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
    return opts["--name"], opts["--folder"], opts["--starter"], opts["--home"], opts["--answers"]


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


def cmd_validate_create(
    args: list[str],
    usage_error: type[Exception],
    name_re: re.Pattern[str],
    preset_re: re.Pattern[str],
    validate_target_dir: Callable[[Any, str], str],
    read_answers_file: _ReadAnswers,
    contains_key: Callable[[Any, str], bool],
    validate_setup_args: Callable[[Any], list[str]],
) -> int:
    """Validate `project create` arguments and write the normalized job spec JSON to stdout."""
    raw_name, raw_folder, starter, home, answers_path = _parse_create_args(args, usage_error)
    if not name_re.fullmatch(raw_name) or raw_name in (".", ".."):
        raise usage_error("name must match ^[A-Za-z0-9._-]+$ and not be '.' or '..'")
    if starter not in _STARTERS:
        raise usage_error(f"unsupported starter {starter!r}; expected one of: {', '.join(sorted(_STARTERS))}")
    if home not in _CREATE_HOMES:
        raise usage_error(f"unsupported home {home!r}; expected one of: {', '.join(sorted(_CREATE_HOMES))}")
    target_dir = validate_target_dir(raw_folder, "--folder")
    data = read_answers_file(answers_path, allowed_keys=_CREATE_KEYS)
    if contains_key(data, "token"):
        raise usage_error("answers file must not contain a token field")
    setup_args = validate_setup_args(data.get("setupArgs"))
    tracker = _validate_create_tracker(data.get("tracker"), usage_error)
    preset = data.get("preset")
    if preset is not None and (not isinstance(preset, str) or not preset_re.fullmatch(preset)):
        raise usage_error("preset must match ^[a-z0-9][a-z0-9-]{0,63}$")
    commit_pack = data.get("commitPack", True)
    if not isinstance(commit_pack, bool):
        raise usage_error("commitPack must be a boolean")
    data_home = os.environ.get("XDG_DATA_HOME") or os.path.join(os.path.expanduser("~"), ".local", "share")
    repo_dir = os.path.normpath(os.path.join(data_home, "conveyor", "repos", f"{raw_name}.git"))
    payload: dict[str, Any] = {
        "kind": "create",
        "home": home,
        "starter": starter,
        "source": repo_dir,
        "safeSource": repo_dir,
        "name": raw_name,
        "targetDir": target_dir,
        "repoDir": repo_dir,
        "setupArgs": setup_args,
        "tracker": tracker,
        "checkTracker": dict(tracker) if tracker is not None else None,
        "authRef": None,
        "preset": preset,
        "commitPack": commit_pack,
    }
    sys.stdout.write(json.dumps(payload) + "\n")
    return 0

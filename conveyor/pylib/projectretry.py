# SPDX-License-Identifier: Apache-2.0
"""New answers for a failed project job: `conveyor.sh project inspect --job <job id> --json` gives its questions and
answers, and `conveyor.sh project retry <job id> --answers <file>` takes the new ones."""

from __future__ import annotations

import json
import os
import sys
from collections.abc import Callable
from typing import Any

from . import projectcreate

_KEYS = frozenset({"name", "setupArgs"})
_OPTIONS = ("--answers", "--job", "--state", "--host")
# Where setup writes an answer. Setup leaves what is there as it is, so a new answer would be lost without a word.
_IN_PACK = {
    "--owner": "owner",
    "--product": "productPaths",
    "--test": "test.command",
    "--no-tests": "owner",
    "--link": "linkFromMain",
    "--lint": "lint",
    "--lint-files": "lint",
    "--lint-ready": "lint",
    "--test-patterns": "tests.patterns",
    "--file-command": "test.fileCommand",
    "--spine": "test.cardSpine",
    "--spine-files": "test.cardSpine",
    "--test-map": "test.map",
    "--rule-files": "ruleFiles",
}


def _read_json(path: str) -> dict[str, Any]:
    """The JSON object in path, or {} when there is no such file."""
    try:
        with open(path, encoding="utf-8") as fh:
            data = json.load(fh)
    except FileNotFoundError:
        return {}
    if not isinstance(data, dict):
        raise TypeError(f"{path} does not hold a JSON object")
    return data


def _done_steps(state: dict[str, Any]) -> set[str]:
    return {step["name"] for step in state["steps"] if step["state"] == "done"}


def _in_pack(pack: dict[str, Any], flag: str) -> bool:
    val: Any = pack if flag in _IN_PACK else None
    for part in _IN_PACK.get(flag, "").split("."):
        val = val.get(part) if isinstance(val, dict) else None
    return bool(val)


def _in_host(host: dict[str, Any], flag: str, old: list[str]) -> bool:
    """Whether routewrite() (lib/setup.sh) wrote the answer. A route of the CLI's own login only does not count: setup
    checks that CLI again when the user names a key."""
    for cli in ("claude", "codex"):
        route = host.get(f"{cli}Proxy")
        if not isinstance(route, dict) or route.get("kind") == "subscription":
            continue
        roles = route.get("roles") or {}
        shared = {
            "--builder-route": roles.get("builder"),
            "--reviewer-route": roles.get("reviewer"),
            "--fallback-route": route.get("kind"),
        }
        if flag in (f"--{cli}-key", f"--{cli}-proxy", f"--{cli}-proxy-key") or (flag in shared and [shared[flag]] == old):
            return True
    return False


def _check_unwritten(old: list[str], new: list[str], pack_path: str, host_path: str, refusal: type[Exception]) -> None:
    was, now = projectcreate.args_by_flag(old), projectcreate.args_by_flag(new)
    changed = [flag for flag in {**was, **now} if was.get(flag) != now.get(flag)]
    pack, host = _read_json(pack_path), _read_json(host_path)
    for path, kept in (
        (pack_path, [flag for flag in changed if _in_pack(pack, flag)]),
        (host_path, [flag for flag in changed if _in_host(host, flag, was.get(flag, []))]),
    ):
        if kept:
            raise refusal(
                f"setup wrote {', '.join(kept)} in {path} before it failed: keep the first answer here, "
                "and change it in that file after the job ends"
            )


def _renamed(
    spec: dict[str, Any],
    checked: bool,
    name: str,
    host: dict[str, Any],
    refusal: type[Exception],
    gh_account: Callable[[str | None], str | None],
) -> dict[str, Any]:
    """The fields of the job's spec that a new name changes."""
    if name == spec["name"]:
        return {}
    if spec["kind"] == "create":
        # The steps after check make the folder and the repository.
        if checked:
            raise refusal("the name of a new project cannot change after its check step is done: start a new job")
        if spec["home"] == "local":
            repo = projectcreate.local_repo_dir(name)
            return {"name": name, "source": repo, "safeSource": repo, "repoDir": repo}
        out: dict[str, Any] = {"name": name}
        for key in ("tracker", "checkTracker") if spec["home"] == "github" else ():
            tracker = spec.get(key) or {}
            owner, _, repo = (tracker.get("repo") or "").rpartition("/")
            if tracker.get("type") != "github" or repo.lower() != spec["name"].lower():
                continue
            # The step check looks for the repository on the same host (_pa_github_host(), lib/projectcreate.sh).
            gh_host = tracker.get("host")
            account = gh_account(gh_host)
            if not account:
                on = f" to {gh_host}" if gh_host else ""
                raise refusal(f"gh is not signed in{on}, so the repository of the new name is not known: run conveyor login gh")
            if owner.lower() == account.lower():
                out[key] = {**tracker, "repo": f"{owner}/{name}"}
        return out
    main = os.path.realpath(spec["targetDir"])
    for record in host.get("records") or []:
        if isinstance(record, dict) and isinstance(record.get("main"), str) and os.path.realpath(record["main"]) == main:
            raise refusal(f"setup added the project to this machine as {record.get('repo')} before it failed: keep that name")
    return {"name": name}


def cmd_validate_retry(
    args: list[str],
    usage_error: type[Exception],
    refusal: type[Exception],
    read_answers_file: Callable[..., dict[str, Any]],
    validate_setup_args: Callable[[Any], list[str]],
    resolve_name: Callable[[dict[str, Any], str], str],
    gh_account: Callable[[str | None], str | None],
) -> int:
    """Write the job's spec with the new answers to stdout, or refuse them in one line, which the Board shows."""
    opts = dict(zip(args[::2], args[1::2], strict=False))
    if len(args) != 2 * len(_OPTIONS) or set(opts) != set(_OPTIONS):
        raise usage_error(f"_validate-retry needs {', '.join(_OPTIONS)}")
    data = read_answers_file(opts["--answers"], allowed_keys=_KEYS)
    if "setupArgs" not in data:
        raise usage_error("answers file must have setupArgs")
    empty = [key for key in sorted(data) if data[key] is None]
    if empty:
        raise usage_error(f"answers file has null for {', '.join(empty)}")
    setup_args = validate_setup_args(data["setupArgs"])
    try:
        spec, state = _read_json(opts["--job"]), _read_json(opts["--state"])
        done = _done_steps(state)
        if "setup" in done:
            raise refusal("the setup step is done, so its answers cannot change now")
        setup_args = projectcreate.starter_setup_args(spec.get("starterKind"), setup_args)
        name = resolve_name(data, spec["name"])
        renamed = _renamed(spec, "check" in done, name, _read_json(opts["--host"]), refusal, gh_account)
        pack = os.path.join(spec["targetDir"], ".conveyor", "project.json")
        _check_unwritten(spec["setupArgs"], setup_args, pack, opts["--host"], refusal)
    except (usage_error, refusal):
        raise
    except (OSError, TypeError, ValueError) as err:
        raise refusal(f"cannot check the new answers: {err}") from None
    sys.stdout.write(json.dumps({**spec, **renamed, "setupArgs": setup_args}) + "\n")
    return 0


def cmd_inspect_job(
    args: list[str],
    usage_error: type[Exception],
    refusal: type[Exception],
    inspect_target: Callable[[str], dict[str, Any]],
    checkout_questions: Callable[[str], list[dict[str, Any]]],
    empty_questions: Callable[[], list[dict[str, Any]]],
) -> int:
    """Write a job's setup questions and its answers now. Once the job has made its checkout, the questions come from
    there: the address that it started with can be gone."""
    if len(args) != 4 or args[::2] != ["--job", "--state"]:
        raise usage_error("_inspect-job needs --job <file> --state <file>")
    try:
        spec, state = _read_json(args[1]), _read_json(args[3])
        done = _done_steps(state)
    except (OSError, KeyError, TypeError, ValueError) as err:
        raise refusal(f"cannot read the answers of the job: {err}") from None
    if spec.get("starterKind") == "builtin":
        questions = empty_questions()
    elif spec["kind"] == "folder" or done & {"clone", "first-commit"}:
        questions = checkout_questions(spec["targetDir"])
    else:
        questions = inspect_target(spec["starter"] if spec["kind"] == "create" else spec["source"])["questions"]
    out = {key: spec[key] for key in ("kind", "name", "targetDir")}
    answers = projectcreate.args_by_flag(spec["setupArgs"])
    sys.stdout.write(json.dumps({**out, "answers": answers, "questions": questions}, indent=2, sort_keys=True) + "\n")
    return 0

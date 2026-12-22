# SPDX-License-Identifier: Apache-2.0
"""CLI implementation for `conveyor.sh project inspect <folder | address> --json`.

Runs before lib/paths.sh and lib/records.sh so it works in any folder without reading host.json or
creating a state folder. Inspects a local git folder or an https/ssh repository URL using a private
temporary clone, never writing to a given folder, and removes the temporary copy on exit or failure.
"""
import contextlib
import io
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import urllib.parse
from collections.abc import Sequence
from typing import Any

from . import local_checkout
from .forge.slug import parse_remote, redact_remote_url
from .tracker import cli as tracker_cli
from .tracker.base import TrackerError

_USAGE = "usage: conveyor.sh project inspect <folder | address> --json"
_ALLOWED_SCHEMES = frozenset({"https", "ssh"})
_CLONE_TIMEOUT = 60
_GIT_TIMEOUT = 15
_LS_REMOTE_TIMEOUT = 10
_SETUP_TIMEOUT = 60
_DROP_SETUP_ENV = (
    "CONVEYOR_RERAN",
    "CONVEYOR_CARDRUN",
    "CONVEYOR_SETUP_KEYS",
    "CONVEYOR_UNDOES",
    "CONVEYOR_DEPDIRS_ROOT",
)
_URL_RE = re.compile(r"\b(?:https?|ssh|git\+ssh)://[^\s'\"<>]+", re.IGNORECASE)
_SCP_PASS_RE = re.compile(r"([^\s:@'\"/]+):([^\s@'\"/]+)@")


class ProjectError(ValueError):
    """Raised when inspecting a folder or repository URL fails (exit 1)."""


class _UsageError(ValueError):
    """Raised for invalid CLI arguments or refused repository addresses (exit 2)."""


def _git_env(*, non_interactive: bool = False) -> dict[str, str]:
    env = dict(os.environ)
    env["GIT_OPTIONAL_LOCKS"] = "0"
    if non_interactive:
        env["GIT_TERMINAL_PROMPT"] = "0"
    return env


def _run_git(
    args: list[str],
    *,
    timeout: int = _GIT_TIMEOUT,
    non_interactive: bool = False,
    raw_urls: Sequence[str] = (),
) -> subprocess.CompletedProcess[str]:
    try:
        return subprocess.run(
            ["git", "-c", "core.fsmonitor=false", *args],
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            env=_git_env(non_interactive=non_interactive),
            timeout=timeout,
            check=False,
        )
    except subprocess.TimeoutExpired:
        raise ProjectError(f"git command timed out after {timeout}s") from None
    except OSError as err:
        raise ProjectError(f"git command failed: {_redact_text(str(err), raw_urls)}") from None


def _extract_password(raw_url: str) -> str | None:
    if "://" in raw_url:
        try:
            return urllib.parse.urlsplit(raw_url).password
        except ValueError:
            _, rest = raw_url.split("://", 1)
            if "@" in rest:
                userinfo = rest.rsplit("@", 1)[0]
                if ":" in userinfo:
                    return userinfo.split(":", 1)[1] or None
            return None
    if "@" in raw_url:
        userinfo = raw_url.split("@", 1)[0]
        if ":" in userinfo:
            return userinfo.split(":", 1)[1] or None
    return None


def _redact_url_match(match: re.Match[str]) -> str:
    token = match.group(0)
    stripped = token.rstrip(".,:;)")
    suffix = token[len(stripped) :]
    return redact_remote_url(stripped) + suffix


def _redact_text(text: str, raw_urls: Sequence[str] | str | None = None) -> str:
    if not text:
        return text
    urls: tuple[str, ...]
    if isinstance(raw_urls, str):
        urls = (raw_urls,)
    elif raw_urls:
        urls = tuple(u for u in raw_urls if u)
    else:
        urls = ()
    out = text
    for raw_url in urls:
        out = out.replace(raw_url, redact_remote_url(raw_url))
    out = _URL_RE.sub(_redact_url_match, out)
    out = _SCP_PASS_RE.sub(r"\1@", out)
    for raw_url in urls:
        secret = _extract_password(raw_url)
        if secret:
            out = out.replace(secret, "[redacted]")
    return out


def _validate_scheme_url(raw: str) -> str:
    try:
        parsed = urllib.parse.urlsplit(raw)
        scheme = parsed.scheme.lower()
        password = parsed.password
        _ = parsed.hostname
        _ = parsed.port
    except ValueError:
        raise _UsageError("invalid repository address") from None
    if scheme not in _ALLOWED_SCHEMES:
        raise _UsageError(
            f"unsupported repository scheme {scheme!r}; only https and ssh are allowed"
        )
    userinfo = parsed.netloc.rsplit("@", 1)[0] if "@" in parsed.netloc else ""
    if password is not None or ":" in userinfo:
        raise _UsageError(
            f"repository address must not contain a password: {redact_remote_url(raw)}"
        )
    if parse_remote(raw) is None:
        raise _UsageError(f"invalid repository address: {redact_remote_url(raw)}")
    return raw


def _validate_url(raw: str) -> str:
    if not raw or raw.startswith("-"):
        raise _UsageError("repository address must not start with '-'")
    if local_checkout._has_control(raw) or any(c.isspace() for c in raw) or "\\" in raw:
        raise _UsageError("repository address contains invalid characters")
    if "://" in raw:
        return _validate_scheme_url(raw)
    if not local_checkout.SCP_RE.fullmatch(raw) or parse_remote(raw) is None:
        if "@" in raw and ":" in raw.split("@", 1)[0]:
            raise _UsageError("repository address must not contain a password")
        raise _UsageError("invalid repository address; expected an existing folder or an https/ssh URL")
    return raw


def _parse_inspect_args(args: list[str]) -> str:
    as_json = False
    target: str | None = None
    for arg in args:
        if arg == "--json":
            if as_json:
                raise _UsageError("--json may be given only once")
            as_json = True
        elif arg.startswith("-"):
            raise _UsageError("address or option must not start with '-'")
        elif target is not None:
            raise _UsageError("unexpected extra argument")
        else:
            target = arg
    if target is None:
        raise _UsageError("missing <folder | address>")
    if not as_json:
        raise _UsageError("--json is required")
    if not target or local_checkout._has_control(target):
        raise _UsageError("target must be a non-empty folder path or https/ssh address")
    return target


def _read_optional_git(args: list[str], *, raw_urls: Sequence[str] = ()) -> str | None:
    res = _run_git(args, raw_urls=raw_urls)
    if res.returncode != 0:
        return None
    out = res.stdout.strip()
    return out or None


def _is_http_url(url: str | None) -> bool:
    return bool(url and url.lower().startswith("http://"))


def _read_ls_remote_default_branch(
    repo_dir: str,
    *,
    remote_name: str = "origin",
    allow_file: bool = False,
    allow_http: bool = False,
    raw_urls: Sequence[str] = (),
) -> str | None:
    args = [
        "-c", "protocol.allow=never",
        "-c", "protocol.https.allow=always",
        "-c", "protocol.ssh.allow=always",
    ]
    if allow_http:
        args.extend(["-c", "protocol.http.allow=always"])
    if allow_file:
        args.extend(["-c", "protocol.file.allow=always"])
    args.extend(["-C", repo_dir, "ls-remote", "--symref", "--", remote_name, "HEAD"])
    try:
        res = _run_git(args, timeout=_LS_REMOTE_TIMEOUT, non_interactive=True, raw_urls=raw_urls)
    except ProjectError:
        return None
    if res.returncode != 0:
        return None
    for line in res.stdout.splitlines():
        parts = line.split()
        if len(parts) == 3 and parts[0] == "ref:" and parts[2] == "HEAD" and parts[1].startswith("refs/heads/"):
            return parts[1][len("refs/heads/") :]
    return None


def _default_branch(
    repo_dir: str,
    *,
    remote_name: str = "origin",
    check_remote: bool = False,
    allow_file: bool = False,
    allow_http: bool = False,
    raw_urls: Sequence[str] = (),
) -> str | None:
    prefix = f"{remote_name}/"
    ref = _read_optional_git(
        ["-C", repo_dir, "symbolic-ref", "--short", f"refs/remotes/{remote_name}/HEAD"],
        raw_urls=raw_urls,
    )
    if ref and ref.startswith(prefix):
        return ref[len(prefix) :]
    if check_remote:
        return _read_ls_remote_default_branch(
            repo_dir,
            remote_name=remote_name,
            allow_file=allow_file,
            allow_http=allow_http,
            raw_urls=raw_urls,
        )
    return _read_optional_git(["-C", repo_dir, "symbolic-ref", "--short", "HEAD"], raw_urls=raw_urls)


def _has_uncommitted_changes(folder: str) -> bool:
    res = _run_git(["-C", folder, "status", "--porcelain"])
    if res.returncode != 0:
        detail = _redact_text(res.stderr.strip() or f"exit {res.returncode}")
        raise ProjectError(f"could not read git status of {folder}: {detail}")
    return bool(res.stdout.strip())


def _configured_remote(copy_dir: str, raw_urls: Sequence[str] = ()) -> str:
    try:
        pack = tracker_cli._read_pack(copy_dir)
    except TrackerError as err:
        raise ProjectError(f"could not read .conveyor/project.json: {_redact_text(str(err), raw_urls)}") from None
    return tracker_cli._default_remote(pack)


def _detect_tracker(
    copy_dir: str,
    *,
    remote_name: str,
    force_origin: bool,
    raw_urls: Sequence[str],
    source_root: str | None = None,
    detect_url: str | None = None,
) -> dict[str, Any] | None:
    target_remote = "origin" if force_origin else remote_name
    if target_remote == "origin" and _read_optional_git(
        ["-C", copy_dir, "remote", "get-url", "--", "origin"],
        raw_urls=raw_urls,
    ) is None:
        return None
    if (
        source_root is not None
        and detect_url is not None
        and local_checkout.is_local_dir_remote(detect_url, source_root)
    ):
        return None
    detect_args = ["--json", "--remote", "origin"] if force_origin else ["--json"]
    old_cwd = os.getcwd()
    buf = io.StringIO()
    try:
        os.chdir(copy_dir)
        with contextlib.redirect_stdout(buf):
            tracker_cli._cmd_detect(detect_args)
    except TrackerError as err:
        raise ProjectError(f"tracker detect failed: {_redact_text(str(err), raw_urls)}") from None
    finally:
        os.chdir(old_cwd)
    try:
        data = json.loads(buf.getvalue())
    except ValueError as err:
        raise ProjectError(f"tracker detect returned invalid JSON: {err}") from None
    return data if isinstance(data, dict) else None


def _read_setup_questions(
    copy_dir: str,
    raw_urls: Sequence[str],
    *,
    source_root: str | None = None,
) -> list[dict[str, Any]]:
    conveyor_dir = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    conveyor_sh = os.path.join(conveyor_dir, "conveyor.sh")
    env = dict(os.environ)
    for key in _DROP_SETUP_ENV:
        env.pop(key, None)
    env["CONVEYOR_MAIN"] = copy_dir
    env["CONVEYOR_NO_REPO_EXEC"] = "1"
    env["GIT_OPTIONAL_LOCKS"] = "0"
    if source_root is not None:
        env["CONVEYOR_DEPDIRS_ROOT"] = source_root
    try:
        res = subprocess.run(
            ["bash", conveyor_sh, "setup", "--questions", "--json"],
            cwd=copy_dir,
            env=env,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=_SETUP_TIMEOUT,
            check=False,
        )
    except subprocess.TimeoutExpired:
        raise ProjectError(f"setup --questions --json timed out after {_SETUP_TIMEOUT}s") from None
    except OSError as err:
        raise ProjectError(f"setup --questions --json failed: {_redact_text(str(err), raw_urls)}") from None
    if res.returncode != 0:
        detail = _redact_text(res.stderr.strip() or f"exit {res.returncode}", raw_urls)
        raise ProjectError(f"setup --questions --json failed: {detail}")
    try:
        data = json.loads(res.stdout)
    except ValueError as err:
        raise ProjectError(f"setup --questions --json returned invalid JSON: {err}") from None
    if not isinstance(data, list):
        raise ProjectError("setup --questions --json must return a JSON array")
    return data


def _proposed_name(tracker: dict[str, Any] | None, folder_root: str | None, remote_url: str | None) -> str:
    if isinstance(tracker, dict):
        repo = tracker.get("repo")
        if isinstance(repo, str) and repo.strip():
            return repo.strip().rstrip("/").rsplit("/", 1)[-1]
    if folder_root:
        return os.path.basename(os.path.realpath(folder_root).rstrip("/")) or folder_root
    if remote_url:
        parsed = parse_remote(remote_url)
        if parsed and parsed.name:
            return parsed.name
    return ""


def _clone_folder(source_root: str, copy_dir: str) -> tuple[str | None, str, str | None]:
    origin_url = _read_optional_git(["-C", source_root, "remote", "get-url", "--", "origin"])
    raw_urls: list[str] = [origin_url] if origin_url is not None else []
    clone = _run_git(
        ["clone", "--no-hardlinks", "--", source_root, copy_dir],
        timeout=_CLONE_TIMEOUT,
        raw_urls=raw_urls,
    )
    if clone.returncode != 0:
        detail = _redact_text(clone.stderr.strip() or f"exit {clone.returncode}", raw_urls)
        raise ProjectError(f"could not clone {source_root}: {detail}")
    if origin_url is not None:
        set_res = _run_git(["-C", copy_dir, "remote", "set-url", "--", "origin", origin_url], raw_urls=raw_urls)
        if set_res.returncode != 0:
            detail = _redact_text(set_res.stderr.strip() or f"exit {set_res.returncode}", raw_urls)
            raise ProjectError(f"could not set origin on temporary copy: {detail}")
    else:
        rm_res = _run_git(["-C", copy_dir, "remote", "remove", "origin"], raw_urls=raw_urls)
        if rm_res.returncode != 0:
            detail = _redact_text(rm_res.stderr.strip() or f"exit {rm_res.returncode}", raw_urls)
            raise ProjectError(f"could not remove temporary origin: {detail}")
    remote_name = _configured_remote(copy_dir, raw_urls)
    detect_url = origin_url
    if remote_name != "origin":
        configured_url = _read_optional_git(["-C", source_root, "remote", "get-url", "--", remote_name])
        detect_url = configured_url
        if configured_url is not None:
            raw_urls.append(configured_url)
            add_res = _run_git(
                ["-C", copy_dir, "remote", "add", "--", remote_name, configured_url],
                raw_urls=raw_urls,
            )
            if add_res.returncode != 0:
                detail = _redact_text(add_res.stderr.strip() or f"exit {add_res.returncode}", raw_urls)
                raise ProjectError(f"could not set remote {remote_name!r} on temporary copy: {detail}")
    return origin_url, remote_name, detect_url


def _clone_url(url: str, copy_dir: str) -> None:
    clone = _run_git(
        [
            "-c", "protocol.allow=never",
            "-c", "protocol.https.allow=always",
            "-c", "protocol.ssh.allow=always",
            "clone", "--depth", "1", "--single-branch", "--", url, copy_dir,
        ],
        timeout=_CLONE_TIMEOUT,
        non_interactive=True,
        raw_urls=(url,),
    )
    if clone.returncode != 0:
        detail = _redact_text(clone.stderr.strip() or f"exit {clone.returncode}", (url,))
        raise ProjectError(f"could not clone {redact_remote_url(url)}: {detail}")


def _inspect_target(target: str) -> dict[str, Any]:
    is_folder = "://" not in target and os.path.isdir(target)
    if is_folder:
        source_root = _read_optional_git(["-C", target, "rev-parse", "--show-toplevel"])
        if not source_root:
            raise ProjectError(f"not a git repository: {target}")
        source_root = os.path.realpath(source_root)
        dirty = _has_uncommitted_changes(source_root)
        kind = "folder"
        url: str | None = None
    else:
        url = _validate_url(target)
        source_root = None
        dirty = False
        kind = "url"

    tmpdir = tempfile.mkdtemp(prefix="conveyor-project-inspect-")
    copy_dir = os.path.join(tmpdir, "repo")
    prev_term = signal.getsignal(signal.SIGTERM)

    def _on_term(_signum: int, _frame: Any) -> None:
        raise SystemExit(143)

    signal.signal(signal.SIGTERM, _on_term)
    try:
        if source_root is not None:
            origin_url, remote_name, detect_url = _clone_folder(source_root, copy_dir)
            raw_urls = tuple(u for u in (origin_url, detect_url) if u is not None)
            branch = _default_branch(
                source_root,
                remote_name=remote_name,
                check_remote=detect_url is not None,
                allow_file=True,
                allow_http=_is_http_url(detect_url),
                raw_urls=raw_urls,
            )
            force_origin = False
        else:
            assert url is not None
            raw_urls = (url,)
            _clone_url(url, copy_dir)
            remote_name = "origin"
            detect_url = url
            branch = _default_branch(copy_dir, check_remote=True, allow_file=False, raw_urls=raw_urls)
            force_origin = True

        tracker = _detect_tracker(
            copy_dir,
            remote_name=remote_name,
            force_origin=force_origin,
            raw_urls=raw_urls,
            source_root=source_root,
            detect_url=detect_url,
        )
        questions = _read_setup_questions(copy_dir, raw_urls, source_root=source_root)
    finally:
        shutil.rmtree(tmpdir, ignore_errors=True)
        signal.signal(signal.SIGTERM, prev_term)

    safe_remote = redact_remote_url(detect_url) if detect_url is not None else None
    safe_source = source_root if source_root is not None else safe_remote
    return {
        "source": safe_source,
        "kind": kind,
        "remoteUrl": safe_remote,
        "name": _proposed_name(tracker, source_root, detect_url),
        "defaultBranch": branch,
        "hasUncommittedChanges": dirty,
        "tracker": tracker,
        "questions": questions,
    }


def _cmd_inspect(args: list[str]) -> int:
    target = _parse_inspect_args(args)
    payload = _inspect_target(target)
    sys.stdout.write(json.dumps(payload, indent=2, sort_keys=True) + "\n")
    return 0


def main(argv: list[str] | None = None) -> int:
    """CLI entry point for `conveyor.sh project inspect <folder | address> --json`."""
    args = list(sys.argv[1:] if argv is None else argv)
    try:
        if not args or args in (["--help"], ["-h"]):
            sys.stdout.write(_USAGE + "\n")
            return 0
        sub, rest = args[0], args[1:]
        if rest in (["--help"], ["-h"]):
            sys.stdout.write(_USAGE + "\n")
            return 0
        if sub == "inspect":
            return _cmd_inspect(rest)
        raise _UsageError(f"unknown project subcommand {sub!r}")
    except _UsageError as err:
        sys.stderr.write(f"conveyor: project: {err}\n{_USAGE}\n")
        return 2
    except ProjectError as err:
        sys.stderr.write(f"conveyor: project: {err}\n")
        return 1


if __name__ == "__main__":
    raise SystemExit(main())

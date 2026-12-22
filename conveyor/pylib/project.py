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

from . import local_checkout, nofollow
from .forge.base import ForgeError
from .forge.github import exec_gh, resolve_host
from .forge.slug import parse_remote, redact_remote_url
from .tracker import auth as tracker_auth
from .tracker import cli as tracker_cli
from .tracker.base import TrackerError
from .tracker.github import GitHubTracker
from .tracker.linear_config import forge_pairing_check

_USAGE = (
    "usage: conveyor.sh project inspect <folder | address> --json\n"
    "       conveyor.sh project options --json\n"
    "       conveyor.sh project add <folder | address> --answers <file> [--token-stdin]\n"
    "       conveyor.sh project create --name <name> --folder <path> --starter node|python --home local --answers <file>\n"
    "       conveyor.sh project status <job id> --json\n"
    "       conveyor.sh project retry <job id> [--token-stdin]"
)
_ADD_KEYS = frozenset({"name", "targetDir", "setupArgs", "tracker", "authRef", "preset", "commitPack"})
_CHECK_TRACKER_KEYS = frozenset({"tracker", "authRef", "remoteUrl"})
_AUTHREF_KEYS = frozenset({"ref", "type", "method", "host", "org", "envVar"})
_FORBIDDEN_SETUP_FLAGS = frozenset({"--tracker-file", "--questions", "--json", "--token"})
_NAME_RE = re.compile(r"^[A-Za-z0-9._-]+$")
_PRESET_RE = re.compile(r"^[a-z0-9][a-z0-9-]{0,63}$")
_ALLOWED_SCHEMES = frozenset({"https", "ssh"})
_CLONE_TIMEOUT = 60
_GIT_TIMEOUT = 15
_LS_REMOTE_TIMEOUT = 10
_SETUP_TIMEOUT = 60
_GH_STATUS_TIMEOUT = 15
_GH_LOGGED_IN_RE = re.compile(r"Logged in to ([A-Za-z0-9.-]+) (?:account|as) ([A-Za-z0-9][A-Za-z0-9._-]*)")
_GH_ACTIVE_RE = re.compile(r"Active account:\s*(true|false)\b", re.IGNORECASE)
_GH_ACCOUNT_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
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


def _sanitize_repo_name(raw: str) -> str:
    return re.sub(r"[^A-Za-z0-9._-]", "-", raw.strip())


def _contains_key(obj: Any, key: str) -> bool:
    if isinstance(obj, dict):
        return key in obj or any(_contains_key(v, key) for v in obj.values())
    if isinstance(obj, list):
        return any(_contains_key(item, key) for item in obj)
    return False


def _read_answers_file(path: str, allowed_keys: frozenset[str] = _ADD_KEYS) -> dict[str, Any]:
    abs_path = os.path.abspath(path)
    folder, name = os.path.split(abs_path)
    try:
        with nofollow.directory(folder) as dir_fd:
            raw = nofollow.read_regular_file(dir_fd, name, local_checkout.PACK_MAX, label=path)
    except FileNotFoundError:
        raise _UsageError(f"answers file not found: {path}") from None
    except (OSError, ValueError) as err:
        raise _UsageError(f"cannot read answers file {path}: {err}") from None
    try:
        data = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, ValueError) as err:
        raise _UsageError(f"answers file {path} is not valid JSON: {err}") from None
    if not isinstance(data, dict):
        raise _UsageError("answers file must contain a JSON object")
    extra = sorted(set(data) - allowed_keys)
    if extra:
        raise _UsageError(f"answers file has unknown key(s): {', '.join(extra)}")
    return data


def _validate_target_dir(raw: Any, label: str = "targetDir") -> str:
    if not isinstance(raw, str) or not raw or not os.path.isabs(raw):
        raise _UsageError(f"{label} must be a non-empty absolute path")
    if local_checkout._has_control(raw):
        raise _UsageError(f"{label} must not contain control characters")
    parts = raw.split("/")
    if ".." in parts:
        raise _UsageError(f"{label} must not contain '..'")
    return os.path.normpath(raw)


def _validate_setup_args(raw: Any) -> list[str]:
    if raw is None:
        return []
    if not isinstance(raw, list) or not all(isinstance(a, str) for a in raw):
        raise _UsageError("setupArgs must be an array of strings")
    for arg in raw:
        if "\x00" in arg or local_checkout._has_control(arg):
            raise _UsageError("setupArgs entries must not contain control characters")
        flag = arg.split("=", 1)[0]
        if flag in _FORBIDDEN_SETUP_FLAGS:
            raise _UsageError(f"setupArgs must not include {flag}")
    return list(raw)


def _validate_token_auth_ref(ref: str, entry: dict[str, Any], *, has_token: bool) -> dict[str, Any]:
    if has_token:
        tok = tracker_auth._read_token_stdin()
    else:
        try:
            saved = tracker_auth.get_ref(ref)
        except tracker_auth.AuthError:
            raise _UsageError(f"--token-stdin is required for authRef {ref!r} (method 'token')") from None
        if saved.get("type") != entry.get("type") or saved.get("method") != "token":
            raise _UsageError(f"saved authRef {ref!r} does not match requested type/method")
        for field in ("host", "org"):
            if field in entry and saved.get(field) != entry[field]:
                raise _UsageError(f"saved authRef {ref!r} does not match requested {field}")
        tok = saved["token"]
    clean = tracker_auth._validate_entry({**entry, "token": tok}, f"authRef.{ref}")
    clean.pop("token", None)
    return clean


def _validate_auth_ref_spec(raw: Any, *, has_token: bool) -> dict[str, Any]:
    if not isinstance(raw, dict):
        raise _UsageError("authRef must be a JSON object")
    if "token" in raw:
        raise _UsageError("authRef must not contain a raw token; pass --token-stdin instead")
    extra = sorted(set(raw) - _AUTHREF_KEYS)
    if extra:
        raise _UsageError(f"authRef has unknown key(s): {', '.join(extra)}")
    try:
        ref = tracker_auth._validate_ref(raw.get("ref"))
        entry: dict[str, Any] = {k: v for k, v in raw.items() if k != "ref"}
        method = entry.get("method")
        if has_token and method != "token":
            raise _UsageError("--token-stdin is only valid when authRef.method is 'token'")
        if method == "token":
            clean = _validate_token_auth_ref(ref, entry, has_token=has_token)
        else:
            clean = tracker_auth._validate_entry(entry, f"authRef.{ref}")
    except tracker_auth.AuthError as err:
        raise _UsageError(str(err)) from None
    return {"ref": ref, **clean}


def _parse_add_args(args: list[str]) -> tuple[str, str, bool]:
    has_token = False
    answers_path: str | None = None
    target: str | None = None
    idx = 0
    while idx < len(args):
        arg = args[idx]
        if arg == "--has-token":
            has_token = True
            idx += 1
        elif arg == "--answers":
            if idx + 1 >= len(args):
                raise _UsageError("--answers requires a file path")
            answers_path = args[idx + 1]
            idx += 2
        elif arg.startswith("-"):
            raise _UsageError(f"unknown option {arg!r}")
        elif target is not None:
            raise _UsageError("unexpected extra argument")
        else:
            target = arg
            idx += 1
    if target is None or answers_path is None:
        raise _UsageError("missing <folder | address> or --answers <file>")
    if not target or local_checkout._has_control(target):
        raise _UsageError("target must be a non-empty folder path or https/ssh address")
    return target, answers_path, has_token


def _resolve_add_target(target: str, data: dict[str, Any]) -> tuple[str, str, str, Any, str]:
    is_folder = "://" not in target and os.path.isdir(target)
    if is_folder:
        source = os.path.realpath(target)
        raw_td = data.get("targetDir")
        target_dir = _validate_target_dir(raw_td) if raw_td is not None else source
        return "folder", source, source, None, target_dir
    url = _validate_url(target)
    if url.lower().startswith("https://"):
        parsed = urllib.parse.urlsplit(url)
        if parsed.username is not None or parsed.password is not None or "@" in parsed.netloc:
            raise _UsageError(
                f"https repository address must not contain credentials: {redact_remote_url(url)}"
            )
    if data.get("targetDir") is None:
        raise _UsageError("targetDir is required in answers file when adding a repository address")
    return "url", url, redact_remote_url(url), parse_remote(url), _validate_target_dir(data["targetDir"])


def _resolve_add_name(data: dict[str, Any], folder_name: str) -> str:
    if data.get("name") is not None:
        name = data["name"]
        if not isinstance(name, str) or not _NAME_RE.fullmatch(name) or name in (".", ".."):
            raise _UsageError("name must match ^[A-Za-z0-9._-]+$ and not be '.' or '..'")
        return name
    return folder_name


def _validate_add_tracker(
    data: dict[str, Any], auth_ref: dict[str, Any] | None, parsed_remote: Any
) -> tuple[dict[str, Any] | None, dict[str, Any] | None]:
    if data.get("tracker") is None:
        return None, None
    try:
        tracker = tracker_cli._validate_tracker_block(data["tracker"], "answers.tracker")
    except TrackerError as err:
        raise _UsageError(str(err)) from None
    if auth_ref is not None:
        if tracker["type"] != auth_ref["type"]:
            raise _UsageError(
                f"answers.tracker.type {tracker['type']!r} does not match authRef.type {auth_ref['type']!r}"
            )
        existing_ref = tracker.get("authRef")
        if existing_ref is not None and existing_ref != auth_ref["ref"]:
            raise _UsageError("answers.tracker.authRef does not match answers.authRef.ref")
        tracker["authRef"] = auth_ref["ref"]
    check_tracker = dict(tracker)
    if parsed_remote is not None and check_tracker.get("type") in ("github", "gitlab"):
        check_tracker.setdefault("host", parsed_remote.host)
        check_tracker.setdefault("repo", parsed_remote.slug)
    return tracker, check_tracker


def _cmd_validate_create(args: list[str]) -> int:
    from . import projectcreate

    return projectcreate.cmd_validate_create(
        args,
        _UsageError,
        _NAME_RE,
        _PRESET_RE,
        _validate_target_dir,
        _read_answers_file,
        _contains_key,
        _validate_setup_args,
    )


def _cmd_validate_add(args: list[str]) -> int:
    target, answers_path, has_token = _parse_add_args(args)
    data = _read_answers_file(answers_path)
    if _contains_key(data, "token"):
        raise _UsageError("answers file must not contain a token field; pass --token-stdin instead")
    kind, source, safe_source, parsed_remote, target_dir = _resolve_add_target(target, data)
    folder_name = _sanitize_repo_name(os.path.basename(target_dir.rstrip("/")) or target_dir)
    name = _resolve_add_name(data, folder_name)
    setup_args = _validate_setup_args(data.get("setupArgs"))
    auth_ref: dict[str, Any] | None = None
    if data.get("authRef") is not None:
        auth_ref = _validate_auth_ref_spec(data["authRef"], has_token=has_token)
    elif has_token:
        raise _UsageError("--token-stdin requires authRef with method 'token' in answers file")
    tracker, check_tracker = _validate_add_tracker(data, auth_ref, parsed_remote)
    preset = data.get("preset")
    if preset is not None and (not isinstance(preset, str) or not _PRESET_RE.fullmatch(preset)):
        raise _UsageError("preset must match ^[a-z0-9][a-z0-9-]{0,63}$")
    commit_pack = data.get("commitPack", True)
    if not isinstance(commit_pack, bool):
        raise _UsageError("commitPack must be a boolean")
    payload: dict[str, Any] = {
        "kind": kind,
        "source": source,
        "safeSource": safe_source,
        "name": name,
        "targetDir": target_dir,
        "setupArgs": setup_args,
        "tracker": tracker,
        "checkTracker": check_tracker,
        "authRef": auth_ref,
        "preset": preset,
        "commitPack": commit_pack,
    }
    sys.stdout.write(json.dumps(payload) + "\n")
    return 0


def _parse_check_tracker_args(args: list[str]) -> tuple[str, bool]:
    spec_path: str | None = None
    has_token = False
    idx = 0
    while idx < len(args):
        arg = args[idx]
        if arg == "--has-token":
            has_token = True
            idx += 1
        elif arg == "--spec":
            if idx + 1 >= len(args):
                raise _UsageError("--spec requires a file path")
            spec_path = args[idx + 1]
            idx += 2
        else:
            raise _UsageError(f"unknown option {arg!r}")
    if spec_path is None:
        raise _UsageError("missing --spec <file>")
    return spec_path, has_token


def _redact_all(text: str, secrets: list[str]) -> str:
    for secret in secrets:
        text = tracker_cli._redact_secret(text, secret)
    return text


def _prepare_check_tracker(
    tracker: dict[str, Any], auth_ref: Any, token: str | None
) -> tuple[dict[str, Any], dict[str, str], Any, list[str]]:
    secrets = [token] if token else []
    env = dict(os.environ)
    env.pop(tracker_auth.TOKEN_HOST_ENV, None)
    if isinstance(auth_ref, dict) and tracker.get("authRef") == auth_ref.get("ref"):
        method = auth_ref.get("method")
        ref = auth_ref["ref"]
        entry = {k: v for k, v in auth_ref.items() if k != "ref"}
        if method == "env" and isinstance(entry.get("envVar"), str) and env.get(entry["envVar"]):
            secrets.append(env[entry["envVar"]])
        if method == "token" and token is not None and tracker["type"] != "github":
            return tracker, env, tracker_auth.scoped_entry(ref, {**entry, "token": token}), secrets
        if method in ("env", "cli"):
            return tracker, env, tracker_auth.scoped_entry(ref, entry), secrets
        if method == "token" and token is None:
            return tracker, env, contextlib.nullcontext(), secrets
    if token is not None:
        if tracker["type"] == "local":
            raise _UsageError("--token-stdin is not supported for tracker type 'local'")
        test_tracker = {k: v for k, v in tracker.items() if k != "authRef"}
        return test_tracker, tracker_cli._token_env(test_tracker, token, base_env=env), contextlib.nullcontext(), secrets
    return tracker, env, contextlib.nullcontext(), secrets


def _cmd_check_tracker(args: list[str]) -> int:
    spec_path, has_token = _parse_check_tracker_args(args)
    data = _read_answers_file(spec_path, allowed_keys=_CHECK_TRACKER_KEYS)
    try:
        tracker = tracker_cli._validate_tracker_block(data.get("tracker"), "tracker")
        root = tracker_cli._git_toplevel()
        pack = tracker_cli._read_pack(root)
    except TrackerError as err:
        raise _UsageError(str(err)) from None
    token = tracker_auth._read_token_stdin() if has_token else None
    test_tracker, env, scoped_cm, secrets = _prepare_check_tracker(tracker, data.get("authRef"), token)
    raw_remote_url = data.get("remoteUrl")
    remote_url = (
        raw_remote_url
        if (
            tracker["type"] == "linear"
            and root is None
            and isinstance(raw_remote_url, str)
            and bool(raw_remote_url)
            and tracker.get("forge", "auto") != "none"
        )
        else None
    )
    if remote_url is not None:
        test_tracker = {**test_tracker, "forge": "none"}
    try:
        with scoped_cm:
            _h, _r, _v, checks = tracker_cli._run_test_checks(
                test_tracker, root, remote=tracker_cli._default_remote(pack), env=env
            )
    except (TrackerError, tracker_auth.AuthError) as err:
        sys.stderr.write(f"conveyor: tracker: {_redact_all(str(err), secrets)}\n")
        return 1
    if remote_url is not None:
        forge_check = forge_pairing_check(
            tracker.get("forge", "auto"), tracker_cli._default_remote(pack), remote_url=remote_url
        )
        checks = [forge_check if item.get("name") == "forge" else item for item in checks]
    for secret in secrets:
        checks = tracker_cli._redact_checks(checks, secret)
    ok = all(item["ok"] for item in checks)
    sys.stdout.write(json.dumps({"ok": ok, "checks": checks}) + "\n")
    return 0 if ok else 1


def _parse_options_args(args: list[str]) -> None:
    as_json = False
    for arg in args:
        if arg == "--json":
            if as_json:
                raise _UsageError("--json may be given only once")
            as_json = True
        elif arg.startswith("-"):
            raise _UsageError(f"unknown option {arg!r}")
        else:
            raise _UsageError("unexpected extra argument")
    if not as_json:
        raise _UsageError("--json is required")


def _list_starters() -> list[str]:
    starters_dir = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "starters")
    if not os.path.isdir(starters_dir):
        raise ProjectError(f"starters directory not found: {starters_dir}")
    try:
        entries = list(os.scandir(starters_dir))
    except OSError as err:
        raise ProjectError(f"cannot read starters directory {starters_dir}: {err}") from None
    return sorted(
        entry.name
        for entry in entries
        if not entry.name.startswith(".") and entry.is_dir(follow_symlinks=False)
    )


def _parse_gh_auth_status(output: str, host: str) -> tuple[bool, bool, str | None]:
    """Parse `gh auth status` output for `host`.

    Returns `(saw_any_login, signed_in, account)`.
    """
    target_host = host.lower()
    saw_any_login = False
    matched: list[list[Any]] = []
    in_target = False
    for line in output.splitlines():
        match = _GH_LOGGED_IN_RE.search(line)
        if match:
            saw_any_login = True
            in_target = match.group(1).lower() == target_host
            if in_target:
                matched.append([match.group(2), None])
        elif "Failed to log in to " in line:
            in_target = False
        elif in_target and (active_match := _GH_ACTIVE_RE.search(line)):
            matched[-1][1] = active_match.group(1).lower() == "true"
    if not saw_any_login:
        return False, True, None
    picked = next(
        (a for want in (True, None) for a, active in matched if active is want),
        None,
    )
    return (True, True, picked) if picked is not None else (True, False, None)


def _github_options() -> dict[str, Any]:
    if shutil.which("gh") is None:
        return {"installed": False, "signedIn": False, "account": None}
    try:
        host = resolve_host()
    except ValueError as err:
        raise ProjectError(str(err)) from None
    if not GitHubTracker(host=host, timeout=_GH_STATUS_TIMEOUT).auth_status()["ok"]:
        return {"installed": True, "signedIn": False, "account": None}
    account: str | None = None
    try:
        proc = exec_gh(["auth", "status"], host=host, timeout=_GH_STATUS_TIMEOUT)
    except ForgeError:
        proc = None
    if proc is not None:
        saw_any, _status_ok, account = _parse_gh_auth_status(f"{proc.stdout}\n{proc.stderr}", host)
        if proc.returncode == 0 and not saw_any:
            try:
                user_proc = exec_gh(["api", "user", "--jq", ".login"], host=host, timeout=_GH_STATUS_TIMEOUT)
            except ForgeError:
                user_proc = None
            if user_proc is not None and user_proc.returncode == 0:
                lines = user_proc.stdout.strip().splitlines()
                if len(lines) == 1 and _GH_ACCOUNT_RE.fullmatch(lines[0].strip()):
                    account = lines[0].strip()
    return {"installed": True, "signedIn": True, "account": account}


def _cmd_options(args: list[str]) -> int:
    _parse_options_args(args)
    payload = {
        "starters": _list_starters(),
        "github": _github_options(),
    }
    sys.stdout.write(json.dumps(payload, indent=2, sort_keys=True) + "\n")
    return 0


def _cmd_inspect(args: list[str]) -> int:
    target = _parse_inspect_args(args)
    payload = _inspect_target(target)
    sys.stdout.write(json.dumps(payload, indent=2, sort_keys=True) + "\n")
    return 0


def main(argv: list[str] | None = None) -> int:
    """CLI entry point for `conveyor.sh project inspect|options|add|create|status|retry`."""
    args = list(sys.argv[1:] if argv is None else argv)
    try:
        if not args or args in (["--help"], ["-h"]):
            sys.stdout.write(_USAGE + "\n")
            return 0
        sub, rest = args[0], args[1:]
        if not sub.startswith("_") and rest in (["--help"], ["-h"]):
            sys.stdout.write(_USAGE + "\n")
            return 0
        if sub == "inspect":
            return _cmd_inspect(rest)
        if sub == "options":
            return _cmd_options(rest)
        if sub == "_validate-add":
            return _cmd_validate_add(rest)
        if sub == "_validate-create":
            return _cmd_validate_create(rest)
        if sub == "_check-tracker":
            return _cmd_check_tracker(rest)
        raise _UsageError(f"unknown project subcommand {sub!r}")
    except _UsageError as err:
        sys.stderr.write(f"conveyor: project: {err}\n{_USAGE}\n")
        return 2
    except ProjectError as err:
        sys.stderr.write(f"conveyor: project: {err}\n")
        return 1


if __name__ == "__main__":
    raise SystemExit(main())

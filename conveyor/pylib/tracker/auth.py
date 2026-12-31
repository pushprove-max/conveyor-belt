# SPDX-License-Identifier: Apache-2.0
"""Machine-local tracker credential store at $XDG_CONFIG_HOME/conveyor/tracker-auth.json.

Fallback path when XDG_CONFIG_HOME is unset or empty: $HOME/.config/conveyor/tracker-auth.json.
Writes take an exclusive flock on tracker-auth.lock, refuse symlinked, non-regular, hard-linked,
or wrong-owner directories and files, and replace tracker-auth.json atomically at mode 0600 via
pylib.nofollow.replace_atomic and pylib.tables.flushed.

CLI (invoked by conveyor/commands/tracker.sh with sys.path[0] stripped):
  auth set <ref> --type <type> --method <cli|env|token> [--host <h>] [--org <o>] [--env-var <NAME>] [--token-stdin] [--new]
  auth list [--json]
  auth remove <ref>
"""
import contextlib
import contextvars
import errno
import fcntl
import json
import os
import re
import stat
import sys
from pathlib import Path

from .. import nofollow
from ..tables import flushed

AUTH_DIR = "conveyor"
AUTH_FILE = "tracker-auth.json"
LOCK_FILE = "tracker-auth.lock"
STORE_VERSION = 1
AUTH_TYPES = ("github", "gitlab", "azure-devops", "linear", "jira", "local")
AUTH_METHODS = ("cli", "env", "token")
TOKEN_HOST_ENV = "CONVEYOR_TRACKER_TOKEN_HOST"
MAX_BYTES = 256 * 1024
MAX_TOKEN_BYTES = 16 * 1024
MAX_FIELD_LEN = 253

_TOP_KEYS = frozenset({"version", "refs"})
_ENTRY_KEYS = frozenset({"type", "host", "org", "user", "method", "envVar", "token"})
_REF_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
_ENV_VAR_RE = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
_USER_EMAIL_RE = re.compile(r"^[^@:\s]+@[^@:\s]+\.[^@:\s]+$")
_USAGE = (
    "usage: conveyor.sh tracker auth set <ref> --type <github|gitlab|azure-devops|linear|jira|local>"
    " --method <cli|env|token> [--host <host>] [--org <org>] [--user <email>] [--env-var <NAME>] [--token-stdin] [--new]\n"
    "       conveyor.sh tracker auth list [--json]\n"
    "       conveyor.sh tracker auth remove <ref>"
)


class AuthError(ValueError):
    """Raised when the tracker auth store or an auth entry is invalid or unsafe."""


class _UsageError(ValueError):
    """Raised for invalid CLI arguments (exit 2)."""


def _has_ctrl(text: str) -> bool:
    return any(ord(c) < 0x20 or 0x7F <= ord(c) <= 0x9F for c in text)


def _check_abs_path(path: str, label: str) -> None:
    if not path or not os.path.isabs(path) or ".." in Path(path).parts or _has_ctrl(path):
        raise AuthError(f"{label} {path!r}: must be an absolute path without '..' or control characters")


def auth_path(env=None) -> str:
    """Resolve $XDG_CONFIG_HOME/conveyor/tracker-auth.json, falling back to $HOME/.config/conveyor/tracker-auth.json."""
    environ = os.environ if env is None else env
    xdg = environ.get("XDG_CONFIG_HOME", "")
    home = environ.get("HOME", "")
    if xdg:
        base = xdg
    elif home:
        base = os.path.join(home, ".config")
    else:
        raise AuthError("XDG_CONFIG_HOME and HOME are unset; cannot locate tracker-auth.json")
    _check_abs_path(base, "config directory")
    return os.path.join(base, AUTH_DIR, AUTH_FILE)


def _resolve_target(path=None) -> tuple[str, str, str]:
    target = auth_path() if path is None else path
    _check_abs_path(target, "auth store")
    folder, name = os.path.split(target)
    if not name or name in (".", ".."):
        raise AuthError(f"auth store {target!r}: invalid file name")
    return target, folder, name


def _check_owner(st: os.stat_result, label: str) -> None:
    me = os.getuid()
    if st.st_uid != me:
        raise AuthError(f"{label}: wrong owner (uid {st.st_uid}, expected {me})")


def _validate_ref(ref: object) -> str:
    if not isinstance(ref, str) or not _REF_RE.fullmatch(ref):
        raise AuthError(f"invalid auth ref {ref!r}: expected 1-64 chars matching [A-Za-z0-9][A-Za-z0-9._-]*")
    return ref


def _validate_opt_coord(value: object, field: str) -> str:
    if not isinstance(value, str) or not value or len(value) > MAX_FIELD_LEN:
        raise AuthError(f"invalid {field}: expected a non-empty string up to {MAX_FIELD_LEN} characters")
    if _has_ctrl(value) or any(c.isspace() for c in value):
        raise AuthError(f"invalid {field}: must not contain whitespace or control characters")
    return value


def _validate_user_email(value: object, field: str) -> str:
    clean = _validate_opt_coord(value, field)
    if not _USER_EMAIL_RE.fullmatch(clean):
        raise AuthError(f"invalid {field}: expected an email address without whitespace or ':'")
    return clean


def _validate_env_var(value: object) -> str:
    if not isinstance(value, str) or not _ENV_VAR_RE.fullmatch(value):
        raise AuthError(f"invalid envVar {value!r}: expected a shell identifier")
    return value


def _validate_token(value: object) -> str:
    # Never include the token value itself in error messages.
    if not isinstance(value, str) or not value:
        raise AuthError("invalid token: must be a non-empty string")
    if _has_ctrl(value):
        raise AuthError("invalid token: must not contain control characters")
    if len(value.encode("utf-8")) > MAX_TOKEN_BYTES:
        raise AuthError(f"invalid token: exceeds {MAX_TOKEN_BYTES}-byte cap")
    return value


def _validate_method_fields(entry: dict, method: str) -> dict:
    out: dict = {}
    has_env = "envVar" in entry
    has_tok = "token" in entry
    if method == "cli":
        if has_env or has_tok:
            raise AuthError("method 'cli' must not include envVar or token")
    elif method == "env":
        if not has_env:
            raise AuthError("method 'env' requires envVar")
        if has_tok:
            raise AuthError("method 'env' must not include token")
        out["envVar"] = _validate_env_var(entry["envVar"])
    elif method == "token":
        if not has_tok:
            raise AuthError("method 'token' requires token")
        if has_env:
            raise AuthError("method 'token' must not include envVar")
        out["token"] = _validate_token(entry["token"])
    return out


def _validate_entry(entry: object, label: str) -> dict:
    if not isinstance(entry, dict):
        raise AuthError(f"{label}: expected a JSON object")
    extra = set(entry) - _ENTRY_KEYS
    if extra:
        raise AuthError(f"{label}: unknown key(s): {', '.join(sorted(extra))}")
    tracker_type = entry.get("type")
    if not isinstance(tracker_type, str) or tracker_type not in AUTH_TYPES:
        raise AuthError(f"{label}: invalid type {tracker_type!r} (expected one of {', '.join(AUTH_TYPES)})")
    method = entry.get("method")
    if not isinstance(method, str) or method not in AUTH_METHODS:
        raise AuthError(f"{label}: invalid method {method!r} (expected one of {', '.join(AUTH_METHODS)})")
    clean: dict = {"type": tracker_type, "method": method}
    for field in ("host", "org"):
        if field in entry:
            clean[field] = _validate_opt_coord(entry[field], f"{label}.{field}")
    if "user" in entry:
        clean["user"] = _validate_user_email(entry["user"], f"{label}.user")
    clean.update(_validate_method_fields(entry, method))
    return clean


def _validate_store(data: object, label: str) -> dict:
    if not isinstance(data, dict):
        raise AuthError(f"{label}: store root must be a JSON object")
    extra = set(data) - _TOP_KEYS
    if extra:
        raise AuthError(f"{label}: unknown top-level key(s): {', '.join(sorted(extra))}")
    ver = data.get("version")
    if isinstance(ver, bool) or ver != STORE_VERSION:
        raise AuthError(f"{label}: unsupported version {ver!r} (expected {STORE_VERSION})")
    refs = data.get("refs")
    if not isinstance(refs, dict):
        raise AuthError(f"{label}: 'refs' must be a JSON object")
    clean_refs = {}
    for key, value in refs.items():
        ref = _validate_ref(key)
        clean_refs[ref] = _validate_entry(value, f"{label} refs.{ref}")
    return {"version": STORE_VERSION, "refs": clean_refs}


def mask_token(token: str) -> str:
    """Mask a token to its last 4 characters; return '****' when length is 4 or fewer."""
    if len(token) <= 4:
        return "****"
    return "****" + token[-4:]


def mask_entry(entry: dict) -> dict:
    """Return a copy of entry with any raw token masked."""
    out = dict(entry)
    if "token" in out:
        out["token"] = mask_token(out["token"])
    return out


@contextlib.contextmanager
def _open_dir(folder: str, *, create: bool, label: str):
    base, sub = os.path.split(folder)
    if create and base and not os.path.exists(base):
        try:
            os.makedirs(base, mode=0o700, exist_ok=True)
        except OSError as err:
            raise AuthError(f"{label}: cannot create directory {base!r}: {err.strerror or err}") from None
    if create and sub:
        try:
            os.mkdir(folder, 0o700)
        except FileExistsError:
            pass
        except OSError as err:
            raise AuthError(f"{label}: cannot create directory {folder!r}: {err.strerror or err}") from None
    base_dir = base if sub else folder
    try:
        with nofollow.directory(base_dir, sub) as dir_fd:
            _check_owner(os.fstat(dir_fd), f"{label} directory")
            yield dir_fd
    except (AuthError, FileNotFoundError):
        raise
    except (OSError, ValueError) as err:
        raise AuthError(f"{label}: {err}") from None


@contextlib.contextmanager
def _lock(dir_fd: int, label: str):
    flags = os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK
    try:
        fd = os.open(LOCK_FILE, flags, 0o600, dir_fd=dir_fd)
    except OSError as err:
        if err.errno == errno.ELOOP:
            raise AuthError(f"{label}: lock file {LOCK_FILE!r} is a symlink") from None
        raise AuthError(f"{label}: cannot open lock file {LOCK_FILE!r}: {err.strerror or err}") from None
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_nlink != 1:
            raise AuthError(f"{label}: lock file {LOCK_FILE!r} is not a single-link regular file")
        _check_owner(st, f"{label} lock file")
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield fd
    finally:
        os.close(fd)


def _read_store(dir_fd: int, name: str, label: str) -> dict:
    try:
        fd = nofollow.open_regular(dir_fd, name, flags=nofollow.NO, max_bytes=MAX_BYTES, single_link=True, label=label)
    except FileNotFoundError:
        return {"version": STORE_VERSION, "refs": {}}
    except (OSError, ValueError) as err:
        raise AuthError(str(err)) from None
    try:
        _check_owner(os.fstat(fd), label)
        with os.fdopen(fd, "rb") as f:
            fd = -1
            data = f.read(MAX_BYTES + 1)
    finally:
        if fd >= 0:
            os.close(fd)
    if len(data) > MAX_BYTES:
        raise AuthError(f"{label}: exceeds {MAX_BYTES}-byte cap")
    try:
        parsed = json.loads(data.decode("utf-8"))
    except (UnicodeDecodeError, json.JSONDecodeError) as err:
        raise AuthError(f"{label}: invalid JSON: {err}") from None
    return _validate_store(parsed, label)


def _write_store(dir_fd: int, name: str, doc: dict, label: str) -> None:
    payload = (json.dumps(doc, indent=2, sort_keys=True) + "\n").encode("utf-8")
    if len(payload) > MAX_BYTES:
        raise AuthError(f"{label}: exceeds {MAX_BYTES}-byte cap")
    try:
        nofollow.replace_atomic(
            dir_fd,
            name,
            payload,
            sync=flushed,
            prefix=".tracker-auth-",
            mode=0o600,
            check_existing=True,
            label=label,
        )
    except (OSError, ValueError) as err:
        raise AuthError(str(err)) from None


def set_ref(
    ref: str,
    *,
    tracker_type: str,
    method: str,
    host: str | None = None,
    org: str | None = None,
    user: str | None = None,
    env_var: str | None = None,
    token: str | None = None,
    new: bool = False,
    path: str | None = None,
) -> dict:
    """Save under an exclusive flock, refusing replacement if new is set."""
    clean_ref = _validate_ref(ref)
    raw: dict = {"type": tracker_type, "method": method}
    if host is not None:
        raw["host"] = host
    if org is not None:
        raw["org"] = org
    if user is not None:
        raw["user"] = user
    if env_var is not None:
        raw["envVar"] = env_var
    if token is not None:
        raw["token"] = token
    entry = _validate_entry(raw, f"refs.{clean_ref}")
    target, folder, name = _resolve_target(path)
    with _open_dir(folder, create=True, label=target) as dir_fd, _lock(dir_fd, target):
        doc = _read_store(dir_fd, name, target)
        if new and clean_ref in doc["refs"]:
            raise AuthError(f"a login named {clean_ref} exists already")
        doc["refs"][clean_ref] = entry
        _write_store(dir_fd, name, doc, target)
    return mask_entry(entry)


_SCOPED_REFS: contextvars.ContextVar[dict[str, dict] | None] = contextvars.ContextVar("_SCOPED_REFS", default=None)


@contextlib.contextmanager
def scoped_entry(ref: str, entry: dict):
    """Temporarily expose a validated unsaved authRef to in-process get_ref/list_refs calls."""
    clean_ref = _validate_ref(ref)
    clean = _validate_entry(entry, f"authRef.{clean_ref}")
    prev = _SCOPED_REFS.get()
    merged = dict(prev) if prev else {}
    merged[clean_ref] = clean
    tok = _SCOPED_REFS.set(merged)
    try:
        yield
    finally:
        _SCOPED_REFS.reset(tok)


def list_refs(*, path: str | None = None) -> list[dict]:
    """Return all configured auth refs sorted by name with tokens masked; creates nothing if absent."""
    target, folder, name = _resolve_target(path)
    try:
        with _open_dir(folder, create=False, label=target) as dir_fd:
            doc = _read_store(dir_fd, name, target)
        refs = dict(doc["refs"])
    except FileNotFoundError:
        refs = {}
    scoped = _SCOPED_REFS.get()
    if scoped:
        refs.update(scoped)
    return [{"ref": key, **mask_entry(refs[key])} for key in sorted(refs)]


def get_ref(ref: str, *, path: str | None = None) -> dict:
    """Return the unmasked auth entry for trusted in-process drivers; raises AuthError if absent."""
    clean_ref = _validate_ref(ref)
    scoped = _SCOPED_REFS.get()
    if scoped is not None and clean_ref in scoped:
        return dict(scoped[clean_ref])
    target, folder, name = _resolve_target(path)
    try:
        with _open_dir(folder, create=False, label=target) as dir_fd:
            doc = _read_store(dir_fd, name, target)
    except FileNotFoundError:
        raise AuthError(f"authRef {clean_ref!r} not found in tracker-auth.json") from None
    entry = doc["refs"].get(clean_ref)
    if entry is None:
        raise AuthError(f"authRef {clean_ref!r} not found in tracker-auth.json")
    return dict(entry)


def remove_ref(ref: str, *, path: str | None = None) -> None:
    """Remove an auth ref under an exclusive flock; raises AuthError when the ref does not exist."""
    clean_ref = _validate_ref(ref)
    target, folder, name = _resolve_target(path)
    try:
        with _open_dir(folder, create=False, label=target) as dir_fd, _lock(dir_fd, target):
            doc = _read_store(dir_fd, name, target)
            if clean_ref not in doc["refs"]:
                raise AuthError(f"ref {clean_ref!r} not found")
            del doc["refs"][clean_ref]
            _write_store(dir_fd, name, doc, target)
    except FileNotFoundError:
        raise AuthError(f"ref {clean_ref!r} not found") from None


def _take_value(args: list[str], idx: int, flag: str) -> tuple[str, int]:
    if idx + 1 >= len(args):
        raise _UsageError(f"{flag} requires a value")
    return args[idx + 1], idx + 2


def _read_token_stdin() -> str:
    raw = sys.stdin.buffer.read(MAX_TOKEN_BYTES + 3)
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError:
        raise AuthError("token from stdin is not valid UTF-8") from None
    if text.endswith("\r\n"):
        text = text[:-2]
    elif text.endswith("\n"):
        text = text[:-1]
    return _validate_token(text)


def _validate_set_opts(opts: dict) -> dict:
    token_stdin = opts["token_stdin"]
    if opts["tracker_type"] is None or opts["method"] is None:
        raise _UsageError("auth set requires --type and --method")
    if opts["method"] == "token" and not token_stdin:
        raise _UsageError("--method token requires --token-stdin")
    if opts["method"] != "token" and token_stdin:
        raise _UsageError("--token-stdin is only valid with --method token")
    return opts


def _parse_set_args(args: list[str]) -> dict:
    if not args:
        raise _UsageError("auth set requires <ref>")
    opts: dict = {"ref": args[0], "tracker_type": None, "method": None, "host": None, "org": None, "user": None, "env_var": None}
    opts["token_stdin"] = False
    switches = {"--token-stdin": "token_stdin", "--new": "new"}
    value_flags = {"--type": "tracker_type", "--method": "method", "--host": "host", "--org": "org", "--user": "user", "--env-var": "env_var"}
    idx = 1
    while idx < len(args):
        flag = args[idx]
        if flag == "--token":
            raise _UsageError("--token is not accepted on the command line; pass --token-stdin instead")
        if flag in switches:
            key = switches[flag]
            if opts.get(key):
                raise _UsageError(f"{flag} may be given only once")
            opts[key] = True
            idx += 1
        elif flag in value_flags:
            key = value_flags[flag]
            if opts[key] is not None:
                raise _UsageError(f"{flag} may be given only once")
            opts[key], idx = _take_value(args, idx, flag)
        else:
            raise _UsageError(f"unknown option {flag!r}")
    return _validate_set_opts(opts)


def _format_entry(item: dict) -> str:
    details = []
    for field in ("host", "org", "user", "envVar", "token"):
        if field in item:
            details.append(f"{field}={item[field]}")
    suffix = "\t" + " ".join(details) if details else ""
    return f"{item['ref']}\t{item['type']}\t{item['method']}{suffix}"


def _cmd_set(args: list[str]) -> int:
    opts = _parse_set_args(args)
    token = _read_token_stdin() if opts.pop("token_stdin") else None
    saved = set_ref(**opts, token=token)
    sys.stdout.write(f"conveyor: tracker auth set {opts['ref']} ({saved['type']}, {saved['method']}): saved\n")
    return 0


def _cmd_list(args: list[str]) -> int:
    if args == ["--json"]:
        as_json = True
    elif not args:
        as_json = False
    else:
        raise _UsageError("auth list accepts only optional --json")
    items = list_refs()
    if as_json:
        sys.stdout.write(json.dumps(items, indent=2, sort_keys=True) + "\n")
    elif not items:
        sys.stdout.write("No tracker auth entries configured.\n")
    else:
        for item in items:
            sys.stdout.write(_format_entry(item) + "\n")
    return 0


def _cmd_remove(args: list[str]) -> int:
    if len(args) != 1:
        raise _UsageError("auth remove requires <ref>")
    remove_ref(args[0])
    sys.stdout.write(f"conveyor: tracker auth remove {args[0]}: removed\n")
    return 0


def main(argv=None) -> int:
    """CLI entry point for `conveyor.sh tracker auth ...`."""
    args = list(sys.argv[1:] if argv is None else argv)
    try:
        if not args or args in (["--help"], ["-h"]) or args == ["auth", "--help"] or args == ["auth", "-h"]:
            sys.stdout.write(_USAGE + "\n")
            return 0
        if len(args) < 2 or args[0] != "auth":
            raise _UsageError("expected: auth set|list|remove")
        sub, rest = args[1], args[2:]
        if rest in (["--help"], ["-h"]):
            sys.stdout.write(_USAGE + "\n")
            return 0
        if sub == "set":
            return _cmd_set(rest)
        if sub == "list":
            return _cmd_list(rest)
        if sub == "remove":
            return _cmd_remove(rest)
        raise _UsageError(f"unknown auth subcommand {sub!r}")
    except _UsageError as err:
        sys.stderr.write(f"conveyor: tracker: {err}\n{_USAGE}\n")
        return 2
    except AuthError as err:
        sys.stderr.write(f"conveyor: tracker auth: {err}\n")
        return 1


if __name__ == "__main__":
    raise SystemExit(main())

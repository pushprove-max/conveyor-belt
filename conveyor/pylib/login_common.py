# SPDX-License-Identifier: Apache-2.0
"""Shared constants, validation, process lifecycle, and private JSON helpers for the host sign-in broker."""
from __future__ import annotations

import errno
import fcntl
import ipaddress
import json
import os
import re
import signal
import socket
import stat
import time
import urllib.parse
from dataclasses import dataclass

from . import nofollow, tables
from .snapshot import procs

CLI_ALIASES = {"agy": "antigravity"}
SUPPORTED_CLIS = ("claude", "codex", "antigravity", "opencode")
MULTI_ACCOUNT_CLIS = ("claude", "codex")
INTENTS = ("add", "reauth")

DEADLINES = {
    "claude": 600,
    "codex": 900,
    "antigravity": 300,
    "opencode": 900,
}
OPENCODE_POLL_SILENCE = 120
KILL_GRACE_SECONDS = 3.0
MAX_CODE_BYTES = 512
MAX_URL_LENGTH = 4096

TERMINAL_PHASES = frozenset(("succeeded", "failed", "cancelled", "expired"))
ACTIVE_PHASES = frozenset(("starting", "waiting", "verifying", "committing"))

AGY_CALLBACK = "https://antigravity.google/oauth-callback"
AGY_CHALLENGE_PARAMS = frozenset((
    "sarp", "scc", "continue", "plt", "flowName", "flowEntry",
    "authuser", "hl", "tl", "rart", "cid", "gl", "service",
    "ifkv", "osid", "passive", "followup", "ddm", "dsh",
))
AGY_CONTINUE_HOSTS = frozenset((
    "accounts.google.com", "antigravity.google",
    "developers.google.com", "cloud.google.com", "google.com",
))
JOB_ID_RE = re.compile(r"^lg-[0-9]{1,12}-[0-9a-f]{8,24}$")

_OSC_RE = re.compile(r"\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)")
_OSC52_RE = re.compile(rb"\x1b\]52;[^\x07\x1b]*(?:\x07|\x1b\\)")
_CSI_RE = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")
_ESC_RE = re.compile(r"\x1b[@-Z\\-_]")
_CTRL_RE = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]")
_URL_RE = re.compile(r"https://[^\s\"'<>`\]\[()]+")
_ANY_URL_RE = re.compile(r"https?://[^\s\"'<>`\]\[()]+")
_CODEX_CODE_RE = re.compile(r"one-time\s+code\b[^A-Za-z0-9]{0,24}([A-Za-z0-9][A-Za-z0-9-]{3,31})", re.IGNORECASE)
_CLAUDE_PATH_RE = re.compile(r"^/(?:cai/)?oauth/authorize$")
_AGY_AUTH_PATH_RE = re.compile(r"^/o/oauth2/(?:v2/)?auth$")
_AGY_CHALLENGE_PATH_RE = re.compile(r"^/(?:v3/)?signin/continue$")


class LoginError(Exception):
    """Fixed-code error safe to return to callers without leaking secrets or raw CLI output."""

    def __init__(self, code: str, message: str = "", exit_code: int = 1, verification_url: str | None = None):
        super().__init__(message or code)
        self.code = code
        self.message = message or code
        self.exit_code = exit_code
        self.verification_url = verification_url


@dataclass(frozen=True)
class HostPaths:
    home: str
    xdg_config: str
    xdg_data: str
    host: str
    mach: str
    data_dir: str
    st_dir: str
    login_lock: str
    login_state: str
    login_jobs: str
    acct_state: str

    def job_file(self, job_id: str) -> str:
        return os.path.join(self.login_jobs, f"{job_id}.job.json")

    def code_fifo(self, job_id: str) -> str:
        return os.path.join(self.login_jobs, f"{job_id}.code.fifo")

    def code_used(self, job_id: str) -> str:
        return os.path.join(self.login_jobs, f"{job_id}.code.used")

    def cancel_flag(self, job_id: str) -> str:
        return os.path.join(self.login_jobs, f"{job_id}.cancel")

    def stage_dir(self, job_id: str) -> str:
        return os.path.join(self.login_jobs, f"{job_id}.stage")

    def noop_browser(self, job_id: str) -> str:
        return os.path.join(self.login_jobs, f"{job_id}.noop-browser.sh")


def host_paths(env: dict[str, str] | None = None) -> HostPaths:
    """Resolve host.json and machine paths matching lib/paths.sh."""
    e = os.environ if env is None else env
    home = e.get("HOME", "")
    xdg_config = e.get("XDG_CONFIG_HOME") or (os.path.join(home, ".config") if home else "")
    xdg_data = e.get("XDG_DATA_HOME") or (os.path.join(home, ".local", "share") if home else "")
    if not xdg_config:
        raise LoginError("invalid_input", "HOME or XDG_CONFIG_HOME must be set", exit_code=1)
    host = os.path.join(xdg_config, "conveyor", "host.json")
    mach = os.path.join(os.path.dirname(host), "machine")
    data_dir = os.path.join(xdg_data, "conveyor") if xdg_data else ""
    st_dir = e.get("ST", "")
    return HostPaths(
        home=home,
        xdg_config=xdg_config,
        xdg_data=xdg_data,
        host=host,
        mach=mach,
        data_dir=data_dir,
        st_dir=st_dir,
        login_lock=os.path.join(mach, "login.lock"),
        login_state=os.path.join(mach, "login.json"),
        login_jobs=os.path.join(mach, "login-jobs"),
        acct_state=os.path.join(mach, "account-state.json"),
    )


def normalize_cli(cli: str) -> str:
    """Canonicalize provider alias (agy -> antigravity) or raise LoginError."""
    raw = (cli or "").strip().lower()
    canon = CLI_ALIASES.get(raw, raw)
    if canon not in SUPPORTED_CLIS:
        raise LoginError("invalid_input", f"unsupported CLI '{cli}'", exit_code=2)
    return canon


def validate_job_id(job_id: str) -> str:
    if not isinstance(job_id, str) or not JOB_ID_RE.fullmatch(job_id):
        raise LoginError("invalid_input", "invalid job id", exit_code=2)
    return job_id


def now_utc() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def strip_ansi(text: str) -> str:
    """Remove ANSI/OSC/CSI escapes and ASCII control chars (keeping newline and tab)."""
    s = (text or "").replace("\r\n", "\n").replace("\r", "\n")
    s = _OSC_RE.sub("", s)
    s = _CSI_RE.sub("", s)
    s = _ESC_RE.sub("", s)
    return _CTRL_RE.sub("", s)


def strip_osc52_bytes(data: bytes) -> bytes:
    """Strip OSC52 clipboard escape sequences from raw PTY output chunks."""
    return _OSC52_RE.sub(b"", data)


def validate_pasted_code(raw: bytes) -> str:
    """Accept a single bounded UTF-8 line with no control characters."""
    if len(raw) > MAX_CODE_BYTES + 2:
        raise LoginError("code_rejected", "pasted code exceeds maximum length", exit_code=2)
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise LoginError("code_rejected", "pasted code must be valid UTF-8", exit_code=2) from exc
    if text.endswith("\r\n"):
        text = text[:-2]
    elif text.endswith("\n"):
        text = text[:-1]
    if not text:
        raise LoginError("code_rejected", "pasted code must not be empty", exit_code=2)
    if len(text.encode("utf-8")) > MAX_CODE_BYTES:
        raise LoginError("code_rejected", "pasted code exceeds maximum length", exit_code=2)
    if any(ord(ch) < 0x20 or 0x7F <= ord(ch) <= 0x9F for ch in text):
        raise LoginError("code_rejected", "pasted code must be a single line without control characters", exit_code=2)
    return text


def _clean_url_token(token: str) -> str:
    return token.rstrip(".,;:!?")


def _check_https_base(raw_url: str, *, allowed_hosts: frozenset[str]) -> urllib.parse.SplitResult:
    if not raw_url or len(raw_url) > MAX_URL_LENGTH:
        raise LoginError("invalid_url", "URL missing or exceeds length cap")
    if any(ord(ch) <= 0x20 or 0x7F <= ord(ch) <= 0x9F for ch in raw_url):
        raise LoginError("invalid_url", "URL contains whitespace or control characters")
    try:
        parts = urllib.parse.urlsplit(raw_url)
        port = parts.port
    except ValueError as exc:
        raise LoginError("invalid_url", "malformed URL") from exc
    if parts.scheme != "https":
        raise LoginError("invalid_url", "URL must use https")
    if parts.username is not None or parts.password is not None:
        raise LoginError("invalid_url", "URL must not contain userinfo")
    if port is not None:
        raise LoginError("invalid_url", "URL must not specify a port")
    if parts.fragment:
        raise LoginError("invalid_url", "URL must not contain a fragment")
    host = (parts.hostname or "").lower()
    if host not in allowed_hosts:
        raise LoginError("invalid_url", "URL host is not allowed")
    return parts


def _is_loopback_host(host: str | None) -> bool:
    """True for localhost, *.localhost, loopback/unspecified IPs, IPv4-mapped loopback, or shorthand IPv4 loopback."""
    if not host:
        return False
    h = host.strip().lower().rstrip(".")
    if not h:
        return False
    if h == "localhost" or h.endswith(".localhost"):
        return True
    if "%" in h:
        h = h.split("%", 1)[0]
    try:
        ip = ipaddress.ip_address(h)
    except ValueError:
        try:
            ip = ipaddress.IPv4Address(socket.inet_aton(h))
        except OSError:
            return False
    if isinstance(ip, ipaddress.IPv6Address) and ip.ipv4_mapped is not None:
        ip = ip.ipv4_mapped
    return ip.is_loopback or ip.is_unspecified


def complete_stream_text(buf: str, *, eof: bool = False) -> str:
    """Return only complete lines from a streaming buffer, or all text once eof is reached."""
    if eof or not buf:
        return buf
    nl = buf.rfind("\n")
    if buf.endswith("\r"):
        return buf[:nl + 1] if nl >= 0 else ""
    cr = buf.rfind("\r")
    end = max(nl, cr)
    return buf[:end + 1] if end >= 0 else ""


def _has_loopback_redirect(query: str) -> bool:
    for _, val in urllib.parse.parse_qsl(query, keep_blank_values=True):
        cand = val
        for _ in range(2):
            try:
                p = urllib.parse.urlsplit(cand)
            except ValueError:
                break
            if _is_loopback_host(p.hostname):
                return True
            decoded = urllib.parse.unquote(cand)
            if decoded == cand:
                break
            cand = decoded
    return False


def validate_claude_auth_url(raw_url: str) -> str:
    """Validate a Claude OAuth authorization URL (full or shortened opaque form), rejecting loopback redirects."""
    url = _clean_url_token(raw_url)
    parts = _check_https_base(url, allowed_hosts=frozenset(("claude.ai", "claude.com")))
    if not _CLAUDE_PATH_RE.fullmatch(parts.path):
        raise LoginError("invalid_url", "Claude authorization URL path is not allowed")
    if not parts.query:
        raise LoginError("invalid_url", "Claude authorization URL must include a query string")
    if _has_loopback_redirect(parts.query):
        raise LoginError("invalid_url", "loopback redirect URL is rejected for Claude sign-in")
    return url


def parse_claude_auth_url(stdout_text: str) -> str | None:
    """Extract and validate a Claude authorization URL from stdout only."""
    cleaned = strip_ansi(stdout_text)
    for match in _ANY_URL_RE.finditer(cleaned):
        token = _clean_url_token(match.group(0))
        try:
            parts = urllib.parse.urlsplit(token)
        except ValueError:
            continue
        host = (parts.hostname or "").lower()
        if host in ("claude.ai", "claude.com") and _CLAUDE_PATH_RE.fullmatch(parts.path):
            return validate_claude_auth_url(token)
        if _is_loopback_host(host) and ("oauth" in parts.path.lower() or "callback" in parts.path.lower()):
            raise LoginError("invalid_url", "loopback redirect URL is rejected for Claude sign-in")
    return None


def parse_codex_prompt(text: str) -> dict[str, str] | None:
    """Parse Codex device-auth URL and one-time code from ANSI-stripped CLI output."""
    cleaned = strip_ansi(text)
    url = None
    for match in _URL_RE.finditer(cleaned):
        token = _clean_url_token(match.group(0))
        try:
            parts = _check_https_base(token, allowed_hosts=frozenset(("auth.openai.com",)))
        except LoginError:
            continue
        if parts.path == "/codex/device" and not parts.query:
            url = token
            break
    if not url:
        return None
    code_match = _CODEX_CODE_RE.search(cleaned)
    if not code_match:
        return None
    return {"url": url, "code": code_match.group(1)}


def validate_agy_auth_url(raw_url: str) -> str:
    """Validate Antigravity Google OAuth URL and enforce the exact callback URL."""
    url = _clean_url_token(raw_url)
    parts = _check_https_base(url, allowed_hosts=frozenset(("accounts.google.com",)))
    if not _AGY_AUTH_PATH_RE.fullmatch(parts.path):
        raise LoginError("invalid_url", "Antigravity authorization URL path is not allowed")
    params = urllib.parse.parse_qs(parts.query, keep_blank_values=True)
    redirects = params.get("redirect_uri")
    if not redirects or len(redirects) != 1 or redirects[0] != AGY_CALLBACK:
        raise LoginError("invalid_url", "Antigravity authorization URL must use exact callback URL")
    return url


def validate_agy_challenge_url(raw_url: str) -> str:
    """Validate Google VALIDATION_REQUIRED challenge URL with exact allowlisted parameters."""
    url = _clean_url_token(raw_url)
    parts = _check_https_base(url, allowed_hosts=frozenset(("accounts.google.com",)))
    if not _AGY_CHALLENGE_PATH_RE.fullmatch(parts.path):
        raise LoginError("invalid_url", "challenge URL path is not allowed")
    pairs = urllib.parse.parse_qsl(parts.query, keep_blank_values=True)
    if not pairs:
        raise LoginError("invalid_url", "challenge URL must include query parameters")
    for key, val in pairs:
        if key not in AGY_CHALLENGE_PARAMS:
            raise LoginError("invalid_url", f"challenge URL parameter '{key}' is not allowed")
        if key in ("continue", "followup"):
            _check_https_base(val, allowed_hosts=AGY_CONTINUE_HOSTS)
            if _has_loopback_redirect(urllib.parse.urlsplit(val).query):
                raise LoginError("invalid_url", "challenge continuation URL must not redirect to loopback")
    return url


def parse_agy_output(text: str) -> tuple[str, str | None]:
    """Inspect ANSI-stripped Antigravity output.

    Returns ("verification_required", validated_challenge_url_or_None), ("url", validated_auth_url), or ("none", None).
    Raises LoginError("invalid_url", ...) if an OAuth URL fails exact callback validation.
    """
    cleaned = strip_ansi(text)
    if "VALIDATION_REQUIRED" in cleaned:
        for match in _URL_RE.finditer(cleaned):
            token = _clean_url_token(match.group(0))
            try:
                parts = urllib.parse.urlsplit(token)
            except ValueError:
                continue
            if (parts.hostname or "").lower() == "accounts.google.com" and _AGY_CHALLENGE_PATH_RE.fullmatch(parts.path):
                try:
                    return ("verification_required", validate_agy_challenge_url(token))
                except LoginError:
                    return ("verification_required", None)
        return ("verification_required", None)
    for match in _URL_RE.finditer(cleaned):
        token = _clean_url_token(match.group(0))
        try:
            parts = urllib.parse.urlsplit(token)
        except ValueError:
            continue
        if (parts.hostname or "").lower() == "accounts.google.com" and _AGY_AUTH_PATH_RE.fullmatch(parts.path):
            return ("url", validate_agy_auth_url(token))
    return ("none", None)


def validate_prompt_url(cli: str, url: str) -> str:
    """Double-check a prompt URL matches its provider rules."""
    if cli == "claude":
        return validate_claude_auth_url(url)
    if cli == "codex":
        parts = _check_https_base(url, allowed_hosts=frozenset(("auth.openai.com",)))
        if parts.path != "/codex/device" or parts.query:
            raise LoginError("invalid_url", "Codex URL must be https://auth.openai.com/codex/device")
        return url
    if cli == "antigravity":
        return validate_agy_auth_url(url)
    raise LoginError("invalid_url", f"unexpected prompt URL for {cli}")


def ensure_private_dir(path: str) -> None:
    """Create path with mode 0700 and verify it is a non-symlink directory owned by this user."""
    clean = path.rstrip("/") or "/"
    if os.path.islink(clean):
        raise LoginError("invalid_input", f"refusing symlink directory {path}")
    os.makedirs(clean, mode=0o700, exist_ok=True)
    st = os.lstat(clean)
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode):
        raise LoginError("invalid_input", f"path {path} is not a directory")
    if st.st_uid != os.getuid():
        raise LoginError("invalid_input", f"directory {path} is not owned by you")
    os.chmod(clean, 0o700)


def read_private_json(path: str, max_bytes: int = 256 * 1024, *, label: str = "state file") -> dict | None:
    """Read a single-link regular JSON object without following symlinks. Returns None if absent."""
    parent = os.path.dirname(path) or "."
    name = os.path.basename(path)
    if os.path.islink(parent):
        raise LoginError("invalid_input", f"refusing symlink parent for {label}")
    try:
        with nofollow.directory(parent) as dir_fd:
            data = nofollow.read_regular_file(dir_fd, name, max_bytes, label=label)
    except FileNotFoundError:
        return None
    except ValueError as exc:
        raise LoginError("invalid_input", str(exc)) from exc
    except OSError as exc:
        raise LoginError("invalid_input", f"cannot read {label}: {exc.strerror or exc}") from exc
    try:
        obj = json.loads(data.decode("utf-8"))
    except (UnicodeDecodeError, ValueError) as exc:
        raise LoginError("invalid_input", f"{label} is not valid JSON") from exc
    if not isinstance(obj, dict):
        raise LoginError("invalid_input", f"{label} must be a JSON object")
    return obj


def write_private_json(path: str, obj: dict, *, prefix: str = ".login.", label: str = "state file") -> None:
    """Atomically write a mode-0600 JSON object without following symlinks."""
    parent = os.path.dirname(path) or "."
    name = os.path.basename(path)
    ensure_private_dir(parent)
    body = (json.dumps(obj, indent=2, sort_keys=False) + "\n").encode("utf-8")
    try:
        with nofollow.directory(parent) as dir_fd:
            nofollow.replace_atomic(
                dir_fd, name, body, sync=tables.flushed, prefix=prefix, mode=0o600, check_existing=True, label=label
            )
    except (OSError, ValueError) as exc:
        raise LoginError("invalid_input", f"cannot write {label}: {exc}") from exc


def sanitize_state_for_phase(state: dict) -> dict:
    """Erase prompt immediately whenever phase is not waiting."""
    out = dict(state)
    if out.get("phase") != "waiting":
        out["prompt"] = None
    out["updatedAt"] = now_utc()
    return out


def save_login_state(paths: HostPaths, state: dict) -> dict:
    clean = sanitize_state_for_phase(state)
    write_private_json(paths.login_state, clean, prefix=".login.", label="login state")
    return clean


def public_state(state: dict | None) -> dict | None:
    """Return the caller-safe view of login.json (omitting internal pid/pgid/started fields)."""
    if state is None:
        return None
    phase = state.get("phase")
    return {
        "jobId": state.get("jobId"),
        "cli": state.get("cli"),
        "intent": state.get("intent"),
        "account": state.get("account"),
        "phase": phase,
        "prompt": state.get("prompt") if phase == "waiting" else None,
        "error": state.get("error"),
        "errorDetail": state.get("errorDetail"),
        "verificationUrl": state.get("verificationUrl"),
        "expiresAt": state.get("expiresAt"),
        "startedAt": state.get("startedAt"),
        "updatedAt": state.get("updatedAt"),
        "codeAccepted": bool(state.get("codeAccepted", False)),
    }


def open_lock_file(lock_path: str) -> int:
    """Open lock_path with O_NOFOLLOW (mode 0600) and return its fd."""
    parent = os.path.dirname(lock_path) or "."
    name = os.path.basename(lock_path)
    ensure_private_dir(parent)
    if os.path.islink(lock_path):
        raise LoginError("invalid_input", f"refusing symlink lock file {lock_path}")
    flags = os.O_CREAT | os.O_RDWR | getattr(os, "O_NOFOLLOW", 0)
    try:
        with nofollow.directory(parent) as dir_fd:
            fd = os.open(name, flags, 0o600, dir_fd=dir_fd)
    except OSError as exc:
        if exc.errno == errno.ELOOP:
            raise LoginError("invalid_input", f"refusing symlink lock file {lock_path}") from exc
        raise LoginError("invalid_input", f"cannot open lock file {lock_path}: {exc.strerror or exc}") from exc
    st = os.fstat(fd)
    if not stat.S_ISREG(st.st_mode):
        os.close(fd)
        raise LoginError("invalid_input", f"lock file {lock_path} is not a regular file")
    if st.st_uid != os.getuid():
        os.close(fd)
        raise LoginError("invalid_input", f"lock file {lock_path} is not owned by you")
    return fd


def acquire_flock(fd: int, *, blocking: bool = False, timeout: float = 30.0) -> bool:
    """Acquire an exclusive flock, optionally waiting up to timeout seconds."""
    if not blocking:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return True
        except BlockingIOError:
            return False
    deadline = time.monotonic() + timeout
    while True:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return True
        except BlockingIOError:
            if time.monotonic() >= deadline:
                return False
            time.sleep(0.05)


def proc_started(pid: int) -> str | None:
    """Return process lstart string via pylib.snapshot.procs.started(), or None if absent."""
    if not isinstance(pid, int) or isinstance(pid, bool) or pid <= 0:
        return None
    return procs.started(pid)


def proc_alive(pid: int, started: str | None) -> bool:
    """Return True when pid is running (not zombie) and matches recorded lstart via pylib.snapshot.procs.alive()."""
    if not isinstance(pid, int) or isinstance(pid, bool) or pid <= 0 or not started:
        return False
    return procs.alive(pid, started)


def kill_pgid(pgid: int, grace: float = KILL_GRACE_SECONDS) -> None:
    """Send SIGTERM to process group pgid, wait up to grace seconds, then SIGKILL."""
    if not isinstance(pgid, int) or pgid <= 1 or pgid == os.getpgrp():
        return
    try:
        os.killpg(pgid, signal.SIGTERM)
    except ProcessLookupError:
        return
    except PermissionError:
        return
    deadline = time.monotonic() + grace
    while time.monotonic() < deadline:
        try:
            os.killpg(pgid, 0)
        except ProcessLookupError:
            return
        except PermissionError:
            return
        time.sleep(0.05)
    try:
        os.killpg(pgid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        return


def kill_pgid_checked(pgid: int | None, expected_started: str | None, grace: float = KILL_GRACE_SECONDS) -> bool:
    """Verify pgid leader matches expected_started before sending SIGTERM/SIGKILL."""
    if not isinstance(pgid, int) or pgid <= 1 or pgid == os.getpgrp() or not expected_started:
        return False
    if not proc_alive(pgid, expected_started):
        return False
    kill_pgid(pgid, grace=grace)
    return True


def safe_unlink(path: str) -> None:
    try:
        os.unlink(path)
    except FileNotFoundError:
        pass
    except OSError:
        pass


def emit_json(payload: dict) -> None:
    print(json.dumps(payload, sort_keys=False))

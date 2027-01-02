# SPDX-License-Identifier: Apache-2.0
"""Per-repo profile slot leasing, terminal records, pane classification, and HTTP framing helpers."""
from __future__ import annotations

import asyncio
import fcntl
import functools
import hashlib
import json
import os
import re
import shutil
import socket
import stat
import sys
import tempfile
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import IO, Any

if __package__:
    from . import actions as _actions
    from . import cdp as _cdp
else:
    import actions as _actions
    import cdp as _cdp

_REPO_SAFE_RE = re.compile(r'[^a-z0-9_-]+')
MAX_SOCKET_BYTES = 103


def port_bindable(port: int) -> bool:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        try:
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            sock.bind(('127.0.0.1', port))
            return True
        except OSError:
            return False


def service_digest(directory: Path) -> str:
    files = []
    for path in sorted(directory.iterdir()):
        if path.suffix in ('.py', '.js'):
            info = path.stat()
            files.append((path, info.st_mtime_ns, info.st_size))
    return _digest(tuple(files))


@functools.lru_cache(maxsize=1)
def _digest(files: tuple) -> str:
    digest = hashlib.sha256()
    for path, _, size in files:
        digest.update(os.fsencode(path.name) + b'\0')
        digest.update(size.to_bytes(8, 'big'))
        digest.update(path.read_bytes())
    return digest.hexdigest()


def ensure_private_dir(path: Path) -> None:
    """Create or verify a non-symlink directory owned by this user with mode 0700."""
    if not os.path.lexists(path):
        path.parent.mkdir(parents=True, exist_ok=True)
        try:
            os.mkdir(path, 0o700)
        except FileExistsError:
            pass
    fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        st = os.fstat(fd)
        if not stat.S_ISDIR(st.st_mode):
            raise NotADirectoryError(f'unsafe runtime directory {path}: not a directory')
        if st.st_uid != os.getuid():
            raise PermissionError(
                f'unsafe runtime directory {path}: owned by uid {st.st_uid}, expected {os.getuid()}'
            )
        os.fchmod(fd, 0o700)
        if stat.S_IMODE(os.fstat(fd).st_mode) & 0o077:
            raise PermissionError(f'unsafe runtime directory {path}: mode is not 0700')
    finally:
        os.close(fd)


def check_private_socket(path: Path) -> bool:
    """Verify parent dir (non-symlink, owned by uid, mode 0700) and socket (non-symlink S_ISSOCK, owned by uid).

    Returns False when path or its parent does not lexist, True when present and safe, and raises
    OSError/PermissionError on any symlink, wrong owner, loose mode, or non-socket entry.
    """
    parent = path.parent
    if not os.path.lexists(parent):
        return False
    pfd = os.open(parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        pst = os.fstat(pfd)
        if not stat.S_ISDIR(pst.st_mode):
            raise NotADirectoryError(f'unsafe runtime directory {parent}: not a directory')
        if pst.st_uid != os.getuid():
            raise PermissionError(
                f'unsafe runtime directory {parent}: owned by uid {pst.st_uid}, expected {os.getuid()}'
            )
        if stat.S_IMODE(pst.st_mode) & 0o077:
            raise PermissionError(f'unsafe runtime directory {parent}: mode is not 0700')
    finally:
        os.close(pfd)
    try:
        st = os.lstat(path)
    except FileNotFoundError:
        return False
    if not stat.S_ISSOCK(st.st_mode):
        raise PermissionError(f'unsafe browser socket {path}: not a Unix socket')
    if st.st_uid != os.getuid():
        raise PermissionError(
            f'unsafe browser socket {path}: owned by uid {st.st_uid}, expected {os.getuid()}'
        )
    return True


def open_private_log(path: Path) -> int:
    """Open path for append without following symlinks and verify it is a regular file owned by this user."""
    flags = os.O_WRONLY | os.O_CREAT | os.O_APPEND
    if hasattr(os, 'O_NOFOLLOW'):
        flags |= os.O_NOFOLLOW
    fd = os.open(path, flags, 0o600)
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise PermissionError(f'unsafe browser log {path}: not a regular file')
        if st.st_uid != os.getuid():
            raise PermissionError(
                f'unsafe browser log {path}: owned by uid {st.st_uid}, expected {os.getuid()}'
            )
        return fd
    except BaseException:
        os.close(fd)
        raise


def repo_key(repo: str) -> str:
    """Convert an arbitrary repo label or path into a safe, collision-resistant directory key."""
    raw = (repo or 'default').strip()
    slug = _REPO_SAFE_RE.sub('-', raw.lower()).strip('-') or 'default'
    slug = slug[:40]
    digest = hashlib.sha256(raw.encode('utf-8')).hexdigest()[:8]
    return f'{slug}-{digest}'


def classify_panes_dead(stdout: str, expected_sid: str) -> str:
    """Classify tmux list-panes output ('<session_name>\\t<pane_dead>') for expected_sid (fail closed).

    Returns 'dead' only when at least one row is present and every row is '<expected_sid>\\t1';
    returns 'mixed' when both dead and live rows appear, 'live' when only live rows appear,
    or 'unverifiable' when empty, malformed, or naming another session.
    """
    lines = stdout.splitlines()
    if not lines:
        return 'unverifiable'
    saw_dead = False
    saw_live = False
    for line in lines:
        parts = line.split('\t')
        if len(parts) != 2 or parts[0] != expected_sid or parts[1] not in ('0', '1'):
            return 'unverifiable'
        if parts[1] == '1':
            saw_dead = True
        else:
            saw_live = True
    if saw_dead and saw_live:
        return 'mixed'
    if saw_live:
        return 'live'
    return 'dead' if saw_dead else 'unverifiable'


class SlotLeaseManager:
    """Exclusive lowest-free per-repo profile slot leasing backed by flock lockfiles."""

    def __init__(self, profiles_root: Path) -> None:
        self.profiles_root = Path(profiles_root)
        self.profiles_root.mkdir(parents=True, exist_ok=True)
        self._held: dict[str, tuple[str, int, Path, IO[str]]] = {}  # session_id -> (rkey, slot, dir, fh)

    def _slot_taken_in_mem(self, rkey: str, slot: int, owner: str) -> bool:
        return any(
            sid != owner and k == rkey and idx == slot
            for sid, (k, idx, _d, _fh) in self._held.items()
        )

    def lease(self, session_id: str, repo: str, preferred_slot: int | None = None) -> tuple[str, int, Path]:
        existing = self._held.get(session_id)
        rkey = repo_key(repo)
        if existing is not None and existing[0] == rkey:
            return existing[0], existing[1], existing[2]
        if existing is not None:
            self.release(session_id)
        repo_dir = self.profiles_root / rkey
        repo_dir.mkdir(parents=True, exist_ok=True)
        candidates: list[int] = []
        if preferred_slot is not None and preferred_slot >= 0:
            candidates.append(preferred_slot)
        slot = 0
        while True:
            if candidates:
                idx = candidates.pop(0)
            else:
                idx = slot
                slot += 1
                if preferred_slot is not None and idx == preferred_slot:
                    continue
            if self._slot_taken_in_mem(rkey, idx, session_id):
                continue
            slot_dir = repo_dir / f'slot-{idx}'
            slot_dir.mkdir(parents=True, exist_ok=True)
            lock_path = slot_dir / '.cb-slot.lock'
            fd = os.open(lock_path, os.O_CREAT | os.O_RDWR, 0o600)
            fh = os.fdopen(fd, 'r+', encoding='utf-8')
            try:
                fcntl.flock(fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                fh.close()
                continue
            fh.seek(0)
            fh.truncate()
            fh.write(f'{session_id}\n')
            fh.flush()
            self._held[session_id] = (rkey, idx, slot_dir, fh)
            return rkey, idx, slot_dir

    def release(self, session_id: str) -> None:
        held = self._held.pop(session_id, None)
        if held is None:
            return
        fh = held[3]
        try:
            fcntl.flock(fh.fileno(), fcntl.LOCK_UN)
        except OSError:
            pass
        try:
            fh.close()
        except OSError:
            pass

    def release_all(self) -> None:
        for sid in list(self._held):
            self.release(sid)

    def clear_slot_files(self, profile_dir: Path) -> None:
        """Clear browsing storage inside a slot directory while keeping the lockfile intact."""
        if not profile_dir.is_dir():
            return
        for child in profile_dir.iterdir():
            if child.name == '.cb-slot.lock':
                continue
            if child.is_dir() and not child.is_symlink():
                shutil.rmtree(child, ignore_errors=True)
            else:
                try:
                    child.unlink()
                except OSError:
                    pass


@dataclass
class TerminalRecord:
    session_id: str
    repo: str
    port: int
    tmux_socket: str = ''
    tmux_pane: str = ''
    profile_repo_key: str = ''
    slot_index: int | None = None
    profile_dir: str = ''
    fresh: bool = False
    browser_pid: int | None = None
    browser_port: int = 0
    browser_ws_url: str = ''
    browser_uuid: str = ''
    uuid_history: list[str] = field(default_factory=list)
    download_dir: str = ''
    last_error: str = ''
    browser_hint: str = ''
    created_at: float = field(default_factory=time.time)
    last_activity_at: float = field(default_factory=time.time)

    # Runtime-only fields (not serialized)
    proc: Any = field(default=None, repr=False, compare=False)
    cdp: _cdp.CDPClient | None = field(default=None, repr=False, compare=False)
    ctrl: _actions.BrowserController | None = field(default=None, repr=False, compare=False)
    watch_tasks: dict[str, Any] = field(default_factory=dict, repr=False, compare=False)
    auto_watched: set[str] = field(default_factory=set, repr=False, compare=False)
    watch_lock: asyncio.Lock = field(default_factory=asyncio.Lock, repr=False, compare=False)
    server: asyncio.AbstractServer | None = field(default=None, repr=False, compare=False)
    launch_lock: asyncio.Lock = field(default_factory=asyncio.Lock, repr=False, compare=False)
    fresh_tmpdir: str | None = field(default=None, repr=False, compare=False)
    viewer_listeners: set[Any] = field(default_factory=set, repr=False, compare=False)

    def profile_label(self) -> str:
        if self.fresh:
            return 'fresh'
        if self.slot_index is not None:
            return f'Profile {self.slot_index}'
        return 'unassigned'

    def cdp_url(self) -> str:
        return f'http://127.0.0.1:{self.port}'

    def public_ws_url(self) -> str:
        if self.browser_uuid:
            return f'ws://127.0.0.1:{self.port}/devtools/browser/{self.browser_uuid}'
        return ''

    def to_state_dict(self) -> dict[str, Any]:
        return {
            'sessionId': self.session_id,
            'repo': self.repo,
            'port': self.port,
            'tmuxSocket': self.tmux_socket,
            'tmuxPane': self.tmux_pane,
            'profileRepoKey': self.profile_repo_key,
            'slotIndex': self.slot_index,
            'profileDir': self.profile_dir,
            'fresh': self.fresh,
            'browserPid': self.browser_pid,
            'activeTargetId': self.cdp.active_target_id if self.cdp else None,
            'browserPort': self.browser_port,
            'browserWsUrl': self.browser_ws_url,
            'browserUuid': self.browser_uuid,
            'uuidHistory': list(self.uuid_history),
            'downloadDir': self.download_dir,
            'autoWatched': sorted(self.auto_watched),
            'createdAt': self.created_at,
        }

    def status_dict(self) -> dict[str, Any]:
        running = bool(self.cdp is not None and self.cdp.connected)
        pages = self.cdp.page_targets() if running and self.cdp else []
        return {
            'sessionId': self.session_id,
            'repo': self.repo,
            'port': self.port,
            'cdpUrl': self.cdp_url(),
            'wsUrl': self.public_ws_url(),
            'running': running,
            'pid': self.browser_pid if running else None,
            'profileIndex': None if self.fresh else self.slot_index,
            'profileLabel': self.profile_label(),
            'profileDir': self.profile_dir,
            'downloadDir': self.download_dir,
            'fresh': self.fresh,
            'activeTargetId': self.cdp.active_target_id if running and self.cdp else None,
            'tabCount': len(pages),
            'lastError': self.last_error,
            'browserHint': self.browser_hint,
        }


def build_http_response(
    status: int,
    reason: str,
    body: bytes,
    content_type: str = 'application/json; charset=utf-8',
    extra_headers: dict[str, str] | None = None,
) -> bytes:
    lines = [
        f'HTTP/1.1 {status} {reason}',
        f'Content-Type: {content_type}',
        f'Content-Length: {len(body)}',
        'Connection: close',
        'Cache-Control: no-store',
    ]
    if extra_headers:
        for k, v in extra_headers.items():
            lines.append(f'{k}: {v}')
    return ('\r\n'.join(lines) + '\r\n\r\n').encode('latin-1') + body


async def read_http_request(reader: asyncio.StreamReader) -> tuple[str, str, dict[str, str], bytes] | None:
    """Read one HTTP/1.1 request; returns None when client disconnects before sending HTTP bytes."""
    try:
        raw_head = await reader.readuntil(b'\r\n\r\n')
    except (asyncio.IncompleteReadError, asyncio.LimitOverrunError, ConnectionError, OSError):
        return None
    text = raw_head.decode('latin-1', errors='replace')
    lines = text.split('\r\n')
    if not lines or not lines[0].strip():
        return None
    parts = lines[0].split(' ')
    if len(parts) < 2:
        return None
    method, target = parts[0].upper(), parts[1]
    headers: dict[str, str] = {}
    for line in lines[1:]:
        if ':' in line:
            k, v = line.split(':', 1)
            headers[k.strip().lower()] = v.strip()
    cl_raw = headers.get('content-length', '')
    body = b''
    if cl_raw.isdigit():
        cl = int(cl_raw)
        if cl > 0:
            body = await reader.readexactly(cl)
    return method, target, headers, body


async def read_http_response(
    reader: asyncio.StreamReader,
    *,
    method: str = 'GET',
) -> tuple[int, str, dict[str, str], bytes] | None:
    """Read one HTTP/1.x response using Content-Length without waiting for EOF; None on invalid framing."""
    raw_head = await reader.readuntil(b'\r\n\r\n')
    head_text = raw_head[:-4].decode('latin-1', errors='replace')
    lines = head_text.split('\r\n')
    if not lines or not lines[0].strip():
        return None
    parts = lines[0].split(' ', 2)
    if len(parts) < 2 or not parts[0].startswith('HTTP/') or not (parts[1].isascii() and parts[1].isdigit()):
        return None
    status_code = int(parts[1])
    if not (100 <= status_code <= 599):
        return None
    reason = parts[2] if len(parts) >= 3 else 'OK'
    headers: dict[str, str] = {}
    for line in lines[1:]:
        if ':' not in line:
            return None
        k, v = line.split(':', 1)
        key, val = k.strip().lower(), v.strip()
        if key == 'content-length' and key in headers and headers[key] != val:
            return None
        headers[key] = val
    if method.upper() == 'HEAD' or status_code in (204, 304) or status_code < 200:
        return status_code, reason, headers, b''
    if 'content-length' in headers:
        cl_raw = headers['content-length']
        if not (cl_raw.isascii() and cl_raw.isdigit()):
            return None
        cl = int(cl_raw)
        body = await reader.readexactly(cl) if cl > 0 else b''
        return status_code, reason, headers, body
    if 'transfer-encoding' in headers:
        return None
    return status_code, reason, headers, await reader.read()


def save_state(runtime_dir: Path, state_path: Path, terminals: dict[str, TerminalRecord]) -> None:
    payload = {
        'version': 1,
        'terminals': {sid: rec.to_state_dict() for sid, rec in terminals.items()},
    }
    data = json.dumps(payload, indent=2, sort_keys=True)
    fd, tmp_path = tempfile.mkstemp(prefix='.state.', dir=str(runtime_dir))
    try:
        with os.fdopen(fd, 'w', encoding='utf-8') as fh:
            fh.write(data)
        os.chmod(tmp_path, 0o600)
        os.replace(tmp_path, state_path)
    finally:
        if os.path.exists(tmp_path):
            try:
                os.unlink(tmp_path)
            except OSError:
                pass


def load_state(runtime_dir: Path, state_path: Path) -> dict[str, dict[str, Any]]:
    try:
        lst = os.lstat(state_path)
    except FileNotFoundError:
        return {}
    except OSError as exc:
        print(f'browserd: could not read state file {state_path}: {exc}', file=sys.stderr, flush=True)
        raise
    try:
        if not stat.S_ISREG(lst.st_mode):
            raise OSError('not a regular file')
        flags = os.O_RDONLY | getattr(os, 'O_NOFOLLOW', 0) | getattr(os, 'O_NONBLOCK', 0)
        fd = os.open(state_path, flags)
        try:
            if not stat.S_ISREG(os.fstat(fd).st_mode):
                raise OSError('not a regular file')
            with os.fdopen(fd, 'r', encoding='utf-8') as fh:
                fd = -1
                raw = json.loads(fh.read())
        finally:
            if fd >= 0:
                os.close(fd)
        if not isinstance(raw, dict):
            raise TypeError('top-level JSON value must be an object')
        terms = raw.get('terminals')
        if not isinstance(terms, dict):
            raise TypeError('terminals value must be an object')
        return terms
    except (OSError, ValueError, TypeError) as exc:
        print(f'browserd: could not read state file {state_path}: {exc}', file=sys.stderr, flush=True)
        stamp = time.time_ns()
        keep = runtime_dir / f'{state_path.name}.bad-{stamp}'
        idx = 1
        while os.path.lexists(keep):
            keep = runtime_dir / f'{state_path.name}.bad-{stamp}-{idx}'
            idx += 1
        os.replace(state_path, keep)
        return {}

# SPDX-License-Identifier: Apache-2.0
"""Binary stdin/stdout relay for `browserd.py relay <raw-sid>` over isolated `ssh -T`."""
from __future__ import annotations

import argparse
import asyncio
import fcntl
import http.client
import json
import os
import re
import select
import signal
import socket
import struct
import subprocess
import sys
import time
from contextlib import ExitStack, contextmanager
from pathlib import Path
from typing import Any
from urllib.parse import quote

if __package__:
    from . import cdp as _cdp
    from . import cli as _cli
    from . import launch as _launch
    from . import slots as _slots
else:
    import cdp as _cdp
    import cli as _cli
    import launch as _launch
    import slots as _slots

RELAY_FRAME_TEXT = 1
RELAY_FRAME_BIN = 2
RELAY_HDR_STRUCT = struct.Struct('!BI')
RELAY_MAX_FRAME_BYTES = 16 * 1024 * 1024
RELAY_MAX_INFLIGHT = 2
RELAY_MAX_CTRL_PEEK = 512
RELAY_START_TIMEOUT = 5.0
SERVICE_ERROR = 'could not start browser service: '
RELAY_READ_CHUNK = 32 * 1024

_SESSION_ID_RE = re.compile(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$')
_API_HEADER = 'X-Conveyor-Browser'
_API_VALUE = '1'


def pack_relay_frame(kind: int, payload: bytes) -> bytes:
    """Encode one relay frame as `[uint8 kind][uint32 BE length][payload]`."""
    if kind not in (RELAY_FRAME_TEXT, RELAY_FRAME_BIN):
        raise ValueError(f'invalid relay frame kind: {kind!r}')
    if len(payload) > RELAY_MAX_FRAME_BYTES:
        raise ValueError(f'relay frame exceeds {RELAY_MAX_FRAME_BYTES} bytes: {len(payload)}')
    return RELAY_HDR_STRUCT.pack(kind, len(payload)) + payload


class RelayFrameDecoder:
    """Incremental decoder for `[uint8 kind][uint32 BE length][payload]` streams."""

    def __init__(self, *, max_frame_bytes: int = RELAY_MAX_FRAME_BYTES) -> None:
        self._buf = bytearray()
        self._max_frame_bytes = max_frame_bytes

    def feed(self, chunk: bytes) -> list[tuple[int, bytes]]:
        if chunk:
            self._buf.extend(chunk)
        out: list[tuple[int, bytes]] = []
        hdr_size = RELAY_HDR_STRUCT.size
        while len(self._buf) >= hdr_size:
            kind, length = RELAY_HDR_STRUCT.unpack_from(self._buf, 0)
            if kind not in (RELAY_FRAME_TEXT, RELAY_FRAME_BIN):
                raise ValueError(f'unknown relay frame kind: {kind}')
            if length > self._max_frame_bytes:
                raise ValueError(f'relay frame too large: {length} bytes')
            end = hdr_size + length
            if len(self._buf) < end:
                break
            payload = bytes(self._buf[hdr_size:end])
            del self._buf[:end]
            out.append((kind, payload))
        return out


def parse_ctrl_ack_stream(text: str) -> tuple[str | None, Any]:
    """Peek at small JSON control frames for relay backpressure ack/stream state."""
    if len(text) > RELAY_MAX_CTRL_PEEK:
        return None, None
    stripped = text.strip()
    if not (stripped.startswith('{') and stripped.endswith('}')):
        return None, None
    if '"ack"' not in stripped and '"stream"' not in stripped:
        return None, None
    try:
        msg = json.loads(stripped)
    except ValueError:
        return None, None
    if not isinstance(msg, dict):
        return None, None
    t = msg.get('type')
    if t == 'ack':
        raw = msg.get('count', 1)
        cnt = raw if isinstance(raw, int) and not isinstance(raw, bool) and raw > 0 else 1
        return 'ack', cnt
    if t == 'stream' and isinstance(msg.get('active'), bool):
        return 'stream', msg['active']
    return None, None


def _log_err(msg: str) -> None:
    print(f'browserd relay: {msg}', file=sys.stderr, flush=True)


def _unix_req(
    sock_path: Path,
    method: str,
    path: str,
    payload: dict[str, Any] | None = None,
    timeout: float = 3.0,
    legacy: ExitStack | None = None,
) -> tuple[int, dict[str, Any]]:
    if not _slots.check_private_socket(sock_path):
        raise FileNotFoundError(str(sock_path))
    conn = _cli.UnixHTTPConnection(str(sock_path), timeout=timeout)
    try:
        headers = {_API_HEADER: _API_VALUE}
        body = None
        if payload is not None:
            body = json.dumps(payload).encode('utf-8')
            headers['Content-Type'] = 'application/json'
        if legacy is not None:
            conn.connect()
            legacy.enter_context(_legacy_exit(conn.sock))
        conn.request(method, path, body=body, headers=headers)
        resp = conn.getresponse()
        raw = resp.read()
        data = json.loads(raw.decode('utf-8')) if raw else {}
        return resp.status, data if isinstance(data, dict) else {}
    finally:
        conn.close()


def _wait_stopped(sock_path: Path) -> None:
    deadline = time.monotonic() + RELAY_START_TIMEOUT
    while _slots.check_private_socket(sock_path):
        if time.monotonic() >= deadline:
            raise RuntimeError('old browser service did not stop within 5 seconds')
        time.sleep(0.05)


def _health(sock_path: Path) -> str | None:
    try:
        status, data = _unix_req(sock_path, 'GET', '/health', timeout=1.5)
    except (FileNotFoundError, ConnectionRefusedError):
        return None
    except (ConnectionResetError, BrokenPipeError):
        # RemoteDisconnected is a ConnectionResetError. SIGTERM can drop a probe
        # before the daemon has released its ports and profile locks.
        _wait_stopped(sock_path)
        return None
    if status != 200 or not data.get('ok'):
        raise RuntimeError(f'browserd health check failed (HTTP {status})')
    return data.get('digest') or ''


@contextmanager
def _legacy_exit(peer: socket.socket):
    # Pre-digest daemons can hang after /shutdown even after unlinking the socket.
    # Watch the peer of that exact request, never a PID from saved state.
    with ExitStack() as stack:
        if sys.platform == 'darwin':
            pid = peer.getsockopt(0, 2)  # SOL_LOCAL, LOCAL_PEERPID
        else:
            pid, _, _ = struct.unpack('3i', peer.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))
        if pid == os.getpid():
            yield
            return
        if pid <= 1:
            raise RuntimeError('cannot identify old browser service process')
        if sys.platform == 'darwin':
            queue = select.kqueue()
            stack.callback(queue.close)
            event = select.kevent(pid, filter=select.KQ_FILTER_PROC, flags=select.KQ_EV_ADD,
                                  fflags=select.KQ_NOTE_EXIT)
            queue.control([event], 0, 0)

            def exited():
                return queue.control(None, 1, 2)
        else:
            watch = os.pidfd_open(pid)
            stack.callback(os.close, watch)
            poller = select.poll()
            poller.register(watch, select.POLLIN)

            def exited():
                return poller.poll(2000)
        yield
        if not exited():
            print('browserd: old service stalled on shutdown, stopping it', file=sys.stderr, flush=True)
            try:
                if sys.platform == 'darwin':
                    os.kill(pid, signal.SIGKILL)
                else:
                    signal.pidfd_send_signal(watch, signal.SIGKILL)
            except ProcessLookupError:
                return
            if not exited():
                raise RuntimeError('old browser service did not exit')


def _shutdown(sock_path: Path, *, legacy: bool) -> None:
    with ExitStack() as stack:
        status, data = _unix_req(sock_path, 'POST', '/shutdown', {'closeBrowsers': False},
                                 legacy=stack if legacy else None)
        if status != 200 or not data.get('stopping'):
            raise RuntimeError(f'browserd shutdown failed (HTTP {status})')
    if not legacy:
        _wait_stopped(sock_path)


def ensure_daemon(sock_path: Path, *, script: Path, python=lambda: sys.executable,
                  profiles_dir=None, popen=subprocess.Popen, scope_check=None, use_scope=True) -> None:
    rt_dir = sock_path.parent
    if len(os.fsencode(sock_path)) > _slots.MAX_SOCKET_BYTES:
        raise RuntimeError(f'browserd socket path exceeds {_slots.MAX_SOCKET_BYTES} bytes: {sock_path}')
    _slots.ensure_private_dir(rt_dir)
    with os.fdopen(_slots.open_private_log(rt_dir / 'browserd.lock'), 'a') as lock:
        # Board threads, SSH reservations and relay processes share this lock through readiness.
        fcntl.flock(lock, fcntl.LOCK_EX)
        if not script.is_file():
            raise RuntimeError(f'browser daemon script not found: {script}')
        expected = _slots.service_digest(script.resolve().parent)
        running = _health(sock_path)
        if running == expected:
            return
        py = python()
        if not py:
            raise RuntimeError('browser daemon needs Python 3.9 or later on PATH')
        cmd = [py, '-B', str(script), '--runtime-dir', str(rt_dir)]
        prof = str(profiles_dir) if profiles_dir else (os.environ.get('CB_BROWSER_PROFILES_DIR') or '').strip()
        if prof:
            cmd.extend(['--profiles-dir', prof])
        if use_scope and not (os.environ.get('CB_BROWSER_STATE_DIR') or '').strip():
            cmd, _ = _launch.wrap_linux_scope(cmd, scope_check=scope_check)
        log_path = rt_dir / 'browserd.log'
        with os.fdopen(_slots.open_private_log(log_path), 'a') as log:
            if running is not None:
                _shutdown(sock_path, legacy=running == '')
            proc = popen(cmd, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=log,
                         start_new_session=True, close_fds=True)
        deadline = time.monotonic() + RELAY_START_TIMEOUT
        while time.monotonic() < deadline:
            running = _health(sock_path)
            if running == expected:
                return
            if running is not None:
                raise RuntimeError('browser service started with the wrong code digest')
            if proc.poll() is not None:
                raise RuntimeError(f'browser service exited with status {proc.returncode} (see {log_path})')
            time.sleep(0.05)
        raise RuntimeError(f'browserd did not become ready at {sock_path} (see {log_path})')


def ensure_daemon_and_resolve(
    session_id: str,
    *,
    repo: str = 'default',
    tmux_socket: str = '',
    runtime_dir: Path | None = None,
    profiles_dir: Path | None = None,
    popen: Any = subprocess.Popen,
) -> int:
    """Ensure local browserd is running, resolve/reserve session_id, and return its loopback port."""
    if __package__:
        from . import browserd as _browserd
    else:
        import browserd as _browserd

    rt_dir = Path(runtime_dir) if runtime_dir else _browserd.default_runtime_dir()
    sock_path = rt_dir / 'browserd.sock'
    ensure_daemon(sock_path, script=Path(__file__).resolve().with_name('browserd.py'),
                  profiles_dir=profiles_dir, popen=popen, use_scope=runtime_dir is None)

    st, data = _unix_req(sock_path, 'GET', f'/resolve?sessionId={quote(session_id, safe="")}')
    if st == 404:
        st, data = _unix_req(
            sock_path,
            'POST',
            '/reserve',
            {'sessionId': session_id, 'repo': repo or 'default', 'tmuxSocket': tmux_socket or ''},
        )
    if st != 200:
        raise RuntimeError(str(data.get('error') or f'browserd resolve/reserve failed (HTTP {st})'))
    port = data.get('port')
    if not isinstance(port, int) or isinstance(port, bool) or not (1 <= port <= 65535):
        raise RuntimeError(f'browserd returned invalid port for {session_id}: {port!r}')
    return port


def _write_all(fd: int, data: bytes) -> None:
    view = memoryview(data)
    written = 0
    total = len(data)
    while written < total:
        n = os.write(fd, view[written:])
        if n <= 0:
            raise BrokenPipeError('relay stdout closed')
        written += n


async def bridge_viewer_ws(
    viewer_url: str,
    stdin_fd: int,
    stdout_fd: int,
    *,
    max_inflight: int = RELAY_MAX_INFLIGHT,
    extra_headers: dict[str, str] | None = None,
) -> int:
    """Bridge viewer WebSocket frames and stdin/stdout relay framing with latest-frame-wins backpressure."""
    headers = dict(extra_headers) if extra_headers is not None else {_API_HEADER: _API_VALUE}
    ws = await _cdp.AsyncWebSocket.connect(viewer_url, extra_headers=headers, timeout=10.0)
    loop = asyncio.get_running_loop()
    in_queue: asyncio.Queue[bytes | None] = asyncio.Queue()
    write_lock = asyncio.Lock()
    stop_event = asyncio.Event()
    unacked = 0
    pending_binary: bytes | None = None

    def _stdin_reader() -> None:
        try:
            while not stop_event.is_set():
                chunk = os.read(stdin_fd, RELAY_READ_CHUNK)
                if not chunk:
                    break
                loop.call_soon_threadsafe(in_queue.put_nowait, chunk)
        except OSError:
            pass
        finally:
            loop.call_soon_threadsafe(in_queue.put_nowait, None)

    async def _emit(kind: int, payload: bytes) -> bool:
        frame = pack_relay_frame(kind, payload)
        async with write_lock:
            try:
                await asyncio.to_thread(_write_all, stdout_fd, frame)
                return True
            except (BrokenPipeError, OSError):
                stop_event.set()
                return False

    async def _release_ack(count: int) -> None:
        nonlocal unacked, pending_binary
        unacked = max(0, unacked - max(1, count))
        if pending_binary is not None and unacked < max_inflight:
            nxt = pending_binary
            pending_binary = None
            unacked += 1
            await _emit(RELAY_FRAME_BIN, nxt)

    async def _pump_stdin() -> None:
        nonlocal unacked, pending_binary
        decoder = RelayFrameDecoder()
        while not stop_event.is_set():
            chunk = await in_queue.get()
            if chunk is None:
                stop_event.set()
                return
            try:
                frames = decoder.feed(chunk)
            except ValueError as exc:
                _log_err(f'invalid client frame: {exc}')
                stop_event.set()
                return
            for kind, payload in frames:
                if kind == RELAY_FRAME_TEXT:
                    text = payload.decode('utf-8', errors='replace')
                    ctrl_kind, ctrl_val = parse_ctrl_ack_stream(text)
                    if ctrl_kind == 'ack':
                        await _release_ack(ctrl_val)
                    elif ctrl_kind == 'stream' and ctrl_val is False:
                        unacked = 0
                        pending_binary = None
                    await ws.send_text(text)
                else:
                    await _release_ack(1)
                    await ws.send_binary(payload)

    async def _pump_ws() -> None:
        nonlocal unacked, pending_binary
        while not stop_event.is_set():
            op, data = await ws.recv()
            if op == _cdp.OP_CLOSE:
                stop_event.set()
                return
            if op == _cdp.OP_TEXT:
                if not await _emit(RELAY_FRAME_TEXT, data):
                    return
            elif op == _cdp.OP_BINARY:
                if unacked < max_inflight:
                    unacked += 1
                    if not await _emit(RELAY_FRAME_BIN, data):
                        return
                else:
                    # Drop stale frames on the remote host before they cross the WAN.
                    pending_binary = data

    import threading
    reader_thread = threading.Thread(target=_stdin_reader, name='cb-relay-stdin', daemon=True)
    reader_thread.start()
    t_in = asyncio.create_task(_pump_stdin())
    t_ws = asyncio.create_task(_pump_ws())
    try:
        done, pending = await asyncio.wait({t_in, t_ws}, return_when=asyncio.FIRST_COMPLETED)
        stop_event.set()
        for t in pending:
            t.cancel()
        await asyncio.gather(*pending, return_exceptions=True)
        for t in done:
            exc = t.exception()
            if exc is not None and not isinstance(exc, (_cdp.WebSocketClosed, OSError, asyncio.CancelledError)):
                _log_err(f'stream error: {exc}')
                return 1
        return 0
    finally:
        stop_event.set()
        # Closing the viewer WS unsubscribes ScreencastHub without closing Chromium.
        await ws.close()


async def _run_relay(args: argparse.Namespace) -> int:
    sid = args.session_id.strip()
    if not _SESSION_ID_RE.fullmatch(sid):
        _log_err(f'invalid session id: {sid!r}')
        return 65
    try:
        port = ensure_daemon_and_resolve(
            sid,
            repo=args.repo,
            tmux_socket=args.tmux_socket,
            runtime_dir=Path(args.runtime_dir) if args.runtime_dir else None,
            profiles_dir=Path(args.profiles_dir) if args.profiles_dir else None,
        )
    except (OSError, RuntimeError, ValueError, http.client.HTTPException) as exc:
        _log_err(SERVICE_ERROR + str(exc))
        return 1
    viewer_url = f'ws://127.0.0.1:{port}/cb/v1/viewer'
    try:
        return await bridge_viewer_ws(viewer_url, sys.stdin.buffer.fileno(), sys.stdout.buffer.fileno())
    except (OSError, TimeoutError, _cdp.CDPError, _cdp.WebSocketClosed) as exc:
        _log_err(f'could not connect to viewer at {viewer_url}: {exc}')
        return 1


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog='browserd.py relay', description='Bridge browser viewer over binary stdin/stdout')
    parser.add_argument('session_id')
    parser.add_argument('--repo', default='default')
    parser.add_argument('--tmux-socket', default='')
    parser.add_argument('--runtime-dir', default='')
    parser.add_argument('--profiles-dir', default='')
    args = parser.parse_args(argv)
    return asyncio.run(_run_relay(args))

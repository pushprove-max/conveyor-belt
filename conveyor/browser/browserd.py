# SPDX-License-Identifier: Apache-2.0
"""Standalone per-user per-host browser daemon (asyncio HTTP/WS proxy, repo profile slots, reaping)."""
from __future__ import annotations

import argparse
import asyncio
import base64
import json
import os
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
from collections.abc import Callable
from http import HTTPStatus
from pathlib import Path
from typing import Any
from urllib.parse import parse_qs, urlparse

if __package__:
    from . import actions as _actions
    from . import cdp as _cdp
    from . import launch as _launch
    from . import relay as _relay
    from . import slots as _slots
    from . import viewer as _viewer
    from . import watch
else:
    import actions as _actions
    import cdp as _cdp
    import launch as _launch
    import relay as _relay
    import slots as _slots
    import viewer as _viewer
    import watch

# Re-export slot/HTTP helpers so callers importing browserd directly keep working.
SlotLeaseManager = _slots.SlotLeaseManager
TerminalRecord = _slots.TerminalRecord
build_http_response = _slots.build_http_response
classify_panes_dead = _slots.classify_panes_dead
read_http_request = _slots.read_http_request
repo_key = _slots.repo_key
_build_http_response = build_http_response
_read_http_request = read_http_request

DEFAULT_PORT_MIN = 20000
DEFAULT_PORT_MAX = 28999
API_HEADER = 'x-conveyor-browser'
API_HEADER_VALUE = '1'
REAP_INTERVAL_SEC = 15.0

_TMUX_NOT_FOUND = (
    "can't find session",
    'no such session',
    'session not found',
    'no current target',
)
_DEVTOOLS_BROWSER_RE = re.compile(r'^(/devtools/browser/)([^/?#]+)(.*)$')
_LAUNCH_ERRORS = (_launch.BrowserNotFoundError, _launch.BrowserLaunchError, _cdp.CDPError, OSError, TimeoutError)


def default_runtime_dir(env: dict[str, str] | None = None) -> Path:
    e = os.environ if env is None else env
    override = e.get('CB_BROWSER_STATE_DIR', '').strip()
    if override:
        return Path(override)
    xdg_rt = e.get('XDG_RUNTIME_DIR', '').strip()
    if xdg_rt:
        return Path(xdg_rt) / 'conveyor-browser'
    return Path(f'/tmp/cb-{os.getuid()}')


def default_profiles_dir(env: dict[str, str] | None = None) -> Path:
    e = os.environ if env is None else env
    override = e.get('CB_BROWSER_PROFILES_DIR', '').strip()
    if override:
        return Path(override)
    xdg_state = e.get('XDG_STATE_HOME', '').strip()
    home = Path(e.get('HOME') or str(Path.home()))
    base = Path(xdg_state) if xdg_state else (home / '.local' / 'state')
    return base / 'conveyor' / 'browser' / 'profiles'


def default_control_socket(env: dict[str, str] | None = None) -> Path:
    return default_runtime_dir(env) / 'browserd.sock'


def _default_pid_alive(pid: int | None) -> bool:
    if not isinstance(pid, int) or pid <= 0:
        return False
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


class BrowserDaemon:
    """Per-user per-host browser daemon serving fixed loopback ports and a Unix control socket."""

    def __init__(
        self,
        *,
        runtime_dir: Path | None = None,
        profiles_dir: Path | None = None,
        port_min: int = DEFAULT_PORT_MIN,
        port_max: int = DEFAULT_PORT_MAX,
        launcher: Callable[..., _launch.LaunchedBrowser] = _launch.launch_browser,
        pid_alive_fn: Callable[[int | None], bool] = _default_pid_alive,
        tmux_runner: Callable[[list[str]], subprocess.CompletedProcess] | None = None,
        kill_fn: Callable[[Any], None] = _launch.terminate_process,
        reap_interval: float = REAP_INTERVAL_SEC,
        console_limit: int = _cdp.DEFAULT_BUFFER_LIMIT,
        network_limit: int = _cdp.DEFAULT_BUFFER_LIMIT,
    ) -> None:
        self.runtime_dir = Path(runtime_dir) if runtime_dir else default_runtime_dir()
        _slots.ensure_private_dir(self.runtime_dir)
        self.profiles_dir = Path(profiles_dir) if profiles_dir else default_profiles_dir()
        self.state_path = self.runtime_dir / 'state.json'
        self.sock_path = self.runtime_dir / 'browserd.sock'
        self.port_min = port_min
        self.port_max = port_max
        self._launcher = launcher
        self._pid_alive = pid_alive_fn
        self._tmux_runner = tmux_runner or self._default_tmux_runner
        self._kill_fn = kill_fn
        self._reap_interval = reap_interval
        self._console_limit = console_limit
        self._network_limit = network_limit
        self.slots = SlotLeaseManager(self.profiles_dir)
        self.terminals: dict[str, TerminalRecord] = {}
        self._control_server: asyncio.AbstractServer | None = None
        self._reap_task: asyncio.Task[None] | None = None
        self.digest = _slots.service_digest(Path(__file__).resolve().parent)
        self._writers: set[asyncio.StreamWriter] = set()
        self.viewers: set[_cdp.AsyncWebSocket] = set()
        self._stopping = False
        self._stop_event = asyncio.Event()
        self._bg_tasks: set[asyncio.Task[Any]] = set()

    def _default_tmux_runner(self, args: list[str]) -> subprocess.CompletedProcess:
        tmux = shutil.which('tmux') or 'tmux'
        return subprocess.run([tmux, *args], capture_output=True, text=True, timeout=5, check=False)

    def _save_state(self) -> None:
        _slots.save_state(self.runtime_dir, self.state_path, self.terminals)

    def _load_state(self) -> dict[str, dict[str, Any]]:
        return _slots.load_state(self.runtime_dir, self.state_path)

    def _alloc_port(self, preferred: int | None = None) -> int:
        used = {r.port for r in self.terminals.values()}
        if (
            preferred is not None
            and preferred not in used
            and self.port_min <= preferred <= self.port_max
            and _slots.port_bindable(preferred)
        ):
            return preferred
        if self.port_min == 0 and self.port_max == 0:
            s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
            try:
                s.bind(('127.0.0.1', 0))
                return s.getsockname()[1]
            finally:
                s.close()
        for port in range(self.port_min, self.port_max + 1):
            if port not in used and _slots.port_bindable(port):
                return port
        raise RuntimeError(f'no free loopback ports in range {self.port_min}-{self.port_max}')

    async def start(self) -> None:
        saved = self._load_state()
        for sid, data in saved.items():
            try:
                await self._restore_terminal(sid, data)
            except OSError as exc:
                print(f'browserd: could not restore {sid}: {exc}', file=sys.stderr, flush=True)
                continue
        if self.sock_path.exists():
            try:
                self.sock_path.unlink()
            except OSError:
                pass
        self._control_server = await asyncio.start_unix_server(
            self._handle_control_conn,
            path=str(self.sock_path),
            **({'cleanup_socket': False} if sys.version_info >= (3, 13) else {}),
        )
        try:
            os.chmod(self.sock_path, 0o600)
        except OSError:
            self._control_server.close()
            await self._control_server.wait_closed()
            self._control_server = None
            raise
        if self._reap_interval > 0:
            self._reap_task = asyncio.create_task(self._reap_loop())

    async def stop(self, *, close_browsers: bool = False) -> None:
        if self._stopping:
            return await self._stop_event.wait()
        self._stopping = True
        if not close_browsers and any(rec.cdp for rec in self.terminals.values()):
            try:
                self._save_state()
            except OSError as exc:
                print(f'browserd: could not save active tabs: {exc}', file=sys.stderr, flush=True)
        if self.viewers:
            await asyncio.wait([asyncio.create_task(ws.close(1012)) for ws in self.viewers], timeout=1)
        for writer in self._writers:
            writer.transport.abort()
        if self._reap_task is not None:
            self._reap_task.cancel()
            await asyncio.gather(self._reap_task, return_exceptions=True)
            self._reap_task = None
        for rec in list(self.terminals.values()):
            if rec.server is not None:
                rec.server.close()
                await rec.server.wait_closed()
                rec.server = None
            if close_browsers:
                await self._close_browser(rec)
            elif rec.cdp is not None:
                watch.stop_all(rec)
                await rec.cdp.close()
                rec.cdp = None
                rec.ctrl = None
        self.slots.release_all()
        self.sock_path.unlink(missing_ok=True)
        if self._control_server is not None:
            self._control_server.close()
            await self._control_server.wait_closed()
            self._control_server = None
        self._stop_event.set()

    async def _restore_terminal(self, sid: str, data: dict[str, Any]) -> None:
        port = int(data.get('port') or 0)
        if port <= 0 or not _slots.port_bindable(port):
            port = self._alloc_port()
        auto_watched_raw = data.get('autoWatched')
        auto_watched = {p for p in auto_watched_raw if isinstance(p, str) and p} if isinstance(auto_watched_raw, list) else set()
        rec = TerminalRecord(
            session_id=sid,
            repo=str(data.get('repo') or 'default'),
            port=port,
            tmux_socket=str(data.get('tmuxSocket') or ''),
            tmux_pane=str(data.get('tmuxPane') or ''),
            profile_repo_key=str(data.get('profileRepoKey') or ''),
            slot_index=data.get('slotIndex'),
            profile_dir=str(data.get('profileDir') or ''),
            fresh=bool(data.get('fresh')),
            browser_pid=data.get('browserPid'),
            browser_port=int(data.get('browserPort') or 0),
            browser_ws_url=str(data.get('browserWsUrl') or ''),
            auto_watched=auto_watched,
            browser_uuid=str(data.get('browserUuid') or ''),
            uuid_history=list(data.get('uuidHistory') or []),
            download_dir=str(data.get('downloadDir') or ''),
            created_at=float(data.get('createdAt') or time.time()),
        )
        if not rec.fresh and rec.slot_index is not None:
            try:
                rkey, idx, sdir = self.slots.lease(sid, rec.repo, preferred_slot=rec.slot_index)
                rec.profile_repo_key = rkey
                rec.slot_index = idx
                rec.profile_dir = str(sdir)
            except OSError as exc:
                print(f'browserd: could not re-lease slot for {sid}: {exc}', file=sys.stderr, flush=True)
        rec.server = await asyncio.start_server(
            lambda r, w, term=rec: self._handle_term_conn(term, r, w),
            host='127.0.0.1',
            port=rec.port,
        )
        self.terminals[sid] = rec
        # Re-adopt a live browser process from saved state without spawning a replacement.
        if rec.browser_pid and rec.browser_ws_url and self._pid_alive(rec.browser_pid):
            try:
                await self._attach_cdp(rec, rec.browser_ws_url)
                active = data.get('activeTargetId')
                if isinstance(active, str) and active in rec.cdp.targets:
                    rec.cdp.active_target_id = active
            except (OSError, TimeoutError, _cdp.CDPError, _cdp.WebSocketClosed) as exc:
                rec.last_error = f're-adopt failed: {exc}'
                rec.cdp = None
                rec.ctrl = None
                rec.browser_pid = None
                rec.browser_port = 0
                rec.browser_ws_url = ''
        else:
            rec.browser_pid = None
            rec.browser_port = 0
            rec.browser_ws_url = ''

    async def reserve(
        self,
        session_id: str,
        repo: str,
        *,
        tmux_socket: str = '',
        tmux_pane: str = '',
    ) -> dict[str, Any]:
        existing = self.terminals.get(session_id)
        if existing is not None:
            if tmux_socket:
                existing.tmux_socket = tmux_socket
            if tmux_pane:
                existing.tmux_pane = tmux_pane
            self._save_state()
            return existing.status_dict()
        port = self._alloc_port()
        dl_dir = str(self.runtime_dir / 'downloads' / repo_key(session_id))
        rec = TerminalRecord(
            session_id=session_id,
            repo=repo or 'default',
            port=port,
            tmux_socket=tmux_socket,
            tmux_pane=tmux_pane,
            download_dir=dl_dir,
        )
        rec.server = await asyncio.start_server(
            lambda r, w, term=rec: self._handle_term_conn(term, r, w),
            host='127.0.0.1',
            port=rec.port,
        )
        self.terminals[session_id] = rec
        self._save_state()
        return rec.status_dict()

    async def release(self, session_id: str) -> dict[str, Any]:
        rec = self.terminals.pop(session_id, None)
        if rec is None:
            return {'released': False, 'sessionId': session_id}
        if rec.server is not None:
            rec.server.close()
            await rec.server.wait_closed()
            rec.server = None
        await self._close_browser(rec)
        self.slots.release(session_id)
        self._cleanup_fresh_dir(rec)
        self._save_state()
        return {'released': True, 'sessionId': session_id}

    def _cleanup_fresh_dir(self, rec: TerminalRecord) -> None:
        if rec.fresh_tmpdir:
            shutil.rmtree(rec.fresh_tmpdir, ignore_errors=True)
            rec.fresh_tmpdir = None

    async def _attach_cdp(self, rec: TerminalRecord, ws_url: str) -> None:
        client = _cdp.CDPClient(
            ws_url,
            download_dir=rec.download_dir or None,
            console_limit=self._console_limit,
            network_limit=self._network_limit,
        )
        await client.connect()
        rec.cdp = client
        rec.ctrl = _actions.BrowserController(client)
        watch.attach(rec, client)
        _viewer.notify_viewers(rec, {'type': 'cdpAttached'})

    async def _clear_browsing_data(self, rec: TerminalRecord) -> tuple[bool, str]:
        if rec.cdp is not None and rec.cdp.connected:
            try:
                _, sid = await rec.cdp.ensure_session()
            except _cdp.CDPError as exc:
                return False, f'clear failed: {exc}'
            errors: list[str] = []
            for method_name, params in (
                ('Network.clearBrowserCookies', None),
                ('Network.clearBrowserCache', None),
                ('Storage.clearDataForOrigin', {'origin': '*', 'storageTypes': 'all'}),
            ):
                try:
                    await rec.cdp.send(method_name, params, session_id=sid)
                except _cdp.CDPError as exc:
                    errors.append(f'{method_name}: {exc}')
            if errors:
                return False, 'clear failed: ' + '; '.join(errors)
        elif rec.profile_dir:
            pdir = Path(rec.profile_dir)
            self.slots.clear_slot_files(pdir if pdir.is_absolute() else self.profiles_dir / pdir)
        return True, ''

    async def _ensure_browser(self, rec: TerminalRecord, *, fresh: bool = False) -> None:
        async with rec.launch_lock:
            if fresh:
                await self._close_browser(rec)
                if not rec.fresh:
                    self.slots.release(rec.session_id)
                    rec.slot_index = None
                    rec.profile_repo_key = ''
                self._cleanup_fresh_dir(rec)
                tmp_dir = tempfile.mkdtemp(prefix='cb-fresh-')
                rec.fresh = True
                rec.fresh_tmpdir = tmp_dir
                rec.profile_dir = tmp_dir
            if rec.cdp is not None and rec.cdp.connected:
                return
            if not rec.fresh and not rec.profile_dir:
                rkey, idx, sdir = self.slots.lease(rec.session_id, rec.repo)
                rec.profile_repo_key = rkey
                rec.slot_index = idx
                rec.profile_dir = str(sdir)
            rec.last_error = ''
            rec.browser_hint = ''
            try:
                launched = await asyncio.to_thread(self._launcher, rec.profile_dir)
            except _launch.BrowserNotFoundError as exc:
                rec.last_error = str(exc)
                rec.browser_hint = _launch.missing_browser_hint()
                raise
            except _launch.BrowserLaunchError as exc:
                rec.last_error = str(exc)
                raise
            rec.proc = launched.proc
            rec.browser_pid = getattr(launched.proc, 'pid', None)
            rec.browser_port = launched.port
            rec.browser_ws_url = launched.ws_url
            if launched.browser_uuid:
                if (
                    rec.browser_uuid
                    and rec.browser_uuid != launched.browser_uuid
                    and rec.browser_uuid not in rec.uuid_history
                ):
                    rec.uuid_history.append(rec.browser_uuid)
                rec.browser_uuid = launched.browser_uuid
                if launched.browser_uuid not in rec.uuid_history:
                    rec.uuid_history.append(launched.browser_uuid)
            try:
                await self._attach_cdp(rec, launched.ws_url)
            except (OSError, TimeoutError, _cdp.CDPError, _cdp.WebSocketClosed) as exc:
                rec.last_error = f'CDP attach failed: {exc}'
                if rec.proc is not None:
                    self._kill_fn(rec.proc)
                    rec.proc = None
                rec.browser_pid = None
                rec.browser_port = 0
                rec.browser_ws_url = ''
                raise
            self._save_state()

    async def _close_browser(self, rec: TerminalRecord) -> None:
        watch.stop_all(rec)
        if rec.cdp is not None:
            try:
                await rec.cdp.close()
            except (OSError, _cdp.CDPError, _cdp.WebSocketClosed) as exc:
                print(f'browserd: CDP close warning for {rec.session_id}: {exc}', file=sys.stderr, flush=True)
            rec.cdp = None
            rec.ctrl = None
        if rec.proc is not None:
            try:
                self._kill_fn(rec.proc)
            except (OSError, subprocess.SubprocessError) as exc:
                print(f'browserd: process close warning for {rec.session_id}: {exc}', file=sys.stderr, flush=True)
            rec.proc = None
        elif rec.browser_pid and self._pid_alive(rec.browser_pid):
            try:
                os.kill(rec.browser_pid, signal.SIGTERM)
            except OSError:
                pass
        rec.browser_pid = None
        rec.browser_port = 0
        rec.browser_ws_url = ''
        self._save_state()

    def _map_devtools_path(self, rec: TerminalRecord, path: str) -> str | None:
        m = _DEVTOOLS_BROWSER_RE.fullmatch(path)
        if not m:
            return path
        prefix, req_uuid, rest = m.group(1), m.group(2), m.group(3)
        if not rec.browser_uuid:
            return None
        if req_uuid == rec.browser_uuid or req_uuid in rec.uuid_history:
            return f'{prefix}{rec.browser_uuid}{rest}'
        return None

    async def _proxy_json_http(
        self,
        rec: TerminalRecord,
        method: str,
        target: str,
        writer: asyncio.StreamWriter,
    ) -> None:
        try:
            upstream_r, upstream_w = await asyncio.wait_for(
                asyncio.open_connection('127.0.0.1', rec.browser_port),
                timeout=5.0,
            )
        except OSError as exc:
            err = json.dumps({'error': f'upstream discovery failed: {exc}'}).encode('utf-8')
            writer.write(build_http_response(502, 'Bad Gateway', err))
            await writer.drain()
            return
        try:
            req = (
                f'{method} {target} HTTP/1.1\r\n'
                f'Host: 127.0.0.1:{rec.browser_port}\r\n'
                'Connection: close\r\n\r\n'
            ).encode('latin-1')
            upstream_w.write(req)
            await upstream_w.drain()
            parsed = await asyncio.wait_for(
                _slots.read_http_response(upstream_r, method=method),
                timeout=10.0,
            )
        except (TimeoutError, asyncio.IncompleteReadError, asyncio.LimitOverrunError, OSError):
            parsed = None
        finally:
            upstream_w.close()
        if parsed is None:
            writer.write(build_http_response(502, 'Bad Gateway', b'{"error":"invalid upstream HTTP"}'))
            await writer.drain()
            return
        status_code, reason, headers, body = parsed
        ctype = headers.get('content-type', 'application/json; charset=utf-8')
        # Rewrite Chromium's internal loopback port to the terminal's fixed endpoint.
        old_a = f'127.0.0.1:{rec.browser_port}'.encode('ascii')
        old_b = f'localhost:{rec.browser_port}'.encode('ascii')
        new_ep = f'127.0.0.1:{rec.port}'.encode('ascii')
        body = body.replace(old_a, new_ep).replace(old_b, new_ep)
        writer.write(build_http_response(status_code, reason, body, content_type=ctype))
        await writer.drain()

    async def _proxy_devtools_ws(
        self,
        rec: TerminalRecord,
        path: str,
        headers: dict[str, str],
        reader: asyncio.StreamReader,
        writer: asyncio.StreamWriter,
    ) -> None:
        mapped_path = self._map_devtools_path(rec, path)
        if mapped_path is None:
            body = json.dumps({'error': f'unknown browser uuid in {path}'}).encode('utf-8')
            writer.write(build_http_response(404, 'Not Found', body))
            await writer.drain()
            return
        ws_key = headers.get('sec-websocket-key', '')
        if not ws_key:
            writer.write(build_http_response(400, 'Bad Request', b'{"error":"missing Sec-WebSocket-Key"}'))
            await writer.drain()
            return
        upstream_url = f'ws://127.0.0.1:{rec.browser_port}{mapped_path}'
        try:
            upstream_ws = await _cdp.AsyncWebSocket.connect(upstream_url, timeout=10.0)
        except (OSError, TimeoutError, _cdp.CDPError, _cdp.WebSocketClosed) as exc:
            body = json.dumps({'error': f'upstream ws failed: {exc}'}).encode('utf-8')
            writer.write(build_http_response(502, 'Bad Gateway', body))
            await writer.drain()
            return
        client_ws = await _cdp.AsyncWebSocket.accept(reader, writer, ws_key)
        await _cdp.ws_proxy_loop(client_ws, upstream_ws)

    async def _handle_screencast_ws(
        self,
        rec: TerminalRecord,
        headers: dict[str, str],
        reader: asyncio.StreamReader,
        writer: asyncio.StreamWriter,
    ) -> None:
        ws_key = headers.get('sec-websocket-key', '')
        if not ws_key:
            writer.write(build_http_response(400, 'Bad Request', b'{"error":"missing Sec-WebSocket-Key"}'))
            await writer.drain()
            return
        try:
            await self._ensure_browser(rec)
        except _LAUNCH_ERRORS as exc:
            body = json.dumps({'error': str(exc), 'hint': rec.browser_hint}).encode('utf-8')
            writer.write(build_http_response(503, 'Service Unavailable', body))
            await writer.drain()
            return
        assert rec.cdp is not None
        client_ws = await _cdp.AsyncWebSocket.accept(reader, writer, ws_key)
        hub = rec.cdp.screencast
        viewer = await hub.subscribe(client_ws.send_binary)
        try:
            while not client_ws.closed:
                op, data = await client_ws.recv()
                if op == _cdp.OP_CLOSE:
                    break
                if op == _cdp.OP_TEXT:
                    txt = data.decode('utf-8', errors='ignore').strip()
                    if txt == 'ack':
                        await hub.ack_viewer(viewer.viewer_id, 1)
                    else:
                        try:
                            msg = json.loads(txt)
                            if isinstance(msg, dict) and 'ack' in msg:
                                n = int(msg.get('ack') or 1)
                                await hub.ack_viewer(viewer.viewer_id, max(1, n))
                        except ValueError:
                            pass
                elif op == _cdp.OP_BINARY and data:
                    await hub.ack_viewer(viewer.viewer_id, 1)
        except (_cdp.WebSocketClosed, OSError, ConnectionError, asyncio.CancelledError):
            pass
        finally:
            await hub.unsubscribe(viewer.viewer_id)
            await client_ws.close()

    async def _send_json(self, writer: asyncio.StreamWriter, status: int, data: Any, reason: str = 'OK') -> None:
        body = json.dumps(data).encode('utf-8')
        writer.write(build_http_response(status, reason, body))
        await writer.drain()

    async def _handle_term_conn(
        self,
        rec: TerminalRecord,
        reader: asyncio.StreamReader,
        writer: asyncio.StreamWriter,
    ) -> None:
        if self._stopping:
            return writer.close()
        self._writers.add(writer)
        try:
            req = await read_http_request(reader)
            if req is None:
                return
            method, target, headers, body = req
            rec.last_activity_at = time.time()
            parsed = urlparse(target)
            path = parsed.path

            if path == '/json' or path.startswith('/json/'):
                try:
                    await self._ensure_browser(rec)
                except _LAUNCH_ERRORS as exc:
                    return await self._send_json(writer, 503, {'error': str(exc), 'hint': rec.browser_hint}, 'Service Unavailable')
                return await self._proxy_json_http(rec, method, target, writer)

            if path.startswith('/devtools/'):
                try:
                    await self._ensure_browser(rec)
                except _LAUNCH_ERRORS as exc:
                    return await self._send_json(writer, 503, {'error': str(exc), 'hint': rec.browser_hint}, 'Service Unavailable')
                return await self._proxy_devtools_ws(rec, path, headers, reader, writer)

            if path.startswith('/cb/v1/'):
                if headers.get(API_HEADER) != API_HEADER_VALUE:
                    return await self._send_json(
                        writer,
                        403,
                        {'error': 'missing or invalid X-Conveyor-Browser: 1 header'},
                        'Forbidden',
                    )
                if path == '/cb/v1/screencast':
                    return await self._handle_screencast_ws(rec, headers, reader, writer)
                if path == '/cb/v1/viewer':
                    self.build_http_response = build_http_response
                    return await _viewer.handle_viewer_ws(self, rec, headers, reader, writer)
                return await self._handle_cb_api(rec, method, path, parsed.query, body, writer)

            return await self._send_json(writer, 404, {'error': f'unknown path: {path}'}, 'Not Found')
        finally:
            self._writers.discard(writer)
            writer.close()

    def _has_browser(self, rec: TerminalRecord) -> bool:
        if rec.cdp is not None or self._launcher is not _launch.launch_browser:
            return True
        try:
            return _launch.discover_browser() is not None
        except _launch.BrowserNotFoundError:
            return False

    async def _handle_cb_api(
        self,
        rec: TerminalRecord,
        method: str,
        path: str,
        query: str,
        body: bytes,
        writer: asyncio.StreamWriter,
    ) -> None:
        q = parse_qs(query)
        payload: dict[str, Any] = {}
        if body:
            try:
                parsed_body = json.loads(body.decode('utf-8'))
                if isinstance(parsed_body, dict):
                    payload = parsed_body
                elif path in ('/cb/v1/watch', '/cb/v1/unwatch'):
                    return await self._send_json(writer, 400, {'error': 'expected JSON object'}, 'Bad Request')
            except (ValueError, UnicodeDecodeError):
                return await self._send_json(writer, 400, {'error': 'invalid JSON body'}, 'Bad Request')

        # Non-driving routes never launch a browser lazily.
        if path in ('/cb/v1/watch', '/cb/v1/unwatch'):
            if path == '/cb/v1/watch' and payload.get('auto') is True and not self._has_browser(rec):
                return await self._send_json(writer, 200, {'skipped': True, 'reason': 'no-browser', 'watching': False})
            status, result = watch.prepare(rec, method, path, payload)
            if status:
                return await self._send_json(writer, status, result, HTTPStatus(status).phrase)
        if path == '/cb/v1/status':
            return await self._send_json(writer, 200, {**rec.status_dict(), 'hasBrowser': self._has_browser(rec)})
        if path == '/cb/v1/cdp-url':
            ws = q.get('ws', ['0'])[0] == '1'
            return await self._send_json(writer, 200, {'url': rec.public_ws_url() if ws else rec.cdp_url()})
        if path == '/cb/v1/browser/close':
            await self._close_browser(rec)
            return await self._send_json(writer, 200, {'closed': True, **rec.status_dict()})
        if path == '/cb/v1/quit':
            await self._close_browser(rec)
            self.slots.release(rec.session_id)
            self._cleanup_fresh_dir(rec)
            rec.slot_index = None
            rec.profile_repo_key = ''
            rec.profile_dir = ''
            rec.fresh = False
            self._save_state()
            return await self._send_json(writer, 200, {'quit': True, 'sessionId': rec.session_id})
        if path == '/cb/v1/clear':
            ok, err = await self._clear_browsing_data(rec)
            if not ok:
                return await self._send_json(writer, 502, {'error': err, 'cleared': False}, 'Bad Gateway')
            return await self._send_json(writer, 200, {'cleared': True, 'profileLabel': rec.profile_label()})
        if path == '/cb/v1/console':
            if rec.cdp is None:
                return await self._send_json(writer, 200, {'entries': [], 'lastSeq': 0, 'dropped': 0, 'limit': self._console_limit})
            since = int(q.get('since', ['0'])[0] or 0)
            limit_raw = q.get('limit', [''])[0]
            limit = int(limit_raw) if limit_raw.isdigit() else None
            clear = q.get('clear', ['0'])[0] == '1'
            return await self._send_json(writer, 200, rec.cdp.console_buf.snapshot(since=since, limit=limit, clear=clear))
        if path == '/cb/v1/network':
            if rec.cdp is None:
                return await self._send_json(writer, 200, {'entries': [], 'lastSeq': 0, 'dropped': 0, 'limit': self._network_limit})
            since = int(q.get('since', ['0'])[0] or 0)
            limit_raw = q.get('limit', [''])[0]
            limit = int(limit_raw) if limit_raw.isdigit() else None
            clear = q.get('clear', ['0'])[0] == '1'
            return await self._send_json(writer, 200, rec.cdp.network_buf.snapshot(since=since, limit=limit, clear=clear))
        if path == '/cb/v1/downloads':
            if rec.cdp is None:
                return await self._send_json(writer, 200, {'entries': [], 'lastSeq': 0, 'dropped': 0, 'limit': 100})
            return await self._send_json(writer, 200, rec.cdp.download_buf.snapshot())

        fresh = bool(payload.get('fresh')) if path == '/cb/v1/open' else False
        try:
            await self._ensure_browser(rec, fresh=fresh)
        except _LAUNCH_ERRORS as exc:
            return await self._send_json(writer, 503, {'error': str(exc), 'hint': rec.browser_hint}, 'Service Unavailable')

        assert rec.ctrl is not None and rec.cdp is not None
        ctrl = rec.ctrl
        try:
            if path == '/cb/v1/watch':
                wres = await watch.start(rec, result)
                if not wres.get('skipped'):
                    self._save_state()
                return await self._send_json(writer, 200, wres)
            if path == '/cb/v1/open':
                url = str(payload.get('url') or 'about:blank')
                res = await ctrl.open_url(url)
                res['profileLabel'] = rec.profile_label()
                res['fresh'] = rec.fresh
                nav_url = str(res.get('url') or url)
                if nav_url and nav_url != 'about:blank':
                    _viewer.notify_viewers(rec, {
                        'type': 'agentAction',
                        'action': 'navigate',
                        'url': nav_url,
                        'targetId': res.get('targetId', ''),
                    })
                return await self._send_json(writer, 200, res)
            if path == '/cb/v1/new':
                return await self._send_json(writer, 200, await ctrl.new_tab(str(payload.get('url') or 'about:blank')))
            if path == '/cb/v1/tabs':
                return await self._send_json(writer, 200, await ctrl.list_tabs())
            if path == '/cb/v1/tab':
                return await self._send_json(writer, 200, await ctrl.switch_tab(payload['target']))
            if path == '/cb/v1/close':
                return await self._send_json(writer, 200, await ctrl.close_tab(payload.get('target')))
            if path == '/cb/v1/back':
                return await self._send_json(writer, 200, await ctrl.back())
            if path == '/cb/v1/forward':
                return await self._send_json(writer, 200, await ctrl.forward())
            if path == '/cb/v1/reload':
                return await self._send_json(writer, 200, await ctrl.reload())
            if path == '/cb/v1/snapshot':
                return await self._send_json(writer, 200, await ctrl.snapshot(payload.get('targetId')))
            if path == '/cb/v1/click':
                res = await ctrl.click(
                    payload['target'],
                    button=str(payload.get('button') or 'left'),
                    click_count=int(payload.get('clickCount') or 1),
                )
                if isinstance(res.get('x'), (int, float)) and isinstance(res.get('y'), (int, float)):
                    _viewer.notify_viewers(rec, {
                        'type': 'agentAction',
                        'action': 'click',
                        'x': res['x'],
                        'y': res['y'],
                        'targetId': res.get('targetId', ''),
                    })
                return await self._send_json(writer, 200, res)
            if path == '/cb/v1/fill':
                return await self._send_json(writer, 200, await ctrl.fill(str(payload['target']), str(payload['value'])))
            if path == '/cb/v1/type':
                return await self._send_json(writer, 200, await ctrl.type_text(str(payload['text']), payload.get('target')))
            if path == '/cb/v1/press':
                return await self._send_json(writer, 200, await ctrl.press(str(payload['key'])))
            if path == '/cb/v1/select':
                return await self._send_json(writer, 200, await ctrl.select_option(str(payload['target']), str(payload['value'])))
            if path == '/cb/v1/scroll':
                return await self._send_json(
                    writer,
                    200,
                    await ctrl.scroll(
                        str(payload.get('direction') or 'down'),
                        int(payload.get('amount') or 500),
                        dx=payload.get('dx'),
                        dy=payload.get('dy'),
                    ),
                )
            if path == '/cb/v1/wait':
                return await self._send_json(
                    writer,
                    200,
                    await ctrl.wait(
                        selector=payload.get('selector'),
                        text=payload.get('text'),
                        ref=payload.get('ref'),
                        ms=payload.get('ms'),
                        timeout_ms=int(payload.get('timeoutMs') or 10000),
                    ),
                )
            if path == '/cb/v1/dialog':
                return await self._send_json(writer, 200, await ctrl.dialog(str(payload['action']), payload.get('text')))
            if path == '/cb/v1/eval':
                return await self._send_json(writer, 200, await ctrl.eval_js(str(payload['expression'])))
            if path == '/cb/v1/screenshot':
                png = await ctrl.screenshot(fmt=str(payload.get('format') or 'png'), full_page=bool(payload.get('fullPage')))
                if q.get('format', [''])[0] == 'json':
                    return await self._send_json(writer, 200, {'data': base64.b64encode(png).decode('ascii')})
                writer.write(build_http_response(200, 'OK', png, content_type='image/png'))
                await writer.drain()
                return
            return await self._send_json(writer, 404, {'error': f'unknown endpoint: {path}'}, 'Not Found')
        except _actions.StaleRefError as exc:
            return await self._send_json(writer, 409, {'error': str(exc), 'staleRef': True}, 'Conflict')
        except (KeyError, ValueError, TypeError) as exc:
            return await self._send_json(writer, 400, {'error': str(exc)}, 'Bad Request')
        except (TimeoutError, _cdp.CDPError) as exc:
            return await self._send_json(writer, 502, {'error': str(exc)}, 'Bad Gateway')
        except RuntimeError as exc:
            return await self._send_json(writer, 500, {'error': str(exc)}, 'Internal Server Error')

    async def _handle_control_conn(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter) -> None:
        if self._stopping:
            return writer.close()
        self._writers.add(writer)
        try:
            req = await read_http_request(reader)
            if req is None:
                return
            method, target, _headers, body = req
            parsed = urlparse(target)
            path = parsed.path
            q = parse_qs(parsed.query)
            payload: dict[str, Any] = {}
            if body:
                try:
                    raw = json.loads(body.decode('utf-8'))
                    if isinstance(raw, dict):
                        payload = raw
                except (ValueError, UnicodeDecodeError):
                    return await self._send_json(writer, 400, {'error': 'invalid JSON body'}, 'Bad Request')

            if path == '/health':
                return await self._send_json(writer, 200, {'ok': True, 'count': len(self.terminals), 'digest': self.digest})
            if path == '/sessions':
                return await self._send_json(writer, 200, {'sessions': [r.status_dict() for r in self.terminals.values()]})
            if path == '/reserve' and method == 'POST':
                sid = str(payload.get('sessionId') or '').strip()
                if not sid:
                    return await self._send_json(writer, 400, {'error': 'sessionId is required'}, 'Bad Request')
                res = await self.reserve(
                    sid,
                    str(payload.get('repo') or 'default'),
                    tmux_socket=str(payload.get('tmuxSocket') or ''),
                    tmux_pane=str(payload.get('tmuxPane') or ''),
                )
                return await self._send_json(writer, 200, res)
            if path == '/release' and method == 'POST':
                sid = str(payload.get('sessionId') or '').strip()
                if not sid:
                    return await self._send_json(writer, 400, {'error': 'sessionId is required'}, 'Bad Request')
                return await self._send_json(writer, 200, await self.release(sid))
            if path == '/resolve':
                sid = q.get('sessionId', [''])[0].strip()
                pane = q.get('pane', [''])[0].strip()
                rec = self.terminals.get(sid) if sid else None
                if rec is None and pane:
                    rec = next((r for r in self.terminals.values() if r.tmux_pane == pane), None)
                if rec is None:
                    return await self._send_json(writer, 404, {'error': 'terminal browser reservation not found'}, 'Not Found')
                return await self._send_json(writer, 200, rec.status_dict())
            if path == '/reap' and method == 'POST':
                reaped = await self.reap_once()
                return await self._send_json(writer, 200, {'reaped': reaped})
            if path == '/shutdown' and method == 'POST':
                await self._send_json(writer, 200, {'stopping': True})
                t = asyncio.create_task(self.stop(close_browsers=bool(payload.get('closeBrowsers'))))
                self._bg_tasks.add(t)
                t.add_done_callback(self._bg_tasks.discard)
                return
            return await self._send_json(writer, 404, {'error': f'unknown control path: {path}'}, 'Not Found')
        finally:
            self._writers.discard(writer)
            writer.close()

    async def reap_once(self) -> list[str]:
        """Reap only terminals whose tmux session is gone or whose panes are all dead (fail closed, no idle kill)."""
        reaped: list[str] = []
        for sid, rec in list(self.terminals.items()):
            if not rec.tmux_socket:
                continue
            try:
                res = await asyncio.to_thread(
                    self._tmux_runner,
                    ['-N', '-S', rec.tmux_socket, 'list-panes', '-s', '-t', f'={sid}', '-F', '#{session_name}\t#{pane_dead}'],
                )
            except (OSError, subprocess.SubprocessError) as exc:
                print(f'browserd: reap probe failed for {sid}: {exc}', file=sys.stderr, flush=True)
                continue
            if res.returncode != 0:
                low = (res.stderr or '').lower()
                if any(needle in low for needle in _TMUX_NOT_FOUND):
                    await self.release(sid)
                    reaped.append(sid)
                continue
            verdict = classify_panes_dead(res.stdout or '', sid)
            if verdict == 'dead':
                await self.release(sid)
                reaped.append(sid)
        return reaped

    async def _reap_loop(self) -> None:
        while not self._stop_event.is_set():
            try:
                await asyncio.wait_for(self._stop_event.wait(), timeout=self._reap_interval)
                return
            except TimeoutError:
                try:
                    await self.reap_once()
                except (OSError, RuntimeError) as exc:
                    print(f'browserd: reap loop error: {exc}', file=sys.stderr, flush=True)


async def _run_daemon(args: argparse.Namespace) -> int:
    daemon = BrowserDaemon(
        runtime_dir=Path(args.runtime_dir) if args.runtime_dir else None,
        profiles_dir=Path(args.profiles_dir) if args.profiles_dir else None,
        port_min=args.port_min,
        port_max=args.port_max,
    )
    loop = asyncio.get_running_loop()
    for sig in (signal.SIGTERM, signal.SIGINT):
        try:
            loop.add_signal_handler(sig, lambda: asyncio.create_task(daemon.stop(close_browsers=False)))
        except NotImplementedError:
            pass
    await daemon.start()
    await daemon._stop_event.wait()
    return 0


def main(argv: list[str] | None = None) -> int:
    raw_argv = list(sys.argv[1:] if argv is None else argv)
    if raw_argv and raw_argv[0] == 'relay':
        return _relay.main(raw_argv[1:])
    parser = argparse.ArgumentParser(description='Per-terminal virtual browser daemon')
    parser.add_argument('--runtime-dir', default='')
    parser.add_argument('--profiles-dir', default='')
    parser.add_argument('--port-min', type=int, default=DEFAULT_PORT_MIN)
    parser.add_argument('--port-max', type=int, default=DEFAULT_PORT_MAX)
    args = parser.parse_args(raw_argv)
    return asyncio.run(_run_daemon(args))


if __name__ == '__main__':
    sys.exit(main())

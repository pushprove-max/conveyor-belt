# SPDX-License-Identifier: Apache-2.0
"""Stdlib RFC 6455 WebSocket codec, bounded event buffers, binary screencast hub, and CDP client."""
from __future__ import annotations

import asyncio
import base64
import hashlib
import json
import os
import struct
import time
from collections import deque
from collections.abc import Awaitable, Callable
from dataclasses import dataclass, field
from typing import Any
from urllib.parse import urlparse

WS_MAGIC_GUID = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11'
MAX_VIEWER_UNACKED = 2
MAX_WS_MESSAGE_BYTES = 64 * 1024 * 1024
DEFAULT_BUFFER_LIMIT = 500

OP_CONT = 0x0
OP_TEXT = 0x1
OP_BINARY = 0x2
OP_CLOSE = 0x8
OP_PING = 0x9
OP_PONG = 0xA


class WebSocketClosed(ConnectionError):
    """Raised when reading from or writing to a closed WebSocket."""


class CDPError(RuntimeError):
    """Raised when a CDP method returns an error or the connection drops."""

    def __init__(self, message: str, *, code: int | None = None, method: str = '') -> None:
        super().__init__(message)
        self.code = code
        self.method = method


def ws_accept_key(client_key: str) -> str:
    """Compute RFC 6455 Sec-WebSocket-Accept header value."""
    digest = hashlib.sha1((client_key + WS_MAGIC_GUID).encode('ascii')).digest()
    return base64.b64encode(digest).decode('ascii')


def _xor_mask(data: bytes, mask_key: bytes) -> bytes:
    if not data:
        return b''
    # Pure stdlib masking; fast enough for CDP JSON and JPEG control frames.
    m0, m1, m2, m3 = mask_key
    out = bytearray(data)
    n = len(out)
    for i in range(0, n, 4):
        out[i] ^= m0
        if i + 1 < n:
            out[i + 1] ^= m1
        if i + 2 < n:
            out[i + 2] ^= m2
        if i + 3 < n:
            out[i + 3] ^= m3
    return bytes(out)


def ws_encode_frame(payload: bytes, opcode: int = OP_TEXT, *, mask: bool = False, fin: bool = True) -> bytes:
    """Encode a single RFC 6455 WebSocket frame."""
    first = (0x80 if fin else 0x00) | (opcode & 0x0F)
    length = len(payload)
    mask_bit = 0x80 if mask else 0x00
    header = bytearray([first])
    if length < 126:
        header.append(mask_bit | length)
    elif length < 65536:
        header.append(mask_bit | 126)
        header.extend(struct.pack('!H', length))
    else:
        header.append(mask_bit | 127)
        header.extend(struct.pack('!Q', length))
    if mask:
        mask_key = os.urandom(4)
        header.extend(mask_key)
        return bytes(header) + _xor_mask(payload, mask_key)
    return bytes(header) + payload


async def ws_read_raw_frame(reader: asyncio.StreamReader) -> tuple[bool, int, bytes]:
    """Read one RFC 6455 frame returning (fin, opcode, unmasked_payload)."""
    try:
        hdr = await reader.readexactly(2)
    except asyncio.IncompleteReadError as exc:
        raise WebSocketClosed('WebSocket EOF') from exc
    b0, b1 = hdr[0], hdr[1]
    fin = bool(b0 & 0x80)
    opcode = b0 & 0x0F
    masked = bool(b1 & 0x80)
    length = b1 & 0x7F
    if length == 126:
        raw_len = await reader.readexactly(2)
        length = struct.unpack('!H', raw_len)[0]
    elif length == 127:
        raw_len = await reader.readexactly(8)
        length = struct.unpack('!Q', raw_len)[0]
    if length > MAX_WS_MESSAGE_BYTES:
        raise WebSocketClosed(f'WebSocket frame too large: {length}')
    mask_key = await reader.readexactly(4) if masked else b''
    payload = await reader.readexactly(length) if length else b''
    if masked:
        payload = _xor_mask(payload, mask_key)
    return fin, opcode, payload


class AsyncWebSocket:
    """Minimal asyncio RFC 6455 WebSocket wrapper for client and server connections."""

    def __init__(
        self,
        reader: asyncio.StreamReader,
        writer: asyncio.StreamWriter,
        *,
        is_client: bool,
    ) -> None:
        self.reader = reader
        self.writer = writer
        self.is_client = is_client
        self.closed = False
        self._write_lock = asyncio.Lock()

    @classmethod
    async def connect(
        cls,
        url: str,
        *,
        extra_headers: dict[str, str] | None = None,
        timeout: float = 10.0,
    ) -> AsyncWebSocket:
        parsed = urlparse(url)
        if parsed.scheme != 'ws':
            raise ValueError(f'unsupported WebSocket scheme: {parsed.scheme!r}')
        host = parsed.hostname or '127.0.0.1'
        port = parsed.port or 80
        path = parsed.path or '/'
        if parsed.query:
            path = f'{path}?{parsed.query}'
        reader, writer = await asyncio.wait_for(asyncio.open_connection(host, port), timeout=timeout)
        key = base64.b64encode(os.urandom(16)).decode('ascii')
        lines = [
            f'GET {path} HTTP/1.1',
            f'Host: {host}:{port}',
            'Upgrade: websocket',
            'Connection: Upgrade',
            f'Sec-WebSocket-Key: {key}',
            'Sec-WebSocket-Version: 13',
        ]
        if extra_headers:
            for k, v in extra_headers.items():
                lines.append(f'{k}: {v}')
        raw_req = ('\r\n'.join(lines) + '\r\n\r\n').encode('latin-1')
        writer.write(raw_req)
        await writer.drain()
        raw_hdr = await asyncio.wait_for(reader.readuntil(b'\r\n\r\n'), timeout=timeout)
        hdr_lines = raw_hdr.decode('latin-1').split('\r\n')
        status_line = hdr_lines[0] if hdr_lines else ''
        if ' 101 ' not in status_line:
            writer.close()
            raise CDPError(f'WebSocket upgrade rejected: {status_line}')
        resp_headers: dict[str, str] = {}
        for line in hdr_lines[1:]:
            if ':' in line:
                k, v = line.split(':', 1)
                resp_headers[k.strip().lower()] = v.strip()
        expected = ws_accept_key(key)
        if resp_headers.get('sec-websocket-accept') != expected:
            writer.close()
            raise CDPError('WebSocket upgrade invalid Sec-WebSocket-Accept')
        return cls(reader, writer, is_client=True)

    @classmethod
    async def accept(
        cls,
        reader: asyncio.StreamReader,
        writer: asyncio.StreamWriter,
        client_key: str,
    ) -> AsyncWebSocket:
        accept = ws_accept_key(client_key)
        resp = (
            'HTTP/1.1 101 Switching Protocols\r\n'
            'Upgrade: websocket\r\n'
            'Connection: Upgrade\r\n'
            f'Sec-WebSocket-Accept: {accept}\r\n'
            '\r\n'
        ).encode('latin-1')
        writer.write(resp)
        await writer.drain()
        return cls(reader, writer, is_client=False)

    async def send_frame(self, opcode: int, payload: bytes) -> None:
        if self.closed:
            raise WebSocketClosed('WebSocket already closed')
        frame = ws_encode_frame(payload, opcode=opcode, mask=self.is_client)
        async with self._write_lock:
            if self.closed:
                raise WebSocketClosed('WebSocket already closed')
            try:
                self.writer.write(frame)
                await self.writer.drain()
            except (OSError, ConnectionError) as exc:
                self.closed = True
                raise WebSocketClosed(str(exc)) from exc

    async def send_text(self, text: str) -> None:
        await self.send_frame(OP_TEXT, text.encode('utf-8'))

    async def send_binary(self, data: bytes) -> None:
        await self.send_frame(OP_BINARY, data)

    async def recv(self) -> tuple[int, bytes]:
        """Receive one complete data message (text or binary); auto-responds to ping."""
        frag_op: int | None = None
        buf = bytearray()
        while True:
            try:
                fin, opcode, payload = await ws_read_raw_frame(self.reader)
            except asyncio.IncompleteReadError as exc:
                self.closed = True
                raise WebSocketClosed('WebSocket EOF') from exc
            if opcode == OP_CLOSE:
                self.closed = True
                try:
                    await self.send_frame(OP_CLOSE, b'')
                except (WebSocketClosed, OSError):
                    pass
                self._close_transport()
                return OP_CLOSE, payload
            if opcode == OP_PING:
                try:
                    await self.send_frame(OP_PONG, payload[:125])
                except WebSocketClosed:
                    return OP_CLOSE, b''
                continue
            if opcode == OP_PONG:
                continue
            if opcode == OP_CONT:
                if frag_op is None:
                    raise WebSocketClosed('unexpected continuation frame')
                buf.extend(payload)
                if len(buf) > MAX_WS_MESSAGE_BYTES:
                    raise WebSocketClosed('fragmented message exceeded limit')
                if fin:
                    out_op = frag_op
                    frag_op = None
                    return out_op, bytes(buf)
                continue
            if fin:
                return opcode, payload
            frag_op = opcode
            buf = bytearray(payload)

    def _close_transport(self) -> None:
        try:
            self.writer.close()
        except OSError:
            pass

    async def close(self, code: int = 1000) -> None:
        if not self.closed:
            self.closed = True
            try:
                payload = struct.pack('!H', code)
                frame = ws_encode_frame(payload, opcode=OP_CLOSE, mask=self.is_client)
                self.writer.write(frame)
                await self.writer.drain()
            except (OSError, ConnectionError):
                pass
        self._close_transport()


async def ws_proxy_loop(client_ws: AsyncWebSocket, upstream_ws: AsyncWebSocket) -> None:
    """Bidirectionally proxy WebSocket text/binary messages unchanged until either side closes."""

    async def _pump(src: AsyncWebSocket, dst: AsyncWebSocket) -> None:
        try:
            while True:
                op, data = await src.recv()
                if op == OP_CLOSE:
                    break
                if op in (OP_TEXT, OP_BINARY):
                    await dst.send_frame(op, data)
        except (WebSocketClosed, OSError, ConnectionError, asyncio.CancelledError):
            pass

    t1 = asyncio.create_task(_pump(client_ws, upstream_ws))
    t2 = asyncio.create_task(_pump(upstream_ws, client_ws))
    done, pending = await asyncio.wait({t1, t2}, return_when=asyncio.FIRST_COMPLETED)
    for task in pending:
        task.cancel()
    await asyncio.gather(*pending, *done, return_exceptions=True)
    await client_ws.close()
    await upstream_ws.close()


class RingBuffer:
    """Bounded FIFO ring buffer with monotonic sequence numbers."""

    def __init__(self, max_items: int = DEFAULT_BUFFER_LIMIT) -> None:
        if max_items < 1:
            raise ValueError('max_items must be >= 1')
        self.max_items = max_items
        self._items: deque[dict[str, Any]] = deque(maxlen=max_items)
        self._seq = 0
        self._dropped = 0

    def append(self, entry: dict[str, Any]) -> dict[str, Any]:
        if len(self._items) == self.max_items:
            self._dropped += 1
        self._seq += 1
        item = dict(entry)
        item['seq'] = self._seq
        self._items.append(item)
        return item

    def find_by(self, key: str, value: Any) -> dict[str, Any] | None:
        for item in reversed(self._items):
            if item.get(key) == value:
                return item
        return None

    def snapshot(
        self,
        *,
        since: int = 0,
        limit: int | None = None,
        clear: bool = False,
    ) -> dict[str, Any]:
        rows = [dict(x) for x in self._items if x.get('seq', 0) > since]
        if limit is not None and limit >= 0:
            rows = rows[-limit:] if limit > 0 else []
        last_seq = self._seq
        dropped = self._dropped
        if clear:
            self._items.clear()
        return {
            'entries': rows,
            'lastSeq': last_seq,
            'dropped': dropped,
            'limit': self.max_items,
        }

    def clear(self) -> None:
        self._items.clear()

    def __len__(self) -> int:
        return len(self._items)


@dataclass
class ScreencastViewer:
    """Per-viewer flow-control state: at most MAX_VIEWER_UNACKED frames in flight, latest-frame-wins."""

    viewer_id: int
    send_fn: Callable[[bytes], Awaitable[None]]
    unacked: int = 0
    pending_latest: bytes | None = None
    max_unacked: int = MAX_VIEWER_UNACKED
    with_meta: bool = False
    closed: bool = False
    sent_count: int = 0
    dropped_count: int = 0


class ScreencastHub:
    """Fans out base64-decoded JPEG frames with prompt upstream ACK and viewer backpressure."""

    def __init__(
        self,
        *,
        start_fn: Callable[[], Awaitable[None]],
        stop_fn: Callable[[], Awaitable[None]],
        ack_fn: Callable[[int], Awaitable[None]],
        max_unacked: int = MAX_VIEWER_UNACKED,
    ) -> None:
        self._start_fn = start_fn
        self._stop_fn = stop_fn
        self._ack_fn = ack_fn
        self._max_unacked = max_unacked
        self._viewers: dict[int, ScreencastViewer] = {}
        self._next_id = 0
        self._active = False
        self._lock = asyncio.Lock()
        self._bg_tasks: set[asyncio.Task[Any]] = set()

    def _spawn_bg(self, coro: Awaitable[Any]) -> asyncio.Task[Any]:
        task = asyncio.create_task(coro)
        self._bg_tasks.add(task)
        task.add_done_callback(self._bg_tasks.discard)
        return task

    @property
    def viewer_count(self) -> int:
        return len(self._viewers)

    @property
    def active(self) -> bool:
        return self._active

    async def subscribe(self, send_fn: Callable[[bytes], Awaitable[None]], *, with_meta: bool = False) -> ScreencastViewer:
        async with self._lock:
            self._next_id += 1
            viewer = ScreencastViewer(
                viewer_id=self._next_id,
                send_fn=send_fn,
                max_unacked=self._max_unacked,
                with_meta=with_meta,
            )
            was_empty = not self._viewers
            self._viewers[viewer.viewer_id] = viewer
            if was_empty and not self._active:
                self._active = True
                try:
                    await self._start_fn()
                except Exception:
                    self._active = False
                    self._viewers.pop(viewer.viewer_id, None)
                    raise
            return viewer

    async def unsubscribe(self, viewer_id: int) -> None:
        stop_needed = False
        async with self._lock:
            viewer = self._viewers.pop(viewer_id, None)
            if viewer is not None:
                viewer.closed = True
                viewer.pending_latest = None
            if not self._viewers and self._active:
                self._active = False
                stop_needed = True
        if stop_needed:
            await self._stop_fn()

    async def restart_if_active(self) -> None:
        """Stop and restart screencast on the newly active target when viewers are connected."""
        async with self._lock:
            if not self._viewers:
                return
            if self._active:
                try:
                    await self._stop_fn()
                except CDPError:
                    pass
            await self._start_fn()
            self._active = True

    def _schedule_deliver(self, viewer: ScreencastViewer, frame_bytes: bytes) -> None:
        if viewer.closed:
            return
        viewer.unacked += 1
        viewer.sent_count += 1
        self._spawn_bg(self._deliver(viewer, frame_bytes))

    async def _deliver(self, viewer: ScreencastViewer, frame_bytes: bytes) -> None:
        if viewer.closed:
            return
        try:
            await viewer.send_fn(frame_bytes)
        except (WebSocketClosed, OSError, ConnectionError, RuntimeError):
            await self.unsubscribe(viewer.viewer_id)

    async def ack_viewer(self, viewer_id: int, count: int = 1) -> None:
        """Release viewer in-flight frame slot(s) and flush pending_latest if present."""
        viewer = self._viewers.get(viewer_id)
        if viewer is None or viewer.closed:
            return
        viewer.unacked = max(0, viewer.unacked - max(1, count))
        if viewer.pending_latest is not None and viewer.unacked < viewer.max_unacked:
            pending = viewer.pending_latest
            viewer.pending_latest = None
            self._schedule_deliver(viewer, pending)

    async def on_screencast_frame(self, params: dict[str, Any], *, target_id: str = '') -> None:
        """Decode base64 JPEG once, ACK Chromium promptly, and fan out with latest-frame-wins."""
        session_id = params.get('sessionId')
        data_b64 = params.get('data', '')
        # Acknowledge Chromium immediately so slow viewers never stall capture.
        if session_id is not None:
            self._spawn_bg(self._safe_ack(int(session_id)))
        if not self._viewers or not data_b64:
            return
        try:
            jpeg_bytes = base64.b64decode(data_b64)
        except (ValueError, TypeError):
            return
        meta_packet: bytes | None = None
        for viewer in list(self._viewers.values()):
            if viewer.closed:
                continue
            payload = jpeg_bytes
            if viewer.with_meta:
                if meta_packet is None:
                    raw_meta = params.get('metadata') or {}
                    meta = {
                        'deviceWidth': raw_meta.get('deviceWidth', 1280),
                        'deviceHeight': raw_meta.get('deviceHeight', 800),
                        'offsetTop': raw_meta.get('offsetTop', 0),
                        'pageScaleFactor': raw_meta.get('pageScaleFactor', 1),
                        'scrollOffsetX': raw_meta.get('scrollOffsetX', 0),
                        'scrollOffsetY': raw_meta.get('scrollOffsetY', 0),
                        'timestamp': raw_meta.get('timestamp', time.time()),
                        'targetId': target_id,
                        'seq': session_id,
                    }
                    meta_bytes = json.dumps(meta, separators=(',', ':')).encode('utf-8')
                    meta_packet = struct.pack('!I', len(meta_bytes)) + meta_bytes + jpeg_bytes
                payload = meta_packet
            if viewer.unacked < viewer.max_unacked:
                self._schedule_deliver(viewer, payload)
            else:
                if viewer.pending_latest is not None:
                    viewer.dropped_count += 1
                viewer.pending_latest = payload

    async def _safe_ack(self, frame_session_id: int) -> None:
        try:
            await self._ack_fn(frame_session_id)
        except (CDPError, WebSocketClosed, OSError):
            pass


@dataclass
class TargetState:
    target_id: str
    target_type: str
    title: str = ''
    url: str = ''
    opener_id: str = ''
    session_id: str = ''
    attached: bool = False
    doc_gen: int = 1
    frame_id: str = ''
    open_dialog: dict[str, Any] | None = None
    extra: dict[str, Any] = field(default_factory=dict)


class CDPClient:
    """One persistent browser-level CDP WebSocket connection with target/buffer/screencast tracking."""

    def __init__(
        self,
        ws_url: str,
        *,
        download_dir: str | None = None,
        console_limit: int = DEFAULT_BUFFER_LIMIT,
        network_limit: int = DEFAULT_BUFFER_LIMIT,
        download_limit: int = 100,
    ) -> None:
        self.ws_url = ws_url
        self.download_dir = download_dir
        self._ws: AsyncWebSocket | None = None
        self._reader_task: asyncio.Task[None] | None = None
        self._next_id = 0
        self._pending: dict[int, asyncio.Future[dict[str, Any]]] = {}
        self._event_hooks: dict[str, list[Callable[[str, dict[str, Any], str | None], Awaitable[None] | None]]] = {}
        self.targets: dict[str, TargetState] = {}
        self.sessions: dict[str, str] = {}  # session_id -> target_id
        self.active_target_id: str | None = None
        self._screencast_target_id: str | None = None
        self._screencast_session_id: str | None = None
        self._screencast_opts: dict[str, Any] = {}
        self.console_buf = RingBuffer(max_items=console_limit)
        self.network_buf = RingBuffer(max_items=network_limit)
        self.download_buf = RingBuffer(max_items=download_limit)
        self._req_start: dict[str, float] = {}
        self.connected = False
        self.on_disconnect: Callable[[], None] | None = None
        self.screencast = ScreencastHub(
            start_fn=self._start_screencast,
            stop_fn=self._stop_screencast,
            ack_fn=self._ack_screencast,
        )

    def on_event(
        self,
        method: str,
        cb: Callable[[str, dict[str, Any], str | None], Awaitable[None] | None],
    ) -> None:
        self._event_hooks.setdefault(method, []).append(cb)

    def off_event(
        self,
        method: str,
        cb: Callable[[str, dict[str, Any], str | None], Awaitable[None] | None],
    ) -> None:
        hooks = self._event_hooks.get(method)
        if not hooks:
            return
        try:
            hooks.remove(cb)
        except ValueError:
            pass
        if not hooks:
            self._event_hooks.pop(method, None)

    async def connect(self, timeout: float = 10.0) -> None:
        self._ws = await AsyncWebSocket.connect(self.ws_url, timeout=timeout)
        self.connected = True
        self._reader_task = asyncio.create_task(self._read_loop())
        await self.send('Target.setDiscoverTargets', {'discover': True})
        if self.download_dir:
            os.makedirs(self.download_dir, exist_ok=True)
            await self.set_download_behavior(self.download_dir)
        res = await self.send('Target.getTargets')
        for info in res.get('targetInfos', []):
            self._upsert_target(info)
        if not self.active_target_id:
            pages = self.page_targets()
            if pages:
                self.active_target_id = pages[0].target_id

    async def close(self) -> None:
        self.connected = False
        task = self._reader_task
        self._reader_task = None
        if task is not None and not task.done():
            task.cancel()
        ws = self._ws
        self._ws = None
        if ws is not None:
            await ws.close()
        self._fail_pending(CDPError('CDP connection closed'))
        if task is not None:
            await asyncio.gather(task, return_exceptions=True)

    def _fail_pending(self, exc: Exception) -> None:
        for fut in list(self._pending.values()):
            if not fut.done():
                fut.set_exception(exc)
        self._pending.clear()

    async def send(
        self,
        method: str,
        params: dict[str, Any] | None = None,
        *,
        session_id: str | None = None,
        timeout: float = 15.0,
    ) -> dict[str, Any]:
        ws = self._ws
        if ws is None or ws.closed or not self.connected:
            raise CDPError(f'CDP not connected (cannot send {method})', method=method)
        self._next_id += 1
        msg_id = self._next_id
        payload: dict[str, Any] = {'id': msg_id, 'method': method}
        if params:
            payload['params'] = params
        if session_id:
            payload['sessionId'] = session_id
        loop = asyncio.get_running_loop()
        fut: asyncio.Future[dict[str, Any]] = loop.create_future()
        self._pending[msg_id] = fut
        try:
            await ws.send_text(json.dumps(payload))
            return await asyncio.wait_for(fut, timeout=timeout)
        except TimeoutError as exc:
            self._pending.pop(msg_id, None)
            raise CDPError(f'CDP timeout waiting for {method}', method=method) from exc
        except WebSocketClosed as exc:
            self._pending.pop(msg_id, None)
            raise CDPError(f'CDP closed during {method}: {exc}', method=method) from exc

    async def set_download_behavior(self, download_dir: str) -> None:
        os.makedirs(download_dir, exist_ok=True)
        self.download_dir = download_dir
        await self.send(
            'Browser.setDownloadBehavior',
            {
                'behavior': 'allow',
                'downloadPath': download_dir,
                'eventsEnabled': True,
            },
        )

    def page_targets(self) -> list[TargetState]:
        return [t for t in self.targets.values() if t.target_type == 'page']

    def _upsert_target(self, info: dict[str, Any]) -> TargetState:
        tid = info['targetId']
        st = self.targets.get(tid)
        if st is None:
            st = TargetState(
                target_id=tid,
                target_type=info.get('type', 'other'),
                title=info.get('title', ''),
                url=info.get('url', ''),
                opener_id=info.get('openerId', ''),
            )
            self.targets[tid] = st
        else:
            st.target_type = info.get('type', st.target_type)
            st.title = info.get('title', st.title)
            st.url = info.get('url', st.url)
            if info.get('openerId'):
                st.opener_id = info['openerId']
        if st.target_type == 'page' and not self.active_target_id:
            self.active_target_id = tid
        return st

    async def ensure_session(self, target_id: str | None = None) -> tuple[TargetState, str]:
        tid = target_id or self.active_target_id
        if not tid or tid not in self.targets:
            pages = self.page_targets()
            if not pages:
                created = await self.send('Target.createTarget', {'url': 'about:blank'})
                tid = created['targetId']
                self._upsert_target({'targetId': tid, 'type': 'page', 'url': 'about:blank'})
            else:
                tid = pages[0].target_id
        st = self.targets[tid]
        if st.session_id and st.attached:
            return st, st.session_id
        res = await self.send('Target.attachToTarget', {'targetId': tid, 'flatten': True})
        sid = res['sessionId']
        st.session_id = sid
        st.attached = True
        self.sessions[sid] = tid
        for domain in ('Page', 'Runtime', 'Network', 'Log', 'DOM', 'Accessibility'):
            try:
                await self.send(f'{domain}.enable', session_id=sid)
            except CDPError:
                pass
        try:
            frame_tree = await self.send('Page.getFrameTree', session_id=sid)
            st.frame_id = frame_tree.get('frameTree', {}).get('frame', {}).get('id', '')
        except CDPError:
            pass
        return st, sid

    async def _start_screencast(self) -> None:
        st, sid = await self.ensure_session()
        self._screencast_target_id = st.target_id
        self._screencast_session_id = sid
        try:
            await self.send(
                'Page.startScreencast',
                {'format': 'jpeg', 'quality': 75, 'everyNthFrame': 1, **self._screencast_opts},
                session_id=sid,
            )
        except Exception:
            self._screencast_target_id = None
            self._screencast_session_id = None
            raise

    async def _stop_screencast(self) -> None:
        sid = self._screencast_session_id
        tid = self._screencast_target_id
        self._screencast_session_id = None
        self._screencast_target_id = None
        if not sid and tid and tid in self.targets:
            sid = self.targets[tid].session_id
        if not sid:
            return
        try:
            await self.send('Page.stopScreencast', session_id=sid)
        except CDPError:
            pass

    async def _ack_screencast(self, frame_session_id: int) -> None:
        sid = self._screencast_session_id
        if not sid:
            return
        await self.send(
            'Page.screencastFrameAck',
            {'sessionId': frame_session_id},
            session_id=sid,
        )

    async def _ack_screencast_on_session(self, frame_session_id: int, cdp_session_id: str) -> None:
        try:
            await self.send(
                'Page.screencastFrameAck',
                {'sessionId': frame_session_id},
                session_id=cdp_session_id,
            )
        except (CDPError, WebSocketClosed, OSError):
            pass

    async def _read_loop(self) -> None:
        ws = self._ws
        if ws is None:
            return
        try:
            while self.connected and not ws.closed:
                op, data = await ws.recv()
                if op == OP_CLOSE:
                    break
                if op != OP_TEXT:
                    continue
                try:
                    msg = json.loads(data.decode('utf-8'))
                except (ValueError, UnicodeDecodeError):
                    continue
                msg_id = msg.get('id')
                if isinstance(msg_id, int):
                    fut = self._pending.pop(msg_id, None)
                    if fut is not None and not fut.done():
                        err = msg.get('error')
                        if err:
                            fut.set_exception(
                                CDPError(err.get('message', str(err)), code=err.get('code'))
                            )
                        else:
                            fut.set_result(msg.get('result') or {})
                    continue
                method = msg.get('method')
                if method:
                    params = msg.get('params') or {}
                    session_id = msg.get('sessionId')
                    await self._handle_event(method, params, session_id)
        except (WebSocketClosed, OSError, ConnectionError, asyncio.CancelledError):
            pass
        finally:
            self.connected = False
            self._fail_pending(CDPError('CDP connection lost'))
            if self.on_disconnect is not None:
                try:
                    self.on_disconnect()
                except (OSError, RuntimeError):
                    pass

    async def _handle_event(self, method: str, params: dict[str, Any], session_id: str | None) -> None:
        target_id = self.sessions.get(session_id or '', '') if session_id else ''
        target = self.targets.get(target_id) if target_id else None

        if method in ('Target.targetCreated', 'Target.targetInfoChanged'):
            self._upsert_target(params.get('targetInfo') or {})
        elif method == 'Target.targetDestroyed':
            tid = params.get('targetId', '')
            removed = self.targets.pop(tid, None)
            if removed and removed.session_id:
                self.sessions.pop(removed.session_id, None)
            if self.active_target_id == tid:
                pages = self.page_targets()
                self.active_target_id = pages[0].target_id if pages else None
        elif method == 'Target.attachedToTarget':
            info = params.get('targetInfo') or {}
            sid = params.get('sessionId', '')
            if info.get('targetId') and sid:
                st = self._upsert_target(info)
                st.session_id = sid
                st.attached = True
                self.sessions[sid] = st.target_id
        elif method == 'Target.detachedFromTarget':
            sid = params.get('sessionId', '')
            tid = self.sessions.pop(sid, '')
            if tid and tid in self.targets:
                self.targets[tid].attached = False
                self.targets[tid].session_id = ''
        elif method == 'Page.frameNavigated':
            frame = params.get('frame') or {}
            if target is not None and not frame.get('parentId'):
                target.frame_id = frame.get('id', target.frame_id)
                if frame.get('url'):
                    target.url = frame['url']
                target.doc_gen += 1
        elif method == 'DOM.documentUpdated':
            if target is not None:
                target.doc_gen += 1
        elif method == 'Page.javascriptDialogOpening':
            if target is not None:
                target.open_dialog = {
                    'type': params.get('type', 'alert'),
                    'message': params.get('message', ''),
                    'defaultPrompt': params.get('defaultPrompt', ''),
                    'url': params.get('url', ''),
                }
        elif method == 'Page.javascriptDialogClosed':
            if target is not None:
                target.open_dialog = None
        elif method == 'Page.screencastFrame':
            if session_id and session_id != self._screencast_session_id:
                frame_sid = params.get('sessionId')
                if frame_sid is not None:
                    self.screencast._spawn_bg(self._ack_screencast_on_session(int(frame_sid), session_id))
                return
            await self.screencast.on_screencast_frame(params, target_id=target_id)
        elif method == 'Runtime.consoleAPICalled':
            args = params.get('args') or []
            parts = [str(a.get('value', a.get('description', a.get('type', '')))) for a in args]
            self.console_buf.append({
                'targetId': target_id,
                'level': params.get('type', 'log'),
                'text': ' '.join(parts),
                'args': parts,
                'timestamp': params.get('timestamp', time.time()),
            })
        elif method == 'Runtime.exceptionThrown':
            details = params.get('exceptionDetails') or {}
            exc = details.get('exception') or {}
            self.console_buf.append({
                'targetId': target_id,
                'level': 'error',
                'text': exc.get('description') or details.get('text', 'exception'),
                'url': details.get('url', ''),
                'line': details.get('lineNumber'),
                'column': details.get('columnNumber'),
                'timestamp': params.get('timestamp', time.time()),
            })
        elif method == 'Log.entryAdded':
            entry = params.get('entry') or {}
            self.console_buf.append({
                'targetId': target_id,
                'level': entry.get('level', 'info'),
                'text': entry.get('text', ''),
                'url': entry.get('url', ''),
                'line': entry.get('lineNumber'),
                'timestamp': entry.get('timestamp', time.time()),
            })
        elif method == 'Network.requestWillBeSent':
            req_id = params.get('requestId', '')
            req = params.get('request') or {}
            ts = float(params.get('timestamp') or time.monotonic())
            self._req_start[req_id] = ts
            if len(self._req_start) > self.network_buf.max_items * 2:
                oldest = next(iter(self._req_start))
                self._req_start.pop(oldest, None)
            self.network_buf.append({
                'targetId': target_id,
                'requestId': req_id,
                'url': req.get('url', ''),
                'method': req.get('method', 'GET'),
                'type': params.get('type', ''),
                'status': None,
                'mimeType': '',
                'ok': None,
                'errorText': '',
                'durationMs': None,
                'timestamp': params.get('wallTime', time.time()),
            })
        elif method == 'Network.responseReceived':
            req_id = params.get('requestId', '')
            resp = params.get('response') or {}
            entry = self.network_buf.find_by('requestId', req_id)
            if entry is not None:
                status = resp.get('status')
                entry['status'] = status
                entry['mimeType'] = resp.get('mimeType', '')
                entry['ok'] = (200 <= status < 400) if isinstance(status, int) else None
        elif method == 'Network.loadingFinished':
            req_id = params.get('requestId', '')
            start = self._req_start.pop(req_id, None)
            entry = self.network_buf.find_by('requestId', req_id)
            if entry is not None and start is not None:
                ts = float(params.get('timestamp') or time.monotonic())
                entry['durationMs'] = round(max(0.0, (ts - start) * 1000.0), 2)
        elif method == 'Network.loadingFailed':
            req_id = params.get('requestId', '')
            start = self._req_start.pop(req_id, None)
            entry = self.network_buf.find_by('requestId', req_id)
            if entry is not None:
                entry['ok'] = False
                entry['errorText'] = params.get('errorText', 'failed')
                if start is not None:
                    ts = float(params.get('timestamp') or time.monotonic())
                    entry['durationMs'] = round(max(0.0, (ts - start) * 1000.0), 2)
        elif method == 'Browser.downloadWillBegin':
            self.download_buf.append({
                'guid': params.get('guid', ''),
                'url': params.get('url', ''),
                'suggestedFilename': params.get('suggestedFilename', ''),
                'state': 'inProgress',
                'receivedBytes': 0,
                'totalBytes': 0,
                'timestamp': time.time(),
            })
        elif method == 'Browser.downloadProgress':
            guid = params.get('guid', '')
            entry = self.download_buf.find_by('guid', guid)
            if entry is not None:
                entry['state'] = params.get('state', entry['state'])
                entry['receivedBytes'] = params.get('receivedBytes', entry['receivedBytes'])
                entry['totalBytes'] = params.get('totalBytes', entry['totalBytes'])
                if params.get('filePath'):
                    entry['filePath'] = params['filePath']

        for cb in list(self._event_hooks.get(method, ())):
            res = cb(method, params, target_id or None)
            if asyncio.iscoroutine(res):
                await res

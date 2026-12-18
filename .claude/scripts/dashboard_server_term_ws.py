# SPDX-License-Identifier: Apache-2.0
# A part of dashboard_server.py, run in its namespace (run_part()) after dashboard_server_term.py and before
# dashboard_server_handler.py, not a module of its own: wsproto WebSocket PTY bridge (GET /ws/term/<id>) over a
# single-thread nonblocking SSLSocket + selectors loop with subprotocol ticket auth, 16 KiB binary PTY chunks,
# 256 KiB / 64 KiB backpressure with 30 s stall detach, 5 s live session/grant rechecks, and attach-only child
# reaping (leaving the conveyor-term tmux server and session alive).
#
# Text JSON control frames (strict allowlist per type, <= 8 KiB):
#   {"type": "resize", "cols": <1..500>, "rows": <1..200>}  -> TIOCSWINSZ ioctl
#   {"type": "ack", "bytes": <int > 0>}                     -> release backpressure credit
#   {"type": "ping"}                                        -> reply {"type": "pong"}
#   {"type": "userInput", "data": "<non-empty utf-8 str>"}  -> write PTY bytes
# Binary client frames carry raw PTY bytes (e.g. terminal replies).
import errno
import fcntl
import importlib
import json
import os
import re
import selectors
import signal
import ssl
import struct
import subprocess
import sys
import termios
import threading
import time
import urllib.parse

TERM_WS_PROTO = 'conveyor-term-v1'
TERM_WS_TICKET_PREFIX = 'conveyor-ticket-'
TERM_WS_TICKET_TOK = re.compile(r'^[A-Za-z0-9_-]+$')
MAX_TERM_ATTACHMENTS = 4          # hard cap on concurrent WebSocket PTY attachments
TERM_WS_CHUNK_SIZE = 16 * 1024    # 16 KiB binary WS frame chunks for PTY output
TERM_WS_HIGH_WATER = 256 * 1024   # pause PTY reads when unacked output reaches 256 KiB
TERM_WS_LOW_WATER = 64 * 1024     # resume PTY reads when unacked output drops to <= 64 KiB
TERM_WS_STALL_TIMEOUT = 30.0      # detach after 30 s stalled at backpressure watermark
TERM_WS_RECHECK_INTERVAL = 5.0    # recheck exact grant every 5 s against live store/policy/session
TERM_WS_HANDSHAKE_TIMEOUT = 10.0  # blocking send timeout for HTTP 101 response
TERM_WS_CLOSE_TIMEOUT = 2.0       # best-effort flush window when sending a WS close frame
TERM_WS_EVICT_WAIT = TERM_WS_CLOSE_TIMEOUT + 3.0  # wait budget for an evicted attachment to release its slot
TERM_WS_MAX_WS_OUT = 512 * 1024   # cap queued outgoing WS bytes even before client stops ACKing
TERM_WS_MAX_PTY_IN = 256 * 1024   # cap queued incoming PTY bytes
TERM_WS_MAX_CONTROL_MSG = 8192    # cap incoming text JSON control message bytes
TERM_WS_DRAIN_MAX = 16            # cap TLS pending() reads per loop turn so timers/writes stay fair
TERM_WS_MIN_COLS, TERM_WS_MAX_COLS = 1, 500
TERM_WS_MIN_ROWS, TERM_WS_MAX_ROWS = 1, 200
TERM_PTY_EXEC = os.path.join(globals()['HERE'], 'conveyor_pty_exec.py')

TERM_ATTACH_LOCK = threading.Lock()
TERM_ATTACHMENTS = set()
_TERM_ATTACH_SEQ = 0


class _TermAttachment:
    """Tracked active WebSocket PTY attachment with staleness metadata and immediate eviction wake pipe."""

    def __init__(self, session_id, user, seq):
        now = time.monotonic()
        self.session_id = session_id
        self.user = user
        self.seq = seq
        self.created_at = now
        self.last_activity = now
        self.stall_since = None
        self.disconnected = False
        self.evicting = False
        self.evicted = threading.Event()
        self.released = threading.Event()
        self._wake_lock = threading.Lock()
        self.wake_r = -1
        self.wake_w = -1

    def touch(self):
        self.last_activity = time.monotonic()

    def attach_wake_pipe(self):
        """Create and return the nonblocking read fd used to wake selector.select() on eviction."""
        r_fd, w_fd = os.pipe()
        os.set_blocking(r_fd, False)
        os.set_blocking(w_fd, False)
        with self._wake_lock:
            if self.evicted.is_set():
                close_now = True
            else:
                self.wake_r = r_fd
                self.wake_w = w_fd
                close_now = False
        if close_now:
            os.close(r_fd)
            os.close(w_fd)
            return -1
        return r_fd

    def trigger_evict(self):
        """Mark this attachment evicted and wake its selector loop immediately."""
        self.evicted.set()
        with self._wake_lock:
            if self.wake_w >= 0:
                try:
                    os.write(self.wake_w, b'1')
                except (BlockingIOError, OSError):
                    pass

    def close_wake_pipe(self):
        """Close the wake pipe fds once (idempotent)."""
        with self._wake_lock:
            r_fd, w_fd = self.wake_r, self.wake_w
            self.wake_r = -1
            self.wake_w = -1
        for fd in (r_fd, w_fd):
            if fd >= 0:
                try:
                    os.close(fd)
                except OSError:
                    pass


def _term_evict_rank(att):
    """Order attachment candidates for eviction: disconnected first, then longest-stalled, then stalest/oldest."""
    if att.disconnected:
        return (0, att.last_activity, att.created_at, att.seq)
    if att.stall_since is not None:
        return (1, att.stall_since, att.created_at, att.seq)
    return (2, att.last_activity, att.created_at, att.seq)


def term_attached_session_ids():
    """Return session IDs with an active non-evicting WebSocket attachment."""
    with TERM_ATTACH_LOCK:
        return frozenset(att.session_id for att in TERM_ATTACHMENTS if not att.evicting)


def _term_ws_subprotocols(headers):
    """Strict allowlist parser for Sec-WebSocket-Protocol headers.
    Requires exactly two distinct tokens: TERM_WS_PROTO and one conveyor-ticket-<tok>."""
    tokens = []
    for raw in headers.get_all('Sec-WebSocket-Protocol') or []:
        for part in raw.split(','):
            tok = part.strip(' \t')
            if not tok:
                return None
            tokens.append(tok)
    if len(tokens) != 2 or len(set(tokens)) != 2 or TERM_WS_PROTO not in tokens:
        return None
    other = next(t for t in tokens if t != TERM_WS_PROTO)
    if not other.startswith(TERM_WS_TICKET_PREFIX):
        return None
    ticket = other[len(TERM_WS_TICKET_PREFIX):]
    return ticket if TERM_WS_TICKET_TOK.fullmatch(ticket) else None


def _term_ws_upgrade_ok(headers):
    """Verify RFC 6455 HTTP/1.1 WebSocket upgrade headers before ticket consumption."""
    upgrade = {t.strip(' \t').lower() for raw in (headers.get_all('Upgrade') or []) for t in raw.split(',')}
    conn = {t.strip(' \t').lower() for raw in (headers.get_all('Connection') or []) for t in raw.split(',')}
    ver = (headers.get('Sec-WebSocket-Version') or '').strip()
    key = (headers.get('Sec-WebSocket-Key') or '').strip()
    return 'websocket' in upgrade and 'upgrade' in conn and ver == '13' and bool(key)


def _term_ws_accept(wsproto_mod, path, headers):
    """Run wsproto's server handshake accepting ONLY TERM_WS_PROTO (no extensions, never echoing the ticket)."""
    ws_events = importlib.import_module('wsproto.events')
    ws_utils = importlib.import_module('wsproto.utilities')
    ws = wsproto_mod.WSConnection(wsproto_mod.ConnectionType.SERVER)
    lines = [f'GET {path} HTTP/1.1']
    for name in ('Host', 'Upgrade', 'Connection', 'Sec-WebSocket-Key',
                 'Sec-WebSocket-Version', 'Sec-WebSocket-Protocol'):
        for val in headers.get_all(name) or []:
            lines.append(f'{name}: {val}')
    try:
        ws.receive_data(('\r\n'.join(lines) + '\r\n\r\n').encode('latin-1'))
        if not any(isinstance(ev, ws_events.Request) for ev in ws.events()):
            return None, None, None, None
        resp = ws.send(ws_events.AcceptConnection(
            subprotocol=TERM_WS_PROTO,
            extensions=[],
            extra_headers=[(b'Cache-Control', b'no-store')],
        ))
    except (ws_utils.ProtocolError, ValueError, UnicodeEncodeError):
        return None, None, None, None
    return ws, ws_events, ws_utils, resp


def _term_drain_rfile(rfile):
    """Drain buffered bytes left in BaseHTTPRequestHandler.rfile after switching the socket nonblocking.
    Uses read1() so buffered bytes are returned before touching the raw socket and never dropped on WantRead."""
    chunks = []
    chunk_size = globals()['TERM_WS_CHUNK_SIZE']
    while True:
        try:
            chunk = rfile.read1(chunk_size)
        except (BlockingIOError, ssl.SSLWantReadError, ssl.SSLWantWriteError):
            break
        if not chunk:
            break
        chunks.append(chunk)
    return b''.join(chunks)


def _term_ssl_pending(sock):
    """Return buffered decrypted TLS bytes waiting inside OpenSSL, or 0 for plain sockets."""
    pending = getattr(sock, 'pending', None)
    if not callable(pending):
        return 0
    try:
        n = pending()
    except (OSError, ssl.SSLError):
        return 0
    return n if isinstance(n, int) and n > 0 else 0


def _term_set_winsize(master_fd, cols, rows):
    """Apply terminal dimensions to the PTY master via TIOCSWINSZ."""
    fcntl.ioctl(master_fd, termios.TIOCSWINSZ, struct.pack('HHHH', rows, cols, 0, 0))


def _term_is_int(val):
    return isinstance(val, int) and not isinstance(val, bool)


def _term_parse_resize(msg):
    if set(msg) != {'type', 'cols', 'rows'}:
        return None, 'invalid-resize'
    cols, rows = msg['cols'], msg['rows']
    if not (_term_is_int(cols) and _term_is_int(rows)
            and TERM_WS_MIN_COLS <= cols <= TERM_WS_MAX_COLS
            and TERM_WS_MIN_ROWS <= rows <= TERM_WS_MAX_ROWS):
        return None, 'invalid-resize'
    return 'resize', (cols, rows)


def _term_parse_ack(msg):
    if set(msg) != {'type', 'bytes'} or not (_term_is_int(msg['bytes']) and msg['bytes'] > 0):
        return None, 'invalid-ack'
    return 'ack', msg['bytes']


def _term_parse_ping(msg):
    return ('ping', None) if set(msg) == {'type'} else (None, 'invalid-ping')


def _term_parse_user_input(msg):
    if set(msg) != {'type', 'data'} or not isinstance(msg['data'], str) or not msg['data']:
        return None, 'invalid-input'
    try:
        return 'userInput', msg['data'].encode('utf-8')
    except UnicodeEncodeError:
        return None, 'invalid-input'


_TERM_CTRL_PARSERS = {
    'resize': _term_parse_resize,
    'ack': _term_parse_ack,
    'ping': _term_parse_ping,
    'userInput': _term_parse_user_input,
}


def _term_parse_control_msg(text):
    """Strict allowlist parser for text JSON control frames. Returns (kind, value) or (None, error_reason)."""
    try:
        msg = json.loads(text)
    except ValueError:
        return None, 'invalid-json'
    if not isinstance(msg, dict):
        return None, 'invalid-message'
    parser = _TERM_CTRL_PARSERS.get(msg.get('type'))
    return parser(msg) if parser is not None else (None, 'unknown-type')


def _term_spawn_attach(session_id, attach_argv=None):
    """Open a nonblocking PTY pair and launch tmux attach-session (or an isolated ssh -tt attach argv) via
    conveyor_pty_exec.py (no preexec_fn)."""
    g = globals()
    master_fd, slave_fd = os.openpty()
    proc = None
    env = dict(os.environ)
    env.pop('TMUX', None)
    if not env.get('TERM') or env.get('TERM') == 'dumb':
        env['TERM'] = 'xterm-256color'
    cmd = attach_argv if attach_argv is not None else [
        'bash', g['TERM_SERVICE_SCRIPT'], 'tmux', 'attach-session', '-t', f'={session_id}',
    ]
    try:
        proc = subprocess.Popen(
            [sys.executable, g['TERM_PTY_EXEC'], '--slave-fd', str(slave_fd), '--', *cmd],
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            pass_fds=(slave_fd,), close_fds=True, env=env,
        )
        os.close(slave_fd)
        slave_fd = -1
        os.set_blocking(master_fd, False)
        return master_fd, proc
    except BaseException:
        if slave_fd >= 0:
            try:
                os.close(slave_fd)
            except OSError:
                pass
        try:
            os.close(master_fd)
        except OSError:
            pass
        if proc is not None:
            _term_reap_attach(proc)
        raise


def _term_kill_attach_pg(proc, sig):
    try:
        os.killpg(proc.pid, sig)
    except ProcessLookupError:
        return
    except OSError:
        try:
            proc.send_signal(sig)
        except OSError:
            pass


def _term_reap_attach(proc):
    """Terminate and reap ONLY the attach child's process group (leaving the conveyor-term tmux server alive)."""
    if proc is None:
        return
    if proc.poll() is None:
        _term_kill_attach_pg(proc, signal.SIGTERM)
        try:
            proc.wait(timeout=1.0)
        except subprocess.TimeoutExpired:
            _term_kill_attach_pg(proc, signal.SIGKILL)
            try:
                proc.wait(timeout=1.0)
            except subprocess.TimeoutExpired:
                pass


class _TermWsPump:
    """Single-thread nonblocking SSLSocket + PTY DefaultSelector pump."""

    def __init__(self, sock, master_fd, ws, ws_events, ws_utils, *,
                 cookies, peer_ip, host, server_port, origin, slot=None):
        g = globals()
        self.sock = sock
        self.master_fd = master_fd
        self.ws = ws
        self.ws_events = ws_events
        self.ws_utils = ws_utils
        self.cookies = cookies
        self.peer_ip = peer_ip
        self.host = host
        self.server_port = server_port
        self.origin = origin
        self.slot = slot
        self.wake_fd = -1
        self.chunk_size = g['TERM_WS_CHUNK_SIZE']
        self.high_water = g['TERM_WS_HIGH_WATER']
        self.low_water = g['TERM_WS_LOW_WATER']
        self.stall_timeout = g['TERM_WS_STALL_TIMEOUT']
        self.recheck_interval = g['TERM_WS_RECHECK_INTERVAL']
        self.max_ws_out = g['TERM_WS_MAX_WS_OUT']
        self.max_pty_in = g['TERM_WS_MAX_PTY_IN']
        self.max_ctrl = g['TERM_WS_MAX_CONTROL_MSG']

        self.sel = selectors.DefaultSelector()
        self.ws_out = bytearray()
        self.ws_inflight = b''
        self.pty_in = bytearray()
        self.text_frags = []
        self.text_len = 0
        self.unacked_bytes = 0
        self.pty_paused = False
        self.stall_since = None
        self.sock_read_want_write = False
        self.sock_write_want_read = False
        self.sock_eof = False
        self.pty_open = master_fd >= 0
        self.closing = False
        self.close_deadline = None
        self.close_reason = 'closed'
        self.next_recheck = time.monotonic() + self.recheck_interval
        self.sock_mask = 0
        self.pty_mask = 0

    def _grant_ok(self):
        return globals()['term_check_grant'](
            self.cookies, peer_ip=self.peer_ip, host=self.host,
            server_port=self.server_port, origin=self.origin, require_origin=True,
        ) is not None

    def _queue_event(self, event):
        try:
            data = self.ws.send(event)
        except self.ws_utils.LocalProtocolError:
            return False
        if data:
            self.ws_out.extend(data)
        return True

    def _update_backpressure(self):
        queued = len(self.ws_out) + len(self.ws_inflight)
        if not self.pty_paused:
            if self.unacked_bytes >= self.high_water or queued >= self.max_ws_out:
                self.pty_paused = True
                self.stall_since = time.monotonic()
        elif self.unacked_bytes <= self.low_water and queued < self.max_ws_out // 2:
            self.pty_paused = False
            self.stall_since = None
        if self.slot is not None:
            self.slot.stall_since = self.stall_since

    def _begin_close(self, code, text, reason):
        if self.closing:
            return
        self.closing = True
        self.close_reason = reason
        self.close_deadline = time.monotonic() + TERM_WS_CLOSE_TIMEOUT
        if self.slot is not None:
            self.slot.disconnected = True
        self._close_pty()
        self._queue_event(self.ws_events.CloseConnection(code=code, reason=text))

    def _begin_evict_close(self):
        if self.slot is None or not self.slot.evicted.is_set():
            return
        if not self.closing:
            self._begin_close(1000, 'attachment evicted', 'evicted')
        if self.stall_since is not None or self.sock_eof:
            self.close_deadline = time.monotonic()

    def _close_pty(self):
        if not self.pty_open:
            return
        self.pty_open = False
        if self.pty_mask:
            try:
                self.sel.unregister(self.master_fd)
            except (KeyError, ValueError, OSError):
                pass
            self.pty_mask = 0

    def _queue_pty_input(self, raw):
        if not raw or not self.pty_open or self.closing:
            return
        if len(self.pty_in) + len(raw) > self.max_pty_in:
            self._begin_close(1013, 'input buffer full', 'input-overflow')
            return
        self.pty_in.extend(raw)

    def _touch_slot(self):
        if self.slot is not None:
            self.slot.touch()

    def _handle_resize(self, val):
        if not self.pty_open:
            return
        try:
            _term_set_winsize(self.master_fd, val[0], val[1])
        except OSError:
            self._close_pty()
            self._begin_close(1000, 'session detached', 'pty-error')

    def _handle_control(self, text):
        if self.closing:
            return
        kind, val = _term_parse_control_msg(text)
        if kind is None:
            self._begin_close(1003, val, val)
            return
        if kind == 'resize':
            self._touch_slot()
            self._handle_resize(val)
            return
        if kind == 'ack':
            self._touch_slot()
            self.unacked_bytes = max(0, self.unacked_bytes - val)
            self._update_backpressure()
            return
        if kind == 'ping':
            self._touch_slot()
            self._queue_event(self.ws_events.TextMessage(data='{"type":"pong"}'))
            return
        if not self._grant_ok():
            self._begin_close(1008, 'terminal grant invalid', 'grant-revoked')
            return
        self._touch_slot()
        self._queue_pty_input(val)

    def _handle_text_event(self, ev):
        self.text_len += len(ev.data.encode('utf-8', 'surrogatepass'))
        if self.text_len > self.max_ctrl:
            self._begin_close(1009, 'control frame too large', 'control-too-large')
            self.text_frags.clear()
            self.text_len = 0
            return
        self.text_frags.append(ev.data)
        if ev.message_finished:
            full = ''.join(self.text_frags)
            self.text_frags.clear()
            self.text_len = 0
            self._handle_control(full)

    def _handle_close_event(self, ev):
        if self.closing:
            return
        self.closing = True
        self.close_reason = 'client-closed'
        self.close_deadline = time.monotonic() + TERM_WS_CLOSE_TIMEOUT
        if self.slot is not None:
            self.slot.disconnected = True
        self._queue_event(ev.response())

    def _handle_ws_events(self):
        ev_mod = self.ws_events
        for ev in self.ws.events():
            if isinstance(ev, ev_mod.Ping):
                self._touch_slot()
                self._queue_event(ev.response())
            elif isinstance(ev, ev_mod.CloseConnection):
                self._handle_close_event(ev)
            elif isinstance(ev, ev_mod.BytesMessage):
                if not self.closing:
                    self._touch_slot()
                    self._queue_pty_input(ev.data)
            elif isinstance(ev, ev_mod.TextMessage):
                self._handle_text_event(ev)
                if self.closing:
                    return

    def _feed_ws_bytes(self, data):
        try:
            self.ws.receive_data(data)
            self._handle_ws_events()
        except self.ws_utils.RemoteProtocolError as e:
            if e.event_hint is not None:
                self._queue_event(e.event_hint)
            self._begin_close(1002, 'protocol error', 'ws-protocol-error')
        except self.ws_utils.LocalProtocolError:
            self._begin_close(1011, 'protocol error', 'ws-local-error')

    def _mark_sock_eof(self, reason):
        self.sock_read_want_write = False
        self.sock_eof = True
        if self.slot is not None:
            self.slot.disconnected = True
        if not self.closing:
            self.close_reason = reason

    def _flush_ws(self):
        while self.ws_inflight or self.ws_out:
            if not self.ws_inflight:
                n = min(len(self.ws_out), self.chunk_size)
                self.ws_inflight = bytes(self.ws_out[:n])
                del self.ws_out[:n]
            try:
                sent = self.sock.send(self.ws_inflight)
            except ssl.SSLWantReadError:
                self.sock_write_want_read = True
                return
            except (ssl.SSLWantWriteError, BlockingIOError):
                self.sock_write_want_read = False
                return
            except (ssl.SSLError, OSError):
                self._mark_sock_eof('socket-error')
                return
            self.sock_write_want_read = False
            if sent <= 0:
                self._mark_sock_eof('socket-error')
                return
            self.ws_inflight = self.ws_inflight[sent:]
            self._update_backpressure()

    def _recv_ws_chunk(self):
        """Read one nonblocking chunk from sock; returns bytes, or None to stop draining this turn."""
        try:
            data = self.sock.recv(self.chunk_size)
        except ssl.SSLWantWriteError:
            self.sock_read_want_write = True
            return None
        except (ssl.SSLWantReadError, BlockingIOError):
            self.sock_read_want_write = False
            return None
        except (ssl.SSLZeroReturnError, ssl.SSLEOFError):
            self._mark_sock_eof('client-eof')
            return None
        except (ssl.SSLError, OSError):
            self._mark_sock_eof('socket-error')
            return None
        self.sock_read_want_write = False
        if not data:
            self._mark_sock_eof('client-eof')
            return None
        return data

    def _read_ws_once(self):
        for _ in range(TERM_WS_DRAIN_MAX):
            if self.sock_eof:
                return
            data = self._recv_ws_chunk()
            if data is None:
                return
            self._feed_ws_bytes(data)
            if self.closing or _term_ssl_pending(self.sock) <= 0:
                return

    def _flush_pty(self):
        while self.pty_in and self.pty_open:
            try:
                written = os.write(self.master_fd, self.pty_in)
            except BlockingIOError:
                return
            except OSError as e:
                if e.errno in (errno.EAGAIN, errno.EWOULDBLOCK):
                    return
                if e.errno in (errno.EIO, errno.EPIPE, errno.EBADF):
                    self._close_pty()
                    self._begin_close(1000, 'session detached', 'pty-eof')
                    return
                raise
            if written <= 0:
                return
            del self.pty_in[:written]

    def _read_pty(self):
        if not self.pty_open or self.pty_paused or self.closing:
            return
        try:
            data = os.read(self.master_fd, self.chunk_size)
        except BlockingIOError:
            return
        except OSError as e:
            if e.errno in (errno.EAGAIN, errno.EWOULDBLOCK):
                return
            if e.errno in (errno.EIO, errno.EBADF):
                self._close_pty()
                self._begin_close(1000, 'session detached', 'pty-eof')
                return
            raise
        if not data:
            self._close_pty()
            self._begin_close(1000, 'session detached', 'pty-eof')
            return
        if self._queue_event(self.ws_events.BytesMessage(data=data)):
            self.unacked_bytes += len(data)
            self._update_backpressure()

    def _update_fd(self, target, old_mask, new_mask, label):
        if new_mask == old_mask:
            return old_mask
        if old_mask and new_mask:
            self.sel.modify(target, new_mask, data=label)
        elif old_mask:
            self.sel.unregister(target)
        else:
            self.sel.register(target, new_mask, data=label)
        return new_mask

    def _sync_selector(self):
        want_sock = 0
        if not self.sock_eof:
            if (not self.sock_read_want_write) or self.sock_write_want_read:
                want_sock |= selectors.EVENT_READ
            if (bool(self.ws_inflight or self.ws_out) and not self.sock_write_want_read) or self.sock_read_want_write:
                want_sock |= selectors.EVENT_WRITE
        self.sock_mask = self._update_fd(self.sock, self.sock_mask, want_sock, 'sock')

        want_pty = 0
        if self.pty_open and not self.closing:
            if not self.pty_paused:
                want_pty |= selectors.EVENT_READ
            if self.pty_in:
                want_pty |= selectors.EVENT_WRITE
        self.pty_mask = self._update_fd(self.master_fd, self.pty_mask, want_pty, 'pty')

    def _pending_ready(self):
        return (not self.sock_read_want_write and not self.sock_eof
                and not self.closing and _term_ssl_pending(self.sock) > 0)

    def _check_timers(self, now):
        self._begin_evict_close()
        if not self.closing and now >= self.next_recheck:
            if not self._grant_ok():
                self._begin_close(1008, 'terminal grant invalid', 'grant-revoked')
            else:
                self.next_recheck = now + self.recheck_interval
        if not self.closing and self.stall_since is not None and now - self.stall_since >= self.stall_timeout:
            self._begin_close(1013, 'output stalled', 'backpressure-stall')

    def _select_timeout(self):
        if self._pending_ready():
            return 0.0
        now = time.monotonic()
        wake = self.close_deadline if self.closing else self.next_recheck
        if not self.closing and self.stall_since is not None:
            wake = min(wake, self.stall_since + self.stall_timeout)
        return max(0.0, wake - now)

    def _dispatch_sock(self, mask):
        write_ready = ((self.sock_write_want_read and (mask & selectors.EVENT_READ))
                       or (not self.sock_write_want_read and (mask & selectors.EVENT_WRITE)))
        if write_ready and (self.ws_inflight or self.ws_out):
            self._flush_ws()
        read_ready = ((self.sock_read_want_write and (mask & selectors.EVENT_WRITE))
                      or (not self.sock_read_want_write and (mask & selectors.EVENT_READ)))
        if not self.sock_eof and read_ready:
            self._read_ws_once()

    def _dispatch_pty(self, mask):
        if (mask & selectors.EVENT_WRITE) and self.pty_in:
            self._flush_pty()
        if (mask & selectors.EVENT_READ) and not self.pty_paused and not self.closing:
            self._read_pty()

    def _opportunistic_flush(self):
        if self.pty_in:
            self._flush_pty()
        if not self.sock_eof and not self.sock_write_want_read and (self.ws_inflight or self.ws_out):
            self._flush_ws()

    def _pump_start(self, initial_bytes):
        if initial_bytes:
            self._feed_ws_bytes(initial_bytes)
            self._opportunistic_flush()

    def _dispatch_event(self, label, mask):
        if label == 'wake':
            if self.wake_fd >= 0:
                try:
                    os.read(self.wake_fd, 64)
                except (BlockingIOError, OSError):
                    pass
            self._begin_evict_close()
        elif label == 'sock':
            self._dispatch_sock(mask)
        elif label == 'pty' and self.pty_open:
            self._dispatch_pty(mask)

    def _attach_wake(self):
        if self.slot is None:
            return
        self.wake_fd = self.slot.attach_wake_pipe()
        if self.wake_fd >= 0:
            self.sel.register(self.wake_fd, selectors.EVENT_READ, data='wake')

    def _detach_wake(self):
        if self.wake_fd >= 0:
            try:
                self.sel.unregister(self.wake_fd)
            except (KeyError, ValueError, OSError):
                pass
            self.wake_fd = -1

    def _should_stop(self, now):
        if self.sock_eof:
            return True
        if not self.closing:
            return False
        if self.close_reason == 'evicted' and self.stall_since is not None:
            return True
        return not (self.ws_inflight or self.ws_out) or now >= self.close_deadline

    def run(self, initial_bytes):
        try:
            self._attach_wake()
            self._pump_start(initial_bytes)
            while True:
                now = time.monotonic()
                self._check_timers(now)
                if self._should_stop(now):
                    break
                # Drain OpenSSL buffered bytes before sleeping in selector.select().
                if self._pending_ready():
                    self._read_ws_once()
                    self._opportunistic_flush()
                    continue
                self._sync_selector()
                if not self.sock_mask and not self.pty_mask:
                    break
                for key, mask in self.sel.select(self._select_timeout()):
                    self._dispatch_event(key.data, mask)
                self._opportunistic_flush()
            return self.close_reason
        finally:
            self._detach_wake()
            self.sel.close()


def _term_ws_pump(sock, master_fd, ws, ws_events, ws_utils, initial_bytes, **ctx):
    """Drive the nonblocking SSLSocket and PTY master_fd in ONE thread via DefaultSelector."""
    return _TermWsPump(sock, master_fd, ws, ws_events, ws_utils, **ctx).run(initial_bytes)


def _term_ws_check_host_session(handler, user, target, session_id):
    """Verify a remote build-host session exists over isolated SSH and return its ssh -tt attach argv, or None."""
    g = globals()
    try:
        return g['term_host_check_session'](session_id)
    except g['Refused'] as e:
        handler._term_audit('term-ws', user, target, result='refused', status=e.code,
                            reason=g['_term_refusal_reason'](e), sessionId=session_id)
        handler.reply(e.code, str(e), {'Cache-Control': 'no-store'})
        return None


def _term_ws_check_session(handler, user, target, session_id):
    """Verify the target tmux session exists (locally or on the remote build host) before sending HTTP 101.
    Returns (True, attach_argv_or_None) when ready, or (False, None) after sending an error reply."""
    g = globals()
    if g['term_is_remote_session_id'](session_id):
        attach_argv = _term_ws_check_host_session(handler, user, target, session_id)
        return (attach_argv is not None, attach_argv)
    try:
        chk = g['term_tmux_run']('has-session', '-t', f'={session_id}')
    except g['Refused'] as e:
        handler._term_audit('term-ws', user, target, result='refused', status=e.code,
                            reason=g['_term_refusal_reason'](e), sessionId=session_id)
        handler.reply(e.code, str(e), {'Cache-Control': 'no-store'})
        return False, None
    if chk.returncode == 0:
        return True, None
    if g['_term_tmux_matches'](chk.stderr, g['_TERM_TMUX_ABSENT']):
        status, reason, msg = 503, 'service-unavailable', 'conveyor-term service is not running: run /conveyor-belt:setup'
    elif g['_term_tmux_matches'](chk.stderr, g['_TERM_TMUX_NOT_FOUND']):
        status, reason, msg = 404, 'not-found', f'terminal session not found: {session_id}'
    else:
        status, reason, msg = 502, 'tmux-failed', 'could not attach to terminal session'
    handler._term_audit('term-ws', user, target, result='refused', status=status, reason=reason, sessionId=session_id)
    handler.reply(status, msg, {'Cache-Control': 'no-store'})
    return False, None


def _term_ws_validate_upgrade(handler, path, user, store):
    """Validate path, upgrade headers, grant, subprotocol, and single-use ticket.
    Returns (session_id, ticket_rec, ctx) or None after sending an error reply."""
    g = globals()
    prefix = '/ws/term/'
    session_id = path[len(prefix):] if path.startswith(prefix) else ''
    if not session_id or '/' in session_id:
        handler._term_audit('term-ws', user, result='refused', status=404, reason='not-found')
        handler.send_error(404)
        return None
    if not g['TERM_SESSION_ID'].fullmatch(session_id):
        handler._term_audit('term-ws', user, result='refused', status=400, reason='bad-body')
        handler.send_error(400)
        return None
    if not _term_ws_upgrade_ok(handler.headers):
        handler._term_audit('term-ws', user, result='refused', status=400, reason='bad-upgrade', sessionId=session_id)
        handler.reply(400, 'invalid WebSocket upgrade headers', {'Cache-Control': 'no-store'})
        return None
    ctx = {
        'peer_ip': handler.client_address[0],
        'host': handler.headers.get('Host', ''),
        'server_port': handler.server.server_address[1],
        'origin': handler.headers.get('Origin'),
        'cookies': handler.headers.get('Cookie', ''),
    }
    try:
        g['term_require_grant'](ctx['cookies'], peer_ip=ctx['peer_ip'], host=ctx['host'],
                                server_port=ctx['server_port'], origin=ctx['origin'], store=store)
    except g['Refused'] as e:
        handler._term_audit('term-ws', user, '-', result='refused', status=e.code,
                            reason=g['_term_refusal_reason'](e), sessionId=session_id)
        handler.reply(e.code, str(e), {'Cache-Control': 'no-store'})
        return None
    ticket = _term_ws_subprotocols(handler.headers)
    if ticket is None:
        handler._term_audit('term-ws', user, result='refused', status=403, reason='bad-subprotocol', sessionId=session_id)
        handler.reply(403, 'invalid terminal WebSocket subprotocol', {'Cache-Control': 'no-store'})
        return None
    ticket_rec = g['term_consume_ticket'](
        ticket, session_id=session_id, origin=ctx['origin'], peer_ip=ctx['peer_ip'],
        host=ctx['host'], server_port=ctx['server_port'], cookies=ctx['cookies'], store=store,
    )
    if ticket_rec is None:
        handler._term_audit('term-ws', user, result='refused', status=403, reason='bad-ticket', sessionId=session_id)
        handler.reply(403, 'invalid or expired terminal ticket', {'Cache-Control': 'no-store'})
        return None
    return session_id, ticket_rec, ctx


def _term_ws_acquire_slot(handler, user, target, session_id):
    """Reserve a global attachment slot under TERM_ATTACH_LOCK, evicting the stalest/disconnected slot if full."""
    global _TERM_ATTACH_SEQ
    g = globals()
    limit = g['MAX_TERM_ATTACHMENTS']
    while True:
        victim = None
        wait_on = None
        with TERM_ATTACH_LOCK:
            if len(TERM_ATTACHMENTS) < limit:
                _TERM_ATTACH_SEQ += 1
                cand = _TermAttachment(session_id, target, _TERM_ATTACH_SEQ)
                TERM_ATTACHMENTS.add(cand)
                return cand
            evicting_slots = [att for att in TERM_ATTACHMENTS if att.evicting]
            if evicting_slots:
                wait_on = evicting_slots[0]
            else:
                candidates = list(TERM_ATTACHMENTS)
                if candidates:
                    victim = min(candidates, key=_term_evict_rank)
                    victim.evicting = True
        if victim is not None:
            handler._term_audit('term-ws-evict', user, target, result='ok',
                                sessionId=session_id, evictedSessionId=victim.session_id)
            victim.trigger_evict()
            wait_on = victim
        if wait_on is None or not wait_on.released.wait(timeout=TERM_WS_EVICT_WAIT):
            handler._term_audit('term-ws', user, target, result='refused', status=503,
                                reason='attachment-limit', sessionId=session_id)
            handler.reply(503, f'maximum of {limit} terminal attachments reached',
                          {'Cache-Control': 'no-store'})
            return None


def _term_ws_cleanup(handler, user, ticket_rec, session_id, master_fd, proc, slot, reason):
    """Release this WebSocket's PTY fd, attach child, wake pipe, and slot after an upgrade."""
    if master_fd >= 0:
        try:
            os.close(master_fd)
        except OSError:
            pass
    _term_reap_attach(proc)
    if slot is not None:
        slot.close_wake_pipe()
        with TERM_ATTACH_LOCK:
            TERM_ATTACHMENTS.discard(slot)
        slot.released.set()
    if proc is not None:
        handler._term_audit('term-ws-close', user, ticket_rec['user'], result='ok',
                            mode=ticket_rec['mode'], sessionId=session_id, reason=reason)


def term_ws_serve(handler, path, user, store, wsproto_mod):
    """Handle GET /ws/term/<id> after authed(), own_origin(), and lazy term_wsproto() checks."""
    validated = _term_ws_validate_upgrade(handler, path, user, store)
    if validated is None:
        return None
    session_id, ticket_rec, ctx = validated

    master_fd = -1
    proc = None
    slot = None
    reason = 'error'
    try:
        ok, attach_argv = _term_ws_check_session(handler, user, ticket_rec['user'], session_id)
        if not ok:
            return None
        ws, ws_events, ws_utils, resp = _term_ws_accept(
            wsproto_mod, urllib.parse.urlsplit(path).path, handler.headers
        )
        if ws is None:
            handler._term_audit('term-ws', user, ticket_rec['user'], result='refused', status=400,
                                reason='bad-upgrade', sessionId=session_id)
            return handler.reply(400, 'invalid WebSocket upgrade request', {'Cache-Control': 'no-store'})
        slot = _term_ws_acquire_slot(handler, user, ticket_rec['user'], session_id)
        if slot is None:
            return None

        handler.close_connection = True
        conn = handler.connection
        try:
            conn.settimeout(TERM_WS_HANDSHAKE_TIMEOUT)
            conn.sendall(resp)
            conn.setblocking(False)
            initial_bytes = _term_drain_rfile(handler.rfile)
        except (OSError, ssl.SSLError, TimeoutError):
            handler._term_audit('term-ws', user, ticket_rec['user'], result='error',
                                mode=ticket_rec['mode'], sessionId=session_id, reason='handshake-send-failed')
            return None

        if slot.evicted.is_set():
            reason = 'evicted'
            return None

        master_fd, proc = _term_spawn_attach(session_id, attach_argv=attach_argv)
        handler._term_audit('term-ws', user, ticket_rec['user'], result='ok',
                            mode=ticket_rec['mode'], sessionId=session_id)
        reason = _term_ws_pump(conn, master_fd, ws, ws_events, ws_utils, initial_bytes, slot=slot, **ctx)
        return None
    finally:
        _term_ws_cleanup(handler, user, ticket_rec, session_id, master_fd, proc, slot, reason)

# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: wsproto WebSocket PTY bridge (GET /ws/term/<id>) over a
# single-thread nonblocking SSLSocket + selectors loop with subprotocol ticket auth, 16 KiB binary PTY chunks,
# 256 KiB / 64 KiB backpressure with 30 s stall detach, 5 s live session/grant rechecks, and attach-only child
# reaping (leaving the conveyor-term tmux server and session alive).
#
# Text JSON control frames (strict allowlist per type, <= 8 KiB except userInput up to TERM_WS_MAX_PTY_IN bytes):
#   {"type": "resize", "cols": <1..500>, "rows": <1..200>}  -> TIOCSWINSZ ioctl
#   {"type": "ack", "bytes": <int > 0>}                     -> release backpressure credit
#   {"type": "ping"}                                        -> reply {"type": "pong"}
#   {"type": "userInput", "data": "<non-empty utf-8 str>"}  -> write PTY bytes
# Server text JSON control frames:
#   {"type": "pong"}                                        -> reply to ping
#   {"type": "exited", "exitStatus": <int|null>}            -> pane exited under remain-on-exit before WS close
# Binary client frames carry raw PTY bytes (e.g. terminal replies).
import errno
import json
import os
import selectors
import signal
import socket
import ssl
import subprocess
import sys
import threading
import time
import urllib.parse

import dashboard_server_base as _base
import dashboard_server_term as _term
import dashboard_server_term_grants as _term_grants
import dashboard_server_term_ws_attach as _term_ws_attach
import dashboard_server_term_ws_proto as _term_ws_proto

MAX_TERM_ATTACHMENTS = 4          # hard cap on concurrent WebSocket PTY attachments
TERM_WS_CHUNK_SIZE = 16 * 1024    # 16 KiB binary WS frame chunks for PTY output
TERM_WS_HIGH_WATER = 256 * 1024   # pause PTY reads when unacked output reaches 256 KiB
TERM_WS_LOW_WATER = 64 * 1024     # resume PTY reads when unacked output drops to <= 64 KiB
TERM_WS_STALL_TIMEOUT = 30.0      # detach after 30 s stalled at backpressure watermark
TERM_WS_RECHECK_INTERVAL = 5.0    # recheck exact grant and #{pane_dead} every 5 s
TERM_WS_KEEPALIVE_INTERVAL = 30.0 # send server WS Ping keepalive every 30 s
TERM_WS_DEAD_INITIAL_DELAY = 0.5  # short post-attach #{pane_dead} probe delay under remain-on-exit on
TERM_WS_HANDSHAKE_TIMEOUT = 10.0  # blocking send timeout for HTTP 101 response
TERM_WS_CLOSE_TIMEOUT = 2.0       # best-effort flush window when sending a WS close frame
TERM_WS_EVICT_CLOSE_GRACE = 0.25  # brief close-frame flush grace on stalled/EOF eviction
TERM_WS_EVICT_WAIT = TERM_WS_CLOSE_TIMEOUT + 3.0  # wait budget for an evicted attachment to release its slot
TERM_WS_MAX_WS_OUT = 512 * 1024   # cap queued outgoing WS bytes even before client stops ACKing
TERM_WS_MAX_PTY_IN = 256 * 1024   # cap queued incoming PTY bytes
TERM_WS_MAX_CONTROL_MSG = 8192    # cap incoming non-userInput text JSON control message bytes
TERM_WS_MAX_INPUT_MSG = TERM_WS_MAX_PTY_IN * 6 + 64  # cap JSON-escaped userInput frame bytes (worst-case \u00XX)
TERM_WS_DRAIN_MAX = 16            # cap TLS pending() and pre-close PTY drain reads per turn so timers/writes stay fair
TERM_PTY_EXEC = os.path.join(_base.HERE, 'conveyor_pty_exec.py')

_TERM_DEAD_PROBES_LOCK = threading.Lock()
_TERM_DEAD_PROBES = {}  # session_id -> active pane_dead probe Thread


def _term_spawn_attach(session_id, attach_argv=None, cols=None, rows=None):
    """Open a nonblocking PTY pair, optionally apply initial TIOCSWINSZ, and launch tmux attach-session (or an
    isolated ssh -tt attach argv) via conveyor_pty_exec.py (no preexec_fn)."""
    master_fd, slave_fd = os.openpty()
    proc = None
    env = dict(os.environ)
    env.pop('TMUX', None)
    if not env.get('TERM') or env.get('TERM') == 'dumb':
        env['TERM'] = 'xterm-256color'
    cmd = attach_argv if attach_argv is not None else [
        'bash', _term.TERM_SERVICE_SCRIPT, 'tmux', 'attach-session', '-t', f'={session_id}',
    ]
    try:
        if cols is not None and rows is not None:
            _term_ws_proto._term_set_winsize(master_fd, cols, rows)
        proc = subprocess.Popen(
            [sys.executable, TERM_PTY_EXEC, '--slave-fd', str(slave_fd), '--', *cmd],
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
                 cookies, peer_ip, host, server_port, origin, slot=None, session_id=None):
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
        self.session_id = session_id if session_id is not None else (slot.session_id if slot is not None else None)
        self.wake_fd = -1
        self.chunk_size = TERM_WS_CHUNK_SIZE
        self.high_water = TERM_WS_HIGH_WATER
        self.low_water = TERM_WS_LOW_WATER
        self.stall_timeout = TERM_WS_STALL_TIMEOUT
        self.recheck_interval = TERM_WS_RECHECK_INTERVAL
        self.keepalive_interval = TERM_WS_KEEPALIVE_INTERVAL
        self.max_ws_out = TERM_WS_MAX_WS_OUT
        self.max_pty_in = TERM_WS_MAX_PTY_IN
        self.max_ctrl = TERM_WS_MAX_CONTROL_MSG
        self.max_input_msg = TERM_WS_MAX_INPUT_MSG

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
        now = time.monotonic()
        self.next_recheck = now + self.recheck_interval
        self.next_keepalive = now + self.keepalive_interval
        self.next_dead_check = now + TERM_WS_DEAD_INITIAL_DELAY if self.session_id else None
        self._dead_probe_lock = threading.Lock()
        self._dead_probe_done = False
        self._dead_probe_status = None
        self._dead_probe_thread = None
        self.sock_mask = 0
        self.pty_mask = 0

    def _grant_ok(self):
        return _term_grants.term_check_grant(
            self.cookies, peer_ip=self.peer_ip, host=self.host,
            server_port=self.server_port, origin=self.origin, require_origin=True,
        ) is not None

    def _require_grant(self):
        if self._grant_ok():
            return True
        self._begin_close(1008, 'terminal grant invalid', 'grant-revoked')
        return False

    def _queue_event(self, event, *, capped=False):
        queued = len(self.ws_out) + len(self.ws_inflight)
        if capped and queued >= self.max_ws_out:
            return False
        try:
            data = self.ws.send(event)
        except self.ws_utils.LocalProtocolError:
            return False
        if data:
            if capped and queued + len(data) > self.max_ws_out:
                return False
            self.ws_out.extend(data)
        return True

    def _update_backpressure(self, progress=False):
        queued = len(self.ws_out) + len(self.ws_inflight)
        if not self.pty_paused:
            if self.unacked_bytes >= self.high_water or queued >= self.max_ws_out:
                self.pty_paused = True
                self.stall_since = time.monotonic()
        elif self.unacked_bytes <= self.low_water and queued < self.max_ws_out // 2:
            self.pty_paused = False
            self.stall_since = None
        elif progress:
            self.stall_since = time.monotonic()
        if self.slot is not None:
            self.slot.stall_since = self.stall_since

    def _begin_close(self, code, text, reason, *, send_close=True):
        if self.closing:
            return
        self.closing = True
        self.close_reason = reason
        self.close_deadline = time.monotonic() + TERM_WS_CLOSE_TIMEOUT
        if self.slot is not None:
            self.slot.disconnected = True
        self._close_pty()
        if send_close:
            self._queue_event(self.ws_events.CloseConnection(code=code, reason=text))

    def _begin_evict_close(self):
        if self.slot is None:
            return
        if self.slot.shutdown.is_set():
            if not self.closing:
                self._begin_close(1012, 'service restart', 'server-restart')
            dl = self.slot.shutdown_deadline
            if dl is not None and (self.close_deadline is None or dl < self.close_deadline):
                self.close_deadline = dl
            return
        if not self.slot.evicted.is_set():
            return
        if not self.closing:
            self._begin_close(1000, 'attachment evicted', 'evicted')
        if self.stall_since is not None or self.sock_eof:
            grace_end = time.monotonic() + TERM_WS_EVICT_CLOSE_GRACE
            if self.close_deadline is None or grace_end < self.close_deadline:
                self.close_deadline = grace_end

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
            _term_ws_proto._term_set_winsize(self.master_fd, val[0], val[1])
        except OSError:
            self._close_pty()
            self._begin_close(1000, 'session detached', 'pty-error')

    def _handle_control(self, text, byte_len=None):
        if self.closing:
            return
        if byte_len is None:
            byte_len = len(text.encode('utf-8', 'surrogatepass'))
        kind, val = _term_ws_proto._term_parse_control_msg(text)
        if kind != 'userInput' and byte_len > self.max_ctrl:
            self._begin_close(1009, 'control frame too large', 'control-too-large')
            return
        if kind is None:
            self._begin_close(1007, val, val)
            return
        if kind == 'resize':
            self._touch_slot()
            self._handle_resize(val)
        elif kind == 'ack':
            self._touch_slot()
            prev = self.unacked_bytes
            self.unacked_bytes = max(0, prev - val)
            self._update_backpressure(progress=self.unacked_bytes < prev)
        elif self._require_grant():
            self._touch_slot()
            if kind == 'ping':
                self._queue_event(self.ws_events.TextMessage(data='{"type":"pong"}'), capped=True)
            else:
                self._queue_pty_input(val)

    def _handle_text_event(self, ev):
        self.text_len += len(ev.data.encode('utf-8', 'surrogatepass'))
        if self.text_len > self.max_input_msg:
            self._begin_close(1009, 'control frame too large', 'control-too-large')
            self.text_frags.clear()
            self.text_len = 0
            return
        self.text_frags.append(ev.data)
        if ev.message_finished:
            full = ''.join(self.text_frags)
            byte_len = self.text_len
            self.text_frags.clear()
            self.text_len = 0
            self._handle_control(full, byte_len)

    def _handle_close_event(self, ev):
        if self.closing:
            return
        if self.pty_in and self.pty_open:
            self._flush_pty(close_on_err=False)
        self._begin_close(1000, '', 'client-closed', send_close=False)
        self._queue_event(ev.response())

    def _handle_ws_events(self):
        ev_mod = self.ws_events
        for ev in self.ws.events():
            if isinstance(ev, ev_mod.Ping):
                if not self.closing:
                    self._touch_slot()
                    self._queue_event(ev.response(), capped=True)
            elif isinstance(ev, ev_mod.CloseConnection):
                self._handle_close_event(ev)
            elif isinstance(ev, ev_mod.BytesMessage):
                if not self.closing:
                    if not self._require_grant():
                        return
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
            hint_closes = isinstance(e.event_hint, self.ws_events.CloseConnection)
            if e.event_hint is not None and not (hint_closes and self.closing):
                self._queue_event(e.event_hint)
            self._begin_close(1002, 'protocol error', 'ws-protocol-error', send_close=not hint_closes)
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
            self._update_backpressure(progress=True)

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
            if self.closing or _term_ws_proto._term_ssl_pending(self.sock) <= 0:
                return

    def _flush_pty(self, *, close_on_err=True):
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
                    if close_on_err:
                        self._begin_close(1000, 'session detached', 'pty-eof')
                    return
                raise
            if written <= 0:
                return
            del self.pty_in[:written]

    def _read_pty_batch(self):
        """Drain immediately-available nonblocking PTY bytes up to chunk_size; return (bytes, close_pty)."""
        buf = bytearray()
        close_pty = False
        while len(buf) < self.chunk_size:
            try:
                chunk = os.read(self.master_fd, self.chunk_size - len(buf))
            except BlockingIOError:
                break
            except OSError as e:
                if e.errno in (errno.EAGAIN, errno.EWOULDBLOCK):
                    break
                if e.errno in (errno.EIO, errno.EBADF):
                    close_pty = True
                    break
                raise
            if not chunk:
                close_pty = True
                break
            buf.extend(chunk)
        return bytes(buf), close_pty

    def _read_pty(self):
        if not self.pty_open or self.pty_paused or self.closing:
            return
        data, close_pty = self._read_pty_batch()
        if data and self._queue_event(self.ws_events.BytesMessage(data=data)):
            self.unacked_bytes += len(data)
            if not close_pty:
                self._update_backpressure()
        if close_pty:
            self._close_pty()
            self._begin_close(1000, 'session detached', 'pty-eof')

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
                and not self.closing and _term_ws_proto._term_ssl_pending(self.sock) > 0)

    def _drain_pty_before_close(self):
        if not self.pty_open:
            return
        for _ in range(TERM_WS_DRAIN_MAX):
            if len(self.ws_out) + len(self.ws_inflight) >= self.max_ws_out:
                return
            try:
                data = os.read(self.master_fd, self.chunk_size)
            except BlockingIOError:
                return
            except OSError as e:
                if e.errno in (errno.EAGAIN, errno.EWOULDBLOCK, errno.EIO, errno.EBADF):
                    return
                raise
            if not data:
                return
            if self._queue_event(self.ws_events.BytesMessage(data=data)):
                self.unacked_bytes += len(data)

    def _apply_pane_dead(self, status, now):
        if status is not None and status[0]:
            self._drain_pty_before_close()
            payload = json.dumps({'type': 'exited', 'exitStatus': status[1]}, separators=(',', ':'))
            self._queue_event(self.ws_events.TextMessage(data=payload))
            self._begin_close(1000, 'session exited', 'pane-dead')
            return
        self.next_dead_check = now + self.recheck_interval

    def _run_dead_probe(self):
        status = None
        done = False
        try:
            status = _term.term_pane_dead_status(self.session_id)
            done = True
        finally:
            with self._dead_probe_lock:
                if done:
                    self._dead_probe_status = status
                    self._dead_probe_done = True
            with _TERM_DEAD_PROBES_LOCK:
                if _TERM_DEAD_PROBES.get(self.session_id) is threading.current_thread():
                    del _TERM_DEAD_PROBES[self.session_id]
            if done and self.slot is not None:
                self.slot.wake()

    def _check_pane_dead(self, now):
        # Run pane_dead probes off the pump thread so subprocess/SSH timeouts never stall PTY I/O or eviction.
        with self._dead_probe_lock:
            if self._dead_probe_done:
                status = self._dead_probe_status
                self._dead_probe_status = None
                self._dead_probe_done = False
                has_result = True
            else:
                status = None
                has_result = False
        if has_result:
            self._apply_pane_dead(status, now)
            return
        if not self.session_id or self.next_dead_check is None or now < self.next_dead_check:
            return
        # Allow at most one active probe thread per session_id across concurrent or reconnecting pumps.
        with _TERM_DEAD_PROBES_LOCK:
            existing = _TERM_DEAD_PROBES.get(self.session_id)
            if existing is not None and existing.is_alive():
                self.next_dead_check = now + self.recheck_interval
                return
            thread = threading.Thread(target=self._run_dead_probe, name='term-ws-dead-probe', daemon=True)
            _TERM_DEAD_PROBES[self.session_id] = thread
            self._dead_probe_thread = thread
            try:
                thread.start()
            except BaseException:
                _TERM_DEAD_PROBES.pop(self.session_id, None)
                self._dead_probe_thread = None
                raise
        self.next_dead_check = now + self.recheck_interval

    def _check_timers(self, now):
        self._begin_evict_close()
        if not self.closing and now >= self.next_recheck:
            if not self._require_grant():
                return
            self.next_recheck = now + self.recheck_interval
        if not self.closing:
            self._check_pane_dead(now)
        if not self.closing and self.stall_since is not None and now - self.stall_since >= self.stall_timeout:
            self._begin_close(1013, 'output stalled', 'backpressure-stall')
        if not self.closing and now >= self.next_keepalive:
            self.next_keepalive = now + self.keepalive_interval
            self._queue_event(self.ws_events.Ping(payload=b''), capped=True)

    def _select_timeout(self):
        if self._pending_ready():
            return 0.0
        now = time.monotonic()
        wake = self.close_deadline if self.closing else min(self.next_recheck, self.next_keepalive)
        if not self.closing and self.next_dead_check is not None:
            wake = min(wake, self.next_dead_check)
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


def _term_ws_acquire_slot(handler, user, target, session_id):
    """Reserve a global attachment slot under TERM_ATTACH_LOCK, evicting the stalest/disconnected slot if full."""
    while True:
        victim = None
        wait_on = None
        shutting_down = False
        with _term_ws_attach.TERM_ATTACH_LOCK:
            if _term_ws_attach.TERM_WS_SHUTTING_DOWN:
                shutting_down = True
            elif len(_term_ws_attach.TERM_ATTACHMENTS) < MAX_TERM_ATTACHMENTS:
                _term_ws_attach._TERM_ATTACH_SEQ += 1
                cand = _term_ws_attach._TermAttachment(session_id, target, _term_ws_attach._TERM_ATTACH_SEQ)
                _term_ws_attach.TERM_ATTACHMENTS.add(cand)
                return cand
            else:
                evicting_slots = [att for att in _term_ws_attach.TERM_ATTACHMENTS if att.evicting]
                if evicting_slots:
                    wait_on = evicting_slots[0]
                else:
                    candidates = list(_term_ws_attach.TERM_ATTACHMENTS)
                    if candidates:
                        victim = min(candidates, key=_term_ws_attach._term_evict_rank)
                        victim.evicting = True
        if shutting_down:
            handler._term_audit('term-ws', user, target, result='refused', status=503,
                                reason='server-restart', sessionId=session_id)
            handler.reply(503, 'server is restarting', {'Cache-Control': 'no-store'})
            return None
        if victim is not None:
            handler._term_audit('term-ws-evict', user, target, result='ok',
                                sessionId=session_id, evictedSessionId=victim.session_id)
            victim.trigger_evict()
            wait_on = victim
        if wait_on is None or not wait_on.released.wait(timeout=TERM_WS_EVICT_WAIT):
            handler._term_audit('term-ws', user, target, result='refused', status=503,
                                reason='attachment-limit', sessionId=session_id)
            handler.reply(503, f'maximum of {MAX_TERM_ATTACHMENTS} terminal attachments reached',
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
        with _term_ws_attach.TERM_ATTACH_LOCK:
            _term_ws_attach.TERM_ATTACHMENTS.discard(slot)
        slot.released.set()
    if proc is not None:
        handler._term_audit('term-ws-close', user, ticket_rec['user'], result='ok',
                            mode=ticket_rec['mode'], sessionId=session_id, reason=reason)


def _term_ws_enable_nodelay(conn):
    """Disable Nagle's algorithm on upgraded TCP WebSocket sockets; ignore OSError on non-TCP sockets."""
    try:
        conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    except OSError:
        pass


def term_ws_serve(handler, path, user, store, wsproto_mod):
    """Handle GET /ws/term/<id> after authed(), own_origin(), and lazy term_wsproto() checks."""
    validated = _term._term_ws_validate_upgrade(handler, path, user, store)
    if validated is None:
        return None
    session_id, ticket, ticket_rec, ctx, (cols, rows), hold = validated

    master_fd = -1
    proc = None
    slot = None
    reason = 'error'
    consumed = False
    try:
        ok, attach_argv = _term._term_ws_check_session(handler, user, ticket_rec['user'], session_id)
        if not ok:
            return None
        ws, ws_events, ws_utils, resp = _term_ws_proto._term_ws_accept(
            wsproto_mod, urllib.parse.urlsplit(path).path, handler.headers
        )
        if ws is None:
            handler._term_audit('term-ws', user, ticket_rec['user'], result='refused', status=400,
                                reason='bad-upgrade', sessionId=session_id)
            return handler.reply(400, 'invalid WebSocket upgrade request', {'Cache-Control': 'no-store'})
        slot = _term_ws_acquire_slot(handler, user, ticket_rec['user'], session_id)
        if slot is None:
            return None
        # Consume the reserved ticket only after transient 502/503/504 session and slot checks pass.
        consumed_rec = _term_grants.term_consume_ticket(
            ticket, session_id=session_id, origin=ctx['origin'], peer_ip=ctx['peer_ip'],
            host=ctx['host'], server_port=ctx['server_port'], cookies=ctx['cookies'], hold=hold,
        )
        if consumed_rec is None:
            handler._term_audit('term-ws', user, result='refused', status=403,
                                reason='bad-ticket', sessionId=session_id)
            return handler.reply(403, 'invalid or expired terminal ticket', {'Cache-Control': 'no-store'})
        ticket_rec = consumed_rec
        consumed = True

        handler.close_connection = True
        conn = handler.connection
        try:
            conn.settimeout(TERM_WS_HANDSHAKE_TIMEOUT)
            conn.sendall(resp)
            conn.setblocking(False)
            initial_bytes = _term_ws_proto._term_drain_rfile(handler.rfile)
        except (OSError, ssl.SSLError, TimeoutError):
            handler._term_audit('term-ws', user, ticket_rec['user'], result='error',
                                mode=ticket_rec['mode'], sessionId=session_id, reason='handshake-send-failed')
            return None
        _term_ws_enable_nodelay(conn)

        if slot.shutdown.is_set():
            reason = _term_ws_pump(conn, -1, ws, ws_events, ws_utils, b'', slot=slot, **ctx)
            return None
        if slot.evicted.is_set():
            reason = 'evicted'
            return None

        master_fd, proc = _term_spawn_attach(session_id, attach_argv=attach_argv, cols=cols, rows=rows)
        handler._term_audit('term-ws', user, ticket_rec['user'], result='ok',
                            mode=ticket_rec['mode'], sessionId=session_id)
        reason = _term_ws_pump(conn, master_fd, ws, ws_events, ws_utils, initial_bytes, slot=slot, **ctx)
        return None
    finally:
        if not consumed:
            _term_grants.term_release_ticket(ticket, hold)
        _term_ws_cleanup(handler, user, ticket_rec, session_id, master_fd, proc, slot, reason)

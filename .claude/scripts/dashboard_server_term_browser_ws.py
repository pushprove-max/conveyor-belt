# SPDX-License-Identifier: Apache-2.0
# Part of dashboard_server.py: wsproto relay for GET /ws/term/<id>/browser (conveyor-browser-v1)
# forwarding length-prefixed binary JPEG frames and JSON control frames between the browser viewer
# and the local browser manager without parsing CDP JSON or JPEG bytes in the Board process.
import json
import os
import selectors
import socket
import ssl
import time
import urllib.parse

import dashboard_server_auth as _auth
import dashboard_server_term as _term
import dashboard_server_term_browser as _term_browser
import dashboard_server_term_grants as _term_grants
import dashboard_server_term_host as _term_host
import dashboard_server_term_ws as _term_ws
import dashboard_server_term_ws_attach as _term_ws_attach
import dashboard_server_term_ws_proto as _term_ws_proto

BROWSER_WS_PROTO = 'conveyor-browser-v1'
BROWSER_WS_MAX_INFLIGHT = 2       # at most 2 binary JPEG frames in flight per viewer (latest-frame-wins)
BROWSER_WS_CHUNK_SIZE = 32 * 1024
BROWSER_WS_MAX_OUT = 4 * 1024 * 1024
BROWSER_WS_HANDSHAKE_TIMEOUT = 10.0
BROWSER_WS_CLOSE_TIMEOUT = 2.0
BROWSER_WS_RECHECK_INTERVAL = 5.0
BROWSER_WS_CONNECT_TIMEOUT = 5.0
BROWSER_WS_MAX_CTRL_PEEK = 512


def _browser_ws_parse_path(path):
    """Match /ws/term/<id>/browser and return session_id, or None."""
    prefix = '/ws/term/'
    suffix = '/browser'
    if not (path.startswith(prefix) and path.endswith(suffix)):
        return None
    sid = path[len(prefix):-len(suffix)]
    if not sid or '/' in sid:
        return None
    return sid


def _browser_ws_connect_upstream(wsproto_mod, ws_events, port, timeout=BROWSER_WS_CONNECT_TIMEOUT):
    """Open a TCP loopback WebSocket client connection to the local browser manager viewer endpoint."""
    sock = socket.create_connection(('127.0.0.1', int(port)), timeout=timeout)
    try:
        ws = wsproto_mod.WSConnection(wsproto_mod.ConnectionType.CLIENT)
        req = ws.send(ws_events.Request(
            host=f'127.0.0.1:{int(port)}',
            target='/cb/v1/viewer',
            extra_headers=[(b'X-Conveyor-Browser', b'1')],
        ))
        sock.settimeout(timeout)
        sock.sendall(req)
        accepted = False
        initial_events = []
        deadline = time.monotonic() + timeout
        while not accepted:
            rem = deadline - time.monotonic()
            if rem <= 0:
                raise TimeoutError('browser viewer upstream handshake timed out')
            sock.settimeout(rem)
            chunk = sock.recv(4096)
            if not chunk:
                raise ConnectionError('browser viewer upstream closed during handshake')
            ws.receive_data(chunk)
            for ev in ws.events():
                if isinstance(ev, ws_events.AcceptConnection):
                    accepted = True
                elif isinstance(ev, ws_events.RejectConnection):
                    raise ConnectionError(f'browser viewer upstream rejected handshake ({ev.status_code})')
                elif accepted and isinstance(ev, (ws_events.TextMessage, ws_events.BytesMessage)):
                    initial_events.append(ev)
        sock.setblocking(False)
        try:
            sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        except OSError:
            pass
        return sock, ws, initial_events
    except BaseException:
        try:
            sock.close()
        except OSError:
            pass
        raise


def _browser_peek_ctrl(text):
    """Peek at tiny client control frames only for relay backpressure ack/stream state (never parses CDP JSON)."""
    if len(text) > BROWSER_WS_MAX_CTRL_PEEK:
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


class _BrowserWsPump:
    """Single-thread nonblocking relay between client TLS socket and local browser viewer WebSocket."""

    def __init__(self, client_sock, up_sock, client_ws, up_ws, ws_events, ws_utils, *,
                 cookies, peer_ip, host, server_port, origin, slot=None):
        self.client_sock = client_sock
        self.up_sock = up_sock
        self.client_ws = client_ws
        self.up_ws = up_ws
        self.ws_events = ws_events
        self.ws_utils = ws_utils
        self.cookies = cookies
        self.peer_ip = peer_ip
        self.host = host
        self.server_port = server_port
        self.origin = origin
        self.slot = slot
        self.sel = selectors.DefaultSelector()
        self.wake_fd = -1
        self.client_out = bytearray()
        self.client_inflight = b''
        self.up_out = bytearray()
        self.up_inflight = b''
        self.client_eof = False
        self.up_eof = False
        self.closing = False
        self.close_deadline = None
        self.close_reason = 'closed'
        self.client_read_ww = False
        self.client_write_wr = False
        self.up_open = True
        self.unacked_frames = 0
        self.pending_binary = None
        self.client_text_frags = []
        self.client_bin_frags = []
        self.up_text_frags = []
        self.up_bin_frags = []
        self.next_recheck = time.monotonic() + BROWSER_WS_RECHECK_INTERVAL
        self.client_mask = 0
        self.up_mask = 0

    def _grant_ok(self):
        return _term_grants.term_check_grant(
            self.cookies, peer_ip=self.peer_ip, host=self.host,
            server_port=self.server_port, origin=self.origin, require_origin=True,
        ) is not None

    def _queue_client(self, ev):
        if len(self.client_out) + len(self.client_inflight) >= BROWSER_WS_MAX_OUT:
            return False
        try:
            raw = self.client_ws.send(ev)
        except self.ws_utils.LocalProtocolError:
            return False
        if raw:
            self.client_out.extend(raw)
        return True

    def _queue_up(self, ev):
        if not self.up_open:
            return False
        try:
            raw = self.up_ws.send(ev)
        except self.ws_utils.LocalProtocolError:
            return False
        if raw:
            self.up_out.extend(raw)
        return True

    def _begin_close(self, code, text, reason, *, send_close=True):
        if self.closing:
            return
        self.closing = True
        self.close_reason = reason
        self.close_deadline = time.monotonic() + BROWSER_WS_CLOSE_TIMEOUT
        self.pending_binary = None
        if send_close:
            self._queue_client(self.ws_events.CloseConnection(code=code, reason=text))
        if self.up_open:
            self._queue_up(self.ws_events.CloseConnection(code=1000, reason='viewer closed'))

    def _send_binary_to_client(self, payload):
        if self.closing:
            return
        if self.unacked_frames < BROWSER_WS_MAX_INFLIGHT:
            if self._queue_client(self.ws_events.BytesMessage(data=payload)):
                self.unacked_frames += 1
        else:
            self.pending_binary = payload

    def _on_client_ack(self, count):
        self.unacked_frames = max(0, self.unacked_frames - count)
        if self.pending_binary is not None and self.unacked_frames < BROWSER_WS_MAX_INFLIGHT:
            nxt = self.pending_binary
            self.pending_binary = None
            self._send_binary_to_client(nxt)

    def _handle_client_events(self):
        em = self.ws_events
        for ev in self.client_ws.events():
            if isinstance(ev, em.Ping):
                if not self.closing:
                    self._queue_client(ev.response())
            elif isinstance(ev, em.CloseConnection):
                if not self.closing:
                    self._begin_close(1000, '', 'client-closed', send_close=False)
                    self._queue_client(ev.response())
            elif isinstance(ev, em.TextMessage):
                self.client_text_frags.append(ev.data)
                if ev.message_finished:
                    full = ''.join(self.client_text_frags)
                    self.client_text_frags.clear()
                    if not self._grant_ok():
                        self._begin_close(1008, 'terminal grant invalid', 'grant-revoked')
                        return
                    kind, val = _browser_peek_ctrl(full)
                    if kind == 'ack':
                        self._on_client_ack(val)
                    elif kind == 'stream' and val is False:
                        self.unacked_frames = 0
                        self.pending_binary = None
                    self._queue_up(em.TextMessage(data=full))
            elif isinstance(ev, em.BytesMessage):
                self.client_bin_frags.append(ev.data)
                if ev.message_finished:
                    full = b''.join(self.client_bin_frags)
                    self.client_bin_frags.clear()
                    if not self._grant_ok():
                        self._begin_close(1008, 'terminal grant invalid', 'grant-revoked')
                        return
                    self._on_client_ack(1)
                    self._queue_up(em.BytesMessage(data=full))

    def _handle_up_events(self, events=None):
        em = self.ws_events
        for ev in (self.up_ws.events() if events is None else events):
            if isinstance(ev, em.Ping):
                if self.up_open:
                    self._queue_up(ev.response())
            elif isinstance(ev, em.CloseConnection):
                self.up_open = False
                if not self.closing:
                    self._begin_close(1000, 'browser viewer closed', 'upstream-closed')
            elif isinstance(ev, em.TextMessage):
                self.up_text_frags.append(ev.data)
                if ev.message_finished:
                    full = ''.join(self.up_text_frags)
                    self.up_text_frags.clear()
                    if not self.closing:
                        self._queue_client(em.TextMessage(data=full))
            elif isinstance(ev, em.BytesMessage):
                self.up_bin_frags.append(ev.data)
                if ev.message_finished:
                    full = b''.join(self.up_bin_frags)
                    self.up_bin_frags.clear()
                    self._send_binary_to_client(full)

    def _flush_client(self):
        while self.client_inflight or self.client_out:
            if not self.client_inflight:
                n = min(len(self.client_out), BROWSER_WS_CHUNK_SIZE)
                self.client_inflight = bytes(self.client_out[:n])
                del self.client_out[:n]
            try:
                sent = self.client_sock.send(self.client_inflight)
            except ssl.SSLWantReadError:
                self.client_write_wr = True
                return
            except (ssl.SSLWantWriteError, BlockingIOError):
                self.client_write_wr = False
                return
            except (ssl.SSLError, OSError):
                self.client_eof = True
                return
            self.client_write_wr = False
            if sent <= 0:
                self.client_eof = True
                return
            self.client_inflight = self.client_inflight[sent:]

    def _flush_up(self):
        while self.up_inflight or self.up_out:
            if not self.up_inflight:
                n = min(len(self.up_out), BROWSER_WS_CHUNK_SIZE)
                self.up_inflight = bytes(self.up_out[:n])
                del self.up_out[:n]
            try:
                sent = self.up_sock.send(self.up_inflight)
            except BlockingIOError:
                return
            except OSError:
                self.up_eof = True
                self.up_open = False
                if not self.closing:
                    self._begin_close(1011, 'browser upstream lost', 'upstream-error')
                return
            if sent <= 0:
                self.up_eof = True
                self.up_open = False
                return
            self.up_inflight = self.up_inflight[sent:]

    def _read_client(self):
        try:
            data = self.client_sock.recv(BROWSER_WS_CHUNK_SIZE)
        except ssl.SSLWantWriteError:
            self.client_read_ww = True
            return
        except (ssl.SSLWantReadError, BlockingIOError):
            self.client_read_ww = False
            return
        except (ssl.SSLZeroReturnError, ssl.SSLEOFError, ssl.SSLError, OSError):
            self.client_eof = True
            return
        self.client_read_ww = False
        if not data:
            self.client_eof = True
            return
        try:
            self.client_ws.receive_data(data)
            self._handle_client_events()
        except self.ws_utils.RemoteProtocolError as e:
            if e.event_hint is not None:
                self._queue_client(e.event_hint)
            self._begin_close(1002, 'protocol error', 'ws-protocol-error', send_close=False)
        except self.ws_utils.LocalProtocolError:
            self._begin_close(1011, 'protocol error', 'ws-local-error')

    def _read_up(self):
        try:
            data = self.up_sock.recv(BROWSER_WS_CHUNK_SIZE)
        except BlockingIOError:
            return
        except OSError:
            self.up_eof = True
            self.up_open = False
            if not self.closing:
                self._begin_close(1011, 'browser upstream lost', 'upstream-error')
            return
        if not data:
            self.up_eof = True
            self.up_open = False
            if not self.closing:
                self._begin_close(1000, 'browser viewer closed', 'upstream-eof')
            return
        try:
            self.up_ws.receive_data(data)
            self._handle_up_events()
        except (self.ws_utils.RemoteProtocolError, self.ws_utils.LocalProtocolError):
            self.up_eof = True
            self.up_open = False
            self._begin_close(1011, 'upstream protocol error', 'upstream-protocol-error')

    def _sync_selector(self):
        c_mask = 0
        if not self.client_eof:
            if self.client_read_ww:
                c_mask |= selectors.EVENT_WRITE
            else:
                c_mask |= selectors.EVENT_READ
            if self.client_inflight or self.client_out:
                c_mask |= selectors.EVENT_READ if self.client_write_wr else selectors.EVENT_WRITE
        if c_mask != self.client_mask:
            if self.client_mask:
                self.sel.unregister(self.client_sock)
            if c_mask:
                self.sel.register(self.client_sock, c_mask, data='client')
            self.client_mask = c_mask
        u_mask = 0
        if not self.up_eof and self.up_open:
            u_mask |= selectors.EVENT_READ
            if self.up_inflight or self.up_out:
                u_mask |= selectors.EVENT_WRITE
        if u_mask != self.up_mask:
            if self.up_mask:
                self.sel.unregister(self.up_sock)
            if u_mask:
                self.sel.register(self.up_sock, u_mask, data='up')
            self.up_mask = u_mask

    def run(self, initial_bytes, initial_up_events=()):
        try:
            if self.slot is not None:
                self.wake_fd = self.slot.attach_wake_pipe()
                if self.wake_fd >= 0:
                    self.sel.register(self.wake_fd, selectors.EVENT_READ, data='wake')
            if initial_up_events:
                self._handle_up_events(initial_up_events)
            if initial_bytes:
                try:
                    self.client_ws.receive_data(initial_bytes)
                    self._handle_client_events()
                except (self.ws_utils.RemoteProtocolError, self.ws_utils.LocalProtocolError):
                    self._begin_close(1002, 'protocol error', 'ws-protocol-error')
            while True:
                now = time.monotonic()
                if self.slot is not None and self.slot.shutdown.is_set() and not self.closing:
                    self._begin_close(1012, 'service restart', 'server-restart')
                    dl = self.slot.shutdown_deadline
                    if dl is not None and (self.close_deadline is None or dl < self.close_deadline):
                        self.close_deadline = dl
                if not self.closing and now >= self.next_recheck:
                    self.next_recheck = now + BROWSER_WS_RECHECK_INTERVAL
                    if not self._grant_ok():
                        self._begin_close(1008, 'terminal grant invalid', 'grant-revoked')
                if self.client_eof:
                    break
                if self.closing and not (self.client_inflight or self.client_out) and (self.up_eof or not (self.up_inflight or self.up_out)):
                    break
                if self.closing and self.close_deadline is not None and now >= self.close_deadline:
                    break
                if _term_ws_proto._term_ssl_pending(self.client_sock) > 0:
                    self._read_client()
                    self._flush_client()
                    self._flush_up()
                    continue
                self._sync_selector()
                if not self.client_mask and not self.up_mask:
                    break
                timeout = min(0.5, max(0.05, self.next_recheck - now))
                if self.closing and self.close_deadline is not None:
                    timeout = min(timeout, max(0.0, self.close_deadline - now))
                for key, mask in self.sel.select(timeout):
                    if key.data == 'wake':
                        if self.wake_fd >= 0:
                            try:
                                os.read(self.wake_fd, 64)
                            except (BlockingIOError, OSError):
                                pass
                        if self.slot is not None and self.slot.shutdown.is_set() and not self.closing:
                            self._begin_close(1012, 'service restart', 'server-restart')
                            dl = self.slot.shutdown_deadline
                            if dl is not None and (self.close_deadline is None or dl < self.close_deadline):
                                self.close_deadline = dl
                    elif key.data == 'client':
                        if mask & selectors.EVENT_READ:
                            if self.client_write_wr:
                                self._flush_client()
                            else:
                                self._read_client()
                        if mask & selectors.EVENT_WRITE:
                            if self.client_read_ww:
                                self._read_client()
                            else:
                                self._flush_client()
                    elif key.data == 'up':
                        if mask & selectors.EVENT_READ:
                            self._read_up()
                        if mask & selectors.EVENT_WRITE:
                            self._flush_up()
                self._flush_client()
                self._flush_up()
            return self.close_reason
        finally:
            if self.wake_fd >= 0:
                try:
                    self.sel.unregister(self.wake_fd)
                except (KeyError, ValueError, OSError):
                    pass
                self.wake_fd = -1
            self.sel.close()


def _browser_ws_validate_upgrade(handler, path, user, store):
    session_id = _browser_ws_parse_path(path)
    if session_id is None:
        handler._term_audit('term-browser-ws', user, result='refused', status=404, reason='not-found')
        handler.send_error(404)
        return None
    if _term_host.term_is_remote_session_id(session_id):
        handler._term_audit('term-browser-ws', user, result='refused', status=409, reason='remote-unsupported', sessionId=session_id)
        handler.reply(409, 'Virtual Browser viewer is only available for local sessions right now.', {'Cache-Control': 'no-store'})
        return None
    if not _term.TERM_SESSION_ID.fullmatch(session_id):
        handler._term_audit('term-browser-ws', user, result='refused', status=400, reason='bad-body')
        handler.send_error(400)
        return None
    if not _term_ws_proto._term_ws_upgrade_ok(handler.headers):
        handler._term_audit('term-browser-ws', user, result='refused', status=400, reason='bad-upgrade', sessionId=session_id)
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
        _term_grants.term_require_grant(ctx['cookies'], peer_ip=ctx['peer_ip'], host=ctx['host'],
                                        server_port=ctx['server_port'], origin=ctx['origin'], store=store)
    except _auth.Refused as e:
        handler._term_audit('term-browser-ws', user, '-', result='refused', status=e.code,
                            reason=_term._term_refusal_reason(e), sessionId=session_id)
        handler.reply(e.code, str(e), {'Cache-Control': 'no-store'})
        return None
    ticket = _term_ws_proto._term_ws_subprotocols(handler.headers, proto=BROWSER_WS_PROTO)
    if ticket is None:
        handler._term_audit('term-browser-ws', user, result='refused', status=403, reason='bad-subprotocol', sessionId=session_id)
        handler.reply(403, 'invalid browser WebSocket subprotocol', {'Cache-Control': 'no-store'})
        return None
    reserved = _term_grants.term_reserve_ticket(
        ticket, session_id=session_id, origin=ctx['origin'], peer_ip=ctx['peer_ip'],
        host=ctx['host'], server_port=ctx['server_port'], cookies=ctx['cookies'], store=store,
    )
    if reserved is None:
        handler._term_audit('term-browser-ws', user, result='refused', status=403, reason='bad-ticket', sessionId=session_id)
        handler.reply(403, 'invalid or expired terminal ticket', {'Cache-Control': 'no-store'})
        return None
    ticket_rec, hold = reserved
    return session_id, ticket, ticket_rec, ctx, hold


def term_browser_ws_serve(handler, path, user, store, wsproto_mod):
    """Handle GET /ws/term/<id>/browser after authed(), own_origin(), and lazy term_wsproto() checks."""
    validated = _browser_ws_validate_upgrade(handler, path, user, store)
    if validated is None:
        return None
    session_id, ticket, ticket_rec, ctx, hold = validated
    slot = None
    up_sock = None
    consumed = False
    upgraded = False
    reason = 'error'
    try:
        info = _term_browser.resolve_local_browser(session_id)
        if not info or not info.get('port'):
            handler._term_audit('term-browser-ws', user, ticket_rec['user'], result='refused', status=404,
                                reason='browser-not-reserved', sessionId=session_id)
            return handler.reply(404, 'no virtual browser reservation for this session', {'Cache-Control': 'no-store'})
        client_ws, ws_events, ws_utils, resp = _term_ws_proto._term_ws_accept(
            wsproto_mod, urllib.parse.urlsplit(path).path, handler.headers, proto=BROWSER_WS_PROTO,
        )
        if client_ws is None:
            handler._term_audit('term-browser-ws', user, ticket_rec['user'], result='refused', status=400,
                                reason='bad-upgrade', sessionId=session_id)
            return handler.reply(400, 'invalid WebSocket upgrade request', {'Cache-Control': 'no-store'})
        slot = _term_ws._term_ws_acquire_slot(
            handler, user, ticket_rec['user'], session_id, audit_event='term-browser-ws',
        )
        if slot is None:
            return None
        try:
            up_sock, up_ws, initial_up_events = _browser_ws_connect_upstream(wsproto_mod, ws_events, info['port'])
        except (OSError, TimeoutError, ConnectionError) as exc:
            handler._term_audit('term-browser-ws', user, ticket_rec['user'], result='error', status=502,
                                reason='upstream-connect-failed', sessionId=session_id)
            return handler.reply(502, f'could not connect to virtual browser: {exc}', {'Cache-Control': 'no-store'})
        consumed_rec = _term_grants.term_consume_ticket(
            ticket, session_id=session_id, origin=ctx['origin'], peer_ip=ctx['peer_ip'],
            host=ctx['host'], server_port=ctx['server_port'], cookies=ctx['cookies'], hold=hold,
        )
        if consumed_rec is None:
            handler._term_audit('term-browser-ws', user, result='refused', status=403,
                                reason='bad-ticket', sessionId=session_id)
            return handler.reply(403, 'invalid or expired terminal ticket', {'Cache-Control': 'no-store'})
        ticket_rec = consumed_rec
        consumed = True

        handler.close_connection = True
        conn = handler.connection
        try:
            conn.settimeout(BROWSER_WS_HANDSHAKE_TIMEOUT)
            conn.sendall(resp)
            conn.setblocking(False)
            initial_bytes = _term_ws_proto._term_drain_rfile(handler.rfile)
        except (OSError, ssl.SSLError, TimeoutError):
            handler._term_audit('term-browser-ws', user, ticket_rec['user'], result='error',
                                mode=ticket_rec['mode'], sessionId=session_id, reason='handshake-send-failed')
            return None
        try:
            conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        except OSError:
            pass
        upgraded = True
        handler._term_audit('term-browser-ws', user, ticket_rec['user'], result='ok',
                            mode=ticket_rec['mode'], sessionId=session_id)
        reason = _BrowserWsPump(conn, up_sock, client_ws, up_ws, ws_events, ws_utils, slot=slot, **ctx).run(initial_bytes, initial_up_events)
        return None
    finally:
        if not consumed:
            _term_grants.term_release_ticket(ticket, hold)
        if up_sock is not None:
            try:
                up_sock.close()
            except OSError:
                pass
        if slot is not None:
            slot.close_wake_pipe()
            with _term_ws_attach.TERM_ATTACH_LOCK:
                _term_ws_attach.TERM_ATTACHMENTS.discard(slot)
            slot.released.set()
            if upgraded:
                handler._term_audit('term-browser-ws-close', user, ticket_rec['user'], result='ok',
                                    mode=ticket_rec['mode'], sessionId=session_id, reason=reason)

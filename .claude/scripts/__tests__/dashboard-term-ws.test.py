# SPDX-License-Identifier: Apache-2.0
"""Real loopback TLS WebSocket PTY bridge tests (dashboard_server_term_ws.py):
- Subprotocol ticket auth (echoes only conveyor-term-v1, atomic consumption, replay/bad-origin rejection).
- Bidirectional PTY I/O (16 KiB chunks), resize TIOCSWINSZ ioctl, buffered rfile preservation, TLS pending()
  draining and SSLWantReadError/SSLWantWriteError handling, 256 KiB / 64 KiB backpressure and stall detach,
  MAX_TERM_ATTACHMENTS = 4 cap, userInput-only idle refresh, and attach child reaping leaving tmux alive.
- 5-second exact grant recheck disconnecting on lock, logout, expiry, and MFA/enrollment change.
- Read-only GET /api/terms/<id>/history plain-text capture (2000/10000 lines, alternateOn) behind pp_term.
- Concurrent multi-window attach to one session with independent close."""
import http.client
import json
import os
import selectors
import shutil
import socket
import ssl
import struct
import subprocess
import threading
import time
import unittest
from unittest import mock

import dashboard_handlers as dh
import term_ws_helpers as twh
from dashboard_handlers import AU, PW, ds, pyotp

try:
    import h11  # noqa: F401
    import wsproto
    import wsproto.events as ws_events
    import wsproto.utilities as ws_utils
except ImportError:
    raise SystemExit("FAIL: the Board's virtualenv lacks wsproto or h11: run /conveyor-belt:setup") from None

REAL_TMUX = shutil.which('tmux')
WS_PROTO = 'conveyor-term-v1'
TICKET_PREFIX = 'conveyor-ticket-'
KIB = 1024


def _make_server_ws(sid):
    _, raw_up, _ = _make_open_ws_client('127.0.0.1', f'/ws/term/{sid}', [WS_PROTO, f'{TICKET_PREFIX}tok'])
    srv_ws = wsproto.WSConnection(wsproto.ConnectionType.SERVER)
    srv_ws.receive_data(raw_up)
    list(srv_ws.events())
    srv_ws.send(ws_events.AcceptConnection(subprotocol=WS_PROTO))
    return srv_ws


def _audit_rows():
    return [json.loads(line) for line in dh.lines(AU) if line.strip()]


def _https_json(port, method, path, body=None, *, jar=None, origin=None, host=None):
    conn = http.client.HTTPSConnection('127.0.0.1', port, timeout=10, context=ssl._create_unverified_context())
    try:
        hdrs = {'Host': host or f'127.0.0.1:{port}'}
        if origin is not None:
            hdrs['Origin'] = origin
        if jar:
            hdrs['Cookie'] = jar.header()
        payload = json.dumps(body).encode() if body is not None else None
        if payload is not None:
            hdrs['Content-Type'] = 'application/json'
        conn.request(method, path, body=payload, headers=hdrs)
        resp = conn.getresponse()
        raw = resp.read()
        if jar is not None:
            jar.take(resp.msg)
        return resp.status, resp.msg, raw
    finally:
        conn.close()


def _ws_masked_text_frame(text):
    """Build a valid RFC 6455 masked client text frame (for pipelining right after HTTP upgrade headers)."""
    payload = text.encode('utf-8')
    mask, n = os.urandom(4), len(payload)
    if n < 126:
        hdr = bytes([0x81, 0x80 | n])
    elif n < 65536:
        hdr = bytes([0x81, 0x80 | 126]) + struct.pack('!H', n)
    else:
        hdr = bytes([0x81, 0x80 | 127]) + struct.pack('!Q', n)
    return hdr + mask + bytes(b ^ mask[i & 3] for i, b in enumerate(payload))


def _make_open_ws_client(host, target, subprotocols):
    ws = wsproto.WSConnection(wsproto.ConnectionType.CLIENT)
    req_bytes = ws.send(ws_events.Request(host=host, target=target, subprotocols=subprotocols))
    key = next(ln.split(b':', 1)[1].strip() for ln in req_bytes.split(b'\r\n')
               if ln.lower().startswith(b'sec-websocket-key:'))
    return ws, req_bytes, key


def _synthetic_client_ws(host, target, subproto):
    ws, _, key = _make_open_ws_client(host, target, [subproto])
    resp = (
        b'HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n'
        b'Sec-WebSocket-Accept: ' + ws_utils.generate_accept_token(key)
        + b'\r\nSec-WebSocket-Protocol: ' + subproto.encode('ascii') + b'\r\n\r\n'
    )
    ws.receive_data(resp)
    list(ws.events())
    return ws


class _FakeTlsSock:
    """Wraps a real nonblocking socket to inject SSLWantWriteError, SSLWantReadError, and pending()."""

    def __init__(self, sock, peer_sock, wake_bytes=b''):
        self._sock, self._peer, self._wake = sock, peer_sock, wake_bytes
        self._pend = []
        self.injected_rw = False
        self.injected_wr = False

    def fileno(self):
        return self._sock.fileno()

    def pending(self):
        return sum(len(x) for x in self._pend)

    def push_pending(self, data):
        self._pend.append(data)

    def recv(self, n):
        if not self.injected_rw:
            self.injected_rw = True
            raise ssl.SSLWantWriteError('renegotiate write')
        return self._pend.pop(0) if self._pend else self._sock.recv(n)

    def send(self, data):
        if not self.injected_wr:
            self.injected_wr = True
            if self._wake:
                self._peer.sendall(self._wake)
            raise ssl.SSLWantReadError('renegotiate read')
        return self._sock.send(data)


class _WsTlsClient:
    """Real loopback TLS + wsproto client keeping raw 101 header bytes for exact assertion."""

    def __init__(self, port, path, *, host=None, origin=None, cookie='', subprotocols=None,
                 pipelined_texts=None, timeout=10.0):
        self.host = host or f'127.0.0.1:{port}'
        self.ws = wsproto.WSConnection(wsproto.ConnectionType.CLIENT)
        self.raw_head, self.raw_body, self.raw_headers, self.headers = b'', b'', [], {}
        self.events, self.closed, self.close_event, self.eof = [], False, None, False
        raw = socket.create_connection(('127.0.0.1', port), timeout=timeout)
        self.sock = ssl._create_unverified_context().wrap_socket(raw, server_hostname='127.0.0.1')
        self.sock.settimeout(timeout)
        try:
            self._handshake(path, origin, cookie, subprotocols or [], pipelined_texts or [], timeout)
        except BaseException:
            self.sock.close()
            raise

    def _handshake(self, path, origin, cookie, subprotocols, pipelined, timeout):
        pipelined_frames = [_ws_masked_text_frame(t) for t in pipelined]
        self.status, self.raw_head, self.raw_headers, self.headers, raw_buf, rest = twh.ws_handshake(
            self.sock, self.ws, path, host=self.host, origin=origin, cookie=cookie,
            subprotocols=subprotocols, pipelined=pipelined_frames, timeout=timeout, ws_events=ws_events,
        )
        if self.status == 101:
            self._feed(raw_buf)
        else:
            self._read_error_body(rest)

    def _read_error_body(self, rest):
        self.raw_body = rest
        cl = self.headers.get('content-length')
        want = int(cl) if cl and cl.isdigit() else 0
        while len(self.raw_body) < want:
            chunk = self.sock.recv(min(4096, want - len(self.raw_body)))
            if not chunk:
                break
            self.raw_body += chunk

    def _feed(self, data):
        self.ws.receive_data(data)
        for ev in self.ws.events():
            if isinstance(ev, ws_events.CloseConnection):
                self.closed, self.close_event = True, ev
            self.events.append(ev)

    def send_json(self, obj):
        self.sock.sendall(self.ws.send(ws_events.TextMessage(data=json.dumps(obj))))

    def send_bytes(self, data):
        self.sock.sendall(self.ws.send(ws_events.BytesMessage(data=data)))

    def recv_more(self, timeout=5.0):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            self.sock.settimeout(min(0.25, max(0.05, deadline - time.monotonic())))
            try:
                chunk = self.sock.recv(32768)
            except TimeoutError:
                if self.events:
                    return True
                continue
            except (ssl.SSLZeroReturnError, ssl.SSLEOFError, OSError):
                self.eof = True
                return False
            if not chunk:
                self.eof = True
                return False
            self._feed(chunk)
            return True
        return False

    def pop_event(self, timeout=5.0):
        deadline = time.monotonic() + timeout
        while not self.events:
            left = deadline - time.monotonic()
            if left <= 0 or self.eof:
                return None
            self.recv_more(timeout=left)
        return self.events.pop(0)

    def wait_for_bytes(self, needle, timeout=6.0):
        buf, deadline = bytearray(), time.monotonic() + timeout
        while time.monotonic() < deadline:
            ev = self.pop_event(timeout=max(0.05, deadline - time.monotonic()))
            if ev is None or isinstance(ev, ws_events.CloseConnection):
                break
            if isinstance(ev, ws_events.BytesMessage):
                buf.extend(ev.data)
                if needle in buf:
                    return bytes(buf)
        raise AssertionError(f'did not see {needle!r} in PTY output (got {bytes(buf)!r})')

    def wait_close(self, timeout=5.0):
        deadline = time.monotonic() + timeout
        while not self.closed and not self.eof:
            if time.monotonic() >= deadline:
                raise AssertionError('WebSocket did not close in time')
            self.recv_more(timeout=max(0.05, deadline - time.monotonic()))
        return self.close_event

    def close(self):
        try:
            if self.status == 101 and not self.closed and not self.eof:
                self.closed = True
                try:
                    self.sock.sendall(self.ws.send(ws_events.CloseConnection(code=1000)))
                except (OSError, ws_utils.LocalProtocolError):
                    pass
        finally:
            try:
                self.sock.close()
            except OSError:
                pass


class TerminalWebSocketLoopbackTests(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        if not REAL_TMUX:
            self.skipTest('tmux not installed')
        self.srv, self.srv_thread, self.port, self.origin, self.host = twh.start_tls_server()
        self.repo_dir = os.path.join(dh.M, 'project-repo')
        os.makedirs(self.repo_dir, exist_ok=True)
        host_data = {'host': socket.gethostname().split('.')[0], 'main': self.repo_dir}
        self.sock_dir, self.sock, self.tmux_env, saved = twh.start_isolated_tmux(
            self, prefix='ctw.', real_tmux=REAL_TMUX, host_data=host_data, set_socket_env=False,
        )

        def cleanup():
            twh.stop_tls_server(self.srv, self.srv_thread)
            twh.stop_isolated_tmux(self.sock_dir, self.sock, self.tmux_env, saved, REAL_TMUX)

        self.addCleanup(cleanup)

    def _get(self, path, jar=None):
        return _https_json(self.port, 'GET', path, jar=jar, host=self.host)

    def _post(self, path, body, jar):
        return _https_json(self.port, 'POST', path, body, jar=jar, origin=self.origin, host=self.host)

    def _login_local(self):
        jar = dh.Jar()
        self.assertEqual(self._post('/login', {'user': 'max', 'password': PW, 'trust': False, 'label': 'x'}, jar)[0], 200)
        return jar

    def _unlock_local(self, jar):
        st, _, raw = self._post('/api/terms/unlock', {}, jar)
        self.assertEqual(st, 200, raw.decode('utf-8', 'replace'))

    def _create_session(self, jar):
        st, _, raw = self._post('/api/terms', {'kind': 'shell-local', 'repo': 'project'}, jar)
        self.assertEqual(st, 201, raw.decode('utf-8', 'replace'))
        return json.loads(raw)['id']

    def _issue_ticket(self, jar, sid):
        st, _, raw = self._post('/api/terms/ticket', {'sessionId': sid}, jar)
        self.assertEqual(st, 200, raw.decode('utf-8', 'replace'))
        return json.loads(raw)['ticket']

    def _connect(self, sid, ticket, jar, **kw):
        c = _WsTlsClient(
            self.port, f'/ws/term/{sid}',
            host=kw.pop('host', self.host), origin=kw.pop('origin', self.origin),
            cookie=kw.pop('cookie', jar.header()),
            subprotocols=kw.pop('subprotocols', [WS_PROTO, f'{TICKET_PREFIX}{ticket}']),
            **kw,
        )
        self.addCleanup(c.close)
        return c

    def _tmux_has(self, sid):
        return subprocess.run([REAL_TMUX, '-N', '-S', self.sock, 'has-session', '-t', f'={sid}'],
                              env=self.tmux_env, capture_output=True, check=False).returncode == 0

    def _tmux_cmd(self, sid, fmt):
        r = subprocess.run([REAL_TMUX, '-N', '-S', self.sock, 'display-message', '-p', '-t', f'={sid}:', fmt],
                           env=self.tmux_env, capture_output=True, text=True, check=False)
        return r.stdout.strip() if r.returncode == 0 else ''

    def _setup_local_session(self):
        dh.quiet(ds.cli_terminals, ['local', '--owner', 'max'])
        jar = self._login_local()
        self._unlock_local(jar)
        return jar, self._create_session(jar)

    def test_subprotocol_echo_ticket_atomic_consume_origin_and_replay_refused(self):
        # Bug: echoing the ticket in Sec-WebSocket-Protocol, allowing ticket replay or concurrent double-use,
        # accepting bad Origin/Host/port, or accepting extra/malformed subprotocol tokens.
        jar, sid = self._setup_local_session()
        tok = self._issue_ticket(jar, sid)

        bad_cases = [
            {'origin': 'https://evil.example'},
            {'host': f'evil.example:{self.port}', 'origin': f'https://evil.example:{self.port}'},
            {'subprotocols': [WS_PROTO]},
            {'subprotocols': [WS_PROTO, f'{TICKET_PREFIX}{tok}', 'extra-proto']},
            {'subprotocols': [WS_PROTO, WS_PROTO, f'{TICKET_PREFIX}{tok}']},
        ]
        for kw in bad_cases:
            c = self._connect(sid, tok, jar, **kw)
            self.assertEqual(c.status, 403, f'expected 403 for {kw}, got {c.status}')
            self.assertNotIn(tok.encode(), c.raw_head)

        barrier, results = threading.Barrier(2), []
        threads = [threading.Thread(target=lambda: (barrier.wait(), results.append(self._connect(sid, tok, jar))))
                   for _ in range(2)]
        for t in threads:
            t.start()
        for t in threads:
            t.join(timeout=10)
        self.assertEqual(sorted(c.status for c in results), [101, 403])
        winner = next(c for c in results if c.status == 101)
        self.assertEqual([v for k, v in winner.raw_headers if k.lower() == 'sec-websocket-protocol'], [WS_PROTO])
        self.assertNotIn(tok.encode(), winner.raw_head)
        for row in _audit_rows():
            self.assertNotIn(tok, json.dumps(row))
        winner.close()

        replay = self._connect(sid, tok, jar)
        self.assertEqual(replay.status, 403)
        self.assertNotIn(tok.encode(), replay.raw_head)

    def test_bidi_pty_resize_rfile_userinput_attachments_and_reap_keeps_tmux(self):
        # Bug: broken bidirectional PTY I/O, resize not reaching TIOCSWINSZ, dropped pipelined rfile bytes,
        # 5th attachment hard-failing instead of evicting the stalest, PTY bytes leaking into audit logs,
        # or disconnect killing tmux.
        jar, sid = self._setup_local_session()

        c = self._connect(sid, self._issue_ticket(jar, sid), jar, pipelined_texts=[
            json.dumps({'type': 'resize', 'cols': 111, 'rows': 33}),
            json.dumps({'type': 'ping'}),
        ])
        self.assertEqual(c.status, 101)
        deadline = time.monotonic() + 5.0
        saw_pong = False
        while time.monotonic() < deadline and not saw_pong:
            ev = c.pop_event(timeout=1.0)
            saw_pong = isinstance(ev, ws_events.TextMessage) and json.loads(ev.data) == {'type': 'pong'}
        self.assertTrue(saw_pong, 'pipelined ping frame was lost in rfile')

        c.send_bytes(b'echo BIN""ARY_OK\r')
        c.wait_for_bytes(b'BINARY_OK')
        c.send_json({'type': 'resize', 'cols': 97, 'rows': 29})
        c.send_json({'type': 'ack', 'bytes': 16})
        c.send_json({'type': 'ping'})

        deadline = time.monotonic() + 3.0
        while time.monotonic() < deadline and self._tmux_cmd(sid, '#{pane_width} #{pane_height}') != '97 29':
            time.sleep(0.05)  # wait for tmux client SIGWINCH resize propagation
        self.assertEqual(self._tmux_cmd(sid, '#{pane_width} #{pane_height}'), '97 29')

        c.send_json({'type': 'userInput',
                     'data': 'for _ in $(seq 1 40); do [ "$(stty size)" = "29 97" ] && break; sleep 0.05; done; stty size; echo IN""PUT_DONE\r'})
        self.assertRegex(c.wait_for_bytes(b'INPUT_DONE'), rb'29\s+97')

        extra_sids = [self._create_session(jar) for _ in range(3)]
        extra_tickets = [self._issue_ticket(jar, esid) for esid in extra_sids]
        extras = [self._connect(esid, tok, jar) for esid, tok in zip(extra_sids, extra_tickets)]
        self.assertEqual([ex.status for ex in extras], [101, 101, 101])
        self._wait_attachments(4)
        # Refresh c and wait for its echo so c's last_activity is strictly newer than extras[0].
        c.send_json({'type': 'userInput', 'data': 'echo RE""FRESH_OK\r'})
        c.wait_for_bytes(b'REFRESH_OK')
        fifth_sid = self._create_session(jar)
        fifth_tok = self._issue_ticket(jar, fifth_sid)
        fifth = self._connect(fifth_sid, fifth_tok, jar)
        self.assertEqual(fifth.status, 101)
        self.assertEqual(extras[0].wait_close(timeout=3.0).code, 1000)
        self._wait_attachments(4)
        self.assertTrue(self._tmux_has(extra_sids[0]), 'evicting a WS attachment must leave its tmux session alive')
        evict_rows = [r for r in _audit_rows() if r.get('action') == 'term-ws-evict']
        self.assertTrue(any(r.get('sessionId') == fifth_sid and r.get('evictedSessionId') == extra_sids[0]
                            for r in evict_rows), f'missing term-ws-evict audit row in {evict_rows!r}')
        audit_blob = json.dumps(_audit_rows())
        for secret_val in ('BINARY_OK', 'INPUT_DONE', 'REFRESH_OK', fifth_tok, *extra_tickets):
            self.assertNotIn(secret_val, audit_blob)

        c.close()
        fifth.close()
        for ex in extras[1:]:
            ex.close()
        deadline = time.monotonic() + 5.0
        while time.monotonic() < deadline and self._tmux_cmd(sid, '#{session_attached}') != '0':
            time.sleep(0.05)  # wait for async tmux attach client exit after WS close
        self.assertTrue(self._tmux_has(sid), 'closing WS attachments must leave tmux session alive')
        self.assertEqual(self._tmux_cmd(sid, '#{session_attached}'), '0')

    def test_attachment_cap_rank_prefers_disconnected_stalled_and_skips_bad_handshake(self):
        # Bug: eviction ranking failing to prioritize disconnected/stalled attachments over active ones,
        # or a malformed WebSocket upgrade request evicting a live attachment before handshake validation.
        a_active = ds._TermAttachment('s-active', 'max', 1)
        a_active.created_at = 1.0
        a_active.last_activity = 5.0
        a_stale = ds._TermAttachment('s-stale', 'max', 2)
        a_stale.created_at = 2.0
        a_stale.last_activity = 2.0
        a_stalled = ds._TermAttachment('s-stalled', 'max', 3)
        a_stalled.created_at = 3.0
        a_stalled.last_activity = 10.0
        a_stalled.stall_since = 4.0
        a_disc = ds._TermAttachment('s-disc', 'max', 4)
        a_disc.created_at = 4.0
        a_disc.last_activity = 20.0
        a_disc.disconnected = True
        ordered = [a.session_id for a in sorted([a_active, a_stale, a_stalled, a_disc], key=ds._term_evict_rank)]
        self.assertEqual(ordered, ['s-disc', 's-stalled', 's-stale', 's-active'])

        # Malformed wsproto handshake (400) when at cap must not evict any active attachment.
        jar, sid = self._setup_local_session()
        sids = [sid, *(self._create_session(jar) for _ in range(3))]
        conns = [self._connect(s, self._issue_ticket(jar, s), jar) for s in sids]
        self.assertEqual([c.status for c in conns], [101, 101, 101, 101])
        self._wait_attachments(4)
        fifth_sid = self._create_session(jar)
        with mock.patch.object(ds, '_term_ws_accept', return_value=(None, None, None, None)):
            bad = self._connect(fifth_sid, self._issue_ticket(jar, fifth_sid), jar)
        self.assertEqual(bad.status, 400)
        self.assertEqual([r for r in _audit_rows() if r.get('action') == 'term-ws-evict'], [])
        self._wait_attachments(4)
        for c in conns:
            c.close()
        self._wait_attachments(0)

    def test_backpressure_watermarks_and_stall_detach(self):
        # Bug: flood output growing memory unboundedly, >16 KiB binary frames, resuming above 64 KiB low watermark,
        # failing to detach stalled clients, or stall detach killing the tmux session.
        jar, sid = self._setup_local_session()

        # 1. Real loopback TLS + tmux: chunk size <= 16 KiB and stall detach leaves tmux alive.
        with mock.patch.object(ds, 'TERM_WS_STALL_TIMEOUT', 0.35):
            c = self._connect(sid, self._issue_ticket(jar, sid), jar)
            self.assertEqual(c.status, 101)
            cmd = ("python3 -c 'import sys,time; [ (sys.stdout.write((f\"{i:03d} \"*2500)+\"\\n\"), sys.stdout.flush(), time.sleep(0.03)) for i in range(80) ]'\r")
            c.send_json({'type': 'userInput', 'data': cmd})
            received, deadline = 0, time.monotonic() + 8.0
            while time.monotonic() < deadline and received < 256 * KIB:
                ev = c.pop_event(timeout=0.5)
                if isinstance(ev, ws_events.BytesMessage):
                    self.assertLessEqual(len(ev.data), 16 * KIB)
                    received += len(ev.data)
            self.assertGreaterEqual(received, 256 * KIB)
            self.assertEqual(c.wait_close(timeout=3.0).code, 1013)
            self.assertTrue(self._tmux_has(sid), 'stall detach must leave tmux session alive')

        # 2. Hysteresis check on _TermWsPump: stay paused after partial ack (> 64 KiB), resume at <= 64 KiB.
        s_srv, s_cli = socket.socketpair()
        s_srv.setblocking(False)
        r_fd, w_fd = os.pipe()
        os.set_blocking(r_fd, False)
        os.set_blocking(w_fd, False)
        self.addCleanup(lambda: (s_srv.close(), s_cli.close(), os.close(r_fd), os.close(w_fd)))
        srv_ws = _make_server_ws(sid)
        pump = ds._TermWsPump(s_srv, r_fd, srv_ws, ws_events, ws_utils,
                              cookies=jar.header(), peer_ip='127.0.0.1',
                              host=self.host, server_port=self.port, origin=self.origin)
        try:
            while pump.unacked_bytes < 256 * KIB:
                try:
                    os.write(w_fd, b'X' * (8 * KIB))
                except BlockingIOError:
                    pass
                pump._read_pty()
            pump.ws_out.clear()  # simulate TCP send completing while client has not ACKed yet
            self.assertTrue(pump.pty_paused)
            self.assertGreaterEqual(pump.unacked_bytes, 256 * KIB)
            pump._handle_control(json.dumps({'type': 'ack', 'bytes': pump.unacked_bytes - 128 * KIB}))
            self.assertTrue(pump.pty_paused, 'must remain paused while unacked > 64 KiB')
            pump._handle_control(json.dumps({'type': 'ack', 'bytes': 64 * KIB}))
            self.assertFalse(pump.pty_paused, 'must resume once unacked <= 64 KiB')
        finally:
            pump.sel.close()

    def test_tls_pending_drain_and_want_rw_retries(self):
        # Bug: hanging in selector.select() when OpenSSL holds pending() bytes, or failing on SSLWantWriteError
        # during recv and SSLWantReadError during send.
        jar, sid = self._setup_local_session()

        s_srv, s_cli = socket.socketpair()
        s_srv.setblocking(False)
        master_fd, slave_fd = os.openpty()
        os.set_blocking(master_fd, False)
        self.addCleanup(lambda: (s_srv.close(), s_cli.close(), os.close(master_fd), os.close(slave_fd)))

        cli_ws = _synthetic_client_ws('127.0.0.1', f'/ws/term/{sid}', WS_PROTO)
        srv_ws = _make_server_ws(sid)
        # Build benign wake frame BEFORE CloseConnection (wsproto refuses frames after Close).
        fake_sock = _FakeTlsSock(s_srv, s_cli, wake_bytes=cli_ws.send(ws_events.Pong(payload=b'wake')))
        fake_sock.push_pending(cli_ws.send(ws_events.TextMessage(data='{"type":"ping"}')))
        fake_sock.push_pending(cli_ws.send(ws_events.BytesMessage(data=b'FROM_PENDING\n')))
        fake_sock.push_pending(cli_ws.send(ws_events.CloseConnection(code=1000)))

        reason = ds._term_ws_pump(
            fake_sock, master_fd, srv_ws, ws_events, ws_utils, b'',
            cookies=jar.header(), peer_ip='127.0.0.1',
            host=self.host, server_port=self.port, origin=self.origin,
        )
        self.assertEqual(reason, 'client-closed')
        self.assertTrue(fake_sock.injected_rw and fake_sock.injected_wr)

        sel = selectors.DefaultSelector()
        try:
            sel.register(slave_fd, selectors.EVENT_READ)
            self.assertTrue(sel.select(timeout=1.0), 'FROM_PENDING never reached slave_fd')
            self.assertIn(b'FROM_PENDING', os.read(slave_fd, 64))
        finally:
            sel.close()
        s_cli.settimeout(1.0)
        cli_ws.receive_data(s_cli.recv(4096))
        self.assertTrue(any(isinstance(e, ws_events.TextMessage) and '"pong"' in e.data for e in cli_ws.events()))

    def test_recheck_disconnects_on_logout_enrollment_change_admin_mfa_lock_and_mfa_change(self):
        # Bug: 5-second auth recheck leaving live WebSockets open after logout, policy off, admin-mfa lock,
        # or MFA change.
        with mock.patch.object(ds, 'TERM_WS_RECHECK_INTERVAL', 0.12):
            jar, sid = self._setup_local_session()

            c = self._connect(sid, self._issue_ticket(jar, sid), jar)
            self.assertEqual(c.status, 101)
            self.assertEqual(self._post('/logout', {}, jar)[0], 200)
            self.assertEqual(c.wait_close(timeout=2.0).code, 1008)

            jar = self._login_local()
            c = self._connect(sid, self._issue_ticket(jar, sid), jar)
            self.assertEqual(c.status, 101)
            dh.quiet(ds.cli_terminals, ['off'])
            self.assertEqual(c.wait_close(timeout=2.0).code, 1008)

            secret = pyotp.random_base32()
            enc = ds.mfa_key(create=True).encrypt(secret.encode()).decode()
            ds.change_store(lambda st: st['users']['max'].update(mfa=True, totp=enc))
            dh.quiet(ds.cli_terminals, ['admin-mfa', '--owner', 'max', '--origin', self.origin])
            jar2 = dh.Jar()
            self.assertEqual(self._post('/login', {'user': 'max', 'password': PW, 'trust': False, 'label': 'x'}, jar2)[0], 202)
            totp = pyotp.TOTP(secret)
            t_now = time.time()
            self.assertEqual(self._post('/login', {'code': totp.at(t_now - 30)}, jar2)[0], 200)
            st, _, raw = self._post('/api/terms/unlock', {'code': totp.at(t_now)}, jar2)
            self.assertEqual(st, 200, raw.decode('utf-8', 'replace'))
            c = self._connect(sid, self._issue_ticket(jar2, sid), jar2)
            self.assertEqual(c.status, 101)
            self.assertEqual(self._post('/api/terms/lock', {}, jar2)[0], 200)
            self.assertEqual(c.wait_close(timeout=2.0).code, 1008)

            st, _, raw = self._post('/api/terms/unlock', {'code': totp.at(t_now + 30)}, jar2)
            self.assertEqual(st, 200, raw.decode('utf-8', 'replace'))
            c = self._connect(sid, self._issue_ticket(jar2, sid), jar2)
            self.assertEqual(c.status, 101)
            new_enc = ds.mfa_key().encrypt(pyotp.random_base32().encode()).decode()
            ds.change_store(lambda st: st['users']['max'].update(totp=new_enc))
            self.assertEqual(c.wait_close(timeout=2.0).code, 1008)
            self.assertTrue(self._tmux_has(sid), 'recheck disconnect must leave tmux session alive')

    def test_handshake_send_failure_writes_audit_row(self):
        # Bug: failing to send HTTP 101 after consuming the ticket left no audit row for the consumed ticket.
        jar, sid = self._setup_local_session()
        tok = self._issue_ticket(jar, sid)
        real_sendall = ssl.SSLSocket.sendall

        def fail_101(sock, data, flags=0):
            if bytes(data).startswith(b'HTTP/1.1 101 '):
                raise ConnectionResetError('peer reset before 101')
            return real_sendall(sock, data, flags)

        with mock.patch.object(ssl.SSLSocket, 'sendall', fail_101), self.assertRaises(AssertionError):
            self._connect(sid, tok, jar)

        rows = [r for r in _audit_rows() if r.get('action') == 'term-ws' and r.get('reason') == 'handshake-send-failed']
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]['result'], 'error')
        self.assertEqual(rows[0]['sessionId'], sid)
        with ds.TERM_ATTACH_LOCK:
            self.assertEqual(len(ds.TERM_ATTACHMENTS), 0)
        self.assertEqual(self._connect(sid, tok, jar).status, 403)

    def _wait_tmux(self, sid, fmt, pred, timeout=3.0, why='tmux state update'):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            val = self._tmux_cmd(sid, fmt)
            if pred(val):
                return val
            time.sleep(0.05)  # wait for tmux pane/client state update
        self.fail(f'timed out waiting for {why} on {sid} (last={self._tmux_cmd(sid, fmt)!r})')

    def _assert_history_audit_clean(self):
        hist_rows = [r for r in _audit_rows() if r.get('action') == 'term-history']
        self.assertTrue(any(r.get('result') == 'ok' and r.get('alternateOn') is True for r in hist_rows))
        for r in hist_rows:
            blob = json.dumps(r)
            self.assertNotIn('HL_0001', blob)
            self.assertNotIn('HL_2099', blob)

    def test_history_requires_auth_plain_text_limits_and_alternate_on(self):
        # Bug: history endpoint exposed without auth, accepting bad line counts, leaking ANSI escapes, truncating
        # 10000-line reads to 2000, misreporting alternateOn, or injecting history into live WS.
        jar, sid = self._setup_local_session()
        st, hdrs, _ = self._get(f'/api/terms/{sid}/history?lines=2000', jar=None)
        self.assertEqual((st, hdrs.get('Cache-Control')), (401, 'no-store'))

        for bad in (f'/api/terms/{sid}/history?lines=500', f'/api/terms/{sid}/history?lines=',
                    f'/api/terms/{sid}/history?lines=2000&lines=10000', f'/api/terms/{sid}/history?lines=2000&extra=1',
                    f'/api/terms/{sid}/history?extra=1', '/api/terms/-flag/history?lines=2000'):
            self.assertEqual(self._get(bad, jar=jar)[0], 400, f'expected 400 for {bad}')
        self.assertEqual((self._get('/api/terms/a/b/history', jar=jar)[0],
                          self._get('/api/terms/ct-missing/history?lines=2000', jar=jar)[0]), (404, 404))

        st, hdrs, raw = self._get(f'/api/terms/{sid}/history?lines=2000', jar=jar)
        self.assertEqual((st, hdrs.get('Cache-Control'), json.loads(raw)),
                         (200, 'no-store', {'lines': [], 'historySize': 0, 'alternateOn': False}))

        gen = "python3 -c 'import sys; sys.stdout.write(\"\".join(f\"\\x1b[31mHL_{i:04d}\\x1b[0m\\n\" for i in range(2150))); sys.stdout.flush()'"
        subprocess.run([REAL_TMUX, '-N', '-S', self.sock, 'send-keys', '-t', f'={sid}:', gen, 'Enter'],
                       env=self.tmux_env, check=True)
        self._wait_tmux(sid, '#{history_size}', lambda v: v.isdigit() and int(v) >= 2100, timeout=5.0,
                        why='2150 scrollback lines')

        d2k = json.loads(self._get(f'/api/terms/{sid}/history?lines=2000', jar=jar)[2])
        d10k = json.loads(self._get(f'/api/terms/{sid}/history?lines=10000', jar=jar)[2])
        ddef = json.loads(self._get(f'/api/terms/{sid}/history', jar=jar)[2])

        self.assertEqual((len(d2k['lines']), len(ddef['lines']), d2k['alternateOn']), (2000, 2000, False))
        self.assertTrue('HL_2099' in d2k['lines'] and 'HL_0001' not in d2k['lines'])
        self.assertEqual((len(d10k['lines']), d10k['alternateOn']), (d10k['historySize'], False))
        self.assertTrue(len(d10k['lines']) > 2000 and 'HL_0001' in d10k['lines'] and 'HL_2099' in d10k['lines'])
        self.assertFalse(any('\x1b[' in ln for ln in d2k['lines'] + d10k['lines']))

        subprocess.run([REAL_TMUX, '-N', '-S', self.sock, 'send-keys', '-t', f'={sid}:',
                        "printf '\\033[?1049hALT_VIEW'", 'Enter'], env=self.tmux_env, check=True)
        self._wait_tmux(sid, '#{alternate_on}', lambda v: v == '1', why='alternate screen')
        d_alt = json.loads(self._get(f'/api/terms/{sid}/history?lines=2000', jar=jar)[2])
        self.assertTrue(d_alt['alternateOn'] and d_alt['historySize'] >= 2100)

        c = self._connect(sid, self._issue_ticket(jar, sid), jar)
        self.assertEqual(c.status, 101)
        c.send_json({'type': 'userInput', 'data': 'echo LI""VE_ONLY\r'})
        self.assertNotIn(b'HL_0001', c.wait_for_bytes(b'LIVE_ONLY'))
        c.close()

        self._assert_history_audit_clean()
        dh.quiet(ds.cli_terminals, ['off'])
        self.assertEqual(self._get(f'/api/terms/{sid}/history?lines=2000', jar=jar)[0], 403)

    def _wait_attachments(self, want, timeout=3.0):
        deadline = time.monotonic() + timeout
        while True:
            with ds.TERM_ATTACH_LOCK:
                count = len(ds.TERM_ATTACHMENTS)
            if count == want:
                return
            if time.monotonic() >= deadline:
                self.fail(f'timed out waiting for TERM_ATTACHMENTS == {want} (last={count})')
            time.sleep(0.02)  # wait for server handler thread to release slot after reaping attach child

    def test_multi_attach_concurrent_io_and_independent_close(self):
        # Bug: single-writer lockout refusing a second tab on the same session, accepting removed takeover fields,
        # or closing one WebSocket tearing down another attached window or the tmux session.
        jar, sid = self._setup_local_session()
        for bad in ({'sessionId': sid, 'takeover': True}, {'sessionId': sid, 'takeover': False},
                    {'sessionId': sid, 'extra': 1}):
            self.assertEqual(self._post('/api/terms/ticket', bad, jar)[0], 400)

        t1, t2 = self._issue_ticket(jar, sid), self._issue_ticket(jar, sid)
        c1 = self._connect(sid, t1, jar)
        c2 = self._connect(sid, t2, jar)
        self.assertEqual((c1.status, c2.status), (101, 101))
        self._wait_tmux(sid, '#{session_attached}', lambda v: v == '2', why='two tmux clients attached')
        with ds.TERM_ATTACH_LOCK:
            self.assertEqual(len(ds.TERM_ATTACHMENTS), 2)

        c1.send_json({'type': 'userInput', 'data': 'echo WIN""_ONE\r'})
        c1.wait_for_bytes(b'WIN_ONE')
        c2.wait_for_bytes(b'WIN_ONE')

        c2.send_json({'type': 'userInput', 'data': 'echo WIN""_TWO\r'})
        c1.wait_for_bytes(b'WIN_TWO')
        c2.wait_for_bytes(b'WIN_TWO')

        # Closing window 1 must leave window 2 attached, live, and writable.
        c1.close()
        self._wait_tmux(sid, '#{session_attached}', lambda v: v == '1', why='first client detached')
        self._wait_attachments(1)
        self.assertTrue(self._tmux_has(sid), 'closing one WS attachment must leave tmux session alive')

        c2.send_json({'type': 'userInput', 'data': 'echo TWO""_SURVIVED\r'})
        c2.wait_for_bytes(b'TWO_SURVIVED')
        c2.send_json({'type': 'resize', 'cols': 88, 'rows': 24})
        self._wait_tmux(sid, '#{pane_width} #{pane_height}', lambda v: v == '88 24', why='resize to 88x24')

        c2.close()
        self._wait_tmux(sid, '#{session_attached}', lambda v: v == '0', why='second client detached')
        self._wait_attachments(0)
        self.assertTrue(self._tmux_has(sid), 'closing all WS attachments must leave tmux session alive')
        rows = _audit_rows()
        for tok in (t1, t2):
            for r in rows:
                self.assertNotIn(tok, json.dumps(r))

    def test_live_pane_dead_drains_output_emits_exited_and_closes(self):
        # Bug: under remain-on-exit on, a pane exiting while attached over WebSocket left the WS open showing
        # green Connected instead of draining output, emitting {"type":"exited","exitStatus":7}, and closing.
        with mock.patch.object(ds, 'TERM_WS_DEAD_INITIAL_DELAY', 0.15), \
                mock.patch.object(ds, 'TERM_WS_RECHECK_INTERVAL', 0.2):
            jar, sid = self._setup_local_session()
            subprocess.run([REAL_TMUX, '-N', '-S', self.sock, 'set-option', '-t', f'={sid}:', 'remain-on-exit', 'on'],
                           env=self.tmux_env, check=True)
            c = self._connect(sid, self._issue_ticket(jar, sid), jar)
            self.assertEqual(c.status, 101)
            c.send_json({'type': 'userInput', 'data': 'echo BY""E_NOW; exit 7\r'})

            pty_buf = bytearray()
            exited_msgs = []
            close_ev = None
            deadline = time.monotonic() + 5.0
            while time.monotonic() < deadline and close_ev is None:
                ev = c.pop_event(timeout=max(0.05, deadline - time.monotonic()))
                if ev is None:
                    continue
                if isinstance(ev, ws_events.BytesMessage):
                    pty_buf.extend(ev.data)
                elif isinstance(ev, ws_events.TextMessage):
                    exited_msgs.append(json.loads(ev.data))
                elif isinstance(ev, ws_events.CloseConnection):
                    close_ev = ev

            self.assertIn(b'BYE_NOW', pty_buf)
            self.assertEqual(exited_msgs, [{'type': 'exited', 'exitStatus': 7}])
            self.assertIsNotNone(close_ev, 'WebSocket did not close after pane exited')
            self.assertEqual(close_ev.code, 1000)
            self.assertTrue(self._tmux_has(sid), 'pane-dead close must leave retained tmux session alive')

    def _run_dead_probe_once(self, pump, now, status):
        with mock.patch.object(ds, 'term_pane_dead_status', return_value=status):
            pump._check_pane_dead(now)
            self.assertIsNotNone(pump._dead_probe_thread)
            pump._dead_probe_thread.join(timeout=5)
            self.assertFalse(pump._dead_probe_thread.is_alive())
            pump._check_pane_dead(time.monotonic())

    def test_pane_dead_probe_degrades_gracefully_for_remote_and_failures(self):
        # Bug: failing remote SSH or local pane_dead probes disconnected live WebSockets instead of degrading
        # gracefully, or _term_parse_pane_dead accepted malformed output / stripped empty status tabs.
        self.assertEqual(ds._term_parse_pane_dead('0\t\n'), (False, None))
        self.assertEqual(ds._term_parse_pane_dead('1\t0\n'), (True, 0))
        self.assertEqual(ds._term_parse_pane_dead('1\t137\n'), (True, 137))
        self.assertEqual(ds._term_parse_pane_dead('1\t\n'), (True, None))
        self.assertEqual(ds._term_parse_pane_dead('1\tabc\n'), (True, None))
        for bad in ('', '2\t0\n', '1\n', '1\t0\nextra\n', '1\t0\textra\n'):
            self.assertIsNone(ds._term_parse_pane_dead(bad), f'expected None for {bad!r}')

        remote_sid = 'host-ct-0123456789ab'
        refused = ds._term_refuse('ssh down', 502, 'ssh-failed')
        with mock.patch.object(ds, '_term_require_remote_host', return_value=('buildbox', 'u@buildbox', 'e', {})), \
                mock.patch.object(ds, '_term_run_isolated_ssh', side_effect=refused):
            self.assertIsNone(ds.term_host_pane_dead_status(remote_sid))
        ds._TERM_HOST_PROBE_BACKOFF.clear()
        with mock.patch.object(ds, '_term_require_remote_host', return_value=('buildbox', 'u@buildbox', 'e', {})), \
                mock.patch.object(ds, '_term_run_isolated_ssh',
                                  return_value=subprocess.CompletedProcess([], 255, '', 'ssh error')):
            self.assertIsNone(ds.term_host_pane_dead_status(remote_sid))
        ds._TERM_HOST_PROBE_BACKOFF.clear()
        with mock.patch.object(ds, '_term_require_remote_host', return_value=('buildbox', 'u@buildbox', 'e', {})), \
                mock.patch.object(ds, '_term_run_isolated_ssh',
                                  return_value=subprocess.CompletedProcess([], 0, '/tmp/sock\n1\t3\n', '')):
            self.assertEqual(ds.term_host_pane_dead_status(remote_sid), (True, 3))

        s_srv, s_cli = socket.socketpair()
        s_srv.setblocking(False)
        r_fd, w_fd = os.pipe()
        os.set_blocking(r_fd, False)
        os.set_blocking(w_fd, False)
        self.addCleanup(lambda: (s_srv.close(), s_cli.close(), os.close(r_fd), os.close(w_fd)))
        cli_ws = _synthetic_client_ws('127.0.0.1', f'/ws/term/{remote_sid}', WS_PROTO)
        srv_ws = _make_server_ws(remote_sid)
        pump = ds._TermWsPump(s_srv, r_fd, srv_ws, ws_events, ws_utils,
                              cookies='', peer_ip='127.0.0.1',
                              host=self.host, server_port=self.port, origin=self.origin,
                              session_id=remote_sid)
        try:
            now = pump.next_dead_check
            self._run_dead_probe_once(pump, now, None)
            self.assertFalse(pump.closing)
            self.assertEqual(bytes(pump.ws_out), b'')
            self.assertGreater(pump.next_dead_check, now)

            os.write(w_fd, b'TAIL_OUT')
            now2 = pump.next_dead_check
            self._run_dead_probe_once(pump, now2, (True, 0))
            self.assertTrue(pump.closing)
            self.assertEqual(pump.close_reason, 'pane-dead')
            cli_ws.receive_data(bytes(pump.ws_out))
            evs = list(cli_ws.events())
            self.assertEqual(len(evs), 3)
            self.assertEqual((type(evs[0]), evs[0].data), (ws_events.BytesMessage, b'TAIL_OUT'))
            self.assertEqual((type(evs[1]), json.loads(evs[1].data)), (ws_events.TextMessage, {'type': 'exited', 'exitStatus': 0}))
            self.assertEqual((type(evs[2]), evs[2].code), (ws_events.CloseConnection, 1000))
        finally:
            pump.sel.close()


class TermWsPumpUnitTests(unittest.TestCase):
    def _new_pump(self, sid, sock=None):
        s_srv, s_cli = socket.socketpair()
        s_srv.setblocking(False)
        r_fd, w_fd = os.pipe()
        os.set_blocking(r_fd, False)
        os.set_blocking(w_fd, False)
        self.addCleanup(lambda: (s_srv.close(), s_cli.close(), os.close(r_fd), os.close(w_fd)))
        cli_ws = _synthetic_client_ws('127.0.0.1', f'/ws/term/{sid}', WS_PROTO)
        srv_ws = _make_server_ws(sid)
        slot = ds._TermAttachment(sid, 'max', 1)
        pump = ds._TermWsPump(sock if sock is not None else s_srv, r_fd, srv_ws, ws_events, ws_utils,
                              cookies='', peer_ip='127.0.0.1',
                              host='127.0.0.1', server_port=8443, origin='https://127.0.0.1:8443',
                              slot=slot, session_id=sid)
        self.addCleanup(pump.sel.close)
        return pump, slot, cli_ws, s_srv

    def test_backpressure_stall_since_resets_on_progress_and_detaches_when_stalled(self):
        # Bug: stall_since was never reset on ACK lowering unacked_bytes or sock.send succeeding while paused,
        # detaching slow-but-draining clients at 30s; no-op ACKs when unacked_bytes == 0 must not extend the timer.
        sid = 'ct-0123456789ab'
        clock = [0.0]
        sent_once = [False]

        class _SlowSendSock:
            def send(self, buf):
                if sent_once[0]:
                    raise BlockingIOError()
                sent_once[0] = True
                return min(len(buf), 16 * KIB)

        with mock.patch.object(ds.time, 'monotonic', side_effect=lambda: clock[0]):
            pump, slot, cli_ws, _ = self._new_pump(sid, sock=_SlowSendSock())
            pump.next_dead_check = None
            pump.next_recheck = 999.0
            pump.unacked_bytes = 256 * KIB
            pump._update_backpressure()
            self.assertTrue(pump.pty_paused)
            self.assertEqual((pump.stall_since, slot.stall_since), (0.0, 0.0))

            # Partial ACK lowering unacked_bytes (still > 64 KiB) keeps paused and resets stall_since.
            clock[0] = 20.0
            pump._handle_control(json.dumps({'type': 'ack', 'bytes': 64 * KIB}))
            self.assertTrue(pump.pty_paused)
            self.assertEqual(pump.unacked_bytes, 192 * KIB)
            self.assertEqual((pump.stall_since, slot.stall_since), (20.0, 20.0))

            # Past 30s from initial pause: must still be open because ACK made forward progress at 20s.
            clock[0] = 35.0
            pump._check_timers(35.0)
            self.assertFalse(pump.closing)

            # Successful partial sock.send while paused above low water resets stall_since again.
            pump.ws_out.extend(b'A' * (32 * KIB))
            clock[0] = 45.0
            pump._flush_ws()
            self.assertEqual(len(pump.ws_inflight), 16 * KIB)
            self.assertTrue(pump.pty_paused)
            self.assertEqual((pump.stall_since, slot.stall_since), (45.0, 45.0))
            pump.ws_out.clear()
            pump.ws_inflight = b''

            clock[0] = 60.0
            pump._check_timers(60.0)
            self.assertFalse(pump.closing)

            # No progress for 30s after last send: must detach with 1013 / backpressure-stall.
            clock[0] = 75.0
            pump._check_timers(75.0)
            self.assertTrue(pump.closing)
            self.assertEqual(pump.close_reason, 'backpressure-stall')
            cli_ws.receive_data(bytes(pump.ws_out))
            evs = list(cli_ws.events())
            self.assertEqual(len(evs), 1)
            self.assertEqual((type(evs[0]), evs[0].code), (ws_events.CloseConnection, 1013))

    def test_zero_progress_ack_does_not_reset_stall_since(self):
        # Bug: an ACK frame arriving while unacked_bytes == 0 (paused by queued >= max_ws_out) could reset
        # stall_since without actually draining bytes, keeping a wedged client attached indefinitely.
        sid = 'ct-0123456789ab'
        clock = [100.0]
        with mock.patch.object(ds.time, 'monotonic', side_effect=lambda: clock[0]):
            pump, slot, _, _ = self._new_pump(sid)
            pump.next_dead_check = None
            pump.next_recheck = 999.0
            pump.ws_out.extend(b'Z' * pump.max_ws_out)
            pump._update_backpressure()
            self.assertTrue(pump.pty_paused)
            self.assertEqual((pump.stall_since, slot.stall_since), (100.0, 100.0))
            clock[0] = 120.0
            pump._handle_control(json.dumps({'type': 'ack', 'bytes': 1024}))
            self.assertEqual((pump.stall_since, slot.stall_since), (100.0, 100.0))
            clock[0] = 130.0
            pump._check_timers(130.0)
            self.assertTrue(pump.closing)
            self.assertEqual(pump.close_reason, 'backpressure-stall')

    def test_local_pane_dead_probe_runs_off_pump_thread(self):
        # Bug: local _check_pane_dead ran synchronously on the PTY pump thread, blocking I/O and pushing
        # eviction teardown past TERM_WS_EVICT_WAIT (5s).
        sid = 'ct-0123456789ab'
        pump, _, cli_ws, _ = self._new_pump(sid)
        started = threading.Event()
        release = threading.Event()
        calls = 0

        def slow_probe(target):
            nonlocal calls
            calls += 1
            self.assertEqual(target, sid)
            started.set()
            release.wait(timeout=5)
            return (True, 5)

        self.addCleanup(release.set)
        with mock.patch.object(pump, '_grant_ok', return_value=True), \
                mock.patch.object(ds, 'term_pane_dead_status', side_effect=slow_probe):
            # Must return before release is set (non-blocking) and must not start a second concurrent probe.
            pump._check_timers(pump.next_dead_check)
            self.assertTrue(started.wait(timeout=5), 'background local probe did not start')
            self.assertFalse(pump.closing)
            pump._check_timers(pump.next_dead_check)
            self.assertEqual(calls, 1)

            release.set()
            self.assertIsNotNone(pump._dead_probe_thread)
            pump._dead_probe_thread.join(timeout=5)
            self.assertFalse(pump._dead_probe_thread.is_alive())
            pump._check_timers(time.monotonic())

        self.assertTrue(pump.closing)
        self.assertEqual(pump.close_reason, 'pane-dead')
        cli_ws.receive_data(bytes(pump.ws_out))
        evs = list(cli_ws.events())
        self.assertEqual(len(evs), 2)
        self.assertEqual((type(evs[0]), json.loads(evs[0].data)), (ws_events.TextMessage, {'type': 'exited', 'exitStatus': 5}))
        self.assertEqual((type(evs[1]), evs[1].code), (ws_events.CloseConnection, 1000))


if __name__ == '__main__':
    unittest.main()

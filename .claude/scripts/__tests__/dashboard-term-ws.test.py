# SPDX-License-Identifier: Apache-2.0
"""Real loopback TLS WebSocket PTY bridge tests (dashboard_server_term_ws.py):
- Subprotocol ticket auth (echoes only conveyor-term-v1, atomic consumption, replay/bad-origin rejection).
- Bidirectional PTY I/O (16 KiB chunks), resize TIOCSWINSZ ioctl, buffered rfile preservation, TLS pending()
  draining and SSLWantReadError/SSLWantWriteError handling, 256 KiB / 64 KiB backpressure and stall detach,
  MAX_TERM_ATTACHMENTS = 4 cap, userInput-only idle refresh, and attach child reaping leaving tmux alive.
- 5-second exact grant recheck disconnecting on lock, logout, expiry, and MFA/enrollment change.
- Read-only GET /api/terms/<id>/history plain-text capture (2000/10000 lines, alternateOn) behind pp_term.
- Single-writer ownership per session (409 already_attached) and explicit takeover handoff (taken_over)."""
import functools
import http.client
import json
import os
import selectors
import shutil
import socket
import ssl
import struct
import subprocess
import tempfile
import threading
import time
import unittest
from unittest import mock

import dashboard_handlers as dh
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
        extra = ([] if origin is None else [(b'Origin', origin.encode('latin-1'))])
        extra += ([] if not cookie else [(b'Cookie', cookie.encode('latin-1'))])
        req = self.ws.send(ws_events.Request(host=self.host, target=path, subprotocols=subprotocols, extra_headers=extra))
        self.sock.sendall(req + b''.join(_ws_masked_text_frame(t) for t in pipelined))
        buf = self._read_http_head(timeout)
        sep = buf.find(b'\r\n\r\n')
        if sep < 0:
            raise AssertionError(f'incomplete HTTP response: {bytes(buf)!r}')
        self.raw_head = bytes(buf[:sep])
        lines = self.raw_head.decode('latin-1').split('\r\n')
        self.status = int(lines[0].split(' ', 2)[1])
        for line in lines[1:]:
            k, _, v = line.partition(':')
            self.raw_headers.append((k, v.strip()))
            self.headers[k.lower()] = v.strip()
        if self.status == 101:
            self._feed(bytes(buf))
        else:
            self._read_error_body(bytes(buf[sep + 4:]))

    def _read_http_head(self, timeout):
        buf, deadline = bytearray(), time.monotonic() + timeout
        while b'\r\n\r\n' not in buf:
            self.sock.settimeout(max(0.05, deadline - time.monotonic()))
            chunk = self.sock.recv(8192)
            if not chunk:
                break
            buf.extend(chunk)
        return buf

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
        dh.quiet(ds.cli_make_cert, False)
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.minimum_version = ssl.TLSVersion.TLSv1_2
        ctx.load_cert_chain(ds.CERT, ds.KEY)
        self.srv = ds.Server(('127.0.0.1', 0), functools.partial(ds.Handler, directory=dh.OUT))
        self.port = self.srv.server_address[1]
        self.origin, self.host = f'https://127.0.0.1:{self.port}', f'127.0.0.1:{self.port}'
        self.srv.socket = ctx.wrap_socket(self.srv.socket, server_side=True, do_handshake_on_connect=False)
        self.srv_thread = threading.Thread(target=self.srv.serve_forever, daemon=True)
        self.srv_thread.start()

        # Short isolated 0700 socket dir (< 85 bytes for Unix sun_path limits on macOS and Linux).
        self.sock_dir = tempfile.mkdtemp(prefix='ctw.')
        os.chmod(self.sock_dir, 0o700)
        self.sock = os.path.join(self.sock_dir, 'tmux.sock')
        cfg = os.path.join(self.sock_dir, 'term.conf')
        dh.write(cfg, 'set-option -s exit-empty off\nset-option -s exit-unattached off\nset-option -g status off\nset-option -g history-limit 10000\n', mode=0o600)
        self.tmux_env = {k: v for k, v in os.environ.items() if k != 'TMUX'}
        r = subprocess.run([REAL_TMUX, '-S', self.sock, '-f', cfg, 'start-server'],
                           env=self.tmux_env, capture_output=True, text=True, check=False)
        self.assertEqual(r.returncode, 0, f'tmux start-server failed: {r.stderr!r}')

        self.repo_dir = os.path.join(dh.M, 'project-repo')
        os.makedirs(self.repo_dir, exist_ok=True)
        dh.write(os.path.join(dh.M, 'conveyor', 'host.json'),
                 json.dumps({'host': socket.gethostname().split('.')[0], 'main': self.repo_dir}))
        saved = {k: os.environ.get(k) for k in ('CONVEYOR_TERM_SOCKET_DIR', 'CONVEYOR_TERM_SOCKET', 'CONVEYOR_TERM_TMUX_BIN')}
        os.environ['CONVEYOR_TERM_SOCKET_DIR'] = self.sock_dir
        os.environ.pop('CONVEYOR_TERM_SOCKET', None)
        os.environ.pop('CONVEYOR_TERM_TMUX_BIN', None)

        def cleanup():
            self.srv.shutdown()
            self.srv.server_close()
            self.srv_thread.join(timeout=5)
            subprocess.run([REAL_TMUX, '-N', '-S', self.sock, 'kill-server'],
                           env=self.tmux_env, capture_output=True, check=False)
            for k, v in saved.items():
                os.environ.pop(k, None) if v is None else os.environ.__setitem__(k, v)
            shutil.rmtree(self.sock_dir, ignore_errors=True)
            with ds.TERM_ATTACH_LOCK:
                ds.TERM_ATTACHMENTS.clear()
                ds.TERM_WRITERS.clear()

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
        st, _, raw = self._post('/api/terms/unlock', {'password': PW}, jar)
        self.assertEqual(st, 200, raw.decode('utf-8', 'replace'))

    def _create_session(self, jar):
        st, _, raw = self._post('/api/terms', {'kind': 'shell-local', 'repo': 'project'}, jar)
        self.assertEqual(st, 201, raw.decode('utf-8', 'replace'))
        return json.loads(raw)['id']

    def _issue_ticket(self, jar, sid, *, takeover=False):
        body = {'sessionId': sid, 'takeover': True} if takeover else {'sessionId': sid}
        st, _, raw = self._post('/api/terms/ticket', body, jar)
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
        # non-userInput frames extending idleExp, exceeding MAX_TERM_ATTACHMENTS=4, or disconnect killing tmux.
        jar, sid = self._setup_local_session()
        grant_key = ds.sha(jar['pp_term'])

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

        with ds.LOGIN:
            ds.TERM_GRANTS[grant_key]['idleExp'] = time.time() + 120.0
            before_idle = ds.TERM_GRANTS[grant_key]['idleExp']
        c.send_bytes(b'echo BIN""ARY_OK\r')
        c.wait_for_bytes(b'BINARY_OK')
        c.send_json({'type': 'resize', 'cols': 97, 'rows': 29})
        c.send_json({'type': 'ack', 'bytes': 16})
        c.send_json({'type': 'ping'})
        with ds.LOGIN:
            self.assertEqual(ds.TERM_GRANTS[grant_key]['idleExp'], before_idle)

        deadline = time.monotonic() + 3.0
        while time.monotonic() < deadline and self._tmux_cmd(sid, '#{pane_width} #{pane_height}') != '97 29':
            time.sleep(0.05)  # wait for tmux client SIGWINCH resize propagation
        self.assertEqual(self._tmux_cmd(sid, '#{pane_width} #{pane_height}'), '97 29')

        c.send_json({'type': 'userInput',
                     'data': 'for _ in $(seq 1 40); do [ "$(stty size)" = "29 97" ] && break; sleep 0.05; done; stty size; echo IN""PUT_DONE\r'})
        self.assertRegex(c.wait_for_bytes(b'INPUT_DONE'), rb'29\s+97')
        with ds.LOGIN:
            self.assertGreater(ds.TERM_GRANTS[grant_key]['idleExp'], before_idle)

        extra_sids = [self._create_session(jar) for _ in range(3)]
        extras = [self._connect(esid, self._issue_ticket(jar, esid), jar) for esid in extra_sids]
        self.assertEqual([ex.status for ex in extras], [101, 101, 101])
        fifth_sid = self._create_session(jar)
        self.assertEqual(self._connect(fifth_sid, self._issue_ticket(jar, fifth_sid), jar).status, 503)

        c.close()
        for ex in extras:
            ex.close()
        deadline = time.monotonic() + 5.0
        while time.monotonic() < deadline and self._tmux_cmd(sid, '#{session_attached}') != '0':
            time.sleep(0.05)  # wait for async tmux attach client exit after WS close
        self.assertTrue(self._tmux_has(sid), 'closing WS attachments must leave tmux session alive')
        self.assertEqual(self._tmux_cmd(sid, '#{session_attached}'), '0')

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

    def test_recheck_disconnects_on_lock_logout_expiry_mfa_and_enrollment_change(self):
        # Bug: 5-second grant recheck leaving live WebSockets open after lock, logout, expiry, MFA change,
        # or enrollment change.
        with mock.patch.object(ds, 'TERM_WS_RECHECK_INTERVAL', 0.12):
            jar, sid = self._setup_local_session()

            c = self._connect(sid, self._issue_ticket(jar, sid), jar)
            self.assertEqual(c.status, 101)
            self.assertEqual(self._post('/api/terms/lock', {}, jar)[0], 200)
            self.assertEqual(c.wait_close(timeout=2.0).code, 1008)

            self._unlock_local(jar)
            c = self._connect(sid, self._issue_ticket(jar, sid), jar)
            self.assertEqual(c.status, 101)
            self.assertEqual(self._post('/logout', {}, jar)[0], 200)
            self.assertEqual(c.wait_close(timeout=2.0).code, 1008)

            jar = self._login_local()
            self._unlock_local(jar)
            c = self._connect(sid, self._issue_ticket(jar, sid), jar)
            self.assertEqual(c.status, 101)
            with ds.LOGIN:
                ds.TERM_GRANTS[ds.sha(jar['pp_term'])]['idleExp'] = time.time() - 1.0
            self.assertEqual(c.wait_close(timeout=2.0).code, 1008)

            self._unlock_local(jar)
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
            self.assertEqual(self._post('/login', {'code': totp.now()}, jar2)[0], 200)
            st, _, raw = self._post('/api/terms/unlock', {'code': totp.at(time.time() + 30)}, jar2)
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

    def _assert_takeover_audit_clean(self, sid, tokens):
        rows = _audit_rows()
        self.assertTrue(any(r.get('action') == 'term-ticket' and r.get('status') == 409
                            and r.get('reason') == 'already_attached' and r.get('sessionId') == sid for r in rows))
        takeovers = [r for r in rows if r.get('action') == 'term-takeover']
        self.assertEqual(len(takeovers), 1)
        self.assertEqual((takeovers[0].get('result'), takeovers[0].get('sessionId'), takeovers[0].get('priorOwner')),
                         ('ok', sid, 'max'))
        self.assertTrue(any(r.get('action') == 'term-ws-close' and r.get('reason') == 'taken-over'
                            and r.get('sessionId') == sid for r in rows))
        for tok in tokens:
            for r in rows:
                self.assertNotIn(tok, json.dumps(r))

    def test_history_requires_pp_term_plain_text_limits_and_alternate_on(self):
        # Bug: history endpoint exposed without pp_term, accepting bad line counts, leaking ANSI escapes, truncating
        # 10000-line reads to 2000, misreporting alternateOn, extending idleExp, or injecting history into live WS.
        jar, sid = self._setup_local_session()
        self._post('/api/terms/lock', {}, jar)
        for j, want in ((None, 401), (jar, 403)):
            st, hdrs, _ = self._get(f'/api/terms/{sid}/history?lines=2000', jar=j)
            self.assertEqual((st, hdrs.get('Cache-Control')), (want, 'no-store'))

        self._unlock_local(jar)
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

        grant_key = ds.sha(jar['pp_term'])
        with ds.LOGIN:
            ds.TERM_GRANTS[grant_key]['idleExp'] = time.time() + 120.0
            before_idle = ds.TERM_GRANTS[grant_key]['idleExp']
        d2k = json.loads(self._get(f'/api/terms/{sid}/history?lines=2000', jar=jar)[2])
        d10k = json.loads(self._get(f'/api/terms/{sid}/history?lines=10000', jar=jar)[2])
        ddef = json.loads(self._get(f'/api/terms/{sid}/history', jar=jar)[2])
        with ds.LOGIN:
            self.assertEqual(ds.TERM_GRANTS[grant_key]['idleExp'], before_idle)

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
        self._post('/api/terms/lock', {}, jar)
        self.assertEqual(self._get(f'/api/terms/{sid}/history?lines=2000', jar=jar)[0], 403)

    def _wait_taken_over(self, client, timeout=5.0):
        saw_msg, close_ev, deadline = False, None, time.monotonic() + timeout
        while time.monotonic() < deadline and (not saw_msg or close_ev is None):
            ev = client.pop_event(timeout=1.0)
            if isinstance(ev, ws_events.TextMessage) and json.loads(ev.data) == {'type': 'taken_over'}:
                saw_msg = True
            elif isinstance(ev, ws_events.CloseConnection):
                close_ev = ev
        self.assertTrue(saw_msg, 'prior socket did not receive taken_over control message')
        self.assertIsNotNone(close_ev)
        self.assertEqual(close_ev.code, 1000)

    def test_single_writer_409_and_takeover_handoff(self):
        # Bug: allowing two concurrent writers without takeover, disrupting active writer on 409, accepting non-bool
        # takeover, failing to send taken_over + clean close on takeover, or failing to audit the handoff.
        jar, sid = self._setup_local_session()
        for bad in ({'sessionId': sid, 'takeover': 'true'}, {'sessionId': sid, 'takeover': 1},
                    {'sessionId': sid, 'takeover': True, 'extra': 1}):
            self.assertEqual(self._post('/api/terms/ticket', bad, jar)[0], 400)

        t_stale, t1 = self._issue_ticket(jar, sid), self._issue_ticket(jar, sid)
        c1 = self._connect(sid, t1, jar)
        self.assertEqual(c1.status, 101)
        c1.send_json({'type': 'userInput', 'data': 'echo WRITER""_ONE\r'})
        c1.wait_for_bytes(b'WRITER_ONE')

        want_409 = {'code': 'already_attached', 'owner': 'max'}
        for body in ({'sessionId': sid}, {'sessionId': sid, 'takeover': False}):
            st, hdrs, raw = self._post('/api/terms/ticket', body, jar)
            self.assertEqual((st, hdrs.get('Cache-Control'), json.loads(raw)), (409, 'no-store', want_409))
        stale_ws = self._connect(sid, t_stale, jar)
        self.assertEqual((stale_ws.status, json.loads(stale_ws.raw_body)), (409, want_409))

        c1.send_json({'type': 'userInput', 'data': 'echo STILL""_ALIVE\r'})
        c1.wait_for_bytes(b'STILL_ALIVE')

        t2 = self._issue_ticket(jar, sid, takeover=True)
        self._wait_taken_over(c1)
        self.assertTrue(self._tmux_has(sid), 'takeover detach must leave tmux session alive')

        st_pend, _, raw_pend = self._post('/api/terms/ticket', {'sessionId': sid}, jar)
        self.assertEqual((st_pend, json.loads(raw_pend)), (409, want_409))

        c2 = self._connect(sid, t2, jar)
        self.assertEqual(c2.status, 101)
        c2.send_json({'type': 'userInput', 'data': 'echo NEW""_OWNER\r'})
        c2.wait_for_bytes(b'NEW_OWNER')
        c2.send_json({'type': 'resize', 'cols': 88, 'rows': 24})
        self._wait_tmux(sid, '#{pane_width} #{pane_height}', lambda v: v == '88 24', why='resize to 88x24')
        self._assert_takeover_audit_clean(sid, (t_stale, t1, t2))

        c2.close()
        deadline = time.monotonic() + 3.0
        while time.monotonic() < deadline and ds._term_active_writer(sid) is not None:
            time.sleep(0.05)  # wait for server socket close to release writer ownership
        self.assertIsNone(ds._term_active_writer(sid))
        c3 = self._connect(sid, self._issue_ticket(jar, sid), jar)
        self.assertEqual(c3.status, 101)
        c3.close()

    def test_upgrade_takeover_audits_displaced_writer(self):
        # Bug: takeover ticket issued while no writer held the session displaced a writer that attached before
        # WebSocket upgrade without writing a term-takeover audit row.
        jar, sid = self._setup_local_session()
        t_a = self._issue_ticket(jar, sid, takeover=True)
        t_b = self._issue_ticket(jar, sid)
        c_b = self._connect(sid, t_b, jar)
        self.assertEqual(c_b.status, 101)
        c_b.send_json({'type': 'userInput', 'data': 'echo B""_ACTIVE\r'})
        c_b.wait_for_bytes(b'B_ACTIVE')

        c_a = self._connect(sid, t_a, jar)
        self.assertEqual(c_a.status, 101)
        self._wait_taken_over(c_b)
        c_a.send_json({'type': 'userInput', 'data': 'echo A""_ACTIVE\r'})
        c_a.wait_for_bytes(b'A_ACTIVE')

        takeovers = [r for r in _audit_rows() if r.get('action') == 'term-takeover' and r.get('sessionId') == sid]
        self.assertEqual(len(takeovers), 1)
        self.assertEqual((takeovers[0].get('result'), takeovers[0].get('priorOwner')), ('ok', 'max'))
        c_a.close()


if __name__ == '__main__':
    unittest.main()

# SPDX-License-Identifier: Apache-2.0
"""Tests for GET /ws/term/<id>/browser relay: auth, subprotocol, backpressure, cleanup, and zero leakage."""
import json
import socket
import ssl
import struct
import threading
import time
import unittest
from unittest import mock

import dashboard_handlers as dh
import term_ws_helpers as twh
from dashboard_handlers import ds

try:
    import wsproto
    import wsproto.events as ws_events
    HAS_WSPROTO = True
except ImportError:
    HAS_WSPROTO = False


class _FakeViewerUpstream:
    """Minimal loopback TCP WebSocket server simulating the local browser viewer endpoint."""

    def __init__(self):
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.sock.bind(('127.0.0.1', 0))
        self.port = self.sock.getsockname()[1]
        self.sock.listen(4)
        self.stop_ev = threading.Event()
        self.headers = {}
        self.received_texts = []
        self.closed_ev = threading.Event()
        self.connected_ev = threading.Event()
        self._conn = None
        self._ws = None
        self._lock = threading.Lock()
        self._thread = threading.Thread(target=self._serve, daemon=True)

    def start(self):
        self._thread.start()
        return self

    def stop(self):
        self.stop_ev.set()
        with self._lock:
            if self._conn is not None:
                try:
                    self._conn.close()
                except OSError:
                    pass
        try:
            self.sock.close()
        except OSError:
            pass
        self._thread.join(timeout=3.0)

    def send_text(self, text):
        with self._lock:
            raw = self._ws.send(ws_events.TextMessage(data=text))
            self._conn.sendall(raw)

    def send_binary(self, data):
        with self._lock:
            raw = self._ws.send(ws_events.BytesMessage(data=data))
            self._conn.sendall(raw)

    def _serve(self):
        self.sock.settimeout(0.5)
        while not self.stop_ev.is_set():
            try:
                conn, _ = self.sock.accept()
            except TimeoutError:
                continue
            except OSError:
                return
            self._handle(conn)

    def _handle(self, conn):
        ws = wsproto.WSConnection(wsproto.ConnectionType.SERVER)
        accepted = False
        conn.settimeout(0.5)
        try:
            while not self.stop_ev.is_set():
                try:
                    chunk = conn.recv(8192)
                except TimeoutError:
                    continue
                if not chunk:
                    break
                ws.receive_data(chunk)
                for ev in ws.events():
                    if isinstance(ev, ws_events.Request):
                        self.headers = {k.decode('latin-1').lower(): v.decode('latin-1') for k, v in ev.extra_headers}
                        with self._lock:
                            self._conn = conn
                            self._ws = ws
                            conn.sendall(ws.send(ws_events.AcceptConnection()))
                            conn.sendall(ws.send(ws_events.TextMessage(
                                data=json.dumps({'type': 'status', 'running': True, 'profileLabel': 'Profile 1'}),
                            )))
                        accepted = True
                        self.connected_ev.set()
                    elif isinstance(ev, ws_events.TextMessage):
                        self.received_texts.append(ev.data)
                    elif isinstance(ev, ws_events.CloseConnection):
                        with self._lock:
                            try:
                                conn.sendall(ws.send(ev.response()))
                            except OSError:
                                pass
                        return
        except OSError:
            pass
        finally:
            if accepted:
                self.closed_ev.set()
            try:
                conn.close()
            except OSError:
                pass


def _make_packet(seq, jpeg_bytes):
    meta = json.dumps({'deviceWidth': 1280, 'deviceHeight': 800, 'seq': seq}).encode('utf-8')
    return struct.pack('!I', len(meta)) + meta + jpeg_bytes


def _recv_events(sock, ws, buf, *, want_count=1, timeout=3.0):
    events = []
    if buf:
        ws.receive_data(buf)
        events.extend(ws.events())
        buf = b''
    deadline = time.monotonic() + timeout
    while len(events) < want_count and time.monotonic() < deadline:
        sock.settimeout(max(0.05, deadline - time.monotonic()))
        try:
            chunk = sock.recv(16384)
        except TimeoutError:
            continue
        if not chunk:
            break
        ws.receive_data(chunk)
        events.extend(ws.events())
    return events


@unittest.skipUnless(HAS_WSPROTO, 'wsproto not installed')
class TermBrowserWsTests(unittest.TestCase):
    def setUp(self):
        dh.fresh()
        self.srv, self.srv_thread, self.port, self.origin, self.host = twh.start_tls_server()
        self.addCleanup(twh.stop_tls_server, self.srv, self.srv_thread)
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, self.jar = dh.login()
        r = dh.call('POST', '/api/terms/unlock', {}, dh.page(), self.jar, self.jar)
        self.assertEqual(r.status, 200)
        self.cookie = '; '.join(f'{k}={v}' for k, v in self.jar.items())
        self.sid = 'ct-aabbccddeeff'
        self.upstream = _FakeViewerUpstream().start()
        self.addCleanup(self.upstream.stop)

    def _ticket(self, sid=None):
        import http.client
        conn = http.client.HTTPSConnection('127.0.0.1', self.port, context=ssl._create_unverified_context(), timeout=5.0)
        try:
            conn.request(
                'POST', '/api/terms/ticket',
                body=json.dumps({'sessionId': sid or self.sid}).encode('utf-8'),
                headers={'Content-Type': 'application/json', 'Origin': self.origin, 'Cookie': self.cookie},
            )
            resp = conn.getresponse()
            raw = resp.read()
            self.assertEqual(resp.status, 200, raw.decode('utf-8', errors='replace'))
            return json.loads(raw.decode('utf-8'))['ticket']
        finally:
            conn.close()

    def _tls_sock(self):
        raw = socket.create_connection(('127.0.0.1', self.port), timeout=5.0)
        ctx = ssl._create_unverified_context()
        return ctx.wrap_socket(raw, server_hostname='127.0.0.1')

    def test_auth_subprotocol_remote_refusal_and_no_pty_leakage(self):
        # Bug: /ws/term/<id>/browser accepting wrong subprotocol, unconfigured host-* sessions, or falling through to /ws/term/<id>.
        ticket = self._ticket()
        remote_ticket = self._ticket('host-aabbccddeeff')
        with mock.patch.object(ds._term_ws, 'term_ws_serve') as pty_serve, \
                mock.patch.object(ds._term_browser, 'resolve_local_browser', return_value={'port': self.upstream.port}):
            # Wrong subprotocol (conveyor-term-v1 instead of conveyor-browser-v1) must be rejected 403.
            with self._tls_sock() as s:
                ws = wsproto.WSConnection(wsproto.ConnectionType.CLIENT)
                status, *_ = twh.ws_handshake(
                    s, ws, f'/ws/term/{self.sid}/browser', host=self.host, origin=self.origin,
                    cookie=self.cookie, subprotocols=['conveyor-term-v1', f'conveyor-ticket-{ticket}'],
                    ws_events=ws_events,
                )
                self.assertEqual(status, 403)
            # Remote host-* session with no configured SSH target is refused 503 (never falls back locally).
            with self._tls_sock() as s:
                ws = wsproto.WSConnection(wsproto.ConnectionType.CLIENT)
                status, *_ = twh.ws_handshake(
                    s, ws, '/ws/term/host-aabbccddeeff/browser', host=self.host, origin=self.origin,
                    cookie=self.cookie, subprotocols=['conveyor-browser-v1', f'conveyor-ticket-{remote_ticket}'],
                    ws_events=ws_events,
                )
                self.assertEqual(status, 503)
            # Missing session/auth/origin never reaches the PTY WS handler.
            self.assertEqual(pty_serve.call_count, 0)

    def test_relay_backpressure_latest_wins_and_disconnect_stops_stream(self):
        # Bug: relay buffering unbounded JPEG frames or failing to close upstream on hide/disconnect.
        ticket = self._ticket()
        with mock.patch.object(ds._term_browser, 'resolve_local_browser', return_value={'port': self.upstream.port}):
            s = self._tls_sock()
            self.addCleanup(s.close)
            ws = wsproto.WSConnection(wsproto.ConnectionType.CLIENT)
            status, _, _, headers, buf, _ = twh.ws_handshake(
                s, ws, f'/ws/term/{self.sid}/browser', host=self.host, origin=self.origin,
                cookie=self.cookie, subprotocols=['conveyor-browser-v1', f'conveyor-ticket-{ticket}'],
                ws_events=ws_events,
            )
            self.assertEqual(status, 101)
            self.assertEqual(headers.get('sec-websocket-protocol'), 'conveyor-browser-v1')
            self.assertTrue(self.upstream.connected_ev.wait(timeout=3.0))
            self.assertEqual(self.upstream.headers.get('x-conveyor-browser'), '1')

            # Initial JSON status event arrives without parsing/loss.
            init_evs = _recv_events(s, ws, buf, want_count=2)
            text_evs = [e for e in init_evs if isinstance(e, ws_events.TextMessage)]
            self.assertTrue(text_evs)
            self.assertEqual(json.loads(text_evs[0].data)['profileLabel'], 'Profile 1')

            # Blast 5 binary frames with zero client ACKs: relay must cap in-flight at 2 and keep latest (seq 5).
            for seq in range(1, 6):
                self.upstream.send_binary(_make_packet(seq, f'jpeg-{seq}'.encode('ascii')))
            batch = _recv_events(s, ws, b'', want_count=2, timeout=1.0)
            bins = [e.data for e in batch if isinstance(e, ws_events.BytesMessage)]
            self.assertEqual(len(bins), 2)
            # Confirm no 3rd frame arrived while unacked.
            extra = _recv_events(s, ws, b'', want_count=1, timeout=0.25)
            self.assertEqual([e for e in extra if isinstance(e, ws_events.BytesMessage)], [])

            # Sending one ack releases the LATEST frame (seq 5), dropping stale frames 3 and 4.
            s.sendall(ws.send(ws_events.TextMessage(data=json.dumps({'type': 'ack', 'count': 1}))))
            after_ack = _recv_events(s, ws, b'', want_count=1, timeout=2.0)
            after_bins = [e.data for e in after_ack if isinstance(e, ws_events.BytesMessage)]
            self.assertEqual(len(after_bins), 1)
            meta_len = struct.unpack('!I', after_bins[0][:4])[0]
            meta = json.loads(after_bins[0][4:4 + meta_len].decode('utf-8'))
            self.assertEqual(meta['seq'], 5)
            self.assertEqual(after_bins[0][4 + meta_len:], b'jpeg-5')

            # Hiding browser sends stream:false upstream.
            s.sendall(ws.send(ws_events.TextMessage(data=json.dumps({'type': 'stream', 'active': False}))))
            deadline = time.monotonic() + 2.0
            while time.monotonic() < deadline and not any('"stream"' in t for t in self.upstream.received_texts):
                time.sleep(0.02)
            self.assertTrue(any(json.loads(t) == {'type': 'stream', 'active': False} for t in self.upstream.received_texts))

            # Closing client WS closes upstream immediately so screencast stops.
            s.sendall(ws.send(ws_events.CloseConnection(code=1000)))
            self.assertTrue(self.upstream.closed_ev.wait(timeout=3.0))

    def test_grant_revocation_closes_browser_ws(self):
        # Bug: revoked terminal grant leaving /ws/term/<id>/browser open for input.
        ticket = self._ticket()
        with mock.patch.object(ds._term_browser, 'resolve_local_browser', return_value={'port': self.upstream.port}):
            s = self._tls_sock()
            self.addCleanup(s.close)
            ws = wsproto.WSConnection(wsproto.ConnectionType.CLIENT)
            status, _, _, _, buf, _ = twh.ws_handshake(
                s, ws, f'/ws/term/{self.sid}/browser', host=self.host, origin=self.origin,
                cookie=self.cookie, subprotocols=['conveyor-browser-v1', f'conveyor-ticket-{ticket}'],
                ws_events=ws_events,
            )
            self.assertEqual(status, 101)
            _recv_events(s, ws, buf, want_count=2)
            # Revoke grant via /api/terms/lock and send a client message.
            with mock.patch.object(ds._term_grants, 'term_check_grant', return_value=None):
                s.sendall(ws.send(ws_events.TextMessage(data=json.dumps({'type': 'ping'}))))
                evs = _recv_events(s, ws, b'', want_count=1, timeout=2.0)
                closes = [e for e in evs if isinstance(e, ws_events.CloseConnection)]
                self.assertTrue(closes, f'expected CloseConnection on revoked grant, got {evs!r}')
                self.assertEqual(closes[0].code, 1008)

    def test_preupgrade_failure_skips_close_audit_and_wake_fd_drained(self):
        # Bug (E15): pre-upgrade 502 logged bogus term-browser-ws-close result='ok', and wake_fd was never drained on shutdown.
        ticket = self._ticket()
        audits = []
        orig_audit = ds._term_audit if hasattr(ds, '_term_audit') else None
        # Find a free closed port so upstream connect fails with 502.
        tmp = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        tmp.bind(('127.0.0.1', 0))
        closed_port = tmp.getsockname()[1]
        tmp.close()
        with mock.patch.object(ds._term_browser, 'resolve_local_browser', return_value={'port': closed_port}), \
                mock.patch.object(ds.Handler, '_term_audit', side_effect=lambda *a, **kw: audits.append((a, kw))), \
                self._tls_sock() as s:
            ws = wsproto.WSConnection(wsproto.ConnectionType.CLIENT)
            status, *_ = twh.ws_handshake(
                s, ws, f'/ws/term/{self.sid}/browser', host=self.host, origin=self.origin,
                cookie=self.cookie, subprotocols=['conveyor-browser-v1', f'conveyor-ticket-{ticket}'],
                ws_events=ws_events,
            )
            self.assertEqual(status, 502)
        self.assertFalse(any(a[0] == 'term-browser-ws-close' for a, _ in audits), f'unexpected close audit: {audits!r}')

        # Verify _BrowserWsPump drains wake_fd on shutdown and applies slot.shutdown_deadline.
        slot = ds._term_ws_attach._TermAttachment(self.sid, 'max')
        c_sock, c_peer = socket.socketpair()
        u_sock, u_peer = socket.socketpair()
        self.addCleanup(c_sock.close)
        self.addCleanup(c_peer.close)
        self.addCleanup(u_sock.close)
        self.addCleanup(u_peer.close)
        c_sock.setblocking(False)
        u_sock.setblocking(False)
        client_ws = wsproto.WSConnection(wsproto.ConnectionType.SERVER)
        up_ws = wsproto.WSConnection(wsproto.ConnectionType.CLIENT)
        pump = ds._term_browser_ws._BrowserWsPump(
            c_sock, u_sock, client_ws, up_ws, ws_events, wsproto.utilities,
            slot=slot, peer_ip='127.0.0.1', host=self.host, server_port=self.port,
            origin=self.origin, cookies=self.cookie,
        )
        t = threading.Thread(target=pump.run, args=(b'',), daemon=True)
        t.start()
        deadline = time.monotonic() + 0.3
        slot.trigger_shutdown(deadline)
        t.join(timeout=2.0)
        self.assertFalse(t.is_alive())
        self.assertEqual(pump.close_reason, 'server-restart')
        self.assertEqual(pump.wake_fd, -1)
        slot.close_wake_pipe()
        _ = orig_audit

    def test_on_demand_reservation_reuses_and_refuses_missing_or_unauthorized(self):
        # Bug (#4699): opening the dock in an existing local session without a reservation failed with
        # 404 browser-not-reserved; missing sessions or unauthorized users must never reserve.
        import subprocess
        state = {'info': None, 'owner': 'max'}
        reserved = []
        audits = []

        def fake_resolve(_sid):
            return state['info']

        def fake_tmux(*args, **_kw):
            if args and args[0] == 'display-message':
                if f'={self.sid}:' in args:
                    return subprocess.CompletedProcess(
                        ['tmux'], 0, f"{self.sid}\tmy-repo\t/tmp/t.sock\t{state['owner']}\n", '',
                    )
                return subprocess.CompletedProcess(['tmux'], 1, '', "can't find session: ct-missing\n")
            return subprocess.CompletedProcess(['tmux'], 1, '', 'unexpected\n')

        def fake_reserve(sid, repo, tmux_socket=''):
            reserved.append((sid, repo, tmux_socket))
            info = {'port': self.upstream.port, 'cdpUrl': f'http://127.0.0.1:{self.upstream.port}'}
            state['info'] = info
            return info, ''

        with mock.patch.object(ds._term_browser, 'resolve_local_browser', side_effect=fake_resolve), \
                mock.patch.object(ds._term, 'term_tmux_run', side_effect=fake_tmux), \
                mock.patch.object(ds._term_browser, 'reserve_local_browser_detail', side_effect=fake_reserve), \
                mock.patch.object(ds.Handler, '_term_audit', side_effect=lambda *a, **kw: audits.append((a, kw))):
            # Missing session is refused 404 and makes no reservation.
            t_miss = self._ticket('ct-missing')
            with self._tls_sock() as s:
                ws = wsproto.WSConnection(wsproto.ConnectionType.CLIENT)
                status, *_ = twh.ws_handshake(
                    s, ws, '/ws/term/ct-missing/browser', host=self.host, origin=self.origin,
                    cookie=self.cookie, subprotocols=['conveyor-browser-v1', f'conveyor-ticket-{t_miss}'],
                    ws_events=ws_events,
                )
                self.assertEqual(status, 404)
            self.assertEqual(reserved, [])

            # Unauthorized user (no valid grant / wrong ticket) is refused 403 and makes no reservation.
            with self._tls_sock() as s:
                ws = wsproto.WSConnection(wsproto.ConnectionType.CLIENT)
                status, *_ = twh.ws_handshake(
                    s, ws, f'/ws/term/{self.sid}/browser', host=self.host, origin=self.origin,
                    cookie=self.cookie, subprotocols=['conveyor-browser-v1', 'conveyor-ticket-not-real'],
                    ws_events=ws_events,
                )
                self.assertEqual(status, 403)
            self.assertEqual(reserved, [])

            # Valid ticket from a signed-in user who does not own the session is refused 403 not-owner.
            state['owner'] = 'alice'
            t_other = self._ticket()
            with self._tls_sock() as s:
                ws = wsproto.WSConnection(wsproto.ConnectionType.CLIENT)
                status, *_ = twh.ws_handshake(
                    s, ws, f'/ws/term/{self.sid}/browser', host=self.host, origin=self.origin,
                    cookie=self.cookie, subprotocols=['conveyor-browser-v1', f'conveyor-ticket-{t_other}'],
                    ws_events=ws_events,
                )
                self.assertEqual(status, 403)
            self.assertEqual(reserved, [])
            self.assertTrue(any(a[0] == 'term-browser-ws' and kw.get('reason') == 'not-owner' for a, kw in audits))
            state['owner'] = 'max'

            # First connection for existing local session reserves once and is accepted.
            t1 = self._ticket()
            with self._tls_sock() as s:
                ws = wsproto.WSConnection(wsproto.ConnectionType.CLIENT)
                status, _, _, _, buf, _ = twh.ws_handshake(
                    s, ws, f'/ws/term/{self.sid}/browser', host=self.host, origin=self.origin,
                    cookie=self.cookie, subprotocols=['conveyor-browser-v1', f'conveyor-ticket-{t1}'],
                    ws_events=ws_events,
                )
                self.assertEqual(status, 101)
                self.assertEqual(reserved, [(self.sid, 'my-repo', '/tmp/t.sock')])
                _recv_events(s, ws, buf, want_count=1)
                s.sendall(ws.send(ws_events.CloseConnection(code=1000)))
            self.assertTrue(self.upstream.closed_ev.wait(timeout=3.0))

            # Second connection reuses the existing reservation without reserving again.
            t2 = self._ticket()
            with self._tls_sock() as s:
                ws = wsproto.WSConnection(wsproto.ConnectionType.CLIENT)
                status, _, _, _, buf, _ = twh.ws_handshake(
                    s, ws, f'/ws/term/{self.sid}/browser', host=self.host, origin=self.origin,
                    cookie=self.cookie, subprotocols=['conveyor-browser-v1', f'conveyor-ticket-{t2}'],
                    ws_events=ws_events,
                )
                self.assertEqual(status, 101)
                self.assertEqual(len(reserved), 1)
                _recv_events(s, ws, buf, want_count=1)
                s.sendall(ws.send(ws_events.CloseConnection(code=1000)))

    def test_start_failure_closes_ws_1011_with_reason_and_reserve_detail(self):
        # Bug (#4699): when the browser service cannot start, HTTP 503 hides the error body from browsers;
        # the server must deliver the reason in WS close frame 1011 without logging an ok close audit.
        import subprocess
        audits = []
        with mock.patch.object(ds._term_browser, '_daemon_healthy', return_value=False), \
                mock.patch.object(ds._term_browser, '_ensure_local_daemon_detail', return_value=(None, 'Python 3.9+ missing')):
            info, err = ds._term_browser.reserve_local_browser_detail(self.sid, 'my-repo', '/tmp/t.sock')
        self.assertIsNone(info)
        self.assertEqual(err, 'Python 3.9+ missing')

        long_reason = 'browser daemon did not become ready: ' + ('x' * 140)
        t_fail = self._ticket()
        with mock.patch.object(ds._term_browser, 'resolve_local_browser', return_value=None), \
                mock.patch.object(
                    ds._term, 'term_tmux_run',
                    return_value=subprocess.CompletedProcess(['tmux'], 0, f'{self.sid}\tmy-repo\t/tmp/t.sock\tmax\n', ''),
                ), \
                mock.patch.object(ds._term_browser, 'reserve_local_browser_detail', return_value=(None, long_reason)), \
                mock.patch.object(ds.Handler, '_term_audit', side_effect=lambda *a, **kw: audits.append((a, kw))), \
                self._tls_sock() as s:
            ws = wsproto.WSConnection(wsproto.ConnectionType.CLIENT)
            status, _, _, _, buf, _ = twh.ws_handshake(
                s, ws, f'/ws/term/{self.sid}/browser', host=self.host, origin=self.origin,
                cookie=self.cookie, subprotocols=['conveyor-browser-v1', f'conveyor-ticket-{t_fail}'],
                ws_events=ws_events,
            )
            self.assertEqual(status, 101)
            evs = _recv_events(s, ws, buf, want_count=2, timeout=2.0)
            closes = [e for e in evs if isinstance(e, ws_events.CloseConnection)]
            self.assertTrue(closes, f'expected CloseConnection(1011), got {evs!r}')
            self.assertEqual(closes[0].code, 1011)
            self.assertTrue(closes[0].reason.startswith('browser daemon did not become ready:'))
            self.assertLessEqual(len(closes[0].reason.encode('utf-8')), 123)
            self.assertTrue(closes[0].reason.endswith('...'))
        self.assertTrue(any(a[0] == 'term-browser-ws' and kw.get('reason') == 'browser-start-failed' for a, kw in audits))
        self.assertFalse(any(a[0] == 'term-browser-ws-close' for a, _ in audits), f'unexpected close audit: {audits!r}')


if __name__ == '__main__':
    unittest.main()

# SPDX-License-Identifier: Apache-2.0
"""Real loopback TLS WebSocket PTY bridge tests (dashboard_server_term_ws.py):
- Subprotocol ticket auth (echoes only conveyor-term-v1, atomic consumption, replay/bad-origin rejection).
- Bidirectional PTY I/O (16 KiB chunks), resize TIOCSWINSZ ioctl, buffered rfile preservation, TLS pending()
  draining and SSLWantReadError/SSLWantWriteError handling, 256 KiB / 64 KiB backpressure and stall detach,
  no limit on open attachments, and attach child reaping leaving tmux alive.
- 5-second exact grant recheck disconnecting on lock, logout, expiry, and MFA/enrollment change.
- Read-only GET /api/terms/<id>/history plain-text capture (2000/10000 lines, alternateOn) behind pp_term.
- Concurrent multi-window attach to one session with independent close.
Direct _TermWsPump unit tests live in dashboard-term-ws-pump.test.py."""
import json
import os
import selectors
import shlex
import shutil
import signal
import socket
import ssl
import subprocess
import threading
import time
import unittest
from unittest import mock

import dashboard_handlers as dh
import term_ws_helpers as twh
from dashboard_handlers import PW, ds, pyotp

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
    return twh.make_server_ws(sid, ws_proto=WS_PROTO, ticket_prefix=TICKET_PREFIX,
                              wsproto_mod=wsproto, ws_events=ws_events)


_audit_rows = twh.audit_rows


def _synthetic_client_ws(host, target, subproto):
    return twh.synthetic_client_ws(host, target, subproto,
                                   wsproto_mod=wsproto, ws_events=ws_events, ws_utils=ws_utils)


class _WsTlsClient(twh.WsTlsClient):
    """Bind this test module's wsproto modules onto the shared WsTlsClient helper."""

    def __init__(self, port, path, **kw):
        super().__init__(port, path, wsproto_mod=wsproto, ws_events=ws_events, ws_utils=ws_utils, **kw)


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
        return twh.https_json(self.port, 'GET', path, jar=jar, host=self.host)

    def _post(self, path, body, jar):
        return twh.https_json(self.port, 'POST', path, body, jar=jar, origin=self.origin, host=self.host)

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

    def _connect(self, sid, ticket, jar, query='', **kw):
        c = _WsTlsClient(
            self.port, f'/ws/term/{sid}{query}',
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
        # a further attachment refused or closing one that is open, PTY bytes leaking into audit logs,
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

        extra_sids = [self._create_session(jar) for _ in range(9)]
        extra_tickets = [self._issue_ticket(jar, esid) for esid in extra_sids]
        extras = [self._connect(esid, tok, jar) for esid, tok in zip(extra_sids, extra_tickets)]
        self.assertEqual([ex.status for ex in extras], [101] * 9)
        self._wait_attachments(10)
        # A second device opens the same sessions too: every terminal that was open stays open and still answers.
        second = [self._connect(esid, self._issue_ticket(jar, esid), jar) for esid in extra_sids]
        self.assertEqual([s.status for s in second], [101] * 9)
        self._wait_attachments(19)
        for i, conn in enumerate([c, *extras]):
            conn.send_json({'type': 'userInput', 'data': f'echo STILL""_{i}_OPEN\r'})
            conn.wait_for_bytes(f'STILL_{i}_OPEN'.encode())
        self.assertEqual([r for r in _audit_rows() if r.get('action') == 'term-ws-close'], [])
        audit_blob = json.dumps(_audit_rows())
        for secret_val in ('BINARY_OK', 'INPUT_DONE', '_OPEN', *extra_tickets):
            self.assertNotIn(secret_val, audit_blob)

        c.close()
        for ex in [*extras, *second]:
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
        fake_sock = twh.FakeTlsSock(s_srv, s_cli, wake_bytes=cli_ws.send(ws_events.Pong(payload=b'wake')))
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
        # capture-pane -J joins wrapped prompt/command rows, so logical lines can be fewer than #{history_size}.
        self.assertFalse(d10k['alternateOn'])
        self.assertLessEqual(len(d10k['lines']), d10k['historySize'])
        self.assertGreater(len(d10k['lines']), 2000)
        self.assertIn('HL_0000', d10k['lines'])
        self.assertIn('HL_2099', d10k['lines'])
        idx_0 = d10k['lines'].index('HL_0000')
        idx_2099 = d10k['lines'].index('HL_2099')
        self.assertEqual(d10k['lines'][idx_0:idx_2099 + 1], [f'HL_{i:04d}' for i in range(2100)])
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
                                  return_value=subprocess.CompletedProcess([], 0, '/tmp/sock\n1\t3\t1\t1\n', '')):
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

    def test_ws_initial_winsize_applied_before_spawn_and_invalid_query_refused(self):
        # Bug: GET /ws/term/<id> ignored cols/rows query params and _term_spawn_attach omitted TIOCSWINSZ
        # before spawning tmux, causing wrong-size initial paints and silently accepting invalid dimensions.
        jar, sid = self._setup_local_session()
        tok = self._issue_ticket(jar, sid)
        bad_queries = [
            '?cols=0&rows=24',
            '?cols=501&rows=24',
            '?cols=80&rows=0',
            '?cols=80&rows=201',
            '?cols=80',
            '?rows=24',
            '?cols=80&rows=24&extra=1',
            '?cols=80&cols=90&rows=24',
            '?cols=abc&rows=24',
            '?cols=&rows=24',
            '?cols=-1&rows=24',
            '?cols=+80&rows=24',
            '?cols=80.0&rows=24',
            '?cols=80&rows=24&',
            '?foo',
        ]
        with mock.patch.object(ds, '_term_spawn_attach', side_effect=AssertionError('must not spawn on bad size')):
            for q in bad_queries:
                c = self._connect(sid, tok, jar, query=q)
                self.assertEqual(c.status, 400, f'expected 400 for query {q!r}, got {c.status}')

        # Same ticket must remain unburned after 400 refusals and apply TIOCSWINSZ before Popen.
        # HTTP 101 is sent before _term_spawn_attach runs, so hold the patch open until Popen runs.
        events = []
        spawned = threading.Event()
        orig_set_winsize = ds._term_set_winsize
        orig_popen = ds.subprocess.Popen

        def spy_winsize(fd, cols, rows):
            events.append(('winsize', cols, rows))
            return orig_set_winsize(fd, cols, rows)

        def spy_popen(*args, **kwargs):
            is_attach = bool(args and ds.TERM_PTY_EXEC in args[0])
            if is_attach:
                events.append(('popen',))
            try:
                return orig_popen(*args, **kwargs)
            finally:
                if is_attach:
                    spawned.set()

        with mock.patch.object(ds, '_term_set_winsize', side_effect=spy_winsize), \
                mock.patch.object(ds.subprocess, 'Popen', side_effect=spy_popen):
            c = self._connect(sid, tok, jar, query='?cols=117&rows=43')
            self.assertEqual(c.status, 101)
            self.assertTrue(spawned.wait(timeout=5.0), 'timed out waiting for _term_spawn_attach Popen')
        self.assertEqual(events, [('winsize', 117, 43), ('popen',)])

        deadline = time.monotonic() + 3.0
        while time.monotonic() < deadline and self._tmux_cmd(sid, '#{pane_width} #{pane_height}') != '117 43':
            time.sleep(0.05)  # wait for tmux attach client to report initial PTY winsize
        self.assertEqual(self._tmux_cmd(sid, '#{pane_width} #{pane_height}'), '117 43')
        c.close()

    def test_ws_passive_query_preserves_tmux_size_and_refuses_bad_shapes(self):
        # Bug (#4503, #4546 D1/D2): passive=1 query accepted mixed dims, started at 80x24 instead of
        # 135x46 (135x45 window + status line), let client resize frames shrink the desktop, or failed
        # to follow the desktop resizing to 120x40 (120x41 PTY + size frame).
        jar, sid = self._setup_local_session()
        tok = self._issue_ticket(jar, sid)
        with mock.patch.object(ds, '_term_spawn_attach', side_effect=AssertionError('must not spawn on bad passive')):
            for q in ('?passive=0', '?passive=true', '?passive=1&cols=80&rows=24', '?passive=1&x=1'):
                c = self._connect(sid, tok, jar, query=q)
                self.assertEqual(c.status, 400, f'expected 400 for query {q!r}, got {c.status}')

        # Attach desktop at 135x46 with status on so tmux window is 135x45 with 1 status row.
        subprocess.run([REAL_TMUX, '-N', '-S', self.sock, 'set-option', '-t', f'={sid}:', 'status', 'on'],
                       env=self.tmux_env, check=True)
        c_desk = self._connect(sid, tok, jar, query='?cols=135&rows=46')
        self.assertEqual(c_desk.status, 101)
        self.addCleanup(c_desk.close)
        deadline = time.monotonic() + 3.0
        while time.monotonic() < deadline and self._tmux_cmd(sid, '#{window_width} #{window_height}') != '135 45':
            time.sleep(0.05)  # wait for desktop tmux client resize
        self.assertEqual(self._tmux_cmd(sid, '#{window_width} #{window_height}'), '135 45')

        listed = [s for s in dh.get('/api/terms', jar).json()['sessions'] if s['id'] == sid]
        self.assertEqual(len(listed), 1)
        self.assertEqual((listed[0]['attachedCount'], listed[0]['cols'], listed[0]['rows']), (1, 135, 45))

        tok2 = self._issue_ticket(jar, sid)
        spawned = threading.Event()
        orig_popen = ds.subprocess.Popen
        orig_winsize = ds._term_set_winsize
        winsizes = []

        def spy_popen(*args, **kwargs):
            try:
                return orig_popen(*args, **kwargs)
            finally:
                if args and ds.TERM_PTY_EXEC in args[0]:
                    spawned.set()

        def spy_winsize(fd, cols, rows):
            winsizes.append((cols, rows))
            return orig_winsize(fd, cols, rows)

        with mock.patch.object(ds, 'TERM_WS_PASSIVE_SIZE_INTERVAL', 0.15), \
                mock.patch.object(ds, '_term_set_winsize', side_effect=spy_winsize), \
                mock.patch.object(ds.subprocess, 'Popen', side_effect=spy_popen):
            c_phone = self._connect(sid, tok2, jar, query='?passive=1')
            self.assertEqual(c_phone.status, 101)
            self.addCleanup(c_phone.close)
            self.assertTrue(spawned.wait(timeout=5.0), 'timed out waiting for passive spawn')
            c_phone.send_json({'type': 'resize', 'cols': 46, 'rows': 20})
            c_phone.send_json({'type': 'ping'})
            deadline = time.monotonic() + 5.0
            got_msgs = []
            while time.monotonic() < deadline and not (
                {'type': 'pong'} in got_msgs and {'type': 'size', 'cols': 135, 'rows': 46} in got_msgs
            ):
                ev = c_phone.pop_event(timeout=1.0)
                if isinstance(ev, ws_events.TextMessage):
                    got_msgs.append(json.loads(ev.data))
            self.assertIn({'type': 'size', 'cols': 135, 'rows': 46}, got_msgs)
            self.assertIn({'type': 'pong'}, got_msgs)
            self.assertEqual(winsizes, [(135, 46)])
            deadline = time.monotonic() + 3.0
            while time.monotonic() < deadline:
                clients = subprocess.check_output(
                    [REAL_TMUX, '-N', '-S', self.sock, 'list-clients', '-F',
                     '#{client_width} #{client_height} #{client_flags}'],
                    env=self.tmux_env, text=True,
                ).strip()
                if any('ignore-size' in ln and ln.startswith('135 46 ') for ln in clients.splitlines()):
                    break
                # Poll real tmux: no barrier exposes when tmux finishes applying the PTY's initial ignore-size winsize.
                time.sleep(0.05)
            self.assertIn('135 46 ', clients)
            self.assertEqual(self._tmux_cmd(sid, '#{window_width} #{window_height}'), '135 45')

            # Resize desktop to 120x40 (120x41 with status line) and verify passive PTY + size frame follow.
            c_desk.send_json({'type': 'resize', 'cols': 120, 'rows': 41})
            deadline = time.monotonic() + 5.0
            saw_resized = False
            while time.monotonic() < deadline and not saw_resized:
                ev = c_phone.pop_event(timeout=1.0)
                if isinstance(ev, ws_events.TextMessage) and json.loads(ev.data) == {'type': 'size', 'cols': 120, 'rows': 41}:
                    saw_resized = True
            self.assertTrue(saw_resized, 'passive WS did not receive updated 120x41 size frame')
            deadline = time.monotonic() + 3.0
            while time.monotonic() < deadline:
                clients = subprocess.check_output(
                    [REAL_TMUX, '-N', '-S', self.sock, 'list-clients', '-F',
                     '#{client_width} #{client_height} #{client_flags}'],
                    env=self.tmux_env, text=True,
                ).strip()
                if any('ignore-size' in ln and ln.startswith('120 41 ') for ln in clients.splitlines()):
                    break
                # Poll real tmux: no barrier exposes when tmux finishes processing the passive PTY's async SIGWINCH resize.
                time.sleep(0.05)
            self.assertTrue(any('ignore-size' in ln and ln.startswith('120 41 ') for ln in clients.splitlines()),
                            f'passive client did not resize to 120x41: {clients!r}')
            self.assertEqual(self._tmux_cmd(sid, '#{window_width} #{window_height}'), '120 40')

    def test_ws_passive_window_size_failure_reports_error_without_spawning(self):
        # Bug (#4546): unreadable window size fell back to an 80x24 passive attach instead of
        # refusing to spawn and reporting the failure over WS for the existing banner.
        jar, sid = self._setup_local_session()
        tok = self._issue_ticket(jar, sid)
        bad_run = subprocess.CompletedProcess(['tmux'], 0, stdout='bogus\n', stderr='')
        with mock.patch.object(ds, 'term_tmux_run', return_value=bad_run), \
                mock.patch.object(ds, '_term_spawn_attach', side_effect=AssertionError('must not spawn on bad size')):
            c = self._connect(sid, tok, jar, query='?passive=1')
            self.assertEqual(c.status, 101)
            evs = []
            deadline = time.monotonic() + 3.0
            while time.monotonic() < deadline and not any(isinstance(e, ws_events.CloseConnection) for e in evs):
                ev = c.pop_event(timeout=1.0)
                if ev is not None:
                    evs.append(ev)
        texts = [json.loads(e.data) for e in evs if isinstance(e, ws_events.TextMessage)]
        self.assertEqual(texts, [{'type': 'error', 'message': 'Could not read terminal window size.'}])
        closes = [e for e in evs if isinstance(e, ws_events.CloseConnection)]
        self.assertEqual(closes[0].code, 1011)

    def test_sigterm_sends_1012_and_keeps_tmux_alive(self):
        # Bug (#3764 slice 2): dashboard_server.py had no SIGTERM handler, killing active terminal WS
        # bridges abruptly instead of sending close code 1012 (Service Restart) and exiting within 2 s.
        dh.quiet(ds.cli_terminals, ['local', '--owner', 'max'])
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as probe:
            probe.bind(('127.0.0.1', 0))
            sub_port = probe.getsockname()[1]
        server_py = os.path.join(dh.SCRIPTS, 'dashboard_server.py')
        proc = subprocess.Popen(
            [dh.sys.executable, server_py, str(sub_port), dh.OUT],
            env=dict(os.environ), stdout=subprocess.DEVNULL, stderr=subprocess.PIPE,
        )

        def stop_proc():
            if proc.poll() is None:
                proc.kill()
            proc.wait(timeout=5)
            if proc.stderr:
                proc.stderr.close()

        self.addCleanup(stop_proc)

        # Real dashboard_server.py subprocess: a direct _shutdown_server call cannot show that serve()'s
        # SIGTERM handler and self-pipe wake DefaultSelector, send close 1012, and exit 0 on a real OS signal.
        deadline = time.monotonic() + 10.0
        ready = False
        while time.monotonic() < deadline and proc.poll() is None:
            try:
                with socket.create_connection(('127.0.0.1', sub_port), timeout=0.2):
                    ready = True
                    break
            except OSError:
                time.sleep(0.05)  # wait for the subprocess listener to bind its port
        self.assertTrue(ready, f'dashboard_server.py failed to listen (rc={proc.poll()}, err={proc.stderr.read() if proc.poll() is not None else b""!r})')

        sub_origin = f'https://127.0.0.1:{sub_port}'
        jar = dh.Jar()
        self.assertEqual(twh.https_json(sub_port, 'POST', '/login',
                                        {'user': 'max', 'password': PW, 'trust': False, 'label': 'x'},
                                        jar=jar, origin=sub_origin, host=f'127.0.0.1:{sub_port}')[0], 200)
        self.assertEqual(twh.https_json(sub_port, 'POST', '/api/terms/unlock', {},
                                        jar=jar, origin=sub_origin, host=f'127.0.0.1:{sub_port}')[0], 200)
        st, _, raw = twh.https_json(sub_port, 'POST', '/api/terms', {'kind': 'shell-local', 'repo': 'project'},
                                    jar=jar, origin=sub_origin, host=f'127.0.0.1:{sub_port}')
        self.assertEqual(st, 201, raw.decode('utf-8', 'replace'))
        sid = json.loads(raw)['id']
        st, _, raw = twh.https_json(sub_port, 'POST', '/api/terms/ticket', {'sessionId': sid},
                                    jar=jar, origin=sub_origin, host=f'127.0.0.1:{sub_port}')
        self.assertEqual(st, 200, raw.decode('utf-8', 'replace'))
        tok = json.loads(raw)['ticket']

        c = _WsTlsClient(
            sub_port, f'/ws/term/{sid}',
            host=f'127.0.0.1:{sub_port}', origin=sub_origin, cookie=jar.header(),
            subprotocols=[WS_PROTO, f'{TICKET_PREFIX}{tok}'],
        )
        self.addCleanup(c.close)
        self.assertEqual(c.status, 101)

        t0 = time.monotonic()
        proc.send_signal(signal.SIGTERM)
        close_ev = c.wait_close(timeout=2.0)
        close_elapsed = time.monotonic() - t0
        rc = proc.wait(timeout=2.0)
        exit_elapsed = time.monotonic() - t0
        self.assertIsNotNone(close_ev, 'expected WS close frame 1012 on SIGTERM')
        self.assertEqual(close_ev.code, 1012)
        self.assertEqual(close_ev.reason, 'service restart')
        self.assertLess(close_elapsed, 2.0)
        self.assertEqual(rc, 0)
        self.assertLess(exit_elapsed, 2.0)
        self.assertTrue(self._tmux_has(sid), 'SIGTERM drain must leave independent conveyor-term tmux session alive')

    def test_shutdown_server_bounds_stalled_client_and_closes_healthy_1012(self):
        # Bug (#3764 slice 2): a stalled WS attachment that never releases must not delay shutdown past 2 s,
        # while a healthy sibling client on the same server still receives close code 1012.
        self.addCleanup(setattr, ds, 'TERM_WS_SHUTTING_DOWN', False)
        self.addCleanup(lambda: ds.TERM_ATTACHMENTS.clear())

        jar, sid = self._setup_local_session()
        c = self._connect(sid, self._issue_ticket(jar, sid), jar)
        self.assertEqual(c.status, 101)
        self._wait_attachments(1)

        # Register a stalled attachment slot whose released Event is never set.
        stalled = ds._TermAttachment('ct-stalled00002', 'max')
        with ds.TERM_ATTACH_LOCK:
            ds.TERM_ATTACHMENTS.add(stalled)

        t0 = time.monotonic()
        ds._shutdown_server(self.srv, self.srv_thread)
        elapsed = time.monotonic() - t0
        self.assertEqual(c.wait_close(timeout=1.0).code, 1012)
        self.assertTrue(stalled.shutdown.is_set())
        self.assertLess(elapsed, 2.0, f'_shutdown_server exceeded 2 s budget with stalled client: {elapsed:.3f}s')
        self.assertTrue(self._tmux_has(sid), 'shutdown must leave tmux session alive')

    def test_ws_copy_mode_track_exit_and_program_mouse_mode(self):
        # Bug (#4550 slice 1): swipe entering real tmux copy mode failed to report copyMode:true or
        # cancel cleanly on exitCopyMode, or program mouse mode showed copyMode:true instead of receiving wheel.
        jar, sid = self._setup_local_session()
        tok = self._issue_ticket(jar, sid)
        subprocess.run([REAL_TMUX, '-N', '-S', self.sock, 'set-option', '-g', 'mouse', 'on'],
                       env=self.tmux_env, check=True)
        calls = []
        mouse_probed = threading.Event()
        wait_after = [None]
        orig_status = ds._term.term_copy_mode_status

        def spy_status(target_sid):
            res = orig_status(target_sid)
            calls.append(res)
            if wait_after[0] is not None and len(calls) > wait_after[0]:
                mouse_probed.set()
            return res

        def next_json(client, timeout=3.0):
            deadline = time.monotonic() + timeout
            while time.monotonic() < deadline:
                ev = client.pop_event(timeout=max(0.05, deadline - time.monotonic()))
                if isinstance(ev, ws_events.TextMessage):
                    return json.loads(ev.data)
            raise AssertionError('timed out waiting for JSON text frame')

        with mock.patch.object(ds._term, 'term_copy_mode_status', side_effect=spy_status):
            c = self._connect(sid, tok, jar, query='?cols=80&rows=24')
            self.assertEqual(c.status, 101)
            self.addCleanup(c.close)
            c.send_json({'type': 'ping'})
            self.assertEqual(next_json(c), {'type': 'pong'})
            self.assertEqual(calls, [])

            # Fill scrollback, enter copy mode via tmux wheel-up, and confirm copyMode:true -> exitCopyMode -> false.
            subprocess.run([REAL_TMUX, '-N', '-S', self.sock, 'send-keys', '-t', f'={sid}:',
                            'for i in $(seq 1 60); do echo line_$i; done', 'Enter'], env=self.tmux_env, check=True)
            deadline = time.monotonic() + 3.0
            while time.monotonic() < deadline and int(self._tmux_cmd(sid, '#{history_size}') or '0') < 20:
                time.sleep(0.05)  # poll real tmux until shell prints scrollback lines
            c.send_json({'type': 'userInput', 'data': '\x1b[<64;10;10M'})
            c.send_json({'type': 'copyModeTrack'})
            self.assertEqual(next_json(c), {'type': 'copyMode', 'inMode': True})
            self.assertEqual(self._tmux_cmd(sid, '#{pane_mode}'), 'copy-mode')

            c.send_json({'type': 'exitCopyMode'})
            self.assertEqual(next_json(c), {'type': 'copyMode', 'inMode': False})
            self.assertEqual(self._tmux_cmd(sid, '#{pane_mode}'), '')

            # Enable program mouse reporting, send wheel-up + copyModeTrack: wheel reaches program, no copyMode:true.
            out_file = os.path.join(self.sock + '.wheel')
            stop_file = os.path.join(self.sock + '.stop')
            script_file = os.path.join(self.sock + '.py')
            self.addCleanup(lambda: [os.unlink(p) for p in (out_file, stop_file, script_file) if os.path.exists(p)])
            with open(script_file, 'w', encoding='utf-8') as f:
                f.write(
                    'import os, sys, termios, time, tty\n'
                    'fd = 0; o = termios.tcgetattr(fd); tty.setraw(fd)\n'
                    'sys.stdout.write("\\x1b[?1000h\\x1b[?1006h"); sys.stdout.flush()\n'
                    f'open({out_file!r}, "wb").write(sys.stdin.buffer.read(12))\n'
                    f'while not os.path.exists({stop_file!r}): time.sleep(0.02)\n'
                    'termios.tcsetattr(fd, termios.TCSADRAIN, o)\n'
                    'sys.stdout.write("\\x1b[?1000l\\x1b[?1006l"); sys.stdout.flush()\n'
                )
            c.send_json({'type': 'userInput', 'data': f'python3 {shlex.quote(script_file)}\r'})
            deadline = time.monotonic() + 3.0
            while time.monotonic() < deadline and self._tmux_cmd(sid, '#{mouse_any_flag}') != '1':
                time.sleep(0.05)  # poll real tmux until python enables DECSET 1000/1006
            self.assertEqual(self._tmux_cmd(sid, '#{mouse_any_flag}'), '1')
            before_calls = len(calls)
            wait_after[0] = before_calls
            c.send_json({'type': 'userInput', 'data': '\x1b[<64;10;10M'})
            c.send_json({'type': 'copyModeTrack'})
            deadline = time.monotonic() + 3.0
            while time.monotonic() < deadline and not (os.path.exists(out_file) and os.path.getsize(out_file) >= 12):
                time.sleep(0.05)  # poll until raw reader writes captured wheel bytes
            with open(out_file, 'rb') as f:
                self.assertEqual(f.read(), b'\x1b[<64;10;10M')
            self.assertTrue(mouse_probed.wait(timeout=3.0), 'copy-mode probe did not run after swipe under mouse mode')
            with open(stop_file, 'w', encoding='utf-8'):
                pass
            c.send_json({'type': 'ping'})
            self.assertEqual(next_json(c), {'type': 'pong'})
            self.assertEqual(calls[before_calls:], [(False, True)])


if __name__ == '__main__':
    unittest.main()

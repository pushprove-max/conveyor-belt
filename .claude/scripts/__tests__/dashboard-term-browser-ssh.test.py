# SPDX-License-Identifier: Apache-2.0
"""Tests for remote SSH build-host Virtual Browser relay (zero real browsers)."""
import asyncio
import http.client
import json
import os
import shlex
import socket
import ssl
import struct
import subprocess
import tempfile
import threading
import time
import unittest
from pathlib import Path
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

_RELAY_MOD = ds._term_browser_host._relay
_DAEMON_FILE = os.path.basename(ds._term_browser._BROWSE_DAEMON)
_TARGET = 'ops@buildbox.example.com'


class _FakeViewerServer:
    """Loopback RFC 6455 viewer server for testing bridge_viewer_ws without a real browser."""

    def __init__(self, *, burst_count=0):
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.sock.bind(('127.0.0.1', 0))
        self.port = self.sock.getsockname()[1]
        self.sock.listen(2)
        self.burst_count = burst_count
        self.stop_ev = threading.Event()
        self.closed_ev = threading.Event()
        self.received_texts = []
        self.headers = {}
        self._thread = threading.Thread(target=self._serve, daemon=True)

    def start(self):
        self._thread.start()
        return self

    def stop(self):
        self.stop_ev.set()
        try:
            self.sock.close()
        except OSError:
            pass
        self._thread.join(timeout=3.0)

    def _serve(self):
        self.sock.settimeout(0.5)
        try:
            conn, _ = self.sock.accept()
        except OSError:
            return
        ws = wsproto.WSConnection(wsproto.ConnectionType.SERVER)
        conn.settimeout(0.5)
        try:
            while not self.stop_ev.is_set():
                try:
                    chunk = conn.recv(16384)
                except TimeoutError:
                    continue
                if not chunk:
                    break
                ws.receive_data(chunk)
                for ev in ws.events():
                    if isinstance(ev, ws_events.Request):
                        self.headers = {k.decode('latin-1').lower(): v.decode('latin-1') for k, v in ev.extra_headers}
                        conn.sendall(ws.send(ws_events.AcceptConnection()))
                        conn.sendall(ws.send(ws_events.TextMessage(
                            data=json.dumps({'type': 'status', 'running': True, 'profileLabel': 'Profile 1'}),
                        )))
                        for seq in range(1, self.burst_count + 1):
                            meta = json.dumps({'deviceWidth': 1280, 'deviceHeight': 800, 'seq': seq}).encode('utf-8')
                            pkt = struct.pack('!I', len(meta)) + meta + f'jpg-{seq}'.encode('ascii')
                            conn.sendall(ws.send(ws_events.BytesMessage(data=pkt)))
                    elif isinstance(ev, ws_events.TextMessage):
                        self.received_texts.append(ev.data)
                    elif isinstance(ev, ws_events.CloseConnection):
                        try:
                            conn.sendall(ws.send(ev.response()))
                        except OSError:
                            pass
                        return
        except OSError:
            pass
        finally:
            self.closed_ev.set()
            try:
                conn.close()
            except OSError:
                pass


class _FakeSshProc:
    """In-memory subprocess.Popen stand-in backed by OS pipes for nonblocking relay tests."""

    def __init__(self, script_fn, argv, **kwargs):
        self.argv = argv
        self.kwargs = kwargs
        self._in_r, in_w = os.pipe()
        out_r, self._out_w = os.pipe()
        err_r, self._err_w = os.pipe()
        self.stdin = os.fdopen(in_w, 'wb', buffering=0)
        self.stdout = os.fdopen(out_r, 'rb', buffering=0)
        self.stderr = os.fdopen(err_r, 'rb', buffering=0)
        self._rc = None
        self._done = threading.Event()
        self._thread = threading.Thread(target=self._run, args=(script_fn,), daemon=True)
        self._thread.start()

    def _run(self, script_fn):
        try:
            self._rc = script_fn(self._in_r, self._out_w, self._err_w, self.argv)
        except (OSError, ValueError, RuntimeError) as exc:
            try:
                os.write(self._err_w, f'{exc}\n'.encode())
            except OSError:
                pass
            self._rc = 1
        finally:
            for fd in (self._in_r, self._out_w, self._err_w):
                try:
                    os.close(fd)
                except OSError:
                    pass
            self._done.set()

    def poll(self):
        return self._rc

    def wait(self, timeout=None):
        if not self._done.wait(timeout=timeout):
            raise subprocess.TimeoutExpired(self.argv, timeout or 0)
        return self._rc

    def terminate(self):
        try:
            os.close(self._in_r)
        except OSError:
            pass
        if self._rc is None:
            self._rc = -15

    def kill(self):
        self.terminate()


def _make_jpeg_packet(seq):
    meta = json.dumps({'deviceWidth': 1280, 'deviceHeight': 800, 'seq': seq}).encode('utf-8')
    return struct.pack('!I', len(meta)) + meta + f'frame-{seq}'.encode('ascii')


def _read_all_frames(fd, *, want=1, timeout=3.0):
    dec = _RELAY_MOD.RelayFrameDecoder()
    frames = []
    deadline = time.monotonic() + timeout
    import select
    while len(frames) < want and time.monotonic() < deadline:
        r, _, _ = select.select([fd], [], [], max(0.02, deadline - time.monotonic()))
        if not r:
            continue
        chunk = os.read(fd, 65536)
        if not chunk:
            break
        frames.extend(dec.feed(chunk))
    return frames


def _complete_ws_open(ws, raw_head, rest):
    ws.receive_data(raw_head + b'\r\n\r\n')
    _ = ws.events()
    if rest:
        ws.receive_data(rest)
        return ws.events()
    return []


def _recv_ws_events(sock, ws, buf, *, want_count=1, timeout=3.0):
    events = []
    if buf:
        ws.receive_data(buf)
        events.extend(ws.events())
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


class TermBrowserSshUnitTests(unittest.TestCase):
    def test_ssh_relay_argv_isolated_no_pty_off_mux_and_no_tcp_forward(self):
        # Bug: remote browser relay allocating a PTY (-tt), sharing the poll mux, or using ssh -W.
        argv = ds._term_browser_host.term_browser_ssh_relay_argv(
            _TARGET, 'ct-r123', cwd='/srv/api', engine='/srv/engine', repo='api', remote_sock='/run/tmux.sock',
        )
        self.assertEqual(argv[0], 'ssh')
        self.assertIn('-T', argv)
        self.assertNotIn('-tt', argv)
        self.assertNotIn('-t', argv)
        self.assertNotIn('-W', argv)
        self.assertIn('BatchMode=yes', argv)
        self.assertIn('ControlMaster=no', argv)
        self.assertIn('ControlPath=none', argv)
        self.assertIn('EscapeChar=none', argv)
        dash_i = argv.index('--')
        self.assertEqual(argv[dash_i + 1], _TARGET)
        remote_cmd = argv[dash_i + 2]
        self.assertIn('/opt/homebrew/bin:/usr/local/bin', remote_cmd)
        self.assertIn(_DAEMON_FILE, remote_cmd)
        self.assertIn('relay ct-r123', remote_cmd)
        self.assertIn('--repo api', remote_cmd)
        self.assertIn('--tmux-socket /run/tmux.sock', remote_cmd)
        self.assertIn(ds._term_browser_host.MISSING_ENGINE_MARKER, remote_cmd)
        self.assertIn(ds._term_browser_host.MISSING_PYTHON_MARKER, remote_cmd)
        with self.assertRaises(ValueError):
            ds._term_browser_host.term_browser_ssh_relay_argv('-bad-host', 'ct-r123')
        with self.assertRaises(ValueError):
            ds._term_browser_host.term_browser_ssh_relay_argv(_TARGET, 'bad/id')
        with self.assertRaises(ValueError):
            ds._term_browser_host.term_browser_ssh_relay_argv(_TARGET, 'ct-r123', repo='--runtime-dir')
        with self.assertRaises(ValueError):
            ds._term_browser_host.term_browser_ssh_relay_argv(_TARGET, 'ct-r123', repo='api\x00')

    def test_host_shell_cmd_reserves_browser_port_and_degrades_cleanly(self):
        # Bug: _term_host_shell_cmd failing to reserve/export remote browser URL from resolved engine,
        # re-reserving when CB_BROWSER_URL is already set, or blocking shell startup when engine lacks daemon.
        with tempfile.TemporaryDirectory(prefix='cbsh-', dir='/tmp') as td:
            base = Path(td)
            repo = base / 'repo'
            (repo / '.conveyor').mkdir(parents=True)
            eng = base / 'engine'
            eng_bin = eng / 'bin'
            eng_bin.mkdir(parents=True)
            (eng / 'conveyor' / 'lib').mkdir(parents=True)
            (eng / 'conveyor' / 'conveyor.sh').write_text('#!/bin/sh\n', encoding='utf-8')
            (eng / 'conveyor' / 'lib' / 'pluginpin.sh').write_text(
                (Path(ds.PLUGIN_ROOT) / 'conveyor' / 'lib' / 'pluginpin.sh').read_text(encoding='utf-8'),
                encoding='utf-8',
            )
            probe_sh = base / 'probe-shell'
            probe_sh.write_text(
                '#!/bin/sh\nprintf "CB=%s\\nPW=%s\\n" "${CB_BROWSER_URL-}" "${PLAYWRIGHT_MCP_CDP_ENDPOINT-}"\n',
                encoding='utf-8',
            )
            probe_sh.chmod(0o755)
            fake_tmux = base / 'fake-tmux'
            tmux_log = base / 'tmux.log'
            fake_tmux.write_text(f'#!/bin/sh\nprintf "%s\\n" "$*" >> {shlex.quote(str(tmux_log))}\n', encoding='utf-8')
            fake_tmux.chmod(0o755)

            base_env = {
                'HOME': str(base),
                'SHELL': str(probe_sh),
                'PATH': os.environ.get('PATH', '/usr/bin:/bin'),
                'CONVEYOR_TERM_TMUX_BIN': str(fake_tmux),
            }

            # Older engine without daemon file opens login shell cleanly with no browser env vars.
            cmd_old = ds._term_host_shell_cmd(
                str(repo), str(eng), session_id='ct-old1', repo='api', remote_sock='/tmp/fake.sock',
            )
            res_old = subprocess.run(['/bin/sh', '-c', cmd_old], env=base_env, capture_output=True, text=True, check=False)
            self.assertEqual(res_old.returncode, 0, res_old.stderr)
            self.assertIn('CB=\nPW=\n', res_old.stdout)
            self.assertFalse(tmux_log.exists())

            # Engine with daemon file reserves port over Unix socket, exports both vars, and sets @conveyor_browser.
            rt_dir = base / 'rt'
            rt_dir.mkdir(mode=0o700)
            sock_path = Path(ds._term_browser.browser_control_socket({'CB_BROWSER_STATE_DIR': str(rt_dir)}))
            ready_r, ready_w = os.pipe()
            reserve_calls = []

            def serve_unix():
                srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                srv.bind(str(sock_path))
                srv.listen(4)
                srv.settimeout(3.0)
                os.write(ready_w, b'1')
                os.close(ready_w)
                try:
                    for _ in range(2):
                        conn, _ = srv.accept()
                        with conn:
                            conn.settimeout(3.0)
                            # Read headers and full Content-Length body before closing; closing
                            # with unread body bytes triggers ECONNRESET in Python's http.client.
                            buf = b''
                            while b'\r\n\r\n' not in buf:
                                chunk = conn.recv(4096)
                                if not chunk:
                                    break
                                buf += chunk
                            head, sep, req_body = buf.partition(b'\r\n\r\n')
                            content_len = 0
                            if sep:
                                for line in head.split(b'\r\n')[1:]:
                                    if line.lower().startswith(b'content-length:'):
                                        content_len = int(line.split(b':', 1)[1].strip())
                                        break
                            while len(req_body) < content_len:
                                chunk = conn.recv(4096)
                                if not chunk:
                                    break
                                req_body += chunk
                            raw = (head + sep + req_body).decode('utf-8', errors='replace')
                            if 'GET /health' in raw:
                                body = json.dumps({'ok': True, 'digest': ds._term_browser._cb_slots.service_digest(bdir)})
                            else:
                                reserve_calls.append(raw)
                                body = json.dumps({'cdpUrl': 'http://127.0.0.1:20345', 'port': 20345})
                            resp = f'HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {len(body)}\r\nConnection: close\r\n\r\n{body}'
                            conn.sendall(resp.encode('utf-8'))
                except OSError:
                    pass
                finally:
                    srv.close()

            bdir = eng / 'conveyor' / 'browser'
            bdir.mkdir(parents=True)
            for src in (Path(ds.PLUGIN_ROOT) / 'conveyor' / 'browser').iterdir():
                if src.suffix in ('.py', '.js'):
                    (bdir / src.name).write_bytes(src.read_bytes())

            th = threading.Thread(target=serve_unix, daemon=True)
            th.start()
            os.read(ready_r, 1)
            os.close(ready_r)
            env_rt = {**base_env, 'CB_BROWSER_STATE_DIR': str(rt_dir)}
            cmd_ok = ds._term_host_shell_cmd(
                str(repo), str(eng), session_id='ct-ok1', repo='api', remote_sock='/tmp/fake.sock',
            )
            # Check subshell PATH directly because hermetic tests cannot place a fake tmux in /opt/homebrew/bin.
            self.assertIn(
                'cb_t=${CONVEYOR_TERM_TMUX_BIN:-$(PATH="${PATH:+$PATH:}/opt/homebrew/bin:/usr/local/bin" command -v tmux',
                cmd_ok,
            )
            res_ok = subprocess.run(['/bin/sh', '-c', cmd_ok], env=env_rt, capture_output=True, text=True, check=False)
            th.join(timeout=3.0)
            self.assertEqual(res_ok.returncode, 0, res_ok.stderr)
            self.assertIn('CB=http://127.0.0.1:20345\n', res_ok.stdout, f'calls={reserve_calls!r} err={res_ok.stderr!r}')
            self.assertIn('PW=http://127.0.0.1:20345\n', res_ok.stdout)
            self.assertEqual(len(reserve_calls), 1)
            self.assertIn('@conveyor_browser http://127.0.0.1:20345', tmux_log.read_text(encoding='utf-8'))

            # When CB_BROWSER_URL is already injected via tmux -e, shell must skip re-reserving.
            env_pre = {**base_env, 'CB_BROWSER_URL': 'http://127.0.0.1:20999', 'PLAYWRIGHT_MCP_CDP_ENDPOINT': 'http://127.0.0.1:20999'}
            res_pre = subprocess.run(['/bin/sh', '-c', cmd_ok], env=env_pre, capture_output=True, text=True, check=False)
            self.assertEqual(res_pre.returncode, 0, res_pre.stderr)
            self.assertIn('CB=http://127.0.0.1:20999\n', res_pre.stdout)

        # Remote list poll propagates @conveyor_browser as browserUrl on host-* sessions.
        panes = {}
        line = (
            'ct-r99\t1700000000\t0\tshell-host\tapi\tmax\tapi shell\t\t/run/tmux.sock\t0\t0\t\t'
            '\t\t\tbash\t1700000000\t120\t40\t\t\t\t\thttp://127.0.0.1:20444\t%1\t\t\t\t'
        )
        items = ds._term_host._term_parse_host_sessions(line, 'buildbox', _TARGET, '/run/tmux.sock', panes=panes)
        self.assertEqual(len(items), 1)
        self.assertEqual(items[0]['id'], 'host-ct-r99')
        self.assertEqual(items[0]['browserUrl'], 'http://127.0.0.1:20444')

    def test_relay_decoder_rejects_corrupt_frames(self):
        # Bug: corrupt or oversized relay frames stalling or crashing the Board process silently.
        dec = _RELAY_MOD.RelayFrameDecoder(max_frame_bytes=32)
        pkt = _RELAY_MOD.pack_relay_frame(_RELAY_MOD.RELAY_FRAME_TEXT, b'{"type":"ping"}')
        self.assertEqual(dec.feed(pkt[:3]), [])
        self.assertEqual(dec.feed(pkt[3:]), [(_RELAY_MOD.RELAY_FRAME_TEXT, b'{"type":"ping"}')])
        with self.assertRaises(ValueError):
            dec.feed(struct.pack('!BI', 99, 1) + b'x')
        with self.assertRaises(ValueError):
            dec.feed(struct.pack('!BI', _RELAY_MOD.RELAY_FRAME_BIN, 64))

    def test_classify_relay_stderr_distinguishes_missing_engine_python_and_transient(self):
        # Bug: missing remote engine/python being retried as transient SSH drops or falling back locally.
        r1, _, _ = ds._term_browser_host.classify_relay_stderr(65, 'missing')
        self.assertEqual(r1, 'missing-engine')
        r2, _, _ = ds._term_browser_host.classify_relay_stderr(2, 'error: unrecognized arguments: relay')
        self.assertEqual(r2, 'missing-engine')
        r3, _, _ = ds._term_browser_host.classify_relay_stderr(66, 'no python')
        self.assertEqual(r3, 'missing-python')
        r4, _, _ = ds._term_browser_host.classify_relay_stderr(255, 'Permission denied (publickey).')
        self.assertEqual(r4, 'ssh-fatal')
        r5, _, _ = ds._term_browser_host.classify_relay_stderr(255, 'Connection reset by peer')
        self.assertEqual(r5, 'transient')

    def test_empty_cwd_resolves_engine_and_reconnect_keeps_latest_stream_state(self):
        # Bug: empty cwd exiting 65 with false missing-engine when engine has daemon (E1),
        # and send_text dropping stream state updates during reconnect backoff (E6).
        with tempfile.TemporaryDirectory(prefix='cbeng-', dir='/tmp') as td:
            eng = Path(td) / 'engine'
            bdir = eng / 'conveyor' / 'browser'
            bdir.mkdir(parents=True)
            (bdir / _DAEMON_FILE).write_text('# stub\n', encoding='utf-8')
            resolve = ds._term_browser.remote_browser_resolve_sh(
                '', str(eng), missing_engine_msg='conveyor-browser-missing-engine: missing',
            )
            res = subprocess.run(
                ['/bin/sh', '-c', f'{resolve}printf "BD=%s\\n" "$bd"'],
                capture_output=True, text=True, check=False,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertIn(f'BD={bdir / _DAEMON_FILE}\n', res.stdout)

        # Stream toggle sent while reconnecting (open=False, closed=False) must govern post-reconnect resume.
        now = [10.0]
        sent_after_reconn = []
        stream_active_ev = threading.Event()

        def fake_proc(in_r, _out_w, _err_w, _argv):
            dec = _RELAY_MOD.RelayFrameDecoder()
            while True:
                chunk = os.read(in_r, 4096)
                if not chunk:
                    return 0
                for kind, payload in dec.feed(chunk):
                    if kind == _RELAY_MOD.RELAY_FRAME_TEXT:
                        msg = json.loads(payload.decode('utf-8'))
                        sent_after_reconn.append(msg)
                        if msg == {'type': 'stream', 'active': True}:
                            stream_active_ev.set()

        up = ds._term_browser_host.SshRelayUpstream(
            ['ssh', '-T', '--', _TARGET, 'true'],
            popen=lambda a, **k: _FakeSshProc(fake_proc, a, **k),
            now_fn=lambda: now[0],
        )
        try:
            up._last_stream_active = True
            up.open = False
            up.reconnect_at = 11.0
            self.assertFalse(up.send_text(json.dumps({'type': 'stream', 'active': False})))
            self.assertFalse(up._last_stream_active)
            now[0] = 11.5
            evs = up.poll_reconnect()
            self.assertTrue(any(k == 'text' and '"reconnecting": false' in v for k, v in evs), evs)
            self.assertFalse(up.has_pending_write())

            # Toggle back to active:true while reconnecting; next reconnect must queue stream:true.
            up._reap_proc()
            up.reconnect_at = 12.0
            self.assertFalse(up.send_text(json.dumps({'type': 'stream', 'active': True})))
            self.assertTrue(up._last_stream_active)
            now[0] = 12.5
            up.poll_reconnect()
            up.flush_write()
            self.assertTrue(stream_active_ev.wait(timeout=2.0), sent_after_reconn)
            self.assertIn({'type': 'stream', 'active': True}, sent_after_reconn)
        finally:
            up.close()


@unittest.skipUnless(HAS_WSPROTO, 'wsproto not installed')
class TermBrowserSshRelayTests(unittest.TestCase):
    def test_bridge_viewer_ws_frames_backpressure_and_eof_preserves_browser(self):
        # Bug: remote relay sending unbounded JPEG bursts across WAN or writing diagnostics to stdout.
        srv = _FakeViewerServer(burst_count=5).start()
        self.addCleanup(srv.stop)
        in_r, in_w = os.pipe()
        out_r, out_w = os.pipe()
        rc_box = []

        def run_bridge():
            rc = asyncio.run(_RELAY_MOD.bridge_viewer_ws(f'ws://127.0.0.1:{srv.port}/cb/v1/viewer', in_r, out_w))
            rc_box.append(rc)
            os.close(out_w)

        th = threading.Thread(target=run_bridge, daemon=True)
        th.start()
        try:
            # First status text frame + at most 2 in-flight binary JPEG frames arrive (frames 3..5 held/dropped).
            got = _read_all_frames(out_r, want=3, timeout=3.0)
            self.assertEqual(got[0][0], _RELAY_MOD.RELAY_FRAME_TEXT)
            self.assertEqual(json.loads(got[0][1].decode('utf-8'))['profileLabel'], 'Profile 1')
            bins = [p for k, p in got if k == _RELAY_MOD.RELAY_FRAME_BIN]
            self.assertEqual(len(bins), 2)
            extra = _read_all_frames(out_r, want=1, timeout=0.2)
            self.assertEqual(extra, [])

            # Sending one ack releases the LATEST frame (seq 5), dropping stale frames 3 and 4.
            os.write(in_w, _RELAY_MOD.pack_relay_frame(
                _RELAY_MOD.RELAY_FRAME_TEXT,
                json.dumps({'type': 'ack', 'count': 1}).encode('utf-8'),
            ))
            after = _read_all_frames(out_r, want=1, timeout=2.0)
            self.assertEqual(len(after), 1)
            self.assertEqual(after[0][0], _RELAY_MOD.RELAY_FRAME_BIN)
            meta_len = struct.unpack('!I', after[0][1][:4])[0]
            meta = json.loads(after[0][1][4:4 + meta_len].decode('utf-8'))
            self.assertEqual(meta['seq'], 5)
            self.assertEqual(srv.headers.get('x-conveyor-browser'), '1')

            # Closing stdin ends the relay cleanly without sending a close command to Chromium.
            os.close(in_w)
            in_w = -1
            th.join(timeout=3.0)
            self.assertFalse(th.is_alive())
            self.assertEqual(rc_box, [0])
            self.assertTrue(srv.closed_ev.wait(timeout=2.0))
            self.assertFalse(any('"close"' in t for t in srv.received_texts))
        finally:
            if in_w >= 0:
                os.close(in_w)
            for fd in (in_r, out_r):
                try:
                    os.close(fd)
                except OSError:
                    pass

    def test_ws_remote_relay_forwarding_reconnect_and_missing_engine_no_local_fallback(self):
        # Bug: host-* browser WS refusing remote sessions, falling back locally, failing to reconnect,
        # or mixing stderr diagnostics into binary JPEG / JSON control frames.
        dh.fresh()
        remote_cwd = '/srv/api'
        dh.write(
            os.path.join(dh.M, 'conveyor', 'host.json'),
            json.dumps({
                'host': 'buildbox',
                'ssh': _TARGET,
                'main': remote_cwd,
                'records': [{'repo': 'api', 'main': remote_cwd}],
            }),
        )
        srv, srv_thread, port, origin, host = twh.start_tls_server()
        self.addCleanup(twh.stop_tls_server, srv, srv_thread)
        self.assertIsNone(dh.quiet(ds.cli_terminals, ['local', '--owner', 'max']))
        _, jar = dh.login()
        self.assertEqual(dh.call('POST', '/api/terms/unlock', {}, dh.page(), jar, jar).status, 200)
        cookie = '; '.join(f'{k}={v}' for k, v in jar.items())
        sid = 'host-ct-remote1'

        def get_ticket(session_id=sid):
            conn = http.client.HTTPSConnection('127.0.0.1', port, context=ssl._create_unverified_context(), timeout=5.0)
            try:
                conn.request(
                    'POST', '/api/terms/ticket',
                    body=json.dumps({'sessionId': session_id}).encode(),
                    headers={'Content-Type': 'application/json', 'Origin': origin, 'Cookie': cookie},
                )
                resp = conn.getresponse()
                raw = resp.read()
                self.assertEqual(resp.status, 200, raw.decode('utf-8', errors='replace'))
                return json.loads(raw.decode('utf-8'))['ticket']
            finally:
                conn.close()

        def tls_sock():
            raw = socket.create_connection(('127.0.0.1', port), timeout=5.0)
            return ssl._create_unverified_context().wrap_socket(raw, server_hostname='127.0.0.1')

        # 1) Forwarding + stderr separation + transparent reconnect re-sending stream:true without closing Chromium.
        orig_relay_cls = ds._term_browser_host.SshRelayUpstream
        spawn_count = 0
        seen_argvs = []
        seen_after_reconn = []
        reconn_stream_ev = threading.Event()

        def fake_ssh_script(in_r, out_w, err_w, argv):
            nonlocal spawn_count
            spawn_count += 1
            attempt = spawn_count
            seen_argvs.append(argv)
            os.write(err_w, f'diagnostic noise #{attempt}\n'.encode())
            os.write(out_w, _RELAY_MOD.pack_relay_frame(
                _RELAY_MOD.RELAY_FRAME_TEXT,
                json.dumps({'type': 'status', 'running': True, 'attempt': attempt}).encode('utf-8'),
            ))
            os.write(out_w, _RELAY_MOD.pack_relay_frame(_RELAY_MOD.RELAY_FRAME_BIN, _make_jpeg_packet(attempt)))
            if attempt == 1:
                # Wait for client stream:true, then simulate transient SSH network drop.
                dec = _RELAY_MOD.RelayFrameDecoder()
                buf = os.read(in_r, 4096)
                _ = dec.feed(buf)
                return 255
            dec = _RELAY_MOD.RelayFrameDecoder()
            while True:
                chunk = os.read(in_r, 4096)
                if not chunk:
                    return 0
                for kind, payload in dec.feed(chunk):
                    if kind == _RELAY_MOD.RELAY_FRAME_TEXT:
                        msg = json.loads(payload.decode('utf-8'))
                        seen_after_reconn.append(msg)
                        if msg == {'type': 'stream', 'active': True}:
                            reconn_stream_ev.set()

        def make_relay_upstream(argv, **_kw):
            return orig_relay_cls(
                argv,
                popen=lambda a, **k: _FakeSshProc(fake_ssh_script, a, **k),
                backoff_fn=lambda _n: 0.05,
            )

        with mock.patch.object(ds._term_browser, 'resolve_local_browser',
                               side_effect=AssertionError('must never resolve local browser for host-*')), \
                mock.patch.object(ds._term_browser_host, 'SshRelayUpstream', side_effect=make_relay_upstream):
            s = tls_sock()
            self.addCleanup(s.close)
            ws = wsproto.WSConnection(wsproto.ConnectionType.CLIENT)
            status, raw_head, _, headers, _, rest = twh.ws_handshake(
                s, ws, f'/ws/term/{sid}/browser?repo=api', host=host, origin=origin,
                cookie=cookie, subprotocols=['conveyor-browser-v1', f'conveyor-ticket-{get_ticket()}'],
                ws_events=ws_events,
            )
            self.assertEqual(status, 101)
            self.assertEqual(headers.get('sec-websocket-protocol'), 'conveyor-browser-v1')
            init_evs = _complete_ws_open(ws, raw_head, rest)
            # Send stream:true before first relay drops so reconnect must restore it.
            s.sendall(ws.send(ws_events.TextMessage(data=json.dumps({'type': 'stream', 'active': True}))))
            evs = init_evs + _recv_ws_events(s, ws, b'', want_count=max(1, 7 - len(init_evs)), timeout=4.0)
            texts = [json.loads(e.data) for e in evs if isinstance(e, ws_events.TextMessage)]
            bins = [e.data for e in evs if isinstance(e, ws_events.BytesMessage)]
            self.assertTrue(any(t.get('attempt') == 1 for t in texts), texts)
            self.assertTrue(any(t.get('reconnecting') is True for t in texts), texts)
            self.assertTrue(any(t.get('attempt') == 2 for t in texts), texts)
            self.assertGreaterEqual(len(bins), 2)
            # Confirm diagnostic stderr never leaked into any text message.
            self.assertFalse(any('diagnostic noise' in json.dumps(t) for t in texts))
            self.assertTrue(reconn_stream_ev.wait(timeout=2.0), seen_after_reconn)
            self.assertIn({'type': 'stream', 'active': True}, seen_after_reconn)
            self.assertTrue(any('--repo api' in a[a.index('--') + 2] for a in seen_argvs), seen_argvs)
            s.sendall(ws.send(ws_events.CloseConnection(code=1000)))

        # 2) Missing remote engine returns browserMissing JSON with reason='missing-engine' and no local fallback.
        def missing_engine_proc(_in_r, _out_w, err_w, _argv):
            os.write(err_w, f'{ds._term_browser_host.MISSING_ENGINE_MARKER} missing\n'.encode())
            return 65

        with mock.patch.object(ds._term_browser, 'resolve_local_browser',
                               side_effect=AssertionError('must never fall back locally')), \
                mock.patch.object(ds._term_browser_host, 'SshRelayUpstream',
                                  side_effect=lambda argv, **_kw: orig_relay_cls(
                                      argv, popen=lambda a, **k: _FakeSshProc(missing_engine_proc, a, **k),
                                  )):
            s2 = tls_sock()
            self.addCleanup(s2.close)
            ws2 = wsproto.WSConnection(wsproto.ConnectionType.CLIENT)
            status2, raw_head2, _, _, _, rest2 = twh.ws_handshake(
                s2, ws2, f'/ws/term/{sid}/browser', host=host, origin=origin,
                cookie=cookie, subprotocols=['conveyor-browser-v1', f'conveyor-ticket-{get_ticket()}'],
                ws_events=ws_events,
            )
            self.assertEqual(status2, 101)
            init_evs2 = _complete_ws_open(ws2, raw_head2, rest2)
            evs2 = init_evs2 + _recv_ws_events(s2, ws2, b'', want_count=max(0, 2 - len(init_evs2)), timeout=3.0)
            texts2 = [json.loads(e.data) for e in evs2 if isinstance(e, ws_events.TextMessage)]
            self.assertTrue(any(t.get('type') == 'browserMissing' and t.get('reason') == 'missing-engine' for t in texts2), texts2)

        # 3) Pre-upgrade SSH spawn failure replies 502 without logging bogus close audit.
        # Use a distinct sessionId so step 2's async close audit cannot leak into this check.
        sid3 = 'host-ct-spawnfail'
        audits = []
        with mock.patch.object(ds.Handler, '_term_audit', side_effect=lambda *a, **kw: audits.append((a, kw))), \
                mock.patch.object(ds._term_browser_host, 'SshRelayUpstream',
                                  side_effect=lambda argv, **_kw: orig_relay_cls(
                                      argv, popen=lambda *_a, **_k: (_ for _ in ()).throw(OSError('ssh missing')),
                                  )):
            s3 = tls_sock()
            self.addCleanup(s3.close)
            ws3 = wsproto.WSConnection(wsproto.ConnectionType.CLIENT)
            status3, *_ = twh.ws_handshake(
                s3, ws3, f'/ws/term/{sid3}/browser', host=host, origin=origin,
                cookie=cookie, subprotocols=['conveyor-browser-v1', f'conveyor-ticket-{get_ticket(sid3)}'],
                ws_events=ws_events,
            )
            self.assertEqual(status3, 502)
        self.assertFalse(
            any(a[0] == 'term-browser-ws-close' and kw.get('sessionId') == sid3 for a, kw in audits),
            audits,
        )

        # 4) Invalid ?repo= query values (%00, --runtime-dir) return HTTP 400 without crashing.
        for bad_q in ('repo=%00', 'repo=--runtime-dir'):
            with tls_sock() as s_bad:
                ws_bad = wsproto.WSConnection(wsproto.ConnectionType.CLIENT)
                st_bad, *_ = twh.ws_handshake(
                    s_bad, ws_bad, f'/ws/term/{sid}/browser?{bad_q}', host=host, origin=origin,
                    cookie=cookie, subprotocols=['conveyor-browser-v1', f'conveyor-ticket-{get_ticket()}'],
                    ws_events=ws_events,
                )
                self.assertEqual(st_bad, 400, bad_q)

        # 5) Remote missing-browser diagnostic forwards browserMissing cleanly without local fallback.
        def missing_browser_proc(_in_r, out_w, _err_w, _argv):
            os.write(out_w, _RELAY_MOD.pack_relay_frame(
                _RELAY_MOD.RELAY_FRAME_TEXT,
                json.dumps({
                    'type': 'browserMissing',
                    'error': 'No supported Chromium/Chrome browser found on this host.',
                    'hint': 'Install Chromium on the remote build host.',
                }).encode('utf-8'),
            ))
            return 0

        with mock.patch.object(ds._term_browser, 'resolve_local_browser',
                               side_effect=AssertionError('must never fall back locally')), \
                mock.patch.object(ds._term_browser_host, 'SshRelayUpstream',
                                  side_effect=lambda argv, **_kw: orig_relay_cls(
                                      argv, popen=lambda a, **k: _FakeSshProc(missing_browser_proc, a, **k),
                                  )):
            s4 = tls_sock()
            self.addCleanup(s4.close)
            ws4 = wsproto.WSConnection(wsproto.ConnectionType.CLIENT)
            status4, raw_head4, _, _, _, rest4 = twh.ws_handshake(
                s4, ws4, f'/ws/term/{sid}/browser', host=host, origin=origin,
                cookie=cookie, subprotocols=['conveyor-browser-v1', f'conveyor-ticket-{get_ticket()}'],
                ws_events=ws_events,
            )
            self.assertEqual(status4, 101)
            init_evs4 = _complete_ws_open(ws4, raw_head4, rest4)
            evs4 = init_evs4 + _recv_ws_events(s4, ws4, b'', want_count=max(0, 2 - len(init_evs4)), timeout=3.0)
            texts4 = [json.loads(e.data) for e in evs4 if isinstance(e, ws_events.TextMessage)]
            miss4 = [t for t in texts4 if t.get('type') == 'browserMissing']
            self.assertTrue(miss4, texts4)
            self.assertNotIn(miss4[0].get('reason'), ('missing-engine', 'missing-python'))
            self.assertIn('Chromium', miss4[0].get('hint', ''))


if __name__ == '__main__':
    unittest.main()
